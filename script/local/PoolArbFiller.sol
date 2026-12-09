// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AsyncSwapFlashFiller} from "@async-swap/periphery/AsyncSwapFlashFiller.sol";
import {IAsyncSwapCallback} from "@async-swap/interfaces/IAsyncSwapCallback.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {SwapParams} from "v4-core/types/PoolOperation.sol";

/// @notice Flash filler that routes through another v4 pool: it sells the order's credited input on `venue`
///         (passed as the route data) and keeps whatever output is left after the maker is paid.
///         Inside the Router's unlock: burn the input claims to fund the swap, swap exact-in on the venue, and mint
///         the output as claims, so the base contract can approve the Router for `amountOwed`. Every delta closes.
///         Reverts if the venue returns less than `amountOwed`. Profit stays here as claims; `withdraw` sends it on.
contract PoolArbFiller is AsyncSwapFlashFiller {
    error RouteShort(uint256 out, uint256 owed);

    constructor(IPoolManager manager, IAsyncSwapCallback router)
        AsyncSwapFlashFiller(manager, router, msg.sender)
    {}

    function _route(AsyncOrder calldata order, uint256 amountIn, uint256 amountOwed, bytes calldata data)
        internal
        override
    {
        PoolKey memory venue = abi.decode(data, (PoolKey));
        Currency input = order.zeroForOne ? order.key.currency0 : order.key.currency1;
        Currency output = order.zeroForOne ? order.key.currency1 : order.key.currency0;
        bool zeroForOne = venue.currency0 == input;

        BalanceDelta delta = POOLMANAGER.swap(
            venue,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        int128 outDelta = zeroForOne ? delta.amount1() : delta.amount0();
        int128 inDelta = zeroForOne ? delta.amount0() : delta.amount1();
        uint256 out = uint256(int256(outDelta));
        if (out < amountOwed) revert RouteShort(out, amountOwed);

        // Pay the swap's input debt with the credited claims; turn the output credit into claims.
        POOLMANAGER.burn(address(this), input.toId(), uint256(-int256(inDelta)));
        POOLMANAGER.mint(address(this), output.toId(), out);
    }
}
