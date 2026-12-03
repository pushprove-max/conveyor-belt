#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the session outputs that the readings of a range (`conveyor.sh perf --range <range> --json`) read
# (perf_streams and perf_streamread, lib/perf.sh), as the engine leaves them: the earlier tries that block() keeps,
# a Codex try that said the API's refusal on stderr alone (outfirst() and outkeep(), lib/records.sh; reviewkeep(),
# lib/review.sh), a failed review's kept copy beside its original, and the pipeline's wait for a test slot.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # read by helpers/perf.sh (perffn, rangefix)
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/perf.sh" # perffn, put, rangefix, perfago

# <commands> run with the engine and lib/perf.sh loaded, in the case's fixture (setup), with Codex's home
# $T/$CASE/codex, as fx_in runs them: their output is in $T/$CASE/run.out.
perfin() { fx_in "export CODEX_HOME='$T/$CASE/codex'; . \"\$HERE/lib/perf.sh\" || exit 9; $1"; } # <commands>
# The AI CLIs' readings (perf_ai) of no card records and of the session outputs written in the last hour, in run.out.
aihour() { perfin "a=\$(jq -rn 'now - 3600 | floor | todate'); perf_streams \"\$(jq -n --arg a \"\$a\" '\$a | fromdate')\" > '$T/$CASE/streams' && perf_ai \"\$a\" '$T/$CASE/streams' < /dev/null"; }

# Bug: the range left out the earlier tries of a build that block() moves to the kept folder, <card>.out.first and
# <card>.out.first-2 (lib/push.sh), so a build that stalled twice lost its first tries' readings.
t_perfkepttries() {
  local k=$T/$CASE/state/kept/cK out a
  a=$(perfago 60)
  put "$k/cK.out.first" '{"type":"system","subtype":"init","written_at":"'"$a"'"}\n{"type":"system","subtype":"api_retry","error_status":429}\n'
  put "$k/cK.out.first-2" '{"type":"system","subtype":"init","written_at":"'"$a"'"}\n{"type":"system","subtype":"api_retry","error_status":529}\n'
  out=$(perffn Linux "$T/$CASE" rangefix perf_streams "$((EPOCHSECONDS - 3600))" 2>&1)
  jq -se '[.[] | select(.card == "cK" and .cli == "claude")] | length == 2 and (map(.retries."429") | add) == 1 and (map(.retries."529") | add) == 1' <<<"$out" > /dev/null \
    || fail "perf_streams from an hour ago, with $k holding cK.out.first and cK.out.first-2 written a minute ago: want a line for each, got $out"
}

# Bug: a Codex try that the API refused on stderr alone was lost to the range: its empty output was passed over before
# its stderr was read (the stream has no first line to name Codex), outfirst() kept the stdout of a refused try and not
# its stderr, which the next try wrote over, and a kept review's empty events could not be told for Codex's. Here: a
# build refused twice (a stream that began, then an empty one) and then done, and a review refused before its stream
# began and then done; a Claude review's empty events with the same err are not read as Codex's.
t_perfcodexstderr() {
  setup '[]'
  local c=$T/$CASE/cards k=$ST/kept n=$EPOCHSECONDS out
  mkdir -p "$c" "$k/cN"
  # The build's tries, as apitries() (lib/session.sh) leaves them: each refused one copied by outfirst() before the next.
  put "$c/cS.out" '{"type":"thread.started","thread_id":"t-s1"}\n{"type":"turn.started"}\n'
  put "$c/cS.err" 'API Error: 429 rate limited\n'; : > "$c/cS.out.codex"
  fx_in "outfirst '$c/cS'"
  : > "$c/cS.out"; put "$c/cS.err" 'API Error: 429 again\n'
  fx_in "outfirst '$c/cS'"
  grep -q 'API Error: 429 rate limited' "$c/cS.outerr.first" && grep -q 'API Error: 429 again' "$c/cS.outerr.first-2" \
    || fail "outfirst on a Codex try (cS.out.codex there) twice did not keep each try's stderr: $(ls "$c") $(cat "$T/$CASE/run.out")"
  put "$c/cS.out" '{"type":"thread.started","thread_id":"t-s3"}\n{"type":"turn.started"}\n{"type":"turn.completed"}\n'; : > "$c/cS.err"
  touch -d "@$((n - 30))" "$c/cS.out.first"; touch -d "@$((n - 20))" "$c/cS.out.first-2"; touch -d "@$((n - 10))" "$c/cS.out"
  # The review: refused before its stream began, kept by reviewkeep() as codexreview() keeps it, then run again and done.
  : > "$c/cR.events"; put "$c/cR.err" 'API Error: 429 slow down\n'
  fx_in "reviewkeep '$c/cR' '' codex"
  put "$c/cR.events" '{"type":"thread.started","thread_id":"t-r2"}\n{"type":"turn.started"}\n{"type":"turn.completed"}\n'; : > "$c/cR.err"
  touch -d "@$((n - 30))" "$k/cR/cR.review.events"
  : > "$k/cN/cN.review.events"; put "$k/cN/cN.review.err" 'API Error: 429 slow down\n'
  aihour; out=$(cat "$T/$CASE/run.out")
  jq -e '.codex.sessions == 5 and .codex.retries == {"429": 3, "529": 0} and .claude == null' <<<"$out" > /dev/null \
    || fail "the AI CLIs' readings of the tries in $c (cS: refused with a stream, refused with none, done; cR: refused with none, done) and $k: want 5 Codex sessions and 3 retries on 429, got $out"
  # The build's line keeps its earlier tries (outkeep(), lib/records.sh): each with its stderr, the empty one too.
  fx_in "outkeep cS build '{\"usage\":{\"input\":1}}'"
  [ -e "$k/cS/cS.build-2.out" ] && grep -q 'API Error: 429 again' "$k/cS/cS.build-2.outerr" && [ ! -e "$c/cS.outerr.first-2" ] \
    || fail "outkeep cS build did not keep the empty refused try with its stderr in $k/cS: $(ls "$k/cS" "$c" 2>&1) $(cat "$T/$CASE/run.out")"
  # The tries are kept with their times (the done try is from 10 s ago): a copy timed when outkeep ran was read after
  # the done try, so no later try followed the refused one and its refusal was not counted.
  aihour; out=$(cat "$T/$CASE/run.out")
  jq -e '.codex.sessions == 5 and .codex.retries == {"429": 3, "529": 0}' <<<"$out" > /dev/null \
    || fail "the AI CLIs' readings once outkeep kept cS's tries in $k/cS: want 5 Codex sessions and 3 retries on 429, got $out"
}

# Bug: a failed Codex review's events were read from the original, with no session file (codexreview() removes it once
# reviewkeep() copies it), and its kept copy, which has that session file and was written after it, was passed over as
# a copy: the range lost the review's time to first token and its peak context.
t_perfkeptcopy() {
  setup '[]'
  local c=$T/$CASE/cards r=$T/$CASE/roll.jsonl out a b
  a=$(perfago 50); b=$(perfago 45)
  put "$c/cF.events" '{"type":"thread.started","thread_id":"t-f"}\n{"type":"turn.started"}\n{"type":"turn.failed","error":{"message":"boom"}}\n'
  : > "$c/cF.err"
  put "$r" '{"timestamp":"'"$a"'","type":"event_msg","payload":{"type":"task_started"}}
{"timestamp":"'"$b"'","type":"response_item","payload":{"type":"reasoning"}}
{"timestamp":"'"$b"'","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":9000}}}}\n'
  fx_in "reviewkeep '$c/cF' '$r' codex && rm -f '$r'"
  touch -d "@$((EPOCHSECONDS - 40))" "$c/cF.events"
  perfin "perf_streams $((EPOCHSECONDS - 3600))"; out=$(cat "$T/$CASE/run.out")
  jq -se '[.[] | select(.card == "cF")] | length == 1 and .[0].kind == "review" and .[0].peak == 9000 and .[0].ttft == [5]' <<<"$out" > /dev/null \
    || fail "perf_streams with cF.events and its kept copy $ST/kept/cF/cF.review.events (with its session file, written after it): want one line read with the session file (peak 9000, ttft [5]), got $out"
}

# Bug: a test line's wait for a slot was counted twice in the range's slotLockWait: as the line's slotWait (or wait) and
# as the slot entry that line() (lib/records.sh) adds to its waits from that wait. The line here is line()'s own.
t_perfslotonce() {
  setup '[]'
  local out
  perfin "l=\$(line cP 7 test ok '{\"sec\":60,\"wait\":10,\"slotWait\":10}') && printf '%s\n' \"\$l\" && a=\$(jq -rn 'now - 3600 | floor | todate') && perf_pipe \"\$a\" null null null <<<\"\$l\""
  out=$(cat "$T/$CASE/run.out")
  jq -se '.[0].waits == [{"name": "slot", "sec": 10}] and .[1].wallSec.slotLockWait == 10 and .[1].wallSec.tests == 50' <<<"$out" > /dev/null \
    || fail "perf_pipe of the test line that line cP 7 test ok '{\"sec\":60,\"wait\":10,\"slotWait\":10}' wrote (its waits [slot 10]): want slotLockWait 10 and tests 50, got $out"
}

# Bug: the records-lock wait before a mutation check (mutstep(), lib/mutate.sh: in the test line's sec, not in its
# slotWait) counted as test time and as no wait in the Health panel. A one-second run that ended 3 s or more before a
# one-second check, with no slot wait: the test line that line() then writes holds that wait as records, and perf_pipe
# counts it in slotLockWait and takes it out of tests, which keeps the run's and the check's 2 s.
t_perflockwait() {
  setup '[]'
  local out
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  perfin 'mkdir -p "$CARDS" || exit 9; e=$((EPOCHSECONDS - 3)); sec=1 TEST_STEPWAIT=0 TEST_STEPEND=$e TEST_STEPWAITAT=""
    mutgate() { SECONDS=$((SECONDS + 1)); MUTOFF=""; return 0; }; mutstep "$CARDS/cP"
    l=$(line cP 7 test ok "$(jq -cn --argjson s "$sec" "{sec: \$s, slotWait: 0}")") && printf "%s\n" "$l" && a=$(jq -rn "now - 3600 | floor | todate") && perf_pipe "$a" null null null <<<"$l"'
  out=$(cat "$T/$CASE/run.out")
  jq -se '[.[0].waits[]? | select(.name == "records") | .sec] as $g | ($g | length) == 1 and $g[0] >= 3 and .[0].sec == $g[0] + 2
    and .[1].wallSec.tests == 2 and .[1].wallSec.slotLockWait == $g[0]' <<<"$out" > /dev/null \
    || fail "mutstep after a one-second run that ended 3 s before a one-second check, then the test line and perf_pipe of it: want the line's waits to hold one records wait of 3 s or more, sec that wait + 2, tests 2 and slotLockWait that wait, got $out"
}

# Bug: a Codex retry was dated by the start of its session file, else, with that file removed (codexreview() removes a
# passed review's), by the output's last write, so a range counted refusals from before it, and a review that began
# before the range gave none of the retries it made in it. Codex gives a retry no time: it is dated by the time it cannot
# be before, that of the model's item the stream completed last before it, as the session file times it. Here, in the
# last 5 minutes, each with one retry on 429: cA began 6 minutes ago and its retry follows its second item, of 90 s ago
# (1); cD began 6 minutes ago and its retry follows its first item, of 350 s ago, though a later one is of 30 s ago (0);
# cB has no session file (0); cC's session began 2 minutes ago, with no item before its retry (1).
# Bug: a tool item was dated by its call, though the stream completes it when its result comes: cE's review began
# 6 minutes ago, called tool k0 355 s ago (its result 352 s ago) and k1 350 s ago, had k1's result 70 s ago and then its
# retry (1). Bug, too, if every call is dated by one result: cG's two calls, k1 of 350 s ago and k2 of 345 s ago, have
# their results 70 s and 340 s ago, and its retry follows the first done, k2 (0); taken in cE by the first result and
# in cG by the last, each reads wrong. A swap of two calls' results leaves the same times, so cE and cG cannot see it:
# bug if a call is dated by a result that is not its own (by call_id), as results taken in order are: cH's call k1 of
# 350 s ago has no result yet, its call k2 of 290 s ago has its result 70 s ago, and its retry follows one item done,
# the earliest k1's call (0); k2's result given to k1, the first call, leaves k2 dated by its call, 290 s ago (1).
# Bug: Codex's hook warning (an
# error item, cxstart() in helpers/codex.sh) was counted as a model item: cF's build began 320 s ago and its retry
# follows that warning alone, before its first answer of 60 s ago (0).
t_perfcodexdate() {
  local c=$T/$CASE/cards s=$T/$CASE/codex/sessions/2026/12/02 out e i x
  e='{"type":"error","message":"Reconnecting... 1/5 (unexpected status 429 Too Many Requests)"}\n'
  i='{"type":"item.completed","item":{"type":"reasoning"}}\n'
  x='{"type":"item.started","item":{"type":"command_execution"}}\n{"type":"item.completed","item":{"type":"command_execution"}}\n'
  put "$c/cE.events" '{"type":"thread.started","thread_id":"t-e"}\n{"type":"turn.started"}\n'"$x$x$e"'{"type":"turn.completed"}\n'
  put "$s/rollout-e-t-e.jsonl" "$(rollline 360)$(rollline 355 function_call k0)$(rollline 352 function_call_output k0)$(rollline 350 function_call k1)$(rollline 70 function_call_output k1)"
  put "$c/cG.events" '{"type":"thread.started","thread_id":"t-g"}\n{"type":"turn.started"}\n'"$x$e$x"'{"type":"turn.completed"}\n'
  put "$s/rollout-g-t-g.jsonl" "$(rollline 360)$(rollline 350 function_call k1)$(rollline 345 function_call k2)$(rollline 340 function_call_output k2)$(rollline 70 function_call_output k1)"
  put "$c/cH.events" '{"type":"thread.started","thread_id":"t-h"}\n{"type":"turn.started"}\n'"$x"'{"type":"item.started","item":{"type":"command_execution"}}\n'"$e"'{"type":"turn.completed"}\n'
  put "$s/rollout-h-t-h.jsonl" "$(rollline 360)$(rollline 350 function_call k1)$(rollline 290 function_call k2)$(rollline 70 function_call_output k2)"
  put "$c/cF.out" '{"type":"thread.started","thread_id":"t-f"}\n{"type":"item.completed","item":{"type":"error","message":"hook trust bypassed"}}\n{"type":"turn.started"}\n'"$e$i"'{"type":"turn.completed"}\n'
  put "$s/rollout-f-t-f.jsonl" "$(rollline 320)$(rollline 60 reasoning)"
  put "$c/cA.events" '{"type":"thread.started","thread_id":"t-a"}\n{"type":"turn.started"}\n'"$i$i$e"'{"type":"turn.completed"}\n'
  put "$s/rollout-a-t-a.jsonl" "$(rollline 360)$(rollline 350 reasoning)$(rollline 90 function_call)"
  put "$c/cD.events" '{"type":"thread.started","thread_id":"t-d"}\n{"type":"turn.started"}\n'"$i$e$i"'{"type":"turn.completed"}\n'
  put "$s/rollout-d-t-d.jsonl" "$(rollline 360)$(rollline 350 reasoning)$(rollline 30 reasoning)"
  put "$c/cB.events" '{"type":"thread.started","thread_id":"t-b"}\n{"type":"turn.started"}\n'"$i$e"'{"type":"turn.completed"}\n'
  put "$c/cC.events" '{"type":"thread.started","thread_id":"t-c"}\n{"type":"turn.started"}\n'"$e"'{"type":"turn.completed"}\n'
  put "$s/rollout-c-t-c.jsonl" "$(rollline 120)"
  out=$(perffn Linux "$T/$CASE" rangefix perf_streams "$((EPOCHSECONDS - 300))" 2>&1)
  jq -se 'map({key: .card, value: .retries."429"}) | from_entries == {"cA": 1, "cB": 0, "cC": 1, "cD": 0, "cE": 1, "cF": 0, "cG": 0, "cH": 0}' <<<"$out" > /dev/null \
    || fail "perf_streams of the last 5 minutes (cA: retry after an item of 90 s ago, cD: after one of 350 s ago, cB: no session file, cC: session from 2 minutes ago, cE: after tools k0 (result 352 s ago) and k1 (called 350 s ago, result 70 s ago), cF: after the hook warning alone, session from 320 s ago, cG: after the first of calls k1 (result 70 s ago) and k2 (result 340 s ago), cH: after one item done, call k1 of 350 s ago unanswered and call k2 of 290 s ago with its result 70 s ago): want 1, 0, 1, 0, 1, 0, 0 and 0 retries on 429, got $out"
}
