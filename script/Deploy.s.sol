// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {Lifeguard} from "../src/Lifeguard.sol";
import {FlashRouter} from "../src/FlashRouter.sol";

/// @notice Deploys Lifeguard + FlashRouter to Sepolia using Aave V3 Sepolia addresses.
/// Aave V3 Sepolia (https://aave.com/docs/resources/addresses):
///   PoolAddressesProvider: 0x012bAC54348C0E635dCAc9D5FB99f06F24136C9A
///   USDC (Aave faucet):    0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8
/// Uniswap V3 SwapRouter02 on Sepolia: 0x3bFA4769FB09eefC5a80d6E87c3B9C650f7Ae48E
contract Deploy is Script {
    address constant ADDRESSES_PROVIDER = 0x012bAC54348C0E635dCAc9D5FB99f06F24136C9A;
    address constant USDC = 0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8;
    address constant SWAP_ROUTER = 0x3bFA4769FB09eefC5a80d6E87c3B9C650f7Ae48E;

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(pk);
        console2.log("Deployer:", deployer);

        vm.startBroadcast(pk);

        Lifeguard lg = new Lifeguard(ADDRESSES_PROVIDER, USDC, deployer);
        console2.log("Lifeguard:        ", address(lg));
        console2.log("LifeguardRegistry:", address(lg.REGISTRY()));

        FlashRouter router = new FlashRouter(ADDRESSES_PROVIDER, USDC, SWAP_ROUTER, address(lg));
        console2.log("FlashRouter:      ", address(router));

        lg.setFlashRouter(address(router));
        console2.log("FlashRouter wired into Lifeguard");

        vm.stopBroadcast();
    }
}
