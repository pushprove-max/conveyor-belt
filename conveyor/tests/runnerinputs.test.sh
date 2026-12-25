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
  mkdir -p checkout/tests && ln -s "$SRC"/{conveyor.test.sh,conveyor.slowest,lib,jq} checkout/ &&
    ln -s "$SRC"/tests/{lib,wait,zygcall,casemarks,ckpt}.sh "$SRC/tests/stubs" checkout/tests/ &&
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
    bash conveyor.test.sh "${args[@]}" || fail "$mode run failed"
    [ "$(cut -f1 "$CONVEYOR_TEST_TIMES")" = "$expected" ] || fail "$mode times: $(cat "$CONVEYOR_TEST_TIMES")"
    if [ "$mode" != whole ] && [ -n "${CONVEYOR_DEPS_OUT:-}" ]; then
      grep -Fxq 'F tests/a.test.sh' ../reads && ! grep -Ex 'D tests|F tests/b\.test\.sh' ../reads ||
        fail "$mode missed its input or traced unrelated discovery or timing"
    fi
  done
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
