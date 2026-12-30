#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: holding one global test slot per lint run across card commands and base runs
# (lintslottake/lintslotfree/lintcheck/lintratchet/lintline, conveyor/lib/lint.sh; Issue #4534).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

. "$(dirname "${BASH_SOURCE[0]}")/helpers/lint.sh"

# Instrument slot_try/slot_free in a dedicated 1-slot pool (no inherited SLOT_HOME) and log counts to $STUB/slots.
slottrace() {
  local pool=$T/$CASE/pool
  mkdir -p "$pool" || fail "slot pool"
  # shellcheck disable=SC2016 # expanded in fx_in
  printf '%s\n' \
    'unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:'"$pool" \
    'eval "real_slot_try() $(declare -f slot_try | sed 1d)"' \
    'eval "real_slot_free() $(declare -f slot_free | sed 1d)"' \
    'slot_try() { echo try >> "$STUB/slots"; real_slot_try "$@"; }' \
    'slot_free() { echo free >> "$STUB/slots"; real_slot_free "$@"; }' \
    'slot_pool || exit 9'
}

# Bug it catches (D1, #4534): lintcheck() and lintratchet() called lintcall() per command and per base run, re-entering
# the global test-slot queue N times per lint step instead of holding one slot for the entire run.
t_lintslotonce() {
  lintsetup
  lintcmds '[
    {"files": ["*.c"], "run": "$L {files}"},
    {"files": ["*.h"], "run": "$L {files}"},
    {"files": ["*.py"], "run": "$L {files}"},
    {"files": ["*.c"], "run": "$L"},
    {"files": ["*.c"], "size": {"file": 50, "exempt": ".size-exempt"}}
  ]'
  lintwt a.c BAD b.h one
  printf 'BAD\n' >> "$W/a.c"
  printf 'BAD\n' >> "$W/b.h"
  git -C "$W" add -A || fail "stage card change"
  # shellcheck disable=SC2034 # read by fx_in
  FXWT=$W
  fx_in "$(slottrace)"'
    lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/res" gate
    echo "rc=$? used=$(slot_used)"'
  [ "$(grep -cx try "$STUB/slots")" = 1 ] && [ "$(grep -cx free "$STUB/slots")" = 1 ] \
    && grep -qx 'rc=1 used=0' "$T/$CASE/run.out" \
    && [ "$(wc -l < "$STUB/lint-args" | tr -d ' ')" = 5 ] \
    || fail "expected 1 try, 1 free, rc=1 used=0, 5 linter runs (3 card + 2 base): slots=$(paste -sd, "$STUB/slots") out=$(cat "$T/$CASE/run.out") runs=$(lintargs)"
}

# Bug it catches (D1, #4534): acquiring a slot eagerly before checking command scope or lintstands() cache wastes a
# slot when every command has no matching files, is size-only, or reuses a standing lint pass.
t_lintslotzero() {
  lintsetup
  lintcmds '[
    {"files": ["*.py"], "run": "$L {files}"},
    {"files": ["*.c"], "size": {"file": 50, "exempt": ".size-exempt"}}
  ]'
  lintwt a.c one
  echo two >> "$W/a.c"
  git -C "$W" add -A || fail "stage card change"
  # shellcheck disable=SC2034 # read by fx_in
  FXWT=$W
  fx_in "$(slottrace)"'
    lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/res" gate || exit 1
    echo "nofiles=$(wc -l < "$STUB/slots" 2>/dev/null || echo 0)"'
  [ ! -s "$STUB/slots" ] && grep -qx 'nofiles=0' "$T/$CASE/run.out" \
    || fail "no-files/size-only lint run touched slots: $(cat "$STUB/slots" "$T/$CASE/run.out" 2>&1)"

  # Standing cache hit via lintstands() in lintgate() must also take 0 slots.
  lintcmds '[{"files": ["*.c"], "run": "$L {files}"}]'
  cp "$R/.conveyor/project.json" "$W/.conveyor/project.json" && git -C "$W" add -f .conveyor/project.json || fail "sync pack"
  : > "$STUB/slots"
  fx_in "$(slottrace)"'
    packget lint l || exit 1
    lintpassed "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" "$l" || exit 1
    lintgate c7 7 "$FXWT" "{}" prompt br land || exit 1
    echo "cached=$(wc -l < "$STUB/slots" 2>/dev/null || echo 0)"'
  [ "$RC" = 0 ] && [ ! -s "$STUB/slots" ] && grep -qx 'cached=0' "$T/$CASE/run.out" \
    || fail "cached lintstands() pass touched slots: $(cat "$STUB/slots" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (D2, #4534): early returns, timeouts (LINT_OVER), execution errors, or findings left the held pool
# slot locked after lintrun() finished.
t_lintslotrelease() {
  lintsetup
  local over='exec sleep 30' # sleep: the command the 1-second LINT_LIMIT ends to test timeout slot release
  lintcmds '[{"files": ["*.c"], "run": "'"$over"'"}, {"files": ["*.c"], "run": "$L {files}"}]'
  lintwt a.c one
  echo two >> "$W/a.c"
  git -C "$W" add -A || fail "stage card change"
  # shellcheck disable=SC2034 # read by fx_in
  FXWT=$W
  # Timeout on command 1, followed by command 2 passing.
  fx_in "$(slottrace)"'
    LINT_LIMIT=1 lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/res" gate
    echo "timeout rc=$? used=$(slot_used) over=$(jq -rs ".[0].why" "$T/$CASE/res")"'
  [ "$(grep -cx try "$STUB/slots")" = 1 ] && [ "$(grep -cx free "$STUB/slots")" = 1 ] \
    && grep -q '^timeout rc=2 used=0 over=it ran over its time limit' "$T/$CASE/run.out" \
    || fail "timeout leaked slot or retried slot: slots=$(paste -sd, "$STUB/slots") out=$(cat "$T/$CASE/run.out")"

  # Execution error (exit 2) on command 1, followed by command 2 passing.
  lintcmds '[{"files": ["*.c"], "run": "echo boom; exit 2"}, {"files": ["*.c"], "run": "$L {files}"}]'
  cp "$R/.conveyor/project.json" "$W/.conveyor/project.json" && git -C "$W" add -f .conveyor/project.json || fail "sync pack"
  : > "$STUB/slots"
  fx_in "$(slottrace)"'
    lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/res" gate
    echo "err rc=$? used=$(slot_used)"'
  [ "$(grep -cx try "$STUB/slots")" = 1 ] && [ "$(grep -cx free "$STUB/slots")" = 1 ] \
    && grep -qx 'err rc=2 used=0' "$T/$CASE/run.out" \
    || fail "command failure leaked slot: slots=$(paste -sd, "$STUB/slots") out=$(cat "$T/$CASE/run.out")"

  # Slot pool failure (exit 126) must not call slot_free or leak lintslotheld.
  : > "$STUB/slots"
  fx_in "$(slottrace)"'
    slot_pool() { echo "conveyor: pool down" >&2; return 1; }
    lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/res" gate
    echo "nopool rc=$? held=${lintslotheld:-empty}"'
  [ ! -s "$STUB/slots" ] && grep -qx 'nopool rc=2 held=empty' "$T/$CASE/run.out" \
    || fail "slot_pool failure called slot_free or left lintslotheld: $(cat "$STUB/slots" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (D3, #4534): lintline() omitted top-level sec (metrics.jq read null) or double-counted slotWait
# across commands; and whole-project commands without {files} must still invalidate lintstands() when main edits a
# matching file.
t_lintslotmetrics() {
  lintsetup
  lintcmds '[{"files": ["*.py"], "ratchet": false, "run": "$L"}, {"files": ["*.py"], "run": "$L {files}"}]'
  lintwt a.py one b.py two
  echo card >> "$W/a.py"
  git -C "$W" add -A || fail "stage card change"
  # shellcheck disable=SC2034 # read by fx_in
  FXWT=$W
  fx_in "$(slottrace)"'
    eval "real_wait() $(declare -f slot_wait | sed 1d)"
    eval "real_take() $(declare -f lintslottake | sed 1d)"
    lintslottake() { local had=${lintslotheld:-} rc=0; real_take "$@" || rc=$?; [ -n "$had" ] || LINT_WAIT=4; return "$rc"; }
    lintgate c7 7 "$FXWT" "{}" prompt br || exit 1
    echo "refused=[$(jq -c "select(.step == \"lint\")" "$ST/cards.jsonl" | reccheck)]"
    packget lint l || exit 1
    echo main >> "$FXWT/b.py"
    git -C "$FXWT" commit -qm upstream --only -- b.py || exit 1
    lintstands "$FXWT" "$l" && echo "STANDS=yes" || echo "STANDS=no"'
  [ "$RC" = 0 ] && [ "$(grep -cx try "$STUB/slots")" = 1 ] && [ "$(grep -cx free "$STUB/slots")" = 1 ] \
    && grep -qx 'refused=\[\]' "$T/$CASE/run.out" && grep -qx 'STANDS=no' "$T/$CASE/run.out" \
    && jq -es '[.[] | select(.step == "lint")] | length == 1 and (.[0].sec | type == "number" and . >= 0) and .[0].slotWait == 4' "$ST/cards.jsonl" >/dev/null \
    || fail "bad lint metrics or lintstands whole-project invalidation: out=$(cat "$T/$CASE/run.out") rec=$(st 'select(.step == "lint")') slots=$(paste -sd, "$STUB/slots")"
}
