# AsyncOrderLibrary

[Git Source](https://github.com/asyncswap/contracts/blob/2f04c48dffc709a074aabf2681104a115e5648c4/src/types/AsyncOrder.sol)

**Title:** AsyncOrderLibrary

Helpers attached to AsyncOrder for identity and pricing.

## Functions

<a id="orderid-asyncorder" />

### orderId

Stable identifier for an order, derived from its addressing fields.

<i>
  (chainId, poolId, owner, zeroForOne, salt) uniquely identifies one open order.

  * `block.chainid` keeps ids unique across chains where the same PoolKey can be
    deployed (for example Unichain mainnet and Sepolia).
  * `salt` is contract-assigned at create time and stored off-chain (in the event
    log) so the maker can pass it back when calling cancel / updatePrice / fill.
    `view` (not `pure`) because `block.chainid` reads EVM context.
</i>

```solidity
function orderId(AsyncOrder calldata order) internal view returns (bytes32 id);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| order | `AsyncOrder` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| id | `bytes32` |  |

<a id="hashid-bytes32-address-bool-bytes32" />

### hashId

<i>
  keccak256(abi.encode(block.chainid, poolId, owner, zeroForOne, salt)) without allocating memory.
</i>

```solidity
function hashId(bytes32 poolId, address owner, bool zeroForOne, bytes32 salt) internal view returns (bytes32 id);
```

**Parameters**

| Name | Type | Description |
| ---- | ---- | ----------- |
| poolId | `bytes32` |  |
| owner | `address` |  |
| zeroForOne | `bool` |  |
| salt | `bytes32` |  |

**Returns**

| Name | Type | Description |
| ---- | ---- | ----------- |
| id | `bytes32` |  |
