# Pre-audit, 2026-12-05: findings and dispositions

- **Report:** [PRE_AUDIT_TRACHEV_12_05_26.pdf](PRE_AUDIT_TRACHEV_12_05_26.pdf), by Georgi Trachev
  ([trachev-security.com](https://www.trachev-security.com/)).
- **Commit reviewed:** `b7ab5daf` (main, "Deploy to Base mainnet (#112)").
- **Report type:** a time-boxed preliminary review ahead of a full audit. It is not audit approval.
- **Findings:** 1 Critical, 0 High, 0 Medium, 2 Low, 1 Informational. All four are fixed.

| ID | Title | Severity | Status | Fix |
| --- | --- | --- | --- | --- |
| C-01 | Auction-premium reentrancy in `fillOrderInCallback` drains shared ERC-6909 escrow | Critical | Fixed | #113 (`19de7b31`) |
| L-01 | Ownership transfer reassigns uncollected protocol fees to the new owner | Low | Fixed (mitigated) | #114 (`15609717`) |
| L-02 | Strict `msg.value` equality against a basefee-dependent MEV tax | Low | Fixed | #114 (`15609717`) |
| I-01 | `ASYNC_FILLER_LOCATION` is missing the `- 1` its comment describes | Info | Fixed | #114 (`15609717`) |

## C-01: Auction-premium reentrancy in `fillOrderInCallback`

A native-ETH Dutch-auction premium was pushed to the maker as raw ETH before the hook settled an in-callback fill.
The maker's `receive()` could call `updatePrice` to raise its own `amountOutMin`, and the hook then burned the
inflated minimum from ETH claims shared by every ETH order.

**Fix (#113, `19de7b31`, already on `main` before this record).** It applies both of the report's recommendations:

1. `RouterFlashFills._payPremium` pays a native premium as claims (`POOLMANAGER.transferFrom(filler, owner, 0, premium)`),
   so no maker code runs.
2. `fillOrderInCallback` passes the amount it priced (`owed`) to the hook, and it calls the hook's `FILL` before
   paying the premium. `MultiAsset` reverts `FillAmountMismatch` if the live minimum differs from what the Router
   was paid. `fillOrderWithCallback` also settles (`SETTLE`) before the premium.

**Tests.**
- [`test/security/poc/PremiumReentrancy.t.sol`](../test/security/poc/PremiumReentrancy.t.sol) is the auditor's PoC
  with its assertions inverted. After the attack the hook still holds 100 ETH, the attacker gets back only its own
  premium and floor (≈0.002 ETH, less fees), and no maker code runs.
- `test/FlashFillReprice.t.sol` and `test/FlashFillNative.t.sol` cover repricing during an in-callback fill (ERC20
  and native outputs) and premiums paid as claims.

## L-01: Ownership transfer reassigns uncollected protocol fees

`FeeVault.collect` authorizes against the hook's current owner. Fees left in the vault, and stray balances
`sweep` could recover, pass to the successor at `acceptOwnership`. Before this change, draining the vault took one
call per currency.

**Fix (the report's option 2, without an on-chain registry).**
- `FeeVault.collectMany(Currency[] currencies, address recipient)` lets the owner drain every listed currency in one
  call. It has the same checks and runs the same per-currency unlock and `FeesCollected` event as `collect`.
- NatSpec on `FeeVault.collect`, `collectMany` and `AsyncSwap.transferOwnership` now states the rule. The role
  carries every uncollected fee. An outgoing owner who means to keep fees earned so far must `collectMany` every
  fee-bearing currency and `sweep` stray balances before nominating a successor. Fees that accrue while the transfer
  is pending go to the successor.
- We did not add an on-chain currency registry. Fees reach the vault as PoolManager mints and transfers from many
  paths (`MultiAsset`, `AsyncFiller`, `AsyncMatching`, `DynamicFeeOrdering`, the Router), none of which call the
  vault. Recording each currency would add a vault call and storage write to every fill. The fee-bearing set can be
  rebuilt from `FeesCollected` and the PoolManager's ERC-6909 `Transfer` events to the vault.
- We did not settle fees on handoff either. A transfer that has to iterate an unbounded set of currencies could
  become impossible to execute.
- The owner still cannot reach maker escrow, so the trust model is unchanged.

**Test:** `test_collectMany_drainsVaultBeforeHandoff` in
[`test/security/FeeCollect.t.sol`](../test/security/FeeCollect.t.sol).

## L-02: Strict `msg.value` equality against a basefee-dependent MEV tax

`Router._chargeMevTax` required `msg.value == deposit + mevTax()`. For legacy and type-1 transactions, and for
type-2 transactions that hit their fee cap, the priority fee depends on the inclusion block's basefee. The sender
therefore cannot predict the exact tax, and a correctly funded call reverted. The 2026-11-05 scope listed "the MEV
tax needs an exact `msg.value`" as a known issue. This finding extended it, and it is now resolved rather than
acknowledged.

**Fix (the report's refund option, matching `RouterFlashFills._settleMevTax`).**
- `_chargeMevTax` requires `msg.value >= deposit + mevTax()` (revert string `"msg.value < deposit + mevTax"`). It
  records `msg.value - deposit` and the caller in transient storage.
- In the unlock callback, `_payMevTax` settles that amount with the PoolManager. It recomputes `mevTax()`, which is
  fixed within a transaction, credits the tax to the FeeVault, and mints any surplus to the caller as native claims
  (ID 0), emitting `MevTaxRefunded`. The Router still keeps no ETH, and no caller code runs.
- This covers every taxed entry point: `swap`, `swapWithSig` (the surplus goes to the relayer that sent it),
  `fillOrder` and `fillFromPoolLiquidity`.
- **Behaviour change:** a native-output `fillOrder` sent with a stale, higher deposit now fills at the live price and
  refunds the difference as claims. Before, it reverted. `maxPrice` still bounds what the filler pays.
- `multicall` stays non-payable. A taxed action inside it still needs a transaction with no priority fee.
- Router runtime is 24,562 bytes, 14 bytes under EIP-170
  (`test/security/ProtocolDeploymentSize.t.sol`). To fit, the MEV-tax events moved into the unlock callback, and the
  two native-claim mints share one helper.

**Tests.**
- `test/security/MevTax.t.sol`:
  - `test_legacyTxBasefeeRise_refundsSurplus`
  - `test_noPriorityAtInclusion_refundsEverything`
  - `test_fillOrderAndPoolRetry_refundSurplus`
  - `test_surplusDoesNotCarryToNextCall`
  - `test_relayerSurplusRefundedToRelayer`
- `test/security/NativeFillExactPayment.t.sol`: the overpayment tests now assert a refund instead of a revert.
- `test/formal/RefinementRouter.t.sol`: `testFuzz_swap_sound` and `testFuzz_fillOrder_value_sound` assert
  `msg.value >= required`.

## I-01: `ASYNC_FILLER_LOCATION` missing `- 1`

**Fix.** `Router.ASYNC_FILLER_LOCATION` is now
`0xd972a937b59dc5cb8c692dd9f211e85afa8def4caee6e05b31db0f53e16d02df`, which is `keccak256("Router.AsyncFiller") - 1`,
as its comment says. The new `MEV_TAX_PAYER_LOCATION` slot follows the same pattern.
