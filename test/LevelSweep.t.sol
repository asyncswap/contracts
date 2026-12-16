// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

import {SetupHook} from "./SetupHook.t.sol";
import {MatchingReferenceTest} from "./MatchingReference.t.sol";
import {AsyncSwap} from "@async-swap/AsyncSwap.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {EligiblePrice} from "@async-swap/libraries/EligiblePrice.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";
import {ModifyLiquidityParams} from "v4-core/interfaces/IPoolManager.sol";

/// @notice Whole-level sweeps through the real Router, hook and PoolManager.
contract LevelSweepTest is SetupHook {
    uint256 constant ASK = 0.9 ether;

    AsyncOrder[] internal orders;
    bytes32[] internal ids;

    function _place(address u, bool sell, uint256 a, uint256 o, uint256 bid) internal returns (AsyncOrder memory x) {
        topUp(u, 1e24);
        vm.prank(u);
        token0.approve(address(router), type(uint256).max);
        x = AsyncOrder(key, u, sell, a, o, bid, 2 ** 96, bytes32(0));
        vm.prank(u);
        router.swap(x, abi.encode(AsyncSwap.UserParams(u, address(router), o, bid)));
        x.salt = keccak256(abi.encode(block.timestamp, block.number, address(manager), u, a, o, bid));
    }

    function _maker(uint256 i) internal pure returns (address) {
        return address(uint160(0x9000 + i));
    }

    function _rest(uint256 n, uint256 bid) internal {
        for (uint256 i = orders.length; n != 0; (++i, --n)) {
            orders.push(_place(_maker(i), true, 1 ether, ASK, bid));
            ids.push(_orderIdFor(_maker(i), true, orders[i].salt));
        }
    }

    function _fee(uint256 x) internal pure returns (uint256) {
        return (x + 4999) / 5000;
    }

    function _bal(address who, bool zero) internal view returns (uint256) {
        return manager.balanceOf(who, (zero ? currency0 : currency1).toId());
    }

    /// One order fills far more than eight, pays each maker its own limit, and rests nothing on the crossed side.
    function test_sweepFillsWholeLevel() public {
        _rest(50, 100_000);
        address taker = makeAddr("taker");
        _place(taker, false, 50 * ASK, 49 ether, 0);

        (bool found,,,) = hook.bestOrder(poolId, false);
        assertFalse(found, "every ask filled");
        assertEq(_bal(taker, true), 50 ether - _fee(50 ether), "taker paid at once");
        assertEq(_bal(address(hook), true), 0, "asset escrow spent");
        assertEq(_bal(address(hook), false), 50 * (ASK + 100_000), "the makers' proceeds and bids wait in the hook");
        for (uint256 i; i < 50; ++i) {
            assertEq(hook.asyncOrder(poolId, ids[i]), 0, "reads as closed");
        }

        vm.prank(makeAddr("anyone"));
        hook.claimSwept(key, ids);
        for (uint256 i; i < 50; ++i) {
            assertEq(_bal(_maker(i), false), ASK - _fee(ASK), "maker paid its limit less 0.02%");
        }
        assertEq(_bal(address(hook), false), 0, "nothing left over");
        assertEq(_bal(address(hook.feeVault()), false), 50 * (_fee(ASK) + 100_000), "fees and bids settled");

        hook.claimSwept(key, ids);
        assertEq(_bal(_maker(0), false), ASK - _fee(ASK), "a second claim pays nothing");
    }

    /// A swept order must be unusable on every path until it is claimed, also once its level is in use again.
    function test_sweptOrderIsDead() public {
        _rest(3, 100_000);
        _place(makeAddr("taker"), false, 3 * ASK, 2.9 ether, 0);
        _rest(2, 100_000); // same price, recycled node ids

        AsyncOrder memory dead = orders[0];
        address maker = dead.owner;
        vm.prank(maker);
        vm.expectRevert(EligiblePrice.OrderNotQueued.selector);
        router.cancelOrder(dead);
        vm.prank(maker);
        vm.expectRevert(EligiblePrice.OrderNotQueued.selector);
        hook.updatePrice(dead, 0.8 ether);
        vm.prank(maker);
        vm.expectRevert();
        router.topUpPriorityFee(dead, 1e6);
        address filler = makeAddr("filler");
        topUp(filler, 10 ether);
        vm.prank(filler);
        vm.expectRevert();
        router.fillOrder(dead, type(uint256).max, "");

        uint256 escrow = _bal(address(hook), true);
        hook.claimSwept(key, ids);
        assertEq(_bal(_maker(0), false), ASK - _fee(ASK));
        assertEq(_bal(_maker(3), false), 0, "a live order is not claimable");
        assertEq(hook.asyncOrder(poolId, ids[3]), 1 ether, "and stays open");
        assertEq(_bal(address(hook), true), escrow, "its escrow is untouched");
        vm.prank(_maker(3));
        router.cancelOrder(orders[3]);
    }

    /// The same price can be swept again and again, with old receipts claimed late.
    function test_repeatedSweepsKeepOldReceipts() public {
        for (uint256 round; round < 3; ++round) {
            _rest(4, 0);
            vm.roll(block.number + 1);
            _place(makeAddr("taker"), false, 4 * ASK, 3.9 ether, 0);
        }
        hook.claimSwept(key, ids);
        for (uint256 i; i < 12; ++i) {
            assertEq(_bal(_maker(i), false), ASK - _fee(ASK));
        }
        assertEq(_bal(address(hook), false), 0);
    }

    /// The taker pays for 60 whole orders and half of the next: 60 are swept, one is partly filled, 39 are untouched.
    function test_sweepsPartOfALevel() public {
        _rest(100, 100_000);
        address taker = makeAddr("taker");
        _place(taker, false, 60 * ASK + ASK / 2, 60 ether, 0);

        assertEq(_bal(taker, true), 60.5 ether - _fee(60 ether) - _fee(0.5 ether), "taker filled in full");
        for (uint256 i; i < 100; ++i) {
            uint256 left = i < 60 ? 0 : i == 60 ? 0.5 ether : 1 ether;
            assertEq(hook.asyncOrder(poolId, ids[i]), left, "oldest first");
        }
        (, bytes32 head,, uint32 size) = _level();
        assertEq(head, ids[61], "next in line: a half filled order has spent half its bid");
        assertEq(size, 40);

        hook.claimSwept(key, ids);
        for (uint256 i; i < 60; ++i) {
            assertEq(_bal(_maker(i), false), ASK - _fee(ASK), "swept maker paid");
        }
        assertEq(_bal(_maker(61), false), 0, "the rest have nothing to claim");
        assertEq(_bal(address(hook), true), 39.5 ether, "only open orders left in escrow");
        assertEq(_bal(address(hook), false), 39 * 100_000 + 50_000, "and their bids");

        // Everyone left can still cancel, in any order.
        for (uint256 i = 99; i >= 60; --i) {
            vm.prank(_maker(i));
            router.cancelOrder(orders[i]);
        }
        assertEq(_bal(address(hook), true) + _bal(address(hook), false), 0);
    }

    /// Repeated partial sweeps of one level, without claims in between, never mix up who was filled.
    function test_repeatedPartialSweeps() public {
        _rest(40, 0);
        for (uint256 i; i < 5; ++i) {
            vm.roll(block.number + 1);
            _place(makeAddr("taker"), false, 7 * ASK, 6.9 ether, 0);
            _rest(3, 0);
        }
        for (uint256 i; i < 55; ++i) {
            assertEq(hook.asyncOrder(poolId, ids[i]), i < 35 ? 0 : 1 ether);
        }
        for (uint256 i; i < 35; ++i) {
            vm.prank(_maker(i));
            vm.expectRevert(EligiblePrice.OrderNotQueued.selector);
            router.cancelOrder(orders[i]);
        }
        hook.claimSwept(key, ids);
        for (uint256 i; i < 55; ++i) {
            assertEq(_bal(_maker(i), false), i < 35 ? ASK - _fee(ASK) : 0);
        }
        assertEq(_bal(address(hook), false), 0);
        assertEq(_bal(address(hook), true), 20 ether);
    }

    /// One order too big for the taker used to send the whole level to pairwise matching.
    function test_aBigOrderDoesNotBlockTheSweep() public {
        _rest(20, 0);
        _place(makeAddr("whale"), true, 1000 ether, 900 ether, 0);
        _rest(20, 0);
        _place(makeAddr("taker"), false, 30 * ASK, 29 ether, 0);
        assertEq(hook.asyncOrder(poolId, ids[19]), 0, "everyone ahead of it is filled");
        assertEq(hook.asyncOrder(poolId, ids[20]), 1 ether, "nobody behind it jumps the queue");
        assertEq(_bal(makeAddr("taker"), true), 30 ether - _fee(20 ether) - _fee(10 ether));
    }

    /// A better exact price inside the tick goes first, whatever the bids and ages say.
    function test_sweepFollowsExactPrice() public {
        _rest(10, 1_000_000);
        for (uint256 i; i < 5; ++i) {
            _place(address(uint160(0xA000 + i)), true, 1 ether, ASK - 1e9 - i, 0);
        }
        _place(makeAddr("taker"), false, 5 * ASK, 4.9 ether, 0);
        for (uint256 i; i < 10; ++i) {
            // What the cheaper five left of the budget is a sliver of the first order.
            assertGt(hook.asyncOrder(poolId, ids[i]), 0.99 ether, "worse price waits despite its bid");
        }
    }

    function _level() internal view returns (bool found, bytes32 head, bytes32 tail, uint32 size) {
        uint128 price;
        (found, price,,) = hook.bestOrder(poolId, false);
        (head, tail, size) = hook.orderBookLevel(poolId, false, price);
    }

    /// With pool liquidity active, arrivals go through storage instead of memory.
    function test_sweepWithActiveLiquidity() public {
        _rest(20, 100_000);
        PoolModifyLiquidityTest lp = new PoolModifyLiquidityTest(manager);
        vm.startPrank(owner);
        token0.approve(address(lp), type(uint256).max);
        token1.approve(address(lp), type(uint256).max);
        lp.modifyLiquidity(key, ModifyLiquidityParams(-100, 100, 1e18, 0), "");
        vm.stopPrank();
        address taker = makeAddr("taker");
        _place(taker, false, 20 * ASK, 19 ether, 0);
        assertEq(_bal(taker, true), 20 ether - _fee(20 ether));
        hook.claimSwept(key, ids);
        assertEq(_bal(_maker(19), false), ASK - _fee(ASK));
        assertEq(_bal(address(hook), false), 0);
        assertEq(_bal(address(hook), true), 0);
    }
}

/// @notice The reference campaign on a narrow price grid, so levels fill up and sweeps are common.
contract LevelSweepReferenceTest is MatchingReferenceTest {
    /// forge-config: default.fuzz.runs = 48
    function testFuzz_referenceCrowdedLevels(uint256 seed) public {
        _campaign(seed);
    }

    /// Forty asks with a few exact prices and bids in one tick, then buyers of random size: most take part of the level.
    function testFuzz_referencePartialSweeps(uint256 seed) public {
        _partialCampaign(seed);
    }

    /// Fixed seeds, so the campaigns cannot pass without sweeping.
    function test_referenceSweepsHappen() public {
        _campaign(1);
        assertGt(sweeps, 0, "campaign sweeps");
        uint256 before = partialSweeps;
        _partialCampaign(1);
        assertGt(partialSweeps, before + 2, "some of part of a level");
        emit log_named_uint("sweeps", sweeps);
        emit log_named_uint("of part of a level", partialSweeps);
        emit log_named_uint("orders swept", sweptOrders);
        emit log_named_uint("pair matches", matches);
    }

    /// Orders of all ages pile up on two ticks, get repriced across each other, and keepers clear the backlog.
    function testFuzz_referenceBacklogSweeps(uint256 seed) public {
        _backlogCampaign(seed);
    }

    function test_referenceBacklogSweepsHappen() public {
        for (uint256 i; i < 4; ++i) {
            _backlogCampaign(i);
        }
        emit log_named_uint("sweeps", sweeps);
        emit log_named_uint("by an order that is not the newest", olderSweeps);
        emit log_named_uint("ended early by a stale bound", shortSweeps);
        emit log_named_uint("orders swept", sweptOrders);
        emit log_named_uint("pair matches", matches);
        assertGt(olderSweeps, 2);
    }

    function _backlogCampaign(uint256 seed) private {
        for (uint256 step; step < 45; ++step) {
            seed = uint256(keccak256(abi.encode(seed, step)));
            uint256 index = refs.length == 0 ? 0 : (seed >> 8) % refs.length;
            if (step % 9 < 6) {
                bool sell = seed % 8 != 0;
                uint256 amount = sell ? 0.1 ether + (seed >> 72) % 0.3 ether : 1 ether + (seed >> 72) % 2 ether;
                uint256 price = (sell ? 2_000e6 : 1_900e6) + (seed >> 64) % 3 * 20_000;
                uint256 quote = amount * price / 1 ether;
                _submit(sell, sell ? amount : quote, sell ? quote : amount, (seed >> 80) % 2 * 100_000);
            } else if (step % 9 == 6) {
                if (seed % 2 == 0) _cancel(index);
            } else if (step % 9 == 7) {
                for (uint256 i; i < refs.length; ++i) {
                    // Every open buy now crosses the asks.
                    if (!refs[i].order.zeroForOne && refs[i].input != 0) {
                        _reprice(i, refs[i].input * 1 ether / 2_100e6);
                    }
                }
            } else {
                _clear(uint8(1 + seed % 8));
            }
        }
    }

    function _partialCampaign(uint256 seed) private {
        for (uint256 step; step < 60; ++step) {
            seed = uint256(keccak256(abi.encode(seed, step)));
            if (step < 30 || step % 3 != 0) {
                uint256 amount = 0.1 ether + (seed >> 72) % 4 * 0.1 ether + (seed >> 120) % 3;
                uint256 price = 2_000e6 + (seed >> 64) % 3 * 20_000;
                uint256 fee = (seed >> 80) % 2 == 0 ? 0 : 100_000 + (seed >> 96) % 3 * 100_000;
                _submit(true, amount, amount * price / 1 ether, fee);
                if (seed % 9 == 0) _cancel((seed >> 8) % refs.length);
            } else {
                uint256 quote = 500e6 + (seed >> 72) % 4_000e6;
                _submit(false, quote, quote * 1 ether / 2_100e6, 0);
            }
        }
    }

    function _campaign(uint256 seed) private {
        for (uint256 step; step < 48; ++step) {
            seed = uint256(keccak256(abi.encode(seed, step)));
            uint256 index = refs.length == 0 ? 0 : (seed >> 8) % refs.length;
            uint256 action = seed % 10;
            // Asks at 2000..2002, bids at 1998..2000 (with sub-tick noise); one in six is a large crossing order.
            bool sell = seed & 256 != 0;
            bool large = (seed >> 20) % 6 == 0;
            uint256 price = (sell ? 2_000e6 : 1_998e6) + (seed >> 48) % 3 * 1e6 + (seed >> 64) % 3 * 20_000;
            if (large) price = sell ? 1_900e6 : 2_100e6;
            if (action < 7 || refs.length == 0) {
                uint256 amount = large ? 1 ether + (seed >> 72) % 4 ether : 0.1 ether + (seed >> 72) % 0.4 ether;
                uint256 quote = amount * price / 1 ether;
                uint256 fee = (seed >> 80) % 2 == 0 ? 0 : 100_000 + (seed >> 96) % 3 * 100_000;
                _submit(sell, sell ? amount : quote, sell ? quote : amount, fee);
            } else if (action == 7) {
                _cancel(index);
            } else if (action == 8) {
                _topUpFee(index, 100_000);
            } else {
                _clear(8);
            }
        }
    }
}
