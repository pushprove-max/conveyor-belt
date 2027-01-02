#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Pulse fetch: hooks/units.tsx runs it once a minute in the session's main checkout, and as soon as its short
# check (stamp, below) sees a record change. It prints the lines that
# hooks/sources.ts parseFetch reads, one tab-separated line each:
#   paths <the Research lane's worktree, empty when none is named> <home> <this checkout's record's repo, empty when none>
#   ownat <ssh target> <main>: only with an own repo (below): the host file's ssh target when the snapshots are asked
#   over ssh, else empty (this machine, even when the host file names a target), and that record's main, where a
#   feed's board takes own
#   fast config | norecord | none | unread | ok <branch> <commits ahead of the default branch> <tracked files changed> <first subject>
#   foremandir <the Foreman's folder>, then foreman <its role, waiter and watchers> (below), only where a Foreman is expected
#   pluginbugs <how many> <file>: the plugin problems the Foreman noted (below), only when it noted one
#   testmap <the test map's state, JSON>: as it is made, or its state, where Conveyor runs for this checkout (below), only
#   with .conveyor/project.json here, and in feed mode only when the feed's snapshot does not carry it or Pulse
#   cannot date that snapshot (below)
#   maprec <main>: the main checkout of the record whose feed snapshot's testMap is this checkout's map (below), only
#   with .conveyor/project.json here and when one is; then maphost <ssh target>: the machine whose feed carries it,
#   empty for this machine
#   engine <one line>: the project runs an old engine on this machine (below), only when it does
#   recordat <repo> <ssh target> <main>: for every record whose snapshot is asked, where it is asked (the target empty for
#   this machine), so that a press on that project's push block acts only there (act --from, below)
#   host <name> <how> <exit> [<path looked at>...], then for every record of the host file, in its order: <repo> <its
#   snapshot, or null>
# The lanes are the worktrees the host file names for this checkout's record (the record whose main is this checkout,
# else, with the snapshots asked over ssh of a build machine, the first record whose repo is this checkout's folder name:
# lanes.fast.worktree and lanes.research.worktree, which `conveyor.sh lane ... create` writes; a path that starts with
# ~/ is under the home folder). config: hostfile.sh does not understand the host file, so no record is read.
# norecord: the host file has no record of this checkout. That record's repo is the
# session's own project: its cards show with no project name, and the Fast lane's card is one of them.
# The snapshots are read as the Board reads them (.claude/scripts/dashboard.sh, conveyor()), from the host and engine
# its one reader of the host file gives (.claude/scripts/hostfile.sh): `conveyor.sh snapshot` of that engine, for every
# record, in one command. It runs here on one machine (the host file names no ssh target, as setup writes it, and the
# engine is this copy of Conveyor), or when this checkout is a record of the host file or the host's main, else over
# ssh to the host file's ssh target. A record whose snapshot fails prints null; the others still print. how: local or
# ssh, else why nothing was asked: nofile (no host file; the line then names the two paths looked at) or config (it
# is not understood).
# Usage: units-fetch.sh [capabilities | feed <units-feed.json> | map <units-feed.json> | fresh <repo>... | stamp | foreman
# | act [--from <ssh target> <main>] <repo> <action> [<arg>...] | file <repo> <card> shot <name>]. capabilities:
# prints `capabilities <token>...` (tab-separated) for the modes this script supports, and exits 0. act: one of the Board's actions, run on the
# host (below). file: a picture of a card waiting for a yes, found or copied to read (below). foreman:
# the Foreman's lines alone, nothing else read. map: as feed, but it ends after the testmap, maprec and maphost lines,
# with no engine and no host line; it reads the map even when the feed carries it, and prints the maprec and maphost
# lines only with the testmap line, so a map read that fails (the build machine not reached) prints the paths line
# alone. /pulse runs the plugin's own fetch in this mode when the project's engine is older and prints no maphost line,
# or when a fetch prints maphost but skips reading an undated feed map (hooks/units.tsx collect(), mapOfOwn), and its
# three lines replace the earlier fetch's.
# feed: the Board's live feed, the file named, is fresh, so the board is the
# feed's, with the test map (the testMap of the record the maprec line names, while its stream is live, in a feed of
# the machine the maphost line names): only the lanes, the Foreman, the engine and, when the feed does not carry it
# (or is of another machine), the test map are read, and the host line is
# `host <empty> feed 0`.
# fresh: the short check saw these records change, so their snapshots are built now (`snapshot --live --fresh`), not the
# kept ones. stamp: the short check alone (below), which prints `stamps <local | ssh | none>`, then <repo> <checksum>
# for every record, and exits 1 when the host did not answer.
set -uo pipefail
mode=${1:-}; [ $# = 0 ] || shift
if [ "$mode" = capabilities ]; then
  [ $# = 0 ] || { echo 'usage: units-fetch.sh capabilities' >&2; exit 2; }
  printf 'capabilities\tact\t--from\tfile\tstamp\n'
  exit 0
fi
. "${BASH_SOURCE[0]%/*}/../conveyor/lib/portable.sh" && p_tools
. "${BASH_SOURCE[0]%/*}/../conveyor/lib/ghclist.sh"
. "${BASH_SOURCE[0]%/*}/../conveyor/lib/ghremote.sh"
here=$PWD
feedf=/dev/null; [ "$mode" != feed ] && [ "$mode" != map ] || feedf=${1:-/dev/null}
# The Foreman (conveyor/foreman/lib.sh FD, the folder its own hooks name): printed only where one is expected, its
# folder holding a role mark (session) that names a session, or its launcher's settings (settings.json). The line:
#   foreman <session the mark names> <waiter.pid's pid> <its commit, - from a checkout> <its session> <1 when that pid
#   runs conveyor/foreman/waiter.sh, else 0> <the commit the project runs now, as waiter.sh moved() reads it, empty when
#   none> <each watcher, name:up, name:down when watchers.down names it (the waiter gave up on it or leaves it
#   out), else name:starting (not started yet, or in its restart's pause; each one while waiter.ending names the
#   waiter), while the waiter runs> <the waiter's state: listening, starting again
#   or down: <why>, as lib.sh waiter_state reads it from waiter.pid and waiter.log> <since when the watcher is down,
#   UTC: while no waiter runs, the first end or move time of the outage (lib.sh down_since), else the time of watchers.down;
#   empty when unknown or none> <optional Claude limit warning>
# waiter_state checks the lock and start time of a waiter that records its start time.
# A watcher is up while a child of the waiter runs its watch-<name>.sh, or the Python module
#   pylib.foreman.watch_<name> that script execs into. Nothing is started; a read writes only
#   the waiter's end line, once, when waiter_state finds the waiter gone with no end line in waiter.log.
# foremandir <FD> goes before it, and is printed in any Conveyor project (a checkout with .conveyor/project.json), with
# no Foreman set up yet: the folder
# whose role mark (session), waiter.pid and watchers.pid the mod looks at each second (hooks/units.tsx foremanTick), so a claim made
# after a poll that found none is seen at once. Mode `foreman` prints these lines alone.
foreman_line() {
  fd='' wstate='' since=''
  { IFS= read -r fd; IFS= read -r wstate; IFS= read -r since; } < <(export CONVEYOR_MAIN=$here
    . "${BASH_SOURCE[0]%/*}/../conveyor/foreman/lib.sh" > /dev/null 2>&1 && printf '%s\n%s\n' "$FD" "$(waiter_state)" && down_since)
  [ -z "$fd" ] || [ ! -f "$here/.conveyor/project.json" ] || printf 'foremandir\t%s\n' "$fd"
  if [ -n "$fd" ] && { [ -s "$fd/session" ] || [ -f "$fd/settings.json" ]; }; then
    mark='' wpid='' wcommit='' wsid='' live=0 watch='' w3=''
    { read -r mark _ < "$fd/session"; } 2>/dev/null
    # "<pid> <commit> <session's process> <session>"; a waiter of an older engine writes "<pid> <commit> <session>": a
    # third field is the session's process only when a fourth follows or it is a number, as a session id never is.
    { read -r wpid wcommit w3 wsid < "$fd/waiter.pid"; } 2>/dev/null
    [ -n "$wsid" ] || [[ $w3 =~ ^[0-9]+$ ]] || wsid=$w3
    kind=claude
    [[ $mark != fm-*-* ]] || kind=terminal
    expected=$(bash "${BASH_SOURCE[0]%/*}/../conveyor/foreman/waiter.sh" --watchers "$kind" 2>/dev/null) || expected='conveyor limit alerts idle'
    if [[ $wpid =~ ^[0-9]+$ && $wstate = listening ]]; then
      procs=$(p_procs)
      if awk -v p="$wpid" '$1 == p && index($0, "/conveyor/foreman/waiter.sh") { f = 1 } END { exit !f }' <<<"$procs"; then
        live=1
        # Only the waiter knows when a watcher is down: it starts one that exited again after a pause, and gives up
        # on one only past its restarts in an hour (WATCHER DOWN), then names it in watchers.down, as it names each one
        # a held waiter leaves out (CONVEYOR_FOREMAN_DOWN; waiter.sh). So a watcher watchers.down names is down, and
        # any other not running is starting: not started yet, or in the pause before its restart. waiter.ending, which
        # a stop writes with the pid of the waiter it takes over from before its TERM, names a waiter that is ending:
        # while waiter.pid names that pid, each watcher is starting, as the stop starts its own waiter next.
        out='' ending=''
        [ ! -f "$fd/watchers.down" ] || out=$(cat "$fd/watchers.down" 2>/dev/null)
        { read -r ending _ < "$fd/waiter.ending"; } 2>/dev/null
        for w in $expected; do
          s=starting
          if [ "$ending" = "$wpid" ]; then watch="$watch${watch:+ }$w:$s"; continue; fi
          ! grep -qxF "watch-$w.sh" <<<"$out" || s=down
          # The script, or the Python module a ported watcher execs into (its command line then names only the module).
          awk -v p="$wpid" -v n="/watch-$w.sh" -v m="pylib.foreman.watch_${w//-/_} " \
            '$2 == p && (index($0, n) || index($0 " ", m)) { f = 1 } END { exit !f }' <<<"$procs" && s=up
          watch="$watch${watch:+ }$w:$s"
        done
      fi
    fi
    if [ "$live" = 0 ]; then
      for w in $expected; do watch="$watch${watch:+ }$w:down"; done
    fi
    # Since when the watcher is down: with one running, the time watchers.down was last written; with none (so no
    # poller), the start of the outage lib.sh down_since read above, after waiter_state.
    if [ "$live" = 1 ]; then
      since=''; t=''; [ ! -f "$fd/watchers.down" ] || t=$(p_stat "$fd/watchers.down" | cut -d' ' -f2)
      [ -z "$t" ] || since=$(TZ=UTC0 printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$t")
    fi
    cur=$(jq -r '.plugin.commit // empty | strings' .conveyor/project.json 2>/dev/null)
    [ -n "$cur" ] || cur=$(jq -r '.commit // empty | strings' .git/conveyor-engine.json 2>/dev/null)
    limit_note=''
    if [ "$live" = 1 ] && [[ $(grep -F " $wpid Claude limit " "$fd/waiter.log" 2>/dev/null | tail -1) = *" limit unavailable" ]]; then
      limit_note=$'\tClaude limit unavailable'
    fi
    printf 'foreman\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s%s\n' "$mark" "$wpid" "$wcommit" "$wsid" "$live" "$cur" "$watch" "$wstate" "$since" "$limit_note"
  fi
}
[ "$mode" != foreman ] || { foreman_line; exit 0; }
# This machine's host file, else the checkout's committed conveyor/host.json (as the Board reads it).
mine=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json cfg=$here/conveyor/host.json
[ ! -e "$mine" ] || cfg=$mine

# This checkout's folder name, as a record's repo is written: with a build machine, no record's main is a path here,
# and the record of that name is this checkout's, the one doctor names it served by (lib/setup.sh).
name=${here##*/}; name=${name//[^A-Za-z0-9._-]/-}
# Which machine and which checkout, as the Board reads them: hostfile.sh, the one reader of the host file.
got='' ok=1 host='' main='' engine='' target=''
if [ -e "$cfg" ]; then
  got=$(bash "${BASH_SOURCE[0]%/*}/../.claude/scripts/hostfile.sh" "$here"); ok=$?
  { IFS= read -r -d '' host; IFS= read -r -d '' main; IFS= read -r -d '' engine; IFS= read -r -d '' target; } \
    < <(jq -j '(.host // ""), "\u0000", (.main // ""), "\u0000", (.engine // ""), "\u0000", (.target // ""), "\u0000"' <<<"$got" 2>/dev/null)
fi
# The records are the reader's (the one record "project" on main when the file names none); their lanes, which the
# reader does not give, are the host file's record at the same place, as the reader keeps the file's order.
rec=0 fast='' research='' own='' omain='' nrec=0 nmain='' nfast='' nresearch='' nown=''
if [ "$ok" = 0 ]; then
  while IFS= read -r -d '' m && IFS= read -r -d '' f && IFS= read -r -d '' r && IFS= read -r -d '' o; do
    if [ "$m" != "$here" ] && { [[ $m != /* ]] || [ ! "$m" -ef "$here" ]; }; then
      [ "$nrec" = 1 ] || [ "$o" != "$name" ] || nrec=1 nmain=$m nfast=$f nresearch=$r nown=$o
      continue
    fi
    rec=1 fast=$f research=$r own=$o omain=$m
    break
  done < <(jq -j --slurpfile raw "$cfg" 'def w: if type == "string" then . else "" end;
      [$raw[0].records | arrays | .[]] as $l | .records | arrays | to_entries[] | ($l[.key] | objects // {}) as $x | .value
      | (.main | w), "\u0000", ($x.lanes.fast.worktree | w), "\u0000", ($x.lanes.research.worktree | w), "\u0000", (.repo | w), "\u0000"' <<<"$got" 2>/dev/null)
fi
# The snapshots are asked over ssh with a build machine, unless this checkout is a record of the host file or its main.
remote=0; [ "$ok" != 0 ] || [ -z "$target" ] || [ "$rec" = 1 ] || [ "$here" -ef "$main" ] || remote=1
# With them asked over ssh, the record named as this checkout's folder is this checkout's, as the map's is (maprec,
# below); a record whose main is this checkout wins, as then remote is 0. Its lanes are read whatever feed runs. The
# ownat line names the machine and main that own holds for, with any own: Pulse draws a feed's board, which can come
# or change between fetches, with this own only when the feed is of that machine (of the ssh target ownat names, or of
# one machine when it names none, as when this checkout is a record here) and its record of that name is on that
# main (sources.ts boardOfFeed), so it never offers this checkout's keys on a board its actions do not reach. A fetch with own and no ownat line is an older engine's: Pulse gives no keys then.
[ "$remote" = 0 ] || [ "$nrec" = 0 ] || rec=1 fast=$nfast research=$nresearch own=$nown omain=$nmain
# shellcheck disable=SC2088 # the host file's literal ~/ prefix is matched here, not expanded
[[ $fast != "~/"* ]] || fast=$HOME/${fast#"~/"}
# shellcheck disable=SC2088 # likewise
[[ $research != "~/"* ]] || research=$HOME/${research#"~/"}
# Over ssh, one connection to the build machine is kept open for 120 s after its last use (ControlPersist), its
# socket in a folder only this user can open: the next stamp or poll goes through it, with no new login. The socket's
# name is ssh's own %C, a hash of the user, host and port that ssh resolves from its config: a target whose HostName,
# Port or User changes gets a new connection. A socket with no ssh behind it, ssh takes away itself and connects anew
# (ControlMaster=auto). Before each call, a kept connection (`-O check`) must run `true` within 2 s: one whose
# connection is dead (it fails, or does not answer) is stopped (`-O exit`), and the call opens a new one; when it
# cannot be stopped, the call uses no kept connection. The socket folder is conveyor/ssh in the cache folder, else
# /tmp/conveyor-ssh-<user id>: the first that ssh can take as it is and that is this user's own (not a link), made
# open to this user alone from the start (umask 077), not only after its chmod. ssh can
# take a folder of letters, digits and / . _ - only (a space splits its option, and a % or $ is read as a token or a
# name), and of 45 characters at most (the 41 of /%C and the 17 that ssh adds while it makes the socket fill the
# system's socket path). With neither, the call keeps no connection.
sshmux=()
if [ "$remote" = 1 ]; then
  for sockd in "${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/ssh" "/tmp/conveyor-ssh-$UID"; do
    [[ $sockd == /* && $sockd != *[!A-Za-z0-9/._-]* ]] && [ "${#sockd}" -le 45 ] && [ ! -L "$sockd" ] \
      && (umask 077 && mkdir -p "$sockd") 2>/dev/null && [ ! -L "$sockd" ] && [ -O "$sockd" ] && chmod 700 "$sockd" 2>/dev/null || continue
    sshmux=(-o ControlMaster=auto -o ControlPersist=120 -o "ControlPath=$sockd/%C"); break
  done
fi
rssh() { # <seconds> <command> [<ssh option>...]: the command on the build machine, its output and exit status
  local t=$1 c=$2 s0=$SECONDS mux=("${sshmux[@]}"); shift 2
  if [ "${#mux[@]}" -gt 0 ] && timeout -k 1 2 ssh "${mux[@]}" -O check "$target" > /dev/null 2>&1 \
    && ! timeout -k 1 2 ssh -o BatchMode=yes "${mux[@]}" "$target" true > /dev/null 2>&1; then
    timeout -k 1 2 ssh "${mux[@]}" -O exit "$target" > /dev/null 2>&1 || mux=()
  fi
  t=$((t - (SECONDS - s0))); [ "$t" -gt 0 ] || return 124
  timeout -k 2 "$t" ssh -o BatchMode=yes -o ConnectTimeout=5 "$@" "${mux[@]}" "$target" "$c" 2>/dev/null
}
# recat <repo> [<ssh target> <main>]: sets m, the main the host file reads repo at. With a machine (empty for this one)
# and a main, a live feed's card's, where its snapshot was read: only when those are the host file's for that record,
# as the act or the file goes where the host file says. Else the reason on stderr, and return 1. The records are
# hostfile.sh's, each main already a checked path.
recat() {
  m=$(jq -r --arg r "$1" 'first(.records[]? | select(.repo == $r) | .main) // empty' <<<"$got" 2>/dev/null)
  m=${m%"${m##*[!/]}"}
  [ -n "$m" ] || { echo "the host file has no record $1" >&2; return 1; }
  [ $# = 3 ] || return 0
  local want=''; [ "$remote" = 0 ] || want=$target
  [ "$2" = "$want" ] && [ "${3%"${3##*[!/]}"}" = "$m" ] \
    || { echo "the row was read at ${2:-this computer} in $3, and the host file reads $1 at ${want:-this computer} in $m" >&2; return 1; }
}
# act [--from <ssh target> <main>] <repo> <action> [<arg>...]: one action of .claude/dashboard/actions.json, sent as
# the Board sends it. With --from (a live feed's card, or another project's push block: the machine, empty for this one,
# and the main its snapshot was read at), it is sent only when those are the host file's for that record (recat); else exit 1, nothing sent.
# .claude/scripts/control_cli.py, run with the Board's python (dashboard.sh's BOARD_PY) for this checkout's host file,
# checks it and prints the command the Board's server runs for it; that command runs here or over ssh (rssh), as the
# snapshots are asked. Exit 0 with the host's answer on stdout: done. Any other exit: refused or not done, with the
# reason on stderr: control_cli.py's, or the host's (the last line of the command's stderr, as the Board shows it).
# The wait is the one the server gives the action (control_timeout), which control_cli.py --timeout prints first.
if [ "$mode" = act ]; then
  from=() n=2
  # Pulse checks `capabilities` for --from (units-actions.tsx send); older plugins inspect the line below.
  if [ "${1:-}" = --from ]; then n=5; fi
  [ $# -ge "$n" ] || { echo 'usage: units-fetch.sh act [--from <ssh target> <main>] <repo> <action> [<arg>...]' >&2; exit 2; }
  [ "$n" = 2 ] || { from=("$2" "$3"); shift 3; }
  [ -e "$cfg" ] && [ "$ok" = 0 ] || { echo 'units-fetch: conveyor/host.json is missing or not understood; nothing changed' >&2; exit 1; }
  [ "${#from[@]}" = 0 ] || recat "$1" "${from[@]}" || exit 1
  py=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/board-venv/bin/python3
  [ -x "$py" ] || { echo "units-fetch: the Board's python $py is not there: run conveyor.sh setup; nothing changed" >&2; exit 1; }
  repo=$1 act=$2; shift 2
  c=$(CONVEYOR_MAIN=$here "$py" "${BASH_SOURCE[0]%/*}/../.claude/scripts/control_cli.py" --timeout "$act" "$repo" "$@") || exit
  lim=${c%%$'\n'*} c=${c#*$'\n'}
  [[ $lim =~ ^[1-9][0-9]*$ ]] || { echo "units-fetch: control_cli.py gave no time limit for $act (first line: $lim); nothing changed" >&2; exit 1; }
  # The host's shell can be sh: the command goes to bash quoted for any shell, and its stderr is kept apart.
  w="e=\$(mktemp) || exit 1; o=\$(bash -c '${c//\'/\'\\\'\'}' 2> \"\$e\"); r=\$?; if [ \"\$r\" = 0 ]; then printf '%s\\n' \"\$o\"; else tail -n 1 \"\$e\"; fi; rm -f \"\$e\"; exit \"\$r\""
  if [ "$remote" = 0 ]; then out=$(timeout -k 2 "$lim" bash -c "$w"); rc=$?
  else out=$(rssh "$lim" "$w"); rc=$?; fi
  [ "$rc" != 0 ] || { printf '%s\n' "$out"; exit 0; }
  [ "$remote" = 0 ] || [ "$rc" != 255 ] || out="$host did not answer"
  [ "$rc" != 124 ] || out="$host did not finish in time; the change may or may not have been made"
  printf '%s\n' "${out:-$host refused it (exit $rc)}" >&2; exit "$rc"
fi
# file <repo> <card> shot <name>: a picture of a card waiting for a yes, for the Pulse pane's Needs you tab and the
# Chat card (units-actions.tsx readPic, desktop/units-mcp/server.py): name is a PNG screenshot the card kept (the
# snapshot's needsYou.waiting shots, named by its content), in kept/<card>/shots/ of the record's state folder
# (keepshots(), conveyor/lib/push.sh); one over 2 MiB, more than the pane can draw, is refused (exit 3). The file is
# found where the snapshots are asked. Here, it prints the file's path. With a build machine (over ssh by rssh), it
# copies the file to <cache folder>/conveyor/units/<card>/<its name> here, readable by this user only, and prints that
# copy's path. Any other exit: nothing to read, with the reason on stderr. With <ssh target> <main> (a live feed's
# card: the machine, empty for this one, and the main its snapshot was read at), the file is found only when those are
# the host file's for that record.
if [ "$mode" = file ]; then
  [ $# = 4 ] || [ $# = 6 ] || { echo 'usage: units-fetch.sh file <repo> <card> shot <name> [<ssh target> <main>]' >&2; exit 2; }
  repo=$1 card=$2 label=$3 p=$4
  [[ $card =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "not a card id: $card" >&2; exit 2; }
  [ "$label" = shot ] || { echo "not a picture label: $label" >&2; exit 2; }
  [[ $p =~ ^[0-9a-f]{40,64}\.png$ ]] || { echo "not a kept PNG screenshot name: $p" >&2; exit 2; }
  [ -e "$cfg" ] && [ "$ok" = 0 ] || { echo 'conveyor/host.json is missing or not understood' >&2; exit 1; }
  recat "$repo" "${@:5}" || exit 1
  c="m=$(printf %q "$m") p=$(printf %q "$p")"
  c="$c; d=\$(CONVEYOR_MAIN=\$m bash $(printf %q "$engine/conveyor/conveyor.sh") state-dir 2>/dev/null) && [ -n \"\$d\" ] || { echo \"no state folder there\"; exit 3; }; f=\$d/kept/$(printf %q "$card")/shots/\$p"
  c="$c; [ -f \"\$f\" ] || { echo \"no such file there\"; exit 3; }"
  c="$c; [ \"\$(wc -c < \"\$f\")\" -le 2097152 ] || { echo \"the screenshot is over 2 MiB\"; exit 3; }"
  if [ "$remote" = 0 ]; then
    out=$(timeout -k 2 15 bash -c "$c; printf '%s\n' \"\$f\""); rc=$?
    [ "$rc" != 0 ] || { printf '%s\n' "$out"; exit 0; }
  else
    dst=${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/units/$card/${p##*/}
    # This user's only: the folders made here and the copy (a copy an older run left is replaced, below, by mv).
    umask 077
    mkdir -p "${dst%/*}" || { echo "cannot make ${dst%/*}" >&2; exit 1; }
    c="$c; tail -c 2097152 -- \"\$f\""
    # The host's shell can be sh: the command goes to bash quoted for any shell.
    rssh 60 "bash -c '${c//\'/\'\\\'\'}'" > "$dst.part.$$"; rc=$?
    [ "$rc" != 0 ] || { mv -f "$dst.part.$$" "$dst" && printf '%s\n' "$dst"; exit; }
    out=$(head -c 300 "$dst.part.$$"); rm -f "$dst.part.$$"
    [ "$rc" != 255 ] || out="$host did not answer"
  fi
  [ "$rc" != 124 ] || out="$host did not answer in time"
  printf '%s\n' "${out:-exit $rc}" >&2; exit "$rc"
fi
# stamp: the short check. For every record, in one command where the snapshots are asked (over ssh by rssh), a
# checksum of what a card started, a step, a landing or a block changes: the size and last 4 KiB of its cards.jsonl,
# its control.json and the queue (snapgh/issues), in its state folder (`conveyor.sh state-dir`), and its live records
# in its cards folder (lib/paths.sh CARDS: the name kept in the state folder's cards-folder, beside its main): which
# there are (each card's <card>.live and each bug card's proof run, mainrun/<card>.unfixed.live, views.sh proofs()),
# and the step and the card waited on that each card's names, as a step that only a live record writes shows (a fix
# after a GO, a wait, a proof run). A live record's other fields, rewritten as the step runs, are not read.
# Also file keys (p_filekey, lib/portable.sh) for release/run.json and snapghclist() (lib/ghclist.sh: probe,
# release/prep.json, github-checks/*-job.json including future drop-ins, and *-setup.json; never reading logs).
# hooks/units.tsx checks `capabilities` for stamp; older plugins read the next line's text.
if [ "$mode" = stamp ]; then
  [ -e "$cfg" ] && [ "$ok" = 0 ] || { printf 'stamps\tnone\n'; exit 0; }
  # Each record's state folder is kept, on the machine that names it, in a file under its cache folder, with a key of
  # what the engine reads to name the folders and to refuse two checkouts that share one (lib/paths.sh): that
  # machine's host file (its modification time and its file, its links followed), and the folder that each checkout
  # it names (its main, its stateDir, its records' mains) and the records asked here, and each one's conveyor/state,
  # lead to (p_realpath), and the folder each such checkout is, when it is there (cd, as the engine finds it). While
  # the key stays, the next stamp reads the folders there in place of asking the engine once a record; a key that
  # cannot be read keeps none, as with a host file that is there and is not a file, or one that a link above it which
  # leads nowhere hides (the engine reads and refuses both). With no host file there (p_absent, as the engine's
  # nohost() reads it, from the engine's portable.sh; an engine older than this script has none, and the key then
  # takes this script's own, which it sends; the session reads the checkout's conveyor/host.json), the engine
  # reads none and names each checkout's conveyor/state: the key is then the checkouts' folders alone, and a host file
  # made later gives another key. The key is read before the engine is asked, so a change while
  # it names the folders gives the next stamp another key. A host file changed in the second the folders are named
  # keeps none (a later change in that second would keep its time), nor does a folder not named. The file's name is a
  # checksum of the records and the engine asked.
  uk=$(cksum <<<"$got") uk=${uk%% *}
  kc='set -o pipefail; '"$(declare -f p_absent)"'; . "$1" && p_path || exit 1; h=$2; shift 2; { if [ -f "$h" ]; then jq -r "(.main, .stateDir, (.records | arrays | .[] | objects | .main)) | strings" "$h" || exit 1; elif ! p_absent "$h"; then exit 1; fi; printf "%s\n" "$@"; } | while IFS= read -r p; do p_realpath "$p" && p_realpath "$p/conveyor/state" || exit 1; printf "%s\n" "$(cd "$p" 2>/dev/null && pwd -P)"; done | tr "\n" "\t"'
  kc=$(jq -r --arg s "$kc" --arg l "$engine/conveyor/lib/portable.sh" '"bash -c \($s | @sh) _ \($l | @sh) \"$h\" \([.records[].main | @sh] | join(" "))"' <<<"$got")
  pl=$(jq -r --arg l "$engine/conveyor/lib/portable.sh" '". \($l | @sh) && p_path || exit 1; "' <<<"$got")
  sp=$pl$(declare -f p_filekey snapghclist)$'\n''stf() { _d=$1 _c=$2; { [ ! -e "$_c/release/run.json" ] || printf "%s\n" "$_c/release/run.json"; snapghclist "$_d" "$_c"; } | while IFS= read -r _f; do LC_ALL=C p_filekey "$_f"; done; }; nl=$(printf "\n_"); nl=${nl%_}; h=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json; sf=${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/units-dirs-'"$uk"'; hi=$(stat -L -c "%Y %d:%i" "$h" 2>/dev/null || stat -L -f "%m %d:%i" "$h" 2>/dev/null); sk=${hi%% *} sw=1 sn=; ks=$hi/$('"$kc"' 2>/dev/null) || sw=0; sc=$(cat "$sf" 2>/dev/null)$nl; kk=${sc%%"$nl"*} sc=${sc#*"$nl"} su=0; [ "$sw" = 0 ] || [ "$kk" != "$ks" ] || su=1; '
  ss='[ "$su" = 1 ] || [ "$sw" = 0 ] || [ "${sk:-0}" -ge "$(date +%s)" ] || { mkdir -p "${sf%/*}" && printf "%s\n%s" "$ks" "$sn" > "$sf.$$" && mv -f "$sf.$$" "$sf"; } 2>/dev/null; :'
  scmd=$(jq -j --arg e "$engine/conveyor/conveyor.sh" --arg sp "$sp" --arg ss "$ss" '$sp, (.records[]
    | "d=; [ \"$su\" = 0 ] || { d=${sc%%\"$nl\"*}; sc=${sc#*\"$nl\"}; }; [ -n \"$d\" ] || d=$(CONVEYOR_MAIN=\(.main | @sh) bash \($e | @sh) state-dir 2>/dev/null); case $d in \"\"|*\"$nl\"*) sw=0 ;; esac; sn=$sn$d$nl; k=$(head -n 1 \"$d/cards-folder\" 2>/dev/null); case $k in conveyor-cards|conveyor-cards-*) ;; *) k=conveyor-cards ;; esac; c=\(.main | sub("/+$"; "") | sub("/[^/]*$"; "") | @sh)/$k; printf \"%s\\t%s\\n\" \(.repo | @sh) \"$({ wc -c < \"$d/cards.jsonl\"; tail -c 4096 \"$d/cards.jsonl\"; cat \"$d/control.json\" \"$d/snapgh/issues\"; stf \"$d\" \"$c\"; cd \"$c\" && { ls -1 -- *.live mainrun/*.unfixed.live; grep -o -H -E \"[{,].(step|on).:.[^,}]*\" -- *.live; }; } 2>/dev/null | cksum)\"; "), $ss' <<<"$got")
  if [ "$remote" = 0 ]; then out=$(timeout -k 2 10 bash -c "$scmd"); rc=$?; how=local
  # The host's shell can be zsh (macOS default, where NOMATCH aborts on unmatched globs) or sh:
  # run scmd under bash quoted for any shell, as file mode does above.
  else out=$(rssh 10 "bash -c '${scmd//\'/\'\\\'\'}'"); rc=$?; how=ssh; fi
  [ "$rc" = 0 ] || exit 1
  printf 'stamps\t%s\n%s\n' "$how" "$out"; exit 0
fi
printf 'paths\t%s\t%s\t%s\n' "$research" "$HOME" "$own"
# The machine `act` runs on, and the map is read on: the ssh target only when the snapshots are asked over ssh, else
# empty (this machine). The ownat and maphost lines name it.
mssh=''; [ "$remote" = 0 ] || mssh=$target
[ -z "$own" ] || printf 'ownat\t%s\t%s\n' "$mssh" "$omain"
base=$(jq -r '.defaultBranch // "main"' .conveyor/project.json 2>/dev/null) || base=main
if [ "$ok" != 0 ] && [ -e "$cfg" ]; then printf 'fast\tconfig\n'
elif [ "$rec" = 0 ]; then printf 'fast\tnorecord\n'
elif [ -z "$fast" ] || [ ! -e "$fast/.git" ]; then printf 'fast\tnone\n'
else
  br=$(git -C "$fast" rev-parse --abbrev-ref HEAD 2>/dev/null) && n=$(git -C "$fast" rev-list --count "refs/heads/$base..HEAD" 2>/dev/null) \
    && d=$(git -C "$fast" status --porcelain --untracked-files=no 2>/dev/null | wc -l) \
    && printf 'fast\tok\t%s\t%s\t%s\t%s\n' "$br" "$n" "$((d))" "$(git -C "$fast" log --reverse --format=%s "refs/heads/$base..HEAD" 2>/dev/null | head -n 1 | tr '\t' ' ')" \
    || printf 'fast\tunread\n'
fi
foreman_line
# The plugin problems the Foreman noted (conveyor/foreman/stop.sh, one "- " line each in plugin-bugs.md), printed only
# when there is one: pluginbugs <how many> <the file>. A note that already names its issue ("filed as #<n>") is not
# counted, as the Foreman's start-up text does not list it to file (context.py context_notes reads the same test,
# conveyor/foreman/filed-note.ere).
n=0; [ -z "$fd" ] || n=$(grep '^- ' "$fd/plugin-bugs.md" 2>/dev/null | grep -vciEf "${BASH_SOURCE[0]%/*}/../conveyor/foreman/filed-note.ere") || n=0
[ "$n" -eq 0 ] || printf 'pluginbugs\t%s\t%s\n' "$n" "$fd/plugin-bugs.md"
# The test map of this checkout's project (`conveyor.sh testmap`, lib/testmap.sh mapstate()): testmap <its state, one
# JSON object>, printed only in a checkout with Conveyor's project settings, and read where Conveyor runs for it. Here,
# by this copy of Conveyor, unless the snapshots come from a build machine: then that machine's, in the same ssh
# command, of the record named as this checkout's folder (the record doctor names it served by, lib/setup.sh), and none
# when no record has that name. maprec <main> names the main checkout of the record whose feed snapshot carries this
# map (testMap, .claude/scripts/dashboard_stream.py units_snap): Pulse finds that record in the feed by its main, as a
# repo name can name another checkout there (the Board may read another host file, or `{}`, which gives each checkout
# its own record "project"). Here, this checkout; with a build machine, the main of the record named as this checkout's
# folder. maphost <ssh target> follows it: where this fetch reads the map, the host file's ssh target when the
# snapshots are asked over ssh, else empty (this machine, even when the host file names a target: this checkout is
# then a record, and its map is read here). Pulse takes the feed's map only from a feed of that same machine: one
# whose ssh target is that target, or, when it is empty, a feed of one machine (local), as the feed file is this
# machine's. The host names are not compared: one machine can have two names, and two machines can keep a checkout at
# the same path. When the host file is not understood, neither line is printed. With the feed (`feed <its
# units-feed.json>`), the feed file is read: when the feed is of another machine (a feed of an older Board, which
# names no ssh target, is one when the map comes over ssh), no maprec line is printed and the map is asked as with no
# feed. Else a record there whose main is that one
# (here, or one that is this same folder) is named by its main as the feed gives it, and when that record's stream is live
# (its own live, else the feed's stream.live for an older Board; a down stream keeps an old snapshot), the record is not in its stream.rebuilding (a rebuild that timed out
# keeps an old snapshot too), the feed is of one machine or the record is clocked (its readAt is on the Board's clock:
# Pulse dates the feed's map by it, hooks/sources.ts boardOfFeed) and that record's snapshot has a testMap, the map is
# not asked in feed mode: Pulse reads it in that snapshot. Else it is asked as with no feed.
tmcmd='' mmain='' skip=0 mrl='' tml=''
if [ -f .conveyor/project.json ] && [ "$ok" = 0 ]; then
  if [ "$remote" = 0 ]; then mmain=$here
  else mmain=$(jq -r --arg n "$name" 'first(.records[]? | select(.repo == $n) | .main) // empty' <<<"$got" 2>/dev/null); fi
  # The feed's first fields say which machine it is of: local (1 or 0), then its ssh target ("" when it names none),
  # as the Board's stream wrote them from hostfile.sh; then its records, read only when it is this machine's.
  { [ "$mode" != feed ] && [ "$mode" != map ]; } || [ -z "$mmain" ] || {
    fl=0 fs=''; IFS= read -r -d '' fl; IFS= read -r -d '' fs
    if [ -z "$mssh" ]; then [ "$fl" = 1 ]; else [ "$fs" = "$mssh" ]; fi || mmain=''
    [ -z "$mmain" ] || while IFS= read -r -d '' m && IFS= read -r -d '' s; do
      [ "$m" = "$mmain" ] || { [ "$remote" = 0 ] && [ "$m" -ef "$here" ]; } || continue
      mmain=$m skip=$s; break
    done
  } < <(jq -j '(.stream.live == true) as $l | (.local == true) as $o | [.stream.rebuilding[]? | objects | .repo] as $k
    | (if $o then 1 else 0 end), "\u0000", ([.ssh] | map(strings | select(test("^[^[:cntrl:]]+$"))) | first // ""), "\u0000",
      (.records[]? | select(.main | type == "string" and test("^/[^[:cntrl:]]*$"))
      | .main, "\u0000", (if (if has("live") then .live == true else $l end) and ($o or .clocked == true) and (.repo as $r | $k | index([$r]) | not) and (.snap.testMap | type) == "object" then 1 else 0 end), "\u0000")' "$feedf" 2>/dev/null)
  [[ ! $mmain =~ ^/[^[:cntrl:]]*$ ]] || mrl=$(printf 'maprec\t%s\nmaphost\t%s' "$mmain" "$mssh")
  # Map mode prints them below, once it knows whether it has the map.
  [ -z "$mrl" ] || [ "$mode" = map ] || printf '%s\n' "$mrl"
fi
if [ "$skip" = 1 ] && [ "$mode" != map ]; then :
elif [ -f .conveyor/project.json ] && [ "$remote" = 0 ]; then
  tm=$(CONVEYOR_MAIN=$here timeout -k 2 20 bash "${BASH_SOURCE[0]%/*}/../conveyor/conveyor.sh" testmap 2>/dev/null) \
    && [[ $tm == '{'* ]] && tml=$(printf 'testmap\t%s' "$tm")
  [ -z "$tml" ] || [ "$mode" = map ] || printf '%s\n' "$tml"
elif [ -f .conveyor/project.json ]; then
  tmcmd=$(jq -j --arg e "$engine/conveyor/conveyor.sh" --arg n "$name" 'first(.records[] | select(.repo == $n))
    | "tm=$(CONVEYOR_MAIN=\(.main | @sh) bash \($e | @sh) testmap 2>/dev/null) && case $tm in \"{\"*) printf \"testmap\\t%s\\n\" \"$tm\" ;; esac; "' <<<"$got" 2>/dev/null)
fi
if [ "$mode" = map ]; then
  [ -z "$tmcmd" ] || tml=$(rssh 20 "$tmcmd" | awk '/^testmap\t/ && !n++')
  # The record and its machine, printed only with the map read here: map mode reads it even when the feed carries it,
  # both for an older fetch that names no machine its own map was read on and for one that prints maphost but skips
  # reading an undated feed map (hooks/units.tsx collect()).
  [ -z "$mrl" ] || [ -z "$tml" ] || printf '%s\n' "$mrl"
  [ -z "$tml" ] || printf '%s\n' "$tml"
  exit 0
fi
# The project runs an old engine on this machine, where its hooks run (`conveyor.sh take stale`, lib/install.sh
# stalenote(): no remote is read): engine <the line>, only when it does.
if [ -f .conveyor/project.json ]; then
  en=$(CONVEYOR_MAIN=$here timeout -k 2 20 bash "${BASH_SOURCE[0]%/*}/../conveyor/conveyor.sh" take stale 2>/dev/null) \
    && [ -n "$en" ] && printf 'engine\t%s\n' "${en//$'\t'/ }"
fi
if [ "$mode" = feed ]; then
  [ -z "$tmcmd" ] || rssh 20 "$tmcmd" | grep -m1 '^testmap'$'\t'
  printf 'host\t\tfeed\t0\n'; exit 0
fi

[ -e "$cfg" ] || { printf 'host\t\tnofile\t0\t%s\t%s\n' "$mine" "$cfg"; exit 0; }
[ "$ok" = 0 ] || { printf 'host\t%s\tconfig\t0\n' "$host"; exit 0; }
# Every name and path is quoted for the shell (@sh), here or on the host. A record `fresh` names is asked for
# `snapshot --live --fresh`: its state changed since the kept snapshot may have been built, which a plain read would print.
[ "$mode" = fresh ] || set --
# Each snapshot is cut, on the machine that makes it, to the parts /pulse and the pane draw (hooks/sources.ts parseRecord; the same
# cut as units_snap in .claude/scripts/dashboard_stream.py, less its testMap: here the testmap line above gives it):
# the rest, the Tests page's history above all, grows without end and made the fetch too slow and too big to read. A snapshot that jq cannot cut prints null, as a failed one does.
# Of metrics it keeps rates.h24, rates.d7, projection and steps, each window (and its prev) less costly, and rates less heat:
# the METRICS lines draw neither (they draw stepSec as the time in each step and totals.perLanded as by model). Of
# control it keeps order, the pins that put the follow-up cards to build next in pick order, and mode, which gives the
# Actions tab Pause, Resume and Stop now.
# Of fullTest it keeps command and running for Push landed and Run full test suite. Only when runs is an array does it
# send runs to signal that the engine writes suiteStarted (hooks/sources.ts suiteStarts), keeping only {kind, started,
# sha, time} for release entries (for fullTestSuiteEnd on older SSH hosts without suiteEnded) and [] otherwise. Of release it keeps tag,
# for Release without tests, and drafts, the release notes drafts in the state folder, which give it Release notes <version>.
# Of pushedCards it keeps the rows the pane counts (hooks/sources.ts prCardsOf): those of the open landing pull request
# (health.landingPr with no merged time: its number, or a card it carried), each cut to card and pr. Every row whole,
# its landed line about 35 KB, went past Pulse's size cap, and the pushes of other pull requests are never drawn.
view='def win: if type == "object" then del(.costly) | if (.prev | type) == "object" then .prev |= win else . end else . end;
  with_entries(select(.key | IN("repoUrl", "health", "needsYou", "belt", "landed", "landedCount", "queue", "cost", "awaitingDeploy", "suites", "snapshotAt", "snapshotEvery", "summaryBuilding", "snapshotFailed", "recordsNow", "open", "declined", "declinedRest", "testSkip", "metrics", "pushedCards", "control", "fullTest", "release")))
  | if (.control | type) == "object" then .control |= with_entries(select(.key | IN("order", "mode"))) else . end
  | if (.release | type) == "object" then .release |= with_entries(select(.key | IN("tag", "drafts"))) else . end
  | if (.fullTest | type) == "object" then .fullTest |=
      (with_entries(select(.key | IN("command", "running"))) + if (.runs | type) == "array" then {runs: (.runs | map(select(type == "object" and .kind == "release" and all(.started, .sha, .time; type == "string" and length > 0)) | {kind, started, sha, time}))} else {} end) else . end
  | if (.metrics | type) == "object" then .metrics |= (with_entries(select(.key | IN("rates", "projection", "steps")))
      | if (.rates | type) == "object" then .rates |= (with_entries(select(.key | IN("h24", "d7"))) | map_values(win)) else del(.rates) end) else del(.metrics) end
  | if (.open | type) == "object" then .open |= with_entries(select(.key | IN("umbrellas", "held"))) else . end
  | if (.recordsNow | type) == "object" then .recordsNow |= {building, waitingCount} else . end
  | ([.health | objects | .landingPr | objects | select(.merged == null)] | first) as $lp
  | if (.pushedCards | type) == "array" then .pushedCards |= map(select(type == "object" and $lp != null
      and ((($lp.number | type) == "number" and .pr == $lp.number) or (.card as $c | any($lp.carried | arrays | .[]; . == $c)))) | {card, pr}) else . end
  | reduce ("declined", "declinedRest") as $k (.; if (.[$k] | type) == "array" then .[$k] |= map(select(type == "object" and .by == "judge") | {id, by, time}) else . end)'
# Every record's snapshot is cut in one jq run: the records go to it as <repo> US <snapshot, empty when it failed> US <origin URL> US <optional resolved repoUrl> RS
# (control characters that JSON text never holds), and it prints <repo> <its cut snapshot> a line, with repoUrl set from origin
# when the snapshot omits it (for remote CI commit links without a run URL or landing PR). The cut runs in a
# bash that has taken the engine's PATH (p_path in conveyor/lib/portable.sh): on macOS the jq the engine needs is
# Homebrew's, and an ssh command's PATH has no Homebrew folder.
# shellcheck disable=SC2016 # $1/$2 expand on the target host inside bash -c (remote over rssh, or local when remote=0)
rurl_snip='HERE=$1 MAIN=$2; u=$(git -C "$MAIN" remote get-url origin 2>/dev/null | tr -d "\000-\037") || u=""; printf "%s\037" "$u"; ( . "$HERE/lib/portable.sh" >/dev/null 2>&1 && p_path; { [ ! -f "$MAIN/.conveyor/project.json" ] || . "$HERE/lib/packread.sh" >/dev/null 2>&1; } && . "$HERE/lib/ghremote.sh" >/dev/null 2>&1 && p=$(ghparse "$u") && [ -n "$p" ] && printf "https://%s" "$(printf "%s" "$p" | tr "\t" "/")" ); :'
pass="$GHSLUGJQ"'split("\u001e")[:-1][] | split("\u001f") | (((.[3] // "") | if test("^https://") then . else null end) // ((.[2] // "") | ghurl)) as $ru | "\(.[0])\t\(.[1] // "" | try (fromjson | '"$view"' | if (.repoUrl // "") == "" and $ru != null then .repoUrl = $ru else . end | tojson) catch "null")"'
cutc='. "$1" && p_path && jq -R -r -s --arg ghre "$3" "$2"'
cmd=$(jq -j --arg e "$engine/conveyor/conveyor.sh" --arg ed "$engine/conveyor" --arg l "$engine/conveyor/lib/portable.sh" --arg rs "$rurl_snip" --arg v "$pass" --arg g "$GHURLRE" --arg c "$cutc" '$ARGS.positional as $f
  | "{ :; ", (.records[] | "printf \"%s\\037\" \(.repo | @sh); s=$(CONVEYOR_MAIN=\(.main | @sh) bash \($e | @sh) snapshot --live\(.repo as $r | if any($f[]; . == $r) then " --fresh" else "" end) 2>/dev/null) && printf \"%s\" \"$s\"; printf \"\\037\"; bash -c \($rs | @sh) _ \($ed | @sh) \(.main | @sh) 2>/dev/null || printf \"\\037\"; printf \"\\036\"; "),
    "} | bash -c \($c | @sh) _ \($l | @sh) \($v | @sh) \($g | @sh); "' --args "$@" <<<"$got")
if [ "$remote" = 0 ]; then out=$(timeout -k 2 50 bash -c "$cmd"); rc=$?; how=local
else out=$(rssh 50 "$tmcmd$cmd" -o ServerAliveInterval=15 -o ServerAliveCountMax=4); rc=$?; how=ssh
  # The build machine's testmap line comes first, and goes before the host line, as parseFetch reads it.
  if [ -n "$tmcmd" ] && [[ $out == testmap$'\t'* ]]; then printf '%s\n' "${out%%$'\n'*}"; [[ $out == *$'\n'* ]] && out=${out#*$'\n'} || out=''; fi
fi
jq -r --arg s "$mssh" '.records[] | "recordat\t\(.repo)\t\($s)\t\(.main)"' <<<"$got"
printf 'host\t%s\t%s\t%s\n%s\n' "$host" "$how" "$rc" "$out"
