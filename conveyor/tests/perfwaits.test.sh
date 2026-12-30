#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Antigravity stores tokens under Claude. Its judge requests must not shift the legacy Claude median.
t_perfcli() {
  setup '[]'
  jq -cn '{step:"judge", time:"2026-11-10T12:00:00Z", tokens:{claude:50,codex:0}, usage:{output:50},
           stats:{requests:2}} | ., (. + {cli:"antigravity",stats:{requests:10}})' >> "$ST/cards.jsonl"
  fx_in '. "$HERE/lib/perf.sh" && perf_ai "" /dev/null < "$ST/cards.jsonl"'
  [ "$RC" = 0 ] && jq -e '.claude.requestsP50.judge == 2' "$T/$CASE/run.out" >/dev/null ||
    fail "Antigravity changed Claude judge requests: $(head -c 800 "$T/$CASE/run.out")"
}

perf_fixture() {
  fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/tuning.sh" && . "$HERE/lib/perf.sh" || exit 9
    perf_json() { echo "{}"; }
    slot_pool() { SLOT_N=1; }
    slot_used() { echo 0; }
    CONVEYOR_HOOK_FIRE_LOG=$CARDS/hooks.jsonl
    '"$1"
}

# The summary and chart reopened yesterday's log on every ask. A cached
# step must also exclude rows before a shorter range's first second.
t_perfhookreuse() {
  setup '[]'
  local logs=$ST/home/.claude/hook-fire-log
  mkdir -p "$logs" "$ST/perf-hooks"
  touch "$ST/perf-hooks/1.json"
  jq -cn '{timestamp:"2026-01-01T23:57:29Z",ms_body:1},
    (2,2,14 | {timestamp:"2026-01-01T23:57:30Z",ms_body:.})' > "$logs/conveyor.2026-01-01.jsonl"
  jq -cn '20,40 | {timestamp:"2026-01-02T00:01:00Z",ms_body:.}' > "$logs/conveyor.2026-01-02.jsonl"
  perf_fixture 'unset CONVEYOR_HOOK_FIRE_LOG EPOCHSECONDS
    export HOME=$ST/home
    EPOCHSECONDS=1767312150
    export OPENS=$ST/opens
    PYMOD="import os, sys
def opened(event, args):
    if event == \"open\" and str(args[0]).endswith(\"conveyor.2026-01-01.jsonl\"):
        with open(os.environ[\"OPENS\"], \"a\") as log:
            print(args[0], file=log)
sys.addaudithook(opened)
$PYMOD"
    perf_rangejson 24h "$ST/perf.jsonl" > "$ST/cold" &&
    perf_rangejson 24h "$ST/perf.jsonl" > "$ST/warm" || exit 1
    echo "{\"timestamp\":\"2026-01-02T00:02:30Z\",\"ms_body\":50}" >> "$HOME/.claude/hook-fire-log/conveyor.2026-01-02.jsonl"
    perf_rangejson 5m "$ST/perf.jsonl" > "$ST/live"'
  [ "$RC" = 0 ] || fail "hook reports failed: $(head -c 800 "$T/$CASE/run.out")"
  [ "$(cat "$ST/opens")" = "$logs/conveyor.2026-01-01.jsonl" ] || fail "past hook log was not opened exactly once"
  [ ! -e "$ST/perf-hooks/1.json" ] || fail "hook counts older than the longest range survived"
  cmp "$ST/cold" "$ST/warm" || fail "kept hooks changed the 24h report"
  jq -e '.pipeline.hookMs == 8 and [.series.points[].pipeline.hookMs] == [2,30]' "$ST/cold" >/dev/null ||
    fail "hook medians lost repeated values or mixed steps"
  jq -e '.pipeline.hookMs == 17 and [.series.points[].pipeline.hookMs] == [2,30,50]' "$ST/live" >/dev/null ||
    fail "Live missed the append or included the hook before the cutoff"
}

# Separate asks copied the histories through shell variables and let the host reader see a different card list.
t_perfoneread() {
  setup '[]'
  jq -cn '{card:"c3",step:"test",time:(now|floor|todate),slotWait:17}' >> "$ST/cards.jsonl"
  jq -cn '{time:(now|floor|todate),slots:4}' >> "$ST/samples.jsonl"
  perf_fixture 'eval "real_$(declare -f stdb)"
    stdb() { echo "$*" >> "$ST/asks"; real_stdb "$@"; }
    perf_json() { [ "$READ" != "$STATE" ] && jq -s "{seen: .[-1].card}" "$READ"; }
    perf_rangejson 7d "$ST/perf.jsonl"'
  [ "$RC" = 0 ] && [ "$(wc -l < "$ST/asks")" -eq 1 ] &&
    jq -e '.seen == "c3" and .pipeline.slotWaitSec == 17 and .pipeline.activeCards == 4' "$T/$CASE/run.out" >/dev/null ||
    fail "perf did not share one records read: $(head -c 500 "$T/$CASE/run.out")"
}

# A second range used to checksum and parse every finished output again. Reusing the first range's totals
# would also leak older events into Live, or hide a later append.
t_perfstreamreuse() {
  setup '[]'
  local d=$T/$CASE/cards
  mkdir -p "$d" "$ST/kept/c1"
  jq -cn 'def at($s): (now - $s | floor | todate);
    {type:"system",subtype:"init",written_at:at(650)},
    {type:"assistant",timestamp:at(640),message:{usage:{input_tokens:80}}},
    {type:"user",timestamp:at(30)},
    {type:"assistant",timestamp:at(27),message:{usage:{input_tokens:20}}}' > "$d/c1.out"
  perf_fixture 'stamp=$EPOCHSECONDS
    unset EPOCHSECONDS
    EPOCHSECONDS=$stamp
    cksum() {
      if [[ ${FUNCNAME[1]} == perf_streams ]]; then echo sum >> "$CARDS/reads"; fi
      command cksum "$@"
    }
    head() {
      if [[ ${!#} == "$CARDS/c1.out" ]]; then echo parse >> "$CARDS/reads"; fi
      command head "$@"
    }
    report() { perf_rangejson "$1" "$ST/perf.jsonl" > "$CARDS/$2"; }
    report 7d cold && report 7d warm && report 5m live || exit 1
    cat "$CARDS/reads" > "$CARDS/initial" || exit 1
    echo "{\"type\":\"assistant\",\"message\":{\"usage\":{\"input_tokens\":99}}}" >> "$CARDS/c1.out"
    report 7d grown || exit 1
    cat "$CARDS/c1.out" > "$ST/kept/c1/c1.out"
    report 7d copied'
  [ "$RC" = 0 ] || fail "perf ranges failed: $(head -c 800 "$T/$CASE/run.out")"
  [ "$(cat "$d/initial")" = $'sum\nparse' ] || fail "unchanged output read again: $(cat "$d/initial")"
  cmp "$d/cold" "$d/warm" || fail "cache changed the same 7d report"
  jq -e '.ai.claude.peakContextTokens == 80' "$d/cold" >/dev/null || fail "7d missed the older peak"
  jq -e '.ai.claude | .peakContextTokens == 20 and .ttftSec == 3' "$d/live" >/dev/null || fail "Live reused older events"
  jq -e '.ai.claude.peakContextTokens == 99' "$d/grown" >/dev/null || fail "growth left a stale peak"
  jq -e '.ai.claude.sessions == 1' "$d/copied" >/dev/null || fail "a kept copy counted twice"
}

# A running Codex review can gain events in its session file without its output changing. A damaged
# reading must be rebuilt, and a removed review must not leave a reading past the longest range.
t_perfstreamlive() {
  setup '[]'
  local d=$T/$CASE/cards
  mkdir -p "$d"
  echo '{"card":"c2","step":"worktree","pid":42,"started":"then"}' > "$d/recs"
  echo '{"type":"thread.started","thread_id":"test"}' > "$d/c2.events"
  echo '{"type":"compacted","timestamp":"2026-01-01T00:01:00Z"}' > "$d/c2.session"
  fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/perf.sh" || exit 9
    p_alive() { [ "$1" = 42 ]; }
    streams() { perf_streams 0 "$CARDS" "$EPOCHSECONDS"; }
    streams || exit 1
    echo "{\"type\":\"compacted\",\"timestamp\":\"2026-01-01T00:02:00Z\"}" >> "$CARDS/c2.session"
    streams || exit 1
    echo "{\"card\":\"c2\",\"step\":\"closed\"}" >> "$CARDS/recs"
    streams || exit 1
    files=("$ST"/perf-streams/*)
    [ -f "${files[0]}" ] || exit 1
    echo broken > "${files[0]}"
    streams 2> "$CARDS/error" || exit 1
    rm "$CARDS/c2.events" && streams && [ -f "${files[0]}" ] || exit 1
    touch -t 200001010000 "${files[0]}" && streams && [ ! -e "${files[0]}" ]'
  [ "$RC" = 0 ] && jq -es 'map(.compactions) == [1,2,2,2]' "$T/$CASE/run.out" >/dev/null ||
    fail "live, damaged or expired review gave wrong readings: $(head -c 800 "$T/$CASE/run.out")"
}

# Dropping zero waits shifts both ranks. With 101 waits the nearest ranks are 96 and 100.
t_perfwaits() {
  setup '[]'
  jq -cn 'range(102; 0; -1) as $i | {card: "c\($i)", step: "test", time: (now - 60 | floor | todate)}
    + (if $i == 102 then {slotWait: "999"} elif $i == 101 then {wait: 900.26}
       elif $i == 100 then {step: "lint", slotWait: 100.16}
       else {slotWait: (if $i <= 60 then 0 else $i + 0.16 end), wait: 1} end)' >> "$ST/cards.jsonl"
  fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/tuning.sh" && . "$HERE/lib/perf.sh" || exit 9
    perf_pipe "" null null null < /dev/null || exit 1
    perf_json() { echo "{}"; }
    CONVEYOR_HOOK_FIRE_LOG="$CARDS/hooks.jsonl" perf_rangejson 24h "$ST/perf.jsonl"'
  [ "$RC" = 0 ] && jq -es '.[0] == {wallSec: {aiWait:0, hooksTools:0, tests:0, gitWorktree:0, slotLockWait:0}}
    and (.[1].pipeline | .slotWaitCount == 101 and .slotWaitPosCount == 41 and .slotWaitSec == 0
      and .slotWaitP95Sec == 96.2 and .slotWaitP99Sec == 100.2 and .slotWaitMaxSec == 900.3)' "$T/$CASE/run.out" >/dev/null \
    || fail "empty or mixed slot waits: $(head -c 800 "$T/$CASE/run.out")"
}

# Bug it catches (#4535): slotwait() counted synthetic zero slotWait/wait on carriedSec pass-through lines (skewing
# slotWaitCount/slotWaitSec in perf_pipe() and perf_series()), and perf_pipe() counted pushgate waits in slotLockWait.
t_perfcarriedandpushgate() {
  setup '[]'
  jq -cn '{card:"c7", step:"test", result:"fail", time:"2026-12-29T12:00:10Z", sec:42, slotWait:15, wait:15, run:27, waits:[{name:"slot", sec:15}]},
    {card:"c7", step:"test", result:"pass", time:"2026-12-29T12:00:11Z", sec:0, slotWait:0, wait:0, run:0, carriedSec:true},
    {card:"c7", step:"landed", result:"ok", time:"2026-12-29T12:00:12Z", waits:[{name:"pushgate", sec:25}, {name:"records", sec:3}]}' > "$ST/cards.jsonl"
  fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/perf.sh" || exit 9
    perf_pipe "2026-12-29T12:00:00Z" null null null < "$ST/cards.jsonl" || exit 1
    perf_series 1798545600 1798545660 60 <(printf "[]") <(printf "{\"points\":{}}") < "$ST/cards.jsonl"'
  [ "$RC" = 0 ] && jq -es '
    (.[0] | .slotWaitCount == 1 and .slotWaitPosCount == 1 and .slotWaitSec == 15
      and .slotWaitP95Sec == 15 and .slotWaitP99Sec == 15 and .slotWaitMaxSec == 15
      and .wallSec.tests == 27 and .wallSec.slotLockWait == 18)
    and (.[1].points | length == 1 and .[0].pipeline.slotWaitSec == 15)' "$T/$CASE/run.out" >/dev/null \
    || fail "carriedSec pass-through or pushgate wait miscounted: $(head -c 800 "$T/$CASE/run.out")"
}

# Bug it catches (#4588): perf_streamread dropped Antigravity and OpenCode sessions, and perfai estimated non-Claude
# speeds from step .sec instead of leaving untimed CLIs unmeasured or reading request durations from session files.
t_perfcliunmeasured() {
  setup '[]'
  local d=$T/$CASE/cards
  mkdir -p "$d"
  jq -cn '{card:"c1",step:"build",cli:"codex",time:(now - 30 | floor | todate),sec:10,tokens:{claude:0,codex:200},usage:{input:800,read:600,write:0,output:200}},
    {card:"c2",step:"build",cli:"antigravity",time:(now - 30 | floor | todate),sec:50,tokens:{claude:100,codex:0},usage:{input:500,read:200,write:0,output:100}}' > "$ST/cards.jsonl"
  echo '{"type":"thread.started","thread_id":"t1"}' > "$d/c1.out"
  echo '{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}' > "$d/c2.out"
  perf_fixture 'perf_rangejson 1h "$ST/perf.jsonl"'
  [ "$RC" = 0 ] && jq -e '
    .ai.codex.sessions == 1 and .ai.codex.outputTokPerSec == 20 and .ai.codex.cacheHitPct == 42.9
    and .ai.antigravity.sessions == 1 and (.ai.antigravity | has("outputTokPerSec") | not)
    and (.ai.antigravity | has("ttftSec") | not) and (.ai.antigravity | has("retries") | not)
    and .ai.antigravity.cacheHitPct == 28.6' "$T/$CASE/run.out" >/dev/null \
    || fail "wrong Codex/Antigravity perf reading without Antigravity times: $(head -c 800 "$T/$CASE/run.out")"
}

# Bug it catches (#4588): Antigravity step_update and OpenCode step_start/step_finish request timings were never read,
# OpenCode steps containing tool_use or missing timestamps must not produce a fake model speed, and an unversioned
# cached null entry written before this reader must not hide newly readable Antigravity output.
t_perfclispeed() {
  setup '[]'
  local d=$T/$CASE/cards
  mkdir -p "$d"
  cat > "$d/c1.events" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"agent_response","duration_seconds":10,"usage":{"input_tokens":1000,"cache_read_tokens":400,"output_tokens":200}}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"agent_response","usage":{"input_tokens":200,"output_tokens":50}}}
EOF
  cat > "$d/c2.out" <<'EOF'
{"type":"step_start","timestamp":1767312000000,"sessionID":"s1","part":{"type":"step-start"}}
{"type":"tool_use","timestamp":1767312005000,"sessionID":"s1","part":{"type":"tool","tool":"bash"}}
{"type":"step_finish","timestamp":1767312010000,"sessionID":"s1","part":{"type":"step-finish","tokens":{"input":100,"output":500,"reasoning":0,"cache":{"read":50,"write":0}}}}
{"type":"step_start","timestamp":1767312020000,"sessionID":"s1","part":{"type":"step-start"}}
{"type":"text","timestamp":1767312021000,"sessionID":"s1","part":{"type":"text","text":"ok"}}
{"type":"step_finish","timestamp":1767312022500,"sessionID":"s1","part":{"type":"step-finish","tokens":{"input":120,"output":40,"reasoning":10,"cache":{"read":80,"write":0}}}}
EOF
  cat > "$d/c3.out" <<'EOF'
{"type":"step_start","sessionID":"s2","part":{"type":"step-start"}}
{"type":"step_finish","sessionID":"s2","part":{"type":"step-finish","tokens":{"input":100,"output":20}}}
EOF
  perf_fixture '
    PYTHONPATH=$HERE python3 -S -c "
import json
from pathlib import Path
from pylib.pickhist import stat_key
from pylib.snapshot.linesum import sha
p = \"$CARDS/c1.events\"
_, sz, _, ns = stat_key(p)
d = Path(\"$ST/perf-streams\"); d.mkdir(exist_ok=True)
data = json.dumps([[p, sz, ns], \"\", None])
(d / sha(p.encode())).write_text(sha(data.encode()) + \"\n\" + data)
" && perf_rangejson 1h "$ST/perf.jsonl"'
  [ "$RC" = 0 ] && jq -e '
    .ai.antigravity.sessions == 1 and .ai.antigravity.outputTokPerSec == 20 and .ai.antigravity.peakContextTokens == 1000
    and .ai.opencode.sessions == 2 and .ai.opencode.outputTokPerSec == 20 and .ai.opencode.peakContextTokens == 150' "$T/$CASE/run.out" >/dev/null \
    || fail "wrong Antigravity/OpenCode request speed: $(head -c 800 "$T/$CASE/run.out")"
}

# A remote release used to keep only the checkout total, hiding the cost of worktree.setup.
t_checkoutphases() {
  setup '[]'
  tune '.test.full = "true" | .worktree.setup = "touch installed"'
  fx_in '. "$HERE/lib/suitehost.sh" && . "$HERE/lib/relrun.sh" || exit 9
    eval "$(sed -n -e "/^relrec() {/p" -e "/^relsuite() {/,/^}/p" "$HERE/commands/release-prep.sh")"
    RELMODE=serial
    relrec -n "{}" || exit 1
    relminver() { :; }
    hostrule() { SH_KIND=ssh SH_D="D=$(hostq "$CARDS/box")"; }
    hostneeds() { :; }
    hostsetup() { hoststep setup; }
    hostssh() { bash -c "$1"; }
    deps() { :; }
    suitereuse() { return 1; }
    hosttests() { hoststep run; exit 0; }
    relsuite release-prep "$(git rev-parse HEAD)"'
  [ "$RC" = 0 ] && [ -f "$T/$CASE/cards/box/wt/installed" ] &&
    jq -e '.machine | (.secs.checkout | numbers) >= 0 and (.checkoutPhases |
      keys == ["git","install","transfer"] and all(.[]; type == "number" and . >= 0))' "$T/$CASE/cards/release/run.json" >/dev/null \
    || fail "remote checkout lost setup or timings: $(cat "$T/$CASE/run.out")"
}
