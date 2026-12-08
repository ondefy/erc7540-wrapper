// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {SmartAccountProxy} from "../../src/SmartAccountProxy.sol";
import {SmartAccountWrapper} from "../../src/SmartAccountWrapper.sol";
import {CREATE3} from "solady/utils/CREATE3.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

library DeployHelper {
    struct DeployParams {
        address owner;
        address smartAccount;
        address underlyingToken;
        string name;
        string symbol;
        bytes32 salt;
        // ERC-4626 virtual-share offset fixed at initialisation (SEC-1208-06). Use a non-zero value for new vaults.
        uint8 decimalsOffset;
        // Optional dead-shares seed: assets deposited by the deployer, shares minted to DEAD_SHARES_RECEIVER.
        // 0 skips seeding. The deployer must hold `seedAssets` of the underlying token.
        uint256 seedAssets;
    }

    /// @notice Receiver of the seed deposit shares. Nobody controls it, so the seed shares can never be redeemed.
    address internal constant DEAD_SHARES_RECEIVER = 0x000000000000000000000000000000000000dEaD;

    struct DeployResult {
        address implementation;
        address beacon;
        address wrapper;
    }

    /// @notice Deploy implementation, beacon, and wrapper in one transaction using CREATE3
    /// @dev Deterministic addresses across all EVMs with the same salt
    function deployAll(DeployParams memory params) internal returns (DeployResult memory result) {
        // Deploy implementation via CREATE3
        bytes32 implSalt = keccak256(abi.encodePacked(params.salt, "implementation"));
        result.implementation = CREATE3.deployDeterministic(type(SmartAccountWrapper).creationCode, implSalt);

        // Deploy beacon via CREATE3
        bytes32 beaconSalt = keccak256(abi.encodePacked(params.salt, "beacon"));
        result.beacon = CREATE3.deployDeterministic(
            abi.encodePacked(type(UpgradeableBeacon).creationCode, abi.encode(result.implementation, params.owner)),
            beaconSalt
        );

        // Deploy wrapper proxy via CREATE3
        bytes32 wrapperSalt = keccak256(abi.encodePacked(params.salt, "wrapper"));
        bytes memory initData = abi.encodeWithSelector(
            SmartAccountWrapper.initialize.selector,
            params.owner,
            params.smartAccount,
            params.underlyingToken,
            params.name,
            params.symbol,
            params.decimalsOffset
        );
        result.wrapper = CREATE3.deployDeterministic(
            abi.encodePacked(type(SmartAccountProxy).creationCode, abi.encode(result.beacon, initData)), wrapperSalt
        );

        // Verify deployment
        _verifyDeployment(result, params);

        // Seed dead shares so the vault is never empty (SEC-1208-06 defence in depth)
        if (params.seedAssets > 0) {
            seedDeadShares(SmartAccountWrapper(result.wrapper), params.seedAssets);
        }
    }

    /// @notice Deposit `assets` from the caller and mint the shares to DEAD_SHARES_RECEIVER
    /// @dev The deposit is forwarded to the smart account like any other deposit, so it stays in allocatedAssets.
    function seedDeadShares(SmartAccountWrapper wrapper, uint256 assets) internal returns (uint256 shares) {
        IERC20 token = IERC20(wrapper.asset());
        require(token.approve(address(wrapper), assets), "Seed approve failed");
        shares = wrapper.deposit(assets, DEAD_SHARES_RECEIVER);
        require(shares > 0, "Seed minted no shares");
        require(wrapper.balanceOf(DEAD_SHARES_RECEIVER) >= shares, "Seed shares not minted");
    }

    /// @notice Predict addresses before deployment
    /// @param salt The CREATE3 salt
    /// @param deployer The address that will deploy (msg.sender during broadcast)
    function predictAddresses(bytes32 salt, address deployer) internal pure returns (DeployResult memory result) {
        result.implementation =
            CREATE3.predictDeterministicAddress(keccak256(abi.encodePacked(salt, "implementation")), deployer);
        result.beacon = CREATE3.predictDeterministicAddress(keccak256(abi.encodePacked(salt, "beacon")), deployer);
        result.wrapper = CREATE3.predictDeterministicAddress(keccak256(abi.encodePacked(salt, "wrapper")), deployer);
    }

    function _verifyDeployment(DeployResult memory result, DeployParams memory params) private view {
        UpgradeableBeacon beacon = UpgradeableBeacon(result.beacon);
        require(beacon.implementation() == result.implementation, "Beacon impl mismatch");
        require(beacon.owner() == params.owner, "Beacon owner mismatch");

        SmartAccountWrapper wrapper = SmartAccountWrapper(result.wrapper);
        require(wrapper.owner() == params.owner, "Wrapper owner mismatch");
        require(wrapper.smartAccount() == params.smartAccount, "Wrapper smartAccount mismatch");
        require(wrapper.asset() == params.underlyingToken, "Wrapper asset mismatch");
        require(wrapper.decimalsOffset() == params.decimalsOffset, "Wrapper decimalsOffset mismatch");
    }

    // ============ Legacy functions (kept for backward compatibility) ============

    function deployBeacon(address implementation, address owner) internal returns (address) {
        UpgradeableBeacon beacon = new UpgradeableBeacon(implementation, owner);
        require(beacon.implementation() == implementation, "Beacon implementation is not the expected implementation");
        require(beacon.owner() == owner, "Beacon owner is not the expected owner");
        return address(beacon);
    }

    function deploySmartAccountWrapper(
        address beacon,
        address owner_,
        address smartAccount_,
        address underlyingToken_,
        string memory name_,
        string memory symbol_,
        uint8 decimalsOffset_
    ) internal returns (SmartAccountWrapper) {
        SmartAccountProxy proxy = new SmartAccountProxy(
            beacon,
            abi.encodeWithSelector(
                SmartAccountWrapper.initialize.selector,
                owner_,
                smartAccount_,
                underlyingToken_,
                name_,
                symbol_,
                decimalsOffset_
            )
        );
        SmartAccountWrapper wrapper = SmartAccountWrapper(address(proxy));
        require(wrapper.owner() == owner_, "SmartAccountWrapper owner is not the expected owner");
        require(
            wrapper.smartAccount() == smartAccount_, "SmartAccountWrapper smartAccount is not the expected smartAccount"
        );
        require(
            wrapper.asset() == underlyingToken_,
            "SmartAccountWrapper underlyingToken is not the expected underlyingToken"
        );
        require(
            keccak256(abi.encodePacked(wrapper.name())) == keccak256(abi.encodePacked(name_)),
            "SmartAccountWrapper name is not the expected name"
        );
        require(
            keccak256(abi.encodePacked(wrapper.symbol())) == keccak256(abi.encodePacked(symbol_)),
            "SmartAccountWrapper symbol is not the expected symbol"
        );
        require(wrapper.decimalsOffset() == decimalsOffset_, "SmartAccountWrapper decimalsOffset mismatch");
        return wrapper;
    }
}
