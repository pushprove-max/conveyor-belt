# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh shut <issue [--closed | --covered <commit>] | card id [--done | --moved | --covered <commit>]>`: the Board's Close (with --closed), once it has closed the issue: its
# blocked card is shut now (shut(), lib/issues.sh), even when the loop is stopped, so it
# leaves Needs you at once. Also the owner's stop of an open card or a blocked one. It prints what it did; when an issue
# has no card for it to shut, it says why and exits 4, a code of its own: a failure (the records not locked, not read or not written) exits 1 or another
# code, and the Board's Close takes 4 alone as no failure; the Queue page's Close issue takes 4 only with the reasons below that say no card is open (control_script(), dashboard_server_control.py).
# Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
# What block() and gonewt() need, to end a card stuck in flight first (unstick(), lib/stuck.sh).
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/review.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/claim.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
# healsfree(), lib/followups.sh, stamps the entries it gives back with clock().
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/cardchecks.sh" || exit 1
# Drops .covered[$1] on the fresh control record after gh_write closed the issue. Under the records' lock.
ovlclearcov() { # <issue>
  local old new
  old=$(ctl) || return 1
  new=$(jq -c --arg k "$1" 'del(.covered[$k])' <<<"$old") || return 1
  # Keep the hold against a pick that already read the open issue list.
  ctlput "$old" "$new"
}

# Shuts a held covered queued card as done on main. Under the records' lock.
ovlclosecard() { # <entry> <covering commit> <why>
  local lock old new card extra l
  check || return 1
  exec {lock}>>"$TACARDS.lock" && flock "$lock" || return 1
  old=$(jq -ce . "$TACARDS") || { exec {lock}>&-; return 1; }
  card=$(jq -er --arg k "$1" --arg sha "$2" '.cards[] | select(.id == $k and .held == true and .covered.sha == $sha) | .card // .id' <<<"$old") ||
    { exec {lock}>&-; echo "conveyor: card $1 is no longer held for $2" >&2; return 1; }
  new=$(jq -c --arg k "$1" --arg c "$card" '(.cards[] | select(.id == $k)) |= (.card = $c | del(.held, .covered))' <<<"$old") || { exec {lock}>&-; return 1; }
  extra=$(jq -cn --arg e "$1" --arg r "$3" '{entry:$e, done:"main", reason:$r}') &&
    l=$(line "$card" 0 landed ok "$extra") && append "$l" ||
    { exec {lock}>&-; echo "conveyor: could not record card $card as done on main" >&2; return 1; }
  printf '%s\n' "$new" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" ||
    { rm -f "$TACARDS.new"; exec {lock}>&-; echo "conveyor: card $card is done but its queue entry could not be updated" >&2; return 1; }
  exec {lock}>&-
}

# Close only the hold shown on the Board. A queued part needs a card id for its dependants.
# Runs outside the records' lock so gh_write never blocks the belt; takes the lock only for local state writes.
ovlclose() { # <issue or entry> <covering commit>
  local old why="Already done on main in $2."
  if [[ $1 != c* ]]; then
    old=$(ctl) || return 1
    jq -e --arg k "$1" --arg sha "$2" '(.held | index($k | tonumber)) != null and .covered[$k].sha == $sha' <<<"$old" >/dev/null ||
      { echo "conveyor: issue #$1 is no longer held for $2" >&2; return 1; }
    gh_write issue close "$1" --comment "$why" || return 1
    { if [ -n "${LOCKHELD:-}" ]; then ovlclearcov "$1"; else locked ovlclearcov "$1"; fi; } ||
      { echo "conveyor: issue #$1 closed but its coverage record could not be cleared" >&2; return 1; }
  else
    if [ -n "${LOCKHELD:-}" ]; then ovlclosecard "$1" "$2" "$why"; else locked ovlclosecard "$1" "$2" "$why"; fi || return 1
  fi
  echo "conveyor: $1 closed. $why"
}

# --covered <commit>: Close as done from Needs you; ovlclose() closes an issue outside the records' lock and updates local state under it.
if [ "$#" = 4 ] && [ "$3" = --covered ] && [[ $2 =~ ^([1-9][0-9]*|c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0)$ && $4 =~ ^[0-9a-fA-F]{1,64}$ ]]; then
  . "$HERE/lib/testaction.sh" || exit 1
  ovlclose "$2" "$4"
  exit
fi
# An open card (#1030), the issue's or the one named by its card id, is ended first, whatever its step: its processes
# ended and the card blocked with its work kept, outside the lock (shutopen(), lib/stuck.sh), so it is shut as a blocked
# card is. A main-red fix card, or a land-branch card of issue 0, which has no issue, is shut by its card id; so is
# any other card. The cards it ended are passed to shut() by id, so each is closed as the owner's stop even when the
# loop blocked it first, with its own reason, once its process was killed. A card it could not end (shutopen() fails:
# left open, as its words say) makes it exit 1, once the others are shut.
[[ ${2:-} =~ ^(c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+|[0-9]+)$ ]] && { [ $# = 2 ] || { [ $# = 3 ] && { { [ "$3" = --closed ] && [[ $2 =~ ^[0-9]+$ ]]; } || [ "$3" = --done ] || [ "$3" = --moved ]; }; }; } \
  || { echo "usage: conveyor.sh shut <issue [--closed | --covered <commit>] | card id [--done | --moved | --covered <commit>]>" >&2; exit 2; }
# --done (#1909): a split part whose work main already has, ended blocked or shut, lands with no commit, so the parts
# that depend on it are picked (partdone(), lib/partwait.sh); it refuses any other card, an issue among them, and exits 2.
# --moved (#3181): a split part whose work the owner moved out of its issue is closed as not built, with no landed
# line, and the parts that depend on it are picked too; it refuses as --done does.
# The part is read in the record of the cards with no GitHub issue (TACARDS, lib/testaction.sh).
if [ "${3:-}" = --done ]; then . "$HERE/lib/testaction.sh" || exit 1; locked partdone "$2"; exit; fi
if [ "${3:-}" = --moved ]; then . "$HERE/lib/testaction.sh" || exit 1; locked partdone "$2" moved; exit; fi
# A card with no GitHub issue that is not picked yet has no card lines to shut: it is taken off the record, so the loop never picks it (testcardact(), lib/testcardact.sh).
if [[ $2 =~ -0$ ]]; then
  . "$HERE/lib/testaction.sh" || exit 1
  . "$HERE/lib/testcardact.sh" || exit 1
  testcardact shut "$2"; rc=$?; [ "$rc" = 3 ] || exit "$rc"
fi
left=0; ended=$(shutopen "$2") || left=1; [ -z "$ended" ] || echo "$ended"
own=$(sed -n 's/^conveyor: card \([^ ]*\) was open .*/\1/p' <<<"$ended" | jq -Rsc 'split("\n") - [""]') || exit 1
# A blocked card of an issue, named by the issue or by its card id, is the owner's shut too (#1635): closed as SHUT, the
# loop would pick the still open issue again and build it on a new card. The Board's Close, which closes the issue on
# GitHub first, passes --closed: its blocked card is shut as SHUT, so the loop gives it back once the issue is opened
# again. Neither asks GitHub, so a late or missing answer from GitHub cannot change how the card is shut.
n=$2; [[ $2 =~ ^[0-9]+$ ]] || n=${2##*-}
[ "$n" = 0 ] || [ "${3:-}" = --closed ] || own=$(stdb ask issue cards "$n" | jq -cs --argjson own "$own" '$own + map(.card) | unique') || exit 1
if [[ $2 =~ ^[0-9]+$ ]]; then closed=$(locked shut "[$2]" "$own") || exit 1; else locked shut "$2" "$own" || exit; exit $left; fi
[ -z "$closed" ] || echo "$closed"
[ "$left" = 0 ] || exit 1
[ -z "$ended$closed" ] || exit 0
# Nothing shut: why is said, and the exit is 4.
why=$(stdb ask issue cards "$2" | jq -rs --argjson n "$2" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" 'map(select(.issue == $n))
  | if length == 0 then "has no card"
    elif any(.step | IN("landed", "pushed")) or any(.step == "closed" and (.reason | IN($shut, $own, $eng) | not)) then "has a card that landed, or that closed it as already fixed"
    elif any(.step == "closed") then "has a card that was shut already: `conveyor.sh retry \($n)` takes it again"
    else "has no open card that shut can stop and no blocked card" end') || exit 1
echo "conveyor: issue #$2 $why; nothing changed" >&2; exit 4
