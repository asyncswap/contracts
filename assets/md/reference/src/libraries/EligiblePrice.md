# EligiblePrice

[Git Source](https://github.com/asyncswap/contracts/blob/5581f64e508057a924dc469fc9fba531dfddbcb9/src/libraries/EligiblePrice.sol)

The orders of one price level: a radix tree in matching order (best exact price first, then highest bid, then
earliest) whose branches also hold the sums of everything below them.

<i>
  Because the order of the tree is the order of matching, what a taker can afford is always a run of subtrees at the
  better end. `sweep` cuts those off whole, as Warp's on-chain matching engine does (Poon and Jeffrey, SBC 2023),
  so it costs the depth of the tree and not the number of orders.
</i>

A leaf is one slot, `PriceLevel.orderIds[leaf]`. Everything else about it is in the order itself: its rank,
leaf id and parent share `OrderInfo` slot 2, and its amounts are slot 1. Branches take two slots: the node and
the sums. References to a child carry `LEAF` when the child is a leaf; ids start at 1, so a zero reference is
empty. Released leaf ids are linked through `orderIds`, released branch ids through `parent`.

An order is queued exactly when the level's epoch is still its own and its chain of parents ends at the root. A
swept subtree ends at `DETACHED` instead; its ids are not reused until the level is swept empty, which starts a
new epoch.

## Constants

### UNKNOWN

<i>
  Sums that outgrew their fields. It stays on a branch until the branch is released. Such a subtree is never taken
  whole, but its children can be, and pairwise matching does not read sums.
</i>

```solidity
uint256 private constant UNKNOWN = type(uint256).max;
```

### DETACHED

<i>
  Parent of a swept subtree. Ids stay below `LEAF`.
</i>

```solidity
uint32 private constant DETACHED = type(uint32).max;
```

### LEAF

<i>
  Set on a reference to a leaf.
</i>

```solidity
uint32 internal constant LEAF = 1 << 31;
```

### ROOT

```solidity
uint256 private constant ROOT = 0;
```

### SIZE

```solidity
uint256 private constant SIZE = 32;
```

### NEXT_LEAF

```solidity
uint256 private constant NEXT_LEAF = 64;
```

### FREE_LEAF

```solidity
uint256 private constant FREE_LEAF = 96;
```

### NEXT_BRANCH

```solidity
uint256 private constant NEXT_BRANCH = 128;
```

### FREE_BRANCH

```solidity
uint256 private constant FREE_BRANCH = 160;
```

### EPOCH

```solidity
uint256 private constant EPOCH = 192;
```

### PARENT

```solidity
uint256 private constant PARENT = 0;
```

### LEFT

```solidity
uint256 private constant LEFT = 32;
```

### RIGHT

```solidity
uint256 private constant RIGHT = 64;
```

### BIT

```solidity
uint256 private constant BIT = 96;
```

### FIELD

```solidity
uint256 private constant FIELD = (1 << 100) - 1;
```

### OUT

```solidity
uint256 private constant OUT = 100;
```

### COUNT

```solidity
uint256 private constant COUNT = 200;
```

### MAX_COUNT

```solidity
uint256 private constant MAX_COUNT = (1 << 20) - 1;
```

### CREATED

```solidity
uint256 private constant CREATED = 220;
```

### MAX_CREATED

```solidity
uint256 private constant MAX_CREATED = (1 << 36) - 1;
```

### ADDITIVE

```solidity
uint256 private constant ADDITIVE = (1 << 220) - 1;
```

### ORDER_LEAF

```solidity
uint256 private constant ORDER_LEAF = 152;
```

### ORDER_PARENT

```solidity
uint256 private constant ORDER_PARENT = 184;
```

### ORDER_EPOCH

```solidity
uint256 private constant ORDER_EPOCH = 216;
```

## Functions

<a id="le-ratio-ratio" />

### le

<i>
  Exact comparison of positive-denominator ratios with 128-bit terms, so neither product can overflow 256 bits.
</i>

```solidity
function le(Ratio memory a, Ratio memory b) internal pure returns (bool result);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| a | `Ratio` |  |
| b | `Ratio` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| result | `bool` |  |

<a id="insert-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32" />

### insert

Queue order `id` where its record puts it.

<i>
  Sequences are unique in a book: every (re)entry takes a fresh one, or returns under the one it had.
</i>

```solidity
function insert(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id
    ) public;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |

<a id="_insert-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32" />

### \_insert

```solidity
function _insert(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id
    ) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |

<a id="remove-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32" />

### remove

Take order `id` out of the queue. Reverts for an order that is not in it, swept orders included.

```solidity
function remove(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id
    ) public;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |

<a id="_remove-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32-uint256" />

### \_remove

<i>
  `sums` is what the order was counted as.
</i>

```solidity
function _remove(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        uint256 sums
    ) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |
| sums | `uint256` |  |

<a id="refresh-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32-uint256" />

### refresh

Account for a queued order whose amounts changed in place (a partial fill). `oldAmounts` is its
`OrderInfo` slot 1 before the change. Rounding can move its exact limit, and then its place.

```solidity
function refresh(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        uint256 oldAmounts
    ) public;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |
| oldAmounts | `uint256` |  |

<a id="sweep-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint256-uint256" />

### sweep

Fill, in matching order, as many whole orders as `budget` pays the minimum output of and that were created
before `created`, if that is two or more. Otherwise change nothing and return zeros.

<i>
  The orders' records are not touched, except the link of one that is cut off alone. They stay as the makers'
  claims to `amountOutMin` each (`LevelSweep.claim`). Both passes follow one path down the tree: at each branch
  the better child is either cut off, if all of it qualifies, or it is where the path goes on. A bound on
  creation left by an order that is gone, or has moved within the level, can end a sweep early, never late; the
  next one goes on from there.
</i>

```solidity
function sweep(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 budget,
        uint256 created
    ) public returns (Swept memory swept);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| budget | `uint256` |  |
| created | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| swept | `Swept` |  |

<a id="_cut-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint256-uint256-uint256" />

### \_cut

<i>
  The second pass of `sweep`, which takes `taken` in all. The last node of the path always stays.
</i>

```solidity
function _cut(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 header,
        uint256 limit,
        uint256 taken
    ) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| header | `uint256` |  |
| limit | `uint256` |  |
| taken | `uint256` |  |

<a id="_uncount-asyncfiller-pricelevel-uint32-uint256" />

### \_uncount

```solidity
function _uncount(AsyncFiller.PriceLevel storage level, uint32 id, uint256 sums) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| id | `uint32` |  |
| sums | `uint256` |  |

<a id="_release-asyncfiller-pricelevel-uint256-uint32-uint256" />

### \_release

<i>
  Put an unreachable branch on the free list. The rest of its record stays: rewriting a nonzero slot on reuse is
  cheaper than clearing it here and filling it again.
</i>

```solidity
function _release(AsyncFiller.PriceLevel storage level, uint256 header, uint32 branch, uint256 node)
        private
        returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| header | `uint256` |  |
| branch | `uint32` |  |
| node | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="_link-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint256-uint32-uint32" />

### \_link

<i>
  Make `child` the right child of `anchor`, or the root.
</i>

```solidity
function _link(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 header,
        uint32 anchor,
        uint32 child
    ) private returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| header | `uint256` |  |
| anchor | `uint32` |  |
| child | `uint32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="_split-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint256-bytes32-uint32" />

### \_split

<i>
  Add order `id` as the new leaf `ref` to a nonempty tree: place a branch where its key leaves the existing
  paths. Returns the updated header and the new branch.
</i>

```solidity
function _split(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 header,
        bytes32 id,
        uint32 ref
    ) private returns (uint256, uint32 branch);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| header | `uint256` |  |
| id | `bytes32` |  |
| ref | `uint32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |
| branch | `uint32` |  |

<a id="_locate-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint32-uint32-uint256-uint256" />

### \_locate

<i>
  Where a leaf of `key` goes: above `cursor`, in a branch whose node word (parent included) is `node`. Counts
  `sums` in on the way down.
</i>

```solidity
function _locate(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 root,
        uint32 ref,
        uint256 key,
        uint256 sums
    ) private returns (uint32 cursor, uint256 node);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| root | `uint32` |  |
| ref | `uint32` |  |
| key | `uint256` |  |
| sums | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| cursor | `uint32` |  |
| node | `uint256` |  |

<a id="_recount-asyncfiller-pricelevel-uint32-uint256-uint256" />

### \_recount

<i>
  Replace `from` by `to` in the sums from `cursor` to the root. Both leave the latest sequence out.
</i>

```solidity
function _recount(AsyncFiller.PriceLevel storage level, uint32 cursor, uint256 from, uint256 to) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| cursor | `uint32` |  |
| from | `uint256` |  |
| to | `uint256` |  |

<a id="_newbranch-asyncfiller-pricelevel-uint256" />

### \_newBranch

```solidity
function _newBranch(AsyncFiller.PriceLevel storage level, uint256 header)
        private
        view
        returns (uint256, uint32 branch);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| header | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |
| branch | `uint32` |  |

<a id="_replacechild-asyncfiller-pricelevel-uint32-uint32-uint32" />

### \_replaceChild

<i>
  Point branch `parent` at `newChild` where it pointed at `oldChild`.
</i>

```solidity
function _replaceChild(AsyncFiller.PriceLevel storage level, uint32 parent, uint32 oldChild, uint32 newChild)
        private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| parent | `uint32` |  |
| oldChild | `uint32` |  |
| newChild | `uint32` |  |

<a id="_setparent-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint32-uint32" />

### \_setParent

```solidity
function _setParent(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 ref,
        uint32 parent
    ) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| ref | `uint32` |  |
| parent | `uint32` |  |

<a id="_nextid-uint256-uint256" />

### \_nextId

```solidity
function _nextId(uint256 header, uint256 counter) private pure returns (uint32 id);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| header | `uint256` |  |
| counter | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| id | `uint32` |  |

<a id="isqueued-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32" />

### isQueued

Whether `id`, an order recorded at this level, is still in its queue rather than filled by a sweep.

```solidity
function isQueued(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id
    ) internal view returns (bool);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `bool` |  |

<a id="extreme-asyncfiller-pricelevel-bool" />

### extreme

The order to match first or last, zero when the level is empty.

```solidity
function extreme(AsyncFiller.PriceLevel storage level, bool first) internal view returns (bytes32 id);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| first | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| id | `bytes32` |  |

<a id="mostpermissive-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bool" />

### mostPermissive

The most permissive exact limit in the level (its first order's), zero when it is empty.

```solidity
function mostPermissive(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bool isBuy
    ) internal view returns (Ratio memory);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| isBuy | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `Ratio` |  |

<a id="_key-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32" />

### \_key

<i>
  Place in the matching order, greater first: the exact limit, then the rank.
</i>

```solidity
function _key(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id)
        private
        view
        returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="_price-uint256" />

### \_price

<i>
  What an order gives per unit it asks, amountIn / amountOutMin, as a float: 8 bits of exponent, 120 of
  mantissa. More is better for the taker on either side of the book. It is monotone in the exact ratio, and
  equal ratios give equal results. Different ratios can only tie when they are within 2^-120 of each other.
  Then bid and age decide between them, and each still settles at its own exact limit.
</i>

```solidity
function _price(uint256 amounts) internal pure returns (uint128);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| amounts | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint128` |  |

<a id="_pack-uint256" />

### \_pack

<i>
  One order's amounts word (128 bits each) as sums, without its sequence.
</i>

```solidity
function _pack(uint256 amounts) private pure returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| amounts | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="_add-uint256-uint256" />

### \_add

```solidity
function _add(uint256 a, uint256 b) private pure returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| a | `uint256` |  |
| b | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="_takeable-uint256-uint256" />

### \_takeable

<i>
  `limit` is the budget, above the 64-bit sequence that every order must have been created before.
</i>

```solidity
function _takeable(uint256 sums, uint256 limit) private pure returns (bool);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| sums | `uint256` |  |
| limit | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `bool` |  |

<a id="_count-uint256" />

### \_count

```solidity
function _count(uint256 sums) private pure returns (uint32);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| sums | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint32` |  |

<a id="_leafsums-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32" />

### \_leafSums

<i>
  A queued order as sums.
</i>

```solidity
function _leafSums(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id)
        private
        view
        returns (uint256 sums);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| sums | `uint256` |  |

<a id="_swept-uint256-bytes32" />

### \_swept

```solidity
function _swept(uint256 sums, bytes32 next) private pure returns (Swept memory);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| sums | `uint256` |  |
| next | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `Swept` |  |

<a id="_sums-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint32" />

### \_sums

```solidity
function _sums(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 ref
    ) private view returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| ref | `uint32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="_amounts-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32" />

### \_amounts

<i>
  `OrderInfo` slot 1: amountIn (low) | amountOutMin (high).
</i>

```solidity
function _amounts(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id)
        private
        view
        returns (uint256 word);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| word | `uint256` |  |

<a id="_rank-uint256" />

### \_rank

<i>
  The queue rank from `OrderInfo` slot 2: the bid, then the complement of the sequence.
</i>

```solidity
function _rank(uint256 order) internal pure returns (uint128);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| order | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint128` |  |

<a id="_child-uint256-uint256" />

### \_child

<i>
  The child of a branch on `key`'s side.
</i>

```solidity
function _child(uint256 node, uint256 key) private pure returns (uint32);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |
| key | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint32` |  |

<a id="_field-uint256-uint256" />

### \_field

```solidity
function _field(uint256 word, uint256 shift) private pure returns (uint32);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| word | `uint256` |  |
| shift | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint32` |  |

<a id="_set-uint256-uint256-uint32" />

### \_set

```solidity
function _set(uint256 word, uint256 shift, uint32 value) private pure returns (uint256 result);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| word | `uint256` |  |
| shift | `uint256` |  |
| value | `uint32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| result | `uint256` |  |

<a id="_header-asyncfiller-pricelevel" />

### \_header

```solidity
function _header(AsyncFiller.PriceLevel storage level) private view returns (uint256 word);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| word | `uint256` |  |

<a id="_setheader-asyncfiller-pricelevel-uint256" />

### \_setHeader

```solidity
function _setHeader(AsyncFiller.PriceLevel storage level, uint256 word) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| word | `uint256` |  |

<a id="_node-asyncfiller-pricelevel-uint32" />

### \_node

```solidity
function _node(AsyncFiller.PriceLevel storage level, uint32 id) private view returns (uint256 word);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| id | `uint32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| word | `uint256` |  |

<a id="_setnode-asyncfiller-pricelevel-uint32-uint256" />

### \_setNode

```solidity
function _setNode(AsyncFiller.PriceLevel storage level, uint32 id, uint256 word) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| id | `uint32` |  |
| word | `uint256` |  |

<a id="_queueword-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32" />

### \_queueWord

```solidity
function _queueWord(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id)
        private
        view
        returns (uint256 word);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| word | `uint256` |  |

<a id="_setqueueword-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32-uint256" />

### \_setQueueWord

```solidity
function _setQueueWord(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id, uint256 word)
        private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |
| word | `uint256` |  |

## Errors

### OrderNotQueued

```solidity
error OrderNotQueued();
```

### NodeIdOverflow

```solidity
error NodeIdOverflow();
```

## Structs

### Ratio

```solidity
struct Ratio {
        uint128 numerator;
        uint128 denominator;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| numerator | `uint128` |  |
| denominator | `uint128` |  |

### Branch

```solidity
struct Branch {
        uint32 parent;
        uint32 left;
        uint32 right;
        uint8 bit;
        /// @dev Below this branch: amountIn (low 100 bits), amountOutMin (100), the number of orders (20) and the latest
        ///      `createdSequence` (36), or `UNKNOWN`. The last is an upper bound: it stays when that order leaves or moves.
        uint256 sums;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| parent | `uint32` |  |
| left | `uint32` |  |
| right | `uint32` |  |
| bit | `uint8` |  |
| sums | `uint256` |  |

### Swept

<i>
  What `sweep` filled. `nextOrderId` is the best order left in the level, zero if none is: the sweep took every
  order queued ahead of it.
</i>

```solidity
struct Swept {
        uint256 amountIn;
        uint256 amountOutMin;
        uint32 orderCount;
        bytes32 nextOrderId;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| amountIn | `uint256` |  |
| amountOutMin | `uint256` |  |
| orderCount | `uint32` |  |
| nextOrderId | `bytes32` |  |
