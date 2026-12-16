#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Only the runner shows whether dispatch uses the history in parallel and leaves serial order alone.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
git init -q
touch {a..h}.test.sh
git add -- *.test.sh
export XDG_CONFIG_HOME=$tmp CONVEYOR_SUITE_RECORD=$tmp/record CONVEYOR_TEST_SLOTS=$tmp/slots
unset CONVEYOR_TEST_LOG CONVEYOR_TEST_SHARES CONVEYOR_TEST_SLOTWAIT
# One slot makes completion order equal dispatch order without taking a real slot.
printf '%s\n' "slot_pool() { SLOT_N=1 SLOT_DIR='$tmp'; }" 'slot_take() { :; }' \
  'slot_mine() { :; }' 'slot_free() { :; }' > slots

# a drops the oldest 100 (median 3), b resists the newest spike (1), h averages the middle pair (6).
# c uses its second time (8), d and e tie at 4. Only ineligible samples name f, and g is new.
jq -cn '
  def run($times): {how:"full", wall:200, files:($times | with_entries(
    .key += ".test.sh" | .value = {result:"ok",sec:.value}))};
  run({a:100}), run({a:1}), run({a:2,h:2}), run({a:3,h:2,b:1}),
  run({a:40,h:10,b:1,c:1}), (run({a:50,h:10,b:99,c:8,d:4,e:4}) | .how="release" | .yieldSec=0),
  (run({f:1}) | .how="hand"), (run({f:1}) | .yieldSec=1), (run({f:1}) | .wall=null),
  (run({f:1}) | .files["f.test.sh"].result="fail"), run({f:"1"})
' > record

check() {
  local got
  CONVEYOR_SUITE_MODE=$1 bash "$here/test-full.sh" > out || { cat out; exit 1; }
  got=$(sed -n 's/^-- ok \(.\)\.test\.sh$/\1/p' out | paste -sd ' ' -)
  [ "$got" = "$2" ] || { echo "not ok - $1 expected $2, got $got"; exit 1; }
  echo "ok - $1 suite order"
}
check parallel 'f g c h d e a b'
check serial 'a b c d e f g h'

# Bug caught (#3559): test-full.sh only discovered *.test.* files, and both test-full.sh and test-file.sh ran
# Python files as scripts (`python3 <file>`), so unit modules under conveyor/pylib/tests/ and
# conveyor/pylib/foreman/tests/ without a `__main__` block silently ran zero tests and exited 0 even when broken.
py=$tmp/py po=$tmp/pyout
mkdir -p "$po" "$py/.conveyor" "$py/conveyor/tools" "$py/conveyor/pylib/tests/foreman" "$py/conveyor/pylib/foreman/tests" "$py/pylib"
cp "$here/test-full.sh" "$here/test-file.sh" "$here/test-share.sh" "$py/.conveyor/"
cp "$here/../conveyor/tools/testtime.sh" "$py/conveyor/tools/"
cd "$py"
git init -q
# Decoy root pylib/ and caller PYTHONPATH prove import isolation (cd conveyor && PYTHONPATH=$PWD python3 -S -m unittest).
: > pylib/__init__.py; printf 'VAL = "wrong-root"\n' > pylib/val.py
: > conveyor/pylib/__init__.py; printf 'VAL = "from-conveyor"\n' > conveyor/pylib/val.py
cat > conveyor/pylib/tests/test_nomain.py <<EOF
import unittest
from pylib import val
class M(unittest.TestCase):
    def test_pass(self):
        self.assertEqual(val.VAL, "from-conveyor")
        open("$po/ran", "a").write("pass\\n")
    def test_other(self):
        open("$po/ran", "a").write("other\\n")
EOF
cat > conveyor/pylib/tests/foreman/test_sub.py <<'EOF'
import unittest
from pylib import val
class S(unittest.TestCase):
    def test_sub(self):
        self.assertEqual(val.VAL, "from-conveyor")
EOF
cat > conveyor/pylib/foreman/tests/test_fm.py <<'EOF'
import unittest
from pylib import val
class F(unittest.TestCase):
    def test_fm(self):
        self.assertEqual(val.VAL, "from-conveyor")
EOF
printf 'HELPER = 1\n' > conveyor/pylib/tests/helper_mod.py
printf 'INVALID = 1\n' > conveyor/pylib/tests/test_bad-name.py
printf '__pycache__/\n*.pyc\n' > .gitignore
git add -A
git -c user.name=t -c user.email=t@example.com commit -qm 'unit modules'

# 1. Full discovery, execution without __main__, timing, attribution, import isolation, serial + parallel modes.
want_ok=$'conveyor/pylib/foreman/tests/test_fm.py\nconveyor/pylib/tests/foreman/test_sub.py\nconveyor/pylib/tests/test_nomain.py'
for mode in serial parallel; do
  rm -rf "$po/ran" "$po/log"; mkdir -p "$po/log"
  PYTHONPATH=$py CONVEYOR_SUITE_MODE=$mode CONVEYOR_TEST_LOG=$po/log bash .conveyor/test-full.sh > "$po/$mode.out" 2>&1 \
    || { cat "$po/$mode.out"; exit 1; }
  got=$(sed -n 's/^-- ok \(.*\)$/\1/p' "$po/$mode.out" | LC_ALL=C sort)
  [ "$got" = "$want_ok" ] || { echo "not ok - $mode discovery expected [$want_ok], got [$got]"; cat "$po/$mode.out"; exit 1; }
  ! grep -qE 'helper_mod\.py|test_bad-name\.py' "$po/$mode.out" || { echo "not ok - $mode ran non-unit python file"; exit 1; }
  [ "$(LC_ALL=C sort "$po/ran" 2>/dev/null)" = $'other\npass' ] \
    || { echo "not ok - $mode did not execute test_nomain methods: $(cat "$po/ran" 2>&1)"; exit 1; }
  grep -q $'^TESTRUN sec\tconveyor/pylib/tests/test_nomain\.py\t' "$po/$mode.out" \
    || { echo "not ok - $mode missing TESTRUN sec for test_nomain.py"; cat "$po/$mode.out"; exit 1; }
  [ -f "$po/log/cases/ok/conveyor:pylib:tests:test_nomain.py" ] && [ -s "$po/log/test-full.log" ] \
    || { echo "not ok - $mode missing case mark or test-full.log"; exit 1; }
done
echo "ok - test-full discovers and runs Python unit modules in serial and parallel"

# 2. CONVEYOR_SUITE_FILES, CONVEYOR_SUITE_CACHED, CONVEYOR_TEST_LIST, and CONVEYOR_TEST_RERUN case filtering.
printf '%s\n' conveyor/pylib/tests/test_nomain.py conveyor/pylib/foreman/tests/test_fm.py > "$po/sel"
printf '%s\n' conveyor/pylib/foreman/tests/test_fm.py > "$po/cached"
CONVEYOR_SUITE_FILES=$po/sel CONVEYOR_SUITE_CACHED=$po/cached bash .conveyor/test-full.sh > "$po/sel.out" 2>&1 \
  || { cat "$po/sel.out"; exit 1; }
[ "$(sed -n 's/^-- ok \(.*\)$/\1/p' "$po/sel.out")" = conveyor/pylib/tests/test_nomain.py ] \
  || { echo "not ok - CONVEYOR_SUITE_FILES + CACHED selection wrong"; cat "$po/sel.out"; exit 1; }
rm -f "$po/ran"
printf 'fail\tconveyor/pylib/tests/test_nomain.py\tM::test_pass\n' > "$po/rerun"
PYTHONPATH=$py CONVEYOR_TEST_RERUN=$po/rerun bash .conveyor/test-full.sh > "$po/rerun.out" 2>&1 \
  || { cat "$po/rerun.out"; exit 1; }
[ "$(cat "$po/ran" 2>&1)" = pass ] && [ "$(sed -n 's/^-- ok \(.*\)$/\1/p' "$po/rerun.out")" = conveyor/pylib/tests/test_nomain.py ] \
  || { echo "not ok - test-full CONVEYOR_TEST_RERUN case filter failed: $(cat "$po/ran" 2>&1)"; cat "$po/rerun.out"; exit 1; }

# 3. Per-file execution via test-file.sh: case filter, timing log, and import isolation.
rm -rf "$po/ran" "$po/flog"; mkdir -p "$po/flog"
PYTHONPATH=$py CONVEYOR_TEST_LOG=$po/flog CONVEYOR_TEST_RERUN=$po/rerun bash .conveyor/test-file.sh conveyor/pylib/tests/test_nomain.py > "$po/file.out" 2>&1 \
  || { cat "$po/file.out"; exit 1; }
[ "$(cat "$po/ran" 2>&1)" = pass ] \
  || { echo "not ok - test-file case filter did not run only test_pass: $(cat "$po/ran" 2>&1)"; cat "$po/file.out"; exit 1; }
grep -q $'^TESTRUN sec\tconveyor/pylib/tests/test_nomain\.py\t' "$po/flog/test-file.log" \
  || { echo "not ok - test-file missing TESTRUN sec"; cat "$po/flog/test-file.log" 2>&1; exit 1; }
PYTHONPATH=$py bash .conveyor/test-file.sh conveyor/pylib/tests/foreman/test_sub.py > /dev/null 2>&1 \
  && PYTHONPATH=$py bash .conveyor/test-file.sh conveyor/pylib/foreman/tests/test_fm.py > /dev/null 2>&1 \
  || { echo "not ok - test-file failed on foreman unit modules"; exit 1; }

# 4. CONVEYOR_TEST_LIST selects a changed Python unit module alone; a broken no-__main__ module fails non-zero in both runners.
cat > conveyor/pylib/tests/test_nomain.py <<'EOF'
import unittest
class M(unittest.TestCase):
    def test_broken(self):
        self.fail("boom without main")
EOF
CONVEYOR_TEST_LIST=$po/list bash .conveyor/test-full.sh || exit 1
[ "$(cat "$po/list" 2>&1)" = conveyor/pylib/tests/test_nomain.py ] \
  || { echo "not ok - CONVEYOR_TEST_LIST missed changed unit module: $(cat "$po/list" 2>&1)"; exit 1; }
if PYTHONPATH=$py bash .conveyor/test-file.sh conveyor/pylib/tests/test_nomain.py > "$po/filefail.out" 2>&1; then
  echo "not ok - test-file exited 0 on failing no-__main__ module"; cat "$po/filefail.out"; exit 1
fi
grep -q 'boom without main' "$po/filefail.out" \
  || { echo "not ok - test-file output missing failure message"; cat "$po/filefail.out"; exit 1; }
rm -rf "$po/faillog"; mkdir -p "$po/faillog"
if PYTHONPATH=$py CONVEYOR_TEST_LOG=$po/faillog bash .conveyor/test-full.sh > "$po/fullfail.out" 2>&1; then
  echo "not ok - test-full exited 0 on failing no-__main__ module"; cat "$po/fullfail.out"; exit 1
fi
grep -qxF -- '-- FAIL conveyor/pylib/tests/test_nomain.py' "$po/fullfail.out" \
  && grep -qxF -- '-- ok conveyor/pylib/tests/foreman/test_sub.py' "$po/fullfail.out" \
  && grep -qxF -- '-- ok conveyor/pylib/foreman/tests/test_fm.py' "$po/fullfail.out" \
  && [ -f "$po/faillog/cases/failed/conveyor:pylib:tests:test_nomain.py" ] \
  || { echo "not ok - test-full failure attribution wrong"; cat "$po/fullfail.out"; exit 1; }
echo "ok - broken Python unit module without __main__ fails non-zero in test-file and test-full"
