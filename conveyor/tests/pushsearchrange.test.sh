#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the landings that the search for the landing that broke a failed file runs (pushsearch(),
# lib/pushrun.sh): the halving, and a landing that lacks the file or its failed case. The search's other cases are in
# pushfixsince.test.sh. The fixtures are pushtests.test.sh's (pushfix, batchlanding, pushnow), in helpers/pushtests.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# Bug it catches: the halving names a neighbour of the landing, or needs a 7th run, for some place of 21. The real push
# of pushsearchhalves has one place; here each place has an answer from arithmetic in place of a test run.
t_pushsearchany() {
  setup '[]'
  fx_in 'sha=s21; for i in $(seq 1 21); do lands+=("s$i c$i $i"); done
    pushholds() { :; } # each commit has the file
    pushbroken() { searched=$((searched + 1)); place=${2#s}; [ "$place" != 1^ ] || place=0; [ "$place" -ge "$broke" ]; }
    for broke in $(seq 0 21); do
      searched=0; pushsearch f 0 || exit 4
      want="s$broke c$broke $broke"; [ $broke != 0 ] || want=1
      [ "$old$by" = "$want" ] && [ $searched -le 6 ] && { [ $broke != 0 ] || [ $searched = 1 ]; } ||
        { echo "broken at $broke: $old$by after $searched runs"; exit 5; }
    done'
  [ "$RC" = 0 ] || fail "search (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bugs it catches: a run of the search had every case of the file, and a landing from before the case was written failed
# with a runner that refuses a name it does not have, so an older landing was named.
t_pushsearchcases() {
  local tip broke
  pushfix true
  git -C "$R" rm -q lib/cart.test.js && echo 't_old() { :; }' > "$R/lib/cart.test.sh" && git -C "$R" add lib || fail "case file"
  batchlanding old 3
  echo 't_total() { false; }' >> "$R/lib/cart.test.sh"
  batchlanding broke 4
  broke=$tip
  batchlanding later 5
  # The stand-in runner runs the cases of its list, else each case, and fails for a case that the file does not have.
  printf '%s\n' 'want=$(cut -f3 "${CONVEYOR_TEST_RERUN:-/dev/null}" | paste -sd,)' 'echo "$(git rev-parse HEAD) $want" >> "$STUB/ran"' \
    'if grep -q "^t_total" "$1"; then echo "FAIL [total]: no"; exit 1; fi' '[ -z "$want" ]' > "$STUB/one"
  pushnow 'push later 5'
  [ "$(cat "$STUB/ran")" = "$(printf '%s \n%s \n%s total' "$tip" "$tip" "$broke")" ] || fail "wrong runs or cases: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${broke:0:12} of broke"* ]] || fail "wrong landing: $(st 'select(.step == "push")')"
}
# c3 takes lib/cart.test.js out, and c4 puts it back failing. Then the push of c4. The search ran once, before c1.
searchgap() {
  git -C "$R" rm -q lib/cart.test.js || fail "take the file out"
  batchlanding gone 3
  git -C "$R" checkout -q "$l2" -- lib/cart.test.js || fail "put the file back"
  batchlanding back 4
  pushnow 'push back 4'
  [ "$(cat "$STUB/ran")" = "$(printf '%s lib/cart.test.js\n' "$tip" "$tip" "$(git -C "$R" rev-parse "$l1^")")" ] ||
    fail "want one run of the search, before c1: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}
# Bug it catches: an older landing was named for a file that a later landing took out, so cleared, and a newer one put
# back failing.
t_pushsearchgap() {
  local tip
  pushfix true early
  # The file passes at c0, which has no cart.js yet.
  echo 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; [ ! -e lib/cart.js ] || bash "$1"' > "$STUB/one"
  searchgap
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${tip:0:12} of back)"* ]] || fail "wrong landing: $(st 'select(.step == "push")')"
}
# Bug it catches: with such a gap the commit before the oldest landing did not run, so the landing that put the file back
# was named for a file that failed before all of them.
t_pushsearchgapold() {
  local tip
  pushfix true early
  searchgap
  [[ $(st 'select(.step == "push") | .reason') == *"it failed before the landings since the last push too"* ]] || fail "a landing was named: $(st 'select(.step == "push")')"
}
