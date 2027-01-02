#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: project command priority and slot_suite() core ordering in lib/slots.sh (Issue 3984 E1).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A building file queued first must give back the next slot to a landing file, and both must yield to a push.
# Hold each waiter at its first blocking wait so the lower rank gets a chance to steal the free slot first.
slot_order() {
  local SLOT_DIR=$T/$CASE/pool-$1 SLOT_N=1 SLOT_HOME='' SLOT_CAP='' SLOT_STOP='' CONVEYOR_TEST_LANDING=''
  local held role pid order='' expected=$1
  local -A workers=()
  mkdir -p "$SLOT_DIR" && exec {held}>"$SLOT_DIR/1" && flock "$held" || fail "cannot hold the pool"
  for role in build land ${2:-}; do
    ev_open "$role" || fail "cannot open $role barrier"
    (
      exec {held}>&-
      # Block before flock, after the real slot_try found a full pool.
      eval "$(declare -f slot_wait | sed '1s/slot_wait/real_wait/')"
      slot_wait() {
        ev_signal queued && ev_wait "$role" 10 || exit 1
        real_wait "$@"
      }
      case $role in
        push) slot_first ;;
        land) CONVEYOR_TEST_LANDING=1 slot_take ;;
        build) slot_take ;;
      esac || exit 1
      echo "$role" >> "$SLOT_DIR/order"
      slot_free
      ev_signal queued
    ) &
    workers[$role]=$!
    ev_wait queued 10 || fail "$role did not wait for a slot"
  done
  if [ "$expected" = build ]; then
    pid=${workers[land]}
    slot_held "$SLOT_DIR/first/land/$pid" || fail "landing worker has no live claim"
    kill -KILL "$pid" || fail "cannot kill the landing worker"
    wait "$pid" 2>/dev/null || [ "$?" = 137 ] || fail "landing worker did not die by signal"
    unset 'workers[land]'
  fi
  exec {held}>&-
  local round
  for round in 1 2 3; do
    for role in build land push; do
      [ -n "${workers[$role]:-}" ] || continue
      ev_signal "$role" && ev_wait queued 10 || fail "$role did not take or yield the slot"
      [ -s "$SLOT_DIR/order" ] || continue
      order=$(paste -sd, "$SLOT_DIR/order")
      [[ ,$expected, == ,"$order",* ]] || fail "slot order $order, expected $expected"
      [ "${order##*,}" != "$role" ] || { wait "${workers[$role]}" || fail "$role failed"; unset 'workers[$role]'; }
    done
  done
  [ "$order" = "$expected" ] || fail "slot order $order, expected $expected"
}
t_slotlanding() {
  slot_order land,build
  slot_order push,land,build push
}

# A killed landing worker must not reserve a slot forever.
t_slotlanddead() {
  slot_order build
}

slot_steps() {
  ckpt ready_to_land
  tune '.lint = {commands: [{files: ["*"], run: "true"}]}'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '
    export CONVEYOR_TEST_POOL=1:$STUB/pool CONVEYOR_TEST_LANDING=""
    cardtree() { go=""; }; splitcheck() { return 0; }; modelpick() { :; }
    cardsubject() { echo subject; }
    '"$1"'
    listcmd() { LISTCMD="echo \${CONVEYOR_TEST_LANDING+set} > $STUB/rank" LISTNONE=""; }
    eval "$(declare -f slot_try | sed "1s/slot_try/real_try/")"
    slot_try() {
      if slot_held "$SLOT_DIR/first/land/$BASHPID"; then echo "${FUNCNAME[1]}" >> "$STUB/claims"; fi
      real_try
    }
    card c7 7'
  [ "$RC" = 0 ] && grep -qx lintslottake "$STUB/claims" && grep -qx testslot "$STUB/claims" && grep -qx "" "$STUB/rank" \
    || fail "missing landing claim or rank leaked to worker: $(cat "$STUB/claims" "$STUB/rank" "$T/$CASE/run.out" "$FXWT.test" 2>&1)"
}

# Coverage used to keep the only slot and the card's ask after the command finished.
t_slotbeforecoverage() {
  setup '[]'
  fx_wt ':' a.test.sh 'exit 0'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '
    export CONVEYOR_TEST_POOL=1:$STUB/pool
    unset CONVEYOR_TEST_SLOT
    listcmd() { LISTCMD=true LISTNONE=""; }
    uncovered() {
      [ "$(slot_used)" = 0 ] && [ ! -e "$SLOT_ASKF" ] && touch "$STUB/released"
    }
    tests "$FXWT"'
  [ "$RC" = 0 ] && [ -e "$STUB/released" ] \
    || fail "slot or ask held at coverage: $(cat "$T/$CASE/run.out" "$FXWT.test" 2>&1)"
}

# The card's landing lint and Test step must each hold a claim when they ask for a slot.
t_slotlandsteps() {
  slot_steps '
    cardopen() { issue="{}" sprompt=prompt go=""; }; cardbuild() { go=""; }
    cardreview() { go=""; }; cardfix() { go=""; }; cardready() { go=""; }
    cardlanding() { away=""; cardtest; go=end; }
    testskip() { return 1; }; mainredhold() { return 9; }'
}

# A kept merge lost priority both in cardbuild's proof run and at the review lint gate.
t_slotlandmerge() {
  # shellcheck disable=SC2016 # expanded in fx_in
  slot_steps '
    cardopen() {
      issue="{\"labels\":[{\"name\":\"$TYPE\"}]}" sprompt=prompt mode=merge rland=owner-land go=""
    }
    speedfile() { echo a.txt; }
    fixproof() { tests "$2"; }
    growbeside() { return 0; }; reusable() { return 1; }
    # Clearing mode after a repair used to drop the kept merge rank on pass two.
    prereview() {
      [ "$CONVEYOR_TEST_LANDING" = 1 ] || exit 6
      if [ "$pass" = 1 ]; then mode=""; go=next; else go=end; fi
    }'
}

# A runner already at 10 would hide a missing or misplaced nice. Use real priorities when starting at 0.
priority_setup() {
  setup '[]'
  local base pid=$BASHPID
  base=$(ps -o nice= -p "$pid") || fail "cannot read the starting priority"
  [[ $base =~ ^[[:space:]]*-?[0-9]+[[:space:]]*$ ]] || fail "invalid starting priority: $base"
  (( base != 0 )) || return 0
  printf '#!/usr/bin/env bash\nif [[ $1 == -o && $2 == nice= ]]; then echo "${TEST_NICE:-0}"; else exec %q "$@"; fi\n' "$(type -P ps)" > "$STUB/ps"
  cat > "$STUB/nice" <<'EOF'
#!/usr/bin/env bash
[[ $1 == -n && $2 == 10 ]] || exit 1
export TEST_NICE=$((${TEST_NICE:-0} + 10))
shift 2
exec "$@"
EOF
  chmod +x "$STUB/ps" "$STUB/nice" || fail "cannot install priority stubs"
  hash -r
}

# A busy machine let project commands compete with the loop. A nested run must not add 10 twice.
t_projectpriority() {
  priority_setup
  local probe step got
  probe='ps -o nice= -p "$$"; bash -c '\''ps -o nice= -p "$$"'\'''
  tune '.test.checkCommand = "bash probe.sh > ../checks" | .test.fileCommand = "bash"'
  fx_wt : probe.sh "$probe"
  fx_in '
    w=$FXWT
    testonce "$w" ". ./probe.sh" && mv "$w.test" "$w.first" &&
    cleanrun "$w" ". ./probe.sh" && mv "$w.test" "$w.clean" &&
    lintcall "$w" "" ". ./probe.sh" "$w.lint" &&
    treecheck "$w" &&
    pushfile "$w" probe.sh &&
    (
      pid=$BASHPID
      if [ -x "$STUB/nice" ]; then export TEST_NICE=10
      else renice 10 -p "$pid" || exit 1; fi
      testonce "$w" ". ./probe.sh"
    ) &&
    nice() { return 1; } &&
    lintcall "$w" "" ". ./probe.sh" "$w.fallback"'
  [ "$RC" = 0 ] || fail "priority run failed: $(cat "$T/$CASE/run.out" "$FXWT.test" "$FXWT.log" 2>&1)"
  for step in "$FXWT.first" "$FXWT.clean" "$FXWT.test" "$FXWT.lint" "${FXWT%/*}/checks"; do
    got=$(tr -d ' ' < "$step")
    [ "$got" = $'10\n10' ] || fail "$step: command and child expected 10, got $got"
  done
  [ "$(tail -2 "$FXWT.log" | tr -d ' ')" = $'0\n0' ] || fail "push lost priority: $(cat "$FXWT.log")"
  [ "$(tr -d ' ' < "$FXWT.fallback")" = $'0\n0' ] || fail "lint lost priority when nice failed"
}

# A priority change to the loop itself would also slow the builder.
t_buildpriority() {
  priority_setup
  fx_wt : b.txt one
  echo 'ps -o nice= -p "$$" > "$STUB/priority"' > "$STUB/build"
  fx_in 'echo "{}" > "$FXWT.settings"; session1 "$FXWT" brief build builder'
  [ "$RC" = 0 ] && [ "$(tr -d ' ' < "$STUB/priority")" = 0 ] || fail "build expected priority 0: $(cat "$T/$CASE/run.out" "$STUB/priority" 2>&1)"
}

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
  local -a SLOT_CORES SLOT_KEPT
  slot_cpuset
  usable=("${SLOT_CORES[@]}")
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

# Issue 3988. Bug it catches: testsuitecores() returned early for alone, so a rerun of a single-command test.full
# (test.fullPerFile not true) in parallel mode ran on 1 core with thread caps instead of the first pass's core count;
# refusing every fail line with a case also pinned a one-command suite's rerun to 1 core when its output named the
# failing case under test.full (E3). Two reruns stay on 1 core: a single case with test.fullPerFile false (E4)
# and a per-file suite's whole-file rerun with test.fullPerFile true.
t_slotsuitererun() {
  command -v taskset >/dev/null || return 0
  setup '[]'
  local usable=() total pool=$T/$CASE/ownpool first rerun named single perfile
  local probe='#!/usr/bin/env bash
l=$(taskset -cp "$$"); l=${l##*: }; n=0; IFS=, read -ra r <<<"$l"
for x in "${r[@]}"; do for ((i = 10#${x%-*}; i <= 10#${x#*-}; i++)); do n=$((n + 1)); done; done
printf "count=%d GOMAXPROCS=%s\n" "$n" "${GOMAXPROCS-unset}" > "$STUB/cores"'
  local -a SLOT_CORES SLOT_KEPT
  slot_cpuset
  usable=("${SLOT_CORES[@]}")
  total=${#usable[@]}
  [ "$total" -ge 2 ] || return 0
  fx_wt ':' a.test.sh 'exit 0' full.sh "$probe"
  git -C "$R" update-index --chmod=+x full.sh && git -C "$R" commit -qm 'exec' \
    && git -C "$FXWT" reset -q --hard "$(git -C "$R" rev-parse HEAD)" || fail "could not mark full.sh executable"
  tune '.test.full = "./full.sh" | .test.fullPerFile = false'
  local env='export CONVEYOR_TEST_POOL="'"$total:$pool"'" CONVEYOR_SUITE_MODE=parallel CONVEYOR_SUITE_AT_ONCE=2; unset CONVEYOR_TEST_SLOT GOMAXPROCS RAYON_NUM_THREADS OMP_NUM_THREADS OPENBLAS_NUM_THREADS UV_THREADPOOL_SIZE CONVEYOR_WORKER_THREADS'

  # 1. Single-command test.full: first pass and rerun (non-file label) both get 2 cores with no thread cap.
  rm -f "$STUB/cores"
  fx_in "$env; tests '$FXWT' test.full"
  [ "$RC" = 0 ] && [ -s "$STUB/cores" ] \
    || fail "single-command first pass failed (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.test" 2>/dev/null)"
  first=$(cat "$STUB/cores")
  [ "$first" = 'count=2 GOMAXPROCS=unset' ] \
    || fail "single-command first pass got '$first', want 'count=2 GOMAXPROCS=unset'"

  rm -f "$STUB/cores"
  fx_in "$env; fullalone '$FXWT' '{\"files\":[{\"file\":\"full-checks\",\"cases\":[]}]}' '{\"file\":\"full-checks\",\"case\":null}'"
  [ "$RC" = 0 ] && [ -s "$STUB/cores" ] \
    || fail "single-command rerun failed (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.test" 2>/dev/null)"
  rerun=$(cat "$STUB/cores")
  [ "$rerun" = "$first" ] \
    || fail "single-command rerun got '$rerun', want same as first pass '$first'"

  # 2. Single-command test.full with a failing case named under test.full (E3): rerun still gets 2 cores.
  rm -f "$STUB/cores"
  fx_in "$env; fullalone '$FXWT' '{\"files\":[{\"file\":\"./full.sh\",\"cases\":[{\"name\":\"loads\"}]}]}' '{\"file\":\"./full.sh\",\"case\":\"loads\"}'"
  [ "$RC" = 0 ] && [ -s "$STUB/cores" ] \
    || fail "single-command named-case rerun failed (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.test" 2>/dev/null)"
  named=$(cat "$STUB/cores")
  [ "$named" = "$first" ] \
    || fail "single-command named-case rerun got '$named', want same as first pass '$first'"

  # 3. Single-case rerun of a worktree file with test.fullPerFile false (E4): stays on 1 core with thread cap.
  rm -f "$STUB/cores"
  fx_in "$env; fullalone '$FXWT' '{\"files\":[{\"file\":\"a.test.sh\",\"cases\":[{\"name\":\"flips\"}]}]}' '{\"file\":\"a.test.sh\",\"case\":\"flips\"}'"
  [ "$RC" = 0 ] && [ -s "$STUB/cores" ] \
    || fail "single-case rerun (fullPerFile false) failed (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.test" 2>/dev/null)"
  single=$(cat "$STUB/cores")
  [ "$single" = 'count=1 GOMAXPROCS=1' ] \
    || fail "single-case rerun (fullPerFile false) got '$single', want 'count=1 GOMAXPROCS=1'"

  # 4. Per-file test.full (test.fullPerFile true): rerun stays on 1 core with thread cap.
  tune '.test.fullPerFile = true'
  rm -f "$STUB/cores"
  fx_in "$env; fullalone '$FXWT' '{\"files\":[{\"file\":\"a.test.sh\",\"cases\":[]}],\"passed\":[\"b.test.sh\"]}' '{\"file\":\"a.test.sh\",\"case\":null}'"
  [ "$RC" = 0 ] && [ -s "$STUB/cores" ] \
    || fail "per-file rerun failed (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.test" 2>/dev/null)"
  perfile=$(cat "$STUB/cores")
  [ "$perfile" = 'count=1 GOMAXPROCS=1' ] \
    || fail "per-file rerun got '$perfile', want 'count=1 GOMAXPROCS=1'"
}
