// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

import {LevelSweepTest} from "../LevelSweep.t.sol";
import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";
import {ModifyLiquidityParams} from "v4-core/interfaces/IPoolManager.sol";
import {console} from "forge-std/console.sol";

/// @notice Attacks on swept orders that are not claimed yet.
contract LevelSweepSecurityTest is LevelSweepTest {
    uint256[2][] internal c;

    function _liquidity() internal {
        PoolModifyLiquidityTest lp = new PoolModifyLiquidityTest(manager);
        vm.startPrank(owner);
        token0.approve(address(lp), type(uint256).max);
        token1.approve(address(lp), type(uint256).max);
        lp.modifyLiquidity(key, ModifyLiquidityParams(-100, 100, 1e22, 0), "");
        vm.stopPrank();
    }

    /// An auction that was running when its order was swept is over.
    function test_sweepEndsTheAuction() public {
        _rest(3, 0);
        vm.prank(orders[0].owner);
        hook.startAuction(orders[0], 2 ether, 1000);
        _place(makeAddr("taker"), false, 3 * ASK, 2.9 ether, 0);
        assertEq(hook.asyncOrder(poolId, ids[0]), 0, "closed");
        assertEq(hook.auctionPremium(orders[0]), 0, "a closed order has no premium");
    }

    /// A maker cannot start an auction on an order that is already filled, but can on one still in line.
    function test_noAuctionOnSweptOrder() public {
        _rest(4, 0);
        _place(makeAddr("taker"), false, 2 * ASK, 1.9 ether, 0); // part of the tick
        vm.prank(orders[0].owner);
        vm.expectRevert(AsyncFiller.OrderNotFound.selector);
        hook.startAuction(orders[0], 2 ether, 1000);
        vm.prank(orders[3].owner);
        hook.startAuction(orders[3], 2 ether, 1000);
        assertEq(hook.auctionPremium(orders[3]), 2 ether - ASK, "live order");

        _place(makeAddr("taker2"), false, 2 * ASK, 1.9 ether, 0); // the rest, as a whole tick
        assertEq(hook.auctionPremium(orders[3]), 0, "closed by the sweep");
        vm.prank(orders[3].owner);
        vm.expectRevert(AsyncFiller.OrderNotFound.selector);
        hook.startAuction(orders[3], 2 ether, 1000);
    }

    /// A pool fill burns shared escrow before it checks that the order is queued: it must undo everything.
    function test_attack_poolFillOfSweptOrder() public {
        _rest(6, 100_000);
        _place(makeAddr("taker"), false, 3 * ASK, 2.9 ether, 0); // cuts off part of the tick
        _place(makeAddr("taker2"), false, 3 * ASK, 2.9 ether, 0); // and the rest
        _rest(4, 0); // escrow that a double spend would take
        _liquidity();
        uint256 asset = _bal(address(hook), true);
        uint256 quote = _bal(address(hook), false);
        for (uint256 i; i < 6; ++i) {
            vm.prank(orders[i].owner);
            try router.fillFromPoolLiquidity(orders[i]) {} catch {}
            assertEq(_bal(address(hook), true), asset, "asset escrow");
            assertEq(_bal(address(hook), false), quote, "quote escrow");
        }
        // Control: the same call does fill a live order.
        vm.prank(orders[6].owner);
        router.fillFromPoolLiquidity(orders[6]);
        assertEq(_bal(address(hook), true), asset - 1 ether, "control");
    }

    /// Random places, cancels and claims of subsets. Before each check every closed order is attacked on every path,
    /// then everything is claimed in a snapshot: the hook must hold the open orders exactly, so it was solvent before.
    function testFuzz_attack_delayedClaimsStaySolvent(uint256 seed, bool pool) public {
        if (pool) _liquidity();
        for (uint256 step; step < 30; ++step) {
            seed = uint256(keccak256(abi.encode(seed, step)));
            if (seed % 8 < 5 || orders.length == 0) {
                address u = _maker(orders.length);
                bool sell = seed & 256 != 0;
                uint256 asset = 0.1 ether + (seed >> 16) % 1 ether + (seed >> 120) % 3 * 2 ether;
                uint256 price = 0.9 ether + ((seed >> 90) % 2) * 0.02 ether + (seed >> 100) % 4 * 1e12;
                uint256 quote = asset * price / 1 ether;
                uint256 bid = (seed >> 80) % 2 * 100_000;
                vm.roll(block.number + 1);
                orders.push(_place(u, sell, sell ? asset : quote, sell ? quote : asset, bid));
                ids.push(_orderIdFor(u, sell, orders[orders.length - 1].salt));
            } else if (seed % 8 == 5) {
                uint256 i = (seed >> 8) % orders.length;
                if (hook.asyncOrder(poolId, ids[i]) != 0) {
                    vm.prank(orders[i].owner);
                    router.cancelOrder(orders[i]);
                }
            } else if (seed % 8 == 6) {
                bytes32[] memory some = new bytes32[](4);
                for (uint256 i; i < 4; ++i) {
                    some[i] = ids[(seed >> (8 * i)) % ids.length];
                }
                hook.claimSwept(key, some);
            } else {
                router.matchBook(key, 8);
            }
        }
        _attackAll();
        uint256 snap = vm.snapshotState();
        hook.claimSwept(key, ids);
        _assertEscrowIsOpenOrders();
        vm.revertToState(snap);
        // Everyone leaves first, makers claim last.
        for (uint256 i; i < orders.length; ++i) {
            if (hook.asyncOrder(poolId, ids[i]) == 0) continue;
            vm.prank(orders[i].owner);
            router.cancelOrder(orders[i]);
        }
        hook.claimSwept(key, ids);
        assertEq(_bal(address(hook), true), 0, "asset left");
        assertEq(_bal(address(hook), false), 0, "quote left");
    }

    function _attackAll() private {
        uint256 asset = _bal(address(hook), true);
        uint256 quote = _bal(address(hook), false);
        address filler = makeAddr("filler");
        topUp(filler, 1e24);
        vm.startPrank(filler);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        vm.stopPrank();
        for (uint256 i; i < orders.length; ++i) {
            if (hook.asyncOrder(poolId, ids[i]) != 0) continue;
            AsyncOrder memory o = orders[i];
            vm.startPrank(o.owner);
            _mustFail(address(router), abi.encodeCall(router.cancelOrder, (o)));
            _mustFail(address(hook), abi.encodeCall(hook.updatePrice, (o, 0.5 ether)));
            _mustFail(address(router), abi.encodeCall(router.topUpPriorityFee, (o, 1e6)));
            (bool ignored,) = address(router).call(abi.encodeCall(router.fillFromPoolLiquidity, (o)));
            ignored;
            vm.stopPrank();
            vm.prank(filler);
            _mustFail(address(router), abi.encodeCall(router.fillOrder, (o, type(uint256).max, "")));
            assertEq(_bal(address(hook), true), asset, "attack moved asset escrow");
            assertEq(_bal(address(hook), false), quote, "attack moved quote escrow");
        }
    }

    function _mustFail(address target, bytes memory data) private {
        (bool ok,) = target.call(data);
        assertFalse(ok, "a closed order was usable");
    }

    function _assertEscrowIsOpenOrders() private view {
        uint256 asset;
        uint256 quote;
        for (uint256 i; i < orders.length; ++i) {
            uint256 live = hook.asyncOrder(poolId, ids[i]);
            if (orders[i].zeroForOne) asset += live;
            else quote += live;
            quote += hook.asyncOrderPriorityFee(poolId, ids[i]);
        }
        assertEq(_bal(address(hook), true), asset, "asset escrow");
        assertEq(_bal(address(hook), false), quote, "quote escrow");
    }

    /// Cost of the deepest path an attacker can build around one known order. Run with --isolate.
    function test_attack_deepTree() public {
        c.push([uint256(2021276595744680865), 1819148936170212788]);
        c.push([uint256(978723404255319156), 880851063829787245]);
        c.push([uint256(936170212765957454), 842553191489361713]);
        c.push([uint256(2148936170212765971), 1934042553191489384]);
        c.push([uint256(1680851063829787249), 1512765957446808532]);
        c.push([uint256(2000000000000000024), 1800000000000000031]);
        c.push([uint256(468085106382978732), 421276595744680861]);
        c.push([uint256(106382978723404255), 95744680851063830]);
        c.push([uint256(1234042553191489328), 1110638297872340401]);
        c.push([uint256(170212765957446818), 153191489361702137]);
        c.push([uint256(2212765957446808854), 1991489361702127979]);
        c.push([uint256(978723404255318976), 880851063829787083]);
        c.push([uint256(1489361702127660300), 1340425531914894277]);
        c.push([uint256(1297872340425533581), 1168085106382980229]);
        c.push([uint256(2170212765957453052), 1953191489361707757]);
        c.push([uint256(914893617021282143), 823404255319153933]);
        c.push([uint256(2191489361702154913), 1972340425531939432]);
        c.push([uint256(1893617021276643429), 1704255319148979095]);
        c.push([uint256(1425531914893689257), 1282978723404320338]);
        c.push([uint256(1957446808510837282), 1761702127659753563]);
        c.push([uint256(978723404255518436), 880851063829966597]);
        c.push([uint256(489361702127859013), 440425531915073114]);
        c.push([uint256(489361702127526363), 440425531914773729]);
        c.push([uint256(489361702127127183), 440425531914414467]);
        c.push([uint256(1638297872335970407), 1474468085102373374]);
        c.push([uint256(1936170212754374841), 1742553191478937366]);
        c.push([uint256(2212765957457637754), 1991489361711873989]);
        c.push([uint256(106382978721610805), 95744680849449725]);
        c.push([uint256(702127659593177263), 631914893633859540]);
        c.push([uint256(1553191489484174713), 1397872340535757249]);
        c.push([uint256(1574468084956545344), 1417021276460890817]);
        c.push([uint256(1936170213255559851), 1742553191930003875]);
        c.push([uint256(893617021875782072), 804255319688203869]);
        c.push([uint256(2191489365002096353), 1972340428501886728]);
        c.push([uint256(234042553934901381), 210638298541411244]);
        c.push([uint256(2000000013035137064), 1800000011731623367]);
        c.push([uint256(1574468077832859284), 1417021270049573363]);
        c.push([uint256(127659572172209756), 114893614954988781]);
        c.push([uint256(1425531952762301177), 1282978757486071066]);
        c.push([uint256(2212765819075230734), 1991489237167707671]);
        c.push([uint256(1127659383385292383), 1014893445046763150]);
        c.push([uint256(170212797777170158), 153191517999453143]);
        c.push([uint256(872340961682105191), 785106865513894676]);
        c.push([uint256(2063828113560722307), 1857445302204650086]);
        c.push([uint256(1106380188835648102), 995742169952083297]);
        c.push([uint256(1765946951793746003), 1589352256614371411]);
        c.push([uint256(2148947906771729351), 1934053116094556426]);
        c.push([uint256(702115479606394633), 631903931645755173]);
        c.push([uint256(829750128938853319), 746775116044967991]);
        c.push([uint256(1702206842585443310), 1531986158326898987]);
        c.push([uint256(808400732444459388), 727560659200013453]);
        c.push([uint256(2084366596051097728), 1875929936445987965]);
        c.push([uint256(1041727252045731519), 937554526841158372]);
        c.push([uint256(1338192458226225643), 1204373212403603085]);
        c.push([uint256(681703763785261962), 613533387406735769]);
        c.push([uint256(1186047438936519286), 1067442695042867363]);
        c.push([uint256(1907138552082418639), 1716424696874176784]);
        c.push([uint256(2177348069079325114), 1959613262171392613]);
        c.push([uint256(713094811773618625), 641785330596256766]);
        c.push([uint256(447519264282133710), 402767337853920341]);
        c.push([uint256(1014672391293154650), 913205152163839189]);
        c.push([uint256(1281023894007607747), 1152921504606846976]);
        c.push([uint256(640511947003803875), 576460752303423488]);
        c.push([uint256(320255973501901939), 288230376151711744]);
        c.push([uint256(160127986750950971), 144115188075855872]);
        c.push([uint256(160127986750950974), 144115188075855872]);
        c.push([uint256(120095990063213223), 108086391056891904]);
        c.push([uint256(100079991719344345), 90071992547409920]);
        c.push([uint256(100079991719344330), 90071992547409920]);
        c.push([uint256(100079991719344380), 90071992547409920]);
        c.push([uint256(100079991719344440), 90071992547409920]);
        c.push([uint256(100079991719344560), 90071992547409920]);
        c.push([uint256(100079991719344160), 90071992547409920]);
        c.push([uint256(100079991719343680), 90071992547409920]);
        c.push([uint256(100079991719342720), 90071992547409920]);
        c.push([uint256(100001804225815181), 90001623803232256]);
        c.push([uint256(100001804225819018), 90001623803232256]);
        c.push([uint256(100001804225826692), 90001623803232256]);
        c.push([uint256(100001804225801112), 90001623803232256]);
        c.push([uint256(100001804225770416), 90001623803232256]);
        c.push([uint256(100001804225709024), 90001623803232256]);
        c.push([uint256(100000582546327245), 90000524291604480]);
        c.push([uint256(100000582546572810), 90000524291604480]);
        c.push([uint256(100000277127167333), 90000249413697536]);
        c.push([uint256(100000124415581937), 90000111974744064]);
        c.push([uint256(100000048058643277), 90000043255267328]);
        c.push([uint256(100000009877227185), 90000008895528960]);
        c.push([uint256(100000009890323910), 90000008895528960]);
        c.push([uint256(100000000361668209), 90000000305594368]);
        c.push([uint256(100000000393100346), 90000000305594368]);
        c.push([uint256(100000000288326556), 90000000305594368]);
        c.push([uint256(100000000162598008), 90000000305594368]);
        c.push([uint256(100000000507664145), 90000000842465280]);
        c.push([uint256(100000000152807994), 89999999768723456]);
        c.push([uint256(100000000114720695), 89999998829199360]);
        c.push([uint256(100000000038546034), 89999996950151168]);
        c.push([uint256(100000000006627203), 90000002956394496]);
        c.push([uint256(100000000013062662), 90000010204151808]);
        c.push([uint256(100000000007288346), 90000024682889216]);
        c.push([uint256(100000000001660788), 89999976398061568]);
        c.push([uint256(100000000001356218), 89999918462140416]);
        c.push([uint256(100000000000498444), 89999802590298112]);
        c.push([uint256(100000000000126674), 90000188828024832]);
        c.push([uint256(100000000000061238), 90000652318015488]);
        c.push([uint256(100000000000037330), 90001579312414720]);
        c.push([uint256(100000000000061001), 89998489405292544]);
        c.push([uint256(100000000000021164), 89994781796728832]);
        address victim = makeAddr("victim");
        uint256 a = 1e18 + 7;
        uint256 b = 9e17 + 11;
        AsyncOrder memory v = _place(victim, true, a, b, 0);
        console.log("place before", vm.lastCallGas().gasTotalUsed);
        uint256 snap = vm.snapshotState();
        vm.prank(victim);
        router.cancelOrder(v);
        console.log("cancel before", vm.lastCallGas().gasTotalUsed);
        vm.revertToState(snap);
        for (uint256 i; i < c.length; ++i) {
            _place(address(uint160(0xB000 + i)), true, c[i][0], c[i][1], 0);
        }
        console.log("crafted orders", c.length);
        snap = vm.snapshotState();
        vm.prank(victim);
        router.cancelOrder(v);
        console.log("cancel after", vm.lastCallGas().gasTotalUsed);
        vm.revertToState(snap);
        snap = vm.snapshotState();
        _place(makeAddr("second"), true, a, b, 0);
        console.log("place the same limit after", vm.lastCallGas().gasTotalUsed);
        vm.revertToState(snap);
        _place(makeAddr("taker"), false, 5 ether, 4 ether, 0);
        console.log("cross after", vm.lastCallGas().gasTotalUsed);
    }
}
