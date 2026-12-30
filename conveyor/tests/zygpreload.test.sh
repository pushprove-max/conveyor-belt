#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: preloading engine library functions once in each test slot's Zygote (tests/zygote.sh, tests/zygcall.sh,
# tests/lib.sh). Tests pass with test.shellAccel both true and false.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/engine.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

# Start a strace-traced Zygote for engine copy <eng>, setting ZP_PID, ZP_SOCK, ZP_SDIR, ZP_TRAP, ZP_TRACE and ZP_LOG.
zp_start_traced() { # <eng>
  local eng=$1 d=$T/$CASE rf rc=''
  ZP_SDIR='' ZP_TRAP='' ZP_SOCK=$d/z.sock ZP_LOG=$d/z.log ZP_TRACE=$d/strace.log
  # Keep <sock>.stdb within AF_UNIX sun_path limit (103 bytes on macOS, 107 on Linux) under long TMPDIRs.
  # Reuse ZYG_DIR (cleaned by the runner's EXIT trap) when it is short enough; otherwise trap to clean /tmp.
  if [ "${#ZP_SOCK}" -gt 98 ]; then
    if [ -n "${ZYG_DIR:-}" ] && [ "${#ZYG_DIR}" -le 76 ]; then
      ZP_SDIR=$(mktemp -d "$ZYG_DIR/zp.XXXXXX") || fail "could not make short socket dir"
    else
      ZP_SDIR=$(mktemp -d /tmp/zp.XXXXXX) || fail "could not make short socket dir"
      ZP_TRAP=1
      trap 'zp_stop_traced' EXIT
      trap 'zp_stop_traced; exit 143' TERM INT HUP
    fi
    ZP_SOCK=$ZP_SDIR/z.sock
  fi
  rm -f "$d/z.ready" && mkfifo "$d/z.ready" || fail "could not make ready fifo"
  exec {rf}<> "$d/z.ready"
  set -m
  (
    exec {rf}<&-
    shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1" || exit 9
      echo "$BASHPID" > "$4.trace.pid"
      exec strace -f -e trace=openat -o "$2" bash -c '\''. "$0"'\'' "$3" "$4" "$$" "$5" "$6" "$(printf "%4096s" "")"' \
      _ "$SRC/tools/sh-accel/load.sh" "$ZP_TRACE" "$SRC/tests/zygote.sh" "$ZP_SOCK" "$d/z.ready" "$eng"
  ) < /dev/null > "$ZP_LOG" 2>&1 & ZP_PID=$!
  set +m
  read -r -t 60 -u "$rf" rc; exec {rf}<&-
  [ "$rc" = 0 ] && [ -s "$ZP_SOCK.preload/fns" ] \
    || { zp_stop_traced; fail "Zygote preload did not start (rc=${rc:-}): $(cat "$ZP_LOG")"; }
}
zp_stop_traced() {
  [ -z "${ZP_PID:-}" ] || { kill -TERM -- "-$ZP_PID" 2>/dev/null; wait "$ZP_PID" 2>/dev/null || :; ZP_PID=''; }
  [ -z "${ZP_SDIR:-}" ] || { rm -rf "$ZP_SDIR"; ZP_SDIR=''; }
  [ -z "${ZP_TRAP:-}" ] || { ZP_TRAP=''; trap - EXIT TERM INT HUP; }
}

# Add a function-only probe library before names in each named command script under <eng>/commands/.
zp_add_probe() { # <eng> <cmd script>...
  local eng=$1 cmd
  shift
  printf 'fnonly_probe() { echo ok-probe; }\n' > "$eng/lib/fnonlyprobe.sh"
  for cmd in "$@"; do
    awk 'BEGIN{a=0} /^names \|\| exit 1$/ && !a { print ". \"$HERE/lib/fnonlyprobe.sh\" || exit 1"; a=1 } { print }' \
      "$eng/commands/$cmd" > "$eng/commands/$cmd.new" && mv "$eng/commands/$cmd.new" "$eng/commands/$cmd" \
      || fail "could not add probe library to $cmd"
  done
}

# Bug caught: a slot Zygote re-reads an unchanged function-only library on each fx_in call instead of loading its
# function definitions once before zygote_serve, or fx_in bypasses zyg_fx/preload.
t_zygpreloadonce() {
  shaccel_host && command -v strace >/dev/null || return 0
  local eng=$T/$CASE/eng opens o1 o2
  copy_engine "$eng" || fail "could not copy engine"
  zp_add_probe "$eng" run.sh
  setup '[]'
  zp_start_traced "$eng"
  # Run both calls through the real fx_in dispatch in a subshell with sh-accel loaded (works when test.shellAccel is
  # false too) and a sentinel fx_load() so any fallback to a full load fails immediately.
  o1=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
    CONVEYOR_ZYGOTE=$ZP_SOCK ZYG_SRC=$eng SRC=$eng ZYG_PY=${ZYG_PY:-$(type -P python3)}
    fx_in 'fnonly_probe'
    echo "RC=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  o2=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
    CONVEYOR_ZYGOTE=$ZP_SOCK ZYG_SRC=$eng SRC=$eng ZYG_PY=${ZYG_PY:-$(type -P python3)}
    fx_in 'fnonly_probe'
    echo "RC=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  zp_stop_traced
  [ "$o1" = 'RC=0 ok-probe' ] && [ "$o2" = 'RC=0 ok-probe' ] \
    || fail "two fx_in calls did not both print ok-probe: o1=[$o1] o2=[$o2] (log: $(cat "$ZP_LOG"))"
  # Count successful openat calls for fnonlyprobe.sh, claimflag.sh, and the original eng/lib/cardland.sh across startup and two fx_in forks.
  opens=$(grep -c 'fnonlyprobe\.sh", O_RDONLY' "$ZP_TRACE" | tr -d ' ')
  [ "$opens" = 1 ] || fail "fnonlyprobe.sh was opened $opens times across startup and two fx_in calls, expected 1: $(grep 'fnonlyprobe\.sh' "$ZP_TRACE")"
  opens=$(grep -c 'claimflag\.sh", O_RDONLY' "$ZP_TRACE" | tr -d ' ')
  [ "$opens" = 1 ] || fail "claimflag.sh was opened $opens times across startup and two fx_in calls, expected 1: $(grep 'claimflag\.sh' "$ZP_TRACE")"
  opens=$(grep -cF "$eng/lib/cardland.sh\", O_RDONLY" "$ZP_TRACE" | tr -d ' ')
  [ "$opens" = 1 ] || fail "original eng/lib/cardland.sh was opened $opens times across startup and two fx_in calls, expected 1: $(grep 'cardland\.sh' "$ZP_TRACE")"
}

# Bug caught: an accelerated `loop` call discards preloaded functions and reloads unchanged function-only libraries
# (including nested sources like cardland.sh -> claimflag.sh) instead of reusing the slot Zygote's preload, or drops
# exported case functions when building the preload request so child shells cannot run them (`declare -fx <args>`
# mutates the caller shell and prints nothing).
t_zygpreloadloop() {
  shaccel_host && command -v strace >/dev/null || return 0
  local eng=$T/$CASE/eng opens c1 c2 r_out r_rc e_out e_rc
  copy_engine "$eng" || fail "could not copy engine"
  ln -s "$SRC/../.claude" "$T/$CASE/.claude" || fail "could not link .claude"
  zp_add_probe "$eng" run.sh cards.sh
  printf '\n[ -z "${ZP_EXP_CHECK:-}" ] || bash -c "zp_exp_probe" || exit 97\n' >> "$eng/commands/state-dir.sh"
  setup '[]'
  zp_start_traced "$eng"
  [ -f "$ZP_SOCK.preload/conveyor.sh" ] || { zp_stop_traced; fail "preload did not generate conveyor.sh"; }
  c1=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    CONVEYOR_ZYGOTE=$ZP_SOCK ZYG_SRC=$eng SRC=$eng ZYG_PY=${ZYG_PY:-$(type -P python3)}
    loop cards 2>&1
  ) || { zp_stop_traced; fail "first loop cards failed: $c1 (log: $(cat "$ZP_LOG"))"; }
  c2=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    CONVEYOR_ZYGOTE=$ZP_SOCK ZYG_SRC=$eng SRC=$eng ZYG_PY=${ZYG_PY:-$(type -P python3)}
    loop cards 2>&1
  ) || { zp_stop_traced; fail "second loop cards failed: $c2 (log: $(cat "$ZP_LOG"))"; }
  e_out=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    zp_exp_probe() { echo exp-ok; }
    export -f zp_exp_probe
    CONVEYOR_ZYGOTE=$ZP_SOCK ZYG_SRC=$eng SRC=$eng ZYG_PY=${ZYG_PY:-$(type -P python3)}
    ZP_EXP_CHECK=1 loop state-dir 2>&1
  ); e_rc=$?
  r_out=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    CONVEYOR_ZYGOTE=$ZP_SOCK ZYG_SRC=$eng SRC=$eng ZYG_PY=${ZYG_PY:-$(type -P python3)}
    # loop: verifies accelerated loop run skips nested preloaded function-only libraries (exits 2 after sourcing run.sh)
    loop run --only bad 2>&1
  ); r_rc=$?
  zp_stop_traced
  [[ $c1 != *"state.py:"* && $c1 != *"dashboard_limit_pricing.py"* && $c2 != *"state.py:"* && $c2 != *"dashboard_limit_pricing.py"* ]] \
    || fail "loop cards hit missing pricing file or state.py error: c1=[$c1] c2=[$c2]"
  [ "$e_rc" = 0 ] && [[ $e_out == *exp-ok* ]] \
    || fail "exported function zp_exp_probe was missing in child shell of preloaded loop: rc=$e_rc out=[$e_out]"
  [ "$r_rc" = 2 ] && [[ $r_out == *"usage: conveyor.sh run"* ]] \
    || fail "loop run --only bad did not reach run.sh usage check: rc=$r_rc out=[$r_out]"
  opens=$(grep -c 'fnonlyprobe\.sh", O_RDONLY' "$ZP_TRACE" | tr -d ' ')
  [ "$opens" = 1 ] || fail "fnonlyprobe.sh was opened $opens times across startup and loop calls, expected 1: $(grep 'fnonlyprobe\.sh' "$ZP_TRACE")"
  opens=$(grep -c 'claimflag\.sh", O_RDONLY' "$ZP_TRACE" | tr -d ' ')
  [ "$opens" = 1 ] || fail "claimflag.sh was opened $opens times across startup and loop calls, expected 1: $(grep 'claimflag\.sh' "$ZP_TRACE")"
  opens=$(grep -cF "$eng/lib/cardland.sh\", O_RDONLY" "$ZP_TRACE" | tr -d ' ')
  [ "$opens" = 1 ] || fail "original eng/lib/cardland.sh was opened $opens times across startup and loop calls, expected 1: $(grep 'cardland\.sh' "$ZP_TRACE")"
}

# Bug caught: preloading paths.sh, records.sh, control.sh or prompts.sh leaks stale state paths or pack values from
# the Zygote startup or the previous case into the next case in the same slot, or fx_in falls back to a full load.
t_zygpreloadiso() {
  local m1=$T/$CASE/m1 m2=$T/$CASE/m2 c1=$T/$CASE/cfg1 c2=$T/$CASE/cfg2 h1=$T/$CASE/h1 h2=$T/$CASE/h2 o1 o2
  mkdir -p "$m1/.conveyor" "$m2/.conveyor" "$c1" "$c2" "$h1" "$h2" || fail "could not create fixture dirs"
  git init -q "$m1" && git init -q "$m2" || fail "could not init repos"
  # Copy valid baseline packs via setup() shape so packok() passes, then set distinct remote/branch/owner values.
  setup '[]'
  jq '.remote="org/one" | .defaultBranch="main" | .owner.name="alice"' "$R/.conveyor/project.json" > "$m1/.conveyor/project.json"
  jq '.remote="org/two" | .defaultBranch="trunk" | .owner.name="bob"' "$R/.conveyor/project.json" > "$m2/.conveyor/project.json"
  # When accelerated, run with a sentinel fx_load() so falling back to a full load fails this test.
  if [ -n "${ZYG_ON:-}" ]; then
    zyg_ok && [ -s "$CONVEYOR_ZYGOTE.preload/fns" ] || fail "slot Zygote preload is unavailable in accelerated mode"
    o1=$(fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
      R=$m1 HOME=$h1 XDG_CONFIG_HOME=$c1 fx_in 'printf "ST=%s\nSTATE=%s\nOWNER=%s\nREMOTE=%s\nBRANCH=%s\n" "$ST" "$STATE" "$OWNER" "$REMOTE" "$BRANCH"'
      [ "$RC" = 0 ] && cat "$T/$CASE/run.out") || fail "first case failed: $(cat "$T/$CASE/run.out")"
    o2=$(fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
      R=$m2 HOME=$h2 XDG_CONFIG_HOME=$c2 fx_in 'printf "ST=%s\nSTATE=%s\nOWNER=%s\nREMOTE=%s\nBRANCH=%s\n" "$ST" "$STATE" "$OWNER" "$REMOTE" "$BRANCH"'
      [ "$RC" = 0 ] && cat "$T/$CASE/run.out") || fail "second case failed: $(cat "$T/$CASE/run.out")"
  else
    R=$m1 HOME=$h1 XDG_CONFIG_HOME=$c1 fx_in 'printf "ST=%s\nSTATE=%s\nOWNER=%s\nREMOTE=%s\nBRANCH=%s\n" "$ST" "$STATE" "$OWNER" "$REMOTE" "$BRANCH"'
    [ "$RC" = 0 ] || fail "first case failed: $(cat "$T/$CASE/run.out")"
    o1=$(cat "$T/$CASE/run.out")
    R=$m2 HOME=$h2 XDG_CONFIG_HOME=$c2 fx_in 'printf "ST=%s\nSTATE=%s\nOWNER=%s\nREMOTE=%s\nBRANCH=%s\n" "$ST" "$STATE" "$OWNER" "$REMOTE" "$BRANCH"'
    [ "$RC" = 0 ] || fail "second case failed: $(cat "$T/$CASE/run.out")"
    o2=$(cat "$T/$CASE/run.out")
  fi
  [ "$o1" = "$(printf 'ST=%s/conveyor/state\nSTATE=%s/conveyor/state/cards.jsonl\nOWNER=alice\nREMOTE=org/one\nBRANCH=main' "$m1" "$m1")" ] \
    || fail "first checkout got wrong paths or pack values: $o1"
  [ "$o2" = "$(printf 'ST=%s/conveyor/state\nSTATE=%s/conveyor/state/cards.jsonl\nOWNER=bob\nREMOTE=org/two\nBRANCH=trunk' "$m2" "$m2")" ] \
    || fail "second checkout got wrong paths or pack values: $o2"
}

# Bug caught: a case that copies the engine and changes a function gets the Zygote's preloaded function from $SRC
# instead of loading the copied engine in full.
t_zygpreloadcopy() {
  local eng=$T/$CASE/eng
  setup '[]'
  copy_engine "$eng" || fail "could not copy engine"
  printf 'claimflag() { echo changed-copy; }\n' > "$eng/lib/claimflag.sh"
  SRC=$eng fx_in 'claimflag'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = changed-copy ] \
    || fail "copied engine did not run its changed claimflag(): rc=$RC out=$(cat "$T/$CASE/run.out")"
}

# Bug caught: zyg_fx lets a colliding case function overwrite a preloaded engine function, hides a missing claimflag()
# behind a loose exit check, or falls back to a full load in accelerated mode.
t_zygpreloadwin() {
  local out
  setup '[]'
  # Define a real engine function (claimflag from lib/claimflag.sh) in this case shell, plus a non-engine helper.
  claimflag() { echo from-case; return 42; }
  zyg_case_helper() { echo case-helper; }
  # Engine claimflag() prints nothing and returns 1 when $wt.claim is missing (a missing command gives 127).
  if [ -n "${ZYG_ON:-}" ]; then
    zyg_ok && [ -s "$CONVEYOR_ZYGOTE.preload/fns" ] || fail "slot Zygote preload is unavailable in accelerated mode"
    out=$(fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
      fx_in 'wt=/nonexistent c=c1 claimflag test away; echo "rc=$?"'
      [ "$RC" = 0 ] && cat "$T/$CASE/run.out") || fail "fx_in failed with colliding claimflag: $(cat "$T/$CASE/run.out")"
  else
    fx_in 'wt=/nonexistent c=c1 claimflag test away; echo "rc=$?"'
    [ "$RC" = 0 ] || fail "fx_in failed with colliding claimflag: $(cat "$T/$CASE/run.out")"
    out=$(cat "$T/$CASE/run.out")
  fi
  [ "$out" = 'rc=1' ] \
    || fail "case claimflag() overrode or hid engine claimflag() (expected rc=1): out=$out"
  # Non-engine case helper must still reach the fork.
  fx_in 'zyg_case_helper'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = case-helper ] \
    || fail "non-engine case helper did not run: rc=$RC out=$(cat "$T/$CASE/run.out")"
  # Inline override inside fx_in runs after loading, so it must still win.
  fx_in 'claimflag() { echo inline-override; }; claimflag'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = inline-override ] \
    || fail "inline override inside fx_in did not win: rc=$RC out=$(cat "$T/$CASE/run.out")"
}
