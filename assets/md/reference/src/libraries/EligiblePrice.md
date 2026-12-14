# EligiblePrice

[Git Source](https://github.com/asyncswap/contracts/blob/2f04c48dffc709a074aabf2681104a115e5648c4/src/libraries/EligiblePrice.sol)

The orders of one price level: a radix tree on queue rank (highest bid first, then earliest) whose
branches also summarize the most permissive exact limit below them.

<i>
  A buy subtree's bound is its maximum limit; a sell subtree's its minimum. This is an existence certificate,
  not an approximation of an order's limit.
</i>

A leaf is one slot, `PriceLevel.orderIds[leaf]`. Everything else about it is in the order itself: its rank,
leaf id and parent share `OrderInfo` slot 2, and its exact limit is slot 1. Branches take two slots: the
node and the bound. References to a child carry `LEAF` when the child is a leaf; ids start at 1, so a zero
reference is empty. Released leaf ids are linked through `orderIds`, released branch ids through `parent`.

## Constants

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

### ORDER_LEAF

```solidity
uint256 private constant ORDER_LEAF = 152;
```

### ORDER_PARENT

```solidity
uint256 private constant ORDER_PARENT = 184;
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

<a id="insert-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32-bool" />

### insert

Queue order `id` under the rank, and with the limit, its record holds.

<i>
  Ranks are unique in a book: every (re)entry takes a fresh sequence, or returns under the one it had.
</i>

```solidity
function insert(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        bool isBuy
    ) public;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |
| isBuy | `bool` |  |

<a id="remove-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32-bool" />

### remove

Take order `id` out of the queue.

```solidity
function remove(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        bool isBuy
    ) public;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |
| isBuy | `bool` |  |

<a id="refresh-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32-bool" />

### refresh

Update the bounds above a queued order whose amounts changed in place (a partial fill).

```solidity
function refresh(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        bool isBuy
    ) public;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |
| isBuy | `bool` |  |

<a id="_split-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint256-bytes32-uint32-bool" />

### \_split

<i>
  Add order `id` as the new leaf `ref` to a nonempty tree: place a branch where its rank leaves the existing
  paths. Returns the updated header and the new branch.
</i>

```solidity
function _split(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 header,
        bytes32 id,
        uint32 ref,
        bool isBuy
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
| isBuy | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |
| branch | `uint32` |  |

<a id="_improve-asyncfiller-pricelevel-uint32-uint256-bool" />

### \_improve

<i>
  Adding an order can only improve the bounds above it, up to the first that is already at least as good.
  The new branch starts from its other child's.
</i>

```solidity
function _improve(AsyncFiller.PriceLevel storage level, uint32 cursor, uint256 limit, bool isBuy) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| cursor | `uint32` |  |
| limit | `uint256` |  |
| isBuy | `bool` |  |

<a id="_locate-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint32-uint32-uint128" />

### \_locate

<i>
  Where a leaf of `rank` goes: above `cursor`, in a branch whose node word (parent included) is `node`.
</i>

```solidity
function _locate(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 root,
        uint32 ref,
        uint128 rank
    ) private view returns (uint32 cursor, uint256 node);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| root | `uint32` |  |
| ref | `uint32` |  |
| rank | `uint128` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| cursor | `uint32` |  |
| node | `uint256` |  |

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

<a id="_repair-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint32-bool" />

### \_repair

<i>
  Recompute bounds from `cursor` to the root. Only one subtree changed: once a bound is unchanged, every
  ancestor sees the same pair of children as before.
</i>

```solidity
function _repair(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 cursor,
        bool isBuy
    ) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| cursor | `uint32` |  |
| isBuy | `bool` |  |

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

<a id="best-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-ratio-bool" />

### best

The order with the highest rank among those crossing `limit` (zero if none), in at most 128 branches.

<i>
  Right children have greater ranks. No backtracking or linear scan.
</i>

```solidity
function best(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        Ratio memory limit,
        bool isBuy
    ) internal view returns (bytes32 id);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| limit | `Ratio` |  |
| isBuy | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| id | `bytes32` |  |

<a id="extreme-asyncfiller-pricelevel-bool" />

### extreme

The order with the highest or lowest rank, zero when the level is empty.

```solidity
function extreme(AsyncFiller.PriceLevel storage level, bool highest) internal view returns (bytes32 id);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| highest | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| id | `bytes32` |  |

<a id="mostpermissive-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-bool" />

### mostPermissive

The most permissive exact limit in the level, zero when it is empty.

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

<a id="_bound-asyncfiller-pricelevel-mapping-bytes32-orderid-asyncfiller-orderinfo-uint32-bool" />

### \_bound

<i>
  `Ratio` word of a child: numerator in the low 128 bits, denominator in the high.
</i>

```solidity
function _bound(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 ref,
        bool isBuy
    ) private view returns (uint256 word);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| ref | `uint32` |  |
| isBuy | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| word | `uint256` |  |

<a id="_branchbound-asyncfiller-pricelevel-uint32" />

### \_branchBound

```solidity
function _branchBound(AsyncFiller.PriceLevel storage level, uint32 id) private view returns (uint256 word);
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

<a id="_setbound-asyncfiller-pricelevel-uint32-uint256" />

### \_setBound

```solidity
function _setBound(AsyncFiller.PriceLevel storage level, uint32 id, uint256 word) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| level | `AsyncFiller.PriceLevel` |  |
| id | `uint32` |  |
| word | `uint256` |  |

<a id="_limit-mapping-bytes32-orderid-asyncfiller-orderinfo-bytes32-bool" />

### \_limit

<i>
  An order's exact limit, numeraire per asset. `OrderInfo` slot 1 is amountIn (low) | amountOutMin (high):
  a buy's ratio as it is, a sell's inverted.
</i>

```solidity
function _limit(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id, bool isBuy)
        private
        view
        returns (uint256 word);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| orders | `mapping(bytes32 orderId => AsyncFiller.OrderInfo)` |  |
| id | `bytes32` |  |
| isBuy | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| word | `uint256` |  |

<a id="_le-uint256-uint256" />

### \_le

<i>
  `le` on ratio words.
</i>

```solidity
function _le(uint256 a, uint256 b) private pure returns (bool result);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| a | `uint256` |  |
| b | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| result | `bool` |  |

<a id="_best-uint256-uint256-bool" />

### \_best

<i>
  The more permissive limit, `a` on a tie.
</i>

```solidity
function _best(uint256 a, uint256 b, bool isBuy) private pure returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| a | `uint256` |  |
| b | `uint256` |  |
| isBuy | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="_eligible-uint256-uint256-bool" />

### \_eligible

```solidity
function _eligible(uint256 bound, uint256 limit, bool isBuy) private pure returns (bool);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| bound | `uint256` |  |
| limit | `uint256` |  |
| isBuy | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `bool` |  |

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

<a id="_child-uint256-uint128" />

### \_child

<i>
  The child of a branch on `rank`'s side.
</i>

```solidity
function _child(uint256 node, uint128 rank) private pure returns (uint32);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |
| rank | `uint128` |  |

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
        Ratio bound;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| parent | `uint32` |  |
| left | `uint32` |  |
| right | `uint32` |  |
| bit | `uint8` |  |
| bound | `Ratio` |  |
