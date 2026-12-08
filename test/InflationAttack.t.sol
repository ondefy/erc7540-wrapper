// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";

import {DeployHelper} from "../script/utils/DeployHelper.sol";
import {SmartAccountWrapper} from "../src/SmartAccountWrapper.sol";
import {SmartAccountProxy} from "../src/SmartAccountProxy.sol";

/// @notice 6-decimal token, like USDC
contract MockUSDC is ERC20Mock {
    function decimals() public pure override returns (uint8) {
        return 6;
    }
}

/// @notice SEC-1208-06: first-depositor (donation / inflation) attack on an empty vault
contract InflationAttackTest is Test {
    uint8 internal constant OFFSET = 6; // DeployAll default
    uint256 internal constant USDC = 1e6;

    MockUSDC internal asset;
    address internal beacon;
    address internal smartAccount = makeAddr("smartAccount");
    address internal attacker = makeAddr("attacker");
    address internal victim = makeAddr("victim");

    function setUp() public {
        asset = new MockUSDC();
        beacon = DeployHelper.deployBeacon(address(new SmartAccountWrapper()), address(this));
    }

    function _deploy(uint8 offset) internal returns (SmartAccountWrapper) {
        return DeployHelper.deploySmartAccountWrapper(
            beacon, address(this), smartAccount, address(asset), "Wrapper", "W", offset
        );
    }

    /// @dev Classic attack: mint 1 wei of shares, donate straight to the vault, then let the victim deposit.
    function _attack(SmartAccountWrapper vault, uint256 donation, uint256 victimDeposit)
        internal
        returns (uint256 victimShares, uint256 attackerShares)
    {
        asset.mint(attacker, donation + 1);
        vm.startPrank(attacker);
        asset.approve(address(vault), 1);
        attackerShares = vault.deposit(1, attacker);
        asset.transfer(address(vault), donation); // donation inflates totalAssets via balanceOf(this)
        vm.stopPrank();

        asset.mint(victim, victimDeposit);
        vm.startPrank(victim);
        asset.approve(address(vault), victimDeposit);
        victimShares = vault.deposit(victimDeposit, victim);
        vm.stopPrank();
    }

    /// @notice Baseline: offset 0 (the pre-fix default) lets an attacker wipe out a deposit below half the donation
    function test_offsetZero_victimLosesDeposit() public {
        SmartAccountWrapper vault = _deploy(0);
        (uint256 victimShares,) = _attack(vault, 20_000 * USDC, 9_999 * USDC);
        assertEq(victimShares, 0, "victim minted shares");
        assertEq(vault.convertToAssets(vault.balanceOf(victim)), 0, "victim keeps value");
    }

    /// @notice With the offset, the same attack leaves the victim with practically their whole deposit
    function test_offset_victimNotMateriallyHarmed() public {
        SmartAccountWrapper vault = _deploy(OFFSET);
        assertEq(vault.decimals(), 6 + OFFSET);
        assertEq(vault.decimalsOffset(), OFFSET);

        uint256 donation = 20_000 * USDC;
        uint256 victimDeposit = 9_999 * USDC;
        (uint256 victimShares, uint256 attackerShares) = _attack(vault, donation, victimDeposit);

        uint256 victimValue = vault.convertToAssets(victimShares);
        // Loss bounded to 0.01% of the deposit (observed: well below that)
        assertGe(victimValue, victimDeposit - victimDeposit / 10_000, "victim materially harmed");

        // The attack is pure loss for the attacker: the virtual shares absorb about half of the donation,
        // roughly 10 ** OFFSET times what the victim lost to rounding
        uint256 attackerValue = vault.convertToAssets(attackerShares);
        uint256 attackerLoss = donation + 1 - attackerValue;
        uint256 victimLoss = victimDeposit - victimValue;
        assertGt(attackerLoss, donation / 3, "attacker loss too small");
        assertGe(attackerLoss, victimLoss * 10 ** OFFSET / 10, "attacker loss not >> victim loss");
    }

    /// @notice Fuzz: for any donation, the victim loses at most a tiny fraction and the attack is never profitable
    function testFuzz_offset_donationAttackUnprofitable(uint256 donation, uint256 victimDeposit) public {
        donation = bound(donation, 1, 100_000_000 * USDC);
        victimDeposit = bound(victimDeposit, USDC, 10_000_000 * USDC);
        SmartAccountWrapper vault = _deploy(OFFSET);

        (uint256 victimShares, uint256 attackerShares) = _attack(vault, donation, victimDeposit);
        uint256 victimValue = vault.convertToAssets(victimShares);
        uint256 victimLoss = victimDeposit > victimValue ? victimDeposit - victimValue : 0;

        // Victim loses at most ~1e-6 of their deposit relative to the donation size, plus rounding
        assertLe(victimLoss, donation / 10 ** OFFSET + 2, "victim loss above bound");

        // Attacker spent donation + 1 and can redeem at most attackerValue: never a profit
        uint256 attackerValue = vault.convertToAssets(attackerShares);
        assertLe(attackerValue, donation + 1, "attack profitable");
    }

    /// @notice Defence in depth: a seeded dead-shares deposit means the vault is never empty
    function test_seededVault_victimNotHarmed() public {
        SmartAccountWrapper vault = _deploy(OFFSET);
        uint256 seed = 1 * USDC;
        asset.mint(address(this), seed);
        uint256 deadShares = DeployHelper.seedDeadShares(vault, seed);
        assertEq(vault.balanceOf(DeployHelper.DEAD_SHARES_RECEIVER), deadShares);
        assertEq(asset.balanceOf(smartAccount), seed, "seed not forwarded to smart account");

        uint256 donation = 100_000 * USDC;
        uint256 victimDeposit = 1_000 * USDC;
        (uint256 victimShares,) = _attack(vault, donation, victimDeposit);
        assertGe(vault.convertToAssets(victimShares), victimDeposit - victimDeposit / 10_000);
    }

    /// @notice The production deployment path (DeployAll) sets the offset and seeds dead shares in one flow
    function test_deployAll_setsOffsetAndSeeds() public {
        uint256 seed = 1 * USDC;
        asset.mint(address(this), seed);
        DeployHelper.DeployResult memory r = DeployHelper.deployAll(
            DeployHelper.DeployParams({
                owner: address(this),
                smartAccount: smartAccount,
                underlyingToken: address(asset),
                name: "Wrapper",
                symbol: "W",
                salt: keccak256("SEC-1208-06"),
                decimalsOffset: OFFSET,
                seedAssets: seed
            })
        );
        SmartAccountWrapper vault = SmartAccountWrapper(r.wrapper);
        assertEq(vault.decimalsOffset(), OFFSET);
        assertGt(vault.balanceOf(DeployHelper.DEAD_SHARES_RECEIVER), 0);
        assertEq(vault.totalSupply(), vault.balanceOf(DeployHelper.DEAD_SHARES_RECEIVER));
        assertEq(vault.allocatedAssets(), seed);

        (uint256 victimShares,) = _attack(vault, 50_000 * USDC, 500 * USDC);
        assertGe(vault.convertToAssets(victimShares), 500 * USDC - 500 * USDC / 10_000);
    }

    /// @notice The offset is fixed at initialisation and capped
    function test_initialize_offsetTooHighReverts() public {
        bytes memory initData = abi.encodeCall(
            SmartAccountWrapper.initialize, (address(this), smartAccount, address(asset), "Wrapper", "W", uint8(13))
        );
        vm.expectRevert(abi.encodeWithSelector(SmartAccountWrapper.SA__DecimalsOffsetTooHigh.selector, uint8(13)));
        new SmartAccountProxy(beacon, initData);
    }

    function test_offsetCannotBeChangedAfterInit() public {
        SmartAccountWrapper vault = _deploy(OFFSET);
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        vault.initialize(address(this), smartAccount, address(asset), "Wrapper", "W", 0);
        assertEq(vault.decimalsOffset(), OFFSET);
    }

    /// @notice Upgrading a live offset-0 vault keeps its share price: the offset lives in proxy storage
    function test_upgrade_keepsExistingVaultPrice() public {
        SmartAccountWrapper vault = _deploy(0);
        asset.mint(victim, 1_000 * USDC);
        vm.startPrank(victim);
        asset.approve(address(vault), 1_000 * USDC);
        vault.deposit(1_000 * USDC, victim);
        vm.stopPrank();
        vm.prank(smartAccount);
        vault.transmitAllocatedAssets(1_050 * USDC); // some yield

        uint256 priceBefore = vault.convertToShares(USDC);
        uint8 decimalsBefore = vault.decimals();
        UpgradeableBeacon(beacon).upgradeTo(address(new SmartAccountWrapper()));
        assertEq(vault.decimalsOffset(), 0);
        assertEq(vault.decimals(), decimalsBefore);
        assertEq(vault.convertToShares(USDC), priceBefore);
    }

    // Live Base deployments observed on 2026-12-08 (read-only checks, see PR description)
    address internal constant LIVE_WRAPPER_MSAW = 0x29D6fbe61Ea5B41697a285E8EF5dE6f2f9e6bD94; // zyfai.storage layout
    address internal constant LIVE_BEACON_MSAW = 0x57bf1d0513490383d6832522720236903D464abF;
    address internal constant LIVE_WRAPPER_ZSAWS = 0xf3Cfe4f445a6d4C95e02F9A66eDCFABF9Ea5E7cd; // logarithm.storage layout
    address internal constant LIVE_BEACON_ZSAWS = 0x94062886D060E3a80aaB17951c6E087a153e8AE8;

    function _forkBase() internal returns (bool) {
        string memory rpc = vm.envOr("BASE_RPC_URL", string(""));
        if (bytes(rpc).length == 0) return false;
        vm.createSelectFork(rpc);
        return true;
    }

    function _simulateUpgrade(address beaconAddr) internal {
        UpgradeableBeacon b = UpgradeableBeacon(beaconAddr);
        address beaconOwner = b.owner();
        address newImpl = address(new SmartAccountWrapper());
        vm.prank(beaconOwner);
        b.upgradeTo(newImpl);
    }

    /// @notice Fork: upgrading the live MSAW beacon to this implementation keeps offset 0 and the share price.
    ///         Local simulation only, nothing is broadcast. Skips without BASE_RPC_URL.
    function test_fork_upgradeLiveMsawWrapper_keepsPrice() public {
        if (!_forkBase()) vm.skip(true);
        SmartAccountWrapper w = SmartAccountWrapper(LIVE_WRAPPER_MSAW);
        uint8 decimalsBefore = w.decimals();
        uint256 priceBefore = w.convertToShares(USDC);
        uint256 assetsBefore = w.totalAssets();
        uint256 supplyBefore = w.totalSupply();

        _simulateUpgrade(LIVE_BEACON_MSAW);

        assertEq(w.decimalsOffset(), 0, "live offset changed");
        assertEq(w.decimals(), decimalsBefore, "decimals changed");
        assertEq(w.convertToShares(USDC), priceBefore, "price changed");
        assertEq(w.totalAssets(), assetsBefore, "totalAssets changed");
        assertEq(w.totalSupply(), supplyBefore, "supply changed");
    }

    /// @notice Fork, pre-existing hazard (not introduced here): the ZSAWs wrapper runs an older implementation that
    ///         stores state under `logarithm.storage.*`. Upgrading its beacon to any implementation from this repo
    ///         (main included) loses smartAccount, allocatedAssets and the withdrawal ledger. Upgrade.s.sol now halts.
    function test_fork_zsawsWrapper_isNotUpgradeCompatible() public {
        if (!_forkBase()) vm.skip(true);
        SmartAccountWrapper w = SmartAccountWrapper(LIVE_WRAPPER_ZSAWS);
        address smartAccountBefore = w.smartAccount();
        uint256 assetsBefore = w.totalAssets();
        assertTrue(smartAccountBefore != address(0));

        _simulateUpgrade(LIVE_BEACON_ZSAWS);

        assertEq(w.smartAccount(), address(0), "layout unexpectedly compatible");
        assertTrue(w.totalAssets() != assetsBefore, "layout unexpectedly compatible");
    }
}
