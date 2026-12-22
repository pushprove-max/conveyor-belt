#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: accept-stale continuation, legacy accept-stale rounds, change overwrite, multi-finding `plan decide`
# and `planprompt()` delivery of accepted findings (lib/planreview.sh, lib/planprompt.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# shellcheck source=helpers/planfile.sh
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

prd_round() { jq -c "$1" "$ST/plans/$PFID/reviews/1/round.json"; }
prd_three() {
  pf_round '[{"id":"F1","seat":1,"severity":"P1","title":"One","detail":"First detail"},{"id":"F2","seat":1,"severity":"P2","title":"Two","detail":"Second detail"},{"id":"F3","seat":1,"severity":"P2","title":"Three","detail":"Third detail"}]'
}

# Bug it catches (D1, D5, D6, E1): accepting F1 locked out F2 and F3; staleBy was missing from round.json or the plan list
# snapshot; accepting a second finding overwrote staleWhy; open/decline/defer left staleWhy naming a finding that is no
# longer accepted or left stale set when no accepted finding remained; or planprompt() dropped an accepted finding.
t_planreviewacceptmore() {
  local why1 prompt snap
  pf_setup
  printf '%s\n' '{"run":1,"role":"user","text":"plan it","time":"2026-12-01T00:00:00Z"}' \
    '{"run":1,"role":"assistant","text":"drafted","time":"2026-12-01T00:00:01Z"}' > "$ST/plans/$PFID/messages.jsonl" || fail "messages.jsonl"
  prd_three
  echo 'not needed' > "$T/$CASE/why"
  loop plan decide "$PFID" F1 accept --round 1 --decided 0 > /dev/null || fail "accept F1 failed"
  why1=$(prd_round '.staleWhy')
  [ "$(prd_round '[.stale, .staleBy]')" = '[true,"accept"]' ] \
    || fail "accept F1 did not set staleBy accept: $(prd_round '[.stale, .staleBy, .staleWhy]')"
  loop plan decide "$PFID" F2 accept --round 1 --decided 0 > /dev/null || fail "accept F2 after accept F1 failed"
  loop plan decide "$PFID" F3 decline "$T/$CASE/why" --round 1 --decided 0 > /dev/null || fail "decline F3 after accept failed"
  [ "$(prd_round '[.stale, .staleBy, .staleWhy, (.findings | map(.disposition.state))]')" = "[true,\"accept\",$why1,[\"accept\",\"accept\",\"decline\"]]" ] \
    || fail "round state wrong after F1 accept, F2 accept, F3 decline: $(prd_round '[.stale, .staleBy, .staleWhy, .findings]')"
  snap=$(loop plan list | jq -c '.[0].round.staleBy')
  [ "$snap" = '"accept"' ] || fail "plan list round snapshot missing staleBy accept: $snap"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && planprompt "'"$PFID"'" "" "" "'"$R"'"'
  [ "$RC" = 0 ] || fail "planprompt failed (exit $RC): $(cat "$T/$CASE/run.out")"
  prompt=$(<"$T/$CASE/run.out")
  [[ $prompt == *'### Round 1, F1 (P1): One'* && $prompt == *'First detail'* \
    && $prompt == *'### Round 1, F2 (P2): Two'* && $prompt == *'Second detail'* \
    && $prompt != *'### Round 1, F3'* ]] \
    || fail "planprompt did not include F1 and F2 alone: $prompt"
  # Opening the finding named in staleWhy updates staleWhy to F2; opening F2 clears stale.
  loop plan decide "$PFID" F1 open --round 1 --decided 1 > /dev/null || fail "open F1 failed"
  [ "$(prd_round '[.stale, .staleBy, .staleWhy]')" = '[true,"accept","the finding F2 was accepted: the plan must change and be reviewed again"]' ] \
    || fail "opening F1 kept staleWhy naming F1 or cleared stale: $(prd_round '[.stale, .staleBy, .staleWhy]')"
  loop plan decide "$PFID" F2 open --round 1 --decided 1 > /dev/null || fail "open F2 failed"
  [ "$(prd_round '[.stale, .staleBy, .staleWhy, .findings[1].disposition]')" = '[false,null,null,null]' ] \
    || fail "opening the last accepted finding did not clear stale: $(prd_round '[.stale, .staleBy, .staleWhy, .findings]')"
  # Declining the finding named in staleWhy updates staleWhy to F2; deferring F2 clears stale.
  loop plan decide "$PFID" F1,F2 accept --round 1 --decided 2,2 > /dev/null || fail "re-accept F1,F2 failed"
  loop plan decide "$PFID" F1 decline "$T/$CASE/why" --round 1 --decided 3 > /dev/null || fail "decline F1 failed"
  [ "$(prd_round '[.stale, .staleBy, .staleWhy]')" = '[true,"accept","the finding F2 was accepted: the plan must change and be reviewed again"]' ] \
    || fail "declining F1 kept staleWhy naming F1: $(prd_round '[.stale, .staleBy, .staleWhy]')"
  loop plan decide "$PFID" F2 defer --round 1 --decided 3 > /dev/null || fail "defer F2 failed"
  [ "$(prd_round '[.stale, .staleBy, .staleWhy]')" = '[false,null,null]' ] \
    || fail "deferring the last accepted finding did not clear stale: $(prd_round '[.stale, .staleBy, .staleWhy]')"
}

# Bug it catches (D2): multi-finding `plan decide` partially wrote when one finding was missing, duplicated, or had a
# wrong --decided count, accepted malformed lists or >200 findings, or skipped updating exceptions.jsonl for all ids.
t_planreviewdecidemulti() {
  local ids zeros big
  pf_setup
  prd_three
  echo 'skip both' > "$T/$CASE/why"
  # Missing finding F9: nothing written, refusal names F9.
  ! loop plan decide "$PFID" F1,F9 accept --round 1 --decided 0,0 2> "$T/$CASE/err" \
    && grep -q 'F9' "$T/$CASE/err" \
    && [ "$(prd_round '[.stale, (.findings | map(.disposition)), (.findings | map(.decided // 0))]')" = '[false,[null,null,null],[0,0,0]]' ] \
    || fail "missing finding F9 was not refused cleanly: $(cat "$T/$CASE/err") $(prd_round .)"
  # Duplicate finding F1: nothing written, refusal names F1.
  ! loop plan decide "$PFID" F1,F2,F1 accept --round 1 --decided 0,0,0 2> "$T/$CASE/err" \
    && grep -q 'F1' "$T/$CASE/err" \
    && [ "$(prd_round '[.stale, (.findings | map(.decided // 0))]')" = '[false,[0,0,0]]' ] \
    || fail "duplicate finding F1 was not refused cleanly: $(cat "$T/$CASE/err") $(prd_round .)"
  # Malformed finding lists and mismatched --decided length.
  for ids in 'F1,' ',F1' 'F1,,F2' 'F1, F2' ''; do
    ! loop plan decide "$PFID" "$ids" accept 2> "$T/$CASE/err" || fail "malformed list '$ids' was accepted"
  done
  ! loop plan decide "$PFID" F1,F2 accept --round 1 --decided 0 2> "$T/$CASE/err" || fail "mismatched --decided length was accepted"
  # Wrong --decided count for F2: neither written, refusal names F2.
  ! loop plan decide "$PFID" F1,F2 accept --round 1 --decided 0,1 2> "$T/$CASE/err" \
    && grep -q 'F2' "$T/$CASE/err" \
    && [ "$(prd_round '[.stale, (.findings | map(.disposition)), (.findings | map(.decided // 0))]')" = '[false,[null,null,null],[0,0,0]]' ] \
    || fail "wrong --decided count for F2 was not refused cleanly: $(cat "$T/$CASE/err") $(prd_round .)"
  # Valid multi-finding accept writes both in one call.
  loop plan decide "$PFID" F1,F2 accept --round 1 --decided 0,0 > /dev/null || fail "batch accept F1,F2 failed"
  [ "$(prd_round '[.stale, .staleBy, .staleWhy, (.findings | map([.disposition.state, (.decided // 0)]))]')" = '[true,"accept","the finding F1 was accepted: the plan must change and be reviewed again",[["accept",1],["accept",1],[null,0]]]' ] \
    || fail "batch accept F1,F2 state wrong: $(prd_round '[.stale, .staleBy, .staleWhy, .findings]')"
  # Multi-finding decline and reopen keep exceptions.jsonl consistent.
  loop plan decide "$PFID" F1,F3 decline "$T/$CASE/why" --round 1 --decided 1,0 > /dev/null || fail "batch decline F1,F3 failed"
  [ "$(jq -sc 'map(.finding) | sort' "$ST/plans/$PFID/reviews/exceptions.jsonl")" = '["F1","F3"]' ] \
    || fail "exceptions.jsonl missing batch declines: $(cat "$ST/plans/$PFID/reviews/exceptions.jsonl")"
  loop plan decide "$PFID" F1,F3 open --round 1 --decided 2,1 > /dev/null || fail "batch open F1,F3 failed"
  [ ! -s "$ST/plans/$PFID/reviews/exceptions.jsonl" ] && [ "$(prd_round '.stale')" = true ] \
    || fail "batch open did not clear exceptions or keep stale for F2: $(cat "$ST/plans/$PFID/reviews/exceptions.jsonl") $(prd_round .stale)"
  # 201 findings refused; 200 findings accepted in one save.
  big=$(jq -nr '[range(1; 202) | "F\(.)"] | join(",")')
  ! loop plan decide "$PFID" "$big" accept 2> "$T/$CASE/err" && grep -q '200' "$T/$CASE/err" \
    || fail "201 findings were not refused: $(cat "$T/$CASE/err")"
  big=$(jq -nr '[range(1; 201) | {id: "F\(.)", seat: 1, severity: "P3", title: "T\(.)", detail: ""}]')
  pf_round "$big"
  ids=$(jq -nr '[range(1; 201) | "F\(.)"] | join(",")')
  zeros=$(jq -nr '[range(200) | "0"] | join(",")')
  loop plan decide "$PFID" "$ids" accept --round 1 --decided "$zeros" > /dev/null || fail "200-finding accept failed"
  [ "$(prd_round '.findings | [length, ([.[] | select(.disposition.state == "accept")] | length)]')" = '[200,200]' ] \
    || fail "not all 200 findings were accepted: $(prd_round '.findings | length')"
}

# Bug it catches (D3, D4): a legacy round without staleBy whose staleWhy ends with the accept text rejected decisions;
# a plan change after an accept failed to overwrite staleBy to "change" and lock decisions; or an unknown staleBy
# or prior change reason was overwritten.
t_planreviewlegacyandchange() {
  local f why1
  pf_setup
  f=$ST/plans/$PFID/reviews/1/round.json
  prd_three
  # Legacy accept-stale round (no staleBy field).
  jq -c '.stale = true | .staleWhy = "the finding F1 was accepted: the plan must change and be reviewed again" | del(.staleBy)
    | .findings[0].disposition = {state: "accept", reason: null, time: "2026-12-01T00:00:02Z"} | .findings[0].decided = 1' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" \
    || fail "could not write legacy round"
  loop plan decide "$PFID" F2 accept --round 1 --decided 0 > /dev/null || fail "legacy accept-stale round refused F2"
  [ "$(prd_round '[.stale, .staleBy, .staleWhy, .findings[1].disposition.state]')" = '[true,"accept","the finding F1 was accepted: the plan must change and be reviewed again","accept"]' ] \
    || fail "legacy accept-stale round wrong after F2: $(prd_round '[.stale, .staleBy, .staleWhy, .findings]')"
  # Legacy round without staleBy whose staleWhy is NOT an accept reason stays locked.
  jq -c '.staleWhy = "the mockup stage1 changed: planRev 3" | del(.staleBy)' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" \
    || fail "could not write legacy change round"
  echo 'nope' > "$T/$CASE/why"
  ! loop plan decide "$PFID" F3 decline "$T/$CASE/why" --round 1 --decided 0 2> "$T/$CASE/err" \
    && grep -q 'the mockup stage1 changed: planRev 3' "$T/$CASE/err" \
    || fail "legacy change-stale round allowed a decision: $(cat "$T/$CASE/err")"
  # Reset to accept-stale, then change a decision artifact -> prvstale() writes staleBy "change" and new staleWhy.
  jq -c '.stale = true | .staleBy = "accept" | .staleWhy = "the finding F1 was accepted: the plan must change and be reviewed again"' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" \
    || fail "could not reset accept-stale round"
  echo 'new decision text' > "$T/$CASE/extra"
  loop plan artifact "$PFID" decision extra "$T/$CASE/extra" > /dev/null || fail "artifact update failed"
  why1=$(prd_round '.staleWhy')
  [ "$(prd_round '[.stale, .staleBy]')" = '[true,"change"]' ] && [[ $why1 == *'the decision extra changed'* ]] \
    || fail "artifact change did not overwrite accept-stale round: $(prd_round '[.stale, .staleBy, .staleWhy]')"
  ! loop plan decide "$PFID" F3 decline "$T/$CASE/why" --round 1 --decided 0 2> "$T/$CASE/err" \
    && grep -qF "the decision extra changed" "$T/$CASE/err" \
    && [ "$(prd_round '.findings[2].disposition')" = null ] \
    || fail "plan decide was not refused after artifact change: $(cat "$T/$CASE/err") $(prd_round .findings[2])"
  # A second prvstale() call does not overwrite the first change reason.
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && prvstale "'"$PFID"'" "later change"'
  [ "$(prd_round '.staleWhy')" = "$why1" ] || fail "second prvstale overwrote first change reason: $(prd_round '.staleWhy')"
  # Unknown staleBy value stays locked even if staleWhy ends with the accept text.
  jq -c '.stale = true | .staleBy = "other" | .staleWhy = "the finding F1 was accepted: the plan must change and be reviewed again"' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" \
    || fail "could not write unknown staleBy round"
  ! loop plan decide "$PFID" F3 decline "$T/$CASE/why" --round 1 --decided 0 2> "$T/$CASE/err" \
    || fail "unknown staleBy allowed a decision"
  # Legacy accept-stale round (no staleBy) IS overwritten by prvstale().
  jq -c 'del(.staleBy)' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" || fail "could not delete staleBy"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && prvstale "'"$PFID"'" "The draft changed at revision 9."'
  [ "$(prd_round '[.stale, .staleBy, .staleWhy]')" = '[true,"change","The draft changed at revision 9."]' ] \
    || fail "legacy accept-stale round was not overwritten by prvstale: $(prd_round '[.stale, .staleBy, .staleWhy]')"
}
