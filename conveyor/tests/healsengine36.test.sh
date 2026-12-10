#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine (36), each by a direct call of the function that had the fault:
# the same-file check (overlap(), lib/pick.sh; ovlrel(), lib/relfix.sh) and the pick after it (pick(), lib/pick.sh),
# a paused pick (pausepick(), lib/relfix.sh) and the now pick (pickrun(), lib/pick.sh). The batch's case of the
# check's reads is t_lanesnoissue (cardlanes.test.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppcards()

# The control record with <jq filter> applied.
h36ctl() { jq -c "$1" "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"; }
# The record of the cards with no GitHub issue: card OVB on the belt (entry eB, on lane <lane> when given), then the
# ready entries <id>=<labels json>, each of kind issue with labels [] and followup with the follow-up label.
h36cards() { # <lane or ""> <id>=<labels json>...
  local l=$1 e; shift
  jq -cn --argjson l "${l:-null}" '{card: "c20261101T000000-p-0", issue: 0, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Split part B", noIssue: "Card", entry: "eB"}
    + if $l == null then {} else {lane: $l} end' >> "$ST/cards.jsonl"
  e=$(printf '%s\n' "$@" | jq -Rcn '[inputs | capture("^(?<id>[^=]+)=(?<l>.*)$")] | to_entries
    | map(.value | {id, card: null, title: "Card \(.id)", body: "Change ovlpick() in conveyor/lib/pick.sh.", label: "Card", labels: (.l | fromjson)}) as $e
    | [range($e | length) as $i | $e[$i] + {time: "2026-11-01T00:00:0\($i + 1)Z"}]')
  mkdir -p "$ST/testactions" && jq -cn --argjson e "$e" '{cards: ([{id: "eB", card: "c20261101T000000-p-0", title: "Split part B", body: "Change ovlpick() in conveyor/lib/pick.sh.", time: "2026-11-01T00:00:00Z", label: "Card"}] + $e)}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue was not written"
}

# Self-heals entry hde0b8191d13b. Bug it catches: the check's call failed while the owner released #8 (held in the
# record the check was given), so ovlrel() set OVLN to 0 and the turn started no card; but the log first said the
# issues "are picked without it". It now says the queue starts no card in this turn.
t_h36ovlfailrel() {
  local ctl
  setup "[$(issue 6 2026-01-01 P1),$(issue 7 2026-01-02 P1),$(issue 8 2026-01-03 P1 | jq -c '.authorAssociation = "NONE" | .author = {login: "o8"}')]" # #8 an outsider's: a release keeps its text
  loop control hold 8 > /dev/null || fail "control hold 8 was refused"
  ctl=$(printf 'CONVEYOR_MAIN=%q CONVEYOR_CARDS=%q bash %q control' "$R" "$T/$CASE/cards" "$SRC/conveyor.sh")
  printf '%s\n' 'cat > /dev/null' "$ctl release 8 > /dev/null || exit 1" 'exit 1' > "$STUB/judge"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 8
    CONVEYOR_OVERLAP_CMD=". \"$STUB/judge\"" overlap "$is" "" "$c" 2; echo "picks: ${OVLN:-none}"'
  grep -qx 'picks: 0' "$T/$CASE/run.out" && grep -q 'the same-file check of #6, #7 failed' "$T/$CASE/run.out" \
    && ! grep -q 'picked without it' "$T/$CASE/run.out" \
    || fail "the check of #6 and #7 failed while #8 was released: the turn did not stop its picks, or the log said they are picked without it (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry he0df6fb03220. Bug it catches: with GitHub's limit for the account used up ($ST/ghlimit), a paused
# pick started the release's notes card cN through pausepick(), which never read the limit. It now takes no card
# until the limit resets; with the limit gone, the same pick takes cN (so the fixture does let it through).
t_h36pauselimit() {
  local cN=c20261130T035131-r-0
  setup '[]'
  printf '%s\n' "$cN 2026-11-30T03:51:31Z" | ppcards
  mkdir -p "$T/$CASE/cards/release" && jq -cn --arg n "$cN" '{kind: "release", step: "release-prep", version: "1.1.0", ended: "2026-11-30T03:51:31Z", state: "waiting", restarted: null, notes: {card: $n, then: "prep", mode: null, machine: null}}' > "$T/$CASE/cards/release/run.json" \
    && loop control pause > /dev/null || fail "the release record or control pause was refused"
  jq -cn '{until: (now + 3600 | todate)}' > "$ST/ghlimit" || fail "ghlimit could not be written"
  fx_in 'echo "limit: [$(pick "" "" "")]"; rm -f "$GHLIMIT"; echo "reset: [$(pick "" "" "")]"'
  grep -qx 'limit: \[\]' "$T/$CASE/run.out" && grep -q "^reset: \[c" "$T/$CASE/run.out" \
    && [ "$(jq -s '[.[] | select(.step == "picked")] | length' "$ST/cards.jsonl")" = 1 ] \
    || fail "paused, with GitHub's limit used up, the pick took the notes card $cN, or took none once the limit was gone (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry he2bb40c7a188. Bug it catches: below the cap, the now pick (`control now 7`) skipped the main-red
# fix card (redpick()), so #7 took the free slot ahead of the fix, which the order of the picks puts first
# (conveyor/README.md, `now`). The now pick below the cap now takes the fix card.
t_h36nowred() {
  setup "[$(issue 7 2026-01-01)]"
  loop control now 7 > /dev/null || fail "control now 7 was refused"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "a.test: one", file: "a.test", by: "c1", files: [], last: ""}], card: null}]}' > "$ST/mainred.json" \
    || fail "the main-red record was not written"
  fx_in 'cd "$R" && NOWONLY=1 pick "" "" "$(asked)" "$(ctl)"'
  [ "$(jq -sc '[.[] | select(.step == "picked") | {issue, red: (.mainRed != null)}]' "$ST/cards.jsonl")" = '[{"issue":0,"red":true}]' ] \
    || fail "the now pick below the cap, main red, did not take the fix card ahead of #7 (exit $RC): $(jq -sc '[.[] | select(.step == "picked")]' "$ST/cards.jsonl"): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h16b88619d610. Bug it catches: the cap went from 2 to 1 between the turn's same-file check and its
# pick, with Card 1's lane for issues and no card on the belt. A slot was still free (pickcap()), but the lanes' key
# (lanekey(), lib/cardlanes.sh) held the cap, so the pick said the lanes changed and took nothing. #7 is picked now.
t_h36lanecaplow() {
  setup "[$(issue 7 2026-01-01)]"
  h36ctl '.cap = 2 | .lanes = [["issue"], []]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 8
    locked control cap 1 > /dev/null || exit 7
    LANESHELD="[]" LANESEEN=$(lanekey "$c") TURNBUILDING=0 pick "" "" "$is" "$c"'
  [ "$(jq -s '[.[] | select(.step == "picked" and .issue == 7)] | length' "$ST/cards.jsonl")" = 1 ] \
    || fail "the cap lowered from 2 to 1 after the check, a slot free, held the pick of #7 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h973df3690490. Bug it catches: with one free lane for issues and one for review follow-ups, the check
# sent the first two cards whose kind some free lane takes, A1 and A2 (kind issue), and not follow-up F, though A1
# takes the issue lane and F the follow-up lane: F then started unjudged beside OVB. The check now sends A1 and F.
t_h36ovllanes() {
  setup '[]'
  h36ctl '.cap = 3 | .lanes = [["issue"], ["followup"], []]'
  h36cards 3 'A1=[]' 'A2=[]' 'F=["conveyor-followup"]'
  printf '%s\n' 'cat > "$STUB/asked"' 'echo NONE' > "$STUB/judge"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && [ "$FOLLOWUP" = conveyor-followup ] || exit 7
    CONVEYOR_OVERLAP_CMD=". \"$STUB/judge\"" LANESHELD="[3]" overlap "[]" "" "$(ctl)" 2'
  grep -q '^A1 ' "$STUB/asked" && grep -q '^F ' "$STUB/asked" && ! grep -q '^A2 ' "$STUB/asked" \
    || fail "with an issue lane and a follow-up lane free, the check did not send A1 and F alone (exit $RC): $(cat "$STUB/asked" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h465cf3059e6b. Bug it catches: the order pins #11, card cS, then #12; the check judged #11 and #12
# (cS, after #11, is not sent) and gave #11 `Depends on: #10`. The pick's first ready issue was then #12, so cS, placed
# before it, started unjudged. The turn now starts only the cards the check judged: it takes #12.
t_h36ovlpinned() {
  local S=c20261101T000100-p-0 # cS
  setup "[$(issue 10 2025-12-31 P1),$(issue 11 2026-01-01 P1),$(issue 12 2026-01-02 P1)]" # #10 open: its card is on the belt
  echo '{"card":"c1-10","issue":10,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  # cS's entry id has a card id's shape (CARDIDRE, lib/control.sh), as the order names only such an id.
  mkdir -p "$ST/testactions" && jq -cn --arg s "$S" '{cards: [{id: $s, card: null, title: "Card S", body: "Change ovlpick() in conveyor/lib/pick.sh.", time: "2026-11-01T00:00:00Z", label: "Card"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue was not written"
  h36ctl ".order = [11, \"$S\", 12]"
  printf '%s\n' 'cat > "$STUB/asked"' "echo '#11 DEPENDS #10: conveyor/lib/pick.sh'" > "$STUB/judge"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 8
    CONVEYOR_OVERLAP_CMD=". \"$STUB/judge\"" overlap "$is" "" "$c" 2
    JUDGED=$OVLQ pick "" "" "$OVL" "$c"'
  grep -q '^#11 ' "$STUB/asked" && grep -q '^#12 ' "$STUB/asked" && ! grep -q "^$S " "$STUB/asked" \
    || fail "the check did not judge #11 and #12 alone (exit $RC): $(cat "$STUB/asked" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$(jq -sc '[.[] | select(.step == "picked" and .card != "c1-10") | .issue]' "$ST/cards.jsonl")" = '[12]' ] \
    || fail "#11 got Depends on: #10: the pick did not take #12 (it started cS, never judged?) (exit $RC): $(jq -sc '[.[] | select(.step == "picked")]' "$ST/cards.jsonl"): $(cat "$T/$CASE/run.out")"
}
