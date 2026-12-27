# ClaimTransfers

[Git Source](https://github.com/asyncswap/contracts/blob/6e7b1b4bd213ab80db4b0705d96e8c7c9daaef67/src/libraries/ClaimTransfers.sol)

<i>
  At most 16 makers and the FeeVault can each receive two currencies in eight matches.
</i>

## Functions

<a id="credit-batch-ipoolmanager-currency-address-uint256" />

### credit

```solidity
function credit(Batch memory batch, IPoolManager manager, Currency currency, address recipient, uint256 amount)
        internal;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| batch | `Batch` |  |
| manager | `IPoolManager` |  |
| currency | `Currency` |  |
| recipient | `address` |  |
| amount | `uint256` |  |

<a id="flush-batch-ipoolmanager" />

### flush

```solidity
function flush(Batch memory batch, IPoolManager manager) internal;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| batch | `Batch` |  |
| manager | `IPoolManager` |  |

## Structs

### Credit

```solidity
struct Credit {
        Currency currency;
        address recipient;
        uint256 amount;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| currency | `Currency` |  |
| recipient | `address` |  |
| amount | `uint256` |  |

### Batch

```solidity
struct Batch {
        Credit[34] credits;
        uint256 count;
    }
```

**Properties**

| Name | Type | Description |
| ---- | ---- | ----------- |
| credits | `Credit[34]` |  |
| count | `uint256` |  |
