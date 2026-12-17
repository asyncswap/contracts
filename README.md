![Async Swap](docs/assets/async-swap-banner.png)

# Async Swap

Sell any size at your price, to another person.

1. **Place an order.** Deposit what you're selling and say what you want for it.
2. **Anyone fills it**, in full or in part, at exactly that price. A $5M order can be one transaction.
3. **Cancel any time** and take back what hasn't sold.

Each side pays 0.02% of what it receives. There is no admin, no upgrade and no pause.

## The contract

Everything is in [`src/AsyncSwap.sol`](src/AsyncSwap.sol).

| Function | Who | What it does |
| --- | --- | --- |
| `place(input, output, amountIn, amountOut)` | Maker | Deposits the input and opens an order |
| `cancel(order)` | Maker | Returns what is left |
| `fill(order, amount, data)` | Anyone | Buys up to `amount` at the order's price |
| `collect(currency)` | Anyone | Sends fees to the fixed fee recipient |

An order is identified by the hash of its terms, so nobody can change them. To change the price, cancel and place again.

**Fillers don't need money up front.** Pass `data` and implement [`IFiller`](src/IFiller.sol): you get the input first,
sell it anywhere, and then pay. The tests have two examples: [selling into a Uniswap pool and filling two orders
against each other](test/AsyncSwap.t.sol).

**It is also a Uniswap v4 hook.** In a pool that uses it, a swap with `hookData = abi.encode(owner, amountOut)` places an
order. The swapper gets nothing back at once, so the router's minimum output must be zero. A swap without hook data is a
normal Uniswap swap.

## What it leaves to others

- **Order ranking and matching.** The contract doesn't choose which order is filled. Fillers do.
- **ETH.** Use WETH.
- **Tokens that charge a fee on transfer** can't be deposited.
- **Token balances that rebase**, for example after a stock split. The order's price and amount do not adjust.

## Develop

```sh
forge soldeer install
forge test
POOL_MANAGER=0x… FEE_RECIPIENT=0x… forge script script/Deploy.s.sol --rpc-url <rpc>   # simulates only
```

The contract is **unaudited**. `docs/`, `audit/`, `site/`, `deployments/` and `MAINNET_READINESS.md` still describe the
earlier v2 protocol, which is what the testnets run.
