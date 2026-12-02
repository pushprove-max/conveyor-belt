#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule p2followups (queue, hold or batch: p2rule() and followups(), lib/followups.sh) for the
# follow-ups of a review with no P0 or P1 finding.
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
# under the parent's area, with effect harm (what a harm batch card takes) and P2BATCH as its reason. Bug it catches:
# an immediate follow-up card filed under batch, or the findings lost, or written as a kind no harm batch takes.
t_fup2batch() {
  local p='[P2] a.txt:2 the word is wrong' q='[P3] a.txt:3 the name is odd'
  setup "[$(issue 7 2026-01-01 area:engine)]"
  loop control rules p2followups=batch > /dev/null || fail "control rules p2followups=batch was refused"
  printf '%s\n' "$p" "$q" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && printf "%s\n" "$P2BATCH"'
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '[]' ] && [ ! -s "$STUB/filed" ] \
    && jq -e -s --arg p "$p" --arg q "$q" --arg w "$(sed -n 2p "$T/$CASE/run.out")" \
      'map(.finding) == [$p, $q] and all(.why == $w and $w != "" and .effect == "harm" and .issue == 7 and .area == "area:engine")' "$ST/selfheals.jsonl" > /dev/null \
    || fail "followups of card c1-7 with p2followups batch and the findings '$p' and '$q' did not file none and put both on the self-heals list under area:engine with P2BATCH and effect harm (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1) list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}
