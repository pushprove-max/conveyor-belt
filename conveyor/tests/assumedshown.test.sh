#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the card's kept `Assumed:` lines (<worktree>.assumed, assumedkeep(), lib/donewhen.sh) in the prompt of
# each session (session(), lib/session.sh), whose reply's own lines replace them.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug (review of card 0): a fresh review fix (control fix-session fresh) was told the findings but not the card's kept
# Assumed: line, so its reply, which replaces the kept lines and with none withdraws them all, dropped a reading the
# review never rejected. A fresh fix session of card c7 runs (the real session(), the CLI stubbed) with one kept line:
# its prompt must show it under ASSUMEDKEPT's heading.
t_assumedshown() {
  setup '[]'
  fx_wt 'echo two >> z.txt' z.txt one
  fx_settings
  G=$STUB sandboxstubs
  echo 'Assumed: the short reading: the issue names one file' > "$FXWT.assumed" || fail "the kept Assumed: line could not be written"
  fx_in 'session "$FXWT" "Fix the findings." fix fix >/dev/null'
  grep -qxF '# The card'"'"'s Assumed lines' "$STUB/brief" 2>/dev/null && grep -qxF 'Assumed: the short reading: the issue names one file' "$STUB/brief" \
    || fail "the fresh fix session's prompt (exit $RC) does not show the kept Assumed: line under its heading: $(cat "$STUB/brief" "$T/$CASE/run.out" 2>&1)"
}
