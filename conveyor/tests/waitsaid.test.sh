#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: what the shell's own wait says when it loses a step's exit status (watch(), lib/session.sh): it
# reaches the card log for every step, and the reason of a failed build session on any CLI (session1(), agyfailed()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/lostwait.sh"

# Bug it catches: watch() kept its wait's words in <output file>.wait for session1() alone and removed the file, so a
# review or test step (whose callers never read WAITSAID) whose status the shell lost left no trace in the card log
# (watch()'s stderr), where the words used to show. A review step whose status the shell loses: the log has them.
t_waitsaidlog() {
  setup '[]'; mkdir -p "$T/$CASE/wt"
  fx_in "$LOSTWAITDEF"'
    true & bp=$!; watch $bp "$T/$CASE/wt.events" "$T/$CASE/wt.live" review 2> "$T/$CASE/log"; echo "rc=$?"; [ ! -e "$T/$CASE/wt.events.wait" ] || echo kept'
  [ -e "$STUB/waitlost" ] || fail "the review step's wait never lost its status, so the case proves nothing: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/run.out")" = rc=127 ] && grep -Eq '^bash: wait: pid [0-9]+ is not a child of this shell$' "$T/$CASE/log" \
    || fail "watch <pid> <wt>.events <wt>.live review, its wait lost by the shell: the card log (its stderr) has no line of the shell's message, or <wt>.events.wait was kept (out: $(cat "$T/$CASE/run.out"); log: $(cat "$T/$CASE/log"))"
}
# Bug it catches: a real caller of watch() (codexreview() for a review, testonce() for a test step) that sent watch()'s
# stderr elsewhere lost the shell's message from the card log (the caller's stderr), though watch() alone wrote it.
# <call> runs in the engine's shell, its stderr the case's log, with the first step watch() waits for lost.
waitsaidcaller() { # <call> <what it is>
  setup '[]'
  fx_in "$LOSTWAITFIRST"'
    w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" && mkdir -p "$w.testlog" || exit 9
    '"$1"' > /dev/null 2> "$T/$CASE/log"; echo "rc=$?"'
  [ -e "$STUB/waitlost" ] || fail "$2: its wait never lost its status, so the case proves nothing: $(cat "$T/$CASE/run.out")"
  grep -Eq '^bash: wait: pid [0-9]+ is not a child of this shell$' "$T/$CASE/log" \
    || fail "$2, its wait lost by the shell: the card log (its stderr) has no line of the shell's message (out: $(cat "$T/$CASE/run.out"); log: $(cat "$T/$CASE/log"))"
}
# shellcheck disable=SC2016 # expanded in the engine's shell
t_waitsaidcodexreview() { waitsaidcaller 'REVIEW_TIMEOUT=60 codexreview "$w" brief instructions m low' "codexreview <worktree> brief instructions m low"; }
# shellcheck disable=SC2016 # expanded in the engine's shell
t_waitsaidtestonce() { waitsaidcaller 'LIVE=0.2 STUCK=1200 TEST_TIMEOUT=60 SLOT_HOME=$T/$CASE/slot testonce "$w" true' "testonce <worktree> true"; }

# Bug it catches: session1() added "the shell said" to a failed session's reason on every CLI but Antigravity
# (agyfailed() printed only agy's stderr), so an agy build that did work, reported an error and whose status the shell
# lost was blocked with an agy reason that held no word of the shell's message.
t_waitsaidagy() {
  agywarm
  printf '%s\n' 'echo two >> a.txt; echo "agy: the tool failed" >&2' \
    "echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"the tool failed\",\"num_turns\":2,\"usage\":{\"input_tokens\":30,\"output_tokens\":4}}}'; exit 0" > "$STUB/agy-1"
  fx_in "$LOSTWAITDEF"'
    session1 "$FXWT" brief build > "$T/$CASE/why"; echo "rc=$?"'
  [ -e "$STUB/waitlost" ] || fail "the agy build's wait never lost its status, so the case proves nothing: $(cat "$T/$CASE/run.out")"
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && [ "$(sed -n 1p "$T/$CASE/why")" = 'agy session failed (exit 127)' ] \
    && [[ $(sed -n 2p "$T/$CASE/why") =~ ^the\ shell\ said:\ bash:\ wait:\ pid\ [0-9]+\ is\ not\ a\ child\ of\ this\ shell$ ]] \
    && [ "$(sed -n 3p "$T/$CASE/why")" = 'agy: the tool failed' ] \
    || fail "session1 <wt> brief build on agy, an error result after a change, its status lost by the shell: the reason is not \"agy session failed (exit 127)\", the shell's message, then agy's stderr (out: $(cat "$T/$CASE/run.out"); reason: $(cat "$T/$CASE/why"))"
}
# Bug it catches: an agy build that did a tool step, then an error result with no usage and no turn count, its status
# lost by the shell (127), was taken by nostart() for "the antigravity CLI is not installed", with no shell message.
t_waitsaidagynousage() {
  agywarm
  printf '%s\n' "echo '{\"event\":\"step_update\",\"step_update\":{\"state\":\"DONE\",\"step_type\":\"tool\",\"tool_name\":\"list_dir\"}}'" \
    "echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"the tool failed\"}}'; exit 0" > "$STUB/agy-1"
  fx_in "$LOSTWAITDEF"'
    session1 "$FXWT" brief build > "$T/$CASE/why"; echo "rc=$?"'
  [ -e "$STUB/waitlost" ] || fail "the agy build's wait never lost its status, so the case proves nothing: $(cat "$T/$CASE/run.out")"
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && [ "$(sed -n 1p "$T/$CASE/why")" = 'agy session failed (exit 127)' ] \
    && [[ $(sed -n 2p "$T/$CASE/why") =~ ^the\ shell\ said:\ bash:\ wait:\ pid\ [0-9]+\ is\ not\ a\ child\ of\ this\ shell$ ]] \
    || fail "session1 <wt> brief build on agy, a tool step then an error result of no usage or turns, its status lost by the shell: the reason is not \"agy session failed (exit 127)\" then the shell's message (out: $(cat "$T/$CASE/run.out"); reason: $(cat "$T/$CASE/why"))"
}
