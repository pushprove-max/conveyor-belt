#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: lib/testlines.sh codesame() and linesmove() for rerunsince().
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# Bug it catches (self-heals list): codesame() kept a JS block comment that opens after code and closes on its line
# (`f(/* one note */ 1);`) as code, so an edit of its words alone ran the file's tests again. a.js changes only such a
# comment: printed. b.js keeps its comment and changes the code after it: not printed.
t_rerunkeptblock() {
  setup '[]'
  local w=$T/$CASE/cards/c7 f
  # An unclosed comment on a line of its own breaks parsing and must lose the pass.
  for f in a.js b.js c.js; do echo x > "$R/$f"; done
  cachelistsetup a.js b.js c.js
  echo x > "$w/c.js" && printf '%s\n' 'f(/* one note */ 1);' > "$w/a.js" && printf '%s\n' 'g(1); /* a note */ h();' > "$w/b.js" \
    && git -C "$w" add -A && git -C "$w" write-tree > "$T/$CASE/ta" \
    && printf '%s\n' 'f(/* another note, longer */ 1);' > "$w/a.js" && printf '%s\n' 'g(1); /* a note */ k();' > "$w/b.js" \
    && echo "/*" >> "$w/c.js" \
    && git -C "$w" add -A || fail "the two trees could not be staged"
  LASTPASS='' cachelistrun 'printf "%s\n" a.js b.js c.js | codesame "$wt" "$(cat "$T/$CASE/ta")" "$(git -C "$wt" write-tree)" || :'
  [ "$(paste -sd ' ' - < "$T/$CASE/run.out")" = "a.js" ] \
    || fail "codesame of a.js (a closed block comment's words changed), b.js (the code after such a comment changed) and c.js (unclosed comment) did not print a.js alone: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a comment-only first fix replaces uncovered line 3 (`// a`) and covered line 4 (`x(); // b`) with
# `x(); // ab` and a blank line (`@@ -3,2 +3,2 @@`). Mapping equal-count hunks 1-to-1 moved coverage to blank line 4
# and left `x();` at line 3 uncovered, so a second fix changing line 3 to `z(); // ab` kept a stale pass for v.test.sh.
t_rerunkeptlinesmove() {
  setup '[]'
  local w=$T/$CASE/cards/c7 t1 b
  echo v > "$R/v.test.sh"; echo q > "$R/q.test.sh"; printf '%s\n' 1 2 '// a' 'x(); // b' 5 > "$R/s.js"
  cachelistsetup v.test.sh q.test.sh s.js
  b=$(git -C "$R" rev-parse HEAD:s.js) && t1=$(git -C "$w" write-tree) \
    && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" && printf 'pass\t%s\n' {v,q}.test.sh >> "$w.rerun" \
    && printf '%s\n' 1 2 'x(); // ab' '' 5 > "$w/s.js" && git -C "$w" add -A || fail "the first fix could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nq.test.sh\tq.test.sh' \
    cachelistrun 'printf "v.test.sh\ts.js\t%s\t4\t4\t%s\n" '"$b $t1"' > "$TESTLINES" || exit 1
      rerunsince "$wt" one "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tv.test.sh\npass\tq.test.sh' ] \
    || fail "after a comment-only first fix moving x(); from line 4 to line 3 (rerunsince \$wt one HEAD tree), the list did not keep v.test.sh and q.test.sh (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
  printf '%s\n' 1 2 'z(); // ab' '' 5 > "$w/s.js" && git -C "$w" add -A || fail "the second fix could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nq.test.sh\tq.test.sh' \
    cachelistrun 'rerunsince "$wt" two "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tq.test.sh' ] \
    || fail "after a second fix changing moved code line 3 to z(); // ab (rerunsince \$wt two HEAD tree), the list kept a stale pass for v.test.sh (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (h2e17e8e0dc3d): cardfailed() (lib/cardland.sh) emitted a repeat test block without the fix-round
# count (tfix), so the Board and blockhead() (lib/push.sh) both omitted the fix-round count.
t_rerunrepeathead() {
  setup '[]'; fx_wt "echo two >> a.txt" b.txt one
  mkdir -p "$FXWT.testlog"
  printf '%s\n' 'TESTRUN files=1' '== b.test' '-- FAIL b.test' > "$FXWT.testlog/files"
  printf '%s\n' '== b.test' 'FAIL [flaky]: nope' '-- FAIL b.test' > "$FXWT.test"
  fx_in 'verdicts() { echo "{\"verdicts\":[]}"; }; testrulespass() { :; }; record() { :; }; keepbody() { :; }; testattempt() { :; }
    block() { printf "%s\n" "$4" > "$T/$CASE/blocked"; }
    testsigkeep "$FXWT" "$(testfails "$FXWT.test" 1)" || exit 3
    c=c7 n=7 wt=$FXWT rc=1 sec=1 tfix=1 own="" voids=0 repaired="" tmain="" issue="{}" cardfailed
    r=$(head -n 1 "$T/$CASE/blocked")
    printf "%s\n%s\n%s\n%s\n" "$r" "$(blockhead "$r")" "$(blockhead "the changed tests failed again $(testrepeatwhy 2) (exit 1); nothing landed.")" "$(blockhead "the changed tests failed again $(testrepeatwhy) (exit 1); nothing landed.")"'
  [ "$RC" = 0 ] \
    && [[ $(sed -n 1p "$T/$CASE/run.out") == *"the same way as before an earlier test-fix round:"*", after 1 fix round (exit 1); nothing landed." ]] \
    && [ "$(sed -n 2p "$T/$CASE/run.out")" = 'the tests failed the same way after 1 fix round' ] \
    && [ "$(sed -n 3p "$T/$CASE/run.out")" = 'the tests failed the same way after 2 fix rounds' ] \
    && [ "$(sed -n 4p "$T/$CASE/run.out")" = 'the tests failed the same way as before an earlier fix round' ] \
    || fail "cardfailed or blockhead missed the repeat fix-round count (exit $RC): $(cat "$T/$CASE/run.out" 2>&1)"
}
