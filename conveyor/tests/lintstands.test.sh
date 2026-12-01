#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: when the landing gate's lint pass stands on a main that moved (lintstands(), conveyor/lib/lint.sh, read
# by lintgate() there), so a card fitted onto a newer main runs no lint command again.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Card c7 changes line 1 of b.txt and of page.md, and its landing gate's lint passes, with <commands> (a JSON array) as
# the pack's lint commands, $L in each the stub linter $STUB/lint (it notes each run in $STUB/lint-args and passes).
# Then main adds a line at the end of page.md, the change is fitted onto main as settle() fits it, and the gate runs
# again. The two gates' exits are on the lines rc1= and rc2= of run.out.
standsrefit() { # <commands>
  setup '[]'
  printf '%s\n' 'echo "run $*" >> "$STUB/lint-args"; exit 0' > "$STUB/lint" || fail "the stub linter"
  tune --arg l "bash $STUB/lint" --argjson c "$1" '.lint = {commands: ($c | map(.run |= gsub("\\$L"; $l)))}'
  fx_wt 'sed -i "1s/.*/card/" b.txt page.md' b.txt "$(seq 10)" page.md "$(seq 10)"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintgate c7 7 "$FXWT" "{}" prompt br land; echo "rc1=$?"
    echo main >> "$R/page.md" && git -C "$R" commit -qam "main moves" && git -C "$FXWT" diff --cached --binary > "$FXWT.p" \
      && git -C "$FXWT" reset -q --hard main && git -C "$FXWT" apply --index "$FXWT.p" || exit 3
    lintgate c7 7 "$FXWT" "{}" prompt br land; echo "rc2=$?"'
}
# Bug (#1911): the pass stood only when main changed none of the card's files, a page under docs/ too, which no lint
# command reads. On a busy belt each landing changed one of the card's pages, so the card ran its whole lint at each
# fit, lost the race to the next landing each time, and never landed. Main changes page.md, which the one command
# (*.txt) does not read: the second gate runs no command and writes no lint line.
t_lintstandsunread() {
  standsrefit '[{"files": ["*.txt"], "run": "$L {files}"}]'
  [ "$(grep '^rc' "$T/$CASE/run.out" | paste -sd' ')" = 'rc1=0 rc2=0' ] && [ "$(grep -c '^run ' "$STUB/lint-args")" = 1 ] \
    && [ "$(st 'select(.step == "lint") | "\(.result) \(.lint.gate)"' | paste -sd,)" = 'pass land' ] \
    && grep -q 'main changed none of its files that lint reads, nor the lint settings, since its lint passed, so that pass stands' "$T/$CASE/run.out" \
    || fail "lint ran again after main changed only page.md, a file of the card that no lint command reads (3: no refit): rc $RC, $(cat "$T/$CASE/run.out"); runs: $(cat "$STUB/lint-args")"
}
# The bound of that fix: a file of the card that any one command reads counts. A second command lints *.md, so main's
# change to page.md can change its result: the pass does not stand, and both commands run again.
t_lintstandsread() {
  standsrefit '[{"files": ["*.txt"], "run": "$L {files}"}, {"files": ["*.md"], "run": "$L {files}"}]'
  [ "$(grep '^rc' "$T/$CASE/run.out" | paste -sd' ')" = 'rc1=0 rc2=0' ] && [ "$(grep -c '^run ' "$STUB/lint-args")" = 4 ] \
    && [ "$(st 'select(.step == "lint") | "\(.result) \(.lint.gate)"' | paste -sd,)" = 'pass land,pass land' ] && ! grep -q 'so that pass stands' "$T/$CASE/run.out" \
    || fail "the lint pass stood after main changed page.md, which the second command (*.md) reads (3: no refit): rc $RC, $(cat "$T/$CASE/run.out"); runs: $(cat "$STUB/lint-args")"
}
