#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the kept snapshot (commands/snapshot.sh) and the remote's refs, which the build reads (atorigin()), and
# the times line a build writes as it ends (snaptimesadd).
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

# Bug it catches (self-heals list): a build that ends adds its own times line through snaptimesadd's call of times_add
# (pylib/snapshot/facts.py, by PYMOD), after the line the live feed left pending, and cuts the file to its last
# SNAPTIMESKEEP lines. A call that wrote nothing would leave `snapshot --times` and health's p95 on old builds.
t_snaptimesbuild() {
  local k i x p='{"at":"2026-01-01T00:00:00Z","pid":7,"fresh":false,"ok":false,"why":"timed out after 9.000 s","s":{"total":9.000}}'
  k=$(sed -n 's/.* SNAPTIMESKEEP=\([0-9]*\) .*/\1/p' "$SRC/commands/snapshot.sh")
  setup '[]'
  for ((i = 1; i <= k; i++)); do echo "{\"old\":$i}"; done > "$ST/snapshot.json.times" && echo "$p" > "$ST/snapshot.json.times.7.pending" \
    || fail "the times file or the pending line could not be written"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  x=$(jq -sc --argjson k "$k" --argjson p "$p" \
    '[length == $k, .[0] == {old: 3}, .[-2] == $p, (.[-1] | .ok == true and (.s.total | type) == "number")]' "$ST/snapshot.json.times")
  [ "$x" = '[true,true,true,true]' ] && [ ! -e "$ST/snapshot.json.times.7.pending" ] \
    || fail "after a build of a full times file ($k lines) and one pending line: [kept $k, oldest two cut, pending line next, the build's own ok line last] = $x; $(tail -2 "$ST/snapshot.json.times")"
}
