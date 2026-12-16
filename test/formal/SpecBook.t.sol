// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {Test, stdError} from "forge-std/Test.sol";
import {AsyncFillerBookHarness, BookMintEndpoint} from "./AsyncFillerBookHarness.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {EligiblePrice} from "@async-swap/libraries/EligiblePrice.sol";
import {RadixPriceTree} from "@async-swap/libraries/RadixPriceTree.sol";

/// @notice `AsyncFillerBookHarness` plus the three `AsyncFiller` functions it doesn't expose:
///         `_append` on its own, and the views `bestAtPrice` / `level` (real library code, linked as in
///         the hook, on the harness's own `pid → Book`).
contract SpecBookHarness is AsyncFillerBookHarness {
    function append(bytes32 pid, bytes32 id) external {
        AsyncFiller._append(pools[pid], books[pid], id);
    }

    function bestAtPrice(bytes32 pid, bool isBuy, uint128 price) external view returns (bytes32) {
        return AsyncFiller.bestAtPrice(pools[pid], books[pid], isBuy, price);
    }

    function libLevel(bytes32 pid, bool isBuy, uint128 price) external view returns (bytes32, bytes32, uint32) {
        return AsyncFiller.level(books[pid], isBuy, price);
    }
}

/// @notice Bytecode checks of the named specs in `formal/Refinement/Swarm/SpecBook.lean` (`RemoveSpec`,
///         `AppendSpec`, `BestAtPriceSpec`, `LevelSpec`) and of the queue theorems proved from them.
///         Each spec field is checked on the real `AsyncFiller._remove` / `_append` / `bestAtPrice` /

///         both sides, up to three price levels a side, with escrowed bids), then
///         perturbed with storage writes for the revert cases. Expected values are computed from the
///         spec's definitions (`removeState`/`removeBook`, `appendState`/`appendBook`, `bestAtPriceOf`,
///         `levelOf`) on the pre-state read back from storage; `Writes` (only the pool's own `State` /
///         `Book` is written) is checked with `vm.accesses` against the slots those definitions name.
contract SpecBookFormalTest is Test {
    SpecBookHarness h;

    bytes32 constant PID = keccak256("formal.specbook.pid");
    uint256 constant MIN_FEE = 100_000;

    // Pre-state snapshots (storage, to keep the stack small).
    bytes32[] internal ids;
    mapping(bytes32 => AsyncFiller.OrderInfo) internal pre;
    bytes32[] internal allowed;

    // The target order and its level / trees before the call.
    AsyncFiller.OrderInfo internal so;
    bytes32 internal sId;
    uint256 internal sWord0;
    bytes32 internal sHd0;
    bytes32 internal sTl0;
    uint32 internal sC0;
    uint32 internal sNext0; // the target level tree's nextNodeId before `_remove`
    uint256 internal sFree0; // ... and its freeIds length
    uint128 internal sKey;
    TreeSnap internal sLt;
    TreeSnap internal sSt;

    /// @dev A level's queue around one order: `leaf` is the order's leaf id, `branch` its parent.
    struct TreeSnap {
        uint32 root;
        uint256 counters;
        uint32 freeLeaf; // newest released ids
        uint32 freeBranch;
        uint32 leaf;
        uint32 branch;
        uint32 sibling; // a reference
        uint256 branchWord;
        uint32 gp;
        bool gpLeft; // branch gp's left child is `branch`
    }

    function setUp() public {
        vm.etch(address(0xB00C), type(BookMintEndpoint).runtimeCode);
        h = new SpecBookHarness();
    }

    // ================================================================ storage reads

    function _bookWord() internal view returns (uint256) {
        return uint256(vm.load(address(h), h.bookSlot(PID)));
    }

    function _open() internal view returns (uint64) {
        return uint64(_bookWord() >> 64);
    }

    function _sideBase(bool isBuy) internal view returns (bytes32) {
        return bytes32(uint256(h.bookSlot(PID)) + (isBuy ? 1 : 4));
    }

    function _levelBase(bool isBuy, uint128 price) internal view returns (bytes32) {
        return h.levelSlot(PID, isBuy, price);
    }

    function _levelTree(bool isBuy, uint128 price) internal view returns (bytes32) {
        return _levelBase(isBuy, price);
    }

    /// @dev `PriceLevel` header: root | size | nextLeaf | freeLeaf | nextBranch | freeBranch, 32 bits each.
    function _headerField(bytes32 t, uint256 i) internal view returns (uint32) {
        return uint32(uint256(vm.load(address(h), t)) >> (32 * i));
    }

    function _rootOf(bytes32 t) internal view returns (uint32) {
        return _headerField(t, 0);
    }

    /// @dev Both id counters, as one value.
    function _countersOf(bytes32 t) internal view returns (uint256) {
        return uint256(_headerField(t, 2)) << 32 | _headerField(t, 4);
    }

    function _idsSlot(bytes32 t, uint256 leaf) internal pure returns (bytes32) {
        return keccak256(abi.encode(leaf, uint256(t) + 1));
    }

    function _idAt(bytes32 t, uint256 leaf) internal view returns (bytes32) {
        return vm.load(address(h), _idsSlot(t, leaf));
    }

    /// @dev `branches[id]`: the node word, then the bound.
    function _nodeSlot(bytes32 t, uint256 id) internal pure returns (bytes32) {
        return keccak256(abi.encode(id, uint256(t) + 2));
    }

    function _node(bytes32 t, uint256 id) internal view returns (uint256) {
        return uint256(vm.load(address(h), _nodeSlot(t, id)));
    }

    function _left(bytes32 t, uint256 id) internal view returns (uint32) {
        return uint32(_node(t, id) >> 32);
    }

    function _right(bytes32 t, uint256 id) internal view returns (uint32) {
        return uint32(_node(t, id) >> 64);
    }

    /// @dev Parent of a reference: in the branch's node, or in the leaf's order.
    function _parentOf(bytes32 t, uint32 ref) internal view returns (uint32) {
        if (ref & EligiblePrice.LEAF == 0) return uint32(_node(t, ref));
        return h.order(PID, _idAt(t, ref ^ EligiblePrice.LEAF)).parent;
    }

    function _count(bool isBuy, uint128 price) internal view returns (uint32 c) {
        (,, c) = h.level(PID, isBuy, price);
    }

    function _snap(bytes32 t, uint32 leaf) internal view returns (TreeSnap memory s) {
        s.root = _rootOf(t);
        s.counters = _countersOf(t);
        s.freeLeaf = _headerField(t, 3);
        s.freeBranch = _headerField(t, 5);
        s.leaf = leaf;
        if (leaf != 0 && leaf | EligiblePrice.LEAF != s.root) {
            s.branch = _parentOf(t, leaf | EligiblePrice.LEAF);
            s.branchWord = _node(t, s.branch);
            s.sibling = _left(t, s.branch) == leaf | EligiblePrice.LEAF ? _right(t, s.branch) : _left(t, s.branch);
            s.gp = uint32(s.branchWord);
            s.gpLeft = _left(t, s.gp) == s.branch;
        }
    }

    // ================================================================ books

    /// @dev Price key of `addOrder(amountIn = k ether, amountOutMin = 1 ether)`: k·1e18 for a bid,
    ///      floor(1e36 / (k·1e18)) for an ask.
    /// @dev The level of a built order with `k` ether in for 1 ether out (`_build` sets `zeroForOne = !isBuy`).
    function _priceFor(bool isBuy, uint256 k) internal pure returns (uint128) {
        return AsyncFiller._priceKey(isBuy, !isBuy, k * 1 ether, 1 ether);
    }

    /// @dev Build paid orders, optionally removing and reinserting some to exercise tree reuse.
    function _build(uint256 seed, uint8 mode, uint256 n) internal {
        h.setPoolFields(PID, address(0), address(0), address(0));
        delete ids;
        for (uint256 i; i < n; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            bytes32 id = keccak256(abi.encode(seed, "id", i));
            bool isBuy = r & 1 == 1;
            h.addOrder(
                PID,
                AsyncFiller.NewOrder({
                    id: id,
                    owner: address(uint160(r >> 8)),
                    amountIn: (1 + (r >> 8) % 3) * 1 ether,
                    amountOutMin: 1 ether,
                    isBuy: isBuy,
                    zeroForOne: !isBuy,
                    priorityFee: MIN_FEE + (r >> 16) % 1000,
                    poolId: PoolId.wrap(bytes32(0)) // no minimum is set here, so it is not read
                })
            );
            if (mode == 1 && (r >> 40) & 1 == 1) {
                AsyncFiller.OrderInfo memory o = h.order(PID, id);

                h.setOrder(PID, id, o);
                h.remove(PID, id);
                h.append(PID, id);
            }
            ids.push(id);
        }
    }

    function _snapOrders(bytes32 extra1, bytes32 extra2, bytes32 extra3) internal {
        for (uint256 i; i < ids.length; ++i) {
            pre[ids[i]] = h.order(PID, ids[i]);
        }
        pre[extra1] = h.order(PID, extra1);
        pre[extra2] = h.order(PID, extra2);
        pre[extra3] = h.order(PID, extra3);
    }

    function _eqOrder(AsyncFiller.OrderInfo memory a, AsyncFiller.OrderInfo memory b, string memory m) internal pure {
        assertEq(a.owner, b.owner, m);
        assertEq(a.amountIn, b.amountIn, m);
        assertEq(a.amountOutMin, b.amountOutMin, m);
        assertEq(a.price, b.price, m);

        assertEq(a.isBuy, b.isBuy, m);
        assertEq(a.zeroForOne, b.zeroForOne, m);
        assertEq(a.sequence, b.sequence, m);
        assertEq(a.priorityFee, b.priorityFee, m);
    }

    // ================================================================ write sets (`Writes`)

    function _allowOrder(bytes32 id) internal {
        bytes32 s = h.orderSlot(PID, id);
        for (uint256 k; k < 8; ++k) {
            allowed.push(bytes32(uint256(s) + k));
        }
    }

    /// @dev Every slot of a level that a removal or insertion can write: the header, the leaves and branches (node
    ///      and bound) up to two past the counters, and the queue words of the orders around the changed leaf.
    function _allowLevel(bool isBuy, uint128 price) internal {
        bytes32 t = _levelBase(isBuy, price);
        allowed.push(t);
        for (uint256 i; i <= uint256(_headerField(t, 2)) + 2; ++i) {
            allowed.push(_idsSlot(t, i));
        }
        for (uint256 i; i <= uint256(_headerField(t, 4)) + 2; ++i) {
            allowed.push(_nodeSlot(t, i));
            allowed.push(bytes32(uint256(_nodeSlot(t, i)) + 1));
        }
        for (uint256 i; i < ids.length; ++i) {
            allowed.push(bytes32(uint256(h.orderSlot(PID, ids[i])) + 2));
        }
    }

    function _assertWritesWithin() internal {
        (, bytes32[] memory writes) = vm.accesses(address(h));
        for (uint256 i; i < writes.length; ++i) {
            bool ok;
            for (uint256 j; j < allowed.length; ++j) {
                if (writes[i] == allowed[j]) {
                    ok = true;
                    break;
                }
            }
            assertTrue(ok, "write outside the pool's State/Book slots the spec names");
        }
        delete allowed;
    }

    function _assertNoWrites() internal {
        (, bytes32[] memory writes) = vm.accesses(address(h));
        assertEq(writes.length, 0, "view wrote storage");
    }

    // Bitmap write footprint: only the leaf word and its two ancestors can change.
    bytes32[3] internal bitmapSlots;
    uint256[3] internal bitmapBefore;
    uint256[3] internal bitmapMasks;

    function _bitmapContains(bytes32 t, uint128 price) internal view returns (bool) {
        bytes32 leaf = keccak256(abi.encode(uint256(price) >> 8, uint256(t) + 2));
        return uint256(vm.load(address(h), leaf)) & (uint256(1) << (price & 255)) != 0;
    }

    function _snapBitmap(bytes32 t, uint128 price) internal {
        uint256 word = uint256(price) >> 8;
        uint256 group = word >> 8;
        bitmapSlots[0] = keccak256(abi.encode(word, uint256(t) + 2));
        bitmapSlots[1] = keccak256(abi.encode(group, uint256(t) + 1));
        bitmapSlots[2] = t;
        bitmapMasks = [uint256(1) << (price & 255), uint256(1) << (word & 255), uint256(1) << group];
        for (uint256 i; i < 3; ++i) {
            bitmapBefore[i] = uint256(vm.load(address(h), bitmapSlots[i]));
        }
    }

    function _allowBitmap(bytes32 t, uint128 price) internal {
        allowed.push(t);
        allowed.push(keccak256(abi.encode(uint256(price) >> 16, uint256(t) + 1)));
        allowed.push(keccak256(abi.encode(uint256(price) >> 8, uint256(t) + 2)));
    }

    function _checkBitmap(bool adding, bool changed) internal view {
        bool propagate = changed;
        for (uint256 i; i < 3; ++i) {
            uint256 old = bitmapBefore[i];
            uint256 want = !propagate ? old : (adding ? old | bitmapMasks[i] : old & ~bitmapMasks[i]);
            assertEq(uint256(vm.load(address(h), bitmapSlots[i])), want, "bitmap word transition");
            propagate = propagate && (adding ? old == 0 : want == 0);
        }
    }

    // ================================================================ _remove

    struct RmIn {
        uint256 seed;
        uint8 n;
        uint8 pick;
        bool prio;
        uint8 kind;
        uint256 junk;
    }

    /// @dev Built book, the target id, then (kind != 0) one storage perturbation.
    function _rmSetup(RmIn memory x, bool perturb) internal returns (bytes32 id) {
        uint256 n = 1 + x.n % 6;
        _build(x.seed, x.prio ? 1 : 0, n);
        id = ids[x.pick % n];
        if (!perturb) return id;
        uint8 kind = x.kind % 7;
        AsyncFiller.OrderInfo memory o = h.order(PID, id);
        if (kind == 1) {} else if (kind == 2) {
            h.setOpenOrderCount(PID, 0);
        } else if (kind == 3) {
            (bytes32 hd, bytes32 tl,) = h.level(PID, o.isBuy, o.price);
            h.setLevel(PID, o.isBuy, o.price, hd, tl, 0);
        } else if (kind == 4) {
            id = keccak256(abi.encode(x.junk, "unknown"));
        } else if (kind == 5) {
            uint24 fresh = uint24(1_700_000 + x.junk % 1000);
            o.price = fresh;
            h.setOrder(PID, id, o);
            h.setLevel(PID, o.isBuy, fresh, id, id, 1);
        } else if (kind == 6) {
            o.priorityFee = uint64(x.junk);
            h.setOrder(PID, id, o);
        }
    }

    /// @dev `RemoveOk` / `removeErr` on the current storage. The queue finds the order by the leaf its record names,
    ///      so a changed bid (kind 6) does not stop a removal, and a level that does not hold it does.
    function _predictRemove(bytes32 id) internal view returns (bool ok, bytes memory err) {
        AsyncFiller.OrderInfo memory o = h.order(PID, id);
        uint32 count = _count(o.isBuy, o.price);
        if (_idAt(_levelTree(o.isBuy, o.price), o.leaf) != id) {
            return (false, abi.encodeWithSelector(EligiblePrice.OrderNotQueued.selector));
        }
        if (count == 0) return (false, stdError.arithmeticError);
        if (_open() == 0) return (false, stdError.arithmeticError);
        if (count == 1 && !_bitmapContains(_sideBase(o.isBuy), o.price)) {
            return (false, abi.encodeWithSelector(RadixPriceTree.PriceLevelMissing.selector));
        }
        return (true, "");
    }

    function testFuzz_RemoveSpec_reverts(RmIn memory x) public {
        bytes32 id = _rmSetup(x, true);
        (bool ok, bytes memory err) = _predictRemove(id);
        if (ok) {
            h.remove(PID, id);
        } else {
            vm.expectRevert(err);
            h.remove(PID, id);
        }
    }

    function testFuzz_RemoveSpec_progress(RmIn memory x) public {
        bytes32 id = _rmSetup(x, false);
        (bool ok,) = _predictRemove(id);
        assertTrue(ok, "RemoveOk on a well-formed book");
        h.remove(PID, id);
    }

    function testFuzz_RemoveSpec_post(RmIn memory x) public {
        bytes32 id = _rmSetup(x, false);
        (bool ok,) = _predictRemove(id);
        assertTrue(ok);
        _snapTarget(id);
        _snapOrders(id, bytes32(0), bytes32(0));
        sKey = _prioKey(so);
        sLt = _snap(_levelTree(so.isBuy, so.price), so.leaf);
        _snapBitmap(_sideBase(so.isBuy), so.price);
        _allowLevel(so.isBuy, so.price);
        _allowBitmap(_sideBase(so.isBuy), so.price);
        allowed.push(h.bookSlot(PID));

        vm.record();
        h.remove(PID, id);
        _assertWritesWithin();

        _checkRemoveOrders(id);
        assertEq(_bookWord(), sWord0 - (uint256(1) << 64), "openOrderCount - 1, rest of the word kept");
        if (sC0 == 1) _checkRemoveCleared();
        else _checkRemoveKept();
    }

    function _snapTarget(bytes32 id) internal {
        sId = id;
        so = h.order(PID, id);
        sWord0 = _bookWord();
        (sHd0, sTl0, sC0) = h.level(PID, so.isBuy, so.price);
    }

    /// @dev The emptied level: the side tree's `removeTree`; the level itself is left in place, empty
    ///      (the Lean spec's `clearLevel` still describes the old full delete).
    function _checkRemoveCleared() internal view {
        (bytes32 hd, bytes32 tl, uint32 c) = h.level(PID, so.isBuy, so.price);
        assertEq(hd, bytes32(0));
        assertEq(tl, bytes32(0));
        assertEq(c, 0);
        // The emptied level stays in place: its queue is empty, its id counters and released ids are kept for reuse.
        _checkRemoveTree(_levelTree(so.isBuy, so.price), sLt);
        assertEq(h.priorityOrderId(PID, so.isBuy, so.price, sKey), bytes32(0));

        _checkBitmap(false, true);
    }

    /// @dev A level that keeps orders: `remLevel`, side tree untouched.
    function _checkRemoveKept() internal view {
        (,, uint32 c) = h.level(PID, so.isBuy, so.price);
        assertEq(c, sC0 - 1, "orderCount - 1");

        _checkRemoveTree(_levelTree(so.isBuy, so.price), sLt);
        assertEq(h.priorityOrderId(PID, so.isBuy, so.price, sKey), bytes32(0));

        _checkBitmap(false, false);
    }

    function _checkRemoveOrders(bytes32 id) internal view {
        for (uint256 i; i < ids.length + 1; ++i) {
            bytes32 x = i < ids.length ? ids[i] : id;
            AsyncFiller.OrderInfo memory want = pre[x];

            _eqOrder(h.order(PID, x), want, "removeState");
        }
    }

    /// @dev `removeTree` in full: the leaf and its branch released (linked to the id released before, the rest of the
    ///      branch kept), the sibling re-parented, the grandparent or root pointed at it, the counters kept.
    function _checkRemoveTree(bytes32 t, TreeSnap memory s) internal view {
        assertEq(_countersOf(t), s.counters, "id counters kept");
        assertEq(_headerField(t, 3), s.leaf, "leaf released");
        assertEq(uint256(_idAt(t, s.leaf)), s.freeLeaf, "released leaf linked");
        if (s.leaf | EligiblePrice.LEAF == s.root) {
            assertEq(_rootOf(t), 0, "root removed");
            assertEq(_headerField(t, 5), s.freeBranch, "no branch released");
            return;
        }
        assertEq(_headerField(t, 5), s.branch, "branch released");
        assertEq(
            _node(t, s.branch),
            (s.branchWord & ~uint256(type(uint32).max)) | s.freeBranch,
            "released branch linked, rest kept"
        );
        assertEq(_parentOf(t, s.sibling), s.gp, "sibling re-parented");
        assertEq(_rootOf(t), s.gp == 0 ? s.sibling : s.root, "root");
        if (s.gp != 0) {
            assertEq(s.gpLeft ? _left(t, s.gp) : _right(t, s.gp), s.sibling, "grandparent points at sibling");
        }
    }

    // ================================================================ _append

    struct ApIn {
        uint256 seed;
        uint8 n;
        bool prio;
        bool isBuy;
        uint8 priceKind;
        uint64 seq;
        uint64 fee;
        bool escrowed;
        uint256 junk;
        uint8 kind;
    }

    /// @dev Built book, then a fresh order `id` written with arbitrary links, sequence, fee and key at
    ///      an existing level (priceKind 0..2) or a fresh one, then (kind != 0) one perturbation.
    function _apSetup(ApIn memory x, bool perturb) internal returns (bytes32 id) {
        _build(x.seed, x.prio ? 1 : 0, 1 + x.n % 6);
        id = keccak256(abi.encode(x.seed, "new"));
        uint8 pk = x.priceKind % 4;
        uint128 price = pk < 3 ? _priceFor(x.isBuy, pk + 1) : uint128(1_700_000 + x.junk % 1000);
        h.setOrder(
            PID,
            id,
            AsyncFiller.OrderInfo({
                owner: address(uint160(x.junk)),
                createdSequence: uint48(x.seq),
                reprices: 0,
                amountIn: uint128(x.junk >> 3),
                amountOutMin: uint128(x.junk >> 5),
                price: uint24(price),
                isBuy: x.isBuy,
                zeroForOne: (x.junk >> 1) & 1 == 1,
                sequence: x.seq,
                priorityFee: x.fee,
                leaf: 0,
                parent: 0,
                epoch: 0
            })
        );
        if (!perturb) return id;
        uint8 kind = x.kind % 4;
        if (kind == 1) {} else if (kind == 2) {
            (bytes32 hd, bytes32 tl,) = h.level(PID, x.isBuy, price);
            h.setLevel(PID, x.isBuy, price, hd, tl, type(uint32).max);
        } else if (kind == 3) {
            h.setOpenOrderCount(PID, type(uint64).max);
        }
    }

    function _prioKey(AsyncFiller.OrderInfo memory o) internal pure returns (uint128) {
        uint256 fee = o.priorityFee;
        return uint128((fee % 2 ** 64) * 2 ** 64 + (2 ** 64 - 1 - uint256(o.sequence)));
    }

    function testFuzz_AppendSpec_progress(ApIn memory x) public {
        x.prio = false;
        x.priceKind %= 3; // an existing level price
        bytes32 id = _apSetup(x, false);
        AsyncFiller.OrderInfo memory o = h.order(PID, id);
        vm.assume(_count(o.isBuy, o.price) != 0);
        h.append(PID, id);
    }

    function testFuzz_AppendSpec_post_guards(ApIn memory x) public {
        x.kind = 2 + x.kind % 2;
        bytes32 id = _apSetup(x, true);
        (bool s,) = address(h).call(abi.encodeCall(SpecBookHarness.append, (PID, id)));
        assertFalse(s, "succeeded with a full counter");
    }

    function testFuzz_AppendSpec_post(ApIn memory x) public {
        bytes32 id = _apSetup(x, false);
        bool duplicate = _presentVariant(id, x.kind % 3);
        _snapTarget(id);
        sKey = _prioKey(so);
        _snapOrders(id, bytes32(0), bytes32(0));
        bytes32 lt = _levelTree(so.isBuy, so.price);
        bytes32 st = _sideBase(so.isBuy);
        sLt = _snap(lt, 0);
        _snapBitmap(st, so.price);
        if (duplicate) {
            // The old tree kept a rank it already held. Sequences are unique, so the queue rejects one instead.
            vm.expectRevert(bytes(""));
            h.append(PID, id);
            return;
        }
        _allowOrder(id);
        _allowOrder(sTl0);
        _allowLevel(so.isBuy, so.price);
        _allowBitmap(st, so.price);
        allowed.push(h.bookSlot(PID));
        // other keys / prices whose leaves must be kept (the book's orders and one arbitrary key)
        (uint256[] memory oKeys, uint32[] memory oLeaf) = _otherLeaves(x.junk);

        vm.record();
        h.append(PID, id);
        _assertWritesWithin();

        assertEq(_bookWord(), sWord0 + (uint256(1) << 64), "openOrderCount + 1, rest of the word kept");
        _checkAppendOrders(id);
        _checkAppendLevel(id, lt, oKeys, oLeaf);
        _checkBitmap(true, sC0 == 0);
    }

    /// @dev Variants that reached `TreeInserted.present`: (1) the new order's priority key equals a
    ///      resting order's at the same level (same sequence and fee); (2) the level's
    ///      count is zeroed while its price stays in the side's tree.
    function _presentVariant(bytes32 id, uint8 v) internal returns (bool duplicate) {
        AsyncFiller.OrderInfo memory o = h.order(PID, id);
        if (v == 1) {
            for (uint256 i; i < ids.length; ++i) {
                AsyncFiller.OrderInfo memory r = h.order(PID, ids[i]);
                if (r.isBuy == o.isBuy && r.price == o.price) {
                    o.sequence = r.sequence;
                    o.priorityFee = r.priorityFee;
                    (o.amountIn, o.amountOutMin) = (r.amountIn, r.amountOutMin); // the exact price is part of the key

                    h.setOrder(PID, id, o);
                    return true;
                }
            }
        } else if (v == 2) {
            (bytes32 hd, bytes32 tl,) = h.level(PID, o.isBuy, o.price);
            h.setLevel(PID, o.isBuy, o.price, hd, tl, 0);
        }
    }

    function _otherLeaves(uint256 junk) internal view returns (uint256[] memory keys, uint32[] memory leaves) {
        keys = new uint256[](ids.length + 1);
        leaves = new uint32[](ids.length + 1);
        for (uint256 i; i < ids.length; ++i) {
            keys[i] = _prioKey(pre[ids[i]]);
            leaves[i] = h.leafOf(PID, so.isBuy, so.price, uint128(keys[i]));
        }
        keys[ids.length] = uint128(junk);
        leaves[ids.length] = h.leafOf(PID, so.isBuy, so.price, uint128(junk));
    }

    function _checkAppendLevel(bytes32 id, bytes32 lt, uint256[] memory oKeys, uint32[] memory oLeaf) internal view {
        (,, uint32 c) = h.level(PID, so.isBuy, so.price);
        assertEq(c, sC0 + 1, "orderCount + 1");

        assertEq(h.priorityOrderId(PID, so.isBuy, so.price, sKey), id, "priorityOrderIds[k] := id");
        _checkInserted(lt, sLt, sKey, oKeys, oLeaf);
    }

    function _checkAppendOrders(bytes32 id) internal view {
        for (uint256 i; i < ids.length + 1; ++i) {
            bytes32 x = i < ids.length ? ids[i] : id;
            AsyncFiller.OrderInfo memory want = pre[x];

            _eqOrder(h.order(PID, x), want, "appendState");
        }
    }

    /// @dev `TreeInserted t t' k`, with `others` checked on the given keys: the new leaf reuses the newest released id
    ///      or takes the next one, and no other order moves to another leaf.
    function _checkInserted(
        bytes32 t,
        TreeSnap memory s,
        uint256 k,
        uint256[] memory others,
        uint32[] memory othersLeaf
    ) internal view {
        for (uint256 i; i < others.length; ++i) {
            if (others[i] == k) continue;
            assertEq(h.leafOf(PID, so.isBuy, so.price, uint128(others[i])), othersLeaf[i], "other leaves kept");
        }
        uint32 leaf = h.leafOf(PID, so.isBuy, so.price, uint128(k));
        assertEq(leaf, s.freeLeaf != 0 ? s.freeLeaf : uint32(s.counters >> 32) + 1, "leaf id");
        uint32 branch = h.order(PID, _idAt(t, leaf)).parent;
        uint32 wantBranch = s.root == 0 ? 0 : s.freeBranch != 0 ? s.freeBranch : uint32(s.counters) + 1;
        assertEq(branch, wantBranch, "branch id");
    }

    // ================================================================ bestAtPrice / level

    struct RdIn {
        uint256 seed;
        uint8 n;
        bool isBuy;
        uint8 priceKind;
        uint256 junk;
    }

    function _rdSetup(RdIn memory x, uint8 mode) internal returns (uint128 price) {
        _build(x.seed, mode, x.n % 7);
        uint8 pk = x.priceKind % 4;
        price = pk < 3 ? _priceFor(x.isBuy, pk + 1) : uint128(x.junk);
    }

    /// @dev `bestOf T highest` by the walk `BestOrder.firstLeaf` does (books here are small), as the order's id.
    function _bestOf(bytes32 t, bool highest) internal view returns (bytes32) {
        uint32 c = _rootOf(t);
        if (c == 0) return bytes32(0);
        for (uint256 i; i < 300; ++i) {
            if (c & EligiblePrice.LEAF != 0) return _idAt(t, c ^ EligiblePrice.LEAF);
            c = highest ? _right(t, c) : _left(t, c);
        }
        revert("walk too long");
    }

    /// @notice formal/Refinement/Swarm/SpecBook.lean:213 — BestAtPriceSpec.priority: in priority mode bestAtPrice returns priorityOrderIds[key] for the key bestOf(level tree, highest) finds (key 0 on an empty tree) and writes nothing.
    function testFuzz_BestAtPriceSpec_priority(RdIn memory x) public {
        uint128 price = _rdSetup(x, 1);
        bytes32 want = _bestOf(_levelTree(x.isBuy, price), true);
        vm.record();
        assertEq(h.bestAtPrice(PID, x.isBuy, price), want);
        _assertNoWrites();
    }

    /// @notice formal/Refinement/Swarm/SpecBook.lean:233 — LevelSpec.priority: in priority mode level returns levelPrio (the ids under the level tree's highest and lowest keys, 0 for an empty tree, and orderCount) and writes nothing.
    function testFuzz_LevelSpec_priority(RdIn memory x) public {
        uint128 price = _rdSetup(x, 1);
        bytes32 t = _levelTree(x.isBuy, price);
        (bytes32 wantHead, bytes32 wantTail) = (_bestOf(t, true), _bestOf(t, false));
        uint32 c = _count(x.isBuy, price);
        vm.record();
        (bytes32 a, bytes32 b, uint32 d) = h.libLevel(PID, x.isBuy, price);
        _assertNoWrites();
        assertEq(a, wantHead);
        assertEq(b, wantTail);
        assertEq(d, c);
    }
}
