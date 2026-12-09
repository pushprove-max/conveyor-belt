#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the review loop's function that had
# the fault: what a port's review carries of the earlier loop's last NO-GO (afterreview(), lib/card.sh) and why a
# review ends the loop (loopstop(), lib/card.sh). The batch's review gate case: t_prereviewgrowlint in prereview.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: the review of a port copied the earlier loop's whole last NO-GO into earlier, which cardland() files
# as the card lands. When that review named a finding of it again (a.txt:1, another level) and a fix round fixed it,
# a GO after that round still filed it as a follow-up of code already fixed. afterreview() must give that review a fix
# round and drop a.txt:1 alone from earlier; c.txt:3, which no round was told, stays to be filed. When the port's
# review names each finding of earlier, earlier must be empty: one left with no finding line would block the card
# at its landing (nofiling(), lib/followups.sh).
t_portearlierfixed() {
  setup '[]'; mkdir -p "$T/$CASE/cards"
  printf '%s\n' '[P1] a.txt:1 wrong word' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/cards/one.review"
  printf '%s\n' '[P1] a.txt:1 wrong word' '[P2] c.txt:3 a nit' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/cards/both.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'port() { wt=$T/$CASE/cards/$1 issue="{}" res=NO-GO fin=NO-GO finrev=$(printf "%s\n" "[P2] a.txt:1 wrong word" "[P2] c.txt:3 a nit" "NEW CARD: b.txt is stale" "USER-VISIBLE: no" "VERDICT: NO-GO") \
      finend="" earlier="" earlyend="" pass=1 rounds=0 rebased="" tfix="" lfix="" mode="" privfix="" p1fix=""; afterreview; printf "%s after=%s earlier=[%s]\n" "$1" "$after" "${earlier//$'"'"'\n'"'"'/|}"; }
    port one; port both'
  grep -qxF 'one after=fix earlier=[[P2] c.txt:3 a nit|NEW CARD: b.txt is stale|USER-VISIBLE: no|VERDICT: NO-GO]' "$T/$CASE/run.out" \
    || fail "afterreview() on a port's review naming a.txt:1 again did not give a fix round and keep in earlier only what no round was told: $(cat "$T/$CASE/run.out")"
  grep -qxF 'both after=fix earlier=[]' "$T/$CASE/run.out" \
    || fail "afterreview() on a port's review naming each finding of earlier did not leave earlier empty: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: loopstop() read the level of every finding for new-p2, so a P1 docs drift finding (a kind kept off
# the belt, harmonly(), lib/followups.sh) beside a P2 harm finding at review 2 gave the card one more fix round. The
# docs drift finding is not the loop's to fix: the review must end the loop as new-p2.
t_newp2drift() {
  setup '[]'; mkdir -p "$T/$CASE/cards"
  printf '%s\n' '[P2] a.txt:1 the record line is lost' '[P1] a.txt:2 the guide names the old flag' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/cards/c8.review"
  jq -cn '{finding: "[P1] a.txt:2 the guide names the old flag", effect: "docs drift", reason: "the guide is behind"}' > "$T/$CASE/cards/c8.effects"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'echo "stop=$(loopstop NO-GO 2 "" "" "" "" "" "$T/$CASE/cards/c8.review" "5 1 on")"'
  grep -qxF 'stop=new-p2' "$T/$CASE/run.out" || fail "loopstop() on review 2 with a P2 harm finding and a P1 docs drift finding did not end the loop as new-p2: $(cat "$T/$CASE/run.out")"
}
