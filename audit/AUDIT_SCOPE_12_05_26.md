# Audit scope: Async Swap (2026-12-05)

Supersedes the [2026-11-05 scope](AUDIT_SCOPE_11_05_26.md), which froze protocol code at `c9372ff`. Findings
and dispositions from earlier reviews carry forward. Passing tests are validation evidence, not a security audit.

- **Repository:** [asyncswap/contracts](https://github.com/asyncswap/contracts)
- **Protocol code frozen at:** commit `8a194e94` on `claude/pre-audit-fixes`
  ([#114](https://github.com/asyncswap/contracts/pull/114)), `src/` tree
  `e1ae189fa5e4ffc5dce62e33776c112757f5d5ba`. PRs are squash-merged, so the commit hash changes when #114 lands
  on `main`, but the `src/` tree hash does not. Check it with `git rev-parse <commit>:src`; any commit where it
  matches has the frozen source. This includes every fix from the
  [2026-12-05 pre-audit](PRE_AUDIT_12_05_26.md).
- **Compiler:** solc 0.8.26, optimizer on (`optimizer_runs = 10_000`); see `foundry.toml`.
- **Builds on:** the Uniswap v4 `PoolManager` (hooks, ERC-6909 claims, dynamic LP fee), Permit2 for signed
  orders, and OpenZeppelin `SafeERC20`, `EIP712`, `SignatureChecker` and `Multicall`.

## Changes since the last freeze (`c9372ff`)

- **Flash fills** (#94, #98, #100, #101, #113).
  - `fillOrderWithCallback` gives a filler an order's input as claims and calls `asyncSwapFlashFill`. The filler
    must then hold the owed output (minimum plus any auction premium) as claims.
  - Inside the callback, `fillOrderInCallback` fills more orders and `matchBookInCallback` cranks the book.
  - The code lives in `RouterFlashFills`, which the Router creates and runs by DELEGATECALL from its `fallback` (to
    stay under EIP-170).
  - The filler is recorded in a transient slot of the Router's context. Every fill owes the MEV tax as a
    PoolManager debt, settled at the end, and a surplus is returned as native claims.
  - `src/periphery/AsyncSwapFlashFiller.sol` is a reference filler base.
- **Dutch auctions** (#104, #108). `startAuction` lets a maker add a falling premium above the order's minimum. A
  filler pays the live premium to the maker, on top of the floor:
  - the hook settles the floor before the premium is paid;
  - a native premium is paid as claims;
  - an in-callback fill burns exactly what the Router was paid (`FillAmountMismatch`).
  - The book still matches at the floor.
- **Multi-asset pools** (#94, #95).
  - `MultiAsset` opens pools without the numeraire (for example ETH/TOKEN) only once each token has a numeraire
    pool.
  - It also runs the hook's flash-fill operations (`BEGIN`, `SETTLE`, `FILL`). Trade fees accrue in both
    currencies.
- **Incoming matching.** `IncomingMatching` (a new linked library) matches a new order against the book, moved
  out of `AsyncMatching` to keep bytecode deployable. `TokenTransfers` adds the transfer helpers.
- **Pre-audit fixes** (#114).
  - Taxed Router actions accept surplus `msg.value` and refund it as native claims.
  - New `FeeVault.collectMany`.
  - `ASYNC_FILLER_LOCATION` corrected.
  - Ownership handoff semantics documented.
- **Storage and deployment.** These changes need a new deployment; there is no in-place migration. The hook now
  links `IncomingMatching`, `MultiAsset` and `DutchAuction` in addition to the libraries linked at the last freeze.

## What it is

Async Swap is a Uniswap v4 hook that turns swaps into limit orders. Makers escrow their input in the hook as
PoolManager claims and set a minimum output. Orders are good till cancelled. They fill by matching each other, by
permissionless fillers (directly or by flash fill), or against the pool's own liquidity.

- **Pools.** Anyone can open a pool. A numeraire pool pairs the configured stablecoin with an asset that has code
  and uses the dynamic-fee flag. A non-numeraire pool needs both its tokens to have numeraire pools first. The
  owner cannot open, close or configure pools.
- **Book.** Orders sit at v4 tick levels: a bounded outer bitmap, plus an inner Patricia priority tree ranking
  exact limit, then escrowed priority bid, then arrival. Exact rational limits decide crossing, at most eight pairs
  per call.
- **Venue choice.** A new order goes first to whichever of the pool and the book offers the better price; see the
  previous scope for the pool-first limit rules, which are unchanged.
- **Fees.** Book matches and filler fills take 0.02% from what each side receives. Pool fills pay LPs 0.02% and
  the protocol 0.01%, plus the backrun dynamic fee. Flash fills charge no pool fee.
- **Settlement.** Proceeds are mostly claims, redeemed through `TokenClaims`, `NativeClaims` or
  `Router.withdrawClaims`. ERC-20 output of filler fills and full pool fills is paid directly, after the order is
  closed.
- **Router.** The single trusted entry for order creation, and an executor makers cannot revoke.
  - Order creation and fills pay an MEV tax: the transaction's priority fee times `MEV_TAX_GAS`, credited to the
    FeeVault.
  - `MEV_TAX_GAS` is fixed per chain at deployment: 20,000,000 on Unichain, Unichain Sepolia, Base and Elysium
    testnet; 0 on Robinhood testnet and Arc.
  - `msg.value` must cover the deposit plus the tax, and any surplus is refunded as native claims.
  - `multicall` is not payable.

## In scope: protocol contracts, 3,678 nSLOC

nSLOC counts non-blank lines outside comments, the same method as the previous scopes (it reproduces their
per-file counts). There are 29 Solidity source files. Changes are relative to `c9372ff`. A zero line-count delta
can still hide a security-relevant change.

| File | nSLOC | Since `c9372ff` | Notes |
|---|---:|---|---|
| `src/AsyncSwap.sol` | 529 | changed (−11) | The hook: pool admission, order creation, venue choice, fills, cancels, signed actions, auctions, flash-fill entry |
| `src/BaseHook.sol` | 171 | unchanged | Uniswap v4 hook base |
| `src/FeeVault.sol` | 42 | changed (+8) | Holds protocol fees, bids and MEV tax as claims; owner `collect` / `collectMany` |
| `src/ImmutableState.sol` | 13 | unchanged | PoolManager reference |
| `src/MatchingEngine.sol` | 188 | unchanged | Standalone matching benchmark harness; not deployed |
| `src/NativeClaims.sol` | 32 | unchanged | Redeems native-ETH claims |
| `src/Router.sol` | 372 | changed (+35) | Maker entry points, signatures, multicall, claims, MEV tax and surplus refund |
| `src/RouterFlashFills.sol` | 137 | new | Flash-fill module run by DELEGATECALL as the Router; auction premiums |
| `src/TokenClaims.sol` | 34 | changed (+1) | Redeems ERC-20 claims |
| `src/interfaces/IAsyncSwapCallback.sol` | 10 | new | Flash-fill entry points |
| `src/interfaces/IAsyncSwapFlashFiller.sol` | 6 | new | Filler callback |
| `src/interfaces/ISignatureTransfer.sol` | 24 | unchanged | Permit2 interface |
| `src/libraries/AsyncFiller.sol` | 407 | changed (+48) | Order storage, escrow, fills, cancels, bid settlement, flash-fill begin/settle |
| `src/libraries/AsyncMatching.sol` | 435 | changed (−23) | Book-wide pair selection, match amounts, pool fills |
| `src/libraries/ClaimTransfers.sol` | 37 | unchanged | Batched claim credits |
| `src/libraries/CurrencySettler.sol` | 28 | changed (+2) | Settle/take helpers |
| `src/libraries/DutchAuction.sol` | 68 | new | Maker auction premiums |
| `src/libraries/DynamicFeeOrdering.sol` | 71 | unchanged | Backrun fee on pool fills |
| `src/libraries/EligiblePrice.sol` | 81 | unchanged | Exact-price subtree summaries and eligible-order search |
| `src/libraries/IncomingMatching.sol` | 308 | new | Matching of incoming orders |
| `src/libraries/MultiAsset.sol` | 150 | new | Non-numeraire pools; hook flash-fill operations |
| `src/libraries/OrderSignatures.sol` | 110 | unchanged | EIP-712 types |
| `src/libraries/PriorityFeeUpdates.sol` | 42 | unchanged | Funded priority-bid top-ups |
| `src/libraries/RadixPriceTree.sol` | 136 | unchanged | Patricia index of inner priority keys |
| `src/libraries/TickBitmap.sol` | 52 | unchanged | Bounded bitmap of occupied tick levels |
| `src/libraries/TickPrice.sol` | 59 | unchanged | Price keys on v4 ticks; pool-versus-book comparison |
| `src/libraries/TokenTransfers.sol` | 58 | new | Token transfer helpers |
| `src/periphery/AsyncSwapFlashFiller.sol` | 57 | new | Reference flash-filler base (not trusted by the protocol) |
| `src/types/AsyncOrder.sol` | 21 | unchanged | Order struct and id |

The linked libraries are `AsyncMatching`, `IncomingMatching`, `MultiAsset`, `DutchAuction`, `TickPrice`,
`DynamicFeeOrdering`, `TickBitmap`, `EligiblePrice` and `PriorityFeeUpdates`. Their calls run against hook
storage. CREATE2 addresses depend on the bytecode and on every linked dependency.

### Supporting deployment review

Review these alongside the protocol review:
- `script/deploy.sh` and the per-chain `script/deploy-*.sh` wrappers;
- `script/01_DeployHook.s.sol` and the `00_Deploy*` library scripts;
- `script/DeployTokenClaims.s.sol` and `script/DeployNativeClaims.s.sol`;
- `script/check-contract-sizes.py`, `script/config/chains.json` and `script/config/UniswapAddresses.sol`.

Check:
- library link order and addresses;
- hook flags;
- constructor values, including the per-chain `mevTaxGas`;
- that each Router is paired with its hook;
- bytecode verification.

None of these files count toward the nSLOC total.

## Trust assumptions

- **Owner** (two-step `transferOwnership` / `acceptOwnership`): sweeps tokens sent to the hook by mistake and
  collects fees, bids and MEV tax from `FeeVault`. It cannot open, close or configure pools, or change minimums,
  and it must never be able to take maker escrow. Uncollected fees and sweepable balances pass with the role
  (pre-audit L-01).
- **Router:** the hook trusts its immutable `router` as the only order-creation path, as an executor no maker can
  revoke, for grant-free cancels on a maker's behalf, and for funded priority-fee amendments. `RouterFlashFills`
  runs as the Router; called directly, every hook call reverts.
- **Flash fillers:** anyone, but only the filler recorded in the transient slot may call the in-callback entry
  points, and only during its own callback. Fillers are untrusted code.
- **Executors:** a maker authorizes executors per pool and can revoke any of them except the Router.
- **Fillers, matchers and keepers:** anyone; permissionless.
- **Pool creators:** anyone. A malicious asset must only be able to affect its own pools.
- **Tokens:** the numeraire stablecoin, standard ERC-20s and native ETH. Fee-on-transfer, rebasing and
  recipient-callback (ERC-777-style) tokens are not supported.

## Known issues (do not report)

- **Ways to race without the MEV tax** (Pashov 4, 5, 6, 9): reprice plus `matchBook`, a self-executor pool fill,
  or a direct hook `matchBook`. No user loses funds.
- **A partly matched order can fall behind an equal-priced order** (Pashov 7).
- **Fees round to zero on dust orders** (LSP I-01), only with minimums off.
- **Taxed actions in `multicall` need a transaction with no priority fee**, because `multicall` is not payable.
  (The exact-`msg.value` known issue from the last scope is resolved by pre-audit L-02.)
- **Uncollected fees pass with the owner role** (pre-audit L-01). An outgoing owner must `collectMany` and `sweep`
  first. There is no on-chain list of fee-bearing currencies.

By design:

- Makers cannot revoke the Router.
- Priority bids and top-ups are non-refundable.
- Auction premiums go to the maker on top of the floor; book matches ignore them.
- Proceeds are claims.
- `MatchingEngine.sol` is not deployed.
- `DeployWithdrawalRouter` is testnet-only.
- Release items in `MAINNET_READINESS.md` are operational, not code findings.

## Previous reviews

| Report | Scope | Result |
|---|---|---|
| [Pre-audit, Georgi Trachev](PRE_AUDIT_12_05_26.md) (2026-12-05) | `b7ab5daf` | C-01 fixed in #113; L-01 mitigated, L-02 and I-01 fixed in #114 |
| Earlier reviews (33 Labs, Nethermind AuditAgent, Formal Mind, LSP, Pashov) | Up to `c9372ff` | See the [2026-11-05 scope](AUDIT_SCOPE_11_05_26.md#previous-reviews) |

## Testing

At the freeze, `forge test` gives **1,291 passing, 0 failing, 0 skipped, 204 suites** (solc 0.8.26, optimizer 10,000 runs; run locally with `--skip script` on a newer Forge, see below). That includes:
- the pinned Unichain fork tests;
- the flash-fill, auction and reprice suites (`FlashFill*.t.sol`, `DutchAuction.t.sol`);
- the pre-audit regressions (`test/security/poc/PremiumReentrancy.t.sol`, `MevTax.t.sol`, `FeeCollect.t.sol`);
- the `test/formal/` bytecode checks. Their `setExecutor` refinements were updated in this freeze for the
  trusted-Router rule; they previously failed whenever the fuzzer drew the Router's address.

Runtime sizes (limit 24,576 bytes):

| Contract | Runtime (B) | Headroom (B) |
|---|---:|---:|
| `Router` | 24,562 | 14 |
| `AsyncSwap` | 24,469 | 107 |
| `AsyncMatching` | 24,101 | 475 |
| `IncomingMatching` | 22,485 | 2,091 |
| `MultiAsset` | 9,581 | 14,995 |
| `RouterFlashFills` | 7,841 | 16,735 |
| `PriorityFeeUpdates` | 6,811 | 17,765 |
| `TickPrice` | 5,204 | 19,372 |
| `FeeVault` | 4,395 | 20,181 |
| `DynamicFeeOrdering` | 2,896 | 21,680 |
| `EligiblePrice` | 1,966 | 22,610 |
| `DutchAuction` | 1,658 | 22,918 |
| `TickBitmap` | 696 | 23,880 |

The Router, hook and matcher have little headroom, so any fix found in the audit may need bytecode moved out.

Newer Forge releases resolve `solmate/` differently and fail to compile `script/02_InitializePool.s.sol`. That is a
script-only issue; build and test with `--skip script` until the remapping is pinned.

```sh
git checkout <commit where git rev-parse HEAD:src = e1ae189fa5e4ffc5dce62e33776c112757f5d5ba>
forge build
python3 script/check-contract-sizes.py
forge test
```

## Deployments

No deployment runs this frozen source yet. Existing deployments predate it:
- **Base mainnet** was deployed at `b7ab5daf` (#112), **before the C-01 fix**. Treat it as vulnerable to C-01: do
  not route funds through it, and retire or redeploy it.
- **The testnets** (Unichain Sepolia, Robinhood testnet, Elysium testnet) run v2.3.0 or earlier.

See [deployments](../docs/deployments.md) and [mainnet readiness](../MAINNET_READINESS.md).
