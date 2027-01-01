#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The usage limit and list-price cost. The usage read is Claude's own quota reading, the statusline's source, never a
# model call; dashboard_limit.py owns the math and keeps the only percent history there is, in cache/. The reading is
# one account's: after a switch the cached one and its retry deadline are dropped, so neither the other
# account's figure nor its 429 holds off this collect's read; each account's own 429 deadline, kept by
# dashboard_limit.py per account, still does. Prints {limit, error, accounts}.
# The Claude accounts of the Conveyor host (its host file's accounts and its own default login), each with its own
# usage, as the host's dashboard_limit.py reads them; over ssh to host.json's target, as conveyor() checks the host file.
# Prints the list.
hostaccounts() {
  local host main engine target recs why remote
  hostof && [ -n "$target" ] || { echo "no Conveyor host is named" >&2; return 1; }
  onhost "python3 $(jq -rn --arg p "$main" '$p | @sh')/.claude/scripts/dashboard_limit.py accounts \"\${XDG_CACHE_HOME:-\$HOME/.cache}/conveyor/accounts\"" | jq -ce 'arrays'
}
# Every Claude account the Board can read, each with its own usage: this machine's (dashboard_limit.py accounts, the
# account in use from claude-usage, which limit() has just read) and the
# Conveyor host's (hostaccounts, asked at most once a TTL: cached). Prints {here, host: {name, accounts, error}}. The
# emails are for the page alone.
accounts() {
  local here acc st host main engine target recs why remote
  # The account in use is shown from limit()'s reading, never read a second time (a second read kept it refused, 429).
  here=$(python3 "$HERE/dashboard_limit.py" accounts "$ACCTS" "$CACHE/claude-usage" 2>/dev/null | jq -ce 'arrays') || here=null
  # On one machine (the host file names no build machine: hostof) the Conveyor host is this machine: its accounts are
  # the ones just read, listed once, as the host's (no name: the page says "this machine"), so each shows what the
  # cards use it for.
  hostof
  if [ -z "$remote" ]; then
    jq -cn --argjson h "$here" '{here: [], host: {name: null, accounts: $h,
      error: (if $h == null then "the accounts on this machine were not read" else null end)}}'
    return 0
  fi
  acc=$(cached host-accounts hostaccounts) || acc=''
  st=$(cat "$RUN/st-host-accounts")
  jq -cn --argjson h "$here" --argjson a "${acc:-null}" --arg st "$st" --rawfile why "$RUN/why-host-accounts" --arg n "$host" \
    '{here: $h, host: {name: (if $n == "" then null else $n end), accounts: $a,
      error: (if $st == "fresh" then null elif $st == "stale" then "the accounts on the host were not read again (\($why)); showing the last read" else "the accounts on the host were not read: \($why)" end)}}'
}
# sync_outside_cost <limit-build-json> -- write today's outside-cost.json to each build-host record whose figures
# ({day, usd, unpriced}) changed since the last successful write ($CACHE/outside-cost-sent.json), and outside-models.json
# beside it, the model IDs its Foreman and lanes ran this week (noprice(), conveyor/lib/control.sh), when those did: a
# file of its own, as an older engine refuses an outside-cost.json with another key. Atomic write per file
# via temp file and mv inside one batched onhost() call (local or SSH). Failures log to stderr and retry next cycle.
sync_outside_cost() {
  local payload=$1 host main engine target recs why remote sent="$CACHE/outside-cost-sent.json" prev='{}' plan cmd next
  hostof 2>/dev/null || return 0
  [ ! -s "$sent" ] || prev=$(jq -ce 'objects' "$sent" 2>/dev/null) || prev='{}'
  plan=$(jq -ce --argjson recs "$recs" --argjson prev "$prev" '
    (.outsideLimit | if type == "object" then . else {} end) as $lim
    | (.outsideModels | if type == "object" then . else {} end) as $ran
    | reduce ($recs[]) as $r ({cmds: [], next: $prev};
        ($lim[$r.repo] | if type == "object" then . else null end) as $v
        | ($prev[$r.repo] // {}) as $was
        | ($ran[$r.repo] // (if $was.models then [] else null end)) as $ms
        | (if $v == null then null else {day: $v.day, usd: $v.usd, unpriced: $v.unpriced} end) as $sig
        | ([(if $sig != null and $sig != ($was | del(.models)) then {name: "outside-cost.json", body: ($v | tojson)} else empty end),
            (if $ms != $was.models then {name: "outside-models.json", body: ($ms | tojson)} else empty end)]) as $files
        | if $files == [] then .
          else .cmds += [{repo: $r.repo, main: $r.main, files: $files}]
            | .next[$r.repo] = (($sig // ($was | del(.models))) + (if $ms == null then {} else {models: $ms} end))
          end)' <<<"$payload" 2>/dev/null) || return 0
  [ "$(jq -r '.cmds | length' <<<"$plan")" -gt 0 ] || return 0
  cmd=$(jq -r --arg e "$engine/conveyor/conveyor.sh" '.cmds | map(
    "d=$(CONVEYOR_MAIN=\(.main | @sh) bash \($e | @sh) state-dir) && [ -n \"$d\" ] && mkdir -p \"$d\"" + (.files | map(
      " && printf \"%s\\n\" \(.body | @sh) > \"$d/.\(.name).new.$$\" && mv -f \"$d/.\(.name).new.$$\" \"$d/\(.name)\"") | add)
  ) | join(" && ")' <<<"$plan")
  if onhost "$cmd" >/dev/null 2>"$RUN/err-outside-cost"; then
    next=$(jq -c '.next' <<<"$plan")
    mkdir -p "$CACHE" && printf '%s\n' "$next" > "$sent.new.$$" && mv -f "$sent.new.$$" "$sent"
  else
    echo "dashboard: could not write outside-cost.json on ${host:-host}: $(hostwhy "$RUN/err-outside-cost" $?)" >&2
  fi
}

# limit_prices -- the model prices the 7-day limit counts with, {machine, projects: {repo: ...}}: the machine's list and
# each project's own prices in force, as the host's snapshot of each project gives them (pricelists(),
# conveyor/pylib/snapshot/parts.py), each with its earlier prices under the key "" (conveyor/pylib/hostprices.py). A
# project whose snapshot has no prices is said on stderr: its Foreman and lanes count at the machine's.
limit_prices() {
  local out
  out=$(jq -c 'def old($was): if $was then . + {"": {was: $was}} else . end;
    [.records[]? | select(.snap | type == "object" and has("prices")) | {repo, p: .snap.prices}] as $all
    | [$all[] | select(.p | type == "object")] as $read
    | if $all != [] and $read == [] then error("no record gives its prices") else
        {machine: ($read[0].p // {overrides: {}} | if .machine then .machineWas as $w | .machine | old($w) else .was as $w | .overrides | old($w) end),
         projects: ($read | map({key: .repo, value: (.p | .was as $w | .overrides | old($w))}) | from_entries),
         unread: [$all[] | select(.p | type != "object") | .repo]} end' "$RUN/conveyor.json" 2>"$RUN/err-prices") \
    || { echo "dashboard: the 7-day limit counts without your model prices: $(tail -n 1 "$RUN/err-prices")" >&2; echo '{}'; return; }
  jq -r '.unread[] | "dashboard: the Foreman and the lanes of \(.) count at the machine'"'"'s model prices: its own did not read"' <<<"$out" >&2
  printf '%s\n' "$out"
}

limit() {
  ensure_workspaces
  ensure_scratch
  local st have now_in_use out acc why prices cx=${CODEX_HOME:-$HOME/.codex}/sessions
  local -x PP_LIMIT_READINGS="$RUN/usage.json"
  python3 "$HERE/dashboard_limit.py" account "$RUN/conveyor.json" "$NOW" > "$PP_LIMIT_READINGS"
  have=$(jq -r '.account.folder // empty' "$CACHE/claude-usage" 2>/dev/null)
  now_in_use=$(jq -r .account.folder "$PP_LIMIT_READINGS")
  # A reading of another account goes, with the retry deadline. A deadline beside no reading of an account goes too:
  # it cannot be told whose it is (a 429 of the account switched from would hold the read of the one in use back).
  why=''
  if [ -z "$now_in_use" ]; then
    st=not-measured
    why='the Board could not read the usage accounts'
  else
    if [ -z "$have" ]; then rm -f "$CACHE/claude-usage.retry"
    elif [ "$have" != "$now_in_use" ]; then rm -f "$CACHE/claude-usage" "$CACHE/claude-usage.retry"; fi
    if jq -e .skip "$PP_LIMIT_READINGS" >/dev/null; then
      st=fresh
    else
      # Fetch keeps the account's own retry deadline across switches.
      cached claude-usage python3 "$HERE/dashboard_limit.py" fetch "$now_in_use" "$ACCTS" > /dev/null
      st=$(cat "$RUN/st-claude-usage")
      why=$(cat "$RUN/why-claude-usage")
    fi
  fi
  acc=$(accounts) || acc=null
  # A refusal belongs in the log, including one on a second login or the build machine.
  acc=$(jq -c --slurpfile usage "$PP_LIMIT_READINGS" '(.here[]?, .host.accounts[]?) |=
    (if (.error // "" | contains("(429)")) then
       (.error + "\n" | stderr) as $logged
       | .error = (if .readAt or (.email and $usage[0].claude[.email]) then null else "The usage read was refused." end)
     else . end)' <<<"$acc") || return 1
  # The owner's model prices, added models and aliases win over the built-in table here too (use_prices). Read on a line
  # of its own, so what it says goes to the Board's log and not to err-limit.
  prices=$(limit_prices) || prices='{}'
  if out=$(PP_HOST="$HOST_FILE" PP_SCRATCH=$PP_SCRATCH PP_PRICES=$prices python3 "$HERE/dashboard_limit.py" build "$st" "$CACHE/claude-usage" "$NOW" "$CACHE" "$HOME/.claude/projects" "$cx" "$PP_MAIN" ${PP_WORKSPACES:+"$PP_WORKSPACES"} 2>"$RUN/err-limit") \
      && jq -e 'objects' >/dev/null 2>&1 <<<"$out"; then
    sync_outside_cost "$out"
    jq -c --arg st "$st" --arg why "$why" --argjson now "$NOW" --argjson acc "$acc" 'del(.outsideLimit, .outsideModels) | (.codex | objects) |= del(.history)
      | ($why | contains("(429)")) as $refused
      | (.fromHost and .readAt) as $host
      | del(.fromHost)
      | (if $refused or ($host and $why != "") then ($why + "\n" | stderr) else null end) as $logged
      | (if $host or ($refused and .readAt) then (if $now - (.readAt | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) < 1800 then "fresh" else "stale" end) else $st end) as $reading
      | {limit: (. + {reading: $reading}), error: (if $host or $reading == "fresh" then null
          elif $refused then (if .readAt then null else "The usage read was refused." end)
          elif $st == "stale" then "the usage read failed (\($why)); showing the last reading" else "the usage limit was not read: \($why)" end), accounts: $acc}' <<<"$out"
  else jq -cn --arg e "$(tail -n 1 "$RUN/err-limit" | cut -c1-200)" --argjson acc "$acc" '{limit: null, error: ("the usage limit could not be built" + (if $e == "" then "" else ": " + $e end)), accounts: $acc}'; fi
}
