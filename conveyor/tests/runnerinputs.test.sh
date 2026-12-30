#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Run this area's cases through the engine runner when invoked directly.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

runner_trace() {
  local so
  STATE=$PWD/state . "$SRC/lib/testcache.sh"
  so=$(HERE=$SRC CODE=$SRC XDG_CACHE_HOME=$PWD/cache cachedeps) || fail "could not build the dependency tracer"
  export LD_PRELOAD=$so CONVEYOR_DEPS_ROOT=$PWD/checkout CONVEYOR_DEPS_OUT=$PWD/reads
}

# A one-file run listed tests/ and read unrelated case files. Only the runner exercises both discovery and timing.
t_runnerinputs() {
  local mode expected=a.test.sh
  local -a args
  runner_mini
  echo 't_alpha() { :; }' > checkout/tests/a.test.sh &&
    echo 't_beta() { :; }' > checkout/tests/b.test.sh || fail "could not make the two-file suite"
  if [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null; then runner_trace; fi
  export CONVEYOR_TEST_TIMES=$PWD/times CONVEYOR_TEST_POOL=1:$PWD/slots
  unset CONVEYOR_TEST_SLOT
  cd checkout || fail "missing suite"
  for mode in single report whole; do
    args=()
    unset CONVEYOR_SHELL_TEST_FILE
    case $mode in
      single) export CONVEYOR_SHELL_TEST_FILE=tests/a.test.sh ;;
      report) args=(--per-file-report tests/a.test.sh) ;;
      whole) expected+=$'\nb.test.sh' ;;
    esac
    : > "$CONVEYOR_TEST_TIMES"
    : > ../reads
    local out
    out=$(bash conveyor.test.sh "${args[@]}" 2>&1) || fail "$mode run failed: $out"
    [ "$(cut -f1 "$CONVEYOR_TEST_TIMES")" = "$expected" ] || fail "$mode times: $(cat "$CONVEYOR_TEST_TIMES")"
    if [ "$mode" != whole ] && [ -n "${CONVEYOR_DEPS_OUT:-}" ]; then
      grep -Fxq 'F tests/a.test.sh' ../reads && ! grep -Ex 'D tests|F tests/b\.test\.sh' ../reads ||
        fail "$mode missed its input or traced unrelated discovery or timing"
    fi
  done
}

runner_mini() {
  mkdir -p checkout/tests/helpers && ln -s "$SRC"/{conveyor.test.sh,conveyor.slowest,lib,jq} checkout/ &&
    ln -s "$SRC"/tests/{lib,wait,zygcall,casemarks,ckpt,zygote}.sh "$SRC/tests/stubs" checkout/tests/ &&
    ln -s "$SRC/tests/helpers/engine.sh" checkout/tests/helpers/engine.sh ||
    fail "could not make the two-file suite"
}

# Bug caught: two case files in one batch overwrite a shared helper name or top-level variable, a case receives a
# helper or helper variable (such as AFTERREVIEW) only another file defines, a guarded shared helper or variable is
# dropped from the second file, or runner batch tables leak into cases.
t_runnerhelperiso() {
  local out
  ! declare -p AFTERREVIEW >/dev/null 2>&1 || fail "runnerhelperiso received AFTERREVIEW"
  runner_mini
  ln -s "$SRC/tests/helpers/review.sh" checkout/tests/helpers/review.sh || fail "could not link review helper"
  printf '%s\n' \
    'if ! declare -F common_h >/dev/null; then' \
    '  common_h() { echo shared-ok; }' \
    'fi' \
    ': "${COMMON_VAR:=shared-var-ok}"' > checkout/tests/helpers/common.sh
  printf '%s\n' \
    'only_a() { echo secret-a; }' \
    'ONLY_A_VAR="secret-var-a"' > checkout/tests/helpers/onlya.sh
  printf '%s\n' \
    '. "$(dirname "${BASH_SOURCE[0]}")/helpers/common.sh"' \
    '. "$(dirname "${BASH_SOURCE[0]}")/helpers/onlya.sh"' \
    '. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"' \
    'same_h() { echo from-a; }' \
    'SAME_VAR=var-from-a' \
    't_alpha() {' \
    '  [ "$(same_h)" = from-a ] || fail "alpha got $(same_h)"' \
    '  [ "$SAME_VAR" = var-from-a ] || fail "alpha got SAME_VAR=${SAME_VAR:-}"' \
    '  [ "$(only_a)" = secret-a ] || fail "alpha missed only_a"' \
    '  [ "$ONLY_A_VAR" = secret-var-a ] || fail "alpha missed ONLY_A_VAR"' \
    '  declare -p AFTERREVIEW >/dev/null 2>&1 || fail "alpha missed AFTERREVIEW"' \
    '  [ "$(common_h)" = shared-ok ] || fail "alpha missed common_h"' \
    '  [ "$COMMON_VAR" = shared-var-ok ] || fail "alpha missed COMMON_VAR"' \
    '}' > checkout/tests/a.test.sh
  printf '%s\n' \
    '. "$(dirname "${BASH_SOURCE[0]}")/helpers/common.sh"' \
    'same_h() { echo from-b; }' \
    'SAME_VAR=var-from-b' \
    't_beta() {' \
    '  local v' \
    '  [ "$(same_h)" = from-b ] || fail "beta got $(same_h)"' \
    '  [ "$SAME_VAR" = var-from-b ] || fail "beta got SAME_VAR=${SAME_VAR:-}"' \
    '  ! declare -F only_a >/dev/null || fail "beta received only_a from a.test.sh"' \
    '  ! declare -p ONLY_A_VAR >/dev/null 2>&1 || fail "beta received ONLY_A_VAR from a.test.sh"' \
    '  ! declare -p AFTERREVIEW >/dev/null 2>&1 || fail "beta received AFTERREVIEW from a.test.sh"' \
    '  [ "$(common_h)" = shared-ok ] || fail "beta missed common_h"' \
    '  [ "$COMMON_VAR" = shared-var-ok ] || fail "beta missed COMMON_VAR"' \
    '  for v in CASEFILES PFR_FILES PFR_CASES PFR_OF CASE_LIMITS ALL SEL FIRST REST RUN CASE_KEEP_VAR CASE_PREV_VARS; do' \
    '    ! declare -p "$v" >/dev/null 2>&1 || fail "beta received batch table $v"' \
    '  done' \
    '}' > checkout/tests/b.test.sh
  export CONVEYOR_TEST_POOL=1:$PWD/slots
  unset CONVEYOR_TEST_SLOT CONVEYOR_SHELL_TEST_FILE
  out=$(cd checkout && bash conveyor.test.sh --per-file-report tests/a.test.sh tests/b.test.sh 2>&1) ||
    fail "helper isolation batch failed: $out"
  grep -Fxq -- '-- ok tests/a.test.sh' <<<"$out" && grep -Fxq -- '-- ok tests/b.test.sh' <<<"$out" ||
    fail "missing ok lines: $out"
}

# A checkout scan used to record unrelated directories. The command must still be traced and its leak rejected.
t_runnerscan() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0 # cachedeps requires Linux and gcc
  local rc=0
  mkdir -p checkout/unrelated tmp "$XDG_CONFIG_HOME/conveyor" &&
    echo '{"testTmpMB":1}' > "$XDG_CONFIG_HOME/conveyor/host.json" &&
    echo data > checkout/input || fail "could not prepare the checkout"
  runner_trace
  cd checkout || fail "missing checkout"
  # shellcheck disable=SC2016 # the child runs the share wrapper under the tracer
  bash -c '
    . "$1" && share_init "$2" || exit 2
    leak() {
      cat input && dd if=/dev/zero of=leak bs=1024 count=1024 && touch -t 203701010000 leak
    }
    share_run fixture "$2/run" leak
  ' _ "$SRC/../.conveyor/test-share.sh" "$PWD/../tmp" > ../out 2>&1 || rc=$?
  [ "$rc" = 1 ] && grep -q "wrote a file larger.*\/leak" ../out || fail "leak exit $rc: $(cat ../out)"
  grep -Fxq 'F input' ../reads && ! grep -Fxq 'D unrelated' ../reads || fail "wrong checkout reads: $(cat ../reads)"
}
