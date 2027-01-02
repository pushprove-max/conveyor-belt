#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# build brief of a stabilize card (speedbrief()), the passing result of the speed-up check (speedproof()) and the
# archive run's hold of a card whose follow-up was closed on GitHub (archiverun()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# Bug it catches: the brief of a stabilize card said the file must not cost more than 1.10 times what it costs on
# main's code, "the CPU seconds above only when that run gives none", which reads as 1.10 times those CPU seconds;
# speedproof() holds the file to the CPU seconds above themselves when main's run gives none. The brief must say so.
t_h31stabbrief() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && speedbrief c7 "$CONVEYOR_MAIN" f.test.sh "{\"number\":7,\"body\":\"VERDICT: stabilise\"}"'
  # A saved stabilise verdict must be shown in American English in the build brief.
  [ "$RC" = 0 ] && grep -qF "The verdict of this issue is stabilize." "$T/$CASE/run.out" \
    && grep -qF "must not make it cost more than 1.10 times what it costs on main's code, run alone in the same step of the check, or, when that run gives none, more than the CPU seconds above." "$T/$CASE/run.out" \
    || fail "the stabilise brief does not say that with no CPU seconds from main's run the file may cost no more than the CPU seconds above (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a failed main run must explain the median comparison, and a silent changed run needs CPU time.
t_h31speedwhy() {
  local wt=$T/$CASE/cards/c7
  setup '[]'
  echo slow > "$R/f.test.sh" && git -C "$R" add f.test.sh && git -C "$R" commit -qm 'a slow test' || fail "main's file"
  tctimes f.test.sh 21 22 23
  echo 'grep -q fast f.test.sh' > "$STUB/mainrun-cmd"
  git -C "$R" worktree add -q --detach "$wt" && echo fast > "$wt/f.test.sh" && git -C "$wt" add -A || fail "the card's change could not be staged"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && speedproof c7 "'"$wt"'" "{\"number\":7}" f.test.sh'
  [ "$RC" = 0 ] && grep -qF "lower than its median on record, 22 CPU s (its run on main's code in the same step failed)." "$wt.unfixed" \
    || fail "the passing speed-up check did not say main's run failed (exit $RC): $(cat "$T/$CASE/run.out" "$wt.unfixed" 2>&1)"
}

# Bug it catches: a follow-up ended only when a card of it landed or was pushed, so one closed on GitHub with no card
# (also one unfile() withdrew, closed as not planned, which its parent's filed line still names) and one a card closed
# as already done on main (closed(), a closed line) kept the parent's lines live for ever. Parents c5-5 (follow-up #50,
# closed on GitHub, no card) and c6-6 (#60, closed on GitHub by its card c60-60's closed line) are moved; c7-7, whose
# follow-up #70 is still open, stays live, and #70 was asked (a fix that drops every follow-up passes the first check).
t_h31archclosed() {
  local t c
  setup '[]'
  t=$(jq -rn 'now - 100 * 86400 | todate')
  for c in 5 6 7; do
    jq -cn --arg c "c$c-$c" --argjson n "$c" --arg t "$t" '{card: $c, issue: $n, time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: ""} as $b
      | ($b + {step: "picked", result: "ok"}), ($b + {step: "landed", result: "ok", sha: "abc1234"}), ($b + {step: "filed", result: "ok", followups: [$n * 10]}),
        ($b + {step: "pushed", result: "ok"}), ($b + {step: "issue", result: "ok"})' >> "$ST/cards.jsonl"
  done
  jq -cn --arg t "$t" '{card: "c60-60", issue: 60, time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: ""} as $b
    | ($b + {step: "picked", result: "ok"}), ($b + {step: "closed", result: "ok", reason: "ALREADY-DONE: main does it"})' >> "$ST/cards.jsonl"
  echo '[{"number": 50}, {"number": 60}]' > "$STUB/closed-issues.json"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'rm -f "$ARCHLAST"; archiverun'
  [ "$RC" = 0 ] && ! grep -qF '"card":"c5-5"' "$ST/cards.jsonl" && ! grep -qF '"card":"c6-6"' "$ST/cards.jsonl" \
    || fail "the archive run kept a card whose follow-up was closed on GitHub (exit $RC): $(cat "$T/$CASE/run.out" "$ST/cards.jsonl")"
  [ "$(jq -sr 'map(select(.card == "c7-7")) | length' "$ST/cards.jsonl")" = 5 ] && grep -qw 70 "$STUB/closed-batch" \
    || fail "the archive run moved c7-7, whose follow-up #70 is open, or did not ask GitHub about #70: $(cat "$ST/cards.jsonl" "$STUB/closed-batch" 2>&1)"
}

# Bug it catches (F2): mainrun() treated an unreadable/damaged maintest.json as {}, skipping the 90% short-run check and
# overwriting .full, .pass and .filed. Damaged file must fail before any test runs or write; missing file still runs.
t_h31mainrunbadrecord() {
  setup '[]'
  printf '{broken\n' > "$ST/maintest.json" || fail "could not write damaged maintest.json"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" || exit 9
    tests() { touch "$STUB/ran-main"; printf "ok 1\nok 2\n" > "$1.test"; return 0; }
    mainrun "true" ""'
  [ "$RC" != 0 ] && grep -q 'whole test on main did not run: its record could not be read' "$T/$CASE/run.out" \
    && [ ! -e "$STUB/ran-main" ] && [ "$(cat "$ST/maintest.json")" = '{broken' ] \
    || fail "mainrun() did not refuse damaged maintest.json before running (rc $RC): $(cat "$ST/maintest.json"; cat "$T/$CASE/run.out")"
  rm -f "$ST/maintest.json"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" || exit 9
    deps() { :; }
    slot_pool() { :; }
    tests() { touch "$STUB/ran-main"; printf "ok 1\nok 2\n" > "$1.test"; return 0; }
    mainrun "true" ""'
  [ "$RC" = 0 ] && [ -e "$STUB/ran-main" ] && [ "$(jq -r '.full' "$ST/maintest.json")" = 2 ] \
    || fail "mainrun() did not run and save .full with no maintest.json (rc $RC): $(cat "$ST/maintest.json" 2>&1; cat "$T/$CASE/run.out")"
  # Bug it catches (E10): a FIFO at maintest.json must fail immediately instead of blocking in jq under lock.
  rm -f "$ST/maintest.json" "$STUB/ran-main" && mkfifo "$ST/maintest.json" || fail "could not create FIFO maintest.json"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" || exit 9
    tests() { touch "$STUB/ran-main"; printf "ok 1\nok 2\n" > "$1.test"; return 0; }
    mainrun "true" ""'
  rm -f "$ST/maintest.json"
  [ "$RC" != 0 ] && [ ! -e "$STUB/ran-main" ] \
    && grep -q 'whole test on main did not run: its record could not be read' "$T/$CASE/run.out" \
    || fail "mainrun() did not fail fast on FIFO maintest.json (rc $RC): $(cat "$T/$CASE/run.out")"
}
