# TokenClaims

[Git Source](https://github.com/asyncswap/contracts/blob/2f04c48dffc709a074aabf2681104a115e5648c4/src/TokenClaims.sol)

Deposits the caller's tokens or ETH as PoolManager currency claims, and redeems the caller's claims.

<i>
  Approve this contract for the ERC-20 before depositing, and for the currency claim ID on PoolManager before
  redeeming. Claim ownership and allowances are enforced by PoolManager. This contract keeps no balance, and no hook
  escrow is accessible.
</i>

## Constants

### poolManager

```solidity
IPoolManager public immutable poolManager;
```

## State Variables

### \_entered

```solidity
bool private _entered;
```

## Functions

<a id="nonreentrant" />

### nonReentrant

```solidity
modifier nonReentrant();
```

<a id="constructor-ipoolmanager" />

### constructor

```solidity
constructor(IPoolManager manager);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| manager | `IPoolManager` |  |

<a id="deposit-currency-address-uint256" />

### deposit

Credit `recipient` with `amount` claims of `currency`, paid by the caller.

<i>
  Native ETH (address zero) needs `msg.value == amount`; an ERC-20 deposit needs `msg.value == 0`.
</i>

```solidity
function deposit(Currency currency, address recipient, uint256 amount) external payable nonReentrant;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| currency | `Currency` |  |
| recipient | `address` |  |
| amount | `uint256` |  |

<a id="redeem-currency-address-uint256" />

### redeem

Burn `amount` of the caller's `currency` claims and pay the currency to `recipient`.

```solidity
function redeem(Currency currency, address recipient, uint256 amount) external nonReentrant;
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| currency | `Currency` |  |
| recipient | `address` |  |
| amount | `uint256` |  |

<a id="unlockcallback-bytes" />

### unlockCallback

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

### ClaimsDeposited

```solidity
event ClaimsDeposited(address indexed payer, address indexed recipient, Currency indexed currency, uint256 amount);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| payer | `address` |  |
| recipient | `address` |  |
| currency | `Currency` |  |
| amount | `uint256` |  |

### ClaimsRedeemed

```solidity
event ClaimsRedeemed(address indexed owner, address indexed recipient, Currency indexed currency, uint256 amount);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| owner | `address` |  |
| recipient | `address` |  |
| currency | `Currency` |  |
| amount | `uint256` |  |

## Errors

### OnlyPoolManager

```solidity
error OnlyPoolManager();
```

### InvalidDeposit

```solidity
error InvalidDeposit();
```

### InvalidRedemption

```solidity
error InvalidRedemption();
```

### ReentrantCall

```solidity
error ReentrantCall();
```
