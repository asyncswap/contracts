// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AsyncFiller} from "./AsyncFiller.sol";
import {EligiblePrice} from "./EligiblePrice.sol";
import {TickBitmap} from "./TickBitmap.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {PoolIdLibrary, PoolKey} from "v4-core/types/PoolKey.sol";

/// @title LevelSweep
/// @notice Prototype: fill the best orders at one price level at once, as many as the taker can pay for, at a cost that
///         grows with the depth of the level's tree and not with the number of orders. The sweeper is settled
///         immediately. The makers' proceeds stay in the hook's claims, and each maker's order record is the receipt
///         for them (`claim`).
/// @dev After Warp's on-chain matching engine (Poon and Jeffrey, SBC 2023); the tree is `EligiblePrice`.
///      Public library calls use DELEGATECALL, so the book and the claims stay in the hook.
library LevelSweep {
    using TickBitmap for TickBitmap.Tree;
    using PoolIdLibrary for PoolKey;

    /// @notice The first `swept.orderCount` orders queued at (`isBuy`, `priceKey`), all those ahead of
    ///         `swept.nextOrderId`, were filled in full at their own limits by `sweeperId`.
    event LevelFilled(
        PoolId indexed poolId, bytes32 indexed sweeperId, bool isBuy, uint128 priceKey, EligiblePrice.Swept swept
    );

    /// @notice A maker's proceeds from a level sweep were paid out; `amount` is net of the trade fee.
    event SweptOrderClaimed(PoolId indexed poolId, bytes32 indexed orderId, address indexed maker, uint256 amount);

    /// @notice Sweep the best level opposite `taker` if every order in it crosses.
    /// @dev A strictly better key crosses every order in the level (keys are monotone in the exact limit), so no limit
    ///      inside it is read. Orders on the taker's own tick may not all cross: they are left to pairwise matching.
    ///      The older order of a pair sets its price, so the sweep takes only orders created before the taker: each of
    ///      them is the maker and fills at its own limit. The caller settles and reduces the taker.
    function take(
        AsyncFiller.State storage self,
        AsyncFiller.Book storage book,
        PoolId poolId,
        bytes32 takerId,
        AsyncFiller.OrderInfo memory taker
    ) public returns (EligiblePrice.Swept memory swept) {
        bool isBuy = !taker.isBuy;
        TickBitmap.Tree storage side = isBuy ? book.bids : book.asks;
        (bool found, uint128 price) = side.best(isBuy);
        if (!found || (isBuy ? price <= taker.price : price >= taker.price)) return swept;
        AsyncFiller.PriceLevel storage level = isBuy ? book.bidLevels[price] : book.askLevels[price];
        swept = EligiblePrice.sweep(level, self.orders, taker.amountIn, taker.createdSequence);
        if (swept.orderCount == 0) return swept;
        if (swept.nextOrderId == bytes32(0)) side.remove(price);
        book.openOrderCount -= swept.orderCount;
        // Every maker's limit is at least as good as the taker's, so their sum is too.
        assert(swept.amountIn * taker.amountIn >= swept.amountOutMin * taker.amountOutMin);
        emit LevelFilled(poolId, takerId, isBuy, price, swept);
    }

    /// @notice Whether the order was filled by a sweep and not claimed yet.
    function isSwept(AsyncFiller.State storage self, AsyncFiller.Book storage book, bytes32 id)
        public
        view
        returns (bool)
    {
        AsyncFiller.OrderInfo storage info = self.orders[id];
        if (info.amountIn == 0) return false;
        AsyncFiller.PriceLevel storage level = info.isBuy ? book.bidLevels[info.price] : book.askLevels[info.price];
        return !EligiblePrice.isQueued(level, self.orders, id);
    }

    /// @notice The order record's three storage words, or zeros if it is closed, swept orders included.
    function liveOrder(AsyncFiller.State storage self, AsyncFiller.Book storage book, bytes32 id)
        public
        view
        returns (uint256 terms, uint256 amounts, uint256 queue)
    {
        if (isSwept(self, book, id)) return (0, 0, 0);
        AsyncFiller.OrderInfo storage info = self.orders[id];
        assembly ("memory-safe") {
            terms := sload(info.slot)
            amounts := sload(add(info.slot, 1))
            queue := sload(add(info.slot, 2))
        }
    }

    /// @notice Pay swept orders their minimum output less the trade fee, always to the maker, settle their bids to the
    ///         vault, and delete them.
    /// @dev Permissionless, so anyone can settle makers in bulk. Skips ids that are live, unknown or already claimed,
    ///      so one claim cannot make another's batch revert. Claim transfers run no recipient code.
    function claim(
        AsyncFiller.State storage self,
        AsyncFiller.Book storage book,
        PoolKey calldata key,
        bytes32[] calldata ids
    ) public {
        uint256 fee0;
        uint256 fee1;
        for (uint256 i; i < ids.length; ++i) {
            if (!isSwept(self, book, ids[i])) continue;
            (uint256 more0, uint256 more1) = _payMaker(self, key, ids[i]);
            fee0 += more0;
            fee1 += more1;
        }
        if (fee0 != 0) self.poolManager.transfer(self.feeVault, key.currency0.toId(), fee0);
        if (fee1 != 0) self.poolManager.transfer(self.feeVault, key.currency1.toId(), fee1);
    }

    /// @dev Delete swept order `id` and pay its maker. Returns what the vault is owed in each currency.
    function _payMaker(AsyncFiller.State storage self, PoolKey calldata key, bytes32 id)
        private
        returns (uint256 fee0, uint256 fee1)
    {
        AsyncFiller.OrderInfo memory info = self.orders[id];
        delete self.orders[id];
        uint256 fee = AsyncFiller.tradeFee(info.amountOutMin);
        (fee0, fee1) = info.zeroForOne ? (uint256(0), fee) : (fee, uint256(0));
        if (info.priorityFee != 0) {
            if (self.numeraire == key.currency0) fee0 += info.priorityFee;
            else fee1 += info.priorityFee;
            emit AsyncFiller.PriorityFeeForfeited(key.toId(), id, info.owner, info.priorityFee);
        }
        Currency output = info.zeroForOne ? key.currency1 : key.currency0;
        self.poolManager.transfer(info.owner, output.toId(), info.amountOutMin - fee);
        emit AsyncFiller.OrderFeeAccrued(key.toId(), id, output, fee);
        emit SweptOrderClaimed(key.toId(), id, info.owner, info.amountOutMin - fee);
    }
}
