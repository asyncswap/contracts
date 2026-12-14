// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {FormalRefA} from "./formal/FormalHarnessesA.sol";
import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {EligiblePrice} from "@async-swap/libraries/EligiblePrice.sol";

/// @notice One price level's queue against a plain list of its orders. After every step the whole stored structure is
///         walked: pointers, ranks, bounds, sizes and released ids.
contract EligiblePriceTest is FormalRefA {
    uint32 constant LEAF = EligiblePrice.LEAF;

    AsyncFiller.PriceLevel private level;
    mapping(bytes32 => AsyncFiller.OrderInfo) private orders;
    bytes32[] private live;

    function _id(uint128 rank) private pure returns (bytes32) {
        return keccak256(abi.encode("order", rank));
    }

    /// @dev Rank: the bid, then the complement of the sequence.
    function _rank(bytes32 id) private view returns (uint128) {
        return uint128(orders[id].priorityFee) << 64 | uint128(type(uint64).max - orders[id].sequence);
    }

    /// @dev The order's exact limit n/d: a buy pays n for d, a sell asks n for d.
    function _limit(bytes32 id, bool buy) private view returns (uint256 n, uint256 d) {
        AsyncFiller.OrderInfo storage o = orders[id];
        return buy ? (o.amountIn, o.amountOutMin) : (o.amountOutMin, o.amountIn);
    }

    function _setLimit(bytes32 id, uint256 n, uint256 d, bool buy) private {
        (orders[id].amountIn, orders[id].amountOutMin) = buy ? (uint128(n), uint128(d)) : (uint128(d), uint128(n));
    }

    /// @dev Queue an order of this rank, or change a queued one's limit in place as a partial fill does.
    function _put(uint128 rank, uint256 n, uint256 d, bool buy) private {
        bytes32 id = _id(rank);
        bool queued = orders[id].leaf != 0;
        _setLimit(id, n, d, buy);
        if (queued) {
            EligiblePrice.refresh(level, orders, id, buy);
            return;
        }
        orders[id].owner = address(1);
        orders[id].priorityFee = uint64(rank >> 64);
        orders[id].sequence = type(uint64).max - uint64(rank);
        EligiblePrice.insert(level, orders, id, buy);
        live.push(id);
    }

    function _take(uint256 i, bool buy) private {
        bytes32 id = live[i];
        EligiblePrice.remove(level, orders, id, buy);
        delete orders[id];
        live[i] = live[live.length - 1];
        live.pop();
    }

    function _le(uint256 an, uint256 ad, uint256 bn, uint256 bd) private pure returns (bool) {
        return an * bd <= bn * ad;
    }

    function _check(uint256 n, uint256 d, bool buy) private view {
        _checkReads(n, d, buy);
        _structure(buy);
    }

    function _checkReads(uint256 n, uint256 d, bool buy) private view {
        bytes32 expected;
        bytes32 first;
        bytes32 last;
        for (uint256 i; i < live.length; ++i) {
            bytes32 id = live[i];
            (uint256 on, uint256 od) = _limit(id, buy);
            bool ok = buy ? _le(n, d, on, od) : _le(on, od, n, d);
            if (ok && (expected == 0 || _rank(id) > _rank(expected))) expected = id;
            if (first == 0 || _rank(id) > _rank(first)) first = id;
            if (last == 0 || _rank(id) < _rank(last)) last = id;
        }
        assertEq(
            EligiblePrice.best(level, orders, EligiblePrice.Ratio(uint128(n), uint128(d)), buy), expected, "eligible"
        );
        assertEq(EligiblePrice.extreme(level, true), first, "highest rank");
        assertEq(EligiblePrice.extreme(level, false), last, "lowest rank");
    }

    function _structure(bool buy) private view {
        assertEq(level.size, live.length, "size");
        EligiblePrice.Ratio memory all = EligiblePrice.mostPermissive(level, orders, buy);
        if (level.root == 0) {
            assertEq(live.length, 0);
            assertEq(all.numerator + all.denominator, 0, "empty: no limit");
        } else {
            Sub memory tree = _walk(level.root, 0, 128, buy);
            assertEq(tree.leaves, live.length, "every order reachable once");
            _assertSame(all, tree.bound);
        }
        // Every id ever issued is in use or on its list, exactly once.
        uint256 free;
        for (uint32 id = level.freeLeaf; id != 0; id = uint32(uint256(level.orderIds[id]))) {
            ++free;
        }
        assertEq(free + live.length, level.nextLeaf, "leaf ids");
        uint256 branches = live.length == 0 ? 0 : live.length - 1;
        for (uint32 id = level.freeBranch; id != 0; id = level.branches[id].parent) {
            ++branches;
        }
        assertEq(branches, level.nextBranch, "branch ids");
    }

    struct Sub {
        uint256 leaves;
        uint128 lo; // lowest and highest rank
        uint128 hi;
        EligiblePrice.Ratio bound;
    }

    /// @dev Walk the subtree at `ref`; `bit` is its parent's branch bit (128 above the root).
    function _walk(uint32 ref, uint32 parent, uint256 bit, bool buy) private view returns (Sub memory) {
        if (ref & LEAF != 0) {
            bytes32 id = level.orderIds[ref ^ LEAF];
            assertEq(orders[id].leaf, ref ^ LEAF, "order names its leaf");
            assertEq(orders[id].parent, parent, "order names its parent");
            (uint256 n, uint256 d) = _limit(id, buy);
            return Sub(1, _rank(id), _rank(id), EligiblePrice.Ratio(uint128(n), uint128(d)));
        }
        EligiblePrice.Branch memory b = level.branches[ref];
        assertEq(b.parent, parent, "branch parent");
        assertLt(b.bit, bit, "branch bits descend");
        Sub memory l = _walk(b.left, ref, b.bit, buy);
        Sub memory r = _walk(b.right, ref, b.bit, buy);
        assertTrue((l.hi >> b.bit) & 1 == 0 && (r.lo >> b.bit) & 1 == 1, "split by the bit");
        assertEq(uint256(l.lo) >> b.bit >> 1, uint256(r.hi) >> b.bit >> 1, "common prefix");
        _assertSame(b.bound, EligiblePrice.le(l.bound, r.bound) == buy ? r.bound : l.bound);
        return Sub(l.leaves + r.leaves, l.lo, r.hi, b.bound);
    }

    /// @dev Equal as ratios: ties may keep either order's terms.
    function _assertSame(EligiblePrice.Ratio memory a, EligiblePrice.Ratio memory b) private pure {
        assertGt(a.denominator, 0);
        assertEq(uint256(a.numerator) * b.denominator, uint256(b.numerator) * a.denominator, "exact bound");
    }

    function testFuzz_mutationsAndEligibility(uint256 seed, bool buy, bool ties) public {
        for (uint256 i; i < 60; ++i) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            if (seed % 3 == 0 && live.length != 0) {
                _take((seed >> 8) % live.length, buy);
            } else {
                // A few bids and many ages, so ranks differ in high and low bits. `ties` draws from few limits.
                uint128 rank = uint128((seed >> 16) % 3) << 64 | uint128((seed >> 24) % 24);
                uint256 n = ties ? 1 + (seed >> 64) % 3 : 1 + uint256(uint64(seed >> 64));
                uint256 d = ties ? 1 + (seed >> 128) % 3 : 1 + uint256(uint64(seed >> 128));
                _put(rank, n, d, buy);
            }
            _check(ties ? 1 + (seed >> 192) % 3 : 1 + uint256(uint64(seed >> 192)), 1 + (seed >> 32) % 3, buy);
        }
    }

    /// @notice Removal finds the order through its leaf, and only in the level that holds it.
    function testFuzz_removeRejectsAnOrderThatIsNotQueued(uint64 seq, bool buy) public {
        _put(uint128(seq), 1, 1, buy);
        _put(uint128(seq) | 1 << 64, 1, 1, buy);
        vm.expectRevert(EligiblePrice.OrderNotQueued.selector);
        this.remove(keccak256("unknown"), buy);
        bytes32 id = live[0];
        this.remove(id, buy);
        vm.expectRevert(EligiblePrice.OrderNotQueued.selector); // the record still names the released leaf
        this.remove(id, buy);
    }

    function remove(bytes32 id, bool buy) external {
        EligiblePrice.remove(level, orders, id, buy);
    }

    function test_full128BranchPathAndIdReuse() public {
        _put(0, 1, 1, false);
        for (uint256 i; i < 128; ++i) {
            _put(uint128(uint256(1) << i), 2, 1, false);
        }
        _checkReads(1, 1, false); // too deep to walk recursively
        uint32 node = orders[_id(0)].parent;
        uint256 depth;
        while (node != 0) {
            node = level.branches[node].parent;
            ++depth;
        }
        assertEq(depth, 128);
        (uint32 leaves, uint32 branches) = (level.nextLeaf, level.nextBranch);
        while (live.length != 0) {
            _take(live.length - 1, false);
        }
        assertEq(level.root, 0);
        _put(0, 3, 1, false);
        _put(type(uint128).max, 1, 1, false);
        assertEq(level.nextLeaf, leaves);
        assertEq(level.nextBranch, branches);
        _check(1, 1, false);
    }

    function test_recycledSummaryMustPropagateToNewAncestors() public {
        _recycledSummary(false);
    }

    function test_recycledBuySummaryMustPropagateToNewAncestors() public {
        _recycledSummary(true);
    }

    function _recycledSummary(bool buy) private {
        _put(0, buy ? 1 : 10, 1, buy);
        _put(1, buy ? 10 : 1, 1, buy);
        _put(2, 5, 1, buy);
        uint32 recycled = orders[_id(1)].parent;
        _take(1, buy);
        _check(5, 1, buy);
        // Reinsert the same extremum into the same recycled branch. Its stale
        // summary equals the new one, but the root must still be updated.
        _put(1, buy ? 10 : 1, 1, buy);
        assertEq(orders[_id(1)].parent, recycled);
        _check(buy ? 10 : 1, 1, buy);
    }

    function test_fullWidthRatioComparison() public pure {
        uint128 m = type(uint128).max;
        assertTrue(EligiblePrice.le(EligiblePrice.Ratio(m - 1, m), EligiblePrice.Ratio(m, m)));
        assertFalse(EligiblePrice.le(EligiblePrice.Ratio(m, m - 1), EligiblePrice.Ratio(m, m)));
        assertTrue(EligiblePrice.le(EligiblePrice.Ratio(m, m), EligiblePrice.Ratio(1, 1)));
    }

    function testFuzz_fullWidthComparison(uint128 a, uint128 b, uint128 c, uint128 d) public pure {
        // Independent schoolbook multiplication in four 128-bit limbs, not mulmod.
        (uint256 ah, uint256 al) = _mul512(a, d);
        (uint256 bh, uint256 bl) = _mul512(c, b);
        assertEq(
            EligiblePrice.le(EligiblePrice.Ratio(a, b), EligiblePrice.Ratio(c, d)), ah < bh || (ah == bh && al <= bl)
        );
    }
}
