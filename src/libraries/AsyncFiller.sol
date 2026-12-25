// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AsyncOrder} from "@async-swap/types/AsyncOrder.sol";
import {CurrencySettler} from "@async-swap/libraries/CurrencySettler.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {SafeCast} from "v4-core/libraries/SafeCast.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {PoolIdLibrary, PoolKey} from "v4-core/types/PoolKey.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TickBitmap} from "@async-swap/libraries/TickBitmap.sol";
import {EligiblePrice} from "@async-swap/libraries/EligiblePrice.sol";
import {TickPrice} from "@async-swap/libraries/TickPrice.sol";

/// @title AsyncFiller
/// @author @msakiart
/// @notice Stores open async orders and settles fills against them.
///
/// @dev    Authorization model: the maker authorizes a Router/executor at order-creation time
///         (`setExecutor[owner][executor] = true`). All subsequent fill / cancel / updatePrice
///         calls on the hook must come from that registered executor. The hook forwards its
///         immediate caller (`msg.sender`) and the resolved end-actor address (filler / canceller)
///         into this library; the executor is checked here, and PM settlement targets the actor.
library AsyncFiller {
    using CurrencySettler for Currency;
    using SafeCast for uint256;
    using PoolIdLibrary for PoolKey;
    using TickBitmap for TickBitmap.Tree;

    uint64 internal constant MAX_PRIORITY_FEE = type(uint64).max;
    /// @dev Default $0.10 cap for six-decimal numeraires. A pool may override this for other decimals.
    uint64 internal constant MIN_PRIORITY_FEE = 100_000;
    /// @dev Below a $100 order the least bid is 10 bps of the order instead: min($0.10, 0.1% of it).
    uint256 internal constant PRIORITY_FEE_BPS = 10;
    /// @dev Protocol fee on what each side of a book match or filler fill receives: 0.02%.
    uint256 internal constant TRADE_FEE_BPS = 2;
    /// @dev `Book.priorityFeeCap` of a pool without the numeraire: bids are paid in the numeraire, so it takes none.
    uint64 internal constant NO_PRIORITY_BIDS = type(uint64).max;

    /// @notice Open-order record. Filler fills are full-order; direct matches can reduce it
    ///         partially while keeping the remaining input in escrow.
    /// @dev Three storage slots; reorder only with the packing in mind: `EligiblePrice`, `_store` and
    ///      `IncomingMatching`'s staging depend on it. The queue rank is the bid, then the sequence (see
    ///      `EligiblePrice`), so an order must leave the queue (`_remove`) before either changes.
    struct OrderInfo {
        // slot 0
        address owner;
        /// @dev Immutable settlement age; repricing only resets queue sequence. 2^48 orders per pool is out of reach.
        uint48 createdSequence;
        /// @dev Maker reprices so far; signed reprices commit to it (`OrderSignatures.hashUpdatePrice`).
        uint32 reprices;
        bool isBuy;
        bool zeroForOne;
        // slot 1
        uint128 amountIn;
        uint128 amountOutMin;
        // slot 2
        uint64 sequence;
        /// @dev The bid, escrowed as hook claims since the order was created.
        uint64 priorityFee;
        /// @dev `_priceKey`: at most 2 * MAX_TICK + 1.
        uint24 price;
        /// @dev Position in the price level's queue, written by `EligiblePrice` only.
        uint32 leaf;
        uint32 parent;
        /// @dev The level's epoch when the order was queued. An older epoch means a sweep emptied the level since.
        uint40 epoch;
    }

    /// @dev Orders at one price tick, best exact price first, then highest bid, then earliest. `EligiblePrice` owns every field.
    struct PriceLevel {
        uint32 root;
        uint32 size;
        uint32 nextLeaf;
        uint32 freeLeaf;
        uint32 nextBranch;
        uint32 freeBranch;
        /// @dev Times a sweep emptied the level.
        uint40 epoch;
        mapping(uint32 leaf => bytes32 orderId) orderIds;
        mapping(uint32 branch => EligiblePrice.Branch) branches;
    }

    struct MatchAmounts {
        uint256 assetAmount;
        uint256 quoteAmount;
    }

    struct NewOrder {
        bytes32 id;
        address owner;
        uint256 amountIn;
        uint256 amountOutMin;
        bool isBuy;
        bool zeroForOne;
        uint256 priorityFee;
        PoolId poolId;
    }

    struct State {
        IPoolManager poolManager;
        Currency numeraire;
        address feeVault;
        mapping(bytes32 orderId => OrderInfo) orders;
        mapping(address owner => mapping(address executor => bool)) isExecutor;
        /// @dev Pool tick before the earliest pool fill of the backrun window, and that fill's block, as of the pool's
        ///      last fill; see `DynamicFeeOrdering`.
        int24 refTick;
        uint64 refBlock;
        /// @dev The same for the later blocks of the window (tick below block number), which become the reference in
        ///      turn. An array, so the `asyncOrders` getter leaves it out.
        uint80[2] laterOpens;
    }

    struct Book {
        uint64 nextSequence;
        uint64 openOrderCount;
        /// @dev $0.10 in this pool's numeraire base units. Zero uses the six-decimal default.
        uint64 priorityFeeCap;
        TickBitmap.Tree bids;
        TickBitmap.Tree asks;
        mapping(uint128 price => PriceLevel) bidLevels;
        mapping(uint128 price => PriceLevel) askLevels;
        /// @dev Least order size in numeraire base units (0: none); see `checkMinimum`.
        uint256 minOrder;
        /// @dev Least asset amount an order may trade, from the asset's decimals and the hook's precision.
        uint256 minAssetAmount;
    }

    event AsyncOrderCreated(
        PoolId indexed poolId,
        bytes32 indexed orderId,
        address indexed owner,
        bool zeroForOne,
        uint256 amountIn,
        uint256 amountOutMin,
        bytes32 salt
    );

    event AsyncOrderPriceUpdated(
        PoolId indexed poolId, bytes32 indexed orderId, uint256 oldAmountOutMin, uint256 newAmountOutMin
    );

    event AsyncOrderFilled(
        PoolId indexed poolId, bytes32 indexed orderId, address indexed filler, uint256 amountIn, uint256 amountOutMin
    );

    event AsyncOrderCancelled(PoolId indexed poolId, bytes32 indexed orderId, address indexed owner, uint256 amountIn);

    event OrderFeeAccrued(PoolId indexed poolId, bytes32 indexed orderId, Currency indexed currency, uint256 amount);
    event PriorityFeeDonated(PoolId indexed poolId, bytes32 indexed orderId, address indexed maker, uint256 amount);
    event PriorityFeeForfeited(PoolId indexed poolId, bytes32 indexed orderId, address indexed maker, uint256 amount);

    error OrderAlreadyExists();
    error OrderNotFound();
    error NotOrderOwner();
    error NotAuthorizedExecutor();
    error ZeroAmount();
    error PriorityFeeTooLarge();
    error PriorityFeeTooSmall();
    error BelowMinimumOrder();
    error BelowMinimumAssetAmount();
    error PriorityFeeNeedsNumeraire();

    function addOrder(
        State storage self,
        Book storage book,
        bytes32 id,
        address owner,
        uint256 amountIn,
        uint256 amountOutMin,
        bool isBuy,
        bool zeroForOne,
        uint256 priorityFee
    ) internal {
        // A priority bid is optional. Nonzero bids must meet the minimum to avoid dust bids;
        // zero bids remain in the time-priority queue behind any paid bids at the same price.
        if (priorityFee > MAX_PRIORITY_FEE) revert PriorityFeeTooLarge();
        // Escrow the bid now: minting the hook's claims leaves the hook owing the bid to the
        // PoolManager, so the unlock that creates the order cannot end until the bid is paid
        // (the Router does `settleFor(hook)`), exactly as the swap delta makes it pay the input.
        if (priorityFee != 0) {
            if (priorityFee < minPriorityFee(isBuy ? amountIn : amountOutMin, book.priorityFeeCap)) {
                revert PriorityFeeTooSmall();
            }
            self.numeraire.take(self.poolManager, address(this), priorityFee, true);
        }
        uint24 price = _priceKey(isBuy, zeroForOne, amountIn, amountOutMin);
        uint64 sequence = ++book.nextSequence;
        _store(
            self.orders[id],
            OrderInfo({
                owner: owner,
                createdSequence: uint48(sequence),
                reprices: 0,
                isBuy: isBuy,
                zeroForOne: zeroForOne,
                amountIn: amountIn.toUint128(),
                amountOutMin: amountOutMin.toUint128(),
                sequence: sequence,
                priorityFee: uint64(priorityFee),
                price: price,
                leaf: 0,
                parent: 0,
                epoch: 0
            })
        );
        _append(self, book, id);
    }

    /// @notice The protocol's 0.02% of a payment, rounded up. Each side of a trade receives its
    ///         proceeds less this fee, so a maker receives at least `amountOutMin` minus 0.02%.
    function tradeFee(uint256 amount) internal pure returns (uint256) {
        return Math.ceilDiv(amount * TRADE_FEE_BPS, 10_000);
    }

    /// @dev a * b / c, rounded up. Amounts are 128-bit (`OrderInfo`), so the product fits in 256 bits; checked
    ///      arithmetic reverts on any misuse.
    function mulDivUp(uint256 a, uint256 b, uint256 c) internal pure returns (uint256) {
        return Math.ceilDiv(a * b, c);
    }

    /// @notice The least bid for an order worth `notional` numeraire units: $0.10, or 0.1% of the
    ///         order when that is less (orders under $100).
    function minPriorityFee(uint256 notional) internal pure returns (uint256) {
        return minPriorityFee(notional, MIN_PRIORITY_FEE);
    }

    function minPriorityFee(uint256 notional, uint64 cap) internal pure returns (uint256) {
        if (cap == NO_PRIORITY_BIDS) revert PriorityFeeNeedsNumeraire();
        // 10 bps is exactly 1/1000; integer division preserves the existing rounding down.
        uint256 tiered = notional / (10_000 / PRIORITY_FEE_BPS);
        uint256 effectiveCap = cap == 0 ? MIN_PRIORITY_FEE : cap;
        return tiered < effectiveCap ? tiered : effectiveCap;
    }

    /// @notice Reverts unless the order's numeraire leg is at least the pool's minimum (a buy's input, a
    ///         sell's minimum output) and its asset leg at least the pool's asset floor (a sell's input, a buy's minimum
    ///         output). Neither reads the pool price, which whoever initializes the pool sets.
    function checkMinimum(Book storage book, bool isBuy, uint256 amountIn, uint256 amountOutMin) internal view {
        if ((isBuy ? amountIn : amountOutMin) < book.minOrder) revert BelowMinimumOrder();
        if ((isBuy ? amountOutMin : amountIn) < book.minAssetAmount) revert BelowMinimumAssetAmount();
    }

    /// @dev True when either leg of a resting order is below the pool's floors, the same floors
    ///      `checkMinimum` enforces when the order is created.
    function belowMinimum(Book storage book, bool isBuy, uint256 amountIn, uint256 amountOutMin)
        internal
        view
        returns (bool)
    {
        return (isBuy ? amountIn : amountOutMin) < book.minOrder
            || (isBuy ? amountOutMin : amountIn) < book.minAssetAmount;
    }

    function settlePriorityFee(
        State storage self,
        PoolKey memory key,
        bytes32 id,
        address maker,
        uint256 amount,
        address hook
    ) internal {
        if (amount == 0) return;
        // Priority bids fund the protocol independently of instantaneous LP liquidity.
        self.poolManager.transfer(self.feeVault, self.numeraire.toId(), amount);
        emit PriorityFeeForfeited(key.toId(), id, maker, amount);
    }

    function bestOrder(State storage self, Book storage book, bool isBuy)
        internal
        view
        returns (bool found, uint128 price, bytes32 orderId, address owner)
    {
        (found, price) = isBuy ? book.bids.best(true) : book.asks.best(false);
        if (found) {
            orderId = bestAtPrice(self, book, isBuy, price);
            owner = self.orders[orderId].owner;
        }
    }

    function level(Book storage book, bool isBuy, uint128 price)
        internal
        view
        returns (bytes32 head, bytes32 tail, uint32 orderCount)
    {
        PriceLevel storage priceLevel = isBuy ? book.bidLevels[price] : book.askLevels[price];
        return (EligiblePrice.extreme(priceLevel, true), EligiblePrice.extreme(priceLevel, false), priceLevel.size);
    }

    function bestAtPrice(State storage, Book storage book, bool isBuy, uint128 price)
        internal
        view
        returns (bytes32 id)
    {
        // The best exact price comes first; fee and age break ties.
        return EligiblePrice.extreme(isBuy ? book.bidLevels[price] : book.askLevels[price], true);
    }

    /// @notice Maker-only price update: `caller` must equal `order.owner` (the maker directly, or the
    ///         owner whose signature `updatePriceWithSig` verified). No executor is involved.
    function updatePrice(
        State storage self,
        Book storage book,
        AsyncOrder memory order,
        bytes32 id,
        uint256 newAmountOutMin,
        address caller
    ) internal {
        if (caller != order.owner) revert NotOrderOwner();
        if (newAmountOutMin == 0) revert ZeroAmount();
        OrderInfo storage info = self.orders[id];
        if (info.amountIn == 0) revert OrderNotFound();
        checkMinimum(book, info.isBuy, info.amountIn, newAmountOutMin);
        uint256 old = info.amountOutMin;
        // A nonzero sell bid floor follows its minimum output. Zero remains a valid no-bid order.
        if (!info.isBuy && info.priorityFee != 0) {
            uint256 required = minPriorityFee(newAmountOutMin, book.priorityFeeCap);
            if (newAmountOutMin > old && info.priorityFee < required) revert PriorityFeeTooSmall();
        }
        _remove(self, book, id);
        info.amountOutMin = newAmountOutMin.toUint128();
        info.price = _priceKey(info.isBuy, info.zeroForOne, info.amountIn, newAmountOutMin);
        // A maker price update re-enters the queue with fresh time priority.
        info.sequence = ++book.nextSequence;
        ++info.reprices;
        _append(self, book, id);
        emit AsyncOrderPriceUpdated(order.key.toId(), id, old, newAmountOutMin);
    }

    /// @notice Full-fill. The caller (the hook contract) must be an authorized executor of the
    ///         order owner; `filler` is the actual end-user paying the output and receiving the
    ///         input. Must be invoked from inside an `IPoolManager.unlock` context.
    ///
    /// @dev Settle gross output (native only; ERC20 is pre-settled), pay the signed minimum less the trade fee to the
    ///      maker, and mint fee claims to the vault. Burn input claims and pay the input less the trade fee to the
    ///      filler. Both currency deltas net to zero. A failed fill reverts all legs.
    function fill(
        State storage self,
        Book storage book,
        AsyncOrder memory order,
        bytes32 id,
        address hook,
        address executor,
        address filler,
        address feeVault,
        uint256 fee
    ) internal {
        if (!self.isExecutor[order.owner][executor]) revert NotAuthorizedExecutor();
        OrderInfo storage info = self.orders[id];
        uint256 amountIn = info.amountIn;
        uint256 amountOutMin = info.amountOutMin;
        if (amountIn == 0) revert OrderNotFound();

        Currency input = order.zeroForOne ? order.key.currency0 : order.key.currency1;
        Currency output = order.zeroForOne ? order.key.currency1 : order.key.currency0;

        // Close the order before any payout: an ERC20 transfer can run recipient code, which must
        // not find this order still live. Its bid settles to the vault, never to the maker.
        _closeOrder(self, book, order.key, id, hook);

        // Output side: ERC20 output must already be settled to the hook's credit by the executor
        // (`PoolManager.settleFor(hook)`), so the hook never spends its own token balance. Native
        // output is settled from the filler's same-tx deposit, guarded by the hook's ledger.
        // Then take real tokens straight to the maker — both legs net the hook's output delta to zero.
        if (output.isAddressZero()) output.settle(self.poolManager, hook, amountOutMin + fee, false);
        // Native proceeds are redeemable claims; settlement never invokes native recipients.
        uint256 tradeFeeOut = tradeFee(amountOutMin);
        output.take(self.poolManager, order.owner, amountOutMin - tradeFeeOut, output.isAddressZero());

        fee += tradeFeeOut;
        if (fee != 0) {
            output.take(self.poolManager, feeVault, fee, true);
            emit OrderFeeAccrued(order.key.toId(), id, output, fee);
        }

        // `fee` now holds the filler's trade fee on the input (reused to keep the stack shallow).
        fee = _payFiller(self, input, hook, filler, feeVault, amountIn, input.isAddressZero());
        if (fee != 0) emit OrderFeeAccrued(order.key.toId(), id, input, fee);
        emit AsyncOrderFilled(order.key.toId(), id, filler, amountIn, amountOutMin);
    }

    /// @notice Input-first half of a flash fill, run in the hook's context. Closes the order (so it cannot be
    ///         repriced, cancelled, topped up, matched or filled again) and credits its escrowed input, less the trade
    ///         fee, to `filler` as ERC-6909 claims. Returns the order's input and minimum output as they were.
    /// @dev The caller must then call `settleClaimsOutput` in the same unlock, after the hook has received the output
    ///      as claims; otherwise the unlock cannot close and the whole fill reverts.
    function beginFlashFill(
        State storage self,
        Book storage book,
        AsyncOrder memory order,
        bytes32 id,
        address executor,
        address filler
    ) internal returns (uint256 amountIn, uint256 amountOutMin) {
        if (!self.isExecutor[order.owner][executor]) revert NotAuthorizedExecutor();
        OrderInfo storage info = self.orders[id];
        amountIn = info.amountIn;
        amountOutMin = info.amountOutMin;
        if (amountIn == 0) revert OrderNotFound();
        _closeOrder(self, book, order.key, id, address(this));
        Currency input = order.zeroForOne ? order.key.currency0 : order.key.currency1;
        uint256 tradeFeeIn = _payFiller(self, input, address(this), filler, self.feeVault, amountIn, true);
        if (tradeFeeIn != 0) emit OrderFeeAccrued(order.key.toId(), id, input, tradeFeeIn);
    }

    /// @notice Output half of a fill paid in claims, run in the hook's context: burns `amountOutMin` of the hook's
    ///         output claims (which the Router has just transferred to it), pays the maker the minimum less the trade
    ///         fee and the vault the fee. The order must already be closed.
    function settleClaimsOutput(
        State storage self,
        AsyncOrder memory order,
        bytes32 id,
        address filler,
        uint256 amountIn,
        uint256 amountOutMin
    ) internal {
        Currency output = order.zeroForOne ? order.key.currency1 : order.key.currency0;
        output.settle(self.poolManager, address(this), amountOutMin, true);
        uint256 tradeFeeOut = tradeFee(amountOutMin);
        output.take(self.poolManager, order.owner, amountOutMin - tradeFeeOut, output.isAddressZero());
        if (tradeFeeOut != 0) {
            output.take(self.poolManager, self.feeVault, tradeFeeOut, true);
            emit OrderFeeAccrued(order.key.toId(), id, output, tradeFeeOut);
        }
        emit AsyncOrderFilled(order.key.toId(), id, filler, amountIn, amountOutMin);
    }

    /// @dev Burn the order's input claims and pay the filler all but the trade fee, which goes to the vault.
    function _payFiller(
        State storage self,
        Currency input,
        address hook,
        address filler,
        address feeVault,
        uint256 amountIn,
        bool claims
    ) private returns (uint256 tradeFeeIn) {
        tradeFeeIn = tradeFee(amountIn);
        input.settle(self.poolManager, hook, amountIn, true);
        input.take(self.poolManager, filler, amountIn - tradeFeeIn, claims);
        if (tradeFeeIn != 0) input.take(self.poolManager, feeVault, tradeFeeIn, true);
    }

    /// @dev Remove and delete an order, then settle its bid.
    function _closeOrder(State storage self, Book storage book, PoolKey memory key, bytes32 id, address hook) private {
        OrderInfo storage info = self.orders[id];
        uint256 priorityFee = info.priorityFee;
        address maker = info.owner;
        _remove(self, book, id);
        delete self.orders[id];
        settlePriorityFee(self, key, id, maker, priorityFee, hook);
    }

    function settleOrderPriorityFee(State storage self, PoolKey memory key, bytes32 id, address hook) internal {
        OrderInfo storage info = self.orders[id];
        settlePriorityFee(self, key, id, info.owner, info.priorityFee, hook);
    }

    /// @notice Cancel an unfilled order. Must be called inside an unlock context. Auth: `executor`
    ///         must be either the order owner themselves (smart-contract makers calling the hook
    ///         directly from their own unlock) or an executor the maker authorised via
    ///         `setExecutor`. Funds always return to `order.owner`.
    function cancel(
        State storage self,
        Book storage book,
        AsyncOrder memory order,
        bytes32 id,
        address hook,
        address executor
    ) internal {
        if (executor != order.owner && !self.isExecutor[order.owner][executor]) {
            revert NotAuthorizedExecutor();
        }
        OrderInfo storage info = self.orders[id];
        uint256 amountIn = info.amountIn;
        if (amountIn == 0) revert OrderNotFound();
        uint256 priorityFee = info.priorityFee;

        Currency input = order.zeroForOne ? order.key.currency0 : order.key.currency1;
        _remove(self, book, id);
        delete self.orders[id];

        // Burn the hook's 6909 input claim, then return real input tokens to the maker
        // as native claims or real ERC20 tokens, depending on the input currency.
        input.settle(self.poolManager, hook, amountIn, true);
        input.take(self.poolManager, order.owner, amountIn, input.isAddressZero());
        settlePriorityFee(self, order.key, id, order.owner, priorityFee, hook);

        emit AsyncOrderCancelled(order.key.toId(), id, order.owner, amountIn);
    }

    /// @dev Write a whole record, one store per slot.
    function _store(OrderInfo storage order, OrderInfo memory info) internal {
        uint256 terms = uint256(uint160(info.owner)) | uint256(info.createdSequence) << 160 | uint256(info.reprices)
            << 208 | uint256(info.isBuy ? 1 : 0) << 240 | uint256(info.zeroForOne ? 1 : 0) << 248;
        uint256 amounts = uint256(info.amountIn) | uint256(info.amountOutMin) << 128;
        uint256 queue = uint256(info.sequence) | uint256(info.priorityFee) << 64 | uint256(info.price) << 128
            | uint256(info.leaf) << 152 | uint256(info.parent) << 184;
        assembly ("memory-safe") {
            sstore(order.slot, terms)
            sstore(add(order.slot, 1), amounts)
            sstore(add(order.slot, 2), queue)
        }
    }

    function _append(State storage self, Book storage book, bytes32 id) internal {
        OrderInfo storage order = self.orders[id];
        (bool isBuy, uint24 price) = (order.isBuy, order.price);
        PriceLevel storage priceLevel = isBuy ? book.bidLevels[price] : book.askLevels[price];
        if (priceLevel.size == 0) {
            if (isBuy) book.bids.insert(price);
            else book.asks.insert(price);
        }
        EligiblePrice.insert(priceLevel, self.orders, id);
        ++book.openOrderCount;
    }

    function _remove(State storage self, Book storage book, bytes32 id) internal {
        OrderInfo storage order = self.orders[id];
        (bool isBuy, uint24 price) = (order.isBuy, order.price);
        PriceLevel storage priceLevel = isBuy ? book.bidLevels[price] : book.askLevels[price];
        EligiblePrice.remove(priceLevel, self.orders, id);
        --book.openOrderCount;
        if (priceLevel.size == 0) {
            // The emptied level keeps its released ids, which are reused at this price.
            if (isBuy) book.bids.remove(price);
            else book.asks.remove(price);
        }
    }

    /// @dev Refresh even when a partial fill changes neither the price key nor remaining bid. `oldAmounts` is the
    ///      order's slot 1 (amountIn | amountOutMin << 128) before that fill.
    function refreshExactPrice(State storage self, Book storage book, bytes32 id, uint256 oldAmounts) internal {
        OrderInfo storage order = self.orders[id];
        (bool isBuy, uint24 price) = (order.isBuy, order.price);
        EligiblePrice.refresh(isBuy ? book.bidLevels[price] : book.askLevels[price], self.orders, id, oldAmounts);
    }

    /// @dev Whether an order with these amounts crosses the best opposite order on the book.
    function crossesBook(State storage self, Book storage book, bool isBuy, uint128 amountIn, uint128 amountOutMin)
        internal
        view
        returns (bool)
    {
        (bool found, uint128 price) = TickBitmap.best(isBuy ? book.asks : book.bids, !isBuy);
        if (!found) return false;
        // The root summary is an exact extremum: no need to traverse the fee/FIFO tree
        // just to ask whether any opposite order crosses. Full selection happens after funding.
        EligiblePrice.Ratio memory other = mostPermissiveAtPrice(self, book, !isBuy, price);
        EligiblePrice.Ratio memory limit =
            EligiblePrice.Ratio(isBuy ? amountIn : amountOutMin, isBuy ? amountOutMin : amountIn);
        return isBuy ? EligiblePrice.le(other, limit) : EligiblePrice.le(limit, other);
    }

    function mostPermissiveAtPrice(State storage self, Book storage book, bool isBuy, uint128 price)
        internal
        view
        returns (EligiblePrice.Ratio memory)
    {
        return EligiblePrice.mostPermissive(isBuy ? book.bidLevels[price] : book.askLevels[price], self.orders, isBuy);
    }

    /// @dev The order's book level: the v4 tick of its exact limit, ordered by numeraire per asset
    ///      (see `TickPrice.key`). The exact limit is kept on the order and decides crossing.
    function _priceKey(bool isBuy, bool zeroForOne, uint256 amountIn, uint256 amountOut)
        internal
        pure
        returns (uint24)
    {
        // At most 2 * MAX_TICK + 1, which fits.
        return uint24(TickPrice.key(isBuy, zeroForOne, amountIn, amountOut));
    }
}
