// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AsyncFiller} from "./AsyncFiller.sol";
import {BitMath} from "v4-core/libraries/BitMath.sol";

/// @notice The orders of one price level: a radix tree on queue rank (highest bid first, then earliest) whose
///         branches also summarize the most permissive exact limit below them.
/// @dev A buy subtree's bound is its maximum limit; a sell subtree's its minimum. This is an existence certificate,
///      not an approximation of an order's limit.
///
///      A leaf is one slot, `PriceLevel.orderIds[leaf]`. Everything else about it is in the order itself: its rank,
///      leaf id and parent share `OrderInfo` slot 2, and its exact limit is slot 1. Branches take two slots: the
///      node and the bound. References to a child carry `LEAF` when the child is a leaf; ids start at 1, so a zero
///      reference is empty. Released leaf ids are linked through `orderIds`, released branch ids through `parent`.
library EligiblePrice {
    struct Ratio {
        uint128 numerator;
        uint128 denominator;
    }

    struct Branch {
        uint32 parent;
        uint32 left;
        uint32 right;
        uint8 bit;
        Ratio bound;
    }

    error OrderNotQueued();
    error NodeIdOverflow();

    /// @dev Set on a reference to a leaf.
    uint32 internal constant LEAF = 1 << 31;

    // `PriceLevel` header.
    uint256 private constant ROOT = 0;
    uint256 private constant SIZE = 32;
    uint256 private constant NEXT_LEAF = 64;
    uint256 private constant FREE_LEAF = 96;
    uint256 private constant NEXT_BRANCH = 128;
    uint256 private constant FREE_BRANCH = 160;

    // `Branch` slot 0.
    uint256 private constant PARENT = 0;
    uint256 private constant LEFT = 32;
    uint256 private constant RIGHT = 64;
    uint256 private constant BIT = 96;

    // `OrderInfo` slot 2. The low 128 bits are the bid (high) and sequence (low).
    uint256 private constant ORDER_LEAF = 152;
    uint256 private constant ORDER_PARENT = 184;

    /// @dev Exact comparison of positive-denominator ratios with 128-bit terms, so neither product can overflow 256 bits.
    function le(Ratio memory a, Ratio memory b) internal pure returns (bool result) {
        unchecked {
            return uint256(a.numerator) * b.denominator <= uint256(b.numerator) * a.denominator;
        }
    }

    /* ------------------------------------------------------------ updates */
    // Linked updates keep matching bytecode below the size limit; storage stays in the caller.

    /// @notice Queue order `id` under the rank, and with the limit, its record holds.
    /// @dev Ranks are unique in a book: every (re)entry takes a fresh sequence, or returns under the one it had.
    function insert(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        bool isBuy
    ) public {
        uint256 header = _header(level);
        uint32 leaf = _field(header, FREE_LEAF);
        if (leaf != 0) {
            header = _set(header, FREE_LEAF, uint32(uint256(level.orderIds[leaf])));
        } else {
            leaf = _nextId(header, NEXT_LEAF);
            header = _set(header, NEXT_LEAF, leaf);
        }
        level.orderIds[leaf] = id;
        header = _set(header, SIZE, _field(header, SIZE) + 1);

        uint32 parent;
        if (_field(header, ROOT) == 0) header = _set(header, ROOT, leaf | LEAF);
        else (header, parent) = _split(level, orders, header, id, leaf | LEAF, isBuy);
        _setQueueWord(orders, id, _set(_set(_queueWord(orders, id), ORDER_LEAF, leaf), ORDER_PARENT, parent));
        _setHeader(level, header);
    }

    /// @notice Take order `id` out of the queue.
    function remove(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        bool isBuy
    ) public {
        uint256 order = _queueWord(orders, id);
        uint32 leaf = _field(order, ORDER_LEAF);
        // Fails for an order that is not queued at this price: ids are hashes, released leaves hold small links.
        if (level.orderIds[leaf] != id) revert OrderNotQueued();
        uint32 branch = _field(order, ORDER_PARENT);

        uint256 header = _header(level);
        level.orderIds[leaf] = bytes32(uint256(_field(header, FREE_LEAF)));
        header = _set(header, FREE_LEAF, leaf);
        header = _set(header, SIZE, _field(header, SIZE) - 1);
        if (branch == 0) {
            _setHeader(level, _set(header, ROOT, 0));
            return;
        }

        uint256 node = _node(level, branch);
        uint32 sibling = _field(node, LEFT) == leaf | LEAF ? _field(node, RIGHT) : _field(node, LEFT);
        uint32 grandparent = _field(node, PARENT);
        _setParent(level, orders, sibling, grandparent);
        // The branch is unreachable now. Link its id and keep the rest of the record: rewriting a nonzero slot on
        // reuse is cheaper than clearing it here and filling it again.
        _setNode(level, branch, _set(node, PARENT, _field(header, FREE_BRANCH)));
        header = _set(header, FREE_BRANCH, branch);
        if (grandparent == 0) {
            _setHeader(level, _set(header, ROOT, sibling));
            return;
        }
        _replaceChild(level, grandparent, branch, sibling);
        _setHeader(level, header);
        _repair(level, orders, grandparent, isBuy);
    }

    /// @notice Update the bounds above a queued order whose amounts changed in place (a partial fill).
    function refresh(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        bool isBuy
    ) public {
        _repair(level, orders, _field(_queueWord(orders, id), ORDER_PARENT), isBuy);
    }

    /// @dev Add order `id` as the new leaf `ref` to a nonempty tree: place a branch where its rank leaves the existing
    ///      paths. Returns the updated header and the new branch.
    function _split(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 header,
        bytes32 id,
        uint32 ref,
        bool isBuy
    ) private returns (uint256, uint32 branch) {
        (uint32 cursor, uint256 node) = _locate(level, orders, _field(header, ROOT), ref, _rank(_queueWord(orders, id)));
        (header, branch) = _newBranch(level, header);
        _setNode(level, branch, node);
        _setBound(level, branch, _bound(level, orders, cursor, isBuy));
        _setParent(level, orders, cursor, branch);
        if (_field(node, PARENT) == 0) header = _set(header, ROOT, branch);
        else _replaceChild(level, _field(node, PARENT), cursor, branch);
        _improve(level, branch, _limit(orders, id, isBuy), isBuy);
        return (header, branch);
    }

    /// @dev Adding an order can only improve the bounds above it, up to the first that is already at least as good.
    ///      The new branch starts from its other child's.
    function _improve(AsyncFiller.PriceLevel storage level, uint32 cursor, uint256 limit, bool isBuy) private {
        while (cursor != 0) {
            uint256 old = _branchBound(level, cursor);
            if (_best(old, limit, isBuy) == old) return;
            _setBound(level, cursor, limit);
            cursor = _field(_node(level, cursor), PARENT);
        }
    }

    /// @dev Where a leaf of `rank` goes: above `cursor`, in a branch whose node word (parent included) is `node`.
    function _locate(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 root,
        uint32 ref,
        uint128 rank
    ) private view returns (uint32 cursor, uint256 node) {
        cursor = root;
        while (cursor & LEAF == 0) {
            cursor = _child(_node(level, cursor), rank);
        }
        // Reverts on an equal rank.
        uint8 bit = BitMath.mostSignificantBit(rank ^ _rank(_queueWord(orders, level.orderIds[cursor ^ LEAF])));

        uint32 parent;
        cursor = root;
        while (cursor & LEAF == 0) {
            node = _node(level, cursor);
            if (uint8(node >> BIT) < bit) break;
            parent = cursor;
            cursor = _child(node, rank);
        }
        bool right = (rank >> bit) & 1 != 0;
        node = uint256(parent) | uint256(right ? cursor : ref) << LEFT | uint256(right ? ref : cursor) << RIGHT
            | uint256(bit) << BIT;
    }

    function _newBranch(AsyncFiller.PriceLevel storage level, uint256 header)
        private
        view
        returns (uint256, uint32 branch)
    {
        branch = _field(header, FREE_BRANCH);
        if (branch != 0) return (_set(header, FREE_BRANCH, _field(_node(level, branch), PARENT)), branch);
        branch = _nextId(header, NEXT_BRANCH);
        return (_set(header, NEXT_BRANCH, branch), branch);
    }

    /// @dev Recompute bounds from `cursor` to the root. Only one subtree changed: once a bound is unchanged, every
    ///      ancestor sees the same pair of children as before.
    function _repair(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 cursor,
        bool isBuy
    ) private {
        while (cursor != 0) {
            uint256 node = _node(level, cursor);
            uint256 next = _best(
                _bound(level, orders, _field(node, LEFT), isBuy),
                _bound(level, orders, _field(node, RIGHT), isBuy),
                isBuy
            );
            if (_branchBound(level, cursor) == next) break;
            _setBound(level, cursor, next);
            cursor = _field(node, PARENT);
        }
    }

    /// @dev Point branch `parent` at `newChild` where it pointed at `oldChild`.
    function _replaceChild(AsyncFiller.PriceLevel storage level, uint32 parent, uint32 oldChild, uint32 newChild)
        private
    {
        uint256 node = _node(level, parent);
        _setNode(level, parent, _set(node, _field(node, LEFT) == oldChild ? LEFT : RIGHT, newChild));
    }

    function _setParent(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 ref,
        uint32 parent
    ) private {
        if (ref & LEAF == 0) {
            _setNode(level, ref, _set(_node(level, ref), PARENT, parent));
        } else {
            bytes32 id = level.orderIds[ref ^ LEAF];
            _setQueueWord(orders, id, _set(_queueWord(orders, id), ORDER_PARENT, parent));
        }
    }

    function _nextId(uint256 header, uint256 counter) private pure returns (uint32 id) {
        id = _field(header, counter) + 1;
        if (id == LEAF) revert NodeIdOverflow();
    }

    /* ------------------------------------------------------------ reads */

    /// @notice The order with the highest rank among those crossing `limit` (zero if none), in at most 128 branches.
    /// @dev Right children have greater ranks. No backtracking or linear scan.
    function best(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        Ratio memory limit,
        bool isBuy
    ) internal view returns (bytes32 id) {
        uint32 cursor = _field(_header(level), ROOT);
        uint256 limitWord = uint256(limit.denominator) << 128 | limit.numerator;
        if (cursor == 0 || !_eligible(_bound(level, orders, cursor, isBuy), limitWord, isBuy)) return 0;
        while (cursor & LEAF == 0) {
            uint256 node = _node(level, cursor);
            cursor = _field(node, RIGHT);
            if (!_eligible(_bound(level, orders, cursor, isBuy), limitWord, isBuy)) cursor = _field(node, LEFT);
        }
        return level.orderIds[cursor ^ LEAF];
    }

    /// @notice The order with the highest or lowest rank, zero when the level is empty.
    function extreme(AsyncFiller.PriceLevel storage level, bool highest) internal view returns (bytes32 id) {
        uint32 cursor = _field(_header(level), ROOT);
        if (cursor == 0) return 0;
        while (cursor & LEAF == 0) {
            cursor = _field(_node(level, cursor), highest ? RIGHT : LEFT);
        }
        return level.orderIds[cursor ^ LEAF];
    }

    /// @notice The most permissive exact limit in the level, zero when it is empty.
    function mostPermissive(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bool isBuy
    ) internal view returns (Ratio memory) {
        uint32 root = _field(_header(level), ROOT);
        if (root == 0) return Ratio(0, 0);
        uint256 bound = _bound(level, orders, root, isBuy);
        return Ratio(uint128(bound), uint128(bound >> 128));
    }

    /* ------------------------------------------------------------ packed words */

    /// @dev `Ratio` word of a child: numerator in the low 128 bits, denominator in the high.
    function _bound(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 ref,
        bool isBuy
    ) private view returns (uint256 word) {
        return ref & LEAF != 0 ? _limit(orders, level.orderIds[ref ^ LEAF], isBuy) : _branchBound(level, ref);
    }

    function _branchBound(AsyncFiller.PriceLevel storage level, uint32 id) private view returns (uint256 word) {
        Branch storage branch = level.branches[id];
        assembly ("memory-safe") {
            word := sload(add(branch.slot, 1))
        }
    }

    function _setBound(AsyncFiller.PriceLevel storage level, uint32 id, uint256 word) private {
        Branch storage branch = level.branches[id];
        assembly ("memory-safe") {
            sstore(add(branch.slot, 1), word)
        }
    }

    /// @dev An order's exact limit, numeraire per asset. `OrderInfo` slot 1 is amountIn (low) | amountOutMin (high):
    ///      a buy's ratio as it is, a sell's inverted.
    function _limit(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id, bool isBuy)
        private
        view
        returns (uint256 word)
    {
        AsyncFiller.OrderInfo storage order = orders[id];
        assembly ("memory-safe") {
            word := sload(add(order.slot, 1))
        }
        if (!isBuy) word = word >> 128 | word << 128;
    }

    /// @dev `le` on ratio words.
    function _le(uint256 a, uint256 b) private pure returns (bool result) {
        assembly ("memory-safe") {
            let mask := 0xffffffffffffffffffffffffffffffff
            result := iszero(gt(mul(and(a, mask), shr(128, b)), mul(and(b, mask), shr(128, a))))
        }
    }

    /// @dev The more permissive limit, `a` on a tie.
    function _best(uint256 a, uint256 b, bool isBuy) private pure returns (uint256) {
        return (isBuy ? _le(b, a) : _le(a, b)) ? a : b;
    }

    function _eligible(uint256 bound, uint256 limit, bool isBuy) private pure returns (bool) {
        return isBuy ? _le(limit, bound) : _le(bound, limit);
    }

    /// @dev The queue rank from `OrderInfo` slot 2: the bid, then the complement of the sequence.
    function _rank(uint256 order) internal pure returns (uint128) {
        return uint128(order) ^ type(uint64).max;
    }

    /// @dev The child of a branch on `rank`'s side.
    function _child(uint256 node, uint128 rank) private pure returns (uint32) {
        return (rank >> uint8(node >> BIT)) & 1 != 0 ? _field(node, RIGHT) : _field(node, LEFT);
    }

    function _field(uint256 word, uint256 shift) private pure returns (uint32) {
        return uint32(word >> shift);
    }

    function _set(uint256 word, uint256 shift, uint32 value) private pure returns (uint256 result) {
        assembly ("memory-safe") {
            result := or(and(word, not(shl(shift, 0xffffffff))), shl(shift, and(value, 0xffffffff)))
        }
    }

    function _header(AsyncFiller.PriceLevel storage level) private view returns (uint256 word) {
        assembly ("memory-safe") {
            word := sload(level.slot)
        }
    }

    function _setHeader(AsyncFiller.PriceLevel storage level, uint256 word) private {
        assembly ("memory-safe") {
            sstore(level.slot, word)
        }
    }

    function _node(AsyncFiller.PriceLevel storage level, uint32 id) private view returns (uint256 word) {
        Branch storage branch = level.branches[id];
        assembly ("memory-safe") {
            word := sload(branch.slot)
        }
    }

    function _setNode(AsyncFiller.PriceLevel storage level, uint32 id, uint256 word) private {
        Branch storage branch = level.branches[id];
        assembly ("memory-safe") {
            sstore(branch.slot, word)
        }
    }

    function _queueWord(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id)
        private
        view
        returns (uint256 word)
    {
        AsyncFiller.OrderInfo storage order = orders[id];
        assembly ("memory-safe") {
            word := sload(add(order.slot, 2))
        }
    }

    function _setQueueWord(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id, uint256 word)
        private
    {
        AsyncFiller.OrderInfo storage order = orders[id];
        assembly ("memory-safe") {
            sstore(add(order.slot, 2), word)
        }
    }
}
