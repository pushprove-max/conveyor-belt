#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the judge names how a self-heals finding heals (its heal: wait, again, text, extra or docs, the enum of
# schema/judge.schema.json), and the self-heals list entry keeps it (judged() and healsput(), lib/review.sh;
# healsadd(), lib/followups.sh). Bug they catch: the Board could only guess the way of healing from the reason's words.
# judging(), judgeone() and jf() are judge.test.sh's; heals() heals.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
# heals() (helpers/heals.sh) with hw, an entry's heal, "-" when the entry has no heal key: .heal alone reads null for both a missing key and
# "heal": null, and only the first is an entry with no heal.
healsw() { jq -rc 'def hw: if has("heal") then .heal else "-" end; '"$1" "$ST/selfheals.jsonl" 2>/dev/null; }

# The Done-when case of a judge that answers in the schema (structured_output, read by jq/judgelines.jq): a self-heals
# decision with heal again gives an entry with heal again; one with heal nope (not of the enum) still goes to the list
# as self-heals, with no heal and its reason whole. Bug: the heal was lost between the answer and the entry, or a heal
# that is not a way of healing was written on the entry.
t_healwayschema() {
  local a='[P2] a.txt:2 the poll waits one turn more. Proof: a.txt:2' b='[P3] a.txt:2 a step runs twice. Proof: a.txt:2'
  judging "[$(issue 7 2026-01-01)]"
  printf '%s\n' "$a" "$b" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'I judged the findings.' > "$STUB/judge.1"
  jq -cn '{structured_output: {decisions: [
    {n: 1, decision: "ACCEPT", effect: "self-heals", heal: "again", reason: "the next turn runs it", cost: "none"},
    {n: 2, decision: "ACCEPT", effect: "self-heals", heal: "nope", reason: "the next turn runs it once", cost: "none"}]}}' > "$STUB/judge-extra"
  CONVEYOR_CLAUDESCHEMA=1 judgeone 7 "$STUB/review"
  [ "$(healsw '[.finding, .effect, hw, .why] | tojson' | jq -cs .)" \
    = "$(jq -cn --arg a "$a" --arg b "$b" '[[$a, "self-heals", "again", "the next turn runs it"], [$b, "self-heals", "-", "nope: the next turn runs it once"]]')" ] \
    || fail "the decisions (judge-extra: $(cat "$STUB/judge-extra")) did not give an entry with heal again and one with no heal: $(cat "$ST/selfheals.jsonl" 2>&1) $(jf 7 '.judge | tojson')"
}

# The Done-when case of a judge that answers in text: `F1 ACCEPT: self-heals: wait: ...` gives an entry with heal wait,
# and the heal is not left in its reason. Bug: the text form's heal was read as part of the reason.
t_healwaytext() {
  local a='[P2] a.txt:2 the poll waits one turn more. Proof: a.txt:2'
  judging "[$(issue 7 2026-01-01)]"
  printf '%s\n' "$a" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: self-heals: wait: the next poll picks it up. Cost to every card: none' > "$STUB/judge.1"
  judgeone 7 "$STUB/review"
  [ "$(heals '[.finding, .effect, .heal, .why] | tojson')" = "$(jq -cn --arg a "$a" '[$a, "self-heals", "wait", "the next poll picks it up"]')" ] \
    || fail "the judge's text answer ($(cat "$STUB/judge.1")) did not give an entry with heal wait: $(cat "$ST/selfheals.jsonl" 2>&1) $(jf 7 '.judge | tojson')"
}

# healsadd() itself, as healsput() and the other callers call it: a heal that is not of the enum, or given with
# another kind, is dropped and the entry is still written; a new sighting sets the heal it gives, and one with a kind
# and no heal takes it off; an entry a batch card holds keeps its heal. Bug: an invalid heal reached the list, or a
# heal stayed on an entry whose later ruling named another or none.
t_healwayadd() {
  local f='[P2] a.txt:2 the poll waits one turn more' g='[P3] a.txt:3 an unused name' h='[P2] a.txt:4 a batch entry'
  setup '[]'
  fx_in "healsadd c1-7 7 '' w '$f' review self-heals nope && healsadd c1-7 7 '' w '$g' review cleanup wait && healsadd c1-7 7 '' w '$h' review self-heals docs"
  [ "$RC" = 0 ] && [ "$(healsw '[.effect, hw] | tojson' | jq -cs .)" = '[["self-heals","-"],["cleanup","-"],["self-heals","docs"]]' ] \
    || fail "healsadd with heal nope (self-heals), wait (cleanup) and docs (self-heals) did not write three entries, the last alone with its heal: $(cat "$T/$CASE/run.out") $(cat "$ST/selfheals.jsonl" 2>&1)"
  jq -c --arg h "$h" 'if .finding == $h then .batched = 100101 else . end' "$ST/selfheals.jsonl" > "$ST/selfheals.new" && mv "$ST/selfheals.new" "$ST/selfheals.jsonl"
  fx_in "healsadd c2-9 9 '' w2 '$f' review self-heals extra && healsadd c1-7 7 '' w2 '$h' review self-heals wait"
  [ "$RC" = 0 ] && [ "$(healsw '[.card, hw] | tojson' | jq -cs .)" = '[["c2-9","extra"],["c1-7","-"],["c1-7","docs"]]' ] \
    || fail "a sighting with heal extra did not set it, or the batched entry lost its heal docs to a sighting with heal wait: $(cat "$T/$CASE/run.out") $(cat "$ST/selfheals.jsonl" 2>&1)"
  fx_in "healsadd c3-11 11 '' w3 '$f' review self-heals"
  [ "$RC" = 0 ] && [ "$(healsw 'select(.finding == "'"$f"'") | [.card, hw] | tojson')" = '["c3-11","-"]' ] \
    || fail "a sighting with no heal (healsadd c3-11 11 '' w3 '$f' review self-heals) left the earlier heal on the entry: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# The last review's path: a self-heals finding beside a harm one stays in the review (the card fixes it), its ruling goes
# to <worktree>.effects, and followups() puts it on the list when the card lands with it open. Its heal wait reaches
# the entry. Bug: the .effects record dropped the heal, so followups() wrote the entry with none.
t_healwaylast() {
  local harm='[P2] a.txt:2 the change drops the first line. Proof: a.txt:2' f='[P2] a.txt:3 the poll waits one turn more. Proof: a.txt:3' is
  is=$(issue 8 2026-01-01 P1 area:engine)
  judging "[$is]"; printf '%s\n' "$is" > "$T/$CASE/issue8"
  printf '%s\n' "$harm" "$f" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 ACCEPT: harm: the record line is lost. Cost to every card: none' \
    'F2 ACCEPT: self-heals: wait: the next poll picks it up. Cost to every card: none' > "$STUB/judge.1"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ ! -s "$ST/selfheals.jsonl" ] || fail "the self-heals finding beside a harm one went to the list at the review, not at the landing: $(cat "$ST/selfheals.jsonl")"
  fx_in 'followups c8 "$(cat "$T/$CASE/issue8")" "$T/$CASE/cards/c8.review"'
  [ "$RC" = 0 ] && [ "$(healsw '[.finding, .effect, hw] | tojson')" = "$(jq -cn --arg f "$f" '[$f, "self-heals", "wait"]')" ] \
    || fail "followups() on the last review (judge: $(cat "$STUB/judge.1")) did not write the self-heals entry with heal wait: $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$T/$CASE/cards/c8.effects" 2>&1)"
}
