// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;
import {SetupHook} from "./SetupHook.t.sol";
import {AsyncSwap} from "@async-swap/AsyncSwap.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {MockERC20} from "./utils/MockERC20.sol";
import {console} from "forge-std/console.sol";

/// Run with --isolate so every call is its own transaction (cold slots, 21k base, refunds applied).
contract GasBench is SetupHook {
    address[6] m;

    function setUp() public override {
        super.setUp();
        for (uint256 i; i < 6; i++) {
            m[i] = makeAddr(string(abi.encodePacked("m", vm.toString(i))));
            topUp(m[i], 1_000 ether);
            vm.prank(m[i]);
            token0.approve(address(router), type(uint256).max);
        }
        // a lived-in book: other levels on both sides
        _swap(m[0], true, 1 ether, 1.5 ether, 0);
        _swap(m[0], false, 1 ether, 1.5 ether, 0);
        _swap(m[0], true, 1 ether, 1.2 ether, 0);
        _swap(m[0], false, 1 ether, 1.2 ether, 0);
    }

    function _swap(address u, bool z, uint256 a, uint256 o, uint256 bid)
        internal
        returns (AsyncOrder memory x, uint256 g)
    {
        x = AsyncOrder(key, u, z, a, o, bid, 2 ** 96, bytes32(0));
        vm.prank(u);
        router.swap(x, abi.encode(AsyncSwap.UserParams(u, address(router), o, bid)));
        g = vm.lastCallGas().gasTotalUsed;
        x.salt = keccak256(abi.encode(block.timestamp, block.number, address(manager), u, a, o, bid));
    }

    function test_bench() public {
        uint256 g;
        AsyncOrder memory a;
        AsyncOrder memory b;
        (a, g) = _swap(m[1], true, 2 ether, 2.2 ether, 0);
        console.log("place, new price          ", g);
        (b, g) = _swap(m[2], true, 2.0000001 ether, 2.2 ether, 0);
        console.log("place, existing price     ", g);
        (, g) = _swap(m[3], true, 2 ether, 2.2 ether, 100_000);
        console.log("place with bid, 3rd at px ", g);
        vm.prank(m[1]);
        hook.updatePrice(a, 2.3 ether);
        console.log("reprice                   ", vm.lastCallGas().gasTotalUsed);
        vm.prank(m[1]);
        router.cancelOrder(a);
        console.log("cancel                    ", vm.lastCallGas().gasTotalUsed);
        vm.prank(m[4]);
        router.fillOrder(b, type(uint256).max, "");
        console.log("filler fill               ", vm.lastCallGas().gasTotalUsed);
        (, g) = _swap(m[5], false, 2.2 ether, 2 ether, 0);
        console.log("crossing order, 1 match   ", g);
    }
}
