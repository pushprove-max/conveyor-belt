#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/packrunners.sh"

# A broken file must lose even its early matches, without losing later files or sharing their definition sets.
t_wherebatch() {
  local i out d=$T/$CASE
  setup '[]'
  packcopy .conveyor/where.sh .conveyor/funcs.awk
  mkdir -p "$R/conveyor"
  (
    cd "$R/conveyor" || exit 1
    printf '%s\n' 'target() { :; }' 'target() { :; }' > a.sh
    printf '%s\n' 'target() { :; }' 'unfinished() {' > b.sh
    printf '%s\n' 'target() { :; }' > c.sh
    { echo 'target() { :; }'
      for i in {1..26}; do echo "call$i() { target; }"; done
    } > d.sh
    printf 'call25\n' > listed.test.sh
    printf 'call26\n' > omitted.test.sh
    git add -f a.sh b.sh c.sh d.sh listed.test.sh omitted.test.sh
  ) || fail "cannot set up the lookup"
  out=$(bash "$R/.conveyor/where.sh" target 2>"$d/warn") || fail "lookup failed: $out"
  [ "$out" = "$(printf 'def conveyor/%s.sh:1\n' c d
    for i in {1..25}; do echo "caller conveyor/d.sh:$((i+1)) call$i"; done
    printf 'and 1 more\ntest conveyor/listed.test.sh')" ] &&
    [ "$(cat "$d/warn")" = "$(printf 'where: conveyor/%s.sh cannot be read as functions; skipped\n' a b)" ] ||
    fail "wrong definitions, capped callers, tests or warnings: $out $(cat "$d/warn")"
}

checksfixture() {
  setup '[]'
  packcopy .conveyor/checks.sh
  tune '.test.checkCommand = "bash .conveyor/checks.sh"'
  mkdir -p "$R/.conveyor/checks" || fail "cannot make the checks folder"
  scanners=(.conveyor/test-lint.sh .conveyor/no-browser-tests.sh .conveyor/no-records-split.sh .conveyor/checks/readme.sh)
}

# Comparing a clean batch to HEAD hid missing SPDX headers and deleted scanners.
t_checksbase() {
  local scanners=() base out status
  checksfixture
  packcopy .conveyor/spdx.sh
  mkdir -p "$R/conveyor/unit" "$R/conveyor/tools" "$R/hooks" &&
    echo 'echo "unit $*"' > "$R/conveyor/unit/unit.sh" &&
    echo 'echo "closure $*"' > "$R/conveyor/tools/closure.sh" &&
    echo ':' > "$R/${scanners[0]}" &&
    echo parent > "$R/hooks/version" &&
    git -C "$R" add -f conveyor/unit/unit.sh conveyor/tools/closure.sh "${scanners[0]}" hooks/version ||
    fail "cannot stage the parent checks"
  # stub: record which plugin copies Claude was asked to validate.
  printf '%s\n' '#!/usr/bin/env bash' 'cat "$3/hooks/version" >> "$STUB/validated"' > "$STUB/claude" &&
    chmod +x "$STUB/claude" || fail "cannot stub plugin validation"
  fx_wt 'rm .conveyor/test-lint.sh && echo batch > hooks/version && echo : > conveyor/bad.sh && git add -f conveyor/bad.sh'
  git -C "$FXWT" commit -qm batch && base=$(git -C "$FXWT" rev-parse HEAD^) || fail "cannot commit the batch"
  out=$(unset CONVEYOR_CHECKS_BASE; bash "$FXWT/.conveyor/checks.sh" 2>&1) &&
    [[ -z $out && ! -e $STUB/validated ]] || fail "default checks saw a clean commit as changed: $out"
  out=$(CONVEYOR_CHECKS_BASE=$base bash "$FXWT/.conveyor/checks.sh" 2>&1)
  status=$?
  [[ $status == 1 && $out == *"${scanners[0]}: the scanner of a check is at $base"* ]] &&
    grep -Fxq 'conveyor/bad.sh' <<<"$out" && grep -q '^unit .*conveyor/bad\.sh' <<<"$out" &&
    grep -Fxq 'closure --check-spine' <<<"$out" || fail "batch checks missed a change: $out"
  [[ $(<"$STUB/validated") == $'batch\nparent' ]] || fail "plugin validation missed the parent"
  out=$(CONVEYOR_CHECKS_BASE=HEAD:hooks/version bash "$FXWT/.conveyor/checks.sh" 2>&1)
  [[ $? == 1 && $out == *CONVEYOR_CHECKS_BASE*HEAD:hooks/version* ]] || fail "checks accepted a blob as the base: $out"
}

# Completion order, lost stderr, extra newlines or a later success must not change the serial result.
t_checkspoolorder() {
  local d=$T/$CASE s failures status got evp scanners=()
  checksfixture
  # Let the fourth scanner release the first to force out-of-order completion.
  ev_open fourth || fail "cannot open the completion barrier"
  {
    printf 'T=%q CASE=%q\n' "$T" "$CASE"
    declare -f ev_pipe ev_open ev_wait
    echo 'declare -A EV_FD=()'
    echo 'if [ -n "$POOL" ]; then ev_wait fourth || exit 2; fi'
  } > "$R/${scanners[0]}" || fail "cannot hold the first scanner"
  echo 'if [ -n "$POOL" ]; then echo ready > "$POOL"; fi' > "$R/${scanners[3]}" || fail "cannot release the first scanner"
  for s in "${scanners[@]}"; do
    printf '%s\n' 'printf "%s\n" "$0"' 'printf "detail-" >&2' '[[ " $FAILURES " != *" $0 "* ]]' >> "$R/$s" || fail "cannot write $s"
  done
  git -C "$R" add -f "${scanners[@]}" || fail "cannot stage scanners"
  fx_wt 'echo change >> a.txt'
  for failures in '' "${scanners[1]}" "${scanners[0]} ${scanners[2]}"; do
    (cd "$FXWT" || exit 2
      status=0
      for s in "${scanners[@]}"; do FAILURES=$failures bash "$s" || status=1; done
      exit "$status") > "$d/serial" 2>&1
    status=$?
    POOL=$evp FAILURES=$failures bash "$FXWT/.conveyor/checks.sh" > "$d/actual" 2>&1
    got=$?
    [ "$got" = "$status" ] && diff -u "$d/serial" "$d/actual" || fail "failures '$failures' gave $got, expected $status"
  done
  # A deleted check between two failures must still occupy its place in treecheck's report.
  rm "$FXWT/${scanners[1]}" || fail "cannot delete scanner"
  fx_in "export FAILURES='${scanners[0]} ${scanners[2]}'; treecheck \"$FXWT\""
  [ "$RC" = 1 ] && diff -u - "$T/$CASE/run.out" <<EOF || fail "treecheck lost or reordered a failure"
The checks failed (test.checkCommand: bash .conveyor/checks.sh):
${scanners[0]}
detail-${scanners[1]}: the scanner of a check is at HEAD, but this change removes it, so the check cannot run
${scanners[2]}
detail-${scanners[3]}
detail-
EOF
}

# Only a real signal while the slots are full shows whether checks.sh leaves a scanner or its buffers behind.
t_checkspoolstop() {
  local d=$T/$CASE s p evp pid status scanners=() started=() ready=0
  checksfixture
  scanners+=(.conveyor/checks/{readme-pages,claude-md,contracts}.sh)
  packcopy conveyor/lib/{testaction,tasess,trimtests,splithelpers,issueform,tracker}.sh conveyor/pylib/fences.py
  mkdir "$d/tmp" && ev_open up || fail "cannot make scanner barrier"
  for s in "${scanners[@]}"; do
    cat > "$R/$s" <<'EOF' || fail "cannot write $s"
mktemp -d || exit 1
echo "$$" >> "$D/started"
trap 'wait; echo "$$" >> "$D/ended"; exit' TERM
python3 -c '
import os, signal
os.setsid()
signal.alarm(int(os.environ["CEILING"]))
with open(os.environ["D"] + "/children", "a") as children:
    print(os.getpid(), file=children)
with open(os.environ["D"] + "/ev/up", "w") as up:
    print("ready", file=up)
signal.pause()' &
wait
EOF
  done
  CEILING=${WAIT_CEILING:-120} D=$d TMPDIR=$d/tmp bash "$R/.conveyor/checks.sh" > "$d/out" 2>&1 & p=$!
  for s in {1..6}; do ev_wait up || break; ((++ready)); done
  # A seventh start before any release would exceed the cap.
  if ev_wait up 0.2 2>/dev/null; then ((++ready)); fi
  kill -TERM "$p"
  wait "$p"; status=$?
  mapfile -t started < "$d/started"
  while read -r pid; do
    if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid"; status=1; fi
  done < <(cat "$d/started" "$d/children")
  [ "$status" = 143 ] && [ "$ready" = 6 ] && [ "${#started[@]}" = 6 ] && rmdir "$d/tmp" \
    && diff <(sort "$d/started") <(sort "$d/ended") \
    || fail "TERM returned $status with ${#started[@]} scanners or leftover buffers: $(cat "$d/out")"
}

# The read tracer replaced Bash's source builtin, dropping prefix assignments like TESTACTS='' after the first command.
t_checkspooltraced() {
  local d=$T/$CASE so out
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0 # cachedeps requires Linux and gcc
  mkdir -p "$d/root" "$d/cache" "$d/state" || fail "cannot make tracer dirs"
  so=$(STATE=$d/state . "$SRC/lib/testcache.sh" && HERE=$SRC CODE=$SRC XDG_CACHE_HOME=$d/cache cachedeps) \
    || fail "could not build the dependency tracer"
  printf '%s\n' 'echo "inner=${TESTACTS-UNSET}:${INNER-UNSET}"' > "$d/root/inner.sh" || fail "cannot write inner.sh"
  printf '%s\n' 'echo "before=${TESTACTS-UNSET}"' 'INNER=1 . "$1/inner.sh"' \
    'echo "after=${TESTACTS-UNSET}:${INNER-UNSET}"' 'return 7' > "$d/root/outer.sh" || fail "cannot write outer.sh"
  out=$(LD_PRELOAD=$so CONVEYOR_DEPS_ROOT=$d/root CONVEYOR_DEPS_OUT=$d/reads bash -u -c \
    'TESTACTS="" source "$1/outer.sh" "$1"; rc=$?; echo "rc=$rc after_src=${TESTACTS-UNSET}"; X=old; X=new source "$1/inner.sh"; echo "restored=$X"' _ "$d/root" 2>&1) \
    || fail "traced source failed: $out"
  [ "$out" = "$(printf '%s\n' 'before=' 'inner=:1' 'after=:UNSET' 'rc=7 after_src=UNSET' 'inner=UNSET:UNSET' 'restored=old')" ] \
    || fail "traced source dropped or leaked prefix env: $out"
  grep -qxF 'L outer.sh' "$d/reads" && grep -qxF 'L inner.sh' "$d/reads" && grep -qxF 'B inner.sh' "$d/reads.calls" \
    || fail "tracer source wrapper did not trace outer.sh and inner.sh"
  out=$(LD_PRELOAD=$so CONVEYOR_DEPS_ROOT=$d/root CONVEYOR_DEPS_OUT=$d/posix bash --posix -u -c \
    'TESTACTS=kept . "$1/inner.sh"; echo "posix=${TESTACTS-UNSET}"' _ "$d/root" 2>&1) \
    || fail "traced posix dot failed: $out"
  [ "$out" = "$(printf '%s\n' 'inner=kept:UNSET' 'posix=kept')" ] \
    || fail "traced posix dot lost prefix env: $out"
  grep -qxF 'L inner.sh' "$d/posix" && grep -qxF 'B inner.sh' "$d/posix.calls" \
    || fail "tracer source wrapper did not trace posix dot inner.sh"
}

# Bug (#4592): a unit test file that passed in checks.sh ran a second time in the same Test step, or was skipped even
# when the tree changed after checks, when checkfit copied output from an earlier commit, or when checkCommand printed
# no `-- ok` line. Also verify a retry of another failing file keeps the check-passed why line and writes no cache entry,
# and that checks-passed alone or beside an empty runner log does not make voidrun() treat a startup failure as a result.
t_checkspass() {
  local h
  setup '[]'
  packcopy .conveyor/checks.sh conveyor/unit/unit.sh
  mkdir -p "$R/conveyor/pylib/tests" "$R/conveyor/tests" "$R/bin" || fail "cannot make fixture folders"
  : > "$R/conveyor/pylib/__init__.py" && : > "$R/conveyor/pylib/u.py" \
    && printf '%s\n' 'import unittest' 'class U(unittest.TestCase):' '    def test_u(self): self.assertEqual(1, 1)' \
      > "$R/conveyor/pylib/tests/test_u.py" \
    && printf '%s\n' 'echo ok' > "$R/conveyor/tests/other.test.sh" \
    && printf '%s\n' '#!/usr/bin/env bash' 'f=$1; echo "$f" >> "$STUB/ran"' \
      'if [ "$f" = conveyor/tests/other.test.sh ] && [ -e "$STUB/failonce" ]; then rm -f "$STUB/failonce"; echo "FAIL [o]: boom"; exit 1; fi' \
      'echo "ok ${f##*/}"' > "$R/bin/runfile.sh" \
    && chmod +x "$R/bin/runfile.sh" \
    && git -C "$R" add -f conveyor/pylib conveyor/tests bin/runfile.sh || fail "cannot stage unit fixture"
  tune --arg c 'bash .conveyor/checks.sh' --arg f "STUB=$STUB bash bin/runfile.sh" \
    '.test.checkCommand = $c | .test.fileCommand = $f | .test.cache = "manifest" | .tests.patterns = ["conveyor/pylib/tests/", "conveyor/tests/"]'
  fx_wt 'printf "\n" >> conveyor/pylib/tests/test_u.py'

  # D1: single changed unit test file passes in checks.sh, is skipped in tests(), recorded in why and passed.units,
  # and leaves no entry in the test cache or .rerun.
  fx_in "treecheck \"$FXWT\" && tests \"$FXWT\" && testrec \"$FXWT\" 0 0 > \"$FXWT.rec\""
  h=$(git -C "$FXWT" rev-parse HEAD)
  [ "$RC" = 0 ] && [ ! -s "$STUB/ran" ] \
    && grep -qxF -- '-- ok conveyor/pylib/tests/test_u.py' "$FXWT.checks/$h"-*.out \
    && jq -e '.ended == "passed" and .why["conveyor/pylib/tests/test_u.py"] == ["passed in the checks"] and (.ran // []) == []' "$FXWT.rec" >/dev/null \
    && jq -e '.units == ["conveyor/pylib/tests/test_u.py"]' "$FXWT.passed" >/dev/null \
    && [ ! -e "$ST/testcache/v1" ] && [ ! -e "$FXWT.rerun" ] \
    || fail "D1 failed: rc=$RC ran=$(cat "$STUB/ran" 2>/dev/null) test=$(cat "$FXWT.test" 2>/dev/null) rec=$(cat "$FXWT.rec" 2>/dev/null) passed=$(cat "$FXWT.passed" 2>/dev/null) out=$(cat "$T/$CASE/run.out")"

  # Multi-file with a retry: other.test.sh (a Spine file, not staged by the card so stagedfails() does not block
  # testagain()) fails once and retries; test_u.py must never run in either attempt, and testrec() must still name
  # test_u.py under why while passlist() records both files.
  : > "$STUB/ran"; touch "$STUB/failonce"
  tune '.test.cardSpine = ["conveyor/tests/other.test.sh"]'
  fx_in "treecheck \"$FXWT\" && tests \"$FXWT\" && testrec \"$FXWT\" 0 0 > \"$FXWT.rec\""
  [ "$RC" = 0 ] && [ "$(cat "$STUB/ran")" = $'conveyor/tests/other.test.sh\nconveyor/tests/other.test.sh' ] \
    && jq -e '.ended == "passed" and .why["conveyor/pylib/tests/test_u.py"] == ["passed in the checks"] and .ran == ["conveyor/tests/other.test.sh"]' "$FXWT.rec" >/dev/null \
    && jq -e '(.units | sort) == ["conveyor/pylib/tests/test_u.py", "conveyor/tests/other.test.sh"]' "$FXWT.passed" >/dev/null \
    || fail "retry case failed: rc=$RC ran=$(cat "$STUB/ran" 2>/dev/null) test=$(cat "$FXWT.test" 2>/dev/null) rec=$(cat "$FXWT.rec" 2>/dev/null) passed=$(cat "$FXWT.passed" 2>/dev/null) out=$(cat "$T/$CASE/run.out")"
  tune '.test.cardSpine = []'

  # D2: unstaged change after checks alters treeof(), so test_u.py must run in the list.
  : > "$STUB/ran"; rm -f "$FXWT.rerun"
  fx_in "treecheck \"$FXWT\" && echo drift >> \"$FXWT/a.txt\" && tests \"$FXWT\" && testrec \"$FXWT\" 0 0 > \"$FXWT.rec\""
  [ "$RC" = 0 ] && [ "$(cat "$STUB/ran")" = conveyor/pylib/tests/test_u.py ] \
    && jq -e '(.why["conveyor/pylib/tests/test_u.py"] // null) == null and .ran == ["conveyor/pylib/tests/test_u.py"]' "$FXWT.rec" >/dev/null \
    || fail "D2 unstaged drift failed: rc=$RC ran=$(cat "$STUB/ran" 2>/dev/null) test=$(cat "$FXWT.test" 2>/dev/null) rec=$(cat "$FXWT.rec" 2>/dev/null) out=$(cat "$T/$CASE/run.out")"

  # D2: checkfit() copies an earlier commit's check output (<key>.fit), so checkspass() must still run test_u.py.
  git -C "$FXWT" checkout -q HEAD -- a.txt || fail "cannot restore a.txt"
  : > "$STUB/ran"; rm -f "$FXWT.rerun"
  echo mainmove > "$R/b.txt" && git -C "$R" add b.txt && git -C "$R" commit -qm "unrelated main move" || fail "cannot move main"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'treecheck "$FXWT" && git -C "$FXWT" diff --cached --binary HEAD > "$FXWT.p" && git -C "$FXWT" reset -q --hard main && git -C "$FXWT" apply --index "$FXWT.p" && treecheck "$FXWT" && [ -e "$FXWT.checks/$(git -C "$FXWT" rev-parse HEAD)-$(treeof "$FXWT").fit" ] && tests "$FXWT" && testrec "$FXWT" 0 0 > "$FXWT.rec"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/ran")" = conveyor/pylib/tests/test_u.py ] \
    && jq -e '(.why["conveyor/pylib/tests/test_u.py"] // null) == null and .ran == ["conveyor/pylib/tests/test_u.py"]' "$FXWT.rec" >/dev/null \
    || fail "D2 checkfit failed: rc=$RC ran=$(cat "$STUB/ran" 2>/dev/null) test=$(cat "$FXWT.test" 2>/dev/null) rec=$(cat "$FXWT.rec" 2>/dev/null) out=$(cat "$T/$CASE/run.out")"

  # D3: check command printing no `-- ok` line leaves the list unchanged and runs test_u.py.
  : > "$STUB/ran"; rm -f "$FXWT.rerun"
  tune '.test.checkCommand = "echo all good"'
  fx_in "treecheck \"$FXWT\" && tests \"$FXWT\" && testrec \"$FXWT\" 0 0 > \"$FXWT.rec\""
  [ "$RC" = 0 ] && [ "$(cat "$STUB/ran")" = conveyor/pylib/tests/test_u.py ] \
    && jq -e '(.why["conveyor/pylib/tests/test_u.py"] // null) == null and .ran == ["conveyor/pylib/tests/test_u.py"]' "$FXWT.rec" >/dev/null \
    || fail "D3 no -- ok failed: rc=$RC ran=$(cat "$STUB/ran" 2>/dev/null) test=$(cat "$FXWT.test" 2>/dev/null) rec=$(cat "$FXWT.rec" 2>/dev/null) out=$(cat "$T/$CASE/run.out")"

  # Bug (#4592 E1): checks-passed is loop-written, not a runner log. If testonce() fails before fileeach() logs to
  # files, or a runner writes an empty log file and exits 1, voidrun() must still report the run as void.
  : > "$STUB/ran"; rm -f "$FXWT.rerun"
  tune '.test.checkCommand = "bash .conveyor/checks.sh" | .test.cardSpine = ["conveyor/tests/other.test.sh"]'
  fx_in "treecheck \"$FXWT\" && testtmpenv() { echo 'no tmp'; return 1; } && { tests \"$FXWT\"; rc=\$?; echo \"\$rc\" > \"$T/$CASE/vrc1\"; voidrun \"$FXWT\" \"\$rc\" > \"$T/$CASE/void1\"; }"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/vrc1")" = 1 ] && [ -s "$FXWT.testlog/checks-passed" ] && [ ! -e "$FXWT.testlog/files" ] \
    && grep -qF 'the run named no test that failed, only the test command' "$T/$CASE/void1" \
    || fail "E1 checks-passed without runner log was not void: rc=$RC vrc=$(cat "$T/$CASE/vrc1" 2>/dev/null) void=$(cat "$T/$CASE/void1" 2>/dev/null) test=$(cat "$FXWT.test" 2>/dev/null) out=$(cat "$T/$CASE/run.out")"
  : > "$FXWT.testlog/files"
  fx_in "voidrun \"$FXWT\" 1 > \"$T/$CASE/void2\""
  [ "$RC" = 0 ] && grep -qF "the runner's logs name no test it ran" "$T/$CASE/void2" \
    || fail "E1 checks-passed with empty runner log was not void: rc=$RC void=$(cat "$T/$CASE/void2" 2>/dev/null) out=$(cat "$T/$CASE/run.out")"
  tune '.test.cardSpine = []'
}
