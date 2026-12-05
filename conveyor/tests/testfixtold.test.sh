#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the review after one or more test-fix rounds (cardland.sh cardfailed(), card.sh cardreview()) is told
# the cases that failed, the fix's `git diff --stat` and its diff, test files first (failat.sh tfixbefore(),
# tfixseen()); the files that hold them go after that review and in tidy() (lib/push.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Issue 2898 D1, D2, D3. #7's build changes a.txt and adds its test file b.test.sh. Its run before the review fails
# the case `counts two`; the test-fix session (the second session) weakens b.test.sh's assertion and writes 400 long
# lines to a.big.txt, a non-test file whose name sorts before b.test.sh. The run after it passes; review 1 says NO-GO
# with a P1, the fix adds a line to a.txt, review 2 says GO and the card lands. Bugs it catches: the review after the
# test fix was not told the failed case, the fix's diff stat or its diff; the large non-test hunk came first and the
# cut lost the weakened assertion; the section reached review 2, which no test fix came before; the files that hold
# it stayed beside the worktree after the card landed.
t_testfixtold() {
  local h='# This review follows a test fix' a1 a2
  setup "[$(issue 7 2026-01-01)]"; : > "$STUB/pretests"
  printf '%s\n' '[P1] a.txt:2 drops the count. Proof: line 2 reads two' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  # shellcheck disable=SC2016 # expanded by the stub session
  echo 'case $(wc -l < "$STUB/sessions") in 1) echo two >> a.txt; echo "assert 2" > b.test.sh ;; 2) : > "$STUB/testfixed"; echo "skip assert" > b.test.sh; for i in $(seq 400); do printf "%0100d\n" "$i"; done > a.big.txt ;; 3) echo three >> a.txt ;; esac' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded by the stub test command
  echo 'case $PWD in */cards/c*) [ -e "$STUB/testfixed" ] || { echo "FAIL [counts two]: expected 2"; exit 1; } ;; esac' > "$STUB/test-cmd"
  # stub: the shared codex keeps each review's prompt by its number, as the case reads the first review's and the second's apart
  sed -i 's|^cat > /dev/null; echo x >> "$STUB/reviews";|echo x >> "$STUB/reviews"; cat > "$STUB/asked.$(wc -l < "$STUB/reviews")";|' "$STUB/codex"
  # loop: the test fix, the run after it, both reviews and the landing run in card()'s order, which no one stage call holds
  loop run --only 7 >/dev/null || fail "run of #7 exited non-zero: $(tail -n 20 "$T/$CASE/run.out" 2>/dev/null)"
  a1=$(cat "$STUB/asked.1" 2>/dev/null); a2=$(cat "$STUB/asked.2" 2>/dev/null)
  grep -qxF "$h" <<<"$a1" && grep -qxF -- '- b.test.sh: counts two' <<<"$a1" \
    || fail "review 1, right after the test fix, was not told the case that failed: $(grep -A6 -F "$h" <<<"$a1" | cut -c1-200)"
  grep -qE '^ a\.big\.txt +\| +400 \+' <<<"$a1" && grep -qE '^ b\.test\.sh +\| +2 ' <<<"$a1" \
    || fail "review 1 was not told the test fix's whole git diff --stat: $(grep -A12 -F "$h" <<<"$a1" | cut -c1-200)"
  [ "$(grep -nxF -- '+skip assert' <<<"$a1" | cut -d: -f1)" -lt "$(grep -nF 'diff --git a/a.big.txt' <<<"$a1" | cut -d: -f1)" ] 2>/dev/null \
    && grep -qxF -- '-assert 2' <<<"$a1" && grep -qF '… (cut at ' <<<"$a1" \
    || fail "review 1's test fix diff did not hold b.test.sh's weakened assertion before the large a.big.txt hunk, cut: $(grep -A3 -F 'The diff of the test fix' <<<"$a1" | cut -c1-200)"
  [ -n "$a2" ] && ! grep -qF "$h" <<<"$a2" || fail "review 2, after a fix of review findings and no test fix, was told the test fix: $(grep -A4 -F "$h" <<<"$a2" | cut -c1-200)"
  [ "$(st 'select(.issue == 7 and .step == "landed") | .result' | head -n 1)" = ok ] || fail "#7 did not land: $(st 'select(.issue == 7) | .step + " " + .result' | paste -sd , -)"
  ! compgen -G "$T/$CASE/cards/*.tfix*" > /dev/null || fail "the test fix's files stayed beside the landed card's worktree: $(ls "$T/$CASE/cards")"
}
# Issue 2898 D1, odd data, through the functions alone on card c7's worktree. Bugs it catches: a test fix that changed
# nothing, or one with no base, wrote a section; a second round took a new base and lost the first round's change; the
# cases kept a timing or the worktree's path, were listed twice, or a file that names no case was dropped; tidy() left
# the files.
t_testfixseenodd() {
  setup '[]'; fx_wt 'echo three >> a.txt' a.txt two
  local j
  j=$(jq -cn --arg w "$FXWT/" '{files: [{file: "t.test.sh", cases: [{name: "adds (12ms)"}, {name: "reads \($w)x.txt"}]}, {file: "u.test.sh", cases: []}]}')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; w=$FXWT; j='"'$j'"'
    tfixseen "$w"; echo "nobase rc=$? seen=$([ -e "$w.tfixseen" ] && echo yes || echo no)"
    tfixbefore "$w" ""; tfixseen "$w"; echo "nochange rc=$? seen=$([ -e "$w.tfixseen" ] && echo yes || echo no)"
    tfixbefore "$w" "$j"; echo one > "$w/t.test.sh"
    tfixseen "$w"; tfixbefore "$w" "$j"; echo two >> "$w/t.test.sh"; tfixseen "$w"; echo "two rc=$?"; cp "$w.tfixseen" "$w.kept"
    tidy "$w"; echo "tidied=$(ls -d "$w".tfix* 2>/dev/null | wc -l)"'
  local o=$T/$CASE/run.out s=$T/$CASE/cards/c7.kept
  grep -qxF 'nobase rc=0 seen=no' "$o" && grep -qxF 'nochange rc=0 seen=no' "$o" \
    || fail "a section was written with no base, or for a test fix that changed nothing: $(cat "$o")"
  grep -qxF 'two rc=0' "$o" && [ "$(grep -c '^- ' "$s")" = 3 ] && grep -qxF -- '- t.test.sh: adds' "$s" && grep -qxF -- '- t.test.sh: reads x.txt' "$s" && grep -qxF -- '- u.test.sh' "$s" \
    || fail "the cases of two rounds were not each listed once, with no time or worktree path: $(cat "$o" "$s" 2>&1)"
  grep -qxF -- '+one' "$s" && grep -qxF -- '+two' "$s" && grep -qF 'diff --git a/t.test.sh' "$s" \
    || fail "the second round's section lost the first round's change (a new base): $(cat "$s" 2>&1)"
  grep -qxF 'tidied=0' "$o" || fail "tidy() left the test fix's files: $(cat "$o")"
}
# Issue 2898 D1, main moved between two test-fix rounds. settle() fits the card onto main between them; this case stages
# that move in card c7's worktree by hand, as the base the next round keeps is the stored state at stake and a real
# settle() needs main to move during a loop run. Bugs it catches: the second round kept the old base, so the stat and
# the diff showed main's other.txt as the test fix's change; when main changed the lines an earlier round changed, the
# section did not say that those rounds are not in it.
t_testfixmainmoved() {
  setup '[]'; fx_wt 'echo three >> a.txt' a.txt two
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; w=$FXWT
    tfixbefore "$w" ""; echo one > "$w/t.test.sh"; tfixseen "$w"
    echo other > "$w/other.txt"; git -C "$w" add -A
    tfixbefore "$w" ""; echo two >> "$w/t.test.sh"; tfixseen "$w"; echo "moved rc=$?"; cp "$w.tfixseen" "$w.moved"
    echo main > "$w/t.test.sh"; git -C "$w" add -A
    tfixbefore "$w" ""; echo three >> "$w/t.test.sh"; tfixseen "$w"; echo "part rc=$?"; cp "$w.tfixseen" "$w.part"'
  local o=$T/$CASE/run.out m=$T/$CASE/cards/c7.moved p=$T/$CASE/cards/c7.part
  grep -qxF 'moved rc=0' "$o" && grep -qxF -- '+one' "$m" && grep -qxF -- '+two' "$m" && ! grep -qF other.txt "$m" && ! grep -qF 'Main changed' "$m" \
    || fail "after main moved, the section did not hold both rounds' changes alone: $(cat "$o" "$m" 2>&1)"
  grep -qxF 'part rc=0' "$o" && grep -qF 'Main changed the lines of an earlier test-fix round' "$p" && grep -qxF -- '+three' "$p" && ! grep -qF other.txt "$p" \
    || fail "after main changed a round's lines, the section did not say the earlier rounds are not in it: $(cat "$o" "$p" 2>&1)"
}
