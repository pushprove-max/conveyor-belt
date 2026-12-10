#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the guards of the planner (lib/planrun.sh), called in the engine with no planning run: the plans folder
# kept to its owner (plancmd()), what a stop prints (planstop()), the reads made while a decision is saved (prvput()),
# the seat a start checks once (planstart()) and the cap of a Codex run read while its output is quiet (planwatch()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry h1c90c1ed1371 (review E1). Bug it catches: a plans folder made before the fix with the umask 0002
# (mode 775) stayed open after it: `plan list`, a plan command that writes nothing, left another user of the host able
# to read the talks, and one of the group able to change plan.json and spend.jsonl. Self-heals entry h847470531716
# (review E1): with the plans folder alone closed, a user who had opened an older plan's folder (mode 775) before kept
# reading its talk, and editing its record, through that handle: each folder under it is closed too.
t_planlistprivate() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && mkdir -p "$PLANS/p1/artifacts" && chmod 775 "$PLANS" "$PLANS/p1" "$PLANS/p1/artifacts" && umask 0002 \
    && plancmd list && for f in "$PLANS" "$PLANS/p1" "$PLANS/p1/artifacts"; do p_owner "$f"; done'
  [ "$RC" = 0 ] && [ "$(tail -n 3 "$T/$CASE/run.out" | cut -d ' ' -f 3 | sort -u)" = 700 ] \
    || fail "plan list left an older plans folder, or a folder of a plan, open to others (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h22252d6e6175 (review E4). Bug it catches: plan stop read the record after it let go of the plan's
# lock, so a resume that started run 2 in that gap made it print that run 1 "ended running before the stop reached
# it", though the stop ended run 1. The resume is put in that gap: run 2 starts as soon as the stop has ended run 1.
t_planstopnext() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" || exit 1
    mkdir -p "$PLANS/p1/runs" && : > "$PLANS/p1/runs/1.out" && : > "$PLANS/p1/messages.jsonl" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, pid: null, pstart: null}" \
      > "$PLANS/p1/plan.json" || exit 1
    eval "$(declare -f planfinish | sed "1s/planfinish/planfinish0/")"
    planfinish() { planfinish0 "$@" && plansave p1 ". + {state: \"running\", run: 2}"; }
    planstop p1'
  [ "$RC" = 0 ] && grep -qx 'conveyor: plan p1: run 1 stopped' "$T/$CASE/run.out" \
    || fail "plan stop did not say it stopped run 1 when run 2 started after it (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entries h4ca4b89da8ef, h606dc43c364d, h0da3d38f8dbb and h0663db7163bf. Bug it catches: prvput() wrote a
# decision first to <name>.<pid> beside it, so a plan list or a run's prompt read then (neither takes the plan's lock)
# showed that file as one more decision, or a half-written one. The reads are made between the write and its rename,
# the list through `plan list` (plancmd()) whole. Review E1: that list closed the plans folder with `chmod -R`, which
# failed on a file renamed away while it ran, so the list was refused before it read a decision. Here a plan's filing
# folder goes after the list found it open and before it closes it, as a filing that is refused removes its folder.
# A `chmod -R` cannot be paused inside its walk, so the wrapper gives a recursive call the gone folder too, as that
# walk would have listed it before it went (review E5: with the folder gone before the call, `chmod -R` passed).
t_planputtemp() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" "$PLANS/p1/filing" && echo "{\"id\": \"old\"}" > "$PLANS/p1/artifacts/decision/d1" \
      && : > "$PLANS/p1/messages.jsonl" && command chmod 775 "$PLANS/p1/filing" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"done\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    chmod() { local a=("$@"); [[ " $* " != *" -R "* ]] || a+=("$PLANS/p1/filing"); rm -rf "$PLANS/p1/filing"; command chmod "${a[@]}"; }
    mv() { [ -n "${seen:-}" ] || { seen=1; plancmd list | jq -c ".[] | {decisions, decisionNames}"; planprompt p1 | grep "^### "; }; command mv "$@"; }
    prvput p1 decision d1 "{\"id\": \"new\"}"'
  [ "$RC" = 0 ] && grep -qx '{"decisions":\[{"id":"old"}\],"decisionNames":\["d1"\]}' "$T/$CASE/run.out" \
    && [ "$(grep -c '^### ' "$T/$CASE/run.out")" = 1 ] \
    || fail "a read made while a decision was being saved saw its unfinished file, or plan list failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Reviews E2 and E4. Bug it catches: plan start checked the seat, saved the plan's record, and plango() checked the
# seat again; when that second check failed (agy's list of models timed out) the command printed no id but left the
# plan, at the state new with no turn, in `plan list`, and removing it made a Board refresh at that moment fail. Here a
# second check fails: the start must make none, and start its first turn.
t_planstartonce() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    echo "plan this" > "$T/$CASE/msg"
    planseat() { [ ! -e "$T/$CASE/seen" ] || { plandie "agy list failed; nothing started"; return; }; : > "$T/$CASE/seen"; }
    planrun() { :; }
    planstart --cli antigravity --model gemini-4-neon --effort high "$T/$CASE/msg"; echo "rc=$?"
    plancmd list | jq -c "map(.state)"'
  grep -qx 'rc=0' "$T/$CASE/run.out" && [ "$(tail -n 1 "$T/$CASE/run.out")" = '["running"]' ] \
    || fail "plan start checked the seat a second time after it saved the record (wanted rc=0 and one running plan): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hcf8ad1966c2f (review E2). Bug it catches: a Codex run whose session file's running total passed
# the cap went on while its output was quiet: planwatch() read that file only when a new output line came. Here the
# run's output holds its thread already, its session file holds 1000000 input tokens (over a $0.5 cap) and no line
# comes: the output is a FIFO the case holds open. The runner planwatch() ends at the cap is a subshell waiting up to
# 20 seconds on a FIFO no one writes; with the bug it ends by itself, uncut (exit 142, not 143 of the TERM).
t_planwatchquiet() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" || exit 1
    export CODEX_HOME=$T/$CASE/codex-home; PLANTICK=0.2
    mkdir -p "$PLANS/p1/runs" "$CODEX_HOME/sessions/2026" && mkfifo "$T/$CASE/cli" "$T/$CASE/runner" || exit 1
    echo "{\"type\": \"thread.started\", \"thread_id\": \"th-quiet\"}" > "$PLANS/p1/runs/1.out"
    jq -cn "{type: \"event_msg\", payload: {type: \"token_count\", info: {total_token_usage: {input_tokens: 1000000, cached_input_tokens: 0, output_tokens: 10}}}}" \
      > "$CODEX_HOME/sessions/2026/rollout-2026-01-01T00-00-00-th-quiet.jsonl" || exit 1
    ( read -r -t 20 _ <> "$T/$CASE/runner" ) & r=$!
    exec {w}<> "$T/$CASE/cli"
    planwatch p1 1 codex gpt-6.1-sol low 0.5 "$r" < "$T/$CASE/cli" {w}>&- & pw=$!
    wait "$r"; echo "runner=$?"
    exec {w}>&-; wait "$pw"
    [ ! -e "$PLANS/p1/runs/1.cap" ] || echo capped'
  grep -qx 'runner=143' "$T/$CASE/run.out" && grep -qx capped "$T/$CASE/run.out" \
    || fail "the quiet Codex run was not ended at the cap: $(cat "$T/$CASE/run.out")"
}
