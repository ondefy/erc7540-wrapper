// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {UpgradeGuard} from "../script/utils/UpgradeGuard.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {SmartAccountWrapper} from "../src/SmartAccountWrapper.sol";

contract UpgradeGuardTest is Test {
    address internal constant MSAW_WRAPPER = 0x29D6fbe61Ea5B41697a285E8EF5dE6f2f9e6bD94;
    address internal constant MSAW_BEACON = 0x57bf1d0513490383d6832522720236903D464abF;
    address internal constant ZSAWS_WRAPPER = 0xf3Cfe4f445a6d4C95e02F9A66eDCFABF9Ea5E7cd;

    function test_beaconDenylist_revertsWithoutFlag() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                UpgradeGuard.UpgradeGuard__DoNotUpgradeWithoutStorageMigration.selector,
                UpgradeGuard.ZSAWS_BEACON_DO_NOT_UPGRADE
            )
        );
        this.externalCheckBeacon(UpgradeGuard.ZSAWS_BEACON_DO_NOT_UPGRADE, false);
    }

    function test_beaconDenylist_flagLiftsDenylistOnly() public view {
        UpgradeGuard.checkBeaconAllowed(UpgradeGuard.ZSAWS_BEACON_DO_NOT_UPGRADE, true);
        UpgradeGuard.checkBeaconAllowed(MSAW_BEACON, false);
    }

    function externalCheckBeacon(address beacon, bool flag) external pure {
        UpgradeGuard.checkBeaconAllowed(beacon, flag);
    }

    function externalCheckLegacy(UpgradeGuard.StorageSlots memory s) external pure {
        UpgradeGuard.checkLegacyNamespace(s);
    }

    function test_legacyNamespace_strandedStateReverts() public {
        UpgradeGuard.StorageSlots memory s;
        s.legacyWrapper[2] = bytes32(uint256(531_113_582_029)); // legacy allocatedAssets
        vm.expectRevert(
            abi.encodeWithSelector(
                UpgradeGuard.UpgradeGuard__LegacyNamespaceHoldsState.selector,
                UpgradeGuard.LEGACY_WRAPPER_SLOT,
                UpgradeGuard.ZYFAI_WRAPPER_SLOT
            )
        );
        this.externalCheckLegacy(s);

        UpgradeGuard.StorageSlots memory v;
        v.legacyVault[0] = bytes32(uint256(1));
        vm.expectRevert(
            abi.encodeWithSelector(
                UpgradeGuard.UpgradeGuard__LegacyNamespaceHoldsState.selector,
                UpgradeGuard.LEGACY_VAULT_SLOT,
                UpgradeGuard.ZYFAI_VAULT_SLOT
            )
        );
        this.externalCheckLegacy(v);
    }

    function test_legacyNamespace_migratedOrEmptyPasses() public pure {
        UpgradeGuard.StorageSlots memory s;
        UpgradeGuard.checkLegacyNamespace(s); // both empty
        s.legacyWrapper[1] = bytes32(uint256(uint160(address(0xBEEF))));
        s.zyfaiWrapper[0] = bytes32(uint256(uint160(address(0xBEEF)))); // copied by a migration
        s.legacyVault[1] = bytes32(uint256(5));
        s.zyfaiVault[1] = bytes32(uint256(5));
        UpgradeGuard.checkLegacyNamespace(s);
    }

    /// @dev Reads the guard's slots from a live proxy, as Upgrade.s.sol does with vm.load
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

    function _forkBase() internal returns (bool) {
        string memory rpc = vm.envOr("BASE_RPC_URL", string(""));
        if (bytes(rpc).length == 0) return false;
        vm.createSelectFork(rpc);
        return true;
    }

    /// @notice Fork: the live ZSAWs proxy has stranded legacy state, so the guard aborts (flag or not)
    function test_fork_zsawsLiveSlots_abort() public {
        if (!_forkBase()) vm.skip(true);
        UpgradeGuard.StorageSlots memory s = _readSlots(ZSAWS_WRAPPER);
        assertTrue(uint256(s.legacyWrapper[2]) > 0, "legacy allocatedAssets empty");
        assertEq(uint256(s.zyfaiWrapper[1]), 0, "new allocatedAssets not empty");
        vm.expectRevert(
            abi.encodeWithSelector(
                UpgradeGuard.UpgradeGuard__LegacyNamespaceHoldsState.selector,
                UpgradeGuard.LEGACY_WRAPPER_SLOT,
                UpgradeGuard.ZYFAI_WRAPPER_SLOT
            )
        );
        this.externalCheckLegacy(s);

        // After a simulated beacon upgrade the legacy slots still hold the state, so the post-upgrade check aborts too
        UpgradeableBeacon b = UpgradeableBeacon(UpgradeGuard.ZSAWS_BEACON_DO_NOT_UPGRADE);
        address beaconOwner = b.owner();
        address newImpl = address(new SmartAccountWrapper());
        vm.prank(beaconOwner);
        b.upgradeTo(newImpl);
        vm.expectRevert();
        this.externalCheckLegacy(_readSlots(ZSAWS_WRAPPER));
    }

    /// @notice Fork: the live MSAW proxy passes the guard before and after a simulated upgrade
    function test_fork_msawLiveSlots_pass() public {
        if (!_forkBase()) vm.skip(true);
        UpgradeGuard.checkBeaconAllowed(MSAW_BEACON, false);
        UpgradeGuard.checkLegacyNamespace(_readSlots(MSAW_WRAPPER));

        UpgradeableBeacon b = UpgradeableBeacon(MSAW_BEACON);
        address beaconOwner = b.owner();
        address newImpl = address(new SmartAccountWrapper());
        vm.prank(beaconOwner);
        b.upgradeTo(newImpl);
        UpgradeGuard.checkLegacyNamespace(_readSlots(MSAW_WRAPPER));
    }
}
