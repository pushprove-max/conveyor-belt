#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule p2followups (queue, hold or batch: p2rule() and followups(), lib/followups.sh) for the
# follow-ups of a review with no P0 or P1 finding, and the kind a P2 or P3 parked on the self-heals list in place of
# a follow-up (P2BATCH, FULOW, FUCAP, PIPEHEAL) takes.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# p2followups hold: a review whose findings are a P2 and a P3 files its follow-up held. Bugs it catches: the rule is
# not taken by `control rules`, a value it does not know is taken, or the P2-only follow-up goes to the queue unheld.
t_fup2hold() {
  local p='[P2] a.txt:2 the word is wrong' q='[P3] a.txt:3 the name is odd' out
  setup "[$(issue 7 2026-01-01 area:engine)]"
  out=$(loop control rules p2followups=maybe 2>&1); [ $? = 2 ] && grep -qF 'p2followups=<queue|hold|batch>' <<<"$out" \
    || fail "control rules p2followups=maybe was not refused with the usage line naming p2followups: $out"
  loop control rules p2followups=hold > /dev/null && [ "$(jq -r .rules.p2followups "$ST/control.json")" = hold ] \
    || fail "control rules p2followups=hold did not set rules.p2followups to hold: $(cat "$ST/control.json" 2>&1)"
  printf '%s\n' "$p" "$q" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] && [ "$(jq -c .held "$ST/control.json")" = '[100101]' ] && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "followups of card c1-7 with p2followups hold and the findings '$p' and '$q' did not file #100101 held, off the self-heals list (exit $RC): $(cat "$T/$CASE/run.out") held: $(jq -c .held "$ST/control.json" 2>&1)"
}

# p2followups hold with a P1 among the findings: the follow-up goes to the queue at once, unheld. A finding with no
# level counts as P1. Bug it catches: a filing with a P1 finding held under the rule, so a real bug waits for the owner.
t_fup2holdp1() {
  local p='[P1] a.txt:1 the count is off by one' q='[P2] a.txt:2 the word is wrong'
  setup "[$(issue 7 2026-01-01 area:engine)]"
  loop control rules p2followups=hold > /dev/null || fail "control rules p2followups=hold was refused"
  printf '%s\n' "$q" "$p" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    && jq -e -s --arg p "$p" --arg q "$q" 'length == 1 and (.[0].body | contains("Finding: " + $p) and contains("Finding: " + $q))' "$STUB/filed" > /dev/null \
    || fail "followups of card c1-7 with p2followups hold and the findings '$q' and '$p' did not file both in #100101 unheld (exit $RC): $(cat "$T/$CASE/run.out") held: $(jq -c .held "$ST/control.json" 2>&1) filed: $(cat "$STUB/filed" 2>&1)"
}

# p2followups batch: a review whose findings are a P2 and a P3 files no follow-up; each goes on the self-heals list
# under the parent's area, with effect harm (what a harm batch card takes) and P2BATCH as its reason, and a P3 marked
# [cleanup] with effect cleanup. Bug it catches: an immediate follow-up card filed under batch, or the findings lost,
# or written as a kind no harm batch takes; or the [cleanup] one written as harm, so its batch was built as a bug.
t_fup2batch() {
  local p='[P2] a.txt:2 the word is wrong' q='[P3] a.txt:3 the name is odd' c='[P3][cleanup] a.txt:4 the comment is stale'
  setup "[$(issue 7 2026-01-01 area:engine)]"
  loop control rules p2followups=batch > /dev/null || fail "control rules p2followups=batch was refused"
  printf '%s\n' "$p" "$q" "$c" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && printf "%s\n" "$P2BATCH"'
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '[]' ] && [ ! -s "$STUB/filed" ] \
    && jq -e -s --arg p "$p" --arg q "$q" --arg c "$c" --arg w "$(sed -n 2p "$T/$CASE/run.out")" \
      'map(.finding) == [$p, $q, $c] and map(.effect) == ["harm", "harm", "cleanup"] and all(.why == $w and $w != "" and .issue == 7 and .area == "area:engine")' "$ST/selfheals.jsonl" > /dev/null \
    || fail "followups of card c1-7 with p2followups batch and the findings '$p', '$q' and '$c' did not file none and put all on the self-heals list under area:engine with P2BATCH and effect harm, harm and cleanup (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1) list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# Bug it catches: a [cleanup] P3 of a follow-up card (depth 1, FULOW) or of a card at the depth cap (FUCAP, healscap())
# went on the self-heals list as harm, so the batch that takes it was built as a bug and blocked for having no failing
# test. Odd data: the P2 with no mark beside it stays harm.
t_fup2parkclean() {
  local p='[P2] a.txt:2 the word is wrong' c='[P3][cleanup] a.txt:4 the comment is stale' d='[P2] a.txt:5 the case is odd' e='[P3][cleanup] a.txt:6 the name is old'
  setup "[$(issue 7 2026-01-01 area:engine | jq -c '.body = "Follow-up to #6\n\nFollow-up depth: 1"')]"
  printf '%s\n' "$p" "$c" 'VERDICT: NO-GO' > "$STUB/r.review"; printf '%s\n' "$d" "$e" 'VERDICT: NO-GO' > "$STUB/s.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && printf "%s\n" "$FULOW" "$FUCAP" && fudepth() { return 1; } && followups c2-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/s.review"'
  [ "$RC" = 0 ] && jq -e -s --arg p "$p" --arg c "$c" --arg d "$d" --arg e "$e" --arg l "$(sed -n 2p "$T/$CASE/run.out")" --arg k "$(sed -n 3p "$T/$CASE/run.out")" \
      'map([.finding, .why, .effect]) == [[$p, $l, "harm"], [$c, $l, "cleanup"], [$d, $k, "harm"], [$e, $k, "cleanup"]]' "$ST/selfheals.jsonl" > /dev/null \
    || fail "followups of c1-7 (depth 1, findings '$p' and '$c') and c2-7 (at the cap, findings '$d' and '$e') did not list each P2 as harm and each [cleanup] P3 as cleanup, with FULOW, then FUCAP (exit $RC): $(cat "$T/$CASE/run.out") list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# Bug it catches: a [cleanup] P3 that names a pipeline file (PIPEHEAL) went on the self-heals list as harm, so its
# batch was built as a bug with no Cleanup: line. Odd data: a [P1][cleanup] and a P2 with no mark there stay harm.
t_fup2pipeclean() {
  local c='[P3][cleanup] a.txt:4 the comment is stale' p='[P1][cleanup] a.txt:1 the gate is open' q='[P2] a.txt:2 the word is wrong'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 1"')]"; tune '.pipelineFiles = ["a.txt"]'
  printf '%s\n' "$c" "$p" "$q" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && printf "%s\n" "$PIPEHEAL"'
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '[]' ] && [ ! -s "$STUB/filed" ] \
    && jq -e -s --arg c "$c" --arg p "$p" --arg q "$q" --arg w "$(sed -n 2p "$T/$CASE/run.out")" \
      'map([.finding, .why, .effect]) == [[$c, $w, "cleanup"], [$p, $w, "harm"], [$q, $w, "harm"]]' "$ST/selfheals.jsonl" > /dev/null \
    || fail "followups of c1-7 (depth 1, pipelineFiles [a.txt]) with the findings '$c', '$p' and '$q' did not list them with PIPEHEAL as cleanup, harm and harm (exit $RC): $(cat "$T/$CASE/run.out") list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# Bug (#2749): a finding whose only fix is the landed commit's message or trailers was filed as a follow-up, which no
# card can do (a commit on main does not change), so it always blocked. After the landing (landfile(), the caller of
# followups()) and at the depth cap (capheals()), such a finding files no card and is logged on the card's filed line
# as commitonly. Odd data: one that names the card's trailers file by line is commit-only too, and so is one whose
# proof cites code (the #2749 review's own shape, $r); one about trailers whose claim names a code file, with a line
# or without one, is filed as before.
t_fucommitonly() {
  local p='[P2] The landed commit lacks the Rollout: trailer the builder wrote; put it back in the commit message.'
  local q='[P1] cards/c1-7.trailers:1 the Rollout trailer is past the length limit' o='[P2] src/msg.sh:57 trailers() drops a long trailer line with no word'
  local s='[P2] The trailer reader in src/msg.sh drops long lines' k='[P1] The commit message of the card has no Rollout: trailer'
  local r='[P1] The landed commit abc1234 still lacks the Rollout: trailer. Proof: the DONE-OUTSIDE path closes it with no commit (`src/msg.sh:768-775`).'
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' "$p" "$q" "$r" "$o" "$s" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'c=c1-7 n=7 issue=$(jq -c ".[0]" "$STUB/issues.json") wt=$STUB/r fileup=1 dec="" res=NO-GO ended="" earlyend=""; landfile && printf "%s\n" "$k" | capheals c2-7 7 "$issue"'
  [ "$RC" = 0 ] && jq -se --arg p "$p" --arg q "$q" --arg r "$r" --arg o "$o" --arg s "$s" --arg k "$k" \
      'length == 1 and (.[0].body | contains($o) and contains($s) and (contains($p) or contains($q) or contains($r) or contains($k) | not))' "$STUB/filed" > /dev/null \
    || fail "after the landing of c1-7 with the findings '$p', '$q', '$r', '$o' and '$s', and capheals of c2-7 with '$k', the one follow-up filed does not hold '$o' and '$s' alone (exit $RC): $(cat "$T/$CASE/run.out") filed: $(jq -c '{title, body}' "$STUB/filed" 2>&1)"
  [ "$(st 'select(.step == "filed") | [.card, (.followups | length), .commitonly] | tojson')" = "$(jq -nc --arg p "$p" --arg q "$q" --arg k "$k" --arg r "$r" '["c1-7", 1, [$p, $q, $r]], ["c2-7", 0, [$k]]')" ] \
    || fail "the filed lines of c1-7 and c2-7 do not log the commit-only findings '$p', '$q', '$r' and '$k' as commitonly: $(st 'select(.step == "filed")' 2>&1)"
}
