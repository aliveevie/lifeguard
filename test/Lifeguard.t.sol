// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {Lifeguard} from "../src/Lifeguard.sol";
import {LifeguardRegistry} from "../src/LifeguardRegistry.sol";
import {MockAavePool, MockAaveOracle, MockAddressesProvider} from "./mocks/MockAave.sol";
import {MockUSDC} from "./mocks/MockUSDC.sol";

contract LifeguardTest is Test {
    Lifeguard lg;
    MockAavePool pool;
    MockAaveOracle oracle;
    MockAddressesProvider provider;
    MockUSDC usdc;

    address user = makeAddr("user");
    address keeper = makeAddr("keeper");
    address owner = makeAddr("owner");

    function setUp() public {
        usdc = new MockUSDC();
        pool = new MockAavePool(address(usdc));
        oracle = new MockAaveOracle();
        oracle.setPrice(address(usdc), 1e8); // $1.00 in 8-dec base
        provider = new MockAddressesProvider(address(pool), address(oracle));
        lg = new Lifeguard(address(provider), address(usdc), owner);

        // Seed the mock pool with USDC so repay() can pull
        usdc.mint(address(pool), 1_000_000e6);

        // User reserve setup
        usdc.mint(user, 100_000e6);
        vm.prank(user);
        usdc.approve(address(lg), type(uint256).max);
    }

    function _defaultConfig() internal pure returns (Lifeguard.RescueConfig memory) {
        return Lifeguard.RescueConfig({
            triggerHF: 1.10e18,
            targetHF: 1.20e18,
            maxTipBps: 50,
            mode: Lifeguard.RescueMode.RESERVE_ONLY,
            collateralAsset: address(0),
            active: true
        });
    }

    // ───────────────────────────── register ──

    function test_register_setsConfig() public {
        vm.prank(user);
        lg.register(_defaultConfig());
        (uint256 trig, uint256 tgt, uint256 tip, , , bool active) = lg.configs(user);
        assertEq(trig, 1.10e18);
        assertEq(tgt, 1.20e18);
        assertEq(tip, 50);
        assertTrue(active);
    }

    function test_register_revertsBelowMinTrigger() public {
        Lifeguard.RescueConfig memory c = _defaultConfig();
        c.triggerHF = 1.0e18;
        vm.prank(user);
        vm.expectRevert(Lifeguard.InvalidThresholds.selector);
        lg.register(c);
    }

    function test_register_revertsTargetNotAboveTrigger() public {
        Lifeguard.RescueConfig memory c = _defaultConfig();
        c.targetHF = 1.10e18;
        vm.prank(user);
        vm.expectRevert(Lifeguard.InvalidThresholds.selector);
        lg.register(c);
    }

    function test_register_revertsTargetAboveMax() public {
        Lifeguard.RescueConfig memory c = _defaultConfig();
        c.targetHF = 1.6e18;
        vm.prank(user);
        vm.expectRevert(Lifeguard.InvalidThresholds.selector);
        lg.register(c);
    }

    function test_register_revertsTipTooHigh() public {
        Lifeguard.RescueConfig memory c = _defaultConfig();
        c.maxTipBps = 300;
        vm.prank(user);
        vm.expectRevert(Lifeguard.TipTooHigh.selector);
        lg.register(c);
    }

    // ───────────────────────────── reserve ──

    function test_depositAndWithdrawReserve() public {
        vm.prank(user);
        lg.depositReserve(10_000e6);
        assertEq(lg.reserves(user), 10_000e6);

        vm.prank(user);
        lg.withdrawReserve(4_000e6);
        assertEq(lg.reserves(user), 6_000e6);
        assertEq(usdc.balanceOf(user), 100_000e6 - 6_000e6);
    }

    function test_withdraw_revertsOnInsufficient() public {
        vm.prank(user);
        lg.depositReserve(1_000e6);
        vm.prank(user);
        vm.expectRevert(Lifeguard.InsufficientReserve.selector);
        lg.withdrawReserve(1_001e6);
    }

    // ───────────────────────────── rescue: happy path ──

    function _arm() internal {
        vm.prank(user);
        lg.register(_defaultConfig());
        vm.prank(user);
        lg.depositReserve(50_000e6);

        // Position: $10,000 collateral (1e12 base), $8500 debt (8.5e11 base), 85% liq.
        // HF = (1e12 * 8500 * 1e18) / (8.5e11 * 10000) = 1.0e18
        pool.setUser(user, 1_000_000e8 / 100, 850_000e8 / 100, 8500);
        // Wait: collateralBase = $10,000 in 8-dec USD = 10000 * 1e8 = 1e12. ✔
        //        debtBase     = $8,500  * 1e8 = 8.5e11.
        // HF = (1e12 * 8500 * 1e18) / (8.5e11 * 10000) = 1e18 → triggers.
    }

    function test_rescue_restoresHealth() public {
        _arm();
        vm.roll(block.number + 100);

        vm.prank(keeper);
        lg.rescue(user);

        ( , , , , , uint256 hf) = pool.getUserAccountData(user);
        Lifeguard.RescueConfig memory cfg = _defaultConfig();
        assertGe(hf, cfg.targetHF, "post-rescue HF should reach target");

        // Keeper got tipped
        assertGt(usdc.balanceOf(keeper), 0);
        // Reserve still has funds
        assertGt(lg.reserves(user), 0);
        // lastRescue stamped
        assertEq(lg.lastRescue(user), block.number);
    }

    function test_rescue_revertsWhenHealthy() public {
        vm.prank(user);
        lg.register(_defaultConfig());
        vm.prank(user);
        lg.depositReserve(50_000e6);

        // Healthy position: HF >> trigger
        pool.setUser(user, 1e12, 1e10, 8500); // HF very high

        vm.expectRevert(Lifeguard.PositionHealthy.selector);
        vm.prank(keeper);
        lg.rescue(user);
    }

    function test_rescue_revertsInCooldown() public {
        _arm();
        vm.roll(block.number + 100);

        vm.prank(keeper);
        lg.rescue(user);

        // Re-bend HF below trigger immediately
        pool.setUser(user, 1e12, 8.5e11, 8500);

        vm.expectRevert(Lifeguard.CooldownNotElapsed.selector);
        vm.prank(keeper);
        lg.rescue(user);
    }

    function test_rescue_revertsInsufficientReserve() public {
        vm.prank(user);
        lg.register(_defaultConfig());
        vm.prank(user);
        lg.depositReserve(10e6); // tiny reserve
        pool.setUser(user, 1e12, 8.5e11, 8500);
        vm.roll(block.number + 100);

        vm.expectRevert(Lifeguard.InsufficientReserve.selector);
        vm.prank(keeper);
        lg.rescue(user);
    }

    function test_rescue_revertsNotActive() public {
        vm.expectRevert(Lifeguard.NotActive.selector);
        vm.prank(keeper);
        lg.rescue(user);
    }

    function test_rescue_tipCappedByBps() public {
        _arm();
        vm.roll(block.number + 100);

        uint256 repayPreview = lg.previewRepayAmount(user);
        uint256 expectedMaxTip = (repayPreview * 50) / 10_000;

        vm.prank(keeper);
        lg.rescue(user);

        assertLe(usdc.balanceOf(keeper), expectedMaxTip);
    }

    // ───────────────────────────── hysteresis ──

    function test_hysteresis_secondRescueAfterCooldown() public {
        _arm();
        vm.roll(block.number + 100);

        vm.prank(keeper);
        lg.rescue(user);

        // Re-stress the position
        pool.setUser(user, 1e12, 8.5e11, 8500);

        // After cooldown, second rescue must succeed.
        vm.roll(block.number + lg.COOLDOWN_BLOCKS() + 1);
        vm.prank(keeper);
        lg.rescue(user);
    }

    function test_deactivate_blocksRescue() public {
        _arm();
        vm.prank(user);
        lg.deactivate();
        vm.roll(block.number + 100);
        vm.expectRevert(Lifeguard.NotActive.selector);
        vm.prank(keeper);
        lg.rescue(user);
    }

    // ───────────────────────────── invariant-style ──

    /// @notice Reserve only ever decreases via withdrawReserve OR a successful HF-improving rescue.
    function test_reserveMonotonicityAfterRescue() public {
        _arm();
        uint256 reserveBefore = lg.reserves(user);
        ( , , , , , uint256 hfBefore) = pool.getUserAccountData(user);

        vm.roll(block.number + 100);
        vm.prank(keeper);
        lg.rescue(user);

        uint256 reserveAfter = lg.reserves(user);
        ( , , , , , uint256 hfAfter) = pool.getUserAccountData(user);
        assertLt(reserveAfter, reserveBefore, "reserve should decrease on rescue");
        assertGt(hfAfter, hfBefore, "HF should strictly improve");
    }
}
