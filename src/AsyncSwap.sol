// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager, SwapParams} from "v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {TransientStateLibrary} from "v4-core/libraries/TransientStateLibrary.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary, toBeforeSwapDelta} from "v4-core/types/BeforeSwapDelta.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Book} from "./Book.sol";
import {IFiller} from "./IFiller.sol";

/// @notice A resting order: a buy deposits `amount` of quote, a sell deposits `amount` of base. The terms never change.
struct Order {
    address owner;
    Currency base;
    Currency quote;
    bool isBuy;
    uint128 amount;
    uint256 price; // quote units per base unit, times 1e30, for both sides
    bool receiveClaims; // pay the owner in PoolManager claims instead of tokens
    uint32 index; // place in the queue at this price, so no two orders share an id
}

/// @notice Which side of a trade moves as Uniswap v4 PoolManager ERC-6909 claims instead of tokens or ETH. Claims are
///         cheaper to move, and moving them calls nobody. To pay with them, approve AsyncSwap on the PoolManager.
enum Claims {
    None,
    Pay,
    Receive,
    Both
}

/// @title AsyncSwap
/// @notice A peer-to-peer order book. A new order trades with the best opposite orders first, and what is left waits in
///         the book. Filling a whole price level costs the same for one order as for thousands. Makers collect what they
///         sold with `claim`, which anyone can call for them. Deposits are held as Uniswap v4 PoolManager claims.
///
///         It is also a v4 hook: a swap in one of its pools with `hookData = abi.encode(owner, base, price, receiveClaims)`
///         becomes an order instead of trading. A swap without hook data trades against the pool's liquidity as usual.
///
/// @dev The zero address is ETH, as in Uniswap v4: send it with the call. This contract keeps none of it. Tokens that take
///      a fee on transfer can't be deposited. Amounts round by one unit of the token, in the book's favor. (base, quote)
///      and (quote, base) are separate books.
contract AsyncSwap is IUnlockCallback {
    using Book for Book.Side;
    using SafeERC20 for IERC20;
    using TransientStateLibrary for IPoolManager;

    /// @notice Fee on what each side receives: 0.02%, rounded up.
    uint256 public constant FEE_BPS = 2;
    /// @dev PoolManager deltas are int128.
    uint256 private constant MAX_AMOUNT = uint128(type(int128).max);

    IPoolManager public immutable poolManager;
    address public immutable feeRecipient;

    mapping(Currency base => mapping(Currency quote => mapping(bool isBuy => Book.Side))) private _books;
    /// @dev Zero for an order that is closed, otherwise one more than the proceeds already claimed, before fees.
    mapping(bytes32 id => uint256) private _claimed;
    /// @notice Fees waiting for `collect`.
    mapping(Currency => uint256) public fees;

    event OrderPlaced(bytes32 indexed id, address indexed owner, Order order);
    event OrderCancelled(bytes32 indexed id, uint256 amount);
    /// @notice `proceeds` is before the fee.
    event OrderClaimed(bytes32 indexed id, uint256 proceeds);
    /// @notice The front `amount` of the queue of `isBuy` orders at `price` was sold to `taker` for `paid`.
    event LevelFilled(
        Currency indexed base,
        Currency indexed quote,
        address indexed taker,
        bool isBuy,
        uint256 price,
        uint256 amount,
        uint256 paid
    );

    error ZeroAmount();
    error AmountTooLarge();
    error ZeroAddress();
    error WrongValue();
    error RefundFailed();
    error ExactInputOnly();
    error WrongBase();
    error OrderClosed();
    error NotOrderOwner();
    error NotPoolManager();

    constructor(IPoolManager _poolManager, address _feeRecipient) {
        if (_feeRecipient == address(0)) revert ZeroAddress();
        poolManager = _poolManager;
        feeRecipient = _feeRecipient;
        Hooks.Permissions memory permissions;
        permissions.beforeSwap = true;
        permissions.beforeSwapReturnDelta = true;
        Hooks.validateHookPermissions(IHooks(address(this)), permissions);
    }

    // ------------------------------------------------------------------ makers

    /// @notice Buy or sell `base` for `amount` of what you deposit: quote for a buy, base for a sell. Trades at once with
    ///         every opposite order at `price` or better, at their prices; the rest waits. Needs an approval, or
    ///         `amount` of ETH sent with the call.
    /// @param claims How to pay now, and how the order pays out, for as long as it lasts.
    /// @return order What was left to wait. Its `amount` is zero if everything traded.
    /// @return received What the trade paid out at once, after the fee.
    function place(Currency base, Currency quote, bool isBuy, uint256 amount, uint256 price, Claims claims)
        external
        payable
        returns (Order memory order, uint256 received)
    {
        Settlement memory s = _settlement(base, quote, isBuy, claims);
        if (msg.value != (s.input.isAddressZero() && !s.payClaims ? amount : 0)) revert WrongValue();
        (order, received) = _place(msg.sender, base, quote, isBuy, amount, price, s.receiveClaims);
        (s.paid, s.received) = (amount, received);
        _run(s);
    }

    /// @notice Pay an order's owner for what has sold since the last claim. Anyone can call it.
    function claim(Order calldata order) external {
        _claim(order, _sold(order), false);
    }

    /// @notice Take back what has not sold, and claim what has. Owner only.
    function cancel(Order calldata order) external {
        if (msg.sender != order.owner) revert NotOrderOwner();
        uint256 sold = _sold(order);
        uint256 left = order.amount - sold;
        if (left != 0) {
            _books[order.base][order.quote][order.isBuy].remove(
                Book.toSlot(order.isBuy, order.price), order.index, uint128(left)
            );
        }
        emit OrderCancelled(orderId(order), left);
        _claim(order, sold, true);
        _pay(order.owner, order.isBuy ? order.quote : order.base, left, order.receiveClaims);
    }

    // ----------------------------------------------------------------- fillers

    /// @notice Trade with the orders waiting in the book, best price first, and leave nothing in it.
    /// @param isBuy    True to buy base with quote from the sell orders, false to sell base to the buy orders.
    /// @param amountIn The most to pay. Only what trades is taken. To pay in ETH, send exactly this much, and what does
    ///                 not trade comes back. With `data`, send none: see `IFiller`.
    /// @param limit    The worst price to accept, per level.
    /// @param claims   How to pay and be paid.
    /// @param data     If not empty, the caller gets the output first and `IFiller.onFill` runs before the input is
    ///                 pulled: it can sell the output anywhere to raise the payment.
    /// @return paid     Input paid, from the caller's approval to this contract.
    /// @return received Output received, after the fee.
    function fill(
        Currency base,
        Currency quote,
        bool isBuy,
        uint256 amountIn,
        uint256 limit,
        Claims claims,
        bytes calldata data
    ) external payable returns (uint256 paid, uint256 received) {
        Settlement memory s = _settlement(base, quote, isBuy, claims);
        s.data = data;
        if (msg.value != (s.input.isAddressZero() && !s.payClaims && data.length == 0 ? amountIn : 0)) {
            revert WrongValue();
        }
        (paid, received) = _match(msg.sender, base, quote, isBuy, Math.min(amountIn, MAX_AMOUNT), limit);
        (s.paid, s.received) = (paid, received);
        if (paid != 0) _run(s);
        if (msg.value > paid) {
            (bool ok,) = msg.sender.call{value: msg.value - paid}("");
            if (!ok) revert RefundFailed();
        }
    }

    // ------------------------------------------------------------------ claims

    /// @notice Turn your PoolManager claims into the token or ETH they stand for. Needs the same approval as paying.
    function redeem(Currency currency, uint256 amount) external {
        poolManager.transferFrom(msg.sender, address(this), currency.toId(), amount);
        _pay(msg.sender, currency, amount, false);
    }

    // -------------------------------------------------------------------- fees

    /// @notice Send a token's fees to `feeRecipient`. Anyone can call it.
    function collect(Currency currency) external {
        uint256 amount = fees[currency];
        delete fees[currency];
        _pay(feeRecipient, currency, amount, false);
    }

    // ------------------------------------------------------------- Uniswap hook

    /// @notice Turns an exact-input swap carrying hook data into an order for the owner named in it.
    function beforeSwap(address, PoolKey calldata key, SwapParams calldata params, bytes calldata hookData)
        external
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        if (hookData.length == 0) return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        if (params.amountSpecified >= 0) revert ExactInputOnly();

        uint256 amount = uint256(-params.amountSpecified);
        (address owner, Currency base, uint256 price, bool receiveClaims) =
            abi.decode(hookData, (address, Currency, uint256, bool));
        (Currency input, Currency output) =
            params.zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        if (!(base == input) && !(base == output)) revert WrongBase();
        bool isBuy = base == output;
        (, uint256 received) = _place(owner, base, isBuy ? input : output, isBuy, amount, price, receiveClaims);

        // Take the whole input, so nothing reaches the pool. The swapper owes it to the PoolManager.
        poolManager.mint(address(this), input.toId(), amount);
        _pay(owner, output, received, receiveClaims);
        return (IHooks.beforeSwap.selector, toBeforeSwapDelta(int128(uint128(amount)), 0), 0);
    }

    // ------------------------------------------------------------------- views

    function orderId(Order memory order) public pure returns (bytes32) {
        return keccak256(abi.encode(order));
    }

    /// @notice What is left of an order, and the proceeds waiting to be claimed, after the fee.
    function status(Order calldata order) external view returns (uint256 left, uint256 claimable) {
        uint256 sold = _sold(order);
        uint256 proceeds = _convert(!order.isBuy, sold, order.price, Math.Rounding.Floor);
        return (order.amount - sold, _afterFee(proceeds) - _afterFee(_claimed[orderId(order)] - 1));
    }

    /// @notice The best price among `isBuy` orders and how much waits there. Zeros if there are none.
    function best(Currency base, Currency quote, bool isBuy) external view returns (uint256 price, uint256 amount) {
        (bool found, uint32 slot) = _books[base][quote][isBuy].best();
        if (!found) return (0, 0);
        price = Book.toPrice(isBuy, slot);
        amount = depth(base, quote, isBuy, price);
    }

    /// @notice How much waits at one price.
    function depth(Currency base, Currency quote, bool isBuy, uint256 price) public view returns (uint256) {
        Book.Level storage level = _books[base][quote][isBuy].levels[Book.toSlot(isBuy, price)];
        return level.total - level.sold;
    }

    // ---------------------------------------------------------------- internals

    function _place(
        address owner,
        Currency base,
        Currency quote,
        bool isBuy,
        uint256 amount,
        uint256 price,
        bool receiveClaims
    ) private returns (Order memory order, uint256 received) {
        if (amount == 0) revert ZeroAmount();
        if (owner == address(0)) revert ZeroAddress();
        uint32 slot = Book.toSlot(isBuy, price);
        if (Math.max(amount, _convert(!isBuy, amount, price, Math.Rounding.Ceil)) > MAX_AMOUNT) {
            revert AmountTooLarge();
        }

        uint256 paid;
        (paid, received) = _match(owner, base, quote, isBuy, amount, price);
        order = Order(owner, base, quote, isBuy, uint128(amount - paid), price, receiveClaims, 0);
        if (order.amount == 0) return (order, received);
        order.index = _books[base][quote][isBuy].push(slot, order.amount);
        bytes32 id = orderId(order);
        _claimed[id] = 1;
        emit OrderPlaced(id, owner, order);
    }

    /// @dev Each level fills at its own price. Payments round up here and proceeds round down in `_claim`, so the orders
    ///      of a level are never owed more than was paid for them.
    function _match(address taker, Currency base, Currency quote, bool isBuy, uint256 budget, uint256 limit)
        private
        returns (uint256 paid, uint256 received)
    {
        Book.Side storage side = _books[base][quote][!isBuy];
        while (true) {
            (bool found, uint32 slot) = side.best();
            if (!found) break;
            uint256 price = Book.toPrice(!isBuy, slot);
            if (isBuy ? price > limit : price < limit) break;
            uint256 amount = _convert(!isBuy, budget - paid, price, Math.Rounding.Floor);
            if (amount == 0) break;
            amount = side.take(slot, amount);
            uint256 cost = _convert(isBuy, amount, price, Math.Rounding.Ceil);
            paid += cost;
            received += amount;
            emit LevelFilled(base, quote, taker, !isBuy, price, amount, cost);
        }
        uint256 gross = received;
        received = _afterFee(gross);
        fees[isBuy ? base : quote] += gross - received;
    }

    /// @dev Reverts for an order that is closed or was never placed.
    function _sold(Order calldata order) private view returns (uint256) {
        if (_claimed[orderId(order)] == 0) revert OrderClosed();
        return _books[order.base][order.quote][order.isBuy].soldOf(
            Book.toSlot(order.isBuy, order.price), order.index, order.amount
        );
    }

    /// @dev Works from the order's totals, so claiming in many parts pays the same as claiming once.
    function _claim(Order calldata order, uint256 sold, bool close) private {
        bytes32 id = orderId(order);
        uint256 proceeds = _convert(!order.isBuy, sold, order.price, Math.Rounding.Floor);
        uint256 before = _claimed[id] - 1;
        _claimed[id] = close || sold == order.amount ? 0 : proceeds + 1;
        if (proceeds == before) return;
        uint256 payout = _afterFee(proceeds) - _afterFee(before);
        Currency output = order.isBuy ? order.base : order.quote;
        fees[output] += proceeds - before - payout;
        emit OrderClaimed(id, proceeds - before);
        _pay(order.owner, output, payout, order.receiveClaims);
    }

    /// @dev Base to quote, or quote to base, at `price`.
    function _convert(bool fromBase, uint256 amount, uint256 price, Math.Rounding rounding)
        private
        pure
        returns (uint256)
    {
        return fromBase
            ? Math.mulDiv(amount, price, Book.PRICE_SCALE, rounding)
            : Math.mulDiv(amount, Book.PRICE_SCALE, price, rounding);
    }

    function _afterFee(uint256 amount) private pure returns (uint256) {
        return amount - Math.ceilDiv(amount * FEE_BPS, 10_000);
    }

    // -------------------------------------------------------------- settlement

    /// @dev `account` receives `received` of `output` and then pays `paid` of `input`.
    struct Settlement {
        address account;
        Currency input;
        uint256 paid;
        bool payClaims;
        Currency output;
        uint256 received;
        bool receiveClaims;
        bytes data;
    }

    /// @dev The caller's side of a trade, before the amounts are known.
    function _settlement(Currency base, Currency quote, bool isBuy, Claims claims)
        private
        view
        returns (Settlement memory s)
    {
        s.account = msg.sender;
        (s.input, s.output) = isBuy ? (quote, base) : (base, quote);
        s.payClaims = claims == Claims.Pay || claims == Claims.Both;
        s.receiveClaims = claims == Claims.Receive || claims == Claims.Both;
    }

    function _pay(address to, Currency currency, uint256 amount, bool asClaims) private {
        if (amount != 0) _run(Settlement(to, currency, 0, false, currency, amount, asClaims, ""));
    }

    /// @dev Claims alone move without an unlock. Inside someone else's unlock (a filler's callback, or a hooked swap) the
    ///      work runs directly: it leaves this contract owing nothing, or the outer unlock reverts.
    function _run(Settlement memory s) private {
        bool onlyClaims = (s.paid == 0 || s.payClaims) && (s.received == 0 || s.receiveClaims) && s.data.length == 0;
        if (onlyClaims || poolManager.isUnlocked()) _settle(s);
        else poolManager.unlock(abi.encode(s));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        _settle(abi.decode(data, (Settlement)));
        return "";
    }

    function _settle(Settlement memory s) private {
        if (s.received != 0 && s.receiveClaims) {
            poolManager.transfer(s.account, s.output.toId(), s.received);
        } else if (s.received != 0) {
            poolManager.burn(address(this), s.output.toId(), s.received);
            poolManager.take(s.output, s.account, s.received);
        }
        if (s.data.length != 0) IFiller(s.account).onFill(s.input, s.output, s.paid, s.received, s.data);
        if (s.paid != 0 && s.payClaims) {
            // `account` is the caller of `place` or `fill`, so nobody can spend another's approval.
            poolManager.transferFrom(s.account, address(this), s.input.toId(), s.paid);
        } else if (s.paid != 0) {
            // Anything short of `paid` leaves this contract in debt to the PoolManager, which reverts.
            if (!s.input.isAddressZero()) {
                poolManager.sync(s.input);
                IERC20(Currency.unwrap(s.input)).safeTransferFrom(s.account, address(poolManager), s.paid);
                poolManager.settle();
            } else if (s.data.length == 0) {
                poolManager.sync(s.input);
                poolManager.settle{value: s.paid}(); // the caller's `msg.value`
            }
            poolManager.mint(address(this), s.input.toId(), s.paid);
        }
    }
}
