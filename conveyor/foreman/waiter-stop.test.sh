#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# waiter.test.sh stopped by a TERM, as its `# timeout:` limit stops it, while one case still runs and one has passed.
# Bug: no test ran its TERM trap (report "a TERM"). A normal run ends through report '' alone, so the file still passed
# with the trap removed or broken, and a stop at its limit again named no case that had stalled.
# This runs the file itself: the report and its traps are the file's own top level, with no function to call apart.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
. "$SRC/../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
. "$SRC/../tests/wait.sh"
D=$(mktemp -d); trap 'exec {h}<>"$D/hold" {h}>&-; rm -rf "$D"' EXIT
mkdir "$D/bin" "$D/tmp" && mkfifo "$D/hold" || exit 1
# The case `why` stalls in its fixture's mkdir (its config folder) until the hold FIFO is closed, then fails; every
# other mkdir is the real one. It notes its pid in stalled first.
real=$(type -P mkdir)
{ echo '#!/usr/bin/env bash'
  echo "case \" \$* \" in *'/why/config '*) echo \$\$ > '$D/stalled'; cat '$D/hold' > /dev/null; exit 1 ;; esac"
  echo "exec '$real' \"\$@\""; } > "$D/bin/mkdir" && chmod +x "$D/bin/mkdir" || exit 1
PATH=$D/bin:$PATH TMPDIR=$D/tmp CONVEYOR_SHELL_TEST_CASE=why,oldpid bash "$SRC/waiter.test.sh" > "$D/out" 2>&1 & p=$!
wait_until "[ -s '$D/stalled' ] && compgen -G '$D/tmp/*/oldpid.passed' > /dev/null" \
  || { echo "not ok - the case why did not stall or the case oldpid did not pass: $(cat "$D/out")"; kill "$p"; exit 1; }
kill -TERM "$p"; wait "$p"; rc=$?
# The stalled case's mkdir stand-in fails once the hold is closed; its case then ends.
exec {h}<>"$D/hold" {h}>&-
s=$(cat "$D/stalled"); wait_until "! kill -0 $s 2>/dev/null" || echo "the stalled case's mkdir $s did not end" >&2
out=$(cat "$D/out")
[ "$rc" = 1 ] || { echo "not ok - waiter.test.sh stopped by a TERM exited $rc, not 1 (its TERM trap's report): $out"; exit 1; }
grep -qxF 'FAIL [why]: had not passed when a TERM stopped the file' <<<"$out" \
  || { echo "not ok - waiter.test.sh stopped by a TERM did not name its stalled case why: $out"; exit 1; }
grep -qxF 'ok oldpid' <<<"$out" && ! grep -qF 'FAIL [oldpid]' <<<"$out" \
  || { echo "not ok - waiter.test.sh stopped by a TERM did not name its passed case oldpid as passed, or named it failed: $out"; exit 1; }
echo "ok - waiter.test.sh stopped by a TERM names the case still running and the case that passed"
