// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {PoolIdLibrary, PoolKey} from "v4-core/types/PoolKey.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SignedMath} from "@openzeppelin/contracts/utils/math/SignedMath.sol";

/// @title Dynamic fee ordering on pool-liquidity fills
/// @notice Linked library called by `AsyncMatching` in the hook's context.
library DynamicFeeOrdering {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    /// @dev Blocks a pool fill's starting tick stays the reference that later fills are measured against.
    uint256 internal constant ORDERING_WINDOW = 2;

    /// @notice A pool fill paid the dynamic fee, in `currency` (the fill's output): `toLps` donated to
    ///         in-range LPs and `toFeeVault` credited to the FeeVault, measured against `refTick`.
    event DynamicFeeCharged(
        PoolId indexed poolId,
        bytes32 indexed orderId,
        Currency indexed currency,
        uint256 toLps,
        uint256 toFeeVault,
        int24 refTick
    );

    /// @notice The pool tick before and after a completed pool fill, with the reference used for fee ordering.
    /// @dev Indexers can use these events as the price-movement log; fee calculation uses compact on-chain state.
    event PoolPriceObserved(
        PoolId indexed poolId,
        bytes32 indexed orderId,
        int24 tickBefore,
        int24 tickAfter,
        int24 refTick,
        uint64 observedBlock
    );

    /// @notice The tick that a pool fill in this block is measured against, and the block it was recorded in: the pool's
    ///         tick before the earliest pool fill of the last `ORDERING_WINDOW` blocks and this one. (0, 0) if none.
    /// @dev The window slides: each block's opening tick expires on its own, so a small fill shortly before a large one
    ///      cannot use up the time in which the large one's backrun pays.
    function referenceTick(AsyncFiller.State storage self) internal view returns (int24 refTick, uint64 refBlock) {
        (refTick, refBlock) = (self.refTick, self.refBlock);
        if (_inWindow(refBlock)) return (refTick, refBlock);
        (refTick, refBlock) = (0, 0);
        for (uint256 i; i < ORDERING_WINDOW; ++i) {
            uint80 open = self.laterOpens[i];
            uint64 openBlock = uint64(open >> 24);
            if (_inWindow(openBlock) && (refBlock == 0 || openBlock < refBlock)) {
                (refTick, refBlock) = (int24(uint24(open)), openBlock);
            }
        }
    }

    function _inWindow(uint64 openBlock) private view returns (bool) {
        return openBlock != 0 && block.number <= openBlock + ORDERING_WINDOW;
    }

    /// @dev Record `tick` as this block's opening tick, unless an earlier pool fill in the block did, and return the
    ///      reference tick. Later blocks are indexed modulo the window: an entry this overwrites has expired, or is
    ///      the reference and kept in `refTick`.
    function recordOpenTick(AsyncFiller.State storage self, int24 tick) internal returns (int24 refTick) {
        uint64 refBlock;
        (refTick, refBlock) = referenceTick(self);
        if (refBlock == 0) (refTick, refBlock) = (tick, uint64(block.number));
        if (refBlock != self.refBlock) (self.refTick, self.refBlock) = (refTick, refBlock);
        if (refBlock == block.number) return refTick;
        uint256 i = block.number % ORDERING_WINDOW;
        if (self.laterOpens[i] >> 24 != block.number) {
            self.laterOpens[i] = (uint80(uint56(block.number)) << 24) | uint24(tick);
        }
    }

    /// @dev Dynamic fee on a pool fill that backruns a price move, taken from its output. Each block's first pool fill
    ///      records its starting tick, and a fill is measured against the oldest one in the window (`referenceTick`). A fill
    ///      that moves the price back toward the reference pays half the price gap it closes:
    ///      `amountOut * avgGap / 2`, with the gap averaged over the fill's start and end ticks (one
    ///      tick is about 0.01%), so splitting a backrun does not lower its total. A fill that crosses
    ///      the reference pays only on the share of its output from the side before the reference,
    ///      in proportion to the ticks on each side. Half of the fee
    ///      is donated to in-range LPs and half credited to the FeeVault as claims.
    function charge(
        AsyncFiller.State storage self,
        PoolKey calldata key,
        bytes32 id,
        Currency output,
        int24 tickBefore,
        uint256 amountOut
    ) public returns (uint256 fee) {
        (, int24 tickAfter,,) = self.poolManager.getSlot0(key.toId());
        int24 refTick = recordOpenTick(self, tickBefore);
        int256 from = int256(tickBefore) - refTick;
        int256 to = int256(tickAfter) - refTick;
        // Only a fill toward the reference pays; the part past it closes no gap, and its output pays nothing.
        uint256 feeBase = amountOut;
        if (to * from < 0) {
            feeBase = amountOut * SignedMath.abs(from) / (SignedMath.abs(from) + SignedMath.abs(to));
        }
        if (to * from <= 0) to = 0;
        uint256 gapBefore = SignedMath.abs(from);
        uint256 gapAfter = SignedMath.abs(to);
        if (gapAfter < gapBefore) {
            fee = Math.min(feeBase * (gapBefore + gapAfter) / 40_000, amountOut / 2);
            _pay(self, key, id, output, fee, refTick);
        }
        emit PoolPriceObserved(key.toId(), id, tickBefore, tickAfter, refTick, uint64(block.number));
    }

    /// @dev Half of `fee` to in-range LPs (all of it to the FeeVault if none are in range), the rest
    ///      to the FeeVault as claims.
    function _pay(
        AsyncFiller.State storage self,
        PoolKey calldata key,
        bytes32 id,
        Currency output,
        uint256 fee,
        int24 refTick
    ) private {
        IPoolManager manager = self.poolManager;
        uint256 toLps = manager.getLiquidity(key.toId()) == 0 ? 0 : fee / 2;
        if (toLps != 0) {
            bool zero = output == key.currency0;
            manager.donate(key, zero ? toLps : 0, zero ? 0 : toLps, "");
        }
        manager.mint(self.feeVault, output.toId(), fee - toLps);
        emit DynamicFeeCharged(key.toId(), id, output, toLps, fee - toLps, refTick);
    }
}
