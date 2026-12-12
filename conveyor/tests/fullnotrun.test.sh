#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the full suite's runner (.conveyor/test-full.sh) under the tracer and when there is no room for a file's
# share: each file it does not start is `-- notrun <file>`, in its output and in the run's log, not a failed file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Only the suite runner sets the traced child's PATH. A miss in a host folder kept the pass out of the cache.
# The file list stands in for the tracer library. The child can check its search path without recording reads.
t_packfulltracepath() {
  local d=$T/$CASE out
  setup '[]'
  mkdir -p "$d/bin" "$d/deps" && echo a.test.sh > "$d/files" &&
    printf '%s\n' 'echo "child=$PATH"' > "$R/a.test.sh" || fail "cannot prepare the traced file"
  out=$(cd "$R" && PATH="$d/bin:$PATH" CONVEYOR_SUITE_FILES=$d/files CONVEYOR_DEPS_DIR=$d/deps \
    CONVEYOR_DEPS_LIB=$d/files bash "$SRC/../.conveyor/test-full.sh" 2>&1) || fail "suite failed: $out"
  [[ $out == *child=* && $out != *"$d/bin:"* ]] || fail "the traced file still searches the host folder: $out"
}

# Main ($R) with the suite runner, and a host file whose share of the temp space (testTmpMB) no space holds, with no
# wait for room (testTmpWaitSec 0): no file can start. Its files, listed in $T/$CASE/files: a.test.sh, run alone
# (runone); conveyor/tests/b.test.sh, an engine case file (runpfr); p/c.test.sh, a file of the pool (poolrun, as
# CONVEYOR_SUITE_POOL and CONVEYOR_SUITE_POOLFILES name it). The run's test log folder is $T/$CASE/log.
FNFILES=(a.test.sh conveyor/tests/b.test.sh p/c.test.sh)
fnfx() {
  local d=$T/$CASE p
  setup '[]'
  for p in .conveyor/test-full.sh .conveyor/test-share.sh; do
    mkdir -p "$R/${p%/*}" && cp "$SRC/../$p" "$R/$p" && git -C "$R" add -f "$p" || fail "$p could not be copied into main"
  done
  mkdir -p "$R/p" "$R/conveyor/tests" "$d/log" "$XDG_CONFIG_HOME/conveyor" \
    && printf '{"testTmpMB": 9999999, "testTmpWaitSec": 0}\n' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && for p in "${FNFILES[@]}"; do printf ':\n' > "$R/$p" || exit 1; done && git -C "$R" add -f "${FNFILES[@]}" \
    && printf '%s\n' "${FNFILES[@]}" > "$d/files" || fail "the test files or the host file could not be made"
}
# The run's output ($T/$CASE/out) and log name each file not run, none failed; the run did not pass (<exit>), and the
# test log folder names no case of a file not run.
fncheck() { # <exit> <mode>
  local d=$T/$CASE f
  [ "$1" != 0 ] || fail "the $2 run passed, though no file ran: $(cat "$d/out")"
  for f in "${FNFILES[@]}"; do
    grep -qxF -- "-- notrun $f" "$d/out" && grep -qxF -- "-- notrun $f" "$d/log/test-full.log" \
      || fail "the $2 run did not give $f, not started for want of room, as not run: $(cat "$d/out" "$d/log/test-full.log" 2>&1)"
  done
  ! grep -q '^-- FAIL ' "$d/out" "$d/log/test-full.log" && [ ! -e "$d/log/cases/failed" ] \
    || fail "the $2 run gave a file not started as failed: $(cat "$d/out" "$d/log/test-full.log" 2>&1) $(ls "$d/log/cases/failed" 2>&1)"
}

# Bug it catches (self-heals list h15e6b5edc48d): a file the suite did not start for want of room in the temp space
# was printed `-- FAIL <file>`, by runone, runpfr and poolrun, so a whole-suite run counted it as a red file of main.
# Serial mode: runone's caller logs its result.
t_fullnotrunserial() {
  local d=$T/$CASE rc
  fnfx
  (cd "$R" && CONVEYOR_SUITE_POOL=true CONVEYOR_SUITE_POOLFILES='p/*.test.sh' CONVEYOR_SUITE_FILES=$d/files CONVEYOR_TEST_LOG=$d/log \
    bash .conveyor/test-full.sh) > "$d/out" 2>&1; rc=$?
  fncheck "$rc" serial
}

# The same in parallel mode, where each file's worker ends and reap() logs its result. The stub test slots give each
# file a slot at once.
t_fullnotrunparallel() {
  local d=$T/$CASE rc
  fnfx
  mkdir -p "$d/slots" && printf '%s\n' "slot_pool() { SLOT_DIR='$d/slots' SLOT_N=4 SLOT_HOME='' SLOT_TAG=''; }" 'slot_held() { return 1; }' \
    'slot_free() { :; }' 'slot_mine() { :; }' 'slot_take() { :; }' > "$d/slots.sh" || fail "the stub slots could not be made"
  (cd "$R" && CONVEYOR_SUITE_MODE=parallel CONVEYOR_SUITE_AT_ONCE=2 CONVEYOR_TEST_SLOTS=$d/slots.sh CONVEYOR_SUITE_POOL=true \
    CONVEYOR_SUITE_POOLFILES='p/*.test.sh' CONVEYOR_SUITE_FILES=$d/files CONVEYOR_TEST_LOG=$d/log bash .conveyor/test-full.sh) > "$d/out" 2>&1; rc=$?
  fncheck "$rc" parallel
}
