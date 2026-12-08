// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Script, console} from "forge-std/Script.sol";
import {SmartAccountWrapper} from "../src/SmartAccountWrapper.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {UpgradeGuard} from "./utils/UpgradeGuard.sol";

/// @notice Upgrade a beacon to the current implementation.
///
/// !!! DO NOT UPGRADE THE ZSAWs BEACON 0x94062886D060E3a80aaB17951c6E087a153e8AE8 WITHOUT STORAGE MIGRATION !!!
/// Its proxy (ZSAWs wrapper 0xf3Cfe4f445a6d4C95e02F9A66eDCFABF9Ea5E7cd) stores state under `logarithm.storage.*`.
/// This repo's implementations read `zyfai.storage.*`, so the upgrade would make smartAccount, allocatedAssets and
/// the withdrawal ledger read zero. This script reverts for that beacon unless
/// ALLOW_ZSAWS_UPGRADE_WITH_STORAGE_MIGRATION=true is set, and it still aborts if the legacy state is stranded.
///
/// @dev SEC-1208-06: the decimals offset lives in proxy storage, so existing proxies keep offset 0 after this
///      upgrade and their share price is unchanged. Do not add a setter or reinitialiser that changes the offset of
///      a live vault: it would reprice existing shares and pending redeem requests.
///      Every check runs in forge's local simulation. A failed check stops the script before anything is broadcast.
///      Never run this script with --skip-simulation.
contract Upgrade is Script {
    struct VaultState {
        uint8 decimals;
        uint256 sharesPerUnit;
        uint256 totalAssets;
        uint256 totalSupply;
        address smartAccount;
        uint256 allocatedAssets;
        uint256 cumulativeRequested;
        uint256 cumulativeClaimed;
    }

    function run() public {
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address beacon = vm.envAddress("BEACON_ADDRESS");
        address wrapper = vm.envAddress("WRAPPER_ADDRESS");
        bool allowStorageMigration = vm.envOr("ALLOW_ZSAWS_UPGRADE_WITH_STORAGE_MIGRATION", false);

        if (beacon == UpgradeGuard.ZSAWS_BEACON_DO_NOT_UPGRADE) {
            console.log("!!! ZSAWs beacon: DO NOT UPGRADE WITHOUT STORAGE MIGRATION !!!");
        }
        UpgradeGuard.checkBeaconAllowed(beacon, allowStorageMigration);
        UpgradeGuard.checkLegacyNamespace(_readSlots(wrapper));

        VaultState memory before = _snapshot(wrapper);

        vm.startBroadcast(privateKey);
        UpgradeableBeacon(beacon).upgradeTo(address(new SmartAccountWrapper()));
        vm.stopBroadcast();

        // Post-upgrade checks (simulation only, before broadcast)
        UpgradeGuard.checkLegacyNamespace(_readSlots(wrapper));
        _requireUnchanged(before, _snapshot(wrapper));
    }

    function _readSlots(address wrapper) internal view returns (UpgradeGuard.StorageSlots memory s) {
        for (uint256 i; i < 2; i++) {
            s.zyfaiWrapper[i] = vm.load(wrapper, UpgradeGuard.offset(UpgradeGuard.ZYFAI_WRAPPER_SLOT, i));
            s.zyfaiVault[i] = vm.load(wrapper, UpgradeGuard.offset(UpgradeGuard.ZYFAI_VAULT_SLOT, i));
            s.legacyVault[i] = vm.load(wrapper, UpgradeGuard.offset(UpgradeGuard.LEGACY_VAULT_SLOT, i));
        }
        for (uint256 i; i < 3; i++) {
            s.legacyWrapper[i] = vm.load(wrapper, UpgradeGuard.offset(UpgradeGuard.LEGACY_WRAPPER_SLOT, i));
        }
    }

    function _snapshot(address wrapper) internal view returns (VaultState memory v) {
        SmartAccountWrapper w = SmartAccountWrapper(wrapper);
        v.decimals = w.decimals();
        v.sharesPerUnit = w.convertToShares(10 ** v.decimals);
        v.totalAssets = w.totalAssets();
        v.totalSupply = w.totalSupply();
        v.smartAccount = w.smartAccount();
        v.allocatedAssets = w.allocatedAssets();
        v.cumulativeRequested = w.cumulativeRequestedWithdrawalAssets();
        v.cumulativeClaimed = w.cumulativeClaimedAssets();
    }

    function _requireUnchanged(VaultState memory a, VaultState memory b) internal pure {
        require(b.smartAccount == a.smartAccount, "smartAccount changed by upgrade (storage layout mismatch)");
        require(b.allocatedAssets == a.allocatedAssets, "allocatedAssets changed by upgrade (storage layout mismatch)");
        require(b.cumulativeRequested == a.cumulativeRequested, "withdrawal ledger changed by upgrade");
        require(b.cumulativeClaimed == a.cumulativeClaimed, "withdrawal ledger changed by upgrade");
        require(b.totalAssets == a.totalAssets, "totalAssets changed by upgrade");
        require(b.totalSupply == a.totalSupply, "totalSupply changed by upgrade");
        require(b.decimals == a.decimals, "decimals changed by upgrade");
        require(b.sharesPerUnit == a.sharesPerUnit, "share price changed by upgrade");
    }
}
