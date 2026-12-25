# SPDX-License-Identifier: Apache-2.0
# The loop owns this private socket. Keep the pid and folder until the EXIT trap, after run's locals go away.
recordlaunch() {
  PYTHONPATH="$HERE" exec python3 -S -c "$PYMOD" pylib.daemon --loop "$CONVEYOR_STDB_SOCK" "$1"
}
recordstart() {
  local fd ready
  recordowner=$BASHPID
  exec {fd}< <(recordlaunch "$recordowner" 8>&- </dev/null) || return 1
  recordpid=$!
  recordborn=$(p_started "$recordpid")
  IFS= read -rt 30 ready <&"$fd"
  exec {fd}<&-
  [ "$ready" = ready ] && return 0
  echo "conveyor: the record server failed to start on $CONVEYOR_STDB_SOCK" >&2
  return 1
}
recordstop() {
  [ -n "${recordpid:-}" ] || return 0
  if p_alive "$recordpid" "$recordborn"; then kill -KILL "$recordpid" 2>/dev/null; fi
  wait "$recordpid" 2>/dev/null
  recordpid=''
}
recordend() {
  [ "${recordowner:-}" = "$BASHPID" ] && [ -n "${recorddir:-}" ] || return 0
  recordstop
  rm -f "$recorddir/sock" "$recorddir/failed" "$recorddir/overlap" "$recorddir/overlap.new"
  rmdir "$recorddir"
  recorddir=''
}
recordretry() {
  [ -z "$recordtried" ] || { echo "conveyor: the record server failed after restart. No card picked." >&2; exit 1; }
  recordtried=1
  echo "conveyor: restarting the record server" >&2
  recordstop
  recordstart || exit 1
  rm -f "$recorddir/failed" || exit 1
}
# recordretry handles an unresponsive server with one immediate restart. Other failures share a limit of 5
# across open, ended and count. run resets the count when all three steps succeed.
turnretry() { # <part>
  if [ -e "$recorddir/failed" ]; then recordretry; return; fi
  turnfails=$((turnfails + 1))
  [ "$turnfails" -lt 5 ] || { echo "conveyor: the step '$1' of the turn failed 5 times in a row. The loop ends." >&2; exit 1; }
  echo "conveyor: the step '$1' of the turn failed. The loop tries the turn again." >&2
  sleep 1
}
# stop, under the lock: which of the loop's cards in progress end, given as "<pid> <card>" lines. A card that
# has begun filing its follow-ups or landing (read past a fit's or lint's start line: stepline, lib/records.sh) is
# left to finish: stopped there, it could leave filed issues with no landing. So is a card that has begun filing the slices of a split (splitcheck(), growcheck(): lib/slices.sh) or has
# filed them: stopped, its issue would go back to the queue with its slices open. Under the lock, none of them can
# begin either while this asks. A card that waits at its land step for a release run (releasewait(), lib/push.sh),
# or after a landing that failed waits for room under the cap (caphold(), lib/cardland.sh), or waits for its seat's CLI (seatwait(), lib/control.sh: its live record names the CLI, so a filed line before it does not spare it), has begun neither (it files its follow-ups only once it has landed), and ends (bug #1076:
# left, it landed after the stop once the run ended), unless it has filed slices: then it is left to finish, and the stopped loop's turn lets it go from its wait for room
# (capfree(), lib/cardland.sh, in turncount()). Each card that ends has its processes killed here, all of them (the card, its session or review, the timeout around it), and prints its card id.
halt() { # <pid> <card> lines
  local p c localprocs
  local -a targets
  # A card can start a session while the loop waits for this lock.
  localprocs=$(p_children) || return 1
  [ -n "$localprocs" ] || { echo "conveyor: cannot stop cards with an empty process list" >&2; return 1; }
  while read -r p c; do
    [ -n "$p" ] && kill -0 "$p" 2>/dev/null || continue
    stdb ask card "$c" 2>/dev/null | jq -es --arg c "$c" --argjson s "$(jq -e '.cli | strings' "$CARDS/$c.live" >/dev/null 2>&1 && echo true || echo false)" "$STEPLINE"'map(select(.card == $c and stepline)) | ((last | .step == "start" and (.waitFor | IN("release", "turn", "cap"))) or $s) as $w
      | ($w | not) and (any(.step | IN("filed", "landed", "closed", "blocked")) or (last | .step == "start" and (.of | IN("file", "land"))))
      or any(.[]; (.split, .grown) | objects | (.filed, .cards) | type == "array" and length > 0)' >/dev/null 2>&1 && continue
    mapfile -t targets < <(tree "$p")
    kill -TERM "${targets[@]}" 2>/dev/null; echo "$p $c"
  done
}
# <pid>: it and every process under it, each stopped before the processes under it are looked for, so none can start
# another unseen; KILL then ends them all, and none of them runs a handler that starts one more.
freeze() { local k; kill -STOP "$1" 2>/dev/null; echo "$1"; for k in $(pgrep -P "$1"); do freeze "$k"; done; }
