#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Loads the Bash builtins of conveyor_builtins.c (next to this file: subreaper, stdb_rpc, jq; and with --test-cmds,
# flock, rm, cat, mkdir, stat, mv, head, tail, wc, cksum for test runs only) into the shell that
# sources this file, and zygote_serve and zygote_call (the slot Zygote of the engine's test run, tests/zygote.sh). jq
# is loaded only where libjq.so.1 opens (the builtin opens it when it is enabled): with no libjq.so.1 the others load,
# jq is left out with no message, and each jq call runs the jq on PATH. With jq or a test command builtin loaded,
# `command -v <name>` prints `<name>`, not a path: a script that needs the file (a wrapper that runs it) uses `type -P <name>`.
# --startup (live loops and machine services via runaccel) disables and never enables the test command builtins, even when
# CONVEYOR_SH_ACCEL_CMDS=1 is inherited from an outer test shell. Pass --startup --test-cmds (runaccel inside a test
# case) to preserve an already-set CONVEYOR_SH_ACCEL_CMDS=1 without force-enabling it.
# CONVEYOR_SH_ACCEL_JQ_LOG, set to a file, logs each filter the jq builtin compiles or drops from its cache.
# The first load on a host compiles them with gcc, once, to
# ${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/builtins-<arch>-bash<major>.<minor>-<sha>.so (<sha>: the start of the C
# file's sha256, so a changed file is compiled again); every later one enables that file. It then exports BASH_ENV as
# this file, so each bash script the shell starts loads them too, with no compile and no hash (CONVEYOR_SH_ACCEL_SO
# names the file). A BASH_ENV that named another file is kept: this file sources it after its own load
# (CONVEYOR_SH_ACCEL_NEXT). A BASH_ENV that named another copy of this file (CONVEYOR_SH_ACCEL_LOADER: a card's copy
# of its commit, <worktree>.code, sourced where the checkout's copy is BASH_ENV) is not kept: the two would source
# each other until bash runs out of stack. The file that copy kept stays kept.
# On a host that is not Linux, or has no gcc, or where the compile or the load fails, it loads nothing and returns 0:
# the scripts run as they do without it (a failed compile or load says why on stderr). Run as a program, not sourced,
# it compiles the file and exits 0: a shell loads builtins only into itself.
# Sourced as `. load.sh --cached-only` (guard-dispatch.sh, on each hook call), it only enables a build that is in the
# cache already: no gcc, no lock and no message; with no build, or one that does not load, it loads nothing and exports
# nothing. With the build loaded, it exports CONVEYOR_SH_ACCEL_CACHED_ONLY=1 with BASH_ENV, so each bash the shell
# starts loads the same way, and never compiles.
shaccel_load() {
  local self dir src sum so='' tmp out lk='' only=${CONVEYOR_SH_ACCEL_CACHED_ONLY:-}
  local test_cmds=${CONVEYOR_SH_ACCEL_CMDS:-}
  local -a cmds=(subreaper stdb_rpc zygote_serve zygote_call)
  case ${OSTYPE:-} in linux*) ;; *) return 0 ;; esac
  [ "${1:-}" != --test-cmds ] || test_cmds=1
  # Older loaders exported only their path and the restriction. A new loader records
  # 0 for an owner's restriction before exporting its own path on a cache hit.
  local by_loader=${CONVEYOR_SH_ACCEL_CACHED_BY_LOADER:-}
  if [ -z "$only" ]; then
    by_loader=1
  elif [ -z "$by_loader" ]; then
    if [ -n "${CONVEYOR_SH_ACCEL_LOADER:-}" ]; then by_loader=1; else by_loader=0; fi
  fi
  if [ "${CONVEYOR_SH_ACCEL_NO_COMPILE:-}" = 1 ] || [ "${1:-}" = --cached-only ]; then
    only=1
  elif [ "${1:-}" = --startup ] && [ "$only" = 1 ] && [ "$by_loader" = 1 ]; then
    unset CONVEYOR_SH_ACCEL_CACHED_ONLY CONVEYOR_SH_ACCEL_CACHED_BY_LOADER
    only=''
  fi
  # Live loops and machine services call --startup; keep test command builtins test-only unless a test loop asks to preserve them.
  if [ "${1:-}" = --startup ] && ! { [ "${2:-}" = --test-cmds ] && [ "${CONVEYOR_SH_ACCEL_CMDS:-}" = 1 ]; }; then
    unset CONVEYOR_SH_ACCEL_CMDS
    test_cmds=''
  fi
  [ "$test_cmds" != 1 ] || cmds+=(flock rm cat mkdir stat mv head tail wc cksum)
  # BASH_ENV can have enabled the previous loop's build before exec reached runaccel.
  # Recheck the source hash without changing the owner's compile policy.
  if [ "${1:-}" = --startup ] && [ -n "${CONVEYOR_SH_ACCEL_SO:-}" ]; then
    local name
    for name in jq subreaper stdb_rpc flock rm cat mkdir stat mv head tail wc cksum zygote_serve zygote_call; do
      if [ "$(type -t "$name")" = builtin ]; then enable -d "$name" || return 1; fi
    done
    unset CONVEYOR_SH_ACCEL_SO
  fi
  self=${BASH_SOURCE[0]}
  [ "${self#/}" != "$self" ] || self=$PWD/$self
  # A child of a shell that has loaded them: the same file, no compile, no hash; unless the child is another bash (or
  # arch), whose build is another file. BASH_ENV is made this file (its full path) here too: the build can come with a
  # BASH_ENV of another shell's, a relative path or a card's copy of the engine that is gone, and each bash this shell
  # starts would then load no builtins.
  if [[ ${CONVEYOR_SH_ACCEL_SO:-} == */builtins-$HOSTTYPE-bash${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}-*.so ]] && [ -f "$CONVEYOR_SH_ACCEL_SO" ]; then
    if enable -f "$CONVEYOR_SH_ACCEL_SO" "${cmds[@]}" 2> /dev/null; then
      enable -f "$CONVEYOR_SH_ACCEL_SO" jq 2> /dev/null || :
      so=$CONVEYOR_SH_ACCEL_SO
    fi
  fi
  [ -z "$so" ] || { shaccel_export "$self" "$so" "$only"; return 0; }
  [ -n "$only" ] || command -v gcc > /dev/null || return 0
  dir=${self%/*} src=${self%/*}/conveyor_builtins.c
  sum=$(. "$dir/../../lib/portable.sh" && p_sha256 < "$src") && [ -n "$sum" ] \
    || { [ -n "$only" ] || echo "conveyor: sh-accel: could not hash $src: the builtins are not loaded" >&2; return 0; }
  so=${XDG_CACHE_HOME:-${HOME:-}/.cache}/conveyor/builtins-$HOSTTYPE-bash${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}-${sum:0:16}.so
  if [ -n "$only" ]; then
    [ -f "$so" ] && enable -f "$so" "${cmds[@]}" 2> /dev/null || return 0
    enable -f "$so" jq 2> /dev/null || :
    shaccel_export "$self" "$so" "$only"; return 0
  fi
  if [ ! -f "$so" ]; then
    # One compile for each build: shells that start at once wait on the build's lock, and one that finds the build
    # there once it has the lock loads that one. The compile goes to a file of this shell's own, moved into place, so
    # no shell loads a half-written file.
    mkdir -p "${so%/*}" && { exec {lk}>> "$so.lock"; } 2> /dev/null && flock "$lk" \
      || { [ -z "$lk" ] || exec {lk}>&-; echo "conveyor: sh-accel: could not lock $so.lock: the builtins are not loaded" >&2; return 0; }
    tmp=$so.$$.$RANDOM.tmp
    if [ ! -f "$so" ] && { ! out=$(gcc -shared -fPIC -O2 -Wall -o "$tmp" "$src" 2>&1) || ! mv -f "$tmp" "$so"; }; then
      rm -f "$tmp"; exec {lk}>&-
      echo "conveyor: sh-accel: could not compile $src to $so: the builtins are not loaded${out:+: $out}" >&2
      return 0
    fi
    exec {lk}>&-
  fi
  enable -f "$so" "${cmds[@]}" \
    || { echo "conveyor: sh-accel: bash could not load $so: the builtins are not loaded" >&2; return 0; }
  enable -f "$so" jq 2> /dev/null || :
  shaccel_export "$self" "$so" ''
}
# shaccel_export <this file> <build> <1 for --cached-only, or empty>: each bash this shell starts loads <build> through
# this file (BASH_ENV), the BASH_ENV file it had kept to run after. A BASH_ENV that is another copy of this loader
# (another checkout's, or the copy of the engine a card runs its hooks from) is taken over, not kept: the file that
# copy kept (CONVEYOR_SH_ACCEL_NEXT) stays the one to run after.
shaccel_export() {
  [ -z "${BASH_ENV:-}" ] || [ "$BASH_ENV" = "$1" ] || [ "$BASH_ENV" = "${CONVEYOR_SH_ACCEL_LOADER:-}" ] || [[ $BASH_ENV == */tools/sh-accel/load.sh ]] || export CONVEYOR_SH_ACCEL_NEXT=$BASH_ENV
  if [ -n "$3" ]; then
    export CONVEYOR_SH_ACCEL_CACHED_ONLY=1 CONVEYOR_SH_ACCEL_CACHED_BY_LOADER=$by_loader
  fi
  if [ "$test_cmds" = 1 ]; then
    export CONVEYOR_SH_ACCEL_CMDS=1
  fi
  export CONVEYOR_SH_ACCEL_SO=$2 BASH_ENV=$1 CONVEYOR_SH_ACCEL_LOADER=$1
}
# The file BASH_ENV named before is sourced only where it came from the shell that started this one: the shell that
# sets it here has run that file already, when it started. A loader is never sourced from here: an older copy of this
# file keeps another loader as the file to run after, and each would then source the other until bash ran out of stack.
SHACCEL_NEXT=${CONVEYOR_SH_ACCEL_NEXT:-}
shaccel_load "$@"
unset -f shaccel_load shaccel_export
# shellcheck disable=SC1090 # the BASH_ENV file this one took the place of
[[ -z $SHACCEL_NEXT || $SHACCEL_NEXT == */tools/sh-accel/load.sh ]] || . "$SHACCEL_NEXT"
unset SHACCEL_NEXT
return 0 2> /dev/null || exit 0
