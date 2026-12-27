#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the wait for events and clocks (turnwait(), lib/run.sh), and the end of a `run` (runends(),
# and its end on a moved pin).
# t_runreaps calls serveeng() and nojobs(), from helpers/serve.sh, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"

# Only serve's turns show whether the job spans the card and is gone before the next idle wait.
t_sleepactive() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.preventSleep = true'
  inhibit() { echo "$BASHPID" >> "$STUB/starts"; ev_signal awake; exec sleep 300; } # sleep: stand in for the inhibitor until the loop stops it
  serveeng "$SRC" 'nojobs
    asked >/dev/null || exit 1
    card() { ev_wait awake 10 && record "$1" "$2" closed ok; }
    eval "orig_$(declare -f turnask)"
    turnask() { if [ -e "$STUB/ready" ]; then orig_turnask; else asking=""; fi; }
    turnwait() {
      [ "$running" = 0 ] || { wait "${!mine[@]}"; return; }
      if [ ! -e "$STUB/ready" ]; then
        [ ! -e "$STUB/starts" ] || exit 2
        : > "$STUB/ready"
        return
      fi
      kill "$timer"; wait "$timer" 2>/dev/null
      [ -s "$STUB/starts" ] && ! kill -0 "$(cat "$STUB/starts")" 2>/dev/null || exit 3
      exit 0
    }
    CONVEYOR_INHIBIT_CMD=inhibit run 1 serve' > "$STUB/run.out" 2>&1 &&
    [ "$(wc -l < "$STUB/starts")" -eq 1 ] && [ -n "$(st 'select(.issue == 7 and .step == "closed")')" ] \
    || fail "serve did not hold one inhibitor just for the running card: $(tail "$STUB/run.out")"
}

# A real pick and end exercise both counts where a default pack could start the command.
t_sleepdefault() {
  setup "[$(issue 7 2026-01-01)]"
  serveeng "$SRC" 'nojobs
    inhibit() { : > "$STUB/unwanted"; }
    card() { record "$1" "$2" closed ok; }
    CONVEYOR_INHIBIT_CMD=inhibit run 1' > "$STUB/run.out" 2>&1 &&
    [ -n "$(st 'select(.issue == 7 and .step == "closed")')" ] && [ ! -e "$STUB/unwanted" ] \
    || fail "a default run did not finish without an inhibitor: $(tail "$STUB/run.out")"
}

t_sleepunavailable() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.preventSleep = true'
  # Stage the edit directly so build and review cannot exhaust the inhibitor test's deadline.
  # loop: a failed inhibitor must warn only once across card updates and still allow a real landing.
  serveeng "$SRC" 'nojobs; stubissues
    turnupkeep() { :; }
    card() {
      rulewt "$1" "echo two >> a.txt"
      locked land "$1" "$2" "$CARDS/$1" "title $2 (#$2)" "{}"
    }
    CONVEYOR_INHIBIT_CMD=false run 1' > "$STUB/run.out" 2>&1 &&
    [ "$(grep -c 'cannot prevent idle sleep' "$STUB/run.out")" = 1 ] && # sleep: count the notice about idle sleep
    [ -n "$(st 'select(.issue == 7 and .step == "landed" and .result == "ok")')" ] \
    || fail "failed inhibitor did not warn once and let #7 land: $(tail "$STUB/run.out"); $(tail -1 "$ST/cards.jsonl")"
}

# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug (issue 881): a job beside the cards (relfixes(), started every UPKEEPGAP seconds) that ended during the turn ended
# the turn's wait at once, so the loop ran turn after turn with no wait, and the machine cases' turn count (the
# timer's sleep) never moved. The wait goes on to the timer past such a job, and still ends at once on a card that
# has already ended.
t_turnwait() {
  eval "$(sed -n '/^turnwait() {/,/^}/p' "$SRC/lib/run.sh")"
  declare -f turnwait >/dev/null || fail "no turnwait() in lib/run.sh"
  local -A mine=()
  local timer worker prober s w side
  # Stand-ins for the loop's jobs: a card still building, a push worker still running, a job beside the cards that ends at
  # once, a machine hold's look that ended at an earlier turn (prober is never cleared), the timer.
  sleep 30 & mine[$!]='c1-1 1' # sleep: a card that still builds
  sleep 30 & worker=$! # sleep: the push worker that still runs
  ( exit 0 ) & side=$!
  ( exit 0 ) & prober=$!
  sleep 0.2 # sleep: the other jobs have ended before the wait starts, as relfixes() had
  sleep 1 & timer=$!; s=$EPOCHREALTIME # sleep: the turn's timer
  turnwait; w=$(( (${EPOCHREALTIME/[.,]/} - ${s/[.,]/}) / 1000 ))
  kill "$timer" "$worker" "${!mine[@]}" 2>/dev/null; wait "$timer" "$worker" "${!mine[@]}" "$side" "$prober" 2>/dev/null
  worker=''
  [ "$w" -ge 900 ] || fail "the turn's wait ended after ${w} ms, on a job beside the cards that had ended, not on its 1 s timer"
  # A card that ended before the wait: the wait ends at once, so the turn that follows counts it as gone.
  mine=(); ( exit 3 ) & mine[$!]='c2-2 2'
  sleep 0.2 # sleep: the card has ended before the wait starts
  sleep 5 & timer=$!; s=$EPOCHREALTIME # sleep: the turn's timer, which must not be waited out
  turnwait; w=$(( (${EPOCHREALTIME/[.,]/} - ${s/[.,]/}) / 1000 ))
  kill "$timer" 2>/dev/null; wait "$timer" "${!mine[@]}" 2>/dev/null
  lim=$(loadlimit 2000 5000) # under the timer's 5 s
  [ "$w" -lt "$lim" ] || fail "the turn's wait did not end at once on a card that had ended (${w} ms; limit $lim ms: 2000 ms times the load factor $CASE_LOAD)"
}

# Bug (issue 1260): bash's `wait -n` passes over a pid that is no child of the shell, or one the shell has already
# forgotten, so a card that had ended in that way did not end the turn's wait: it went on to the timer (5 s). An adopted
# card (started by an earlier loop) is such a pid; the wait must end at once on it, as on a card of this shell's.
t_turnwaitadopted() {
  eval "$(sed -n '/^turnwait() {/,/^}/p' "$SRC/lib/run.sh")"
  declare -f turnwait >/dev/null || fail "no turnwait() in lib/run.sh"
  local -A mine=()
  local timer pusher='' prober='' s w lim pid
  pid=$( (sleep 0.1 & echo $!) ) # sleep: a card of another shell, which ends at once
  mine[$pid]='c3-3 3'
  sleep 0.5 # sleep: the card has ended before the wait starts
  sleep 5 & timer=$!; s=$EPOCHREALTIME # sleep: the turn's timer, which must not be waited out
  turnwait; w=$(( (${EPOCHREALTIME/[.,]/} - ${s/[.,]/}) / 1000 ))
  kill "$timer" 2>/dev/null; wait "$timer" 2>/dev/null
  lim=$(loadlimit 2000 5000) # under the timer's 5 s
  [ "$w" -lt "$lim" ] || fail "the turn's wait did not end at once on an adopted card that had ended (${w} ms; limit $lim ms: 2000 ms times the load factor $CASE_LOAD)"
}

# Bug (decisionthird stalled after its card blocked): bash 5.3 can go on listing a job as running in `jobs -rp` after
# its process has ended and been reaped (one that ends while the loop's URG wake cuts short `wait -n`). cardsrun()
# counted it as a card, so running stayed 1 with no card left, and runends() never let the `run` end; a machine hold's
# look (prober) so listed held it too. The jobs stand-in gives that list: the ended job, a card that still builds, and
# pid 1, a pid used again by a process that is no job of this shell. Only the card counts, and the run may end once it
# has ended.
t_runghostjob() {
  eval "$(sed -n '/^cardsrun() {/,/^}/p; /^runends() {/,/^}/p; /^upkeeps() {/p' "$SRC/lib/run.sh")"
  declare -f cardsrun runends upkeeps >/dev/null || fail "no cardsrun(), runends() or upkeeps() in lib/run.sh"
  # shellcheck disable=SC2034 # took, serve and waits are read by the cardsrun() and runends() under test
  local -A mine=() took=()
  # shellcheck disable=SC2034
  local running runcards ghost card serve='' pusher='' waits='' prober
  ( exit 0 ) & ghost=$!; wait "$ghost"
  sleep 30 & card=$!; mine[$card]='c1-1 1' # sleep: a card that still builds
  # shellcheck disable=SC2329 # called by p_jobs(), in the cardsrun() and runends() under test
  jobs() { printf '%s\n' "$ghost" "$card" 1; }
  cardsrun
  kill "$card" 2>/dev/null; wait "$card" 2>/dev/null; mine=()
  [ "$running" = 1 ] && [ "$runcards" = $'c1-1\n' ] \
    || { unset -f jobs; fail "with an ended job and a pid of another process listed beside the card, cardsrun() counted running=$running, cards '${runcards//$'\n'/ }': want 1, c1-1"; }
  prober=$ghost; cardsrun
  [ "$running" = 0 ] \
    || { unset -f jobs; fail "with the card gone, cardsrun() still counted running=$running from an ended job and a pid of another process"; }
  # The stand-in stays until runends() has run: the real job list no longer holds the reaped prober, so a runends()
  # that trusts `jobs -rp` would pass only with the stand-in gone.
  runends || { unset -f jobs; fail "runends() kept the run going on a machine hold's look (prober) that had ended and that \`jobs -rp\` still listed"; }
  unset -f jobs
}

# Bug (harmbatchloop timed out after all four cards finished): cardsrun() counted as a card every live job of the loop
# that no side-job name (pusher, prober and the rest) held, so a job that is no card kept running at 1 with mine empty,
# and runends() never let the second `run` end: it waited one POLL after another. Here a live job no name holds runs
# beside one card; only the card counts, and once it has ended the run may end.
t_runstrayjob() {
  eval "$(sed -n '/^cardsrun() {/,/^}/p; /^runends() {/,/^}/p; /^upkeeps() {/p' "$SRC/lib/run.sh")"
  declare -f cardsrun runends upkeeps >/dev/null || fail "no cardsrun(), runends() or upkeeps() in lib/run.sh"
  # shellcheck disable=SC2034 # took, serve, pusher, waits and prober are read by the cardsrun() and runends() under test
  local -A mine=() took=()
  # shellcheck disable=SC2034
  local running runcards stray card serve='' pusher='' waits='' prober='' got
  sleep 30 & stray=$! # sleep: a live job of the loop that is no card and that no side-job name holds
  sleep 30 & card=$!; mine[$card]='c1-1 1' # sleep: a card that still builds
  cardsrun; got="$running ${runcards//$'\n'/ }"
  kill "$card" 2>/dev/null; wait "$card" 2>/dev/null; unset 'mine[$card]'
  cardsrun; got+="| $running"
  runends; got+=" ends $?"
  kill "$stray" 2>/dev/null; wait "$stray" 2>/dev/null
  [ "$got" = '1 c1-1 | 0 ends 0' ] \
    || fail "with a live job that is no card beside card c1-1, then with the card gone, cardsrun() and runends() gave '$got', not '1 c1-1 | 0 ends 0': the job was counted as a card"
}

# Bug (1.12.0 release, serve): a `run` counted its cards running (cardsrun()) after turnended() had looked at
# them, so a card whose job ended between the two was in no count and was not ended: the run ended with the card still
# in mine, its <card>.exit left in the cards folder, and any process of it left holding the run lock. Here run() picks
# #7 and lets it close just after turnended(). The run must reap that card before it ends.
t_runreaps() {
  local c
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables += {idle: 1, poll: 1}'
  # loop: only run can miss a child between processing exits and recounting slots.
  serveeng "$SRC" 'nojobs
    card() { ev_wait close7 20 && : > "$STUB/go" && record "$1" "$2" closed ok; }
    eval "orig_$(declare -f turnended)"
    turnended() {
      orig_turnended || return 1
      if [ -n "${!mine[*]}" ]; then ev_signal close7 && wait "${!mine[@]}"; fi
    }
    run 1' > "$STUB/run.out" 2>&1
  c=$(st 'select(.issue == 7 and .step == "picked") | .card')
  [ -n "$c" ] && [ -e "$STUB/go" ] || fail "run 1 did not pick #7 and start its card: $(cat "$STUB/run.out")"
  [ ! -e "$T/$CASE/cards/$c.exit" ] \
    || fail "run 1 ended with card $c not ended by the loop (its job ended between turnended() and the count): $c.exit is left; $(cat "$STUB/run.out")"
}

# A long idle wait used to postpone checks. Advance the clock without sleeping,
# with a pick between deadlines to catch jobs that ran on every turn.
t_jobclocks() {
  setup '[]'
  fx_in 'unset SECONDS
    declare -A mine=() stuck=()
    serve=1 new= nopack= tester= muter= surveyor= scanner= reviver= archiver=
    scanat=0 lostat=0 archiveat=0 mtried=-1000 utried=-1000 stried=-1000 ktried=-1000
    gtried=-1000 atried=-1000 rtried=-1000 ttook=-1000 keeper= merger= asker= fixer= taker=
    running=1 POLL=7200
    turnwait() { echo "$t" >> "$STUB/timers"; }
    maintest() { :; }; mutnext() { touch "$STUB/idle-mutation"; }; noprice() { :; }
    survey() { echo "$SECONDS" >> "$STUB/side"; }
    revive() { echo "$SECONDS" >> "$STUB/lost"; }
    archiverun() { echo "$SECONDS" >> "$STUB/archive"; }
    for SECONDS in 0 15 30 60 3599 3600; do
      turnstart=$SECONDS deadline=
      cardchecks mine stuck; turnside; archivejob
      runpause
      wait; reviver= archiver=
    done
    # Picks crossed both card deadlines and the loop slept another full poll.
    mine[1]="card 1"
    SECONDS=129 turnstart=129 deadline= lostat=130 scanat=130 POLL=30
    cardchecks mine stuck
    SECONDS=133
    runpause
    # A running side job must not force a spin, but its ended pid must not hide a due check.
    mkfifo "$STUB/survey" || exit 1
    read -r _ < "$STUB/survey" & surveyor=$!
    deadline= scanat=160 lostat=160 stried=$((SECONDS - UPKEEPGAP))
    runpause
    echo done > "$STUB/survey"
    wait "$surveyor" || exit 1
    runpause'
  [ ! -e "$STUB/idle-mutation" ] || fail "turnside started an idle mutation check"
  [ "$RC" = 0 ] && [ "$(head -2 "$STUB/timers" | xargs)" = "30 15" ] &&
    [ "$(tail -3 "$STUB/timers" | xargs)" = "0 27 0" ] &&
    [ "$(xargs < "$STUB/lost")" = "0 30 60 3599" ] &&
    [ "$(xargs < "$STUB/side")" = "0 60 3599" ] &&
    [ "$(xargs < "$STUB/archive")" = "0 3600" ] \
    || fail "wrong waits, lost checks, side jobs or archives: $(cat "$STUB"/{timers,lost,side,archive} "$T/$CASE/run.out")"
}

# A replacement start used to have no wait of its own.
t_dispatchend() {
  dispatchcase end
  jq -es 'map(select(.action == "start" and (.card | endswith("-8")))) |
    length == 1 and (.[0] | .kind == "end" and .event > 0 and .event <= .choice and .choice <= .started)' "$ST/dispatch.jsonl" >/dev/null \
    || fail "missing or unordered start after #7 ended: $(cat "$ST/dispatch.jsonl" 2>&1)"
}
t_dispatchland() { dispatchcase land; }

# A temporary wait used to reset the event time at the next count.
t_dispatchheld() {
  setup '[]'
  fx_in 'declare -A mine=() ranon=()
    asking=1 left=1 pct="" building=0 cap=1 started=0 now=running issues="" ctl=$(ctl)
    cardrun() { :; }
    fresh() { echo "$answer"; }
    slotreleased end "$CARDS/c7.exit"
    before=${EPOCHREALTIME/[.,]/}
    answer=wait
    turnpick || [ "$waits" = 1 ] || exit 2
    turnended && cardsbusy || exit 3
    answer="c8 8 false"
    turnpick && wait "$!" || exit 4
    jq -e --argjson before "$before" ".kind == \"end\" and .event <= \$before" "$DISPATCHLOG"'
  [ "$RC" = 0 ] || fail "a held pick lost the original end time: $(cat "$ST/dispatch.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# A landing that waited, resumed work or found no issue left stale releases for later starts.
t_dispatchstale() {
  setup '[]'
  fx_in 'cd "$R" && mkdir -p "$CARDS" || exit 1
    me=$BASHPID
    declare -A mine=([$me]="c7 7") took=([$me]=1) ranon=()
    asking=1 left=4 pct="" cap=3 started=0 now=running eventkind=wake issues="" ctl=$(ctl)
    wakeloop() { :; }
    cardrun() { :; }
    fresh() { echo "$answer"; }
    capmark c7 land && cardsbusy && [ "$building" = 0 ] || exit 2
    : > "$CARDS/c7.idle"
    cardsbusy && [ "$building" = 1 ] || exit 3
    rm "$CARDS/c7.idle"
    cardsbusy && [ "$building" = 0 ] || exit 4
    answer="c8 8 false"
    turnpick && wait "$!" || exit 5
    capmark c7 build && cardsbusy && capmark c7 land && cardsbusy || exit 6
    capmark c7 build && cardsbusy || exit 7
    answer="c9 9 false"
    turnpick && wait "$!" || exit 8
    capmark c7 land && cardsbusy || exit 10
    answer=empty
    turnpick || [ "$TURNWHY" = empty ] || exit 11
    mine=([$me]="c7 7")
    turnended && cardsbusy || exit 12
    answer="c10 10 false"
    turnpick && wait "$!"'
  [ "$RC" = 0 ] && jq -es 'map([.card,.kind]) == [["c8","wake"],["c9","wake"],["c10","wake"]]' "$ST/dispatch.jsonl" >/dev/null \
    || fail "a later start inherited a stale landing ($RC): $(cat "$ST/dispatch.jsonl" "$T/$CASE/run.out" 2>&1)"
}

t_dispatchrecord() { dispatchcase record; }
t_dispatchurg() { dispatchcase urg; }
t_dispatchcontrol() { dispatchcase control; }

t_dispatchissues() { dispatchidle issues; }
t_dispatchslot() { dispatchidle slot; }
t_dispatchtime() { dispatchidle time; }
t_dispatchquiet() { dispatchidle quiet; }
t_dispatchmidnight() { dispatchidle midnight; }
t_dispatchreset() { dispatchidle reset; }
t_dispatchweekly() { dispatchidle weekly; }
t_dispatchseat() { dispatchidle seat; }
t_dispatchmachine() { dispatchidle machine; }
t_dispatchlost() { dispatchidle lost; }

# loop: only the bounded loop can go back to sleep after its fresh list has ruled out another start.
t_dispatchempty() {
  setup '[]'
  serveeng "$SRC" 'nojobs
    issuesstart() { :; }
    cardchecks() { :; }
    turnupkeep() { :; }
    turnwait() {
      [ ! -e "$ISSUES" ] || exit 1
      asked >/dev/null && kill -WINCH "$loopid" || exit 1
    }
    run 3 && [ -s "$ISSUES" ]' > "$STUB/run.out" 2>&1 \
    || fail "run waited again after the empty issue list: $(cat "$STUB/run.out")"
}

# A free builder used to wait through another turn, or sleep to IDLE after a lost wake.
dispatchidle() (
  local event=$1
  setup "[$(issue 7 2026-01-01)]"
  loop control cap 1 >/dev/null || fail "cap 1 was refused"
  case $event in
    seat)
      loop control model codex gpt-6.1-sol low >/dev/null && loop control reviewer codex gpt-6.1-sol low >/dev/null \
        && loop control card 7 builder claude-sonnet-5-5 high >/dev/null || fail "could not set #7's own seat"
      ;&
    weekly) loop control guard 98 >/dev/null || fail "weekly guard was refused" ;;
    machine) CONVEYOR_NOW=1767225600 loop machine pause --for 1m >/dev/null || fail "machine pause was refused" ;;
    quiet) loop control rules quiet=22:00-06:00 >/dev/null || fail "quiet hours were refused" ;;
    midnight) loop control rules dayusd=10 >/dev/null || fail "daily limit was refused" ;;
  esac
  # A six-second timer could still pick before upkeep. Check the actual delay requested.
  sleep() {
    if [ "${FUNCNAME[1]}" = runpause ] && [ "${started:?}" = 0 ]; then
      case $event in
        lost) echo "$1" >> "$STUB/delays" ;;
        # These events must interrupt the wait without help from the one-second check.
        issues|slot) ev_wait unexpected 10 || echo timeout > "$STUB/late"; return ;;
      esac
    fi
    command sleep "$@" # sleep: let the loop's real timer expire with no signal to wake it
  }
  # loop: only run owns the signal traps, timer and the choice between upkeep and a direct pick.
  serveeng "$SRC" 'nojobs
    POLL=6 IDLE=6
    issuesstart() { :; }
    cardchecks() { :; }
    turnupkeep() { :; }
    case $event in
      slot)
        mkdir -p "$MACH" && echo "{\"cap\":1}" > "$HOST" || exit 1
        ( MSLOT=$MACH/slots/other.json; slotturn 1 ) || exit 1 ;;
      time)
        export CONVEYOR_NOW=1767225600
        jq ".mode = \"pause\" | .pauseUntil = \"2026-01-01T00:00:01Z\"" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL" || exit 1 ;;
      quiet) export CONVEYOR_NOW=1767247199 ;;
      machine) export CONVEYOR_NOW=1767225659 ;;
      weekly|seat)
        # The reading is still cached when the weekly window ends.
        export CONVEYOR_NOW=$EPOCHSECONDS
        echo "$CONVEYOR_NOW" > "$LIMIT.asked"
        jq -cn --argjson t "$CONVEYOR_NOW" "{time:(\$t - 59 | todate),pct:99,resetsAt:(\$t + 1 | todate)}" > "$LIMIT" || exit 1 ;;
      midnight)
        export TZ=UTC CONVEYOR_NOW=1767225599
        dayspent() { if [ "$CONVEYOR_NOW" = 1767225599 ]; then echo "{\"usd\":10}"; else echo "{\"usd\":0}"; fi; } ;;
      reset)
        export CONVEYOR_NOW=1767225600
        ghwait() { [ "$CONVEYOR_NOW" = 1767225600 ]; } ;;
    esac
    case $event in issues|lost) ;; *) asked >/dev/null || exit 1 ;; esac
    eval "orig_$(declare -f turnwait)"
    turnwait() {
      if [ -n "$serve" ]; then
        [ "$started" = 0 ] || exit 1
        # Clearing serve hid a cached empty pick after the issue seat reset.
        if [ "$event" = seat ]; then
          [ -s "$PICKINPUTS" ] || { echo "no cached empty pick" >&2; exit 2; }
          [ -z "${advanced:-}" ] || { echo "second wait after reset" >&2; exit 2; }
          advanced=1
        else serve=""; fi
        case $event in
          issues|lost)
            asked >/dev/null || exit 1
            if [ "$event" = issues ]; then kill -WINCH "$loopid"; fi ;;
          slot)
            [ -s "$ROOMF" ] || exit 1
            ( MSLOT=$MACH/slots/other.json; slotturn 0 ) || exit 1 ;;
          machine|weekly|seat)
            [ "$event" != seat ] || [ "$now" = running ] || exit 1
            [ "$ruleat" = "$((CONVEYOR_NOW + 1))" ] && clock_advance 1 || exit 1 ;;
          *) clock_advance 1 || exit 1 ;;
        esac
      elif [ "$started" = 0 ]; then
        echo "a second wait before the pick" >&2
        exit 1
      fi
      orig_turnwait "$@"
    }
    eval "orig_$(declare -f turnopen)"
    turnopen() {
      if [ -z "$serve" ] && [ "$started" = 0 ]; then echo "upkeep before pick" >&2; exit 1; fi
      orig_turnopen
    }
    card() { echo "$2" > "$STUB/picked"; record "$1" "$2" closed ok; }
    if [ "$event" = seat ]; then
      eval "orig_$(declare -f turnpickstep)"
      turnpickstep() { local rc; orig_turnpickstep; rc=$?; [ "$started" = 0 ] || serve=""; return "$rc"; }
    fi
    run 1 serve && [ ! -e "$STUB/late" ] || exit 1
    case $event in
      machine) grep -Fxq "conveyor: timed pause ended at 2026-01-01T00:01:00Z; resuming" "$STUB/run.out" ;;
      slot) jq -e ".running == 0" "$MSLOT" ;;
      lost) [ "$(cat "$STUB/delays")" = 1 ] ;;
    esac' > "$STUB/run.out" 2>&1 && [ "$(cat "$STUB/picked")" = 7 ] \
    || fail "$event did not start #7 directly: $(cat "$STUB/run.out")"
)

# loop: a dead card used to give its slot to #8 before its block paused picks.
t_dispatchblock() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  loop control cap 1 >/dev/null && loop control rules blockrun=1 >/dev/null || fail "blockrun setup failed"
  ev_open die
  serveeng "$SRC" 'nojobs
    asked >/dev/null || exit 1
    issuesstart() { :; }
    IDLE=1 POLL=1
    turnupkeep() { :; }
    card() {
      if [ "$2" = 7 ]; then ev_wait die 30; return 1; fi
      : > "$STUB/extra"
      record "$1" "$2" closed ok
    }
    eval "orig_$(declare -f turnwait)"
    turnwait() {
      [ "$started" != 1 ] || ev_signal die
      orig_turnwait "$@"
    }
    run 2' > "$STUB/run.out" 2>&1
  grep -q "picks paused:" "$STUB/run.out" && [ ! -e "$STUB/extra" ] \
    || fail "a dead card did not pause picks before #8: $(tail "$STUB/run.out")"
}

# A wake used to start another round of housekeeping before the free slot got a pick.
dispatchcase() {
  local event=$1 limit pipe
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  loop control cap 1 >/dev/null || fail "cap 1 was refused"
  limit=$(loadlimit 8)
  for pipe in fire next upkeep side release ending; do ev_open "$pipe"; done
  # loop: only the parent waits on the real card and starts its successor beside the jobs.
  serveeng "$SRC" 'nojobs
    POLL=60
    asked >/dev/null || exit 1
    issuesstart() { :; }
    cardchecks() { :; }
    turnupkeep() {
      ev_signal upkeep
      if [ "$event" = end ]; then
        ev_wait ending 30 && ev_wait next "$limit" || : > "$STUB/late"
      fi
      ev_wait release 60 || : > "$STUB/late"
    }
    maintest() { ev_signal side; ev_wait release 60 || : > "$STUB/late"; }
    eval "orig_$(declare -f turnwait)"
    turnwait() {
      # Let the loop consume pending wakes from the first pick before firing the review record.
      if [ "$started" = 1 ] && [ -n "$serve" ] && { [ "$event" != record ] || [ -z "$dispatch$nudged$issueready" ]; }; then
        # serveeng runs in a subshell, so the landing must signal the loop instead of $$.
        jq --argjson p "$loopid" --arg t "$(p_started "$loopid")" ".pid=\$p | .started=\$t" "$SAYS" > "$SAYS.new" && mv "$SAYS.new" "$SAYS" || exit 1
        serve=""
        # Force URG to arrive without a server wake or an early landing mark.
        if [ "$event" = urg ]; then trap "" USR1; dispatch=""; fi
        ev_signal fire
      fi
      orig_turnwait "$@"
    }
    eval "orig_$(declare -f dispatchpick)"
    dispatchpick() {
      if [ "$event" = urg ] && [ -e "$STUB/fired" ] && [ "$started" = 1 ]; then
        echo land > "$CARDS/${mine[${!mine[*]}]% *}.nocap"
      fi
      orig_dispatchpick "$@"
    }
    for fn in turnopen turnside turncount turnrestart turnask; do
      eval "orig_$(declare -f "$fn")"
      eval "$fn() {
        if [ -e \"\$STUB/fired\" ] && [ \"\$started\" = 1 ]; then echo $fn >> \"\$STUB/between\"; fi
        orig_$fn \"\$@\"
      }"
    done
    card() {
      if [ "$2" = 7 ]; then
        [ "$event" != end ] || record "$1" "$2" closed ok
        # A record wake can interrupt reads in the parent. Wait in the card before releasing its slot.
        ev_wait fire 30 && ev_wait upkeep 10 && ev_wait side 10 || return 1
        : > "$STUB/fired"
        case $event in
          end) ev_signal ending; return 0 ;;
          land) capmark "$1" land ;;
          record) echo land > "$CARDS/$1.nocap"; record "$1" "$2" review ok ;;
          urg) record "$1" "$2" review ok && wakeloop ;;
          control) jq ".cap = 2" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL" ;;
        esac
        ev_wait next "$limit" || : > "$STUB/late"
      else
        : > "$STUB/picked"
        ev_signal next
        ev_signal release
        ev_signal release
      fi
      record "$1" "$2" closed ok
    }
    run 2 serve' > "$STUB/run.out" 2>&1
  [ -e "$STUB/fired" ] && [ -e "$STUB/picked" ] && [ ! -e "$STUB/between" ] && [ ! -e "$STUB/late" ] \
    || fail "$event did not pick #8 directly within $limit s: $(cat "$STUB/between" "$STUB/run.out" 2>&1)"
}

# A stuck-card probe used to hold the next pick even after the only builder ended.
t_stuckpick() {
  local limit
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  loop control cap 1 >/dev/null || fail "cap 1 was refused"
  limit=$(loadlimit 8)
  ev_open next
  # loop: only run owns both the card exit and the next pick while the probe waits.
  serveeng "$SRC" 'nojobs
    stuckcard() {
      [[ $1 == *-7 ]] || return 1
      ev_signal checking
      ev_wait next "$limit" || : > "$STUB/late"
      return 1
    }
    card() {
      if [ "$2" = 7 ]; then
        ev_wait checking 45 && : > "$STUB/checked"
      else
        ev_signal next
        : > "$STUB/picked"
      fi
      record "$1" "$2" closed ok
    }
    run 2' > "$STUB/run.out" 2>&1
  [ -e "$STUB/checked" ] && [ -e "$STUB/picked" ] && [ ! -e "$STUB/late" ] \
    || fail "#8 did not start within $limit s with the probe waiting: $(cat "$STUB/run.out")"
}

# Self-heals entry ha03a28f7f155. Bug it catches: a `run` whose pinned commit moved (old) ended at the first turn with no
# card and no push, while the machine hold's look (machineprobe()) it had just started still ran, though a run waits
# for that look before it ends (runends()). The pin is stale (stale()), the hold stands, and the look is slow: it
# leaves its mark only as it ends, so the run must not return before the mark is there.
t_runoldprober() {
  setup "[]"; rm -f "$STUB/probed"
  oldprobe() { sleep 1; : > "$STUB/probed"; } # sleep: a slow look at the hold, which the run must outlast
  # run() itself: the exit on a moved pin is a step of its own turn, which runends() does not reach.
  serveeng "$SRC" "nojobs; $(declare -f oldprobe)"'; stale() { return 0; }; relwait() { return 1; }; machineheld() { echo "the machine hold stands"; }
    machineprobe() { oldprobe; }; run 1' > "$STUB/run.out" 2>&1
  unset -f oldprobe
  [ -e "$STUB/probed" ] || fail "run 1 with a moved pin ended while its machine hold look still ran: $(cat "$STUB/run.out")"
}

# Bug (1.64.0 release, runoldprober timed out at 60 s): if prober (or keeper) was still running when runends() returned
# 1 and ended before turnwait() called p_jobruns(), turnwait() dropped it and slept the full IDLE timer (60 s by
# default). Here machineprobe() waits on a FIFO so runends() always sees it live; the turnwait() wrapper signals it
# and waits for it (and keeper, if started) before calling the real turnwait(), forcing the exact race without load.
t_runendsrace() {
  local w lim
  setup "[]"; tune '.tunables.idle = 15 | .tunables.poll = 15'; rm -f "$STUB/probed" "$STUB/raced" "$STUB/wait.ms"
  # run() itself: tests the handoff between runends() and turnwait() inside the loop turn.
  serveeng "$SRC" 'nojobs; turnupkeep() { :; }
    stale() { return 0; }; relwait() { return 1; }; machineheld() { echo "the machine hold stands"; }
    machineprobe() { ev_signal probe_up; ev_wait probe_go 10 && : > "$STUB/probed"; }
    eval "orig_$(declare -f turnwait)"
    turnwait() {
      local s rc=0
      if [ -n "$prober" ] && [ ! -e "$STUB/raced" ]; then
        : > "$STUB/raced"
        ev_wait probe_up 10 && ev_signal probe_go && wait "$prober" 2>/dev/null || :
        [ -z "${keeper:-}" ] || wait "$keeper" 2>/dev/null || :
        s=$EPOCHREALTIME
        orig_turnwait "$@" || rc=$?
        echo $(( (${EPOCHREALTIME/[.,]/} - ${s/[.,]/}) / 1000 )) > "$STUB/wait.ms"
        return "$rc"
      fi
      orig_turnwait "$@"
    }
    run 1' > "$STUB/run.out" 2>&1
  lim=$(loadlimit 5000 10000) # under IDLE (15 s)
  [ -e "$STUB/raced" ] && [ -e "$STUB/probed" ] || fail "runendsrace did not exercise the prober race: $(cat "$STUB/run.out")"
  read -r w < "$STUB/wait.ms" || fail "runendsrace did not record orig_turnwait duration: $(cat "$STUB/run.out")"
  [ "$w" -lt "$lim" ] || fail "run 1 slept ${w} ms (limit $lim ms; IDLE 15 s) when prober ended between runends() and turnwait(): $(cat "$STUB/run.out")"
}

# Self-heals entry hd54cd3108e61. Bug it catches: a wake asked for within 2 s of the last one (wakeloop(),
# lib/control.sh: a card that ends just after a hold's wake, with the loop waiting again) sent nothing, so the loop
# slept on to its turn's timer. The stand-in loop writes a line into a FIFO at each URG; two calls at once must reach
# it twice: the second once the 2 s end. The FIFO is the barrier: the case waits on its lines, not on a clock.
t_wakelate() {
  local lp fd n=0
  setup '[]'; mkfifo "$STUB/urg" && exec {fd}<>"$STUB/urg" || fail "no FIFO for the wakes"
  bash -c 'trap "echo urg >&3" URG; while :; do sleep 0.1; done' 3<>"$STUB/urg" & lp=$! # sleep: the stand-in loop on its timer, its URG trap run between sleeps
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'jq -cn --argjson p '"$lp"' --arg s "$(p_started '"$lp"')" "{pid: \$p, started: \$s}" > "$SAYS" && wakeloop && wakeloop'
  while [ "$n" -lt 2 ] && read -r -t "$(loadlimit 5)" -u "$fd" _; do n=$((n + 1)); done
  kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null; exec {fd}>&-
  [ "$n" = 2 ] || fail "two wakeloop calls within 2 s woke the stand-in loop $n times, not twice (exit $RC): $(cat "$T/$CASE/run.out")"
}
