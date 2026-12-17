#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A part of dashboard.sh, sourced by it, never run: safe OpenSSH ControlMaster socket setup, stale-master teardown and
# host command execution (onhost, hostwhy).

# ssh_mux_pick <candidate>... -- prints the first candidate that is (or can be created as) a private 0700 folder owned
# by this user for OpenSSH ControlMaster sockets, else returns 1 (fallback to plain ssh). Rejects non-absolute paths,
# unsafe characters (spaces, %, $, etc.), '..' segments, paths over 45 bytes (so /%C plus OpenSSH's 17-byte temp suffix
# stay under the 104-byte Unix socket limit on macOS/Linux), symlinks and directories owned by another user.
ssh_mux_pick() {
  local sockd
  for sockd in "$@"; do
    [[ $sockd == /* && $sockd != *[!A-Za-z0-9/._-]* && $sockd != */.. && $sockd != */../* ]] \
      && [ "${#sockd}" -le 45 ] && [ ! -L "$sockd" ] \
      && (umask 077 && mkdir -p "$sockd") 2>/dev/null \
      && [ -d "$sockd" ] && [ ! -L "$sockd" ] && [ -O "$sockd" ] \
      && chmod 700 "$sockd" 2>/dev/null || continue
    printf '%s\n' "$sockd"
    return 0
  done
  return 1
}

# ssh_mux_dir -- picks the Board's OpenSSH ControlMaster socket dir: XDG_CACHE_HOME (or ~/.cache)/conveyor/board-ssh,
# else /tmp/conveyor-board-ssh-$UID.
ssh_mux_dir() {
  local cache dirs=()
  cache=${XDG_CACHE_HOME:-${HOME:+$HOME/.cache}}
  cache=${cache%/}
  [ -z "$cache" ] || dirs+=("$cache/conveyor/board-ssh")
  dirs+=("/tmp/conveyor-board-ssh-$UID")
  ssh_mux_pick "${dirs[@]}"
}

# ssh_mux_clear <sockd> <target> <rc> -- best-effort teardown of a broken or wedged ControlMaster after a failed (255)
# or timed-out (124/137) muxed ssh call; never replays the command. On timeout, tears down the master only if it answers
# -O check (or times out on -O check) yet fails a bounded 2 s liveness probe, leaving a healthy shared master intact.
ssh_mux_clear() {
  local cp="$1/%C" chk=0
  [ -n "$(ls -A "$1" 2>/dev/null)" ] || return 0
  if [ "$3" -eq 124 ] || [ "$3" -eq 137 ]; then
    timeout -k 1 2 ssh -o BatchMode=yes -o "ControlPath=$cp" -O check "$2" </dev/null >/dev/null 2>&1 || chk=$?
    if [ "$chk" -ne 0 ] && [ "$chk" -ne 124 ] && [ "$chk" -ne 137 ]; then return 0; fi
    if [ "$chk" -eq 0 ] && timeout -k 1 2 ssh -o BatchMode=yes -o "ControlPath=$cp" "$2" true </dev/null >/dev/null 2>&1; then
      return 0
    fi
  fi
  timeout -k 1 2 ssh -o BatchMode=yes -o "ControlPath=$cp" -O exit "$2" </dev/null >/dev/null 2>&1 || true
}

# onhost <command> -- runs one read's command where Conveyor runs: over ssh to target (reusing a ControlMaster socket
# when a safe private folder is available), or here when there is none, under the same time limit. The keepalive ends a
# host that stops answering mid-command; the time limit one that stalls before its command starts.
onhost() {
  if [ -n "${target:-}" ]; then
    local sockd='' mux=() rc=0
    if sockd=$(ssh_mux_dir); then
      mux=(-o ControlMaster=auto -o ControlPersist=60 -o "ControlPath=$sockd/%C")
    fi
    timeout -k 2 "$SSH_LIMIT" ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 \
      "${mux[@]}" "$target" "$1" || rc=$?
    if [ -n "$sockd" ] && { [ "$rc" -eq 255 ] || [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; }; then
      ssh_mux_clear "$sockd" "$target" "$rc"
    fi
    return "$rc"
  else
    timeout -k 2 "$SSH_LIMIT" bash -c "$1"
  fi
}

# hostwhy <error file> <exit> -- why an onhost read failed, for its message: the last line of its errors, cut to 200
# characters, or, when the time limit ended it before it wrote one (exit 124 or 137), that it gave no answer in time.
hostwhy() {
  local w
  w=$(tail -n 1 "$1" 2>/dev/null | tr -d '\r' | cut -c1-200)
  case $w:$2 in :124|:137) w="no answer in $SSH_LIMIT s" ;; esac
  printf '%s' "$w"
}
