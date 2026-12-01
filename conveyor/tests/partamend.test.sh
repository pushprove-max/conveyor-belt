#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1960): `conveyor.sh part <card id> amend --done-when <file>` (partamend(), lib/partwait.sh) replaces
# the Done-when items of a split part that is blocked, shut or not picked yet, keeps the old items and the time on an
# amend line of the card records, and the part's next card is built against the new items; a part in flight or landed
# is refused, naming its state, and nothing changes. A part whose entry is lost is put back with the newest amend's
# items (partrestore()). The helpers slices, big, SPLIT2 (slices.test.sh) and pwpick (partwait.test.sh) are shared:
# helpers/slices.sh and helpers/partwait.sh, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/partwait.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# The helpers are named pam*: every case file is sourced into one shell.
# Issue #7 (three Done-when items) split by the real split check (splitcheck(), rule On, rules.splitissues false) into
# the part cards PAMA ("part one", Done when "one done") and PAMB (after it), with the split line on card c1-7; then
# one turn's pick takes A. PAMTA is the record of the cards with no GitHub issue. [<split answer>]: the judge's split in
# place of SPLIT2; its first slice's first Done-when item is checked in A's body.
pamsetup() {
  local sp=${1:-$SPLIT2}
  slices on "$sp" "[$(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record could not be set"
  fx_in 'splitcheck c1-7 7'
  PAMTA=$ST/testactions/cards.json
  PAMA=$(jq -r '.cards[0].id' "$PAMTA" 2>/dev/null); PAMB=$(jq -r '.cards[1].id' "$PAMTA" 2>/dev/null)
  [ "$RC" = 1 ] && [ -n "$(st 'select(.card == "c1-7" and .step == "split") | .card')" ] && grep -qxF -- "- $(jq -r '.slices[0].doneWhen[0]' <<<"$sp")" <<<"$(jq -r '.cards[0].body' "$PAMTA")" \
    || fail "splitcheck c1-7 7 did not split #7 into part cards (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$PAMTA" 2>&1)"
  pwpick; [ "$(cat "$T/$CASE/run.out")" = "pick: $PAMA 0 false" ] || fail "part A was not picked first, as its id: $(cat "$T/$CASE/run.out")"
}
pamblock() { # A blocked, as a card ends blocked
  pwline "$PAMA" blocked '{"result": "failed", "reason": "the Done-when needs scores that were never recorded"}'
}
pamamend() { # <card> <file text>: the amend, its output in run.out and its exit in RC
  printf '%s' "$2" > "$STUB/dw"
  loop part "$1" amend --done-when "$STUB/dw" > "$T/$CASE/run.out" 2>&1; RC=$?
}
pamsum() { md5sum "$PAMTA" "$ST/cards.jsonl" | cut -d' ' -f1 | tr '\n' ' '; } # the two records, to show nothing changed
pambody() { jq -r --arg e "$1" '.cards[] | select(.id == $e) | .body' "$PAMTA"; } # <entry id>

# D1, D3. Bug it catches: a blocked part could only be retried with the Done-when its split saved, so the owner's new
# way to check it never reached the part. #7 is split, A blocks, A is amended to two new items and retried fresh; the
# next pick's card of A has a stand-in issue (cardissueof(), the issue card() builds the prompt from) with the new
# items, the amend's note, and not the old item. The amend line on split card c1-7 keeps the old item, the new ones
# and the time. B, never picked, is amended too, and its line names no card. A's Done-when, "first", repeats the
# umbrella item D1 it covers: the old text must not stay under the heading of the umbrella items it covers either,
# which keeps `- D1` and `- D2` with no text.
t_pamfresh() {
  local c i at out
  pamsetup "${SPLIT2/\"one done\"/\"first\"}"; pamblock
  pamamend "$PAMA" $'- scores match the new check\n\n- the check is in the docs\n'
  [ "$RC" = 0 ] || fail "part $PAMA amend --done-when (- scores match the new check, - the check is in the docs) of blocked A was refused (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.step == \"amend\") | [.card, .issue, .amend.entry, .amend.card, .amend.old, .amend.new] | @json")" \
    = "$(jq -cn --arg a "$PAMA" '["c1-7", 7, $a, $a, ["first"], ["scores match the new check", "the check is in the docs"]]')" ] \
    || fail "part $PAMA amend did not keep the old Done-when and the new one on an amend line of split card c1-7: $(st 'select(.step == "amend")')"
  recok "$ST/cards.jsonl" "part $PAMA amend"
  at=$(st 'select(.step == "amend") | .time')
  out=$(loop retry "$PAMA" --fresh 2>&1) || fail "retry $PAMA --fresh after the amend failed: $out"
  pwpick; c=$(jq -r --arg a "$PAMA" '.cards[] | select(.id == $a) | .card' "$PAMTA")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $c 0 false" ] || fail "after retry $PAMA --fresh, the next turn did not pick A: $(cat "$T/$CASE/run.out")"
  fx_in "cardissueof $c 0 '' '' | jq -r .body"; i=$(cat "$T/$CASE/run.out")
  grep -qxF -- '- scores match the new check' <<<"$i" && grep -qxF -- '- the check is in the docs' <<<"$i" && ! grep -qF -- 'first' <<<"$i" \
    && [ "$(grep -A2 -xF '## The Done-when items of #7 this slice covers' <<<"$i")" = $'## The Done-when items of #7 this slice covers\n- D1\n- D2' ] \
    && grep -qxF "Scope: the Done when section below is the amend of $at, in place of the split's items; the amend line of card c1-7 in the card records keeps the items it replaced." <<<"$i" \
    || fail "the issue of card $c, A's next card after part $PAMA amend and retry --fresh, does not hold the new Done-when and its amend of $at, or still holds the old one: $i"
  pamamend "$PAMB" $'- b is done\n'
  [ "$RC" = 0 ] && [ "$(st "select(.step == \"amend\" and .amend.entry == \"$PAMB\") | [.amend.card, .amend.old, .amend.new] | @json")" = '[null,["two done"],["b is done"]]' ] \
    && grep -qxF -- '- b is done' <<<"$(pambody "$PAMB")" || fail "part $PAMB amend --done-when (- b is done) of B, never picked, was refused or not kept (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.step == "amend")')"
}
# D2. Bug it catches: an amend of a part whose card builds or landed would change the text a running card or a landed
# change is checked against. Each is refused, naming the state, and neither record changes. So is an amend of a card
# that is no part, and of a part whose body has no Done when section.
t_pamrefused() {
  local s
  pamsetup; s=$(pamsum)
  pamamend "$PAMA" $'- new\n'
  [ "$RC" = 2 ] && grep -qF "card $PAMA is in flight (its last step is picked)" "$T/$CASE/run.out" && [ "$(pamsum)" = "$s" ] \
    || fail "part $PAMA amend --done-when (- new) of A in flight was not refused naming its state, or changed a record (exit $RC): $(cat "$T/$CASE/run.out")"
  pwline "$PAMA" landed '{"sha": "abc", "product": false}'; s=$(pamsum)
  pamamend "$PAMA" $'- new\n'
  [ "$RC" = 2 ] && grep -qF "card $PAMA has landed" "$T/$CASE/run.out" && [ "$(pamsum)" = "$s" ] \
    || fail "part $PAMA amend --done-when (- new) of A landed was not refused naming its state, or changed a record (exit $RC): $(cat "$T/$CASE/run.out")"
  pamamend c20261101T000009-main-0 $'- new\n'
  [ "$RC" = 2 ] && grep -qF 'is in no entry' "$T/$CASE/run.out" && [ "$(pamsum)" = "$s" ] \
    || fail "part c20261101T000009-main-0 amend, a card of no entry, was not refused (exit $RC): $(cat "$T/$CASE/run.out")"
  # A line under the umbrella items B covers that is no `- D<n>` item: the amend would rewrite text it cannot read.
  jq --arg b "$PAMB" '.cards |= map(if .id == $b then .body |= sub("- D3: third"; "- D3: third\nprose") else . end)' "$PAMTA" > "$STUB/ta" && mv "$STUB/ta" "$PAMTA"; s=$(pamsum)
  pamamend "$PAMB" $'- new\n'
  [ "$RC" = 2 ] && grep -qF 'under the umbrella items it covers, which is no `- D<n>` item: prose' "$T/$CASE/run.out" && [ "$(pamsum)" = "$s" ] \
    || fail "part $PAMB amend of B with a prose line under its covered umbrella items was not refused naming the line (exit $RC): $(cat "$T/$CASE/run.out")"
  jq --arg b "$PAMB" '.cards |= map(if .id == $b then .body = "Do b, with no Done when section." else . end)' "$PAMTA" > "$STUB/ta" && mv "$STUB/ta" "$PAMTA"; s=$(pamsum)
  pamamend "$PAMB" $'- new\n'
  [ "$RC" = 2 ] && grep -qF 'has 0 lines `## Done when` in its body' "$T/$CASE/run.out" && [ "$(pamsum)" = "$s" ] \
    || fail "part $PAMB amend of B whose body has no Done when section was not refused naming it (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Odd files. Bug it catches: a file not read whole as items (a missing one, an empty one, prose, a CRLF line, too many
# or too long items) would give the part a Done-when no one wrote. Each is refused by its line, nothing changed.
t_pamfile() {
  local s f want long
  pamsetup; pamblock; s=$(pamsum)
  loop part "$PAMA" amend --done-when "$STUB/none" > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qF 'could not be read' "$T/$CASE/run.out" && [ "$(pamsum)" = "$s" ] || fail "part $PAMA amend --done-when of a missing file was not refused (exit $RC): $(cat "$T/$CASE/run.out")"
  long=$(printf -- '- %01001d' 0)
  for f in '' $'\n  \n' $'- one\nprose line\n' $'- one\r\n' "$(printf -- '- i\n%.0s' {1..31})" "$long" '-no space'; do
    case $f in '' | $'\n  \n') want='holds no Done-when item' ;; *prose*) want='line 2 is not one Done-when item' ;; *$'\r'*) want='line 1 is not one Done-when item' ;;
      "$long" | '-no space') want='line 1 is not one Done-when item' ;; *) want='holds 31 Done-when items, more than 30' ;; esac
    pamamend "$PAMA" "$f"
    [ "$RC" = 2 ] && grep -qF "$want" "$T/$CASE/run.out" && [ "$(pamsum)" = "$s" ] \
      || fail "part $PAMA amend --done-when of a file of $(printf '%q' "${f:0:80}") was not refused with '$want', or changed a record (exit $RC): $(cat "$T/$CASE/run.out")"
  done
}
# Bug it catches: a part amended, then lost from the record (a shut of it once given back takes its entry off), came
# back from its split line with the split's Done-when (partrestore()), also once the archive run moved split card
# c1-7's lines to the ended list (ENDSEL keeps its amend lines there). A second amend replaces the first one's note and
# keeps the first one's items as old; the entry put back has the newest items and one note.
t_pamrestore() {
  local b out
  pamsetup; pamblock
  pamamend "$PAMA" $'- first new\n'; [ "$RC" = 0 ] || fail "the first amend of $PAMA was refused: $(cat "$T/$CASE/run.out")"
  pamamend "$PAMA" $'- second new\n'; [ "$RC" = 0 ] || fail "the second amend of $PAMA was refused: $(cat "$T/$CASE/run.out")"
  b=$(pambody "$PAMA")
  [ "$(grep -c '^Scope: ' <<<"$b")" = 1 ] && grep -qxF -- '- second new' <<<"$b" && ! grep -qxF -- '- first new' <<<"$b" \
    && [ "$(st 'select(.step == "amend") | .amend.old | @json' | tail -n 1)" = '["first new"]' ] \
    || fail "part $PAMA amend --done-when (- second new) after (- first new) did not replace the items and the note, or kept the wrong old items: $b $(st 'select(.step == "amend")')"
  loop retry "$PAMA" > /dev/null 2>&1 || fail "retry $PAMA failed"
  # The state a shut of the given-back part leaves (its entry off the record): shut refuses that while #7 is open.
  jq --arg a "$PAMA" '.cards |= map(select(.id != $a))' "$PAMTA" > "$STUB/ta" && mv "$STUB/ta" "$PAMTA"
  mkdir -p "$ST/archive"
  fx_in 'jq -cR "fromjson? | objects | select($ENDSEL)" "$ST/cards.jsonl" > "$ST/archive/ended.jsonl" && : > "$ST/cards.jsonl"'
  [ "$RC" = 0 ] && grep -qF '"step":"amend"' "$ST/archive/ended.jsonl" || fail "the archive move did not keep the amend lines in the ended list (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(loop retry "$PAMA" 2>&1) || fail "retry $PAMA of the lost entry failed: $out"
  b=$(pambody "$PAMA")
  grep -qxF -- '- second new' <<<"$b" && ! grep -qxF -- '- one done' <<<"$b" && [ "$(grep -c '^Scope: ' <<<"$b")" = 1 ] \
    || fail "retry $PAMA put the lost entry back without the newest amend's items, from the ended list: $b"
}
