# Fill and keep

Every order on the book is public, and anyone can fill it. This page is for fillers, market makers, arbitrage bots and keepers.

## Ways to earn from the book

| Job | Call | What you get |
| --- | --- | --- |
| Fill an order with your own tokens | `Router.fillOrder` | The order's input, at the maker's price |
| Fill an order with no inventory | `Router.fillOrderWithCallback` | Same, funded inside the transaction |
| Fill an order from the pool's liquidity | `Router.fillFromPoolLiquidity` | Nothing directly: the maker gets the pool's price |
| Continue matching a crossed book | `Router.matchBook` | Nothing directly: keeps the market working |

Anyone can call all of them. None needs permission from the maker.

## Fill with your own tokens

You pay the maker exactly their minimum and receive everything they put in.

1. Read the order's live terms with `AsyncSwap.asyncOrderInfo(poolId, orderId)`: input left and minimum output.
2. Approve the Router for that minimum, in the token the maker wants.
3. Call `Router.fillOrder(order, maxPrice, "")`.

You receive the maker's input less 0.02%; the maker receives their minimum less 0.02%. Fills are all or nothing on what is left of the order.

Two guards protect you:

- `maxPrice` caps what you pay, in case the maker raises their price just before your transaction.
- `order.amountIn` is the least input you accept, in case the order was partly matched just before your transaction.

Paying in native ETH? Send the minimum (plus the MEV tax) as `msg.value`; any extra comes back as ETH claims.

## Fill with no inventory (flash fill)

A flash fill hands you the maker's input first, lets you do anything with it, and only then asks for the maker's price. For example: receive 10 tokens, sell them on any Uniswap v4 pool for more than the maker wants, pay the maker, keep the difference.

1. Write a contract that inherits [`AsyncSwapFlashFiller`](../src/periphery/AsyncSwapFlashFiller.sol) and implement `_route`: turn the input claims into at least the owed output claims.
2. Call `fill(order, maxPrice, data)` on it. It calls `Router.fillOrderWithCallback` for you, approves the Router for what the maker is owed, and pays the MEV tax from its ETH balance.

Inside `_route` you can also fill more orders (`fillOrderInCallback`) and match the book (`matchBookInCallback`), all in one transaction. Nothing has to be funded up front, but everything must balance when it ends.

Full walkthrough: [Flash fills](flash-fills.md).

## Dutch auctions

A maker can start an auction on a resting order: for a set number of blocks, a flash filler pays a premium above the order's minimum, falling to zero. While the premium is live, a plain `fillOrder` is refused. Read the current premium with `AsyncSwap.auctionPremium(order)`. Book matches and pool fills during an auction pay only the minimum. More: [Dutch auctions](dutch-auction.md).

## Keep the book moving

- **`Router.matchBook(key, maxMatches)`** matches up to 8 crossing pairs per call. New orders match automatically, but a large arrival can leave crossing orders behind after its 8 matches. Its remainder then waits on the book for this call; the pool does not fill it past those better orders.
- **`Router.fillFromPoolLiquidity(order)`** tries to fill a resting order from the pool when the pool's price now beats the order's limit. If the pool cannot fill all of it at the maker's minimum, or the book still crosses the order (run `matchBook` first), nothing changes and the call does not revert.

## The MEV tax

Placing and filling orders (`swap`, `swapWithSig`, `fillOrder`, `fillFromPoolLiquidity`, each flash fill) pays an MEV tax in ETH to the protocol: your transaction's priority fee per gas × a fixed gas amount per chain. Send no priority fee and you pay nothing. Racing other bots by bidding priority mostly pays the protocol, not the sequencer.

- Read it for your transaction with `Router.mevTax()`, or `mevTaxFor(fills)` for a flash fill.
- Overpaying is safe: the surplus comes back as ETH claims.

## Finding orders

- Best price on each side: `AsyncSwap.bestOrder(poolId, isBuy)`.
- One price level: `orderBookLevel(poolId, isBuy, priceKey)`; one order: `orderBookOrder(poolId, orderId)`.
- Or follow events from the hook's start block (see [Integrate](integrate.md#events)).
