#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card files its follow-ups after it lands (landfile(), lib/cardland.sh), not before land().
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
# shellcheck disable=SC2154 # p is set by drypicks() in helpers/deps.sh
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"

# The line numbers of card #7's <step> lines in the record, one a line.
fuat() { jq -r 'select(.issue == 7) | .step' "$ST/cards.jsonl" | grep -nx "$1" | cut -d: -f1; }

# #2745 D1: another card lands while the card files its follow-up. Bug it catches: the card filed before land(), so
# that landing refused it as STALE; it withdrew the follow-up, was fitted again and filed it again. Card #7's first
# review is a NO-GO of one new P3, its last review (loopstop(): new-p2), so it lands with that one finding to file; the
# judge is off. The gh stub's issue create commits to main, as a second card's landing moves it, at the point the old
# order filed.
t_fulandmoved() {
  judging "[$(issue 7 2026-01-01 P1)]" off
  printf '%s\n' '[P3] a.txt:1 the name says count but holds a sum. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'echo two >> a.txt' > "$STUB/build"
  echo 'rm -f "$STUB/create-cmd"; echo other > "$R/other.txt" && git -C "$R" add other.txt && git -C "$R" commit -qm "card 8 lands (#8)"' > "$STUB/create-cmd"
  # The order of the landing and the filing is card()'s own (cardland(), then landfile()), which no function makes alone.
  rulecard 7
  [ "$(jq -r 'select(.issue == 7) | .step' "$ST/cards.jsonl" | grep -cx landed)" = 1 ] && [ "$(fuat filed | wc -l)" -eq 1 ] \
    && [ "$(wc -l < "$STUB/filed")" -eq 1 ] && [ ! -e "$STUB/closed" ] && [ "$(st 'select(.step == "filed") | .followups | tojson')" = '[100101]' ] \
    && [ "$(fuat filed)" -gt "$(fuat landed)" ] && [ "$(st 'select(.step == "landed") | has("followups")')" = false ] \
    && [ "$(st 'select(.step == "landed") | .leftover')" = true ] && git -C "$R" show main:a.txt | grep -qx two && git -C "$R" show main:other.txt | grep -qx other \
    || fail "card #7 (one P3 to file) with a commit to main at its issue create was not landed once, then filed once with its one follow-up never closed: steps $(st 'select(.issue == 7) | .step' | tr '\n' ' '); filed $(cat "$STUB/filed" 2>&1); closed $(cat "$STUB/closed" 2>&1)"
}

# The card line <step> of card c0-<issue>, with <more json> added.
fuline() { # <issue> <step> [more json]
  jq -cn --argjson n "$1" --arg s "$2" --argjson m "${3:-"{}"}" '{card: "c0-\($n)", issue: $n, step: $s, time: "2026-11-01T00:00:00Z",
    tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $m'
}

# A last NO-GO below the depth cap with only an UNPROVEN line has nothing to file, so it blocks before land() (fileable(),
# lib/followups.sh). Bug it catches: the filing moved after the landing, so that card reached main before followups()
# refused its review.
t_fulandnofile() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo two >> a.txt' b.txt base
  printf '%s\n' 'UNPROVEN: b.txt may be read before it is written' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'releasewait() { :; }; landwait() { :; }
    c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") last=1 isfu="" res=NO-GO merged="" earlier="" br="" mates=(); cardland'
  [ "$(st 'select(.issue == 7 and .step == "blocked") | .reason')" = 'the last review said NO-GO and named no finding to file: UNPROVEN: b.txt may be read before it is written' ] \
    && [ -z "$(st 'select(.issue == 7 and .step == "landed")')" ] && ! git -C "$R" show main:a.txt | grep -qx two && [ ! -e "$STUB/filed" ] \
    || fail "a last NO-GO below the depth cap with only an UNPROVEN line was not blocked before it landed (exit $RC): $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
}

# With followupissues off, the follow-ups of a landed card of #7 are cards with no GitHub issue, whose Depends on:
# line names the parent that has landed: followups() starts each held and releases them once all are filed. The pick
# (testpick(), the real one, under the lock) runs while the second of two cards is filed (FUMAX 1), and that filing
# fails. Bug it catches: the first card was unheld, so that pick took it, and the failure's withdrawal (tcdrop()) left
# the picked card on the belt. A second filing that does not fail leaves both cards released, and the pick takes one.
t_fulandheld() {
  setup "[$(issue 7 2026-01-01)]"; loop control rules followupissues=off > /dev/null || fail "control rules followupissues=off was refused"
  # The parent's card id has the form a Depends on: line takes (the pick reads c0-7 as no card id), and its landed line
  # names main's commit: one main does not hold is no landing to a pick (offmain(), lib/lane.sh).
  local pc=c20261101T000000-main-7
  mkdir -p "$ST"; { fuline 7 picked '{"title": "seven"}'; fuline 7 landed "{\"sha\": \"$(git -C "$R" rev-parse HEAD)\", \"product\": false, \"leftover\": true}"; } \
    | jq -c --arg c "$pc" '.card = $c' > "$ST/cards.jsonl"
  printf '%s\n' '[P1] a.txt:1 the sum skips the last row. Proof: a.txt:1' '[P1] a.txt:2 the count is off by one. Proof: a.txt:2' 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'eval "$(declare -f tcadd | sed "1s/^tcadd/tcadd0/")"
    tcadd() { [ ! -e "$STUB/one" ] || { locked testpick "[]" > "$STUB/midpick" 2>&1; return 1; }; touch "$STUB/one"; tcadd0 "$@" | tee "$STUB/first"; }
    FUMAX=1; followups '"$pc"' "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" != 0 ] && [ -s "$STUB/first" ] && [ -e "$STUB/midpick" ] && [ ! -s "$STUB/midpick" ] && [ "$(jq -c '.cards' "$ST/testactions/cards.json")" = '[]' ] \
    && [ -z "$(st 'select(.step == "picked" and .issue != 7)')" ] \
    || fail "a pick while the second follow-up card of $pc was filed took the first ($(cat "$STUB/first" 2>&1)), or the failed filing left a card (exit $RC): $(cat "$T/$CASE/run.out") pick: $(cat "$STUB/midpick" 2>&1) cards: $(cat "$ST/testactions/cards.json" 2>&1)"
  fx_in 'FUMAX=1; followups '"$pc"' "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" > /dev/null && locked testpick "[]"'
  [ "$RC" = 0 ] && [ "$(jq -c '.cards | map(.held)' "$ST/testactions/cards.json")" = '[null,null]' ] \
    && [ "$(cat "$T/$CASE/run.out")" = "$(jq -r '.cards[0].id' "$ST/testactions/cards.json") 0 false" ] \
    || fail "the follow-up cards of $pc, all filed, were not released, or the pick did not take one (exit $RC): $(cat "$T/$CASE/run.out") cards: $(cat "$ST/testactions/cards.json" 2>&1)"
}

# #2745 D3: the Board's rows (rows(): pylib/rowsview.py, as jq/rows.jq) give a landed card the follow-ups of its filed
# line after its landed line, and a landed line written before that order keeps its own. Card c0-5's filed line is
# read in a second call, on the state the first kept, as the snapshot reads new lines. Bug it catches: the row of a
# card that filed after it landed had no follow-ups, so the Board's landed card showed none.
t_fulandrows() {
  setup '[]'; mkdir -p "$ST"
  { fuline 5 picked '{"title": "five"}'; fuline 5 landed '{"sha": "abc", "product": false, "leftover": true}'
    fuline 6 picked '{"title": "six"}'; fuline 6 filed '{"followups": [8]}'; fuline 6 landed '{"sha": "def", "product": false, "leftover": true, "followups": [9]}'; } > "$ST/cards.jsonl"
  fuline 5 filed '{"followups": [100101]}' > "$T/$CASE/rest"
  fx_in 'rows "$READ" /dev/null | jq -c ".[][1]" > "$T/$CASE/states" && rows "$T/$CASE/rest" "$T/$CASE/states" | jq -c ".[][0] | [.card, .x.followups]"
    cat "$T/$CASE/rest" >> "$ST/cards.jsonl"; rows | jq -c "map([.card, .x.followups])"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["c0-5",[100101]]
[["c0-5",[100101]],["c0-6",[9]]]' ] \
    || fail "the rows of card c0-5 (landed, then filed [100101]) and c0-6 (filed [8], then landed with [9]) do not give each the follow-ups that stand (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The commits the persisted-contract check reads as reviewed (contractlanded(), lib/contract.sh, as the push's
# conveyor_reviewed() reads them): a landing with no leftover (c0-1), one whose landed line names its follow-ups (c0-2,
# written before they were filed after the landing), and one whose filed line after it names them (c0-3); not one
# whose only filed line came before it (c0-4: withdrawn when that landing did not land), whose filed line names none
# (c0-5), or whose filed line is another card's (c0-6). Bug it catches: a NO-GO landing filed after it landed read as
# unreviewed, so the check ran on it again with each later card.
t_fulandcontract() {
  setup '[]'; mkdir -p "$ST"
  { fuline 1 landed '{"sha": "s1", "product": false}'; fuline 2 landed '{"sha": "s2", "product": false, "leftover": true, "followups": [9]}'
    fuline 3 landed '{"sha": "s3", "product": false, "leftover": true}'; fuline 3 filed '{"followups": [10]}'
    fuline 4 filed '{"followups": [11]}'; fuline 4 landed '{"sha": "s4", "product": false, "leftover": true}'
    fuline 5 landed '{"sha": "s5", "product": false, "leftover": true}'; fuline 5 filed '{"followups": []}'
    fuline 6 landed '{"sha": "s6", "product": false, "leftover": true}'; fuline 7 filed '{"followups": [12]}'; } > "$ST/cards.jsonl"
  fx_in 'contractlanded "$ST/cards.jsonl" | tr "\n" " "'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 's1 s2 s3 ' ] \
    || fail "contractlanded of landings c0-1 to c0-6 did not name s1, s2 and s3 alone (exit $RC): $(cat "$T/$CASE/run.out")"
}

# #2745 D3: a follow-up issue is picked once its parent card has landed, read from the parent's filed line after its
# landed line (jq/upnext.jq for the pick, pylib/snapshot/upnext.py for the Board's queue). #100100 is on a filed line
# before that landed line: an older engine filed it before land(), and withdrew it when that landing was refused; the
# open issues read can be older than its close. Bugs it catches: only a landed line's own followups made a follow-up
# ready, so one filed after the landing was never picked; any filed line of a landed card did, so the withdrawn
# #100100 was picked.
t_fulandready() {
  fu() { issue "$1" 2026-01-01 conveyor-followup P1 | jq -c '.body = "Follow-up to #50 (Conveyor card c0-50): a finding\nFollow-up depth: 1"'; }
  setup "[$(fu 100100), $(fu 100101)]"
  mkdir -p "$ST"; { fuline 50 picked '{"title": "fifty"}'; fuline 50 filed '{"followups": [100100]}'; fuline 50 landed '{"sha": "abc", "product": false, "leftover": true}'; } > "$ST/cards.jsonl"
  [ -z "$(loop pick --dry --issues "$STUB/issues.json" --state "$ST")" ] || fail "#100100, filed before card c0-50's landing, or #100101, not filed yet, was picked"
  fuline 50 filed '{"followups": [100101]}' >> "$ST/cards.jsonl"
  [ "$(loop snapshot --fresh | jq -c '.queue.order | map(.issue)')" = '[100101]' ] \
    || fail "the Board's queue does not have #100101 alone once card c0-50 landed, then filed it: $(loop snapshot --fresh | jq -c .queue)"
  drypicks; [ "$p" = '100101 ' ] || fail "#100101 alone was not picked once card c0-50 landed, then filed it: $p"
}
