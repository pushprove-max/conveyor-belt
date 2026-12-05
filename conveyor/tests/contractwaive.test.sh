#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the owner's waiver of the persisted-contract check for one card (contractwaived(), lib/contract.sh): a
# `conveyor.sh decide <card> "WAIVE-CONTRACT: <why>"` lets the issue's next card land past the landing gate's check
# (contractgate()) and the check of the commit it lands on (landone(), lib/claim.sh), and the push's check
# (adversarial-review-gate.sh --contract-range) does not refuse the commit it landed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/contract.sh"

# A change to the writer saveWidget's control flow alone (a loop that stops sooner): no stored shape changes, but the
# check reads the writer's names, not its shapes, and refuses it.
CWFLOW='printf "%s\n" "export function readWidget(id) {" "  return id;" "}" "export function saveWidget(id) {" "  for (let i = 0; i < 5; i++) { if (i === 4) break; }" "  return id;" "}" > src/repositories/widget-repository.ts'
# A change that adds a stored field to the writer, saveWidgetOwner, with no test.
CWSHAPE='printf "%s\n" "export function saveWidgetOwner(id, owner) {" "  return { id, owner };" "}" >> src/repositories/widget-repository.ts'

# #2887, Done-when 1. Bug it catches: the owner could not let one card past the check, so a change to a writer's control
# flow alone could not land: the gate, then the check of the landing commit, refused it again. The card blocks after its
# fix session; the owner's `conveyor.sh decide` puts the waiver in the issue's body, `retry 7` gives the card back, and
# the next card lands with no fix session, its landed line keeping the reason and the mark. The waiver's time is after
# the first card's pick (that card ran its sessions before it blocked) and at or before the second card's.
t_contractwaivedecide() {
  local c1 out
  contractcard "$CWFLOW"
  c1=$(st 'select(.step == "blocked") | .card')
  [[ $(st 'select(.step == "blocked") | .reason') == 'contract: the persisted-contract check still refuses the change after its fix session'* ]] \
    || fail "with no waiver, the change ($CWFLOW) was not blocked by the check, so this case proves nothing: $(st 'select(.step | IN("blocked", "landed")) | "\(.step) \(.reason)"')"
  # stub: GitHub keeps the body that decide's `gh issue edit --body-file` writes, which the shared stub leaves out
  printf '%s\n' '[ "$4" = --body-file ] || exit 1; b=$(cat -- "$5"; echo x); jq -c --argjson n "$3" --arg b "${b%x}" '"'"'map(if .number == $n then .body = $b else . end)'"'"' "$STUB/issues.json" > "$STUB/issues.new" && mv -f "$STUB/issues.new" "$STUB/issues.json"' > "$STUB/edit-cmd"
  out=$(loop decide "$c1" 'WAIVE-CONTRACT: the loop stops sooner; no stored shape changes' 2>&1) \
    || fail "decide $c1 with the waiver failed: $out"
  out=$(loop retry 7 2>&1) || fail "retry 7 after the waiver did not give the card back: $out"
  rm -f "$STUB/fixbrief"
  rulecard 7 # the issue's next card, picked after the waiver
  grep -qF 'the persisted-contract check refuses its change, and' "$T/$CASE/run.out" && [ ! -e "$STUB/fixbrief" ] \
    && [ "$(st 'select(.step == "landed") | "\(.contractWaived) | \(.reason)"')" = 'the loop stops sooner; no stored shape changes | the owner waived the persisted-contract check: the loop stops sooner; no stored shape changes' ] \
    && grep -q 'i === 4' "$R/src/repositories/widget-repository.ts" \
    || fail "after decide $c1 with the waiver and retry 7, the change ($CWFLOW) did not land past the check with its reason, or got a fix session: $(st 'select(.step | IN("picked", "blocked", "landed")) | "\(.card) \(.time) \(.step) \(.reason)"'); $(grep -F 'persisted-contract check refuses its change' "$T/$CASE/run.out")"
}

# #2887, Done-when 2. Bug it catches: a gate that reads any owner decision, or the waiver's words anywhere in an issue, as
# a waiver lets a change to a stored shape land with no reader test (t_contractlandrefused, contractgate.test.sh, shows
# such a card refused). Read here: a decision in words ("Let it through") and the words in the body waive nothing; the
# newest waiver counts, so a valid one after a bare one waives (bug: the bare one blocked the card for good), and a bare
# one after a valid one blocks, naming its line; the waiver holds for the one card picked after it, not the card
# before it nor a third card picked after a second (bug: a `retry --fresh` landed a new change on the old waiver). For
# a card with no GitHub issue, the cards it was given back from (its record's was, of the cards with no issue or of
# main-red fix cards) count as picked too (bug: `retry <card> --fresh` gives a new card id, and its new patch landed on
# the waiver recorded for the card before it); a record that does not read refuses.
t_contractwaiveread() {
  setup '[]'
  jq -cn '{card: "c1-7", t: "2026-11-30T00:00:00Z"}, {card: "c2-7", t: "2026-12-01T00:00:10Z"}
    | {card, issue: 7, step: "picked", time: .t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'i() { jq -cn --argjson n "$1" --arg b "$2" "{number: \$n, body: \$b}"; }
    p() { jq -cn --arg c "$1" --argjson n "$2" "{card: \$c, issue: \$n, step: \"picked\", time: \"2026-12-01T00:00:20Z\", tokens: {claude: 0, codex: 0}, result: \"ok\", sha: \"\", reason: \"\"}" >> "$ST/cards.jsonl"; }
    issuedecide 7 2026-12-01T00:00:00Z "Let it through"; contractwaived c2-7 7 "$(i 7 "A WAIVE-CONTRACT: decision lets it through.")"; echo "words rc=$?"
    issuedecide 7 2026-12-01T00:00:01Z "WAIVE-CONTRACT:"; contractwaived c2-7 7 "$(i 7 body)"; echo "bare rc=$?"
    issuedecide 7 2026-12-01T00:00:02Z "WAIVE-CONTRACT: kept by decide"; contractwaived c2-7 7 "$(i 7 body)"; echo "valid after bare rc=$?"
    contractwaived c1-7 7 "$(i 7 body)"; echo "card before rc=$?"
    p c3-7 7; contractwaived c3-7 7 "$(i 7 body)"; echo "third card rc=$?"
    b=$(jq -rn --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg n "$DECIDECARD" "$DECIDESEC$DECIDEJQ\"body\" | decided(\$h; \$n; \"2026-12-01T00:00:00Z\"; \"WAIVE-CONTRACT: in the body\")")
    p c5-0 0; contractwaived c5-0 0 "$(i 0 "$b")"; echo "body rc=$?"
    mkdir -p "${TACARDS%/*}"; jq -cn "{cards: [{id: \"e5\", card: \"c6-0\", was: [\"c5-0\"]}]}" > "$TACARDS"
    # as retry() does: the waived card c5-0 lines go to the retried records (a check that stops reading them waives c6-0)
    moveout ".card == \$c" --arg c c5-0; echo "c5-0 live $(grep -c "\"c5-0\"" "$ST/cards.jsonl"), retried $(stdb ask lines retried | grep -c "\"c5-0\"")"
    p c6-0 0; contractwaived c6-0 0 "$(i 0 "$b")"; echo "fresh retry rc=$?"
    jq -cn "{reds: [{sha: \"abc\", card: \"c7-0\", was: [\"c5-0\"]}]}" > "$MAINRED"
    p c7-0 0; contractwaived c7-0 0 "$(i 0 "$b")"; echo "main-red retry rc=$?"
    echo "{" > "$TACARDS"; contractwaived c6-0 0 "$(i 0 "$b")"; echo "unread record rc=$?"; rm -f "$TACARDS" "$MAINRED"
    b=$(jq -rn --arg b "$b" --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg n "$DECIDECARD" "$DECIDESEC$DECIDEJQ\$b | decided(\$h; \$n; \"2026-12-01T00:00:05Z\"; \"WAIVE-CONTRACT:\")")
    contractwaived c5-0 0 "$(i 0 "$b")"; echo "bare after valid rc=$?"'
  local want="words rc=1
the decisions kept for the issue, line 13: > WAIVE-CONTRACT:
bare rc=2
kept by decide
valid after bare rc=0
the owner's waiver of 2026-12-01T00:00:02Z is for the one card picked after it, and c2-7 were picked after it
card before rc=1
the owner's waiver of 2026-12-01T00:00:02Z is for the one card picked after it, and c2-7, c3-7 were picked after it
third card rc=1
in the body
body rc=0
c5-0 live 0, retried 1
the owner's waiver of 2026-12-01T00:00:00Z is for the one card picked after it, and c5-0, c6-0 were picked after it
fresh retry rc=1
the owner's waiver of 2026-12-01T00:00:00Z is for the one card picked after it, and c5-0, c7-0 were picked after it
main-red retry rc=1
the record of the cards given back before card c6-0 could not be read
unread record rc=2
the issue body, line 13: > WAIVE-CONTRACT:
bare after valid rc=2"
  [ "$(cat "$T/$CASE/run.out")" = "$want" ] || fail "the owner's decisions were not read as one card's waiver only in their one shape, the newest first: $(cat "$T/$CASE/run.out")"
}

# #2887, review of the waiver. Bug it catches: the waived card's landed line kept the reason alone, so the push's check
# refused the waived writer change whenever its range held that commit: here #8 (a.txt) lands with a leftover finding
# and no filed follow-up, so --base-only stops before it. Through land() and git push, with main's pre-push hook: #7's
# waived change (refused by the check alone) lands, #9 (a.txt) then lands on it, and the push of all three passes;
# #6, which adds a stored field (saveWidgetOwner) to the same file before that push, is still refused, as #7's waiver
# covers only #7's commit.
t_contractwaivepush() {
  contractmain '[]'
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  for n in 6 7 8 9; do landed "$n" | jq -c --arg c "c$n-$n" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"; done
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    wt() { git worktree add -q --detach "$CARDS/$1" main && (cd "$CARDS/$1" && eval "$2") && git -C "$CARDS/$1" add -A || exit 9; }
    wt c8-8 "echo eight >> a.txt"; land c8-8 8 "$CARDS/c8-8" "title 8 (#8)" "{\"leftover\":true,\"followups\":[]}"; echo "land 8: $?"
    wt c7-7 "$CWFLOW"; contractrun "$CARDS/c7-7"; echo "check 7: $?"
    land c7-7 7 "$CARDS/c7-7" "title 7 (#7)" "{\"contractWaived\":\"the loop stops sooner\"}"; echo "land 7: $?"
    wt c9-9 "echo nine >> a.txt"; land c9-9 9 "$CARDS/c9-9" "title 9 (#9)" "{}"; echo "land 9: $?"; git rev-parse main > "$T/$CASE/at9"
    wt c6-6 "$CWSHAPE"; land c6-6 6 "$CARDS/c6-6" "title 6 (#6)" "{}"; echo "land 6: $?"
    git push -q origin main 2>&1; echo "push: $?"'
  grep -qx 'land 8: 0' "$T/$CASE/run.out" && grep -qx 'check 7: 2' "$T/$CASE/run.out" \
    || fail "#8 (a.txt) did not land, or the check did not refuse #7's change ($CWFLOW) alone, so this case proves nothing: $(cat "$T/$CASE/run.out")"
  grep -qx 'land 7: 0' "$T/$CASE/run.out" && grep -qx 'land 9: 0' "$T/$CASE/run.out" && grep -qx 'push: 0' "$T/$CASE/run.out" \
    && [ "$(git -C "$R" rev-parse origin/main)" = "$(cat "$T/$CASE/at9")" ] && [ "$(st 'select(.card == "c7-7" and .step == "landed") | .contractWaived')" = 'the loop stops sooner' ] \
    || fail "#7's waived change, #9 on it, or the push of #8, #7 and #9 was refused by the check, or #7's landed line has no mark: $(cat "$T/$CASE/run.out")"
  grep -qx 'land 6: 1' "$T/$CASE/run.out" && grep -qF 'BLOCKED: persisted-contract writer src/repositories/widget-repository.ts' "$T/$CASE/run.out" \
    || fail "#6 ($CWSHAPE, no waiver) landed on the writer #7's waiver covers: $(cat "$T/$CASE/run.out")"
}

# Self-heals list, of #2887's waiver. Bug it catches: landone() ran no check for a waived card, though the waiver covers
# only the card's own commit. #8 (shared/gizmo.ts) lands unpushed with a leftover finding and no filed follow-up, so the
# push starts before it; #7's waived change (gizmo-note.ts naming Gizmo) makes #8's file a writer with a reader, and the
# push refuses #8's writer. Through land(): #7 does not land, the check's message names #8's writer, and main stays at #8.
t_contractwaiverange() {
  contractmain '[]'
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  for n in 7 8; do landed "$n" | jq -c --arg c "c$n-$n" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"; done
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    wt() { git worktree add -q --detach "$CARDS/$1" main && (cd "$CARDS/$1" && eval "$2") && git -C "$CARDS/$1" add -A || exit 9; }
    wt c8-8 "mkdir -p shared && echo \"export interface Gizmo { id: string }\" > shared/gizmo.ts"
    land c8-8 8 "$CARDS/c8-8" "title 8 (#8)" "{\"leftover\":true,\"followups\":[]}"; echo "land 8: $?"; git rev-parse main > "$T/$CASE/at8"
    wt c7-7 "echo \"// Gizmo\" > src/repositories/gizmo-note.ts"
    land c7-7 7 "$CARDS/c7-7" "title 7 (#7)" "{\"contractWaived\":\"a note only\"}"; echo "land 7: $?"'
  grep -qx 'land 8: 0' "$T/$CASE/run.out" || fail "#8 (shared/gizmo.ts) did not land alone, so this case proves nothing: $(cat "$T/$CASE/run.out")"
  grep -qx 'land 7: 1' "$T/$CASE/run.out" && [ "$(git -C "$R" rev-parse main)" = "$(cat "$T/$CASE/at8")" ] \
    && grep -qF 'BLOCKED: persisted-contract writer shared/gizmo.ts' "$T/$CASE/run.out" \
    || fail "#7's waived change (gizmo-note.ts naming Gizmo) landed on the unpushed, unwaived #8 (shared/gizmo.ts), whose push is then refused: $(cat "$T/$CASE/run.out")"
}
