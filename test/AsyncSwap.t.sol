// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Test} from "forge-std/Test.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager, ModifyLiquidityParams, SwapParams} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {AsyncSwap, Order} from "src/AsyncSwap.sol";
import {IFiller} from "src/IFiller.sol";

contract Token is ERC20 {
    uint8 immutable DECIMALS;
    uint256 public burnBps;

    constructor(uint8 d) ERC20("T", "T") {
        DECIMALS = d;
    }

    function decimals() public view override returns (uint8) {
        return DECIMALS;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setTransferFee(uint256 bps) external {
        burnBps = bps;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (burnBps != 0 && from != address(0) && to != address(0)) {
            super._update(to, address(0), value * burnBps / 1e4);
        }
    }
}

/// @dev Fills an order with a swap in the pool: the pool's liquidity is just another buyer.
contract PoolFiller is IFiller {
    AsyncSwap immutable SWAP;
    IPoolManager immutable PM;

    constructor(AsyncSwap s) {
        (SWAP, PM) = (s, s.poolManager());
    }

    function run(Order calldata o, uint256 amount, PoolKey calldata key) external {
        ERC20(Currency.unwrap(o.output)).approve(address(SWAP), type(uint256).max);
        SWAP.fill(o, amount, abi.encode(key));
    }

    function onFill(Order calldata o, uint256 received, uint256, bytes calldata data) external {
        require(msg.sender == address(SWAP));
        PoolKey memory key = abi.decode(data, (PoolKey));
        bool zeroForOne = o.input == key.currency0;
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        BalanceDelta d = PM.swap(key, SwapParams(zeroForOne, -int256(received), limit), "");
        PM.sync(o.input);
        ERC20(Currency.unwrap(o.input)).transfer(address(PM), received);
        PM.settle();
        PM.take(o.output, address(this), uint128(zeroForOne ? d.amount1() : d.amount0()));
    }
}

/// @dev Fills two opposite orders against each other with no money of its own.
contract Matcher is IFiller {
    AsyncSwap immutable SWAP;

    constructor(AsyncSwap s) {
        SWAP = s;
    }

    function run(Order calldata a, Order calldata b, uint256 amountA, uint256 amountB) external {
        ERC20(Currency.unwrap(a.output)).approve(address(SWAP), type(uint256).max);
        ERC20(Currency.unwrap(a.input)).approve(address(SWAP), type(uint256).max);
        SWAP.fill(a, amountA, abi.encode(b, amountB));
    }

    function onFill(Order calldata, uint256, uint256, bytes calldata data) external {
        (Order memory b, uint256 amountB) = abi.decode(data, (Order, uint256));
        SWAP.fill(b, amountB, "");
    }
}

/// @dev Tries to get more out of an order while its fill is still running.
contract Reenterer is IFiller {
    AsyncSwap immutable SWAP;

    constructor(AsyncSwap s) {
        SWAP = s;
    }

    function place(Currency i, Currency o, uint256 a, uint256 b) external returns (Order memory) {
        ERC20(Currency.unwrap(i)).approve(address(SWAP), type(uint256).max);
        ERC20(Currency.unwrap(o)).approve(address(SWAP), type(uint256).max);
        return SWAP.place(i, o, a, b);
    }

    function attack(Order calldata o, uint256 amount) external {
        SWAP.fill(o, amount, "x");
    }

    function onFill(Order calldata o, uint256, uint256, bytes calldata) external {
        SWAP.cancel(o); // its own order: the unfilled part only
        try SWAP.cancel(o) {
            revert("cancelled twice");
        } catch {}
        try SWAP.fill(o, 1, "") {
            revert("filled after cancel");
        } catch {}
    }
}

contract NonPayer is IFiller {
    function run(AsyncSwap s, Order calldata o) external {
        s.fill(o, type(uint256).max, "x");
    }

    function onFill(Order calldata, uint256, uint256, bytes calldata) external {}
}

abstract contract Base is Test {
    PoolManager pm;
    AsyncSwap swap;
    Token stock;
    Token usdc;
    Currency s;
    Currency u;
    address safe = makeAddr("safe");
    address maker = makeAddr("maker");
    address filler = makeAddr("filler");

    function _deploy() internal {
        pm = new PoolManager(address(this));
        address at =
            address(uint160(uint256(0x91) << 152) | Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG);
        deployCodeTo("AsyncSwap.sol:AsyncSwap", abi.encode(pm, safe), at);
        swap = AsyncSwap(at);
        stock = new Token(18);
        usdc = new Token(6);
        (s, u) = (Currency.wrap(address(stock)), Currency.wrap(address(usdc)));
        _fund(maker);
        _fund(filler);
    }

    function _fund(address who) internal {
        stock.mint(who, 1e30);
        usdc.mint(who, 1e30);
        vm.startPrank(who);
        stock.approve(address(swap), type(uint256).max);
        usdc.approve(address(swap), type(uint256).max);
        vm.stopPrank();
    }

    function _fee(uint256 x) internal pure returns (uint256) {
        return (x * 2 + 9999) / 10_000;
    }

    /// @dev Every claim the contract holds is somebody's deposit or a fee.
    function _assertBacked(Order[] memory orders) internal view {
        uint256 ds = swap.fees(s);
        uint256 du = swap.fees(u);
        for (uint256 i; i < orders.length; ++i) {
            uint256 left = swap.remaining(swap.orderId(orders[i]));
            if (orders[i].input == s) ds += left;
            else du += left;
        }
        assertEq(pm.balanceOf(address(swap), s.toId()), ds, "stock claims");
        assertEq(pm.balanceOf(address(swap), u.toId()), du, "usdc claims");
    }
}

contract AsyncSwapTest is Base {
    function setUp() public {
        _deploy();
    }

    function _place(uint256 amountIn, uint256 amountOut) internal returns (Order memory) {
        vm.prank(maker);
        return swap.place(s, u, amountIn, amountOut);
    }

    function test_fiveMillionInOneFill() public {
        Order memory o = _place(20_000e18, 5_000_000e6); // $250 a share
        uint256 mu = usdc.balanceOf(maker);
        uint256 fs = stock.balanceOf(filler);
        vm.prank(filler);
        swap.fill(o, type(uint256).max, "");
        assertEq(usdc.balanceOf(maker) - mu, 4_999_000e6); // less 0.02%
        assertEq(stock.balanceOf(filler) - fs, 19_996e18);
        assertEq(swap.remaining(swap.orderId(o)), 0);
        swap.collect(u);
        swap.collect(s);
        assertEq(usdc.balanceOf(safe), 1_000e6);
        assertEq(stock.balanceOf(safe), 4e18);
        assertEq(pm.balanceOf(address(swap), u.toId()) + pm.balanceOf(address(swap), s.toId()), 0);
    }

    function testFuzz_manyPartialFillsNeverBeatThePrice(uint128 amountIn, uint128 amountOut, uint256[8] memory parts)
        public
    {
        amountIn = uint128(bound(amountIn, 1, 1e29));
        amountOut = uint128(bound(amountOut, 1, 1e29));
        Order memory o = _place(amountIn, amountOut);
        bytes32 id = swap.orderId(o);
        Order[] memory all = new Order[](1);
        all[0] = o;
        uint256 sold;
        uint256 paid;
        for (uint256 i; i <= 8 && swap.remaining(id) != 0; ++i) {
            uint256 want = i == 8 ? type(uint256).max : bound(parts[i], 1, amountIn);
            uint256 before = usdc.balanceOf(maker);
            vm.prank(filler);
            (uint256 a, uint256 b) = swap.fill(o, want, "");
            sold += a;
            paid += b;
            assertGe(b * amountIn, a * amountOut, "below the maker's price");
            assertEq(usdc.balanceOf(maker) - before, b - _fee(b));
            _assertBacked(all);
        }
        assertEq(sold, amountIn);
        assertGe(paid, amountOut);
        assertLe(paid, uint256(amountOut) + 8, "at most one unit of rounding per fill");
    }

    function test_cancelReturnsWhatIsLeft() public {
        uint256 before = stock.balanceOf(maker);
        Order memory o = _place(100e18, 25_000e6);
        vm.prank(filler);
        swap.fill(o, 30e18, "");
        vm.prank(filler);
        vm.expectRevert(AsyncSwap.NotOrderOwner.selector);
        swap.cancel(o);
        vm.startPrank(maker);
        swap.cancel(o);
        assertEq(before - stock.balanceOf(maker), 30e18);
        vm.expectRevert(AsyncSwap.OrderClosed.selector);
        swap.cancel(o);
        vm.stopPrank();
        vm.prank(filler);
        vm.expectRevert(AsyncSwap.OrderClosed.selector);
        swap.fill(o, 1, "");
    }

    function test_changedTermsAreAnUnknownOrder() public {
        Order memory o = _place(100e18, 25_000e6);
        o.amountOut = 1;
        vm.prank(filler);
        vm.expectRevert(AsyncSwap.OrderClosed.selector);
        swap.fill(o, 1e18, "");
        o.amountOut = 25_000e6;
        o.owner = filler;
        vm.prank(filler);
        vm.expectRevert(AsyncSwap.OrderClosed.selector);
        swap.cancel(o);
    }

    function test_twoOrdersFillEachOther() public {
        Order memory sell = _place(100e18, 25_000e6);
        address buyer = makeAddr("buyer");
        _fund(buyer);
        vm.prank(buyer);
        Order memory buy = swap.place(u, s, 25_100e6, 99.9e18); // pays a little more than the seller asks
        Matcher m = new Matcher(swap);
        m.run(sell, buy, 100e18, type(uint256).max);
        assertEq(swap.remaining(swap.orderId(sell)) + swap.remaining(swap.orderId(buy)), 0);
        assertGt(usdc.balanceOf(address(m)), 0, "the spread pays the matcher");
    }

    function test_reentrancyTakesNothingExtra() public {
        Reenterer r = new Reenterer(swap);
        stock.mint(address(r), 100e18);
        usdc.mint(address(r), 25_000e6);
        Order memory theirs = _place(100e18, 25_000e6); // someone else's money in the contract
        Order memory o = r.place(s, u, 100e18, 25_000e6);
        r.attack(o, 40e18);
        assertEq(stock.balanceOf(address(r)), 100e18 - _fee(40e18));
        Order[] memory all = new Order[](2);
        (all[0], all[1]) = (theirs, o);
        _assertBacked(all);
    }

    function test_fillerWhoDoesNotPayReverts() public {
        Order memory o = _place(1e18, 250e6);
        NonPayer n = new NonPayer();
        vm.expectRevert();
        n.run(swap, o);
        assertEq(swap.remaining(swap.orderId(o)), 1e18);
    }

    function test_badInputs() public {
        vm.startPrank(maker);
        vm.expectRevert(AsyncSwap.ZeroAmount.selector);
        swap.place(s, u, 0, 1);
        vm.expectRevert(AsyncSwap.ZeroAmount.selector);
        swap.place(s, u, 1, 0);
        vm.expectRevert(AsyncSwap.NativeNotSupported.selector);
        swap.place(Currency.wrap(address(0)), u, 1, 1);
        vm.expectRevert(AsyncSwap.AmountTooLarge.selector);
        swap.place(s, u, 1 << 127, 1);
        stock.setTransferFee(100);
        vm.expectRevert(IPoolManager.CurrencyNotSettled.selector);
        swap.place(s, u, 1e18, 1);
        stock.setTransferFee(0);
        Order memory o = swap.place(s, u, 1e18, 250e6);
        vm.expectRevert(AsyncSwap.ZeroAmount.selector);
        swap.fill(o, 0, "");
        usdc.mint(address(pm), 1e30); // other people's money in the PoolManager must not cover the gap
        usdc.setTransferFee(100);
        vm.expectRevert(IPoolManager.CurrencyNotSettled.selector);
        swap.fill(o, 1e18, "");
        vm.expectRevert(AsyncSwap.NotPoolManager.selector);
        swap.unlockCallback("");
        PoolKey memory key;
        SwapParams memory p;
        vm.expectRevert(AsyncSwap.NotPoolManager.selector);
        swap.beforeSwap(maker, key, p, "");
        vm.stopPrank();
    }
}

contract HookTest is Base {
    PoolKey key;
    PoolSwapTest router;

    function setUp() public {
        _deploy();
        (Currency a, Currency b) = s < u ? (s, u) : (u, s);
        key = PoolKey(a, b, 3000, 60, IHooks(address(swap)));
        pm.initialize(key, TickMath.getSqrtPriceAtTick(0));
        PoolModifyLiquidityTest lp = new PoolModifyLiquidityTest(pm);
        router = new PoolSwapTest(pm);
        stock.mint(address(this), 1e30);
        usdc.mint(address(this), 1e30);
        stock.approve(address(lp), type(uint256).max);
        usdc.approve(address(lp), type(uint256).max);
        stock.approve(address(router), type(uint256).max);
        usdc.approve(address(router), type(uint256).max);
        lp.modifyLiquidity(key, ModifyLiquidityParams(-887220, 887220, 1e24, 0), "");
    }

    function _swap(int256 amount, bytes memory data) internal returns (BalanceDelta) {
        bool zeroForOne = s == key.currency0;
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        return router.swap(key, SwapParams(zeroForOne, amount, limit), PoolSwapTest.TestSettings(false, false), data);
    }

    function test_swapWithHookDataPlacesAnOrder() public {
        uint256 before = stock.balanceOf(address(this));
        uint256 out = usdc.balanceOf(address(this));
        _swap(-100e18, abi.encode(maker, uint256(99e18)));
        assertEq(before - stock.balanceOf(address(this)), 100e18);
        assertEq(usdc.balanceOf(address(this)), out, "nothing traded");
        Order memory o = Order(maker, s, u, 100e18, 99e18, 1);
        assertEq(swap.remaining(swap.orderId(o)), 100e18);
        vm.prank(filler);
        swap.fill(o, 50e18, "");
        vm.prank(maker);
        swap.cancel(o);
        assertEq(pm.balanceOf(address(swap), s.toId()), swap.fees(s));
        vm.expectRevert();
        _swap(100e18, abi.encode(maker, uint256(99e18))); // exact output can't be an order
    }

    function test_swapWithoutHookDataUsesThePool() public {
        uint256 out = usdc.balanceOf(address(this));
        _swap(-100e18, "");
        assertApproxEqRel(usdc.balanceOf(address(this)) - out, 99.7e18, 0.001e18);
        assertEq(swap.orderCount(), 0);
    }

    function test_poolLiquidityFillsAnOrder() public {
        vm.prank(maker);
        Order memory o = swap.place(s, u, 100e18, 99e18);
        PoolFiller f = new PoolFiller(swap);
        f.run(o, 60e18, key);
        assertEq(swap.remaining(swap.orderId(o)), 40e18);
        assertGt(usdc.balanceOf(address(f)), 0, "profit with no money of its own");
    }
}

/// @dev Random makers, fillers, matches and cancels on both sides of the book.
contract Handler is Base {
    Order[] orders;
    address[3] who;
    uint256 public fills;
    uint256 public cancels;

    constructor() {
        _deploy();
        who = [maker, filler, makeAddr("third")];
        _fund(who[2]);
    }

    function place(uint256 w, bool sell, uint256 a, uint256 b) external {
        vm.prank(who[w % 3]);
        orders.push(swap.place(sell ? s : u, sell ? u : s, bound(a, 1, 1e24), bound(b, 1, 1e24)));
    }

    function fill(uint256 w, uint256 i, uint256 amount) external {
        if (orders.length == 0) return;
        Order memory o = orders[i % orders.length];
        if (swap.remaining(swap.orderId(o)) == 0) return;
        vm.prank(who[w % 3]);
        swap.fill(o, bound(amount, 1, 1e24), "");
        ++fills;
    }

    function cancel(uint256 i) external {
        if (orders.length == 0) return;
        Order memory o = orders[i % orders.length];
        if (swap.remaining(swap.orderId(o)) == 0) return;
        vm.prank(o.owner);
        swap.cancel(o);
        ++cancels;
    }

    function collect(bool stockSide) external {
        swap.collect(stockSide ? s : u);
    }

    function check() external view {
        _assertBacked(orders);
    }

    /// @dev Everyone can always leave, and only fees stay behind.
    function exitAll() external {
        for (uint256 i; i < orders.length; ++i) {
            if (swap.remaining(swap.orderId(orders[i])) == 0) continue;
            vm.prank(orders[i].owner);
            swap.cancel(orders[i]);
        }
        swap.collect(s);
        swap.collect(u);
        require(pm.balanceOf(address(swap), s.toId()) + pm.balanceOf(address(swap), u.toId()) == 0, "claims left");
        require(stock.balanceOf(address(pm)) + usdc.balanceOf(address(pm)) == 0, "tokens left");
    }
}

contract AsyncSwapInvariants is Test {
    Handler h;

    function setUp() public {
        h = new Handler();
        targetContract(address(h));
        bytes4[] memory f = new bytes4[](4);
        (f[0], f[1], f[2], f[3]) = (h.place.selector, h.fill.selector, h.cancel.selector, h.collect.selector);
        targetSelector(FuzzSelector(address(h), f));
    }

    function invariant_everyClaimIsBacked() public view {
        h.check();
    }

    function afterInvariant() public {
        h.exitAll();
    }
}
