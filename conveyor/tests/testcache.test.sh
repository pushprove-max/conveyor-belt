#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the test results cache's lookup (cachehits(), lib/testcache.sh) scoped to the files a run selected, in a
# card's run (cacheoff()) and in the run before a push (pushtests(), lib/pushrun.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# $TESTCACHE holds a pass of a.test.sh and of b.test.sh, on main's files. The card changes a.test.sh alone, so its
# Test step (tests(), which sets TEST_FILES through listcmd() before testkeep() calls cacheoff()) selects a.test.sh
# alone, and b.test.sh is unchanged. Bug it catches: cacheoff() looked up every row of $TESTCACHE, hashed b.test.sh's
# row too and wrote its pass and off lines to the card's list, so passlist() put b.test.sh, a file the card never
# selected, in its passed units; and a tests() that lost TEST_FILES before cacheoff() would do the same. The trace of
# the card's lookup is its own file (picked.hashed), so it must hold a.test.sh's row and no other. A lookup whose
# TEST_FILES names a.test.sh and b.test.sh must still keep off and name b.test.sh, its unchanged pass (a filter that
# drops every hit of a selection would run it again), and not a.test.sh, which changed. A lookup with no TEST_FILES
# (the whole test on main) still keeps off b.test.sh, a file no selection names.
t_cacheoffpicked() {
  setup '[]'
  local w=$T/$CASE/cards/c7
  echo a > "$R/a.test.sh"; echo b > "$R/b.test.sh"
  cachelistsetup a.test.sh b.test.sh
  echo a2 >> "$w/a.test.sh" && git -C "$w" add -A || fail "the card's change could not be staged"
  # shellcheck disable=SC2016 # expanded in cachelistrun's shell
  LASTPASS='' cachelistrun 'printf "a.test.sh\ta.test.sh\nb.test.sh\tb.test.sh\n" | cachesums "$CONVEYOR_MAIN" | awk -F"\t" -v OFS="\t" "{ \$1 = \$1 OFS \"c0\"; print }" > "$TESTCACHE" || exit 1
    eval "sums0 ()$(declare -f cachesums | tail -n +2)"; cachesums() { if [ -n "${H:-}" ]; then tee -a "$H" | sums0 "$@"; else sums0 "$@"; fi; }
    eval "off0 ()$(declare -f cacheoff | tail -n +2)"; cacheoff() { H=$T/$CASE/picked.hashed off0 "$@"; cat "$1.rerun" > "$T/$CASE/picked" 2>/dev/null; }
    unset BASH_ENV; tests "$wt" > /dev/null || exit 1; unset -f cacheoff; eval "cacheoff ()$(declare -f off0 | tail -n +2)"
    rm -f "$wt.rerun"; TEST_FILES=$'\''a.test.sh\nb.test.sh'\'' cacheoff "$wt" > "$T/$CASE/both.out" || exit 1
    { [ ! -e "$wt.rerun" ] || mv "$wt.rerun" "$T/$CASE/both"; } || exit 1
    TEST_FILES="" cacheoff "$wt" > /dev/null'
  [ "$(cat "$T/$CASE/picked.hashed" 2>&1)" = $'a.test.sh\ta.test.sh' ] \
    || fail "the Test step of a card that changes a.test.sh alone did not hash a.test.sh's row of \$TESTCACHE alone: $(cat "$T/$CASE/picked.hashed" "$T/$CASE/run.out" 2>&1)"
  ! grep -qF b.test.sh "$T/$CASE/picked" "$w.testlist" 2>/dev/null \
    || fail "the Test step of a card that changes a.test.sh alone kept off or listed b.test.sh: $(cat "$T/$CASE/picked" "$w.testlist" 2>&1)"
  [ "$(sort "$T/$CASE/both" 2>&1)" = $'off\tb.test.sh\npass\tb.test.sh' ] && grep -qxF $'TESTRUN why\tb.test.sh\tkept from the run at c0' "$T/$CASE/both.out" \
    || fail "cacheoff with TEST_FILES a.test.sh and b.test.sh did not keep off and name the unchanged pass of b.test.sh alone: $(cat "$T/$CASE/both" "$T/$CASE/both.out" "$T/$CASE/run.out" 2>&1)"
  [ "$(sort "$w.rerun" 2>&1)" = $'off\tb.test.sh\npass\tb.test.sh' ] \
    || fail "cacheoff with no TEST_FILES did not keep off the unchanged pass of b.test.sh: $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# The run before the push of c2 (pushtests()) runs lib/cart.test.js, the file linked to the landings, and $TESTCACHE
# also holds a pass of lib/other.test.js, which no landing links. Bug it catches: pushtests() looked up every row of
# $TESTCACHE, so each push hashed the inputs of every file ever kept, not only of the files it was to run. The
# lookup must hash lib/cart.test.js's row and not lib/other.test.js's. The row of lib/cart.test.js holds its hash on
# c2's inputs, so the push must still find that hit and not run the file again (a filter that drops every hit of a
# selection would run it).
t_cachepushfs() {
  pushfix true
  # shellcheck disable=SC2016 # expanded in the loop's shell
  pushnow 'mkdir -p "${TESTCACHE%/*}" && { printf "lib/cart.test.js\tlib/cart.js\n" | cachesums "$CONVEYOR_MAIN" | awk -F"\t" -v OFS="\t" "{ \$1 = \$1 OFS \"c0\"; print }"
      printf "h2\tc0\tlib/other.test.js\tlib/other.js\n"; } > "$TESTCACHE" || exit 1
    eval "sums0 ()$(declare -f cachesums | tail -n +2)"; cachesums() { tee -a "$T/$CASE/hashed" | sums0 "$@"; }; push c2 2'
  grep -qxF $'lib/cart.test.js\tlib/cart.js' "$T/$CASE/hashed" 2>/dev/null && ! grep -qF lib/other.test.js "$T/$CASE/hashed" \
    || fail "the run before the push of c2 did not hash lib/cart.test.js's row alone: $(cat "$T/$CASE/hashed" "$T/$CASE/push.out" 2>&1)"
  grep -qF '1 test file(s) linked to the landings since the last push passed before' "$T/$CASE/push.out" && ! grep -qF lib/cart.test.js "$STUB/ran" 2>/dev/null \
    || fail "the run before the push of c2 ran lib/cart.test.js again though its pass on c2's inputs is in \$TESTCACHE: $(cat "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
}
