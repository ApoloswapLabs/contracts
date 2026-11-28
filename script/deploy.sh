#!/usr/bin/env bash
# Chain-agnostic deployment wrapper for the ApoloSwap hook and Router.
#
#   script/deploy.sh <chain-key> [dry-run|broadcast|verify]
#
# <chain-key> is a key under "chains" in script/config/chains.json whose deployment status is
# "prepared". Per-chain wrappers (deploy-unichain.sh, deploy-arc.sh) call this script.
#
#   dry-run    simulate everything against the RPC, mine the hook salt, send nothing (default)
#   broadcast  deploy linked matching libraries (if missing), the hook and the Router; sync the registry
#   verify     publish sources for every registry entry via Sourcify, then try Blockscout and
#              write standard JSON inputs for manual upload as a fallback
#
# .env.deploy must provide RPC_URL (or the chain's rpcUrlEnv). For broadcast, set
# DEPLOYER_PRIVATE_KEY: that wallet pays gas and becomes the hook owner. DEPLOYER_ACCOUNT
# (a Foundry keystore) is only used when the private key is unset. DEPLOY_OWNER, if set,
# must be that same address. Dry runs without a key use the script default owner.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CONFIG_FILE="$ROOT_DIR/.env.deploy"
CHAIN_CONFIG="$ROOT_DIR/script/config/chains.json"
OWNER_DEFAULT="0xb1F0982E02f9F71E60512fd47471d76610CcB556"
CREATE2_DEPLOYER="0x4e59b44847b379578588920cA78FbF26c0B4956C"

CHAIN_KEY="${1:-}"
mode="${2:-dry-run}"
if [[ -z "$CHAIN_KEY" ]]; then
  echo "Usage: $0 <chain-key> [dry-run|broadcast|verify]" >&2
  exit 2
fi
if [[ "$mode" != "dry-run" && "$mode" != "broadcast" && "$mode" != "verify" ]]; then
  echo "Usage: $0 <chain-key> [dry-run|broadcast|verify]" >&2
  exit 2
fi

for tool in forge cast python3 bun; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Missing required tool: $tool" >&2
    exit 1
  fi
done

# The salt miner (script/mine-hook-salt.ts) needs viem from package.json.
if [[ ! -d "$ROOT_DIR/node_modules/viem" ]]; then
  echo "Installing script dependencies (bun install)."
  (cd "$ROOT_DIR" && bun install --frozen-lockfile)
fi

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "Missing $CONFIG_FILE. Copy .env.deploy.example and set RPC_URL and DEPLOYER_PRIVATE_KEY." >&2
  exit 1
fi
set -a
# shellcheck disable=SC1090
source "$CONFIG_FILE"
set +a

# ---- chain config -------------------------------------------------------------------------
chain_config_values="$(python3 - "$CHAIN_CONFIG" "$CHAIN_KEY" <<'PY'
import json
import re
import sys

config_path, chain_key = sys.argv[1:]
with open(config_path, encoding="utf-8") as config_file:
    config = json.load(config_file)
chain = config.get("chains", {}).get(chain_key)
if chain is None:
    raise SystemExit(f"Chain '{chain_key}' is missing from {config_path}.")
if chain.get("deployment", {}).get("status") != "prepared":
    raise SystemExit(f"{chain['name']} is not marked prepared for deployment.")
contracts = chain.get("contracts", {})
addr_re = r"0x[0-9a-fA-F]{40}"
usdc = contracts.get("usdc")
if not isinstance(usdc, str) or not re.fullmatch(addr_re, usdc):
    raise SystemExit(f"{chain['name']} has no verified numeraire address in {config_path}.")
pool_manager = contracts.get("poolManager")
if not isinstance(pool_manager, str) or not re.fullmatch(addr_re, pool_manager):
    raise SystemExit(f"{chain['name']} has no PoolManager address in {config_path}.")
# The Router MEV tax only captures searcher bids where blocks are ordered by priority fee; elsewhere
# it would only tax ordinary tips. Require an explicit per-chain decision.
deployment = chain.get("deployment", {})
mev_tax_gas = deployment.get("mevTaxGas")
if not isinstance(mev_tax_gas, int) or isinstance(mev_tax_gas, bool) or mev_tax_gas < 0:
    raise SystemExit(f"{chain['name']} has no deployment.mevTaxGas in {config_path}; confirm how it orders transactions and set it.")
if mev_tax_gas != 0 and deployment.get("ordering") != "priority":
    raise SystemExit(f"{chain['name']} sets mevTaxGas {mev_tax_gas} but its ordering is {deployment.get('ordering')!r}, not 'priority'.")
print(chain["chainId"], usdc, pool_manager, mev_tax_gas, chain.get("rpcUrlEnv") or "", chain.get("explorerUrl") or "", chain["name"].replace(" ", "_"))
PY
)"
read -r expected_chain_id DEPLOY_NUMERAIRE_ADDRESS POOL_MANAGER_ADDRESS DEPLOY_MEV_TAX_GAS rpc_url_env explorer_url chain_name <<< "$chain_config_values"
chain_name="${chain_name//_/ }"
export DEPLOY_NUMERAIRE_ADDRESS DEPLOY_MEV_TAX_GAS

# The chain's own RPC variable (e.g. RPC_URL_ARC) wins over the generic RPC_URL.
if [[ -n "$rpc_url_env" && -n "${!rpc_url_env:-}" ]]; then
  RPC_URL="${!rpc_url_env}"
fi
: "${RPC_URL:?Set RPC_URL (or ${rpc_url_env:-RPC_URL}) in .env.deploy}"

chain_id="$(cast chain-id --rpc-url "$RPC_URL")"
if [[ "$chain_id" != "$expected_chain_id" ]]; then
  echo "Refusing: RPC returned chain ID $chain_id, expected configured chain $expected_chain_id ($chain_name)." >&2
  exit 1
fi

has_code() {
  local code
  code="$(cast code "$1" --rpc-url "$RPC_URL")"
  [[ -n "$code" && "$code" != "0x" ]]
}

# After a broadcast, load-balanced public RPCs can answer from a node a block or two behind.
wait_for_code() {
  local _
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    has_code "$1" && return 0
    sleep 3
  done
  return 1
}

has_code "$DEPLOY_NUMERAIRE_ADDRESS" || { echo "Refusing: configured numeraire $DEPLOY_NUMERAIRE_ADDRESS has no code on $chain_name." >&2; exit 1; }
has_code "$POOL_MANAGER_ADDRESS" || { echo "Refusing: configured PoolManager $POOL_MANAGER_ADDRESS has no code on $chain_name." >&2; exit 1; }
has_code "$CREATE2_DEPLOYER" || { echo "Refusing: CREATE2 deployer $CREATE2_DEPLOYER is missing on $chain_name." >&2; exit 1; }

# Forge prices transactions with its local EVM. Where the chain charges more for new state (Sepolia
# needs ~7x forge's estimate to store contract code), set DEPLOY_GAS_MULTIPLIER (percent, e.g. 800).
gas_flags=()
if [[ -n "${DEPLOY_GAS_MULTIPLIER:-}" ]]; then
  gas_flags=(--gas-estimate-multiplier "$DEPLOY_GAS_MULTIPLIER")
fi

# ---- owner ----------------------------------------------------------------------------------
# The deployer pays gas and is the hook owner. A pasted key wins over the keystore.
signer_args=()
if [[ -n "${DEPLOYER_PRIVATE_KEY:-}" ]]; then
  _pk="${DEPLOYER_PRIVATE_KEY//[[:space:]]/}"
  _pk="${_pk#\"}"
  _pk="${_pk%\"}"
  _pk="${_pk#\'}"
  _pk="${_pk%\'}"
  _raw="${_pk#0x}"
  _raw="${_raw#0X}"
  if [[ ! "$_raw" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "DEPLOYER_PRIVATE_KEY in .env.deploy must be a 64-character hex private key." >&2
    exit 1
  fi
  DEPLOYER_PRIVATE_KEY="0x$_raw"
  unset _pk _raw
  _derived="$(cast wallet address --private-key "$DEPLOYER_PRIVATE_KEY")"
  if [[ -n "${DEPLOY_OWNER:-}" && "$(cast to-check-sum-address "$DEPLOY_OWNER")" != "$(cast to-check-sum-address "$_derived")" ]]; then
    echo "Refusing: DEPLOY_OWNER does not match the DEPLOYER_PRIVATE_KEY address $_derived." >&2
    exit 1
  fi
  DEPLOY_OWNER="$_derived"
  unset _derived
  signer_args=(--private-key "$DEPLOYER_PRIVATE_KEY")
  echo "Deployer and owner: $DEPLOY_OWNER"
elif [[ "$mode" == "broadcast" ]]; then
  : "${DEPLOYER_ACCOUNT:?Set DEPLOYER_PRIVATE_KEY in .env.deploy. That wallet pays gas and owns the hook.}"
  echo "Reading deployer address from keystore '$DEPLOYER_ACCOUNT' (password prompt)."
  DEPLOY_OWNER="$(cast wallet address --account "$DEPLOYER_ACCOUNT")"
  signer_args=(--account "$DEPLOYER_ACCOUNT")
elif [[ -z "${DEPLOY_OWNER:-}" ]]; then
  DEPLOY_OWNER="$OWNER_DEFAULT"
  echo "DEPLOY_OWNER not set; dry run uses the default owner $DEPLOY_OWNER. Paste DEPLOYER_PRIVATE_KEY in .env.deploy to rehearse your wallet."
fi
if [[ "$mode" == "broadcast" && ${#signer_args[@]} -eq 0 ]]; then
  echo "Set DEPLOYER_PRIVATE_KEY in .env.deploy. That wallet pays gas and owns the hook." >&2
  exit 1
fi
export DEPLOY_OWNER
OWNER="$DEPLOY_OWNER"

registry="$ROOT_DIR/deployments/$chain_id/$chain_id.json"

# ---- verify mode ----------------------------------------------------------------------------
if [[ "$mode" == "verify" ]]; then
  [[ -f "$registry" ]] || { echo "No registry at $registry; broadcast first." >&2; exit 1; }
  read -r lib_addr hook_addr router_addr vault_addr tick_addr ordering_addr bitmap_addr eligible_addr topup_addr incoming_addr multiasset_addr dutch_addr <<< "$(python3 - "$registry" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))["contracts"]
def a(n):
    e = c.get(n)
    return e["address"] if e else "-"
print(a("AsyncMatching"), a("ApoloSwap"), a("Router"), a("FeeVault"), a("TickPrice"), a("DynamicFeeOrdering"), a("TickBitmap"), a("EligiblePrice"), a("PriorityFeeUpdates"), a("IncomingMatching"), a("MultiAsset"), a("DutchAuction"))
PY
)"
  for pair in "AsyncMatching:$lib_addr" "ApoloSwap:$hook_addr" "Router:$router_addr" "FeeVault:$vault_addr" "TickPrice:$tick_addr" "DynamicFeeOrdering:$ordering_addr" "TickBitmap:$bitmap_addr" "EligiblePrice:$eligible_addr" "PriorityFeeUpdates:$topup_addr" "IncomingMatching:$incoming_addr" "MultiAsset:$multiasset_addr" "DutchAuction:$dutch_addr"; do
    [[ "${pair#*:}" != "-" ]] || { echo "Registry is missing ${pair%%:*}." >&2; exit 1; }
  done
  # Constructor arguments are read from the deployment transactions themselves, so verification uses
  # exactly what was deployed (minimum order, asset precision, MEV tax gas) rather than today's config.
  # Both constructors take only static words, so the arguments are the tail of the creation input:
  # 6 words for the hook (deployed through the CREATE2 factory), 4 for the Router (a plain CREATE).
  read -r hook_tx router_tx <<< "$(python3 - "$registry" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))["contracts"]
print(c["ApoloSwap"].get("txHash") or "-", c["Router"].get("txHash") or "-")
PY
)"
  [[ "$hook_tx" != "-" && "$router_tx" != "-" ]] || { echo "Registry is missing the hook or Router deployment transaction." >&2; exit 1; }
  ctor_tail() { local input; input="$(cast tx "$1" input --rpc-url "$RPC_URL")"; echo "0x${input: -$(( $2 * 64 ))}"; }
  hook_args="$(ctor_tail "$hook_tx" 6)"
  router_args="$(ctor_tail "$router_tx" 4)"
  [[ "$(cast abi-decode --input "constructor(address,address,address,address,uint256,uint8)" "$hook_args" | sed -n 1p)" == "$(cast to-check-sum-address "$POOL_MANAGER_ADDRESS")" ]] \
    || { echo "Hook deployment input does not end with the expected constructor arguments; was it deployed from older source?" >&2; exit 1; }
  [[ "$(cast abi-decode --input "constructor(address,address,address,uint256)" "$router_args" | sed -n 2p)" == "$(cast to-check-sum-address "$hook_addr")" ]] \
    || { echo "Router deployment input does not end with the expected constructor arguments; was it deployed from older source?" >&2; exit 1; }
  vault_args="$(cast abi-encode "constructor(address)" "$POOL_MANAGER_ADDRESS")"
  lib_flag="src/libraries/AsyncMatching.sol:AsyncMatching:$lib_addr"
  tick_flag="src/libraries/TickPrice.sol:TickPrice:$tick_addr"
  ordering_flag="src/libraries/DynamicFeeOrdering.sol:DynamicFeeOrdering:$ordering_addr"
  bitmap_flag="src/libraries/TickBitmap.sol:TickBitmap:$bitmap_addr"
  eligible_flag="src/libraries/EligiblePrice.sol:EligiblePrice:$eligible_addr"
  topup_flag="src/libraries/PriorityFeeUpdates.sol:PriorityFeeUpdates:$topup_addr"
  incoming_flag="src/libraries/IncomingMatching.sol:IncomingMatching:$incoming_addr"
  multiasset_flag="src/libraries/MultiAsset.sol:MultiAsset:$multiasset_addr"
  dutch_flag="src/libraries/DutchAuction.sol:DutchAuction:$dutch_addr"
  out_dir="$ROOT_DIR/deployments/$chain_id/verify"
  mkdir -p "$out_dir"

  verify_one() {
    local name="$1" addr="$2" target="$3" args="$4"
    local extra=()
    [[ -n "$args" ]] && extra+=(--constructor-args "$args")
    [[ "$name" == "ApoloSwap" ]] && extra+=(--libraries "$incoming_flag" --libraries "$topup_flag" --libraries "$multiasset_flag" --libraries "$dutch_flag" --libraries "$lib_flag" --libraries "$tick_flag" --libraries "$ordering_flag" --libraries "$bitmap_flag" --libraries "$eligible_flag")
    [[ "$name" == "IncomingMatching" ]] && extra+=(--libraries "$lib_flag" --libraries "$tick_flag" --libraries "$bitmap_flag" --libraries "$eligible_flag" --libraries "$ordering_flag")
    [[ "$name" == "AsyncMatching" ]] && extra+=(--libraries "$tick_flag" --libraries "$ordering_flag" --libraries "$bitmap_flag" --libraries "$eligible_flag")
    [[ "$name" == "PriorityFeeUpdates" ]] && extra+=(--libraries "$eligible_flag")
    echo "== $name @ $addr"
    forge verify-contract --chain "$chain_id" --verifier sourcify --watch ${extra[@]+"${extra[@]}"} "$addr" "$target" \
      || echo "   Sourcify verification failed for $name (see above)." >&2
    if [[ -n "$explorer_url" ]]; then
      forge verify-contract --chain "$chain_id" --verifier blockscout --verifier-url "$explorer_url/api?" ${extra[@]+"${extra[@]}"} "$addr" "$target" \
        || echo "   Blockscout submission failed for $name (the explorer API may sit behind a bot challenge); upload $out_dir/$name.json manually at $explorer_url/address/$addr#code." >&2
    fi
    forge verify-contract --chain "$chain_id" --show-standard-json-input ${extra[@]+"${extra[@]}"} "$addr" "$target" > "$out_dir/$name.json"
  }
  verify_one TickPrice "$tick_addr" src/libraries/TickPrice.sol:TickPrice ""
  verify_one DynamicFeeOrdering "$ordering_addr" src/libraries/DynamicFeeOrdering.sol:DynamicFeeOrdering ""
  verify_one TickBitmap "$bitmap_addr" src/libraries/TickBitmap.sol:TickBitmap ""
  verify_one EligiblePrice "$eligible_addr" src/libraries/EligiblePrice.sol:EligiblePrice ""
  verify_one PriorityFeeUpdates "$topup_addr" src/libraries/PriorityFeeUpdates.sol:PriorityFeeUpdates ""
  verify_one MultiAsset "$multiasset_addr" src/libraries/MultiAsset.sol:MultiAsset ""
  verify_one DutchAuction "$dutch_addr" src/libraries/DutchAuction.sol:DutchAuction ""
  verify_one AsyncMatching "$lib_addr" src/libraries/AsyncMatching.sol:AsyncMatching ""
  verify_one IncomingMatching "$incoming_addr" src/libraries/IncomingMatching.sol:IncomingMatching ""
  verify_one ApoloSwap "$hook_addr" src/ApoloSwap.sol:ApoloSwap "$hook_args"
  verify_one Router "$router_addr" src/Router.sol:Router "$router_args"
  verify_one FeeVault "$vault_addr" src/FeeVault.sol:FeeVault "$vault_args"
  echo "Standard JSON inputs written to $out_dir for manual verification."
  exit 0
fi

# ---- Pure tick-price library ---------------------------------------------------------------
tick_init_code="$(forge inspect src/libraries/TickPrice.sol:TickPrice bytecode)"
tick_salt="$(cast keccak "apoloswap.v2.TickPrice")"
tick_addr="$(cast create2 --deployer "$CREATE2_DEPLOYER" --salt "$tick_salt" --init-code-hash "$(cast keccak "$tick_init_code")" | awk '/Address:/ {print $2} /^0x/ {print $1}' | tail -1)"
tick_flag="src/libraries/TickPrice.sol:TickPrice:$tick_addr"
if ! has_code "$tick_addr"; then
  if [[ "$mode" == "broadcast" ]]; then
    DEPLOY_DRY_RUN=false forge script "$ROOT_DIR/script/00_DeployTickPrice.s.sol" \
      --rpc-url "$RPC_URL" --sender "$OWNER" --broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"}
    wait_for_code "$tick_addr" || { echo "TickPrice deployment missing" >&2; exit 1; }
  else
    DEPLOY_DRY_RUN=true forge script "$ROOT_DIR/script/00_DeployTickPrice.s.sol" --rpc-url "$RPC_URL" --sender "$OWNER"
  fi
fi

# ---- Dynamic fee ordering library (linked into AsyncMatching) -------------------------------
ordering_init_code="$(forge inspect src/libraries/DynamicFeeOrdering.sol:DynamicFeeOrdering bytecode)"
ordering_salt="$(cast keccak "apoloswap.v2.DynamicFeeOrdering")"
ordering_addr="$(cast create2 --deployer "$CREATE2_DEPLOYER" --salt "$ordering_salt" --init-code-hash "$(cast keccak "$ordering_init_code")" | awk '/Address:/ {print $2} /^0x/ {print $1}' | tail -1)"
ordering_flag="src/libraries/DynamicFeeOrdering.sol:DynamicFeeOrdering:$ordering_addr"
if ! has_code "$ordering_addr"; then
  if [[ "$mode" == "broadcast" ]]; then
    DEPLOY_DRY_RUN=false forge script "$ROOT_DIR/script/00_DeployDynamicFeeOrdering.s.sol" \
      --rpc-url "$RPC_URL" --sender "$OWNER" --broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"}
    wait_for_code "$ordering_addr" || { echo "DynamicFeeOrdering deployment missing" >&2; exit 1; }
  else
    DEPLOY_DRY_RUN=true forge script "$ROOT_DIR/script/00_DeployDynamicFeeOrdering.s.sol" --rpc-url "$RPC_URL" --sender "$OWNER"
  fi
fi

# ---- Book index libraries -------------------------------------------------------------------
# These have no external links. Predict and deploy them before linking the matcher and hook.
for index_library in TickBitmap EligiblePrice; do
  index_target="src/libraries/$index_library.sol:$index_library"
  index_code="$(forge inspect "$index_target" bytecode)"
  index_salt="$(cast keccak "apoloswap.v2.$index_library")"
  index_addr="$(cast create2 --deployer "$CREATE2_DEPLOYER" --salt "$index_salt" --init-code-hash "$(cast keccak "$index_code")" | awk '/Address:/ {print $2} /^0x/ {print $1}' | tail -1)"
  if [[ "$index_library" == "TickBitmap" ]]; then
    bitmap_flag="$index_target:$index_addr"
  else
    eligible_flag="$index_target:$index_addr"
  fi
  if ! has_code "$index_addr"; then
    if [[ "$mode" == "broadcast" ]]; then
      DEPLOY_DRY_RUN=false forge script "$ROOT_DIR/script/00_Deploy$index_library.s.sol" \
        --rpc-url "$RPC_URL" --sender "$OWNER" --broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"}
      wait_for_code "$index_addr" || { echo "$index_library deployment missing" >&2; exit 1; }
    else
      DEPLOY_DRY_RUN=true forge script "$ROOT_DIR/script/00_Deploy$index_library.s.sol" --rpc-url "$RPC_URL" --sender "$OWNER"
    fi
  fi
done

# ---- Priority fee amendments (linked to EligiblePrice) --------------------------------------
topup_init_code="$(forge inspect src/libraries/PriorityFeeUpdates.sol:PriorityFeeUpdates bytecode --libraries "$eligible_flag")"
topup_salt="$(cast keccak "apoloswap.v2.PriorityFeeUpdates")"
topup_addr="$(cast create2 --deployer "$CREATE2_DEPLOYER" --salt "$topup_salt" --init-code-hash "$(cast keccak "$topup_init_code")" | awk '/Address:/ {print $2} /^0x/ {print $1}' | tail -1)"
topup_flag="src/libraries/PriorityFeeUpdates.sol:PriorityFeeUpdates:$topup_addr"
if ! has_code "$topup_addr"; then
  if [[ "$mode" == "broadcast" ]]; then
    DEPLOY_DRY_RUN=false forge script "$ROOT_DIR/script/00_DeployPriorityFeeUpdates.s.sol" --libraries "$eligible_flag" \
      --rpc-url "$RPC_URL" --sender "$OWNER" --broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"}
    wait_for_code "$topup_addr" || { echo "PriorityFeeUpdates deployment missing" >&2; exit 1; }
  else
    DEPLOY_DRY_RUN=true forge script "$ROOT_DIR/script/00_DeployPriorityFeeUpdates.s.sol" --libraries "$eligible_flag" --rpc-url "$RPC_URL" --sender "$OWNER"
  fi
fi

# ---- Multi-asset module: pool setup and flash fills (linked to EligiblePrice) ---------------
multiasset_init_code="$(forge inspect src/libraries/MultiAsset.sol:MultiAsset bytecode --libraries "$eligible_flag")"
multiasset_salt="$(cast keccak "apoloswap.v2.MultiAsset")"
multiasset_addr="$(cast create2 --deployer "$CREATE2_DEPLOYER" --salt "$multiasset_salt" --init-code-hash "$(cast keccak "$multiasset_init_code")" | awk '/Address:/ {print $2} /^0x/ {print $1}' | tail -1)"
multiasset_flag="src/libraries/MultiAsset.sol:MultiAsset:$multiasset_addr"
if ! has_code "$multiasset_addr"; then
  if [[ "$mode" == "broadcast" ]]; then
    DEPLOY_DRY_RUN=false forge script "$ROOT_DIR/script/00_DeployMultiAsset.s.sol" --libraries "$eligible_flag" \
      --rpc-url "$RPC_URL" --sender "$OWNER" --broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"}
    wait_for_code "$multiasset_addr" || { echo "MultiAsset deployment missing" >&2; exit 1; }
  else
    DEPLOY_DRY_RUN=true forge script "$ROOT_DIR/script/00_DeployMultiAsset.s.sol" --libraries "$eligible_flag" --rpc-url "$RPC_URL" --sender "$OWNER"
  fi
fi

# ---- Dutch auction module (no linked libraries) -----------------------------------------------
dutch_init_code="$(forge inspect src/libraries/DutchAuction.sol:DutchAuction bytecode)"
dutch_salt="$(cast keccak "apoloswap.v2.DutchAuction")"
dutch_addr="$(cast create2 --deployer "$CREATE2_DEPLOYER" --salt "$dutch_salt" --init-code-hash "$(cast keccak "$dutch_init_code")" | awk '/Address:/ {print $2} /^0x/ {print $1}' | tail -1)"
dutch_flag="src/libraries/DutchAuction.sol:DutchAuction:$dutch_addr"
if ! has_code "$dutch_addr"; then
  if [[ "$mode" == "broadcast" ]]; then
    DEPLOY_DRY_RUN=false forge script "$ROOT_DIR/script/00_DeployDutchAuction.s.sol" \
      --rpc-url "$RPC_URL" --sender "$OWNER" --broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"}
    wait_for_code "$dutch_addr" || { echo "DutchAuction deployment missing" >&2; exit 1; }
  else
    DEPLOY_DRY_RUN=true forge script "$ROOT_DIR/script/00_DeployDutchAuction.s.sol" --rpc-url "$RPC_URL" --sender "$OWNER"
  fi
fi

# ---- AsyncMatching library ------------------------------------------------------------------
# Deterministic address: CREATE2 via the shared deployer with the salt in 00_DeployMatchingLibrary.
lib_init_code="$(forge inspect src/libraries/AsyncMatching.sol:AsyncMatching bytecode --libraries "$tick_flag" --libraries "$ordering_flag" --libraries "$bitmap_flag" --libraries "$eligible_flag")"
lib_salt="$(cast keccak "apoloswap.v2.AsyncMatching")"
lib_predicted="$(cast create2 --deployer "$CREATE2_DEPLOYER" --salt "$lib_salt" --init-code-hash "$(cast keccak "$lib_init_code")" | awk '/Address:/ {print $2} /^0x/ {print $1}' | tail -1)"
if [[ -n "${ASYNC_MATCHING_LIBRARY_ADDRESS:-}" && "$ASYNC_MATCHING_LIBRARY_ADDRESS" != "0x0000000000000000000000000000000000000000" ]]; then
  has_code "$ASYNC_MATCHING_LIBRARY_ADDRESS" || { echo "Refusing: ASYNC_MATCHING_LIBRARY_ADDRESS $ASYNC_MATCHING_LIBRARY_ADDRESS has no code on $chain_name." >&2; exit 1; }
  # A previous library can have code but interpret Book storage using the old radix layout.
  [[ "$(cast to-check-sum-address "$ASYNC_MATCHING_LIBRARY_ADDRESS")" == "$(cast to-check-sum-address "$lib_predicted")" ]] \
    || { echo "Refusing: AsyncMatching override does not match this build and its linked libraries." >&2; exit 1; }
  lib_addr="$ASYNC_MATCHING_LIBRARY_ADDRESS"
  echo "Using pre-deployed AsyncMatching at $lib_addr."
else
  lib_addr="$lib_predicted"
  if has_code "$lib_addr"; then
    echo "AsyncMatching already deployed at $lib_addr."
  elif [[ "$mode" == "broadcast" ]]; then
    echo "Deploying AsyncMatching to $lib_addr on $chain_name ($chain_id) from $OWNER."
    DEPLOY_DRY_RUN=false forge script "$ROOT_DIR/script/00_DeployMatchingLibrary.s.sol" --libraries "$tick_flag" --libraries "$ordering_flag" --libraries "$bitmap_flag" --libraries "$eligible_flag" \
      --rpc-url "$RPC_URL" --sender "$OWNER" --broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"}
    wait_for_code "$lib_addr" || { echo "AsyncMatching has no code at $lib_addr after broadcast." >&2; exit 1; }
  else
    echo "AsyncMatching will be deployed to $lib_addr (simulating)."
    DEPLOY_DRY_RUN=true forge script "$ROOT_DIR/script/00_DeployMatchingLibrary.s.sol" --libraries "$tick_flag" --libraries "$ordering_flag" --libraries "$bitmap_flag" --libraries "$eligible_flag" --rpc-url "$RPC_URL" --sender "$OWNER"
  fi
fi

# ---- incoming-order library (links the existing matcher and index helpers) ---------------------
incoming_links=(--libraries "src/libraries/AsyncMatching.sol:AsyncMatching:$lib_addr" --libraries "$tick_flag" --libraries "$ordering_flag" --libraries "$bitmap_flag" --libraries "$eligible_flag")
incoming_init_code="$(forge inspect src/libraries/IncomingMatching.sol:IncomingMatching bytecode "${incoming_links[@]}")"
incoming_salt="$(cast keccak "apoloswap.v2.IncomingMatching")"
incoming_addr="$(cast create2 --deployer "$CREATE2_DEPLOYER" --salt "$incoming_salt" --init-code-hash "$(cast keccak "$incoming_init_code")" | awk '/Address:/ {print $2} /^0x/ {print $1}' | tail -1)"
incoming_flag="src/libraries/IncomingMatching.sol:IncomingMatching:$incoming_addr"
if has_code "$incoming_addr"; then
  echo "IncomingMatching already deployed at $incoming_addr."
elif [[ "$mode" == "broadcast" ]]; then
  DEPLOY_DRY_RUN=false forge script "$ROOT_DIR/script/00_DeployIncomingMatching.s.sol" "${incoming_links[@]}" \
    --rpc-url "$RPC_URL" --sender "$OWNER" --broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"}
  wait_for_code "$incoming_addr" || { echo "IncomingMatching deployment missing" >&2; exit 1; }
else
  DEPLOY_DRY_RUN=true forge script "$ROOT_DIR/script/00_DeployIncomingMatching.s.sol" "${incoming_links[@]}" --rpc-url "$RPC_URL" --sender "$OWNER"
fi

# ---- hook + router ----------------------------------------------------------------------------
forge_args=(
  script "$ROOT_DIR/script/01_DeployHook.s.sol"
  --rpc-url "$RPC_URL"
  --ffi
  --sender "$OWNER"
  --libraries "src/libraries/AsyncMatching.sol:AsyncMatching:$lib_addr"
  --libraries "$tick_flag"
  --libraries "$ordering_flag"
  --libraries "$bitmap_flag"
  --libraries "$eligible_flag"
  --libraries "$topup_flag"
  --libraries "$multiasset_flag"
  --libraries "$dutch_flag"
  --libraries "$incoming_flag"
)
if [[ "$mode" == "broadcast" ]]; then
  forge_args+=(--broadcast "${signer_args[@]}" ${gas_flags[@]+"${gas_flags[@]}"})
  export DEPLOY_DRY_RUN=false
  echo "Broadcasting ApoloSwap + Router on $chain_name ($chain_id) from $OWNER."
else
  export DEPLOY_DRY_RUN=true
  echo "Dry run on $chain_name ($chain_id) as $OWNER: no transactions will be broadcast."
fi
forge "${forge_args[@]}"

if [[ "$mode" == "broadcast" ]]; then
  python3 "$ROOT_DIR/script/sync-deployment-record.py" \
    --chain-id "$chain_id" \
    --registry "$registry" \
    --broadcast "$ROOT_DIR/broadcast/01_DeployHook.s.sol/$chain_id/run-latest.json"
  echo "Deployed. Next: '$0 $CHAIN_KEY verify', then initialize a pool with script/02_InitializePool.s.sol (never pair the native currency on chains whose gas token has an ERC-20 twin, e.g. Arc)."
fi
