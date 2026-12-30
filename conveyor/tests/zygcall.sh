# SPDX-License-Identifier: Apache-2.0
# The cases' side of the test slots' Zygotes (tests/zygote.sh), sourced by the shared setup (tests/lib.sh) with T and
# SRC set: whether the run has them, the start of a slot's (zyg_up, run_case), the calls fx_in and loop send them, and
# a case's end call and CPU time in its slot's (case_keep, run_case).
# The shell test accelerator, the setting test.shellAccel of the checkout's pack (docs/configuration.md). On, on Linux,
# the run loads the builtins (tools/sh-accel/load.sh: into this shell, and through BASH_ENV into each bash it starts),
# and each slot a case runs on gets a Zygote, which runs fx_in and the Zygote-safe loop commands (ZYG_LOOP). A Zygote of
# an outer run (a case that runs a runner of its own) is never this run's.
# A Zygote process sources this file with `--lib` to reuse the shared helpers without running the setup block below.
if [ "${1:-}" != --lib ]; then
unset CONVEYOR_ZYGOTE
ZYG_ON='' ZYG_SRC='' ZYG_DIR=''
if [[ ${OSTYPE:-} == linux* ]] && [ -f "$SRC/../.conveyor/project.json" ] \
  && [ "$(bash "$SRC/lib/pack.sh" get test.shellAccel "$SRC/../.conveyor/project.json")" = true ]; then
  . "$SRC/tools/sh-accel/load.sh" --test-cmds
  if type zygote_serve > /dev/null 2>&1; then
    # Keep <ZYG_DIR>/<slot>.sock.stdb within Linux's 107-byte AF_UNIX sun_path limit under long TMPDIRs.
    # Keep the shared preload directory and call files in $T/zyg so test-share.sh measures and removes them.
    if [ "${#T}" -le 88 ]; then mkdir -p "$T/zyg" && ZYG_DIR=$T/zyg
    else mkdir -p "$T/zyg" && ZYG_DIR=$(mktemp -d /tmp/zyg.XXXXXX); fi
    [ -n "$ZYG_DIR" ] && ZYG_ON=1 ZYG_SRC=$SRC
  fi
  # The python3 the slots' state daemons run (zyg_stdb), and the clock ticks a second of /proc's CPU times (zyg_ticks,
  # run_case).
  # shellcheck disable=SC2034 # ZYG_HZ is read by run_case (tests/lib.sh)
  ZYG_PY=$(type -P python3) ZYG_HZ=$(getconf CLK_TCK)
fi
fi
# The commands of loop (tests/lib.sh) that run in a fork of the case's slot Zygote where there is one (zyg_ok). Every
# other command (install, take, setup, doctor, serve and machine among them) runs the real `bash conveyor.sh`.
# shellcheck disable=SC2034 # read by loop (tests/lib.sh)
ZYG_LOOP=' run control state-dir snapshot check cards health plan planissues retry shut preset heals parts status '

# The Zygote of the slot this worker holds (SLOT_K), where the run has them (ZYG_ON): started by the first case on the
# slot and kept for the rest of the run, so it is pinned to the slot's core (slot_mine, which ran in this worker) and
# made the subreaper of what it starts once, not once a case. It gets none of this worker's descriptors (the slot's
# lock among them, which it would else hold for the whole run) and a process group of its own, in this session: a
# signal to the runner's group does not end it, and a call's fork can join its caller's group. It ends with the
# runner. Exports its socket to the case (CONVEYOR_ZYGOTE); one that does not start says why and leaves the slot's
# cases on the real engine.
zyg_up() {
  local s=$ZYG_DIR/$SLOT_K.sock pd=$T/zyg/preload x f rc=''
  [ -n "$ZYG_ON" ] || return 0
  if ! { [ -S "$s" ] && read -r x < "$s.pid" && kill -0 "$x"; } 2>/dev/null; then
    rm -f "$s.ready" && mkfifo "$s.ready" && { exec {f}<> "$s.ready"; } || return 0
    set -m
    ( for x in /dev/fd/*; do x=${x##*/}; [ "$x" -le 2 ] 2>/dev/null || eval "exec $x>&-" 2>/dev/null; done
      echo "$BASHPID" > "$s.pid"
      ZYG_PRELOAD_DIR=$pd exec bash -c '. "$0"' "$SRC/tests/zygote.sh" "$s" "$$" "$s.ready" "$SRC" "$(printf '%4096s' '')" ) < /dev/null >> "$s.log" 2>&1 &
    set +m; disown "$!"
    read -r -t 60 -u "$f" rc; exec {f}<&-; rm -f "$s.ready"
    [ "$rc" = 0 ] || { echo "note: the Zygote of test slot $SLOT_K did not start, so its cases run the real engine: $(tail -n 3 "$s.log")" >&2; return 0; }
  fi
  export CONVEYOR_ZYGOTE=$s
}
# A call can run in the case's slot Zygote: there is one, this shell has zygote_call, and the case has no host file of
# its own. A case with one runs the real engine.
zyg_ok() { [ -n "${CONVEYOR_ZYGOTE:-}" ] && [ ! -e "${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json" ] && type zygote_call > /dev/null 2>&1; }
# The line of a call's file that names the state daemon its engine asks (CONVEYOR_STDB_SOCK, lib/records.sh stdb()):
# the slot's, where the case's python3 is the run's (ZYG_PY). A case that hooks python3 (a function, or another python3
# first on its PATH) to see or hold the engine's state.py calls gets none: its engine runs state.py through the hook,
# as the real engine does.
zyg_stdb() {
  if declare -F python3 > /dev/null || [ "$(type -P python3)" != "$ZYG_PY" ]; then echo 'unset CONVEYOR_STDB_SOCK'
  else printf 'export CONVEYOR_STDB_SOCK=%q\n' "$CONVEYOR_ZYGOTE.stdb"; fi
}
# The end call of the case's slot Zygote, by the case's keeper (tests/lib.sh case_keep) once the case has ended or was
# told to end: what the case left there (a call still running, or what a call left, which the Zygote took in as their
# subreaper, not the keeper) is ended, as case_end ends the rest, so the next case on the slot finds none.
zyg_end() { [ -z "${CONVEYOR_ZYGOTE:-}" ] || zygote_call "$CONVEYOR_ZYGOTE" --end 2> /dev/null || :; }
# The CPU ticks (ZYG_HZ a second) of the case's slot Zygote so far, into ZYG_T, empty with no Zygote or one that cannot
# be read: its own, those of each call it reaped (the call's fork and all under it, as their subreaper) and its state
# daemon's. The slot runs one case at a time, so what they grow by while a case runs is that case's (run_case).
zyg_ticks() {
  local f p s a
  ZYG_T=''
  [ -n "${CONVEYOR_ZYGOTE:-}" ] || return 0
  ZYG_T=0
  for f in "$CONVEYOR_ZYGOTE.pid" "$CONVEYOR_ZYGOTE.stdb.pid"; do
    { read -r p < "$f" && read -r s < "/proc/$p/stat"; } 2> /dev/null || { ZYG_T=''; return 1; }
    # After the name: the state (field 3) first, so utime, stime, cutime and cstime (fields 14 to 17) are 11 to 14.
    read -r -a a <<< "${s##*) }"
    ZYG_T=$((ZYG_T + a[11] + a[12] + a[13] + a[14]))
  done
}
# Load the preloaded engine function names for <preload dir> once per socket so colliding case functions do not
# overwrite engine functions in zyg_loop or zyg_fx.
declare -gA ZYG_PF=()
ZYG_PF_SOCK=''
zyg_load_pf() { # <preload dir>
  local zn
  # zyg_fx() omits ZYG_PF and ZYG_PF_SOCK from the fork's env, so a loop call inside fx_in finds them unset.
  [ "${ZYG_PF_SOCK:-}" = "$CONVEYOR_ZYGOTE" ] && return 0
  declare -gA ZYG_PF=()
  while IFS= read -r zn; do [ -z "$zn" ] || ZYG_PF[$zn]=1; done < "$1/fns"
  ZYG_PF_SOCK=$CONVEYOR_ZYGOTE
}
# Write a Zygote request for a loop or nested child engine call and run it via zygote_call.
# With <nested>=1 (called from a Zygote fork's bash() wrapper), keep CONVEYOR_MAIN and CONVEYOR_CARDS from the caller's
# exported environment instead of overriding them with $R and $T/$CASE/cards.
zyg_send() { # <nested:0|1> <src> <command> [<argument>...]
  local nested=$1 zsrc=$2 zqdir=${CONVEYOR_ZYGOTE%/*} zq zr pre='' hdr='# zyg:full' entry zn zf=()
  shift 2
  entry=$zsrc/conveyor.sh
  [ "$nested" = 1 ] || [ "$zqdir" != "${ZYG_DIR:-}" ] || [ -z "${T:-}" ] || zqdir=$T/zyg
  zq=$zqdir/q.$BASHPID.${EPOCHREALTIME//[!0-9]/}
  if [ "$zsrc" = "${ZYG_SRC:-}" ] && [ -z "${CONVEYOR_SETUP_KEYS+x}${CONVEYOR_UNDOES+x}" ] \
    && [ -s "$CONVEYOR_ZYGOTE.preload/fns" ] && [ -f "$CONVEYOR_ZYGOTE.preload/conveyor.sh" ]; then
    pre=$CONVEYOR_ZYGOTE.preload hdr='# zyg:loop' entry=$pre/conveyor.sh
    zyg_load_pf "$pre"
  fi
  { echo "$hdr"; echo 'unset ZYG_REQ'; echo '{'; declare -px
    if [ -n "$pre" ]; then
      while IFS= read -r zn; do
        zn=${zn#declare -fx }
        [ -z "$zn" ] || [ -n "${ZYG_PF[$zn]+x}" ] || zf+=("$zn")
      done < <(declare -Fx)
      [ "${#zf[@]}" = 0 ] || { declare -f "${zf[@]}"; printf 'declare -fx -- %q\n' "${zf[@]}"; }
    else
      declare -fx
    fi
    echo '} 2> /dev/null'
    [ "$nested" = 1 ] || printf 'export CONVEYOR_MAIN=%q CONVEYOR_CARDS=%q\n' "$R" "$T/$CASE/cards"
    zyg_stdb; umask -p
    [ -z "${ZYG_LOOP+x}" ] || printf 'ZYG_LOOP=%q\n' "$ZYG_LOOP"
    printf 'cd -- %q || exit 1\n[ -z "${BASH_ENV:-}" ] || . "$BASH_ENV"\nBASH_ARGV0=%q\n. %q' "$PWD" "$zsrc/conveyor.sh" "$entry"
    printf ' %q' "$@"; echo; } > "$zq" || {
      rm -f "$zq"
      [ "$nested" = 1 ] && { echo "zygote: the call's file $zq could not be written" >&2; return 1; }
      fail "the Zygote call's file $zq could not be written"
    }
  zygote_call "$CONVEYOR_ZYGOTE" "$zq" bash "$zsrc/conveyor.sh" "$@" && zr=0 || zr=$?
  rm -f "$zq"; return "$zr"
}
# loop's call (tests/lib.sh) in a fork of the Zygote, as a new bash would run it: the case's exported variables and
# functions (skipping any sharing a preloaded engine function's name so the engine wins), its folder and umask,
# BASH_ENV sourced, the case's descriptors and process group, a $$ and command line of its own, and the Zygote's
# state daemon (zyg_stdb).
zyg_loop() { zyg_send 0 "$SRC" "$@"; } # <command> [<argument>...]
# fx_in's shell (tests/lib.sh fx_load) in a fork of the Zygote, as the subshell it stands in for: a subshell's $$, the
# case's variables, functions (but the cases', and for a preloaded slot any function sharing an engine function's name so
# the engine wins), options, folder, umask, descriptors and process group, and the Zygote's state daemon (zyg_stdb; a
# case that reads the state.db on disk sets CONVEYOR_STDB_DIRECT=1).
zyg_fx() { # <commands>
  if [ "$SRC" != "${ZYG_SRC:-}" ]; then ( fx_load "$1" ); return; fi
  local zqdir=${CONVEYOR_ZYGOTE%/*} zq zr zn zl=() zv=() zf=() pre='' hdr='# zyg:full'
  [ "$zqdir" != "${ZYG_DIR:-}" ] || [ -z "${T:-}" ] || zqdir=$T/zyg
  zq=$zqdir/q.$BASHPID.${EPOCHREALTIME//[!0-9]/}
  if [ -z "${CONVEYOR_SETUP_KEYS+x}${CONVEYOR_UNDOES+x}" ] && [ -s "$CONVEYOR_ZYGOTE.preload/fns" ] && [ -f "$CONVEYOR_ZYGOTE.preload/run-top.sh" ]; then
    pre=$CONVEYOR_ZYGOTE.preload
    hdr='# zyg:fx'
    zyg_load_pf "$pre"
  fi
  mapfile -t zl < <(compgen -v)
  # bash's own variables are the fork's, but BASH_ENV, the builtins' loader: without it a bash the call starts (a loop
  # command no Zygote runs) has no stdb_rpc, while it asks the slot's state daemon (zyg_stdb) through it.
  for zn in "${zl[@]}"; do
    [[ $zn != BASH_ENV && $zn =~ ^(BASH.*|FUNCNAME|GROUPS|E?UID|PPID|SHELLOPTS|LINENO|S?RANDOM|SECONDS|EPOCH.*|HISTCMD|DIRSTACK|PIPESTATUS|SHLVL|_|ZYG_PF|ZYG_PF_SOCK)$ ]] || zv+=("$zn")
  done
  mapfile -t zl < <(compgen -A function)
  for zn in "${zl[@]}"; do
    [[ $zn =~ ^t_[a-z0-9]+$ ]] && continue
    [ -z "$pre" ] || [ -z "${ZYG_PF[$zn]+x}" ] || continue
    zf+=("$zn")
  done
  { echo "$hdr"; echo 'unset ZYG_REQ'; echo '{'; set +o; shopt -p; declare -p "${zv[@]}"; [ "${#zf[@]}" = 0 ] || declare -f "${zf[@]}"; declare -Fx; echo '} 2> /dev/null'
    zyg_stdb; umask -p
    if [ -n "$pre" ]; then
      printf 'cd -- %q || exit 9\nexport CONVEYOR_MAIN=%q CONVEYOR_CARDS=%q\n{ . %q state-dir; } > /dev/null || exit 9\nnames || exit 9\neval %q\n' \
        "$PWD" "$R" "$T/$CASE/cards" "$pre/run-top.sh" "$1"
    else
      printf 'cd -- %q || exit 9\nfx_load %q\n' "$PWD" "$1"
    fi; } > "$zq" || fail "the Zygote call's file $zq could not be written"
  zygote_call -s "$CONVEYOR_ZYGOTE" "$zq"; zr=$?
  rm -f "$zq"; return "$zr"
}
