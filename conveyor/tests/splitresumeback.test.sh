#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card that finishes the split an earlier card stopped filing (splitcheck(), splitfile(), splitcards(),
# lib/slices.sh) and cannot file a slice, so it withdraws the slices and builds the issue whole. What must stay true:
# the issue is never built whole beside an open slice of the plan, a kept one at a later place too; and each slice is
# held before it closes, so a pick from an open list asked before the close (turnask() and turnpick(), lib/run.sh)
# takes none. The fixtures (slices, big, SPLIT2, nicards, stopfiling, stopline, LOST) are those of slices.test.sh,
# testcards.test.sh, splitresume.test.sh and slicewithdraw.test.sh, each in its helpers/ file, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slicewithdraw.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitresume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# Card c6 is killed after its first slice #100101; a loop turn asks for the open issues (#100101 among them); c7-7 files
# slice 2, which GitHub saves as #100102 while its create times out, so c7-7 withdraws both and records the split as not
# filed; then the turn picks from the list it asked before the close. Bug caught: splitfile() closed the slices with no
# hold, and the split line ended the plan's hold, so the pick took the withdrawn #100101 while #7 built whole.
t_splitresumebackheld() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  # As GitHub lists them: opened by Conveyor's own account (the pick holds an issue opened from outside the project).
  jq -cs '.[0] + (.[1:] | map(. + {authorAssociation: "OWNER"}))' "$STUB/issues.json" "$STUB/filed" > "$STUB/asked.json" || fail "the open list could not be made"
  fx_in "LOSTAT=1; $LOST splitcheck c7-7 7"
  [ "$RC" = 0 ] && [ "$(sort "$STUB/closed" 2>/dev/null | tr '\n' ' ')" = '100101 100102 ' ] && [ -n "$(st 'select(.step == "split" and .card == "c7-7") | .card')" ] \
    || fail "splitcheck c7-7 7, slice 2 saved as #100102 and its create timed out: not both withdrawn and the split recorded (exit $RC, closed $(cat "$STUB/closed" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
  p=$(loop pick --dry --issues "$STUB/asked.json" --state "$ST") && [ "$p" != 100101 ] \
    || fail "the pick from the open list asked before #100101 closed ($(jq -c 'map(.number)' "$STUB/asked.json")) took the withdrawn #100101 (exit $?): $p"
  [ "$(jq -c '.held | map(select(. > 100000)) | sort' "$ST/control.json")" = '[100101,100102]' ] \
    || fail "splitcheck c7-7 7 withdrew #100101 and #100102 with no hold: $(cat "$ST/control.json")"
}

# Card c6 files #100101 and #100102 and is killed at its split line; the owner closes #100101 as not planned. c7-7 files
# slice 1 again, which GitHub saves as #100103 while its create times out. Bug caught: only #100103 was withdrawn, as
# the kept #100102, at a later place, was not read yet, so #7 was built whole beside the open #100102.
t_splitresumebacklater() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  echo 100101 >> "$STUB/closed"
  fx_in "LOSTAT=1; $LOST splitcheck c7-7 7"
  # The stub's open list still shows the closed #100101, so the lookup of a saved slice 1 may withdraw it again.
  [ "$RC" = 0 ] && [ "$(sort -u "$STUB/closed" 2>/dev/null | tr '\n' ' ')" = '100101 100102 100103 ' ] \
    && jq -e '.held | index(100102) != null and index(100103) != null' "$ST/control.json" > /dev/null \
    || fail "splitcheck c7-7 7, #100101 closed by the owner and slice 1's create saved as #100103 and timed out: the kept #100102 was not held and withdrawn (exit $RC, closed $(tr '\n' ' ' < "$STUB/closed"), held $(jq -c .held "$ST/control.json")): $(tr '\n' ' ' < "$T/$CASE/run.out")"
}

# The same, and GitHub closes #100103 but returns an error for the close of #100102, so c7-7 blocks with both held;
# GitHub recovers, the owner retries #7 and c8-7 files slice 1 as #100104 and keeps #100102. Bug caught (review E1):
# splitplace() queued only the new slices, so the kept #100102 stayed held while #7 waited on it as its umbrella.
t_splitresumebackretry() {
  backretry
  jq -e '.held | index(100102) == null and index(100104) == null' "$ST/control.json" > /dev/null \
    || fail "splitcheck c8-7 7 filed the split whole with #7 queued, but the kept #100102 stays held from c7-7's withdrawal: $(jq -c .held "$ST/control.json")"
}
# The stop, close and failed withdrawal of t_splitresumebackretry, with the shell code <owner> (the owner's commands)
# run after c6's stop and <after> run once c7-7 is blocked; then `retry 7` and c8-7, which files the split whole.
backretry() { # [<owner>] [<after>]
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  echo 100101 >> "$STUB/closed"
  eval "${1:-:}"
  fx_in "LOSTAT=1; $LOST"'eval "lost_$(declare -f gh_write)"; gh_write() { [ "$1 $2 $3" != "issue close 100102" ] || return 1; lost_gh_write "$@"; }; splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(st 'select(.card == "c7-7") | .step' | tail -n 1)" = blocked ] && jq -e '.held | index(100102) != null' "$ST/control.json" > /dev/null \
    || fail "splitcheck c7-7 7, slice 1 saved as #100103 and timed out, the close of #100102 failed: not blocked with #100102 held (exit $RC, held $(jq -c .held "$ST/control.json")): $(tr '\n' ' ' < "$T/$CASE/run.out")"
  eval "${2:-:}"
  loop retry 7 > /dev/null || fail "retry 7 failed after c7-7 was blocked"
  fx_in 'splitcheck c8-7 7'
  [ "$(st 'select(.step == "split" and .card == "c8-7") | .split.filed | @json')" = '[100104,100102]' ] \
    || fail "splitcheck c8-7 7 after retry 7: the split was not filed whole with #100102 kept (exit $RC): $(st 'select(.card == "c8-7")') $(tr '\n' ' ' < "$T/$CASE/run.out")"
}

# The recovery of t_splitresumereplaced (c6 filed #100101 and #100102; the owner closed #100101), and the owner holds
# #100102 before c7-7 runs. Bug caught (review E2): c7-7 filed #100103, kept #100102 and queued it, so the owner's
# hold was dropped with no `control release`.
t_splitresumebackowner() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  echo 100101 >> "$STUB/closed"
  loop control hold 100102 > /dev/null || fail "control hold 100102 failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100103,100102],null,"c6"]' ] && jq -e '.held | index(100102) != null' "$ST/control.json" > /dev/null \
    || fail "splitcheck c7-7 7, after control hold 100102: the split was not filed whole with the kept #100102 still held (exit $RC, held $(jq -c .held "$ST/control.json")): $(tr '\n' ' ' < "$T/$CASE/run.out")"
}

# t_splitresumebackretry, with the owner's `control hold 100102` before c7-7 held it to withdraw it. Bug caught: the
# withdrawal took the owner's hold as its own, so c8-7 queued #100102.
t_splitresumebackownerfirst() {
  backretry 'loop control hold 100102 > /dev/null || fail "control hold 100102 failed"'
  jq -e '.held | index(100102) != null' "$ST/control.json" > /dev/null \
    || fail "splitcheck c8-7 7, after control hold 100102 before c7-7's withdrawal: the owner's hold of the kept #100102 was dropped: $(jq -c .held "$ST/control.json")"
}

# t_splitresumebackretry, and once c7-7 is blocked, with #100102 held by its withdrawal, the owner runs `control hold
# 100102`. Bug caught (review E3): the hold changed nothing in the record and dropped no hold, so c8-7 took #100102's
# hold for the withdrawal's and dropped it with no `control release`.
t_splitresumebackownerafter() {
  backretry '' 'loop control hold 100102 > /dev/null || fail "control hold 100102 failed"'
  jq -e '.held | index(100102) != null' "$ST/control.json" > /dev/null \
    || fail "splitcheck c8-7 7, after control hold 100102 once c7-7 was blocked: the owner's hold of the kept #100102 was dropped: $(jq -c .held "$ST/control.json")"
}
# The same with `unblock 100102 --hold` in place of the owner's hold: #100102 has no card, so the retry is refused.
# Bug caught: the refused unblock took the withdrawal's note away, so c8-7 took #100102's hold for the owner's and
# kept the kept slice held, though a refused unblock changes nothing.
t_splitresumebackunblock() {
  backretry '' 'loop unblock 100102 --hold > /dev/null 2>&1 && fail "unblock 100102 --hold, #100102 with no card, exited 0"'
  jq -e '.held | index(100102) == null' "$ST/control.json" > /dev/null \
    || fail "splitcheck c8-7 7, after a refused unblock 100102 --hold once c7-7 was blocked: the kept #100102 stays held: $(jq -c .held "$ST/control.json")"
}

# The same, and the loop picked the kept #100102 (a card of its own starts) before c7-7 runs. Bug caught: a withdrawal
# that does not ask whether a card took a slice closed #100102, which does not stop that card, and built #7 whole beside
# it. c7-7 closes nothing and is blocked (1), with the reason.
t_splitresumebacktaken() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  echo 100101 >> "$STUB/closed"
  fx_in 'record c9-100102 100102 picked ok'
  [ "$RC" = 0 ] || fail "the pick of #100102 could not be recorded (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in "LOSTAT=1; $LOST splitcheck c7-7 7"
  # Two start lines: the split check's process (splitpid()) and the filing's plan (began()).
  [ "$RC" = 1 ] && [ "$(tr '\n' ' ' < "$STUB/closed")" = '100101 ' ] && [ "$(st 'select(.card == "c7-7") | .step' | tr '\n' ' ')" = 'start start blocked ' ] \
    || fail "splitcheck c7-7 7, #100102 picked and slice 1's create saved as #100103 and timed out: it closed a slice or did not block (exit $RC, closed $(tr '\n' ' ' < "$STUB/closed"), steps $(st 'select(.card == "c7-7") | .step' | tr '\n' ' ')): $(tr '\n' ' ' < "$T/$CASE/run.out")"
  st 'select(.step == "blocked" and .card == "c7-7") | .reason' | grep -q 'a card took #100102 already, so none of the slices filed before it is withdrawn' \
    || fail "c7-7's blocked line does not say why: $(st 'select(.step == "blocked") | .reason')"
}

# splitmine() on odd data, kept #100102 and #100103 at places 2 and 3 of a plan whose slice 1 is #100104. Bugs caught:
# a note or a HOLDLOG line it cannot read let a hold go that may be the owner's; a hold noted, with no HOLDLOG yet,
# was not queued; a <made> that is not a list of numbers was read as none kept.
t_splitresumebackmine() {
  slices on "$SPLIT2" "[$(big 7)]"
  m='splitmine "[null,100102,100103]" 100104 100102 100103'
  printf '{"100102": "2026-01-01T00:00:00Z", "100103": "2026-01-01T00:00:00Z"}\n' > "$ST/split-held.json"
  fx_in "$m"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100102,100103]' ] || fail "$m, both noted and no HOLDLOG: not both queued (exit $RC): $(cat "$T/$CASE/run.out")"
  printf '{"at": "2026-01-02T00:00:00Z", "issue": 100103, "by": "owner"}\n' > "$ST/holds-dropped.jsonl"
  fx_in "$m"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100102]' ] || fail "$m, #100103's hold dropped after its note: #100103 queued (exit $RC): $(cat "$T/$CASE/run.out")"
  echo '{"at": 1}' >> "$ST/holds-dropped.jsonl"
  fx_in "$m"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[]' ] || fail "$m, a HOLDLOG line that is not {at, issue}: a hold queued (exit $RC): $(cat "$T/$CASE/run.out")"
  : > "$ST/holds-dropped.jsonl"; echo '{"100102":' > "$ST/split-held.json"
  fx_in "$m"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[]' ] || fail "$m, a note that is not JSON: a hold queued (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'splitmine "{\"a\": 1}" 100102'
  [ "$RC" = 1 ] || fail "splitmine with a made of {\"a\": 1}: it did not fail (exit $RC): $(cat "$T/$CASE/run.out")"
  # A second withdrawal of a slice the first one held keeps the first one's note; an owner's hold takes it away. Bug: a
  # slice two withdrawals held stayed held, as the second one's hold took the note away and did not write it again.
  rm -f "$ST/split-held.json"; loop control hold 100102 > /dev/null || fail "control hold 100102 failed"
  printf '{"100102": "2026-01-01T00:00:00Z"}\n' > "$ST/split-held.json"
  fx_in 'locked splitfence 7 100102'
  [ "$RC" = 0 ] && [ "$(jq -c . "$ST/split-held.json")" = '{"100102":"2026-01-01T00:00:00Z"}' ] \
    || fail "splitfence 7 100102, #100102 held and noted: the note did not stay (exit $RC): $(cat "$ST/split-held.json") $(cat "$T/$CASE/run.out")"
  loop control hold 100102 > /dev/null && [ "$(jq -c . "$ST/split-held.json")" = '{}' ] \
    || fail "control hold 100102, #100102 noted as held by a withdrawal: the note stayed: $(cat "$ST/split-held.json")"
}

# The same with the slices as cards with no GitHub issue: c6 made both and was killed at its split line; the owner
# takes the first out of the queue; c7-7 cannot make it again. Bug caught: only the parts before it were taken out, so
# #7 was built whole beside c6's second part, still queued.
t_splitresumebackcards() {
  slices on "$SPLIT2" "[$(big 7)]"
  loop control rules splitissues=off > /dev/null || fail "control rules splitissues=off failed"
  stopline
  jq -c '.cards |= .[1:]' "$(nicards)" > "$STUB/n.new" && mv "$STUB/n.new" "$(nicards)" && [ "$(jq '.cards | length' "$(nicards)")" = 1 ] \
    || fail "c6's first part could not be taken out: $(cat "$(nicards)")"
  fx_in 'tcadd() { return 1; }; splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(jq '.cards | length' "$(nicards)")" = 0 ] \
    || fail "splitcheck c7-7 7, the first part taken out and not made again: c6's second part stays in the queue (exit $RC): $(cat "$(nicards)") $(cat "$T/$CASE/run.out")"
}
