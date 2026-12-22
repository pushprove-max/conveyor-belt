# SPDX-License-Identifier: Apache-2.0
# The pick in two passes (pickrun(), lib/pick.sh), so that no card's record write waits on a GitHub read or on a
# reading of the queue. What stays true: the plan (PICKPASS plan), outside the card records' lock, reads the pick's
# candidates in their order and keeps them for its commit (planput(), below): the queue (upnext()); the cards with no
# GitHub issue (testpick() with TCKEEP, which asks GitHub for review follow-ups' parent issues, tcparents(), and for
# other repositories' issues, farstates(); under a pause, the release's notes card, pausepick(), lib/relfix.sh; beyond
# the cap, BEYOND, the Tests page cards of the red files); the kinds they queue for the lanes (lanequeue(),
# lib/cardlanes.sh); the control record it read, and what the card records said of each open issue and each card of
# the record of the cards with no GitHub issue before those reads (planstamp()). Each gh call it makes is kept
# (ghplan(), below). The holds of the open issues it was given (adopt(), rehold()) are saved first, in a lockedfor
# step of their own, with the places of kept texts read from GitHub before it (relrevs(), lib/relfix.sh). The commit
# (PICKPASS commit), under the lock (lockedfor, LOCKLIMIT seconds at most), reads the cap, the lanes, the pause, the
# spend stop and the release limit again, and builds no list again: it calls neither upnext() nor testpick(). It takes
# the plan's candidates in their order, and checks each against what it reads there (planissue(), plancard()): the card
# records, the record of the cards with no GitHub issue, the control record and the release run. One picked, held or
# shut since the plan is passed over, and the next one is checked; after 3 candidates fail that check, the commit picks
# nothing and the pick plans again, outside the lock. A gh call the plan did not make, or a reading it did not keep
# (the commit went another way than the plan), is not made: it fails, the commit picks nothing (ghmissed()) and the
# pick plans again too. After a second plan whose commit finds it stale so, nothing is picked and the turn ends (wait).
# The commit gives no card back under the lock: the plan reads each card due to be given back as given back
# (testpick(), lib/testaction.sh), the commit may pick its entry again, and their lines move out after it, in a
# lockedfor step of their own (tcback()). A caller that holds the lock (LOCKHELD: `locked pick`) runs the pick whole,
# there.
# The picks of one loop turn share a plan (PICKTURN, the turn's folder: turnpicks(), lib/pick.sh), one for each set of
# arguments and ONLY, kept side by side (the urgent pick's and the pick's below the cap: bug, each threw the other's
# away and planned again): a pick given the same arguments and ONLY as a plan kept there commits on it at once, with
# no plan of its own. The retried mode is no part of that set: a plan made for "" serves a `pick retried` too (bug:
# `run <n>` planned again at its last card, `left` 0), whose commit takes only its retried issues (pickq()) and plans
# again when it needs another reading of it (planget()); a plan made for retried does not serve "". A commit that
# finds the plan stale (a candidate check, or a `control order` since: planorder()) plans again, as above. A candidate an earlier commit of the turn took, on any of its plans (plantook()), is
# passed over, and counts as no failed candidate; nor does it queue its kind for the lanes (plankinds()). The open
# issues count by their numbers only: the same-file check's `Depends on` line (overlap(), lib/pick.sh) changes a body
# during the turn (its released sum moved with it: relkeep()), and the commit's check fails an issue whose body it was
# given is not the plan's (planissue()), which may now wait on another. A pick of the now list (NOWONLY) or beyond the
# cap (BEYOND) plans its own. After a wake (PLANONLY, turnpicks(), lib/pick.sh) a pick commits on the turn's plan alone:
# with none kept, or a commit that finds it stale, it picks nothing and plans nothing; only a pick of the now list
# still plans its own.
pick() { # [retried or ""] [the weekly limit reading's percent] [the open issues, as asked() gives them] [the control record the reading was taken for]
  [ -z "${LOCKHELD:-}" ] || { pickrun "$@"; return; }
  local d r rc t=2 k='' kept='' m
  : >> "$STATE" || return 1 # the card records, made as the lock makes them (lockedfor): the plan's check() reads them first
  if [ -n "${PICKTURN:-}" ] && [ -d "$PICKTURN" ] && [ -z "${NOWONLY:-}${BEYOND:-}${REDFIRST:-}" ] && k=$(jq -c 'map(.number)' <<<"${3:-[]}" 2>/dev/null) && k=$(printf '%s\0' "${ONLY:-}" "${2:-}" "${4:-}" "$k" | p_sha256) && [ -n "$k" ]; then
    d=$PICKTURN/plan.$k; [ ! -e "$d/key" ] || [ "$(cat "$d/key" 2>/dev/null)" != "$k" ] || ! { m=$(cat "$d/mode" 2>/dev/null) && { [ "$m" = "${1:-}" ] || [ -z "$m" ]; }; } || kept=1
    [ -n "$kept" ] || [ -z "${PLANONLY:-}" ] || return 0
    [ -n "$kept" ] || { rm -rf "$d" && mkdir "$d" && ghplan "$d"; } || { rm -rf "$d"; echo "conveyor: the pick's folder for its GitHub reads could not be made; nothing is picked" >&2; return 1; }
  else [ -z "${PLANONLY:-}" ] || [ -n "${NOWONLY:-}" ] || return 0
    k=''; d=$(mktemp -d) && ghplan "$d" || { rm -rf "${d:-}"; echo "conveyor: the pick's folder for its GitHub reads could not be made; nothing is picked" >&2; return 1; }; fi
  while [ "$t" -gt 0 ]; do
    rm -rf "$d/missed" "$d/back" "$d/day" "$d/failed" || break
    if [ -n "$kept" ]; then kept='' r=plan # the turn's plan: this pick plans only when its commit finds it stale
    else
      t=$((t - 1)); rm -rf "$d/key" "$d/reads" && mkdir "$d/reads" || break
      r=$(PATH=$d/bin:$PATH GHPLAN=$d GHPLANMODE=record PICKPASS=plan pickrun "$@") || { rm -rf "$d"; return 1; }
      [ -z "$k" ] || [ "$r" != plan ] || { printf '%s\n' "${1:-}" > "$d/mode" && printf '%s\n' "$k" > "$d/key"; } || :
    fi
    if [ "$r" = plan ]; then # DAYSPENT: the commit prices the day once, under the lock, not from the turn's reading (dayspent(), lib/records.sh)
      r=$(PATH=$d/bin:$PATH GHPLAN=$d GHPLANMODE=replay PICKPASS=commit PLANMODE=${1:-} PICKBACKF=$d/back DAYSPENT=$d/day lockedfor pick fresh pickrun "$@"); rc=$?
      [ ! -e "$d/missed" ] || { [ "$rc" = 0 ] && [ -n "$r" ] && [ "$r" != wait ]; } || { r=again rc=0; } # a read it lacked: what the commit chose without it is not the pick's
      [ ! -s "$d/back" ] || [ "$r" = stale ] || [ "$r" = again ] || lockedfor "the pick's give-backs" tcback "$(cat "$d/back")" "$(sed -n 3p "$d/reads/pick.tc" 2>/dev/null)" > /dev/null || : # only after a commit that asked for a card with no GitHub issue (testpick())
      if [ "$r" = again ] && [ -n "$k" ] && [ -n "${PLANONLY:-}" ]; then rm -f "$d/key"; return 0; fi # after a wake the turn's plan is not made again: stale, it ends the turn's picks
      [ "$r" != again ] || continue
    else rc=0; fi
    [ -n "$k" ] || rm -rf "$d"; [ -z "$r" ] || printf '%s\n' "$r"; return "$rc"
  done
  rm -rf "$d"; echo "conveyor: the pick's commit found its plan stale twice (a GitHub read or a reading its plan had not made, or 3 of its candidates picked, held or shut since it); nothing is picked, and the next turn plans again" >&2; echo wait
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
# The plan's readings for its commit, in the plan's folder (GHPLAN: <folder>/reads, made again for each plan), each by
# its name: ctl, issues and lines (planstamp()), up (the queue, upnext()), tc (testpick()'s reading, TCKEEP; tcpause under a
# pause, PAUSEONLY: pausepick(), lib/relfix.sh, and pickrun()'s pick of a red release's fix cards, lib/pick.sh), kinds and upkinds (lanequeue(), lib/cardlanes.sh), onlywait
# (pickonly()) and took (plantook()). planput keeps one in the plan alone.
planput() { [ "${PICKPASS:-}" != plan ] || [ -z "${GHPLAN:-}" ] || printf '%s\n' "$2" > "$GHPLAN/reads/pick.$1"; } # <name> <text>
# The commit's read of the plan's reading <name>. One the plan did not keep (the commit went another way than the plan)
# fails as a gh call the plan did not make (ghmissed()): the pick plans again. So does any reading but the queue (up)
# and its issues' kinds (upkinds, which planupretried() cuts to the retried issues) of a turn's plan made for ""
# (mode) that a `pick retried` commits on (PLANMODE): those it reads hang on the mode.
planget() { # <name>
  [ "$1" = up ] || [ "$1" = upkinds ] || [ "$1" = upretried ] || [ ! -e "$GHPLAN/mode" ] || [ "$(cat "$GHPLAN/mode" 2>/dev/null)" = "${PLANMODE-}" ] || { : > "$GHPLAN/missed"; echo "conveyor: the pick's plan was made for another mode, so its commit does not read its reading $1; the pick plans again" >&2; return 1; }
  [ ! -e "$GHPLAN/reads/pick.$1" ] || { cat "$GHPLAN/reads/pick.$1"; return; }
  : > "$GHPLAN/missed"; echo "conveyor: the pick's plan did not keep its reading $1, so its commit under the card records' lock does not read it; the pick plans again" >&2; return 1
}
# Reads the queue once in upread() (lib/pick.sh) for pickread() and locked --only picks: sets UPKEPT/UPKEY, UPALL/UPALLKEY
# when ONLY is set (so pickonly() reuses it without a second read), UPLANE/UPLANEKEY when LANEMODE/LANEONLY differ (so
# lanequeue() reuses it without a second read), and saves pick.up and (in a "" plan) pick.upretried (the retried issues
# ranked without non-retried waiters).
# shellcheck disable=SC2034 # UPKEPT, UPKEY, UPALL, UPALLKEY, UPLANE, UPLANEKEY are pickrun()'s locals, read by upnext()
upplanread() { # <open issues json> <retried or "">
  local ua='' ur='' ul='' lo=${LANEONLY:-} lm=${LANEMODE:-} out r o=${ONLY:-}
  [ -z "$o" ] || ua=1
  [ "${PICKPASS:-}" != plan ] || [ -n "$2" ] || ur=1
  [ -z "${LANEMODE+x}" ] || { [ "$lo" = "$o" ] && [ "$lm" = "$2" ]; } || ul=1
  out=$(UPREAD_ALL=$ua UPREAD_RET=$ur UPREAD_LN=$ul UPREAD_LONLY=${lo:-null} UPREAD_LMODE=$lm upread "$1" "$2") || return 1
  { IFS= read -r UPKEPT
    [ -z "$ua" ] || IFS= read -r UPALL
    [ -z "$ur" ] || IFS= read -r r
    [ -z "$ul" ] || IFS= read -r UPLANE
  } <<<"$out"
  upkey UPKEY "$1" "$2"
  [ -z "$ua" ] || upkey UPALLKEY "$1" "$2" all
  [ -z "$ul" ] || { ONLY=$lo; upkey UPLANEKEY "$1" "$lm"; ONLY=$o; }
  planput up "$UPKEPT" && { [ -z "$ur" ] || planput upretried "$r"; }
}
# The queue (upnext(), lib/pick.sh) and the pick of a card with no GitHub issue (testpick(), lib/testaction.sh): in the
# pick's commit, the plan's (planget() up, of the same issues, less the issues the turn took on it: plantook();
# tcplanned()), never read again. Asked in the retried mode on a turn's plan made for "", ordered by the plan's
# retried ranking (upretried, ranked without non-retried waiters) so a non-retried issue waiting on one does not boost
# it ahead of an older retried issue.
pickq() { # <upnext()'s arguments>
  local u r=null
  if [ "${PICKPASS:-}" != commit ]; then upnext "$@"; return; fi
  u=$(planget up) || return 1
  if [ "${2:-}" = retried ] && [ -e "$GHPLAN/mode" ] && [ -z "$(cat "$GHPLAN/mode" 2>/dev/null)" ]; then
    r=$(planget upretried) || return 1
  fi
  jq -c --arg t "$(cat "$(plantookf)" 2>/dev/null)" --arg m "${2:-}" --argjson r "$r" '($t | split("\n")) as $t
    | if $r != null then (INDEX(.number | tostring)) as $by | [$r[] | tostring | select(IN($t[]) | not) | $by[.] // empty]
      else map(select(.number | tostring | IN($t[]) | not) | select($m != "retried" or .again)) end' <<<"$u"
}
# The lanes' reading (lanequeue(), lib/cardlanes.sh) of a `pick retried` commit with no LANEMODE: the plan's
# "<issue> <kind>" lines (upkinds) of its retried issues alone, in the retried ranking (upretried when committing on a
# plan made for ""; upkinds as-is on a plan made for retried). Keeps pick.up off argv so large queues do not hit ARG_MAX.
planupretried() {
  local r l
  l=$(planget upkinds) || return 1
  if [ ! -e "$GHPLAN/mode" ] || [ -n "$(cat "$GHPLAN/mode" 2>/dev/null)" ]; then [ -z "$l" ] || printf '%s\n' "$l"; return 0; fi
  r=$(planget upretried) || return 1
  jq -Rrn --argjson r "$r" '([inputs | select(. != "") | split(" ") | {(.[0]): .[1]}] | add // {}) as $k
    | $r[] | tostring | select($k[.] != null) | "\(.) \($k[.])"' <<<"$l"
}
tcq() { if [ "${PICKPASS:-}" = commit ]; then tcplanned "$@"; else testpick "$@"; fi; } # <testpick()'s arguments>
# A run limited by --only (ONLY) that picks nothing hears `wait` (pickrun()) when an issue of its list is held, waits or
# waits for approval before its build (or for the owner's yes on its benefit, NOBENEFIT), and is not excluded or stuck:
# upnext() of the whole list. The plan keeps the answer (onlywait), which its commit reads.
pickonly() { # <open issues json> <retried or "">
  [ "${PICKPASS:-}" != commit ] || { [ "$(planget onlywait)" = 1 ]; return; }
  upnext "$1" "$2" all | jq -e --arg nb "$NOBENEFIT" 'any(.[]; (.rule == null or .rule == $nb) and (.stuck | not) and (.hold or .waits != [] or .before or .rule == $nb))' >/dev/null
}
# What the card records say of a candidate, as the commit compares it with the plan's: its lines' card, step and time.
PLANSUM='def plansum: map([.card, .step, .time]) | sort;'
# In the plan, before its reads: the control record it reads (ctl), <the open issues> (issues), and what the card
# records say (lines) of each of them (by number) and of each card the record of the cards with no GitHub issue names
# ("c:<card>"), and of that card in the retried file ("r:<card>").
planstamp() { # <the open issues json> <the control record>
  local tc l r c
  local -a cids=() q=()
  [ "${PICKPASS:-}" = plan ] || return 0
  tc=$(jq -c '[.cards[]? | .card | strings]' "${TACARDS:-}" 2>/dev/null) || tc='[]'
  planput ctl "$2" && planput issues "${1:-[]}" && l=$(stdb ask lines cards) || return 1
  if [ "$tc" = '[]' ]; then
    r='{}'
  elif pickhist_live; then
    mapfile -t cids < <(jq -r 'unique[]' <<<"$tc")
    for c in "${cids[@]}"; do
      [ ${#q[@]} = 0 ] || q+=(--)
      q+=(pickcard retried "$c")
    done
    r=$(stdb ask "${q[@]}") || return 1
    r=$(printf '%s\n' "$r" | jq -Rcn --argjson cs "$(jq -c 'unique' <<<"$tc")" '
      [inputs | fromjson] as $rows
      | [$cs, $rows] | transpose | map(select(.[1] != []) | {key: "r:\(.[0])", value: .[1]}) | from_entries') || return 1
  else
    r=$(olds) && r=$(jq -Rcn --argjson tc "$tc" "$PLANSUM"'[inputs | fromjson? | objects]
      | map(select(.card | IN($tc[]))) | group_by(.card) | map({key: "r:\(.[0].card)", value: plansum}) | from_entries' <<<"$r") || return 1
  fi
  l=$(jq -Rcn --slurpfile i <(printf '%s' "${1:-[]}") --argjson tc "$tc" --slurpfile r <(printf '%s' "$r") "$PLANSUM"'[inputs | fromjson? | objects] as $l
    | [$i[0][]?.number | tostring] as $n
    | ($l | map(select(.issue | tostring | IN($n[]))) | group_by(.issue) | map({key: (.[0].issue | tostring), value: plansum}) | from_entries)
      + ($l | map(select(.card | IN($tc[]))) | group_by(.card) | map({key: "c:\(.[0].card)", value: plansum}) | from_entries)
      + $r[0]' <<<"$l") && planput lines "$l"
}
# A candidate this commit took (<issue>, or c:<entry id> of a card with no GitHub issue): a later commit on the same plan
# (the turn's next pick) passes it over, as one no failed check. In a loop's turn (PICKTURN) the list is the turn's,
# so a later commit on any plan of the turn passes it over too: one a now pick (NOWONLY, its own plan) or the urgent
# pick took is no failed candidate of the plan the turn's other picks share. Bug: each such card counted as one, and 3
# of them ended the turn's picks (after a wake) with a card of the plan still ready.
plantookf() { if [ -n "${PICKTURN:-}" ] && [ -d "$PICKTURN" ]; then printf '%s\n' "$PICKTURN/took"; else printf '%s\n' "$GHPLAN/reads/pick.took"; fi; } # the file of that list
plantook() { [ "${PICKPASS:-}" != commit ] || [ -z "$1" ] || [ "$1" = c: ] || printf '%s\n' "$1" >> "$(plantookf)"; } # <issue, or c:<entry id>>
plantaken() { [ -n "${GHPLAN:-}" ] && [ -n "$1" ] && [ "$1" != c: ] && grep -qxF "$1" "$(plantookf)" 2>/dev/null; } # <issue, or c:<entry id>>: true when a commit on this plan, or of this turn, took it (plantook())
# The kinds queued for the lanes (lanequeue(), lib/cardlanes.sh) of <the plan's lines: "<candidate> <kind>", the
# candidate an issue, c:<entry id> or - for none>, one a line: those of the candidates the turn took on this plan
# (plantaken()) left out, so a lane kept for a kind no longer queued starts another.
plankinds() { local c x; while read -r c x; do [ -z "$x" ] || plantaken "$c" || echo "$x"; done <<<"$1"; } # <the plan's lines>
# One candidate failed the commit's check (<the candidate: what changed>): status 1, and 2 on the third (the pick plans
# again).
planfail() { # <the candidate: what changed>
  local n
  [ -z "${TCPROBE:-}" ] || return 1 # the empty-queue look (tcplanned()) only asks; it counts and says nothing
  echo "conveyor: $1 since the pick's plan; it is passed over" >&2
  printf '%s\n' "$1" >> "$GHPLAN/failed" && n=$(wc -l < "$GHPLAN/failed") && [ "$n" -lt 3 ] && return 1
  echo "conveyor: 3 of the pick's planned candidates were picked, held or shut since its plan; nothing is picked, and the pick plans again" >&2; return 2
}
# The commit's check of a candidate against <the control record> read under the lock: what changed since the plan, or
# nothing. An issue (<issue>, 0 for a card) held; a rule or the dependency guard changed; or, for an issue, its own
# forced entry changed or it left startSeen (the queue's reading of each candidate, jq/upnext.jq and testpick(), rests
# on them); or out of the release limit read under the lock (RELONLY: rellimit(), lib/pick.sh), by the issue's number or
# the card's names (<names>, a json list). A start seen that only grew (a `control now` or a release since: issue 2689)
# changes no candidate of the plan: it lets only its own issues out of a hold, and those the plan read as held are none
# of its candidates. A start seen or forced change for another issue changes no candidate of the plan.
planctl() { # <the control record> <issue, or 0> [<names>]
  jq -r --slurpfile p "$GHPLAN/reads/pick.ctl" --argjson n "$2" --argjson e "${3:-[]}" --argjson rel "${RELONLY:-null}" 'def k: [.rules, .depGuard];
    . as $c | if $n != 0 and ($n | IN($c.held[]?)) then "held"
    elif k != ($p[0] | k) then "a rule of the control record changed"
    elif $n != 0 and (($n | IN($c.forced[]?)) != ($n | IN($p[0].forced[]?)) or (($n | IN($p[0].startSeen[]?)) and ($n | IN($c.startSeen[]?) | not))) then "a rule of the control record changed"
    elif $rel != null and (if $n != 0 then $n | IN($rel.issues[]?) else any($e[]; IN($rel.cards[]?)) end | not) then "out of the release limit"
    else empty end' <<<"$1"
}
# The commit's check of the plan's issue <issue> (pickrun(), lib/pick.sh): true when it may still be picked: not held
# (planctl(), cardheld()), the same in <the open issues> it was given as in the plan's (issues: the same-file check's
# `Depends on` line, overlap(), changes its body during the turn), and its lines in the card records as the plan read
# them (none picked, shut or given back since). Else false: one the turn took on this plan (plantook()) is passed
# over, and any other fails (planfail()).
planissue() { # <issue> <the control record read under the lock> <the open issues json>
  local w='' l
  ! plantaken "$1" || return 1
  w=$(planctl "$2" "$1") && l=$(stdb ask issue cards "$1") || w='its records could not be read'
  [ -n "$w" ] || ! cardheld "$2" "$1" || w='held by the usage guard'
  [ -n "$w" ] || planissueas "$1" "${3:-[]}" || w='its issue changed'
  [ -n "$w" ] || [ "$(jq -Rcn "$PLANSUM"'[inputs | fromjson? | objects] | plansum' <<<"$l")" = "$(jq -c --arg k "$1" '.[$k] // []' "$GHPLAN/reads/pick.lines" 2>/dev/null)" ] || w='picked, shut or given back'
  [ -z "$w" ] || planfail "#$1: $w"
}
# True when <issue>'s entry in <the open issues> is the plan's reading of it (planissue()), also when both leave it
# out; it says nothing and counts no failure.
planissueas() { # <issue> <the open issues json>
  jq -en --argjson n "$1" --slurpfile p "$GHPLAN/reads/pick.issues" --slurpfile i <(printf '%s' "$2") \
    '[$p[0][]? | select(.number == $n)] == [$i[0][]? | select(.number == $n)]' > /dev/null 2>&1
}
# The commit's check of the card at <index> of <the plan's record> of the cards with no GitHub issue, against <the
# record> and <the control record> read under the lock: prints its index in that record, true, when it may still be
# picked: its entry there as the plan read it (not shut, held, picked or changed since), and a review follow-up's split
# parts' entries too, its card's lines in the card
# records, when it has a card, as the plan read them, and planctl(). Else false, as planissue().
plancard() { # <the plan's record> <index> <the record> <the control record>
  local e id j w='' k
  e=$(jq -c --argjson i "$2" '.[$i] | objects | del(.pdeps, .punread, .far)' <<<"$1") && [ -n "$e" ] || { planfail "the plan's card $2: its entry could not be read"; return; }
  id=$(jq -r '.id | strings' <<<"$e")
  [ -z "$id" ] || ! plantaken "c:$id" || return 1
  # The entry from a file, not an argument: a body over 128 KiB is more than one argument may hold.
  j=$(jq -r --slurpfile e <(printf '%s' "$e") --argjson i "$2" '$e[0] as $e | (if ($e.id | type) == "string" then map(.id) | index($e.id) else $i end) as $j
    | select($j != null and (.[$j] | objects | del(.pdeps, .punread, .far)) == $e) | $j' <<<"$3" 2>/dev/null) || j=''
  if [ -z "$j" ]; then w='its entry was shut, held, picked or changed'
  # A review follow-up of #N also waits on the split parts of #N (splitwait(), lib/partwait.sh): their entries as the
  # plan read them, so a part released, added or picked since is read again by the next plan.
  elif ! jq -en --slurpfile p <(printf '%s' "$1") --slurpfile e <(printf '%s' "$e") '$e[0] as $e | input as $r
    | def parts($x): [$x[] | objects | select(.label == "Split part of #\($e.parent)") | del(.pdeps, .punread, .far)];
    if ($e.parent | type) == "number" and (($e.label | strings) // "" | startswith("Review follow-up of ")) then parts($p[0]) == parts($r) else true end' <<<"$3" > /dev/null 2>&1; then
    w='a split part of its issue was released, added or picked'
  # Their cards' lines too: `retry` of a blocked part moves its lines to the retried file, from the card records or the
  # ended list, and leaves its entry as it was (testcardact(), lib/testcardact.sh), and the part is ready again. Bug: the follow-up started beside it.
  elif ! planpartsas "$e" "$3"; then w="a split part's card of its issue was given back or changed"
  else w=$(planctl "$4" 0 "$(jq -c '[.id, .card, (.was // [])[]] | map(strings)' <<<"$e")") || w='the control record could not be read'; fi
  if [ -z "$w" ] && k=$(jq -r '.card | strings' <<<"$e") && [ -n "$k" ]; then
    planlinesas "$k" || w="its card's lines changed"
  fi
  [ -z "$w" ] || { planfail "card ${id:-$2}: $w"; return; }
  echo "$j"
}
# True when the card records' lines of <card>, and its lines in the retried file, are the plan's reading of them (lines,
# planstamp()). Bug: `retry` of a part shut and archived moves its lines from the ended list to the retried file, so
# the card records' lines alone were as the plan read them (none) and a follow-up started beside the part.
planlinesas() { # <card>
  local l r
  l=$(stdb ask card "$1") \
    && [ "$(jq -Rcn "$PLANSUM"'[inputs | fromjson? | objects] | plansum' <<<"$l")" = "$(jq -c --arg k "c:$1" '.[$k] // []' "$GHPLAN/reads/pick.lines" 2>/dev/null)" ] \
    || return 1
  if pickhist_live; then
    r=$(stdb ask pickcard retried "$1") || return 1
  else
    r=$(stdb ask retriedcard "$1") && r=$(jq -Rcn --arg c "$1" "$PLANSUM"'[inputs | fromjson? | objects | select(.card == $c)] | plansum' <<<"$r") || return 1
  fi
  [ "$r" = "$(jq -c --arg k "r:$1" '.[$k] // []' "$GHPLAN/reads/pick.lines" 2>/dev/null)" ]
}
# True when <entry>, a review follow-up of #N, has each card of a split part of #N in <the record> with its lines as
# the plan read them (planlinesas()); true for any other entry.
planpartsas() { # <entry> <the record>
  local k
  while read -r k; do [ -z "$k" ] || planlinesas "$k" || return 1; done < <(jq -r --slurpfile e <(printf '%s' "$1") '$e[0] as $e
    | select(($e.parent | type) == "number" and (($e.label | strings) // "" | startswith("Review follow-up of ")))
    | .[] | objects | select(.label == "Split part of #\($e.parent)") | .card | strings' <<<"$2" 2>/dev/null)
}
# The commit's check of the whole plan against <the control record> read under the lock: false, saying so, when its
# order (`control order`) is not the plan's, as the plan's queue (pickq()) and the place of the cards with no GitHub
# issue among its issues rest on it. Bug: a kept plan started cards in the order the owner had just changed.
planorder() { # <the control record>
  jq -e --slurpfile p "$GHPLAN/reads/pick.ctl" '(.order // []) == ($p[0].order // [])' <<<"$1" > /dev/null 2>&1 && return 0
  echo "conveyor: the queue's order (control order) changed since the pick's plan; the pick plans again" >&2; return 1
}
# The pick of the card at <index> of <the record's cards json> of the cards with no GitHub issue (testpick(),
# lib/testaction.sh, and tcplanned(), below), read under the record's lock (<lock>: its fd, closed here) and the card
# records': the entry's card set (a new id when its own is taken), its picked line appended, its names out of now
# (nowpicked(), lib/control.sh). Prints "<card> 0 false"; `wait` when the machine holds it back; `again` in a pick's
# commit that lacked a GitHub read (ghmissed()).
tctake() { # <the record's cards json> <index> <kind> <lock>
  local rec=$1 i=$2 k=$3 lock=$4 card l
  ! ghmissed || { exec {lock}>&-; echo again; return 0; }; room 0 >/dev/null || { exec {lock}>&-; echo wait; return 0; } # the pick's commit lacked a GitHub read: it picks nothing
  card=$(jq -r --argjson i "$i" '.[$i] | select(.card == null) | .id // empty' <<<"$rec")
  if [ -z "$card" ] || [ -n "$(stdb ask card "$card")" ] || [ "$(stdb ask hascard retried "$card")" = true ]; then card=$(tcfree "$rec"); fi
  jq -c --argjson i "$i" --arg c "$card" '{cards: (map(del(.pdeps, .punread)) | .[$i] |= ((if .card == null then . else .was = (.was // []) + [.card] end) | .card = $c))}' <<<"$rec" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" \
    && l=$(line "$card" 0 picked ok "$(jq -c --argjson i "$i" --arg b "${BEYOND:-}" --arg k "$k" --argjson of "${LANEOF:-null}" --arg fu "${FOLLOWUP:-}" "$CARDKIND"'.[$i] | {title, origin: cardorigin($fu)} + (if .file != null then {testFile: .file} else {noIssue: (.label // "Card")} end) + (if .id | type == "string" then {entry: .id} else {} end) + (if $b == "" then {} else {beyond: $b} end) + if $of == null then {} else {cardKind: $k} + ($of[$k] // null | if . == null then {} else {lane: .} end) end' <<<"$rec")") && append "$(lockstamp "$l")" \
    || { rm -f "$TACARDS.new"; exec {lock}>&-; echo "conveyor: the Tests page's card about $(jq -r --argjson i "$i" '.[$i] | .file // .title' <<<"$rec") could not be picked" >&2; return 1; }
  exec {lock}>&-; plantook "c:$(jq -r --argjson i "$i" '.[$i].id // empty' <<<"$rec")"; nowpicked "$(jq -c --argjson i "$i" --arg c "$card" '.[$i] | [.id, .card, (.was // [])[], $c] | map(strings)' <<<"$rec")" "$card"; echo "$card 0 false"
}
# testpick() in the pick's commit (lib/testaction.sh), which builds no reading again: of the plan's (tc), each card
# that may be picked (tcready()), in its order, is checked against the record read here under its lock (plancard()),
# and the first that passes is picked (tctake()); `again` once 3 have failed. With TCPROBE, the kinds of those cards.
tcplanned() { # <the open issues json> [the first ready issue]
  local lock t ord prec rows rec c i k j
  [ -s "$TACARDS" ] || return 0
  tcbackfile && t=$(planget "tc${PAUSEONLY:+pause}") || return 1
  { read -r _; read -r ord; read -r prec; rows=$(cat); } <<<"$t"
  [ -n "$prec" ] && rows=$(tcready "$rows" "$prec" "$ord" "${2:-}") || return 0
  # With TCPROBE, one the turn took, or one the commit's check refuses (plancard(): held or shut since the plan), is no
  # longer queued. Bug: a card held since the plan still counted, so the turn ended none, not empty (pickempty()).
  # With TCPROBE=raw (pickempty() after a rule change), prints each untaken planned card's kind without plancard().
  [ -z "${TCPROBE:-}" ] || { rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || rec='[]'; c=$(ctl 2>/dev/null) || c=null
    while read -r i k; do
      [ -n "$i" ] || continue
      if [ "$TCPROBE" = raw ]; then
        j=$(jq -r --argjson i "$i" '.[$i].id | strings' <<<"$prec")
        [ -z "$j" ] || ! plantaken "c:$j" || continue; echo "$k"
      elif plancard "$prec" "$i" "$rec" "$c" > /dev/null; then echo "$k"; fi
    done <<<"$rows"; return 0; }
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the Tests page's cards could not be locked; its cards wait" >&2; return 1; }
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || rec='[]'; c=$(ctl 2>/dev/null) || c=null
  while read -r i k; do
    [ -n "$i" ] || continue; [ -z "${LANEON:-}" ] || [[ $LANETAKE == *" $k "* ]] || continue
    j=$(plancard "$prec" "$i" "$rec" "$c"); case $? in 0) ;; 1) continue ;; *) exec {lock}>&-; echo again; return 0 ;; esac
    tctake "$rec" "$j" "$k" "$lock"; return
  done <<<"$rows"; exec {lock}>&-
}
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
tcbackfile() { [ -z "${PICKBACKF:-}" ] || [ -n "${TCPROBE:-}${TCKEEP:-}" ] || { if [ -z "${PAUSEONLY:-}" ]; then echo null; else jq -ce '.cards | arrays' <<<"${RELONLY:-null}" 2>/dev/null || echo '[]'; fi; } > "$PICKBACKF"; }
# testpick()'s give-backs (lib/testaction.sh), after the commit of a pick that asked it for a card (its keep, written
# to PICKBACKF), under the card records' lock and the record's: the commit reads each card due to be given back as
# given back, as the same-file check's look does, and may pick its entry again. Here the lines move out (retry()):
# first of each card an entry gave back that still has them, its last end a block (one the commit picked again: a
# part's wait on a shut sibling, depBlocks, as partfree() gives it back); then each card blocked the first time
# (tcfirst(), lib/partwait.sh, with <keep>; not in a run limited by --only, as testpick() gives none back there); then,
# but under a pause (a keep that is not null), each part whose shut sibling is now done (partfree()), and each
# part waiting on a sibling shut without landing is blocked (partshut()), a review follow-up by its parent issue's
# `Depends on:` lines too, as the plan read them outside the lock (<the plan's record>: pdeps and punread, tcparents(),
# lib/partwait.sh), by parent issue, so a follow-up filed since the plan has its parent's lines too. Bug: the follow-up
# was read without them, so it was held by the pick but never blocked, with no record that offers Retry. Bug: those
# lines were read again here (tcparents()), a closed parent's body asked of GitHub while every writer waited.
tcback() { # <keep: tcfirst()'s, a json list or null> [the plan's record: testpick()'s with TCKEEP, the third line of its reading]
  local lock rec have c k l p
  [ -s "$TACARDS" ] || return 0
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the Tests page's cards could not be locked; its cards due to be given back wait for a later pick" >&2; return 1; }
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) && l=$(stdb ask issue cards 0) && have=$l$'\n'$(pickended) || { exec {lock}>&-; return 1; }
  while read -r c k; do
    [ -n "$c" ] || continue
    if [ -z "$k" ]; then tcretry "$c"; elif DEPBACK=1 retry "$c" > /dev/null 2>&1; then partfreed "$c"; fi
  done < <(printf '%s\n%s\n' "$rec" "$l" | jq -Rrn "$CARDENDS"'input | fromjson as $r | cardends as $end
    | $r[] | (.depBlocks // []) as $d | (.was // [])[] | strings | select($end[.].step == "blocked") | if IN($d[]) then "\(.) dep" else . end')
  [ -n "${ONLY:-}" ] || for c in $(tcfirst "$rec" "$have" "$1"); do tcretry "$c"; done
  [ "$1" != null ] || { have=$(stdb ask issue cards 0 && echo && pickended) && have=$(partfree "$rec" "$have") \
    && { p=$(printf '%s\n%s\n' "$rec" "${2:-}" | jq -cen "$PARENTDEPS"'input as $r | input | arrays
        | (map(objects | select(.pdeps != null or .punread != null) | {key: (.parent | tostring), value: ({pdeps, punread} | with_entries(select(.value != null)))}) | from_entries) as $s
        | $r | parentdeps($s; .)' 2>/dev/null) \
      || { p=$rec; echo "conveyor: the pick's plan kept no reading of the review follow-ups' parent issues; a follow-up that waits on a shut sibling by them is not blocked yet" >&2; }; } \
    && partshut "$p" "$have" > /dev/null; }
  exec {lock}>&-
}
# In pickrun() (lib/pick.sh), for PICKEMPTY: true when no issue is ready (<the queue's lines>, its u) and, but in a pick
# of retried, no card with no GitHub issue is either, whatever lane would take it (testpick() looking only, TCPROBE,
# or in the commit the plan's reading of them, tcq()):
# Tests page cards that no free lane takes are no empty queue. False when that look fails, and in the commit when a
# rule, or an untaken ready issue's own forced or startSeen state, changed since the plan (planctl(), read under the
# lock) and the plan had an untaken ready issue or card to reject: a plan that had no ready candidate at all is still
# empty.
pickempty() { # <the queue's lines> <the open issues json> [retried or ""]
  local k c q ns n w
  [ -z "${1//[[:space:]]/}" ] || return 1
  if [ "${PICKPASS:-}" = commit ]; then
    c=$(ctl 2>/dev/null) || c=null
    q=$(pickq "$2" "${3:-}" 2>/dev/null) || return 1
    if [ -n "$(RELONLY='' planctl "$c" 0)" ]; then
      [ "$q" = '[]' ] || return 1
      [ -n "${3:-}" ] || [ ! -s "${TACARDS:-}" ] || { k=$(TCPROBE=raw tcq "$2") && [ -z "$k" ]; }
      return
    fi
    if [ "$q" != '[]' ]; then
      ns=$(jq -r '.[].number' <<<"$q" 2>/dev/null) || return 1
      while read -r n; do
        [ -n "$n" ] || continue
        w=$(RELONLY='' planctl "$c" "$n") || return 1
        [ "$w" != "a rule of the control record changed" ] || return 1
      done <<<"$ns"
    fi
  fi
  [ -n "${3:-}" ] || [ ! -s "${TACARDS:-}" ] || { k=$(TCPROBE=1 tcq "$2") && [ -z "$k" ]; }
}
