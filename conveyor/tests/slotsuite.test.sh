#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: slot_suite() core ordering in lib/slots.sh (Issue 3984 E1).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Issue 3984 (E1). Bug it catches: slot_suite() always pinned to the first <count> usable cores and ignored SLOT_K
# (and SLOT_HOME_K when SLOT_HOME is set), so a parallel single-command suite on slot 3 with suiteAtOnce 2 pinned to
# cores 0,1 while its own core 2 stayed idle. Uses a taskset stub to check exact 16-core, wrap-around, gap and home-slot
# order regardless of the host's core count.
t_slotsuiteorder() {
  setup '[]'
  local log=$T/$CASE/taskset.log
  mkdir -p "$T/$CASE/bin"
  cat > "$T/$CASE/bin/taskset" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$2" >> "$log"
EOF
  chmod +x "$T/$CASE/bin/taskset"
  local c16='0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15'
  fx_in "PATH='$T/$CASE/bin:$PATH'
    SLOT_CPUS='$c16'; SLOT_HOME=''; SLOT_K=3; (slot_suite 2) || exit 1
    SLOT_CPUS='$c16'; SLOT_HOME=''; SLOT_K=16; (slot_suite 2) || exit 1
    SLOT_CPUS='$c16'; SLOT_HOME=''; SLOT_K=3; (slot_suite 1) || exit 1
    SLOT_CPUS='$c16'; SLOT_HOME=9; SLOT_HOME_K=3; SLOT_K=1; (slot_suite 2) || exit 1
    SLOT_CPUS='0 2 5 7'; SLOT_HOME=''; SLOT_K=3; (slot_suite 2) || exit 1
    SLOT_CPUS='$c16'; SLOT_HOME=''; SLOT_K=''; (slot_suite 2) || exit 1"
  [ "$RC" = 0 ] || fail "slot_suite failed (exit $RC): $(cat "$T/$CASE/run.out")"
  local want
  want=$(printf '%s\n' '2,3' '15,0' '2' '2,3' '5,7' '0,1')
  [ "$(cat "$log")" = "$want" ] \
    || fail "slot_suite pinned wrong core lists: got [$(tr '\n' ' ' < "$log")], want [$(tr '\n' ' ' <<<"$want")]"
}

# Issue 3984 (E1). Bug it catches: through the real caller (tests() -> testslot() -> testonce() -> slot_suite()),
# holding slots 1 and 2 makes a parallel single-command test.full run take slot 3 and pin starting at slot 3's core
# rather than cores 0,1.
t_slotsuitecaller() {
  command -v taskset >/dev/null || return 0
  setup '[]'
  local usable=() total pool=$T/$CASE/ownpool f1 f2 wantcores got
  mapfile -t usable < <(slot_cpus)
  total=${#usable[@]}
  [ "$total" -ge 3 ] || return 0
  fx_wt ':' a.test.sh 'exit 0'
  tune '.test.full = "l=$(taskset -cp $$); printf \"%s\\n\" \"${l##*: }\" > \"$STUB/cores\"" | .test.fullPerFile = false'
  mkdir -p "$pool" && : >> "$pool/1" && : >> "$pool/2"
  exec {f1}>>"$pool/1" {f2}>>"$pool/2"
  flock -n "$f1" && flock -n "$f2" || { exec {f1}>&- {f2}>&-; fail "could not lock pool slots 1 and 2"; }
  if [ "$total" -ge 4 ]; then wantcores="${usable[2]},${usable[3]}"; else wantcores="${usable[0]},${usable[2]}"; fi
  fx_in "export CONVEYOR_TEST_POOL='$total:$pool' CONVEYOR_SUITE_MODE=parallel CONVEYOR_SUITE_AT_ONCE=2; unset CONVEYOR_TEST_SLOT; tests '$FXWT' test.full"
  exec {f1}>&- {f2}>&-
  [ "$RC" = 0 ] && [ -s "$STUB/cores" ] \
    || fail "parallel test.full failed (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.test" 2>/dev/null)"
  got=$(cat "$STUB/cores")
  [ "$got" = "$wantcores" ] \
    || fail "parallel test.full on slot 3 pinned to '$got', want '$wantcores' (usable: ${usable[*]})"
}
