#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card whose build session asked the owner a decision, and waits on it, is put to the owner as one open
# decision ask-<card> in the decision ledger, and its answer there goes to the card as the Board's button sends it
# (askcards(), lib/needsask.sh, which needsask() runs in each pass of the loop's job). Each case calls needsask() as the
# loop's job does, through fx_in (lib.sh), with the ledger in the case's folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/needsask.sh"

# The two cards, with ids of the form `decide --asked` takes.
ND7=c20261201T100000-main-7 ND8=c20261201T100500-main-8
# ndinit: the ledger in the case's folder, and two cards that wait on a decision, as askowner() (lib/decision.sh) writes
# them, each with its decision file in its worktree: ND7, asked at 10:00 with its second option marked "(Recommended)",
# and ND8, asked at 10:05 with no option marked and two options that differ only in their spaces.
ndinit() {
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl; mkdir -p "$ST"
  ndcard "$ND7" 7 2026-12-01T10:00:00Z 'Which table name?' users 'people (Recommended)' members
  ndcard "$ND8" 8 2026-12-01T10:05:00Z 'Which spacing?' 'Use a b' 'Use a  b'
}
# ndcard <card> <issue> <time> <question> <option>...: <card> asks <question> at <time>.
ndcard() {
  local c=$1 n=$2 at=$3 q=$4; shift 4
  mkdir -p "$T/$CASE/cards/$c/.conveyor" || fail "the worktree of $c"
  jq -cn --arg q "$q" '{question: $q, options: $ARGS.positional}' --args "$@" > "$T/$CASE/cards/$c/.conveyor/decision.json"
  jq -cn --arg c "$c" --argjson n "$n" --arg at "$at" --arg q "$q" \
    '{card: $c, issue: $n, time: $at, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} as $l
     | ($l + {step: "picked", title: "t"}), ($l + {step: "start", of: "build"}),
       ($l + {step: "decision", decision: {question: $q, options: $ARGS.positional}})' --args "$@" >> "$ST/cards.jsonl"
}
# ndrows <card>: every ledger row of decision ask-<card>, one JSON array.
ndrows() { jq -cs --arg id "ask-$1" 'map(select(.id == $id))' "$CONVEYOR_LEDGER" 2>/dev/null; }
# ndnext <card> <jq filter>: the card's next line, its last one changed by <filter> (a start line: the card goes on, as
# askowner() writes it once an answer comes; a closed line: shut).
ndnext() { jq -c --arg c "$1" "select(.card == \$c)" "$ST/cards.jsonl" | tail -n 1 | jq -c "del(.decision) | $2" >> "$ST/cards.jsonl"; }

# Bug it catches: a card that asked the owner a decision was on the Board's Needs you alone, with no ledger decision, so
# the Foreman and auto decide never saw it. Two passes put exactly one open ask-<card> decision for each card, with its
# question, its options in order without the marker, and the marked one as its recommended option ("none" with no
# mark), each option numbered and its spaces kept. A card whose options are the same once the mark is cut, one with a
# tab and one of ASKOMAX characters, gets its decision too, each option one by its number and whole (review of this
# card: it got none, then its long option was cut). Then ND7 is answered on the Board (`decide --asked`, as its button runs it) and goes on, and ND8
# is shut: the next pass leaves neither an open decision, and leaves open a picker's own decision `ask-<day>` (review
# of this card: the pass closed it as a card's decision with no card).
t_needsdecideask() {
  local r7 r8 n9=c20261201T101000-main-9 x
  x=$(printf 'x%.0s' $(seq 494)) # with YES, an option of ASKOMAX (497) characters: its end shows in the ledger (review of this card: it was cut)
  setup '[]'; ndinit
  ndcard "$n9" 9 2026-12-01T10:10:00Z 'Keep it?' keep 'keep (Recommended)' $'keep\tall' "$x"YES
  bash "$SRC/../.claude/scripts/decision.sh" add ask-2026-12-01 'A picker question?' none AskUserQuestion > /dev/null || fail "the picker's decision ask-2026-12-01 was not added"
  nask; nask
  r7=$(ndrows "$ND7") r8=$(ndrows "$ND8")
  jq -e --arg l "4. ${x}YES" 'length == 1 and (.[0] | .proposedDefault == "2. keep" and .options == ["1. keep", "2. keep", "3. keep all", $l])' <<<"$(ndrows "$n9")" > /dev/null \
    || fail "$n9, whose two options are the same once the mark is cut, one has a tab and one is ASKOMAX long, has not one decision of its four numbered options whole: $(ndrows "$n9") $(cat "$T/$CASE/run.out")"
  jq -e --arg c "$ND7" 'length == 1 and (.[0] | .answeredAt == null and .proposedDefault == "2. people" and .options == ["1. users", "2. people", "3. members"]
    and (.question | contains($c) and contains("Which table name?")))' <<<"$r7" > /dev/null \
    || fail "$ND7 has not exactly one open decision with its question, its options in order and the marked one recommended: $r7 $(cat "$T/$CASE/run.out")"
  jq -e 'length == 1 and (.[0] | .answeredAt == null and .proposedDefault == "none" and .options == ["1. Use a b", "2. Use a  b"]
    and (.question | contains("Which spacing?")))' <<<"$r8" > /dev/null \
    || fail "$ND8, with no option marked, has not exactly one open decision with no recommended option and its options' spaces kept: $r8"
  loop decide "$ND7" 2 --asked 2026-12-01T10:00:00Z > "$T/$CASE/decide.out" 2>&1 || fail "the Board's answer to $ND7 failed: $(cat "$T/$CASE/decide.out")"
  ndnext "$ND7" '.step = "start" | .of = "build"'; ndnext "$ND8" '.step = "closed" | .result = "closed"'
  nask
  jq -se --arg a "ask-$ND7" --arg b "ask-$ND8" 'group_by(.id) | map(last) | map(select(.id | IN($a, $b))) | length == 2 and all(.answeredAt != null and (.answer | startswith("Closed")))' "$CONVEYOR_LEDGER" > /dev/null \
    || fail "a decision stayed open after its card left its decision step: $(cat "$CONVEYOR_LEDGER") $(cat "$T/$CASE/run.out")"
  jq -se 'map(select(.id == "ask-2026-12-01")) | last | .answeredAt == null' "$CONVEYOR_LEDGER" > /dev/null \
    || fail "the picker's open decision ask-2026-12-01 was closed as a card's: $(cat "$CONVEYOR_LEDGER")"
}

# Bug it catches: an answer in the ledger reached no card, so the card waited for good. ND7 is first answered
# "3. member", none of its options (the Board's answer field takes any text): the pass gives it no answer and opens its
# decision again (review of this card: the decision left the ledger while the card waited). Answered "3. members", the
# next pass gives ND7 its third option as the Board's button does (its answer file holds 3, its decision file is
# gone), and a pass after it decides nothing again. ND8 answered "2. Use a  b" gets its second option, not the first,
# which differs only in its spaces (review of this card: the spaces were made one). ND7 then asks its second decision:
# the same id is open again with the new question.
t_needsdecideanswer() {
  local dec=$SRC/../.claude/scripts/decision.sh
  setup '[]'; ndinit
  nask
  bash "$dec" answer "ask-$ND7" '3. member' --by owner > /dev/null || fail "the answer \"3. member\" to ask-$ND7 was not recorded"
  nask
  [ ! -e "$T/$CASE/cards/$ND7.decided" ] && [ "$(ndrows "$ND7" | jq 'last.answeredAt')" = null ] \
    || fail "the answer \"3. member\", none of $ND7's options, gave it an answer or left its decision closed: $(ndrows "$ND7") $(cat "$T/$CASE/run.out")"
  bash "$dec" answer "ask-$ND7" '3. members' --by owner > /dev/null && bash "$dec" answer "ask-$ND8" '2. Use a  b' --by owner > /dev/null \
    || fail "the answers to ask-$ND7 and ask-$ND8 were not recorded"
  nask; nask
  [ "$(cat "$T/$CASE/cards/$ND7.decided" 2>&1)" = 3 ] && [ ! -e "$T/$CASE/cards/$ND7/.conveyor/decision.json" ] \
    || fail "the ledger's answer \"3. members\" did not give $ND7 its option 3: $(cat "$T/$CASE/cards/$ND7.decided" 2>&1) $(cat "$T/$CASE/run.out")"
  ! grep -q 'has an answer\|waits on no decision' "$T/$CASE/run.out" || fail "a later pass ran decide for $ND7 again: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/cards/$ND8.decided" 2>&1)" = 2 ] || fail "the ledger's answer \"2. Use a  b\" did not give $ND8 its option 2: $(cat "$T/$CASE/cards/$ND8.decided" 2>&1)"
  rm -f "$T/$CASE/cards/$ND7.decided"; ndnext "$ND7" '.step = "start" | .of = "build"'
  ndcard "$ND7" 7 2026-12-01T11:00:00Z 'Which index?' a b
  nask
  jq -e 'last | .answeredAt == null and (.question | contains("Which index?")) and .options == ["1. a", "2. b"]' <<<"$(ndrows "$ND7")" > /dev/null \
    || fail "$ND7's second decision was not put to the owner: $(ndrows "$ND7") $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a card asked before askread() took options of ASKOMAX characters at most, still waiting with an option
# of 498 to 500 characters (the old limit), got no ledger decision on any pass: its number made that option over the
# ledger's 500 (review of #2541). Such an option, 498 or 500 characters, goes to the ledger whole and with no number,
# the others numbered, and its answer gives the card that option. One that then reads as another option's numbered
# form leaves every option unnumbered. Options the same in both lists are each numbered, alone: c4 is c3 with two short
# options the same once the marker is cut; c5 is c3 with its second option twice, of which only the third is numbered,
# as the second's number would make it the first; c2's two same 500-character options are numbered and cut to 500.
# Bug: all were numbered, a long one then over 500 characters, and the ledger refused the decision, so the card waited
# for good. c6, whose every other form makes two the same, has all four numbered, each over 500 characters cut to 500
# (review of #0: the 501-character numbered options were refused and the card waited with no decision), and its
# answer "2. ..." (option 1's old text, freed by the cut) gives it option 2.
t_needsdecideold() {
  local dec=$SRC/../.claude/scripts/decision.sh x c1=c20261201T090000-main-5 c2=c20261201T090500-main-6 c3=c20261201T091000-main-7 c4=c20261201T091500-main-8
  local c5=c20261201T092000-main-9 c6=c20261201T092500-main-10
  setup '[]'; export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl; mkdir -p "$ST"
  x=$(printf 'x%.0s' $(seq 497))
  ndcard "$c1" 5 2026-12-01T09:00:00Z 'Old long?' "${x}500" "${x}9" 'short (Recommended)'
  ndcard "$c2" 6 2026-12-01T09:05:00Z 'Old twins?' "${x}500" "${x}500"
  # c3: its first option (498 characters) reads as its second numbered, "2. " and the same 495 characters (review of
  # this card: the decision was refused, its first option then numbered to 501 characters).
  ndcard "$c3" 7 2026-12-01T09:10:00Z 'Old collide?' "2. ${x:2}" "${x:2}"
  ndcard "$c4" 8 2026-12-01T09:15:00Z 'Old collide twice?' "2. ${x:2}" "${x:2}" keep 'keep (Recommended)'
  ndcard "$c5" 9 2026-12-01T09:20:00Z 'Old collide thrice?' "2. ${x:2}" "${x:2}" "${x:2}" keep
  ndcard "$c6" 10 2026-12-01T09:25:00Z 'Old collide always?' "2. ${x:2}" "${x:2}" "${x:2}" "3. ${x:2}"
  nask
  jq -e --arg a "2. ${x:2}" --arg b "${x:2}" '.[0].options == [$a, $b, "3. " + $b, "keep"] and length == 1' <<<"$(ndrows "$c5")" > /dev/null \
    || fail "$c5, its second option twice and its first that second numbered, has not one decision with only its third numbered: $(ndrows "$c5") $(cat "$T/$CASE/run.out")"
  jq -e --arg a "2. ${x:2}" --arg b "${x:2}" 'length == 1 and (.[0] | .proposedDefault == "4. keep" and .options == [$a, $b, "3. keep", "4. keep"])' <<<"$(ndrows "$c4")" > /dev/null \
    || fail "$c4, its long option reading as its second numbered and two options \"keep\", has not one decision with all four apart: $(ndrows "$c4") $(cat "$T/$CASE/run.out")"
  jq -e --arg a "${x}500" --arg b "${x}9" 'length == 1 and (.[0] | .proposedDefault == "3. short" and .options == [$a, $b, "3. short"])' <<<"$(ndrows "$c1")" > /dev/null \
    || fail "$c1, with options of 500 and 498 characters, has not one decision with them whole: $(ndrows "$c1") $(cat "$T/$CASE/run.out")"
  jq -e --arg a "${x:0:496}…" 'length == 1 and (.[0].options == ["1. " + $a, "2. " + $a])' <<<"$(ndrows "$c2")" > /dev/null \
    || fail "$c2, whose two 500-character options are the same, has not one decision with both numbered and cut to 500: $(ndrows "$c2") $(cat "$T/$CASE/run.out")"
  jq -e --arg b "${x:2}" --arg y "${x:2:493}…" 'length == 1 and (.[0].options == ["1. 2. " + $y, "2. " + $b, "3. " + $b, "4. 3. " + $y])' <<<"$(ndrows "$c6")" > /dev/null \
    || fail "$c6, whose every form but all numbered makes two options the same, has not one decision with all four numbered and cut to 500: $(ndrows "$c6") $(cat "$T/$CASE/run.out")"
  jq -e --arg a "2. ${x:2}" --arg b "${x:2}" 'length == 1 and (.[0].options == [$a, $b])' <<<"$(ndrows "$c3")" > /dev/null \
    || fail "$c3, whose 498-character option reads as its second numbered, has not one decision with both whole and apart: $(ndrows "$c3") $(cat "$T/$CASE/run.out")"
  bash "$dec" answer "ask-$c1" "${x}9" --by owner > /dev/null && bash "$dec" answer "ask-$c3" "${x:2}" --by owner > /dev/null \
    && bash "$dec" answer "ask-$c4" '4. keep' --by owner > /dev/null && bash "$dec" answer "ask-$c5" "3. ${x:2}" --by owner > /dev/null \
    && bash "$dec" answer "ask-$c2" "2. ${x:0:496}…" --by owner > /dev/null && bash "$dec" answer "ask-$c6" "2. ${x:2}" --by owner > /dev/null \
    || fail "the answers to ask-$c1, ask-$c2, ask-$c3, ask-$c4, ask-$c5 and ask-$c6 were not recorded"
  nask
  [ "$(cat "$T/$CASE/cards/$c4.decided" "$T/$CASE/cards/$c5.decided" "$T/$CASE/cards/$c2.decided" 2>&1 | tr '\n' ' ')" = '4 3 2 ' ] \
    || fail "the ledger's answers \"4. keep\", c5's \"3. ...\" and c2's \"2. ...\" did not give $c4 option 4, $c5 option 3 and $c2 option 2: $(cat "$T/$CASE/cards/$c4.decided" "$T/$CASE/cards/$c5.decided" "$T/$CASE/cards/$c2.decided" 2>&1)"
  [ "$(cat "$T/$CASE/cards/$c1.decided" 2>&1)" = 2 ] && [ "$(cat "$T/$CASE/cards/$c3.decided" 2>&1)" = 2 ] && [ "$(cat "$T/$CASE/cards/$c6.decided" 2>&1)" = 2 ] \
    || fail "the ledger's answers of $c1's 498-character option and $c3's and $c6's second option did not give each its option 2: $(cat "$T/$CASE/cards/$c1.decided" "$T/$CASE/cards/$c3.decided" "$T/$CASE/cards/$c6.decided" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: with auto on and no Foreman, a card that asked the owner a decision waited for good, or auto picked an
# answer for it that the owner must give. One run of the loop's job (needsjob(), whose needsauto() runs `auto decide`)
# decides ND7, whose option 2 is recommended: logged under "## Decisions", answered in the ledger, and sent to the card
# with `decide` (its answer file holds 2, then "decision": the answer is not the owner's, so a won't-fix close does not
# say the owner chose it, as it did). ND8, with no recommended option, and n9, whose recommended option the pack's
# auto.reserved holds ("delete"), are each listed once under "## Waiting for the owner", left open, and given no answer;
# a second run of the job lists them no second time.
t_needsdecideauto() {
  local n9=c20261201T101000-main-9 w
  setup '[]'; ndinit
  ndcard "$n9" 9 2026-12-01T10:10:00Z 'Drop the old table?' 'delete it (Recommended)' 'keep it'
  naauto on; najob
  # Bug: a job that did not run needsask again after needsauto left ND7's auto answer for the next pass to send.
  [ "$(cat "$T/$CASE/cards/$ND7.decided" 2>&1)" = $'2\ndecision' ] \
    || fail "one run of the job did not send auto's answer to $ND7, marked not the owner's: $(cat "$T/$CASE/cards/$ND7.decided" 2>&1) $(ndrows "$ND7") $(cat "$T/$CASE/run.out")"
  najob
  w=$(awk '/^## Waiting for the owner$/ { on = 1; next } on' "$AUTOLOG")
  awk '/^## Decisions$/ { on = 1 } /^## Waiting for the owner$/ { on = 0 } on' "$AUTOLOG" | grep -q "^### [0-9][0-9]:[0-9][0-9] ask-$ND7: " \
    && [ "$(ndrows "$ND7" | jq -r 'last.answer')" = '2. people' ] && [ "$(cat "$T/$CASE/cards/$ND7.decided" 2>&1)" = $'2\ndecision' ] \
    || fail "auto did not decide ask-$ND7 with its recommended option, log it and send it to the card: $(ndrows "$ND7") $(cat "$AUTOLOG") $(cat "$T/$CASE/run.out")"
  [ "$(grep -c "^- ask-$ND8: .*(no recommended option)$" <<<"$w")" = 1 ] && [ "$(grep -c "^- ask-$n9: .*(reserved: delete)$" <<<"$w")" = 1 ] \
    && [ "$(grep -c '^- ' <<<"$w")" = 2 ] || fail "ask-$ND8 and ask-$n9 are not each listed once for the owner: $(cat "$AUTOLOG")"
  [ "$(ndrows "$ND8" | jq 'last.answeredAt')" = null ] && [ "$(ndrows "$n9" | jq 'last.answeredAt')" = null ] \
    && [ ! -e "$T/$CASE/cards/$ND8.decided" ] && [ ! -e "$T/$CASE/cards/$n9.decided" ] \
    || fail "auto answered a decision it must leave to the owner: $(ndrows "$ND8") $(ndrows "$n9") $(cat "$T/$CASE/run.out")"
}
