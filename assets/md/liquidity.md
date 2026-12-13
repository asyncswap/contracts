# Provide liquidity

Async Swap pools are ordinary Uniswap v4 pools with the hook attached. The book and the pool work together: orders trade with each other first, and the pool fills an order when its price beats the book.

## Open a pool

Anyone can open a pool. Initialize it on the Uniswap v4 PoolManager with:

* the Async Swap hook as `hooks`,
* the dynamic-fee flag as `fee` (the hook sets the fee per fill),
* the chain's dollar stablecoin as one of the two tokens (USDC, or Paxos USDG on Robinhood Chain).

That's all: the order book for the pool exists from the first block, and no one has to seed liquidity before orders can trade.

<details>
  <summary>Pools without the stablecoin</summary>

  A pool of two other tokens (for example ETH/TOKEN) can be opened once both tokens already have a stablecoin pool on the hook with the same tick spacing. On such a pool `currency1` is the quote side and priority bids are not allowed. More: [Flash fills and non-numeraire pools](/protocol/flash-fills).
</details>

## Add liquidity

Add positions the usual way, through Uniswap's PositionManager or any v4 liquidity tool. The hook allows every position; it does not take a cut of your liquidity.

## What LPs earn

| Source | When | LPs get |
| --- | --- | --- |
| Pool fills | An order fills from the pool because the pool's price beats the book | 0.02% LP fee on the fill |
| Backrun fees | A pool fill moves the price back within 2 blocks of an earlier one | Half of a fee worth about half the price gap it closes, donated to in-range LPs |

The backrun fee is the part that differs from a plain pool. Normally whoever trades the price back after a large swap keeps that profit, and LPs absorb the loss. Here the trade back pays a dynamic fee, and half of it goes to the LPs in range. More: [Dynamic fee ordering](/protocol/dynamic-fee-ordering).

## What LPs should know

* **Orders do not trade on the curve when they are placed.** A new order takes the swap off the curve and goes to the book. The pool only trades when it fills an order at or better than the maker's limit.
* **The book goes first unless the pool is better.** The pool fills a new order ahead of the book only while its price beats the best resting order, and then never past that order's price.
* **The pool fill fee is fixed at 0.02%** while the hook fills an order, and the pool's previous fee is restored right after.
* **Book matches and filler fills don't touch the pool.** They do not move the pool price and pay LPs nothing.
