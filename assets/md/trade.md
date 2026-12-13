# Trade

Place a limit order, change its price, cancel it, and collect what you are owed. Most people do all of this in the app at [app.asyncswap.org](https://app.asyncswap.org); this page explains what happens and which contract calls the app makes.

## The idea in one paragraph

An order says: *"I sell this much of token A, and I want at least this much of token B."* Those two numbers are your limit price. The hook holds what you sell, and the order waits on the book until someone gives you at least your price. You never get less than your minimum (minus a 0.02% fee), and you can cancel any time for a full refund of what has not filled.

## Place an order

1. **Allow the Router once per pool.** The Router places and fills orders for you, so the hook needs your permission first: call `AsyncSwap.setExecutor(poolId, router, true)`. A relayer can submit this for you from a signature instead (see [Integrate](/integrate#signed-actions)).
2. **Approve the token you sell** to the Router, for the amount you sell (plus your priority bid, if you add one, in the stablecoin).
3. **Call `Router.swap(order, userData)`.** In `order` set the pool, yourself as `owner`, the direction, `amountIn` (what you sell) and `amountOutMin` (the least you accept). `userData` repeats your address, the Router as executor, `amountOutMin` and `priorityFee`.

Your order is matched immediately against the best opposite orders. Whatever is left rests on the book. The hook gives the order a `salt` and emits it in `AsyncOrderCreated`: keep it, you need it to reprice or cancel.

Selling native ETH? Send it as `msg.value` instead of approving.

<details>
  <summary>Details</summary>

  * `order.amountIn` and `amountOutMin` are raw token units. Their ratio is your exact limit; on the book the order sits on the 0.01%-wide price level just below it.
  * `msg.value` must also cover the MEV tax (see [Fees](#fees)). Anything extra comes back to you as ETH claims.
  * The order id is `keccak256(chainId, poolId, owner, zeroForOne, salt)`.
</details>

## Change your price

Call `AsyncSwap.updatePrice(order, newAmountOutMin)` from your own wallet. It needs no Router and no approval. The order moves to its new price level and joins the back of the queue there.

A relayer can also submit a signed price change for you (`updatePriceWithSig`).

## Cancel

Call `Router.cancelOrder(order)`. Everything that has not filled comes back to you, with no fee. Use `Router.cancelAndWithdraw(order)` to also turn native ETH refunds straight into ETH in one step.

Cancelling always works, even if you later revoke other executors.

## Collect what you are owed

Depending on how your order filled, you receive the other token either as **tokens in your wallet** or as **claims** in the Uniswap PoolManager:

| How it filled | You receive |
| --- | --- |
| A filler paid your price | Tokens (native ETH as claims) |
| The pool filled all of it | Tokens (native ETH as claims) |
| Matched with another order, or partly filled by the pool | Claims |
| Cancelled | Tokens (native ETH as claims) |

Claims are a receipt for tokens held by the PoolManager. Turn them into tokens with `Router.withdrawClaims(currencies, amounts)` after approving the Router for those claims on the PoolManager, or batch it with a cancel in `Router.multicall`.

## Fees

| What | Who pays | How much |
| --- | --- | --- |
| Book match or filler fill | Each side, out of what it receives | 0.02% |
| Fill from pool liquidity | The order | 0.02% to LPs + 0.01% to the protocol |
| Backrun of a pool fill | The pool fill that moves the price back | About half the gap it closes ([details](/protocol/dynamic-fee-ordering)) |
| MEV tax | Whoever places or fills, in ETH | Your transaction's priority fee per gas × a fixed gas amount. Zero if you send no priority fee. |
| Cancel, reprice | — | Free (gas only) |

## Optional: pay for priority

Orders at the same price queue by arrival. You can jump ahead of orders at your exact price by adding a **priority bid** in the stablecoin when you place the order, or later with `Router.topUpPriorityFee(order, addedFee)`.

* A nonzero bid must be at least 0.1% of the order's dollar value, and never more than $0.10 is required.
* Bids are not refunded. They are spent as the order fills; what is left goes to the protocol when the order closes.
* A bid only orders equal prices. It never beats a better price and does not guarantee a fill.

More: [Order lifecycle and priority bids](/protocol/order-lifecycle).

## Limits to know

* **Smallest order:** each order must trade at least 0.0001 of a whole token on its token side (on the current deployments there is no dollar minimum).
* **Leftovers below that size** after a partial fill are closed and refunded to you as claims.
* **No expiry.** An order rests until it fills or you cancel it.
* **Pool rules are fixed** when the hook is deployed; no one can change them under your live order.
