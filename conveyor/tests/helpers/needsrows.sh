# SPDX-License-Identifier: Apache-2.0
# Case helpers of the Foreman's needs-you rows: each case file that uses one sources this file.
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)

# The Foreman's needs-you rows of a snapshot, as its watcher and `foreman status` make them (PROBLEMS,
# pylib/foreman/watch_jq.py): key TAB kind TAB issues TAB text, one a line. Fails, its output printed, when they do
# not read the snapshot.
needsrows() { # <snapshot json file> <now, epoch seconds>
  PYTHONPATH=$SRC python3 -S -c '
import sys
from pylib.foreman import watch_jq, watch_record as R
R.PROBLEMS = watch_jq.problems()
rc, out = R.problems(open(sys.argv[1], encoding="utf-8").read(), "--argjson", "push", "600", "--argjson", "now", sys.argv[2],
                     "--argjson", "poll", "60", "--argjson", "await", "[]", "--argjson", "kept", "[]", "--argjson", "owed", "[]",
                     "--argjson", "hist", "[null]", "--slurpfile", "kinds", sys.argv[3])
print("\n".join(out))
sys.exit(rc)' "$1" "$2" "$SRC/../.claude/scripts/dashboard_needs.json" 2>&1
}
