// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.29;

import { Script, console2 } from "forge-std/src/Script.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { MAPOLLORecovery } from "../src/staking/MAPOLLORecovery.sol";
import { MORPHO, Id } from "../src/interfaces/Morpho/IMorpho.sol";
import { IWithdrawRequestManager } from "../src/interfaces/IWithdrawRequestManager.sol";
import { TimelockUpgradeableProxy } from "../src/proxy/TimelockUpgradeableProxy.sol";
import { PauseAdmin } from "../src/proxy/PauseAdmin.sol";
import { ADDRESS_REGISTRY } from "../src/utils/Constants.sol";

/// @notice Checks the fixed allocation snapshot and deploys ONLY the implementation.
/// Upgrade and selector-whitelisting calls are printed for the existing admin.
contract DeployMAPOLLORecovery is Script {
    address public constant VAULT = 0x091356E6793a0d960174eaAb4d470E39A99DD673;
    address public constant WITHDRAW_MANAGER = 0xE4ebB6EA270a70491c3Af06376a5862a0fdA7268;
    bytes32 public constant MARKET_ID = 0x7e1c2cc61cc013e9c6b4c0c9e5be0bddf95d2f4de64e4adc05665b0389c95bc4;
    uint256 public constant TOTAL_SHARES = 1364.399799894544883381405578e24;
    uint256 public constant ESCROWED_SHARES = 2.775979729409896292318201e24;
    uint256 public constant MAPOLLO_BALANCE = 1624.116346148586956629e18;

    function holders() public pure returns (address[6] memory) {
        return [
            0x233Dd5F48aBF07390FE66d5a05A4e3A392D36dd6,
            0x464FDd440AC66fc6865DB792B9b227f876659d97,
            0x7F6f138C955e5B1017A12E4567D90C62abb00074,
            0x9299B176bFd1CaBB967ac2A027814FAad8782BA7,
            0xbF56762Cd00cD68347ddA29f307811fE15Bc9c49,
            0xE710f634A11e5Ab17A193d5d7652c6F7d4b257f6
        ];
    }

    function collateralShares() public pure returns (uint256[6] memory) {
        return [
            uint256(1178.133629753301293173855522e24),
            7.711084081879671824478341e24,
            129.86309029238117158640085e24,
            16.622514552275592041081893e24,
            29.293501485297258463270771e24,
            ESCROWED_SHARES
        ];
    }

    /// @notice Run against latest state again immediately before executing the upgrade.
    function check() public view {
        require(block.chainid == 1, "Ethereum mainnet only");
        TimelockUpgradeableProxy proxy = TimelockUpgradeableProxy(payable(VAULT));
        require(proxy.isPaused(), "Vault must stay paused");
        require(proxy.getImplementation() == 0x780E287ea2EF2DcE34B66f1ed5A2225D8148DeaA, "Implementation changed");
        require(MORPHO.market(Id.wrap(MARKET_ID)).totalBorrowShares == 0, "Repay all debt first");

        address[6] memory accounts = holders();
        uint256[6] memory shares = collateralShares();
        uint256 sum;
        for (uint256 i; i < accounts.length; ++i) {
            require(
                MORPHO.position(Id.wrap(MARKET_ID), accounts[i]).collateral == shares[i], "Holder collateral changed"
            );
            sum += shares[i];
        }
        require(sum == TOTAL_SHARES, "Snapshot shares mismatch");
        require(IERC20(VAULT).balanceOf(address(MORPHO)) == sum, "Unallocated Morpho collateral");
        // totalSupply() is not whitelisted while paused. Slots verified against the
        // current MidasStakingStrategy storage layout, without unpausing anything.
        require(uint256(vm.load(VAULT, bytes32(uint256(3)))) == sum, "Shares outside Morpho");
        require(uint256(vm.load(VAULT, bytes32(uint256(10)))) == ESCROWED_SHARES, "Escrow changed");
        require(uint256(vm.load(VAULT, bytes32(uint256(11)))) == MAPOLLO_BALANCE, "Accounted mAPOLLO changed");
        require(
            IERC20(0x7CF9DEC92ca9FD46f8d86e7798B72624Bc116C05).balanceOf(VAULT) == MAPOLLO_BALANCE,
            "mAPOLLO balance changed"
        );
        require(
            IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48).balanceOf(WITHDRAW_MANAGER) >= 2.959815e6,
            "Withdrawal proceeds unavailable"
        );
        console2.log("Snapshot matches: six holders, zero debt, five mAPOLLO claims and one USDC claim.");
        console2.log("Existing queued implementation:", proxy.newImplementation());
    }

    function run() external {
        check();
        vm.startBroadcast();
        MAPOLLORecovery implementation = new MAPOLLORecovery();
        vm.stopBroadcast();

        console2.log("Recovery implementation:", address(implementation));
        console2.log("Upgrade admin:", ADDRESS_REGISTRY.upgradeAdmin());
        console2.log("Call on vault: initiateUpgrade (replaces the existing queued implementation)");
        console2.logBytes(abi.encodeCall(TimelockUpgradeableProxy.initiateUpgrade, (address(implementation))));
        console2.log("After the proxy's 7-day delay and another check(), call on vault: executeUpgrade");
        console2.logBytes(abi.encodeCall(TimelockUpgradeableProxy.executeUpgrade, (bytes(""))));

        bytes4[] memory selectors = new bytes4[](3);
        selectors[0] = MAPOLLORecovery.claim.selector;
        selectors[1] = MAPOLLORecovery.allocation.selector;
        selectors[2] = bytes4(keccak256("claimed(address)"));
        console2.log("After upgrade, call on PauseAdmin:", ADDRESS_REGISTRY.pauseAdmin());
        console2.logBytes(abi.encodeCall(PauseAdmin.whitelistSelectors, (VAULT, selectors, true)));
        selectors = new bytes4[](1);
        selectors[0] = IWithdrawRequestManager.finalizeAndRedeemWithdrawRequest.selector;
        console2.log("Also call on PauseAdmin to enable the existing USDC withdrawal:");
        console2.logBytes(abi.encodeCall(PauseAdmin.whitelistSelectors, (WITHDRAW_MANAGER, selectors, true)));
    }
}
