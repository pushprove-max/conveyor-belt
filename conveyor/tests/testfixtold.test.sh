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
# Issue 2898 D1 and its follow-up's F1 and F2, main moved between two test-fix rounds, through the real caller. #7's
# build adds line 7 to main's b.test.sh, so its tests run before its first review (pretest()). The first test-fix round
# weakens line 3; in that round another card lands line 5 of the same file on main, with line 4 unchanged between the
# two edits. The run after the round fails again, so cardfailed() fits the card onto main (testroute() moved, settle())
# and gives a second round, which adds c.txt; the run after it passes and the one review reads the section. Bugs it catches: the base kept
# the tree before the first round, so the stat and diff showed main's line 5 as the test fix's change; tfixbefore()
# undid the first round with a plain reverse patch, which main's edit 2 lines below breaks though the three-way fit
# passed, so the review lost the weakened assertion and was told that main changed that round's lines.
t_testfixmainfit() {
  local a1
  setup "[$(issue 7 2026-01-01)]"; : > "$STUB/pretests"; echo "$GO" > "$STUB/review.1"
  printf '%s\n' one two 'assert 2' four five six > "$R/b.test.sh"; git -C "$R" add b.test.sh; git -C "$R" commit -qm "b.test.sh"
  # shellcheck disable=SC2016 # expanded by the stub session
  echo 'case $(wc -l < "$STUB/sessions") in 1) echo two >> a.txt; echo seven >> b.test.sh ;; 2) : > "$STUB/fix1"; sed -i 3s/.*/skip\ assert/ b.test.sh; sed -i 5s/.*/FIVE/ "$R/b.test.sh"; git -C "$R" commit -qnam "main changes line 5" ;; 3) : > "$STUB/fix2"; sed -n 5p b.test.sh > "$STUB/fit2"; echo note > c.txt ;; esac' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded by the stub test command
  echo 'case $PWD in */cards/c*) [ -e "$STUB/fix2" ] || { echo "FAIL [counts two]: expected 2"; exit 1; } ;; esac' > "$STUB/test-cmd"
  # stub: the shared codex keeps each review's prompt by its number, as the case reads the review's prompt
  sed -i 's|^cat > /dev/null; echo x >> "$STUB/reviews";|echo x >> "$STUB/reviews"; cat > "$STUB/asked.$(wc -l < "$STUB/reviews")";|' "$STUB/codex"
  # loop: main moves during the first round and the Test step fits the card onto main before the second, in card()'s order, which no one stage call holds
  loop run --only 7 >/dev/null || fail "run of #7 exited non-zero: $(tail -n 20 "$T/$CASE/run.out" 2>/dev/null)"
  a1=$(cat "$STUB/asked.1" 2>/dev/null)
  # Bug it catches: cardfailed() went straight to a fix round with no fit onto main; the landing's fit then added FIVE.
  [ "$(cat "$STUB/fit2" 2>/dev/null)" = FIVE ] || fail "the second test-fix round did not run on the card fitted onto main (line 5 of b.test.sh was '$(cat "$STUB/fit2" 2>&1)', not FIVE)"
  [ "$(git -C "$R" show HEAD:b.test.sh 2>/dev/null | sed -n '3p;5p' | paste -sd ,)" = 'skip assert,FIVE' ] \
    || fail "#7 did not land on main's line 5 with its own line 3: $(st 'select(.issue == 7) | .step + " " + .result + " " + (.reason // "" | .[0:150])' | paste -sd '|' -)"
  grep -qxF -- '+skip assert' <<<"$a1" && grep -qxF -- '-assert 2' <<<"$a1" && grep -qxF -- '+note' <<<"$a1" \
    && grep -qE '^ b\.test\.sh +\| +2 ' <<<"$a1" && ! grep -qxF -- '+FIVE' <<<"$a1" && ! grep -qF 'Main changed' <<<"$a1" \
    || fail "after main moved, the review was not told both rounds' changes alone: $(grep -A30 -F '# This review follows a test fix' <<<"$a1" | cut -c1-200)"
}
# Issue 2898 D1, main changed the lines an earlier test-fix round changed. A real settle() cannot fit such a card onto
# main with no session, so this case stages that tree in card c7's worktree by hand. Bug it catches: the section did not
# say that those rounds are not in it.
t_testfixmainmoved() {
  setup '[]'; fx_wt 'echo three >> a.txt' a.txt two
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; w=$FXWT
    tfixbefore "$w" ""; echo one > "$w/t.test.sh"; tfixseen "$w"
    echo main > "$w/t.test.sh"; git -C "$w" add -A
    tfixbefore "$w" ""; echo three >> "$w/t.test.sh"; tfixseen "$w"; echo "part rc=$?"; cp "$w.tfixseen" "$w.part"'
  local o=$T/$CASE/run.out p=$T/$CASE/cards/c7.part
  grep -qxF 'part rc=0' "$o" && grep -qF 'Main changed the lines of an earlier test-fix round' "$p" && grep -qxF -- '+three' "$p" \
    || fail "after main changed a round's lines, the section did not say the earlier rounds are not in it: $(cat "$o" "$p" 2>&1)"
}
# Self-heals list, of issue 2898. Bug it catches: tfixbefore() undid the earlier rounds three-way in the card's own
# worktree, not in a scratch work tree as merge3() (lib/claim.sh) does, so git read the card's files against the
# scratch index ("does not match index") and failed a merge that fits. A round deletes a.txt; the tree then moves and
# holds a.txt again as the base had it: the undo merges cleanly, so the base is the tree now and the section keeps
# no note that main changed a round's lines; the card's a.txt is left as it was.
t_testfixmerge3() {
  setup '[]'; fx_wt 'echo three >> a.txt' a.txt two
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; w=$FXWT
    tfixbefore "$w" ""; rm "$w/a.txt"; tfixseen "$w"
    git -C "$w" show HEAD:a.txt > "$w/a.txt" && echo three >> "$w/a.txt" && echo other > "$w/o.txt" && git -C "$w" add -A || exit 9
    tfixbefore "$w" ""; echo "rc=$? part=$([ -e "$w.tfixpart" ] && echo yes || echo no) same=$([ "$(cat "$w.tfixbase")" = "$(git -C "$w" write-tree)" ] && echo yes || echo no)"
    tail -n 1 "$w/a.txt"'
  grep -qxF 'rc=0 part=no same=yes' "$T/$CASE/run.out" && [ "$(tail -n 1 "$T/$CASE/run.out")" = three ] \
    || fail "the round that deleted a.txt, undone on a tree that holds a.txt as the base did, was not undone three-way, or the card's a.txt changed: $(cat "$T/$CASE/run.out")"
}
