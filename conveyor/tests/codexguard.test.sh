#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: Codex guard rollover, per-issue overrides, proxy bypass, and Bash/Python scheduling parity (#4608).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

_cg_host() { # <codex_second_home> [extra_jq]
  local cx2=$1 extra=${2:-.} hpath=$T/$CASE/config/conveyor/host.json
  mkdir -p "$cx2" "${hpath%/*}"
  chmod 700 "$cx2"
  jq -cn --arg cx2 "$cx2" '{accounts:[{name:"first",configDir:$cx2},{name:"second",configDir:$cx2}],codexAccounts:[{name:"second",home:$cx2}]} | '"$extra" > "$hpath"
}

_cg_parity_py() { # <state_dir> <control_json> <issues_json> <issue_or_empty> <want_state>
  PYTHONPATH="$SRC" python3 -S -c '
import json, sys, types
from pathlib import Path
from pylib.snapshot import assemble, healthin, hostcli, procs

st, ctl_s, iss_s, card_n, want = sys.argv[1:6]
c = json.loads(ctl_s)
iss = json.loads(iss_s)
host = Path(st).parents[2] / "config" / "conveyor" / "host.json"
clis = {"clis": {"claude": ["claude-opus-5-6", "claude-sonnet-5-6"], "codex": ["gpt-6.1-sol"]}}
(Path(st) / "clis.json").write_text(json.dumps(clis))
f = types.SimpleNamespace(
    st=st, host=str(host), home=str(Path(st).parents[2]), cards=str(Path(st).parents[2] / "cards"),
    code=sys.argv[6], github=st, o={}, efforts={"claude":["medium"],"codex":["medium"]},
    cap0=6, clinames="claude codex", clibin={}, clittl=600, which=lambda x: x,
    tun=lambda k: 600 if k == "limitOld" else 0,
    clock=lambda: __import__("time").time(), clockstr=lambda: "2026-12-30T12:00:00Z",
    get=lambda k: 3 if k == "tunables.minFreeDiskGb" else None,
    text=lambda k, d="": d,
)
h = hostcli.Host(f, c, card_n)
rd = hostcli.guardread(h, ask=False)
got = healthin.statenow(f, c, rd, procs.dfk(f.cards), lambda: None, lambda: None)
if got != want:
    sys.exit(f"Python state mismatch for card={card_n!r}: got={got!r} want={want!r} rd={rd!r}")
gd = assemble.guarded(f, c, iss, lambda: None)
print(json.dumps({"state": got, "guarded": gd, "accounts": hostcli.guardaccts(h)}))
' "$1" "$2" "$3" "$4" "$5" "$SRC"
}

# Bug it catches (#4608): codexGuard/codexGuard5h were missing from control defaults/CLI or rejected valid values.
t_codexguardcli() {
  local rc
  setup '[]'
  loop control | jq -e '.codexGuard == null and .codexGuard5h == null' >/dev/null || fail "codex guards not null by default"
  loop control codex-guard 75 >/dev/null && loop control codex-guard-5h 60 >/dev/null || fail "codex-guard set refused"
  loop control | jq -e '.codexGuard == 75 and .codexGuard5h == 60' >/dev/null || fail "codex guards not saved"
  for bad in 0 101 abc; do
    for cmd in codex-guard codex-guard-5h; do
      rc=0
      loop control "$cmd" "$bad" >/dev/null 2>&1 || rc=$?
      [ "$rc" = 2 ] || fail "$cmd $bad exited $rc"
    done
  done
  loop control codex-guard off >/dev/null && loop control codex-guard-5h off >/dev/null || fail "codex-guard off refused"
  loop control | jq -e '.codexGuard == null and .codexGuard5h == null' >/dev/null || fail "codex guards did not clear"
}

# Bug it catches (#4608): Codex-only guards were skipped when Claude guards were null, pool rollover failed across
# accountOrder.codex, and Bash/Python disagreed on stale/reset/5h-only rows and Health account status.
t_codexguardparity() {
  local cx2 iss_json c future past py_out
  setup "[$(issue 10 2026-01-01 P2),$(issue 11 2026-01-01 P2)]"
  cx2=$T/$CASE/cx-second
  _cg_host "$cx2"
  iss_json=$(cat "$STUB/issues.json")
  future=$(jq -nr 'now + 3600 | floor | todate')
  past=$(jq -nr 'now - 60 | floor | todate')
  mkdir -p "$T/$CASE/config/conveyor/machine"
  # 1. Codex-only weekly guard with Claude guards null; default at 85% >= 80%, second at 20% -> rolls over (running).
  loop control guard off >/dev/null && loop control guard-5h off >/dev/null || fail "clear Claude guards"
  loop control codex-guard 80 >/dev/null && loop control reviewer codex gpt-6.1-sol >/dev/null || fail "set codex guard"
  loop control account-order codex default second >/dev/null || fail "set codex pool"
  jq -cn --arg f "$future" '
    {account:"codex:",time:(now|todate),pct:85,resetsAt:$f},
    {account:"codex:second",time:(now|todate),pct:20,resetsAt:$f}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c"); [ "$(state "$c" "$r")" = running ]'
  [ "$RC" = 0 ] || fail "codex pool did not roll over to second: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  py_out=$(_cg_parity_py "$ST" "$c" "$iss_json" "" "running") || fail "matrix rollover: $py_out"
  jq -e '.accounts | map(select(.cli == "codex") | [.account, .status]) == [["codex:", "at guard"], ["codex:second", "in use"]]' <<<"$py_out" >/dev/null \
    || fail "wrong health account statuses: $py_out"

  # 2. Both Codex accounts exhausted (default weekly stale-held with future reset, second 5h-only at guard) -> paused.
  loop control codex-guard-5h 70 >/dev/null || fail "set codex-guard-5h"
  jq -cn --arg f "$future" '
    {account:"codex:",time:(now - 7200 | todate),pct:85,resetsAt:$f},
    {account:"codex:second",time:(now|todate),fiveHourPct:75,fiveHourResetsAt:$f}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c"); [ "$(state "$c" "$r")" = "paused by guard" ]'
  [ "$RC" = 0 ] || fail "both codex rungs exhausted did not pause: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  _cg_parity_py "$ST" "$c" "$iss_json" "" "paused by guard" >/dev/null || fail "matrix both exhausted"

  # 3. Stale exhausted reading WITHOUT a future reset must NOT deadlock picks; passed reset drops too.
  jq -cn --arg p "$past" '
    {account:"codex:",time:(now - 7200 | todate),pct:99},
    {account:"codex:second",time:(now - 7200 | todate),fiveHourPct:99,fiveHourResetsAt:$p}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c"); [ "$(state "$c" "$r")" = running ]'
  [ "$RC" = 0 ] || fail "stale/expired codex rows deadlocked picks: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  _cg_parity_py "$ST" "$c" "$iss_json" "" "running" >/dev/null || fail "matrix stale/expired"

  # 4. account-state.json login/limit marks produce 'sign in needed' and 'limit until HH:MM' statuses.
  local until_ep
  until_ep=$(jq -nr 'now + 7200 | floor')
  jq -cn --arg f "$future" '{account:"codex:",time:(now|todate),pct:10,resetsAt:$f},{account:"codex:second",time:(now|todate),pct:10,resetsAt:$f}' > "$ST/limit.jsonl"
  jq -cn --argjson u "$until_ep" '{"codex:":{sig:"",why:"login",until:$u,observedAt:1,count:1},"codex:second":{sig:"",why:"limit",until:$u,observedAt:1,count:1}}' > "$T/$CASE/config/conveyor/machine/account-state.json"
  c=$(loop control)
  py_out=$(_cg_parity_py "$ST" "$c" "$iss_json" "" "running") || fail "matrix acctstate: $py_out"
  jq -e '.accounts | map(select(.cli == "codex") | [.account, .status]) |
    (.[0] == ["codex:", "sign in needed"]) and (.[1][0] == "codex:second") and (.[1][1] | test("^limit until [0-9]{2}:[0-9]{2}$"))' <<<"$py_out" >/dev/null \
    || fail "wrong account-state health statuses: $py_out"
  rm -f "$T/$CASE/config/conveyor/machine/account-state.json"
}

# Bug it catches (#4608): a Codex-only issue override was blocked when the project's default Claude pool was exhausted,
# and an explicit proxy reviewer role still consulted subscription guards.
t_codexoverrideandproxy() {
  local cx2 iss_json c future py_out
  setup "[$(issue 10 2026-01-01 P2),$(issue 11 2026-01-01 P2)]"
  cx2=$T/$CASE/cx-second
  _cg_host "$cx2"
  iss_json=$(cat "$STUB/issues.json")
  future=$(jq -nr 'now + 3600 | floor | todate')
  # Default Claude builder exhausted (99 >= 98); issue 10 overrides builder to Codex (20 < 80).
  loop control guard 98 >/dev/null && loop control codex-guard 80 >/dev/null || fail "set guards"
  loop control reviewer codex gpt-6.1-sol >/dev/null || fail "set codex reviewer"
  loop control card 10 builder gpt-6.1-sol >/dev/null || fail "set card 10 codex override"
  jq -cn --arg f "$future" '
    {time:(now|todate),pct:99,resetsAt:$f},
    {account:"codex:",time:(now|todate),pct:20,resetsAt:$f}' > "$ST/limit.jsonl"
  fx_in 'drypick "$STUB/issues.json" "${CONTROL%/*}"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 10 ] || fail "Codex override #10 did not start over exhausted Claude default: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  py_out=$(_cg_parity_py "$ST" "$c" "$iss_json" "10" "running") || fail "override parity: $py_out"
  jq -e '.guarded == [11]' <<<"$py_out" >/dev/null || fail "Python guarded list should block only non-override #11: $py_out"

  # Explicit codexProxy on reviewer bypasses subscription codexGuard even when Codex is at 99%.
  _cg_host "$cx2" '. + {codexProxy:{baseUrl:"https://example.com",roles:{reviewer:"proxy"}}}'
  loop control guard off >/dev/null && loop control codex-guard 80 >/dev/null || fail "set codex-only guard"
  jq -cn --arg f "$future" '{account:"codex:",time:(now|todate),pct:99,resetsAt:$f}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c"); [ "$(state "$c" "$r")" = running ] && drypick "$STUB/issues.json" "${CONTROL%/*}"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 10 ] || fail "proxy reviewer did not bypass codexGuard: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  _cg_parity_py "$ST" "$c" "$iss_json" "" "running" >/dev/null || fail "proxy bypass Python mismatch"
}

# Bug it catches (#4608 E1): poolguardread() skipped Claude evaluation whenever Codex guards and accountOrder.codex
# were unset because bash && and || bound left-to-right, failing open on existing Claude account pools.
t_claudepoolwhencodexoff() {
  local iss_json c future d2
  setup "[$(issue 10 2026-01-01 P2)]"
  iss_json=$(cat "$STUB/issues.json")
  d2=$T/$CASE/claude-second
  mkdir -p "$d2" "$T/$CASE/config/conveyor"
  jq -cn --arg d2 "$d2" '{accounts:[{name:"second",configDir:$d2}]}' > "$T/$CASE/config/conveyor/host.json"
  future=$(jq -nr 'now + 3600 | floor | todate')
  loop control guard 90 >/dev/null && loop control codex-guard off >/dev/null && loop control codex-guard-5h off >/dev/null || fail "set control"
  loop control account-order claude default second >/dev/null || fail "set claude pool"
  jq -cn --arg f "$future" '
    {time:(now|todate),pct:100,resetsAt:$f},
    {account:"second",time:(now|todate),pct:100,resetsAt:$f}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c"); [ "$(state "$c" "$r")" = "paused by guard" ]'
  [ "$RC" = 0 ] || fail "Claude pool failed open when Codex guards/pool were unset: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  _cg_parity_py "$ST" "$c" "$iss_json" "" "paused by guard" >/dev/null || fail "Python mismatch for Claude pool"
}

# Bug it catches (#4608 E2, E3): Python applied weekly threshold g to a 5h-only reading when short was null (E2), and
# blocked a pool when rung 1 was at guard and rung 2 had no reading or an expired reading without a future reset (E3).
t_codexguardedges() {
  local cx2 iss_json c future past
  setup "[$(issue 10 2026-01-01 P2)]"
  cx2=$T/$CASE/cx-second
  _cg_host "$cx2"
  iss_json=$(cat "$STUB/issues.json")
  future=$(jq -nr 'now + 3600 | floor | todate')
  past=$(jq -nr 'now - 60 | floor | todate')
  loop control guard off >/dev/null && loop control guard-5h off >/dev/null || fail "clear Claude guards"
  loop control codex-guard 80 >/dev/null && loop control codex-guard-5h off >/dev/null || fail "set codex weekly only"
  loop control reviewer codex gpt-6.1-sol >/dev/null || fail "set codex reviewer"
  # E2: 5-hour-only row at 85% with codexGuard=80 and codexGuard5h=null must stay running in both Bash and Python.
  jq -cn --arg f "$future" '{account:"codex:",time:(now|todate),fiveHourPct:85,fiveHourResetsAt:$f}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c"); [ "$(state "$c" "$r")" = running ]'
  [ "$RC" = 0 ] || fail "Bash paused on 5h-only row with codexGuard5h=null: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  _cg_parity_py "$ST" "$c" "$iss_json" "" "running" >/dev/null || fail "E2 Python mismatch"
  # E3: pool rung 1 at guard, rung 2 absent then expired without future reset -> rolls over (running) in both.
  loop control account-order codex default second >/dev/null || fail "set codex pool"
  jq -cn --arg f "$future" '{account:"codex:",time:(now|todate),pct:85,resetsAt:$f}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c"); [ "$(state "$c" "$r")" = running ]'
  [ "$RC" = 0 ] || fail "Bash blocked pool when rung 2 was absent: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  _cg_parity_py "$ST" "$c" "$iss_json" "" "running" >/dev/null || fail "E3 Python mismatch (absent rung 2)"
  jq -cn --arg f "$future" --arg p "$past" '
    {account:"codex:",time:(now|todate),pct:85,resetsAt:$f},
    {account:"codex:second",time:(now - 7200 | todate),pct:99,resetsAt:$p}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c"); [ "$(state "$c" "$r")" = running ]'
  [ "$RC" = 0 ] || fail "Bash blocked pool when rung 2 was expired: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  _cg_parity_py "$ST" "$c" "$iss_json" "" "running" >/dev/null || fail "E3 Python mismatch (expired rung 2)"
}

# Bug it catches (#4608 E5): state() preferred thresholds baked into a reading object over live control thresholds,
# breaking pickstart() lock re-checks when control guard/codex-guard changes between read and lock.
t_guardlivethreshold() {
  setup "[$(issue 10 2026-01-01 P2)]"
  fx_in '
    c90=$(ctl | jq -c ".guard = 90 | .guard5h = null | .codexGuard = 90 | .codexGuard5h = null")
    c80=$(ctl | jq -c ".guard = 80 | .guard5h = null | .codexGuard = 80 | .codexGuard5h = null")
    coff=$(ctl | jq -c ".guard = null | .guard5h = null | .codexGuard = null | .codexGuard5h = null")
    for cli in claude codex; do
      r_lo=$(jq -cn --arg cli "$cli" "{cli:\$cli,window:\"seven_day\",pct:85,threshold:90,weeklyThreshold:90,weeklyReading:85,blocked:false}")
      r_hi=$(jq -cn --arg cli "$cli" "{cli:\$cli,window:\"seven_day\",pct:85,threshold:80,weeklyThreshold:80,weeklyReading:85,blocked:true}")
      [ "$(state "$c80" "$r_lo")" = "paused by guard" ] || { echo "$cli lowered guard failed open"; exit 1; }
      [ "$(state "$c90" "$r_hi")" = running ] || { echo "$cli raised guard stayed paused"; exit 1; }
      [ "$(state "$coff" "$r_hi")" = running ] || { echo "$cli cleared guard stayed paused"; exit 1; }
    done'
  [ "$RC" = 0 ] || fail "state() used baked threshold over live control: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4608 E6): hostcli.acctseatblocked() and assemble.guarded() disagreed with Bash acctseatblocked()
# on non-pool reviewer blocks, all-guards-off cooldowns, and non-Claude/Codex builders.
t_acctseatparity() {
  local cx2 iss_json c future until_ep py_out
  setup "[$(issue 10 2026-01-01 P2),$(issue 11 2026-01-01 P2)]"
  cx2=$T/$CASE/cx-second
  _cg_host "$cx2"
  iss_json=$(cat "$STUB/issues.json")
  future=$(jq -nr 'now + 3600 | floor | todate')
  until_ep=$(jq -nr 'now + 7200 | floor')
  mkdir -p "$T/$CASE/config/conveyor/machine"
  # 1. Default Claude builder, Codex reviewer, no pool, guard=98 (Claude 10%), codex: limited -> NOT blocked.
  loop control guard 98 >/dev/null && loop control reviewer codex gpt-6.1-sol >/dev/null || fail "set seats"
  jq -cn --arg f "$future" '{time:(now|todate),pct:10,resetsAt:$f}' > "$ST/limit.jsonl"
  jq -cn --argjson u "$until_ep" '{"codex:":{sig:"",why:"limit",until:$u,observedAt:1,count:1}}' > "$T/$CASE/config/conveyor/machine/account-state.json"
  fx_in 'drypick "$STUB/issues.json" "${CONTROL%/*}"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 10 ] || fail "Bash blocked on non-pool reviewer: $(cat "$T/$CASE/run.out")"
  c=$(loop control)
  py_out=$(_cg_parity_py "$ST" "$c" "$iss_json" "" "running") || fail "E6 case 1 Python: $py_out"
  jq -e '.guarded == []' <<<"$py_out" >/dev/null || fail "E6 case 1 Python blocked non-pool reviewer: $py_out"
  # 2. All four guards null, no pool, Claude builder limited -> BOTH block all non-override issues.
  loop control guard off >/dev/null && loop control guard-5h off >/dev/null && loop control codex-guard off >/dev/null && loop control codex-guard-5h off >/dev/null || fail "clear guards"
  jq -cn --argjson u "$until_ep" '{"claude:":{sig:"",why:"limit",until:$u,observedAt:1,count:1}}' > "$T/$CASE/config/conveyor/machine/account-state.json"
  fx_in 'c=$(ctl); acctseatblocked "$c"'
  [ "$RC" = 0 ] || fail "Bash did not block on Claude builder cooldown with guards off"
  c=$(loop control)
  py_out=$(_cg_parity_py "$ST" "$c" "$iss_json" "" "running") || fail "E6 case 2 Python: $py_out"
  jq -e '.guarded == [10, 11]' <<<"$py_out" >/dev/null || fail "E6 case 2 Python skipped all-guards-off cooldown: $py_out"
  # 3. Non-Claude/Codex (opencode) builder limited -> BOTH block all non-override issues.
  loop control model opencode opencode/test-model >/dev/null || fail "set opencode builder"
  jq -cn --argjson u "$until_ep" '{"opencode:":{sig:"",why:"limit",until:$u,observedAt:1,count:1}}' > "$T/$CASE/config/conveyor/machine/account-state.json"
  fx_in 'c=$(ctl); acctseatblocked "$c"'
  [ "$RC" = 0 ] || fail "Bash did not block on opencode builder cooldown"
  c=$(loop control)
  py_out=$(_cg_parity_py "$ST" "$c" "$iss_json" "" "running") || fail "E6 case 3 Python: $py_out"
  jq -e '.guarded == [10, 11]' <<<"$py_out" >/dev/null || fail "E6 case 3 Python skipped opencode cooldown: $py_out"
  rm -f "$T/$CASE/config/conveyor/machine/account-state.json"
}

# Bug it catches (#4608 E7): snapask() skipped guardread ask when Claude guard and guard5h were null.
t_snapaskcodexonly() {
  local cxhome reset
  setup "[$(issue 10 2026-01-01 P2)]"
  tune '.tunables.limitTtl = 0'
  loop control guard off >/dev/null && loop control guard-5h off >/dev/null && loop control codex-guard 80 >/dev/null || fail "set codex-only guard"
  loop control reviewer codex gpt-6.1-sol >/dev/null || fail "set codex reviewer"
  reset=$(jq -nr 'now + 3600 | floor')
  cxhome=$T/$CASE/cx-default
  mkdir -p "$cxhome" "$T/$CASE/bin"
  export CODEX_HOME=$cxhome PATH=$T/$CASE/bin:$PATH
  jq -cn '{auth_mode:"chatgpt",tokens:{account_id:"id-cx-snapask"}}' > "$cxhome/auth.json"
  cat > "$T/$CASE/bin/codex" <<EOF # stub: exercises snapfresh -> snapask -> guardread ask under codex-only guard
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
        print(json.dumps({"id": mid, "result": {"rateLimits": {"primary": {"windowDurationMins": 10080, "usedPercent": 85, "resetsAt": $reset}}}}), flush=True)
EOF
  chmod +x "$T/$CASE/bin/codex"
  snapfresh | jq -e '.health.state == "paused by guard" and .health.guard.cli == "codex"' >/dev/null \
    || fail "snapshot --fresh did not poll Codex guard under codex-only guard: $(cat "$ST/limit.jsonl" 2>/dev/null)"
}

# Bug it catches (#4608 E8): turneligible() dropped machine-slot demand and skipped ghwait when paused by guard with overrides.
t_overrideghandslot() {
  setup "[$(issue 10 2026-01-01 P2)]"
  loop control card 10 builder gpt-6.1-sol >/dev/null || fail "set override"
  fx_in '
    ctl=$(ctl)
    now="paused by guard" pct="" building=0 cap=2 inuse=0 urgent="" red="" redtc="" old="" due="" nopack="" nocli="" mhold="" bhold=""
    apifresh() { return 1; }; acctqueueblocked() { return 1; }; healsonce() { return 0; }
    issuesaved() { issues="$STUB/issues.json"; issueseen="{\"began\":0,\"wholePending\":false}"; return 0; }
    ghwait() { return 1; }
    slotupdate() { echo "slot=${1:-empty}" > "$T/$CASE/slot"; }
    turneligible
    [ "$(cat "$T/$CASE/slot")" = "slot=1" ] || { echo "wrong slot: $(cat "$T/$CASE/slot")"; exit 1; }
    ghwait() { echo "limit"; return 0; }
    ghblocked=""
    turneligible
    [ "$ghblocked" = 1 ] || { echo "ghblocked not set"; exit 1; }'
  [ "$RC" = 0 ] || fail "turneligible override slot/ghwait failed: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4608 E10): pickjudge() reported "a Claude account" when a Codex guard held the judge's seats.
t_pickjudgecodexguard() {
  setup "[$(issue 10 2026-01-01 P2)]"
  tune '.pick = {builder:{"gpt-6.1-sol":{min:"low",max:"high"}}}'
  fx_in '
    c=$(ctl | jq -c ".guard = null | .guard5h = null | .codexGuard = 80 | .codexGuard5h = null")
    PICK="{\"by\":\"auto\"}" PICKSEAT="" PICKSEATS="" HOST_R="{\"clis\":{\"claude\":[\"claude-sonnet-5-6\"],\"codex\":[\"gpt-6.1-sol\"]}}"
    hostclis() { echo "$HOST_R"; }
    pickcall() { PICKANS="{\"builder\":{\"model\":\"gpt-6.1-sol\",\"effort\":\"medium\"}}"; PICKMODEL="claude-sonnet-5-6"; return 0; }
    guardread() { echo "{\"cli\":\"codex\",\"account\":\"codex:\",\"window\":\"seven_day\",\"pct\":90,\"threshold\":80}"; }
    pickjudge "c20261230T000001-t-10" 10 "$c" "{\"number\":10,\"title\":\"t\",\"body\":\"b\",\"labels\":[]}"
    g=$(jq -er ".asked.guard" <<<"$PICK") && grep -q "a Codex account" <<<"$g" || { echo "PICK=$PICK"; exit 1; }'
  [ "$RC" = 0 ] || fail "pickjudge did not name a Codex account: $(cat "$T/$CASE/run.out")"
}
