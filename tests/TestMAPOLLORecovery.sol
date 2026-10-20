// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.29;

import { Test } from "forge-std/src/Test.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { MAPOLLORecovery } from "../src/staking/MAPOLLORecovery.sol";
import { DeployMAPOLLORecovery } from "../script/DeployMAPOLLORecovery.sol";
import { TimelockUpgradeableProxy } from "../src/proxy/TimelockUpgradeableProxy.sol";
import { PauseAdmin } from "../src/proxy/PauseAdmin.sol";
import { ADDRESS_REGISTRY } from "../src/utils/Constants.sol";
import { IWithdrawRequestManager, WithdrawRequest } from "../src/interfaces/IWithdrawRequestManager.sol";

contract TestMAPOLLORecovery is Test {
    IERC20 internal constant MAPOLLO = IERC20(0x7CF9DEC92ca9FD46f8d86e7798B72624Bc116C05);
    IERC20 internal constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    DeployMAPOLLORecovery internal deployment;
    IWithdrawRequestManager internal withdrawManager;
    MAPOLLORecovery internal recovery;
    MAPOLLORecovery internal implementation;
    address[6] internal accounts;
    uint256[6] internal shares;

    function setUp() public {
        vm.createSelectFork(vm.envOr("MORPHO_RPC_URL", string("https://ethereum-rpc.publicnode.com")), 26_235_688);
        deployment = new DeployMAPOLLORecovery();
        withdrawManager = IWithdrawRequestManager(deployment.WITHDRAW_MANAGER());
        deployment.check();
        accounts = deployment.holders();
        shares = deployment.collateralShares();
        implementation = new MAPOLLORecovery();
        recovery = MAPOLLORecovery(deployment.VAULT());
        TimelockUpgradeableProxy proxy = TimelockUpgradeableProxy(payable(address(recovery)));
        vm.startPrank(ADDRESS_REGISTRY.upgradeAdmin());
        proxy.initiateUpgrade(address(implementation));
        vm.warp(block.timestamp + 7 days);
        proxy.executeUpgrade("");

        PauseAdmin pauseAdmin = PauseAdmin(ADDRESS_REGISTRY.pauseAdmin());
        bytes4[] memory selectors = new bytes4[](3);
        selectors[0] = MAPOLLORecovery.claim.selector;
        selectors[1] = MAPOLLORecovery.allocation.selector;
        selectors[2] = bytes4(keccak256("claimed(address)"));
        pauseAdmin.whitelistSelectors(address(recovery), selectors, true);
        selectors = new bytes4[](2);
        selectors[0] = IWithdrawRequestManager.finalizeAndRedeemWithdrawRequest.selector;
        selectors[1] = IWithdrawRequestManager.getWithdrawRequest.selector;
        pauseAdmin.whitelistSelectors(deployment.WITHDRAW_MANAGER(), selectors, true);
        vm.stopPrank();
    }

    function testEveryHolderClaimsFullGrossAllocationOnce() public {
        uint256 activeShares = deployment.TOTAL_SHARES() - deployment.ESCROWED_SHARES();
        for (uint256 i; i < accounts.length; ++i) {
            (IERC20 token, uint256 amount) = recovery.allocation(accounts[i]);
            if (i < 5) {
                assertEq(amount, deployment.MAPOLLO_BALANCE() * shares[i] / activeShares);
            } else {
                assertEq(address(token), 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
                assertEq(amount, 2.959815e6);
            }
            uint256 beforeBalance = token.balanceOf(accounts[i]);
            vm.prank(accounts[i]);
            recovery.claim();
            assertEq(token.balanceOf(accounts[i]) - beforeBalance, amount);
            assertTrue(recovery.claimed(accounts[i]));
            vm.prank(accounts[i]);
            vm.expectRevert("Already claimed");
            recovery.claim();
        }
        assertEq(MAPOLLO.balanceOf(address(recovery)), 3);
        assertEq(USDC.balanceOf(address(recovery)), 0);
        (WithdrawRequest memory request,) = withdrawManager.getWithdrawRequest(address(recovery), accounts[5]);
        assertEq(request.requestId, 0);
        assertTrue(TimelockUpgradeableProxy(payable(address(recovery))).isPaused());
        assertEq(TimelockUpgradeableProxy(payable(address(recovery))).getImplementation(), address(implementation));
    }

    function testUSDCClaimCanGoFirstWithoutUsingMAPOLLOPool() public {
        vm.prank(accounts[5]);
        recovery.claim();
        assertEq(MAPOLLO.balanceOf(address(recovery)), deployment.MAPOLLO_BALANCE());
        for (uint256 i; i < 5; ++i) {
            vm.prank(accounts[i]);
            recovery.claim();
        }
        assertEq(MAPOLLO.balanceOf(address(recovery)), 3);
    }

    function testEveryHolderCannotClaimTwiceAcrossBlocks() public {
        for (uint256 i; i < accounts.length; ++i) {
            vm.prank(accounts[i]);
            recovery.claim();
        }

        // Claim protection must persist into a later transaction/block.
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        for (uint256 i; i < accounts.length; ++i) {
            (IERC20 token,) = recovery.allocation(accounts[i]);
            uint256 holderBalance = token.balanceOf(accounts[i]);
            uint256 vaultBalance = token.balanceOf(address(recovery));
            uint256 managerBalance = token.balanceOf(deployment.WITHDRAW_MANAGER());

            vm.prank(accounts[i]);
            vm.expectRevert("Already claimed");
            recovery.claim();

            assertTrue(recovery.claimed(accounts[i]));
            assertEq(token.balanceOf(accounts[i]), holderBalance);
            assertEq(token.balanceOf(address(recovery)), vaultBalance);
            assertEq(token.balanceOf(deployment.WITHDRAW_MANAGER()), managerBalance);
        }
        (WithdrawRequest memory request,) = withdrawManager.getWithdrawRequest(address(recovery), accounts[5]);
        assertEq(request.requestId, 0);
    }

    function testUnknownAccountCannotClaim() public {
        vm.expectRevert("No allocation");
        recovery.claim();
    }

    function testCannotClaimFromImplementation() public {
        vm.prank(accounts[0]);
        vm.expectRevert("Proxy only");
        implementation.claim();
    }

    function testTransferFailureDoesNotConsumeClaim() public {
        (IERC20 token, uint256 amount) = recovery.allocation(accounts[0]);
        vm.mockCallRevert(address(token), abi.encodeCall(IERC20.transfer, (accounts[0], amount)), "blocked transfer");
        vm.prank(accounts[0]);
        vm.expectRevert(bytes("blocked transfer"));
        recovery.claim();
        assertFalse(recovery.claimed(accounts[0]));
        vm.clearMockedCalls();
        vm.prank(accounts[0]);
        recovery.claim();
    }

    function testUSDCFailureDoesNotConsumeClaimOrWithdrawal() public {
        (IERC20 token, uint256 amount) = recovery.allocation(accounts[5]);
        vm.mockCallRevert(address(token), abi.encodeCall(IERC20.transfer, (accounts[5], amount)), "blocked transfer");
        vm.prank(accounts[5]);
        vm.expectRevert(bytes("blocked transfer"));
        recovery.claim();
        assertFalse(recovery.claimed(accounts[5]));
        (WithdrawRequest memory request,) = withdrawManager.getWithdrawRequest(address(recovery), accounts[5]);
        assertEq(request.requestId, 335);
        vm.clearMockedCalls();
        vm.prank(accounts[5]);
        recovery.claim();
    }
}
