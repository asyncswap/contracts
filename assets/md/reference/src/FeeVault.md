# FeeVault

[Git Source](https://github.com/asyncswap/contracts/blob/8ce1f39762dd9f3a58b1a3aed9443cee3372f911/src/FeeVault.sol)

Holds and redeems protocol fee claims, never maker escrow.

## Constants

### poolManager

```solidity
IPoolManager public immutable poolManager;
```

### hook

```solidity
IFeeOwner public immutable hook;
```

## Functions

<a id="constructor-ipoolmanager" />

### constructor

```solidity
constructor(IPoolManager manager);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| manager | `IPoolManager` |  |

<a id="collect-currency-address" />

### collect

The current protocol owner may redeem all fees of one currency.

<i>
  Fees belong to whoever owns the hook when they are collected, not to the owner when they accrued: an
  outgoing owner must collect every fee-bearing currency (see `collectMany`) before the successor calls
  `acceptOwnership`, or the successor can collect them.
</i>

```solidity
function collect(Currency currency, address recipient) external;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| currency | `Currency` |  |
| recipient | `address` |  |

<a id="collectmany-currency-address" />

### collectMany

The current protocol owner may redeem all fees of several currencies in one call, for example to drain
the vault before an ownership handoff. Fees accrue in native ETH (MEV tax), the numeraire (priority bids
and protocol fees) and both currencies of every pool that has traded; the vault keeps no list of them,
so the caller supplies it. A currency with no fees is skipped with a zero `FeesCollected`.

```solidity
function collectMany(Currency[] calldata currencies, address recipient) external;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| currencies | `Currency[]` |  |
| recipient | `address` |  |

<a id="unlockcallback-bytes" />

### unlockCallback

<i>
  PoolManager only calls this vault back during its own collection unlock.
</i>

```solidity
function unlockCallback(bytes calldata data) external returns (bytes memory);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| data | `bytes` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| \<none> | `bytes` |  |

## Events

### FeesCollected

```solidity
event FeesCollected(Currency indexed currency, address indexed recipient, uint256 amount);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| currency | `Currency` |  |
| recipient | `address` |  |
| amount | `uint256` |  |

## Errors

### Unauthorized

```solidity
error Unauthorized();
```

### ZeroAddress

```solidity
error ZeroAddress();
```
