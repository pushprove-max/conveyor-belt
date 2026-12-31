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
  [ -z "${ZP_SDIR:-}" ] || { find "$ZP_SDIR" -type d -exec chmod u+w {} + 2>/dev/null || :; rm -rf "$ZP_SDIR"; ZP_SDIR=''; }
  [ -z "${ZP_TRAP:-}" ] || { ZP_TRAP=''; trap - EXIT TERM INT HUP; }
}

# Start a Zygote for <eng> with shared preload dir <pd>, socket base <name> and optional PATH override.
# Sets ZP_LAST_PID, ZP_LAST_SOCK, ZP_LAST_READY, ZP_LAST_LOG, ZP_LAST_SDIR (empty when under $T/$CASE).
zp_start_shared_bg() { # <eng> <name> <pd> [path]
  local eng=$1 name=$2 pd=$3 path_ovr=${4:-$PATH} d=$T/$CASE
  ZP_LAST_SDIR='' ZP_LAST_SOCK=$d/$name.sock ZP_LAST_READY=$d/$name.ready ZP_LAST_LOG=$d/$name.log
  if [ "${#ZP_LAST_SOCK}" -gt 98 ]; then
    if [ -n "${ZYG_DIR:-}" ] && [ "${#ZYG_DIR}" -le 76 ]; then
      ZP_LAST_SDIR=$(mktemp -d "$ZYG_DIR/zp.XXXXXX") || fail "could not make short socket dir"
    else
      ZP_LAST_SDIR=$(mktemp -d /tmp/zp.XXXXXX) || fail "could not make short socket dir"
    fi
    ZP_LAST_SOCK=$ZP_LAST_SDIR/$name.sock
  fi
  rm -f "$ZP_LAST_READY" && mkfifo "$ZP_LAST_READY" || fail "could not make ready fifo $name"
  set -m
  (
    PATH=$path_ovr shaccel_env XDG_CACHE_HOME=$T/shaccel-cache ZYG_PRELOAD_DIR=$pd \
      bash -c '. "$1" || exit 9
        echo "$BASHPID" > "$3.pid"
        exec bash -c '\''. "$0"'\'' "$2" "$3" "$$" "$4" "$5" "$(printf "%4096s" "")"' \
      _ "$SRC/tools/sh-accel/load.sh" "$SRC/tests/zygote.sh" "$ZP_LAST_SOCK" "$ZP_LAST_READY" "$eng"
  ) < /dev/null > "$ZP_LAST_LOG" 2>&1 & ZP_LAST_PID=$!
  set +m
}
zp_wait_ready() { # <ready fifo> <log>
  local rf rc=''
  exec {rf}<> "$1"
  read -r -t 60 -u "$rf" rc; exec {rf}<&-
  rm -f "$1"
  [ "$rc" = 0 ] || fail "shared Zygote did not start (rc=${rc:-}): $(cat "$2")"
}
zp_stop_shared() { # <pids...> -- <sdirs...>
  local arg mode=pid
  for arg in "$@"; do
    [ "$arg" != -- ] || { mode=dir; continue; }
    [ -n "$arg" ] || continue
    if [ "$mode" = pid ]; then
      kill -TERM -- "-$arg" 2>/dev/null || :
      wait "$arg" 2>/dev/null || :
    else
      find "$arg" -type d -exec chmod u+w {} + 2>/dev/null || :
      rm -rf "$arg"
    fi
  done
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
  local eng=$T/$CASE/eng opens c1 c2 r_out r_rc e_out e_rc _zcmd _zscr
  copy_engine "$eng" || fail "could not copy engine"
  # Remap status to a script absent from main's hardcoded loop_cmds list so the check fails without the fix.
  cp "$eng/commands/status.sh" "$eng/commands/status-alt.sh" || fail "could not copy status.sh"
  sed 's/^cmd status status\.sh /cmd status status-alt.sh /' "$eng/conveyor.sh" > "$eng/conveyor.sh.new" \
    && mv "$eng/conveyor.sh.new" "$eng/conveyor.sh" || fail "could not remap status in conveyor.sh"
  ln -s "$SRC/../.claude" "$T/$CASE/.claude" || fail "could not link .claude"
  zp_add_probe "$eng" run.sh cards.sh
  printf '\n[ -z "${ZP_EXP_CHECK:-}" ] || bash -c "zp_exp_probe" || exit 97\n' >> "$eng/commands/state-dir.sh"
  setup '[]'
  zp_start_traced "$eng"
  [ -f "$ZP_SOCK.preload/conveyor.sh" ] || { zp_stop_traced; fail "preload did not generate conveyor.sh"; }
  # Bug caught (self-heals hbcca816b88f9): preload generator hardcoded loop_cmds instead of reading ZYG_LOOP and conveyor.sh.
  for _zcmd in $ZYG_LOOP; do
    _zscr=$(awk -v c="$_zcmd" '$1 == "cmd" && $2 == c { print $3; exit }' "$eng/conveyor.sh")
    [ -n "$_zscr" ] && [ -f "$ZP_SOCK.preload/commands/$_zscr" ] && [ ! -L "$ZP_SOCK.preload/commands/$_zscr" ] \
      || { zp_stop_traced; fail "preload did not rewrite ZYG_LOOP script $_zcmd -> $_zscr"; }
  done
  [ -L "$ZP_SOCK.preload/commands/status.sh" ] \
    || { zp_stop_traced; fail "preload rewrote unmapped status.sh instead of deriving loop_cmds from conveyor.sh"; }
  [ -f "$ZP_SOCK.preload/commands/snapshot-inputs.sh" ] && [ ! -L "$ZP_SOCK.preload/commands/snapshot-inputs.sh" ] \
    || { zp_stop_traced; fail "preload did not rewrite snapshot-inputs.sh"; }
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

# Bug caught (hc67ef441b009): under a long TMPDIR (> 88-byte T), zygcall.sh put ZYG_DIR in /tmp/zyg.XXXXXX and
# zygote.sh wrote the slot's preload directory there, outside the TMPDIR test-share.sh measures, and SIGKILL of the
# runner (fileeach.sh:168 --kill-after) bypassed lib.sh's EXIT trap and left /tmp/zyg.XXXXXX and its preload dir behind.
t_zygpreloadtmpdir() {
  # Skip unless this Linux+gcc host has test.shellAccel enabled in the pack (zygcall.sh:12).
  shaccel_host && [ -f "$SRC/../.conveyor/project.json" ] \
    && [ "$(bash "$SRC/lib/pack.sh" get test.shellAccel "$SRC/../.conveyor/project.json")" = true ] || return 0
  local base long_tmp long_t pad rpt=$T/$CASE/rpt owner zdir='' zsock='' zpid='' pre_real='' du_tmp du_pre
  base=$(mktemp -d /tmp/ztmp.XXXXXX) || fail "could not make temp base"
  pad=$((80 - ${#base} - 1))
  long_tmp=$base/$(printf 'a%.0s' $(seq 1 "$pad"))
  mkdir -p "$long_tmp" && long_t=$(TMPDIR=$long_tmp mktemp -d) || { rm -rf "$base"; fail "could not make long TMPDIR"; }
  [ "${#long_tmp}" = 80 ] && [ "${#long_t}" -gt 88 ] || { rm -rf "$base"; fail "expected 80-byte TMPDIR and >88-byte T, got ${#long_tmp}/${#long_t}"; }
  trap '
    [ -z "${owner:-}" ] || kill -KILL "$owner" 2>/dev/null || :
    [ -z "${zpid:-}" ] || kill -KILL "$zpid" 2>/dev/null || :
    [ -z "${zdir:-}" ] || rm -rf "$zdir"
    [ -z "${base:-}" ] || { chmod -R u+w "$base" 2>/dev/null || :; rm -rf "$base"; }
    trap - EXIT TERM INT HUP
  ' EXIT TERM INT HUP
  rm -f "$T/$CASE/ready" "$T/$CASE/hold" && mkfifo "$T/$CASE/ready" "$T/$CASE/hold" || fail "could not make event fifos"
  # Run the owner as its own bash process so its $$ passed to zyg_up is $owner, not the test runner's $$.
  bash -c '
    SRC=$1 T=$2 SLOT_K=1 rpt=$3 fifo=$4 hold=$5
    . "$SRC/tests/zygcall.sh" || exit 9
    [ -n "${ZYG_ON:-}" ] || { printf "ZYG_ON=\n" > "$rpt"; echo ready > "$fifo"; exit 0; }
    zyg_up || exit 10
    zpid=$(cat "$CONVEYOR_ZYGOTE.pid" 2>/dev/null)
    pre_real=$(readlink -f "$CONVEYOR_ZYGOTE.preload" 2>/dev/null)
    printf "ZYG_ON=%s\nZYG_DIR=%s\nCONVEYOR_ZYGOTE=%s\nZPID=%s\nPRE_REAL=%s\n" \
      "$ZYG_ON" "$ZYG_DIR" "$CONVEYOR_ZYGOTE" "$zpid" "$pre_real" > "$rpt"
    echo ready > "$fifo"
    # Block at 0% CPU until SIGKILL bypasses our exit path (as fileeach.sh --kill-after does to a runner).
    exec {h}<> "$hold" && read -r -u "$h" _
  ' _ "$SRC" "$long_t" "$rpt" "$T/$CASE/ready" "$T/$CASE/hold" < /dev/null > "$T/$CASE/owner.log" 2>&1 & owner=$!
  read -r -t 60 _ < "$T/$CASE/ready" || fail "owner did not become ready: $(cat "$T/$CASE/owner.log")"
  [ -s "$rpt" ] || fail "owner wrote no report: $(cat "$T/$CASE/owner.log")"
  zdir=$(sed -n 's/^ZYG_DIR=//p' "$rpt")
  zsock=$(sed -n 's/^CONVEYOR_ZYGOTE=//p' "$rpt")
  zpid=$(sed -n 's/^ZPID=//p' "$rpt")
  pre_real=$(sed -n 's/^PRE_REAL=//p' "$rpt")
  [ -n "$(sed -n 's/^ZYG_ON=//p' "$rpt")" ] || fail "ZYG_ON was empty with test.shellAccel=true on shellAccel host: $(cat "$T/$CASE/owner.log")"
  [[ $zdir == /tmp/zyg.* ]] || fail "expected ZYG_DIR under /tmp/zyg.*, got '$zdir'"
  [ -n "$zsock" ] && [ -n "$zpid" ] && [ -s "$zsock.preload/fns" ] \
    || fail "slot Zygote preload did not start under long TMPDIR: zsock=$zsock zpid=$zpid log=$(cat "$zsock.log" 2>/dev/null)"
  # Check preload lives under long_tmp (measured by test-share.sh) and is symlinked from zsock.preload.
  [ -L "$zsock.preload" ] && [[ $pre_real == "$long_t"/zyg/* ]] \
    || fail "preload dir is outside TMPDIR ($long_t/zyg): link=$( [ -L "$zsock.preload" ] && echo yes || echo no ) real=$pre_real"
  du_tmp=$(du -sk "$long_tmp" | awk '{print $1}')
  du_pre=$(du -sk "$pre_real" | awk '{print $1}')
  [ "${du_tmp:-0}" -ge "${du_pre:-1}" ] && [ "${du_pre:-0}" -gt 0 ] \
    || fail "TMPDIR size (${du_tmp} KB) does not include preload size (${du_pre} KB)"
  # SIGKILL owner to bypass EXIT traps, then wait for Zygote to detect owner death and remove /tmp/zyg.*.
  kill -KILL "$owner" 2>/dev/null || :
  wait "$owner" 2>/dev/null || :
  owner=''
  WAIT_CEILING=15 wait_until "! kill -0 '$zpid' 2>/dev/null" "echo 'zpid $zpid still alive'" \
    || fail "Zygote did not exit after owner SIGKILL"
  zpid=''
  [ ! -e "$zdir" ] || fail "forced owner stop left $zdir in /tmp: $(ls -la "$zdir" 2>&1)"
  chmod -R u+w "$base" 2>/dev/null || :
  rm -rf "$base"; base=''; zdir=''
  trap - EXIT TERM INT HUP
}

# Bug caught: starting two slots against one shared ZYG_PRELOAD_DIR runs the Python splitter more than once or leaves
# the shared preload writable or unlinked.
t_zygpreloadshared() {
  shaccel_host || return 0
  local d=$T/$CASE pd=$T/$CASE/shared/preload bin=$T/$CASE/bin real_py p1='' p2='' d1='' d2='' s1 s2 r1 r2 l1 l2 o1 o2 ef
  mkdir -p "$bin" || fail "could not make bin dir"
  real_py=$(type -P python3) || fail "python3 not found"
  rm -f "$d/entered" "$d/go" "$d/split.count"
  mkfifo "$d/entered" "$d/go" || fail "could not make barrier fifos"
  # Wrap python3 only to count `-S -` split calls and hold the first build until the second slot starts.
  cat > "$bin/python3" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -S ] && [ "\${2:-}" = - ]; then
  echo 1 >> "$d/split.count"
  if [ "\$(wc -l < "$d/split.count")" = 1 ]; then
    echo in > "$d/entered"
    read -r -t 30 _ < "$d/go" || exit 91
  fi
fi
exec "$real_py" "\$@"
EOF
  chmod +x "$bin/python3" || fail "could not chmod python3 wrapper"
  setup '[]'
  trap 'zp_stop_shared "$p1" "$p2" -- "$d1" "$d2"; trap - EXIT TERM INT HUP' EXIT TERM INT HUP
  zp_start_shared_bg "$SRC" s1 "$pd" "$bin:$PATH"
  p1=$ZP_LAST_PID s1=$ZP_LAST_SOCK r1=$ZP_LAST_READY l1=$ZP_LAST_LOG d1=$ZP_LAST_SDIR
  exec {ef}<> "$d/entered"
  read -r -t 30 -u "$ef" _ || fail "first slot never entered preload split: $(cat "$l1")"
  exec {ef}<&-
  zp_start_shared_bg "$SRC" s2 "$pd" "$bin:$PATH"
  p2=$ZP_LAST_PID s2=$ZP_LAST_SOCK r2=$ZP_LAST_READY l2=$ZP_LAST_LOG d2=$ZP_LAST_SDIR
  echo go > "$d/go"
  zp_wait_ready "$r1" "$l1"
  zp_wait_ready "$r2" "$l2"
  [ "$(wc -l < "$d/split.count" | tr -d ' ')" = 1 ] \
    || fail "expected preload split to run once, ran $(wc -l < "$d/split.count" 2>/dev/null) times"
  [ -L "$s1.preload" ] && [ -L "$s2.preload" ] \
    && [ "$(readlink -f "$s1.preload")" = "$(readlink -f "$pd")" ] \
    && [ "$(readlink -f "$s2.preload")" = "$(readlink -f "$pd")" ] \
    || fail "slots did not both link to shared preload $pd"
  [ ! -w "$pd" ] && [ ! -w "$pd/all-fns.sh" ] \
    || fail "shared preload $pd or all-fns.sh is still writable"
  o1=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
    CONVEYOR_ZYGOTE=$s1 ZYG_SRC=$SRC SRC=$SRC ZYG_PY=$real_py
    fx_in 'wt=/nonexistent c=c1 claimflag test away; echo "rc=$?"'
    echo "FX=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  o2=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
    CONVEYOR_ZYGOTE=$s2 ZYG_SRC=$SRC SRC=$SRC ZYG_PY=$real_py
    fx_in 'wt=/nonexistent c=c1 claimflag test away; echo "rc=$?"'
    echo "FX=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  zp_stop_shared "$p1" "$p2" -- "$d1" "$d2"; p1='' p2='' d1='' d2=''
  trap - EXIT TERM INT HUP
  [ "$o1" = 'FX=0 rc=1' ] && [ "$o2" = 'FX=0 rc=1' ] \
    || fail "both shared Zygotes did not answer normally: o1=[$o1] o2=[$o2]"
}

# Bug caught: a function/variable change or write attempt in one slot leaks into the other slot sharing ZYG_PRELOAD_DIR.
t_zygpreloadslotiso() {
  shaccel_host || return 0
  local pd=$T/$CASE/shared/preload real_py p1='' p2='' d1='' d2='' s1 s2 r1 r2 l1 l2 o1 o1b o2
  real_py=$(type -P python3) || fail "python3 not found"
  setup '[]'
  trap 'zp_stop_shared "$p1" "$p2" -- "$d1" "$d2"; trap - EXIT TERM INT HUP' EXIT TERM INT HUP
  zp_start_shared_bg "$SRC" s1 "$pd"
  p1=$ZP_LAST_PID s1=$ZP_LAST_SOCK r1=$ZP_LAST_READY l1=$ZP_LAST_LOG d1=$ZP_LAST_SDIR
  zp_wait_ready "$r1" "$l1"
  zp_start_shared_bg "$SRC" s2 "$pd"
  p2=$ZP_LAST_PID s2=$ZP_LAST_SOCK r2=$ZP_LAST_READY l2=$ZP_LAST_LOG d2=$ZP_LAST_SDIR
  zp_wait_ready "$r2" "$l2"
  o1=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
    CONVEYOR_ZYGOTE=$s1 ZYG_SRC=$SRC SRC=$SRC ZYG_PY=$real_py
    fx_in 'claimflag() { echo slot1-fn; }; ZP_ISO_VAR=from-slot1; w=ok; (echo bad >> "'"$s1"'.preload/all-fns.sh") 2>/dev/null || w=ro; printf "%s|%s|%s\n" "$(claimflag)" "$ZP_ISO_VAR" "$w"'
    echo "FX=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  o1b=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
    CONVEYOR_ZYGOTE=$s1 ZYG_SRC=$SRC SRC=$SRC ZYG_PY=$real_py
    fx_in 'wt=/nonexistent c=c1 claimflag test away; echo "rc=$?|var=${ZP_ISO_VAR:-unset}"'
    echo "FX=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  o2=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    fx_load() { echo "UNEXPECTED_FULL_LOAD"; return 99; }
    CONVEYOR_ZYGOTE=$s2 ZYG_SRC=$SRC SRC=$SRC ZYG_PY=$real_py
    fx_in 'wt=/nonexistent c=c1 claimflag test away; echo "rc=$?|var=${ZP_ISO_VAR:-unset}"'
    echo "FX=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  zp_stop_shared "$p1" "$p2" -- "$d1" "$d2"; p1='' p2='' d1='' d2=''
  trap - EXIT TERM INT HUP
  [ "$o1" = 'FX=0 slot1-fn|from-slot1|ro' ] \
    || fail "slot 1 mutation or read-only check failed: o1=[$o1]"
  [ "$o1b" = 'FX=0 rc=1|var=unset' ] \
    || fail "slot 1 leaked its own change to the next call: o1b=[$o1b]"
  [ "$o2" = 'FX=0 rc=1|var=unset' ] \
    || fail "slot 1 change reached slot 2: o2=[$o2]"
}

# Bug caught: a failed split or a half-written shared preload directory is loaded instead of falling back to full load.
t_zygpreloadfail() {
  shaccel_host || return 0
  local d=$T/$CASE bin=$T/$CASE/bin pd_fail=$T/$CASE/fail/preload pd_half=$T/$CASE/half/preload real_py p1='' p2='' d1='' d2='' s1 s2 r1 r2 l1 l2 o1 o2
  mkdir -p "$bin" "$pd_half" || fail "could not make fixture dirs"
  real_py=$(type -P python3) || fail "python3 not found"
  cat > "$bin/python3" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -S ] && [ "\${2:-}" = - ]; then
  exit 7
fi
exec "$real_py" "\$@"
EOF
  chmod +x "$bin/python3" || fail "could not chmod failing python3 wrapper"
  # Half-written read-only dir with poisoned all-fns.sh and missing run-top.sh/bs-files/fns.
  printf 'claimflag() { echo POISON; }\n' > "$pd_half/all-fns.sh"
  find "$pd_half" -type f -exec chmod a-w {} + && find "$pd_half" -type d -exec chmod a-w {} +
  setup '[]'
  trap 'zp_stop_shared "$p1" "$p2" -- "$d1" "$d2"; find "$pd_half" -type d -exec chmod u+w {} + 2>/dev/null || :; trap - EXIT TERM INT HUP' EXIT TERM INT HUP
  zp_start_shared_bg "$SRC" sf "$pd_fail" "$bin:$PATH"
  p1=$ZP_LAST_PID s1=$ZP_LAST_SOCK r1=$ZP_LAST_READY l1=$ZP_LAST_LOG d1=$ZP_LAST_SDIR
  zp_wait_ready "$r1" "$l1"
  zp_start_shared_bg "$SRC" sh "$pd_half"
  p2=$ZP_LAST_PID s2=$ZP_LAST_SOCK r2=$ZP_LAST_READY l2=$ZP_LAST_LOG d2=$ZP_LAST_SDIR
  zp_wait_ready "$r2" "$l2"
  [ ! -e "$pd_fail" ] && [ ! -e "$s1.preload" ] \
    || fail "failed split published or linked preload: pd_fail=$(ls -ld "$pd_fail" 2>&1)"
  grep -q 'preload split failed (exit 7)' "$l1" \
    || fail "failed split did not log reason: $(cat "$l1")"
  [ ! -e "$s2.preload" ] \
    || fail "half-written preload was linked at $s2.preload"
  grep -q 'is incomplete' "$l2" \
    || fail "half-written preload did not log reason: $(cat "$l2")"
  o1=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    CONVEYOR_ZYGOTE=$s1 ZYG_SRC=$SRC SRC=$SRC ZYG_PY=$real_py
    fx_in 'wt=/nonexistent c=c1 claimflag test away; echo "rc=$?"'
    echo "FX=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  o2=$(
    . "$SRC/tools/sh-accel/load.sh" || exit 9
    CONVEYOR_ZYGOTE=$s2 ZYG_SRC=$SRC SRC=$SRC ZYG_PY=$real_py
    fx_in 'wt=/nonexistent c=c1 claimflag test away; echo "rc=$?"'
    echo "FX=$RC $(cat "$T/$CASE/run.out" 2>&1)"
  )
  zp_stop_shared "$p1" "$p2" -- "$d1" "$d2"; p1='' p2='' d1='' d2=''
  find "$pd_half" -type d -exec chmod u+w {} + 2>/dev/null || :
  trap - EXIT TERM INT HUP
  [ "$o1" = 'FX=0 rc=1' ] && [ "$o2" = 'FX=0 rc=1' ] \
    || fail "fallback commands did not return normal engine answer: o1=[$o1] o2=[$o2]"
}

# Bug caught: read-only shared preload directory under $T/zyg/preload is left behind when the runner exits.
t_zygpreloadclean() {
  shaccel_host && [ -f "$SRC/../.conveyor/project.json" ] \
    && [ "$(bash "$SRC/lib/pack.sh" get test.shellAccel "$SRC/../.conveyor/project.json")" = true ] || return 0
  local rpt=$T/$CASE/rpt rt pre ro
  TMPDIR=$T/$CASE bash -c '
    . "$1/tests/lib.sh" || exit 9
    [ -n "${ZYG_ON:-}" ] || exit 10
    SLOT_K=1 zyg_up || exit 11
    pre=$(readlink -f "$CONVEYOR_ZYGOTE.preload" 2>/dev/null)
    ro=no; [ -w "$pre" ] || ro=yes
    printf "T=%s\nPRE=%s\nRO=%s\n" "$T" "$pre" "$ro" > "$2"
    [ -s "$pre/fns" ] || exit 12
  ' _ "$SRC" "$rpt" > "$T/$CASE/runner.log" 2>&1 \
    || fail "runner exited non-zero: $(cat "$T/$CASE/runner.log")"
  rt=$(sed -n 's/^T=//p' "$rpt")
  pre=$(sed -n 's/^PRE=//p' "$rpt")
  ro=$(sed -n 's/^RO=//p' "$rpt")
  [ -n "$rt" ] && [ "$pre" = "$rt/zyg/preload" ] && [ "$ro" = yes ] \
    || fail "unexpected runner preload state: T=[$rt] PRE=[$pre] RO=[$ro]"
  [ ! -e "$pre" ] && [ ! -e "$rt" ] \
    || fail "shared preload or runner temp dir remained after exit: pre=$(ls -ld "$pre" 2>&1) T=$(ls -ld "$rt" 2>&1)"
}
