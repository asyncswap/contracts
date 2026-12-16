// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AsyncFiller} from "./AsyncFiller.sol";
import {BitMath} from "v4-core/libraries/BitMath.sol";

/// @notice The orders of one price level: a radix tree in matching order (best exact price first, then highest bid, then
///         earliest) whose branches also hold the sums of everything below them.
/// @dev Because the order of the tree is the order of matching, what a taker can afford is always a run of subtrees at the
///      better end. `sweep` cuts those off whole, as Warp's on-chain matching engine does (Poon and Jeffrey, SBC 2023),
///      so it costs the depth of the tree and not the number of orders.
///
///      A leaf is one slot, `PriceLevel.orderIds[leaf]`. Everything else about it is in the order itself: its rank,
///      leaf id and parent share `OrderInfo` slot 2, and its amounts are slot 1. Branches take two slots: the node and
///      the sums. References to a child carry `LEAF` when the child is a leaf; ids start at 1, so a zero reference is
///      empty. Released leaf ids are linked through `orderIds`, released branch ids through `parent`.
///
///      An order is queued exactly when the level's epoch is still its own and its chain of parents ends at the root. A
///      swept subtree ends at `DETACHED` instead; its ids are not reused until the level is swept empty, which starts a
///      new epoch.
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
        /// @dev Below this branch: amountIn (low 100 bits), amountOutMin (100), the number of orders (20) and the latest
        ///      `createdSequence` (36), or `UNKNOWN`. The last is an upper bound: it stays when that order leaves or moves.
        uint256 sums;
    }

    /// @dev What `sweep` filled. `nextOrderId` is the best order left in the level, zero if none is: the sweep took every
    ///      order queued ahead of it.
    struct Swept {
        uint256 amountIn;
        uint256 amountOutMin;
        uint32 orderCount;
        bytes32 nextOrderId;
    }

    error OrderNotQueued();
    error NodeIdOverflow();

    /// @dev Sums that outgrew their fields. It stays on a branch until the branch is released. Such a subtree is never taken
    ///      whole, but its children can be, and pairwise matching does not read sums.
    uint256 private constant UNKNOWN = type(uint256).max;
    /// @dev Parent of a swept subtree. Ids stay below `LEAF`.
    uint32 private constant DETACHED = type(uint32).max;
    /// @dev Set on a reference to a leaf.
    uint32 internal constant LEAF = 1 << 31;

    // `PriceLevel` header.
    uint256 private constant ROOT = 0;
    uint256 private constant SIZE = 32;
    uint256 private constant NEXT_LEAF = 64;
    uint256 private constant FREE_LEAF = 96;
    uint256 private constant NEXT_BRANCH = 128;
    uint256 private constant FREE_BRANCH = 160;
    uint256 private constant EPOCH = 192; // 40 bits

    // `Branch` slot 0.
    uint256 private constant PARENT = 0;
    uint256 private constant LEFT = 32;
    uint256 private constant RIGHT = 64;
    uint256 private constant BIT = 96;

    // `Branch` slot 1, and the running sums.
    uint256 private constant FIELD = (1 << 100) - 1;
    uint256 private constant OUT = 100;
    uint256 private constant COUNT = 200;
    uint256 private constant MAX_COUNT = (1 << 20) - 1;
    uint256 private constant CREATED = 220;
    uint256 private constant MAX_CREATED = (1 << 36) - 1;
    uint256 private constant ADDITIVE = (1 << 220) - 1; // all but the latest sequence

    // `OrderInfo` slot 2. The low 128 bits are the bid (high) and sequence (low).
    uint256 private constant ORDER_LEAF = 152;
    uint256 private constant ORDER_PARENT = 184;
    uint256 private constant ORDER_EPOCH = 216; // 40 bits

    /// @dev Exact comparison of positive-denominator ratios with 128-bit terms, so neither product can overflow 256 bits.
    function le(Ratio memory a, Ratio memory b) internal pure returns (bool result) {
        unchecked {
            return uint256(a.numerator) * b.denominator <= uint256(b.numerator) * a.denominator;
        }
    }

    /* ------------------------------------------------------------ updates */
    // Linked updates keep matching bytecode below the size limit; storage stays in the caller.

    /// @notice Queue order `id` where its record puts it.
    /// @dev Sequences are unique in a book: every (re)entry takes a fresh one, or returns under the one it had.
    function insert(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id
    ) public {
        _insert(level, orders, id);
    }

    function _insert(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id
    ) private {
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
        else (header, parent) = _split(level, orders, header, id, leaf | LEAF);
        uint256 order = _set(_set(_queueWord(orders, id), ORDER_LEAF, leaf), ORDER_PARENT, parent);
        _setQueueWord(orders, id, order << 40 >> 40 | uint256(uint40(header >> EPOCH)) << ORDER_EPOCH);
        _setHeader(level, header);
    }

    /// @notice Take order `id` out of the queue. Reverts for an order that is not in it, swept orders included.
    function remove(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id
    ) public {
        _remove(level, orders, id, _pack(_amounts(orders, id)));
    }

    /// @dev `sums` is what the order was counted as.
    function _remove(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        uint256 sums
    ) private {
        uint256 order = _queueWord(orders, id);
        uint32 leaf = _field(order, ORDER_LEAF);
        uint256 header = _header(level);
        if (uint40(order >> ORDER_EPOCH) != uint40(header >> EPOCH)) revert OrderNotQueued();
        // Fails for an order that is not queued at this price: ids are hashes, released leaves hold small links.
        if (level.orderIds[leaf] != id) revert OrderNotQueued();
        uint32 branch = _field(order, ORDER_PARENT);
        if (branch == DETACHED) revert OrderNotQueued();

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
        // Walks to the root, so it reverts here if the order is in a swept subtree.
        _recount(level, grandparent, sums, 0);
        _setParent(level, orders, sibling, grandparent);
        header = _release(level, header, branch, node);
        if (grandparent == 0) header = _set(header, ROOT, sibling);
        else _replaceChild(level, grandparent, branch, sibling);
        _setHeader(level, header);
    }

    /// @notice Account for a queued order whose amounts changed in place (a partial fill). `oldAmounts` is its
    ///         `OrderInfo` slot 1 before the change. Rounding can move its exact limit, and then its place.
    function refresh(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id,
        uint256 oldAmounts
    ) public {
        uint32 parent = _field(_queueWord(orders, id), ORDER_PARENT);
        if (parent == 0) return; // alone in the level: no order to compare with, no branch to count in
        uint256 amounts = _amounts(orders, id);
        if (_price(amounts) == _price(oldAmounts)) {
            _recount(level, parent, _pack(oldAmounts), _pack(amounts));
        } else {
            _remove(level, orders, id, _pack(oldAmounts));
            _insert(level, orders, id);
        }
    }

    /// @notice Fill, in matching order, as many whole orders as `budget` pays the minimum output of and that were created
    ///         before `created`, if that is two or more. Otherwise change nothing and return zeros.
    /// @dev The orders' records are not touched, except the link of one that is cut off alone. They stay as the makers'
    ///      claims to `amountOutMin` each (`LevelSweep.claim`). Both passes follow one path down the tree: at each branch
    ///      the better child is either cut off, if all of it qualifies, or it is where the path goes on. A bound on
    ///      creation left by an order that is gone, or has moved within the level, can end a sweep early, never late; the
    ///      next one goes on from there.
    function sweep(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 budget,
        uint256 created
    ) public returns (Swept memory swept) {
        uint256 header = _header(level);
        uint32 cursor = _field(header, ROOT);
        if (cursor & LEAF != 0 || cursor == 0) return swept;

        uint256 taken = _sums(level, orders, cursor);
        uint256 limit = budget << 64 | created;
        if (_takeable(taken, limit)) {
            // The whole level, in one write. Ids restart from 1, so the next queue at this price overwrites the old
            // nodes instead of growing.
            _setHeader(level, uint256(uint40(header >> EPOCH) + 1) << EPOCH);
            return _swept(taken, 0);
        }

        taken = 0;
        while (cursor & LEAF == 0) {
            uint256 node = _node(level, cursor);
            uint256 next = _add(taken, _sums(level, orders, _field(node, RIGHT)));
            bool take = _takeable(next, limit);
            if (take) taken = next;
            cursor = _field(node, take ? LEFT : RIGHT);
        }
        if (_count(taken) < 2) return swept;
        _cut(level, orders, header, limit, taken);
        return _swept(taken, level.orderIds[cursor ^ LEAF]);
    }

    /// @dev The second pass of `sweep`, which takes `taken` in all. The last node of the path always stays.
    function _cut(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 header,
        uint256 limit,
        uint256 taken
    ) private {
        uint32 cursor = _field(header, ROOT);
        uint32 anchor; // the last branch kept; the rest of the path is its right child
        uint256 before; // cut off so far
        bool loose; // branches between `anchor` and `cursor` were released
        while (cursor & LEAF == 0) {
            uint256 node = _node(level, cursor);
            uint32 right = _field(node, RIGHT);
            uint256 next = _add(before, _sums(level, orders, right));
            if (_takeable(next, limit)) {
                before = next;
                _setParent(level, orders, right, DETACHED);
                header = _release(level, header, cursor, node);
                cursor = _field(node, LEFT);
                loose = true;
            } else {
                if (loose) header = _link(level, orders, header, anchor, cursor);
                // Everything still to be cut is below this branch.
                if (before & ADDITIVE != taken & ADDITIVE) {
                    _uncount(level, cursor, (taken & ADDITIVE) - (before & ADDITIVE));
                }
                anchor = cursor;
                cursor = right;
                loose = false;
            }
        }
        if (loose) header = _link(level, orders, header, anchor, cursor);
        _setHeader(level, _set(header, SIZE, _field(header, SIZE) - _count(taken)));
    }

    function _uncount(AsyncFiller.PriceLevel storage level, uint32 id, uint256 sums) private {
        Branch storage branch = level.branches[id];
        uint256 old = branch.sums;
        if (old != UNKNOWN) branch.sums = old - sums;
    }

    /// @dev Put an unreachable branch on the free list. The rest of its record stays: rewriting a nonzero slot on reuse is
    ///      cheaper than clearing it here and filling it again.
    function _release(AsyncFiller.PriceLevel storage level, uint256 header, uint32 branch, uint256 node)
        private
        returns (uint256)
    {
        _setNode(level, branch, _set(node, PARENT, _field(header, FREE_BRANCH)));
        return _set(header, FREE_BRANCH, branch);
    }

    /// @dev Make `child` the right child of `anchor`, or the root.
    function _link(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 header,
        uint32 anchor,
        uint32 child
    ) private returns (uint256) {
        _setParent(level, orders, child, anchor);
        if (anchor == 0) return _set(header, ROOT, child);
        _setNode(level, anchor, _set(_node(level, anchor), RIGHT, child));
        return header;
    }

    /// @dev Add order `id` as the new leaf `ref` to a nonempty tree: place a branch where its key leaves the existing
    ///      paths. Returns the updated header and the new branch.
    function _split(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint256 header,
        bytes32 id,
        uint32 ref
    ) private returns (uint256, uint32 branch) {
        uint256 sums = _leafSums(orders, id);
        (uint32 cursor, uint256 node) = _locate(level, orders, _field(header, ROOT), ref, _key(orders, id), sums);
        (header, branch) = _newBranch(level, header);
        _setNode(level, branch, node);
        level.branches[branch].sums = _add(_sums(level, orders, cursor), sums);
        _setParent(level, orders, cursor, branch);
        if (_field(node, PARENT) == 0) header = _set(header, ROOT, branch);
        else _replaceChild(level, _field(node, PARENT), cursor, branch);
        return (header, branch);
    }

    /// @dev Where a leaf of `key` goes: above `cursor`, in a branch whose node word (parent included) is `node`. Counts
    ///      `sums` in on the way down.
    function _locate(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 root,
        uint32 ref,
        uint256 key,
        uint256 sums
    ) private returns (uint32 cursor, uint256 node) {
        cursor = root;
        while (cursor & LEAF == 0) {
            cursor = _child(_node(level, cursor), key);
        }
        // Reverts on an equal key.
        uint8 bit = BitMath.mostSignificantBit(key ^ _key(orders, level.orderIds[cursor ^ LEAF]));

        uint32 parent;
        cursor = root;
        while (cursor & LEAF == 0) {
            node = _node(level, cursor);
            if (uint8(node >> BIT) < bit) break;
            Branch storage branch = level.branches[cursor];
            branch.sums = _add(branch.sums, sums);
            parent = cursor;
            cursor = _child(node, key);
        }
        bool right = (key >> bit) & 1 != 0;
        node = uint256(parent) | uint256(right ? cursor : ref) << LEFT | uint256(right ? ref : cursor) << RIGHT
            | uint256(bit) << BIT;
    }

    /// @dev Replace `from` by `to` in the sums from `cursor` to the root. Both leave the latest sequence out.
    function _recount(AsyncFiller.PriceLevel storage level, uint32 cursor, uint256 from, uint256 to) private {
        while (cursor != 0) {
            if (cursor == DETACHED) revert OrderNotQueued();
            Branch storage branch = level.branches[cursor];
            uint256 sums = branch.sums;
            // Each field is at least `from`'s, and a partial fill only shrinks it, so nothing carries across fields.
            if (sums != UNKNOWN) branch.sums = sums - from + to;
            cursor = _field(_node(level, cursor), PARENT);
        }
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

    /// @notice Whether `id`, an order recorded at this level, is still in its queue rather than filled by a sweep.
    function isQueued(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bytes32 id
    ) internal view returns (bool) {
        uint256 order = _queueWord(orders, id);
        if (uint40(order >> ORDER_EPOCH) != uint40(_header(level) >> EPOCH)) return false;
        uint32 cursor = _field(order, ORDER_PARENT);
        while (cursor != 0) {
            if (cursor == DETACHED) return false;
            cursor = _field(_node(level, cursor), PARENT);
        }
        return true;
    }

    /// @notice The order to match first or last, zero when the level is empty.
    function extreme(AsyncFiller.PriceLevel storage level, bool first) internal view returns (bytes32 id) {
        uint32 cursor = _field(_header(level), ROOT);
        if (cursor == 0) return 0;
        while (cursor & LEAF == 0) {
            cursor = _field(_node(level, cursor), first ? RIGHT : LEFT);
        }
        return level.orderIds[cursor ^ LEAF];
    }

    /// @notice The most permissive exact limit in the level (its first order's), zero when it is empty.
    function mostPermissive(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        bool isBuy
    ) internal view returns (Ratio memory) {
        bytes32 id = extreme(level, true);
        if (id == 0) return Ratio(0, 0);
        uint256 amounts = _amounts(orders, id);
        // Numeraire per asset: a buy's input over its output, a sell's the other way round.
        return
            isBuy ? Ratio(uint128(amounts), uint128(amounts >> 128)) : Ratio(uint128(amounts >> 128), uint128(amounts));
    }

    /* ------------------------------------------------------------ keys */

    /// @dev Place in the matching order, greater first: the exact limit, then the rank.
    function _key(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id)
        private
        view
        returns (uint256)
    {
        return uint256(_price(_amounts(orders, id))) << 128 | _rank(_queueWord(orders, id));
    }

    /// @dev What an order gives per unit it asks, amountIn / amountOutMin, as a float: 8 bits of exponent, 120 of
    ///      mantissa. More is better for the taker on either side of the book. It is monotone in the exact ratio, and
    ///      equal ratios give equal results. Different ratios can only tie when they are within 2^-120 of each other.
    ///      Then bid and age decide between them, and each still settles at its own exact limit.
    function _price(uint256 amounts) internal pure returns (uint128) {
        unchecked {
            uint256 give = uint128(amounts);
            uint256 ask = amounts >> 128;
            if (ask == 0) return type(uint128).max;
            if (give == 0) return 0;
            uint256 shift = BitMath.mostSignificantBit(give); // 0..127
            uint256 quotient = (give << (255 - shift)) / ask; // at least 2^127
            uint256 top = BitMath.mostSignificantBit(quotient);
            return uint128((top + shift - 127) << 120 | (quotient >> (top - 120)) & ((1 << 120) - 1));
        }
    }

    /* ------------------------------------------------------------ sums */

    /// @dev One order's amounts word (128 bits each) as sums, without its sequence.
    function _pack(uint256 amounts) private pure returns (uint256) {
        uint256 low = uint128(amounts);
        uint256 high = amounts >> 128;
        return low > FIELD || high > FIELD ? UNKNOWN : low | high << OUT | 1 << COUNT;
    }

    function _add(uint256 a, uint256 b) private pure returns (uint256) {
        if (a == UNKNOWN || b == UNKNOWN) return UNKNOWN;
        if (
            (a & FIELD) + (b & FIELD) > FIELD || (a >> OUT & FIELD) + (b >> OUT & FIELD) > FIELD
                || uint256(_count(a)) + _count(b) > MAX_COUNT
        ) return UNKNOWN;
        uint256 latest = a >> CREATED > b >> CREATED ? a >> CREATED : b >> CREATED;
        return (a & ADDITIVE) + (b & ADDITIVE) | latest << CREATED;
    }

    /// @dev `limit` is the budget, above the 64-bit sequence that every order must have been created before.
    function _takeable(uint256 sums, uint256 limit) private pure returns (bool) {
        return sums != UNKNOWN && (sums >> OUT & FIELD) <= limit >> 64 && sums >> CREATED < uint64(limit);
    }

    function _count(uint256 sums) private pure returns (uint32) {
        return uint32(sums >> COUNT & MAX_COUNT);
    }

    /// @dev A queued order as sums.
    function _leafSums(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id)
        private
        view
        returns (uint256 sums)
    {
        sums = _pack(_amounts(orders, id));
        uint256 created = orders[id].createdSequence;
        return sums == UNKNOWN || created >= MAX_CREATED ? UNKNOWN : sums | created << CREATED;
    }

    function _swept(uint256 sums, bytes32 next) private pure returns (Swept memory) {
        return Swept(sums & FIELD, sums >> OUT & FIELD, _count(sums), next);
    }

    function _sums(
        AsyncFiller.PriceLevel storage level,
        mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders,
        uint32 ref
    ) private view returns (uint256) {
        return ref & LEAF != 0 ? _leafSums(orders, level.orderIds[ref ^ LEAF]) : level.branches[ref].sums;
    }

    /* ------------------------------------------------------------ packed words */

    /// @dev `OrderInfo` slot 1: amountIn (low) | amountOutMin (high).
    function _amounts(mapping(bytes32 orderId => AsyncFiller.OrderInfo) storage orders, bytes32 id)
        private
        view
        returns (uint256 word)
    {
        AsyncFiller.OrderInfo storage order = orders[id];
        assembly ("memory-safe") {
            word := sload(add(order.slot, 1))
        }
    }

    /// @dev The queue rank from `OrderInfo` slot 2: the bid, then the complement of the sequence.
    function _rank(uint256 order) internal pure returns (uint128) {
        return uint128(order) ^ type(uint64).max;
    }

    /// @dev The child of a branch on `key`'s side.
    function _child(uint256 node, uint256 key) private pure returns (uint32) {
        return (key >> uint8(node >> BIT)) & 1 != 0 ? _field(node, RIGHT) : _field(node, LEFT);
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
