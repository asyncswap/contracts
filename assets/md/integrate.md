# Integrate

Add on-chain limit orders to a wallet, app, bot or AI agent. Everything goes through two contracts: the **Router** for actions and the **hook** (`AsyncSwap`) for reads.

## 1. Get the addresses

Every chain's hook, Router, PoolManager, stablecoin and hook start block are in one file: [`/deployments.json`](https://docs.asyncswap.org/deployments.json). Human-readable: [Deployments](/deployments). The per-chain registries in [`deployments/`](https://github.com/asyncswap/contracts/blob/main/deployments) are the source of truth.

## 2. Read the book

All reads are `view` calls on the hook:

| Question | Call |
| --- | --- |
| Best order on one side | `bestOrder(poolId, isBuy)` → found, priceKey, orderId, maker |
| Orders at one price level | `orderBookLevel(poolId, isBuy, priceKey)` → head, tail, count |
| One order's terms | `orderBookOrder(poolId, orderId)` or `asyncOrderInfo(poolId, orderId)` |
| Smallest order a pool accepts | `minAssetAmount(poolId)`, `minOrder()` |
| Can the Router act for a maker? | `isExecutor(poolId, maker, router)` |

`isBuy` is true for orders that pay the stablecoin to buy the token. `priceKey` is a sortable level key, not a human price.

## 3. Act

| Action | Call | Notes |
| --- | --- | --- |
| Allow the Router (once per maker per pool) | `AsyncSwap.setExecutor(poolId, router, true)` | Or signed, below |
| Place an order | `Router.swap(order, userData)` | Caller must be the maker |
| Place an order for a maker, gasless | `Router.swapWithSig(order, permit, grant)` | Permit2 signature; not for native input |
| Reprice | `AsyncSwap.updatePrice(order, newMin)` / `updatePriceWithSig` | Maker or signed |
| Add to a priority bid | `Router.topUpPriorityFee(order, addedFee)` | Maker only |
| Cancel | `Router.cancelOrder` / `cancelAndWithdraw` / `cancelWithSig` | Full refund, no fee |
| Fill | `Router.fillOrder` / `fillOrderWithCallback` | See [Fill and keep](/fill) |
| Withdraw claims to the wallet | `Router.withdrawClaims(currencies, amounts)` | Approve the Router for the claims first |
| Several of the above at once | `Router.multicall(calls)` | Atomic; not payable |

Step-by-step call sequences with diagrams: [Contract call sequences](/protocol/contract-call-sequences).

## Signed actions

Makers can sign instead of sending transactions, so a relayer pays gas and the wallet shows a readable message.

| Message | Verified by | EIP-712 domain |
| --- | --- | --- |
| Order (Permit2 witness for `swapWithSig`) | Permit2 | Permit2 |
| `SetExecutor`, `UpdatePrice` | Hook | `AsyncSwap`, version `1` |
| `CancelOrder` | Router | `AsyncSwap Router`, version `1` |

All three hook and Router messages share one nonce space per maker. A maker revokes an unsent signature with `AsyncSwap.invalidateNonce(nonce)`. Type strings and replay rules: [Signed price changes](/protocol/repricing-signatures) and [`OrderSignatures.sol`](https://github.com/asyncswap/contracts/blob/main/src/libraries/OrderSignatures.sol).

`swapWithSig` takes an optional signed `SetExecutor` grant, so a maker's first gasless order on a pool needs no separate transaction.

## Events

Index the hook from its start block. The events that rebuild the book:

| Event | Meaning |
| --- | --- |
| `AsyncOrderCreated(poolId, orderId, owner, zeroForOne, amountIn, amountOutMin, salt)` | New order; keep the `salt` |
| `AsyncOrdersMatched(poolId, sellOrderId, buyOrderId, assetAmount, numeraireAmount)` | Two orders traded |
| `AsyncOrderFilled(poolId, orderId, filler, amountIn, amountOutMin)` | A filler took an order |
| `AsyncOrderLiquidityFilled(poolId, orderId, maker, amountIn, amountOut)` | The pool filled an order |
| `AsyncOrderPriceUpdated(poolId, orderId, oldMin, newMin)` | Repriced |
| `AsyncOrderPriorityFeeUpdated(poolId, orderId, addedFee, newFee)` | Bid topped up |
| `AsyncOrderCancelled(poolId, orderId, owner, amountIn)` | Cancelled and refunded |

Fee events (`OrderFeeAccrued`, `PriorityFeeForfeited`, `DynamicFeeCharged`, and the Router's `MevTaxPaid`) show where every fee went. The hook's storage is the source of truth; events let you rebuild it.

## For AI agents

The docs site publishes [`llms.txt`](https://docs.asyncswap.org/llms.txt), and the public API is at [api.asyncswap.org](https://api.asyncswap.org). An agent can do everything above with the same calls: a common pattern is `topUpPriorityFee` plus `matchBook` in one `multicall` ([example](/protocol/priority-fee-top-ups)).

## Things that trip people up

* **Forgetting `setExecutor`.** The first order on each pool reverts `NotAuthorizedExecutor` until the maker allows the Router.
* **`userData` must agree with `order`:** same owner, the Router as executor, same `amountOutMin` and `priorityFee`.
* **Losing the salt.** Reprices, cancels and fills need it; it is only in the `AsyncOrderCreated` event.
* **`msg.value` and the MEV tax.** Taxed calls need the tax on top of any native deposit. Inside `multicall`, which is not payable, send the transaction with no priority fee.
* **Proceeds as claims.** Matched orders pay out as PoolManager claims; show them to the user and offer `withdrawClaims`.
