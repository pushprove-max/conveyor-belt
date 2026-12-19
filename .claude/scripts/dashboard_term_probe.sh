#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# tmux binary capability probing and probe caching for .claude/scripts/dashboard_term_service.sh.
# Sourced by dashboard_term_service.sh after term_verify_path_safe(), term_stat_uid_mode(), term_tmux_bin(),
# term_strip_slashes(), term_byte_len(), and term_config_path() are defined.

# term_probe_no_start [tmux_bin] -- verifies tmux supports -N (no auto-start) without spawning any server.
term_probe_no_start() {
  local bin=${1:-} out='' rc=0
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  out=$(LC_ALL=C env -u TMUX "$bin" -N -S /dev/null/conveyor-term-probe list-sessions 2>&1) || rc=$?
  if [ "$rc" -eq 0 ]; then return 0; fi
  case $out in
    *'error connecting to '*|*'no server running on '*)
      case $out in
        *'unknown option'*|*'invalid option'*|*'illegal option'*|*'usage:'*) ;;
        *) return 0 ;;
      esac ;;
  esac
  echo "conveyor-term: $bin does not support -N (requires tmux 3.2+): ${out%%$'\n'*}" >&2
  return 1
}

# term_tmux_version_at_least <tmux_bin> <major> <minor> -- returns 0 iff tmux -V reports major.minor or newer.
term_tmux_version_at_least() {
  local bin=${1:-} req_maj=${2:-} req_min=${3:-} out='' got_maj got_min
  [ -n "$bin" ] && [ -n "$req_maj" ] && [ -n "$req_min" ] || return 1
  out=$(LC_ALL=C "$bin" -V 2>/dev/null) || return 1
  [[ $out =~ ([0-9]+)\.([0-9]+) ]] || return 1
  got_maj=${BASH_REMATCH[1]}
  got_min=${BASH_REMATCH[2]}
  (( 10#$got_maj > 10#$req_maj || (10#$got_maj == 10#$req_maj && 10#$got_min >= 10#$req_min) ))
}

# _term_probe_cleanup -- kills any active probe command/tmux server and removes the temporary probe directory.
_term_probe_cleanup() {
  if [ -n "${_TERM_PROBE_PID:-}" ]; then
    kill -TERM "$_TERM_PROBE_PID" 2>/dev/null || true
    wait "$_TERM_PROBE_PID" 2>/dev/null || true
    _TERM_PROBE_PID=''
  fi
  if [ -n "${_TERM_PROBE_DIR:-}" ]; then
    if [ -n "${_TERM_PROBE_BIN:-}" ] && [ -n "${_TERM_PROBE_SOCK:-}" ]; then
      LC_ALL=C env -u TMUX "$_TERM_PROBE_BIN" -N -S "$_TERM_PROBE_SOCK" kill-server >/dev/null 2>&1 || true
    fi
    rm -rf "$_TERM_PROBE_DIR"
    _TERM_PROBE_DIR='' _TERM_PROBE_SOCK='' _TERM_PROBE_BIN=''
  fi
}

# term_probe_option <tmux_bin> <scope> <option> <value> -- returns 0 iff tmux accepts the set-option directive,
# 1 if tmux explicitly rejects the option/value, or 2 if the probe could not run (e.g. mktemp or server failure).
term_probe_option() {
  local bin=${1:-} scope=${2:-} opt=${3:-} val=${4:-} base probe_dir sock errf err='' rc=0
  local prev_exit prev_int prev_term
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 2
  base=$(term_strip_slashes "${TMPDIR:-/tmp}")
  if [ -z "$base" ] || [ ! -d "$base" ] || [ "$(term_byte_len "$base")" -gt 85 ]; then base=/tmp; fi
  probe_dir=$(umask 077 && mktemp -d "$base/ct-p.XXXXXX") || return 2
  sock=$probe_dir/s
  errf=$probe_dir/err
  _TERM_PROBE_DIR=$probe_dir
  _TERM_PROBE_SOCK=$sock
  _TERM_PROBE_BIN=$bin
  _TERM_PROBE_PID=''
  prev_exit=$(trap -p EXIT)
  prev_int=$(trap -p INT)
  prev_term=$(trap -p TERM)
  trap '_term_probe_cleanup' EXIT
  trap '_term_probe_cleanup; exit 130' INT
  trap '_term_probe_cleanup; exit 143' TERM
  LC_ALL=C env -u TMUX "$bin" -S "$sock" -f /dev/null start-server \; set-option "$scope" "$opt" "$val" >/dev/null 2>"$errf" &
  _TERM_PROBE_PID=$!
  wait "$_TERM_PROBE_PID" 2>/dev/null || rc=$?
  _TERM_PROBE_PID=''
  [ ! -r "$errf" ] || err=$(<"$errf")
  _term_probe_cleanup
  if [ -n "$prev_exit" ]; then eval "$prev_exit"; else trap - EXIT; fi
  if [ -n "$prev_int" ]; then eval "$prev_int"; else trap - INT; fi
  if [ -n "$prev_term" ]; then eval "$prev_term"; else trap - TERM; fi
  if [ "$rc" -eq 0 ]; then return 0; fi
  if [ "$rc" -eq 1 ]; then
    case $err in
      *'invalid option'*|*'unknown option'*|*'ambiguous option'*|*'unknown value'*|*'invalid value'*)
        return 1 ;;
    esac
  fi
  return 2
}

# term_stat_mtime_ns <path> -- prints target mtime in nanoseconds (follows symlinks; GNU stat or Python fallback).
term_stat_mtime_ns() {
  local p=${1:-} out=''
  term_verify_path_safe "$p" >/dev/null 2>&1 || return 1
  if out=$(LC_ALL=C stat -L -c '%.9Y' -- "$p" 2>/dev/null) && [[ $out =~ ^[0-9]+\.[0-9]+$ ]]; then
    printf '%s\n' "${out//./}"
    return 0
  fi
  command -v python3 >/dev/null 2>&1 || return 1
  out=$(python3 -S -c 'import os, sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$p" 2>/dev/null) || return 1
  [[ $out =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$out"
}

# term_probe_cache_path -- resolves the probe cache file alongside conveyor-term's managed config metadata.
# Uses term_config_path() rather than term_socket_dir() so read-only doctor/probe calls never create the socket
# directory and still cache when XDG_RUNTIME_DIR is unset.
term_probe_cache_path() {
  local cfg
  cfg=$(term_config_path) || return 1
  printf '%s/conveyor-term-probe.cache\n' "$(term_strip_slashes "${cfg%/*}")"
}

# term_probe_cache_read <bin> <mtime_ns> -- prints yes|no on cache hit, returns 1 on miss or unsafe/invalid file.
term_probe_cache_read() {
  local bin=$1 mtime=$2 cache cdir c_res='' c_mtime='' c_bin='' st uid me
  case $bin in *$'\t'*|*$'\n'*|*$'\r'*) return 1 ;; esac
  cache=$(term_probe_cache_path 2>/dev/null) || return 1
  cdir=${cache%/*}
  [ ! -L "$cdir" ] && [ -d "$cdir" ] && [ ! -L "$cache" ] && [ -f "$cache" ] && [ -r "$cache" ] || return 1
  st=$(term_stat_uid_mode "$cache") || return 1
  uid=${st%% *}; me=$(id -u)
  [ -O "$cache" ] && [ "$uid" = "$me" ] || return 1
  { IFS=$'\t' read -r c_res c_mtime c_bin && ! IFS= read -r _; } < "$cache" 2>/dev/null || return 1
  [ "$c_mtime" = "$mtime" ] && [ "$c_bin" = "$bin" ] || return 1
  case $c_res in yes|no) printf '%s\n' "$c_res"; return 0 ;; *) return 1 ;; esac
}

# term_probe_cache_write <bin> <mtime_ns> <yes|no> -- atomically stores 0600 probe cache beside conveyor-term config.
term_probe_cache_write() {
  local bin=$1 mtime=$2 res=$3 cache cdir tmp st uid me
  case $res in yes|no) ;; *) return 1 ;; esac
  case $bin in *$'\t'*|*$'\n'*|*$'\r'*) return 1 ;; esac
  cache=$(term_probe_cache_path 2>/dev/null) || return 1
  cdir=${cache%/*}
  [ ! -L "$cdir" ] && [ ! -L "$cache" ] || return 1
  if [ -e "$cdir" ]; then
    [ -d "$cdir" ] || return 1
  else
    mkdir -p -- "$cdir" 2>/dev/null || return 1
  fi
  st=$(term_stat_uid_mode "$cdir") || return 1
  uid=${st%% *}; me=$(id -u)
  [ -O "$cdir" ] && [ "$uid" = "$me" ] || return 1
  [ ! -d "$cache" ] || return 1
  tmp=$(umask 077 && mktemp "${cache}.new.XXXXXX" 2>/dev/null) || return 1
  if ! printf '%s\t%s\t%s\n' "$res" "$mtime" "$bin" > "$tmp" 2>/dev/null \
    || ! chmod 600 "$tmp" 2>/dev/null \
    || ! mv -f "$tmp" "$cache" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
}

# term_probe_window_size [tmux_bin] -- returns 0 iff tmux accepts window-size latest (cached by bin path + mtime_ns).
# Only caches confirmed acceptance (rc 0) or option rejection (rc 1); probe/server failures (rc 2) are not cached.
term_probe_window_size() {
  local bin=${1:-} mtime='' cached='' rc=0
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 2
  mtime=$(term_stat_mtime_ns "$bin" 2>/dev/null) || mtime=''
  if [ -n "$mtime" ] && cached=$(term_probe_cache_read "$bin" "$mtime"); then
    [ "$cached" = yes ] && return 0 || return 1
  fi
  term_probe_option "$bin" -gw window-size latest || rc=$?
  if [ -n "$mtime" ]; then
    if [ "$rc" -eq 0 ]; then
      term_probe_cache_write "$bin" "$mtime" yes || true
    elif [ "$rc" -eq 1 ]; then
      term_probe_cache_write "$bin" "$mtime" no || true
    fi
  fi
  return "$rc"
}
