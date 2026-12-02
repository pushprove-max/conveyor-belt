#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The dataset lock's cases of conveyor/bench/swe.sh and swe_arms.sh (swe_trial) are in conveyor/bench/swe_harness.test.py,
# which the area map keeps outside. Bug it catches: the only thing that selected that file for a change to either
# script was its link in .conveyor/test-links.json, and test-changed.sh drops a link to a test file that has a pass on
# record (livelinks, conveyor/jq/linkslive.jq). Release prep selects through test-changed.sh alone
# (conveyor/lib/fulltest.sh suitereuse()), so after one pass of the Python file, a change to swe_arms.sh or swe.sh
# alone did not run it. This test runs that input: the real script, a pass of swe_harness.test.py on record, the
# link, and a change to each script alone, listed as release prep lists it (CONVEYOR_TEST_LIST).
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P); ROOT=$(dirname "$HERE")
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
# The loop's test step sets these: left set, the listing would name the card's own files as well.
unset CONVEYOR_TEST_LOG CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_FILE CONVEYOR_TEST_FILELIST CONVEYOR_TEST_RERUN CONVEYOR_TEST_CASES BASH_ENV
PY=conveyor/bench/swe_harness.test.py
R=$T/r; S=$T/state; mkdir -p "$R/.conveyor" "$R/conveyor/bench" "$R/conveyor/tests" "$R/conveyor/lib" "$R/conveyor/jq" "$S"
cp "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/lint-shell.sh" "$R/.conveyor/"
: > "$R/.conveyor/test-lint.sh"; : > "$R/.conveyor/no-browser-tests.sh"; : > "$R/.conveyor/no-records-split.sh"
cp "$ROOT/conveyor/lib/code.awk" "$R/conveyor/lib/"; cp "$ROOT/conveyor/jq/linkslive.jq" "$R/conveyor/jq/"
printf '%s\n' '{"outside": "conveyor/conveyor.sh"}' '{"outside": "conveyor/lib/code.awk"}' '{"outside": "conveyor/jq/linkslive.jq"}' \
  "{\"outside\": \"$PY\"}" '{"area": "bench", "file": "conveyor/bench/swe.sh"}' '{"area": "bench", "file": "conveyor/bench/swe_arms.sh"}' \
  '{"area": "bench", "test": "swebench.test.sh"}' > "$R/.conveyor/engine-areas.json"
# The links as the checkout holds them: each script links the Python file.
jq -n --arg p "$PY" '{"conveyor/bench/swe.sh": [$p], "conveyor/bench/swe_arms.sh": [$p]}' > "$R/.conveyor/test-links.json"
printf 'swe_trial() {\n  echo trial\n}\n' > "$R/conveyor/bench/swe_arms.sh"
printf 'swe_main() {\n  echo main\n}\n' > "$R/conveyor/bench/swe.sh"
printf 'import unittest\n' > "$R/$PY"
printf 't_swebench() {\n  :\n}\n' > "$R/conveyor/tests/swebench.test.sh"
# The state folder the script reads its passes from (conveyor.sh state-dir), with a pass of the Python file on record.
printf '#!/usr/bin/env bash\n[ "${1:-}" != state-dir ] || echo "%s"\n' "$S" > "$R/conveyor/conveyor.sh"
printf 'h1\tc0\t%s\tconveyor/bench/swe_harness.py\n' "$PY" > "$S/testpasses.tsv"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init || { echo "not ok - the scratch repo could not be made"; exit 1; }
rc=0
# The input holds the bug's state: with the pass on record, linkslive.jq drops both links. Without it, the cases below
# would pass through the link and catch nothing.
live=$(cd "$R" && jq -c --rawfile t <(cut -f3 "$S/testpasses.tsv") -f conveyor/jq/linkslive.jq .conveyor/test-links.json)
if [ "$live" = '{"conveyor/bench/swe.sh":[],"conveyor/bench/swe_arms.sh":[]}' ]; then echo "ok - a pass of $PY on record drops its links"
else echo "not ok - a pass of $PY on record, the links read as '$live', not both dropped: the cases below test no dropped link"; rc=1; fi
# listed <changed file>: change the file alone, list its tests as release prep does, and undo the change.
for f in conveyor/bench/swe_arms.sh conveyor/bench/swe.sh; do
  sed -i.bak 's/echo /echo changed /' "$R/$f" && rm -f "$R/$f.bak"
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  if grep -qxF "$PY" "$T/list" 2>/dev/null; then echo "ok - a change to $f alone lists $PY with its pass on record"
  else echo "not ok - a change to $f alone, a pass of $PY on record: listed '$(paste -sd' ' "$T/list" 2>&1)', not $PY: $(tail -n 5 "$T/out")"; rc=1; fi
  git -C "$R" checkout -q -- "$f"
done
exit "$rc"
