#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the lint pass a card keeps for a retry that lands on the owner's yes (<worktree>.linted: lintpassed(),
# lib/lint.sh; lintedown() and block(), lib/push.sh): the engine writes it at each passing gate run, and block() keeps
# only the pass the engine wrote.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: block() kept a <worktree>.linted that a session wrote (a subshell stands in for the session's own
# process), so a retry that lands on the owner's yes let its review gate take that pass, and ran no linter. A card built
# with Lint check off gets no real pass, so the file is the session's alone. block() keeps only the pass the engine wrote.
t_lintyesforged() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '(lintpassed "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" x); [ -s "$FXWT.linted" ] || exit 7
    block c7 7 "$FXWT" "visible change: needs a yes"'
  [ "$RC" = 0 ] && [ -d "$ST/kept/c7" ] && [ ! -e "$ST/kept/c7/c7.linted" ] \
    || fail "block() kept a .linted the engine did not write (exit $RC): $(ls "$ST/kept/c7" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: block() kept <worktree>.linted as a symbolic link with a relative target. Beside the worktree it
# read as the engine's own pass (the target c7.pass there holds it), so lintedown() held; moved to kept/c7, the same
# link reads kept/c7/c7.pass, a file a session can forge, and the retry's review gate took that pass. No link is kept.
t_lintyeslink() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintpassed "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" x && mv "$FXWT.linted" "$FXWT.pass" && ln -s c7.pass "$FXWT.linted" || exit 7
    block c7 7 "$FXWT" "visible change: needs a yes"'
  [ "$RC" = 0 ] && [ -d "$ST/kept/c7" ] && [ ! -L "$ST/kept/c7/c7.linted" ] && [ ! -e "$ST/kept/c7/c7.linted" ] \
    || fail "block() kept a .linted that is a link to c7.pass (exit $RC): $(ls -l "$ST/kept/c7" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the review gate's lint run after its fix session passed but wrote no <worktree>.linted, so a card
# that then stopped for the owner's yes ran lint again on the same change and main after the yes. The stub lintrun
# finds one finding, then none; the pass after the fix stands (lintstands()) and is the engine's own (lintedown()).
t_lintfixpassed() {
  ckpt after_build
  tune '.lint = {commands: [{files: ["*"], run: "true"}]}'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'packget lint l || exit 7; LR=0
    lintrun() { LR=$((LR + 1)); LINT_WHY=""; : > "$4"; [ "$LR" = 1 ] || return 0
      echo "{\"n\": 1, \"run\": \"true\", \"result\": \"findings\", \"sec\": 0, \"triggered\": false, \"reported\": [{\"file\": \"a\", \"line\": 1, \"text\": \"W1\"}]}" > "$4"; return 1; }
    session() { echo fixed; }; checkedgate() { return 0; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$? runs=$LR"; lintstands "$FXWT" "$l" && lintedown "$FXWT" && echo stands'
  grep -qx 'rc=2 runs=2' "$T/$CASE/run.out" && grep -qx stands "$T/$CASE/run.out" \
    || fail "the review gate's pass after its fix session did not stand (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$FXWT.linted" 2>&1)"
}
