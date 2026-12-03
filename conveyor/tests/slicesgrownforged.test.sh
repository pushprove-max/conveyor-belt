#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the recovery of a stopped filing of grown slices (growleft(), growprior(), growgone(), growshut(),
# growresume(), lib/grow.sh; growopen(), lib/slices.sh). What must stay true: an issue that someone other than the owner
# opened with a slice's note neither blocks the card, nor is closed as a slice, nor counts in a filing's places; a slice
# the owner edited in both its note and its file heading is still found by the card its first line names; a closed
# slice passes its hold on only for the files it took when it was closed; a slice of a filing that the owner closed
# keeps its place, so the open slice after it keeps its own; when the records cannot show which open slice a stopped
# card filed in place of a closed one, each one it may be is held, whatever files it lists, and of the closed slice's
# files only those a held slice lists are handed. The helpers (grownagain, big, GROWN) are slices.test.sh's; openonly and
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

# The record check (jq/check.jq) on a start line's replaces: an item marked open true (a slice the card saw open) and
# an older one with no mark pass; open false, open "yes" or another key is refused and named by its line. Bug it
# catches: a check that refused the marked line, so the loop lost the start line a recovery reads; or let a bad mark through.
t_slicesgrownopencheck() {
  local base='{"card":"c8","issue":7,"step":"start","time":"2026-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","of":"file"}' got
  got=$(for r in '[{"n":101,"files":["a.sh"],"open":true}]' '[{"n":101,"files":["a.sh"]}]' '[{"n":101,"files":["a.sh"],"open":false}]' \
    '[{"n":101,"files":["a.sh"],"open":"yes"}]' '[{"n":101,"files":["a.sh"],"to":[102]}]'; do jq -c --argjson r "$r" '. + {replaces: $r}' <<<"$base"; done \
    | jq -Rrn -f "$SRC/jq/check.jq" | cut -f1-2 | tr '\t\n' ': ')
  [ "$got" = "3:replaces 4:replaces 5:replaces " ] || fail "the record check, given replaces lines 1 (open true), 2 (no open), 3 (open false), 4 (open \"yes\") and 5 (a to key), refused: $got"
}

# As in t_slicesgrownstopmoved: the owner held #100101 (src/s1.sh); c7 records it on its start line and is killed
# before it closes it; the owner edits #100101 to take src/s2.sh; c8 closes it and is killed before it files anything;
# c9 files one slice for src/s1.sh and one for src/s2.sh. Bug caught (review): growgone() joined the files of c7's and
# c8's start lines, so c9 held the src/s1.sh slice too, though #100101 no longer took src/s1.sh when c8 closed it.
# c9 holds the src/s2.sh slice alone.
t_slicesgrownstopmovedsplit() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; growclose() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh"]' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ ! -e "$STUB/closed" ] || fail "c7 was not killed before it closed #100101 (exit $RC): $(cat "$T/$CASE/run.out")"
  editfiled 100101 'sub("- src/s1.sh"; "- src/s2.sh")'; : > "$STUB/closed"; openonly
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; splitfile() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed")" = 100101 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101]' ] \
    && [ "$(st 'select(.step == "start" and .replaces) | [.card, (.replaces | map(.files))] | @json' | tr '\n' ' ')" = '["c7",[["src/s1.sh"]]] ["c8",[["src/s2.sh"]]] ' ] \
    || fail "c8 was not killed after it closed #100101 (edited to src/s2.sh) and before it filed anything (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  jq -c '.slices = [.slices[0] + {files: ["src/s1.sh"]}, .slices[0] + {title: "two", files: ["src/s2.sh"]}]' <<<"$GROWN" > "$STUB/answer"
  fx_in 'session() { echo "{}"; }; checked() { :; }; growcheck c9 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 2 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102,100103]' ] && [ "$(jq -c '[.held | index(100102, 100103) != null]' "$ST/control.json")" = '[false,true]' ] \
    || fail "growcheck c9 7, filing #100102 (src/s1.sh) and #100103 (src/s2.sh) after c8 closed the held #100101 (src/s1.sh on c7's start line, edited to src/s2.sh on c8's), did not hold #100103 alone (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The owner held #100101 (src/s1.sh); c7 closes it and is killed before it files its replacement; c8 plans src/s2.sh,
# then src/s1.sh, files #100102 (src/s2.sh) and #100103 (src/s1.sh, in #100101's place) and is killed before
# growafter().
closedsibling() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; killatfile 1; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh"]'
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] || fail "c7 was not killed after it closed #100101 (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; jq -c '.slices = [.slices[0] + {title: "two", files: ["src/s2.sh"]}, .slices[0] + {files: ["src/s1.sh"]}]' <<<"$GROWN" > "$STUB/answer"
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102,100103]' ] \
    || fail "c8 was not killed after it filed #100102 (src/s2.sh) and #100103 (src/s1.sh) (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Then the owner closes #100102, as an owner may before a retry. Bug caught (review): growresume() read only the open
# slices for each one's place in c8's plan, so #100103 took place 1 (src/s2.sh), and c9 left it without #100101's
# hold. 1,000 newer closed issues (#200000 to #200999) fill the first page of growshut()'s list of all issues, so
# #100102 is on the second. Bug caught (review): a read of the first page alone missed #100102, and c9 again left
# #100103 without the hold. c9 hands the hold to #100103.
t_slicesgrownclosedsibling() {
  closedsibling; echo 100102 >> "$STUB/closed"; seq 200000 200999 >> "$STUB/closed"
  jq -c '. + [range(200000; 201000) | {number: ., title: "other", body: "", labels: []}]' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "the 1,000 newer issues could not be opened"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100103) != null' "$ST/control.json")" = true ] \
    && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100103]}]' ] \
    || fail "splitcheck c9 7, with #100102 (c8's place 1, src/s2.sh) closed behind 1,000 newer closed issues, did not hand the hold of #100101 to #100103 (c8's place 2, src/s1.sh) (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Then the owner removes "Conveyor card c8" from #100102's note, rewords the note, renames its file heading and closes
# it. Bug caught: growshut() counted only the closed slices whose note names c8, so #100103 took place 1 (src/s2.sh),
# and c9 left it without #100101's hold. Bug caught (review): with the note reworded and the heading renamed, growshut()
# skipped #100102 again. A closed slice that names no card can be c8's, so c9 cannot know the places: it holds #100103.
t_slicesgrownclosedunnamed() {
  closedsibling
  editfiled 100102 'sub("Conveyor card c8 "; "") | gsub("moved this part out"; "split this part out") | sub("## The files of that change this slice builds again"; "## Files")'
  echo 100102 >> "$STUB/closed"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100103) != null' "$ST/control.json")" = true ] \
    && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100103]}]' ] \
    || fail "splitcheck c9 7, with #100102 (c8's place 1, src/s2.sh) closed and its note no longer naming c8, reworded and with its heading renamed, did not hold #100103 and hand it the hold of #100101 (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Then the owner removes "Conveyor card c8" from #100103's note (the last slice) and closes it. Bug caught (review):
# any closed slice that named no card made c9 hold each open slice of c8, so #100102 (place 1, src/s2.sh), which a
# later slice cannot move, was held for the owner though it does not take #100101's src/s1.sh. c9 holds nothing.
t_slicesgrownclosedunnamedlast() {
  closedsibling; editfiled 100103 'sub("Conveyor card c8 "; "")'; echo 100103 >> "$STUB/closed"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = false ] \
    && [ -z "$(st 'select(.card == "c9" and .handed) | .handed | @json')" ] \
    || fail "splitcheck c9 7, with #100103 (c8's place 2, src/s1.sh) closed and its note no longer naming c8, held #100102 (place 1, src/s2.sh) or handed it a hold (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Then an outside author opens #100100 with the note of #100102, and it is closed; the owner edits the open #100102 to
# take src/s1.sh too. Bug caught (review): a closed issue counted in c8's places whoever opened it, so c8 had three,
# more than its plan, and the edited #100102 took the hold beside #100103. c9 hands it to #100103 alone.
t_slicesgrownclosedforged() {
  local x
  closedsibling
  x=$(jq -c 'select(.number == 100102) | .number = 100100 | . + {authorAssociation: "NONE", author: "someone"}' "$STUB/filed") \
    && [ -n "$x" ] && printf '%s\n' "$x" >> "$STUB/filed" && echo 100100 >> "$STUB/closed" || fail "#100100 could not be opened"
  editfiled 100102 'sub("- src/s2.sh"; "- src/s1.sh\n- src/s2.sh")'
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held | index(100102, 100103) != null]' "$ST/control.json")" = '[false,true]' ] \
    && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100103]}]' ] \
    || fail "splitcheck c9 7, given the closed #100100 (opened by an outside author, its note naming c8) and #100102 edited to take src/s1.sh, did not hand the hold of #100101 to #100103 alone (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The finding's proof: c8's start line is as an engine wrote it before the plan of its slices was recorded (replaces
# with no slices), and after the upgrade the owner edits #100102 (filed for src/s2.sh) to take src/s1.sh too; the
# owner also renames the file heading of #100103, the real replacement, so its files cannot be read (files [],
# growopen()). Bug caught (review): with no plan, growresume() chose by each slice's files as listed now, so c9 held
# the sibling #100102 alone and left #100103 unheld. Which one c8 filed in #100101's place cannot be known: c9 holds
# both for the owner, names both as handed, and says why.
t_slicesgrownnoplanedit() {
  closedsibling
  jq -c 'if .card == "c8" and .step == "start" and .replaces then del(.slices) else . end' "$ST/cards.jsonl" > "$STUB/cards.noplan" \
    && cp "$STUB/cards.noplan" "$ST/cards.jsonl" || fail "c8's plan could not be taken off its start line"
  editfiled 100102 'sub("- src/s2.sh"; "- src/s1.sh\n- src/s2.sh")'
  editfiled 100103 'sub("## The files of that change this slice builds again"; "## Files")'
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held | index(100102, 100103) != null]' "$ST/control.json")" = '[true,true]' ] \
    && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100102,100103]}]' ] \
    && grep -qF 'held #100102, #100103: the records cannot show' "$T/$CASE/run.out" \
    || fail "splitcheck c9 7, c8's start line holding no plan, #100102 (filed for src/s2.sh) edited to take src/s1.sh and the file heading of #100103 renamed, did not hold both and name both as handed (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Then, with c8's plan on record, the owner copies #100103 (src/s1.sh) into a third open issue, #100104, whose note
# names c8 too, and edits #100103 to list src/s2.sh in place of src/s1.sh. Bug caught (review): three slices name c8,
# more than the two it planned, so growresume() chose by the files each lists now, and c9 held the copy #100104 alone.
# c9 holds all three for the owner and names them as handed.
t_slicesgrowncopyplan() {
  local x
  closedsibling
  x=$(jq -c 'select(.number == 100103) | .number = 100104' "$STUB/filed") && [ -n "$x" ] && printf '%s\n' "$x" >> "$STUB/filed" \
    || fail "#100104 could not be opened"
  editfiled 100103 'sub("- src/s1.sh"; "- src/s2.sh")'
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held | index(100102, 100103, 100104) != null]' "$ST/control.json")" = '[true,true,true]' ] \
    && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100102,100103,100104]}]' ] \
    || fail "splitcheck c9 7, #100104 a copy of #100103 beside c8's two-slice plan and #100103 edited to list src/s2.sh, did not hold all three and name them as handed (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# As in t_slicesgrownnoplanpart (below), c7 is killed after it files #100102 (src/s1.sh), its start line holding no
# plan, but the owner renames the file heading of #100102 before c8 starts, so it lists no file of the held #100101
# (files []). Bug caught (review): c8 held #100102, then wrote a start line with an empty handed list, the record of
# it was refused and c8 was blocked. c8 holds #100102, hands nothing and goes on.
t_slicesgrownnoplanrenamed() {
  grownagain "$(jq -c '.slices = [.slices[0] + {files: ["src/s1.sh"]}, .slices[0] + {title: "two", files: ["src/s2.sh"]}]' <<<"$GROWN")" \
    'locked control hold 100101 > /dev/null || exit 8; killatfile 2; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before its second slice (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -c 'if .card == "c7" and .step == "start" and .replaces then del(.slices) else . end' "$ST/cards.jsonl" > "$STUB/cards.noplan" \
    && cp "$STUB/cards.noplan" "$ST/cards.jsonl" || fail "c7's plan could not be taken off its start line"
  openonly
  editfiled 100102 'sub("## The files of that change this slice builds again"; "## Files")'
  fx_in 'splitcheck c8 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.card == "c8" and .handed) | .handed | @json')" = '' ] && [ "$(st 'select(.card == "c8" and .step == "blocked") | .card')" = '' ] \
    && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] && grep -qF 'held #100102: the records cannot show' "$T/$CASE/run.out" \
    || fail "splitcheck c8 7, c7's start line holding no plan and the file heading of #100102 renamed, did not hold #100102 and go on with nothing handed (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# As in t_slicesgrownhandedpart, the owner held #100101 (src/s1.sh and src/s2.sh), and c7 is killed after it files
# #100102 (src/s1.sh) and before the slice for src/s2.sh; c7's start line is as an engine wrote it before the plan of
# its slices was recorded (replaces with no slices). Bug caught (review): with no plan, c8 named each file c7 named,
# src/s2.sh too, as handed to #100102, so c9 filed the slice for src/s2.sh (#100104) with no hold. c8 holds #100102 and
# hands only the src/s1.sh it lists; c9 holds #100104, and #100103, filed in place of the held #100102.
noplanpart() {
  grownagain "$(jq -c '.slices = [.slices[0] + {files: ["src/s1.sh"]}, .slices[0] + {title: "two", files: ["src/s2.sh"]}]' <<<"$GROWN")" \
    'locked control hold 100101 > /dev/null || exit 8; killatfile 2; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before its second slice (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -c 'if .card == "c7" and .step == "start" and .replaces then del(.slices) else . end' "$ST/cards.jsonl" > "$STUB/cards.noplan" \
    && cp "$STUB/cards.noplan" "$ST/cards.jsonl" || fail "c7's plan could not be taken off its start line"
  openonly
  fx_in 'splitcheck c8 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.card == "c8" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100102]}]' ] \
    && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] && grep -qF 'held #100102: the records cannot show' "$T/$CASE/run.out" \
    || fail "splitcheck c8 7, c7's start line holding no plan and only #100102 (src/s1.sh) filed, did not hold #100102 and hand it src/s1.sh alone (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}
t_slicesgrownnoplanpart() {
  noplanpart
  fx_in 'session() { echo "{}"; }; checked() { :; }; growcheck c9 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 2 ] && [ "$(grownwhy)" = '["split",[100103,100104],[100102],"the tests apart"]' ] && [ "$(jq -c '.held | [index(100103) != null, index(100104) != null]' "$ST/control.json")" = '[true,true]' ] \
    || fail "growcheck c9 7 did not hold #100104, filed for src/s2.sh of the held #100101, and #100103, in place of the held #100102 (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# As in t_slicesgrownnoplanpart, c8 holds #100102 and hands it src/s1.sh; the owner releases #100102, and c8 stops
# before it files the slice for src/s2.sh. Bug caught (review): c9 found c7 through src/s2.sh, still to be handed, and
# held #100102 again, though the owner released it and it lists only the src/s1.sh already handed. c9 leaves it released.
t_slicesgrownnoplanrelease() {
  noplanpart
  loop control release 100102 >/dev/null 2>&1 && [ "$(jq -c '.held | index(100102)' "$ST/control.json")" = null ] || fail "control release 100102 was refused"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102)' "$ST/control.json")" = null ] && [ "$(st 'select(.card == "c9" and .handed) | .card')" = '' ] \
    && ! grep -qF 'held #100102' "$T/$CASE/run.out" \
    || fail "splitcheck c9 7, after the owner released #100102 (src/s1.sh, handed by c8), held it again (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}
