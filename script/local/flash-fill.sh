#!/usr/bin/env bash
# End-to-end flash fill on the local anvil stack. Run script/local/up.sh first.
#
#   script/local/flash-fill.sh        venue pool + PoolArbFiller + a resting maker ask, then flash-fill it
#   script/local/flash-fill.sh fill   only the fill (the maker's latest order since setup)
#   script/local/flash-fill.sh short  a venue with no spread: the fill must revert with RouteShort
#
# Account 0 fills holding no USDC or tETH: the Router credits it the maker's tETH, it sells that on a hookless
# pool priced slightly higher, pays the maker from the proceeds and keeps the rest. Chain 31337 only.
# Tune with VENUE_TICKS (default 60, ~0.6%), VENUE_FEE (pips, default 500) and ASK_USDC (default 2505000000).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STATE="$ROOT/.local"
PORT="${PORT:-18547}"
RPC="http://127.0.0.1:$PORT"
[[ -f "$STATE/addresses.env" ]] || { echo "No local stack: run script/local/up.sh first." >&2; exit 1; }
[[ "$(cast chain-id --rpc-url "$RPC")" == 31337 ]] || { echo "Refusing: $RPC is not chain 31337." >&2; exit 1; }
# shellcheck disable=SC1091
source "$STATE/addresses.env"
export POOL_MANAGER HOOK ROUTER USDC ASSET
cd "$ROOT"

run() {
  forge script script/local/FlashFill.s.sol --sig "$1" --rpc-url "$RPC" --broadcast --slow \
    --disable-code-size-limit >"$STATE/flash-fill.log" 2>&1 || true
  if ! grep -q "ONCHAIN EXECUTION COMPLETE & SUCCESSFUL" "$STATE/flash-fill.log"; then
    grep -E "Error|revert|Revert" "$STATE/flash-fill.log" | tail -5 >&2
    echo "flash-fill $1 failed; full log: $STATE/flash-fill.log" >&2
    exit 1
  fi
  sed -n '/== Logs ==/,/^$/p' "$STATE/flash-fill.log" | sed '1d'
}

if [[ "${1:-}" == "short" ]]; then
  # Its own fee tier so it gets a fresh venue pool at the hook pool's price.
  VENUE_TICKS=0 VENUE_FEE=3000 run "run()"
  if forge script script/local/FlashFill.s.sol --sig "fill()" --rpc-url "$RPC" --disable-code-size-limit \
    >"$STATE/flash-fill.log" 2>&1; then
    echo "Expected the fill to revert, but it succeeded." >&2; exit 1
  fi
  grep -q "RouteShort" "$STATE/flash-fill.log" ||
    { echo "Fill failed, but not with RouteShort; log: $STATE/flash-fill.log" >&2; exit 1; }
  echo "  Fill refused: RouteShort (the venue cannot cover the maker's ask). Nothing was broadcast."
  exit 0
fi
[[ "${1:-}" == "fill" ]] || run "run()"
run "fill()"
