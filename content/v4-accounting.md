# Built on Uniswap v4 accounting

How the hook uses v4 custom accounting and flash accounting, where funds are held, the hook's permissions, and how the matching engine orders the book. For the trader's view, start with [Trade](trade.md).

Async Swap uses v4's two accounting primitives together: custom accounting decides how an order executes, and flash accounting makes every step of its life settle as net deltas inside one PoolManager unlock.

## Custom accounting

The hook enables `beforeSwapReturnDelta`. In `beforeSwap` it takes the full exact input as ERC-6909 claims and returns `toBeforeSwapDelta(-amountSpecified, 0)`, so the PoolManager treats the whole swap as consumed by the hook. The pool's curve is never touched by order creation. The hook, not the AMM, decides execution: the order rests on the book, matches opposite orders, fills from pool liquidity through a guarded self-call, or is taken by a filler. `afterSwapReturnDelta` is not used.

## Flash accounting

Every Router action runs inside a single `PoolManager.unlock`: `swap`, `swapWithSig`, `fillOrder`, `matchBook`, `fillFromPoolLiquidity`, `cancelOrder`, `cancelWithSig`, `cancelAndWithdraw`, `withdrawClaims` and `topUpPriorityFee`. Within the unlock, balances are running deltas. Escrow, matching of up to eight pairs, protocol fees, LP donations and maker payouts move through `take`, `settle`, `mint`, `burn` and `donate`, and only net amounts settle when the unlock closes. If any operation leaves a nonzero delta, the whole transaction reverts.

## Custody and claims

Maker escrow stays in the PoolManager as ERC-6909 claims owned by the hook, and protocol fees are claims owned by the FeeVault. Book matches and partial pool fills pay makers in claims (`ClaimTransfers`); filler fills, full pool fills and cancels pay ERC-20 directly and native ETH as claims. Claims are redeemed through `NativeClaims`, `TokenClaims` or `Router.withdrawClaims`. There is no separate vault or custody contract.

## Hook permissions

| Permission | Use |
| --- | --- |
| `beforeInitialize` | Requires a USDC (numeraire) side and the dynamic-fee flag, and seeds the pool's book settings. |
| `beforeAddLiquidity` | Allows LP positions, which supply the inventory for pool fills. |
| `beforeSwap` | Validates the order and the Router's executor authorization, and records the order. |
| `beforeSwapReturnDelta` | Custom accounting: hands the full input to the hook instead of the curve. |

No after-hooks are used.

## Matching engine

Book matching prioritizes price, with higher escrowed USDC bids breaking same-price ties and earlier submissions breaking equal-bid ties. Price levels sit on Uniswap v4 ticks and are found through a three-level occupancy bitmap; within a level, a radix tree ranks orders by priority bid and arrival, with exact-limit summaries so the best crossing order is found in one walk. Matching processes up to eight pairs per call and combines claim transfers; `matchBook(key, maxMatches)` lets anyone continue it.

## Application-specific sequencing

Applications can schedule their own submissions, cancellations, and top-ups, but the shared book still ranks by price, USDC priority bid, then arrival time. `Router.multicall` can bundle actions; application-side scheduling does not guarantee execution.
