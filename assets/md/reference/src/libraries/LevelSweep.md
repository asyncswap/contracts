# LevelSweep

[Git Source](https://github.com/asyncswap/contracts/blob/5581f64e508057a924dc469fc9fba531dfddbcb9/src/libraries/LevelSweep.sol)

**Title:** LevelSweep

Prototype: fill the best orders at one price level at once, as many as the taker can pay for, at a cost that
grows with the depth of the level's tree and not with the number of orders. The sweeper is settled
immediately. The makers' proceeds stay in the hook's claims, and each maker's order record is the receipt
for them (`claim`).

<i>
  After Warp's on-chain matching engine (Poon and Jeffrey, SBC 2023); the tree is `EligiblePrice`.
  Public library calls use DELEGATECALL, so the book and the claims stay in the hook.
</i>

## Functions

<a id="take-asyncfiller-state-asyncfiller-book-poolid-bytes32-asyncfiller-orderinfo" />

### take

Sweep the best level opposite `taker` if every order in it crosses.

<i>
  A strictly better key crosses every order in the level (keys are monotone in the exact limit), so no limit
  inside it is read. Orders on the taker's own tick may not all cross: they are left to pairwise matching.
  The older order of a pair sets its price, so the sweep takes only orders created before the taker: each of
  them is the maker and fills at its own limit. The caller settles and reduces the taker.
</i>

```solidity
function take(
        AsyncFiller.State storage self,
        AsyncFiller.Book storage book,
        PoolId poolId,
        bytes32 takerId,
        AsyncFiller.OrderInfo memory taker
    ) public returns (EligiblePrice.Swept memory swept);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `AsyncFiller.State` |  |
| book | `AsyncFiller.Book` |  |
| poolId | `PoolId` |  |
| takerId | `bytes32` |  |
| taker | `AsyncFiller.OrderInfo` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| swept | `EligiblePrice.Swept` |  |

<a id="isswept-asyncfiller-state-asyncfiller-book-bytes32" />

### isSwept

Whether the order was filled by a sweep and not claimed yet.

```solidity
function isSwept(AsyncFiller.State storage self, AsyncFiller.Book storage book, bytes32 id)
        public
        view
        returns (bool);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `AsyncFiller.State` |  |
| book | `AsyncFiller.Book` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `bool` |  |

<a id="liveorder-asyncfiller-state-asyncfiller-book-bytes32" />

### liveOrder

The order record's three storage words, or zeros if it is closed, swept orders included.

```solidity
function liveOrder(AsyncFiller.State storage self, AsyncFiller.Book storage book, bytes32 id)
        public
        view
        returns (uint256 terms, uint256 amounts, uint256 queue);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `AsyncFiller.State` |  |
| book | `AsyncFiller.Book` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| terms | `uint256` |  |
| amounts | `uint256` |  |
| queue | `uint256` |  |

<a id="claim-asyncfiller-state-asyncfiller-book-poolkey-bytes32" />

### claim

Pay swept orders their minimum output less the trade fee, always to the maker, settle their bids to the
vault, and delete them.

<i>
  Permissionless, so anyone can settle makers in bulk. Skips ids that are live, unknown or already claimed,
  so one claim cannot make another's batch revert. Claim transfers run no recipient code.
</i>

```solidity
function claim(
        AsyncFiller.State storage self,
        AsyncFiller.Book storage book,
        PoolKey calldata key,
        bytes32[] calldata ids
    ) public;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `AsyncFiller.State` |  |
| book | `AsyncFiller.Book` |  |
| key | `PoolKey` |  |
| ids | `bytes32[]` |  |

<a id="_paymaker-asyncfiller-state-poolkey-bytes32" />

### \_payMaker

<i>
  Delete swept order `id` and pay its maker. Returns what the vault is owed in each currency.
</i>

```solidity
function _payMaker(AsyncFiller.State storage self, PoolKey calldata key, bytes32 id)
        private
        returns (uint256 fee0, uint256 fee1);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `AsyncFiller.State` |  |
| key | `PoolKey` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| fee0 | `uint256` |  |
| fee1 | `uint256` |  |

## Events

### LevelFilled

The first `swept.orderCount` orders queued at (`isBuy`, `priceKey`), all those ahead of
`swept.nextOrderId`, were filled in full at their own limits by `sweeperId`.

```solidity
event LevelFilled(
        PoolId indexed poolId, bytes32 indexed sweeperId, bool isBuy, uint128 priceKey, EligiblePrice.Swept swept
    );
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| poolId | `PoolId` |  |
| sweeperId | `bytes32` |  |
| isBuy | `bool` |  |
| priceKey | `uint128` |  |
| swept | `EligiblePrice.Swept` |  |

### SweptOrderClaimed

A maker's proceeds from a level sweep were paid out; `amount` is net of the trade fee.

```solidity
event SweptOrderClaimed(PoolId indexed poolId, bytes32 indexed orderId, address indexed maker, uint256 amount);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| poolId | `PoolId` |  |
| orderId | `bytes32` |  |
| maker | `address` |  |
| amount | `uint256` |  |
