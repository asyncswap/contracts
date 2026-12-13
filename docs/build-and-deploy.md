# Build and deploy

v1.3.0 is deployed on **Unichain Sepolia** (test USDC) and **Robinhood Chain testnet** (test USDG). **Elysium testnet** (test USDC, native HYPE) runs a later build of the same protocol. See [addresses and previous deployments](deployments.md). All nine release modules on each network have exact source matches on Sourcify. Mainnet remains subject to [audit and readiness checks](../MAINNET_READINESS.md).

`AsyncMatching` is an external Solidity library linked into the hook. The deployment wrapper deploys `TickPrice`, `DynamicFeeOrdering`, `TickBitmap`, `EligiblePrice`, `PriorityFeeUpdates`, `MultiAsset`, `DutchAuction`, `AsyncMatching` and `IncomingMatching` first and links them into the hook. The Router creates its flash-fill module, `RouterFlashFills`, in its constructor. `script/deploy.sh <chain-key> [dry-run|broadcast|verify]` deploys the libraries through the shared CREATE2 deployer, links the hook bytecode, mines the hook salt, deploys the hook and Router, and records the addresses under `deployments/<chainId>/`. `verify` publishes sources through Sourcify, tries Blockscout, and writes standard JSON inputs for manual upload. An `ASYNC_MATCHING_LIBRARY_ADDRESS` override must match this build's predicted address. Foundry links the libraries automatically in tests.

The bitmap changes the order-book storage layout and requires a new hook deployment. Existing radix state cannot be reused as bitmap state. The default compiler remains solc 0.8.26.

Install dependencies and run the contract suite with:

```sh
forge soldeer install
FOUNDRY_INVARIANT_RUNS=64 FOUNDRY_INVARIANT_DEPTH=64 forge test --use solar
```
