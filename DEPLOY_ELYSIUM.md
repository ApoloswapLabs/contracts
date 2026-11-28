# Deploy ApoloSwap on Elysium mainnet

This directory is the ApoloSwap protocol, with an Elysium mainnet (chain id **99901**) deployment entry. The hook contract is `ApoloSwap`.

The deploy script sends the linked libraries, the hook and the Router. It does not deploy a PoolManager or a USDC token. Both are already on Elysium mainnet:

| | Address |
| --- | --- |
| Chain id | 99901 |
| RPC | `https://rpc.elysium.kinetiq.xyz` |
| Explorer | `https://elysium.kinetiq.xyz/explorer` |
| PoolManager | `0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1` |
| USDC (numeraire, 6 decimals) | `0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| CREATE2 deployer | `0x4e59b44847b379578588920cA78FbF26c0B4956C` |

Elysium orders transactions by priority fee, so the Router's MEV tax gas is **20,000,000**, the same value as the Elysium testnet deployment. The minimum order is **0** USD and the asset floor is **0.0001** of a token. Those three values are fixed in the deployed bytecode. The key that broadcasts the transaction becomes the hook owner and is the only account that can collect fees from `FeeVault`. Hand ownership to another address afterwards with the hook's two-step `transferOwnership` / `acceptOwnership`.

These contracts have not been audited for ApoloSwap. Deploying them puts real HYPE and USDC behind this bytecode.

## One-time setup

Foundry (forge, cast) and Bun:

```sh
curl -L https://foundry.paradigm.xyz | bash
foundryup
curl -fsSL https://bun.sh/install | bash
```

From this directory:

```sh
forge soldeer install
bun install
cp .env.deploy.example .env.deploy
```

Paste the deployer private key into `DEPLOYER_PRIVATE_KEY` in `.env.deploy`. Use the wallet that holds HYPE on Elysium mainnet. That same wallet pays gas and becomes the hook owner. Leave `DEPLOY_OWNER` unset. `.env.deploy` is gitignored; do not paste the key into chat.

```
DEPLOYER_PRIVATE_KEY=0xYourPrivateKey
```

Then broadcast with `script/deploy-elysium.sh broadcast`. A dry run with the key filled in predicts the hook address for that wallet and sends nothing.

## Deploy

```sh
# simulate against mainnet, mine the hook salt, send nothing
script/deploy-elysium.sh

# broadcast libraries, hook and Router
script/deploy-elysium.sh broadcast

# publish sources (Sourcify, then the explorer)
script/deploy-elysium.sh verify
```

`broadcast` writes `deployments/99901/99901.json` with the hook, Router, FeeVault and linked library addresses, plus the block to start indexing from.

## Point the app and indexer at the new hook

After `deployments/99901/99901.json` exists, restart the backend with the new addresses (see `backend/README.md`, "Enabling Elysium mainnet"):

```sh
POOL_MANAGER_99901=0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1
HOOKS_99901=0xYourHook:startBlock:0xYourRouter
NUMERAIRE_99901=0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65:USDC
```

Rebuild the trading app with the same addresses in `VITE_ELYSIUM_MAINNET_HOOK`, `VITE_ELYSIUM_MAINNET_ROUTER`, `VITE_ELYSIUM_MAINNET_POOL_MANAGER` and `VITE_ELYSIUM_MAINNET_USDC`. Mainnet mode in the app stays hidden until all four are set.
