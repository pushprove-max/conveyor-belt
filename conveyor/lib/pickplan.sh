# SPDX-License-Identifier: Apache-2.0
# The pick in two passes (pickrun(), lib/pick.sh), so that no card's record write waits on a GitHub read. What stays
# true: the commit, under the card records' lock, decides only on what it reads there (the card records, the record of
# the cards with no GitHub issue, the control record, the release run); the plan, outside the lock, gives it nothing
# but GitHub's answers. The plan (PICKPASS plan) makes the pick's reads (the release limit, the queue: upnext(); the
# cards with no GitHub issue: testpick() with TCKEEP, which asks GitHub for review follow-ups' parent issues,
# tcparents(), and for other repositories' issues, farstates(); under a pause, the release's notes card, pausepick(),
# lib/relfix.sh; beyond the cap, BEYOND, the Tests page cards of the red files), each gh call it makes kept (ghplan(),
# below). The holds of the open issues it was given (adopt(), rehold()) are saved first, in a lockedfor step of their
# own, with the places of kept texts read from GitHub before it (relrevs(), lib/relfix.sh). The commit (PICKPASS
# commit) then runs the whole pick again under the lock (lockedfor, LOCKLIMIT seconds at most), each gh call answered
# from the plan's: a candidate picked, held or shut since the plan, and a rule, cap, lane, pause, spend stop or
# release limit changed since, are read so there, and the next candidate is picked. A gh call the plan did not make
# (the commit's readings ask GitHub something new) is not made: it fails, the commit picks nothing (ghmissed()) and
# the pick plans once more; after a second such commit nothing is picked and the turn ends (wait). The commit gives no
# card back under the lock: it reads each card due to be given back as given back (testpick(), lib/testaction.sh), and
# their lines move out after it, in a lockedfor step of their own (tcback()). A caller that holds the lock (LOCKHELD:
# `locked pick`) runs the pick whole, there.
# The picks of one loop turn share a plan (PICKTURN, the turn's folder: turnpicks(), lib/pick.sh): a pick given the
# same arguments and ONLY as the plan kept there commits on it at once, with no plan of its own; a commit that lacked a
# read plans again, as above. The open issues count by their numbers only: the same-file check's `Depends on` line
# (overlap(), lib/pick.sh) changes a body during the turn, and the commit reads that body from its own arguments (its
# released sum moved with it: relkeep()). A pick of the now list (NOWONLY) or beyond the cap (BEYOND) plans its own.
pick() { # [retried or ""] [the weekly limit reading's percent] [the open issues, as asked() gives them] [the control record the reading was taken for]
  [ -z "${LOCKHELD:-}" ] || { pickrun "$@"; return; }
  local d r rc t=2 k='' kept=''
  : >> "$STATE" || return 1 # the card records, made as the lock makes them (lockedfor): the plan's check() reads them first
  if [ -n "${PICKTURN:-}" ] && [ -d "$PICKTURN" ] && [ -z "${NOWONLY:-}${BEYOND:-}" ] && k=$(jq -c 'map(.number)' <<<"${3:-[]}" 2>/dev/null) && k=$(printf '%s\0' "${ONLY:-}" "${1:-}" "${2:-}" "${4:-}" "$k" | p_sha256) && [ -n "$k" ]; then
    d=$PICKTURN/plan; [ ! -e "$d/key" ] || [ "$(cat "$d/key" 2>/dev/null)" != "$k" ] || kept=1
    [ -n "$kept" ] || { rm -rf "$d" && mkdir "$d" && ghplan "$d"; } || { rm -rf "$d"; echo "conveyor: the pick's folder for its GitHub reads could not be made; nothing is picked" >&2; return 1; }
  else k=''; d=$(mktemp -d) && ghplan "$d" || { rm -rf "${d:-}"; echo "conveyor: the pick's folder for its GitHub reads could not be made; nothing is picked" >&2; return 1; }; fi
  while [ "$t" -gt 0 ]; do
    rm -rf "$d/missed" "$d/back" "$d/day" || break
    if [ -n "$kept" ]; then kept='' r=plan # the turn's plan: this pick plans only when its commit lacks a read
    else
      t=$((t - 1)); rm -rf "$d/key" "$d/reads" && mkdir "$d/reads" || break
      r=$(PATH=$d/bin:$PATH GHPLAN=$d GHPLANMODE=record PICKPASS=plan pickrun "$@") || { rm -rf "$d"; return 1; }
      [ -z "$k" ] || [ "$r" != plan ] || printf '%s\n' "$k" > "$d/key" || :
    fi
    if [ "$r" = plan ]; then # DAYSPENT: the commit prices the day once, under the lock, not from the turn's reading (dayspent(), lib/records.sh)
      r=$(PATH=$d/bin:$PATH GHPLAN=$d GHPLANMODE=replay PICKPASS=commit PICKBACKF=$d/back DAYSPENT=$d/day lockedfor pick fresh pickrun "$@"); rc=$?
      [ ! -e "$d/missed" ] || { [ "$rc" = 0 ] && [ -n "$r" ] && [ "$r" != wait ]; } || { r=again rc=0; } # a read it lacked: what the commit chose without it is not the pick's
      [ ! -s "$d/back" ] || [ "$r" = stale ] || [ "$r" = again ] || lockedfor "the pick's give-backs" tcback "$(cat "$d/back")" > /dev/null || : # only after a commit that asked for a card with no GitHub issue (testpick())
      [ "$r" != again ] || continue
    else rc=0; fi
    [ -n "$k" ] || rm -rf "$d"; [ -z "$r" ] || printf '%s\n' "$r"; return "$rc"
  done
  rm -rf "$d"; echo "conveyor: the pick's commit needed a GitHub read its plan had not made, twice (its candidates changed during each plan); nothing is picked, and the next turn plans again" >&2; echo wait
}
# The gh the pick's passes find first on PATH (pick(), above), written to <folder>/bin: with GHPLANMODE record it runs
# the gh found before (GHREAL) and keeps its answer (its output, its errors and its status) under <folder>/reads, by
# the sum of its arguments (ghplanned()); with replay it gives the answer kept, and for a call with none it asks GitHub
# nothing: it leaves <folder>/missed and fails.
ghplan() { # <folder>
  local g s
  g=$(type -P gh) || g=''; s=$(cd "${BASH_SOURCE[0]%/*}" && pwd) || return 1
  mkdir -p "$1/bin" && printf '#!/usr/bin/env bash\nGHREAL=%q\n. %q && . %q && ghplanned "$@"\n' "$g" "$s/portable.sh" "$s/pickplan.sh" > "$1/bin/gh" && chmod +x "$1/bin/gh"
}
ghplanned() { # <gh arguments>; in the gh ghplan() writes: GHREAL, GHPLAN (the folder) and GHPLANMODE
  local f rc
  f=$(printf '%s\0' "$@" | p_sha256) && [ -n "$f" ] || exit 1; f=$GHPLAN/reads/$f
  if [ "${GHPLANMODE:-}" = replay ]; then
    [ -e "$f.rc" ] || { : > "$GHPLAN/missed"; echo "conveyor: the pick's plan did not ask GitHub \`gh ${*:0:200}\`, so its commit under the card records' lock does not; the pick plans again" >&2; exit 1; }
    cat "$f.out" && cat "$f.err" >&2; exit "$(cat "$f.rc")"
  fi
  [ -n "$GHREAL" ] || { echo "conveyor: gh is not on PATH" >&2; exit 127; }
  "$GHREAL" "$@" > "$f.$$.out" 2> "$f.$$.err"; rc=$?
  cat "$f.$$.out"; cat "$f.$$.err" >&2
  mv -f "$f.$$.out" "$f.out" && mv -f "$f.$$.err" "$f.err" && echo "$rc" > "$f.$$.rc" && mv -f "$f.$$.rc" "$f.rc"
  exit "$rc"
}
# The commit asked gh something its plan did not (ghplanned()): it picks nothing, and pick() plans again.
ghmissed() { [ "${GHPLANMODE:-}" = replay ] && [ -e "$GHPLAN/missed" ]; }
# The pick's holds of the open issues it was given (adopt(), lib/control.sh; rehold(), lib/pick.sh), saved; with put,
# the places of kept texts the plan read from GitHub are kept, and none is read (relrevs(), lib/relfix.sh).
pickholds() { adopt "$1" "${2:-}" && rehold "$1" "${3:-}"; } # <open issues json> [<the control record the loop's turn read before them>] [put]
# The key of an upnext() call: its arguments and every variable besides the records that it reads, set in <variable>.
upkey() { # <variable> <upnext()'s arguments>
  printf -v "$1" '%s\n' "${ONLY:-}" "${RELONLY:-}" "${READ:-}" "${UPREC:-}" "${UPOLD:-}" "${3:-}" "${4:-}" "${5:-}" "$2"
}
tckept() { [ -n "$1" ] && [ "${TCKEPT%%$'\n'*}" = "$1" ] && printf '%s\n' "${TCKEPT#*$'\n'}"; } # <key>: the reading of the cards with no GitHub issue pick() keeps (TCKEPT, testpick()) less its key line, when its key is <key>; else false
# testpick()'s ask, in the pick's commit (PICKBACKF, pick()), for its give-backs after it, as it would give them back
# (tcback()): tcfirst()'s keep written to PICKBACKF, null, or under a pause its release limit's cards. None in a look.
pickbackf() { [ -z "${PICKBACKF:-}" ] || [ -n "${TCPROBE:-}${TCKEEP:-}" ] || { if [ -z "${PAUSEONLY:-}" ]; then echo null; else jq -ce '.cards | arrays' <<<"${RELONLY:-null}" 2>/dev/null || echo '[]'; fi; } > "$PICKBACKF"; }
# testpick()'s give-backs (lib/testaction.sh), after the commit of a pick that asked it for a card (its keep, written
# to PICKBACKF), under the card records' lock and the record's: the commit reads each card due to be given back as
# given back, as the same-file check's look does, and may pick its entry again. Here the lines move out (retry()):
# first of each card an entry gave back that still has them, its last end a block (one the commit picked again: a
# part's wait on a shut sibling, depBlocks, as partfree() gives it back); then each card blocked the first time
# (tcfirst(), lib/partwait.sh, with <keep>; not in a run limited by --only, as testpick() gives none back there); then,
# but under a pause (a keep that is not null), each part whose shut sibling has landed since (partfree()), and each
# part waiting on a sibling shut without landing is blocked (partshut()).
tcback() { # <keep: tcfirst()'s, a json list or null>
  local lock rec have c k l
  [ -s "$TACARDS" ] || return 0
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the Tests page's cards could not be locked; its cards due to be given back wait for a later pick" >&2; return 1; }
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) && l=$(stdb ask issue cards 0) && have=$l$'\n'$(endedrecs) || { exec {lock}>&-; return 1; }
  while read -r c k; do
    [ -n "$c" ] || continue
    if [ -z "$k" ]; then tcretry "$c"; elif DEPBACK=1 retry "$c" > /dev/null 2>&1; then echo "conveyor: card $c waited on a shut sibling, which has landed since: it is given back" >&2; fi
  done < <(printf '%s\n%s\n' "$rec" "$l" | jq -Rrn "$CARDENDS"'input | fromjson as $r | cardends as $end
    | $r[] | (.depBlocks // []) as $d | (.was // [])[] | strings | select($end[.].step == "blocked") | if IN($d[]) then "\(.) dep" else . end')
  [ -n "${ONLY:-}" ] || for c in $(tcfirst "$rec" "$have" "$1"); do tcretry "$c"; done
  [ "$1" != null ] || { have=$(stdb ask issue cards 0 && echo && endedrecs) && have=$(partfree "$rec" "$have") && partshut "$rec" "$have" > /dev/null; }
  exec {lock}>&-
}
# In pickrun() (lib/pick.sh), for PICKEMPTY: true when no issue is ready (<the queue's lines>, its u) and, but in a pick
# of retried, no card with no GitHub issue is either, whatever lane would take it (testpick() looking only, TCPROBE):
# Tests page cards that no free lane takes are no empty queue. False when that look fails.
pickempty() { # <the queue's lines> <the open issues json> [retried or ""]
  local k
  [ -z "${1//[[:space:]]/}" ] || return 1
  [ -n "${3:-}" ] || [ ! -s "${TACARDS:-}" ] || { k=$(TCPROBE=1 testpick "$2") && [ -z "$k" ]; }
}
