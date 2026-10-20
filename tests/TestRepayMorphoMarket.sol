// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.29;

import { Test } from "forge-std/src/Test.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { RepayMorphoMarket } from "../script/RepayMorphoMarket.sol";
import { MORPHO, Id, MarketParams, Position } from "../src/interfaces/Morpho/IMorpho.sol";

contract RepayMorphoMarketCandidates is RepayMorphoMarket {
    address[] private candidates;

    function setCandidates(address[] memory accounts) external {
        candidates = accounts;
    }

    function borrowers() public view override returns (address[] memory) {
        return candidates;
    }
}

contract TestRepayMorphoMarket is Test {
    RepayMorphoMarket internal script;
    IERC20 internal usdc;
    Id internal id;

    function setUp() public {
        vm.createSelectFork(vm.envOr("MORPHO_RPC_URL", string("https://ethereum-rpc.publicnode.com")), 26_235_614);
        script = new RepayMorphoMarket();
        usdc = IERC20(script.USDC());
        id = Id.wrap(script.MARKET_ID());
        deal(address(usdc), address(this), 300e6);
    }

    function testRepaysEveryShareAndPreservesCollateral() public {
        address[] memory accounts = script.borrowers();
        Position[] memory beforePositions = new Position[](accounts.length);
        for (uint256 i; i < accounts.length; ++i) {
            beforePositions[i] = MORPHO.position(id, accounts[i]);
        }
        uint256 quote = script.preview();
        uint256 balanceBefore = usdc.balanceOf(address(this));
        // An existing unlimited approval must be replaced by the bounded approval.
        usdc.approve(address(MORPHO), type(uint256).max);
        script.run(300e6);
        assertEq(balanceBefore - usdc.balanceOf(address(this)), quote);
        assertEq(usdc.allowance(address(this), address(MORPHO)), 0);
        assertEq(MORPHO.market(id).totalBorrowShares, 0);
        for (uint256 i; i < accounts.length; ++i) {
            Position memory afterPosition = MORPHO.position(id, accounts[i]);
            assertEq(afterPosition.borrowShares, 0);
            assertEq(afterPosition.collateral, beforePositions[i].collateral);
            assertEq(afterPosition.supplyShares, beforePositions[i].supplyShares);
        }
        script.verify();
        // A fresh run after completion does not spend again.
        uint256 balanceAfter = usdc.balanceOf(address(this));
        script.run(0);
        assertEq(usdc.balanceOf(address(this)), balanceAfter);
    }

    function testIncludesInterestAccruedAfterSnapshot() public {
        uint256 oldQuote = script.preview();
        vm.warp(block.timestamp + 7 days);
        uint256 newQuote = script.preview();
        assertGt(newQuote, oldQuote);
        uint256 beforeBalance = usdc.balanceOf(address(this));
        script.run(300e6);
        assertEq(beforeBalance - usdc.balanceOf(address(this)), newQuote);
        assertEq(MORPHO.market(id).totalBorrowShares, 0);
    }

    function testSkipsBorrowerAlreadyRepaid() public {
        address borrower = script.borrowers()[0];
        uint256 shares = MORPHO.position(id, borrower).borrowShares;
        MarketParams memory params = MORPHO.idToMarketParams(id);
        usdc.approve(address(MORPHO), 300e6);
        MORPHO.repay(params, 0, shares, borrower, "");
        script.run(300e6 - 160e6);
        assertEq(MORPHO.market(id).totalBorrowShares, 0);
        assertEq(usdc.allowance(address(this), address(MORPHO)), 0);
    }

    function testRejectsInsufficientCapBeforeApproval() public {
        vm.expectRevert("USDC cap below current repayment");
        script.run(1);
        assertEq(usdc.allowance(address(this), address(MORPHO)), 0);
    }

    function testRejectsInsufficientBalanceBeforeApproval() public {
        vm.expectRevert("Fund payer with USDC cap");
        script.run(301e6);
        assertEq(usdc.allowance(address(this), address(MORPHO)), 0);
    }

    function testRejectsMissingBorrower() public {
        RepayMorphoMarketCandidates incomplete = new RepayMorphoMarketCandidates();
        address[] memory accounts = new address[](1);
        accounts[0] = script.borrowers()[0];
        incomplete.setCandidates(accounts);
        vm.expectRevert("Incomplete borrower list; refresh candidates");
        incomplete.run(300e6);
    }

    function testRejectsDuplicateBorrower() public {
        RepayMorphoMarketCandidates duplicate = new RepayMorphoMarketCandidates();
        address[] memory accounts = new address[](2);
        accounts[0] = accounts[1] = script.borrowers()[0];
        duplicate.setCandidates(accounts);
        vm.expectRevert("Duplicate borrower");
        duplicate.run(300e6);
    }

    function testRejectsWrongChain() public {
        vm.chainId(8453);
        vm.expectRevert("Ethereum mainnet only");
        script.run(300e6);
    }

    function testVerificationDetectsOutstandingDebt() public {
        vm.expectRevert("Market still has debt");
        script.verify();
    }

    function testGasBudgetAtFailedTransactionState() public {
        uint256 gasLimit = script.REPAY_GAS_LIMIT();
        // Parent state and timestamp of the failed mainnet transaction:
        // 0xee27d525cdad125051d776230f5051105d37b3964c47c650f907e55ee37a1f87.
        // Its 104,682 transaction gas limit exhausted gas inside USDC.transferFrom.
        vm.createSelectFork(vm.envOr("MORPHO_RPC_URL", string("https://ethereum-rpc.publicnode.com")), 26_235_613);
        vm.warp(1_792_521_215);
        address payer = 0xd74e7325dFab7D7D1ecbf22e6E6874061C50f243;
        address borrower = 0x9299B176bFd1CaBB967ac2A027814FAad8782BA7;
        MarketParams memory params = MarketParams({
            loanToken: address(usdc),
            collateralToken: 0x091356E6793a0d960174eaAb4d470E39A99DD673,
            oracle: 0x091356E6793a0d960174eaAb4d470E39A99DD673,
            irm: 0x870aC11D48B15DB9a138Cf899d20F13F79Ba00BC,
            lltv: 0.86e18
        });
        // Use the actual payer's existing balance and allowance, with no funding changes.
        vm.prank(payer);
        (uint256 assets, uint256 shares) = MORPHO.repay{ gas: gasLimit }(params, 0, 12_661_311_907_133, borrower, "");
        assertEq(assets, 16_949_861);
        assertEq(shares, 12_661_311_907_133);
        assertEq(MORPHO.position(id, borrower).borrowShares, 0);
        assertEq(usdc.allowance(payer, address(MORPHO)), 55_946_786 - assets);
    }
}
