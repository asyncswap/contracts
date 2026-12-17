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
import {IFiller} from "./IFiller.sol";

/// @notice An offer to sell `amountIn` of `input` for at least `amountOut` of `output`. The terms never change.
struct Order {
    address owner;
    Currency input;
    Currency output;
    uint128 amountIn;
    uint128 amountOut;
    uint256 nonce; // assigned by the contract, so no two orders share an id
}

/// @title AsyncSwap
/// @notice Peer-to-peer limit orders. A maker deposits tokens at a price; anyone can fill all or part of the order at
///         that price; the maker can cancel what is left. Deposits are held as Uniswap v4 PoolManager claims.
///
///         It is also a v4 hook: a swap in one of its pools with `hookData = abi.encode(owner, amountOut)` becomes an
///         order instead of trading. A swap without hook data trades against the pool's liquidity as usual.
///
/// @dev ERC20 only (use WETH for ETH). Tokens that take a fee on transfer can't be deposited.
contract AsyncSwap is IUnlockCallback {
    using SafeERC20 for IERC20;
    using TransientStateLibrary for IPoolManager;

    /// @notice Fee on what each side receives: 0.02%, rounded up.
    uint256 public constant FEE_BPS = 2;

    IPoolManager public immutable poolManager;
    address public immutable feeRecipient;

    /// @notice Input still for sale, by order id. Zero once an order is filled or cancelled.
    mapping(bytes32 id => uint256) public remaining;
    /// @notice Fees waiting for `collect`.
    mapping(Currency => uint256) public fees;
    uint256 public orderCount;

    event OrderPlaced(
        bytes32 indexed id,
        address indexed owner,
        Currency indexed input,
        Currency output,
        uint128 amountIn,
        uint128 amountOut,
        uint256 nonce
    );
    event OrderFilled(bytes32 indexed id, address indexed filler, uint256 amountIn, uint256 amountOut);
    event OrderCancelled(bytes32 indexed id, uint256 amountIn);

    error ZeroAmount();
    error AmountTooLarge();
    error ZeroAddress();
    error NativeNotSupported();
    error ExactInputOnly();
    error OrderClosed();
    error NotOrderOwner();
    error NotPoolManager();

    enum Action {
        Place,
        Fill,
        Cancel,
        Collect
    }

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

    /// @notice Deposit `amountIn` of `input` and offer it for `amountOut` of `output`. Needs an approval to this contract.
    function place(Currency input, Currency output, uint256 amountIn, uint256 amountOut)
        external
        returns (Order memory order)
    {
        order = _open(msg.sender, input, output, amountIn, amountOut);
        _run(Action.Place, abi.encode(msg.sender, input, amountIn));
    }

    /// @notice Take back everything still unfilled. Owner only.
    function cancel(Order calldata order) external {
        if (msg.sender != order.owner) revert NotOrderOwner();
        bytes32 id = orderId(order);
        uint256 amount = remaining[id];
        if (amount == 0) revert OrderClosed();
        delete remaining[id];
        emit OrderCancelled(id, amount);
        _run(Action.Cancel, abi.encode(order.owner, order.input, amount));
    }

    // ----------------------------------------------------------------- fillers

    /// @notice Buy up to `amount` of the order's input at its price. Pays less if less is left, so a race is not a revert.
    /// @param data If not empty, the caller gets the input first and `IFiller.onFill` runs before the output is pulled:
    ///             it can sell the input anywhere, or fill an opposite order, to raise the payment.
    /// @return amountIn  Input bought, before the fee.
    /// @return amountOut Output paid, from the caller's approval to this contract.
    function fill(Order calldata order, uint256 amount, bytes calldata data)
        external
        returns (uint256 amountIn, uint256 amountOut)
    {
        bytes32 id = orderId(order);
        uint256 left = remaining[id];
        if (left == 0) revert OrderClosed();
        amountIn = Math.min(amount, left);
        if (amountIn == 0) revert ZeroAmount();
        // Rounded up, so the maker never gets less than their price.
        amountOut = Math.ceilDiv(amountIn * order.amountOut, order.amountIn);
        remaining[id] = left - amountIn;
        emit OrderFilled(id, msg.sender, amountIn, amountOut);
        _run(Action.Fill, abi.encode(order, msg.sender, amountIn, amountOut, data));
    }

    // -------------------------------------------------------------------- fees

    /// @notice Send a token's fees to `feeRecipient`. Anyone can call it.
    function collect(Currency currency) external {
        uint256 amount = fees[currency];
        delete fees[currency];
        _run(Action.Collect, abi.encode(feeRecipient, currency, amount));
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

        uint256 amountIn = uint256(-params.amountSpecified);
        (address owner, uint256 amountOut) = abi.decode(hookData, (address, uint256));
        (Currency input, Currency output) =
            params.zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        _open(owner, input, output, amountIn, amountOut);

        // Take the whole input, so nothing reaches the pool. The swapper owes it to the PoolManager.
        poolManager.mint(address(this), input.toId(), amountIn);
        return (IHooks.beforeSwap.selector, toBeforeSwapDelta(int128(uint128(amountIn)), 0), 0);
    }

    // ---------------------------------------------------------------- internals

    function orderId(Order memory order) public pure returns (bytes32) {
        return keccak256(abi.encode(order));
    }

    /// @dev PoolManager deltas are int128, so amounts must fit in 127 bits.
    function _open(address owner, Currency input, Currency output, uint256 amountIn, uint256 amountOut)
        private
        returns (Order memory order)
    {
        if (amountIn == 0 || amountOut == 0) revert ZeroAmount();
        if (Math.max(amountIn, amountOut) > uint128(type(int128).max)) revert AmountTooLarge();
        if (owner == address(0)) revert ZeroAddress();
        if (input.isAddressZero() || output.isAddressZero()) revert NativeNotSupported();
        order = Order(owner, input, output, uint128(amountIn), uint128(amountOut), ++orderCount);
        bytes32 id = orderId(order);
        remaining[id] = amountIn;
        emit OrderPlaced(id, owner, input, output, order.amountIn, order.amountOut, order.nonce);
    }

    /// @dev Inside someone else's unlock (a filler's callback filling a second order) the work runs directly: each action
    ///      leaves this contract owing nothing, or the outer unlock reverts.
    function _run(Action action, bytes memory args) private {
        if (poolManager.isUnlocked()) _execute(action, args);
        else poolManager.unlock(abi.encode(action, args));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (Action action, bytes memory args) = abi.decode(data, (Action, bytes));
        _execute(action, args);
        return "";
    }

    function _execute(Action action, bytes memory args) private {
        if (action == Action.Fill) return _settleFill(args);
        (address account, Currency currency, uint256 amount) = abi.decode(args, (address, Currency, uint256));
        if (action == Action.Place) {
            _pull(currency, account, amount);
            poolManager.mint(address(this), currency.toId(), amount);
        } else {
            poolManager.burn(address(this), currency.toId(), amount);
            poolManager.take(currency, account, amount);
        }
    }

    function _settleFill(bytes memory args) private {
        (Order memory order, address filler, uint256 amountIn, uint256 amountOut, bytes memory data) =
            abi.decode(args, (Order, address, uint256, uint256, bytes));

        // Input to the filler. Its fee stays here as claims.
        uint256 received = amountIn - _accrueFee(order.input, amountIn);
        poolManager.burn(address(this), order.input.toId(), received);
        poolManager.take(order.input, filler, received);

        if (data.length != 0) IFiller(filler).onFill(order, received, amountOut, data);

        // Output to the maker, less the fee.
        _pull(order.output, filler, amountOut);
        uint256 fee = _accrueFee(order.output, amountOut);
        poolManager.mint(address(this), order.output.toId(), fee);
        poolManager.take(order.output, order.owner, amountOut - fee);
    }

    function _accrueFee(Currency currency, uint256 amount) private returns (uint256 fee) {
        fee = Math.ceilDiv(amount * FEE_BPS, 10_000);
        fees[currency] += fee;
    }

    /// @dev Credit this contract with `amount` pulled from `from`. A token that delivers less leaves a debt, which reverts.
    function _pull(Currency currency, address from, uint256 amount) private {
        poolManager.sync(currency);
        IERC20(Currency.unwrap(currency)).safeTransferFrom(from, address(poolManager), amount);
        poolManager.settle();
    }
}
