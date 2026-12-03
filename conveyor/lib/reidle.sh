# SPDX-License-Identifier: Apache-2.0
# The idle test of conveyor/foreman/watch-conveyor.sh, sourced by it: its PROBLEMS and reidle() read a snapshot as idle
# by the same test. Idle: nothing on the belt and nothing to pick. Not idle when the card records changed after the
# snapshot was made (recordsNewer, commands/snapshot.sh): its empty belt can leave out a card begun since (#1032); nor
# when the control record did (controlNewer): its next can leave out an issue released since (#1961).
# Its Python twin, with IDLETEXT, is pylib/foreman/idle.py (pylib/tests/foreman/test_idle.py runs both on the same snapshots).
IDLE='def idle: type == "object" and .belt == [] and (.queue.next // null) == [] and .recordsNewer != true and .controlNewer != true;'
# The idle row's text, "<repo>: " before it in a wake: foreman/idle-fresh.sh (by idle.py's copy) finds the line by it to test it again.
# shellcheck disable=SC2034 # IDLETEXT is read by foreman/watch-conveyor.sh and foreman/lib.sh pending_run
IDLETEXT='Conveyor is idle: nothing in flight and nothing to pick'
# reidle, for watch-conveyor.sh poll(), with its $RECS, $SEEN, $cur and $sent: for each record, in host-file order,
# with an idle row in cur not reported yet, the record's snapshot is asked for again. Still idle, the row wakes at once,
# in a wake of its own (putnow): no read of another record comes between that read and the wake. The reads of the
# records after a record can take minutes, and so can the reads made here, in which a `control release` or a `shut
# --done` can make an issue ready to pick: a wake sent at the poll's end, after the other records were read again,
# was stale. Not idle when read again, or not read, the row leaves cur. Its idle marker (conveyor-idle-<repo>.txt)
# stays, so the next poll that reads it idle wakes. Returns as putnow.
reidle() {
  local repo main row snap
  while IFS=$'\t' read -r repo main; do
    [ -n "$repo" ] || continue
    row=$(awk -F'\t' -v r="$repo" '!cur { seen[$0]; next } $1 == r && $2 == "idle" && $5 != "" && !((r "/idle") in seen)' "$SEEN" cur=1 - <<<"$cur")
    [ -n "$row" ] || continue
    if snap=$(ask "$repo" "$main" snapshot 2>/dev/null) && jq -e "$IDLE"' idle' <<<"$snap" >/dev/null 2>&1; then
      putnow "$row" || return
    else cur=$(awk -F'\t' -v r="$repo" '!($1 == r && $2 == "idle")' <<<"$cur"); fi
  done <<<"$RECS"
}
# putnow <rows>, for poll() as reidle(): the rows wake now, in a wake of their own, marked reported (in $SEEN and
# $sent); 2 when the session's process has ended, 1 when the wake was not put. The landings held of the records read
# so far go in it too, as they go with any wake: a live waiter can relay this wake and stop the watcher before the poll
# ends, and their key would then stay unreported with no new problem left to send them with. For the same stop, each
# record failed so far is timed now (poll()'s downend).
putnow() {
  local rows=$1
  [ -z "${CONVEYOR_FOREMAN_SESSION_PID:-}" ] || kill -0 "$CONVEYOR_FOREMAN_SESSION_PID" 2>/dev/null || return 2
  downend
  rows+=$'\n'$(awk -F'\t' -v OFS='\t' '!cur { seen[$0]; next } $3 == "held landing" && $2 != "" && !(($1 "/" $2) in seen) && $5 != "" { $3 = "landed"; print }' \
    "$SEEN" cur=1 - <<<"$cur" | heldtext)
  rows=$(grep . <<<"$rows")
  wake <<<"$rows" | pending_put && awk -F'\t' '{ print $1 "/" $2 }' <<<"$rows" >> "$SEEN" || return 1
  sent+=$rows$'\n'
}
