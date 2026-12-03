#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The dataset lock's cases of conveyor/bench/swe.sh and swe_arms.sh (swe_trial) are in conveyor/bench/swe_harness.test.py,
# which the area map keeps outside. Bug it catches: the only thing that selected that file for a change to either
# script was its link in .conveyor/test-links.json, and test-changed.sh drops a link to a test file that has a pass on
# record (livelinks, conveyor/jq/linkslive.jq). Release prep selects through test-changed.sh alone
# (conveyor/lib/fulltest.sh suitereuse()), so after one pass of the Python file, a change to swe_arms.sh or swe.sh
# alone did not run it. This test runs that input: the real script, a pass of swe_harness.test.py on record, the
# link, and a change to each script alone, listed as release prep lists it (CONVEYOR_TEST_LIST).
# The last case uses the same scratch repo for a second bug: livelinks gave linkslive.jq no test files ($s, which
# `conveyor.sh testpaths` answers from the pack's tests.patterns), so the link of tests/test_x.py, a test file of
# the pack but no *.test.* file, to the Python file was dropped, and a change to test_x.py alone did not run it.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P); ROOT=$(dirname "$HERE")
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
# The loop's test step sets these: left set, the listing would name the card's own files as well.
unset CONVEYOR_TEST_LOG CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_FILE CONVEYOR_TEST_FILELIST CONVEYOR_TEST_RERUN CONVEYOR_TEST_CASES BASH_ENV
# The scratch repo holds no pylib/: the script's pylib.testsel is this checkout's (tsel in test-changed.sh).
export CONVEYOR_TESTSEL_CODE=$ROOT/conveyor
PY=conveyor/bench/swe_harness.test.py
R=$T/r; S=$T/state; mkdir -p "$R/.conveyor" "$R/conveyor/bench" "$R/conveyor/tests" "$R/conveyor/lib" "$R/conveyor/jq" "$S"
cp "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/lint-shell.sh" "$R/.conveyor/"
: > "$R/.conveyor/test-lint.sh"; : > "$R/.conveyor/no-browser-tests.sh"; : > "$R/.conveyor/no-records-split.sh"
cp "$ROOT/conveyor/lib/code.awk" "$R/conveyor/lib/"; cp "$ROOT/conveyor/jq/linkslive.jq" "$R/conveyor/jq/"
printf '%s\n' '{"outside": "conveyor/conveyor.sh"}' '{"outside": "conveyor/lib/code.awk"}' '{"outside": "conveyor/jq/linkslive.jq"}' \
  "{\"outside\": \"$PY\"}" '{"area": "bench", "file": "conveyor/bench/swe.sh"}' '{"area": "bench", "file": "conveyor/bench/swe_arms.sh"}' \
  '{"area": "bench", "test": "swebench.test.sh"}' > "$R/.conveyor/engine-areas.json"
# The links as the checkout holds them: each script links the Python file. tests/test_x.py links $GONE too, a file the
# listing runs but no test file by the pack's patterns (the stub's testpaths, below), with a pass on record, so
# linkslive.jq drops its link: the last case tells by it that livelinks read the links through linkslive.jq, not the
# raw links it falls back to when that read fails.
GONE=conveyor/bench/swe_lock.test.sh
jq -n --arg p "$PY" --arg g "$GONE" '{"conveyor/bench/swe.sh": [$p], "conveyor/bench/swe_arms.sh": [$p], "tests/test_x.py": [$p, $g]}' > "$R/.conveyor/test-links.json"
mkdir -p "$R/tests" && printf 'import unittest\n' > "$R/tests/test_x.py" && printf 'true\n' > "$R/$GONE"
printf 'swe_trial() {\n  echo trial\n}\n' > "$R/conveyor/bench/swe_arms.sh"
printf 'swe_main() {\n  echo main\n}\n' > "$R/conveyor/bench/swe.sh"
printf 'import unittest\n' > "$R/$PY"
printf 't_swebench() {\n  :\n}\n' > "$R/conveyor/tests/swebench.test.sh"
# The state folder the script reads its passes from (conveyor.sh state-dir), with a pass of the Python file on record.
# Its testpaths stands for the pack's tests.patterns (lib/issues.sh testpaths()) of a pack of Python tests: *.test.py
# files and tests/test_*.py.
printf '#!/usr/bin/env bash\n[ "${1:-}" != state-dir ] || echo "%s"\n[ "${1:-}" != testpaths ] || grep -E %s || :\n' \
  "$S" "'(^|/)[^/]+\\.test\\.py\$|^tests/test_[^/]+\\.py\$'" > "$R/conveyor/conveyor.sh"
printf 'h1\tc0\t%s\tconveyor/bench/swe_harness.py\n' "$PY" "$GONE" > "$S/testpasses.tsv"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init || { echo "not ok - the scratch repo could not be made"; exit 1; }
rc=0
# The input holds the bug's state: with the pass on record, linkslive.jq drops both links. Without it, the cases below
# would pass through the link and catch nothing.
# $s: the test files among the passes' files and the links' keys, as livelinks asks the stub's testpaths for them.
live=$(cd "$R" && jq -c --rawfile t <(cut -f3 "$S/testpasses.tsv") \
  --rawfile s <(printf '%s\n' "$PY" conveyor/bench/swe.sh conveyor/bench/swe_arms.sh tests/test_x.py | bash conveyor/conveyor.sh testpaths) \
  -f conveyor/jq/linkslive.jq .conveyor/test-links.json)
if [ "$live" = '{"conveyor/bench/swe.sh":[],"conveyor/bench/swe_arms.sh":[],"tests/test_x.py":["'"$PY"'"]}' ]; then echo "ok - a pass of $PY on record drops the scripts' links"
else echo "not ok - a pass of $PY on record, the links read as '$live', not the scripts' dropped and tests/test_x.py's kept: the cases below test no dropped link"; rc=1; fi
# listed <changed file>: change the file alone, list its tests as release prep does, and undo the change.
for f in conveyor/bench/swe_arms.sh conveyor/bench/swe.sh; do
  sed -i.bak 's/echo /echo changed /' "$R/$f" && rm -f "$R/$f.bak"
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  if grep -qxF "$PY" "$T/list" 2>/dev/null; then echo "ok - a change to $f alone lists $PY with its pass on record"
  else echo "not ok - a change to $f alone, a pass of $PY on record: listed '$(paste -sd' ' "$T/list" 2>&1)', not $PY: $(tail -n 5 "$T/out")"; rc=1; fi
  git -C "$R" checkout -q -- "$f"
done
# A change to tests/test_x.py alone: its link to $PY stands only when livelinks passes the pack's test files to jq.
printf 'import os\n' >> "$R/tests/test_x.py"
(cd "$R" && CONVEYOR_TEST_LIST=$T/list bash .conveyor/test-changed.sh) > "$T/out" 2>&1
if grep -qxF "$PY" "$T/list" 2>/dev/null; then echo "ok - a change to tests/test_x.py alone, a test file by the pack's patterns, lists $PY through its link"
else echo "not ok - a change to tests/test_x.py alone, a pass of $PY on record and the stub's testpaths naming both test files: listed '$(paste -sd' ' "$T/list" 2>&1)', not $PY: $(tail -n 5 "$T/out")"; rc=1; fi
# Bug: livelinks fell back to the raw links (its linkslive.jq read failed), and the case above passed through them.
if [ -s "$T/list" ] && ! grep -qxF "$GONE" "$T/list"; then echo "ok - a change to tests/test_x.py alone does not list $GONE, whose link linkslive.jq drops"
else echo "not ok - a change to tests/test_x.py alone listed '$(paste -sd' ' "$T/list" 2>&1)': $GONE, a pass on record and no test file, is there, so livelinks read the raw links: $(tail -n 5 "$T/out")"; rc=1; fi
git -C "$R" checkout -q -- tests/test_x.py
exit "$rc"
