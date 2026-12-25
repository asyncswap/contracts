// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {SetupHook} from "./SetupHook.t.sol";
import {AsyncSwap} from "@async-swap/AsyncSwap.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {MockERC20} from "./utils/MockERC20.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";
import {ModifyLiquidityParams} from "v4-core/types/PoolOperation.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";

/// @notice An order that runs out of its 8 matches with better levels still on the book. Its remainder used to go to
///         the pool with no price limit, past those levels.
contract MatchCapRoutingTest is SetupHook {
    using StateLibrary for IPoolManager;

    address maker = makeAddr("maker");
    address taker = makeAddr("taker");

    function setUp() public override {
        super.setUp();
        topUp(maker, 10_000 ether);
        topUp(taker, 10_000 ether);
    }

    /// @dev Added after the resting orders, which the pool would otherwise fill as they arrive.
    function _addLiquidity() internal {
        PoolModifyLiquidityTest lp = new PoolModifyLiquidityTest(manager);
        token0.mint(address(this), 1e30);
        token1.mint(address(this), 1e30);
        token0.approve(address(lp), type(uint256).max);
        token1.approve(address(lp), type(uint256).max);
        lp.modifyLiquidity(key, ModifyLiquidityParams(-600, 600, 1e22, 0), "");
    }

    function _submit(address who, bool zeroForOne, uint256 amountIn, uint256 amountOutMin)
        internal
        returns (bytes32 id)
    {
        AsyncOrder memory order = AsyncOrder(key, who, zeroForOne, amountIn, amountOutMin, 100_000, 2 ** 96, bytes32(0));
        MockERC20 input = zeroForOne ? token0 : token1;
        vm.startPrank(who);
        input.approve(address(router), amountIn + 100_000);
        router.swap(order, abi.encode(AsyncSwap.UserParams(who, address(router), amountOutMin, 100_000)));
        vm.stopPrank();
        return _orderIdFor(who, zeroForOne, _expectedSalt(who, amountIn, amountOutMin));
    }

    function _tick() internal view returns (int24 tick) {
        (, tick,,) = manager.getSlot0(poolId);
    }

    /// Ten asks from 0.990 up, all better than the pool at 1.0.
    function test_buyDoesNotSkipBetterAsksForThePool() public {
        bytes32[10] memory asks;
        for (uint256 i; i < 10; ++i) {
            asks[i] = _submit(maker, true, 10 ether, 9.9 ether + i * 0.004 ether);
        }
        _addLiquidity();
        bytes32 buy = _submit(taker, false, 99.18 ether, 1);

        assertEq(_tick(), 0, "the pool did not trade");
        assertEq(hook.asyncOrder(poolId, asks[7]), 0, "eight asks filled");
        assertEq(hook.asyncOrder(poolId, asks[8]), 10 ether, "the ninth is still there");
        assertGt(hook.asyncOrder(poolId, buy), 0, "the rest waits on the book");

        router.matchBook(key, 8);
        assertEq(hook.asyncOrder(poolId, asks[8]), 0, "matchBook continues at the ninth ask");
        assertEq(hook.asyncOrder(poolId, asks[9]), 0, "and the tenth");
        assertEq(_tick(), 0, "still without the pool");
    }

    /// Ten bids from 1.010 down, all better than the pool at 1.0.
    function test_sellDoesNotSkipBetterBidsForThePool() public {
        bytes32[10] memory bids;
        for (uint256 i; i < 10; ++i) {
            bids[i] = _submit(maker, false, 10.1 ether - i * 0.004 ether, 10 ether);
        }
        _addLiquidity();
        bytes32 sell = _submit(taker, true, 100 ether, 1);

        assertEq(_tick(), 0, "the pool did not trade");
        assertEq(hook.asyncOrder(poolId, bids[7]), 0, "eight bids filled");
        assertGt(hook.asyncOrder(poolId, bids[8]), 0, "the ninth is still there");
        assertGt(hook.asyncOrder(poolId, sell), 0, "the rest waits on the book");

        router.matchBook(key, 8);
        assertEq(hook.asyncOrder(poolId, bids[9]), 0, "matchBook takes the last bids");
        assertEq(_tick(), 0, "still without the pool");
    }

    /// Eight asks below the pool and one above it: the pool is the better venue for the remainder, up to that ask.
    function test_poolTakesTheRemainderOnlyUpToTheNextAsk() public {
        for (uint256 i; i < 8; ++i) {
            _submit(maker, true, 10 ether, 9.9 ether + i * 0.004 ether);
        }
        bytes32 last = _submit(maker, true, 10 ether, 10.02 ether); // 1.002, tick 19
        _addLiquidity();
        bytes32 buy = _submit(taker, false, 200 ether, 1);

        assertGt(_tick(), 0, "the pool filled part of the remainder");
        assertLe(_tick(), 19, "but not past the ask");
        assertEq(hook.asyncOrder(poolId, last), 10 ether, "the ask waits for matchBook");
        uint256 rest = hook.asyncOrder(poolId, buy);
        assertGt(rest, 0, "the buy keeps the rest");
        assertEq(
            manager.balanceOf(address(hook), currency1.toId()),
            rest + hook.asyncOrderPriorityFee(poolId, buy) + hook.asyncOrderPriorityFee(poolId, last),
            "escrow = the buy's rest + both unspent bids"
        );
    }

    /// Exactly eight matches with nothing left to cross: the pool still takes the whole remainder.
    function test_poolStillTakesTheRemainderWhenTheBookIsDone() public {
        for (uint256 i; i < 8; ++i) {
            _submit(maker, true, 10 ether, 9.9 ether + i * 0.004 ether);
        }
        _addLiquidity();
        bytes32 buy = _submit(taker, false, 100 ether, 1);
        assertEq(hook.asyncOrder(poolId, buy), 0, "filled in full");
        assertGt(_tick(), 0, "by the pool at the end");
    }

    /// Anyone may retry a resting order against the pool. That must not skip the better orders either.
    function test_poolRetryDoesNotSkipTheBook() public {
        bytes32[10] memory asks;
        for (uint256 i; i < 10; ++i) {
            asks[i] = _submit(maker, true, 10 ether, 9.9 ether + i * 0.004 ether);
        }
        _addLiquidity();
        uint256 amountOutMin = 90 ether;
        AsyncOrder memory order = AsyncOrder(key, taker, false, 120 ether, amountOutMin, 100_000, 2 ** 96, bytes32(0));
        bytes32 buy = _submit(taker, false, 120 ether, amountOutMin);
        order.salt = _expectedSalt(taker, 120 ether, amountOutMin);
        uint256 rest = hook.asyncOrder(poolId, buy);
        assertGt(rest, 0, "the rest waits on the book");

        router.fillFromPoolLiquidity(order); // refused while the book crosses the order
        assertEq(_tick(), 0, "the pool did not trade");
        assertEq(hook.asyncOrder(poolId, buy), rest, "the order is unchanged");

        // The last two asks leave a remainder that nothing on the book crosses: now the pool may take it.
        router.matchBook(key, 8);
        assertGt(hook.asyncOrder(poolId, buy), 0, "a remainder is left");
        router.fillFromPoolLiquidity(order);
        assertEq(hook.asyncOrder(poolId, buy), 0, "filled by the pool");
    }
}
