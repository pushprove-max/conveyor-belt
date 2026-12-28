#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the full suite's runner (.conveyor/test-full.sh) under the tracer and when there is no room for a file's
# share: each file it does not start is `-- notrun <file>`, in its output and in the run's log, not a failed file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/packrunners.sh" # packcopy()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh" # ftengine()

# Only the suite and engine together exercise the reservation, the case workers and the file results.
fnengine() { # <free KB> <first case> <second case>
  local d=$T/$CASE e=$T/$CASE/eng
  ftengine "$e" && git init -q "$e" && mkdir -p "$d/log" "$XDG_CONFIG_HOME/conveyor" &&
    printf '{"testSlots":2,"testSlotsDir":"%s/slots","testTmpMB":4,"testTmpWaitSec":0}\n' "$d" > "$XDG_CONFIG_HOME/conveyor/host.json" &&
    roomstubs "a=$1; false" && mkfifo "$d/ready" "$d/done" &&
    printf 't_first() { %s; }\n' "$2" > "$e/conveyor/tests/a.test.sh" &&
    printf 't_second() { %s; }\n' "$3" > "$e/conveyor/tests/b.test.sh" &&
    git -C "$e" add -f conveyor/tests/{a,b}.test.sh || fail "could not make the engine batch"
  (cd "$e" && unset CONVEYOR_SHELL_TEST_FILE CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_SLOT CONVEYOR_TEST_FAILFAST CONVEYOR_TEST_SLOTWAIT &&
    PATH="$d/bin:$PATH" BATCH_DIR=$d CONVEYOR_TEST_LOG=$d/log bash .conveyor/test-full.sh) > "$d/out" 2>&1
  RC=$?
}

# One shared limit stopped two workers whose combined writes exceeded one share.
t_fullbatchspace() {
  local d=$T/$CASE
  fnengine 12288 'dd if=/dev/zero of=data bs=1024 count=3072 && echo ready > "$BATCH_DIR/ready" && read -r _ < "$BATCH_DIR/done"' \
    'read -r _ < "$BATCH_DIR/ready" && dd if=/dev/zero of=data bs=1024 count=3072 && read -r kb _ < "$BATCH_DIR"/slots/shares/r.* && echo done > "$BATCH_DIR/done" && [ "$kb" = 8192 ]'
  [ "$RC" = 0 ] && [ "$(grep -c '^-- ok ' "$d/out")" = 2 ] || fail "two 3 MB cases did not fit two 4 MB shares: $(cat "$d/out")"
}

# Ranking single files hid the largest case. The stop also called the total one share and marked unfinished files failed.
t_fullbatchstop() {
  local d=$T/$CASE f
  fnengine 12288 'read -r _ < "$BATCH_DIR/ready"; for i in {1..24}; do dd if=/dev/zero of="small$i" bs=1024 count=256 || return 1; done; read -r _ <> "$BATCH_DIR/done"' \
    'for i in {1..5}; do dd if=/dev/zero of="large$i" bs=1024 count=512 || return 1; done; echo ready > "$BATCH_DIR/ready"; read -r _ <> "$BATCH_DIR/done"'
  [ "$RC" != 0 ] && grep -q '8192 KB (2 workers at 4 MB each' "$d/out" && ! grep -q '^-- FAIL ' "$d/out" "$d/log/test-full.log" ||
    fail "the batch did not stop at two shares: $(cat "$d/out")"
  awk '/largest temp entries/ { report = 1; next }
    report && /^[0-9]+[[:space:]]/ { entry[++n] = $0 }
    END { exit !(n == 5 && entry[1] ~ /\/first$/ && entry[2] ~ /\/second$/) }' "$d/out" ||
    fail "the larger case with smaller files did not rank first: $(cat "$d/out")"
  for f in conveyor/tests/{a,b}.test.sh; do
    grep -qxF -- "-- notrun $f" "$d/out" && grep -qxF -- "-- notrun $f" "$d/log/test-full.log" ||
      fail "$f was not reported as unfinished: $(cat "$d/out")"
  done
}

# With room for one worker, the next case used to find the failed case's folder still charged.
t_fullbatchcleanup() {
  local d=$T/$CASE
  fnengine 8192 'touch kept && return 1' '[ -e "$T/first.done" ] && [ ! -e "$T/first" ]'
  [ "$RC" != 0 ] && grep -qxF -- '-- FAIL conveyor/tests/a.test.sh' "$d/out" && grep -qxF -- '-- ok conveyor/tests/b.test.sh' "$d/out" ||
    fail "the next worker did not see the failed case cleaned up: $(cat "$d/out")"
}

# Only the suite runner sets the traced child's environment. A live home or PATH miss lost the pass.
# The file list stands in for the tracer library. The child can check its search path without recording reads.
t_packfulltracepath() {
  local d=$T/$CASE out
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n '{testSlots:1, reserveCores:2}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "suite limits"
  mkdir -p "$d/bin" "$d/deps" && echo a.test.sh > "$d/files" &&
    printf '%s\n' '[[ $HOME == "$TMPDIR/home" && $GIT_CONFIG_GLOBAL == "$HOME/.gitconfig" &&
      $XDG_CACHE_HOME == "$HOME/.cache" && -d $XDG_RUNTIME_DIR ]] &&
      jq -e ".testSlots == 1 and .reserveCores == 2" "$XDG_CONFIG_HOME/conveyor/host.json" && echo "child=$PATH"' > "$R/a.test.sh" || fail "cannot prepare the traced file"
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
  packcopy .conveyor/test-full.sh .conveyor/test-share.sh conveyor/lib/portable.sh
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
