# Trade

Say what you want to buy or sell and your price. Your order trades at once with any orders that meet that price, and whatever is left waits in the book until someone fills it or you cancel it.

## Place an order

Call `place(base, quote, isBuy, amount, price)`.

| Input | What it means |
| --- | --- |
| `base` | The token being priced, for example a stock or ETH |
| `quote` | The token it is priced in, for example USDC |
| `isBuy` | `true` to buy `base`, `false` to sell it |
| `amount` | What you pay: `quote` for a buy, `base` for a sell |
| `price` | The worst price you accept. See [how prices are written](integrate.md#prices) |

Approve the AsyncSwap contract to spend the token first. To pay in ETH, use the zero address as the token and send exactly `amount` with the call.

You never get a worse price than the one you set, give or take one unit of rounding. If better orders are waiting, you get their price.

### Example

The book has 10 shares for sale at $250 and 10 more at $252. You place a buy of $10,000 at $251.

1. You buy the 10 shares at $250 for $2,500. They arrive in the same transaction, less the fee.
2. The shares at $252 cost more than your limit, so they stay.
3. Your other $7,500 waits in the book as a buy order at $251.

## Who goes first

The best price is always filled first. At the same price, the earliest order is filled first.

## Get paid

When your order is filled, what you earned waits in the contract until someone calls `claim(order)`. Anyone can call it, and it always pays the order's owner, so an app or a bot can do it for you. You can claim while the order is still partly open.

## Cancel

Call `cancel(order)` at any time. You get back what hasn't sold, and you are paid for what has.

To change your price, cancel and place a new order. It joins the back of the queue at its new price.

Orders don't expire.

## Fees

Each side pays 0.02% of what it receives, rounded up. Placing, claiming and cancelling have no fee besides gas.

## Good to know

- **An order needs someone on the other side.** It fills when another order crosses it or a filler takes it. Uniswap pool liquidity doesn't fill it by itself.
- **Some tokens can't be used.** Tokens that take a fee on each transfer are refused.
- **Balances that change by themselves aren't tracked.** If a token rebases, for example after a stock split, open orders keep their old amount and price. Cancel them first.
