#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Loads the Bash builtins of conveyor_builtins.c (next to this file: subreaper, stdb_rpc, jq) into the shell that
# sources this file, and zygote_serve and zygote_call (the slot Zygote of the engine's test run, tests/zygote.sh). jq
# is loaded only where libjq.so.1 opens (the builtin opens it when it is enabled): with no libjq.so.1 the others load,
# jq is left out with no message, and each jq call runs the jq on PATH. With jq loaded, `command -v jq` prints `jq`, not a path: a script that needs the jq file (a wrapper that runs it) uses `type -P jq`.
# CONVEYOR_SH_ACCEL_JQ_LOG, set to a file, logs each filter the jq builtin compiles or drops from its cache.
# The first load on a host compiles them with gcc, once, to
# ${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/builtins-<arch>-bash<major>.<minor>-<sha>.so (<sha>: the start of the C
# file's sha256, so a changed file is compiled again); every later one enables that file. It then exports BASH_ENV as
# this file, so each bash script the shell starts loads them too, with no compile and no hash (CONVEYOR_SH_ACCEL_SO
# names the file). A BASH_ENV that named another file is kept: this file sources it after its own load
# (CONVEYOR_SH_ACCEL_NEXT).
# On a host that is not Linux, or has no gcc, or where the compile or the load fails, it loads nothing and returns 0:
# the scripts run as they do without it (a failed compile or load says why on stderr). Run as a program, not sourced,
# it compiles the file and exits 0: a shell loads builtins only into itself.
shaccel_load() {
  local self dir src sum so tmp out lk=
  case ${OSTYPE:-} in linux*) ;; *) return 0 ;; esac
  # A child of a shell that has loaded them: the same file, no compile, no hash; unless the child is another bash (or
  # arch), whose build is another file.
  if [[ ${CONVEYOR_SH_ACCEL_SO:-} == */builtins-$HOSTTYPE-bash${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}-*.so ]] && [ -f "$CONVEYOR_SH_ACCEL_SO" ]; then
    if enable -f "$CONVEYOR_SH_ACCEL_SO" subreaper stdb_rpc zygote_serve zygote_call 2> /dev/null; then
      enable -f "$CONVEYOR_SH_ACCEL_SO" jq 2> /dev/null || :
      return 0
    fi
  fi
  command -v gcc > /dev/null || return 0
  self=${BASH_SOURCE[0]}
  [ "${self#/}" != "$self" ] || self=$PWD/$self
  dir=${self%/*} src=${self%/*}/conveyor_builtins.c
  sum=$(. "$dir/../../lib/portable.sh" && p_sha256 < "$src") && [ -n "$sum" ] \
    || { echo "conveyor: sh-accel: could not hash $src: the builtins are not loaded" >&2; return 0; }
  so=${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/builtins-$HOSTTYPE-bash${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}-${sum:0:16}.so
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
  enable -f "$so" subreaper stdb_rpc zygote_serve zygote_call \
    || { echo "conveyor: sh-accel: bash could not load $so: the builtins are not loaded" >&2; return 0; }
  enable -f "$so" jq 2> /dev/null || :
  [ -z "${BASH_ENV:-}" ] || [ "$BASH_ENV" = "$self" ] || export CONVEYOR_SH_ACCEL_NEXT=$BASH_ENV
  export CONVEYOR_SH_ACCEL_SO=$so BASH_ENV=$self
}
# The file BASH_ENV named before is sourced only where it came from the shell that started this one: the shell that
# sets it here has run that file already, when it started.
SHACCEL_NEXT=${CONVEYOR_SH_ACCEL_NEXT:-}
shaccel_load
unset -f shaccel_load
# shellcheck disable=SC1090 # the BASH_ENV file this one took the place of
[ -z "$SHACCEL_NEXT" ] || . "$SHACCEL_NEXT"
unset SHACCEL_NEXT
return 0 2> /dev/null || exit 0
