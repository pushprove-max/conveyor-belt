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

# Remote bash snippet printing tracker.host when non-default (github.com), else empty.
# shellcheck disable=SC2016 # $1/$2 expand on the remote host inside bash -c
_REMOTE_GHHOST_SNIP='HERE=$1 MAIN=$2; . "$HERE/lib/packread.sh" >/dev/null 2>&1 && . "$HERE/lib/ghremote.sh" >/dev/null 2>&1 && h=$(ghpackhost) && [ "$h" != github.com ] && printf "%s\n" "$h"'

# _ghurlre_for <main> [host] -- per-checkout GHURLRE so tracker.host in .conveyor/project.json wins over GH_HOST.
# Local records read the pack directly; remote records pass the host read on the remote machine.
_ghurlre_for() {
  local m=${1:-} h=${2:-} cdir=${HERE%/*/*}/conveyor
  if [ -n "$h" ] && ghhostok "$h"; then
    ghurlre "$h"
    return 0
  fi
  if [ -z "${target:-}" ] && [ -n "$m" ] && [ -f "$m/.conveyor/project.json" ] && [ -f "$cdir/lib/packread.sh" ]; then
    # shellcheck disable=SC2034 # MAIN is read by sourced packread.sh and ghremote.sh
    (HERE=$cdir MAIN=$m; . "$cdir/lib/packread.sh" 2>/dev/null && . "$cdir/lib/ghremote.sh" && ghurlre) 2>/dev/null && return 0
  fi
  printf '%s\n' "$GHURLRE"
}

# _conveyor_record_urls <snap_json> <recs_json> <raw_out> -- rewrites repoUrl for any record whose pack GHURLRE
# differs from GHURLRE (local packs directly, or tracker.host lines appended after @@end for remote records).
_conveyor_record_urls() {
  local snap_json=$1 recs_json=$2 raw_out=$3 i=0 rmain rhost gre origin u base=0
  [ -z "${target:-}" ] || base=1
  while IFS= read -r rmain; do
    rhost=''
    if [ -n "${target:-}" ]; then
      rhost=$(jq -Rrs --argjson i "$i" 'split("\n") as $a | ($a | index("@@end")) as $e | if $e == null then "" else ($a[$e + 1 + $i] // "") end' <<<"$raw_out")
    fi
    gre=$(_ghurlre_for "$rmain" "$rhost")
    if [ "$gre" != "$GHURLRE" ]; then
      origin=$(jq -Rrs --argjson i "$i" --argjson b "$base" 'split("\n")[$b + 3 * $i + 1] // ""' <<<"$raw_out")
      u=$(jq -cn --arg u "$origin" --arg ghre "$gre" "$GHSLUGJQ"'$u | ghurl')
      snap_json=$(jq -c --argjson i "$i" --argjson u "$u" '.records[$i].repoUrl = $u' <<<"$snap_json")
    fi
    i=$((i + 1))
  done < <(jq -r '.[].main // ""' <<<"$recs_json")
  printf '%s\n' "$snap_json"
}
