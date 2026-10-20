# n-st-mAPOLLO holder recovery

The implementation is `src/staking/MAPOLLORecovery.sol`. Each holder calls
`claim()` on the existing vault proxy and receives their own fixed allocation,
once. Five address branches transfer mAPOLLO. The sixth finalizes the existing
USDC withdrawal and transfers its proceeds to that holder.

No management fee is calculated, deducted, or collected. The full mAPOLLO balance,
including the uncollected accrued fees, is allocated to the five active positions.
The public interface contains only `claim()`, `allocation(address)`, and
`claimed(address)`. Snapshot constants stay in deployment checks and tests;
there are no fee methods.

## Verified holders and allocations

Snapshot: **Ethereum block 26,235,688**.

- Vault: `0x091356E6793a0d960174eaAb4d470E39A99DD673`.
- mAPOLLO: `0x7CF9DEC92ca9FD46f8d86e7798B72624Bc116C05` (18 decimals).
- Morpho market: `0x7e1c2cc61cc013e9c6b4c0c9e5be0bddf95d2f4de64e4adc05665b0389c95bc4`.
- All market debt has been repaid.

| Holder | Payout token | Exact payout |
| --- | --- | ---: |
| `0x233Dd5F48aBF07390FE66d5a05A4e3A392D36dd6` | mAPOLLO | 1405.253093910803805366 |
| `0x464FDd440AC66fc6865DB792B9b227f876659d97` | mAPOLLO | 9.197619429416338475 |
| `0x7F6f138C955e5B1017A12E4567D90C62abb00074` | mAPOLLO | 154.897971511431892308 |
| `0x9299B176bFd1CaBB967ac2A027814FAad8782BA7` | mAPOLLO | 19.826986865703788994 |
| `0xbF56762Cd00cD68347ddA29f307811fE15Bc9c49` | mAPOLLO | 34.940674431231131483 |
| `0xE710f634A11e5Ab17A193d5d7652c6F7d4b257f6` | USDC | 2.959815 |

The Morpho API returned 27 market positions. Six have nonzero collateral.
Each was checked against `Morpho.position` at the snapshot block. Their sum
equals both the vault's entire ERC20 total supply and Morpho's vault-token
balance: **1,364,399,799,894,544,883,381,405,578** base units (24 decimals).
This establishes that no outside token holders or other Morpho positions were omitted.

| Holder | Collateral shares, base units |
| --- | ---: |
| `0x233Dd5F48aBF07390FE66d5a05A4e3A392D36dd6` | 1178133629753301293173855522 |
| `0x464FDd440AC66fc6865DB792B9b227f876659d97` | 7711084081879671824478341 |
| `0x7F6f138C955e5B1017A12E4567D90C62abb00074` | 129863090292381171586400850 |
| `0x9299B176bFd1CaBB967ac2A027814FAad8782BA7` | 16622514552275592041081893 |
| `0xbF56762Cd00cD68347ddA29f307811fE15Bc9c49` | 29293501485297258463270771 |
| `0xE710f634A11e5Ab17A193d5d7652c6F7d4b257f6` | 2775979729409896292318201 |

The last position's entire collateral is escrowed in withdrawal request **335**.
Its **2.775960301316856972 mAPOLLO** was already redeemed by Midas. The request
is processed, with **2.959815 USDC** claimable through withdrawal manager
`0xE4ebB6EA270a70491c3Af06376a5862a0fdA7268`. It is excluded from the mAPOLLO
allocation denominator so that its proceeds are not counted twice.

For each of the other five holders:

```text
mAPOLLO payout = floor(
    collateral shares * 1624116346148586956629
    / 1361623820165134987089087377
)
```

The numerator uses the actual **1,624.116346148586956629 mAPOLLO** vault balance,
which matches its internal accounted balance. No fee or virtual-share adjustment
is applied. The five payouts leave **3 wei of mAPOLLO** as rounding dust.
The USDC amount uses the existing withdrawal manager's finalized-proceeds
calculation, including its one-base-unit rounding reserve.

## Prepare the upgrade

The vault and withdrawal manager are paused. Keep them paused and whitelist
only the recovery selectors. This implementation permanently replaces the
staking/ERC20/redemption interface; old n-st-mAPOLLO collateral records stay
in Morpho as historical records and cannot be used to redeem again.

New claim flags live at storage base `2**129`, outside both the legacy strategy
slots `0..11` and the proxy's admin storage at `2**128`.

First check that the allocation snapshot still matches mainnet:

```sh
export RPC_URL='https://ethereum-rpc.publicnode.com'

forge script script/DeployMAPOLLORecovery.sol:DeployMAPOLLORecovery \
  --sig 'check()' --rpc-url "$RPC_URL" --no-dynamic-test-linking -vv
```

If this fails, refresh the snapshot and allocations before upgrading. This check
must also pass immediately before executing the upgrade after its delay.

Dry-run the implementation deployment:

```sh
forge script script/DeployMAPOLLORecovery.sol:DeployMAPOLLORecovery \
  --sender 0xd74e7325dFab7D7D1ecbf22e6E6874061C50f243 \
  --rpc-url "$RPC_URL" --no-dynamic-test-linking -vv
```

When ready, add `--interactive --broadcast` to deploy the implementation.
The script deploys only that implementation and prints the admin call targets
and calldata. Use the implementation address from the successful deployment,
not a previous simulation.

The existing upgrade admin is `0x02479BFC7Dce53A02e26fE7baea45a0852CB0909`.
Its subsequent actions are:

1. Call `initiateUpgrade(newImplementation)` on the vault. There is already a
   queued implementation (`0x496135B4421304872974cC0C01c5f0e59B7F4aD0`);
   initiating this recovery replaces that proposal and starts a new seven-day delay.
2. After seven days, rerun `check()`, then call `executeUpgrade("0x")` on the vault.
3. On PauseAdmin (`0x078Dc7E61b410e461328abA0022197Ea6a969d08`), whitelist the
   vault's `claim`, `allocation`, and `claimed` selectors.
4. On PauseAdmin, whitelist the withdrawal manager's
   `finalizeAndRedeemWithdrawRequest` selector. The manager's existing approved-vault
   authorization still applies; this enables the sixth holder's USDC claim.

The script prints the calldata for those calls. It does not submit admin
transactions, replace the queued upgrade, or change pause settings.

After activation, each of the six holders calls:

```sh
cast send 0x091356E6793a0d960174eaAb4d470E39A99DD673 'claim()' \
  --rpc-url "$RPC_URL" --interactive
```

The signing wallet must be the holder. There is no arbitrary receiver or
admin payout function. If a token transfer fails, the claim flag and any
withdrawal finalization roll back so the holder can retry.

## Validation

```sh
forge test --isolate --no-dynamic-test-linking --match-path tests/TestMAPOLLORecovery.sol -vv
```

Seven mainnet-fork tests exercise the real proxy upgrade and seven-day delay,
selector whitelisting, all six real token payouts, zero fee deductions,
claim ordering, duplicate claims across blocks for all six holders, unknown claims,
direct implementation calls, and
rollback of both claim flags and the withdrawal request if a transfer fails.
No balances or withdrawal proceeds are fabricated.
