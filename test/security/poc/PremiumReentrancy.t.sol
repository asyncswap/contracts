// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {ISignatureTransfer} from "@async-swap/interfaces/ISignatureTransfer.sol";
import {IAsyncSwapFlashFiller} from "@async-swap/interfaces/IAsyncSwapFlashFiller.sol";
import {IAsyncSwapCallback} from "@async-swap/interfaces/IAsyncSwapCallback.sol";
import {Permit2Bytecode} from "../../utils/Permit2Bytecode.sol";
import {AsyncSwap} from "@async-swap/AsyncSwap.sol";
import {AsyncFiller} from "@async-swap/libraries/AsyncFiller.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {Router} from "@async-swap/Router.sol";
import {MockERC20} from "../../utils/MockERC20.sol";
import {Test, Vm} from "forge-std/Test.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {PoolIdLibrary, PoolKey} from "v4-core/types/PoolKey.sol";

/// @notice Pre-audit C-01 (Georgi Trachev, 2026-12-05, reviewed at b7ab5daf): a maker repriced its own native-ETH
///         output order from inside the Dutch-auction premium payment of a `fillOrderInCallback` fill, and the hook
///         then burned the inflated minimum from the ERC-6909 ETH claims every ETH order shares. Fixed in #113: the
///         native premium is paid as claims (no maker code runs), the hook settles before any premium, and it burns
///         exactly what the Router was paid (`MultiAsset.FillAmountMismatch`). This is the auditor's PoC with its
///         assertions inverted: the attack must leave the hook solvent and the attacker no richer.
contract PremiumReentrancyAttacker is IAsyncSwapFlashFiller {
    IPoolManager immutable manager;
    Router immutable router;
    AsyncSwap immutable hook;
    MockERC20 immutable usdc;
    MockERC20 immutable token;

    AsyncOrder bOrder; // the order the attacker tries to reprice mid-fill
    uint256 repriceTo;
    uint256 needEth; // ETH claims to mint to pay B's owed + premium
    uint256 owedUsdcA; // USDC claims to mint to pay the outer order A's owed output
    uint256 maxB;
    bool armed;
    bool done;
    bool noReprice; // control: behave identically but skip the mid-fill reprice
    bool public repriced; // the reentrant reprice actually ran

    constructor(IPoolManager _m, Router _r, AsyncSwap _h, MockERC20 _u, MockERC20 _t) {
        manager = _m;
        router = _r;
        hook = _h;
        usdc = _u;
        token = _t;
    }

    function approveRouter() external {
        usdc.approve(address(router), type(uint256).max);
        token.approve(address(router), type(uint256).max);
    }

    function setExec(PoolId id) external {
        hook.setExecutor(id, address(router), true);
    }

    function setNoReprice(bool v) external {
        noReprice = v;
    }

    function doSwap(AsyncOrder calldata o, bytes calldata ud, uint256 value) external {
        router.swap{value: value}(o, ud);
    }

    function doStartAuction(AsyncOrder calldata o, uint256 start, uint32 dur) external {
        hook.startAuction(o, start, dur);
    }

    function attack(
        AsyncOrder calldata A,
        AsyncOrder calldata B,
        uint256 maxA,
        uint256 _maxB,
        uint256 _repriceTo,
        uint256 _needEth,
        uint256 _owedUsdcA
    ) external {
        bOrder = B;
        maxB = _maxB;
        repriceTo = _repriceTo;
        needEth = _needEth;
        owedUsdcA = _owedUsdcA;
        armed = true;
        done = false;
        IAsyncSwapCallback(address(router)).fillOrderWithCallback(A, maxA, "");
    }

    /// @dev Outer flash-fill callback (filling A): the window is used to run the inner fill of B.
    function asyncSwapFlashFill(AsyncOrder calldata, uint256, uint256 amountOwedA, bytes calldata) external override {
        require(msg.sender == address(router), "only router");

        manager.settle{value: needEth}();
        manager.mint(address(this), 0, needEth);
        Currency USDC = Currency.wrap(address(usdc));
        manager.sync(USDC);
        usdc.transfer(address(manager), owedUsdcA);
        manager.settle();
        manager.mint(address(this), USDC.toId(), owedUsdcA);

        manager.approve(address(router), 0, type(uint256).max);
        manager.approve(address(router), USDC.toId(), type(uint256).max);

        // The reentrant fill. Before the fix the premium was pushed to us as native ETH -> receive() repriced B.
        IAsyncSwapCallback(address(router)).fillOrderInCallback(bOrder, maxB);
        amountOwedA;
    }

    receive() external payable {
        if (armed && !done && !noReprice) {
            done = true;
            repriced = true;
            hook.updatePrice(bOrder, repriceTo);
        }
    }
}

contract PremiumReentrancyTest is Test {
    using PoolIdLibrary for PoolKey;

    address owner = makeAddr("deployer");
    address victim1 = makeAddr("victim1");
    address victim2 = makeAddr("victim2");

    IPoolManager manager;
    AsyncSwap hook;
    Router router;
    MockERC20 usdc;
    MockERC20 token;
    PremiumReentrancyAttacker atk;

    Currency constant ETH = Currency.wrap(address(0));
    Currency USDC;
    Currency TOKEN;
    PoolKey ethUsdc;
    PoolKey tokenUsdc;
    PoolKey ethToken;

    mapping(address => bytes32) internal victimId;

    function setUp() public {
        manager = new PoolManager(owner);
        usdc = new MockERC20("USD Coin", "USDC", 18);
        token = new MockERC20("Token", "TKN", 18);
        USDC = Currency.wrap(address(usdc));
        TOKEN = Currency.wrap(address(token));
        vm.mockCall(address(usdc), abi.encodeWithSignature("decimals()"), abi.encode(uint8(6)));

        address hookAddress = address(
            uint160(
                Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
                    | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG
            )
        );
        router = new Router(manager, AsyncSwap(payable(hookAddress)), ISignatureTransfer(Permit2Bytecode.PERMIT2), 0);
        deployCodeTo(
            "AsyncSwap.sol",
            abi.encode(manager, USDC, address(this), address(router), uint256(0), type(uint8).max),
            hookAddress
        );
        hook = AsyncSwap(payable(hookAddress));

        ethUsdc = _key(ETH, USDC);
        tokenUsdc = _key(TOKEN, USDC);
        ethToken = _key(ETH, TOKEN);
        manager.initialize(ethUsdc, 2 ** 96);
        manager.initialize(tokenUsdc, 2 ** 96);
        manager.initialize(ethToken, 2 ** 96);

        // Victims escrow 50 ETH each on the ETH/TOKEN pool (sell ETH for TOKEN). Shared hook ETH claims = 100 ETH.
        address[2] memory victims = [victim1, victim2];
        for (uint256 i; i < 2; ++i) {
            vm.deal(victims[i], 100 ether);
            token.mint(victims[i], 1_000_000 ether);
            vm.startPrank(victims[i]);
            token.approve(address(router), type(uint256).max);
            hook.setExecutor(ethToken.toId(), address(router), true);
            vm.stopPrank();
            AsyncOrder memory vo = _place(victims[i], ethToken, ETH, 50 ether, 1 ether);
            victimId[victims[i]] = keccak256(abi.encode(block.chainid, vo.key.toId(), vo.owner, vo.zeroForOne, vo.salt));
        }

        atk = new PremiumReentrancyAttacker(manager, router, hook, usdc, token);
        vm.deal(address(atk), 10 ether);
        usdc.mint(address(atk), 1_000_000 ether);
        token.mint(address(atk), 1_000_000 ether);
        atk.approveRouter();
        atk.setExec(ethUsdc.toId());
        atk.setExec(tokenUsdc.toId());
    }

    function test_auctionPremiumReentrancy_cannotDrainSharedEscrow() public {
        assertEq(manager.balanceOf(address(hook), 0), 100 ether, "initial hook ETH escrow");

        // B: attacker buys ETH with 10 USDC, floor 0.001 ETH, with a live auction premium of ~0.001 ETH.
        AsyncOrder memory B = _placeFor(address(atk), ethUsdc, USDC, 10 ether, 0.001 ether);
        vm.prank(address(atk));
        atk.doStartAuction(B, 0.002 ether, 100);
        // A: a throwaway outer order so we are inside a flash-fill window.
        AsyncOrder memory A = _placeFor(address(atk), tokenUsdc, TOKEN, 1 ether, 1 ether);

        uint256 X = 0.001 ether;
        uint256 P = 0.001 ether;
        uint256 atkEthBefore = manager.balanceOf(address(atk), 0);

        vm.prank(address(atk));
        try atk.attack(A, B, type(uint256).max, X + P, 50 ether, X + P, 1 ether) {} catch {}

        uint256 hookEth = manager.balanceOf(address(hook), 0);
        uint256 atkEth = manager.balanceOf(address(atk), 0);
        emit log_named_decimal_uint("hook ETH escrow after attack", hookEth, 18);
        emit log_named_decimal_uint("attacker ETH claims after attack", atkEth, 18);

        assertFalse(atk.repriced(), "no maker code ran during the premium payment");
        assertLt(atkEth - atkEthBefore, 0.01 ether, "attacker gained no victim funds");
        assertGe(hookEth, 100 ether, "hook still backs the 100 ETH of open victim orders");
        assertEq(_liveVictim(victim1), 50 ether, "victim1 order still open");
        assertEq(_liveVictim(victim2), 50 ether, "victim2 order still open");
    }

    /// @notice Control: the same flow without the mid-fill reprice. The hook stays solvent either way.
    function test_control_sameFlowNoReprice_staysSolvent() public {
        atk.setNoReprice(true);
        AsyncOrder memory B = _placeFor(address(atk), ethUsdc, USDC, 10 ether, 0.001 ether);
        vm.prank(address(atk));
        atk.doStartAuction(B, 0.002 ether, 100);
        AsyncOrder memory A = _placeFor(address(atk), tokenUsdc, TOKEN, 1 ether, 1 ether);

        uint256 X = 0.001 ether;
        uint256 P = 0.001 ether;
        vm.prank(address(atk));
        atk.attack(A, B, type(uint256).max, X + P, 50 ether, X + P, 1 ether);

        assertLt(manager.balanceOf(address(atk), 0), 0.01 ether, "attacker gained no victim funds");
        assertGe(manager.balanceOf(address(hook), 0), 100 ether, "hook stays solvent");
    }

    /* ---------------------------------------------------------------------------------------------- helpers */

    function _key(Currency a, Currency b) internal view returns (PoolKey memory) {
        (Currency c0, Currency c1) = Currency.unwrap(a) < Currency.unwrap(b) ? (a, b) : (b, a);
        return PoolKey({currency0: c0, currency1: c1, fee: LPFeeLibrary.DYNAMIC_FEE_FLAG, tickSpacing: 1, hooks: hook});
    }

    function _place(address maker, PoolKey memory key, Currency input, uint256 amountIn, uint256 amountOutMin)
        internal
        returns (AsyncOrder memory order)
    {
        order = _order(maker, key, input, amountIn, amountOutMin);
        bytes memory userData = abi.encode(
            AsyncSwap.UserParams({user: maker, executor: address(router), amountOutMin: amountOutMin, priorityFee: 0})
        );
        vm.recordLogs();
        vm.prank(maker);
        router.swap{value: input.isAddressZero() ? amountIn : 0}(order, userData);
        order.salt = _saltFromLogs();
    }

    function _placeFor(address maker, PoolKey memory key, Currency input, uint256 amountIn, uint256 amountOutMin)
        internal
        returns (AsyncOrder memory order)
    {
        order = _order(maker, key, input, amountIn, amountOutMin);
        bytes memory userData = abi.encode(
            AsyncSwap.UserParams({user: maker, executor: address(router), amountOutMin: amountOutMin, priorityFee: 0})
        );
        vm.recordLogs();
        vm.prank(maker);
        atk.doSwap(order, userData, input.isAddressZero() ? amountIn : 0);
        order.salt = _saltFromLogs();
    }

    function _order(address maker, PoolKey memory key, Currency input, uint256 amountIn, uint256 amountOutMin)
        internal
        pure
        returns (AsyncOrder memory)
    {
        return AsyncOrder({
            key: key,
            owner: maker,
            zeroForOne: input == key.currency0,
            amountIn: amountIn,
            amountOutMin: amountOutMin,
            priorityFee: 0,
            sqrtPrice: 2 ** 96,
            salt: bytes32(0)
        });
    }

    function _saltFromLogs() internal returns (bytes32 salt) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == AsyncFiller.AsyncOrderCreated.selector) {
                (,,, salt) = abi.decode(logs[i].data, (bool, uint256, uint256, bytes32));
            }
        }
        require(salt != bytes32(0), "no order");
    }

    function _liveVictim(address v) internal view returns (uint256 amountIn) {
        (amountIn,) = hook.asyncOrderInfo(ethToken.toId(), victimId[v]);
    }
}
