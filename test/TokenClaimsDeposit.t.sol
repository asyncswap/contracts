// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {SetupHook} from "./SetupHook.t.sol";
import {MockERC20} from "./utils/MockERC20.sol";
import {AsyncSwap} from "@async-swap/AsyncSwap.sol";
import {TokenClaims} from "@async-swap/TokenClaims.sol";
import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {Currency} from "v4-core/types/Currency.sol";

contract FeeOnTransferERC20 is MockERC20 {
    constructor() MockERC20("Fee", "FEE", 18) {}

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        balanceOf[to] -= amount / 100;
        return true;
    }
}

contract ReenteringERC20 is MockERC20 {
    TokenClaims public target;
    bytes4 public reentryError;

    constructor() MockERC20("Reenter", "RE", 18) {}

    function setTarget(TokenClaims claims) external {
        target = claims;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        try target.deposit(Currency.wrap(address(this)), from, amount) {}
        catch (bytes memory reason) {
            reentryError = bytes4(reason);
        }
        return super.transferFrom(from, to, amount);
    }
}

contract TokenClaimsDepositTest is SetupHook {
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    TokenClaims claims;

    event ClaimsDeposited(address indexed payer, address indexed recipient, Currency indexed currency, uint256 amount);

    function setUp() public override {
        super.setUp();
        topUp(alice, 100 ether);
        claims = new TokenClaims(manager);
    }

    function _deposit(address user, uint256 amount) internal {
        vm.startPrank(user);
        token0.approve(address(claims), amount);
        claims.deposit(currency0, user, amount);
        vm.stopPrank();
    }

    function testFuzz_depositCreditsExactClaims(uint256 amount) public {
        amount = bound(amount, 1, 100 ether);
        uint256 managerBefore = token0.balanceOf(address(manager));
        vm.startPrank(alice);
        token0.approve(address(claims), amount);
        vm.expectEmit(address(claims));
        emit ClaimsDeposited(alice, alice, currency0, amount);
        claims.deposit(currency0, alice, amount);
        vm.stopPrank();
        assertEq(manager.balanceOf(alice, currency0.toId()), amount);
        assertEq(token0.balanceOf(alice), 100 ether - amount);
        assertEq(token0.balanceOf(address(manager)), managerBefore + amount);
        assertEq(token0.balanceOf(address(claims)), 0);
        assertEq(manager.balanceOf(address(claims), currency0.toId()), 0);
        assertEq(token0.allowance(alice, address(claims)), 0);
    }

    function test_depositNativeForAnotherRecipient() public {
        vm.deal(alice, 3 ether);
        vm.prank(alice);
        claims.deposit{value: 2 ether}(Currency.wrap(address(0)), bob, 2 ether);
        assertEq(manager.balanceOf(bob, 0), 2 ether);
        assertEq(manager.balanceOf(alice, 0), 0);
        assertEq(alice.balance, 1 ether);
        assertEq(address(claims).balance, 0);
    }

    function test_depositTradeFromClaimsAndWithdrawRest() public {
        _deposit(alice, 10 ether);
        Currency[] memory currencies = new Currency[](1);
        currencies[0] = currency0;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 4 ether;
        uint256 walletBefore = token0.balanceOf(alice);

        vm.startPrank(alice);
        manager.approve(address(router), currency0.toId(), 4 ether);
        router.withdrawClaims(currencies, amounts);
        token0.approve(address(router), 4 ether);
        router.swap(
            AsyncOrder(key, alice, true, 4 ether, 4 ether, 0, 2 ** 96, 0),
            abi.encode(AsyncSwap.UserParams(alice, address(router), 4 ether, 0))
        );
        vm.stopPrank();
        assertEq(token0.balanceOf(alice), walletBefore, "order paid from claims");
        assertEq(manager.balanceOf(alice, currency0.toId()), 6 ether);
        assertEq(manager.balanceOf(address(hook), currency0.toId()), 4 ether);

        amounts[0] = 6 ether;
        vm.startPrank(alice);
        manager.approve(address(router), currency0.toId(), 6 ether);
        router.withdrawClaims(currencies, amounts);
        vm.stopPrank();
        assertEq(token0.balanceOf(alice), walletBefore + 6 ether);
        assertEq(manager.balanceOf(alice, currency0.toId()), 0);
    }

    function testFuzz_depositThenRedeemReturnsTheSameAmount(uint256 amount) public {
        amount = bound(amount, 1, 100 ether);
        _deposit(alice, amount);
        vm.startPrank(alice);
        manager.approve(address(claims), currency0.toId(), amount);
        claims.redeem(currency0, alice, amount);
        vm.stopPrank();
        assertEq(token0.balanceOf(alice), 100 ether);
        assertEq(manager.balanceOf(alice, currency0.toId()), 0);
        assertEq(manager.allowance(alice, address(claims), currency0.toId()), 0);
    }

    function test_redeemNativeToAnotherRecipient() public {
        Currency native = Currency.wrap(address(0));
        vm.deal(alice, 2 ether);
        vm.startPrank(alice);
        claims.deposit{value: 2 ether}(native, alice, 2 ether);
        manager.approve(address(claims), 0, 2 ether);
        claims.redeem(native, bob, 2 ether);
        vm.stopPrank();
        assertEq(bob.balance, 2 ether);
        assertEq(manager.balanceOf(alice, 0), 0);
    }

    function test_approvalOnlySpendsForItsOwner() public {
        vm.prank(alice);
        token0.approve(address(claims), type(uint256).max);
        vm.prank(bob);
        vm.expectRevert();
        claims.deposit(currency0, bob, 1 ether);
        assertEq(token0.balanceOf(alice), 100 ether);
    }

    function test_revertWhen_depositIsInvalid() public {
        vm.deal(alice, 3 ether);
        vm.startPrank(alice);
        token0.approve(address(claims), type(uint256).max);
        vm.expectRevert(TokenClaims.InvalidDeposit.selector);
        claims.deposit(currency0, alice, 0);
        vm.expectRevert(TokenClaims.InvalidDeposit.selector);
        claims.deposit(currency0, address(0), 1);
        vm.expectRevert(TokenClaims.InvalidDeposit.selector);
        claims.deposit{value: 1}(currency0, alice, 1);
        vm.expectRevert(TokenClaims.InvalidDeposit.selector);
        claims.deposit{value: 1 ether}(Currency.wrap(address(0)), alice, 2 ether);
        vm.expectRevert(TokenClaims.InvalidDeposit.selector);
        claims.deposit{value: 2 ether}(Currency.wrap(address(0)), alice, 1 ether);
        vm.stopPrank();
    }

    function test_revertWhen_callbackIsNotFromPoolManager() public {
        vm.prank(alice);
        token0.approve(address(claims), type(uint256).max);
        vm.prank(bob);
        vm.expectRevert(TokenClaims.OnlyPoolManager.selector);
        claims.unlockCallback(abi.encode(true, alice, currency0, bob, 1 ether));
    }

    function test_revertWhen_tokenDeliversLess() public {
        FeeOnTransferERC20 token = new FeeOnTransferERC20();
        token.mint(alice, 10 ether);
        vm.startPrank(alice);
        token.approve(address(claims), 10 ether);
        vm.expectRevert();
        claims.deposit(Currency.wrap(address(token)), alice, 10 ether);
        vm.stopPrank();
        assertEq(token.balanceOf(alice), 10 ether);
        assertEq(manager.balanceOf(alice, uint160(address(token))), 0);
    }

    function test_reentrantDepositIsRejected() public {
        ReenteringERC20 token = new ReenteringERC20();
        token.setTarget(claims);
        token.mint(alice, 10 ether);
        vm.startPrank(alice);
        token.approve(address(claims), type(uint256).max);
        claims.deposit(Currency.wrap(address(token)), alice, 1 ether);
        vm.stopPrank();
        assertEq(token.reentryError(), TokenClaims.ReentrantCall.selector);
        assertEq(manager.balanceOf(alice, uint160(address(token))), 1 ether);
        assertEq(token.balanceOf(alice), 9 ether);
    }
}
