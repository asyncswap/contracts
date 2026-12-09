// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {FlashFillTest} from "./FlashFill.t.sol";
import {PoolArbFiller} from "../script/local/PoolArbFiller.sol";
import {AsyncSwapFlashFiller} from "@async-swap/periphery/AsyncSwapFlashFiller.sol";
import {IAsyncSwapCallback} from "@async-swap/interfaces/IAsyncSwapCallback.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {ModifyLiquidityParams} from "v4-core/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";

/// @notice Flash fills routed through another v4 pool (`PoolArbFiller`, used by script/local/flash-fill.sh): the
///         filler is credited the order's input, sells it on a hookless "venue" pool, pays the maker from the proceeds
///         and keeps the rest, holding nothing beforehand. The hook pools from `FlashFillTest` sit at 1:1 with no
///         liquidity, so orders rest; venues price the input 10% higher.
contract FlashFillVenueTest is FlashFillTest {
    int24 constant SPACING = 10;
    int24 constant PREMIUM_TICKS = 950; // 1.0001^950 ≈ 1.0997
    uint24 constant VENUE_FEE = 500; // 0.05%
    uint24 constant FLAT_FEE = 3_000; // 0.30%, for a venue at the hook price

    PoolArbFiller arb;
    address arbOwner = makeAddr("arbOwner");
    PoolModifyLiquidityTest lp;

    /// @dev The base `setUp` is not virtual, so each test sets up the filler and LP router through this modifier.
    modifier withArb() {
        _setUpArb();
        _;
    }

    function _setUpArb() internal {
        vm.prank(arbOwner);
        arb = new PoolArbFiller(manager, IAsyncSwapCallback(address(router)));
        lp = new PoolModifyLiquidityTest(manager);
        vm.deal(address(this), 100_000 ether);
        usdc.mint(address(this), 10_000_000 ether);
        token.mint(address(this), 10_000_000 ether);
        usdc.approve(address(lp), type(uint256).max);
        token.approve(address(lp), type(uint256).max);
    }

    /* ------------------------------------------------------------------ helpers */

    /// @dev A hookless pool for `input`/USDC, with `input` priced `premiumTicks` above 1 USDC and liquidity around it.
    function _venue(Currency input, uint24 fee, int24 premiumTicks) internal returns (PoolKey memory venue) {
        (Currency c0, Currency c1) = Currency.unwrap(input) < Currency.unwrap(USDC) ? (input, USDC) : (USDC, input);
        venue = PoolKey({currency0: c0, currency1: c1, fee: fee, tickSpacing: SPACING, hooks: IHooks(address(0))});
        // v4 prices currency1 in currency0: a dearer input is a higher tick when it is currency0.
        int24 tick = c0 == input ? premiumTicks : -premiumTicks;
        manager.initialize(venue, TickMath.getSqrtPriceAtTick(tick));
        lp.modifyLiquidity{value: input.isAddressZero() ? 50_000 ether : 0}(
            venue, ModifyLiquidityParams(tick - 6_000, tick + 6_000, 100_000 ether, 0), ""
        );
    }

    function _claims(address who, Currency c) internal view returns (uint256) {
        return manager.balanceOf(who, c.toId());
    }

    /* ------------------------------------------------------------------ tests */

    /// @notice A TOKEN ask fills with no filler capital: the maker gets its minimum less the trade fee, the filler
    ///         keeps the venue's surplus as USDC claims and ends with nothing else.
    function test_poolArb_fillsTokenAskWithNoCapital() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);
        uint256 carolUsdc = usdc.balanceOf(carol);

        assertEq(_claims(address(arb), USDC), 0);
        assertEq(_claims(address(arb), TOKEN), 0);
        vm.prank(arbOwner);
        arb.fill(order, 100 ether, abi.encode(venue));

        assertEq(_live(order), 0, "order closed");
        assertEq(usdc.balanceOf(carol) - carolUsdc, 100 ether - _fee(100 ether), "maker paid its minimum");
        uint256 profit = _claims(address(arb), USDC);
        // ~99.98 TOKEN sold near 1.0997 less 0.05% and slippage: about 9.9 USDC over the 100 owed.
        assertGt(profit, 9 ether, "kept the spread");
        assertLt(profit, 10 ether, "no more than the spread");
        assertEq(_claims(address(arb), TOKEN), 0, "all input sold");
        assertEq(token.balanceOf(address(arb)) + usdc.balanceOf(address(arb)), 0, "no tokens held");
    }

    /// @notice The same route with native ETH as the input: claim id 0 is burned for the venue swap.
    function test_poolArb_fillsNativeAskWithNoCapital() public withArb {
        PoolKey memory venue = _venue(ETH, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(alice, ethUsdc, ETH, 10 ether, 10 ether);
        uint256 aliceUsdc = usdc.balanceOf(alice);

        vm.prank(arbOwner);
        arb.fill(order, 10 ether, abi.encode(venue));

        assertEq(_live(order), 0, "order closed");
        assertEq(usdc.balanceOf(alice) - aliceUsdc, 10 ether - _fee(10 ether), "maker paid its minimum");
        assertGt(_claims(address(arb), USDC), 0.9 ether, "kept the spread");
        assertEq(_claims(address(arb), ETH), 0, "all ETH sold");
        assertEq(address(arb).balance, 0, "no ETH held");
    }

    /// @notice A venue at the hook price cannot cover the ask after its fee: the whole fill reverts with
    ///         `RouteShort` and the order stays on the book.
    function test_poolArb_routeShort_revertsAndKeepsOrder() public withArb {
        PoolKey memory venue = _venue(TOKEN, FLAT_FEE, 0);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);

        vm.prank(arbOwner);
        vm.expectPartialRevert(PoolArbFiller.RouteShort.selector);
        arb.fill(order, 100 ether, abi.encode(venue));

        assertEq(_live(order), 100 ether, "order still open");
        assertEq(_claims(address(arb), USDC), 0);
    }

    /// @notice The profit is withdrawable by the owner only.
    function test_poolArb_withdrawProfit_ownerOnly() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);
        vm.prank(arbOwner);
        arb.fill(order, 100 ether, abi.encode(venue));
        uint256 profit = _claims(address(arb), USDC);

        uint256[] memory ids = new uint256[](1);
        uint256[] memory amounts = new uint256[](1);
        ids[0] = USDC.toId();
        amounts[0] = profit;
        vm.prank(carol);
        vm.expectRevert(AsyncSwapFlashFiller.NotOwner.selector);
        arb.withdraw(0, ids, amounts);

        vm.prank(arbOwner);
        arb.withdraw(0, ids, amounts);
        assertEq(_claims(arbOwner, USDC), profit);
        assertEq(_claims(address(arb), USDC), 0);
    }

    /// @notice Only the owner may start a fill, and only the Router may call the callback.
    function test_poolArb_entryPoints_guarded() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);

        vm.prank(carol);
        vm.expectRevert(AsyncSwapFlashFiller.NotOwner.selector);
        arb.fill(order, 100 ether, abi.encode(venue));

        vm.expectRevert(AsyncSwapFlashFiller.NotRouter.selector);
        arb.asyncSwapFlashFill(order, 100 ether, 100 ether, abi.encode(venue));
    }

    receive() external payable {}
}
