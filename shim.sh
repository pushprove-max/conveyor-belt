#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The plugin's shim (plan docs/plans/conveyor-plugin-2026-11-10.md, section 7). Claude Code runs whichever copy of the
# plugin it installed, possibly auto-updated; a plugin hook or skill calls this with a path inside the plugin, and it
# runs that path from the install of the project's engine, never from this copy: the commit the project's pack pins,
# or, for a pack that follows the plugin's main, the project's current engine on this machine (the newest commit taken
# here, in the main checkout's git folder: lib/install.sh, take()). A machine that has taken none takes one first,
# with this copy's engine (a hook starts that take and does not wait for it). On a machine that has, it starts a take
# of main with that engine once a minute at most, beside the hook and never waited for, so a machine that runs hooks
# and commands but no loop moves with main too:
# the hook runs on the engine it has, and a later one on the commit taken. Otherwise it only resolves (from a cache of
# 30 seconds when it can, below) and execs; the hook `waiter.sh --check` it may end first (waitercheck, below).
# import.sh places it at the plugin's top as shim.sh.
# A plugin hook (hooks/hooks.json sets CONVEYOR_HOOK=1) must never cost a session its tools, as the plugin is on in
# every project of its user: outside a Conveyor project (no git checkout, or no .conveyor/project.json) it does
# nothing, and in one whose engine cannot be found it runs no guard and says so once a session, not on each call.
# Usage: shim.sh <path in the plugin> [<arg>...]
set -uo pipefail
[ $# -ge 1 ] || { echo "usage: shim.sh <path in the plugin> [<arg>...]" >&2; exit 2; }
# Every git the shim and the hook it runs start reads core.fsmonitor=false (conveyor/lib/nofsmonitor.sh): with a
# monitor daemon that hung, a git in a card worktree stalled (issue #2556 records a `git write-tree`), and a guard whose
# git stalls so waits past the hook's 30 s limit, and Claude Code blocks the call with no reason. A count that is not a number is left as it is: git then refuses each call, and a hook does
# nothing (below).
here=.; [[ ${BASH_SOURCE[0]} != */* ]] || here=${BASH_SOURCE[0]%/*}
. "$here/conveyor/lib/nofsmonitor.sh" 2>/dev/null && nofsmonitor
top=${CONVEYOR_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null)}}
# waitercheck: the hook `waiter.sh --check` (each tool call and prompt of every session runs it) ends here, before the
# shim reads the pack or runs the engine, when it has nothing to do; else it returns and the hook goes on. The session
# is the input's session_id, read only as its first key in its first 256 bytes (a tool's output in the rest can be
# large, and a "session_id" further on may be one of a tool's input). The Foreman's folder is CONVEYOR_FOREMAN_DIR,
# else the one the session's file in the machine's index of marked sessions names (MARKS in conveyor/foreman/marks.sh;
# the claim writes it before the mark): a session with no file is marked in no folder. The hook ends as waiter.sh
# would end at once: the session has no file and is no launcher's (CONVEYOR_FOREMAN), once the engine the project runs
# is found, has marks.sh and waiter.sh of an engine with marks.sh checked the session (saved per session, not per
# engine) since its last claim on an older engine
# (noindex, below: an older engine writes no index, so its waiter.sh decides); the folder has no mark (session)
# while the session is no launcher's; its mark names no session or another; or a waiter holds waiter.lock and the
# session's process waiter.pid names is alive. Anything else (an input that does not start with its session_id, a lock
# flock cannot read) goes on to waiter.sh, with the input whole, which decides. Ending is safe outside a Conveyor
# project too, where the hook does nothing (below).
# headsid: reads the hook input's first 256 bytes into pre, and its session_id, when it is the first key there, into
# sid (empty else). The caller gives the input back: exec < <(printf '%s' "$pre"; exec cat).
headsid() {
  pre='' sid=''
  IFS= read -r -N 256 pre || :
  [[ $pre =~ ^\{[[:space:]]*\"session_id\"[[:space:]]*:[[:space:]]*\"([A-Za-z0-9_-]{1,128})\" ]] && sid=${BASH_REMATCH[1]}
  return 0
}
waitercheck() {
  local fd=${CONVEYOR_FOREMAN_DIR:-} marks=${XDG_STATE_HOME:-$HOME/.local/state}/conveyor/foreman-marks pre sid s='' osp
  headsid
  if [ -z "$fd" ] && [ -n "$sid" ]; then
    if [ -e "$marks/$sid" ]; then
      { IFS= read -r fd < "$marks/$sid"; } 2>/dev/null; [[ $fd == /* ]] || fd=''
    elif [ "${CONVEYOR_FOREMAN:-}" != 1 ]; then noindex=$sid; fi
  fi
  if [ -n "$fd" ]; then
    # As waiter.sh's foreman() reads the mark: its first word; no mark is the Foreman only in a launcher's session.
    if [ -e "$fd/session" ]; then
      read -r s _ < "$fd/session" 2>/dev/null
      [ -n "$s" ] && { [ -z "$sid" ] || [ "$s" = "$sid" ]; } || exit 0
    elif [ "${CONVEYOR_FOREMAN:-}" != 1 ]; then exit 0; fi
    # flock -n exits 1 when another holds the lock; any other status (no flock on the PATH) says nothing.
    if [ -e "$fd/waiter.lock" ] && { flock -n "$fd/waiter.lock" true 2>/dev/null; [ $? = 1 ]; } \
      && { read -r _ _ osp _ < "$fd/waiter.pid"; } 2>/dev/null && [[ $osp =~ ^[0-9]+$ ]] && kill -0 "$osp" 2>/dev/null; then
      exit 0
    fi
  fi
  exec < <(printf '%s' "$pre"; exec cat)
}
noindex=''
[ -z "${CONVEYOR_HOOK:-}" ] || [ $# != 2 ] || [ "$1" != conveyor/foreman/waiter.sh ] || [ "$2" != --check ] || waitercheck
pack=$top/.conveyor/project.json
# A lane (the research lane's hooks name it, CONVEYOR_LANE; the fast lane has its push refusal in its own config,
# lib/lane.sh laneseal) made by the first setup, before the pack was committed, has no pack of its own: its project's
# pack is the main checkout's. Bug (issue 1641): its start and guards were skipped there. A lane made earlier and
# never moved to newer main has a pack of its own, but an old one (no plugin commit or follow): a lane reads the main
# checkout's pack always, which the loop and the Foreman read. Bug (issue 1907): its start and guards were off there.
# A card's worktree keeps its own pack.
if [ -n "$top" ] && { [ -n "${CONVEYOR_LANE:-}" ] \
  || { gd=$(git -C "$top" rev-parse --path-format=absolute --git-dir 2>/dev/null) \
    && [ -f "$gd/config.worktree" ] \
    && [ "$(git -C "$top" config --file "$gd/config.worktree" --get protocol.allow 2>/dev/null)" = never ]; }; }; then
  pack=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && pack=${pack%/.git}/.conveyor/project.json
fi
if [ -n "${CONVEYOR_HOOK:-}" ]; then
  [ -n "$top" ] && [ -f "$pack" ] && git -C "$top" rev-parse --git-dir >/dev/null 2>&1 || exit 0
fi
# off <message>: the engine cannot be found. A skill's call fails with the message; a hook's passes, and the first
# in a session (the session_id of its input) shows the user one line.
off() {
  [ -n "${CONVEYOR_HOOK:-}" ] || { echo "conveyor: $1" >&2; exit 1; }
  local sid seen
  sid=$(jq -r '.session_id // empty' 2>/dev/null) && [[ $sid =~ ^[A-Za-z0-9_-]{1,128}$ ]] || exit 0
  seen=${TMPDIR:-/tmp}/conveyor-guards-off.$(id -u)
  # set -C: the file is made only if it is not there, so of the hooks a tool call runs side by side, one speaks.
  # The folder is made here, one level under TMPDIR, so its mode applies to it; a hook beside this one may make it.
  { mkdir -m 700 "$seen" 2>/dev/null || [ -d "$seen" ]; } && (set -C; : > "$seen/$sid") 2>/dev/null || exit 0
  jq -cn '{systemMessage: "Conveyor'"'"'s guards are off in this project until /conveyor-belt:setup installs its commit"}'
  exit 0
}
versions=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions
# The resolution cache: a call that found its version folder keeps what it read (the commit, the main checkout and
# whether the pack follows the plugin's main) for 30 seconds, so a warm call (each tool call runs several hooks) runs
# no jq. One file for each checkout and lane (a hash of $top, CONVEYOR_LANE and the pack read, as a lane reads another pack), in a
# folder of this user's alone in /dev/shm (CONVEYOR_TEST_SHM names another folder, for a test), or in TMPDIR where
# there is none (macOS). The file's time is the time its call began: a pack or engine record written since is newer
# (-nt), and the file is not read. The Foreman's pinned hooks (CONVEYOR_PIN) read no cache and keep none.
now=${EPOCHSECONDS:-$(date +%s)}; cache=''; hit=''; follow=0; look=''
if [ -n "$top" ] && [ -z "${CONVEYOR_PIN:-}" ]; then
  cache=${CONVEYOR_TEST_SHM:-/dev/shm}; { [ -d "$cache" ] && [ -w "$cache" ]; } || cache=${TMPDIR:-/tmp}
  # The pack read is in the key too: a fast lane sealed (or unsealed) since reads another pack with the same $top.
  key=$(printf '%s\n%s\n%s' "$top" "${CONVEYOR_LANE:-}" "$pack" | cksum) && cache=$cache/conveyor-shim.$EUID/${key// /-} || cache=''
fi
# ownfolder <folder>: true when the folder (not a link) is this user's and no other user can write in it, so no one
# else can put or swap a file there between a check and a read. A folder made first by another user is never used.
ownfolder() { [ -O "$1" ] && [ ! -L "$1" ] && [ -n "$(find "$1" -maxdepth 0 -type d ! -perm -020 ! -perm -002 2>/dev/null)" ]; }
# cached: the cache file's commit, main checkout and follow, set when the file and its folder are this user's alone, of
# the last 30 seconds, older than the pack and the engine record, and its version folder is there; else fails.
cached() {
  local t c m w
  [ -n "$cache" ] && [ -f "$cache" ] && [ ! -L "$cache" ] && [ -O "$cache" ] && ownfolder "${cache%/*}" \
    && [ -f "$pack" ] && [ ! "$pack" -nt "$cache" ] || return 1
  { IFS= read -r t && IFS= read -r c && IFS= read -r m && IFS= read -r w; } < "$cache" || return 1
  [[ $t =~ ^[0-9]+$ && $c =~ ^[0-9a-f]{40}$ && $w =~ ^[01]$ ]] && [ "$t" -le "$now" ] && [ $((now - t)) -lt 30 ] \
    && [ -d "$versions/$c" ] || return 1
  [ -z "$m" ] || [ ! "$m/.git/conveyor-engine.json" -nt "$cache" ] || return 1
  [ "$w" = 0 ] || { [ -n "$m" ] && [ -f "$m/.git/conveyor-engine.json" ]; } || return 1
  commit=$c main=$m follow=$w
}
cached && hit=1
follow_ref='' pin_mode='' pin_err=''
if [ -z "$hit" ]; then
  . "$here/conveyor/lib/pluginpin.sh" || off "cannot load $here/conveyor/lib/pluginpin.sh"
  pluginpin "$pack" pin_mode commit follow_ref pin_err || off "$pin_err"
  [ "$pin_mode" != follow ] || follow=1
  # The project's main checkout (empty outside a git checkout): the command run below works on it, not on the version
  # folder it runs from, which has no .git (CONVEYOR_MAIN, lib/paths.sh).
  main=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && main=${main%/.git} || main=''
fi
if [ "$follow" = 1 ]; then
  [ -n "$main" ] || off "$top is no git checkout: its engine cannot be found"
  engine() { jq -r '.commit // empty' "$main/.git/conveyor-engine.json" 2>/dev/null; }
  [ -n "$hit" ] || commit=$(engine)
  # The hooks that set CONVEYOR_PIN (the Foreman's two SessionStart hooks, which together make its context) run on one
  # engine: the first to read the engine record keeps its commit for the session (the session_id of its input) for a
  # minute, as a file made with ln, which only one of them can make; each then reads it. A take that publishes
  # between their two reads would else run `rules` on one engine and `start --rules-apart` on the other, so the
  # Foreman starts with no rules, or with them twice. The input is read here and given back to the engine's command.
  if [ -n "${CONVEYOR_PIN:-}" ]; then
    input=$(cat); exec < <(printf '%s' "$input")
    sid=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)
    if [[ $sid =~ ^[A-Za-z0-9_-]{1,128}$ ]]; then
      # The pins are in the project's git folder, beside the engine record: whoever can write there can name the engine
      # already. A folder in TMPDIR has a name that others can guess, and one made first by another user would turn the
      # pin off (or name the engine) for every Foreman hook of this user.
      pins=$main/.git/conveyor-engine-pins; pin=$pins/$sid
      if mkdir -p "$pins" 2>/dev/null; then
        # A pin over a minute old is a session's earlier start, never this one's: every such pin is removed (sessions
        # of other ids leave theirs), never the other hook's new one.
        find "$pins" -type f -mmin +1 -delete 2>/dev/null
        # An engine record that names no commit is pinned too (as `none`): the second hook then also finds none, not the
        # commit a take published between the two.
        tmp=$(mktemp "$pin.XXXXXX") && printf '%s' "${commit:-none}" > "$tmp" && ln "$tmp" "$pin" 2>/dev/null; rm -f "$tmp"
        pinned=$(cat "$pin" 2>/dev/null)
        if [[ $pinned =~ ^[0-9a-f]{40}$ ]]; then commit=$pinned; elif [ "$pinned" = none ]; then commit=''; fi
      fi
    fi
  fi
  # The take's output goes on stderr, as a hook's stdout is read by Claude Code; it reads nothing of the hook's stdin,
  # which is the hook's own input.
  # When this machine last looked at the plugin's main (the file's time): a take is started once a minute at most.
  look=$main/.git/conveyor-engine.look
  first=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/conveyor/conveyor.sh
  # The log of the takes started beside a hook, next to the engine record (ENGINELOG, lib/paths.sh): one JSON line a
  # take, the last 10 kept, and before them the newest that worked when none of them did: {time, by (the commit whose engine ran it, or "plugin copy"), exit, output (its last 2000
  # characters), note}. doctor, the Foreman's start and Pulse read it (stalenote(), lib/install.sh).
  log=$main/.git/conveyor-engine.log
  # logged <conveyor.sh> <by> [<note>] [wait]: one take by that engine, kept in the log; returns its exit code. With
  # wait (the plugin copy's take only), it waits for a take that runs now, not ending at once. Its output goes to a
  # file, not a pipe: a Board the take starts again keeps the take's streams open after the take ends.
  logged() {
    local o rc t
    # Sweep .out.* files left by killed takes once older than 24 h (well above take's 600 s waits).
    find -H "${log%/*}" -maxdepth 1 -type f -name "${log##*/}.out.*" -mmin +1440 -delete 2>/dev/null || :
    o=$(mktemp "$log.out.XXXXXX") || return 1
    CONVEYOR_MAIN=$main bash "$1" take ${4:+"$4"} < /dev/null > "$o" 2>&1; rc=$?
    # The newest take that worked is kept even when 10 failures came after it: the stale-engine line names its time.
    t=$(mktemp "$log.XXXXXX") && { { [ ! -f "$log" ] || jq -cnR '[inputs | fromjson? | objects] | ([.[] | select(.exit == 0)] | last) as $ok
        | .[-9:] | (if $ok != null and all(.[]; .exit != 0) then [$ok] + . else . end)[]' "$log"; } || :
      jq -cn --arg by "$2" --argjson rc "$rc" --rawfile out "$o" --arg n "${3:-}" \
        '{time: (now | todate), by: $by, exit: $rc, output: $out[-2000:]} + (if $n == "" then {} else {note: $n} end)'
    } > "$t" && mv "$t" "$log" || rm -f "$t"
    rm -f "$o"; return "$rc"
  }
  # bgtake <conveyor.sh> <by>: that take beside the hook, never waited for, with every stream away from the hook's,
  # which Claude Code reads and waits on. When it fails and is not the plugin copy's own, the plugin copy's take runs
  # next (the newest take code on this machine, which mends a fault in an old engine's own take) and the log says so.
  bgtake() {
    ( trap '' HUP
      logged "$1" "$2" || [ "$1" -ef "$first" ] || logged "$first" "plugin copy" "the take by $2 failed, so the plugin copy's take ran"
    ) < /dev/null > /dev/null 2>&1 &
  }
  # A hook never waits for that first take (its lock and GitHub can take longer than the hook's timeout): it starts
  # the take beside it, once a minute at most, and runs with the guards off until the take ends.
  if [ -z "$commit" ] && [ -n "${CONVEYOR_HOOK:-}" ]; then
    if [ -z "$(find "$look" -mmin -1 2>/dev/null)" ] && touch "$look"; then
      bgtake "$first" "plugin copy"
    fi
  elif [ -z "$commit" ]; then
    touch "$look"; CONVEYOR_MAIN=$main bash "$first" take wait < /dev/null >&2; commit=$(engine)
  fi
  [ -n "$commit" ] || off "this project follows the plugin's ${follow_ref:-$(jq -r .plugin.follow "$pack")} and has taken no commit of it on this machine; run /conveyor-belt:setup"
fi
# A pin names a version folder, so only a full commit id may: anything else could name a path outside versions/.
[[ $commit =~ ^[0-9a-f]{40}$ ]] || off "this project pins no Conveyor Belt commit; run /conveyor-belt:setup"
dir=$versions/$commit
# A following project's taken commit whose install is gone (removed by a prune, or by hand) is repaired, not run with
# the guards off: the plugin copy's take runs here, waited for, which takes the newest commit the pack follows or
# installs the taken one again, and the command runs on what it took. Once repaired, the next call finds it installed, so this
# says so once.
if [ -n "$look" ] && [ ! -e "$dir" ]; then
  touch "$look"; logged "$first" "plugin copy" "the project's commit $commit was not installed, so the plugin copy's take ran in the foreground" wait
  was=$commit; commit=$(engine)
  [[ $commit =~ ^[0-9a-f]{40}$ ]] && dir=${dir%/*}/$commit && [ -f "$dir/$1" ] \
    && echo "conveyor: the project's Conveyor commit $was was not installed; the plugin's ${follow_ref:-$(jq -r .plugin.follow "$pack")} was taken again, and this runs on $commit" >&2
fi
# Pins from before the guard move have the same hooks under .claude/hooks.
if [ -n "${CONVEYOR_HOOK:-}" ] && [[ $1 == conveyor/guards/*.sh ]] && [ ! -f "$dir/$1" ]; then
  set -- ".claude/hooks/${1#conveyor/guards/}" "${@:2}"
fi
# An installed commit (its conveyor/conveyor.sh is there) with no such path is older than this plugin copy, which names
# a hook or skill the commit has not got: that commit runs no such guard, and every guard it has still runs, so a hook
# passes with no notice (bug: it said the guards were off), and a skill fails with what is missing.
if [ ! -f "$dir/$1" ] && [ -f "$dir/conveyor/conveyor.sh" ]; then
  [ -z "${CONVEYOR_HOOK:-}" ] || exit 0
  if [ "$follow" = 1 ]; then echo "conveyor: the project's Conveyor commit $commit has no $1; it comes with a newer commit of the plugin's ${follow_ref:-$(jq -r .plugin.follow "$pack")}, which the loop takes once it is published" >&2
  else echo "conveyor: the project's Conveyor commit $commit has no $1; set plugin.commit in .conveyor/project.json to a newer commit that has it" >&2; fi
  exit 1
fi
[ -f "$dir/$1" ] || off "the project's Conveyor commit $commit is not installed; run /conveyor-belt:setup"
# This resolution is kept for the next call (cached()), the file's time set back to the second this call began, so a
# pack or engine record written while it ran is newer than it.
if [ -z "$hit" ] && [ -n "$cache" ]; then
  { mkdir -m 700 "${cache%/*}" 2>/dev/null || [ -d "${cache%/*}" ]; } && ownfolder "${cache%/*}" \
    && printf -v stamp '%(%Y%m%d%H%M.%S)T' "$now" && printf '%s\n' "$now" "$commit" "$main" "$follow" > "$cache.$$" \
    && touch -t "$stamp" "$cache.$$" && mv -f "$cache.$$" "$cache" || rm -f "$cache.$$"
fi
# noindex (waitercheck): the id of a session with no file in the index of marked sessions. An engine with marks.sh
# writes that file at each claim, and its waiter.sh at each run for a session an older engine marked, so the hook
# ends here; an older engine never writes it, so its waiter.sh decides. Bug: the shim ended every such hook, and a
# Foreman of a project pinned to an older engine never had its dead waiter started again until the turn ended.
# The hook ends here only when the session has a file in checked: an engine with marks.sh ran its waiter.sh --check
# for the session with no index file, and that run exited 0 (its waiter.sh indexes a mark an older engine wrote
# before then, or the session is no Foreman). With no file, the shim runs waiter.sh and writes the file once it exits
# 0 (tocheck, below). So a missing file costs one waiter.sh run, and never ends a hook that must go on. Bugs: the shim
# ended the hook unless a file said the session was claimed on an older engine, so a Foreman claimed before the shim
# kept such files, or whose file the sweep took away, had its hooks ended here until the turn ended.
# A claim (commands/foreman.md: foreman.sh claim <session id>) on an older engine takes away the session's file, and
# so do the older engine's hooks `foreman.sh start` (a /clear in the marked session) and `foreman.sh words` (the role
# accepted in words), for their session (the input's session_id), whether or not the hook claimed.
# Each start hook (on any engine) takes away the files of checked, and of foreman-oldclaim (the folder an older shim
# kept), that find -mtime +7 matches: not written for 8 full days on Linux, or for over 7 days on macOS. Bug: every
# session left a file that nothing took away.
checked=${XDG_STATE_HOME:-$HOME/.local/state}/conveyor/foreman-checked tocheck='' cleared='' rules_sync=''
if [ -n "${CONVEYOR_HOOK:-}" ] && [ $# -ge 2 ] && [ "$1" = conveyor/foreman/foreman.sh ] && [ "$2" = start ]; then
  for f in "$checked" "${checked%/*}/foreman-oldclaim"; do [ ! -d "$f" ] || find "$f" -type f -mtime +7 -delete 2>/dev/null || :; done
fi
if [ -n "${CONVEYOR_HOOK:-}" ] && [ $# -eq 2 ] && [ "$1" = conveyor/foreman/foreman.sh ] && [ "$2" = words ] \
  && [ -f "$dir/conveyor/foreman/owner-rules.md" ] && [ -f "$here/conveyor/foreman/foreman.sh" ] \
  && ! [ "$dir" -ef "$here" ] \
  && ! grep -q 'include_sent=defer_path is None' "$dir/conveyor/pylib/foreman/context.py" 2>/dev/null; then
  rules_sync=1
fi
if [ ! -f "$dir/conveyor/foreman/marks.sh" ]; then
  claimer=''
  if [ $# -ge 3 ] && [ "$1" = conveyor/foreman/foreman.sh ] && [ "$2" = claim ]; then claimer=$3
  elif [ -n "${CONVEYOR_HOOK:-}" ] && [ $# -ge 2 ] && [ "$1" = conveyor/foreman/foreman.sh ] && { [ "$2" = start ] || [ "$2" = words ]; }; then
    headsid; exec < <(printf '%s' "$pre"; exec cat); claimer=$sid
  fi
  [[ ! $claimer =~ ^[A-Za-z0-9_-]{1,128}$ ]] || { cleared=$claimer; rm -f "$checked/$claimer" 2>/dev/null; } || :
elif [ -n "${noindex:-}" ]; then
  [ ! -e "$checked/$noindex" ] || exit 0
  tocheck=$noindex
fi
# A following project's take of main, by its current engine (bgtake): its outcome is in the engine record (refused:
# Needs you on the Board) and in the log.
if [ -n "$look" ] && [ -f "$dir/conveyor/conveyor.sh" ] && [ -z "$(find "$look" -mmin -1 2>/dev/null)" ] && touch "$look"; then
  bgtake "$dir/conveyor/conveyor.sh" "$commit"
fi
# The path must stay inside the version folder once resolved, so neither a .. segment nor a symlink escapes it.
# lint-traps: shim.sh does not source portable.sh, and [ -f "$dir/$1" ] above already checked that both paths exist
real=$(realpath "$dir/$1") && root=$(realpath "$dir") && [[ $real == "$root"/* ]] \
  || { echo "conveyor: the path $1 leaves the plugin" >&2; exit 2; }
# A main checkout the caller names is kept.
[ -z "$main" ] || export CONVEYOR_MAIN=${CONVEYOR_MAIN:-$main}
# tocheck: waiter.sh runs as a child, so the session's file in checked is written only after it exits 0. It is
# written as a pending file (<id>.<pid>) made before waiter.sh starts, and renamed only if it is still there.
# cleared: a claim on an older engine runs as a child, and takes away the session's pending files and then its file
# once the claim wrote its mark. Bug: the prompt hooks `foreman.sh words` and `waiter.sh --check` run at once; when
# the pin moved between them, the check could run waiter.sh before the older engine's mark was written and keep the
# file after the claim took it away, so the session's next hooks ended here.
if [ -n "$tocheck" ]; then
  pend=$checked/$tocheck.$$
  { mkdir -p "$checked" && : > "$pend"; } 2>/dev/null || pend=''
  "$dir/$1" "${@:2}"; rc=$?
  [ -z "$pend" ] || { [ "$rc" = 0 ] && mv "$pend" "$checked/$tocheck"; } 2>/dev/null || rm -f "$pend" 2>/dev/null || :
  exit "$rc"
fi
if [ -n "$rules_sync" ]; then
  input=$(cat)
  out=$(printf '%s' "$input" | "$dir/$1" "${@:2}"); rc=$?
  if [ -n "$cleared" ]; then
    rm -f "$checked/$cleared".* 2>/dev/null; rm -f "$checked/$cleared" 2>/dev/null || :
  fi
  if [ "$rc" = 0 ] && ! { [ -n "$out" ] && jq -e '.hookSpecificOutput.additionalContext | strings | length > 0' <<<"$out" >/dev/null 2>&1; }; then
    rsid=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)
    if [[ $rsid =~ ^[A-Za-z0-9_-]{1,128}$ ]] && [ -n "$top" ] && [ -n "$main" ] \
      && top_r=$(cd "$top" 2>/dev/null && pwd -P) && main_r=$(cd "$main" 2>/dev/null && pwd -P) \
      && [ "$top_r" = "$main_r" ] && [ -f "$main/.conveyor/project.json" ]; then
      # Older pinned engines (before #4979 or its revert fix) cannot deliver reverted owner rules on words.
      upd=$(bash "$here/conveyor/foreman/foreman.sh" rules-update "$rsid" \
        --rules-file "$dir/conveyor/foreman/owner-rules.md" --if-tracked --wait) || :
      if [ -n "$upd" ]; then
        if [ -z "$out" ]; then
          out=$(jq -cn --arg c "$upd" '{hookSpecificOutput:{hookEventName:"UserPromptSubmit",additionalContext:$c}}')
        elif merged=$(jq -c --arg c "$upd" 'if type == "object" and (.hookSpecificOutput | type) == "object" then .hookSpecificOutput.additionalContext = $c else . end' <<<"$out" 2>/dev/null); then
          out=$merged
        fi
      fi
    fi
  fi
  [ -z "$out" ] || printf '%s\n' "$out"
  exit "$rc"
fi
if [ -n "$cleared" ]; then
  "$dir/$1" "${@:2}"; rc=$?
  rm -f "$checked/$cleared".* 2>/dev/null; rm -f "$checked/$cleared" 2>/dev/null || :
  exit "$rc"
fi
exec "$dir/$1" "${@:2}"
