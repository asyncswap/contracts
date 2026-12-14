// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BitMath} from "v4-core/libraries/BitMath.sol";

/// @notice Patricia radix index for uint128 price levels. Inserts and removals
///         traverse at most 128 branch bits; each distinct price creates one
///         leaf and at most one branch node. Node ids released by `remove` are
///         recycled by later inserts, so the id counter only grows with the peak
///         number of simultaneously stored prices and can never be exhausted in
///         practice (2^31 simultaneous levels).
library RadixPriceTree {
    struct Node {
        uint32 parent;
        uint32 left;
        uint32 right;
        uint128 price;
        uint8 bit;
        bool leaf;
    }

    struct Tree {
        uint32 root;
        uint32 nextNodeId;
        /// @dev Head of the list of ids released by `remove`, linked through `Node.parent`; `_newNode` takes from
        ///      here before growing `nextNodeId`.
        uint32 freeHead;
        /// @dev Entry count, kept by the caller (`AsyncFiller.PriceLevel`) to share this slot.
        uint32 size;
        mapping(uint32 id => Node) nodes;
        mapping(uint128 price => uint32 id) leaves;
    }

    error PriceLevelMissing();
    error NodeIdOverflow();

    function insert(Tree storage self, uint128 price) internal returns (bool created) {
        if (self.leaves[price] != 0) return false;
        uint32 root = self.root;
        uint32 leafId = _newNode(self);
        self.leaves[price] = leafId;
        if (root == 0) {
            // Recycled nodes may retain old data: every store below writes the entire packed record.
            _store(self, leafId, _leafWord(0, price));
            self.root = leafId;
            return true;
        }

        uint256 node = _load(self, root);
        while (!_isLeaf(node)) node = _load(self, _child(node, price));
        // Distinct prices, so the XOR is nonzero.
        uint8 splitBit = BitMath.mostSignificantBit(price ^ _price(node));

        uint32 parentId;
        uint32 cursor = root;
        node = _load(self, cursor);
        while (!_isLeaf(node) && _bit(node) > splitBit) {
            parentId = cursor;
            cursor = _child(node, price);
            node = _load(self, cursor);
        }

        uint32 branchId = _newNode(self);
        bool goesRight = (price >> splitBit) & 1 != 0;
        _store(
            self, branchId, _branchWord(parentId, goesRight ? cursor : leafId, goesRight ? leafId : cursor, splitBit)
        );
        _store(self, cursor, _withParent(node, branchId));
        _store(self, leafId, _leafWord(branchId, price));
        _replaceChild(self, parentId, cursor, branchId);
        return true;
    }

    function remove(Tree storage self, uint128 price) internal {
        uint32 leafId = self.leaves[price];
        if (leafId == 0) revert PriceLevelMissing();
        delete self.leaves[price];
        uint32 freeHead = self.freeHead;
        uint256 leafNode = _load(self, leafId);

        if (leafId == self.root) {
            self.root = 0;
            _store(self, leafId, _withParent(leafNode, freeHead));
            self.freeHead = leafId;
            return;
        }

        uint32 branchId = _parent(leafNode);
        uint256 branch = _load(self, branchId);
        uint32 siblingId = _left(branch) == leafId ? _right(branch) : _left(branch);
        uint32 grandparentId = _parent(branch);

        _replaceChild(self, grandparentId, branchId, siblingId);
        _store(self, siblingId, _withParent(_load(self, siblingId), grandparentId));
        // Both ids are unreachable now. Link them into the free list (leaf first) and keep the rest of each record:
        // rewriting a nonzero slot on reuse is cheaper than clearing it here and filling it again.
        _store(self, branchId, _withParent(branch, freeHead));
        _store(self, leafId, _withParent(leafNode, branchId));
        self.freeHead = leafId;
    }

    function best(Tree storage self, bool highest) internal view returns (bool found, uint128 price) {
        uint32 cursor = self.root;
        if (cursor == 0) return (false, 0);
        uint256 node = _load(self, cursor);
        while (!_isLeaf(node)) node = _load(self, highest ? _right(node) : _left(node));
        return (true, _price(node));
    }

    /// @dev Point `parentId` (the root when zero) at `newChild` where it pointed at `oldChild`.
    function _replaceChild(Tree storage self, uint32 parentId, uint32 oldChild, uint32 newChild) private {
        if (parentId == 0) {
            self.root = newChild;
            return;
        }
        uint256 node = _load(self, parentId);
        uint256 shift = _left(node) == oldChild ? LEFT_SHIFT : RIGHT_SHIFT;
        assembly ("memory-safe") {
            node := or(and(node, not(shl(shift, 0xffffffff))), shl(shift, and(newChild, 0xffffffff)))
        }
        _store(self, parentId, node);
    }

    /// @dev Reuse a released id first; only grow the counter when none is free. A freed id
    ///      is referenced by nothing (its parent, sibling and `leaves` entries were rewired in
    ///      `remove`), so reusing it cannot alias a live node.
    function _newNode(Tree storage self) private returns (uint32 id) {
        id = self.freeHead;
        if (id != 0) {
            self.freeHead = _parent(_load(self, id));
            return id;
        }
        unchecked {
            id = ++self.nextNodeId;
        }
        if (id == 0) revert NodeIdOverflow();
    }

    /* ------------------------------- packed node words ------------------------------- */
    // A `Node` is one storage slot: parent [0,32), left [32,64), right [64,96), price [96,224), bit [224,232),
    // leaf [232,240). Reading it once as a word replaces a storage read per field.

    uint256 private constant LEFT_SHIFT = 32;
    uint256 private constant RIGHT_SHIFT = 64;

    function _load(Tree storage self, uint32 id) internal view returns (uint256 node) {
        Node storage record = self.nodes[id];
        assembly ("memory-safe") {
            node := sload(record.slot)
        }
    }

    function _store(Tree storage self, uint32 id, uint256 node) private {
        Node storage record = self.nodes[id];
        assembly ("memory-safe") {
            sstore(record.slot, node)
        }
    }

    function _leafWord(uint32 parent, uint128 price) private pure returns (uint256 node) {
        assembly ("memory-safe") {
            node := or(shl(232, 1), or(shr(32, shl(128, price)), and(parent, 0xffffffff)))
        }
    }

    function _branchWord(uint32 parent, uint32 left, uint32 right, uint8 bit) private pure returns (uint256 node) {
        assembly ("memory-safe") {
            node := or(
                or(shl(224, and(bit, 0xff)), shl(RIGHT_SHIFT, and(right, 0xffffffff))),
                or(shl(LEFT_SHIFT, and(left, 0xffffffff)), and(parent, 0xffffffff))
            )
        }
    }

    function _withParent(uint256 node, uint32 parent) private pure returns (uint256 result) {
        assembly ("memory-safe") {
            result := or(shl(32, shr(32, node)), and(parent, 0xffffffff))
        }
    }

    /// @dev The child of a branch on `price`'s side.
    function _child(uint256 node, uint128 price) private pure returns (uint32) {
        return (price >> _bit(node)) & 1 != 0 ? _right(node) : _left(node);
    }

    function _parent(uint256 node) internal pure returns (uint32) {
        return uint32(node);
    }

    function _left(uint256 node) internal pure returns (uint32) {
        return uint32(node >> LEFT_SHIFT);
    }

    function _right(uint256 node) internal pure returns (uint32) {
        return uint32(node >> RIGHT_SHIFT);
    }

    function _price(uint256 node) internal pure returns (uint128) {
        return uint128(node >> 96);
    }

    function _bit(uint256 node) private pure returns (uint8) {
        return uint8(node >> 224);
    }

    function _isLeaf(uint256 node) internal pure returns (bool) {
        return (node >> 232) & 1 != 0;
    }
}
