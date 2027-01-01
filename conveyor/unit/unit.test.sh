#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 30
# The unit runner, unit.sh (issue 1620): it runs the unit cases of a changed engine file with none of the engine
# cases' setup, from a folder that is no git repository, and makes none.
set -uo pipefail
unset UNIT_SHELL_LEAK UNIT_PY_LEAK
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
rc=0
no() { echo "not ok - $*"; rc=1; }
# unit <arg>...: the runner's run from a folder that is no git repository (it needs none), its output in $T/out and
# its exit in $T/rc. engunit runs the scratch fixture copy of the runner from the same non-git folder.
unit() {
  (cd "$T/none" && bash "$HERE/unit.sh" "$@") > "$T/out" 2>&1; echo $? > "$T/rc"
}
engunit() {
  (cd "$T/none" && bash "$T/eng/conveyor/unit/unit.sh" "$@") > "$T/out" 2>&1; echo $? > "$T/rc"
}
mkdir "$T/none" "$T/bin" "$T/countbin" "$T/tmp" "$T/engtmp"
# A git that records each call that makes a repository (init, clone, worktree: a scratch repository, as an engine
# case's setup makes) and runs the real git for each call. A git that needs no repository (hash-object) stays allowed.
# It finds the subcommand after git's own options, so `git -C "$R" init` is recorded as well.
{ printf '#!/usr/bin/env bash\nlog=%q real=%q\n' "$T/git.calls" "$(command -v git)"
  cat <<'EOF'
a=("$@") i=0
while [ "$i" -lt "${#a[@]}" ]; do
  case ${a[i]} in -C|-c|--git-dir|--work-tree|--namespace|--exec-path|--config-env) i=$((i + 2)) ;; -*) i=$((i + 1)) ;; *) break ;; esac
done
case ${a[i]:-} in init|clone|worktree) echo "git $*" >> "$log" ;; esac
exec "$real" "$@"
EOF
} > "$T/bin/git" && chmod +x "$T/bin/git"
# Counting wrappers for selection tools, used only where subprocess reduction / all-files short-circuit is checked.
for tool in awk sed grep; do
  printf '#!/usr/bin/env bash\necho %s >> %q\nexec %q "$@"\n' "$tool" "$T/sel.calls" "$(command -v "$tool")" \
    > "$T/countbin/$tool" && chmod +x "$T/countbin/$tool"
done

# Bug: no unit layer, or a shell unit case creates a git repository or leaves its mktemp folder behind when its EXIT
# trap runs after the case returns (d kept in a local under set -u). Editing portable.sh, slots.sh and views.sh runs
# all three real shell unit files once each outside Git, makes no git repository, and leaves TMPDIR empty.
cases=$(awk '/^u_[A-Za-z0-9_]*\(\) \{/ { n++ } END { print n }' \
  "$HERE/portable.unit.sh" "$HERE/slots.unit.sh" "$HERE/views.unit.sh")
PATH="$T/bin:$PATH" TMPDIR=$T/tmp unit conveyor/lib/portable.sh conveyor/lib/slots.sh conveyor/lib/views.sh
grep -q "^unit: $cases cases of 3 unit files, 0 failed" "$T/out" && [ "$(cat "$T/rc")" = 0 ] && [ ! -e "$T/git.calls" ] \
  && grep -qx -- '-- ok conveyor/unit/portable.unit.sh' "$T/out" \
  && grep -qx -- '-- ok conveyor/unit/slots.unit.sh' "$T/out" \
  && grep -qx -- '-- ok conveyor/unit/views.unit.sh' "$T/out" \
  && echo "ok - changes to portable.sh, slots.sh and views.sh run all three real shell unit files outside Git" \
  || no "unit.sh portable/slots/views: exit $(cat "$T/rc"), git calls: $(cat "$T/git.calls" 2>/dev/null): $(cat "$T/out")"
[ -z "$(ls -A "$T/tmp")" ] && echo "ok - real shell unit cases leave no temporary folder in TMPDIR" \
  || no "real shell unit files left in TMPDIR: $(ls -A "$T/tmp")"

# Bug: a changed file no unit file names runs unit cases all the same, or selection forks per-file sed/grep subprocesses
# across every unit file instead of a single scan pass.
: > "$T/sel.calls"
PATH="$T/countbin:$PATH" unit conveyor/lib/pack.sh
[ "$(cat "$T/rc")" = 0 ] && [ ! -s "$T/out" ] && (( $(wc -l < "$T/sel.calls") <= 1 )) \
  && echo "ok - a change to pack.sh runs no unit case and uses at most one selection subprocess" \
  || no "unit.sh conveyor/lib/pack.sh: exit $(cat "$T/rc"), sel calls $(wc -l < "$T/sel.calls"): $(cat "$T/out")"

# Bug: the Python modules had no unit layer: a change to pylib/fastfit.py ran none of test_fastfit.py's cases.
py=$(grep -c '^    def test_' "${HERE%/unit}/pylib/tests/test_fastfit.py")
unit conveyor/pylib/fastfit.py
grep -q "^unit: $py cases of 1 unit files, 0 failed" "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && grep -qx -- '-- ok conveyor/pylib/tests/test_fastfit.py' "$T/out" \
  && echo "ok - a change to pylib/fastfit.py runs test_fastfit.py's cases" \
  || no "unit.sh conveyor/pylib/fastfit.py (expected $py cases of test_fastfit.py): exit $(cat "$T/rc"): $(cat "$T/out")"

# Scratch fixture engine with tiny shell, top-level Python, and Foreman Python unit modules.
mkdir -p "$T/eng/conveyor/unit" "$T/eng/conveyor/pylib/tests/foreman" "$T/eng/conveyor/pylib/foreman" \
  && cp "$HERE/unit.sh" "$T/eng/conveyor/unit/" \
  && : > "$T/eng/conveyor/pylib/__init__.py" && : > "$T/eng/conveyor/pylib/ok.py" \
  && : > "$T/eng/conveyor/pylib/foreman/__init__.py" && : > "$T/eng/conveyor/pylib/foreman/fm.py" \
  && printf '%s\n' '# unit: conveyor/lib/alpha.sh' '# unit: conveyor/lib/alpha_extra.sh' \
    'u_iso_one() {' '  d=$(mktemp -d) || fail "no folder"; trap '\''rm -rf "$d"'\'' EXIT' \
    '  export UNIT_SHELL_LEAK=1' '}' \
    'u_iso_two() {' '  [ -z "${UNIT_SHELL_LEAK:-}" ] || fail "previous shell case leaked env"' '}' \
    > "$T/eng/conveyor/unit/alpha.unit.sh" \
  && printf '%s\n' '# unit: conveyor/lib/beta.sh' \
    'u_beta() {' '  [ -z "${UNIT_SHELL_LEAK:-}" ] || fail "previous shell unit file leaked env"' '}' \
    > "$T/eng/conveyor/unit/beta.unit.sh" \
  && printf '%s\n' 'import os, unittest' '# unit: conveyor/pylib/other.py' '# unit: conveyor/pylib/more.py' \
    'from pylib import ok' 'class Ok(unittest.TestCase):' '    def test_ok(self):' \
    '        self.assertIsNotNone(ok)' '        self.assertNotIn("UNIT_PY_LEAK", os.environ)' \
    '        os.environ["UNIT_PY_LEAK"] = "1"' > "$T/eng/conveyor/pylib/tests/test_ok.py" \
  && printf '%s\n' 'import os, unittest' 'from pylib.foreman import fm' 'class Fm(unittest.TestCase):' \
    '    def test_fm(self):' '        self.assertIsNotNone(fm)' \
    '        self.assertNotIn("UNIT_PY_LEAK", os.environ)' \
    '        os.environ["UNIT_PY_LEAK"] = "1"' > "$T/eng/conveyor/pylib/tests/foreman/test_fm.py" \
  || no "the scratch engine folder could not be made"

# Bug: a change to unit.sh alone (or invoking it with no args) misses shell, Python, or Foreman unit files, leaks
# state across cases or files, leaves temp folders behind, or still scans # unit: headers instead of short-circuiting.
: > "$T/sel.calls"
PATH="$T/countbin:$PATH" TMPDIR=$T/engtmp engunit conveyor/lib/stray.sh conveyor/unit/unit.sh
grep -q '^unit: 5 cases of 4 unit files, 0 failed' "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && grep -qx -- '-- ok conveyor/unit/alpha.unit.sh' "$T/out" \
  && grep -qx -- '-- ok conveyor/unit/beta.unit.sh' "$T/out" \
  && grep -qx -- '-- ok conveyor/pylib/tests/test_ok.py' "$T/out" \
  && grep -qx -- '-- ok conveyor/pylib/tests/foreman/test_fm.py' "$T/out" \
  && [ -z "$(ls -A "$T/engtmp")" ] && ! grep -qx 'awk' "$T/sel.calls" && ! grep -qx 'grep' "$T/sel.calls" \
  && (( $(wc -l < "$T/sel.calls") <= 2 )) \
  && echo "ok - a change to unit.sh short-circuits selection and runs every unit file with isolation and temp cleanup" \
  || no "unit.sh conveyor/unit/unit.sh: exit $(cat "$T/rc"), tmp: $(ls -A "$T/engtmp"), sel: $(tr '\n' ' ' < "$T/sel.calls"): $(cat "$T/out")"

engunit
grep -q '^unit: 5 cases of 4 unit files, 0 failed' "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - invoking unit.sh with no arguments discovers and runs every unit file" \
  || no "unit.sh with no args: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a change to a unit file alone (shell or Python) or a Foreman module runs none of its cases, so a broken test
# lands untested.
engunit conveyor/unit/alpha.unit.sh
grep -q '^unit: 2 cases of 1 unit files, 0 failed' "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - a change to a shell unit file runs its cases" \
  || no "unit.sh conveyor/unit/alpha.unit.sh: exit $(cat "$T/rc"): $(cat "$T/out")"

engunit conveyor/pylib/tests/test_ok.py
grep -q '^unit: 1 cases of 1 unit files, 0 failed' "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - a change to a Python unit file runs its cases" \
  || no "unit.sh conveyor/pylib/tests/test_ok.py: exit $(cat "$T/rc"): $(cat "$T/out")"

engunit conveyor/pylib/foreman/fm.py
grep -q '^unit: 1 cases of 1 unit files, 0 failed' "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - a change to a Foreman Python module runs its unit cases" \
  || no "unit.sh conveyor/pylib/foreman/fm.py: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a unit file with multiple # unit: lines misses a later owner or runs twice when two of its owners change.
engunit conveyor/lib/alpha_extra.sh
grep -q '^unit: 2 cases of 1 unit files, 0 failed' "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - a second # unit: line of a shell unit file selects its cases" \
  || no "unit.sh conveyor/lib/alpha_extra.sh: exit $(cat "$T/rc"): $(cat "$T/out")"

engunit conveyor/pylib/other.py conveyor/pylib/more.py
grep -q '^unit: 1 cases of 1 unit files, 0 failed' "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - multiple # unit: matches for one Python unit file run it once" \
  || no "unit.sh conveyor/pylib/other.py conveyor/pylib/more.py: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: loose prefix/substring or empty-argument path matching selects unrelated unit files or errors.
engunit "" conveyor/pylib/ok.p conveyor/pylib/ok.py.bak conveyor/pylib/more.py.bak conveyor/lib/alpha.sh.bak
[ "$(cat "$T/rc")" = 0 ] && [ ! -s "$T/out" ] \
  && echo "ok - empty and partial/suffixed paths select no unit file" \
  || no "unit.sh partial/empty paths: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: unit.test.sh failed at random in loaded suite runs when it required under 1000 ms; a unit run slower than a
# second must pass all the same without brittle sed wrapping.
printf '%s\n' '# unit: conveyor/lib/slow.sh' 'u_slow() {' '  sleep 1.1' '}' > "$T/eng/conveyor/unit/slow.unit.sh" # sleep: the case is about a run slower than a second
engunit conveyor/lib/slow.sh
grep -Eq '^unit: 1 cases of 1 unit files, 0 failed, [1-9][0-9]{3,} ms$' "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - a unit run slower than a second passes without wrapping sed" \
  || no "unit.sh conveyor/lib/slow.sh (slow run > 1000 ms): exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a failed or broken Python case is not counted, so the runner exits 0 and the checks pass a broken module.
# A failing test file has three cases (one fails, one raises, one passes) and two # unit: owner lines.
: > "$T/eng/conveyor/pylib/bad.py" \
  && printf '%s\n' 'import unittest' '# unit: conveyor/pylib/bad_other.py' '# unit: conveyor/pylib/bad_more.py' \
    'from pylib import bad' 'class A(unittest.TestCase):' \
    '    def test_off(self):' '        self.assertEqual(1, 2)' '    def test_raises(self):' '        raise KeyError("k")' \
    '    def test_fine(self):' '        self.assertIsNotNone(bad)' > "$T/eng/conveyor/pylib/tests/test_bad.py" \
  && printf '%s\n' '# unit: conveyor/lib/bad.sh' 'u_fail() {' '  fail "boom"' '}' \
    'u_nonzero() {' '  return 2' '}' 'u_ok() {' '  :' '}' > "$T/eng/conveyor/unit/bad.unit.sh" \
  || no "the failing unit fixtures could not be made"

engunit conveyor/pylib/bad.py
[ "$(cat "$T/rc")" = 1 ] && grep -qx 'FAIL conveyor/pylib/tests/test_bad.py test_off: AssertionError: 1 != 2' "$T/out" \
  && grep -qx "FAIL conveyor/pylib/tests/test_bad.py test_raises: KeyError: 'k'" "$T/out" \
  && ! grep -q '^-- ok ' "$T/out" \
  && grep -q '^unit: 3 cases of 1 unit files, 2 failed' "$T/out" \
  && echo "ok - a failed and a raising Python case are named, and the runner exits 1" \
  || no "unit.sh conveyor/pylib/bad.py: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a change to a second # unit: module ran none of its Python unit cases, and a stray module ran cases.
engunit conveyor/pylib/bad_more.py
[ "$(cat "$T/rc")" = 1 ] && grep -q '^unit: 3 cases of 1 unit files, 2 failed' "$T/out" \
  && echo "ok - a module a Python unit file names in a second # unit: line runs its cases" \
  || no "unit.sh conveyor/pylib/bad_more.py: exit $(cat "$T/rc"): $(cat "$T/out")"
engunit conveyor/pylib/stray.py
[ "$(cat "$T/rc")" = 0 ] && [ ! -s "$T/out" ] \
  && echo "ok - a module no Python unit file names runs no case" \
  || no "unit.sh conveyor/pylib/stray.py: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a failed shell unit case (via fail or non-zero exit) is not reported or exits 0.
engunit conveyor/lib/bad.sh
[ "$(cat "$T/rc")" = 1 ] && grep -qx 'FAIL conveyor/unit/bad.unit.sh u_fail: boom' "$T/out" \
  && grep -qx 'FAIL conveyor/unit/bad.unit.sh u_nonzero: exited non-zero with no output' "$T/out" \
  && ! grep -q '^-- ok ' "$T/out" \
  && grep -q '^unit: 3 cases of 1 unit files, 2 failed' "$T/out" \
  && echo "ok - failed shell unit cases are named and the runner exits 1" \
  || no "unit.sh conveyor/lib/bad.sh: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: unit.sh printed `-- ok` for a file with 0 cases or all skipped cases, letting the Test step skip a zero-case
# test file instead of catching it with zerotests.sh.
printf '%s\n' '# unit: conveyor/lib/empty.sh' > "$T/eng/conveyor/unit/empty.unit.sh" \
  && printf '%s\n' 'import unittest' 'class E(unittest.TestCase): pass' > "$T/eng/conveyor/pylib/tests/test_empty.py" \
  && printf '%s\n' 'import unittest' 'class S(unittest.TestCase):' '    @unittest.skip("off")' \
    '    def test_s(self): pass' > "$T/eng/conveyor/pylib/tests/test_allskip.py" \
  && printf '%s\n' 'import unittest' 'class P(unittest.TestCase):' '    @unittest.skip("off")' \
    '    def test_s(self): pass' '    def test_ok(self): pass' > "$T/eng/conveyor/pylib/tests/test_partskip.py" \
  || no "the empty/skip unit fixtures could not be made"
engunit conveyor/unit/empty.unit.sh conveyor/pylib/tests/test_allskip.py conveyor/pylib/tests/test_partskip.py
[ "$(cat "$T/rc")" = 0 ] \
  && ! grep -qx -- '-- ok conveyor/unit/empty.unit.sh' "$T/out" \
  && ! grep -qx -- '-- ok conveyor/pylib/tests/test_allskip.py' "$T/out" \
  && grep -qx -- '-- ok conveyor/pylib/tests/test_partskip.py' "$T/out" \
  && echo "ok - unit.sh emits -- ok only when at least one non-skipped case passed" \
  || no "unit.sh empty/skip files: exit $(cat "$T/rc"): $(cat "$T/out")"
engunit conveyor/pylib/tests/test_empty.py
[ "$(cat "$T/rc")" = 1 ] && ! grep -q '^-- ok ' "$T/out" \
  && echo "ok - a 0-case Python unit file fails without emitting -- ok" \
  || no "unit.sh test_empty.py: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: the unit files ran one at a time, and 50 files held a push for 13 minutes. Four files that each wait for the other
# three pass in one run, a fifth starts only when one of them has ended, and the lines keep the order of the list.
mkdir "$T/meet"
for k in 1 2 3 4 5; do
  cat > "$T/eng/conveyor/pylib/tests/test_meet$k.py" <<EOF
import glob, os, time, unittest
class M(unittest.TestCase):
    def test_meet(self):
        d = "$T/meet/"
        if $k == 5:
            self.assertTrue(glob.glob(d + "end*"))
            return
        open(d + "start$k", "w").close()
        for _ in range(200):
            if len(glob.glob(d + "start*")) == 4:
                break
            time.sleep(.05)
        self.assertEqual(len(glob.glob(d + "start*")), 4)
        time.sleep(.1 * (4 - $k))
        open(d + "end$k", "w").close()
        self.assertNotEqual($k, 2, "two")
EOF
done
engunit conveyor/pylib/tests/test_meet{1,2,3,4,5}.py
[ "$(cat "$T/rc")" = 1 ] && [ "$(sed 's/, [0-9]* ms$//' "$T/out")" = "-- ok conveyor/pylib/tests/test_meet1.py
FAIL conveyor/pylib/tests/test_meet2.py test_meet: AssertionError: 2 == 2 : two
-- ok conveyor/pylib/tests/test_meet3.py
-- ok conveyor/pylib/tests/test_meet4.py
-- ok conveyor/pylib/tests/test_meet5.py
unit: 5 cases of 5 unit files, 1 failed" ] \
  && echo "ok - four unit files run side by side and print in the order of the list" \
  || no "unit.sh side by side: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a stopped run leaves the processes of its unit files behind.
cat > "$T/eng/conveyor/pylib/tests/test_stay.py" <<EOF
import os, subprocess, unittest
class S(unittest.TestCase):
    def test_stay(self):
        p = subprocess.Popen(["sleep", "300"])
        with open("$T/stay.w", "w") as f:
            f.write(f"{os.getpid()} {p.pid}")
        os.rename("$T/stay.w", "$T/stay")
        p.wait()
EOF
(cd "$T/none" && exec bash "$T/eng/conveyor/unit/unit.sh" conveyor/pylib/tests/test_stay.py) > "$T/out" 2>&1 & p=$!
for _ in $(seq 200); do [ ! -f "$T/stay" ] || break; sleep 0.05; done
kill -TERM "$p"; wait "$p"; r=$?
read -r a b < "$T/stay"
for _ in $(seq 100); do kill -0 "$a" 2>/dev/null || kill -0 "$b" 2>/dev/null || break; sleep 0.05; done
[ "$r" = 143 ] && ! kill -0 "$a" 2>/dev/null && ! kill -0 "$b" 2>/dev/null \
  && echo "ok - a stopped run ends the processes of its unit files" \
  || no "unit.sh after TERM: exit $r, processes $a $b: $(ps -o pid,args -p "$a,$b" 2>&1)"
exit $rc
