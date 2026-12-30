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
  scanners+=(.conveyor/checks/{readme-pages,claude-md,no-actions}.sh)
  packcopy conveyor/lib/{testaction,tasess,splithelpers,issueform,tracker}.sh conveyor/pylib/fences.py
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
