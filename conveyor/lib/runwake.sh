# SPDX-License-Identifier: Apache-2.0
# At loop startup, load the action runners only if a previous queue needs service.
resumeactions() (
  [ -d "$TESTACTS" ] || return 0
  [ "$(tarecords '' 'any(.[]; .state == "queued")')" = true ] || return 0
  . "$HERE/lib/testdebug.sh" || return 1
  . "$HERE/lib/suiteplan.sh" || return 1
  . "$HERE/lib/optimizeplan.sh" || return 1
  . "$HERE/lib/codeaudit.sh" || return 1
  . "$HERE/lib/testcardact.sh" || return 1
  . "$HERE/lib/mutate.sh" || return 1
  taqueue
)
# Read the writer's time before the exit file goes away. A killed card has no exit file.
slotreleased() { # <kind> <mark> [landing card]
  local at
  if [ -e "$2" ]; then
    at=$(p_mtimens "$2")
    [ -n "$at" ] || { echo "conveyor: cannot read the release time of $2" >&2; return 1; }
    at=$((at / 1000))
  else
    at=${EPOCHREALTIME/[.,]/}
  fi
  releases+=("$1 $at ${3:-}")
}

slotended() { # <card>
  if [[ " ${landingcards:-} " == *" $1 "* ]]; then
    # The slot freed at landing can no longer be reclaimed by this card.
    releases=("${releases[@]/% "$1"/ }")
  else
    slotreleased end "$CARDS/$1.exit"
  fi
}

# A landing that waits or goes back to work takes its slot back. Leaving a wait
# with the same land mark does not release the original slot a second time.
slotrecount() { # <previous landing and waiting ids> <current landing ids>
  local entry card kept=() landingcards=$2
  for entry in "${releases[@]}"; do
    card=${entry##* }
    [[ -z $card || " $landingcards " == *" $card "* ]] && kept+=("$entry")
  done
  releases=("${kept[@]}")
  for card in $landingcards; do
    [[ " $1 " == *" $card "* ]] || slotreleased land "$CARDS/$card.nocap" "$card"
  done
  # Adopted builders and a lower cap can already have used the oldest releases.
  [ "${#releases[@]}" -gt 0 ] || return 0
  local free=$((${cap:?} - ${building:?}))
  if ((free <= 0)); then
    releases=()
  elif ((${#releases[@]} > free)); then
    # A landing is added after an end of the same recount, but its mark can be older.
    mapfile -t releases < <(printf '%s\n' "${releases[@]}" | sort -s -n -k2,2 | tail -n "$free")
  fi
}

pushbusy() { [ -n "${worker:-}" ] && [ -e "$PUSHSTATE.busy" ]; }
# Only the parent reports pack and engine changes (packturn and samecode).
pushstart() {
  rm -f "$PUSHSTATE.busy" || return 1
  # An assignment before the call would export the mark to every program of a push, its tests too.
  coproc PUSHWORK { inpushworker=1; pushworker >&2; }
  worker=$!
}
# The loop forwards card and control wakes through the coprocess pipe. A burst needs only one check.
pushwake() {
  [ -n "${PUSHWORK[1]:-}" ] && [ "${pushwoke:-}" != "$EPOCHSECONDS" ] || return 0
  pushwoke=$EPOCHSECONDS
  echo wake >&"${PUSHWORK[1]}"
}

# How many of the loop's cards in progress only wait now: alive, with <worktree>.idle standing. A card stands it while
# it sleeps out a wait on a same-file card (settle()), or for main to change on a
# red main (mainred.sh mainwait()), or for the machine hold to go (mainred.sh holdwait()), or for its seat's CLI to come back (seatwait()); never while it runs its checks or tests. The machine's count (room()) leaves
# them out; the cap on the loop's cards counts them. A card that waits for the answer to its decision (askowner(),
# lib/decision.sh) stands it too, and the cap leaves it out up to a limit (parkfree()).
idle() { # <the loop's own cards in progress, "<pid> <card>" one a line>
  local p c n=0
  while read -r p c; do [ -n "$c" ] && [ -e "$CARDS/$c.idle" ] && kill -0 "$p" 2>/dev/null && n=$((n + 1)); done <<<"$1"
  echo "$n"
}
# The mark of a card that runs no builder session now: <worktree>.nocap, holding the step, from the start of its
# review (with the judge), test or land step (began(), lib/card.sh) to the start of its next build, fix, rebase or file
# step. Only a card in its land step, not waiting on another card or on main, or in its GitHub step, waiting or not
# (cardghchecks(), lib/cardchecks.sh), or parked on its decision within the limit (decision: askowner(), lib/decision.sh; parkfree()), is left out of the loop's count against the cap (offcap()): every other card on the belt counts; one that files its follow-ups after its landing (landfile()) is in its land step.
# A card that wakes from a wait at its claim (settle(), lib/claim.sh) to run its lint, checks or tests takes the mark
# away until its next step begins: those run before the landing.
# A card whose mark becomes land frees its place under the cap, so the mark, once written, wakes the loop (wakeloop(),
# lib/control.sh) to fill it: once, not again while the mark stays land. Bug: the loop slept on to its timer.
# So does a mark that becomes decision or part (a reviewed slice waiting for a sibling to land).
capmark() { # <card> <the step it begins>
  local o='' w=land
  case $2 in
    land|github|part|decision)
      [ "$2" != decision ] || w=decision
      read -r o 2> /dev/null < "$CARDS/$1.nocap" || :; printf '%s\n' "$2" > "$CARDS/$1.nocap" && { [ "$o" = "$2" ] || wakeloop "$w"; } ;;
    review|test) printf '%s\n' "$2" > "$CARDS/$1.nocap" ;;
    *) rm -f "$CARDS/$1.nocap" ;;
  esac
}
# Whether one more card parked on its decision (mark decision) is off the cap: the first max(4, 2 x cap) are, and each
# further one counts against it, so waiting questions cannot fill the disk with worktrees. It counts the card in the
# caller's `parked`. offcaps() (pylib/snapshot/livefiles.py) keeps the same limit for the Board.
parkfree() { # <the cap>
  parked=$((parked + 1))
  [ "$parked" -le $(($1 > 2 ? $1 * 2 : 4)) ]
}
# How many of the loop's cards in progress run no builder session: alive, with <worktree>.nocap standing (capmark()).
# Prints "<those off the cap: landing without a wait, in GitHub, waiting for a part or parked on a decision (these last three stay
# off-cap with .idle)> <those that wait (<worktree>.idle)> <in their review step, not waiting> <in their test step, not
# waiting> [off-cap card ids]|[ids of waiting land cards and of decision cards past parkfree()'s limit]".
# A card of the second list that goes off the cap later is no new release (slotrecount()): its mark's time is old.
offcap() { # <the loop's own cards in progress, "<pid> <card>" one a line>
  local p c s n=0 w=0 r=0 t=0 landing='' waiting='' parked=0
  while read -r p c; do
    [ -n "$c" ] && kill -0 "$p" 2>/dev/null || continue
    read -r s 2>/dev/null < "$CARDS/$c.nocap" || continue
    if [ "$s" = github ] || [ "$s" = part ] || { [ "$s" = decision ] && parkfree "$cap"; }; then
      n=$((n + 1)); landing+=" $c"
      [ ! -e "$CARDS/$c.idle" ] || w=$((w + 1))
    elif [ -e "$CARDS/$c.idle" ]; then
      w=$((w + 1))
      case $s in land|decision) waiting+=" $c" ;; esac
    else
      case $s in land) n=$((n + 1)); landing+=" $c" ;; review) r=$((r + 1)) ;; test) t=$((t + 1)) ;; esac
    fi
  done <<<"$1"
  echo "$n $w $r $t $landing|$waiting"
}
# A seat can hold just one issue. Keep the first reset among those seats and any existing deadline.
guardclock() {
  local at
  at=$(jq -r "$GUARDRESET"'select(.threshold != null and .pct >= .threshold) | .resetsAt | reset | ceil' <<<"$1") || return 1
  if [ -n "$at" ] && { [ -z "${ruleat:-}" ] || [ "$at" -lt "$ruleat" ]; }; then ruleat=$at; fi
}
# A project can reach the deadline before the machine loop. Recheck under the host lock before clearing it.
machinepauseclock() {
  [ -f "$HOST" ] && grep -q '"pauseUntil"' "$HOST" || return 0
  ruleat=$(jq -rs 'select(length == 1) | .[0] | objects | select(.mode == "pause")
    | .pauseUntil | strings | fromdate?' "$HOST") || return 1
  if [ -n "$ruleat" ] && [ "$ruleat" -le "${CONVEYOR_NOW:-$EPOCHSECONDS}" ]; then
    machinepauseend
    ruleat=''
  fi
}

# The reader can replace the issue list while keeping its modification time.
dispatchmarks() {
  local file
  for file in "$STATE" "$CONTROL" "$ISSUES" "$MACH/released" "$GHLIMIT" "$HOST"; do
    [ ! -e "$file" ] || p_filekey "$file" || return 1
  done
}

# Check the cards even when a different job or signal ended the wait first.
dispatchready() { # <pid to card map> <cards already off the cap> <file marks>
  local -n owned=$1
  local pid card cards='' marks
  dispatchclock && return 0
  [ -z "$dispatch" ] || return 0
  # Any writer can send URG before the record server sees the write.
  [ "$(dispatchmarks)" = "$3" ] || return 0
  for pid in "${!owned[@]}"; do
    kill -0 "$pid" 2>/dev/null || return 0
    card=${owned[$pid]% *}
    # cardrun signals just before exiting. cardsbusy still counts any live process.
    [ ! -s "$CARDS/$card.exit" ] || return 0
    cards+="$pid $card"$'\n'
  done
  # All cards in one count: alone, a card past the parked limit (parkfree()) looks off the cap at each check.
  read -r _ _ _ _ marks <<<"$(offcap "$cards")"
  for card in ${marks%%|*}; do [[ " $2 " == *" $card "* ]] || return 0; done
  return 1
}

# A pin can change after the restart check. Recheck it before sleeping.
pinchanged() {
  [ -z "$FOLLOW" ] || return 0
  enginepin p f || { p=''; f=''; }
  if installed "$p" ro && [ -f "$VERSIONS/$p/conveyor/conveyor.sh" ]; then
    machined "$VERSIONS/$p/conveyor/conveyor.sh" && return 0
    echo "conveyor: the pack pins Conveyor commit $p, which has no machine's Conveyor: its cards would pass the machine's cap, pause and room; pin a newer commit" >&2; exit 1
  fi
  # Following the plugin's main with no commit taken yet: the loop waits, picking nothing, for take() to take one.
  if [ -n "$p" ] || [ -z "$f" ]; then
    echo "conveyor: the pack pins Conveyor commit ${p:-(none readable)}, which is not installed and verified: run conveyor install <commit>" >&2; exit 1
  fi
  return 1
}

# A pid can be reused even by another child of this loop.
jobmark() {
  local -n pid=$1 born=${1}start
  pid=$2
  born=$(p_started "$pid") || ! p_jobruns "$pid"
}

restartwait() {
  new=''
  if [ "${restartwhy:-}" != "$1" ]; then
    echo "conveyor: restart waits for $1"
    restartwhy=$1
  fi
}

restartcheck() {
  if [ -z "$new" ]; then restartsince='' restartwhy=''; return 0; fi
  restartsince=${restartsince:-$EPOCHSECONDS}
  # Stop only repeatable upkeep. The batch can be filing a review and must finish.
  if upkeeps; then batcher='' upkeepend; fi
  if pushbusy; then restartwait "the push"
  elif [ -n "${reviver:-}" ]; then restartwait "the lost card check"
  elif [ -n "${archiver:-}" ]; then restartwait "the archive job"
  elif [ -n "${checker:-}" ]; then restartwait "the issue check"
  elif [ -n "${batcher:-}" ]; then restartwait "the Self-heals batch"
  fi
}

dispatchpick() {
  local hb=1 job born picktrace=''
  if [ -n "${eventat:-}" ]; then
    picktrace=$recorddir/pick.times
    printf 'start %s\n' "$eventat" > "$picktrace" || return 1
  fi
  for job in checker batcher reviver archiver keeper; do
    [ -n "${!job:-}" ] || continue
    born=${job}start
    if ! p_jobruns "${!job}" || [ "$(p_started "${!job}")" != "${!born:-}" ]; then
      printf -v "$job" %s ''
    fi
  done
  # A take can wake a loop just after its scheduled look. Run the restart path on that
  # wake and when a job holding a pending restart ends.
  if [ -n "${serve:-}" ] && { [ "$eventkind" = wake ] || [ -n "${restartsince:-}" ]; } && stale; then
    eventkind=timer
  fi
  case $eventkind in
    run|timer)
      deadline='' turnstart=$SECONDS
      failed=open
      turnopen || return 1 ;;
    *)
      failed=picks
      pushensure event || return 1
      packturn
      pickcontrol ;;
  esac
  # Apply blocks before a released slot can be used.
  pickmark open
  failed=ended
  if [ "$eventkind" != wake ] || { [ -n "$scanner" ] && ! kill -0 "$scanner" 2>/dev/null; }; then
    cardchecks mine stuck || return 1
  fi
  turnended || return 1
  pickmark ended
  failed=count
  case $eventkind in
    run|timer)
      turncount || return 1
      if [ -n "$old" ] && [ -n "$new" ]; then
        # Only a busy whole-feature review returns here. Keep picking until the next check.
        turnrestart || return 1
      elif pinskips; then
        [ -n "$serve" ] || return 0
        if pinchanged; then deadline=$SECONDS; return 0; fi
      fi
      failed=picks
      turnask || return 1 ;;
    *)
      cardsbusy wake || return 1
      blockhold
      turnsay
      failed=picks
      # Only retried issues may use a slot once a bounded run has spent its starts.
      if [ "$left" = 0 ] && [ ! -s "$RETRIED" ]; then
        slotupdate && [ ! -e "$recorddir/failed" ]
        return
      fi
      issuesstart "$loopid" "$running"
      turneligible event || return 1
      # A bounded run can end on the first fresh list. Give unblocked cards back before its last pick.
      if [ -z "$serve${checker:-}" ] && [ "$running" = 0 ] && [ "$asking" = 1 ] && [ -n "$issues" ]; then
        issuework
      fi ;;
  esac
  [ ! -e "$recorddir/failed" ] || return 1
  if [ -n "$asking" ]; then
    pickmark eligible
    turnpickstep; hb=$?
    [ ! -e "$recorddir/failed" ] || return 1
  fi
  if [ "$hb" = 2 ]; then deadline=$SECONDS waits=1; return 0; fi
  # A first start can arm the stuck-card clock while the loop was idle.
  if [ "$hb" = 0 ] && [ -z "$scanner" ] && (( SECONDS >= scanat )); then
    cardchecks mine stuck || return 1
  fi
  if [ "$eventkind" = run ] || [ "$eventkind" = timer ]; then
    turnside
    archivejob || return 1
  fi
  # The first issue list can arrive after startup. A bounded run may end on that wake.
  if [ "$asking" = 1 ] && [ "$now" = running ] && [ "$building" -lt "$cap" ] && [ -s "$SELFHEALS" ] &&
      [ -z "${batcher:-}${restartsince:-}${due:-}" ] && (( SECONDS - ${btried:--1000000} >= UPKEEPGAP )); then
    # upkeepend sends TERM and waits so any in-flight filing finishes healsholdnow() and prints its result.
    btried=$SECONDS
    ( batchstop=''; trap 'batchstop=1' TERM
      healsharmbatch
      [ -n "$batchstop" ] || healsselfbatch ) 8>&- </dev/null & jobmark batcher "$!" || return 1
  fi
  case $eventkind in wake|job) return 0 ;; esac
  [ "$hb" = 1 ] || return 0
  if [ -n "$serve" ] && [ -z "$nopack" ] && [ -z "$new" ] && [ "$running" = 0 ] && ! pushbusy && [ $((SECONDS - gtried)) -ge "$UPKEEPGAP" ] \
    && { [ -z "$merger" ] || ! p_jobruns "$merger"; }; then
    gtried=$SECONDS; ( idlemerge ) 8>&- < /dev/null & merger=$!
  fi
  return 0
}
