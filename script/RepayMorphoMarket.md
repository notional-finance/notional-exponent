# Repay the USDC / n-st-mAPOLLO Morpho market

`RepayMorphoMarket.sol` sends direct transactions from your hot wallet to Ethereum
Morpho Blue (`0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb`). It targets only market
`0x7e1c2cc61cc013e9c6b4c0c9e5be0bddf95d2f4de64e4adc05665b0389c95bc4`.

Each repayment calls `repay(marketParams, 0, borrowShares, borrower, "")`.
Morpho computes the USDC amount at inclusion, including interest. Repayment by
shares is the [documented way to repay the full position](https://docs.morpho.org/developers/contracts/blue/).
Borrowers do not need to authorize the payer. Their collateral stays in place.
No helper contract is deployed.

## Verified borrower snapshot

The Morpho API supplied these candidate addresses. Their on-chain shares summed
to the market's entire `totalBorrowShares` at Ethereum block **26,235,369**.
The sequential repayment quote at that block was **209.408160 USDC**:

| Borrower | Borrow shares | Estimated USDC |
| --- | ---: | ---: |
| `0x7F6f138C955e5B1017A12E4567D90C62abb00074` | 115075622457150 | 154.050877 |
| `0x9299B176bFd1CaBB967ac2A027814FAad8782BA7` | 12661311907133 | 16.949604 |
| `0xbF56762Cd00cD68347ddA29f307811fE15Bc9c49` | 26233540667087 | 35.118645 |
| `0xE710f634A11e5Ab17A193d5d7652c6F7d4b257f6` | 2456900118096 | 3.289034 |

The first borrower (`0x7F6f138C955e5B1017A12E4567D90C62abb00074`) has since been
repaid and removed from the script. Its defaults now contain only the last three
addresses above. Shares, market parameters, and
repayment amounts are read/calculated afresh on every execution. The script
rejects missing borrowers by checking the sum of all listed positions against
the market's total borrow shares. Zero addresses and duplicates are rejected.

## Preview, simulate, broadcast, verify

Run from the repository root. `--no-dynamic-test-linking` avoids a Foundry 1.8.1
compilation issue with this repository's existing custom-storage-layout proxy.
Use a mainnet RPC and your hot wallet's public address:

```sh
export RPC_URL='https://ethereum-rpc.publicnode.com'
export PAYER='0xd74e7325dFab7D7D1ecbf22e6E6874061C50f243'

# No signing or funding needed; print current shares and USDC quote.
forge script script/RepayMorphoMarket.sol:RepayMorphoMarket \
  --sig 'preview()' --rpc-url "$RPC_URL" --no-dynamic-test-linking -vv
```

Choose a maximum spend above the fresh quote to accommodate interest between
transactions. USDC has six decimals: `220000000` means **220 USDC**, an example
cap rather than a fixed repayment amount. The wallet must hold the entire cap
in USDC and enough ETH for gas.

```sh
export MAX_USDC=220000000

# Simulate the complete transaction sequence without signing or sending it.
forge script script/RepayMorphoMarket.sol:RepayMorphoMarket \
  --sig 'run(uint256)' "$MAX_USDC" --sender "$PAYER" \
  --rpc-url "$RPC_URL" --no-dynamic-test-linking -vv

# Send only when ready. Enter the hot-wallet key at Foundry's local prompt.
# Alternatively, replace --interactive with --account YOUR_KEYSTORE_NAME.
forge script script/RepayMorphoMarket.sol:RepayMorphoMarket \
  --sig 'run(uint256)' "$MAX_USDC" --sender "$PAYER" --interactive \
  --rpc-url "$RPC_URL" --no-dynamic-test-linking --broadcast --slow -vv

# After all receipts succeed, independently check latest on-chain state.
forge script script/RepayMorphoMarket.sol:RepayMorphoMarket \
  --sig 'verify()' --rpc-url "$RPC_URL" --no-dynamic-test-linking -vv
```

The sequence resets an existing Morpho USDC allowance if necessary, approves
exactly the cap, repays every nonzero position, then revokes the remaining
allowance. The allowance bounds the combined USDC spend for that run; unused
USDC stays in the wallet. ETH gas is separate.

Each repayment explicitly sets **250,000 gas**. Foundry's same-block simulation
can skip interest accrual on later repayments, while `--slow` sends them in
separate blocks where interest accrues again. The default estimated gas limit
was too low for a later repayment. The explicit limit provides headroom;
unused gas is not charged.

These are separate transactions, so the sequence is **not atomic**. Foundry
generates calldata during simulation; `--slow` waits for each receipt but does
not refresh the shares between broadcasts. Interest alone does not change
borrow shares. A borrower repayment/liquidation before inclusion can cause
an old repayment to revert; additional borrowing can leave residual debt.
The final script assertions run in simulation, so always run `verify()` again
against latest state after broadcasting.

If interrupted or a transaction fails, resolve any pending transactions first,
then preview and start a **fresh run**, choosing a cap for the remaining debt.
Do not use `--resume` with stale shares. Completed repayments remain completed;
fresh runs skip positions with zero debt. A fresh run establishes a new spending
cap, rather than retaining the prior run's cumulative budget.

If you stop before the final allowance cleanup, revoke the remaining approval:

```sh
cast send 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48 \
  'approve(address,uint256)' 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb 0 \
  --rpc-url "$RPC_URL" --interactive
```

## Refreshing borrower candidates

If the completeness check fails, query the
[Morpho positions API](https://docs.morpho.org/developers/api/morpho/):

```graphql
query {
  marketPositions(
    first: 1000
    skip: 0
    where: {
      chainId_in: [1]
      marketUniqueKey_in: ["0x7e1c2cc61cc013e9c6b4c0c9e5be0bddf95d2f4de64e4adc05665b0389c95bc4"]
      borrowShares_gte: 1
    }
  ) {
    items { user { address } }
    pageInfo { count countTotal }
  }
}
```

POST `{"query": "..."}` to `https://api.morpho.org/graphql`. Collect all
`countTotal` entries, increasing `skip` for additional pages if needed.
Override the default candidates with their comma-separated addresses, then
preview again:

```sh
export MORPHO_BORROWERS='0xBorrower1,0xBorrower2,0xBorrower3'
```

API lag or changes during pagination can produce an incomplete set. The
on-chain coverage check will reject it; refresh after the API catches up.
Do not bypass that check. New borrowing can occur even after a successful
repayment; this script clears existing debt and does not disable the market.

## Validation

```sh
forge test --no-dynamic-test-linking \
  --match-path tests/TestRepayMorphoMarket.sol -vv
```

The tests fork Ethereum at block 26,235,614, after the first borrower was repaid,
and use real Morpho and USDC contracts,
funding the payer only on the fork. They cover full repayment, unchanged
collateral/supply shares, sequential rounding, interest accrual, allowance
cleanup, reruns, already-repaid borrowers, missing/duplicate borrowers, wrong
chain, insufficient cap/balance, and detecting outstanding debt.
Set `MORPHO_RPC_URL` to use another archive-capable RPC for these tests.

The gas regression also forks block 26,235,613 and replays the failed repayment
with the actual payer's existing USDC balance and allowance, using the increased
gas budget. A separate local Anvil check sends the recovery transactions in
different blocks and verifies all remaining shares and the allowance reach zero.
