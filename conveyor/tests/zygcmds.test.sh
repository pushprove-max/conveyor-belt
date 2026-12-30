#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: ZYG_LOOP coverage for plan, planissues, retry, shut, preset, heals, parts and status
# (tests/zygcall.sh, tests/zygote.sh). Compares stdout, stderr and exit code between loop() on the Zygote and the real
# `bash conveyor.sh`, proves a background plan run outlives its call and is stopped by case_keep() at case end, and runs
# each command once on the real `bash conveyor.sh`. Tests pass with test.shellAccel both true and false.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

# Use the slot's Zygote when test.shellAccel is on; otherwise start a temporary Zygote for this case.
# Sets ZC_SOCK, ZC_PID (empty when reusing the slot's), ZC_SDIR, ZC_TRAP, ZC_OWN, ZC_PY, and ZC_LOG.
zc_start() {
  ZC_SOCK='' ZC_PID='' ZC_SDIR='' ZC_TRAP='' ZC_OWN='' ZC_PY=${ZYG_PY:-$(type -P python3)} ZC_LOG=$T/$CASE/zc.log
  if zyg_ok && [ "$SRC" = "${ZYG_SRC:-}" ]; then
    ZC_SOCK=$CONVEYOR_ZYGOTE
    return 0
  fi
  local d=$T/$CASE rf rc=''
  ZC_SOCK=$d/zc.sock
  # Keep <sock>.stdb within AF_UNIX sun_path limit (103 bytes on macOS, 107 on Linux) under long TMPDIRs.
  if [ "${#ZC_SOCK}" -gt 98 ]; then
    if [ -n "${ZYG_DIR:-}" ] && [ "${#ZYG_DIR}" -le 76 ]; then
      ZC_SDIR=$(mktemp -d "$ZYG_DIR/zc.XXXXXX") || fail "could not make short socket dir"
    else
      ZC_SDIR=$(mktemp -d /tmp/zc.XXXXXX) || fail "could not make short socket dir"
      ZC_TRAP=1
      trap 'zc_stop' EXIT
      trap 'zc_stop; exit 143' TERM INT HUP
    fi
    ZC_SOCK=$ZC_SDIR/zc.sock
  fi
  rm -f "$d/zc.ready" && mkfifo "$d/zc.ready" || fail "could not make ready fifo"
  exec {rf}<> "$d/zc.ready"
  set -m
  (
    exec {rf}<&-
    shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1" || exit 9
      echo "$BASHPID" > "$2.pid"
      exec bash -c '\''. "$0"'\'' "$3" "$2" "$$" "$4" "$5" "$(printf "%4096s" "")"' \
      _ "$SRC/tools/sh-accel/load.sh" "$ZC_SOCK" "$SRC/tests/zygote.sh" "$d/zc.ready" "$SRC"
  ) < /dev/null > "$ZC_LOG" 2>&1 & ZC_PID=$!
  set +m
  read -r -t 60 -u "$rf" rc; exec {rf}<&-
  rm -f "$d/zc.ready"
  [ "$rc" = 0 ] && [ -S "$ZC_SOCK" ] && [ -s "$ZC_SOCK.preload/conveyor.sh" ] \
    || { zc_stop; fail "temporary Zygote did not start (rc=${rc:-}): $(cat "$ZC_LOG")"; }
  ZC_OWN=1
}
zc_load_accel() {
  [ -z "${ZC_OWN:-}" ] || . "$SRC/tools/sh-accel/load.sh" --test-cmds || return 98
}
zc_end() {
  (
    zc_load_accel || exit $?
    CONVEYOR_ZYGOTE=$ZC_SOCK zyg_end
  )
}
zc_stop() {
  [ -z "${ZC_PID:-}" ] || { kill -TERM -- "-$ZC_PID" 2>/dev/null; wait "$ZC_PID" 2>/dev/null || :; ZC_PID=''; }
  [ -z "${ZC_SDIR:-}" ] || { find "$ZC_SDIR" -type d -exec chmod u+w {} + 2>/dev/null || :; rm -rf "$ZC_SDIR"; ZC_SDIR=''; }
  [ -z "${ZC_TRAP:-}" ] || { ZC_TRAP=''; trap - EXIT TERM INT HUP; }
  ZC_OWN=''
}

# Run one command on the real engine and through loop() on the Zygote (with identical stdin and CONVEYOR_NOW) and
# compare stdout, stderr and exit code. Optional <reset> runs before the Zygote call when the command mutates state.
# Verifies loop() actually dispatched the call through zyg_loop -> zygote_call rather than falling back to bash.
zc_cmp() { # <label> <stdin file> <reset cmd> <cmd...>
  local label=$1 stdin_f=$2 reset=$3 d=$T/$CASE/cmp r_rc z_rc
  shift 3
  rm -rf "$d" && mkdir -p "$d" || fail "could not make cmp dir"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards CONVEYOR_NOW=1796083200 \
    bash "$SRC/conveyor.sh" "$@" < "$stdin_f" > "$d/real.out" 2> "$d/real.err"
  r_rc=$?
  [ -z "$reset" ] || eval "$reset" || fail "$label: reset failed"
  (
    zc_load_accel || exit $?
    zygote_call() { [ -z "${ZC_HIT:-}" ] || : > "$ZC_HIT"; builtin zygote_call "$@"; }
    CONVEYOR_ZYGOTE=$ZC_SOCK ZYG_SRC=$SRC ZYG_PY=$ZC_PY CONVEYOR_NOW=1796083200 ZC_HIT=$d/zyg.hit \
      loop "$@"
  ) < "$stdin_f" > "$d/zyg.out" 2> "$d/zyg.err"
  z_rc=$?
  [ -e "$d/zyg.hit" ] || fail "$label: loop() did not dispatch '$1' through zyg_loop/zygote_call"
  [ "$r_rc" = "$z_rc" ] && cmp -s "$d/real.out" "$d/zyg.out" && cmp -s "$d/real.err" "$d/zyg.err" \
    || fail "$label: Zygote differed from real engine (rc real=$r_rc zyg=$z_rc); out real=[$(head -c 200 "$d/real.out")] zyg=[$(head -c 200 "$d/zyg.out")]; err real=[$(head -c 200 "$d/real.err")] zyg=[$(head -c 200 "$d/zyg.err")]"
}

zc_seed_snapgh() {
  mkdir -p "$ST/snapgh" && printf '[]\n' > "$ST/snapgh/issues" || fail "could not write snapgh/issues"
  # stub: snapgh cache marker file (not an executable gh stub)
  printf 'true\n' > "$ST/snapgh/gh" && printf 'true\n' > "$ST/snapgh/ghreach" && : > "$ST/snapgh/ghwhy" || fail "could not write snapgh markers"
}

# Write a minimal valid plan, mockup and issue body for planissues --check comparisons.
zc_plan_fixture() {
  local d=$T/$CASE/pf
  mkdir -p "$d" || fail "could not create plan fixture dir"
  cat > "$d/plan.md" <<'EOF'
# Sample plan

- Draw the start button in the header.
EOF
  cat > "$d/mock.html" <<'EOF'
<button>Start</button>
EOF
  ZC_PLAN=$d/plan.md
  ZC_MOCK=$d/mock.html
  ZC_BODY=$'## Cause\nThe header has no start button.\nBenefit: users can start a run.\nMockup lines: M1-1\n## Controls\n- "Start": starts the run and updates the state.\n## Data\n- start button (M1-M1): written by a.txt:one; read again: page load only\n## What to build\n- Draw the start button in the header.\n## Design\nRender the button in the header with no new stored state.\n## Done when\n- A user clicks "Start" and the run starts.'
}

# Bug caught: a command added to ZYG_LOOP differs in stdout, stderr or exit code from `bash conveyor.sh` (including
# stdin delivery, exit-4 shut responses, and heals.sh declare -F guards being skipped over preloaded functions).
t_zygcmdscmp() {
  shaccel_host || return 0
  local empty=$T/$CASE/empty d_in=$T/$CASE/dec.in bak=$T/$CASE/plans.bak
  pl_bare
  zc_plan_fixture
  : > "$empty"
  printf '%s\n' '{"id":"D1","title":"Choice","options":[{"id":"a","name":"One"}]}' > "$d_in"
  cp -a "$ST/plans" "$bak" || fail "could not back up plans"
  zc_seed_snapgh
  # Verify every added command is listed in ZYG_LOOP.
  local cmd
  for cmd in plan planissues retry shut preset heals parts status; do
    [[ $ZYG_LOOP == *" $cmd "* ]] || fail "$cmd is missing from ZYG_LOOP: [$ZYG_LOOP]"
  done
  zc_start
  # 1. plan (read + stdin write)
  zc_cmp "plan list" "$empty" "" plan list
  zc_cmp "plan artifact stdin" "$d_in" "rm -rf '$ST/plans' && cp -a '$bak' '$ST/plans'" \
    plan artifact "$PFID" decision d1 -
  # 2. planissues (valid check with mockup on stdin + missing control stderr)
  zc_cmp "planissues check stdin" "$ZC_MOCK" "" \
    planissues "$ZC_PLAN" --mockup - --check "Header button" "$ZC_BODY"
  zc_cmp "planissues missing ctl" "$ZC_MOCK" "" \
    planissues "$ZC_PLAN" --mockup - --check "Header button" "${ZC_BODY/- \"Start\": starts the run and updates the state./- \"Other\": no action.}"
  grep -q 'Start' "$T/$CASE/cmp/real.err" \
    || fail "planissues missing ctl did not reach the mockup control check: $(cat "$T/$CASE/cmp/real.err")"
  # 3. parts (self-part refusal)
  zc_cmp "parts self" "$empty" "" parts 1 1
  # 4. retry (missing card / usage)
  zc_cmp "retry missing" "$empty" "" retry 999
  zc_cmp "retry usage" "$empty" "" retry notanissue
  # 5. shut (no card -> exit 4)
  zc_cmp "shut none" "$empty" "" shut 99
  # 6. preset (list + show)
  zc_cmp "preset list" "$empty" "" preset list
  zc_cmp "preset show" "$empty" "" preset show factory-default
  # 7. heals (fix stop refusal + batch count)
  zc_cmp "heals fix stop" "$empty" "" heals fix stop
  zc_cmp "heals batch count" "$empty" "" heals batch engine --count
  # 8. status (JSON output with fixed CONVEYOR_NOW)
  zc_cmp "status json" "$empty" "" status --json
  # Verify preloaded commands/heals.sh still executes top-level assignments of declare -F guarded libs
  # (donewhen.sh DWITEMS, lint.sh LINT_LIMIT, push.sh LANDING) through the real loop() -> zyg_loop() request writer.
  local hout herr=$T/$CASE/heals-probe.err hhit=$T/$CASE/heals-probe.hit
  rm -f "$hhit"
  hout=$(
    (
      zc_load_accel || exit $?
      zygote_call() {
        local pq=$T/$CASE/heals-probe.req lines=() i rc
        mapfile -t lines < "$2"
        [ "${#lines[@]}" -gt 0 ] && [[ ${lines[-1]} == '. '* ]] \
          || { echo "unexpected zyg_loop request tail: ${lines[-1]:-}" >&2; return 96; }
        {
          for ((i = 0; i < ${#lines[@]} - 1; i++)); do printf '%s\n' "${lines[i]}"; done
          printf 'trap '\''printf "DW=%%s LINT=%%s LAND=%%s\\n" "${DWITEMS:+ok}" "${LINT_LIMIT:-}" "${LANDING:-}"'\'' EXIT\n'
          printf '%s\n' "${lines[-1]}"
        } > "$pq" || return 97
        : > "$hhit"
        builtin zygote_call "$1" "$pq" "${@:3}"; rc=$?
        rm -f "$pq"
        return "$rc"
      }
      CONVEYOR_ZYGOTE=$ZC_SOCK ZYG_SRC=$SRC ZYG_PY=$ZC_PY loop heals bad
    ) 2> "$herr"
  )
  [ -e "$hhit" ] || fail "heals probe: loop() did not dispatch heals through zyg_loop/zygote_call"
  [ "$hout" = 'DW=ok LINT=900 LAND=conveyor/landing' ] \
    || fail "preloaded commands/heals.sh skipped top-level assignments of guarded libs: [$hout] (err: $(cat "$herr"))"
  rm -f "$herr" "$hhit"
  zc_stop
}

# Bug caught: a background planrun started by `loop plan start` dies when its Zygote call fork exits, escapes the
# Zygote subreaper (so zyg_end cannot find it), or survives case_keep() at case end (e.g. if case_keep drops zyg_end).
t_zygplanbg() {
  shaccel_host || return 0
  local id pid zpid bg=$T/$CASE/bg sub=zbgkeep kc=$T/$CASE/keep.sh krc=0 outer_pid=$BASHPID
  pl_setup_nohost
  mkfifo "$STUB/pl-gate" || fail "could not make pl-gate fifo"
  # Keep the stub CLI blocked after pl-gate is released so the planrun cannot finish on its own before case_keep() stops it.
  : > "$STUB/pl-hold" || fail "could not create pl-hold"
  zc_start
  read -r zpid < "$ZC_SOCK.pid" || fail "could not read Zygote pid"
  mkdir -p "$T/$CASE/cards" "$bg/$sub" && ln -s "$T/$CASE/cards" "$bg/$sub/cards" || fail "could not prepare keeper dir"
  # Run the inner case through the real case_keep() in its own bash so $$ is the keeper and CASE_REAP=1 leaves
  # zyg_end() as the only path that stops the planrun reparented to the Zygote subreaper.
  {
    echo 'declare -gA ZYG_PF=()'
    echo 'ZYG_PF_SOCK=""'
    declare -f case_keep case_none case_end case_guardoff case_left case_kids case_far below wait_end \
      zyg_end zyg_ok zyg_loop zyg_load_pf zyg_stdb loop pl_rec fail zc_load_accel
    declare -p SRC R ST STUB ZC_SOCK ZC_OWN ZC_PY ZYG_LOOP zpid bg sub outer_pid
    cat <<EOF
T=\$bg
CASE=\$sub
CASE_WORKER=\$outer_pid
CASE_MARK=CONVEYOR_ZBG_MARK=\$outer_pid
CASE_LIMIT=''
CASE_REAP=''
SLOT_NONE_LEFT=ok
ZYG_SRC=\$SRC
ZYG_PY=\$ZC_PY
CONVEYOR_ZYGOTE=\$ZC_SOCK
t_$sub() {
  local id pid ppid g hit=\$bg/plan.hit
  zygote_call() { [ -z "\${ZC_HIT:-}" ] || : > "\$ZC_HIT"; builtin zygote_call "\$@"; }
  id=\$(ZC_HIT=\$hit loop plan start --cli claude --model claude-sonnet-5-5 --effort high - <<< "Hold background run") \\
    || fail "loop plan start failed"
  [ -e "\$hit" ] || fail "loop() did not dispatch plan start through zyg_loop/zygote_call"
  [[ \$id =~ ^[0-9a-f]{12}\$ ]] || fail "plan start returned invalid id: [\$id]"
  # Block on the FIFO barrier until the stub CLI opens pl-gate (proving it reached helpers/plan.sh:72 and the runner outlived the call).
  exec {g}> "\$STUB/pl-gate"
  pid=\$(pl_rec "\$id" .pid)
  [[ \$pid =~ ^[1-9][0-9]*\$ ]] && kill -0 "\$pid" 2>/dev/null \\
    || fail "background planrun (\$pid) did not outlive plan start call"
  ppid=\$(awk '/^PPid:/ { print \$2 }' "/proc/\$pid/status")
  [ "\$ppid" = "\$zpid" ] \\
    || fail "background planrun (\$pid) parent is \$ppid, expected Zygote \$zpid"
  echo "\$id \$pid" > "\$bg/plan.pid"
  # Release pl-gate cleanly so the stub CLI enters pl-hold and waits until case_keep() runs zyg_end().
  echo go >&"\$g"; exec {g}>&-
}
zc_load_accel || exit \$?
[ "\$(type -t subreaper)" = builtin ] && CASE_REAP=1
exec {w}>/dev/null
case_keep
EOF
  } > "$kc" || fail "could not write keeper script"
  bash "$kc" > "$bg/keeper.err" 2>&1 || krc=$?
  [ "$krc" = 0 ] && [ "$(cat "$bg/$sub.rc" 2>/dev/null)" = 0 ] \
    || { zc_end; zc_stop; fail "keeper case failed (krc=$krc rc=$(cat "$bg/$sub.rc" 2>/dev/null)): $(cat "$bg/$sub.out" "$bg/keeper.err" 2>/dev/null)"; }
  read -r id pid < "$bg/plan.pid" 2>/dev/null || { zc_end; zc_stop; fail "keeper case did not record planrun id and pid"; }
  [[ $pid =~ ^[1-9][0-9]*$ ]] || { zc_end; zc_stop; fail "keeper case did not record planrun pid"; }
  ! kill -0 "$pid" 2>/dev/null \
    || { kill -KILL "$pid" 2>/dev/null || :; zc_end; zc_stop; fail "case_keep did not stop background planrun ($pid) at case end"; }
  [[ $(pl_rec "$id" .state) =~ ^(running|stopped)$ ]] \
    || { zc_end; zc_stop; fail "background planrun ($pid) ended on its own instead of being stopped by case_keep: $(pl_rec "$id" .)"; }
  rm -f "$STUB/pl-gate" "$STUB/pl-hold"
  zc_stop
}

# Bug caught: routing commands through ZYG_LOOP leaves a startup regression in real `bash conveyor.sh` unseen.
# Proves each of the eight added commands still starts cleanly through `bash conveyor.sh`.
t_zygcmdsreal() {
  local out rc
  pl_bare
  zc_plan_fixture
  zc_seed_snapgh
  # Each command invokes the real script directly (bypassing loop/ZYG_LOOP).
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" plan list | jq -e '.[0].id == "'"$PFID"'"' >/dev/null \
    || fail "real plan list failed"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" planissues "$ZC_PLAN" --mockup - --check "Header button" "$ZC_BODY" < "$ZC_MOCK" >/dev/null \
    || fail "real planissues --check failed"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" parts 1 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"cannot be a part of itself"* ]] || fail "real parts failed: rc=$rc out=$out"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" retry 999 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "real retry failed: rc=$rc out=$out"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" shut 99 2>&1); rc=$?
  [ "$rc" = 4 ] && [[ $out == *"has no card"* ]] || fail "real shut failed: rc=$rc out=$out"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" preset list | jq -e 'length > 0' >/dev/null \
    || fail "real preset list failed"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" heals fix stop 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"no self-heals fix is running"* ]] || fail "real heals fix stop failed: rc=$rc out=$out"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" status --json | jq -e '.repo != ""' >/dev/null \
    || fail "real status --json failed"
}
