// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {RadixPriceTree} from "./RadixPriceTree.sol";

/// @notice Exact-price summaries on a priority-key radix tree.
/// @dev A buy subtree stores its maximum limit; a sell subtree its minimum.
///      This is an existence certificate, not an approximation of an order's limit.
library EligiblePrice {
    using RadixPriceTree for RadixPriceTree.Tree;
    using RadixPriceTree for uint256;

    struct Ratio {
        uint128 numerator;
        uint128 denominator;
    }

    /// @dev Exact comparison of positive-denominator ratios with 128-bit terms, so neither product can overflow 256 bits.
    function le(Ratio memory a, Ratio memory b) internal pure returns (bool result) {
        unchecked {
            return uint256(a.numerator) * b.denominator <= uint256(b.numerator) * a.denominator;
        }
    }

    // Linked updates keep matching bytecode below the size limit; storage stays in the caller.
    function refresh(
        RadixPriceTree.Tree storage tree,
        mapping(uint32 => Ratio) storage bounds,
        uint128 rank,
        Ratio memory price,
        bool isBuy
    ) public {
        uint32 leaf = tree.leaves[rank];
        // Callers have just inserted rank or are refreshing a live order.
        // The leaf exists and order admission guarantees a positive denominator.
        bounds[leaf] = price;
        _repair(tree, bounds, tree._load(leaf)._parent(), isBuy, true);
    }

    function remove(RadixPriceTree.Tree storage tree, mapping(uint32 => Ratio) storage bounds, uint128 rank, bool isBuy)
        public
    {
        uint32 leaf = tree.leaves[rank];
        uint32 grandparent = tree._load(tree._load(leaf)._parent())._parent();
        tree.remove(rank);
        // Freed summaries are unreachable. Reuse overwrites the leaf and repairs
        // its new parent unconditionally before allowing an early exit above it.
        // The promoted sibling's summary is unchanged, including when it becomes the root.
        _repair(tree, bounds, grandparent, isBuy, false);
    }

    function _repair(
        RadixPriceTree.Tree storage tree,
        mapping(uint32 => Ratio) storage bounds,
        uint32 cursor,
        bool isBuy,
        bool forceFirst
    ) private {
        while (cursor != 0) {
            uint256 node = tree._load(cursor);
            uint256 left = _bound(bounds, node._left());
            uint256 right = _bound(bounds, node._right());
            uint256 next = _le(left, right) == isBuy ? right : left;
            Ratio storage previous = bounds[cursor];
            uint256 old;
            assembly ("memory-safe") {
                old := sload(previous.slot)
            }
            // Only this subtree changed. Once its exact summary is unchanged,
            // every ancestor sees the same pair of child summaries as before.
            // On insertion the first branch may be recycled: equal old bytes do
            // not imply its new ancestors are current. Always propagate past it.
            if (old == next) {
                if (!forceFirst) break;
            } else {
                assembly ("memory-safe") {
                    sstore(previous.slot, next)
                }
            }
            forceFirst = false;
            cursor = node._parent();
        }
    }

    /// @dev A stored `Ratio` as its slot: numerator in the low 128 bits, denominator in the high.
    function _bound(mapping(uint32 => Ratio) storage bounds, uint32 id) private view returns (uint256 word) {
        Ratio storage ratio = bounds[id];
        assembly ("memory-safe") {
            word := sload(ratio.slot)
        }
    }

    /// @dev `le` on slot words.
    function _le(uint256 a, uint256 b) private pure returns (bool result) {
        assembly ("memory-safe") {
            let mask := 0xffffffffffffffffffffffffffffffff
            result := iszero(gt(mul(and(a, mask), shr(128, b)), mul(and(b, mask), shr(128, a))))
        }
    }

    function _eligible(uint256 bound, uint256 limit, bool isBuy) private pure returns (bool) {
        return isBuy ? _le(limit, bound) : _le(bound, limit);
    }

    /// @notice Highest priority key among orders crossing `limit`, in at most 128 branches.
    /// @dev Right children have greater priority keys. No backtracking or linear scan.
    function best(
        RadixPriceTree.Tree storage tree,
        mapping(uint32 => Ratio) storage bounds,
        Ratio memory limit,
        bool isBuy
    ) internal view returns (bool found, uint128 rank) {
        uint32 cursor = tree.root;
        uint256 limitWord = uint256(limit.denominator) << 128 | limit.numerator;
        if (cursor == 0 || !_eligible(_bound(bounds, cursor), limitWord, isBuy)) return (false, 0);
        uint256 node = tree._load(cursor);
        while (!node._isLeaf()) {
            uint32 right = node._right();
            node = tree._load(_eligible(_bound(bounds, right), limitWord, isBuy) ? right : node._left());
        }
        return (true, node._price());
    }
}
