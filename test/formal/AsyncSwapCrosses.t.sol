// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {AsyncBookHarness, FormalRefA} from "./FormalHarnessesA.sol";
import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {FullMath} from "v4-core/libraries/FullMath.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";

/// @notice Direct bytecode checks of the real internal AsyncMatching._crosses helper.
///         Isolated arithmetic tests include deliberately invalid orders (zero minimums,
///         overflowing quotients). They do not construct or claim a valid indexed book.
contract AsyncSwapCrossesFormalTest is FormalRefA {
    bytes32 constant BID = keccak256("bid");
    bytes32 constant ASK = keccak256("ask");

    AsyncBookHarness h;
    PoolKey key;

    struct Amounts {
        uint128 bIn;
        uint128 bOut;
        uint128 sIn;
        uint128 sOut;
    }

    /// @dev The keys `_crosses` is called with; it takes them as arguments.
    uint128 bidKey;
    uint128 askKey;

    function setUp() public {
        h = new AsyncBookHarness();
        key = PoolKey(Currency.wrap(address(1)), Currency.wrap(address(2)), 0x800000, 60, IHooks(address(0)));
    }

    function _order(bool isBuy, uint128 amountIn, uint128 amountOutMin, uint64 seq)
        internal
        pure
        returns (AsyncFiller.OrderInfo memory o)
    {
        o.owner = address(0xA11CE);
        o.amountIn = amountIn;
        o.amountOutMin = amountOutMin;
        o.isBuy = isBuy;
        o.sequence = seq;
    }

    function _book(uint128 bk, uint128 sk, Amounts memory a) internal {
        (bidKey, askKey) = (bk, sk);
        h.setOrder(BID, _order(true, a.bIn, a.bOut, 1));
        h.setOrder(ASK, _order(false, a.sIn, a.sOut, 2));
    }

    /// @dev Runs matchBook once. Returns (reverted, revert data, crosses-was-true).
    function _run() internal returns (bool reverted, bytes memory ret, bool crossed) {
        vm.record();
        bool ok;
        (ok, ret) = address(h).staticcall(abi.encodeCall(h.crosses, (BID, ASK, bidKey, askKey)));
        (, bytes32[] memory writes) = vm.accesses(address(h));
        reverted = !ok;
        assertEq(writes.length, 0, "_crosses writes nothing");
        if (ok) crossed = abi.decode(ret, (bool));
    }

    function _observable(Amounts memory a) internal pure returns (bool) {
        return a.bIn != 0 && a.sIn != 0;
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapCrosses.lean:23 — full run: distinct keys return bk > sk; equal
    ///         keys with sell.amountOutMin = 0 revert with panic 0x12; else return
    ///         floor(buy.in * sell.in / sell.out) >= buy.out. Amounts are 128-bit, so the product always fits
    ///         256 bits (the Lean statement still has the former 512-bit `mulDiv` cases).
    function testFuzz_crosses_run(uint128 bk, uint128 sk, Amounts memory a, bool sameKey, bool zeroDen) public {
        if (sameKey) sk = bk;
        if (zeroDen) a.sOut = 0;
        _book(bk, sk, a);
        (bool reverted, bytes memory ret, bool crossed) = _run();
        if (bk != sk) {
            assertFalse(reverted, "distinct keys never revert");
            if (_observable(a)) assertEq(crossed, bk > sk);
        } else if (a.sOut == 0) {
            assertTrue(reverted);
            assertEq(ret, _panic(0x12), "d = 0: panic 0x12");
        } else {
            assertFalse(reverted);
            assertEq(crossed, FullMath.mulDiv(a.bIn, a.sIn, a.sOut) >= a.bOut);
        }
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapCrosses.lean:48 — distinct keys: never reverts, returns
    ///         buyKey > sellKey, whatever the orders hold (zero denominators included).
    function testFuzz_crosses_ne_any(uint128 bk, uint128 sk, Amounts memory a) public {
        vm.assume(bk != sk);
        _book(bk, sk, a);
        (bool reverted,, bool crossed) = _run();
        assertFalse(reverted);
        if (_observable(a)) assertEq(crossed, bk > sk);
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapCrosses.lean:57 — equal keys and sell.amountOutMin = 0: reverts
    ///         with panic 0x12 for every pair of 128-bit inputs.
    function testFuzz_crosses_reverts_div0(uint128 k, uint128 bIn, uint128 bOut, uint128 sIn) public {
        _book(k, k, Amounts(bIn, bOut, sIn, 0));
        (bool reverted, bytes memory ret,) = _run();
        assertTrue(reverted);
        assertEq(ret, _panic(0x12), "d = 0: panic 0x12");
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapCrosses.lean:57 — the largest inputs: their product is just below
    ///         2^256, so dividing by zero is still panic 0x12 and not an overflow (0x11).
    function test_crosses_reverts_div0_largestAmounts() public {
        _book(1, 1, Amounts(type(uint128).max, 1, type(uint128).max, 0));
        (bool reverted, bytes memory ret,) = _run();
        assertTrue(reverted);
        assertEq(ret, _panic(0x12), "panic 0x12");
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapCrosses.lean:66 — that theorem's overflow case (a quotient of 2^256
    ///         or more) cannot arise from 128-bit amounts: equal keys with sell.amountOutMin != 0 never revert,
    ///         the largest inputs included.
    function testFuzz_crosses_neverOverflows(uint128 k, Amounts memory a, bool largest) public {
        if (largest) (a.bIn, a.sIn) = (type(uint128).max, type(uint128).max);
        vm.assume(a.sOut != 0);
        _book(k, k, a);
        (bool reverted,, bool crossed) = _run();
        assertFalse(reverted);
        assertEq(crossed, FullMath.mulDiv(a.bIn, a.sIn, a.sOut) >= a.bOut);
    }

    /// @notice formal/Refinement/Swarm/AsyncSwapCrosses.lean:78 — with storage-reading getters, a successful
    ///         _crosses leaves the state unchanged.
    function testFuzz_crosses_frame(uint128 bk, uint128 sk, Amounts memory a, bool sameKey) public {
        if (sameKey) sk = bk;
        _book(bk, sk, a);
        _run(); // asserts no SSTORE whenever the call succeeds
    }
}
