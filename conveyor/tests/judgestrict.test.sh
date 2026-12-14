#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"

# A forbidden decline used to remove the finding even when rare cases were off.
t_strictdecline() {
  judging "[$(issue 8 2026-01-01 P1 area:engine)]"
  printf '%s\n' '[P0] lost write' '[P1] lost read' '[P0] bad lock' '[P1] stale lock' '[P2] late retry' '[P2] no retry' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 DECLINE: rare case: cold start' 'F2 DECLINE: rare case: cold start' 'F3 DECLINE: other: unlikely' \
    'F4 DECLINE: other: unlikely' 'F5 DECLINE: rare case: cold start' 'F6 DECLINE: fixed: main retries' > "$STUB/judge.1"
  judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map(.n) | tojson')" = '[1,2,3,4,5]' ] && [ "$(jf 8 '.judge.declined[].n')" = 6 ] \
    || fail "forbidden declines or lost valid decline: $(jr 8)"
  loop control judge rare P0 P1 P2 >/dev/null || fail "cannot set rare levels"
  cat "$STUB/judge.1" > "$STUB/judge.2"
  judgeone 8 "$STUB/review"
  [ "$(jf 8 '.judge.declined | map(.n) | tojson')" = '[5,6]' ] || fail "rare levels overrode P0/P1 or lost P2: $(jr 8)"
}

# Neither a follow-up nor an OUTSIDE ruling may send blocking findings straight to a list.
t_strictlist() {
  judging "[$(issue 8 2026-01-01 P1 area:engine)]"
  printf '%s\n' '[P0] a.txt:2 lost write' '[P1] b.txt:1 lost read' '[P2] missing retry rule' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 ACCEPT: cleanup: redundant write. Cost to every card: none' 'F2 OUTSIDE: self-heals: reads again' \
    'F3 ACCEPT: cleanup: redundant retry. Cost to every card: none' > "$STUB/judge.1"
  JUDGEISSUE='{"body":"Follow-up depth: 1"}' judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map(.n) | tojson')" = '[1,2,3]' ] && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "follow-up swept a blocking finding: $(jr 8)"
}

# A later review used to sweep even a P0 along with lower levels when all findings had list kinds.
t_strictsweep() {
  judging "[$(issue 8 2026-01-01 P1 area:engine)]"
  jrecord 8 round1
  printf '%s\n' '[P0] b.txt:1 lost write' '[P2] a.txt:2 late retry' 'VERDICT: NO-GO' > "$STUB/review"
  printf 'F%s ACCEPT: self-heals: the next turn retries. Cost to every card: none\n' 1 2 > "$STUB/judge.1"
  judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map(.n) | tojson')" = '[1,2]' ] && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "later review swept a P0: $(jr 8)"
}

# A failed history read used to count as a later review and sweep the whole review to GO.
t_stricthistory() {
  judging "[$(issue 8 2026-01-01 P1 area:engine)]"
  printf '%s\n' '[P2] a.txt:2 delayed retry' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: cleanup: redundant delay. Cost to every card: none' > "$STUB/judge.1"
  JUDGEWRAP='stdb() { return 1; }' judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted[0].round1')" = true ] || fail "lost first round: $(jr 8)"
}
