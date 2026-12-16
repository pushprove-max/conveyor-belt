#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"

# A comment could stand in for a check, even when the only real guard was too far away.
t_strictguard() {
  setup '[]'
  # Shell substitutions used to hide guards on the same line (//) or later lines (/*).
  printf '%s\n' '# if ready' 'if ready' 'work' '// return' 'work' '/* guard */' '[[ $path != /* ]]' 'exit 1' \
    'work' 'x=${y//a/b} || exit 1' 'b=${d%/*}' 'work' 'ready || exit 1' > "$R/check.sh"
  fx_in 'for n in {1..14}; do printf "%s\tcheck.sh:%s\n" "$n" "$n"; done | guardless "$MAIN"'
  grep -qxF '[1,4,5,6,14]' "$T/$CASE/run.out" || fail "wrong guard citations rejected: $(cat "$T/$CASE/run.out")"
}

# A decline from an unrelated area used to silence this reviewer too.
t_strictscope() {
  local is
  is=$(issue 8 2026-01-01 P1 area:engine)
  judging "[$is]"
  fx_in 'declined c7 7 judge samepath "a.txt:1 count" fixed &&
    declined c7 7 judge samearea "lib/b.sh:2 retry" "claim wrong" &&
    declined c7 7 judge unrelated "ui/a.txt:1 draw" "cannot happen"'
  [ "$RC" = 0 ] || fail "could not record declines: $(cat "$T/$CASE/run.out")"
  echo 'VERDICT: GO' > "$STUB/review.1"
  JUDGEISSUE=$is JUDGEWRAP='issue=$JUDGEISSUE AREAPATHS="{\"paths\":{\"lib/\":\"area:engine\"},\"other\":\"area:ui\"}"' judgeone 8 -
  grep -qF -- '- samepath (' "$STUB/asked" && grep -qF -- '- samearea (' "$STUB/asked" && ! grep -qF -- '- unrelated (' "$STUB/asked" \
    || fail "wrong declines in review: $(grep 'the finding:' "$STUB/asked")"
}

# A FIXED answer alone used to close harm along with cleanup after a landing.
t_strictharm() {
  judging '[]'
  echo '2026-01-01T00:00:00Z' > "$ST/selfheals.fixedmark"
  jq -cn --arg sha "$(git -C "$R" rev-parse HEAD)" '{card:"c9-9",issue:9,step:"landed",time:"2026-01-02T00:00:00Z",result:"ok",sha:$sha}' >> "$ST/cards.jsonl"
  jq -cn '("harm","cleanup","late") | {id:("h-"+.),effect:(if . == "late" then "cleanup" else . end),finding:"b.txt:1 stale count",card:"c1-7",issue:7,repo:"r",why:"w",from:"review"}' > "$ST/selfheals.jsonl"
  # Another ruling can change the effect while the judge reads the landing.
  printf 'f=%q; jq -c %q "$f" > "$f.new" && mv "$f.new" "$f"\n' "$ST/selfheals.jsonl" 'if .id == "h-late" then .effect = "harm" else . end' > "$STUB/judge-cmd"
  printf 'h-%s FIXED c9-9\n' harm cleanup late > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map([.id,.effect])' "$ST/selfheals.jsonl")" = '[["h-harm","harm"],["h-late","harm"]]' ] \
    && [ "$(jq -r .id "$ST/healsdropped.jsonl")" = h-cleanup ] \
    || fail "wrong entries left after FIXED: $(cat "$ST/selfheals.jsonl" "$T/$CASE/run.out")"
}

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

# Bug it catches (E1, hc04dbc8aa9ff): rulingtree() matched the first entry on the same file within JUDGECONTEXT lines
# instead of preferring an exact (file, from, to) or overlapping range match, so an unrelated review-1 ruling near
# f.txt:2 (at f.txt:3) won over review 2's ruling at f.txt:2 and showed pre-fix-1 lines under `the code at the first ruling`.
t_rulingtreenearby() {
  local w=$T/$CASE/w t0 t1 got
  setup '[]'
  mkdir -p "$w" && git -C "$w" init -q && printf '%s\n' f1 f2 f3 f4 > "$w/f.txt" && git -C "$w" add -A \
    && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base \
    && t0=$(git -C "$w" write-tree) \
    && printf '%s\n' f1 g2 f3 f4 > "$w/f.txt" && git -C "$w" add -A \
    && t1=$(git -C "$w" write-tree) || fail "the worktree could not be made"
  printf '%s\n' '[P2] f.txt:2 the note is cut at 32 columns' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$w.review"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  W=$w T0=$t0 T1=$t1 fx_in '
    judgemarks "$W" "[]" > "$W.judge.marks"
    ft=$(rulingtrees "$W" "{\"judge\":{\"declined\":[{\"finding\":\"[P2] f.txt:3 a nearby unrelated note\"}]}}" "$T0" "")
    ft=$(rulingtrees "$W" "{\"judge\":{\"declined\":[{\"finding\":\"[P2] f.txt:2 the note is cut at 24 columns\"}]}}" "$T1" "$ft")
    judgefindings "$W" "$T1" "$ft" > "$T/$CASE/exact"
    ft2=$(rulingtrees "$W" "{\"judge\":{\"declined\":[{\"finding\":\"[P2] f.txt:4 a nearby unrelated note\"}]}}" "$T0" "")
    ft2=$(rulingtrees "$W" "{\"judge\":{\"declined\":[{\"finding\":\"[P2] f.txt:1-2 the note is cut at 24 columns\"}]}}" "$T1" "$ft2")
    judgefindings "$W" "$T1" "$ft2" > "$T/$CASE/overlap"
    ft3=$(rulingtrees "$W" "{\"judge\":{\"declined\":[{\"finding\":\"[P2] f.txt:2 the note is cut at 24 columns\"}]}}" "$T0" "")
    ft3=$(rulingtrees "$W" "{\"judge\":{\"declined\":[{\"finding\":\"[P2] f.txt:2 the note is cut at 28 columns\"}]}}" "$T1" "$ft3")
    judgefindings "$W" "$T1" "$ft3" > "$T/$CASE/earliest"'
  [ "$RC" = 0 ] && grep -qxF '+g2' "$T/$CASE/exact" && ! grep -qxF '  Lines at f.txt:2 (the code at the first ruling):' "$T/$CASE/exact" \
    || fail "exact ruling at f.txt:2 lost to nearby review-1 ruling at f.txt:3: rc=$RC $(cat "$T/$CASE/exact" "$T/$CASE/run.out" 2>&1)"
  grep -qxF '+g2' "$T/$CASE/overlap" && ! grep -qxF '  Lines at f.txt:2 (the code at the first ruling):' "$T/$CASE/overlap" \
    || fail "overlapping ruling at f.txt:1-2 lost to nearby review-1 ruling at f.txt:4: $(cat "$T/$CASE/overlap")"
  got=$(grep -A3 -xF '  Lines at f.txt:2 (the code at the first ruling):' "$T/$CASE/earliest")
  grep -qxF '    2: f2' <<<"$got" \
    || fail "earliest exact ruling at f.txt:2 from review 1 was not preserved when review 2 ruled f.txt:2 again: $(cat "$T/$CASE/earliest")"
}
