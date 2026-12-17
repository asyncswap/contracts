// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Order} from "./AsyncSwap.sol";

/// @notice Implement this to fill an order with the order's own tokens.
interface IFiller {
    /// @notice Called by AsyncSwap after `received` of the order's input arrives and before `owed` of its output is
    ///         pulled. Check that `msg.sender` is AsyncSwap. The PoolManager is unlocked, so v4 swaps work here directly.
    function onFill(Order calldata order, uint256 received, uint256 owed, bytes calldata data) external;
}
