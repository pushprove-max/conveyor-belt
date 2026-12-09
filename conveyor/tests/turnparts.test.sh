#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the parts of the loop's turn (lib/run.sh) that end its own cards (turnended()) and count the cards
# against the cap (turncount()), and the loop's start (run()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh" # gonecard(), wtchange()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs()
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Self-heals entry hd22841eec916. Bug it catches: the loop's card c7 started a session after the turn that last listed
# what ran under it, then its own process died. turnended() ended only the processes of that older list, blocked the
# card, and left the session running in its worktree; `retry` then skips a blocked card, so nothing ever ended it.
# The session is a stand-in with the card's mark (CONVEYOR_CARDRUN) working in the card's worktree, as leftin() finds one.
t_turnendedleft() {
  local c=c20260101T000000-t-7 ended kid
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard $c 7 $ended "$(date)"; wtchange $c
  (cd "$T/$CASE/cards/$c" && CONVEYOR_CARDRUN=$c exec sleep 600) & kid=$! # sleep: the session the card started, still running
  fx_in "declare -A mine=([$ended]='$c 7') took=() ranon=() kids=(); now=running; turnended"
  case $(ps -o stat= -p $kid) in
    ""|*Z*) wait $kid 2>/dev/null ;;
    *) kill $kid; wait $kid 2>/dev/null; fail "turnended() blocked $c and left the session it started after the last turn running: $(cat "$T/$CASE/run.out")" ;;
  esac
  [ "$(st "select(.card == \"$c\") | .step" | tail -n 1)" = blocked ] || fail "turnended() did not block $c: $(st "select(.card == \"$c\")") $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hee449d8bf326. Bug it catches: `retry 7` (and `retry 8`) ended and moved out a card of the loop's
# while the loop's turn ended it too, after the turn read the card's step and before its block(). block() then left
# the card (exit 2), but the turn still said the card was blocked and that `retry` takes the issue again: the issue was
# back in the queue already. c7's process is gone (turnended()'s own block); c8's process lives with no process of its
# step for longer than the pack's stuck (its block through endcard()). retry acts at that point: gonewt(), the one
# step between the two, is wrapped to block the card as retry's endcard() does and move it out (retry()).
t_turnendedretried() {
  local c7=c20260101T000000-t-7 c8=c20260101T000000-t-8 ended alive
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for c7's process, ended
  sleep 600 & alive=$! # sleep: a stand-in for c8's process, alive and doing nothing
  gonecard $c7 7 $ended "$(date)"; gonecard $c8 8 $alive "$(p_started $alive)"; wtchange $c7; wtchange $c8
  touch -d @1000000000 "$T/$CASE/cards/$c8" # nothing written in c8's worktree for longer than stuck and reviewPause
  fx_in "eval \"real_\$(declare -f gonewt)\"
    gonewt() { real_gonewt \"\$@\" || return; ( block \"\$1\" \"\${1##*-}\" \"\$2\" 'retry ended it' ) >/dev/null 2>&1; locked retry \"\${1##*-}\" >/dev/null 2>&1; }
    declare -A mine=([$ended]='$c7 7' [$alive]='$c8 8') took=() ranon=() kids=(); now=running; turnended"
  kill $alive 2>/dev/null; wait $alive 2>/dev/null
  ! grep -q 'takes issue #' "$T/$CASE/run.out" \
    || fail "turnended() said a card retry had moved out is blocked and that retry takes its issue again: $(cat "$T/$CASE/run.out")"
  [ -z "$(st "select(.card == \"$c7\" or .card == \"$c8\")")" ] && [ "$(jq -r 'select(.step == "blocked") | .reason' "$ST/retried.jsonl" | sort -u)" = 'retry ended it' ] \
    || fail "the cards retry moved out are not each blocked once, by retry: $(cat "$ST/cards.jsonl" "$ST/retried.jsonl")"
}

# Self-heals entry h248aea99db68. Bug it catches: a loop's start deleted the record of a push whose process was gone
# (a loop killed during its push), so with no push after it (push turned off), `conveyor.sh health` showed no push at
# all, not the stale one with its log. The record stays until the next push writes its own (pushended(), lib/push.sh).
t_runpushstale() {
  local ended
  setup "[]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the killed push's process, ended
  printf '{"pid":%d,"since":"2026-01-01T00:00:00Z","sha":"abc1234","stage":"hook"}\n' "$ended" > "$ST/pushing"
  # run() itself: the record is read at the loop's start, which no part of a turn reaches.
  serveeng "$SRC" 'nojobs; run 1' > "$STUB/run.out" 2>&1
  [ "$(jq -r .pid "$ST/pushing" 2>/dev/null)" = "$ended" ] || fail "the loop's start deleted the stale push record: $(cat "$STUB/run.out")"
}

# Self-heals entry h8532fbcface7. Bug it catches: a `conveyor.sh land-branch` card runs in that command's process, not as
# a job of the loop, so the loop's count against the cap left it out: with cap 1 and that card building, the loop
# picked #7 too. The land-branch card is a stand-in: an open card of #9 whose worktree line names a live process.
t_runcapother() {
  local alive
  setup "[$(issue 7 2026-01-01)]"; loop control cap 1 > /dev/null || fail "cap 1 was refused"
  sleep 600 & alive=$! # sleep: the land-branch command's process, alive
  gonecard c20260101T000000-t-9 9 $alive "$(p_started $alive)"
  # run() itself: the count and the pick it holds are two parts of its turn.
  serveeng "$SRC" 'nojobs; card() { record "$1" "$2" closed ok; }; run 1' > "$STUB/run.out" 2>&1
  kill $alive 2>/dev/null; wait $alive 2>/dev/null
  [ -z "$(st 'select(.issue == 7)')" ] || fail "cap 1 with a land-branch card building: the loop picked #7 beside it: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(cat "$STUB/run.out")"
}
