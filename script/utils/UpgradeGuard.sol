// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @title UpgradeGuard
/// @notice Storage-layout and share-price checks for SmartAccountWrapper beacon upgrades (SEC-1208-06).
/// @dev Implementations from this repo keep `smartAccount`, `allocatedAssets` and the withdrawal ledger under the
///      `zyfai.storage.*` ERC-7201 namespaces. The older implementation still live behind the ZSAWs beacon
///      (Base 0x94062886D060E3a80aaB17951c6E087a153e8AE8) keeps the same state under `logarithm.storage.*`.
///      Upgrading that proxy to this repo's code makes it read empty slots: smartAccount, allocatedAssets and the
///      withdrawal ledger all read zero. The checks below abort when the legacy namespace holds state that the new
///      namespace does not. Slot values are read by the caller (a forge script uses `vm.load`).
library UpgradeGuard {
    /// @notice Base beacon of the ZSAWs wrapper 0xf3Cfe4f445a6d4C95e02F9A66eDCFABF9Ea5E7cd
    /// @dev DO NOT UPGRADE WITHOUT STORAGE MIGRATION.
    address internal constant ZSAWS_BEACON_DO_NOT_UPGRADE = 0x94062886D060E3a80aaB17951c6E087a153e8AE8;

    // keccak256(abi.encode(uint256(keccak256("zyfai.storage.SmartAccountWrapper")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant ZYFAI_WRAPPER_SLOT = 0x0b4df025537faa360009ab68a91bc7272fab48607bc6e74d5be7ac40332a8400;
    // keccak256(abi.encode(uint256(keccak256("zyfai.storage.SemiAsyncRedeemVault")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant ZYFAI_VAULT_SLOT = 0x642da26731cbaa7c1ced9fb3fed6b9b3be5b80a69e65cdafcc9f925523464f00;
    // keccak256(abi.encode(uint256(keccak256("logarithm.storage.SmartAccountWrapper")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant LEGACY_WRAPPER_SLOT = 0xcfc188390308ae37c9102e39d07641d78666b137b7f5472bfeb4334592925300;
    // keccak256(abi.encode(uint256(keccak256("logarithm.storage.SemiAsyncRedeemVault")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant LEGACY_VAULT_SLOT = 0x0c9c14a36e226d0a9f80ba48176ee448a64ee896f7fda99c4ab51d9d0f9abd00;

    error UpgradeGuard__DoNotUpgradeWithoutStorageMigration(address beacon);
    error UpgradeGuard__LegacyNamespaceHoldsState(bytes32 legacySlot, bytes32 newSlot);

    /// @dev Slot offsets inside the namespaces:
    ///      zyfai.storage.SmartAccountWrapper:     +0 smartAccount, +1 allocatedAssets, +2 decimalsOffset
    ///      logarithm.storage.SmartAccountWrapper: +0 operator, +1 smartAccount, +2 allocatedAssets
    ///      *.storage.SemiAsyncRedeemVault:        +0 cumulativeRequestedWithdrawalAssets, +1 cumulativeClaimedAssets
    struct StorageSlots {
        bytes32[2] zyfaiWrapper;
        bytes32[3] legacyWrapper;
        bytes32[2] zyfaiVault;
        bytes32[2] legacyVault;
    }

    function offset(bytes32 base, uint256 i) internal pure returns (bytes32) {
        return bytes32(uint256(base) + i);
    }

    /// @notice Abort if `beacon` is the ZSAWs beacon, unless the operator set the explicit migration flag
    function checkBeaconAllowed(address beacon, bool allowStorageMigration) internal pure {
        if (beacon == ZSAWS_BEACON_DO_NOT_UPGRADE && !allowStorageMigration) {
            revert UpgradeGuard__DoNotUpgradeWithoutStorageMigration(beacon);
        }
    }

    /// @notice Abort if the legacy `logarithm.storage.*` namespace holds state while the matching field in the new
    ///         `zyfai.storage.*` namespace is zero
    function checkLegacyNamespace(StorageSlots memory s) internal pure {
        _requireNotStranded(s.legacyWrapper[1], s.zyfaiWrapper[0], LEGACY_WRAPPER_SLOT, ZYFAI_WRAPPER_SLOT);
        _requireNotStranded(s.legacyWrapper[2], s.zyfaiWrapper[1], LEGACY_WRAPPER_SLOT, ZYFAI_WRAPPER_SLOT);
        _requireNotStranded(s.legacyVault[0], s.zyfaiVault[0], LEGACY_VAULT_SLOT, ZYFAI_VAULT_SLOT);
        _requireNotStranded(s.legacyVault[1], s.zyfaiVault[1], LEGACY_VAULT_SLOT, ZYFAI_VAULT_SLOT);
    }

    function _requireNotStranded(bytes32 legacyValue, bytes32 newValue, bytes32 legacyBase, bytes32 newBase)
        private
        pure
    {
        if (legacyValue != bytes32(0) && newValue == bytes32(0)) {
            revert UpgradeGuard__LegacyNamespaceHoldsState(legacyBase, newBase);
        }
    }
}
