![Async Swap](/assets/async-swap-banner.png)

# Async Swap

Async Swap is a Uniswap v4 hook that adds bids and asks to the pool. Every swap is a limit order: it fills against the best resting bid or ask, or the pool's liquidity if that's better, and the remainder rests on the book until filled or cancelled.

Every pool pairs a token with a dollar stablecoin, so every price on the book is a dollar price. Funds stay in the Uniswap v4 PoolManager the whole time, and every order is public on-chain.

## How it works

1. **You place an order.** Say how much you sell and the least you will accept. The hook holds your funds and puts the order on the book.
2. **It matches right away if it can.** If someone is already offering your price or better, the two orders trade at the resting order's price.
3. **Whatever is left waits.** It fills later when a new order crosses it, when the pool's own liquidity beats the book, or when any filler pays your price. Until then you can reprice it or cancel it for a full refund.

Orders are good till cancelled: there is no expiry.

## Start here

| I want to… | Read |
| --- | --- |
| Place, reprice or cancel an order | [Trade](/trade) |
| Fill orders or keep the book moving | [Fill and keep](/fill) |
| Open a pool or provide liquidity | [Provide liquidity](/liquidity) |
| Build an app, bot or agent on it | [Integrate](/integrate) |
| Find contract addresses | [Deployments](/deployments) |

## How it works, in depth

For auditors and protocol engineers:

* [Built on Uniswap v4 accounting](/protocol/v4-accounting): custom and flash accounting, custody, hook permissions, the matching engine.
* [How it works](/protocol/overview): components, where funds live, placing an order, authorization.
* [Order lifecycle and priority bids](/protocol/order-lifecycle), [Contract call sequences](/protocol/contract-call-sequences), [Price keys and crossing](/protocol/price-key-crossing).
* [Dynamic fee ordering](/protocol/dynamic-fee-ordering), [Flash fills](/protocol/flash-fills), [Dutch auctions](/protocol/dutch-auction), [Priority-fee top-ups](/protocol/priority-fee-top-ups), [Signed price changes](/protocol/repricing-signatures).
* [Audit scope](/audit/scope) and the [contract reference](/reference), generated from the NatSpec in `src/`.

## Status

The contracts are on [`asyncswap/contracts`](https://github.com/asyncswap/contracts) `main`, and these docs rebuild from it on every change. Every finding of the previous reviews is fixed or acknowledged; see the [audit scope](/audit/scope).
