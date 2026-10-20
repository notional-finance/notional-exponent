// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.29;

import { Script, console2 } from "forge-std/src/Script.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { MORPHO, Id, Market, MarketParams } from "../src/interfaces/Morpho/IMorpho.sol";

/// @notice Direct wallet repayments for the Ethereum USDC / n-st-mAPOLLO market.
/// @dev See RepayMorphoMarket.md. Broadcast calldata contains shares read during simulation;
/// position changes before inclusion require a fresh run. No helper contract is deployed.
contract RepayMorphoMarket is Script {
    bytes32 public constant MARKET_ID = 0x7e1c2cc61cc013e9c6b4c0c9e5be0bddf95d2f4de64e4adc05665b0389c95bc4;
    address public constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    // Later calls in Foundry's same-block simulation skip interest accrual, but --slow
    // transactions accrue again in separate blocks. Preserve explicit gas headroom.
    uint256 public constant REPAY_GAS_LIMIT = 250_000;

    struct Plan {
        MarketParams params;
        address[] accounts;
        uint256[] shares;
        uint256 assets;
    }

    /// @notice API-discovered candidates; their LIVE shares must cover the entire market.
    /// Set MORPHO_BORROWERS to a comma-separated list to replace these candidates.
    function borrowers() public view virtual returns (address[] memory) {
        address[] memory defaults = new address[](3);
        defaults[0] = 0x9299B176bFd1CaBB967ac2A027814FAad8782BA7;
        defaults[1] = 0xbF56762Cd00cD68347ddA29f307811fE15Bc9c49;
        defaults[2] = 0xE710f634A11e5Ab17A193d5d7652c6F7d4b257f6;
        return vm.envOr("MORPHO_BORROWERS", ",", defaults);
    }

    /// @notice Quote only; no broadcast section, wallet, or USDC balance is needed.
    function preview() external returns (uint256 assets) {
        return _plan().assets;
    }

    /// @param maxAssets Maximum total USDC spend, in six-decimal base units.
    /// The wallet must hold this amount, including any chosen interest buffer.
    function run(uint256 maxAssets) external {
        Plan memory plan = _plan();
        if (plan.assets == 0) {
            console2.log("No outstanding debt.");
            return;
        }

        IERC20 token = IERC20(USDC);
        address payer = msg.sender;
        require(maxAssets >= plan.assets, "USDC cap below current repayment");
        require(token.balanceOf(payer) >= maxAssets, "Fund payer with USDC cap");
        console2.log("Payer:", payer);
        console2.log("Maximum USDC spend (base units):", maxAssets);

        // Replacing any existing allowance makes this cap effective across all repayments.
        // Each call in this section becomes a separate transaction from the payer.
        vm.startBroadcast(payer);
        if (token.allowance(payer, address(MORPHO)) != 0) {
            require(token.approve(address(MORPHO), 0), "Allowance reset failed");
        }
        require(token.approve(address(MORPHO), maxAssets), "USDC approval failed");

        uint256 assetsRepaid;
        for (uint256 i; i < plan.accounts.length; ++i) {
            if (plan.shares[i] == 0) continue;
            (uint256 assets,) =
                MORPHO.repay{ gas: REPAY_GAS_LIMIT }(plan.params, 0, plan.shares[i], plan.accounts[i], "");
            assetsRepaid += assets;
        }

        require(token.approve(address(MORPHO), 0), "Allowance cleanup failed");
        vm.stopBroadcast();

        // These are simulation assertions, not additional on-chain transaction guards.
        require(assetsRepaid <= maxAssets, "Repayment exceeds cap");
        _verify();
        console2.log("Simulated USDC repaid (base units):", assetsRepaid);
    }

    /// @notice Run again against latest state after broadcasting to confirm completion.
    function verify() external view {
        _marketParams();
        _verify();
        console2.log("Market has zero outstanding borrow shares.");
    }

    function _marketParams() internal view returns (MarketParams memory params) {
        require(block.chainid == 1, "Ethereum mainnet only");
        params = MORPHO.idToMarketParams(Id.wrap(MARKET_ID));
        require(keccak256(abi.encode(params)) == MARKET_ID, "Market parameters mismatch");
        require(params.loanToken == USDC, "Unexpected loan token");
        require(MORPHO.market(Id.wrap(MARKET_ID)).lastUpdate != 0, "Market does not exist");
    }

    function _plan() internal returns (Plan memory plan) {
        plan.params = _marketParams();
        plan.accounts = borrowers();
        plan.shares = new uint256[](plan.accounts.length);
        Id id = Id.wrap(MARKET_ID);
        uint256 totalShares;
        for (uint256 i; i < plan.accounts.length; ++i) {
            require(plan.accounts[i] != address(0), "Zero borrower");
            for (uint256 j; j < i; ++j) {
                require(plan.accounts[i] != plan.accounts[j], "Duplicate borrower");
            }
            plan.shares[i] = MORPHO.position(id, plan.accounts[i]).borrowShares;
            totalShares += plan.shares[i];
        }
        require(totalShares == MORPHO.market(id).totalBorrowShares, "Incomplete borrower list; refresh candidates");

        // Local simulation only: repay itself accrues interest on chain at inclusion.
        MORPHO.accrueInterest(plan.params);
        Market memory market = MORPHO.market(id);
        uint256 remainingAssets = market.totalBorrowAssets;
        uint256 remainingShares = market.totalBorrowShares;
        console2.log("Snapshot block:", block.number);
        console2.log("Market:");
        console2.logBytes32(MARKET_ID);
        for (uint256 i; i < plan.accounts.length; ++i) {
            uint256 shares = plan.shares[i];
            if (shares == 0) continue;
            // Morpho SharesMathLib.toAssetsUp, including virtual assets/shares.
            // Simulate sequential repayments because each changes the next conversion.
            uint256 assets = Math.mulDiv(shares, remainingAssets + 1, remainingShares + 1e6, Math.Rounding.Ceil);
            console2.log("Borrower:", plan.accounts[i]);
            console2.log("  Borrow shares:", shares);
            console2.log("  USDC repayment (base units):", assets);
            plan.assets += assets;
            remainingShares -= shares;
            remainingAssets = assets >= remainingAssets ? 0 : remainingAssets - assets;
        }
        console2.log("Estimated total USDC (base units):", plan.assets);
    }

    function _verify() internal view {
        require(MORPHO.market(Id.wrap(MARKET_ID)).totalBorrowShares == 0, "Market still has debt");
    }
}
