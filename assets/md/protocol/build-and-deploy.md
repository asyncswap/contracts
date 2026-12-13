# Build and deploy

v1.3.0 is deployed on **Unichain Sepolia** (test USDC) and **Robinhood Chain testnet** (test USDG). **Elysium testnet** (test USDC, native HYPE) runs a later build of the same protocol. See [addresses and previous deployments](/deployments). All nine release modules on each network have exact source matches on Sourcify. Mainnet remains subject to [audit and readiness checks](https://github.com/asyncswap/contracts/blob/main/MAINNET_READINESS.md).

`AsyncMatching` is an external Solidity library linked into the hook. The deployment wrapper deploys `TickPrice`, `DynamicFeeOrdering`, `TickBitmap`, `EligiblePrice`, `PriorityFeeUpdates`, `MultiAsset`, `DutchAuction`, `AsyncMatching` and `IncomingMatching` first and links them into the hook. The Router creates its flash-fill module, `RouterFlashFills`, in its constructor. `script/deploy.sh <chain-key> [dry-run|broadcast|verify]` deploys the libraries through the shared CREATE2 deployer, links the hook bytecode, mines the hook salt, deploys the hook and Router, and records the addresses under `deployments/<chainId>/`. `verify` publishes sources through Sourcify, tries Blockscout, and writes standard JSON inputs for manual upload. An `ASYNC_MATCHING_LIBRARY_ADDRESS` override must match this build's predicted address. Foundry links the libraries automatically in tests.

The bitmap changes the order-book storage layout and requires a new hook deployment. Existing radix state cannot be reused as bitmap state. The default compiler remains solc 0.8.26.

Install dependencies and run the contract suite with:

```sh
forge soldeer install
FOUNDRY_INVARIANT_RUNS=64 FOUNDRY_INVARIANT_DEPTH=64 forge test --use solar
```

## Modules and libraries

Measured with solc, the hook and Router sit near the EIP-170 limit, so most logic runs in linked libraries and one
Router module. Public library functions run by DELEGATECALL in the hook's context, so escrow, books and transient
records stay in the hook.

```mermaid
flowchart TB
    subgraph RouterSide["Router side"]
        Router["Router"]
        RFF["RouterFlashFills<br/>created in the Router's constructor"]
        Router -.->|"fallback() and FlashFill unlock:<br/>DELEGATECALL, runs as the Router"| RFF
    end

    subgraph HookSide["AsyncSwap hook + linked libraries"]
        Hook["AsyncSwap"]
        IM["IncomingMatching<br/>stage · matchNewOrder · venue choice"]
        AM["AsyncMatching<br/>matchBook · fill · cancel · updatePrice<br/>fillFromPoolLiquidity"]
        MA["MultiAsset<br/>initialize (pool setup) · run (flashFill ops)"]
        DA["DutchAuction<br/>start · step"]
        PFU["PriorityFeeUpdates<br/>topUp"]
        DFO["DynamicFeeOrdering<br/>charge"]
        TP["TickPrice<br/>limit price to tick key"]
        TB["TickBitmap"]
        EP["EligiblePrice"]
        AF["AsyncFiller (internal)<br/>State, Book, fees, bids"]

        Hook -.->|linked| IM
        Hook -.->|linked| AM
        Hook -.->|linked| MA
        Hook -.->|linked| DA
        Hook -.->|linked| PFU
        IM -.->|linked| AM
        AM -.->|linked| DFO
        AM -.->|linked| TP
        AM -.->|linked| TB
        AM -.->|linked| EP
        MA -.->|linked| EP
        PFU -.->|linked| EP
        DA -.->|linked| TP
        DA -.->|linked| EP
        AM --> AF
        MA --> AF
        DA --> AF
    end

    Router -->|calls| Hook
    RFF -->|"flashFill(op), auctionPremium,<br/>asyncOrderInfo, matchBook"| Hook
```

`RouterFlashFills` called directly reaches the hook as itself, not as the Router, and `flashFill` refuses it
(`NotTrustedRouter`). Its code counts toward the Router's initcode, not its runtime.

## Deployment shape

```mermaid
flowchart LR
    D["CREATE2 deployer"] -->|fixed salts, same address on every chain| Libs["TickPrice · DynamicFeeOrdering · TickBitmap<br/>EligiblePrice · PriorityFeeUpdates · MultiAsset<br/>DutchAuction · AsyncMatching · IncomingMatching"]
    Libs -.->|linked into bytecode| Hook["AsyncSwap hook<br/>mined salt for the hook flags"]
    D --> Hook
    Hook -->|constructor| Vault["FeeVault"]
    Owner["Deployer"] -->|CREATE| Router["Router(PoolManager, hook, Permit2, MEV_TAX_GAS)"]
    Router -->|constructor: new| RFF["RouterFlashFills"]
    Owner -->|CREATE| Claims["NativeClaims · TokenClaims"]
    Anyone["Anyone"] -->|PoolManager.initialize| Pool["Pool: dynamic fee, hook address"]
```

`script/deploy.sh <chain-key> [dry-run|broadcast|verify]` runs this sequence from `script/config/chains.json`.
`MEV_TAX_GAS` comes from the chain's `deployment.mevTaxGas`: 20,000,000 on Unichain, whose blocks are ordered by
priority fee, and 0 on chains ordered another way, where it would only tax ordinary tips. Measure contract
sizes with `forge build && python3 script/check-contract-sizes.py`.
