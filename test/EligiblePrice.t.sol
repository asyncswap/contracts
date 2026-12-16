// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {FormalRefA} from "./formal/FormalHarnessesA.sol";
import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {EligiblePrice} from "@async-swap/libraries/EligiblePrice.sol";

/// @notice One price level's queue against a plain list of its orders. After every step the whole stored structure is
///         walked: pointers, keys, sums, sizes and released ids.
contract EligiblePriceTest is FormalRefA {
    uint32 constant LEAF = EligiblePrice.LEAF;

    AsyncFiller.PriceLevel private level;
    mapping(bytes32 => AsyncFiller.OrderInfo) private orders;
    bytes32[] private live;

    bytes32[] private swept;
    uint256 private keptLeaves; // ids held by swept subtrees
    uint256 private keptBranches;
    uint256 private sweeps;
    uint48 private created;
    uint256 private early; // sweeps that a stale bound ended
    uint256 private partialSweeps;

    function _id(uint128 rank) private view returns (bytes32) {
        return keccak256(abi.encode("order", rank, swept.length));
    }

    function _rank(bytes32 id) private view returns (uint128) {
        return uint128(orders[id].priorityFee) << 64 | uint128(type(uint64).max - orders[id].sequence);
    }

    /// @dev Matching order by cross-multiplication: more given per unit asked, then the rank.
    function _ahead(bytes32 a, bytes32 b) private view returns (bool) {
        uint256 l = uint256(orders[a].amountIn) * orders[b].amountOutMin;
        uint256 r = uint256(orders[b].amountIn) * orders[a].amountOutMin;
        return l == r ? _rank(a) > _rank(b) : l > r;
    }

    function _queue(bytes32 id, uint128 rank, uint256 give, uint256 ask) private {
        orders[id].owner = address(1);
        orders[id].createdSequence = ++created;
        orders[id].priorityFee = uint64(rank >> 64);
        orders[id].sequence = type(uint64).max - uint64(rank);
        (orders[id].amountIn, orders[id].amountOutMin) = (uint128(give), uint128(ask));
        EligiblePrice.insert(level, orders, id);
        live.push(id);
    }

    /// @dev Queue an order of this rank, unless one is queued.
    function _put(uint128 rank, uint256 give, uint256 ask) private {
        for (uint256 i; i < live.length; ++i) {
            if (_rank(live[i]) == rank) return;
        }
        _queue(_id(rank), rank, give, ask);
    }

    /// @dev Shrink a queued order in place, as a partial fill does: the minimum is rounded up.
    function _shrink(bytes32 id, uint256 rest) private {
        AsyncFiller.OrderInfo storage o = orders[id];
        uint256 old = uint256(o.amountIn) | uint256(o.amountOutMin) << 128;
        o.amountOutMin = uint128((uint256(o.amountOutMin) * rest + o.amountIn - 1) / o.amountIn);
        o.amountIn = uint128(rest);
        EligiblePrice.refresh(level, orders, id, old);
    }

    function _take(uint256 i) private {
        bytes32 id = live[i];
        EligiblePrice.remove(level, orders, id);
        delete orders[id];
        _forget(i);
    }

    function _forget(uint256 i) private {
        live[i] = live[live.length - 1];
        live.pop();
    }

    function _first() private view returns (uint256 best) {
        for (uint256 i = 1; i < live.length; ++i) {
            if (_ahead(live[i], live[best])) best = i;
        }
    }

    /// @dev Take the best orders one by one while the budget lasts, and compare with one call.
    function _sweep(uint256 budget) private {
        _sweep(budget, created + 1);
    }

    function _sweep(uint256 budget, uint256 before) private {
        uint256 n = live.length;
        uint256 from = swept.length;
        EligiblePrice.Swept memory got = EligiblePrice.sweep(level, orders, budget, before);
        uint256 give;
        uint256 ask;
        while (live.length != 0) {
            uint256 i = _first();
            bytes32 id = live[i];
            if (ask + orders[id].amountOutMin > budget || orders[id].createdSequence >= before) break;
            // Every order ever queued is older than the taker: no bound can be stale, the sweep must be complete.
            if (before <= created && swept.length - from == got.orderCount) {
                ++early;
                break;
            }
            give += orders[id].amountIn;
            ask += orders[id].amountOutMin;
            swept.push(id);
            _forget(i);
        }
        uint256 count = swept.length - from;
        if (count < 2) {
            assertEq(got.orderCount + got.amountIn + got.amountOutMin, 0, "nothing to sweep");
            if (count == 1) {
                live.push(swept[from]);
                swept.pop();
            }
            return;
        }
        assertEq(got.orderCount, count, "swept count");
        assertEq(got.amountIn, give, "swept input");
        assertEq(got.amountOutMin, ask, "swept minimum");
        assertEq(got.nextOrderId, live.length == 0 ? bytes32(0) : live[_first()], "next order");
        ++sweeps;
        if (count == n) {
            (keptLeaves, keptBranches) = (0, 0);
        } else {
            ++partialSweeps;
            keptLeaves += count;
            // Each subtree of k leaves holds k - 1 branches; the branches between them were released.
            for (uint256 i = from; i < swept.length; ++i) {
                if (orders[swept[i]].parent != type(uint32).max) keptBranches += 1;
            }
            for (uint32 b = 1; b <= level.nextBranch; ++b) {
                if (level.branches[b].parent == type(uint32).max && _isNew(b, from)) keptBranches -= 1;
            }
        }
    }

    /// @dev Whether detached branch `b` was cut off by the sweep whose orders start at `from`.
    function _isNew(uint32 b, uint256 from) private view returns (bool) {
        uint32 ref = level.branches[b].left;
        while (ref & LEAF == 0) {
            ref = level.branches[ref].left;
        }
        bytes32 id = level.orderIds[ref ^ LEAF];
        for (uint256 i = from; i < swept.length; ++i) {
            if (swept[i] == id) return true;
        }
        return false;
    }

    function _check(bool buy) private view {
        bytes32 first;
        bytes32 last;
        for (uint256 i; i < live.length; ++i) {
            bytes32 id = live[i];
            assertTrue(EligiblePrice.isQueued(level, orders, id), "queued");
            if (first == 0 || _ahead(id, first)) first = id;
            if (last == 0 || _ahead(last, id)) last = id;
        }
        for (uint256 i; i < swept.length; ++i) {
            assertFalse(EligiblePrice.isQueued(level, orders, swept[i]), "swept");
        }
        assertEq(EligiblePrice.extreme(level, true), first, "first");
        assertEq(EligiblePrice.extreme(level, false), last, "last");
        assertEq(level.size, live.length, "size");
        EligiblePrice.Ratio memory limit = EligiblePrice.mostPermissive(level, orders, buy);
        if (first != 0) {
            assertEq(limit.numerator, buy ? orders[first].amountIn : orders[first].amountOutMin);
            assertEq(limit.denominator, buy ? orders[first].amountOutMin : orders[first].amountIn);
            assertEq(_walk(level.root, 0, 256).leaves, live.length, "every order reachable once");
        } else {
            assertEq(level.root, 0);
            assertEq(limit.numerator + limit.denominator, 0);
        }
        // Every id ever issued is in use, in a swept subtree or on its list, exactly once.
        uint256 free;
        for (uint32 id = level.freeLeaf; id != 0; id = uint32(uint256(level.orderIds[id]))) {
            ++free;
        }
        assertEq(free + live.length + keptLeaves, level.nextLeaf, "leaf ids");
        uint256 branches = live.length == 0 ? 0 : live.length - 1;
        for (uint32 id = level.freeBranch; id != 0; id = level.branches[id].parent) {
            ++branches;
        }
        assertEq(branches + keptBranches, level.nextBranch, "branch ids");
    }

    struct Sub {
        uint256 leaves;
        uint256 lo; // lowest and highest key
        uint256 hi;
        uint256 sums;
    }

    /// @dev Walk the subtree at `ref`; `bit` is its parent's branch bit (256 above the root).
    function _walk(uint32 ref, uint32 parent, uint256 bit) private view returns (Sub memory) {
        if (ref & LEAF != 0) {
            bytes32 id = level.orderIds[ref ^ LEAF];
            AsyncFiller.OrderInfo storage o = orders[id];
            assertEq(o.leaf, ref ^ LEAF, "order names its leaf");
            assertEq(o.parent, parent, "order names its parent");
            uint256 key =
                uint256(EligiblePrice._price(uint256(o.amountIn) | uint256(o.amountOutMin) << 128)) << 128 | _rank(id);
            return Sub(
                1,
                key,
                key,
                uint256(o.amountIn) | uint256(o.amountOutMin) << 100 | 1 << 200 | uint256(o.createdSequence) << 220
            );
        }
        EligiblePrice.Branch memory b = level.branches[ref];
        assertEq(b.parent, parent, "branch parent");
        assertLt(b.bit, bit, "branch bits descend");
        Sub memory l = _walk(b.left, ref, b.bit);
        Sub memory r = _walk(b.right, ref, b.bit);
        assertTrue((l.hi >> b.bit) & 1 == 0 && (r.lo >> b.bit) & 1 == 1, "split by the bit");
        assertEq(l.lo >> b.bit >> 1, r.hi >> b.bit >> 1, "common prefix");
        uint256 low = (1 << 220) - 1;
        assertEq(b.sums & low, (l.sums & low) + (r.sums & low), "sums");
        uint256 latest = l.sums >> 220 > r.sums >> 220 ? l.sums >> 220 : r.sums >> 220;
        assertGe(b.sums >> 220, latest, "bounds the latest order");
        return Sub(l.leaves + r.leaves, l.lo, r.hi, b.sums & low | latest << 220);
    }

    function _campaign(uint256 seed, bool buy, bool ties, uint256 steps) private {
        for (uint256 i; i < steps; ++i) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            uint256 action = seed % 12;
            if (action < 2 && live.length != 0) {
                _take((seed >> 8) % live.length);
            } else if (action == 2 && live.length != 0) {
                bytes32 id = live[(seed >> 8) % live.length];
                if (orders[id].amountIn > 1) _shrink(id, 1 + (seed >> 16) % (orders[id].amountIn - 1));
            } else if (action < 5) {
                uint256 all;
                for (uint256 j; j < live.length; ++j) {
                    all += orders[live[j]].amountOutMin;
                }
                uint256 budget = (seed >> 16) % 5 == 0 ? all : (seed >> 24) % (all + 1);
                // Half of the takers are older than some of the level.
                _sweep(budget, (seed >> 160) % 2 == 0 ? created + 1 : created + 1 - (seed >> 168) % (created / 2 + 1));
            } else {
                // A few bids and many ages, so ranks differ in high and low bits. `ties` draws from few limits.
                uint128 rank = uint128((seed >> 16) % 3) << 64 | uint128((seed >> 24) % 4096);
                uint256 give = ties ? 1 + (seed >> 64) % 3 : 1 + uint256(uint64(seed >> 64)) % 1e15;
                uint256 ask = ties ? 1 + (seed >> 128) % 3 : 1 + uint256(uint64(seed >> 128)) % 1e15;
                _put(rank, give, ask);
            }
            _check(buy);
        }
    }

    function testFuzz_mutationsAndSweeps(uint256 seed, bool buy, bool ties) public {
        _campaign(seed, buy, ties, 60);
    }

    /// @dev A fixed seed, so the campaign cannot pass without sweeping.
    function test_campaignSweeps() public {
        _campaign(7, true, false, 120);
        assertGt(partialSweeps, 3);
        assertGt(sweeps, partialSweeps, "whole levels too");
        emit log_named_uint("ended early by a stale bound", early);
        emit log_named_uint("sweeps", sweeps);
        emit log_named_uint("partial", partialSweeps);
        emit log_named_uint("orders", swept.length);
    }

    /// @notice Removal finds the order through its leaf, and only in the level that holds it.
    function testFuzz_removeRejectsAnOrderThatIsNotQueued(uint64 seq) public {
        _put(uint128(seq), 1, 1);
        _put(uint128(seq) | 1 << 64, 1, 1);
        vm.expectRevert(EligiblePrice.OrderNotQueued.selector);
        this.remove(keccak256("unknown"));
        bytes32 id = live[0];
        this.remove(id);
        vm.expectRevert(EligiblePrice.OrderNotQueued.selector); // the record still names the released leaf
        this.remove(id);
    }

    /// @notice A swept order cannot leave the queue again, at any depth of the subtree that was cut off.
    function testFuzz_removeRejectsASweptOrder(uint256 seed) public {
        for (uint256 i; i < 24; ++i) {
            _put(uint128(uint256(keccak256(abi.encode(seed, i))) % 4096), 1, 1);
        }
        _sweep(live.length - 1 - seed % 8);
        assertEq(partialSweeps, 1);
        for (uint256 i; i < swept.length; ++i) {
            vm.expectRevert(EligiblePrice.OrderNotQueued.selector);
            this.remove(swept[i]);
        }
        _check(true);
    }

    function remove(bytes32 id) external {
        EligiblePrice.remove(level, orders, id);
    }

    function test_full128BranchPathAndIdReuse() public {
        _put(0, 1, 1);
        bytes32 deepest = live[0];
        for (uint256 i; i < 128; ++i) {
            _put(uint128(uint256(1) << i), 1, 1);
        }
        uint32 node = orders[deepest].parent;
        uint256 depth;
        while (node != 0) {
            node = level.branches[node].parent;
            ++depth;
        }
        assertEq(depth, 128);
        (uint32 leaves, uint32 branches) = (level.nextLeaf, level.nextBranch);
        while (live.length != 0) {
            _take(live.length - 1);
        }
        assertEq(level.root, 0);
        _put(0, 3, 1);
        _put(type(uint128).max, 1, 1);
        assertEq(level.nextLeaf, leaves);
        assertEq(level.nextBranch, branches);
        _check(false);
    }

    function test_takesOnlyOlderOrders() public {
        _put(9, 3, 1);
        _put(8, 3, 1);
        _put(7, 2, 1);
        _sweep(type(uint128).max, 3); // the third was created at 3, so it would be the maker
        assertEq(swept.length, 2);
        assertEq(live.length, 1);
        _check(true);
    }

    /// @notice Sums that outgrow their field make a subtree unsweepable as a whole, never wrong, and cause no revert.
    function test_hugeOrderOnlyBlocksItself() public {
        _put(1, 3, 1);
        _put(2, 3, 1);
        _put(3, 2, 1);
        _queue(keccak256("huge"), 4, type(uint128).max, type(uint128).max);
        assertEq(level.branches[uint32(level.root)].sums, type(uint256).max, "unknown");
        EligiblePrice.Swept memory got = EligiblePrice.sweep(level, orders, type(uint128).max, created + 1);
        assertEq(got.orderCount, 3, "the orders ahead of it still go");
        assertEq(got.amountIn, 8);
        assertEq(got.nextOrderId, keccak256("huge"));
        EligiblePrice.remove(level, orders, keccak256("huge"));
        assertEq(level.size, 0);
    }

    /// @notice The float key never inverts two prices, and only ties prices within 2^-119.
    function testFuzz_priceIsMonotone(uint128 a, uint128 b, uint128 c, uint128 d) public pure {
        vm.assume(b != 0 && d != 0);
        uint128 x = EligiblePrice._price(uint256(a) | uint256(b) << 128);
        uint128 y = EligiblePrice._price(uint256(c) | uint256(d) << 128);
        uint256 l = uint256(a) * d;
        uint256 r = uint256(c) * b;
        if (l == r) assertEq(x, y);
        else if (l > r) assertGe(x, y);
        else assertLe(x, y);
        if (x == y && l != r) assertLe(l > r ? l - r : r - l, (l > r ? l : r) >> 119);
    }

    /// @dev Neighbours: random inputs rarely come close.
    function testFuzz_priceIsMonotoneNearby(uint128 a, uint128 b, uint8 up, uint8 down) public pure {
        vm.assume(b > 255 && a < type(uint128).max - 255);
        testFuzz_priceIsMonotone(a, b, a + up, b - down);
        testFuzz_priceIsMonotone(a, b, a + up, b);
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
