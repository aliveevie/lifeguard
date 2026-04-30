// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IPool, IPoolAddressesProvider} from "./interfaces/IAaveV3.sol";
import {IAaveOracle} from "./interfaces/IAaveOracle.sol";
import {LifeguardRegistry} from "./LifeguardRegistry.sol";

interface IFlashRouter {
    function rescueWithFlashLoan(address user, uint256 amountUsdc, address collateralAsset) external;
}

/// @title Liquidation Lifeguard
/// @notice Non-custodial guardian that monitors Aave V3 health factors and atomically rescues
///         positions before liquidation. Anyone may call rescue(); the user retains custody.
contract Lifeguard is ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum RescueMode { RESERVE_ONLY, FLASH_LOAN_FALLBACK }

    struct RescueConfig {
        uint256 triggerHF;       // 1e18 precision; rescue allowed below this
        uint256 targetHF;        // 1e18 precision; rescue must restore above this
        uint256 maxTipBps;       // basis points cap on keeper tip
        RescueMode mode;
        address collateralAsset; // used only by FLASH_LOAN_FALLBACK
        bool active;
    }

    IPoolAddressesProvider public immutable ADDRESSES_PROVIDER;
    IERC20 public immutable USDC;
    LifeguardRegistry public immutable REGISTRY;

    uint256 public constant COOLDOWN_BLOCKS = 50;
    uint256 public constant MIN_TRIGGER_HF = 1.05e18;
    uint256 public constant MAX_TARGET_HF = 1.50e18;
    uint256 public constant MAX_TIP_BPS_LIMIT = 200; // 2% absolute ceiling
    uint256 public constant USDC_INTEREST_RATE_MODE = 2; // variable

    address public flashRouter;
    address public immutable owner;

    mapping(address => RescueConfig) public configs;
    mapping(address => uint256) public reserves;
    mapping(address => uint256) public lastRescue;

    event Registered(address indexed user, RescueConfig cfg);
    event Deregistered(address indexed user);
    event ReserveDeposited(address indexed user, uint256 amount);
    event ReserveWithdrawn(address indexed user, uint256 amount);
    event Rescued(
        address indexed user,
        address indexed keeper,
        uint256 repayAmountUsdc,
        uint256 newHealthFactor,
        uint256 tip
    );
    event FlashRouterSet(address indexed router);

    error InvalidThresholds();
    error TipTooHigh();
    error NotActive();
    error CooldownNotElapsed();
    error PositionHealthy();
    error InsufficientReserve();
    error RescueDidNotRestoreHF();
    error FlashRouterUnset();
    error NotOwner();

    constructor(address _addressesProvider, address _usdc, address _owner) {
        ADDRESSES_PROVIDER = IPoolAddressesProvider(_addressesProvider);
        USDC = IERC20(_usdc);
        owner = _owner;
        REGISTRY = new LifeguardRegistry(address(this));
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function setFlashRouter(address router) external onlyOwner {
        flashRouter = router;
        emit FlashRouterSet(router);
    }

    // ─────────────────────────────────────────── user actions ──

    function register(RescueConfig calldata cfg) external {
        _validateConfig(cfg);
        bool wasActive = configs[msg.sender].active;
        configs[msg.sender] = cfg;
        if (!wasActive && cfg.active) {
            REGISTRY.emitRegistered(msg.sender);
        } else if (wasActive && !cfg.active) {
            REGISTRY.emitDeregistered(msg.sender);
        }
        emit Registered(msg.sender, cfg);
    }

    function deactivate() external {
        if (!configs[msg.sender].active) revert NotActive();
        configs[msg.sender].active = false;
        REGISTRY.emitDeregistered(msg.sender);
        emit Deregistered(msg.sender);
    }

    function depositReserve(uint256 amount) external nonReentrant {
        USDC.safeTransferFrom(msg.sender, address(this), amount);
        reserves[msg.sender] += amount;
        emit ReserveDeposited(msg.sender, amount);
    }

    function withdrawReserve(uint256 amount) external nonReentrant {
        uint256 bal = reserves[msg.sender];
        if (amount > bal) revert InsufficientReserve();
        reserves[msg.sender] = bal - amount;
        USDC.safeTransfer(msg.sender, amount);
        emit ReserveWithdrawn(msg.sender, amount);
    }

    // ─────────────────────────────────────────── rescue path ──

    function rescue(address user) external nonReentrant {
        RescueConfig memory cfg = configs[user];
        if (!cfg.active) revert NotActive();
        uint256 last = lastRescue[user];
        if (last != 0 && block.number < last + COOLDOWN_BLOCKS) revert CooldownNotElapsed();

        IPool pool = IPool(ADDRESSES_PROVIDER.getPool());
        IAaveOracle oracle = IAaveOracle(ADDRESSES_PROVIDER.getPriceOracle());

        (uint256 totalCollateralBase, uint256 totalDebtBase, , uint256 liqThreshold, , uint256 hf) =
            pool.getUserAccountData(user);

        if (hf >= cfg.triggerHF) revert PositionHealthy();

        uint256 repayUsdc = _computeRepayAmount(
            totalCollateralBase,
            totalDebtBase,
            liqThreshold,
            cfg.targetHF,
            oracle.getAssetPrice(address(USDC))
        );

        if (cfg.mode == RescueMode.RESERVE_ONLY) {
            if (reserves[user] < repayUsdc) revert InsufficientReserve();
            reserves[user] -= repayUsdc;
            USDC.forceApprove(address(pool), repayUsdc);
            pool.repay(address(USDC), repayUsdc, USDC_INTEREST_RATE_MODE, user);
        } else {
            if (flashRouter == address(0)) revert FlashRouterUnset();
            IFlashRouter(flashRouter).rescueWithFlashLoan(user, repayUsdc, cfg.collateralAsset);
        }

        (, , , , , uint256 newHf) = pool.getUserAccountData(user);
        if (newHf < cfg.targetHF) revert RescueDidNotRestoreHF();

        uint256 tip = (repayUsdc * cfg.maxTipBps) / 10_000;
        if (tip > reserves[user]) tip = reserves[user];
        if (tip > 0) {
            reserves[user] -= tip;
            USDC.safeTransfer(msg.sender, tip);
        }

        lastRescue[user] = block.number;
        emit Rescued(user, msg.sender, repayUsdc, newHf, tip);
    }

    // ─────────────────────────────────────────── views ──

    /// @notice Preview the USDC repay amount that would be required right now to
    ///         restore `user` above their `targetHF`. Returns 0 if position is healthy.
    function previewRepayAmount(address user) external view returns (uint256) {
        RescueConfig memory cfg = configs[user];
        if (!cfg.active) return 0;

        IPool pool = IPool(ADDRESSES_PROVIDER.getPool());
        IAaveOracle oracle = IAaveOracle(ADDRESSES_PROVIDER.getPriceOracle());
        (uint256 totalCollateralBase, uint256 totalDebtBase, , uint256 liqThreshold, , uint256 hf) =
            pool.getUserAccountData(user);
        if (hf >= cfg.triggerHF) return 0;

        return _computeRepayAmount(
            totalCollateralBase,
            totalDebtBase,
            liqThreshold,
            cfg.targetHF,
            oracle.getAssetPrice(address(USDC))
        );
    }

    // ─────────────────────────────────────────── internals ──

    function _validateConfig(RescueConfig calldata cfg) internal pure {
        if (cfg.triggerHF < MIN_TRIGGER_HF) revert InvalidThresholds();
        if (cfg.targetHF <= cfg.triggerHF) revert InvalidThresholds();
        if (cfg.targetHF > MAX_TARGET_HF) revert InvalidThresholds();
        if (cfg.maxTipBps > MAX_TIP_BPS_LIMIT) revert TipTooHigh();
    }

    /// @dev Returns the minimum USDC repayment that would push HF strictly above `targetHF`.
    ///      Aave reports collateral/debt in 8-decimal base units (USD-pegged).
    ///      liquidationThreshold is in basis points (10000 = 100%).
    ///      We add 1 wei slack to absorb truncation in this off-chain-style closed form.
    function _computeRepayAmount(
        uint256 totalCollateralBase,
        uint256 totalDebtBase,
        uint256 liqThreshold,
        uint256 targetHF,
        uint256 usdcPrice // 8-decimal base
    ) internal pure returns (uint256) {
        // HF = (collateral * liqThreshold * 1e18) / (debt * 10000)
        // For HF_new = targetHF, debt_new = (collateral * liqThreshold * 1e18) / (targetHF * 10000)
        uint256 maxAllowedDebtBase =
            (totalCollateralBase * liqThreshold * 1e18) / (targetHF * 10_000);

        if (totalDebtBase <= maxAllowedDebtBase) return 0;
        uint256 deltaBase = totalDebtBase - maxAllowedDebtBase;

        // Convert base (8-dec, USD-pegged) → USDC (6-dec) via Aave oracle USDC price.
        // base = usdcAmount * usdcPrice / 10^USDCDecimals
        // usdcAmount = base * 10^USDCDecimals / usdcPrice
        uint256 repayUsdc = (deltaBase * 1e6) / usdcPrice;

        // Round up + tiny pad so we end strictly above targetHF, not exactly at it.
        return repayUsdc + 1;
    }
}
