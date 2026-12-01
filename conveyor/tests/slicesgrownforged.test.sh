#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the recovery of a stopped filing of grown slices (growleft(), growprior(), lib/grow.sh; growopen(),
# lib/slices.sh). What must stay true: an issue that someone other than the owner opened with a slice's note neither
# blocks the card nor is closed as a slice; a slice the owner edited in both its note and its file heading is still
# found by the card its first line names. The helpers (grownagain, big, GROWN) are slices.test.sh's; openonly and
# editfiled are slicesgrownedit.test.sh's, killatfile is splitresume.test.sh's, each in its helpers/ file, which
# this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slicesgrownedit.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitresume.sh"

# As in t_slicesgrownstopforged: the owner held #100101 (src/s1.sh and src/s2.sh, filed by c6); c7 records it on its
# start line and is killed before it closes it; an outside author opens #100150 with the note and file list of
# #100101, the note naming c7.
forgedstop() {
  local x
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; growclose() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ ! -e "$STUB/closed" ] || fail "c7 was not killed before it closed #100101 (exit $RC): $(cat "$T/$CASE/run.out")"
  x=$(jq -c 'select(.number == 100101) | .number = 100150 | .body |= sub("Conveyor card c6 "; "Conveyor card c7 ") | . + {authorAssociation: "NONE", author: "someone"}' "$STUB/filed") \
    && [ -n "$x" ] && printf '%s\n' "$x" >> "$STUB/filed" || fail "#100150 could not be opened"
}

# The owner sets Split large issues Off, and c8 retries #7 with src/s1.sh and src/s2.sh in its change. Bug caught
# (review): growleft() took #100150 as a slice of c7's stopped filing, as its note names c7, though the owner did not
# open it, and blocked c8. c8 goes on.
t_slicesgrownforgedoff() {
  forgedstop
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.card == "c8" and .step == "blocked") | .reason')" ] \
    || fail "growcheck c8 7 under Off, given #100150 (opened by an outside author, its note naming c7: $(jq -r 'select(.number == 100150) | .body | split("\n")[0]' "$STUB/filed")), blocked c8 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The rule left On, and the judge splits c8's change into the same slice. Bug caught (review): growprior() took
# #100150 as an earlier slice of #7 and closed it beside #100101. c8 closes #100101 alone.
t_slicesgrownforgedon() {
  forgedstop
  fx_in 'session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] \
    || fail "growcheck c8 7 under On, given #100150 (opened by an outside author, its note naming c7), did not close #100101 alone: closed $(tr '\n' ' ' < "$STUB/closed" 2>/dev/null) (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# As in t_slicesgrownstopreworded: the owner held #100101; c7 closes it and is killed before it files its replacement;
# c8 files #100102 in its place and is killed before growafter(). The owner then rewords the note of #100102 (as
# t_slicesgrownstopreworded does) and renames its file heading (as t_slicesgrownheading does). Bug caught (review):
# growopen() dropped #100102, as neither the old note nor the old heading was left, so c9 left the real replacement
# with no hold. Its first line still names c8, a card that started a filing of #7: c9 hands #100101's hold to #100102.
t_slicesgrownrewordheading() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; killatfile 1; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] || fail "c7 was not killed after it closed #100101 (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] || fail "c8 was not killed after it filed #100102 (exit $RC): $(cat "$T/$CASE/run.out")"
  editfiled 100102 'gsub("moved this part out"; "split this part out") | sub("## The files of that change this slice builds again"; "## Files")'
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh","src/s2.sh"],"to":[100102]}]' ] \
    || fail "splitcheck c9 7, with the note of #100102 (filed by c8 in place of the held #100101) reworded and its file heading renamed: $(jq -r 'select(.number == 100102) | .body' "$STUB/filed"), did not hold it (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}
