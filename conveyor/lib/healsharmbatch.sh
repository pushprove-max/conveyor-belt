#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The rule Harm batches (rules.harmbatch): the loop files the parked harm entries of the self-heals list as harm batch
# cards. Sourced by lib/heals.sh, whose healsbatch() files each card and whose healssweepopen() finds an open one.

# The loop's harm batches (dispatchpick(), lib/runwake.sh: after the pick with a slot still free, whether or not the
# pick started a card, while it runs; at most once a minute except at bounded exit: HEALSHARMED), only while the control record's rules.harmbatch is true
# (`control rules harmbatch=on`; false at first and in a record with no such key): for each area of the self-heals list
# with a parked harm entry (harmentry, below: effect harm, or a parked cleanup; no batch card holds it) and no open card that holds such an entry of that area
# (healssweepopen() on the self-heals list), one harm batch card of up to healsbatchmax() (lib/heals.sh) such entries,
# of one kind (cleanup or not), the kind whose entry leaves first offered first and in list order within each kind
# (healsbatch() --queue: released at once, so a project whose new issues start held builds it with no
# owner step). An entry whose card has not ended waits, as healsbatch() has it: the area's entries are offered that many
# at a time, and a part whose entries all wait (exit 2) gives way to the next, so waiting entries never hide ready ones.
# Prints what it filed; a card that could not be filed is said on stderr, and a later check tries again. Exit 0 when it
# filed a card, else 1. A new card wakes the loop. The next pick (turnpicks(), lib/pick.sh) may start the filed
# cards, one in each free slot while the belt stays below the cap and the run's card limit has room; a filed card with
# no slot left waits for a later check, and a `run 1` whose first pick spent it leaves them to a later run. The Board's batch
# (`conveyor.sh heals batch`) calls healsbatch() itself, so neither this limit nor the rule holds it.
HEALSHARMED=-1000000
# jq: healsendstep, a line that ends a card: landed, closed, or a completed whole-feature review (wholeend, read from
# jq/rows.jq as lib/views.sh reads it). healscardsended, of the lines of one issue's cards (the card records' and the
# ended list's), whether that issue has ended: it has a card, and each of its cards has such a line (healssweepopen(),
# lib/heals.sh; the snapshot's harm marks, healsended(), pylib/snapshot/heals.py).
# shellcheck disable=SC2034 # read by healsbusy(), healssweepopen() and healsitems() (lib/heals.sh)
HEALSENDSTEPJQ=$(sed -n '/^def wholeend:/p' "${CODE:-${BASH_SOURCE[0]%/*}/..}/jq/rows.jq")' def healsendstep: (.step | IN("landed", "closed")) or wholeend;'
# shellcheck disable=SC2034 # read by healssweepopen() (lib/heals.sh)
HEALSENDEDJQ="$HEALSENDSTEPJQ"' def healscardsended: group_by(.card) | length > 0 and all(any(healsendstep));'
# jq: harmentry, of an entry of the self-heals list, whether a harm batch card takes it (healsharmbatch(); the open
# check, healssweepopen(), lib/heals.sh; the expiry, healsexpiry(), which never drops one): effect harm, or effect
# cleanup with the reason of a finding parked there in place of a follow-up (parkedwhy: FULOW, P2BATCH, PIPEHEAL or
# PIPERES, lib/followups.sh, or FUCAP at any cap: fucapwhy), which followups() and capheals() write as cleanup for its
# [cleanup] mark (cleanmark(), lib/followups.sh). cleanfinding, of an entry: its finding is a P2 or P3 (its first
# [P<n>]) marked [cleanup] as cleanmark() reads it, the one jq form of that test. cleanparked, of an entry: a parked
# one of such a finding written as harm or self-heals before cleanmark(), which healsparked() (lib/heals.sh) sets to
# cleanup and healsbatch() files as cleanup before healsparked() runs. fucapwhy, of a reason: FUCAP under any rule
# Follow-up depth (FUCAPAT, lib/paths.sh). Its arguments: harmargs <array name>. Bug: a parked cleanup entry was never
# filed by the loop, so with p2followups batch and harmbatch on it waited for a batch by hand. Bug: a parked cleanup
# entry expired after rules.healsdays, so the owner's batch could no longer take it.
# shellcheck disable=SC2034 # read by lib/heals.sh
HEALSHARMJQ='def fucapwhy: type == "string" and startswith($capa) and endswith($capc) and (ltrimstr($capa) | rtrimstr($capc) | test("^[0-9]+$"));
  def parkedwhy: .why | IN($fulow, $p2batch, $pipeheal, $piperes) or fucapwhy;
  def cleanfinding: (.finding | type == "string") and (.finding | test("^(\\[[^\\]]*\\][[:space:]]*)*\\[cleanup\\]"; "i"))
    and ([.finding | match("\\[P([0-3])\\]") | .captures[0].string][0] | IN("2", "3"));
  def cleanparked: (.effect | IN("self-heals", "harm")) and parkedwhy and cleanfinding;
  def harmentry: .effect == "harm" or (.effect == "cleanup" and parkedwhy);'
# shellcheck disable=SC2034 # harmargv: a name for the caller's array, which it fills
harmargs() { local -n harmargv=$1; harmargv=(--arg fulow "$FULOW" --arg p2batch "$P2BATCH" --arg pipeheal "$PIPEHEAL" --arg piperes "$PIPERES" --arg capa "${FUCAPAT%%"%s"*}" --arg capc "${FUCAPAT#*"%s"}"); }
healsharmbatch() {
  [ -s "$SELFHEALS" ] && { [ "${1:-}" = final ] || [ $((SECONDS - HEALSHARMED)) -ge 60 ]; } || return 1
  HEALSHARMED=$SECONDS
  [ "$(ctl 2>/dev/null | jq -r '.rules.harmbatch' 2>/dev/null)" = true ] || return 1 # the rule is off, or the record cannot be read: no card
  healsbatchareas 'Harm batch' harmentry harm
}
# healsbatchareas <title> <entry test> <kind>: the filing that healsharmbatch() and healsselfbatch()
# (lib/healsselfbatch.sh) share. For each area of the self-heals list with an open entry (no batched
# value) that the jq test <entry test> (with HEALSHARMJQ's defs) accepts, and no open card of that area's such entries
# (healssweepopen() with <kind>: harm or self), one queued card "<title>: <area>" of up to healsbatchmax() of them,
# read once per call and handed to healsgroups() (lib/heals.sh) as HEALSBATCHN. Prints what it filed, says a failed card on stderr; exit 0 when it filed a card, else 1.
healsbatchareas() {
  local a ids out rc=1 ha m; local -A seen=() # seen: the areas checked in this call (filed, open or failed), each as "x<area>"
  harmargs ha; m=$(healsbatchmax)
  # One line a part of an area: its label ("" for none), the unit separator (not whitespace, so an empty area stays a
  # field), the part's ids. A part holds cleanup entries alone (healsbatch() files a parked one as cleanup:
  # cleanparked) or none, the kind whose entry leaves first (leave, lib/heals.sh) offered first. Bug: a part of both
  # kinds made two cards (healsparts(), lib/heals.sh), so one call queued two cards of one area.
  while IFS=$'\x1f' read -r a ids; do
    [ -z "${batchstop:-}" ] || break
    [ -z "${seen[x$a]:-}" ] || continue
    ! healssweepopen "$a" "$SELFHEALS" "$3" || { seen[x$a]=1; continue; }
    [ -z "${batchstop:-}" ] || break
    # shellcheck disable=SC2086 # the ids, one word each (healsbatch() refuses any other shape)
    # HEALSBATCHN: healsgroups() packs the part by this call's read, not a second one the owner may have changed since.
    out=$(HEALSBATCHN=$m healsbatch "${a:--}" '' --queue --title "$1: ${a:-no area}" $ids 2>&1); case $? in
      0) printf '%s\n' "$out"; rc=0; seen[x$a]=1 ;; 2) ;;
      *) echo "conveyor: no ${1,,} card of ${a:-no area} was filed: ${out:0:400}" >&2; seen[x$a]=1 ;; esac
  done < <(jq -rs --argjson m "$m" "${ha[@]}" "$HEALSHARMJQ$HEALSLEAVEJQ"'map(objects | select(.batched == null and ('"$2"'))) | group_by(.area // "")[]
    | group_by(.effect == "cleanup" or cleanparked) | sort_by(map(leave) | min)[] | . as $g | range(0; length; $m) | "\($g[0].area // "")\u001f\($g[.:. + $m] | map(.id) | join(" "))"' "$SELFHEALS" 2>/dev/null)
  return "$rc"
}
