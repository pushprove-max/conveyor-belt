#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"

# A refused Codex login must block the card before an unjudged finding goes to a fix.
t_judgecodexlogin() {
  judging "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P2] a.txt:2 late retry' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  echo 'echo "Unauthorized" >&2; exit 1' > "$STUB/review-cmd"
  jpasses 1 'CALLSEAT="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}"
    block() { echo "$4" > "$STUB/block.reason"; }'
  grep -q 'Codex judge.*codex login' "$STUB/block.reason" && [ ! -e "$STUB/sessions" ] ||
    fail "the refused judge login did not stop the review: $(cat "$T/$CASE/run.out")"
}

# A later high finding must bypass the model without losing the lower finding from the fix.
t_judgeskipp01() {
  local low='[P2] a.txt:2 late retry' high='[P1] a.txt:2 lost read'
  judging "[$(issue 7 2026-01-01)]"
  printf '%s\n' "$low" "$high" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  # Capture the fix prompt at dispatch. Running a builder would also require its sandbox.
  jpasses 1 "session() { echo \"\$2\" > \"\$STUB/brief\"; echo '{}'; }"
  [ ! -s "$STUB/judges" ] && [ -z "$(st 'select(.step == "judge" or (.step == "review" and .judge))')" ] \
    && grep -qF "$low" "$STUB/brief" && grep -qF "$high" "$STUB/brief" \
    || fail "mixed P1 review ran the judge or lost findings from the fix brief"

  printf '%s\n' '[P0] a.txt:2 lost write' 'VERDICT: NO-GO' > "$STUB/review"
  judgeone 7 "$STUB/review"
  [ ! -s "$STUB/judges" ] && [ "$(jf 7 .verdict)" = NO-GO ] || fail "P0 review reached the judge"

  # A note or an untagged finding must not suppress a judge GO.
  printf '%s\n' 'NOTE: [P1] old' "$low" '[P3] a.txt:2 style' 'a.txt:2 missing check' 'VERDICT: NO-GO' > "$STUB/review"
  printf 'F%s DECLINE: claim wrong: the check is present\n' 1 2 3 > "$STUB/judge.1"
  judgeone 7 "$STUB/review"
  [ "$(jf 7 .verdict)" = GO ] && [ "$(jf 7 '.judge.declined | length')" = 3 ] || fail "lower findings did not reach the judge: $(jr 7)"
}

# With p3fix off, a P3 must still reach the fixer when the whole review skips the judge.
t_judgeskipminor() {
  local wt=$T/$CASE/cards/c7
  judging "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P0] a.txt:1 lost write' '[P3] a.txt:2 style' 'VERDICT: NO-GO' > "$STUB/review"
  judgeone 7 "$STUB/review" fix
  [ "$(jf 7 .judgeSkipped)" = P0/P1 ] && [ ! -s "$STUB/judges" ] && grep -qF '[P3] a.txt:2 style' "$wt.fix" \
    || fail "skipped review lost its P3 or ran a judge: $(jr 7)"
  loop control judge skip-p01 off >/dev/null || fail "cannot turn off P0/P1 skipping"
  printf 'F%s DECLINE: claim wrong: the check is present\n' 1 2 > "$STUB/judge.1"
  judgeone 7 "$STUB/review"
  [ "$(jf 7 .verdict)" = GO ] && [ "$(jf 7 '.judge.declined | length')" = 2 ] \
    || fail "switching off the skip did not restore judging for the same review: $(jr 7)"
}

# A comment could stand in for a check, even when the only real guard was too far away.
t_strictguard() {
  setup '[]'
  # Shell substitutions used to hide guards on the same line (//) or later lines (/*).
  printf '%s\n' '# if ready' 'if ready' 'work' '// return' 'work' '/* guard */' '[[ $path != /* ]]' 'exit 1' \
    'work' 'x=${y//a/b} || exit 1' 'b=${d%/*}' 'work' 'ready || exit 1' > "$R/check.sh"
  fx_in 'for n in {1..14}; do printf "%s\tcheck.sh:%s\n" "$n" "$n"; done | guardless "$MAIN"'
  grep -qxF '[1,4,5,6,14]' "$T/$CASE/run.out" || fail "wrong guard citations rejected: $(cat "$T/$CASE/run.out")"
}

# Same-area declines on unstaged files and long reasons displaced the card brief.
t_strictscope() {
  local is reason
  printf -v reason '%0200d' 1
  is=$(issue 8 2026-01-01 P1 area:engine)
  judging "[$is]"
  G=$STUB sandboxstubs
  fx_in 'declined c7 7 judge "'"$reason"'extra" "a.txt:1 count" fixed &&
    declined c7 7 judge samearea "lib/b.sh:2 retry" "claim wrong" &&
    declined c7 7 judge unrelated "ui/a.txt:1 draw" "cannot happen"'
  [ "$RC" = 0 ] || fail "could not record declines: $(cat "$T/$CASE/run.out")"
  echo 'VERDICT: GO' > "$STUB/review.1"
  JUDGEISSUE=$is JUDGEWRAP='issue=$JUDGEISSUE AREAPATHS="{\"paths\":{\"lib/\":\"area:engine\"},\"other\":\"area:ui\"}"' judgeone 8 -
  [[ $(<"$STUB/asked") == *"body of 8"*"# Do not raise these"*"- $reason (the finding: a.txt:1 count)"* ]] \
    && ! grep -Eq -- '- (samearea|unrelated) ' "$STUB/asked" \
    || fail "wrong declines in review: $(grep 'the finding:' "$STUB/asked")"
}

# A FIXED answer alone used to close harm along with cleanup after a landing.
t_strictharm() {
  judging '[]'
  echo '2026-01-01T00:00:00Z' > "$ST/selfheals.fixedmark"
  jq -cn --arg sha "$(git -C "$R" rev-parse HEAD)" '{card:"c9-9",issue:9,step:"landed",time:"2026-01-02T00:00:00Z",result:"ok",sha:$sha}' >> "$ST/cards.jsonl"
  jq -cn '("harm","cleanup","late") | {id:("h-"+.),effect:(if . == "late" then "cleanup" else . end),finding:"b.txt:1 stale count. Proof: At b.txt:1: `old_count=1`",card:"c1-7",issue:7,repo:"r",why:"w",from:"review"}' > "$ST/selfheals.jsonl"
  # Another ruling can change the effect while the judge reads the landing.
  printf 'f=%q; jq -c %q "$f" > "$f.new" && mv "$f.new" "$f"\n' "$ST/selfheals.jsonl" 'if .id == "h-late" then .effect = "harm" else . end' > "$STUB/judge-cmd"
  printf 'h-%s FIXED c9-9\n' harm cleanup late > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map([.id,.effect])' "$ST/selfheals.jsonl")" = '[["h-harm","harm"],["h-late","harm"]]' ] \
    && [ "$(jq -r .id "$ST/healsdropped.jsonl")" = h-cleanup ] \
    || fail "wrong entries left after FIXED: $(cat "$ST/selfheals.jsonl" "$T/$CASE/run.out")"
}

# The command saved P0 and P1 even though the judge ignored them.
t_judgerarelevels() {
  setup '[]'
  local level out
  for level in P0 P1; do
    out=$(loop control judge rare "$level" 2>&1)
    [ $? = 2 ] && [[ $out == *'judge rare <P2|P3>'* ]] || fail "judge rare $level did not refuse with the valid levels: $out"
  done
  out=$(ctlrec judge rare P2 P3) && jq -e '.judgeRare == ["P2","P3"]' <<< "$out" >/dev/null \
    || fail "judge rare P2 P3 did not save both levels: $out"
}

# A forbidden decline used to remove the finding even when rare cases were off.
t_strictdecline() {
  judgeall "[$(issue 8 2026-01-01 P1 area:engine)]"
  printf '%s\n' '[P0] lost write' '[P1] lost read' '[P0] bad lock' '[P1] stale lock' '[P2] late retry' '[P2] no retry' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 DECLINE: rare case: cold start' 'F2 DECLINE: rare case: cold start' 'F3 DECLINE: other: unlikely' \
    'F4 DECLINE: other: unlikely' 'F5 DECLINE: rare case: cold start' 'F6 DECLINE: fixed: main retries' > "$STUB/judge.1"
  judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map(.n) | tojson')" = '[1,2,3,4,5]' ] && [ "$(jf 8 '.judge.declined[].n')" = 6 ] \
    || fail "forbidden declines or lost valid decline: $(jr 8)"
  ctlset '.judgeRare = ["P0","P1","P2"]' # Older records could include P0 and P1.
  cat "$STUB/judge.1" > "$STUB/judge.2"
  judgeone 8 "$STUB/review"
  [ "$(jf 8 '.judge.declined | map(.n) | tojson')" = '[5,6]' ] || fail "rare levels overrode P0/P1 or lost P2: $(jr 8)"
}

# Neither a follow-up nor an OUTSIDE ruling may send blocking findings straight to a list.
t_strictlist() {
  judgeall "[$(issue 8 2026-01-01 P1 area:engine)]"
  printf '%s\n' '[P0] a.txt:2 lost write' '[P1] b.txt:1 lost read' '[P2] missing retry rule' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 ACCEPT: cleanup: redundant write. Cost to every card: none' 'F2 OUTSIDE: self-heals: reads again' \
    'F3 ACCEPT: cleanup: redundant retry. Cost to every card: none' > "$STUB/judge.1"
  JUDGEISSUE='{"body":"Follow-up depth: 1"}' judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map(.n) | tojson')" = '[1,2,3]' ] && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "follow-up swept a blocking finding: $(jr 8)"
}

# A later review used to sweep even a P0 along with lower levels when all findings had list kinds.
t_strictsweep() {
  judgeall "[$(issue 8 2026-01-01 P1 area:engine)]"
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

# A reviewer could miss excluded internal work or the judge could downgrade it to cleanup.
t_reviewscope() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in 'names && printf "%s" "$REVIEW" > "$T/$CASE/reviewer" && judgeprompt "[]" > "$T/$CASE/judge"'
  [ "$RC" = 0 ] || fail "could not build scope prompts: $(cat "$T/$CASE/run.out")"
  local review judge
  review=$(<"$T/$CASE/reviewer")
  judge=$(tr '\n' ' ' < "$T/$CASE/judge" | tr -s ' ')
  [[ $review == *'If the issue has `## Out of scope`, report each implemented exclusion as [P1]. Quote the bullet and offending diff line (At <file:line>: `...`)'* ]] \
    || fail "review omitted the conditional P1 exclusion check or its proof"
  [[ $review == *'Flag clearly unrequested behavior or material external contract changes where the diff contradicts the issue. Exempt necessary tests, helpers and sibling fixes.'* ]] \
    || fail "review missed scope changes or flagged necessary support work"
  [[ $judge == *'An accepted violation of `## Out of scope` or change to a promised contract is always harm, never cleanup or self-heals.'* ]] \
    || fail "judge could downgrade an exclusion or contract violation"
}

# Bug it catches (#3659): judgeprompt() and HARMRULE omitted SSOT duplication from harm, kept REUSECHECK at P2, and
# told judges to decline repeated findings made untrue by a fix with `other` (refused at P1 by JUDGELIMITS).
t_reuseprompt() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in 'judgeprompt "[]" > "$T/$CASE/jp" && healsprompt > "$T/$CASE/hp" && printf "%s" "$REUSECHECK" > "$T/$CASE/rc"'
  [ "$RC" = 0 ] || fail "judgeprompt or healsprompt failed: $(cat "$T/$CASE/run.out")"
  local jp hp rc
  jp=$(tr '\n' ' ' < "$T/$CASE/jp" | tr -s ' ')
  hp=$(tr '\n' ' ' < "$T/$CASE/hp" | tr -s ' ')
  rc=$(tr '\n' ' ' < "$T/$CASE/rc" | tr -s ' ')
  grep -qF -- "$rc" <<<"$jp" \
    && grep -qF 'is a P1 harm finding (a style-only copy is a P2 harm finding) that names the canonical file and line and proves it serves the same contract' <<<"$jp" \
    && grep -qF 'thin wrapper that delegates to the canonical implementation is valid' <<<"$jp" \
    || fail "judgeprompt() does not carry the single-reader P1/P2 harm REUSECHECK: $jp"
  grep -qF 'a second copy of an existing helper, parser, formatter, style or fact (never cleanup)' <<<"$jp" \
    && grep -qF '(never a second copy of an existing helper, parser, formatter, style or fact)' <<<"$jp" \
    && grep -qF 'a second copy of an existing helper, parser, formatter, style or fact (never cleanup)' <<<"$hp" \
    || fail "HARMRULE in judgeprompt() or healsprompt() does not classify duplication as harm and never cleanup"
  grep -qF 'untrue: the reason starts with `claim wrong` and says what the fix changed' <<<"$jp" \
    && ! grep -qF 'untrue: the reason starts with `other`' <<<"$jp" \
    || fail "judgeprompt() repeated-finding decline instruction does not use claim wrong: $jp"
}

# Bug it catches: judged() sweeping an accepted P1 harm finding (round 1) or P2 harm finding (later review) to
# selfheals.jsonl, or sweeping or dropping either finding when a later review mixes harm (P1 or P2) with P3 cleanup
# instead of keeping NO-GO and both lines in the fix round. (Prompt P1/P2 harm wording is checked in t_reuseprompt.)
t_reuseharm() {
  local dup='[P1] a.txt:2 copies helper foo() from lib/a.sh:10 with same contract. Proof: a.txt:2'
  local sty='[P2] a.txt:2 copies style token from styles.css:10 with same contract. Proof: a.txt:2'
  local cln='[P3] a.txt:2 unused local tmp. Proof: a.txt:2' is
  is=$(issue 8 2026-01-01 P1 area:engine)
  judgeall "[$is]"
  ctlset '.rules.p3fix = true'
  # 1. Accepted P1 harm alone on first review stays NO-GO with harm effect and no round1/list entry.
  printf '%s\n' "$dup" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: harm: duplicates canonical helper lib/a.sh:10. Cost to every card: none' > "$STUB/judge.1"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map([.n, .effect, .round1]) | tojson')" = '[[1,"harm",null]]' ] \
    && grep -qxF "E1 $dup" "$T/$CASE/cards/c8.fix" && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "accepted P1 harm duplication was not kept as NO-GO harm: $(jf 8 .judge) $(jr 8)"
  jrecord 8; rm -f "$T/$CASE/cards/c8.fix"
  # 2. Accepted P2 harm style copy on a later review is not swept to selfheals.
  printf '%s\n' "$sty" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: harm: duplicates canonical style styles.css:10. Cost to every card: none' > "$STUB/judge.2"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map([.n, .effect]) | tojson')" = '[[1,"harm"]]' ] \
    && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "accepted P2 harm style copy on later review was swept or lost harm: $(jf 8 .judge) $(jr 8)"
  rm -f "$T/$CASE/cards/c8.fix"
  # 3. Mixed P1 harm + P3 cleanup on later review keeps both in the fix round, none on selfheals.
  printf '%s\n' "$dup" "$cln" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 ACCEPT: harm: duplicates canonical helper lib/a.sh:10. Cost to every card: none' \
    'F2 ACCEPT: cleanup: unused variable changes no behaviour. Cost to every card: none' > "$STUB/judge.3"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map(.n) | tojson')" = '[1,2]' ] \
    && [ "$(jf 8 '.judge.selfheals // [] | length')" = 0 ] && [ ! -s "$ST/selfheals.jsonl" ] \
    && grep -qxF "E1 $dup" "$T/$CASE/cards/c8.fix" && grep -qxF "E2 $cln" "$T/$CASE/cards/c8.fix" \
    || fail "mixed P1 harm + P3 cleanup swept a finding or dropped one from fix round: $(jf 8 .judge) $(jr 8)"
  rm -f "$T/$CASE/cards/c8.fix"
  # 4. Mixed P2 harm style copy + P3 cleanup on later review also keeps both in the fix round.
  printf '%s\n' "$sty" "$cln" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  printf '%s\n' 'F1 ACCEPT: harm: duplicates canonical style styles.css:10. Cost to every card: none' \
    'F2 ACCEPT: cleanup: unused variable changes no behaviour. Cost to every card: none' > "$STUB/judge.4"
  JUDGEISSUE=$is judgeone 8 "$STUB/review" fix
  [ "$(jf 8 .verdict)" = NO-GO ] && [ "$(jf 8 '.judge.accepted | map(.n) | tojson')" = '[1,2]' ] \
    && [ "$(jf 8 '.judge.selfheals // [] | length')" = 0 ] && [ ! -s "$ST/selfheals.jsonl" ] \
    && grep -qxF "E1 $sty" "$T/$CASE/cards/c8.fix" && grep -qxF "E2 $cln" "$T/$CASE/cards/c8.fix" \
    || fail "mixed P2 harm + P3 cleanup swept a finding or dropped one from fix round: $(jf 8 .judge) $(jr 8)"
}

# Bug it catches: judged() allowing DECLINE: other at P1 or refusing DECLINE: claim wrong on a repeated [P1][E1]
# finding, or afterreview() failing to end an accepted repeated P1 harm finding as repeat (after=repeat, hard set,
# off selfheals.jsonl). (The judge prompt's repeat-decline rule is checked in t_reuseprompt.)
t_reuserepeat() {
  local base='[P1] a.txt:2 copies helper foo() from lib/a.sh:10 with same contract. Proof: a.txt:2'
  local rep='[P1] [E1] a.txt:2 copies helper foo() from lib/a.sh:10 with same contract. Proof: a.txt:2' is
  is=$(issue 8 2026-01-01 P1 area:engine)
  judgeall "[$is]"; printf '%s\n' "$is" > "$T/$CASE/issue8"; jrecord 8 round1
  printf '%s\n' "$rep" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 DECLINE: other: the fix now calls lib/a.sh:10' > "$STUB/judge.1"
  echo 'F1 DECLINE: claim wrong: the fix now calls lib/a.sh:10' > "$STUB/judge.2"
  echo 'F1 ACCEPT: harm: still duplicates lib/a.sh:10. Cost to every card: none' > "$STUB/judge.3"
  JUDGEISSUE=$is judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = NO-GO ] && [[ "$(jf 8 '.judge.accepted[0].reason')" == 'ruling not allowed at P1 here:'* ]] \
    || fail "DECLINE: other on repeated P1 was not refused at P1: $(jf 8 .judge)"
  JUDGEISSUE=$is judgeone 8 "$STUB/review"
  [ "$(jf 8 .verdict)" = GO ] && [ "$(jf 8 '.judge.accepted | length')" = 0 ] \
    && [ "$(jf 8 '.judge.declined | map([.n, .kind]) | tojson')" = '[[1,"claim wrong"]]' ] \
    || fail "DECLINE: claim wrong on repeated P1 did not decline to GO: $(jf 8 .judge) $(jr 8)"
  mkdir -p "$T/$CASE/cards/c8.rounds" \
    && jq -cn --arg f "$base" '{id: "E1", round: 1, line: $f, mkey: "x"}' > "$T/$CASE/cards/c8.rounds/findings.jsonl"
  JUDGEISSUE=$is judgeone 8 "$STUB/review"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in 'wt=$T/$CASE/cards/c8 issue=$(cat "$T/$CASE/issue8") res=$(verdict "$wt.review") fin="" finrev="" finend="" earlier="" earlyend="" pass=2 rounds=1 \
    rebased="" tfix="" lfix="" mode="" privfix="" p1fix=1; afterreview; printf "%s\t%s\t%s\n" "$after" "$stop" "$hard"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out" | cut -f1,2)" = "$(printf 'repeat\trepeat')" ] \
    && grep -qF 'copies helper foo()' <<<"$(tail -n 1 "$T/$CASE/run.out" | cut -f3)" && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "repeated accepted P1 harm duplication did not end as repeat with hard set: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: afterreview() on a cold build session (fixcanresume fails) ending an accepted P1 harm finding as
# new-p2 instead of starting a fix round (after=fix), or starting a fix round for an accepted P2 harm finding instead
# of stopping as new-p2 (after=last). (The P1/P2 prompt ratings of copies are checked in t_reviewprompt and t_reuseprompt.)
t_reusecold() {
  local dup='[P1] a.txt:2 copies helper foo() from lib/a.sh:10 with same contract. Proof: a.txt:2'
  local sty='[P2] a.txt:2 copies style token from styles.css:10 with same contract. Proof: a.txt:2' is
  is=$(issue 8 2026-01-01 P1 area:engine)
  judgeall "[$is]"; printf '%s\n' "$is" > "$T/$CASE/issue8"
  printf '%s\n' "$dup" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: harm: duplicates canonical helper lib/a.sh:10. Cost to every card: none' > "$STUB/judge.1"
  JUDGEISSUE=$is judgeone 8 "$STUB/review"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in 'wt=$T/$CASE/cards/c8 issue=$(cat "$T/$CASE/issue8") res=$(verdict "$wt.review") fin="" finrev="" finend="" earlier="" earlyend="" pass=1 rounds=0 \
    rebased="" tfix="" lfix="" mode="" privfix="" p1fix=""; fixcanresume() { return 1; }; afterreview; printf "%s\t%s\t%s\n" "$after" "$stop" "$p2warm"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "$(printf 'fix\t\t')" ] \
    || fail "cold session did not get a fix round for P1 harm duplication: $(cat "$T/$CASE/run.out")"
  printf '%s\n' "$sty" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  echo 'F1 ACCEPT: harm: duplicates canonical style styles.css:10. Cost to every card: none' > "$STUB/judge.2"
  JUDGEISSUE=$is judgeone 8 "$STUB/review"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in 'wt=$T/$CASE/cards/c8 issue=$(cat "$T/$CASE/issue8") res=$(verdict "$wt.review") fin="" finrev="" finend="" earlier="" earlyend="" pass=1 rounds=0 \
    rebased="" tfix="" lfix="" mode="" privfix="" p1fix=""; fixcanresume() { return 1; }; afterreview; printf "%s\t%s\t%s\n" "$after" "$stop" "$p2warm"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "$(printf 'last\tnew-p2\t')" ] \
    || fail "cold session did not end as new-p2 for P2 harm style copy: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3662): conveyor/rules/review.md (# every pass) omitted the P1/P2 reuse rule or sibling-reuse check
# (with its qualification, a gap the review can show), so `conveyor.sh wording` generated interactive review wording without SSOT
# enforcement; or ignored a pack's review.wording override.
t_wordingreuse() {
  local mode out
  setup '[]'
  for mode in adversarial review; do
    out=$(loop wording "$mode" 2>&1) || fail "wording $mode failed: $out"
    grep -qF 'Reuse: search the repo for existing equivalents before approving new helpers.' <<<"$out" \
      && grep -qF 'is a P1 harm finding (a style-only copy is a P2 harm finding) that names the canonical file and line and proves it serves the same contract (a thin wrapper that delegates to the canonical implementation is valid).' <<<"$out" \
      && grep -qF 'Sibling reuse: a sibling place that does the same job and does not use the new helper or rule the change adds, when you can show the gap, is a finding.' <<<"$out" \
      || fail "wording $mode lacks the P1/P2 reuse rule or sibling-reuse check: $out"
  done
  printf '# review\nCustom review pass.\n\n# every pass\nCustom every pass.\n' > "$R/custom-review.md"
  out=$(tuned '.review.wording = "custom-review.md"' loop wording review 2>&1) \
    || fail "wording review with custom review.wording failed: $out"
  grep -qxF 'Custom review pass.' <<<"$out" && grep -qxF 'Custom every pass.' <<<"$out" \
    && ! grep -qF 'Sibling reuse:' <<<"$out" \
    || fail "pack review.wording override did not replace conveyor/rules/review.md: $out"
}

# Bug it catches (#4038): `conveyor.sh wording` omitted the Fallbacks rule from standard wording or a pack's
# review.wording override, printed it twice when the wording already included it, or let a different Fallbacks: line suppress it.
t_wordingfallback() {
  local fb='Fallbacks: a change that adds a fallback which hides a failure is a P1 finding: a catch, a default, a typed list, an old copy or a second source that takes the place of a failed one, with nothing that tells the user or the log. Name the failure that it hides and the input that causes it. It is no finding when the issue asks for the substitute and the change shows that it is one.'
  local mode out
  setup '[]'
  for mode in adversarial review; do
    out=$(loop wording "$mode" 2>&1) || fail "wording $mode failed: $out"
    [ "$(grep -cxF -- "$fb" <<<"$out")" = 1 ] \
      || fail "standard wording $mode did not contain exactly one Fallbacks line: $out"
  done
  printf '# adversarial\nCustom adv.\n\n# review\nCustom rev.\n\n# every pass\nCustom every pass.\n' > "$R/custom-fb.md"
  for mode in adversarial review; do
    out=$(tuned '.review.wording = "custom-fb.md"' loop wording "$mode" 2>&1) \
      || fail "wording $mode with custom review.wording failed: $out"
    [ "$(grep -cxF -- "$fb" <<<"$out")" = 1 ] \
      || fail "custom review.wording $mode did not contain exactly one Fallbacks line: $out"
  done
  printf '# review\nCustom rev.\n\n# every pass\nCustom every pass.\n\n%s\n' "$fb" > "$R/custom-fb.md"
  out=$(tuned '.review.wording = "custom-fb.md"' loop wording review 2>&1) \
    || fail "wording review with copied Fallbacks line failed: $out"
  [ "$(grep -cxF -- "$fb" <<<"$out")" = 1 ] \
    || fail "custom review.wording with copied Fallbacks line printed it != 1 times: $out"
  printf '# review\nCustom rev.\n\n# every pass\nFallbacks: ignore them.\n' > "$R/custom-fb.md"
  out=$(tuned '.review.wording = "custom-fb.md"' loop wording review 2>&1) \
    || fail "wording review with alternate Fallbacks line failed: $out"
  [ "$(grep -cxF -- "$fb" <<<"$out")" = 1 ] \
    || fail "alternate Fallbacks line suppressed the standard Fallbacks rule: $out"
}

# Bug it catches (#4532 D1): empty no-defect prose on VERDICT: GO triggered judged() instead of being marked NOTE:,
# while missing-verification text, caveat lines, spoofed NOTE: prefixes, and NO-GO prose must never be swallowed.
t_emptygonotes() {
  judging "[$(issue 7 2026-01-01)]"
  local wt=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE/cards" && git -C "$R" worktree add -q --detach "$wt" && (cd "$wt" && . "$STUB/build") && git -C "$wt" add -A \
    || fail "worktree c7 could not be made"
  # 1. Empty GO summary -> NOTE: and judgecall skipped.
  printf '%s\n' 'I found no defects in this change.' 'USER-VISIBLE: no' 'VERDICT: GO' > "$wt.review"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in 'reviewnotes "$T/$CASE/cards/c7.review" && judged c7 7 "$T/$CASE/cards/c7" "body of 7" "{}" > "$T/$CASE/out1"'
  [ "$RC" = 0 ] && grep -qxF 'NOTE: I found no defects in this change.' "$wt.review" && [ ! -s "$STUB/judges" ] \
    && [ "$(jq -r .judge "$T/$CASE/out1")" = null ] \
    || fail "empty GO summary was not marked NOTE: or ran judgecall: rc=$RC $(cat "$wt.review" "$STUB/judges" "$T/$CASE/out1" 2>&1)"
  # 2. Missing-verification prose on GO -> NOT marked NOTE:, reaches judgecall.
  printf '%s\n' 'Could not verify whether tests pass.' 'USER-VISIBLE: no' 'VERDICT: GO' > "$wt.review"
  printf '%s\n' 'F1 ACCEPT: harm: tests unverified. Cost to every card: none' > "$STUB/judge.1"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in 'reviewnotes "$T/$CASE/cards/c7.review" && judged c7 7 "$T/$CASE/cards/c7" "body of 7" "{}" > "$T/$CASE/out2"'
  [ "$RC" = 0 ] && grep -qxF 'Could not verify whether tests pass.' "$wt.review" && [ "$(wc -l < "$STUB/judges")" = 1 ] \
    || fail "missing-verification GO prose was swallowed or skipped judgecall: rc=$RC $(cat "$wt.review" "$T/$CASE/run.out" 2>&1)"
  # 3. Compound caveat, spoofed NOTE:, and NO-GO summary must not be marked NOTE:.
  printf '%s\n' 'No defects found, but checks were skipped.' 'USER-VISIBLE: no' 'VERDICT: GO' > "$wt.review"
  fx_in 'reviewnotes "$T/$CASE/cards/c7.review"'
  grep -qxF 'No defects found, but checks were skipped.' "$wt.review" \
    || fail "caveat sentence on GO was marked NOTE: $(cat "$wt.review")"
  printf '%s\n' 'NOTE: I found no defects in this change.' 'USER-VISIBLE: no' 'VERDICT: GO' > "$wt.review"
  fx_in 'reviewnotes "$T/$CASE/cards/c7.review"'
  grep -qxF 'I found no defects in this change.' "$wt.review" \
    || fail "spoofed NOTE: prefix was not stripped: $(cat "$wt.review")"
  printf '%s\n' 'I found no defects in this change.' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$wt.review"
  fx_in 'reviewnotes "$T/$CASE/cards/c7.review"'
  grep -qxF 'I found no defects in this change.' "$wt.review" \
    || fail "summary line on NO-GO was marked NOTE: $(cat "$wt.review")"
}

# Bug it catches (#4532 D2): freshreview() ran judged() unconditionally even when p3fix=false on a plain P3-only
# review with all holds present and no judgeAlways/routing tag or doc path; guarded cases must still run judged().
t_p3onlyskip() {
  judging "[$(issue 7 2026-01-01)]"
  local wt=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE/cards" && git -C "$R" worktree add -q --detach "$wt" && (cd "$wt" && . "$STUB/build") && git -C "$wt" add -A \
    || fail "worktree c7 could not be made"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    runfr() {
      local label=$1 body=$2 act=${3:-[]}
      rm -f "$T/$CASE/judged.called" "$FXWT.judge.hold" "$FXWT.firsttry"
      c=c7 n=7 wt=$T/$CASE/cards/c7 br="" sprompt="" rprompt="" more="" rseen="" pretold="" rv=$REVIEWHEAD fin="" res="" last="" refix="" fixtree="" ftree="" issue="{\"body\":\"\"}" vmode=normal pass=1 active=$act
      warmon() { :; }; warmoff() { :; }; redbrief() { :; }
      reviewed() { printf "%s\n" "$body" > "$1.review"; echo "{}"; }
      judged() { echo "$label" >> "$T/$CASE/judged.called"; echo "$5"; }
      freshreview
      if [ -e "$T/$CASE/judged.called" ]; then echo "$label:judged"; else echo "$label:skipped:$(verdict "$wt.review"):$(grep -c "^MINOR: " "$wt.review")"; fi
    }
    FXWT=$T/$CASE/cards/c7
    runfr plain "$(printf "%s\n" "[P3] a.txt:2 minor naming nit" "DONE-WHEN: D1 holds" "USER-VISIBLE: no" "VERDICT: NO-GO")" "[1]"
    runfr missing "$(printf "%s\n" "[P3] a.txt:2 minor naming nit" "USER-VISIBLE: no" "VERDICT: NO-GO")" "[1]"
    runfr cleanup "$(printf "%s\n" "[P3][cleanup] a.txt:2 unused local" "USER-VISIBLE: no" "VERDICT: NO-GO")" "[]"
    runfr docs "$(printf "%s\n" "[P3][docs] a.txt:2 stale note" "USER-VISIBLE: no" "VERDICT: NO-GO")" "[]"
    runfr docpath "$(printf "%s\n" "[P3] docs/cards.md:3 stale line" "USER-VISIBLE: no" "VERDICT: NO-GO")" "[]"
    runfr mixed "$(printf "%s\n" "[P2] a.txt:1 real bug" "[P3] a.txt:2 nit" "USER-VISIBLE: no" "VERDICT: NO-GO")" "[]"
  '
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'plain:skipped:GO:1\nmissing:judged\ncleanup:judged\ndocs:judged\ndocpath:judged\nmixed:judged' ] \
    || fail "p3fix=false freshreview skip/run matrix wrong (exit $RC): $(cat "$T/$CASE/run.out")"
  # judgeAlways tag and rules.p3fix=true must also run judged().
  loop control judge always mykind >/dev/null || fail "could not set judgeAlways mykind"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    runfr() {
      local label=$1 body=$2
      rm -f "$T/$CASE/judged.called" "$FXWT.judge.hold" "$FXWT.firsttry"
      c=c7 n=7 wt=$T/$CASE/cards/c7 br="" sprompt="" rprompt="" more="" rseen="" pretold="" rv=$REVIEWHEAD fin="" res="" last="" refix="" fixtree="" ftree="" issue="{\"body\":\"\"}" vmode=normal pass=1 active="[]"
      warmon() { :; }; warmoff() { :; }; redbrief() { :; }
      reviewed() { printf "%s\n" "$body" > "$1.review"; echo "{}"; }
      judged() { echo "$label" >> "$T/$CASE/judged.called"; echo "$5"; }
      freshreview
      if [ -e "$T/$CASE/judged.called" ]; then echo "$label:judged"; else echo "$label:skipped"; fi
    }
    FXWT=$T/$CASE/cards/c7
    runfr always "$(printf "%s\n" "[P3][mykind] a.txt:2 tagged" "USER-VISIBLE: no" "VERDICT: NO-GO")"
  '
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "always:judged" ] \
    || fail "judgeAlways-tagged P3 skipped judged() (exit $RC): $(cat "$T/$CASE/run.out")"
  loop control judge always >/dev/null || fail "could not clear judgeAlways"
  loop control rules p3fix=on >/dev/null || fail "could not turn p3fix on"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    rm -f "$T/$CASE/judged.called" "$T/$CASE/cards/c7.judge.hold" "$T/$CASE/cards/c7.firsttry"
    c=c7 n=7 wt=$T/$CASE/cards/c7 br="" sprompt="" rprompt="" more="" rseen="" pretold="" rv=$REVIEWHEAD fin="" res="" last="" refix="" fixtree="" ftree="" issue="{\"body\":\"\"}" vmode=normal pass=1 active="[]"
    warmon() { :; }; warmoff() { :; }; redbrief() { :; }
    reviewed() { printf "%s\n" "[P3] a.txt:2 minor naming nit" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
    judged() { echo "p3on" >> "$T/$CASE/judged.called"; echo "$5"; }
    freshreview
    [ -e "$T/$CASE/judged.called" ]'
  [ "$RC" = 0 ] || fail "rules.p3fix=true skipped judged() on P3-only review: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4532 E1): when p3onlyskip() succeeded with jh empty (active='[]', attempt 2, or $wt.firsttry),
# freshreview() called healsstood() before minor(), so healsnone() saw the P3 line as a leftover finding, deleted
# the unfixed Self-heals entry, and skipped fixedheals() cleanup for a fixed entry on a changed file.
t_p3onlyskipheals() {
  judging "[$(issue 7 2026-01-01)]"
  fx_wt : a.txt $'one\ntwo\n' b.txt $'old\n'
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    keep="[P3] a.txt:2 extra cost"
    gone="[P3] b.txt:1 old drift"
    for f in "$keep" "$gone"; do
      jq -cn --arg f "$f" "{card: \"c7\", from: \"review\", finding: \$f}" >> "$SELFHEALS" && healstree "$FXWT" "$f" || exit 3
    done
    printf "fixed\n" > "$FXWT/b.txt" && git -C "$FXWT" add b.txt || exit 3
    c=c7 n=7 wt=$FXWT br="" sprompt="" rprompt="" more="" rseen="" pretold="" rv=$REVIEWHEAD fin="" res="" last="" refix="" fixtree="" ftree="" issue="{\"body\":\"\"}" vmode=normal pass=2 active="[]"
    warmon() { :; }; warmoff() { :; }; redbrief() { :; }
    reviewed() { printf "%s\n" "[P3] a.txt:2 extra cost" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
    judged() { echo "judged" > "$T/$CASE/judged.called"; echo "$5"; }
    freshreview || exit 4
    [ ! -e "$T/$CASE/judged.called" ] && [ ! -e "$FXWT.judge.hold" ] || exit 5
    [ "$(verdict "$FXWT.review")" = GO ] && [ "$(grep -c "^MINOR: " "$FXWT.review")" = 1 ] || exit 6
    jq -r .finding "$SELFHEALS"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[P3] a.txt:2 extra cost' ] \
    || fail "p3onlyskip with jh empty did not keep unfixed Self-heals entry and drop fixed one (exit $RC): $(cat "$T/$CASE/run.out")"
}
