// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {IncomingMatching} from "src/libraries/IncomingMatching.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";

/// @notice Runs the real `AsyncFiller.addOrder` / `_append` / `_remove` and `IncomingMatching.addOrder`
///         (linked, reached by DELEGATECALL as from the hook) on its own `pid → State` / `pid → Book`
///         mappings, which mirror AsyncSwap's `asyncOrders` / `priceBooks`. Used by the bytecode checks
///         of `formal/Refinement/Swarm/AsyncSwapAddOrder.lean` and `AsyncFillerRemoveQueue.lean`.
contract BookMintEndpoint {
    function mint(address, uint256, uint256) external {}
}

contract AsyncFillerBookHarness {
    IPoolManager internal constant mintEndpoint = IPoolManager(address(0xB00C));
    mapping(bytes32 pid => AsyncFiller.State) internal pools;
    mapping(bytes32 pid => AsyncFiller.Book) internal books;

    // ------------------------------------------------------------ the functions under test

    function addOrder(bytes32 pid, AsyncFiller.NewOrder memory o) external {
        AsyncFiller.addOrder(
            pools[pid], books[pid], o.id, o.owner, o.amountIn, o.amountOutMin, o.isBuy, o.zeroForOne, o.priorityFee
        );
    }

    function matchingAddOrder(bytes32 pid, AsyncFiller.NewOrder memory o) external {
        IncomingMatching.addOrder(pools[pid], books[pid], o);
    }

    function remove(bytes32 pid, bytes32 id) external {
        AsyncFiller._remove(pools[pid], books[pid], id);
    }

    /// @dev Remove and delete `id` as a cancel does, if it is there.
    function release(bytes32 pid, bytes32 id) external {
        if (pools[pid].orders[id].leaf == 0) return;
        AsyncFiller._remove(pools[pid], books[pid], id);
        delete pools[pid].orders[id];
    }

    /// @dev The theorem's `addWrite` (book `nextSequence := seq`, then `orders[id] := o`) followed by the
    ///      real `_append(id)`: the final state `addOrder_ok` says `addOrder` produces.
    function writeThenAppend(bytes32 pid, bytes32 id, AsyncFiller.OrderInfo memory o, uint64 seq) external {
        books[pid].nextSequence = seq;
        pools[pid].orders[id] = o;
        AsyncFiller._append(pools[pid], books[pid], id);
    }

    /// @dev Evaluate the actual price helper for the theorem's opaque pricing precondition.
    ///      Tick pricing depends on swap direction as well as the numeraire side.
    function priceKey(bool isBuy, bool zeroForOne, uint256 amountIn, uint256 amountOut)
        external
        pure
        returns (uint128)
    {
        return AsyncFiller._priceKey(isBuy, zeroForOne, amountIn, amountOut);
    }

    // ------------------------------------------------------------ state setup

    function setOrder(bytes32 pid, bytes32 id, AsyncFiller.OrderInfo memory o) external {
        pools[pid].orders[id] = o;
    }

    function setLevel(bytes32 pid, bool isBuy, uint128 price, bytes32, bytes32, uint32 count) external {
        AsyncFiller.PriceLevel storage l = isBuy ? books[pid].bidLevels[price] : books[pid].askLevels[price];
        l.size = count;
    }

    function setNextSequence(bytes32 pid, uint64 seq) external {
        books[pid].nextSequence = seq;
    }

    function setOpenOrderCount(bytes32 pid, uint64 n) external {
        books[pid].openOrderCount = n;
    }

    function setPoolFields(bytes32 pid, address, address numeraire, address feeVault) external {
        pools[pid].poolManager = mintEndpoint;
        pools[pid].numeraire = Currency.wrap(numeraire);
        pools[pid].feeVault = feeVault;
    }

    function setExecutor(bytes32 pid, address owner, address executor, bool allow) external {
        pools[pid].isExecutor[owner][executor] = allow;
    }

    // ------------------------------------------------------------ views

    function order(bytes32 pid, bytes32 id) external view returns (AsyncFiller.OrderInfo memory) {
        return pools[pid].orders[id];
    }

    function level(bytes32 pid, bool isBuy, uint128 price)
        external
        view
        returns (bytes32 head, bytes32 tail, uint32 count)
    {
        return AsyncFiller.level(books[pid], isBuy, price);
    }

    /// @dev The order queued in the level under rank `k` (bid << 64 | ~sequence), zero if none.
    function priorityOrderId(bytes32 pid, bool isBuy, uint128 price, uint128 k) external view returns (bytes32 id) {
        uint32 leaf = leafOf(pid, isBuy, price, k);
        if (leaf == 0) return bytes32(0);
        return (isBuy ? books[pid].bidLevels[price] : books[pid].askLevels[price]).orderIds[leaf];
    }

    /// @dev The leaf holding the order of rank `k`, zero if none: a live leaf is one its order points back to.
    function leafOf(bytes32 pid, bool isBuy, uint128 price, uint128 k) public view returns (uint32) {
        AsyncFiller.PriceLevel storage l = isBuy ? books[pid].bidLevels[price] : books[pid].askLevels[price];
        for (uint32 leaf = 1; leaf <= l.nextLeaf; ++leaf) {
            AsyncFiller.OrderInfo storage o = pools[pid].orders[l.orderIds[leaf]];
            if (o.owner == address(0) && o.amountIn == 0 && o.leaf == 0) continue;
            uint128 rank = uint128(o.priorityFee) << 64 | uint128(type(uint64).max - o.sequence);
            if (o.leaf == leaf && rank == k) return leaf;
        }
        return 0;
    }

    function poolFields(bytes32 pid) external view returns (address, address, address) {
        AsyncFiller.State storage s = pools[pid];
        return (address(s.poolManager), Currency.unwrap(s.numeraire), s.feeVault);
    }

    function isExecutor(bytes32 pid, address owner, address executor) external view returns (bool) {
        return pools[pid].isExecutor[owner][executor];
    }

    function bookSlot(bytes32 pid) external view returns (bytes32 s) {
        AsyncFiller.Book storage b = books[pid];
        assembly ("memory-safe") {
            s := b.slot
        }
    }

    function orderSlot(bytes32 pid, bytes32 id) external view returns (bytes32 s) {
        AsyncFiller.OrderInfo storage o = pools[pid].orders[id];
        assembly ("memory-safe") {
            s := o.slot
        }
    }

    function levelSlot(bytes32 pid, bool isBuy, uint128 price) external view returns (bytes32 s) {
        AsyncFiller.PriceLevel storage l = isBuy ? books[pid].bidLevels[price] : books[pid].askLevels[price];
        assembly ("memory-safe") {
            s := l.slot
        }
    }
}
