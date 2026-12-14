// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {FormalRefA, RadixPriceTreeHarness} from "./FormalHarnessesA.sol";
import {RadixPriceTree} from "@async-swap/libraries/RadixPriceTree.sol";

/// @notice Bytecode checks of `formal/Refinement/Swarm/AsyncSwapRemove.lean`: the real
///         `RadixPriceTree.remove` on a harness tree. The trees are valid ones, built with up to 8 fuzzed
///         inserts and some removals (so released ids are present), and the result is compared node by node
///         with `removeTree`, written out below. The Lean model still keeps released ids in an array and
///         leaves freed nodes as they were; here each freed node's `parent` links the id freed before it.
contract AsyncSwapRemoveFormalTest is FormalRefA {
    uint256 constant MAX_PRICES = 8;
    /// @dev Ids 0 .. 2 * MAX_PRICES - 1 cover every node of such a tree.
    uint256 constant N = 2 * MAX_PRICES;

    RadixPriceTreeHarness h;

    struct Snap {
        uint32 root;
        uint32 next;
        RadixPriceTree.Node[N] nodes;
        uint32[] free;
    }

    function setUp() public {
        h = new RadixPriceTreeHarness();
    }

    /// @dev Inserts `prices`, removes up to 3 of them, and returns the prices still present.
    function _build(uint128[MAX_PRICES] memory prices, uint8 removals) internal returns (uint128[] memory live) {
        live = new uint128[](MAX_PRICES);
        uint256 n;
        for (uint256 i; i < MAX_PRICES; ++i) {
            if (h.insert(prices[i])) live[n++] = prices[i];
        }
        for (uint256 i; i < removals % 4 && n > 1; ++i) {
            h.remove(live[--n]);
        }
        assembly ("memory-safe") {
            mstore(live, n)
        }
    }

    function _snap() internal view returns (Snap memory s) {
        s.root = h.root();
        s.next = h.nextNodeId();
        s.free = h.freeIds();
        assertLt(s.next, N, "every id is in the snapshot");
        for (uint256 i; i < N; ++i) {
            s.nodes[i] = h.node(uint32(i));
        }
    }

    function _push(uint32[] memory a, uint32 x) internal pure returns (uint32[] memory b) {
        b = new uint32[](a.length + 1);
        for (uint256 i; i < a.length; ++i) {
            b[i] = a[i];
        }
        b[a.length] = x;
    }

    function _freeTree(Snap memory t, uint32 id) internal pure {
        t.nodes[id].parent = _last(t.free);
        t.free = _push(t.free, id);
    }

    /// @dev `removeTree t price` from AsyncSwapRemove.lean with linked released ids; `leafId = t.leaves price`.
    function _removeTree(Snap memory t, uint32 leafId) internal pure {
        if (leafId == t.root) {
            t.root = 0;
            _freeTree(t, leafId);
            return;
        }
        uint32 branchId = t.nodes[leafId].parent;
        uint32 siblingId = t.nodes[branchId].left == leafId ? t.nodes[branchId].right : t.nodes[branchId].left;
        uint32 gp = t.nodes[branchId].parent;
        if (gp == 0) t.root = siblingId;
        else if (t.nodes[gp].left == branchId) t.nodes[gp].left = siblingId;
        else t.nodes[gp].right = siblingId;
        t.nodes[siblingId].parent = gp;
        _freeTree(t, branchId);
        _freeTree(t, leafId);
    }

    function _assertTree(Snap memory t) internal view {
        assertEq(h.root(), t.root, "root");
        assertEq(h.nextNodeId(), t.next, "nextNodeId");
        for (uint256 i; i < N; ++i) {
            assertEq(abi.encode(h.node(uint32(i))), abi.encode(t.nodes[i]), "node");
        }
        assertEq(abi.encode(h.freeIds()), abi.encode(t.free), "freeIds");
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapRemove.lean:48 — reverts PriceLevelMissing iff leaves[price] = 0,
    ///         otherwise returns and writes back exactly removeTree(tree, price).
    function testFuzz_remove_run(
        uint128[MAX_PRICES] memory prices,
        uint8 removals,
        uint256 pick,
        uint128 absent,
        bool missing
    ) public {
        uint128[] memory live = _build(prices, removals);
        uint128 price = missing ? absent : live[pick % live.length];
        uint32 leafId = h.leaf(price);
        Snap memory s = _snap();
        if (leafId == 0) {
            vm.expectRevert(RadixPriceTree.PriceLevelMissing.selector);
            h.remove(price);
            return;
        }
        h.remove(price);
        _removeTree(s, leafId);
        _assertTree(s);
        assertEq(h.leaf(price), 0, "leaves[price] cleared");
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapRemove.lean:104 — the only revert is PriceLevelMissing, exactly
    ///         when leaves[price] = 0.
    function testFuzz_remove_reverts_iff(
        uint128[MAX_PRICES] memory prices,
        uint8 removals,
        uint256 pick,
        uint128 absent,
        bool missing
    ) public {
        uint128[] memory live = _build(prices, removals);
        uint128 price = missing ? absent : live[pick % live.length];
        bool present = h.leaf(price) != 0;
        (bool ok, bytes memory ret) = address(h).call(abi.encodeCall(h.remove, (price)));
        assertEq(ok, present, "reverts iff leaves[price] = 0");
        if (!ok) assertEq(ret, abi.encodeWithSelector(RadixPriceTree.PriceLevelMissing.selector));
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapRemove.lean:115 — succeeds whenever the price is present, down to
    ///         the empty tree, writing removeTree each time.
    function testFuzz_remove_ok(uint128[MAX_PRICES] memory prices, uint8 removals) public {
        uint128[] memory live = _build(prices, removals);
        for (uint256 i; i < live.length; ++i) {
            Snap memory s = _snap();
            uint32 leafId = h.leaf(live[i]);
            h.remove(live[i]);
            _removeTree(s, leafId);
            _assertTree(s);
        }
        assertEq(h.root(), 0, "empty");
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapRemove.lean:115 — remove_ok on valid trees built by insert:
    ///         removing every present price succeeds.
    function testFuzz_remove_ok_validTree(uint128[] memory prices, uint256 order) public {
        uint256 n = prices.length < 16 ? prices.length : 16;
        for (uint256 i; i < n; ++i) {
            h.insert(prices[i]);
        }
        for (uint256 i; i < n; ++i) {
            uint128 p = prices[(i + order % n) % n];
            if (h.leaf(p) != 0) h.remove(p);
            assertEq(h.leaf(p), 0);
        }
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapRemove.lean:126 — on success only the tree is written:
    ///         leaves[price] cleared, other leaves and nextNodeId unchanged, freeIds gets [leaf] (leaf was the
    ///         root) or [branch, leaf] appended.
    function testFuzz_remove_footprint(uint128[MAX_PRICES] memory prices, uint8 removals, uint256 pick) public {
        uint128[] memory live = _build(prices, removals);
        uint128 price = live[pick % live.length];
        uint32[] memory leaves = new uint32[](live.length);
        for (uint256 i; i < live.length; ++i) {
            leaves[i] = h.leaf(live[i]);
        }
        uint32 leafId = h.leaf(price);
        uint32 branchId = h.node(leafId).parent;
        bool wasRoot = leafId == h.root();
        uint32[] memory free = h.freeIds();
        uint32 next = h.nextNodeId();
        h.remove(price);
        for (uint256 i; i < live.length; ++i) {
            assertEq(h.leaf(live[i]), live[i] == price ? 0 : leaves[i], "only leaves[price] cleared");
        }
        assertEq(h.nextNodeId(), next, "nextNodeId unchanged");
        uint32[] memory want = wasRoot ? _push(free, leafId) : _push(_push(free, branchId), leafId);
        assertEq(abi.encode(h.freeIds()), abi.encode(want), "freeIds");
        assertEq(h.sentinel(), 0x5e17, "nothing outside the tree");
    }
}
