// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Script} from "forge-std/Script.sol";
import {SmartAccountWrapper} from "../src/SmartAccountWrapper.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";

/// @notice Upgrade a beacon to the current implementation.
/// @dev SEC-1208-06: the decimals offset lives in proxy storage, so existing proxies keep offset 0 after this
///      upgrade and their share price is unchanged. Do not add a setter or reinitialiser that changes the offset of
///      a live vault: it would reprice existing shares and pending redeem requests.
///      The post-upgrade checks run in forge's simulation, so a failing check stops the script before broadcast.
contract Upgrade is Script {
    function run() public {
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address beacon = vm.envAddress("BEACON_ADDRESS");
        address wrapper = vm.envAddress("WRAPPER_ADDRESS");

        // State before the upgrade (these views exist on every deployed implementation)
        SmartAccountWrapper w = SmartAccountWrapper(wrapper);
        uint8 decimalsBefore = w.decimals();
        uint256 sharesPerUnitBefore = w.convertToShares(10 ** decimalsBefore);
        uint256 totalAssetsBefore = w.totalAssets();
        uint256 totalSupplyBefore = w.totalSupply();
        address smartAccountBefore = w.smartAccount();
        uint256 allocatedBefore = w.allocatedAssets();

        vm.startBroadcast(privateKey);
        UpgradeableBeacon(beacon).upgradeTo(address(new SmartAccountWrapper()));
        vm.stopBroadcast();

        // Sanity checks, evaluated in forge's local simulation before anything is broadcast.
        // They halt an upgrade that would change the storage layout (e.g. a logarithm.storage.* proxy)
        // or reprice the live vault.
        require(w.smartAccount() == smartAccountBefore, "smartAccount changed by upgrade (storage layout mismatch)");
        require(w.allocatedAssets() == allocatedBefore, "allocatedAssets changed by upgrade (storage layout mismatch)");
        require(w.totalAssets() == totalAssetsBefore, "totalAssets changed by upgrade");
        require(w.totalSupply() == totalSupplyBefore, "totalSupply changed by upgrade");
        require(w.decimals() == decimalsBefore, "decimals changed by upgrade");
        require(w.convertToShares(10 ** decimalsBefore) == sharesPerUnitBefore, "share price changed by upgrade");
    }
}
