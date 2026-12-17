// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {AsyncSwap, Claims, Order} from "src/AsyncSwap.sol";
import {Step, console} from "./Step.sol";

/// @notice Places an order: trades with whatever is in the book at PRICE or better, and leaves the rest waiting.
contract PlaceOrder is Step {
    function run() external returns (Order memory order, uint256 received) {
        AsyncSwap swap = _swap();
        (Currency base, Currency quote) = _tokens();
        bool isBuy = _isBuy();
        Currency input = isBuy ? quote : base;
        uint256 amount = _amount(input);
        Claims claims = _claims();

        vm.startBroadcast();
        uint256 value = _approvePayment(swap, input, amount, claims);
        (order, received) = swap.place{value: value}(base, quote, isBuy, amount, _price(base, quote), claims);
        vm.stopBroadcast();

        console.log("Received at once", received);
        console.log("Left waiting    ", order.amount);
        if (order.amount == 0) return (order, received);
        // Another order landing first changes the id. The block number is always right.
        console.log("Order id, if nothing lands first:", vm.toString(swap.orderId(order)));
        console.log("To claim or cancel it, set ORDER_BLOCK to the block printed below.");
    }
}
