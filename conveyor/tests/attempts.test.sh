#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: the attempts record of an issue (#1820, lib/attempts.sh): what each earlier attempt tried and how it
# ended, written when a fix round ends, a Test step fails and a card blocks, and given to the next fix round, Test-step
# fix, retried card and follow-up card.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/redcycle.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# att_fix <pass> <reply> <review line> <prompt file> [<card prompt>]: afterreview() and cardfix() of card c7 (issue 7)
# on the review beside $W, as card() calls them after review <pass>: its fix session is stubbed to keep its prompt in
# <prompt file>, reply <reply> in its output and change a.txt; the review line (rline) carries the judge's reasons.
# checked() is stubbed to replace that output, as its Done-when or checks fix session does: the round's approach is
# its own reply all the same. With ACHECK=1, checked() fails, as it does when it blocks the card.
att_fix() {
  rm -f "${T:?}/${CASE:?}/go"
  AREPLY=$2 ARL=$3 APF=$4 ASP=${5:-} ACHECK=${ACHECK:-0} FXWT=$W afterrun "$(issue 7 2026-01-01)" "pass=$1" \
    'c=c7 n=7 rline=$ARL fixed=0 sprompt=$ASP br=""; checked() { jq -cn "{type: \"result\", result: \"CHECK-REPLY\"}" > "$3.out"; return "$ACHECK"; }
    session() { printf "%s\n" "$2" > "$APF"; jq -cn --arg r "$AREPLY" "{type: \"result\", result: \$r}" > "$1.out"; echo fixed >> "$1/a.txt"; }
    cardfix; echo "${go:-}" > "$T/$CASE/go"'
  { [ "${ACHECK:-0}" != 0 ] || [ "$(cat "$T/$CASE/go" 2>/dev/null)" = next ]; } && [ -s "$4" ] || fail "cardfix() on the review '$(tr '\n' ' ' < "$W.review")' started no fix session: $AFTER $(cat "$T/$CASE/run.out")"
}
# att_wt: the worktree $W of card c7, a.txt of 20 lines committed, and the review beside it of one P1 finding at
# a.txt:9, which ATTJUDGE (a review line) has the judge accept with its reason JUDGE-ONE.
att_wt() {
  setup "[$(issue 7 2026-01-01)]"
  W=$T/$CASE/w; mkdir -p "$W" && git -C "$W" init -q && seq 1 20 | sed 's/^/line /' > "$W/a.txt" && git -C "$W" add -A \
    && git -C "$W" -c user.name=t -c user.email=t@example.com commit -qm a || fail "the worktree could not be made"
  printf '%s\n' '[P1] a.txt:9 the guard reads a stale flag' 'VERDICT: NO-GO' > "$W.review"
  ATTJUDGE=$(jq -cn '{judge: {accepted: [{finding: "[P1] a.txt:9 the guard reads a stale flag", reason: "JUDGE-ONE: the flag is set before the lock", cost: "small"}]}}')
}

# Bug it catches: a second fix round was told nothing of the first one, so it could try the same approach again. The
# entry cardfix() writes when round 1 ends holds that round's reply (its approach) and the judge's reason for the
# finding it fixed; round 2's prompt holds both. Also catches: the section the brief got when it was made (carried())
# left in the prompt beside the new one, so the fix read a stale record twice.
t_attemptsfix() {
  local l
  att_wt
  att_fix 1 'APPROACH-ONE: recorded the flag where the lock writes it' "$ATTJUDGE" "$T/$CASE/p1"
  ! grep -qF '# Earlier attempts at this issue' "$T/$CASE/p1" || fail "round 1's prompt holds an attempts section, with no attempt recorded: $(cat "$T/$CASE/p1")"
  printf '%s\n' '[P1] a.txt:12 a new bug' 'VERDICT: NO-GO' > "$W.review"
  att_fix 2 'APPROACH-TWO' '' "$T/$CASE/p2" $'brief start\n\n# Earlier attempts at this issue\nSTALE-ENTRY\n# End of the earlier attempts\n\nbrief end'
  for l in '## fix round 1 of card c7' 'Outcome: review 1 said NO-GO' 'Approach: APPROACH-ONE: recorded the flag where the lock writes it' \
    '- E1: JUDGE-ONE: the flag is set before the lock' "Diff: $W.rounds/1.diff" 'brief end'; do
    grep -qxF -- "$l" "$T/$CASE/p2" || fail "round 2's prompt (after round 1 replied 'APPROACH-ONE...' and the judge kept E1 for 'JUDGE-ONE...') lacks the line '$l': $(cat "$T/$CASE/p2")"
  done
  [ "$(grep -c '^# Earlier attempts at this issue$' "$T/$CASE/p2")" = 1 ] && ! grep -qF STALE-ENTRY "$T/$CASE/p2" \
    || fail "round 2's prompt, its card prompt holding a stale attempts section, kept that section: $(cat "$T/$CASE/p2")"
}

# Bug it catches: a comment put on cardfix()'s line before `[ -z "$rep" ] || more=...again "$rep"` (card.sh) made that
# call part of the comment, so the real fix prompt after a review that repeats a finding lost the earlier proof and diff.
t_attemptsagain() {
  att_wt
  # A P2 back beside a new P1 goes to a fix round (a P1 back ends the loop, as does a P2 alone).
  printf '%s\n' '[P2] a.txt:9 a nit' '[P1] a.txt:3 a bug' 'VERDICT: NO-GO' > "$W.review"
  att_fix 1 'APPROACH-ONE' '' "$T/$CASE/p1"
  printf '%s\n' '[P2] a.txt:9 a nit' '[P1] a.txt:12 a new bug' 'VERDICT: NO-GO' > "$W.review"
  att_fix 2 'APPROACH-TWO' '' "$T/$CASE/p2"
  grep -qx '# These findings came back after a fix round for them' "$T/$CASE/p2" && grep -qx '## \[P2\] a.txt:9 a nit' "$T/$CASE/p2" \
    || fail "round 2's prompt, after review 2 gave the round-1 finding at a.txt:9 again, does not say it came back: $(cat "$T/$CASE/p2")"
}

# Bug it catches: when the checks after a review fix (checked(): the Done-when check and its own fix) blocked the
# card, the record lost that fix's approach and the judge's reasons, as cardfix() wrote the entry only after them.
t_attemptscheck() {
  att_wt
  ACHECK=1 att_fix 1 'APPROACH-ONE' "$ATTJUDGE" "$T/$CASE/p1"
  [ "$(jq -c 'select(.kind == "fix") | [.card, .round, .approach, .outcome, .findings]' "$ST/attempts/7.jsonl" 2>/dev/null)" \
    = '["c7",1,"APPROACH-ONE","review 1 said NO-GO",[{"id":"E1","reason":"JUDGE-ONE: the flag is set before the lock"}]]' ] \
    || fail "a review fix of #7 (reply APPROACH-ONE, E1 kept by the judge for JUDGE-ONE) whose checks blocked the card left no fix entry with both: $(cat "$ST/attempts/7.jsonl" 2>&1)"
}

# Bug it catches: the failure after the last Test-step fix round blocked the card with no testfix entry, and the block
# entry held only the end of the output, not the failing cases. The fixture is redcycle() (redcycle.test.sh): card cA
# at its last fix round (tfix TESTFIXES) fails its own case again; block() is stubbed to make the call to
# blockattempt() it makes, as the real one also posts, moves and records the card's evidence.
t_attemptstestblock() {
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  redcycle 'a.test: one' '{"files": [{"file": "a.test", "cases": [{"name": "one"}]}]}' \
    'tfix=$TESTFIXES; echo "TESTFIXES=$TESTFIXES"; keepbody() { :; }; block() { blockattempt "$(attemptkey "$2" "$1")" "$1" "$3" "$4"; echo "blocked: $4" | head -n 1; }
    jq -cn "{type: \"result\", result: \"LAST-FIX-REPLY\"}" > "$wt.out"; printf "%s\n" "not ok 1 one" "TEST-TAIL" > "$wt.test"'
  grep -q '^blocked: the changed tests failed again' "$T/$CASE/run.out" || fail "cA at its last Test-step fix round did not block: $(tr '\n' '|' < "$T/$CASE/run.out")"
  [ "$(jq -sc --argjson t "$(sed -n 's/^TESTFIXES=//p' "$T/$CASE/run.out")" \
    'map([.kind, .round, .approach, (.tests | contains("- a.test: one") and contains("TEST-TAIL"))]) == [["testfix", $t + 1, "LAST-FIX-REPLY", true], ["block", 0, "LAST-FIX-REPLY", true]]' "$ST/attempts/cA.jsonl" 2>&1)" = true ] \
    || fail "the failure of a.test: one after cA's last fix round did not write a testfix entry then a block entry, each with the case: $(cat "$ST/attempts/cA.jsonl" 2>&1)"
}

# Bug it catches: a card with no GitHub issue given back by `retry <card id>` (a new card, issue 0) was told nothing
# of the attempts of the card before it: their record was under the old card id, and its brief read no record.
t_attemptsgivenback() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  FXWT=$T/$CASE/none fx_in 'mkdir -p "${TACARDS%/*}" && echo "{\"cards\": [{\"id\": \"p1\", \"card\": \"cOLD-0\"}]}" > "$TACARDS" || exit 3
    attempt "$(attemptkey 0 cOLD-0)" "{\"card\": \"cOLD-0\", \"kind\": \"block\", \"outcome\": \"OLD-BLOCK\"}" || exit 3
    echo "{\"cards\": [{\"id\": \"p1\", \"card\": \"cNEW-0\", \"was\": [\"cOLD-0\"]}]}" > "$TACARDS" || exit 3
    carried 0 "$CARDS/none" cNEW-0 > "$T/$CASE/brief"; fixprompt "card prompt" "E1 x" "" "$(attemptkey 0 cNEW-0)" > "$T/$CASE/fix"'
  [ "$RC" = 0 ] || fail "the record of cOLD-0 could not be written or read: $(cat "$T/$CASE/run.out")"
  grep -qxF 'Outcome: OLD-BLOCK' "$T/$CASE/brief" && grep -qxF 'Outcome: OLD-BLOCK' "$T/$CASE/fix" \
    || fail "card cNEW-0, given back from cOLD-0 (blocked: OLD-BLOCK), lacks that attempt in its brief or its fix prompt: $(cat "$T/$CASE/brief" "$T/$CASE/fix")"
}

# Bug it catches: `retry` of a blocked main-red fix card lost its attempts: redpick() gave the commit's new card an id
# with no link to the old one, so its brief and fix prompts read a record of their own while the block (and a
# --fresh line) stayed under the old card. The entry names cOLD-0 then cMID-0, both given back (no lines), so the
# new card is the third of the commit: its key is still the first card's.
t_attemptsredback() {
  local s
  setup '[]'; s=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg s "$s" '{reds: [{sha: $s, card: "cMID-0", was: ["cOLD-0"], cases: [{case: "lib/tests/x.test.sh: t_one", files: ["lib/tests/x.test.sh"], by: "c1", last: ""}]}]}' > "$ST/mainred.json"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  FXWT=$T/$CASE/none fx_in 'attempt "$(attemptkey 0 cOLD-0)" "{\"card\": \"cOLD-0\", \"kind\": \"block\", \"outcome\": \"OLD-BLOCK\"}" || exit 3
    c=$(locked redpick) && c=${c%% *} && [ -n "$c" ] && [ "$c" != cMID-0 ] || exit 4; echo "card $c key $(attemptkey 0 "$c")"
    carried 0 "$CARDS/none" "$c" > "$T/$CASE/brief"; fixprompt "card prompt" "E1 x" "" "$(attemptkey 0 "$c")" > "$T/$CASE/fix"'
  [ "$RC" = 0 ] && grep -qx 'card c[0-9]\{8\}T[0-9]\{6\}-.*-0 key cOLD-0' "$T/$CASE/run.out" \
    || fail "redpick(), picking main's commit again after cOLD-0 and cMID-0 were given back, gave a card whose attempts key is not cOLD-0 (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$ST/mainred.json")"
  [ "$(jq -c '.reds[0].was' "$ST/mainred.json")" = '["cOLD-0","cMID-0"]' ] \
    || fail "redpick(), replacing given-back card cMID-0 (was: cOLD-0), did not keep both in the entry's was: $(cat "$ST/mainred.json")"
  grep -qxF 'Outcome: OLD-BLOCK' "$T/$CASE/brief" && grep -qxF 'Outcome: OLD-BLOCK' "$T/$CASE/fix" \
    || fail "the new main-red fix card, given back from cOLD-0 (blocked: OLD-BLOCK), lacks that attempt in its brief or its fix prompt: $(cat "$T/$CASE/brief" "$T/$CASE/fix")"
}

# Bug it catches: a commit whose cards were given back before the engine kept was (cOLD-0 retried to cMID-0 on the
# old engine, so the entry names cMID-0 with no was) lost cOLD-0's attempts at the next retry: was held only cMID-0.
# The retried table's picked lines of the commit name both, and one of another commit is not taken.
# Bug it catches: after such an upgrade the new card's key is cOLD-0, but cMID-0's block (written on the old engine)
# and its `retry --fresh` line stay in cMID-0's own file: the brief, the fix prompt and the Test-step fix prompt read
# only cOLD-0's file and missed them, and a landing left cMID-0's file behind. The new card's own fix round, written
# under cOLD-0, is still the newest, though it is in the first file. No fresh line of cMID-0 comes after the pick
# (`retry --fresh` writes it under the same lock as the pick), so the latest 3 hold MID-BLOCK: a change that counted
# cMID-0's block but did not show it fails here.
t_attemptsredkeys() {
  local s f
  setup '[]'; s=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg s "$s" '{reds: [{sha: $s, card: "cMID-0", cases: [{case: "lib/tests/x.test.sh: t_one", files: ["lib/tests/x.test.sh"], by: "c1", last: ""}]}]}' > "$ST/mainred.json"
  jq -cn --arg s "$s" '{card: "cOLD-0", issue: 0, step: "picked", time: "2026-11-02T00:00:00Z", result: "ok", mainRed: $s},
    {card: "cMID-0", issue: 0, step: "picked", time: "2026-11-03T00:00:00Z", result: "ok", mainRed: $s}' > "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  FXWT=$T/$CASE/none fx_in 'attempt cOLD-0 "{\"card\": \"cOLD-0\", \"kind\": \"block\", \"outcome\": \"OLD-BLOCK\"}" || exit 3
    attempt "$(attemptkey 0 cMID-0)" "{\"card\": \"cMID-0\", \"kind\": \"fix\", \"round\": 1, \"outcome\": \"MID-FIX\"}" || exit 3
    attempt "$(attemptkey 0 cMID-0)" "{\"card\": \"cMID-0\", \"kind\": \"block\", \"outcome\": \"MID-BLOCK\"}" || exit 3
    attempt "$(attemptkey 0 cMID-0)" "{\"card\": \"cMID-0\", \"kind\": \"fresh\", \"outcome\": \"MID-FRESH\"}" || exit 3
    c=$(locked redpick) && c=${c%% *} && [ -n "$c" ] && [ "$c" != cMID-0 ] || exit 4
    k=$(attemptkey 0 "$c"); echo "key $k"; attempt "$k" "{\"card\": \"$c\", \"kind\": \"fix\", \"round\": 1, \"outcome\": \"NEW-FIX\"}" || exit 3
    carried 0 "$CARDS/none" "$c" > "$T/$CASE/brief"; fixprompt "card prompt" "E1 x" "" "$k" > "$T/$CASE/fix"
    testfixprompt "card prompt" "$CARDS/none" 1 "" "$k" > "$T/$CASE/testfix"; fuattempts "$c" "{}" P1 off > "$T/$CASE/followup"; attemptsgone "$k"'
  [ "$RC" = 0 ] && grep -qx 'key cOLD-0' "$T/$CASE/run.out" || fail "redpick() after cOLD-0 and cMID-0 were given back on an engine with no was gave no card keyed cOLD-0 (exit $RC): $(cat "$T/$CASE/run.out")"
  for f in brief fix testfix; do
    [ "$(grep -x 'Outcome: .*' "$T/$CASE/$f" | tr '\n' ,)" = 'Outcome: NEW-FIX,Outcome: MID-FRESH,Outcome: MID-BLOCK,' ] \
      || fail "the $f of the card after cOLD-0 (OLD-BLOCK, then its NEW-FIX) and cMID-0 (MID-FIX, MID-BLOCK, MID-FRESH in its own file) does not show the latest 3 of both files, newest first, cMID-0's block among them: $(cat "$T/$CASE/$f")"
  done
  grep -qF 'The latest 3 of the 5 attempts' "$T/$CASE/brief" || fail "the brief does not count the attempts of both files (5): $(cat "$T/$CASE/brief")"
  grep -qF 'Earlier attempts: 2 fix rounds on P1' "$T/$CASE/followup" || fail "a follow-up's body does not count the fix rounds of both files (MID-FIX, NEW-FIX): $(cat "$T/$CASE/followup")"
  [ ! -e "$ST/attempts/cOLD-0.jsonl" ] && [ ! -e "$ST/attempts/cMID-0.jsonl" ] || fail "attemptsgone cOLD-0 left a record of the commit's cards: $(ls "$ST/attempts")"
}
t_attemptsredupgrade() {
  local s
  setup '[]'; s=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg s "$s" '{reds: [{sha: $s, card: "cMID-0", cases: [{case: "lib/tests/x.test.sh: t_one", files: ["lib/tests/x.test.sh"], by: "c1", last: ""}]}]}' > "$ST/mainred.json"
  jq -cn --arg s "$s" '{card: "cOTHER-0", issue: 0, step: "picked", time: "2026-11-01T00:00:00Z", result: "ok", mainRed: "0000000"},
    {card: "cOLD-0", issue: 0, step: "picked", time: "2026-11-02T00:00:00Z", result: "ok", mainRed: $s},
    {card: "cOLD-0", issue: 0, step: "blocked", time: "2026-11-02T01:00:00Z", result: "fail", mainRed: $s},
    {card: "cMID-0", issue: 0, step: "picked", time: "2026-11-03T00:00:00Z", result: "ok", mainRed: $s}' > "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  FXWT=$T/$CASE/none fx_in 'attempt cOLD-0 "{\"card\": \"cOLD-0\", \"kind\": \"block\", \"outcome\": \"OLD-BLOCK\"}" || exit 3
    c=$(locked redpick) && c=${c%% *} && [ -n "$c" ] && [ "$c" != cMID-0 ] || exit 4; echo "card $c key $(attemptkey 0 "$c")"'
  [ "$RC" = 0 ] && grep -qx 'card c[0-9]\{8\}T[0-9]\{6\}-.*-0 key cOLD-0' "$T/$CASE/run.out" \
    || fail "redpick(), picking main's commit again after cOLD-0 and cMID-0 were given back on an engine with no was, gave a card whose attempts key is not cOLD-0 (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$ST/mainred.json")"
  [ "$(jq -c '.reds[0].was' "$ST/mainred.json")" = '["cOLD-0","cMID-0"]' ] \
    || fail "redpick(), replacing cMID-0 with retried picked lines of cOLD-0 and cMID-0 (and cOTHER-0 of another commit), did not set was to those two in order: $(cat "$ST/mainred.json")"
}

# Bug it catches: a retry's brief named a round's diff beside the old worktree after block() had moved it to the
# card's kept folder, or `retry --fresh` on to kept-dropped. A diff is named where it is now, and not when it is gone.
# Also catches: each entry here (a 600-character approach, two 300-character reasons and 2000 characters of tests) is
# over its share of the room, and the cut dropped its Diff line, which comes last in the entry.
t_attemptsdiff() {
  local o e
  setup '[]'
  for e in cK-7:1 cD-7:2 cG-7:3; do
    jq -cn --arg c "${e%:*}" --argjson r "${e#*:}" --arg d "${e%:*}.rounds/${e#*:}.diff" '{card: $c, round: $r, kind: "fix", approach: ("A" * 600),
      findings: [range(2) | {id: "E\(.)", reason: ("R" * 300)}], tests: ("T" * 2000), diff: $d}'
  done > "$T/$CASE/in"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  FXWT=$T/$CASE/none fx_in 'mkdir -p "$ST/kept/cK-7/cK-7.rounds" "$ST/kept-dropped/20260101T000000Z-7/cD-7/cD-7.rounds" && touch "$ST/kept/cK-7/cK-7.rounds/1.diff" "$ST/kept-dropped/20260101T000000Z-7/cD-7/cD-7.rounds/2.diff" || exit 3
    while read -r a; do attempt 7 "$(jq -c --arg p "$CARDS/" ".diff = \$p + .diff" <<<"$a")" || exit 3; done < "$T/$CASE/in"
    attempts 7 > "$T/$CASE/out"'
  [ "$RC" = 0 ] || fail "the entries could not be written or read: $(cat "$T/$CASE/run.out")"
  o=$(cat "$T/$CASE/out")
  [ "$(grep '^Diff: ' <<<"$o" | tr '\n' ,)" = "Diff: $ST/kept-dropped/20260101T000000Z-7/cD-7/cD-7.rounds/2.diff,Diff: $ST/kept/cK-7/cK-7.rounds/1.diff," ] \
    || fail "the diffs of cK-7 (in kept), cD-7 (in kept-dropped) and cG-7 (gone), of entries over their share, are not named where they are now: ${o:0:300} ... ${o: -600}"
  [ "${#o}" -le 4000 ] && [ "${o##*$'\n'}" = '# End of the earlier attempts' ] && [ "$(grep -c '^Approach: AAAA' <<<"$o")" = 3 ] \
    || fail "attempts of 3 long entries printed ${#o} characters (4000 at most), lost its end line or an entry's approach: ${o:0:300} ... ${o: -200}"
}

# Bug it catches: a Test-step fix was told nothing of the earlier attempts, and its failure was recorded nowhere. The
# fixture is redcycle() (redcycle.test.sh): cardfailed() of card cA, its own case failing, goes to a fix round. Its
# prompt (the real testfixprompt()) holds the entry written before; the entry of this failure, written after the
# prompt was made, holds the reply of the session whose change failed, the exit and the failing case.
t_attemptstestfix() {
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  redcycle 'a.test: one' '{"files": [{"file": "a.test", "cases": [{"name": "one"}]}]}' \
    'eval "$(sed -n "/^testfixprompt() {/,/^}/p" "'"$SRC"'/lib/card.sh")"; session() { printf "%s\n" "$2" > "$T/$CASE/prompt"; echo "a fix session ran" >&2; }
    attempt cA "{\"card\": \"cZ\", \"kind\": \"block\", \"outcome\": \"EARLIER-BLOCK\"}" || exit 3
    jq -cn "{type: \"result\", result: \"BUILD-REPLY: changed the guard\"}" > "$wt.out"; printf "%s\n" "not ok 1 one" "TEST-TAIL" > "$wt.test"'
  fixround "failing a.test: one, with an earlier attempts entry"
  grep -qxF 'Outcome: EARLIER-BLOCK' "$T/$CASE/prompt" || fail "the Test-step fix prompt lacks the earlier attempts entry: $(cat "$T/$CASE/prompt" 2>&1)"
  ! grep -qF 'BUILD-REPLY' "$T/$CASE/prompt" || fail "the Test-step fix prompt holds the entry of its own failure, which it gives whole: $(cat "$T/$CASE/prompt")"
  [ "$(jq -c 'select(.kind == "testfix") | [.card, .round, .approach, .outcome, (.tests | contains("- a.test: one") and contains("TEST-TAIL"))]' "$ST/attempts/cA.jsonl")" \
    = '["cA",1,"BUILD-REPLY: changed the guard","the changed tests failed (exit 1)",true]' ] \
    || fail "the failed Test step of cA (exit 1, a.test: one) wrote no testfix entry with the build's reply, the exit and the case: $(cat "$ST/attempts/cA.jsonl" 2>&1)"
}

# Bug it catches (#2936): testroute() sent a run that failed exactly as the run kept before an earlier test-fix round
# (same base, main, staged tree and failures) to another paid fix round. Also catches: a stop that cuts off real
# progress or a flaky run: a changed case, a flaky verdict, a host failure, a changed tree or a moved main still go to
# a fix round. The worktree is one of main's; tmain is set, so testroute()'s own moved route does not hide the check.
t_attemptstestrepeat() {
  local W s
  setup '[]'; W=$T/$CASE/w
  git -C "$R" worktree add -q --detach "$W" 2>/dev/null || fail "the worktree could not be made"
  jq -cn --arg w "$W" '{files: [{file: "a.test", cases: [{name: "one", line: "not ok 1 one at \($w)/a.test:3 (12ms)", expected: "1", actual: "2"}]}]}' > "$T/$CASE/f"
  jq -c '.files[0].cases[0].line |= sub("12ms"; "40ms")' "$T/$CASE/f" > "$T/$CASE/f-time"
  jq -c '.files[0].cases[0].actual = "3"' "$T/$CASE/f" > "$T/$CASE/f-case"
  jq -c '. + {host: ["a.test"]}' "$T/$CASE/f" > "$T/$CASE/f-host"
  echo '{"verdicts": [{"case": "a.test: one", "verdict": "card"}]}' > "$T/$CASE/v"
  echo '{"verdicts": [{"case": "a.test: one", "verdict": "flaky"}]}' > "$T/$CASE/v-flaky"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  FXWT=$T/$CASE/none fx_in 'cd "$R" || exit 3; W=$T/$CASE/w; tmain=1 tfix=1 repaired=""; f=$(<"$T/$CASE/f"); v=$(<"$T/$CASE/v")
    echo "none: $(testroute "$W" "$f" "$v")"; testsigkeep "$W" "$f" || exit 3
    echo "same: $(testroute "$W" "$(<"$T/$CASE/f-time")" "$v")"; echo "case: $(testroute "$W" "$(<"$T/$CASE/f-case")" "$v")"
    echo "flaky: $(testroute "$W" "$f" "$(<"$T/$CASE/v-flaky")")"; echo "host: $(testroute "$W" "$(<"$T/$CASE/f-host")" "$v")"
    echo "cap: $(tfix=$TESTFIXES testroute "$W" "$f" "$v")"
    for x in "$W"/*; do [ -f "$x" ] && break; done; cp "$x" "$T/$CASE/kept" && echo changed >> "$x" || exit 3; echo "tree: $(testroute "$W" "$f" "$v")"
    cp "$T/$CASE/kept" "$x" || exit 3; echo "back: $(testroute "$W" "$f" "$v")"
    m=$(git -c user.name=t -c user.email=t@example.com commit-tree "refs/heads/$BRANCH^{tree}" -p "refs/heads/$BRANCH" -m moved) && git update-ref "refs/heads/$BRANCH" "$m" || exit 3
    echo "main: $(testroute "$W" "$f" "$v")"'
  s=$(grep -E '^(none|same|case|flaky|host|cap|tree|back|main): ' "$T/$CASE/run.out" | tr '\n' ,)
  [ "$RC" = 0 ] && [ "$s" = 'none: fix,same: repeat,case: fix,flaky: fix,host: fix,cap: block,tree: fix,back: repeat,main: fix,' ] \
    || fail "testroute() after testsigkeep() of a.test: one (expected 1, actual 2) did not stop only the same run (exit $RC): $s $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#2936): cardfailed() of a card whose test-fix session changed nothing paid for another fix round on
# the same failure, up to TESTFIXES. The fixture is redcycle() (helpers/redcycle.sh), its card cA in a worktree of main:
# the first run goes to a fix round (its stubbed session changes nothing); the same run after it blocks, with the
# repeat reason, before any second session.
t_attemptstestrepeatblock() {
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  redcycle 'a.test: one' '{"files": [{"file": "a.test", "cases": [{"name": "one"}]}]}' \
    'cd "$R" && git worktree add -q --detach "$wt" 2>/dev/null || exit 3; echo "TESTFIXES=$TESTFIXES"
    keepbody() { :; }; block() { echo "blocked: $4" | head -n 1; }; printf "%s\n" "not ok 1 one" > "$wt.test"
    cardfailed || :; echo "first: go=$go tfix=$tfix"; go=""'
  [ "$(sed -n 's/^TESTFIXES=//p' "$T/$CASE/run.out")" -ge 2 ] || fail "TESTFIXES is under 2, so this case cannot tell the repeat stop from the cap: $(cat "$T/$CASE/run.out")"
  grep -qx 'first: go=next tfix=1' "$T/$CASE/run.out" && [ "$(grep -c '^a fix session ran$' "$T/$CASE/run.out")" = 1 ] \
    && grep -q '^blocked: the changed tests failed again the same way as before an earlier test-fix round' "$T/$CASE/run.out" \
    || fail "cA, failing a.test: one again on the same tree after a fix round that changed nothing, did not block with the repeat reason after one fix session: $(tr '\n' '|' < "$T/$CASE/run.out")"
}

# Bug it catches: `retry --fresh` dropped the block reason with the kept work, so the next card started knowing nothing
# of what failed. block() writes the block entry of #7's card; the retry keeps the record, adds the line naming
# kept-dropped/<folder>/<card>, and the next card's brief (carried()) holds both, beside the attempt recorded before.
t_attemptsfresh() {
  local b d why l
  setup "[$(issue 7 2026-01-01)]"; echo 'echo seven >> a.txt; exit 3' > "$STUB/build"
  FXWT=$T/$CASE/none fx_in 'attempt 7 "{\"card\": \"c0-7\", \"round\": 1, \"kind\": \"fix\", \"approach\": \"EARLIER-APPROACH\", \"outcome\": \"review 1 said NO-GO\"}"'
  [ "$RC" = 0 ] || fail "the earlier entry could not be written: $(cat "$T/$CASE/run.out")"
  # loop: a real card of #7 blocked with kept work, as block() writes its entry and moves its evidence, which retry --fresh then moves
  loop run >/dev/null
  b=$(st 'select(.issue == 7 and .step == "blocked") | .card'); why=$(st 'select(.issue == 7 and .step == "blocked") | .reason')
  [ -n "$b" ] && [ -d "$ST/kept/$b" ] || fail "#7 was not blocked with kept work: $(st 'select(.issue == 7) | .step' | tr '\n' ,)"
  loop retry 7 --fresh >/dev/null || fail "retry 7 --fresh exited non-zero"
  d=$(ls -d "$ST"/kept-dropped/*-7 2>/dev/null) && [ -d "$d/$b" ] || fail "retry --fresh did not move $b's kept work: $(ls -R "$ST/kept-dropped" 2>&1)"
  FXWT=$T/$CASE/none fx_in 'carried 7 "$CARDS/none" > "$T/$CASE/brief"'
  for l in "## fresh of card $b" "Outcome: retry --fresh moved the kept work to ${d#"$ST"/}/$b; this record stays" "## block of card $b" "Outcome: ${why:0:200}" 'Approach: EARLIER-APPROACH'; do
    grep -qF -- "$l" "$T/$CASE/brief" || fail "the brief after retry --fresh of #7 (blocked: '$why') lacks '$l': $(cat "$T/$CASE/brief")"
  done
}

# Bug it catches: a follow-up card did not say how many fix rounds its finding had already beaten, nor how. Its body
# (followups()) gets one line from its parent's record: the fix rounds and the last approach, its newlines as spaces.
t_attemptsfollowup() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P2] a.txt:1 the word is wrong' 'VERDICT: NO-GO' > "$STUB/r.review"
  jq -cn '{number: 7, title: "t", body: "b", labels: [], milestone: null}' > "$STUB/parent.json" || fail "the parent's JSON could not be written"
  FXWT=$T/$CASE/none fx_in 'attempt 7 "{\"card\": \"c7\", \"round\": 1, \"kind\": \"fix\", \"approach\": \"first try\"}" && attempt 7 "{\"card\": \"c7\", \"round\": 2, \"kind\": \"fix\", \"approach\": \"second\\ntry\"}" \
    && attempt 7 "{\"card\": \"c7\", \"kind\": \"testfix\", \"round\": 1}" && followups c7 "$(cat "$STUB/parent.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && jq -e -s 'length == 1 and (.[0].body | split("\n") | index("Earlier attempts: 2 fix rounds on #7; last approach: second try") != null)' "$STUB/filed" > /dev/null \
    || fail "the follow-up of c7 (two fix rounds, the last approach 'second\\ntry') lacks the line of its parent's attempts (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
}

# Bug it catches: a record of long entries filled the brief. Each line is cut to its fields' limits when written, and
# attempts() prints the last 3, newest first, in 4000 characters at most with its end line kept.
t_attemptslimit() {
  local o s
  setup '[]'
  for s in 1 2 3 4 5; do
    jq -cn --arg i "$s" '{card: "c\($i)-9", round: ($i | tonumber), kind: "fix", approach: ("A" * 900), outcome: ("O" * 900),
      findings: [range(7) | {id: "E\(.)", reason: ("R" * 500)}], tests: ("T" * 3000), diff: "d"}'
    jq -cn --arg i "$s" '{card: "c\($i)-8", kind: "block", outcome: "short \($i)"}'
  done > "$T/$CASE/in"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  FXWT=$T/$CASE/none fx_in 'while read -r a && read -r b; do attempt 9 "$a" && attempt 8 "$b" || exit 3; done < "$T/$CASE/in"; attempts 9 > "$T/$CASE/out9"; attempts 8 > "$T/$CASE/out8"'
  [ "$RC" = 0 ] || fail "the entries could not be written or read: $(cat "$T/$CASE/run.out")"
  [ "$(jq -sc 'map([(.approach | length), (.outcome | length), (.findings | length), (.findings | map(.reason | length) | max), (.tests | length)]) | unique' "$ST/attempts/9.jsonl")" = '[[600,400,5,300,2000]]' ] \
    || fail "an entry was not cut to its limits (approach 600, outcome 400, 5 findings of 300, tests 2000): $(head -c 600 "$ST/attempts/9.jsonl")"
  o=$(cat "$T/$CASE/out9")
  [ "${#o}" -le 4000 ] && [ "${o##*$'\n'}" = '# End of the earlier attempts' ] && ! grep -qF 'card c1-9' <<<"$o" \
    || fail "attempts of 5 long entries printed ${#o} characters, or an entry older than the last 3, or lost its end line: ${o:0:300} ... ${o: -200}"
  # Also catches: the newest long entry filled the room, so the two before it were not shown at all.
  [ "$(grep -o '^## fix round [0-9] of card c[0-9]-9' <<<"$o" | tr '\n' ,)" = '## fix round 5 of card c5-9,## fix round 4 of card c4-9,## fix round 3 of card c3-9,' ] \
    && [ "$(grep -c '^Approach: AAAA' <<<"$o")" = 3 ] \
    || fail "attempts of 5 long entries did not show each of the last 3, newest first, each with its approach: ${o:0:300} ... ${o: -200}"
  [ "$(grep -o '^## block of card c[0-9]-8' "$T/$CASE/out8" | tr '\n' ,)" = '## block of card c5-8,## block of card c4-8,## block of card c3-8,' ] \
    || fail "attempts of 5 short entries did not print the last 3, newest first: $(cat "$T/$CASE/out8")"
}

# Bug it catches: a record outlived its issue, so a later card of it was told of attempts on a change that had landed.
# The record of #7 goes when #7's card lands; until then its build brief (carried()) holds it.
t_attemptsland() {
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"
  FXWT=$T/$CASE/none fx_in 'attempt 7 "{\"card\": \"c0-7\", \"kind\": \"block\", \"outcome\": \"EARLIER-BLOCK\"}"'; [ "$RC" = 0 ] || fail "the entry could not be written: $(cat "$T/$CASE/run.out")"
  # loop: a real landing of #7 from its pick, so the build brief before it holds the record; landone() (lib/claim.sh) and cardland() both end it, so t_attemptslandbatch checks landone() alone
  loop run >/dev/null
  [ -n "$(st 'select(.issue == 7 and .step == "landed") | .card')" ] || fail "#7 did not land: $(st 'select(.issue == 7) | .step' | tr '\n' ,)"
  grep -qxF 'Outcome: EARLIER-BLOCK' "$STUB/brief" || fail "the build brief of #7 lacks its attempts record: $(head -c 2000 "$STUB/brief")"
  [ ! -e "$ST/attempts/7.jsonl" ] || fail "#7 landed and its attempts record is still there: $(cat "$ST/attempts/7.jsonl")"
}

# Bug it catches: landone() (lib/claim.sh) did not remove the records of the cards it landed. cardland() removes the
# record of the card that leads a batch after the landing, but not the record of a later card of the batch. land() of
# the batch c7 (#7) then c8 (#8) is called here with no cardland() after it, and neither landed line has filing.
# Both records are gone when land() returns.
t_attemptslandbatch() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"; rulewt c7 'echo seven > f7.txt'; rulewt c8 'echo eight > f8.txt'
  fx_in 'for k in 7 8; do attempt "$k" "{\"card\": \"c0-$k\", \"kind\": \"block\", \"outcome\": \"EARLIER-$k\"}" || exit 3; done
    w=$T/$CASE/cards; cd "$R" && land c7 7 "$w/c7" "title 7 (#7)" "{}" c8 8 "$w/c8" "title 8 (#8)" "{}"; echo "land: $?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "land: 0" ] && [ "$(st 'select(.step == "landed") | .card' | tr '\n' ,)" = "c7,c8," ] \
    || fail "land() of the batch c7, c8 did not land both: $(cat "$T/$CASE/run.out")"
  [ ! -e "$ST/attempts/7.jsonl" ] && [ ! -e "$ST/attempts/8.jsonl" ] \
    || fail "land() of the batch c7, c8 left an attempts record: #7 $(cat "$ST/attempts/7.jsonl" 2>&1), #8 $(cat "$ST/attempts/8.jsonl" 2>&1)"
}

# Bug it catches: a card whose commit reached main but whose landed line could not be written kept its attempts record.
# land() of c7 (#7) with append() failing moves main and returns "landed as <sha> but the record line failed". The
# record is still there after land(). landconflict() (lib/cardland.sh), which card() calls next, removes it
# (landfile(), then landgone()) and blocks the card with that reason.
t_attemptslandednoline() {
  setup "[$(issue 7 2026-01-01)]"; rulewt c7 'echo seven > f7.txt'
  fx_in 'attempt 7 "{\"card\": \"c0-7\", \"kind\": \"block\", \"outcome\": \"EARLIER-BLOCK\"}" || exit 3; cd "$R" || exit 3
    c=c7 n=7 wt=$T/$CASE/cards/c7 issue="" rebased="" last="" ported="" was="" fileup="" dec="" res=GO
    t=$(append() { return 1; }; land "$c" "$n" "$wt" "title 7 (#7)"); echo "land: $? $t"
    [ ! -e "$ST/attempts/7.jsonl" ] || echo "record after land"
    block() { echo "block: $4"; }; landconflict'
  grep -qx 'land: 1 landed as [0-9a-f]* but the record line failed' "$T/$CASE/run.out" && grep -qx 'record after land' "$T/$CASE/run.out" \
    || fail "land() of c7 with no landed line written did not move main and keep the record for landconflict(): $(cat "$T/$CASE/run.out")"
  grep -qx 'block: landed as [0-9a-f]* but the record line failed' "$T/$CASE/run.out" || fail "landconflict() did not block c7 with its reason: $(cat "$T/$CASE/run.out")"
  [ ! -e "$ST/attempts/7.jsonl" ] || fail "c7's commit reached main and its attempts record is still there: $(cat "$ST/attempts/7.jsonl")"
}
