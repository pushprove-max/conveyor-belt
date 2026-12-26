#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: one fix round for an accepted finding of a kind kept off the belt inside the card's change (issue 3037).
# At the card's first review such a finding is a finding: NO-GO, and the fix round gets it, its line of the judge's
# record marked round1. At a later review a P2 or P3 can go to its list. On the first review only an inside
# finding on a follow-up card can go straight to its list.
# judging(), judgeone(), jf(), jr() and jrecord() are helpers/judge.sh's;
# hissue(), fubody() and heals() helpers/heals.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"

# Bug (issue 3037): the first review of a card that is no follow-up, whose one accepted finding inside the change the
# judge sorts as <kind>, gave GO and put the finding on its list, so the card landed with a fault its own patch made.
# It must give NO-GO with the finding in the fix round and round1 on its accepted line, and afterreview() must give it
# that fix round under the pack's review rules (bug: as a P3 alone it ended the loop as new-p2, so the card landed with
# it). Then (issue 1576) the same finding back at the second review must go to its list as a SELFHEALS line, with GO,
# and the card goes on to land.
kafter() { # <pass>: afterreview() on c8's review, as card() calls it; sets KAFTER to its after
  fx_in 'wt=$T/$CASE/cards/c8 issue=$(cat "$T/$CASE/issue8") res=$(verdict "$wt.review") fin="" finrev="" finend="" earlier="" earlyend="" pass='"$1"' rounds=0 \
      rebased="" tfix="" lfix="" mode="" privfix="" p1fix=1; afterreview; printf "%s\n" "$after"'
  [ "$RC" = 0 ] || fail "afterreview() on c8's review $1 failed: $(cat "$T/$CASE/run.out")"
  KAFTER=$(tail -n 1 "$T/$CASE/run.out")
}
kinside() { # <kind> <the judge's reason>
  local f='[P3] a.txt:2 the name tmp says nothing. Proof: a.txt:2' is l
  is=$(issue 8 2026-01-01 P1 area:engine)
  judging "[$is]"; l=$ST/selfheals.jsonl; printf '%s\n' "$is" > "$T/$CASE/issue8"
  ctlset '.rules.p3fix = true'
  [ "$1" != 'already guarded' ] || hguard
  printf '%s\n' "$f" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' "F1 ACCEPT: $1: $2. Cost to every card: none" | tee "$STUB/judge.1" > "$STUB/judge.2"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ "$(jf 8 .verdict)" = NO-GO ] && grep -qxF "E1 $f" "$T/$CASE/cards/c8.fix" && [ "$(jf 8 '.judge.accepted | map(.round1) | tojson')" = '[true]' ] \
    && [ -z "$(cat "$l" 2>/dev/null)" ] && ! grep -q '^SELFHEALS:' <(jr 8) \
    || fail "the first review with one accepted finding '$f' inside the change, the judge answering 'F1 ACCEPT: $1: $2', did not give NO-GO with the finding in the fix round, round1 on its accepted line and no list entry: $(jf 8 .judge) $(jr 8) $(cat "$T/$CASE/cards/c8.fix" "$l" 2>&1)"
  kafter 1; [ "$KAFTER" = fix ] || fail "afterreview() on the first review's NO-GO with the P3 '$f' given its one fix round did not start that round (reviewsmin 1, minorstop on): $KAFTER"
  jrecord 8; rm -f "$T/$CASE/cards/c8.fix"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ "$(jf 8 .verdict)" = GO ] && [ ! -e "$T/$CASE/cards/c8.fix" ] && grep -qxF "SELFHEALS: $f (judge: $1: $2)" <(jr 8) \
    && [ "$(jq -cs 'map([.card, .finding, .effect, .from])' "$l" 2>&1)" = "$(jq -cn --arg f "$f" --arg k "$1" '[["c8", $f, $k, "review"]]')" ] \
    || fail "the second review, after the first review's line, did not give GO with '$f' a SELFHEALS line and on the self-heals list alone: $(jf 8 .judge) $(jr 8) $(cat "$T/$CASE/cards/c8.fix" "$l" 2>&1)"
  kafter 2; [ "$KAFTER" = go ] || fail "afterreview() on the second review's GO did not go on to land the card: $KAFTER"
}
t_insideselfheals() { kinside self-heals 'the next turn picks it up'; }
t_insidecleanup() { kinside cleanup 'the name changes nothing the code does'; }
t_insideguarded() { kinside 'already guarded' 'the check at a.txt:1 stops the outcome'; }

# Bug it catches (issue 3037): the one fix round is for the card's first review alone. A first review whose one
# finding is harm gives no round1; an inside self-heals finding at the second review then got a fix round of its own
# (NO-GO). It must go to the self-heals list as a SELFHEALS line, with GO.
t_roundlater() {
  local h='[P1] a.txt:2 the record line is lost. Proof: a.txt:2' f='[P2] a.txt:2 the poll waits one turn more. Proof: a.txt:2' is
  is=$(issue 8 2026-01-01 P1 area:engine)
  judgeall "[$is]"
  printf '%s\n' "$h" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 ACCEPT: harm: the record line is lost. Cost to every card: none' > "$STUB/judge.1"
  printf '%s\n' 'F1 ACCEPT: self-heals: the next turn picks it up. Cost to every card: none' > "$STUB/judge.2"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ "$(jf 8 '.judge.accepted | map(.round1) | tojson')" = '[null]' ] || fail "the first review's harm finding '$h' was marked round1: $(jf 8 .judge)"
  jrecord 8; rm -f "$T/$CASE/cards/c8.fix"
  printf '%s\n' "$f" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ "$(jf 8 .verdict)" = GO ] && [ ! -e "$T/$CASE/cards/c8.fix" ] && grep -qxF "SELFHEALS: $f (judge: self-heals: the next turn picks it up)" <(jr 8) \
    && [ "$(heals .finding)" = "$f" ] \
    || fail "the second review, after a first review with only the harm finding '$h', did not give GO with the inside self-heals '$f' on the self-heals list: $(jf 8 .judge) $(jr 8) $(cat "$T/$CASE/cards/c8.fix" "$ST/selfheals.jsonl" 2>&1)"
}

# Bug it catches (issue 3037): a fix that leaves the staged change, main and what the review sees as they were made
# the next review reuse the first one (reusable()), so its NO-GO for a finding given its one fix round stood and the
# finding never went to its list. A review line whose judge marked a finding round1 is never reused; the same line
# without round1 is (the fixture's other fields match).
t_roundnoreuse() {
  local l='{"card": "c8", "issue": 8, "step": "review", "time": "2026-01-01T00:00:00Z", "result": "NO-GO", "patch": "p1", "main": "m1", "seen": "s1", "tree": "t1"}'
  setup "[$(issue 8 2026-01-01 P1 area:engine)]"
  jq -c '. + {judge: {accepted: [{n: 1, finding: "[P3] a.txt:2 the name says nothing", place: "inside", effect: "self-heals", round1: true}]}}' <<<"$l" >> "$ST/cards.jsonl"
  fx_in 'reusable c8 p1 m1 s1 t1'
  [ "$RC" != 0 ] || fail "reusable() reused the review line whose judge marked a finding round1: $(cat "$T/$CASE/run.out")"
  jq -c '. + {judge: {accepted: []}}' <<<"$l" >> "$ST/cards.jsonl"
  fx_in 'reusable c8 p1 m1 s1 t1'
  [ "$RC" = 0 ] || fail "reusable() did not reuse the same review line with no round1, so the case above proves nothing: $(cat "$T/$CASE/run.out")"
}

# The first review used to sweep a finding in an untouched file or with no location to GO.
t_roundoutside() {
  judging "[$(issue 8 2026-01-01 P1 area:engine)]"
  printf '%s\n' '[P3] b.txt:1 the guide waits one turn more. Proof: b.txt:1' '[P2] missing retry rule' 'VERDICT: NO-GO' > "$STUB/review"
  printf 'F%s ACCEPT: self-heals: the next turn picks it up. Cost to every card: none\n' 1 2 > "$STUB/judge.1"
  judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map(.place) | tojson')" = '["outside","none"]' ] && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "first review swept a finding outside the change: $(jr 8)"
}
# A follow-up still lists an inside P3 without another fix round.
kfirstlist() { # <the finding> <the issue json>
  judging "[$2]"
  printf '%s\n' "$1" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 ACCEPT: self-heals: the next turn picks it up. Cost to every card: none' > "$STUB/judge.1"
  JUDGEISSUE=$2 judgeone "$(jq -r .number <<<"$2")" "$STUB/review" fix
  local n; n=$(jq -r .number <<<"$2")
  [ "$(jf "$n" .verdict)" = GO ] && [ ! -e "$T/$CASE/cards/c$n.fix" ] && grep -qxF "SELFHEALS: $1 (judge: self-heals: the next turn picks it up)" <(jr "$n") \
    && [ "$(jf "$n" '[.judge.selfheals[]?.round1] | tojson')" = '[null]' ] && [ "$(heals .finding)" = "$1" ] \
    || fail "the first review of issue $n's card with the accepted self-heals finding '$1' did not give GO with it on the self-heals list and no round1: $(jf "$n" .judge) $(jr "$n") $(cat "$ST/selfheals.jsonl" 2>&1)"
}
t_roundfollowup() {
  kfirstlist '[P3] a.txt:2 the poll waits one turn more. Proof: a.txt:2' "$(hissue 7 "[P2] a.txt:1 a follow-up" "$(fubody '[P2] a.txt:1 a follow-up')" conveyor-followup bug P2 area:engine)"
}
