![Async Swap](docs/assets/async-swap-banner.png)

# Async Swap

Async Swap is a limit-order book inside Uniswap v4. You name the price you want, and your order waits on the book until someone meets it or you cancel it. Size does not move your price: a large order fills against other orders at their prices, in pieces if needed, instead of sliding down a curve.

Every pool pairs a token with a dollar stablecoin, so every price on the book is a dollar price. Funds stay in the Uniswap v4 PoolManager the whole time, and every order is public on-chain.

## How it works

1. **You place an order.** Say how much you sell and the least you will accept. The hook holds your funds and puts the order on the book.
2. **It matches right away if it can.** If someone is already offering your price or better, the two orders trade at the resting order's price.
3. **Whatever is left waits.** It fills later when a new order crosses it, when the pool's own liquidity beats the book, or when any filler pays your price. Until then you can reprice it or cancel it for a full refund.

Orders are good till cancelled: there is no expiry.

## Start here

| I want to… | Read |
| --- | --- |
| Place, reprice or cancel an order | [Trade](docs/trade.md) |
| Fill orders or keep the book moving | [Fill and keep](docs/fill.md) |
| Open a pool or provide liquidity | [Provide liquidity](docs/liquidity.md) |
| Build an app, bot or agent on it | [Integrate](docs/integrate.md) |
| Find contract addresses | [Deployments](docs/deployments.md) |

## How it works, in depth

For auditors and protocol engineers:

- [Built on Uniswap v4 accounting](docs/v4-accounting.md): custom and flash accounting, custody, hook permissions, the matching engine.
- [Protocol overview](docs/protocol.md): components, where funds live, authorization, module layout.
- [Order lifecycle and priority bids](docs/order-lifecycle.md), [Contract call sequences](docs/contract-call-sequences.md), [Price keys and crossing](docs/price-key-crossing.md).
- [Dynamic fee ordering](docs/dynamic-fee-ordering.md), [Flash fills](docs/flash-fills.md), [Dutch auctions](docs/dutch-auction.md), [Priority-fee top-ups](docs/priority-fee-top-ups.md), [Signed price changes](docs/repricing-signatures.md).
- [Large-swap research series](https://x.com/asyncswap/article/2120701882377060839).

Published at **[docs.asyncswap.org](https://docs.asyncswap.org)**, with a contract reference generated from the NatSpec in `src/`.

## Develop

```sh
forge soldeer install
FOUNDRY_INVARIANT_RUNS=64 FOUNDRY_INVARIANT_DEPTH=64 forge test --use solar
```

Deployment scripts, linked libraries and verification: [Build and deploy](docs/build-and-deploy.md). The contracts are unaudited; mainnet is subject to [audit and readiness checks](MAINNET_READINESS.md).
