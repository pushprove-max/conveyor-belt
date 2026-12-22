#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: `conveyor.sh machine-restart` (lib/machine.sh) and the restart's marker.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/selfupdate.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug it catches (self-heals list): a second machine-restart, while the first one's restart had begun (its marker's
# go), said that `machine-restart --cancel` stops it, which restartcancel() refuses. The marker names this test's
# shell, which lives; with go it says the restart cannot be stopped, with no go it names --cancel.
t_machinerestartgoing() {
  local m out st
  setup '[]'
  m=$XDG_CONFIG_HOME/conveyor/machine
  mkdir -p "$m" && jq -n --arg m "$R" '{records: [{repo: "belt", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && st=$(. "$SRC/lib/portable.sh" && p_started "$$") && [ -n "$st" ] || fail "the host file or this shell's start could not be read"
  jq -cn --argjson p "$$" --arg t "$st" '{pid: $p, started: $t, since: "2026-11-01T00:00:00Z", go: true}' > "$m/restart.json" || fail "the marker could not be written"
  out=$(loop machine-restart 2>&1) && fail "machine-restart with a restart begun exited 0: $out"
  [[ $out == *"restarts already (pid $$): the restart cannot be stopped"* && $out != *--cancel* ]] \
    || fail "machine-restart with a restart begun (go) did not say it cannot be stopped, or named --cancel: $out"
  jq -c 'del(.go)' "$m/restart.json" > "$m/restart.new" && mv "$m/restart.new" "$m/restart.json" || fail "the marker could not be written"
  out=$(loop machine-restart 2>&1) && fail "machine-restart with a restart waiting exited 0: $out"
  [[ $out == *"already waits (pid $$); conveyor.sh machine-restart --cancel stops it"* ]] || fail "machine-restart with a restart waiting did not name --cancel: $out"
}

# Bug it catches (#3921): while a restart marker from a manual apply held back every new card via roomed(), the loop
# logged no reason at all. With the marker standing across two turns (and upgraded to go:true), run() must print the
# room.json reason exactly once; a host pause alongside a marker must not print it; a new marker prints it once more.
t_machinerestartlog() {
  local d=$T/$CASE SU_OLD SU_NEW host mach sf rf busyf job wpid='' started out rc cnt why
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json; rf=$mach/restart.json; busyf=$mach/slots/other-busy.json; job=$mach/self-update.job.log
  why="the machine's Conveyor restarts once every project's cards and release runs are done (conveyor.sh machine-restart): no new card starts until then"
  printf '[%s]\n' "$(issue 7 2026-01-01)" > "$STUB/issues.json" || fail "could not write stub issues"
  # Seed a live busy slot for another project so run 1 writing running:0 to loop.json cannot end draining early.
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  mkdir -p "$mach/slots" && jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s,running:1}' > "$busyf" || fail "could not write busy slot"
  # Poll at 0.5s while serveeng runs so restartbusy() does not flood CPU with conveyor.sh state-dir forks.
  _su_start_drain "$d" "$job" "$SU_OLD" "$SU_NEW" 0.5 \
    || { rm -f "$busyf"; fail "manual apply did not enter draining with restart.json"; }
  # shellcheck disable=SC2016 # expanded inside serveeng
  local _run_turns='nojobs; asked() { cat "$STUB/issues.json"; }; pushdecided() { return 0; }; turnwait() { :; }
    runends() { turns=$((${turns:-0} + 1)); [ "$turns" -ge 2 ]; }
    # loop: run() drives turnpickstep() -> refusetell() across two real turns (turnpickstep() clears ROOMWHYF, roomwait() writes it, refusetell() writes RESTARTTOLD); a direct call cannot show it logs once across turns.
    run 1'
  # Two turns with the draining marker standing: reason in room.json, printed exactly once.
  out=$(serveeng "$SRC" "$_run_turns" 2>&1); rc=$?
  cnt=$(grep -cF "$why" <<<"$out" || :)
  [ "$cnt" = 1 ] && [ "$(jq -r '.reason // ""' "$ST/room.json" 2>/dev/null)" = "$why" ] \
    || { CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update cancel >/dev/null 2>&1 || :; wait "$wpid" 2>/dev/null || :; rm -f "$busyf"; fail "expected 1 restart-marker log line over 2 turns (got $cnt, rc=$rc): $out"; }
  # Cancel the draining worker and confirm it exits cleanly without waiting on the 15s default poll.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update cancel >/dev/null 2>&1 \
    || { kill "$wpid" 2>/dev/null || :; wait "$wpid" 2>/dev/null || :; rm -f "$busyf"; fail "could not cancel manual apply"; }
  wait "$wpid" 2>/dev/null || :
  rm -f "$busyf"
  [ "$(jq -r '.state' "$sf")" = idle ] && [ "$(jq -r '.error' "$sf")" = cancelled ] \
    || fail "cancelled manual apply left unexpected state: $(cat "$sf" 2>/dev/null)"
  # Run the four follow-up marker checks inside one serveeng so the engine loads once (keeps the case well under # timeout: 60).
  # shellcheck disable=SC2016 # expanded inside serveeng
  out=$(SU_PID=$$ SU_STARTED=$started SU_RF=$rf SU_HOST=$host SU_OUT=$d serveeng "$SRC" '
    nojobs; asked() { cat "$STUB/issues.json"; }; pushdecided() { return 0; }; turnwait() { :; }
    runends() { turns=$((${turns:-0} + 1)); [ "$turns" -ge 1 ]; }
    jq -cn --argjson p "$SU_PID" --arg s "$SU_STARTED" '\''{pid:$p,started:$s,since:"2026-12-21T00:00:01Z"}'\'' > "$SU_RF.base" || exit 1
    cp "$SU_RF.base" "$SU_RF" || exit 1
    ( turns=0; run 1 ) > "$SU_OUT/p.base" 2>&1 || exit 1 # loop: run() drives the turnpickstep() -> refusetell() flow; direct calls cannot show a new marker logs once in a real turn
    jq -c ".go = true" "$SU_RF.base" > "$SU_RF" || exit 1
    ( turns=0; run 1 ) > "$SU_OUT/p.go" 2>&1 || exit 1 # loop: checks that run() does not log the same marker again when it moves to go:true
    jq -cn --argjson p "$SU_PID" --arg s "$SU_STARTED" '\''{pid:$p,started:$s,since:"2026-12-21T00:00:02Z"}'\'' > "$SU_RF" || exit 1
    jq ".mode = \"pause\"" "$SU_HOST" > "$SU_HOST.new" && mv -f "$SU_HOST.new" "$SU_HOST" || exit 1
    ( turns=0; run 1 ) > "$SU_OUT/p.paused" 2>&1 || exit 1 # loop: checks that run() does not log the restart reason during host pause
    jq "del(.mode)" "$SU_HOST" > "$SU_HOST.new" && mv -f "$SU_HOST.new" "$SU_HOST" || exit 1
    ( turns=0; run 1 ) > "$SU_OUT/p.unpaused" 2>&1 || exit 1' 2>&1) || fail "follow-up marker runs failed: $out" # loop: verifies run() logs the second marker once after host pause clears
  # New marker (base then go:true) logs once without clearing restart-told manually.
  cnt=$(grep -cF "$why" "$d/p.base" || :)
  [ "$cnt" = 1 ] || fail "base marker did not log once (got $cnt): $(cat "$d/p.base")"
  # Upgrading the same marker to go:true (applying phase) must not log it a second time.
  cnt=$(grep -cF "$why" "$d/p.go" || :)
  [ "$cnt" = 0 ] || fail "go:true transition of the same marker logged again (got $cnt): $(cat "$d/p.go")"
  # Host pause alongside a new marker writes the pause reason to room.json and must not log the restart reason.
  cnt=$(grep -cF "$why" "$d/p.paused" || :)
  [ "$cnt" = 0 ] || fail "host pause refusal logged the restart-marker reason (got $cnt): $(cat "$d/p.paused")"
  # Clearing host pause with the second marker still standing logs the reason once for that second marker.
  cnt=$(grep -cF "$why" "$d/p.unpaused" || :)
  [ "$cnt" = 1 ] || fail "second marker did not log once after pause cleared (got $cnt): $(cat "$d/p.unpaused")"
  chmod -R u+w "$V" 2>/dev/null || :
}
