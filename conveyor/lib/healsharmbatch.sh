#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The rule Harm batches (rules.harmbatch): the loop files the parked harm entries of the self-heals list as harm batch
# cards. Sourced by lib/heals.sh, whose healsbatch() files each card and whose healssweepopen() finds an open one.

# The loop's harm batches (run(), lib/run.sh: after the pick, at a turn with a slot still free, whether or not the
# pick started a card, while it runs; at most once a minute: HEALSHARMED, this process's), only while the control record's rules.harmbatch is true
# (`control rules harmbatch=on`; false at first and in a record with no such key): for each area of the self-heals list
# with a parked harm entry (effect harm, no batch card holds it) and no open card that holds a harm entry of that area
# (healssweepopen() on the self-heals list), one harm batch card of up to HEALSBATCHMAX such entries, in list order
# (healsbatch() --queue: released at once, so a project whose new issues start held builds it with no owner step).
# An entry whose card has not ended waits, as healsbatch() has it: the area's entries are offered HEALSBATCHMAX at a
# time, and a part whose entries all wait (exit 2) gives way to the next, so waiting entries never hide ready ones.
# Prints what it filed; a card that could not be filed is said on stderr, and a later turn tries again. Exit 0 when it
# filed a card (run() then takes one more turn, which picks it while the run's card limit has room; a `run 1` whose
# first pick spent it leaves the card to a later run), else 1. The Board's batch
# (`conveyor.sh heals batch`) calls healsbatch() itself, so neither this limit nor the rule holds it.
HEALSHARMED=-1000000
# jq: healscardsended, of the lines of one issue's cards (the card records' and the ended list's), whether that issue
# has ended: it has a card, and each of its cards has a landed or closed line (healssweepopen(), lib/heals.sh; the
# snapshot's harm marks, healsended(), lib/snapshot.sh).
# shellcheck disable=SC2034 # read by healssweepopen() (lib/heals.sh) and healsended() (lib/snapshot.sh)
HEALSENDEDJQ='def healscardsended: group_by(.card) | length > 0 and all(any(.step | IN("landed", "closed")));'
healsharmbatch() {
  [ -s "$SELFHEALS" ] && [ $((SECONDS - HEALSHARMED)) -ge 60 ] || return 1
  HEALSHARMED=$SECONDS
  [ "$(ctl 2>/dev/null | jq -r '.rules.harmbatch' 2>/dev/null)" = true ] || return 1 # the rule is off, or the record cannot be read: no card
  local a ids out rc=1; local -A seen=() # seen: the areas done this turn (filed, open or failed), each as "x<area>"
  # One line a part of an area: its label ("" for none), the unit separator (not whitespace, so an empty area stays a
  # field), the part's ids.
  while IFS=$'\x1f' read -r a ids; do
    [ -z "${seen[x$a]:-}" ] || continue
    ! healssweepopen "$a" "$SELFHEALS" || { seen[x$a]=1; continue; }
    # shellcheck disable=SC2086 # the ids, one word each (healsbatch() refuses any other shape)
    out=$(healsbatch "${a:--}" '' --queue --title "Harm batch: ${a:-no area}" $ids 2>&1); case $? in
      0) printf '%s\n' "$out"; rc=0; seen[x$a]=1 ;; 2) ;;
      *) echo "conveyor: no harm batch card of ${a:-no area} was filed: ${out:0:400}" >&2; seen[x$a]=1 ;; esac
  done < <(jq -rs --argjson m "$HEALSBATCHMAX" 'map(objects | select(.batched == null and .effect == "harm")) | group_by(.area // "")[]
    | . as $g | range(0; length; $m) | "\($g[0].area // "")\u001f\($g[.:. + $m] | map(.id) | join(" "))"' "$SELFHEALS" 2>/dev/null)
  return "$rc"
}
