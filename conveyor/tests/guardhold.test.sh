#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the usage guard's word while it holds back the picks (issue 1999). Bug: with the weekly reading at the
# guard (`control guard`), the loop picked no new card and said why nowhere: not in its log, not in health (so not in
# `foreman status`). guardhold() (lib/control.sh) gives the line; the loop log says it once as a hold starts and once as
# it ends (guardtell(), lib/control.sh, at each turn of the loop), and health gives it as guard.said while the hold stands.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/reviewacct.sh"

# A weekly guard that is off must not let a burst start more cards or stop one already running.
t_guardburst() {
  local p rc
  setup "[$(issue 5 2026-01-01 P2)]"
  loop control | jq -e 'has("guard5h") and .guard5h == null' >/dev/null || fail "five-hour guard on by default"
  for p in 0 101; do
    rc=0
    loop control guard-5h "$p" >/dev/null 2>&1 || rc=$?
    [ "$rc" = 2 ] || fail "guard-5h $p exited $rc"
  done
  loop control guard off >/dev/null && loop control guard-5h 80 >/dev/null || fail "five-hour guard refused"
  tune '.tunables.limitTtl = 0'
  export CONVEYOR_LIMIT_CMD='exit 1'
  jq -cn '{time:(now|todate),pct:20,fiveHourPct:85,fiveHourResetsAt:(now+3600|todate)}' > "$ST/limit.jsonl"
  sleep 600 & p=$! # sleep: stand-in for the card process that turnended must leave alone
  fx_in "declare -A mine=([$p]='c20260101T000000-t-7 7') took=() ranon=() kids=()
    c=\$(ctl); r=\$(guardread \"\$c\" ask); now=\$(state \"\$c\" \"\$r\")
    turnended
    [ \"\$now\" = 'paused by guard' ] && kill -0 $p"
  kill "$p" 2>/dev/null
  wait "$p" 2>/dev/null || :
  [ "$RC" = 0 ] || fail "burst failed to hold only new picks: $(cat "$T/$CASE/run.out")"
  for p in stale below reset missing; do
    jq -cn --arg p "$p" '{time:(now - (if $p == "stale" then 7200 else 0 end)|todate),pct:20,
      fiveHourPct:(if $p == "below" then 79 else 85 end),
      fiveHourResetsAt:(now + (if $p == "reset" then -60 else 3600 end)|todate)}
      | if $p == "missing" then del(.fiveHourPct) else . end' >> "$ST/limit.jsonl"
    loop health | jq -e --arg p "$p" 'if $p == "stale" then .state == "paused by guard" and .guard.state == "stale-held"
      else .state == "running" and ($p != "missing" or .guard.fiveHourAvailable == false) end' >/dev/null || fail "wrong health for $p"
    fx_in 'drypick "$STUB/issues.json" "${CONTROL%/*}"'
    [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$([ "$p" = stale ] || echo 5)" ] || fail "$p pick: $(cat "$T/$CASE/run.out")"
  done
  ctlrec guard-5h off | jq -e '.guard5h == null' >/dev/null || fail "guard-5h off refused"
}

# The weekly leader hid the reviewer's burst, including when only one issue used that reviewer.
t_guardleaders() {
  local h reset
  reviewacctsetup "[$(issue 10 2026-01-01 P2)]"
  ctl guard 98 >/dev/null && ctl guard-5h 80 >/dev/null && ctl review-account second >/dev/null || fail "guards refused"
  export CONVEYOR_LIMIT_CMD='exit 1'
  reset=$(jq -nr 'now+3600|todate')
  jq -cn --arg reset "$reset" '{time:(now|todate),fiveHourResetsAt:$reset} +
    ({account:"first",pct:70,fiveHourPct:20},{account:"second",pct:30,fiveHourPct:85})' > "$ST/limit.jsonl"
  fx_in 'drypick "$STUB/issues.json" "${CONTROL%/*}"'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "picked through reviewer burst"
  loop run >/dev/null || fail "guarded turn failed" # loop: only a turn records the binding chosen before the pick
  jq -e --arg t "$reset" '[.event,.window,.account,.pct,.threshold,.resetsAt] == ["hold","five_hour","second",85,80,$t]' \
    "$ST/guard-transitions.jsonl" >/dev/null || fail "audit missed the five-hour hold"
  for h in "$(loop health)" "$(snapfresh | jq -c .health)"; do
    jq -e --arg t "$reset" '.state == "paused by guard" and (.guard |
      [.window,.account,.reading,.at,.resetsAt] == ["five_hour","second",85,80,$t] and (.said | contains($t)))' <<<"$h" >/dev/null \
      || fail "wrong binding: $(jq -c .guard <<<"$h")"
  done
  ctl guard 70 >/dev/null
  loop health | jq -e --arg t "$reset" '.guard | [.window,.account,.reading,.at,.fiveHourAt,.fiveHourReading,.fiveHourResetsAt]
    == ["seven_day","first",70,70,80,85,$t]' >/dev/null || fail "weekly hold lost priority or burst details"
  # The session stubs offer no models. Only issue 10 should use the second Claude account.
  ctl guard off >/dev/null && ctl reviewer codex gpt-a >/dev/null && ctl card 10 reviewer claude-sonnet-5-5 >/dev/null || fail "card seat refused"
  fx_in 'c=$(ctl) && [ "$(state "$c" "$(guardread "$c")")" = running ] && cardheld "$c" 10'
  [ "$RC" = 0 ] || fail "card reviewer burst did not hold just its issue"
  # The minute sample dropped the wait cause when the queue called it the usage guard.
  fx_in 'asked >/dev/null && sample 0 4 running; stdb ask samples'
  jq -se 'last.wait == {"10":"guard"}' "$T/$CASE/run.out" >/dev/null || fail "sample lost the reviewer guard wait"
  fx_in 'upnext "$(asked)" "" all | jq -r ".[] | select(.number == 10) | .rule"'
  grep -qxF 'the usage guard' "$T/$CASE/run.out" || fail "the server blamed a weekly guard that was off"
}

# Clearing a burst while the weekly guard is on recorded the weekly reading against the wrong window.
t_guardburstclear() {
  setup '[]'
  export CONVEYOR_LIMIT_CMD='exit 1'
  loop control guard-5h 80 >/dev/null || fail "guard-5h refused"
  jq -cn '{time:(now|todate),pct:30,fiveHourPct:79,fiveHourResetsAt:(now+3600|todate)}' > "$ST/limit.jsonl"
  echo 'five_hour ' > "$ST/guardtold"
  fx_in 'c=$(ctl); r=$(guardread "$c" ask); now=$(state "$c" "$r"); guardtell "" "$r"'
  [ "$RC" = 0 ] && jq -e '[.event,.window,.pct,.threshold] == ["clear","five_hour",79,80]' \
    "$ST/guard-transitions.jsonl" >/dev/null || fail "clear lost the burst reading"
}

# An empty role list restored both seats, and a busy account hid another's reading beyond the 400-line tail.
t_guardhistory() {
  reviewacctsetup '[]'
  ctl review-account second >/dev/null || fail "could not set the reviewer account"
  jq -cn '
    now as $t |
    def reading($a; $p; $age): {account:$a, pct:$p, time:($t - $age | todate)};
    [reading("first"; 40; 60), reading("second"; 98; 30)] as $both |
    {defaults: [{}, $both, ["second",98]],
     empty: [{roles:[]}, $both, null],
     builder: [{roles:["builder"]}, $both, ["first",40]],
     busy: [{}, [reading("first"; 95; 60), (range(450) | reading("second"; 10; 30))], ["first",95]],
     expired: [{}, [reading("second"; 99; 86400) + {resetsAt:($t - 3600 | todate)}, $both[0]], ["first",40]],
     freshExpired: [{}, [reading("second"; 99; 30) + {resetsAt:($t | todate)}, $both[0]], ["first",40]],
     replaced: [{}, [$both[], reading("second"; 55; 10)], ["second",55]]}' > "$STUB/history"
  fx_in '
    c=$(ctl) && modelcatalog catalog || exit 1
    printf "%s\n" "$c" "$catalog" "$EFFORTS" "$LIMIT_OLD" | jq -cs . > "$STUB/settings"
    routesnow() { echo "$route"; }
    for name in $(jq -r "keys[]" "$STUB/history"); do
      dir=$STUB/$name
      mkdir "$dir" || exit 1
      STATE=$dir/cards.jsonl
      LIMIT=$dir/limit.jsonl
      jq -c ".$name[1][]" "$STUB/history" > "$LIMIT" || exit 1
      route=$(jq -c "{subscription: .$name[0]}" "$STUB/history") || exit 1
      guardread "$c" > "$dir/store" || exit 1
      DRYPICK=1 guardread "$c" > "$dir/dry" || exit 1
    done'
  [ "$RC" = 0 ] || fail "shell guard failed: $(cat "$T/$CASE/run.out")"
  PYTHONPATH="$SRC" python3 -S -c 'import json, sys, types
from pathlib import Path
from pylib.snapshot import hostcli
root = Path(sys.argv[1])
c, catalog, efforts, old = json.loads((root / "settings").read_text())
for name, (sub, rows, want) in json.loads((root / "history").read_text()).items():
    d = root / name
    f = types.SimpleNamespace(st=str(d), efforts=efforts, tun=lambda key: old)
    h = hostcli.Host(f, c)
    h.catalog = json.dumps(catalog)
    hostcli.routesnow = lambda f: {"subscription": sub}
    results = {k: json.loads((d / k).read_text() or "null") for k in ("store", "dry")}
    results["snapshot"] = hostcli.guardread(h, ask=False)
    if name == "busy":
        results["telemetry"] = hostcli.lastread(f, "first")
    # Stored guard results omit account. Each timestamp belongs to just one account.
    accounts = {r["time"]: r["account"] for r in rows}
    for reader, result in results.items():
        got = None if result is None else [accounts[result["time"]], result["pct"]]
        if got != want:
            sys.exit(f"{name} {reader}: expected {want}, got {got}")
' "$STUB" || fail "guard history mismatch"
}

# Bugs: the loop log had no line naming the guard for a hold, or one at every turn of it, or one more each time the
# loop restarted (a restart on new code runs run() anew in a new process, turnrestart(), lib/run.sh). The log here is
# what real `run`s write, one turn each, so each turn is a loop of its own, as after a restart. One hold over five
# turns (a reading under the guard, at 62, at 70, at 70 with the guard raised to 60, then two under it) logs exactly one
# start line and one end line; a second hold that ends as the guard is turned off logs one of each too. The start line
# says picks resume once the guard is set above the reading, not once it is raised at all (a guard of 60 still holds).
t_guardlog() {
  local log='' turns='' g line
  reviewacctsetup "[$(issue 5 2026-01-01)]"
  export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  # The first hold crosses the trim threshold. A trim must keep that hold in the newest 1000 lines.
  jq -cn 'range(2000) | {}' > "$ST/guard-transitions.jsonl"
  loop control hold 5 >/dev/null && loop control guard 50 >/dev/null || fail "hold 5 and guard 50 were refused" # nothing to pick: each run is one turn
  for g in 40 62 upgrade 70 second guard=60 70 30 30 - 70 off; do
    case $g in
      # An empty pre-upgrade marker must not add a change or hide the next account switch.
      upgrade) : > "$ST/guardtold"; continue ;;
      -) log+=$'---\n'; continue ;;
      second) ctl account second >/dev/null || fail "could not switch accounts"; continue ;;
      guard=*) loop control guard "${g#guard=}" >/dev/null || fail "control guard ${g#guard=} was refused"; turns+=" $g"; continue ;;
      off) loop control guard off >/dev/null || fail "control guard off was refused" ;;
      *) jq -cn --argjson p "$g" '{seven_day:{utilization:$p, resets_at:
           (if $p == 62 then "2030-01-07T00:00:00Z" else "private prompt user@example.com /tmp/private" end)}}' > "$STUB/limit" ;;
    esac
    turns+=" $g"
    # loop: only run writes the guard transitions across turns. The held issue never changes.
    log+=$(engine_once 'issuesstart() { :; }; asked >/dev/null && run' 2>&1 | grep 'usage guard')$'\n'
  done
  log=$(grep -v '^$' <<<"$log"); one=${log%%$'\n'---*} two=${log#*---$'\n'}
  line='conveyor: picks held by the usage guard: 62% of 50%; picks resume when the weekly reading falls under 50%, or the guard is set above 62% or turned off (conveyor.sh control guard, or Pause at the weekly Claude limit in Rules)'
  [ "$(sed -n 1p <<<"$one")" = "$line (seven_day resets at 2030-01-07T00:00:00Z)" ] && [ "$(wc -l <<<"$one")" = 2 ] \
    && [ "$(sed -n 2p <<<"$one")" = "conveyor: the usage guard no longer holds back the picks: the weekly reading is 30% of 60%" ] \
    || fail "runs at readings and guard changes$turns (guard 50 first) did not log one start line, at 62, and one end line, at 30: $log"
  line=${line//62%/70%}; [ "$(sed -n 1p <<<"$two")" = "${line//50%/60%}" ] \
    && [ "$(sed -n 2p <<<"$two")" = "conveyor: the usage guard no longer holds back the picks" ] && [ "$(wc -l <<<"$two")" = 2 ] \
    || fail "runs at reading 70 under guard 60, then with the guard off, did not log one start line and one end line: $log"
  # A rising reading must not duplicate a hold, hide a switch at equal usage or leak raw reset text.
  jq -Rse 'split("\n")[:-1] | length == 1004 and (.[-5:] | all(. == (fromjson | tojson)) and
    (map(fromjson) | map([.event,.account,.pct,.threshold,.state,.resetsAt]) == [
      ["hold","first",62,50,"fresh","2030-01-07T00:00:00Z"], ["change","second",70,60,"fresh",null],
      ["clear","second",30,60,"fresh",null], ["hold","second",70,60,"fresh",null],
      ["clear","second",null,null,null,null]]
    and all(length == 9 and .window == "seven_day" and (.time | fromdate) and has("ageSec")
      and (if .pct then (.ageSec | type == "number") and .ageSec >= 0 else .ageSec == null end))))' \
    "$ST/guard-transitions.jsonl" >/dev/null || fail "wrong guard history: $(tail -5 "$ST/guard-transitions.jsonl")"
}

# Both writers dropped reset times and five-hour usage. Zero is a reading, and a later weekly-only row replaces it.
t_guardwindows() {
  local h
  setup "[]"
  tune '.tunables.limitTtl = 0'; export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  loop control guard 50 >/dev/null || fail "guard 50 was refused"
  echo '{"seven_day":{"utilization":62,"resets_at":"2030-01-07T00:00:00Z"},"five_hour":{"utilization":0,"resets_at":"2030-01-01T05:00:00Z"}}' > "$STUB/limit"
  h=$(loop health) || fail "health failed"
  jq -e '.pct == 62 and .resetsAt == "2030-01-07T00:00:00Z" and .fiveHourPct == 0 and .fiveHourResetsAt == "2030-01-01T05:00:00Z"' "$ST/limit.jsonl" >/dev/null \
    || fail "reading lost quota fields: $(tail -1 "$ST/limit.jsonl")"
  jq -e '.guard.fiveHourAvailable == true' <<<"$h" >/dev/null || fail "health missed zero usage"
  # The snapshot command asks in Bash and sets GITHUB, which skips the Python writer.
  snapfresh | jq -e '.health.guard.fiveHourAvailable == true' >/dev/null || fail "snapshot missed zero usage"
  jq -se 'length == 2 and (.[1] | del(.time)) == (.[0] | del(.time))' "$ST/limit.jsonl" >/dev/null \
    || fail "snapshot did not save the same quota fields as health"
  echo '{"seven_day":{"utilization":30}}' > "$STUB/limit"
  loop health | jq -e '.guard | .reading == 30 and .fiveHourAvailable == false' >/dev/null || fail "health lost the weekly-only reading"
  snapfresh | jq -e '.health.guard | .reading == 30 and .fiveHourAvailable == false' >/dev/null || fail "snapshot kept old usage"
}

# Bug: health, which `foreman status` reads, did not say the guard held the picks. The reading at the guard gives
# guard.said, with the reading, the guard and when picks resume; a reading under it gives null.
t_guardhealth() {
  setup "[$(issue 5 2026-01-01)]"
  tune '.tunables.limitTtl = 0'; export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  loop control guard 50 >/dev/null || fail "guard 50 was refused"
  echo '{"seven_day":{"utilization":62}}' > "$STUB/limit"
  h=$(loop health) || fail "health failed: $h"
  [ "$(jq -r .state <<<"$h")" = "paused by guard" ] \
    && jq -er '.guard.said | startswith("picks held by the usage guard: 62% of 50%; picks resume when the weekly reading falls under 50%")' <<<"$h" >/dev/null \
    || fail "reading 62 at guard 50: no guard line in health: $(jq -c '[.state, .guard]' <<<"$h")"
  echo '{"seven_day":{"utilization":30}}' > "$STUB/limit"
  h=$(loop health) || fail "health failed: $h"
  [ "$(jq -c '[.state, .guard.said]' <<<"$h")" = '["running",null]' ] || fail "reading 30 under guard 50: the guard line stayed: $(jq -c '[.state, .guard]' <<<"$h")"
}

# Bug it catches (#4511 E14, E16, E18): reading() and hostcli._ask() stamped a card event's reading with now instead of
# its readAt, or dropped fractional seconds from readAt.
t_guardreadat() {
  local want
  setup "[]"
  tune '.tunables.limitTtl = 0'; export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  loop control guard 50 >/dev/null || fail "guard 50 was refused"
  want=$(jq -rn 'now - 120 | floor | todate | sub("Z$"; ".26Z")')
  jq -cn --arg t "$want" '{readAt:$t,seven_day:{utilization:51,resets_at:"2030-01-07T00:00:00Z"}}' > "$STUB/limit"
  loop health >/dev/null || fail "health failed"
  snapfresh >/dev/null || fail "snapshot failed"
  jq -se --arg t "$want" 'length == 2 and all(.[]; .time == $t and .pct == 51)' "$ST/limit.jsonl" >/dev/null \
    || fail "reading did not preserve fractional readAt ($want): $(cat "$ST/limit.jsonl")"
}

# Bug it catches (#4511 E19): cardopen() added accountSig and reviewAccountSig to worktree lines before CardRecord in
# pylib/schema.py listed them, so state.py append refused the line and blocked every card with a logged-in Claude email.
t_cardopenacctsig() {
  local bsig rsig
  reviewacctsetup "[$(issue 5 2026-01-01)]"
  ctl review-account second >/dev/null || fail "review-account second was refused"
  echo '{"oauthAccount":{"emailAddress":"Build@Example.com"}}' > "$T/$CASE/acct1/.claude.json"
  echo '{"oauthAccount":{"emailAddress":"Review@Example.com"}}' > "$T/$CASE/acct2/.claude.json"
  bsig=$(printf '%s' 'build@example.com' | sha256sum | cut -c1-16)
  rsig=$(printf '%s' 'review@example.com' | sha256sum | cut -c1-16)
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cardissueof() { echo "{\"number\":5,\"title\":\"t\",\"labels\":[],\"milestone\":null,\"body\":\"b\"}"; }
    visplan() { :; }; slicepre() { SLICEP=""; }; inherit() { :; }; cardmockup() { :; }; resumeplan() { :; }
    splitcheck() { :; }; modelpick() { :; }; testlinks() { :; }; deps() { return 1; }; block() { echo "block: $4"; }
    c=c20261230T000001-repo-5 n=5 wt=$T/$CASE/wt br="" tip="" mode=off from="" note="" vrule=off rv="" sf="" ib="" inh="" mline="" yfile="" ybase=""
    cardopen'
  jq -e --arg bs "$bsig" --arg rs "$rsig" 'select(.step == "worktree" and .account == "first" and .reviewAccount == "second" and .accountSig == $bs and .reviewAccountSig == $rs)' \
    "$ST/cards.jsonl" >/dev/null || fail "worktree line missing accountSig/reviewAccountSig: out=$(cat "$T/$CASE/run.out") cards=$(cat "$ST/cards.jsonl")"
  ! grep -qi 'example\.com' "$ST/cards.jsonl" || fail "worktree line leaked raw email address: $(cat "$ST/cards.jsonl")"
  python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from pylib import schema; bad = schema.check(open(sys.argv[2], "rb").read().splitlines()); assert not bad, bad' \
    "$SRC" "$ST/cards.jsonl" || fail "schema.check refused worktree line with accountSig/reviewAccountSig"
}

# Bug it catches (#4608): 5-hour-only Codex usage rows (no weekly pct) were dropped by control.sh, records.sh,
# and state.py, and codexGuard5h was ignored when Claude guard and guard5h were both null.
t_codexfivehouronly() {
  local rc reset row cxhome
  setup "[$(issue 12 2026-01-01 P2)]"
  loop control | jq -e '.codexGuard == null and .codexGuard5h == null' >/dev/null || fail "codex guards not off by default"
  loop control guard off >/dev/null && loop control guard-5h off >/dev/null || fail "could not clear Claude guards"
  loop control codex-guard-5h 80 >/dev/null || fail "codex-guard-5h 80 refused"
  loop control reviewer codex gpt-6.1-sol >/dev/null || fail "codex reviewer refused"
  for rc_in in 0 101; do
    rc=0
    loop control codex-guard-5h "$rc_in" >/dev/null 2>&1 || rc=$?
    [ "$rc" = 2 ] || fail "codex-guard-5h $rc_in exited $rc"
  done
  reset=$(jq -nr 'now + 3600 | floor | todate')
  cxhome=$T/$CASE/cx-default
  mkdir -p "$cxhome" "$T/$CASE/bin"
  export PATH=$T/$CASE/bin:$PATH
  jq -cn '{auth_mode:"chatgpt",tokens:{account_id:"id-cx-1"}}' > "$cxhome/auth.json"
  cat > "$T/$CASE/bin/codex" <<EOF # stub: exercises reading() -> hostcli codexread -> _codex_cached_read with 5h-only payload
#!/usr/bin/env python3
import json, sys
for line in sys.stdin:
    msg = json.loads(line)
    mid, method = msg.get("id"), msg.get("method")
    if method == "initialize":
        print(json.dumps({"id": mid, "result": {}}), flush=True)
    elif method == "account/read":
        print(json.dumps({"id": mid, "result": {"account": {"email": "cx@example.com"}}}), flush=True)
    elif method == "account/rateLimits/read":
        print(json.dumps({"id": mid, "result": {"accountId": "id-cx-1", "rateLimits": {
            "primary": {"usedPercent": 85, "windowDurationMins": 300, "resetsAt": $(jq -nr 'now + 3600 | floor')}
        }}}), flush=True)
EOF
  chmod +x "$T/$CASE/bin/codex"
  tune '.tunables.limitTtl = 0'
  export CODEX_HOME=$cxhome
  fx_in 'c=$(ctl); ACCT="codex:" reading "" ask'
  [ "$RC" = 0 ] || fail "codex reading failed: $(cat "$T/$CASE/run.out")"
  jq -e '.account == "codex:" and (has("pct") | not) and .fiveHourPct == 85' "$ST/limit.jsonl" >/dev/null \
    || fail "5h-only Codex row dropped or altered: $(cat "$ST/limit.jsonl")"
  ! grep -qi 'cx@example\.com\|id-cx-1' "$ST/limit.jsonl" || fail "limit.jsonl leaked Codex identity"
  loop health | jq -e --arg t "$reset" '.state == "paused by guard" and .guard.cli == "codex" and .guard.window == "five_hour" and .guard.reading == 85 and .guard.at == 80 and (.guard.said | contains("codex-guard-5h off"))' >/dev/null \
    || fail "health missed 5h-only Codex guard hold: $(loop health | jq -c '[.state, .guard]')"
  fx_in 'drypick "$STUB/issues.json" "${CONTROL%/*}"'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "drypick picked through 5h-only Codex hold: $(cat "$T/$CASE/run.out")"
  snapfresh | jq -e '.health.state == "paused by guard" and .health.guard.cli == "codex" and .health.guard.window == "five_hour"' >/dev/null \
    || fail "snapshot missed 5h-only Codex guard hold"
  row=$(PYTHONPATH="$SRC" python3 -S -c 'import sys; from pylib import state; print(len(state.answers(sys.argv[1], [(None, "limit", ["codex:"])])[0]))' "$ST")
  [ "$row" -ge 1 ] && [ "$row" = "$(wc -l < "$ST/limit.jsonl" | tr -d ' ')" ] \
    || fail "state.py limit query dropped 5h-only Codex row (got $row of $(wc -l < "$ST/limit.jsonl"))"
}
