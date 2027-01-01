# SPDX-License-Identifier: Apache-2.0
# Case helpers that run the real suite (.conveyor/test-full.sh) through the "Run suite shard" step of the GitHub Actions
# workflow, for suite-shard-watchdog.test.sh and pool-shutdown.test.sh. Each sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/fulltest.sh" # ftengine()

# A checkout of the suite and the engine ($T/$CASE/eng), with the test files the case adds: wdfile <path> <text>.
wdsetup() {
  local d=$T/$CASE
  ftengine "$d/eng" && git init -q "$d/eng" && mkdir -p "$d/runner" "$XDG_CONFIG_HOME/conveyor" \
    && printf '{"testSlots":2,"testSlotsDir":"%s/slots","testTmpMB":4}\n' "$d" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the suite's checkout could not be made"
}
wdfile() { printf '%s\n' "$2" > "$T/$CASE/eng/$1" && git -C "$T/$CASE/eng" add -f "$1" && echo "$1" >> "$T/$CASE/list" || fail "$1 could not be made"; }
# The step's own script, run as GitHub runs it, with the files the case added: its log in $T/$CASE/step, its exit in RC.
wdstep() { # <mode> <progress seconds> <stall seconds>
  local d=$T/$CASE
  awk '/^      - name: / { on = ($0 ~ /: Run suite shard$/); run = 0 } on && run { sub(/^          /, ""); print } on && /^        run: \|$/ { run = 1 }' \
    "$SRC/lib/conveyor-suite.yml" > "$d/step.sh" && [ -s "$d/step.sh" ] || fail "the workflow has no script for the shard's step"
  (cd "$d/eng" && unset CONVEYOR_SHELL_TEST_FILE CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_SLOT CONVEYOR_TEST_FAILFAST CONVEYOR_TEST_SLOTWAIT &&
    MODE=$1 AT_ONCE=2 LIST_B64=$(gzip -nc "$d/list" | base64 | tr -d '\n') SHARD=0 TEST_CMD='bash .conveyor/test-full.sh' RUNNER_TEMP=$d/runner \
      CONVEYOR_SUITE_PROGRESS_SEC=$2 CONVEYOR_SUITE_STALL_SEC=$3 bash -e "$d/step.sh") > "$d/step" 2>&1
  RC=$?
}
