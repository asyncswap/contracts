// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {Vm} from "forge-std/Vm.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {FullMath} from "v4-core/libraries/FullMath.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {AsyncSwap} from "@async-swap/AsyncSwap.sol";
import {Router} from "@async-swap/Router.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {IAsyncSwapCallback} from "@async-swap/interfaces/IAsyncSwapCallback.sol";
import {MockERC20} from "../../test/utils/MockERC20.sol";
import {PoolArbFiller} from "./PoolArbFiller.sol";

/// @notice End-to-end flash fill on the local stack (`script/local/up.sh`), driven by `script/local/flash-fill.sh`.
///
///   `run()`  setup and a resting order:
///     - a hookless "venue" pool for the same pair, VENUE_TICKS dearer than the hook pool (default 60 ticks,
///       about +0.6%: ~2,515 USDC at the default 2,500 start) with a VENUE_FEE fee (default 0.05%);
///     - a `PoolArbFiller` owned by account 0, which holds no USDC or tETH at all;
///     - the maker (account 1) rests an ask on the hook pool: 1 tETH for at least ASK_USDC (default 2,505
///       USDC, 6 decimals). Above the hook pool's ~2,500, so the order stays on the book.
///   A realistic spread nets a few USDC. Set VENUE_TICKS=0 and the venue cannot cover the ask: the filler reverts
///   with `RouteShort` and nothing changes but gas (`flash-fill.sh short`).
///   `fill()` account 0 calls `filler.fill`. Inside the Router's unlock the filler is credited the tETH, sells it on
///     the venue, pays the maker from the proceeds and keeps the rest as USDC claims, which it withdraws.
///     The order's salt is read from the chain's `AsyncOrderCreated` log (it depends on the block it landed in).
///
///   State between the phases: deployments/31337/31337-flash.json. Chain 31337 only.
contract FlashFill is Script {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using stdJson for string;

    // Anvil's default accounts 0 (filler owner, also the hook owner) and 1 (maker). Public test keys.
    uint256 internal constant FILLER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    uint256 internal constant MAKER_PK = 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d;

    int24 internal constant TICK_SPACING = 60;

    uint256 internal constant SELL_AMOUNT = 1e18; // 1 tETH
    uint256 internal constant PRIORITY_FEE = 100_000; // 0.10 USDC, the protocol minimum

    IPoolManager manager;
    AsyncSwap hook;
    Router router;
    MockERC20 usdc;
    MockERC20 asset;
    bool usdcIs0;

    function _load() internal {
        require(block.chainid == 31337, "local anvil only");
        manager = IPoolManager(vm.envAddress("POOL_MANAGER"));
        hook = AsyncSwap(payable(vm.envAddress("HOOK")));
        router = Router(payable(vm.envAddress("ROUTER")));
        usdc = MockERC20(vm.envAddress("USDC"));
        asset = MockERC20(vm.envAddress("ASSET"));
        usdcIs0 = address(usdc) < address(asset);
    }

    function _statePath() internal view returns (string memory) {
        return string.concat(vm.projectRoot(), "/deployments/31337/31337-flash.json");
    }

    /* ------------------------------ phase 1 ------------------------------ */

    function run() public {
        _load();
        address maker = vm.addr(MAKER_PK);
        PoolKey memory hookKey = _key(address(hook), LPFeeLibrary.DYNAMIC_FEE_FLAG);
        uint24 venueFee = uint24(vm.envOr("VENUE_FEE", uint256(500))); // 0.05%
        uint256 ask = vm.envOr("ASK_USDC", uint256(2_505e6));
        PoolKey memory venue = _key(address(0), venueFee);

        vm.startBroadcast(FILLER_PK);
        _setupVenue(hookKey, venue);
        PoolArbFiller filler = new PoolArbFiller(manager, IAsyncSwapCallback(address(router)));
        usdc.mint(maker, PRIORITY_FEE);
        asset.mint(maker, SELL_AMOUNT);
        vm.stopBroadcast();

        // The maker rests an ask: sell 1 tETH for >= `ask` USDC through the Router.
        AsyncOrder memory order = AsyncOrder(hookKey, maker, !usdcIs0, SELL_AMOUNT, ask, PRIORITY_FEE, 0, bytes32(0));
        vm.startBroadcast(MAKER_PK);
        hook.setExecutor(hookKey.toId(), address(router), true);
        asset.approve(address(router), SELL_AMOUNT);
        usdc.approve(address(router), PRIORITY_FEE);
        router.swap(order, abi.encode(AsyncSwap.UserParams(maker, address(router), ask, PRIORITY_FEE)));
        vm.stopBroadcast();

        string memory obj = "flash";
        obj.serialize("filler", address(filler));
        obj.serialize("maker", maker);
        obj.serialize("venueFee", uint256(venueFee));
        vm.writeJson(obj.serialize("fromBlock", block.number), _statePath());

        console.log("PoolArbFiller:", address(filler));
        (uint160 sqrtP,,,) = manager.getSlot0(hookKey.toId());
        _logPrice("hook pool price, USDC per tETH (6 dp): ", sqrtP);
        (sqrtP,,,) = manager.getSlot0(venue.toId());
        _logPrice("venue pool price, USDC per tETH (6 dp):", sqrtP);
        console.log("venue fee (pips):                      ", venueFee);
        console.log("maker ask, USDC for 1 tETH (6 dp):     ", ask);
    }

    /// @dev Creates the venue pool VENUE_TICKS dearer than the hook pool (once per fee tier; a rerun swaps it back to
    ///      that price) and adds liquidity from a throwaway LP contract funded with freshly minted tokens,
    ///      so account 0 holds nothing the fill could quietly draw on. Runs inside account 0's broadcast.
    function _setupVenue(PoolKey memory hookKey, PoolKey memory venue) internal {
        int24 venueTicks = int24(vm.envOr("VENUE_TICKS", int256(60))); // 1.0001^60 ≈ +0.6%
        (, int24 hookTick,,) = manager.getSlot0(hookKey.toId());
        // v4 prices currency1 in currency0; with USDC as currency0 a dearer asset is a lower tick.
        int24 venueTick = (hookTick / TICK_SPACING) * TICK_SPACING + (usdcIs0 ? -venueTicks : venueTicks);
        uint160 target = TickMath.getSqrtPriceAtTick(venueTick);
        address lpOwner = vm.addr(FILLER_PK);
        usdc.mint(lpOwner, 100_000_000e6);
        asset.mint(lpOwner, 100_000e18);
        (uint160 venueSqrt,,,) = manager.getSlot0(venue.toId());
        if (venueSqrt == 0) manager.initialize(venue, target);
        else if (venueSqrt != target) _reprice(venue, venueSqrt, target);

        PoolModifyLiquidityTest lp = new PoolModifyLiquidityTest(manager);
        usdc.approve(address(lp), type(uint256).max);
        asset.approve(address(lp), type(uint256).max);
        lp.modifyLiquidity(
            venue,
            ModifyLiquidityParams(
                venueTick - 1_020, venueTick + 1_020, int256(vm.envOr("LIQUIDITY", uint256(5e16))), 0
            ),
            ""
        );
    }

    /// @dev A rerun reuses the venue pool for its fee tier, whose price earlier fills have moved (each sale of tETH
    ///      cheapens it). Swap it back to `target`, exact-in with a price limit, so every run starts at the same spread.
    function _reprice(PoolKey memory venue, uint160 current, uint160 target) internal {
        PoolSwapTest swapper = new PoolSwapTest(manager);
        usdc.approve(address(swapper), type(uint256).max);
        asset.approve(address(swapper), type(uint256).max);
        bool zeroForOne = target < current; // selling currency0 lowers the price
        // Far more than the pool holds, so the price limit is what stops the swap.
        swapper.swap(
            venue,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -1e30, sqrtPriceLimitX96: target}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        console.log("venue pool re-priced to its target after earlier fills");
    }

    /* ------------------------------ phase 2 ------------------------------ */

    struct Snapshot {
        uint256 makerUsdc;
        uint256 ownerClaims;
        uint256 ownerUsdc;
        uint256 ownerAsset;
    }

    function fill() public {
        _load();
        string memory json = vm.readFile(_statePath());
        PoolArbFiller filler = PoolArbFiller(payable(json.readAddress(".filler")));
        address maker = json.readAddress(".maker");
        PoolKey memory hookKey = _key(address(hook), LPFeeLibrary.DYNAMIC_FEE_FLAG);

        AsyncOrder memory order = _findOrder(hookKey, maker, json.readUint(".fromBlock"));
        bytes32 id = keccak256(abi.encode(block.chainid, hookKey.toId(), maker, order.zeroForOne, order.salt));
        (uint256 liveIn, uint256 liveOut) = hook.asyncOrderInfo(hookKey.toId(), id);
        require(liveIn != 0, "order is no longer open");
        order.amountIn = liveIn;

        Snapshot memory before = _snapshot(maker);
        uint256 profit = _execute(filler, order, liveOut);

        (uint256 leftIn,) = hook.asyncOrderInfo(hookKey.toId(), id);
        require(leftIn == 0, "order still open after flash fill");
        _check(maker, before, profit);
    }

    function _snapshot(address maker) internal view returns (Snapshot memory s) {
        address owner = vm.addr(FILLER_PK);
        s.makerUsdc = usdc.balanceOf(maker);
        s.ownerClaims = manager.balanceOf(owner, uint256(uint160(address(usdc))));
        s.ownerUsdc = usdc.balanceOf(owner);
        s.ownerAsset = asset.balanceOf(owner);
    }

    /// @dev Account 0 fills, then withdraws the filler's USDC claims (its profit).
    function _execute(PoolArbFiller filler, AsyncOrder memory order, uint256 liveOut)
        internal
        returns (uint256 profit)
    {
        uint256 usdcId = uint256(uint160(address(usdc)));
        vm.startBroadcast(FILLER_PK);
        // 1% headroom over the live minimum covers the pool fee and any Dutch auction premium.
        uint24 venueFee = uint24(vm.parseJsonUint(vm.readFile(_statePath()), ".venueFee"));
        filler.fill{value: filler.ethNeeded(1)}(order, liveOut * 101 / 100, abi.encode(_key(address(0), venueFee)));
        profit = manager.balanceOf(address(filler), usdcId);
        uint256[] memory ids = new uint256[](1);
        uint256[] memory amounts = new uint256[](1);
        ids[0] = usdcId;
        amounts[0] = profit;
        filler.withdraw(0, ids, amounts);
        vm.stopBroadcast();
    }

    function _check(address maker, Snapshot memory before, uint256 profit) internal view {
        Snapshot memory afterFill = _snapshot(maker);
        require(profit > 0, "no profit");
        require(afterFill.ownerClaims - before.ownerClaims == profit, "profit not withdrawn");
        require(
            afterFill.ownerUsdc == before.ownerUsdc && afterFill.ownerAsset == before.ownerAsset,
            "owner spent its own tokens"
        );
        console.log("Order filled with no filler capital.");
        console.log("  maker received USDC (wei):       ", afterFill.makerUsdc - before.makerUsdc);
        console.log("  filler profit, USDC claims (wei):", profit);
    }

    /// @dev Rebuild the maker's latest order from its `AsyncOrderCreated` log (topics: sig, poolId, orderId, owner).
    function _findOrder(PoolKey memory key, address maker, uint256 fromBlock) internal returns (AsyncOrder memory) {
        bytes32[] memory filter = new bytes32[](2);
        filter[0] = AsyncFiller.AsyncOrderCreated.selector;
        filter[1] = PoolId.unwrap(key.toId());
        Vm.EthGetLogs[] memory logs = vm.eth_getLogs(fromBlock, block.number, address(hook), filter);
        for (uint256 i = logs.length; i > 0; --i) {
            Vm.EthGetLogs memory l = logs[i - 1];
            if (l.topics[3] != bytes32(uint256(uint160(maker)))) continue;
            (bool zeroForOne, uint256 amountIn, uint256 amountOutMin, bytes32 salt) =
                abi.decode(l.data, (bool, uint256, uint256, bytes32));
            return AsyncOrder(key, maker, zeroForOne, amountIn, amountOutMin, PRIORITY_FEE, 0, salt);
        }
        revert("maker's order not found in logs");
    }

    /// @dev USDC base units per 1 tETH at `sqrtPriceX96` (v4 prices currency1 in currency0).
    function _logPrice(string memory label, uint160 sqrtPriceX96) internal view {
        uint256 q = 1 << 96;
        uint256 price = usdcIs0
            ? FullMath.mulDiv(FullMath.mulDiv(1e18, q, sqrtPriceX96), q, sqrtPriceX96)
            : FullMath.mulDiv(FullMath.mulDiv(1e18, sqrtPriceX96, q), sqrtPriceX96, q);
        console.log(label, price);
    }

    function _key(address hooks, uint24 fee) internal view returns (PoolKey memory) {
        return PoolKey(
            Currency.wrap(usdcIs0 ? address(usdc) : address(asset)),
            Currency.wrap(usdcIs0 ? address(asset) : address(usdc)),
            fee,
            TICK_SPACING,
            IHooks(hooks)
        );
    }
}
