# RadixPriceTree

[Git Source](https://github.com/asyncswap/contracts/blob/2f04c48dffc709a074aabf2681104a115e5648c4/src/libraries/RadixPriceTree.sol)

Patricia radix index for uint128 price levels. Inserts and removals
traverse at most 128 branch bits; each distinct price creates one
leaf and at most one branch node. Node ids released by `remove` are
recycled by later inserts, so the id counter only grows with the peak
number of simultaneously stored prices and can never be exhausted in
practice (2^31 simultaneous levels).

## Constants

### LEFT_SHIFT

```solidity
uint256 private constant LEFT_SHIFT = 32;
```

### RIGHT_SHIFT

```solidity
uint256 private constant RIGHT_SHIFT = 64;
```

## Functions

<a id="insert-tree-uint128" />

### insert

```solidity
function insert(Tree storage self, uint128 price) internal returns (bool created);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `Tree` |  |
| price | `uint128` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| created | `bool` |  |

<a id="remove-tree-uint128" />

### remove

```solidity
function remove(Tree storage self, uint128 price) internal;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `Tree` |  |
| price | `uint128` |  |

<a id="best-tree-bool" />

### best

```solidity
function best(Tree storage self, bool highest) internal view returns (bool found, uint128 price);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `Tree` |  |
| highest | `bool` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| found | `bool` |  |
| price | `uint128` |  |

<a id="_replacechild-tree-uint32-uint32-uint32" />

### \_replaceChild

<i>
  Point `parentId` (the root when zero) at `newChild` where it pointed at `oldChild`.
</i>

```solidity
function _replaceChild(Tree storage self, uint32 parentId, uint32 oldChild, uint32 newChild) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `Tree` |  |
| parentId | `uint32` |  |
| oldChild | `uint32` |  |
| newChild | `uint32` |  |

<a id="_newnode-tree" />

### \_newNode

<i>
  Reuse a released id first; only grow the counter when none is free. A freed id
  is referenced by nothing (its parent, sibling and `leaves` entries were rewired in
  `remove`), so reusing it cannot alias a live node.
</i>

```solidity
function _newNode(Tree storage self) private returns (uint32 id);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `Tree` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| id | `uint32` |  |

<a id="_load-tree-uint32" />

### \_load

```solidity
function _load(Tree storage self, uint32 id) internal view returns (uint256 node);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `Tree` |  |
| id | `uint32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

<a id="_store-tree-uint32-uint256" />

### \_store

```solidity
function _store(Tree storage self, uint32 id, uint256 node) private;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `Tree` |  |
| id | `uint32` |  |
| node | `uint256` |  |

<a id="_leafword-uint32-uint128" />

### \_leafWord

```solidity
function _leafWord(uint32 parent, uint128 price) private pure returns (uint256 node);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| parent | `uint32` |  |
| price | `uint128` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

<a id="_branchword-uint32-uint32-uint32-uint8" />

### \_branchWord

```solidity
function _branchWord(uint32 parent, uint32 left, uint32 right, uint8 bit) private pure returns (uint256 node);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| parent | `uint32` |  |
| left | `uint32` |  |
| right | `uint32` |  |
| bit | `uint8` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

<a id="_withparent-uint256-uint32" />

### \_withParent

```solidity
function _withParent(uint256 node, uint32 parent) private pure returns (uint256 result);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |
| parent | `uint32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| result | `uint256` |  |

<a id="_child-uint256-uint128" />

### \_child

<i>
  The child of a branch on `price`'s side.
</i>

```solidity
function _child(uint256 node, uint128 price) private pure returns (uint32);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |
| price | `uint128` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint32` |  |

<a id="_parent-uint256" />

### \_parent

```solidity
function _parent(uint256 node) internal pure returns (uint32);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint32` |  |

<a id="_left-uint256" />

### \_left

```solidity
function _left(uint256 node) internal pure returns (uint32);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint32` |  |

<a id="_right-uint256" />

### \_right

```solidity
function _right(uint256 node) internal pure returns (uint32);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint32` |  |

<a id="_price-uint256" />

### \_price

```solidity
function _price(uint256 node) internal pure returns (uint128);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint128` |  |

<a id="_bit-uint256" />

### \_bit

```solidity
function _bit(uint256 node) private pure returns (uint8);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint8` |  |

<a id="_isleaf-uint256" />

### \_isLeaf

```solidity
function _isLeaf(uint256 node) internal pure returns (bool);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| node | `uint256` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `bool` |  |

## Errors

### PriceLevelMissing

```solidity
error PriceLevelMissing();
```

### NodeIdOverflow

```solidity
error NodeIdOverflow();
```

## Structs

### Node

```solidity
struct Node {
        uint32 parent;
        uint32 left;
        uint32 right;
        uint128 price;
        uint8 bit;
        bool leaf;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| parent | `uint32` |  |
| left | `uint32` |  |
| right | `uint32` |  |
| price | `uint128` |  |
| bit | `uint8` |  |
| leaf | `bool` |  |

### Tree

```solidity
struct Tree {
        uint32 root;
        uint32 nextNodeId;
        /// @dev Head of the list of ids released by `remove`, linked through `Node.parent`; `_newNode` takes from
        ///      here before growing `nextNodeId`.
        uint32 freeHead;
        /// @dev Entry count, for a caller to keep in this slot.
        uint32 size;
        mapping(uint32 id => Node) nodes;
        mapping(uint128 price => uint32 id) leaves;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| root | `uint32` |  |
| nextNodeId | `uint32` |  |
| freeHead | `uint32` |  |
| size | `uint32` |  |
| nodes | `mapping(uint32 id => Node)` |  |
| leaves | `mapping(uint128 price => uint32 id)` |  |
