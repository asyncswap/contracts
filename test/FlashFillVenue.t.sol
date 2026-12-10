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

    /// @notice A live Dutch auction raises what is owed above the minimum; the venue proceeds pay the premium to the
    ///         maker and the filler keeps less.
    function test_poolArb_paysAuctionPremium() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);
        vm.prank(carol);
        hook.startAuction(order, 105 ether, 100);
        uint256 premium = hook.auctionPremium(order);
        assertEq(premium, 5 ether, "full premium in the start block");
        uint256 carolUsdc = usdc.balanceOf(carol);

        vm.prank(arbOwner);
        arb.fill(order, 105 ether, abi.encode(venue));

        assertEq(_live(order), 0, "order closed");
        assertEq(usdc.balanceOf(carol) - carolUsdc, 100 ether - _fee(100 ether) + premium, "maker paid the premium");
        uint256 profit = _claims(address(arb), USDC);
        assertGt(profit, 4 ether, "kept the spread past the premium");
        assertLt(profit, 5 ether);
    }

    /// @notice While the premium is more than the venue spread the fill is short; once it decays, the same fill works.
    function test_poolArb_auctionPremium_shortUntilItDecays() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);
        vm.prank(carol);
        hook.startAuction(order, 115 ether, 100);

        vm.prank(arbOwner);
        vm.expectPartialRevert(PoolArbFiller.RouteShort.selector);
        arb.fill(order, 115 ether, abi.encode(venue));
        assertEq(_live(order), 100 ether, "still open while short");

        vm.roll(vm.getBlockNumber() + 50); // premium 15 -> 7.5, under the ~9.9 spread
        vm.prank(arbOwner);
        arb.fill(order, 115 ether, abi.encode(venue));
        assertEq(_live(order), 0, "filled after the decay");
    }

    /// @notice The Router enforces the filler's `maxPrice` before any routing.
    function test_poolArb_maxPriceBelowOwed_reverts() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);

        vm.prank(arbOwner);
        vm.expectRevert(bytes("Price exceeds maxPrice"));
        arb.fill(order, 100 ether - 1, abi.encode(venue));
        assertEq(_live(order), 100 ether);
    }

    /// @notice For any order size and venue premium, a fill either closes the order with the maker paid and the filler
    ///         holding only USDC profit, or reverts with `RouteShort` and changes nothing.
    function testFuzz_poolArb_fillsOrRoutesShort(uint256 amount, uint256 premiumSteps) public withArb {
        amount = bound(amount, 1 ether, 500 ether);
        int24 premiumTicks = int24(int256(bound(premiumSteps, 0, 150))) * SPACING; // 0 to ~+16%
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, premiumTicks);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, amount, amount);
        uint256 carolUsdc = usdc.balanceOf(carol);

        vm.prank(arbOwner);
        try arb.fill(order, amount, abi.encode(venue)) {
            assertEq(_live(order), 0, "order closed");
            assertEq(usdc.balanceOf(carol) - carolUsdc, amount - _fee(amount), "maker paid its minimum");
            assertGt(_claims(address(arb), USDC), 0, "profit");
            assertEq(_claims(address(arb), TOKEN), 0, "all input sold");
        } catch (bytes memory reason) {
            assertEq(bytes4(reason), PoolArbFiller.RouteShort.selector, "only a short route may fail");
            assertEq(_live(order), amount, "order still open");
            assertEq(usdc.balanceOf(carol), carolUsdc, "maker unpaid");
            assertEq(_claims(address(arb), USDC), 0);
        }
    }

    receive() external payable {}
}

/// @notice The same venue route with the Router's MEV tax on. `PoolArbFiller` pays the tax from its plain ETH balance
///         inside the callback (via `AsyncSwapFlashFiller`), separately from the claims it burns for the venue swap.
///         Inherits every test above, so the route is also checked with tax gas set but no priority fee.
contract FlashFillVenueMevTaxTest is FlashFillVenueTest {
    uint256 constant TAX_GAS = 100_000;
    uint256 constant PRIORITY = 2 gwei;
    uint256 constant TAX = TAX_GAS * PRIORITY;

    function _mevTaxGas() internal pure override returns (uint256) {
        return TAX_GAS;
    }

    function _priority() internal {
        vm.fee(1 gwei);
        vm.txGasPrice(1 gwei + PRIORITY);
    }

    function _vaultEth() internal view returns (uint256) {
        return manager.balanceOf(address(hook.feeVault()), ETH.toId());
    }

    /// @notice A TOKEN ask with priority: `ethNeeded(1)` quotes the tax, the filler pays exactly that to the vault,
    ///         and the USDC profit is the same as without the tax.
    function test_poolArbTax_tokenAsk_paysExactTax() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);
        _priority();
        assertEq(arb.ethNeeded(1), TAX, "quote");
        vm.deal(arbOwner, TAX);

        vm.prank(arbOwner);
        arb.fill{value: TAX}(order, 100 ether, abi.encode(venue));

        assertEq(_live(order), 0, "order closed");
        assertEq(_vaultEth(), TAX, "tax to the vault");
        assertEq(address(arb).balance, 0, "all ETH sent went to the tax");
        assertEq(address(router).balance, 0);
        assertGt(_claims(address(arb), USDC), 9 ether, "profit unchanged by the tax");
    }

    /// @notice A native ETH ask with priority: the filler burns its ETH claims for the swap and pays the tax from its
    ///         ETH balance; the two do not mix.
    function test_poolArbTax_nativeAsk_taxSeparateFromClaims() public withArb {
        PoolKey memory venue = _venue(ETH, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(alice, ethUsdc, ETH, 10 ether, 10 ether);
        _priority();
        vm.deal(arbOwner, TAX + 3);

        vm.prank(arbOwner);
        arb.fill{value: TAX + 3}(order, 10 ether, abi.encode(venue));

        assertEq(_live(order), 0, "order closed");
        assertEq(_vaultEth(), _fee(10 ether) + TAX, "trade fee on the ETH input plus the tax");
        assertEq(address(arb).balance, 3, "only the tax was spent");
        assertEq(_claims(address(arb), ETH), 0, "all ETH claims sold");
        assertGt(_claims(address(arb), USDC), 0.9 ether, "kept the spread");
    }

    /// @notice A filler that cannot cover the tax reverts the whole fill; the order stays open.
    function test_poolArbTax_balanceTooLow_revertsAndKeepsOrder() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);
        _priority();
        vm.deal(arbOwner, TAX - 1);

        vm.prank(arbOwner);
        vm.expectRevert(abi.encodeWithSelector(AsyncSwapFlashFiller.MevTaxBalanceTooLow.selector, TAX, TAX - 1));
        arb.fill{value: TAX - 1}(order, 100 ether, abi.encode(venue));

        assertEq(_live(order), 100 ether, "order still open");
        assertEq(_vaultEth(), 0);
    }

    /// @notice ETH funded beforehand pays later fills; `ethNeeded` nets what the filler already holds.
    function test_poolArbTax_prefundedBalance() public withArb {
        PoolKey memory venue = _venue(TOKEN, VENUE_FEE, PREMIUM_TICKS);
        AsyncOrder memory order = _place(carol, tokenUsdc, TOKEN, 100 ether, 100 ether);
        vm.deal(address(arb), TAX);
        _priority();
        assertEq(arb.ethNeeded(1), 0, "already funded");

        vm.prank(arbOwner);
        arb.fill(order, 100 ether, abi.encode(venue));

        assertEq(address(arb).balance, 0);
        assertEq(_vaultEth(), TAX);
    }
}
