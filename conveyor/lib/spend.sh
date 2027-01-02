# SPDX-License-Identifier: Apache-2.0
# The dollars of steps at list price (dashboard_limit.py work, the Board's price table with the prices in force over it):
# steps [{step, model, usage, tokens, ...}] as a JSON array on stdin; null when one of them has no price, or the price
# could not be read. spent() and replayusd() (lib/replay.sh) price with it. stepswork prints the pricer's whole answer,
# {usd, state, unpriced, basis} (usd the priced steps' sum, unpriced how many have no price), or nothing when it failed. stepswork floor prices a step whose usage was read in part (unread: a try's usage unknown) at the usage it counted, unrounded (exact: true), as the pricer leaves such an estimate out and otherwise rounds to 4 places: what a build's cap (usdleft()) takes as spent at least. Each try on another model it holds (alsoUsed: APIFOLD, BOTHTRIES) is a step of its own there, as the pricer prices it on an unread step (bug: floor dropped those tries, as the pricer reads alsoUsed only with unread set).
# With CONVEYOR_STDB_SOCK set and CONVEYOR_STDB_DIRECT not, the daemon on that socket prices them (its module work). When
# none listens there (69), or one fails before its whole answer came (the loop kills a stuck one: recordretry(),
# lib/runjobs.sh), dashboard_limit.py prices the same steps: a price changes no state, so it is safe to ask again. Bug: a
# daemon killed during usdstop()'s call gave no price, and an issue at its dollar limit started a session.
stepswork() { # [floor]
  local pp part out rc
  pricesget pp || pp='{}'
  part=$(jq -c --argjson p "$pp" --arg f "${1:-}" '{steps: (if $f == "floor" then map(. as $s | del(.unread, .alsoUsed), (if (($s.unread | strings) // "") != "" then $s.alsoUsed | arrays | .[] | objects | select((.usage | type) == "object") | {step: $s.step, model, usage, stats, time: $s.time} else empty end)) else . end), live: null, prices: $p, exact: ($f == "floor")}' 2>/dev/null) && [ -n "$part" ] || return 1
  if [ -n "${CONVEYOR_STDB_SOCK:-}" ] && [ -z "${CONVEYOR_STDB_DIRECT:-}" ]; then
    if out=$(stdbrpc work "$CONVEYOR_STDB_SOCK" 0 / <<<"$part"); then printf '%s' "$out"; return; else rc=$?; fi
    [ "$rc" = 69 ] || echo "conveyor: the record server did not price the steps (exit $rc): dashboard_limit.py prices them now" >&2
  fi
  python3 "$CODE/../.claude/scripts/dashboard_limit.py" work <<<"$part" 2>/dev/null
}
stepsusd() {
  local u; u=$(stepswork | jq -c 'if .state == "known" then .usd else null end' 2>/dev/null) || u=''
  printf '%s\n' "${u:-null}"
}

# Outside-card calls use the Board's build_host_cost ledgers. Write one complete line per call.
callspend() { # <ledger> <step JSON> [<of>]
  local step usd of=${3:-}
  step=$(jq -ce --arg now "$(clock)" --arg of "$of" '{step: "judge", time: $now, model, cli, effort, sec, usage, tokens, stats, unread, alsoUsed, of: (if $of != "" then $of else .of end)} | del(.[] | nulls)' <<<"$2") &&
    usd=$(stepsusd <<<"[$step]") &&
    mkdir -p "$ST" &&
    jq -c --argjson usd "$usd" '{time, step: ., usd: $usd}' <<<"$step" >> "$ST/$1-spend.jsonl" ||
    { echo "conveyor: cannot record $1 usage in $ST/$1-spend.jsonl" >&2; return 1; }
  CALLSPEND_STEP=$step CALLSPEND_USD=$usd
}

askspend() { # <ledger> <cli> <folder> <model> <effort> <seconds>
  local use
  use=$(askuse "${@:2}") && callspend "$1" "$use"
}
