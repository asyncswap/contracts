// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

import {SetupHook} from "./SetupHook.t.sol";
import {AsyncSwap} from "@async-swap/AsyncSwap.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {console} from "forge-std/console.sol";

/// Run with --isolate so every call is its own transaction (cold slots, 21k base, refunds applied).
contract LevelSweepGas is SetupHook {
    bytes32[] internal ids;

    function _swap(address u, bool z, uint256 a, uint256 o) internal returns (uint256 gas) {
        topUp(u, 1e24);
        vm.prank(u);
        token0.approve(address(router), type(uint256).max);
        AsyncOrder memory x = AsyncOrder(key, u, z, a, o, 0, 2 ** 96, bytes32(0));
        vm.prank(u);
        router.swap(x, abi.encode(AsyncSwap.UserParams(u, address(router), o, 0)));
        gas = vm.lastCallGas().gasTotalUsed;
        ids.push(
            _orderIdFor(
                u, z, keccak256(abi.encode(block.timestamp, block.number, address(manager), u, a, o, uint256(0)))
            )
        );
    }

    function _run(uint256 n) internal {
        for (uint256 i; i < n; ++i) {
            uint256 g = _swap(address(uint160(0x9000 + i)), true, 1 ether, 0.9 ether);
            if (i < 3 || i == n - 1) console.log("  place, order number at this price", i + 1, g);
        }
        uint256 gas = _swap(address(0x8000), false, n * 0.9 ether, n * 0.89 ether);
        uint256 filled;
        for (uint256 i; i < n; ++i) {
            if (hook.asyncOrder(poolId, ids[i]) == 0) ++filled;
        }
        console.log("crossing order: resting, filled, gas", n, filled, gas);
        ids.pop();
        (bool ok,) = address(hook)
            .call(abi.encodeWithSignature("claimSwept((address,address,uint24,int24,address),bytes32[])", key, ids));
        if (ok) console.log("  claim all, gas per order", vm.lastCallGas().gasTotalUsed / n);
    }

    function test_gas_001() public {
        _run(1);
    }

    function test_gas_002() public {
        _run(2);
    }

    function test_gas_004() public {
        _run(4);
    }

    function test_gas_008() public {
        _run(8);
    }

    function test_gas_016() public {
        _run(16);
    }

    function test_gas_100() public {
        _run(100);
    }

    /// The taker pays for all but the last one and a half orders.
    function _partial(uint256 n) internal {
        for (uint256 i; i < n; ++i) {
            _swap(address(uint160(0x9000 + i)), true, 1 ether, 0.9 ether);
        }
        uint256 gas = _swap(address(0x8000), false, (n - 1) * 0.9 ether - 0.45 ether, (n - 2) * 0.9 ether);
        uint256 filled;
        for (uint256 i; i < n; ++i) {
            if (hook.asyncOrder(poolId, ids[i]) == 0) ++filled;
        }
        console.log("partly taken level: resting, filled, gas", n, filled, gas);
    }

    function test_gas_partial_016() public {
        _partial(16);
    }

    function test_gas_partial_100() public {
        _partial(100);
    }

    function test_gas_partial_300() public {
        _partial(300);
    }

    /// Prices one tick wide apart by powers of two, so that each adds a branch to the path of the next order at 0.9.
    function test_gas_griefed() public {
        uint256 n = 44;
        for (uint256 i; i < n; ++i) {
            _swap(address(uint160(0xA000 + i)), true, 1 ether, 0.9 ether + (uint256(1) << i));
        }
        uint256 worst;
        for (uint256 i; i < 10; ++i) {
            uint256 gas = _swap(address(uint160(0x9000 + i)), true, 1 ether, 0.9 ether);
            if (gas > worst) worst = gas;
        }
        console.log("griefed level: worst place", worst);
        console.log("griefed level: sweep 10", _swap(address(0x8000), false, 9.5 ether, 9 ether));
    }

    /// A keeper clears a backlog: a buyer newer than every seller reprices across them.
    function test_gas_backlog_016() public {
        _backlog(16);
    }

    function test_gas_backlog_100() public {
        _backlog(100);
    }

    function _backlog(uint256 n) internal {
        for (uint256 i; i < n; ++i) {
            _swap(address(uint160(0x9000 + i)), true, 1 ether, 0.9 ether);
        }
        address buyer = address(0x8000);
        uint256 quote = n * 0.9 ether;
        _swap(buyer, false, quote, 2 * n * 1 ether);
        bytes32 salt = keccak256(
            abi.encode(block.timestamp, block.number, address(manager), buyer, quote, 2 * n * 1 ether, uint256(0))
        );
        vm.prank(buyer);
        hook.updatePrice(AsyncOrder(key, buyer, false, quote, 2 * n * 1 ether, 0, 2 ** 96, salt), n * 0.98 ether);
        uint256 gas;
        uint256 calls;
        (bool found,,,) = hook.bestOrder(poolId, false);
        while (found) {
            router.matchBook(key, 8);
            gas += vm.lastCallGas().gasTotalUsed;
            ++calls;
            (found,,,) = hook.bestOrder(poolId, false);
        }
        console.log("backlog: resting, keeper calls, total gas", n, calls, gas);
    }
}
