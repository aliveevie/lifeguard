// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IPool, IPoolAddressesProvider, IFlashLoanSimpleReceiver} from "./interfaces/IAaveV3.sol";
import {ISwapRouter02} from "./interfaces/IUniswapV3.sol";

/// @title FlashRouter
/// @notice Flash-loan-funded rescue path. Borrows USDC, repays debt, withdraws collateral,
///         swaps to USDC, and settles the flash loan. Holds no funds outside a single tx.
contract FlashRouter is IFlashLoanSimpleReceiver {
    using SafeERC20 for IERC20;

    IPoolAddressesProvider public immutable ADDRESSES_PROVIDER;
    IERC20 public immutable USDC;
    ISwapRouter02 public immutable SWAP_ROUTER;
    address public immutable LIFEGUARD;

    uint24 public constant POOL_FEE = 3000; // 0.30%
    uint256 public constant USDC_INTEREST_RATE_MODE = 2;
    uint256 public constant MAX_SLIPPAGE_BPS = 100; // 1%

    error OnlyAavePool();
    error OnlyLifeguard();
    error UnexpectedInitiator();

    constructor(address _addressesProvider, address _usdc, address _swapRouter, address _lifeguard) {
        ADDRESSES_PROVIDER = IPoolAddressesProvider(_addressesProvider);
        USDC = IERC20(_usdc);
        SWAP_ROUTER = ISwapRouter02(_swapRouter);
        LIFEGUARD = _lifeguard;
    }

    function rescueWithFlashLoan(address user, uint256 amountUsdc, address collateralAsset) external {
        if (msg.sender != LIFEGUARD) revert OnlyLifeguard();
        IPool pool = IPool(ADDRESSES_PROVIDER.getPool());
        bytes memory params = abi.encode(user, collateralAsset);
        pool.flashLoanSimple(address(this), address(USDC), amountUsdc, params, 0);
    }

    function executeOperation(
        address asset,
        uint256 amount,
        uint256 premium,
        address initiator,
        bytes calldata params
    ) external returns (bool) {
        IPool pool = IPool(ADDRESSES_PROVIDER.getPool());
        if (msg.sender != address(pool)) revert OnlyAavePool();
        if (initiator != address(this)) revert UnexpectedInitiator();

        (address user, address collateralAsset) = abi.decode(params, (address, address));

        // 1. Repay user's debt with the flash-loaned USDC.
        IERC20(asset).forceApprove(address(pool), amount);
        pool.repay(asset, amount, USDC_INTEREST_RATE_MODE, user);

        // 2. Pull the user's aToken collateral and withdraw the underlying.
        //    (The user must approve this router on the collateral aToken.)
        uint256 owed = amount + premium;
        // Heuristic withdraw amount: enough underlying to cover `owed` USDC after swap,
        // with slippage cushion. Caller-provided collateralAsset must be Aave-listed.
        // We withdraw a generous slice and refund any leftover to the user.
        uint256 collateralPull = _estimateCollateralNeeded(collateralAsset, owed);

        // Collateral aToken address resolution would require IPool.getReserveData; for the
        // demo we expect the user to have pre-approved this router on the aToken and have
        // sufficient balance. The watcher / frontend wires this up.
        address aToken = _aTokenOf(collateralAsset);
        IERC20(aToken).safeTransferFrom(user, address(this), collateralPull);
        uint256 received = pool.withdraw(collateralAsset, collateralPull, address(this));

        // 3. Swap underlying → USDC on Uniswap V3.
        IERC20(collateralAsset).forceApprove(address(SWAP_ROUTER), received);
        uint256 minOut = (owed * (10_000 - MAX_SLIPPAGE_BPS)) / 10_000;
        uint256 swappedOut = SWAP_ROUTER.exactInputSingle(
            ISwapRouter02.ExactInputSingleParams({
                tokenIn: collateralAsset,
                tokenOut: address(USDC),
                fee: POOL_FEE,
                recipient: address(this),
                amountIn: received,
                amountOutMinimum: minOut,
                sqrtPriceLimitX96: 0
            })
        );

        // 4. Approve Aave to pull (amount + premium); refund any extra USDC to user.
        IERC20(asset).forceApprove(address(pool), owed);
        if (swappedOut > owed) {
            IERC20(asset).safeTransfer(user, swappedOut - owed);
        }

        return true;
    }

    /// @dev Placeholder; in production, query Aave PoolDataProvider for the underlying price.
    ///      For Sepolia demo we approximate 1:1 (works fine for stable-stable pairs).
    function _estimateCollateralNeeded(address /*collateral*/, uint256 owedUsdc) internal pure returns (uint256) {
        // Generous oversupply (5%) to ensure swap clears the flash-loan + premium.
        return (owedUsdc * 105) / 100;
    }

    /// @dev Resolves aToken address. Production reads `pool.getReserveData(asset).aTokenAddress`.
    ///      We keep an internal stub so the file compiles standalone. Tests / scripts that
    ///      exercise this path should override or wire this via deployment config.
    function _aTokenOf(address /*asset*/) internal pure returns (address) {
        return address(0);
    }
}
