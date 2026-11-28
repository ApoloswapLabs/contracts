#!/usr/bin/env bash
# Elysium mainnet (99901). Gas is HYPE. Uniswap v4 PoolManager and bridged USDC are already
# on the chain (see script/config/chains.json, key "elysium"). Thin wrapper over deploy.sh.
#
#   script/deploy-elysium.sh              # dry-run: simulate, mine the hook salt, send nothing
#   script/deploy-elysium.sh broadcast    # deploy libraries, hook and Router
#   script/deploy-elysium.sh verify       # publish sources after a broadcast
set -euo pipefail
exec "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/deploy.sh" elysium "$@"
