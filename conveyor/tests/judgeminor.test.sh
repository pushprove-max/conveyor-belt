#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the review's judge (judged()) on P3 findings, with the control record's rule P3 on and off, and on a
# finding that came back after its fix (what the judge is told of the fix round's findings). judging(),
# judgeone(), jf(), jr() and rev() are judge.test.sh's. It also holds what the judge's message and folder hold.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

# P3 findings (the control record's rule P3). The issues are P1: an issue with no priority counts as P3, and the rule
# P3 off would leave it unpicked.
MINOR3='[P3] a.txt:1 the name says count but holds a sum. Proof: a.txt:1'
# Bugs: an accepted P3 with the rule P3 on is listed only (as with the rule off) and causes no fix round, or the fix
# is not told it, or is told a P3 the judge declined; the record does not count it as a P3. A NO-GO's fix round and
# the GO after it are t_judgeaccept's: here the review is judged alone (judgeone).
t_minoron() {
  judging "[$(issue 7 2026-01-01 P1)]"
  printf '%s\n' "$MINOR3" '[P3] a.txt:2 odd spacing. Proof: a.txt:2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 ACCEPT: the name misleads the next reader. Cost to every card: none' 'F2 DECLINE: its claim is wrong: the spacing is as the style guide has it' > "$STUB/judge.1"
  judgeone 7 "$STUB/review" fix
  [ "$(jf 7 .verdict)" = NO-GO ] && grep -qxF "E1 $MINOR3" "$T/$CASE/cards/c7.fix" && ! grep -q 'odd spacing' "$T/$CASE/cards/c7.fix" \
    || fail "an accepted P3 with the rule P3 on did not make a NO-GO whose fix is told it alone: $(jf 7 .verdict), $(cat "$T/$CASE/cards/c7.fix")"
  [ "$(jf 7 '.counts | tojson')" = '{"P0":0,"P1":0,"P2":0,"P3":1}' ] || fail "the review's counts do not count the accepted P3 alone: $(jf 7 '.counts | tojson')"
}

# Bugs: the judge is left to decline every P3 for causing no wrong result; a P3
# finding the judge declines still costs a fix round, or never reaches the declined list with its reason.
t_minordecline() {
  local l
  judging "[$(issue 7 2026-01-01 P1)]"
  printf '%s\n' "$MINOR3" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 DECLINE: its claim is wrong: the name holds a count' > "$STUB/judge.1"
  judgeone 7 "$STUB/review"
  for l in 'unusual input, timing or setup that the project really runs is not one. A P3 is minor by its level: do not decline it' \
    'because it causes no wrong result.'; do
    grep -qxF -- "$l" "$STUB/judge-asked" || fail "the judge's prompt does not hold the P3 bar: no line '$l'"
  done
  [ "$(jr 7 | tr '\n' '|')" = "DECLINED: $MINOR3 (judge: its claim is wrong: the name holds a count)|USER-VISIBLE: no|VERDICT: GO|" ] || fail "a declined P3 did not leave the review a GO: $(jr 7)"
  [ "$(jq -r '"\(.by): \(.why): \(.finding)"' "$ST/declined.jsonl")" = "judge: its claim is wrong: the name holds a count: $MINOR3" ] || fail "the declined P3 is not in the declined list with its reason: $(cat "$ST/declined.jsonl" 2>&1)"
}

# Bugs: with the rule P3 off, an accepted P3 alone makes a NO-GO and costs a fix round, is filed as a follow-up, or
# is lost from the card's record (its review line lists and counts it).
t_minoroff() {
  judging "[$(issue 7 2026-01-01 P1)]"
  loop control rules P3=off >/dev/null || fail "control rules P3=off was refused"
  printf '%s\n' "$MINOR3" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: the name misleads the next reader. Cost to every card: none' > "$STUB/judge.1"
  judgeone 7 "$STUB/review"
  # A GO is no fix round, and a review that holds no finding files no follow-up.
  [ "$(jf 7 .verdict)" = GO ] || fail "an accepted P3 with the rule P3 off made a NO-GO: $(jr 7)"
  jr 7 | grep -qxF "MINOR: $MINOR3" && [ "$(jf 7 '.counts.P3')" = 1 ] && [ "$(jf 7 '.judge.accepted[0].finding')" = "$MINOR3" ] \
    || fail "the review does not list and count the accepted P3: $(jr 7) $(jf 7 .)"
}

# Bug: card() runs the judge, minor() and the verdict in the wrong order or skips one, so an accepted P3 on a P3-off
# card costs a fix round, a follow-up, or is missing from the landed card's review line. A whole card run, because
# t_minoroff calls those functions in its own order: only card() shows the order they run in on a card. Bug (#1741): the
# card's own review step left the judge no line (reviewlines(), lib/card.sh): the judge of the landed card's review has its line
# before the review's, with its model, seconds and usage; the review line has its bookSec.
t_minoroffrun() {
  judging "[$(issue 7 2026-01-01 P1)]"
  loop control rules P3=off >/dev/null || fail "control rules P3=off was refused"
  printf '%s\n' "$MINOR3" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'F1 ACCEPT: the name misleads the next reader. Cost to every card: none' > "$STUB/judge.1"
  loop run >/dev/null || fail "run exited non-zero"
  [ "$(rev 7 .result | tr '\n' ' ')" = "GO " ] && [ "$(wc -l < "$STUB/sessions")" = 1 ] && [ -n "$(st 'select(.step == "landed") | .sha')" ] && [ ! -e "$STUB/filed" ] \
    || fail "an accepted P3 with the rule P3 off made a NO-GO, a fix round or a follow-up: $(rev 7 .result | tr '\n' ' '), $(wc -l < "$STUB/sessions") sessions"
  rev 7 .reason | grep -qxF "MINOR: $MINOR3" && [ "$(rev 7 '.counts.P3')" = 1 ] && [ "$(rev 7 '.judge.accepted[0].finding')" = "$MINOR3" ] \
    || fail "the landed card's review line does not list and count the accepted P3: $(rev 7 '[.reason, .counts] | tojson')"
  [ "$(st 'select(.issue == 7 and (.step == "judge" or .step == "review")) | .step' | tr '\n' ' ')" = 'judge review ' ] && [ -n "$(rev 7 '.judge.model // empty')" ] \
    && [ "$(st 'select(.issue == 7 and .step == "judge") | [.result, .of, .model, .sec, .usage] | tojson')" = "$(rev 7 '.judge | ["ok", "review", .model, .sec, .usage] | tojson')" ] \
    || fail "the card run left no judge line before its review line, with the judge's model, seconds and usage: $(st 'select(.issue == 7) | [.step, .result, .model, .sec, .usage, .judge] | tojson')"
  # Bug: began() set no review clock in a card run, so the landed card's review line had no bookSec.
  [ "$(rev 7 '.bookSec | type == "number" and . >= 0')" = true ] || fail "the card run's review line has no bookSec of 0 s or more: $(rev 7 'tojson')"
}

# Bug: a line the reviewer itself starts with `MINOR:` is taken as a P3 listed only, so a P1 written so counts for
# nothing and the review is a GO.
t_minorforged() {
  local f='[P1] a.txt:2 exposed token'
  judging "[$(issue 7 2026-01-01 P1)]" off
  loop control rules P3=off >/dev/null || fail "control rules P3=off was refused"
  printf '%s\n' "MINOR: $f" 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/review.1"
  judgeone 7 -
  [ "$(jf 7 .verdict)" = NO-GO ] && [ "$(jf 7 '.counts.P1')" = 1 ] && jr 7 | grep -qxF "$f" \
    || fail "a MINOR line the reviewer wrote did not count as the finding it is: $(jr 7) $(jf 7 .)"
}

# Bug: an accepted P3 still open after the last review round lands with no follow-up, or one filed above P3: with the
# test pack's three priorities (P0 to P2, as this project's pack) it was labelled P2. An issue with none of the pack's
# priorities is P3 (LEVEL), so the follow-up has none. The first review holds the P3 alone, a new finding, so it is the
# last review (loopstop(): new-p2).
t_minorleft() {
  judging "[$(issue 7 2026-01-01 P1)]" off
  printf '%s\n' "$MINOR3" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  loop run --only 7 >/dev/null || fail "run exited non-zero"
  [ "$(rev 7 .result | tr '\n' ' ')" = "NO-GO " ] && [ "$(st 'select(.step | IN("landed", "filed")) | .step' | tr '\n' ' ')" = 'landed filed ' ] && [ "$(st 'select(.step == "filed") | .followups | tojson')" = '[100101]' ] \
    || fail "the P3 left after the last review did not land with its follow-up: $(st 'select(.step | IN("review", "landed", "blocked")) | "\(.step) \(.result)"' | tr '\n' ,)"
  [ "$(jq -r '[.title, (.labels | map(.name) | join(" "))] | join(" | ")' "$STUB/filed")" = "$MINOR3 | conveyor-followup bug" ] \
    || fail "the follow-up is not the P3 finding with no priority label (P3): $(cat "$STUB/filed")"
}

# Bugs caught: the first review's judge, with no fix round before it, was given an empty section; a round with no saved
# reason (the judge of the review it fixed failed) took one from the issue's review records, here c6's in the retried
# file, of a patch `retry --fresh` discarded. Round 1 is recorded by rounded() from the first review's numbered() ids
# and judged fields, as cardfix() records it, with no card run; that cardfix() saves the reason is t_judgebackrun's.
t_judgeback() {
  local f='[P1] a.txt:2 wrong word. Proof: a.txt:2' wt
  judging "[$(issue 7 2026-01-01)]"; wt=$T/$CASE/cards/c7
  printf '%s\n' "$f" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'exit 1' > "$STUB/judge-cmd"
  judgeone 7 -
  rm -f "$STUB/judge-cmd"
  [ -n "$(jf 7 '.judge.failed // empty')" ] || fail "the first review's judge did not fail: $(jf 7 '.judge | tojson')"
  ! grep -q '^# The findings the last fix round' "$STUB/judge-asked" || fail "the judge of the first review was given a fix round's findings: $(cat "$STUB/judge-asked")"
  [ "$(jf 7 '.judge | has("back")')" = false ] || fail "the first review's line keeps a judge.back with no fix round before it: $(jf 7 '.judge | tojson')"
  mkdir -p "$wt.rounds" && : > "$wt.rounds/1.diff" \
    && ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && ids=$(numbered "$wt") && rounded "$wt" 1 "$ids" "$(cat "$wt.fields")" ) \
    || fail "rounded() could not record fix round 1"
  jq -cn --arg l "$f" '{card: "c6", issue: 7, step: "review", result: "NO-GO", time: "2026-01-02T00:00:00Z",
    judge: {accepted: [{n: 1, finding: $l, reason: "the discarded patch made it"}]}}' >> "$ST/retried.jsonl"
  printf '%s\n' "[P1] [E1] a.txt:2 wrong word. Proof: a.txt:2" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.2"
  echo 'F1 DECLINE: other: the fix changed the word' > "$STUB/judge.2"
  judgeone 7 -
  grep -qxF '# The findings the last fix round was told to fix' "$STUB/judge-asked" && grep -qxF -- "- E1 $f" "$STUB/judge-asked" \
    || fail "the judge of the second review was not given round 1's finding with no reason, when the judge of the review it fixed failed (records: c6 of a discarded patch accepted it): $(cat "$STUB/judge-asked")"
  # Bug caught: the review's line did not keep that section, so the judge replay (lib/replay.sh), with no rounds file to
  # read, gave its judge another card's accepted findings with no E<n> ids.
  jq -e --arg l "- E1 $f" '.judge.back == [$l]' "$wt.fields" >/dev/null \
    || fail "judged() on c7's second review, given E1 of round 1, did not keep that line alone as judge.back: $(jq -c .judge.back "$wt.fields")"
}

# Bug caught: cardfix() did not give rounded() the review's line, so the fix round kept no reason and the judge of the
# next review was told the finding with none. The review is judged (judgeone) and cardfix() is called on its line as
# card() holds it (rline), its fix session stubbed; the next review is then judged, and its judge must be told the reason.
# rline is judgeone's fields less the verdict it adds for jf(): card() holds no verdict there, and the card-line
# schema refuses one (reviewlines() writes nothing).
t_judgebackrun() {
  local f='[P1] a.txt:2 wrong word. Proof: a.txt:2'
  judging "[$(issue 7 2026-01-01)]"; FXWT=$T/$CASE/cards/c7
  printf '%s\n' "$f" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'F1 ACCEPT: the word is wrong in the change. Cost to every card: none' > "$STUB/judge.1"
  judgeone 7 -
  afterrun "$(issue 7 2026-01-01)" '' \
    'c=c7 n=7 rline=$(jq -c "del(.verdict)" "$wt.fields") fixed=0 sprompt="" br="" rep=""; session() { (cd "$1" && echo fix2 >> a.txt); }; checked() { :; }
     cardfix; echo "$go $refix" > "$T/$CASE/fix"'
  [ "$(cat "$T/$CASE/fix")" = 'next 1' ] || fail "cardfix() on c7's judged NO-GO ($f) did not go to fix round 1: $(cat "$T/$CASE/fix" "$T/$CASE/run.out" 2>&1)"
  jq -e --arg l "$f" -s 'map(select(.round == 1 and .line == $l)) | length == 1 and .[0].reason == "the word is wrong in the change"' "$FXWT.rounds/findings.jsonl" >/dev/null \
    || fail "cardfix() on c7's review line (judge accepted $f: the word is wrong in the change) did not keep that reason with fix round 1's finding: $(cat "$FXWT.rounds/findings.jsonl" 2>&1)"
  printf '%s\n' "[P1] [E1] $f" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.2"
  echo 'F1 DECLINE: other: the fix changed the word' > "$STUB/judge.2"
  judgeone 7 -
  grep -qxF -- "- E1 $f (accepted: the word is wrong in the change)" "$STUB/judge-asked" \
    || fail "the judge of c7's second review ([P1] [E1] $f), after cardfix() recorded round 1, was not given E1 with the reason the first judge accepted it with: $(cat "$STUB/judge-asked")"
}

# Bug caught: a finding the judge gave no readable line for is kept in .judge.accepted, so the next review's judge was
# told "(accepted: the judge gave no line for this finding that could be read)", as if the judge had accepted it
# (rounded() copied that reason into findings.jsonl). Round 1's judge answers F1 only; F2 is undecided (cost null).
# Fix round 1 is recorded by rounded() alone, with no card run.
t_judgebackundecided() {
  local f1='[P1] a.txt:2 wrong word. Proof: a.txt:2' f2='[P1] b.txt:3 wrong name. Proof: b.txt:3' wt rd
  judging "[$(issue 7 2026-01-01)]"; wt=$T/$CASE/cards/c7; rd=$wt.rounds
  printf '%s\n' "$f1" "$f2" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'F1 ACCEPT: the word is wrong in the change. Cost to every card: none' > "$STUB/judge.1"
  judgeone 7 -
  # The record keeps F2 in accepted with cost null and no other mark, as records already written do: the label rests on cost.
  jq -e '.judge.accepted | map(select(.n == 2)) | length == 1 and .[0].cost == null and (.[0] | has("undecided") | not)' "$wt.fields" >/dev/null \
    || fail "the review record does not keep F2, which the judge gave no line for, in accepted with cost null: $(jq -c .judge "$wt.fields")"
  jq -c '{card: "c7", issue: 7, step: "review", result: "NO-GO"} + .' "$wt.fields" >> "$ST/cards.jsonl"
  # fixedbefore() takes the reason only from findings.jsonl: fix round 1 is recorded by rounded() itself, given the
  # review's record line as cardfix() gives it, so a reason rounded() copies for F2 (cost null) reaches the judge.
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && mkdir -p "$rd" && : > "$rd/1.diff" \
    && rounded "$wt" 1 "$(numbered "$wt")" "$(cat "$wt.fields")" ) || fail "rounded() could not record c7's fix round 1"
  printf '%s\n' "[P1] [E1] $f1" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.2"
  echo 'F1 DECLINE: other: the fix changed the word' > "$STUB/judge.2"
  judgeone 7 -
  grep -qxF -- "- E1 $f1 (accepted: the word is wrong in the change)" "$STUB/judge-asked" && grep -qxF -- "- E2 $f2" "$STUB/judge-asked" \
    || fail "the judge given round 1's findings (review.1: F1 accepted, F2 with no line) did not get F1 accepted and F2 with no label: $(grep '^- E' "$STUB/judge-asked")"
}

# Bug caught: JUDGE did not say what an [E<n>] mark means, so the judge did not know a finding was back after its fix, or
# that one it accepted before is declined only when the fix made it untrue.
t_judgebackmeaning() {
  local p
  judging "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P1] a.txt:2 wrong word. Proof: a.txt:2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: it is wrong. Cost to every card: none' > "$STUB/judge.1"
  judgeone 7 "$STUB/review"
  p=$(tr '\n' ' ' < "$STUB/judge-asked" | tr -s ' ')
  grep -qF 'A finding marked `[E<n>]` is the same finding back after its fix' <<<"$p" \
    && grep -qF 'A finding you accepted before is declined now only when the fix made it untrue: the reason starts with `other` and says what the fix changed' <<<"$p" \
    || fail "the judge's prompt does not say what [E<n>] means: $(grep -n 'E<n>\|accepted before' "$STUB/judge-asked")"
  # Bug caught (#1964): the judge was not given the reuse check the reviewer is, so it could decline a P2 finding that a
  # change copies a shared helper as "it works".
  grep -qF 'A change that writes its own copy of a helper, parser, formatter, style or fact the project already has, in place of using it, is a P2 finding that names the existing one by file and line' <<<"$p" \
    || fail "the judge's prompt for c7's review (a.txt:2 wrong word) lacks the reuse check: $(grep -n 'copy of a helper' "$STUB/judge-asked")"
}

# What the judge's message and folder hold (#1381). Bugs: the judge is given a copy of the writing method (ste80.md) it
# never needs for one-line reasons; a finding (each one, not only the first) is not followed by the lines it cites with
# those around them, so the judge reads each by a tool call; a small staged change is not in the message whole (or a
# big one is, which costs every call its whole size). A stub Claude judge lists its read-only folder (the one --add-dir
# names) when it is called; the message is $STUB/judge-asked.
judgeinline() { # <the build's shell>: a card with two findings judged, one inside the diff and one outside, with the build as given
  local wt=$T/$CASE/cards/c7 want
  judging "[$(issue 7 2026-01-01)]"
  echo "$1" > "$STUB/build"
  printf '%s\n' '[P1] a.txt:2 wrong word. Proof: a.txt:2' '[P2] b.txt:1 stale line. Proof: b.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 DECLINE: claim wrong: no' 'F2 DECLINE: claim wrong: no' > "$STUB/judge.1"
  echo 'while [ $# -gt 0 ]; do [ "$1" != --add-dir ] || ls "$2" > "$STUB/rv-list"; shift; done' > "$STUB/judge-cmd"
  judgeone 7 "$STUB/review"
  [ "$(cat "$STUB/rv-list")" = staged.diff ] && ! grep -qi 'ste80' "$STUB/judge-asked" \
    || fail "the judge's folder holds more than the staged diff, or its message names the writing method: $(cat "$STUB/rv-list") $(grep -ci ste80 "$STUB/judge-asked")"
  # Each finding is followed by its cited line and those around it: a.txt's whole staged file (line 1 is near line 2).
  want="# The findings
F1 [inside the diff; proof line: none] [P1] a.txt:2 wrong word. Proof: a.txt:2
  Lines at a.txt:2 (the staged change):
$(git -C "$wt" show :a.txt | awk '{ printf "    %d: %s\n", NR, $0 }')
F2 [outside the diff; proof line: none] [P2] b.txt:1 stale line. Proof: b.txt:1
  Lines at b.txt:1 (the staged change):
    1: b"
  [ "$(git -C "$wt" show :a.txt | wc -l)" -ge 2 ] && [ "$(sed -n '/^# The findings$/,$p' "$STUB/judge-asked")" = "$want" ] \
    || fail "the judge's message does not give each finding the lines it cites and those near them: $(sed -n '/^# The findings$/,$p' "$STUB/judge-asked")"
}
t_judgeinlinesmall() {
  judgeinline 'echo two >> a.txt'
  [ "$(awk '/^# The findings$/ { exit } /^# The staged change/ { on = 1 } on' "$STUB/judge-asked")" = "# The staged change (git diff --cached)"$'\n'"$(git -C "$T/$CASE/cards/c7" diff --cached)" ] \
    || fail "a staged change under 1200 lines is not in the judge's message whole: $(grep -c . "$STUB/judge-asked") lines"
  # Issue 2939. Bug it catches: a Claude judge given the whole change was told to read its file too, and read it twice.
  ! grep -qF 'the staged change (`git diff --cached`) is the file ' "$STUB/judge-asked" \
    || fail "a Claude judge with the whole staged change in its message was told to read its file: $(grep -F 'is the file' "$STUB/judge-asked")"
}
# Issue 2897 D2, D3. Bug it catches: a staged change of 400 lines or more (JUDGEDIFFLINES was 400) was left out of the
# judge's message, so the judge ruled on a 500-line change with no diff.
t_judgeinline500() {
  judgeinline 'echo two >> a.txt; seq 1 497 > big.txt'
  [ "$(git -C "$T/$CASE/cards/c7" diff --cached | wc -l)" -ge 500 ] \
    && [ "$(awk '/^# The findings$/ { exit } /^# The staged change/ { on = 1 } on' "$STUB/judge-asked")" = "# The staged change (git diff --cached)"$'\n'"$(git -C "$T/$CASE/cards/c7" diff --cached)" ] \
    || fail "a staged change of 500 lines is not in the judge's message whole: $(grep -c . "$STUB/judge-asked") lines"
}
t_judgeinlinebig() {
  judgeinline 'echo two >> a.txt; seq 1 1250 > big.txt'
  ! grep -qF '# The staged change' "$STUB/judge-asked" && ! grep -qF 'diff --git' "$STUB/judge-asked" && ! grep -qxF '+1250' "$STUB/judge-asked" \
    || fail "a staged change of over 1200 lines is in the judge's message"
  # Issue 2939. Bug it catches: a Claude judge not given the change was not told to read its file.
  grep -qF "the staged change (\`git diff --cached\`) is the file $T/$CASE/cards/c7.rv/staged.diff." "$STUB/judge-asked" \
    || fail "a Claude judge with a staged change of over 1200 lines was not told to read its file: $(head -n 20 "$STUB/judge-asked")"
}

# Bugs (#1734): a finding raised again with only a value of its proof changed (a width: the same claim about the same
# code) was judged as a new finding, so a ruling that it is not this change's (a decline `not this change`) did not
# hold, and a fix round cost $2.50 for it. The judge's rules hold no repeat rule for it, no exception for code a fix
# round changed, and keep the rule of #1522 for a `rare case`, `other` or no kind (judged again from the code). The
# judge's message is read: the judge is a stub, and what it is told is all the engine decides.
t_judgerepeatrules() {
  local p
  judging "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P2] a.txt:1 the pane cuts the note at 24 columns' '[P2] a.txt:2 two cards at once' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 DECLINE: not this change: the code before the change cuts it too' 'F2 DECLINE: rare case: two cards seldom meet' > "$STUB/judge.1"
  judgeone 7 "$STUB/review"
  printf '%s\n' '[P2] a.txt:1 the pane cuts the note at 32 columns' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"; echo 'F1 DECLINE: not this change: a.txt:1 again' > "$STUB/judge.2"
  judgeone 7 "$STUB/review"
  grep -qxF -- '- [P2] a.txt:1 the pane cuts the note at 24 columns (declined: not this change: the code before the change cuts it too) [kind: not this change]' "$STUB/judge-asked" \
    && grep -qxF -- '- [P2] a.txt:2 two cards at once (declined: rare case: two cards seldom meet) [kind: rare case]' "$STUB/judge-asked" \
    || fail "the judge is not given the earlier declines with their kinds: $(grep -n 'declined' "$STUB/judge-asked")"
  p=$(tr '\n' ' ' < "$STUB/judge-asked" | tr -s ' ')
  grep -qF 'is a repeat: the same claim about the same code, with only a value in its proof different (a width, a count, a name, a time).' <<<"$p" \
    && grep -qF 'A repeat of an OUTSIDE ruling, or of a decline of the kind `not this change`, gets its earlier ruling again: answer OUTSIDE (or DECLINE) as before, and the reason starts with the earlier kind and names the earlier finding by its file:line.' <<<"$p" \
    || fail "the judge's rules do not give a repeat of a not-this-change decline or an OUTSIDE ruling its earlier ruling again: $(grep -n 'repeat\|Nothing new' "$STUB/judge-asked")"
  # Bugs caught: the rule reached a `rare case`, `other` or no-kind decline too, which #1522 keeps judged from the code;
  # and a fix round that changed the code the finding names did not make the finding new.
  grep -qF 'When the earlier kind is `rare case`, `other` or none, or a fix round of this card changed the lines the finding names since that ruling (the lines marked `the code before the last fix round` or `the code at the first ruling` show the earlier code), judge the finding from the code, as a new finding.' <<<"$p" \
    || fail "the judge's rules do not judge from the code a repeat of a rare case, other or no-kind decline, or a finding on lines a fix round changed: $(grep -n 'repeat\|rare case' "$STUB/judge-asked")"
}

# Bug (#1734): the judge was not given the findings ruled OUTSIDE on the cards of the issue (only their declines), so it
# could not give a repeat of one its earlier ruling. An earlier card of the issue, a retried card of it, and the card's
# own earlier review hold them in their review lines (judge.outside, and judge.selfheals with outside: true, where an
# OUTSIDE ruling of the effect `self-heals` goes); another issue's, and an accepted self-heals one, do not belong in the list.
t_judgeoutsidelist() {
  local c='{"step":"review","time":"2026-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"GO","sha":"","reason":""' r
  judging "[$(issue 7 2026-01-01)]"
  # The repo name the engine reads the issue's records by ($REPO), as judgeone() makes the engine shell.
  r=$( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && printf '%s' "$REPO" ) && [ -n "$r" ] || fail "the engine's repo name could not be read"
  printf '%s\n' "$c,\"card\":\"c-old\",\"issue\":7,\"repo\":\"$r\",\"judge\":{\"outside\":[{\"n\":1,\"finding\":\"[P2] b.txt:1 the pane cuts the note at 24 columns\",\"place\":\"outside\",\"reason\":\"the code before the change cuts it too\",\"effect\":\"harm\"}],\"selfheals\":[{\"n\":2,\"finding\":\"[P3] b.txt:4 a doc typo\",\"place\":\"outside\",\"reason\":\"old\",\"effect\":\"self-heals\",\"outside\":true},{\"n\":3,\"finding\":\"[P3] b.txt:5 an accepted heal\",\"place\":\"inside\",\"reason\":\"real\",\"effect\":\"self-heals\"}]}}" \
    "$c,\"card\":\"c-other\",\"issue\":8,\"repo\":\"$r\",\"judge\":{\"outside\":[{\"n\":1,\"finding\":\"[P2] b.txt:9 another issue's finding\",\"place\":\"outside\",\"reason\":\"old\"}]}}" >> "$ST/cards.jsonl"
  printf '%s\n' "$c,\"card\":\"c-retried\",\"issue\":7,\"repo\":\"$r\",\"judge\":{\"outside\":[{\"n\":1,\"finding\":\"[P3] b.txt:2 a typo\",\"place\":\"outside\",\"reason\":\"old\"}]}}" >> "$ST/retried.jsonl"
  printf '%s\n' '[P2] b.txt:1 the pane cuts the note at 32 columns' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 OUTSIDE: harm: b.txt:1 again' > "$STUB/judge.1"
  judgeone 7 "$STUB/review"
  [ "$(sed -n '/^# Findings ruled OUTSIDE on the cards of this issue$/,/^$/p' "$STUB/judge-asked")" = "# Findings ruled OUTSIDE on the cards of this issue
- [P2] b.txt:1 the pane cuts the note at 24 columns (ruled OUTSIDE: harm: the code before the change cuts it too)
- [P3] b.txt:4 a doc typo (ruled OUTSIDE: self-heals: old)
- [P3] b.txt:2 a typo (ruled OUTSIDE: old)" ] || fail "the judge is not given the findings ruled OUTSIDE on the issue's cards (also the ones in the self-heals list), or is given another issue's or an accepted heal: $(grep -n 'OUTSIDE\|b.txt' "$STUB/judge-asked")"
}
# The judge's line of a review (reviewlines(), lib/card.sh): called as cardfix() calls it, on what judged() made of the review (judgeone),
# joined to the review's own usage and seconds, with no card run: its lines are in $ST/cards.jsonl. The review line holds no
# verdict (judgeone adds it for its own readers; the records' check refuses it), and each line is taken by the check (recok).
jwrite() { # <result>
  jq -c 'del(.verdict) + {usage: {input: 10, output: 5}, sec: 40}' "$T/$CASE/cards/c7.fields" > "$T/$CASE/line" || fail "the review line could not be made"
  fx_in 'reviewlines c7 7 '"$1"' "$(cat '"$T/$CASE/line"')"'
  [ "$RC" = 0 ] || fail "reviewlines() exited $RC: $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "reviewlines()"
}
jsteps() { st 'select(.step == "judge" or .step == "review") | .step' | tr '\n' ' '; }
# The sum of each field of usage by step over the card's lines: {judge: {...}, review: {...}}, as a reader that adds up usage by step reads it.
jsum() { jq -sc '[.[] | select(.usage | objects) | {s: .step, u: .usage}] | group_by(.s) | map({(.[0].s): (map(.u | to_entries[]) | group_by(.key) | map({(.[0].key): (map(.value) | add)}) | add)}) | add' "$ST/cards.jsonl"; }
# Bugs (#1741): the judge's cost was only inside the review line, so a sum of usage by step left it out; its line comes
# after the review line (the review line is the newest of the pass), or takes the review's usage; the review line loses
# its judge field (replay and the snapshot read it) or its own usage and seconds. Every field of usage is summed, so one
# the review loses (here its output) shows. The line's tokens are the judge's (one CLI's, as {claude: n}) over the
# {claude: 0, codex: 0} every line has (line(), lib/records.sh), which the record check requires.
t_judgeline() {
  local want
  judging "[$(issue 7 2026-01-01)]"; printf '%s\n' '[P1] a.txt:2 wrong word. Proof: a.txt:2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: the word is wrong. Cost to every card: none' > "$STUB/judge.1"
  judgeone 7 "$STUB/review"; jwrite NO-GO; want=$(jf 7 '.judge.usage | tojson')
  [ "$(jsteps)" = 'judge review ' ] && [ "$(jf 7 '.judge.usage.input')" -gt 0 ] && [ "$(st 'select(.step == "judge") | has("unread")')" = false ] \
    && [ "$(st 'select(.step == "judge") | [.result, .of, .model, .effort, .sec, .tokens, .usage, .stats] | tojson')" = "$(jf 7 '.judge | ["ok", "review", .model, .effort, .sec, ({claude: 0, codex: 0} + .tokens), .usage, .stats] | tojson')" ] \
    || fail "the judge has no line of its own before the review line, with the judge's model, seconds and usage: $(st 'select(.step == "judge" or .step == "review") | [.step, .result, .model, .sec, .usage] | tojson')"
  jq -en --argjson s "$(jsum)" --argjson w "$want" '$s == {judge: $w, review: {input: 10, output: 5}}' > /dev/null \
    && [ "$(st 'select(.step == "review") | .judge | tojson')" = "$(jf 7 '.judge | tojson')" ] && [ "$(st 'select(.step == "review") | .sec')" = 40 ] \
    || fail "a sum of usage by step is not the judge's under judge and the review's own ({input: 10, output: 5}) under review, or the review line's judge or seconds changed: $(jsum) $(cat "$ST/cards.jsonl")"
}
# A judge whose call ends at the clock's 1800000000 declines the one finding, then 99 seconds pass in the real write of
# that decline to the declined list (declined() moves the clock on as it starts, as its wait for the list's lock
# would; it runs in a pipe's subshell, so the clock is a file, $STUB/now, that clock() reads). Bug it catches: the
# judge line had only its own time, written after that write, so the Board drew the judge's bar 99 seconds late;
# judgedAt must be the call's end.
t_judgelineat() {
  local want
  judging "[$(issue 7 2026-01-01)]"; printf '%s\n' '[P1] a.txt:2 wrong word. Proof: a.txt:2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 DECLINE: the word is right' > "$STUB/judge.1"; echo 1800000000 > "$STUB/now"
  # shellcheck disable=SC2016 # expanded in judgeone's engine shell
  JUDGEWRAP='eval "real_$(declare -f clock)"; clock() { CONVEYOR_NOW=$(<"$STUB/now") real_clock; }
    eval "real_$(declare -f declined)"; declined() { echo 1800000099 > "$STUB/now"; real_declined "$@"; }' \
    judgeone 7 "$STUB/review"; jwrite GO; want=$(jq -rn '1800000000 | todate')
  [ "$(cat "$STUB/now")" = 1800000099 ] && jr 7 | grep -q '^DECLINED: \[P1\] a.txt:2' \
    || fail "the judge's DECLINE of F1 did not reach the declined list's write: clock $(cat "$STUB/now"), review: $(jr 7)"
  [ "$(jf 7 '.judge.judgedAt')" = "$want" ] && [ "$(st 'select(.step == "judge") | .judgedAt')" = "$want" ] \
    || fail "a judge whose call ended at $want, 99 seconds before its declined-list write ended, has not judgedAt $want on its fields and its judge line: $(jf 7 .judge) $(st 'select(.step == "judge")')"
}
# Bug (#1741): a judge that failed (its call ran and exited 1) left no line, so its failure and reason were only inside the review line.
t_judgelinefail() {
  judging "[$(issue 7 2026-01-01)]"; echo "$NOGO" > "$STUB/review"; echo 'exit 1' > "$STUB/judge-cmd"
  judgeone 7 "$STUB/review"; jwrite NO-GO
  [ "$(jsteps)" = 'judge review ' ] && [ -n "$(jf 7 '.judge.failed // empty')" ] \
    && [ "$(st 'select(.step == "judge") | [.result, .reason] | tojson')" = "$(jf 7 '["failed", .judge.failed] | tojson')" ] \
    || fail "a failed judge has no judge line with result failed and its reason: $(cat "$ST/cards.jsonl")"
  # Bug: a judge call that ran (its sec) and gave no usage, as one that timed out, wrote no unread, so the Board's
  # Metrics row (stepline(), jq/rows.jq; jq/metrics.jq) showed its tokens as a measured zero.
  [ "$(st 'select(.step == "judge") | [has("sec"), .usage, .unread] | tojson')" = '[true,null,"the judge'"'"'s answer holds no token usage"]' ] \
    || fail "a judge call that ran and read no usage (judge-cmd: exit 1) has no unread on its judge line: $(st 'select(.step == "judge")' | tr -d '\n')"
}
# Bug: judgecall() (lib/review.sh) dropped the unread its reader gives a judge whose usage is only part of what it
# used (a result with no usage before the last one), and reviewlines() kept none, so its judge line had usage and no
# unread, and Metrics (jq/metrics.jq) counted its tokens as read and complete.
t_judgelinepart() {
  judging "[$(issue 7 2026-01-01)]"; printf '%s\n' '[P1] a.txt:2 wrong word. Proof: a.txt:2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: the word is wrong. Cost to every card: none' > "$STUB/judge.1"
  echo '{"type":"result","is_error":false,"result":"cut off"}' > "$STUB/judge-pre"
  judgeone 7 "$STUB/review"; jwrite NO-GO
  [ "$(st 'select(.step == "judge") | [(.usage | type), .unread] | tojson')" = '["object","1 of 2 results hold no readable token usage, so the usage recorded is only part of it"]' ] \
    || fail "a judge whose events (judge-pre: a result with no usage before the last) hold only part of its usage has no unread on its judge line: judgecall() gave $(jf 7 '.judge | tojson'), the line $(st 'select(.step == "judge")' | tr -d '\n')"
}
# Bug it catches: the review line had no bookSec, the seconds of its step outside the reviewer's and the judge's calls
# (bookstamp(), lib/records.sh), or counted one of those calls in it, or took a retried review's stalled first attempt off
# twice. reviewlines() is called as cardfix() calls it, its review clock (REVIEWAT, began()) 23 s old and its line as
# BOTHTRIES (lib/review.sh) writes a retry: a 10 s stalled first attempt (firstTry.spent.sec) already in its sec of 15 s
# (the retry's 5 s and that 10 s), and 3 s (judge.sec): bookSec is about 5 s; 8 s or more when the judge is not taken
# off, and 0 when the first attempt is taken off twice; the check takes the line. bookstamp() leaves a line it cannot time as it was: no clock, one that is not a number or one
# later than now, two objects on one line; a line with no sec and no judge counts its whole step; calls longer than the
# step give 0, never less.
t_bookstamp() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'now=${EPOCHREALTIME//[!0-9]/}; l="{\"card\":\"c1\",\"step\":\"review\"}"
    REVIEWAT=$((now - 23000000)) reviewlines c7 7 GO "{\"sec\":15,\"firstTry\":{\"reason\":\"stalled\",\"spent\":{\"sec\":10}},\"judge\":{\"model\":\"m\",\"sec\":3}}"
    echo "none: $(REVIEWAT= bookstamp "$l")"; echo "word: $(REVIEWAT=x bookstamp "$l")"
    echo "later: $(REVIEWAT=$((now + 60000000)) bookstamp "$l")"; echo "two: $(REVIEWAT=$now bookstamp "$l$l")"
    echo "whole: $(REVIEWAT=$((${EPOCHREALTIME//[!0-9]/} - 2000000)) bookstamp "$l" | jq -c "[.bookSec >= 2 and .bookSec < 9, .card]")"
    echo "over: $(REVIEWAT=$((${EPOCHREALTIME//[!0-9]/} - 1000000)) bookstamp "{\"sec\":100,\"judge\":\"x\"}")"'
  [ "$RC" = 0 ] || fail "the bookstamp() calls exited $RC: $(cat "$T/$CASE/run.out")"
  local out l='{"card":"c1","step":"review"}'; out=$(cat "$T/$CASE/run.out")
  [ "$(rev 7 '.bookSec >= 5 and .bookSec < 7')" = true ] \
    || fail "reviewlines c7 7 GO {sec: 15, firstTry: {spent: {sec: 10}}, judge: {sec: 3}} 23 s after its review began wrote no bookSec of 5 s to under 7 s: $(rev 7 'tojson')"
  recok "$ST/cards.jsonl" "reviewlines() with a bookSec"
  grep -qxF "none: $l" <<<"$out" || fail "bookstamp of $l with REVIEWAT empty did not leave it as it was: $out"
  grep -qxF "word: $l" <<<"$out" || fail "bookstamp of $l with REVIEWAT=x did not leave it as it was: $out"
  grep -qxF "later: $l" <<<"$out" || fail "bookstamp of $l with REVIEWAT 60 s later than now did not leave it as it was: $out"
  grep -qxF "two: $l$l" <<<"$out" || fail "bookstamp of two objects on one line ($l$l) did not leave the line as it was: $out"
  grep -qxF 'whole: [true,"c1"]' <<<"$out" || fail "bookstamp of $l (no sec, no judge) 2 s after its review began has no bookSec of 2 s or more: $out"
  grep -qxF 'over: {"sec":100,"judge":"x","bookSec":0}' <<<"$out" || fail "bookstamp of {sec: 100} 1 s after its review began has no bookSec of 0: $out"
}
# Bug (#1741): a review with no finding has no judge, and a judge line was written for it.
t_judgelineno() {
  judging "[$(issue 7 2026-01-01)]"; printf '%s\n' 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/review"
  judgeone 7 "$STUB/review"; jwrite GO
  [ "$(jsteps)" = 'review ' ] || fail "a review with no finding left a judge line: $(cat "$ST/cards.jsonl")"
}
# Bug (#1741): a review that reuses the last one (reusable(): no review session, so no judge) wrote the judge line of the review it
# reuses, or one of its own: its line, with `reused` and no judge field, comes alone. Pass 1 judges a finding (the judge declines it,
# so the review is a GO) and writes its judge line; pass 2 is on the same change, so reusable() finds that review and it stands.
t_judgelinereused() {
  judging "[$(issue 7 2026-01-01)]"; printf '%s\n' '[P1] a.txt:2 wrong word. Proof: a.txt:2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  echo 'F1 DECLINE: its claim is wrong: the word is right' > "$STUB/judge.1"
  jpasses 2
  [ "$(wc -l < "$T/$CASE/reviewruns")" = 1 ] && [ "$(st 'select(.step == "review") | .reused != null' | tr '\n' ' ')" = 'false true ' ] \
    || fail "the second review pass did not reuse the first review (a review session ran again, or no review line has reused): $(cat "$T/$CASE/reviewruns" 2>&1) $(st 'select(.step == "review") | [.reused, .result] | tojson')"
  [ "$(jsteps)" = 'judge review review ' ] && [ "$(st 'select(.step == "review") | has("judge")' | tr '\n' ' ')" = 'true false ' ] \
    || fail "a review that reuses the last one left a judge line of its own, or the first review has none: $(jsteps) $(st 'select(.step == "judge" or .step == "review") | [.step, .reused, has("judge")] | tojson')"
  recok "$ST/cards.jsonl" "cardreview() and cardfix()"
}
# Bug (#1741): the judge line was written only where cardfix() writes the review line, not where cardreview() writes it for a review
# with no clear verdict (it holds no USER-VISIBLE line, after the judge accepted its finding): that review's judge left no line.
t_judgelinenone() {
  judging "[$(issue 7 2026-01-01)]"; printf '%s\n' '[P1] a.txt:2 wrong word. Proof: a.txt:2' 'VERDICT: NO-GO' > "$T/$CASE/said"
  echo 'F1 ACCEPT: the word is wrong. Cost to every card: none' > "$STUB/judge.1"
  jpasses 1
  [ "$(jsteps)" = 'judge review ' ] && [ "$(st 'select(.step == "review") | .result')" = none ] && [ "$(st 'select(.step == "judge") | .result')" = ok ] \
    && st 'select(.step == "blocked") | .reason' | grep -q 'ended without one clear verdict' \
    || fail "a review with no clear verdict (result none) and a judge did not leave a judge line before its review line and its block: $(st '[.step, .result] | tojson' | tr '\n' ' ')"
  recok "$ST/cards.jsonl" "cardreview()"
}

# Bug (#2082): the reviewer was told that a problem named in the do-not-raise list (the README's accepted limits, the
# declined findings) is never written, with no exception, so a concrete wrong output such a line hides could not be
# reported (the list of declines said so a second time); and a `LIMIT CONFLICT:` finding the reviewer writes must reach the judge as a finding, its decline kept with
# the kind `claim wrong` (so the next review is told the conflict was ruled), its acceptance a finding of the change.
t_limitconflict() {
  local a='[P1] LIMIT CONFLICT: - Two changes that each pass alone can fail together on main. | a.txt:2 on its own -> the card lands a wrong word' \
    d='[P2] LIMIT CONFLICT: - Two changes that each pass alone can fail together on main. | two cards -> a.txt:1 lost'
  judging "[$(issue 7 2026-01-01)]"
  printf '%s\n' '# Sample' '' '## Accepted limits' '' '- Two changes that each pass alone can fail together on main.' > "$R/README.md"
  # An earlier decline on another issue, so the prompt's list of declines is shown too: its order must allow a conflict.
  mkdir -p "$ST"
  jq -cn '{id: "d1", time: "2026-03-04T00:00:00Z", card: "c1-9", issue: 9, finding: "[P2] b.txt:1 a nit", by: "judge", why: "claim wrong: guarded", kind: "claim wrong", repo: "sample"}' > "$ST/declined.jsonl"
  printf '%s\n' "$a" "$d" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  printf '%s\n' 'F1 ACCEPT: the change gives that wrong output. Cost to every card: none' 'F2 DECLINE: the listed limit covers it' > "$STUB/judge.1"
  judgeone 7 -
  grep -qxF 'A problem named here is still reported when this change gives a concrete wrong output because of it, as a finding of its level written `[P0|P1|P2|P3] LIMIT CONFLICT: <the listed line> | <the input> -> <the wrong output>`.' "$STUB/asked" \
    || fail "the review prompt (donotraise()) does not let the reviewer report a concrete wrong output a listed line hides: $(grep -n -A3 'Do not raise' "$STUB/asked")"
  ! grep -q 'Raise no finding one of these reasons declines:' "$STUB/asked" && grep -qF 'other than a `LIMIT CONFLICT:` finding:' "$STUB/asked" \
    || fail "the review prompt's list of declines still forbids every finding a decline covers, a LIMIT CONFLICT one too: $(grep -n 'declined' "$STUB/asked")"
  grep -qF "] $a" "$STUB/judge-asked" && grep -qF "] $d" "$STUB/judge-asked" \
    || fail "the review's LIMIT CONFLICT lines did not reach the judge as findings ($a; $d): $(grep -n '^F[0-9]' "$STUB/judge-asked")"
  [ "$(jf 7 .verdict)" = NO-GO ] && [ "$(jf 7 '.judge.accepted[0].finding')" = "$a" ] \
    || fail "an accepted LIMIT CONFLICT line ($a) is not a finding of the card's change: $(jf 7 '[.verdict, .judge] | tojson')"
  [ "$(jq -c 'select(.issue == 7) | [.finding, .kind]' "$ST/declined.jsonl")" = "$(jq -cn --arg d "$d" '[$d, "claim wrong"]')" ] \
    || fail "a declined LIMIT CONFLICT line ($d) is not on the declined list once, with the kind claim wrong: $(cat "$ST/declined.jsonl" 2>&1)"
}

# Bug (#2188): a summary line of the judge that starts with a finding's number (`- F1 is a real problem, ...`) cancelled
# that finding's one valid decision line below it, so an OUTSIDE or DECLINE ruling was dropped and the finding went to
# the fix session. F1 and F2 each have a summary line and one decision; F3 has two decision lines and F4 none: both
# stay accepted. The answer is still not whole (judge.failed), and decided counts F1 and F2 alone.
t_judgesummaryline() {
  local f1='[P2] a.txt:1 the count is off by one. Proof: a.txt:1' f2='[P2] a.txt:2 the label is wrong. Proof: a.txt:2' \
    f3='[P2] a.txt:3 the sum drops the last item. Proof: a.txt:3' f4='[P2] a.txt:4 the name misleads. Proof: a.txt:4'
  judging "[$(issue 7 2026-01-01 P1)]"
  printf '%s\n' "$f1" "$f2" "$f3" "$f4" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' "- F1 is a real problem, but this change didn't cause it." 'F1 OUTSIDE: the count was off before this change' \
    '- F2 is not a problem.' 'F2 DECLINE: its claim is wrong: the label is right' \
    'F3 DECLINE: a matter of taste' 'F3 ACCEPT: the change breaks it. Cost to every card: none' > "$STUB/judge.1"
  judgeone 7 "$STUB/review" fix
  [ "$(jr 7 | tr '\n' '|')" = "OUTSIDE: $f1 (judge: the count was off before this change)|DECLINED: $f2 (judge: its claim is wrong: the label is right)|$f3|$f4|USER-VISIBLE: no|VERDICT: NO-GO|" ] \
    || fail "a summary line that names F1 or F2 cancelled its one valid decision line, or F3 (two decisions) or F4 (none) was not kept: $(jr 7)"
  ! grep -qF -e 'count is off' -e 'label is wrong' "$T/$CASE/cards/c7.fix" && grep -qF 'sum drops' "$T/$CASE/cards/c7.fix" && grep -qF 'name misleads' "$T/$CASE/cards/c7.fix" \
    || fail "the fix session is not told F3 and F4 alone: $(cat "$T/$CASE/cards/c7.fix")"
  [ "$(jf 7 '.judge | [(.accepted | map(.n) | join(",")), (.outside | map(.n) | join(",")), (.declined | map(.n) | join(",")), .decided, (.failed != null)] | map(tostring) | join(" ")')" = "3,4 1 2 2 true" ] \
    || fail "the judge's line does not hold F3 and F4 accepted, F1 outside, F2 declined, decided 2 and failed: $(jf 7 '.judge | tojson')"
}

# The judge's lookups of the earlier rulings ask the state database by card and issue (outsideruled(): `ask card`,
# `ask issue`; judged(): `ask declined`), never for a whole history file: each review read every line of the card
# records, the retried lines and the declined list, and grew with the history. A stub stdb fails any whole read of
# the three, so a lookup that still makes one gives the judge an empty list. Two recorded reviews of c7 (issue 7) are
# judged over recorded history: the lists the judge is given, its rulings and the declined list after are the ones the
# whole-file readers gave. The history holds lines of the card, of the issue in this repo, of the issue in another
# repo, of another issue, a line with no repo, a line that is not JSON and a repeat. Bug caught: a lookup that reads a
# whole file, or that drops or adds a line the whole-file filter kept or left out.
# shellcheck disable=SC2059 # o and dl are the formats of a review line's judge field and of a declined line
t_judgelookups() {
  local c='{"step":"review","time":"2026-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"GO","sha":"","reason":""' r n got want x
  local o='{"outside":[{"n":1,"finding":"[P2] b.txt:%s","place":"outside","reason":"old"}]}' JUDGEWRAP
  local dl='{"id":"%s","time":"2026-01-01T00:00:00Z","card":"%s","issue":%s,"finding":"[P2] a.txt:%s","by":"judge","why":"old"%s}\n'
  judging "[$(issue 7 2026-01-01)]"
  r=$( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && printf '%s' "$REPO" ) && [ -n "$r" ] || fail "the engine's repo name could not be read"
  printf "%s\n" "$c,\"card\":\"c-old\",\"issue\":7,\"repo\":\"$r\",\"judge\":$(printf "$o" '1 sibling')}" "$c,\"card\":\"c-far\",\"issue\":7,\"repo\":\"other\",\"judge\":$(printf "$o" '2 other repo')}" \
    "$c,\"card\":\"c8\",\"issue\":8,\"repo\":\"$r\",\"judge\":$(printf "$o" '3 other issue')}" "$c,\"card\":\"c7\",\"issue\":7,\"repo\":\"$r\",\"judge\":$(printf "$o" '4 own card')}" \
    "$c,\"card\":\"c-again\",\"issue\":7,\"repo\":\"$r\",\"judge\":$(printf "$o" '1 sibling')}" >> "$ST/cards.jsonl"
  printf "%s\n" "$c,\"card\":\"c-retried\",\"issue\":7,\"repo\":\"$r\",\"judge\":$(printf "$o" '5 retried')}" \
    "$c,\"card\":\"c-zero\",\"issue\":0,\"repo\":\"$r\",\"judge\":$(printf "$o" '6 no issue')}" 'not json' >> "$ST/retried.jsonl"
  printf "$dl" d01 c7 7 '1 own earlier' ",\"repo\":\"$r\"" d02 c-old 7 '2 sibling' ",\"repo\":\"$r\"" d03 c-far 7 '3 other repo' ',"repo":"other"' \
    d04 c8 8 '4 other issue' ",\"repo\":\"$r\"" d05 c7 7 '5 own, no repo' '' d06 c-old2 7 '6 sibling, no repo' '' \
    d07 c-again 7 '2 sibling' ",\"repo\":\"$r\"" d08 c-zero 0 '7 no issue' ",\"repo\":\"$r\"" > "$T/$CASE/declined"
  cat "$T/$CASE/declined" >> "$ST/declined.jsonl"
  printf '%s\n' '[P2] b.txt:1 the pane cuts the note' '[P2] b.txt:2 two cards at once' '[P1] b.txt:3 the sum drops a line' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review1"
  printf '%s\n' 'F1 OUTSIDE: harm: b.txt:1 again' 'F2 DECLINE: rare case: two cards seldom meet' 'F3 ACCEPT: real. Cost to every card: none' > "$STUB/judge.1"
  printf '%s\n' '[P2] b.txt:2 two cards at once' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review2"; echo 'F1 DECLINE: rare case: as before' > "$STUB/judge.2"
  # stub: stdb logs and fails a whole read of the card records, the retried lines or the declined list, but the
  # declined list's own writer's (declined(): it rewrites the list whole)
  # shellcheck disable=SC2034 # JUDGEWRAP: judgeone() runs it
  JUDGEWRAP='eval "wholestdb$(declare -f stdb | tail -n +2 | sed "1s/^/() /")"; stdb() { case "$*:${FUNCNAME[*]}" in "ask lines declined:"*" declined "*) ;; "ask lines cards:"*|"ask lines retried:"*|"ask lines declined:"*)
    echo "$* (${FUNCNAME[*]})" >> "$STUB/whole"; return 1 ;; esac; wholestdb "$@"; }'
  # What the whole-file readers gave on this history: the lists the judge is given, then its rulings, by round.
  want=('# Findings already declined on the cards of this issue
- [P2] a.txt:1 own earlier (declined: old) [kind: none]
- [P2] a.txt:2 sibling (declined: old) [kind: none]
- [P2] a.txt:5 own, no repo (declined: old) [kind: none]' '- [P2] b.txt:2 two cards at once (declined: rare case: two cards seldom meet) [kind: rare case]')
  x='
# Findings ruled OUTSIDE on the cards of this issue
- [P2] b.txt:1 sibling (ruled OUTSIDE: old)
- [P2] b.txt:4 own card (ruled OUTSIDE: old)
- [P2] b.txt:5 retried (ruled OUTSIDE: old)
'
  want=("${want[0]}
$x
"'[[{"n":3,"finding":"[P1] b.txt:3 the sum drops a line","reason":"real"}],[{"n":2,"finding":"[P2] b.txt:2 two cards at once","reason":"rare case: two cards seldom meet"}],[{"n":1,"finding":"[P2] b.txt:1 the pane cuts the note","reason":"b.txt:1 again"}]]'
    "${want[0]}
${want[1]}
$x
"'[[],[{"n":1,"finding":"[P2] b.txt:2 two cards at once","reason":"rare case: as before"}],[]]')
  for n in 1 2; do
    CONVEYOR_NOW=$((1767225600 + n * 60)) judgeone 7 "$STUB/review$n"
    got=$(sed -n '/^# Findings already declined/,/^$/p;/^# Findings ruled OUTSIDE/,/^$/p' "$STUB/judge-asked"; jf 7 '.judge | [.accepted, .declined, .outside] | map(map({n, finding, reason})) | tojson')
    [ "$got" = "${want[n - 1]}" ] || fail "round $n: the judge was given other earlier rulings, or ruled otherwise, than with the whole-file readers: $got"
  done
  [ ! -s "$STUB/whole" ] || fail "a judge's lookup read a whole history file: $(cat "$STUB/whole")"
  printf '{"id":"d3abb29932356","time":"2026-01-01T00:01:00Z","card":"c7","issue":7,"finding":"[P2] b.txt:2 two cards at once","by":"judge","why":"rare case: two cards seldom meet","kind":"rare case","repo":"%s"}\n' "$r" >> "$T/$CASE/declined"
  cmp -s "$ST/declined.jsonl" "$T/$CASE/declined" || fail "the declined list is not the one the whole-file readers left: $(diff "$T/$CASE/declined" "$ST/declined.jsonl")"
}

# Issue 2897 D2, D3. Bugs it catches: the judge was not given what the reviewer reads beside the diff (reviewseen():
# here the card's commit trailers), so it ruled on findings with no sight of them; and the judge of the review after a
# fix round was given that review's re-review section (rereview()) too, beside fixedbefore()'s list of the same findings.
t_judgeseen() {
  judging "[$(issue 7 2026-01-01)]"
  echo 'case $(wc -l < "$STUB/sessions") in 1) echo two >> a.txt; echo "Tested-By: the a.txt case" > "$PWD.trailers" ;; *) echo three >> a.txt ;; esac' > "$STUB/build"
  printf '%s\n' '[P1] a.txt:2 wrong word. Proof: a.txt:2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  printf '%s\n' '[P2] a.txt:3 a nit. Proof: a.txt:3' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.2"
  echo 'F1 ACCEPT: the word is wrong. Cost to every card: none' > "$STUB/judge.1"
  echo 'F1 DECLINE: a matter of taste' > "$STUB/judge.2"
  # loop: only card()'s loop gives judged() the brief cardreview() builds, after a fix round whose review has a re-review section
  loop run --only 7 >/dev/null || fail "run of #7 exited non-zero"
  [ "$(wc -l < "$STUB/judges")" = 2 ] && grep -qxF '## The findings the fix was told to fix' "$STUB/asked" \
    || fail "#7 did not have two judged reviews, the second after a fix round with a re-review section: $(wc -l < "$STUB/judges") judges"
  grep -qxF '# The commit trailers' "$STUB/judge-asked" && grep -qxF 'Tested-By: the a.txt case' "$STUB/judge-asked" \
    && ! grep -qF '## The findings the fix was told to fix' "$STUB/judge-asked" \
    || fail "the judge of #7's review after its fix round did not get the card's trailers, or got the re-review section: $(grep -n '^#' "$STUB/judge-asked")"
}
