# SPDX-License-Identifier: Apache-2.0
. "${BASH_SOURCE[0]%/*}/automations.sh" || return 1
# Only the blocked numbers depend on history. issuework asks for fresh tracker answers each time.
blockedissues() {
  local f=$ST/blocked-issues.cache key last nums
  key=$(p_filekeys "$STATE" "$STATE.checked" | p_sha256) || return 1
  if [ -f "$f" ] && { IFS= read -r last && [ "$key" = "$last" ] && cat; } < "$f"; then
    return 0
  fi
  nums=$(turncards history | jq -rs 'map(select(.step != "push")) | group_by(.card)[]
    | select((map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | . as $e
        | [range(length) as $i | $e[$i] | select(.step != "pushed" and (.step != "blocked" or ($e[$i + 1:] | all(.step == "blocked"))))] | last | .step) == "blocked")
    | .[0].issue' | sort -un) || return 1
  printf '%s\n' "$key" "$nums" > "$f.$BASHPID" && mv -f "$f.$BASHPID" "$f" \
    || echo "conveyor: could not save the blocked issues in $f" >&2
  printf '%s\n' "$nums"
}
# The Conveyor commit a card of the loop runs now: the one its last switch to new code named on its start line
# (began(), lib/card.sh), else the one it started on (took, or ranon: run()).
cardcode() { # <card> <the commit it started on>
  local t
  t=$(stdb ask card "$1" 2>/dev/null | jq -rs --arg c "$1" 'map(select(.card == $c and .step == "start" and .engine)) | last | .engine // empty' 2>/dev/null) \
    && [ -n "$t" ] && echo "$t" || echo "$2"
}
# A card's last step: its last record line's (the step a start line opens).
cardstep() { # <card>
  stdb ask card "$1" 2>/dev/null | jq -rs --arg c "$1" 'map(select(.card == $c)) | last | if .step == "start" then .of else .step end | strings' 2>/dev/null
}

# The jobs serve starts beside the cards once a minute: mutation checks, the whole test on main, the test-speed survey,
# the checks of the last push, and due scheduled automations.
turnside() {
  # A Board restart can leave requests without a worker.
  if [ -n "$serve" ] && [ -z "$new" ] && [ -z "$nopack" ] && [ $((SECONDS - utried)) -ge "$UPKEEPGAP" ]; then
    utried=$SECONDS
    mutstart || echo "conveyor: could not start the requested mutation checks" >&2
  fi
  # The whole test on main (maintest()), looked at once a minute: a job beside the cards, never counted as one, and
  # given no run lock (fd 8), so a loop that ends while it runs leaves the checkout free for the next loop.
  if [ -n "$serve" ] && [ -z "$new" ] && [ -z "$nopack" ] && [ $((SECONDS - mtried)) -ge "$UPKEEPGAP" ] && { [ -z "$tester" ] || ! p_jobruns "$tester"; }; then
    mtried=$SECONDS
    ( maintest; tc_idle ) 8>&- < /dev/null & tester=$!
  fi
  # The weekly or monthly test-speed survey's issue (survey(), lib/survey.sh, by the pack's test.survey), looked at
  # once a minute, along with the list of models with no price.
  if [ -n "$serve" ] && [ -z "$new" ] && [ -z "$nopack" ] && [ $((SECONDS - stried)) -ge "$UPKEEPGAP" ] && ! p_jobruns "$surveyor"; then
    stried=$SECONDS; ( survey; noprice || : ) 8>&- </dev/null & surveyor=$!
  fi
  # The checks of the last push, read once a minute, so a red one gets its fix card with no Board and no Foreman open.
  if [ -n "$serve" ] && [ -z "$new" ] && [ -z "$nopack" ] && [ $((SECONDS - ${citried:--1000000})) -ge "$UPKEEPGAP" ] && { [ -z "${cirepairer:-}" ] || ! p_jobruns "$cirepairer"; }; then
    citried=$SECONDS; ( cirepairturn ) 8>&- </dev/null & cirepairer=$!
  fi
  # Due scheduled automations (automationsturn(), lib/automations.sh), checked once a minute with per-automation locks.
  if [ -n "$serve" ] && [ -z "$new" ] && [ -z "$nopack" ] && [ $((SECONDS - ${autried:--1000000})) -ge "$UPKEEPGAP" ] && { [ -z "${automator:-}" ] || ! p_jobruns "$automator"; }; then
    autried=$SECONDS; ( automationsturn ) 8>&- </dev/null & automator=$!
  fi
}

# The loop owns this private socket. Keep the pid and folder until the EXIT trap, after run's locals go away.
recordlaunch() {
  # The server signals the loop when a record changes or a machine slot opens.
  [ "$1" != "${loopid:-}" ] || set -- "$1" "$STATE" "$CONTROL" "$MACH/released" "$GHLIMIT" "$HOST"
  PYTHONPATH="$HERE" exec python3 -S -c "$PYMOD" pylib.daemon --loop "$CONVEYOR_STDB_SOCK" "$@"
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
  if p_alive "$recordpid" "$recordborn"; then kill -"${1:-TERM}" "$recordpid" 2>/dev/null; fi
  wait "$recordpid" 2>/dev/null
  recordpid=''
}
recordfault() {
  recordstop KILL
  echo "conveyor: $1" >&2
  printf '%s\n' "$1" > "$ST/record.error"
  exit 1
}
recordend() {
  [ "${recordowner:-}" = "$BASHPID" ] && [ -n "${recorddir:-}" ] || return 0
  # Keep the direct-read signal until a busy push has finished its last check.
  if [ -e "$recorddir/direct" ]; then pushjoin finish; fi
  recordstop
  rm -f "$recorddir/sock" "$recorddir/failed" "$recorddir/stuck" "$recorddir/pick.times"
  rm -f "$recorddir/pushturn" "$recorddir/pushturn.new" "$recorddir/direct"
  rmdir "$recorddir"
  recorddir=''
}

# Only the parent can reap a card. Return its identity with the step so a late answer
# cannot end another card that took the same slot or pid.
stuckscan() { # <pid to card map>
  local -n cards=$1
  local pid card step how
  for pid in "${!cards[@]}"; do
    card=${cards[$pid]% *}
    if read -r _ step how < <(stuckcard "$card" turn) && [ "$how" = stuck ]; then
      echo "$pid $card $step" || return 1
    fi
  done
}

scanend() {
  [ -z "${scanner:-}" ] || ! p_jobruns "$scanner" || endall "$scanner"
  scanner=''
}

# Check the loop's own cards only while it has some. Lost cards can be left by
# another loop even when this one has none. Neither check holds up a pick.
checkgap=30
cardchecks() { # <pid to card map> <pid to stuck step map>
  local -n owned=$1 found=$2
  local pid card step
  if [ -n "$scanner" ] && ! kill -0 "$scanner" 2>/dev/null; then
    scanner=''
    while read -r pid card step; do
      [[ ${owned[$pid]:-} != "$card "* ]] || found[$pid]=$step
    done < "$recorddir/stuck" || return 1
  fi
  if [ -z "$scanner" ] && (( ${#owned[@]} > ${#found[@]} && SECONDS >= scanat )); then
    scanat=$((SECONDS + checkgap))
    stuckscan "$1" 8>&- </dev/null > "$recorddir/stuck" & scanner=$!
  fi
  if (( SECONDS >= lostat )) && [ -z "$new$reviver${restartsince:-}" ]; then
    lostat=$((SECONDS + checkgap))
    ( revive "$(for pid in "${!owned[@]}"; do echo "${owned[$pid]% *}"; done)" ||
        echo "conveyor: the check for lost cards failed. The loop tries again in $checkgap seconds." >&2 ) 8>&- </dev/null & jobmark reviver "$!" || return 1
  fi
}

archivejob() {
  local last ARCHEVERY=3600
  if [ -z "$archiveat" ]; then
    archiveat=0
    if [ -f "$ARCHLAST" ] && [ "$(<"$ARCHLAST")" = 0 ] && read -r last _ < <(p_mtimes "$ARCHLAST"); then
      archiveat=$((SECONDS + last + ARCHEVERY - EPOCHSECONDS))
    fi
  fi
  if [ -z "$archiver$new${restartsince:-}" ] && (( SECONDS >= archiveat )); then
    local current
    current=$(ctl) || return 1
    [ "$(nowof "$current")" = '[]' ] || return 0
    archiveat=$((SECONDS + ARCHEVERY))
    archiverun 8>&- </dev/null & jobmark archiver "$!" || return 1
  fi
}

# A long idle or poll setting must not postpone a clock. A job still running
# past its deadline gets no second copy.
jobtimer() { # <last clock check> <deadline and job pid> ...
  local start=$1 at pid clocknow=$SECONDS
  shift
  while (( $# )); do
    at=$1 pid=$2
    shift 2
    # Earlier clocks were already checked, including jobs with no work.
    (( at > start && at - clocknow < t )) || continue
    if (( at <= clocknow )); then
      p_jobruns "$pid" && continue
      t=0
      break
    fi
    t=$((at - clocknow))
  done
}
recordretry() {
  [ -z "$recordtried" ] || recordfault "The record server failed after restart. No card picked."
  recordtried=1
  echo "conveyor: restarting the record server" >&2
  recordstop KILL
  if ! recordstart; then
    # A busy worker cannot read its pipe until the push ends.
    : > "$recorddir/direct" || exit 1
    recordfault "The record server could not restart. No card picked."
  fi
  rm -f "$recorddir/failed" || exit 1
}
# recordretry handles an unresponsive server with one immediate restart. Other failures share a limit of 5
# across picks, open, ended and count. A successful dispatch resets it.
dispatchretry() { # <part>
  if [ -e "$recorddir/failed" ]; then recordretry; return; fi
  failures=$((failures + 1))
  [ "$failures" -lt 5 ] || { echo "conveyor: the step '$1' failed 5 times in a row. The loop ends." >&2; exit 1; }
  echo "conveyor: the step '$1' failed. The loop tries again in 1 second." >&2
  sleep 1
}
# stop, under the lock: which of the loop's cards in progress end, given as "<pid> <card>" lines. A card that
# has begun filing its follow-ups or landing (read past a fit's or lint's start line: stepline, lib/records.sh) is
# left to finish: stopped there, it could leave filed issues with no landing. So is a card that has begun filing the slices of a split (splitcheck(): lib/slices.sh) or has
# filed them: stopped, its issue would go back to the queue with its slices open. Under the lock, none of them can
# begin either while this asks. A card that waits at its land step for another part (partlandwait(), lib/partwait.sh), a release run (releasewait(), lib/push.sh),
# or after a landing that failed waits for room under the cap (caphold(), lib/cardland.sh), or waits for its seat's CLI (seatwait(), lib/control.sh: its live record names the CLI, so a filed line before it does not spare it), has begun neither (it files its follow-ups only once it has landed), and ends (bug #1076:
# left, it landed after the stop once the run ended), unless it has filed slices: then it is left to finish, and the stopped loop lets it go from its wait for room
# (capfree(), lib/cardland.sh, in turncount()). Each card that ends has its processes killed here, all of them (the card, its session or review, the timeout around it), and prints its card id.
halt() { # <pid> <card> lines
  local p c localprocs
  local -a targets
  # A card can start a session while the loop waits for this lock.
  localprocs=$(p_children) || return 1
  [ -n "$localprocs" ] || { echo "conveyor: cannot stop cards with an empty process list" >&2; return 1; }
  while read -r p c; do
    [ -n "$p" ] && kill -0 "$p" 2>/dev/null || continue
    stdb ask card "$c" 2>/dev/null | jq -es --arg c "$c" --argjson s "$(jq -e '.cli | strings' "$CARDS/$c.live" >/dev/null 2>&1 && echo true || echo false)" "$STEPLINE"'map(select(.card == $c and stepline)) | ((last | .step == "start" and (.waitFor | IN("release", "turn", "part", "cap"))) or $s) as $w
      | ($w | not) and (any(.step | IN("filed", "landed", "closed", "blocked")) or (last | .step == "start" and (.of | IN("file", "land"))))
      or any(.[]; (.split, .grown) | objects | (.filed, .cards) | type == "array" and length > 0)' >/dev/null 2>&1 && continue
    mapfile -t targets < <(tree "$p")
    kill -TERM "${targets[@]}" 2>/dev/null; echo "$p $c"
  done
}
# A card that halt() ended: its issue goes back to the queue, its work removed. One with a run on GitHub
# (<worktree>.github, lib/cardchecks.sh) is given back as revive() gives back a card whose process was gone, its work and
# that run kept, so its next card goes on with the run. Bug: the next card started a second run beside the first one.
stoppedback() { # <card> <issue>
  local c=$1 n=$2 wt=$CARDS/$1 id=$2
  stopped "$c" "$n"
  if [ -s "$wt.github" ]; then
    [ "$n" != 0 ] || id=$c
    gonewt "$c" "$wt" "$(cardstep "$c")" && ( block "$c" "$n" "$wt" "$GONE" ) && locked retry "$id" \
      && echo "conveyor: stopped card $c, its work and its GitHub check kept; issue #$n is back in the queue" \
      || echo "conveyor: stopped card $c, but it was not given back to the queue: \`retry $id\` gives it back" >&2
    rm -f "$CARDS/$c.exit"; return
  fi
  clean "$wt"; rm -f "$CARDS/$c.exit"
  locked moveout '.card == $c' --arg c "$c" && echo "conveyor: stopped card $c; issue #$n is back in the queue" \
    || echo "conveyor: stopped card $c, but its lines could not be moved out of the card records: retry #$n by hand" >&2
}
# <pid>: it and every process under it, each stopped before the processes under it are looked for, so none can start
# another unseen; KILL then ends them all, and none of them runs a handler that starts one more.
freeze() { local k; kill -STOP "$1" 2>/dev/null; echo "$1"; for k in $(pgrep -P "$1"); do freeze "$k"; done; }
