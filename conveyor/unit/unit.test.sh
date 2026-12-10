#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# (its last case runs every unit file, about 60 s alone: 60 s timed it out under a loaded Test step)
# The unit runner, unit.sh (issue 1620): it runs the unit cases of a changed engine file with none of the engine
# cases' setup, from a folder that is no git repository, and makes none.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
rc=0
no() { echo "not ok - $*"; rc=1; }
# unit <arg>...: the runner's run from a folder that is no git repository (it needs none), its output in $T/out and
# its exit in $T/rc.
unit() {
  (cd "$T/none" && bash "$HERE/unit.sh" "$@") > "$T/out" 2>&1; echo $? > "$T/rc"
}
mkdir "$T/none" "$T/bin" "$T/slow"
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
# A sed that waits 1.1 s on its first call only: a unit run slower than a second, as on a loaded host.
slow='[ -e "%s/slept" ] || { : > "%s/slept"; sleep 1.1; }' # sleep: the case is about a run slower than a second
printf "#!/usr/bin/env bash\n$slow\nexec %q \"\$@\"\n" "$T" "$T" "$(command -v sed)" > "$T/slow/sed" && chmod +x "$T/slow/sed"
# The number of cases portable.unit.sh defines, so a case added there is expected to run, not read as a failure.
cases=$(grep -c '^u_[A-Za-z0-9_]*() {' "$HERE/portable.unit.sh")

# Bug: no unit layer: a check of one function's logic paid for a scratch repository and a card run. A change to
# portable.sh runs its unit cases, all pass, and the run makes no git repository.
# Bug: this case failed at random in loaded suite runs: it also asked for the run to end in under 1000 ms, and a run of
# 1075 ms with all cases passed failed it. The run here is made slower than a second and must pass all the same.
PATH="$T/slow:$T/bin:$PATH" unit conveyor/lib/portable.sh
[ -e "$T/slept" ] || no "the slow sed was not called, so the run was not made slower than a second"
grep -q "^unit: $cases cases of 1 unit files, 0 failed" "$T/out" && [ "$(cat "$T/rc")" = 0 ] && [ ! -e "$T/git.calls" ] \
  && echo "ok - a change to portable.sh runs its unit cases and makes no git repository, in a run slower than a second" \
  || no "unit.sh conveyor/lib/portable.sh: exit $(cat "$T/rc"), git calls: $(cat "$T/git.calls" 2>/dev/null): $(cat "$T/out")"

# Bug: a changed file no unit file names runs unit cases all the same (or fails the checks).
unit conveyor/lib/pack.sh
[ "$(cat "$T/rc")" = 0 ] && [ ! -s "$T/out" ] && echo "ok - a change to pack.sh runs no unit case" \
  || no "unit.sh conveyor/lib/pack.sh: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a change to a unit file alone runs none of its cases, so a broken case lands untested.
# Bug 2: its cases kept their mktemp folder in a local, gone when the EXIT trap that removes it ran (after the case
# returned, under set -u), so each passed case left its folder behind: TMPDIR, a folder of this test, stays empty.
mkdir "$T/tmp"
TMPDIR=$T/tmp unit conveyor/unit/portable.unit.sh
grep -q "^unit: $cases cases of 1 unit files, 0 failed" "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - a change to portable.unit.sh runs its unit cases" \
  || no "unit.sh conveyor/unit/portable.unit.sh: exit $(cat "$T/rc"): $(cat "$T/out")"
[ -z "$(ls -A "$T/tmp")" ] && echo "ok - portable.unit.sh's cases leave no temporary folder" \
  || no "unit.sh conveyor/unit/portable.unit.sh left in TMPDIR: $(ls -A "$T/tmp")"

# Bug: the Python modules had no unit layer: a change to pylib/fastfit.py ran none of test_fastfit.py's cases.
py=$(grep -c '^    def test_' "${HERE%/unit}/pylib/tests/test_fastfit.py")
unit conveyor/pylib/fastfit.py
grep -q "^unit: $py cases of 1 unit files, 0 failed" "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - a change to pylib/fastfit.py runs test_fastfit.py's cases" \
  || no "unit.sh conveyor/pylib/fastfit.py (expected $py cases of test_fastfit.py): exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a failed or broken Python case is not counted, so the runner exits 0 and the checks pass a broken module. The
# runner is run from a scratch copy of the engine folder, whose pylib has one module and a test file of three cases:
# one fails, one raises, one passes.
mkdir -p "$T/eng/conveyor/unit" "$T/eng/conveyor/pylib/tests" && cp "$HERE/unit.sh" "$T/eng/conveyor/unit/" \
  && : > "$T/eng/conveyor/pylib/__init__.py" && : > "$T/eng/conveyor/pylib/bad.py" \
  && printf '%s\n' 'import unittest' '# unit: conveyor/pylib/other.py' '# unit: conveyor/pylib/more.py' 'from pylib import bad' 'class A(unittest.TestCase):' \
    '    def test_off(self):' '        self.assertEqual(1, 2)' '    def test_raises(self):' '        raise KeyError("k")' \
    '    def test_fine(self):' '        self.assertIsNotNone(bad)' > "$T/eng/conveyor/pylib/tests/test_bad.py" \
  || no "the scratch engine folder could not be made"
(cd "$T/none" && bash "$T/eng/conveyor/unit/unit.sh" conveyor/pylib/bad.py) > "$T/out" 2>&1; echo $? > "$T/rc"
[ "$(cat "$T/rc")" = 1 ] && grep -qx 'FAIL conveyor/pylib/tests/test_bad.py test_off: AssertionError: 1 != 2' "$T/out" \
  && grep -qx "FAIL conveyor/pylib/tests/test_bad.py test_raises: KeyError: 'k'" "$T/out" \
  && grep -q '^unit: 3 cases of 1 unit files, 2 failed' "$T/out" \
  && echo "ok - a failed and a broken Python case are named, and the runner exits 1" \
  || no "unit.sh conveyor/pylib/bad.py, its test_bad.py with a failing and a raising case: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a change to pylib/daemon.py alone ran none of test_state.py's daemon cases: a Python unit file ran only for the
# module of its own name. It also runs for each module its `# unit:` lines name (here the second of two), and a module
# none names runs no case.
(cd "$T/none" && bash "$T/eng/conveyor/unit/unit.sh" conveyor/pylib/more.py) > "$T/out" 2>&1; echo $? > "$T/rc"
grep -q '^unit: 3 cases of 1 unit files, 2 failed' "$T/out" && echo "ok - a module a Python unit file names runs its cases" \
  || no "unit.sh conveyor/pylib/more.py, named by a '# unit:' line of test_bad.py: exit $(cat "$T/rc"): $(cat "$T/out")"
(cd "$T/none" && bash "$T/eng/conveyor/unit/unit.sh" conveyor/pylib/stray.py) > "$T/out" 2>&1; echo $? > "$T/rc"
[ "$(cat "$T/rc")" = 0 ] && [ ! -s "$T/out" ] && echo "ok - a module no Python unit file names runs no case" \
  || no "unit.sh conveyor/pylib/stray.py, named by no unit file: exit $(cat "$T/rc"): $(cat "$T/out")"

# Bug: a change to this runner alone runs no unit case, so a broken runner lands untested. It must run every unit file,
# the Python ones too, the Foreman's under pylib/tests/foreman/ among them.
all=$(($(find "$HERE" -maxdepth 1 -name '*.unit.sh' | wc -l) + $(find "${HERE%/unit}/pylib/tests" "${HERE%/unit}/pylib/tests/foreman" -maxdepth 1 -name 'test_*.py' | wc -l)))
unit conveyor/unit/unit.sh
grep -q "^unit: [1-9][0-9]* cases of $all unit files, 0 failed" "$T/out" && [ "$(cat "$T/rc")" = 0 ] \
  && echo "ok - a change to unit.sh runs every unit file's cases" \
  || no "unit.sh conveyor/unit/unit.sh (expected all $all unit files): exit $(cat "$T/rc"): $(cat "$T/out")"
exit $rc
