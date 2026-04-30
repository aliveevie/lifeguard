// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPool, IPoolAddressesProvider} from "../../src/interfaces/IAaveV3.sol";
import {IAaveOracle} from "../../src/interfaces/IAaveOracle.sol";

/// @notice Minimal mock of Aave V3 needed for Lifeguard unit tests.
contract MockAavePool is IPool {
    struct UserData {
        uint256 totalCollateralBase;
        uint256 totalDebtBase;
        uint256 liquidationThreshold; // bps
    }

    mapping(address => UserData) public users;
    address public usdc;

    constructor(address _usdc) {
        usdc = _usdc;
    }

    function setUser(address u, uint256 collateralBase, uint256 debtBase, uint256 liqThresholdBps) external {
        users[u] = UserData(collateralBase, debtBase, liqThresholdBps);
    }

    function getUserAccountData(address user)
        external
        view
        override
        returns (
            uint256 totalCollateralBase,
            uint256 totalDebtBase,
            uint256 availableBorrowsBase,
            uint256 currentLiquidationThreshold,
            uint256 ltv,
            uint256 healthFactor
        )
    {
        UserData memory u = users[user];
        totalCollateralBase = u.totalCollateralBase;
        totalDebtBase = u.totalDebtBase;
        currentLiquidationThreshold = u.liquidationThreshold;
        if (u.totalDebtBase == 0) {
            healthFactor = type(uint256).max;
        } else {
            healthFactor = (u.totalCollateralBase * u.liquidationThreshold * 1e18)
                / (u.totalDebtBase * 10_000);
        }
        availableBorrowsBase = 0;
        ltv = u.liquidationThreshold;
    }

    function repay(address asset, uint256 amount, uint256, address onBehalfOf)
        external
        override
        returns (uint256)
    {
        require(asset == usdc, "mock: only USDC repay");
        IERC20(asset).transferFrom(msg.sender, address(this), amount);
        // base = USDC * 10^2 (8-dec base / 6-dec USDC, $1 peg)
        uint256 baseDelta = amount * 1e2;
        UserData storage u = users[onBehalfOf];
        if (baseDelta >= u.totalDebtBase) {
            u.totalDebtBase = 0;
        } else {
            u.totalDebtBase -= baseDelta;
        }
        return amount;
    }

    function supply(address, uint256, address, uint16) external pure override {
        revert("mock: not implemented");
    }

    function withdraw(address, uint256, address) external pure override returns (uint256) {
        revert("mock: not implemented");
    }

    function flashLoanSimple(address, address, uint256, bytes calldata, uint16) external pure override {
        revert("mock: not implemented");
    }
}

contract MockAaveOracle is IAaveOracle {
    mapping(address => uint256) public prices;

    function setPrice(address asset, uint256 price) external {
        prices[asset] = price;
    }

    function getAssetPrice(address asset) external view override returns (uint256) {
        return prices[asset];
    }

    function BASE_CURRENCY_UNIT() external pure override returns (uint256) {
        return 1e8;
    }
}

contract MockAddressesProvider is IPoolAddressesProvider {
    address public pool;
    address public oracle;

    constructor(address _pool, address _oracle) {
        pool = _pool;
        oracle = _oracle;
    }

    function getPool() external view override returns (address) {
        return pool;
    }

    function getPriceOracle() external view override returns (address) {
        return oracle;
    }
}
