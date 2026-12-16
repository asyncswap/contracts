# DutchAuction

[Git Source](https://github.com/asyncswap/contracts/blob/5581f64e508057a924dc469fc9fba531dfddbcb9/src/libraries/DutchAuction.sol)

**Title:** DutchAuction

**Author:** @msakiart

Linked module for Dutch auction orders. The order rests in the book at the maker's minimum output (the
floor) the whole time. An auction adds a premium on top that only flash fillers pay: it starts at
`startAmountOutMin - floor` and falls in a straight line to zero over `duration` blocks. After that the order
is a plain good-till-cancelled order at the floor, with nothing to step and no keeper.

<i>
  Book matches and pool fills during an auction pay the floor, the maker's own limit. Plain filler fills are
  refused while a premium is live (`requireNoPremium`), so a filler cannot skip it. A maker reprice or a partial
  match ends the premium: `premium` sees a reprice count or a minimum it did not record.
  Public library calls use DELEGATECALL, so the auctions stay in the hook.
</i>

## Constants

### MAX_DURATION

Longest auction, in blocks.

```solidity
uint32 internal constant MAX_DURATION = 50_000;
```

## Functions

<a id="start-mapping-poolid-asyncfiller-state-mapping-poolid-asyncfiller-book-mapping-bytes32-auction-asyncorder-uint256-uint32-address" />

### start

Start an auction on a resting order. Maker only. The order's current minimum output is the floor, and
`startAmountOutMin` (above it) is what a flash filler pays at the start block.

<i>
  The mappings come whole, so the hook's size-constrained runtime does not look up the pool.
</i>

```solidity
function start(
        mapping(PoolId => AsyncFiller.State) storage states,
        mapping(PoolId => AsyncFiller.Book) storage books,
        mapping(bytes32 => Auction) storage auctions,
        AsyncOrder calldata order,
        uint256 startAmountOutMin,
        uint32 duration,
        address caller
    ) public;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| states | `mapping(PoolId => AsyncFiller.State)` |  |
| books | `mapping(PoolId => AsyncFiller.Book)` |  |
| auctions | `mapping(bytes32 => Auction)` |  |
| order | `AsyncOrder` |  |
| startAmountOutMin | `uint256` |  |
| duration | `uint32` |  |
| caller | `address` |  |

<a id="premium-mapping-poolid-asyncfiller-state-mapping-poolid-asyncfiller-book-mapping-bytes32-auction-asyncorder" />

### premium

The auction premium a flash filler pays on top of the order's minimum output now. Zero for an order with
no auction, after the duration, or once the order closed, was partly matched or was repriced.

```solidity
function premium(
        mapping(PoolId => AsyncFiller.State) storage states,
        mapping(PoolId => AsyncFiller.Book) storage books,
        mapping(bytes32 => Auction) storage auctions,
        AsyncOrder calldata order
    ) public view returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| states | `mapping(PoolId => AsyncFiller.State)` |  |
| books | `mapping(PoolId => AsyncFiller.Book)` |  |
| auctions | `mapping(bytes32 => Auction)` |  |
| order | `AsyncOrder` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="_isopen-asyncfiller-state-asyncfiller-book-bytes32" />

### \_isOpen

<i>
  Whether the order is live. A swept one keeps its record, as the maker's receipt, until it is claimed.
</i>

```solidity
function _isOpen(AsyncFiller.State storage self, AsyncFiller.Book storage book, bytes32 id)
        private
        view
        returns (bool);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `AsyncFiller.State` |  |
| book | `AsyncFiller.Book` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `bool` |  |

<a id="_premium-asyncfiller-state-mapping-bytes32-auction-bytes32" />

### \_premium

```solidity
function _premium(AsyncFiller.State storage self, mapping(bytes32 => Auction) storage auctions, bytes32 id)
        private
        view
        returns (uint256);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `AsyncFiller.State` |  |
| auctions | `mapping(bytes32 => Auction)` |  |
| id | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `uint256` |  |

<a id="requirenopremium-asyncfiller-state-mapping-bytes32-auction-bytes32" />

### requireNoPremium

Revert while the order's premium is live, so plain fills cannot skip it.

<i>
  Does not look for a sweep: filling a swept order reverts either way.
</i>

```solidity
function requireNoPremium(AsyncFiller.State storage self, mapping(bytes32 => Auction) storage auctions, bytes32 id)
        public
        view;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| self | `AsyncFiller.State` |  |
| auctions | `mapping(bytes32 => Auction)` |  |
| id | `bytes32` |  |

## Events

### AuctionStarted

```solidity
event AuctionStarted(
        bytes32 indexed orderId,
        uint256 startAmountOutMin,
        uint256 floorAmountOutMin,
        uint64 startBlock,
        uint32 duration
    );
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| orderId | `bytes32` |  |
| startAmountOutMin | `uint256` |  |
| floorAmountOutMin | `uint256` |  |
| startBlock | `uint64` |  |
| duration | `uint32` |  |

## Errors

### InvalidAuction

```solidity
error InvalidAuction();
```

### AuctionRunning

A plain fill was tried while the order's auction premium is live. Fill it with a flash fill, which pays
the premium, or after the auction.

```solidity
error AuctionRunning(uint256 premium);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| premium | `uint256` |  |

## Structs

### Auction

```solidity
struct Auction {
        uint256 startAmountOutMin;
        /// @dev The order's minimum output when the auction started. The premium is measured above it.
        uint256 floorAmountOutMin;
        uint64 startBlock;
        uint32 duration;
        /// @dev The order's reprice count when the auction started.
        uint32 reprices;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| startAmountOutMin | `uint256` |  |
| floorAmountOutMin | `uint256` |  |
| startBlock | `uint64` |  |
| duration | `uint32` |  |
| reprices | `uint32` |  |
