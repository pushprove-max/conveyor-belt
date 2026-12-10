#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the kept snapshot (commands/snapshot.sh) and the remote's refs, which the build reads (atorigin()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh" # snapsamenow()

# Bug it catches (self-heals list): a `git push` by hand from main's checkout moves only origin's ref here
# (refs/remotes/origin/main), which no input of the kept snapshot watched, so snapsame() kept it, redated, and
# queue.red still listed a push fix whose commit origin then held (redqueued(), atorigin()) until SNAPIDLE passed.
t_snaporiginpush() {
  setup '[]'
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  [ "$(snapsamenow)" = same ] || fail "snapsame() did not keep the snapshot it had just built"
  git -C "$R" commit -q --allow-empty -m 'pushed by hand' && git -C "$R" push -q origin HEAD:main 2>/dev/null || fail "the push by hand failed"
  [ "$(snapsamenow)" = due ] || fail "snapsame() kept the snapshot after a push by hand moved refs/remotes/origin/main"
}
