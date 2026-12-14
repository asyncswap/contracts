# Audit scope: Async Swap (2026-12-14)

The only audit scope. It replaces the earlier dated scopes, the last of which (2026-12-05) froze
protocol code at `15609717`.
Findings and dispositions from earlier reviews carry forward. Passing tests are validation evidence, not a security audit.

* **Repository:** [asyncswap/contracts](https://github.com/asyncswap/contracts)
* **Protocol code frozen at:** `5d50df56896240ab798e1b60e2a0315b000a3b18` on `main`
  ([#133](https://github.com/asyncswap/contracts/pull/133)), whose `src/` tree is
  `08addf9ab9c1b3658aa8cb7793fd42f69f30ee8c`. Check out this exact commit for the protocol review. Later commits
  that leave `git rev-parse <commit>:src` unchanged (tests, docs, this scope) don't change the frozen source. It
  includes every fix from the [2026-12-05 pre-audit](https://github.com/asyncswap/contracts/blob/main/audit/PRE_AUDIT_12_05_26.md) and the gas work that followed.
* **Compiler:** solc 0.8.26, optimizer on (`optimizer_runs = 10_000`); see `foundry.toml`.
* **Builds on:** the Uniswap v4 `PoolManager` (hooks, ERC-6909 claims, dynamic LP fee), Permit2 for signed
  orders, and OpenZeppelin `SafeERC20`, `EIP712`, `SignatureChecker` and `Multicall`.

## Changes since the last freeze (`15609717`)

Gas work only ([#132](https://github.com/asyncswap/contracts/pull/132),
[#133](https://github.com/asyncswap/contracts/pull/133)). Matching rules, fees, order ids, events and external
function signatures are meant to be unchanged; a difference in any of them is a finding. A reviewer who started at
`15609717` can review `git diff 15609717..5d50df56 -- src`.

* **Order record** (`AsyncFiller.OrderInfo`): three storage slots.
  * Amounts are `uint128`. Placing or repricing with a larger one reverts `SafeCastOverflow`.
  * `createdSequence` is `uint48` and `price` is `uint24`.
  * `_store` writes the packed slots in assembly, and `IncomingMatching` stages the first ten members in transient
    storage by position. Both depend on the field order.
* **Price-level queue** (`EligiblePrice`, rewritten): one radix tree per level that packs its own words in assembly.
  * A leaf stores only the order id. The order record holds its rank (bid, then sequence), exact limit, leaf id and
    parent.
  * The rank is derived, so an order must leave the queue before its bid, sequence or price changes, and before its
    record is deleted.
  * An in-place amount change must be followed by `refresh`, which repairs the bounds above the order.
  * Released ids are linked through the freed slots and reused at the same price.
  * Removing an order that is not queued reverts `OrderNotQueued`. Queueing a rank twice reverts; it used to be
    ignored.
* **Matching math**: checked `a * b / c` replaces `Math.mulDiv` where both factors are 128-bit (`mulDivUp`,
  `_crosses`, match amounts, bid settlement).
* **Order ids**: `AsyncOrderLibrary.hashId` hashes in assembly, with the same preimage as before. The hook and
  Router share it.
* **`RadixPriceTree`**: repacked, and no longer used by the hook. Only `MatchingEngine` uses it.
* **Deployment.** The storage layout differs from every deployed hook, so this needs a new deployment. The set of
  linked libraries is unchanged. The scripts gained a Robinhood Chain mainnet wrapper and configuration
  ([#129](https://github.com/asyncswap/contracts/pull/129)).

## Changes between `c9372ff` and `15609717`

* **Flash fills** (#94, #98, #100, #101, #113).
  * `fillOrderWithCallback` gives a filler an order's input as claims and calls `asyncSwapFlashFill`. The filler
    must then hold the owed output (minimum plus any auction premium) as claims.
  * Inside the callback, `fillOrderInCallback` fills more orders and `matchBookInCallback` cranks the book.
  * The code lives in `RouterFlashFills`, which the Router creates and runs by DELEGATECALL from its `fallback` (to
    stay under EIP-170).
  * The filler is recorded in a transient slot of the Router's context. Every fill owes the MEV tax as a
    PoolManager debt, settled at the end, and a surplus is returned as native claims.
  * `src/periphery/AsyncSwapFlashFiller.sol` is a reference filler base.
* **Dutch auctions** (#104, #108). `startAuction` lets a maker add a falling premium above the order's minimum. A
  filler pays the live premium to the maker, on top of the floor:
  * the hook settles the floor before the premium is paid;
  * a native premium is paid as claims;
  * an in-callback fill burns exactly what the Router was paid (`FillAmountMismatch`).
  * The book still matches at the floor.
* **Multi-asset pools** (#94, #95).
  * `MultiAsset` opens pools without the numeraire (for example ETH/TOKEN) only once each token has a numeraire
    pool.
  * It also runs the hook's flash-fill operations (`BEGIN`, `SETTLE`, `FILL`). Trade fees accrue in both
    currencies.
* **Incoming matching.** `IncomingMatching` (a new linked library) matches a new order against the book, moved
  out of `AsyncMatching` to keep bytecode deployable. `TokenTransfers` adds the transfer helpers.
* **Pre-audit fixes** (#114).
  * Taxed Router actions accept surplus `msg.value` and refund it as native claims.
  * New `FeeVault.collectMany`.
  * `ASYNC_FILLER_LOCATION` corrected.
  * Ownership handoff semantics documented.
* **Storage and deployment.** These changes need a new deployment; there is no in-place migration. The hook now
  links `IncomingMatching`, `MultiAsset` and `DutchAuction` in addition to the libraries linked at `c9372ff`.

## What it is

Async Swap is a Uniswap v4 hook that turns swaps into limit orders. Makers escrow their input in the hook as
PoolManager claims and set a minimum output. Orders are good till cancelled. They fill by matching each other, by
permissionless fillers (directly or by flash fill), or against the pool's own liquidity.

* **Pools.** Anyone can open a pool. A numeraire pool pairs the configured stablecoin with an asset that has code
  and uses the dynamic-fee flag. A non-numeraire pool needs both its tokens to have numeraire pools first. The
  owner cannot open, close or configure pools.
* **Book.** Orders sit at v4 tick levels: a bounded outer bitmap, plus a radix-tree queue per level ranking
  exact limit, then escrowed priority bid, then arrival. Exact rational limits decide crossing, at most eight pairs
  per call.
* **Venue choice.** A new order goes first to whichever of the pool and the book offers the better price
  (`TickPrice.poolBeatsLevel`). If the pool's price beats the best opposite level (inside the dynamic-fee window,
  counting the fee a fill back toward the reference would pay), the pool goes first, limited one tick short of that level and inside v4's price range, and the book
  matches the rest. Otherwise the book goes first and the pool must take all of any remainder. A pool fill that
  would leave no active liquidity reverts.
* **Fees.** Book matches and filler fills take 0.02% from what each side receives. Pool fills pay LPs 0.02% and
  the protocol 0.01%, plus the backrun dynamic fee. Flash fills charge no pool fee.
* **Settlement.** Proceeds are mostly claims, redeemed through `TokenClaims`, `NativeClaims` or
  `Router.withdrawClaims`. ERC-20 output of filler fills and full pool fills is paid directly, after the order is
  closed.
* **Router.** The single trusted entry for order creation, and an executor makers cannot revoke.
  * Order creation and fills pay an MEV tax: the transaction's priority fee times `MEV_TAX_GAS`, credited to the
    FeeVault.
  * `MEV_TAX_GAS` is fixed per chain at deployment: 20,000,000 on Unichain, Unichain Sepolia, Base and Elysium
    testnet; 0 on Robinhood Chain, Robinhood testnet and Arc.
  * `msg.value` must cover the deposit plus the tax, and any surplus is refunded as native claims.
  * `multicall` is not payable.

## In scope: protocol contracts, 3,972 nSLOC

nSLOC counts non-blank lines outside comments, the same method as the previous scopes (it reproduces their
per-file counts). There are 29 Solidity source files. A zero line-count delta can still hide a
security-relevant change.

| File | nSLOC | Since `15609717` | Since `c9372ff` | Notes |
|---|---:|---|---|---|
| `src/AsyncSwap.sol` | 535 | changed (+6) | changed (−5) | The hook: pool admission, order creation, venue choice, fills, cancels, signed actions, auctions, flash-fill entry |
| `src/BaseHook.sol` | 171 | unchanged | unchanged | Uniswap v4 hook base |
| `src/FeeVault.sol` | 42 | unchanged | changed (+8) | Holds protocol fees, bids and MEV tax as claims; owner `collect` / `collectMany` |
| `src/ImmutableState.sol` | 13 | unchanged | unchanged | PoolManager reference |
| `src/MatchingEngine.sol` | 188 | unchanged | unchanged | Standalone matching benchmark harness; not deployed |
| `src/NativeClaims.sol` | 32 | unchanged | unchanged | Redeems native-ETH claims |
| `src/Router.sol` | 373 | changed (+1) | changed (+36) | Maker entry points, signatures, multicall, claims, MEV tax and surplus refund |
| `src/RouterFlashFills.sol` | 137 | unchanged | new | Flash-fill module run by DELEGATECALL as the Router; auction premiums |
| `src/TokenClaims.sol` | 34 | unchanged | changed (+1) | Redeems ERC-20 claims |
| `src/interfaces/IAsyncSwapCallback.sol` | 10 | unchanged | new | Flash-fill entry points |
| `src/interfaces/IAsyncSwapFlashFiller.sol` | 6 | unchanged | new | Filler callback |
| `src/interfaces/ISignatureTransfer.sol` | 24 | unchanged | unchanged | Permit2 interface |
| `src/libraries/AsyncFiller.sol` | 410 | changed (+3) | changed (+51) | Order storage, escrow, fills, cancels, bid settlement, flash-fill begin/settle |
| `src/libraries/AsyncMatching.sol` | 435 | changed (0) | changed (−23) | Book-wide pair selection, match amounts, pool fills |
| `src/libraries/ClaimTransfers.sol` | 37 | unchanged | unchanged | Batched claim credits |
| `src/libraries/CurrencySettler.sol` | 28 | unchanged | changed (+2) | Settle/take helpers |
| `src/libraries/DutchAuction.sol` | 68 | unchanged | new | Maker auction premiums |
| `src/libraries/DynamicFeeOrdering.sol` | 71 | unchanged | unchanged | Backrun fee on pool fills |
| `src/libraries/EligiblePrice.sol` | 330 | changed (+249) | changed (+249) | Queue of one price level: radix tree on bid and arrival, with exact-limit bounds per branch |
| `src/libraries/IncomingMatching.sol` | 315 | changed (+7) | new | Matching of incoming orders |
| `src/libraries/MultiAsset.sol` | 150 | unchanged | new | Non-numeraire pools; hook flash-fill operations |
| `src/libraries/OrderSignatures.sol` | 110 | unchanged | unchanged | EIP-712 types |
| `src/libraries/PriorityFeeUpdates.sol` | 36 | changed (−6) | changed (−6) | Funded priority-bid top-ups |
| `src/libraries/RadixPriceTree.sol` | 158 | changed (+22) | changed (+22) | Patricia index, used only by `MatchingEngine`; not deployed |
| `src/libraries/TickBitmap.sol` | 52 | unchanged | unchanged | Bounded bitmap of occupied tick levels |
| `src/libraries/TickPrice.sol` | 59 | unchanged | unchanged | Price keys on v4 ticks; pool-versus-book comparison |
| `src/libraries/TokenTransfers.sol` | 58 | unchanged | new | Token transfer helpers |
| `src/periphery/AsyncSwapFlashFiller.sol` | 57 | unchanged | new | Reference flash-filler base (not trusted by the protocol) |
| `src/types/AsyncOrder.sol` | 33 | changed (+12) | changed (+12) | Order struct and id |

The linked libraries are `AsyncMatching`, `IncomingMatching`, `MultiAsset`, `DutchAuction`, `TickPrice`,
`DynamicFeeOrdering`, `TickBitmap`, `EligiblePrice` and `PriorityFeeUpdates`. Their calls run against hook
storage. CREATE2 addresses depend on the bytecode and on every linked dependency.

### Supporting deployment review

Review these alongside the protocol review:

* `script/deploy.sh` and the per-chain `script/deploy-*.sh` wrappers;
* `script/01_DeployHook.s.sol` and the `00_Deploy*` library scripts;
* `script/DeployTokenClaims.s.sol` and `script/DeployNativeClaims.s.sol`;
* `script/check-contract-sizes.py`, `script/config/chains.json` and `script/config/UniswapAddresses.sol`.

Check:

* library link order and addresses;
* hook flags;
* constructor values, including the per-chain `mevTaxGas`;
* that each Router is paired with its hook;
* bytecode verification.

None of these files count toward the nSLOC total.

## Trust assumptions

* **Owner** (two-step `transferOwnership` / `acceptOwnership`): sweeps tokens sent to the hook by mistake and
  collects fees, bids and MEV tax from `FeeVault`. It cannot open, close or configure pools, or change minimums,
  and it must never be able to take maker escrow. Uncollected fees and sweepable balances pass with the role
  (pre-audit L-01).
* **Router:** the hook trusts its immutable `router` as the only order-creation path, as an executor no maker can
  revoke, for grant-free cancels on a maker's behalf, and for funded priority-fee amendments. `RouterFlashFills`
  runs as the Router; called directly, every hook call reverts.
* **Flash fillers:** anyone, but only the filler recorded in the transient slot may call the in-callback entry
  points, and only during its own callback. Fillers are untrusted code.
* **Executors:** a maker authorizes executors per pool and can revoke any of them except the Router.
* **Fillers, matchers and keepers:** anyone; permissionless.
* **Pool creators:** anyone. A malicious asset must only be able to affect its own pools.
* **Tokens:** the numeraire stablecoin, standard ERC-20s and native ETH. Fee-on-transfer, rebasing and
  recipient-callback (ERC-777-style) tokens are not supported.

## Known issues (do not report)

* **Ways to race without the MEV tax** (Pashov 4, 5, 6, 9): reprice plus `matchBook`, a self-executor pool fill,
  or a direct hook `matchBook`. No user loses funds.
* **A partly matched order can fall behind an equal-priced order** (Pashov 7).
* **Fees round to zero on dust orders** (LSP I-01), only with minimums off.
* **Taxed actions in `multicall` need a transaction with no priority fee**, because `multicall` is not payable.
  (The exact-`msg.value` known issue from the last scope is resolved by pre-audit L-02.)
* **Uncollected fees pass with the owner role** (pre-audit L-01). An outgoing owner must `collectMany` and `sweep`
  first. There is no on-chain list of fee-bearing currencies.

By design:

* Makers cannot revoke the Router.
* Priority bids and top-ups are non-refundable.
* **A top-up is an additive action.** Repeating it in a new transaction spends the delta again. It resets fee-tier
  age, not maker age, and does not invalidate a previously signed cancellation or reprice. A multicall can
  commit a top-up even when matching succeeds with zero fills. These are explicit semantics, not fill guarantees.
* Auction premiums go to the maker on top of the floor; book matches ignore them.
* Proceeds are claims.
* `MatchingEngine.sol` is not deployed.
* `DeployWithdrawalRouter` is testnet-only.
* Release items in `MAINNET_READINESS.md` are operational, not code findings.

The 29 leads in the Pashov review and the leads in the LSP review are unconfirmed trails, not known issues:
confirming or ruling out any of them is in scope.

## Previous reviews

The pre-audit, Lee and Nethermind reports are in this folder; the others are linked at `2739d6c`, the last commit
that tracks them. Every fix has a regression test, in
`test/security/` (including `test/security/poc/` and `test/security/PashovFindings.t.sol`),
`test/nethermind_auditagent/` or `test/formal/RoutingPoolImpact.t.sol`.

| Report | Scope | Result |
|---|---|---|
| [Lee, 33 Labs](https://github.com/asyncswap/contracts/blob/main/audit/lee-audit.md) (2026-05-08) | Earlier design, never launched (`asyncswap/protocol`) | C-01, H-01..H-04, L-02, L-03, I-01 fixed; L-01 works as intended |
| [H-05 follow-up](https://github.com/asyncswap/protocol/blob/dev/audits/H05-native-overpay-stranded.md) (2026-08-08) | Earlier design | H-05 fixed; native reentrancy hardening |
| [AI-assisted review](https://github.com/asyncswap/protocol/blob/dev/audits/claude-audit.md) (2026-10-10) | Earlier design at `760699a` | M-01, M-02, L-01..L-03, I-01, I-03 fixed; I-02 acknowledged |
| Pre-freeze review (2026-10-19) | Matching engine | Unpaid priority bid could freeze a pool: fixed in #9 |
| [Nethermind AuditAgent 1](https://github.com/asyncswap/contracts/blob/main/audit/auditagent_report_1_ae602e60-d592-45ec-92ef-891968f087f0.md) (scan `ae602e60`) | `e04668e` | 12 findings and 2 related issues: all fixed except 8, acknowledged for the harness and fixed live; [status](https://github.com/asyncswap/contracts/blob/main/audit/auditagent_report_1_status.md) |
| [Nethermind AuditAgent 2](https://github.com/asyncswap/contracts/blob/main/audit/auditagent_report_2_e73aa801-4ee2-4796-9bf6-5ee08d526d36.md) (scan `e73aa801`) | Exact pricing, repricing, cancels | 3 findings fixed; [status](https://github.com/asyncswap/contracts/blob/main/audit/auditagent_report_2_status.md) |
| [Formal Mind swarm](https://github.com/asyncswap/contracts/blob/2739d6c/audit/formal-mind.md) | Routing | FM-01 (Medium): best-price routing bypassed better book liquidity; fixed in `550b463` ([report](https://github.com/asyncswap/contracts/blob/2739d6c/audit/FM-01-routing-pool-impact.md)) |
| [LSP security review](https://github.com/asyncswap/contracts/blob/2739d6c/audit/lsp_security_review_2026-11-01.md) (2026-11-01) | `81ba6b8` | M-01, M-02, L-01, L-02 fixed; I-01 acknowledged |
| [Pashov `solidity-auditor`](https://github.com/asyncswap/contracts/blob/2739d6c/audit/pashov_security_review_2026-11-01.md) (2026-11-01, 3 passes) | `7d09cfa` | 1, 2, 3, 8, 10, 11 fixed; 4, 5, 6, 7, 9 acknowledged |
| [Pre-audit, Georgi Trachev](https://github.com/asyncswap/contracts/blob/main/audit/PRE_AUDIT_12_05_26.md) (2026-12-05) | `b7ab5daf` | C-01 fixed in #113; L-01 mitigated, L-02 and I-01 fixed in #114 |

The findings of the Formal Mind, LSP and Pashov reviews, in full:

| Review | ID | Severity | Finding | Status |
|---|---|---|---|---|
| Formal Mind | FM-01 | Medium | Best-price routing compares only the pool spot tick, then swaps the whole order through the pool | Fixed |
| LSP | M-01 | Medium | A leftover signed `SetExecutor` grant from `swapWithSig` can undo a maker's revocation | Fixed |
| LSP | M-02 | Medium | A front-run ask can force a new order onto the book at a worse price than the pool | Fixed |
| LSP | L-01 | Low | A small partial match voids a maker's relayed cancel or reprice | Fixed |
| LSP | L-02 | Low | Pool squatting before a token is deployed disables its asset floor | Fixed |
| LSP | I-01 | Info | Fee rounding on dust remainders (only with minimums off) | Acknowledged |
| Pashov | 1 | 90 | The backrun fee charges the whole output of a fill that crosses the reference tick | Fixed |
| Pashov | 2 | 90 | A dust order at the end key turns off pool fills for the other side | Fixed |
| Pashov | 3 | 85 | The venue choice ignores the dynamic fee | Fixed |
| Pashov | 4 | 85 | A maker that sets itself as executor fills from the pool with no MEV tax | Acknowledged |
| Pashov | 5 | 85 | A direct `updatePrice` makes an old order cross with no MEV tax | Acknowledged |
| Pashov | 6 | 85 | Reprice plus `matchBook` pays no MEV tax | Acknowledged |
| Pashov | 7 | 75 | Ceil rounding on a partial match makes the remainder's limit worse | Acknowledged |
| Pashov | 8 | 75 | A pool-first fill parks the price in an empty range and freezes pool fills | Fixed |
| Pashov | 9 | 75 | Any caller runs the hook's `matchBook` with no unlock and no Router | Acknowledged |
| Pashov | 10 | 75 | A copied executor grant submitted first reverts the relayer's `swapWithSig` | Fixed |
| Pashov | 11 | 75 | The pool-first limit stops one tick past the best resting price | Fixed |

Pashov's column is the reviewer's confidence, not a severity.

## Testing

At the freeze, `forge test` gives **1,359 passing, 0 failing, 0 skipped, 208 suites** (solc 0.8.26, optimizer
10,000 runs, Forge 1.10.1), and CI passes on the frozen commit with Forge 1.8.6. That includes:

* the pinned Unichain fork tests;
* the invariant suites, at 64 runs × depth 64 with fail-on-revert (`foundry.toml`);
* the flash-fill, auction and reprice suites (`FlashFill*.t.sol`, `DutchAuction.t.sol`);
* the pre-audit regressions (`test/security/poc/PremiumReentrancy.t.sol`, `MevTax.t.sol`, `FeeCollect.t.sol`);
* `test/EligiblePrice.t.sol`, which compares the queue with a plain list and walks its whole structure after every
  random operation;
* the `test/formal/` bytecode checks, ported to the new storage layout.

**The Lean proofs were not updated.** Those that cover the order layout, the price-level queue, released ids and
`mulDiv` overflow describe the code before this freeze, so they are not evidence for it.

Runtime sizes (limit 24,576 bytes):

| Contract | Runtime (B) | Headroom (B) |
|---|---:|---:|
| `Router` | 24,555 | 21 |
| `AsyncSwap` | 24,092 | 484 |
| `AsyncMatching` | 21,562 | 3,014 |
| `IncomingMatching` | 19,980 | 4,596 |
| `MultiAsset` | 8,970 | 15,606 |
| `RouterFlashFills` | 7,841 | 16,735 |
| `TickPrice` | 5,204 | 19,372 |
| `FeeVault` | 4,395 | 20,181 |
| `EligiblePrice` | 3,721 | 20,855 |
| `PriorityFeeUpdates` | 3,473 | 21,103 |
| `DynamicFeeOrdering` | 2,896 | 21,680 |
| `DutchAuction` | 1,769 | 22,807 |
| `TickBitmap` | 696 | 23,880 |

The Router and hook have little headroom, so any fix found in the audit may need bytecode moved out.

```sh
git checkout 5d50df56896240ab798e1b60e2a0315b000a3b18
forge build
python3 script/check-contract-sizes.py
forge test
```

## Deployments

No deployment runs this frozen source yet. Existing deployments predate it:

* **Base mainnet** was redeployed with the pre-audit fixes
  ([#116](https://github.com/asyncswap/contracts/pull/116)) and runs the previous code. It is deprecated: do not
  route orders to it.
* **The testnets** (Unichain Sepolia, Robinhood testnet, Elysium testnet) run v2.3.0 or earlier.

See [deployments](/deployments) and [mainnet readiness](https://github.com/asyncswap/contracts/blob/main/MAINNET_READINESS.md).
