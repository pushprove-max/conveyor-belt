#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the loop events (lib/run.sh) that end its own cards (turnended()) and count the cards
# against the cap (turncount()), the loop's start (run()), the Self-heals upkeep job beside the cards (turnask(),
# turnupkeep()) and dispatch waits (lib/turns.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh" # gonecard(), wtchange()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

sessionturn() {
  setup '[]'
  fx_in 'declare -A mine=([900001]="c7 7") took=() ranon=() kids=()
    p_children() { echo "900001 1"; if [ -n "${session:-}" ]; then echo "900002 900001"; fi; }
    p_started() { echo started; }
    '"$1"
}

# A session started after the first process list used to escape TERM when halt reused it.
t_haltfresh() {
  sessionturn 'now=stopped
    kill() {
      if [ "$1" = -0 ]; then session=1; fi
      if [ "$1" = -TERM ]; then echo "$*" > "$STUB/term"; else [ ! -e "$STUB/term" ]; fi
    }
    stopped() { :; }
    clean() { :; }
    moveout() { :; }
    stdbkeeps() { :; }
    turnended'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/term")" = "-TERM 900001 900002" ] \
    || fail "halt missed the session started after the first process list: $(tail "$T/$CASE/run.out")"
}

# loop: only run can show that control's URG reaches the choice and returns to wait
# without an intervening turn or a start past a hold written during the wait.
t_dispatchhold() {
  setup "[$(issue 7 2026-01-01)]"
  loop control pause >/dev/null || fail "could not pause the loop"
  serveeng "$SRC" 'nojobs
    IDLE=60 POLL=60
    asked >/dev/null || exit 1
    issuesstart() { :; }
    machineprobe() { :; }
    turnupkeep() { :; }
    card() { record "$1" "$2" closed ok; }
    eval "orig_$(declare -f turnopen)"
    turnopen() {
      [ ! -e "$STUB/resumed" ] || : > "$STUB/repeated"
      orig_turnopen
    }
    eval "orig_$(declare -f turnwait)"
    turnwait() {
      if [ -n "$serve" ]; then
        if [ ! -e "$STUB/resumed" ]; then
          # Force the command to win the race with the record server in this subshell.
          trap "" USR2
          jq --argjson p "$loopid" --arg t "$(p_started "$loopid")" ".pid=\$p | .started=\$t" "$SAYS" > "$SAYS.new" && mv "$SAYS.new" "$SAYS" || exit 1
          machinehold c1 abc123 "[\"check\"]" "[]" || exit 1
          ( locked control resume ) || exit 1
          [ -n "$nudged" ] || exit 1
          : > "$STUB/resumed"
        else
          [ "$now" = running ] && [ -n "$mhold" ] && [ "$started" = 0 ] && [ ! -e "$STUB/repeated" ] && : > "$STUB/held"
          serve=""
          return
        fi
      fi
      orig_turnwait "$@"
    }
    run 1 serve' > "$STUB/run.out" 2>&1
  [ -e "$STUB/held" ] && grep -q "the machine hold stands; nothing recorded" "$STUB/run.out" \
    || fail "control resume missed the machine hold or repeated the turn: $(tail "$STUB/run.out")"
}

# A bare URG used to repeat maintenance before looking for work.
t_dispatchsignal() {
  setup '[]'
  # loop: only the parent installs the signal traps and chooses which work runs after wait.
  serveeng "$SRC" 'nojobs; stubissues
    IDLE=60
    turnupkeep() { :; }
    cardchecks() { :; }
    check() { [ -z "${signalled:-}" ] || { echo "early maintenance"; exit 1; }; }
    eval "orig_$(declare -f turnwait)"
    turnwait() {
      [ -z "${signalled:-}" ] || exit 2
      signalled=1 dispatch="" issueready=""
      kill -URG "$loopid"
      orig_turnwait "$@"
    }
    eval "orig_$(declare -f turneligible)"
    turneligible() {
      [ -z "${signalled:-}" ] || exit 0
      orig_turneligible "$@"
    }
    run 1 serve' > "$STUB/run.out" 2>&1 || fail "URG did not go directly to eligibility: $(tail "$STUB/run.out")"
}

# Dropping either child or the run lock at exec leaves a live card outside the new loop.
t_dispatchrestart() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  loop control cap 2 >/dev/null || fail "cap 2 was refused"
  # Use a bounded replacement so it exits after both children finish.
  printf 'exec bash "%s/conveyor.sh" run 1\n' "$SRC" > "$STUB/replacement"
  # loop: only exec across two real runs exercises fd 8 and adoption of the same children.
  serveeng "$SRC" 'nojobs; stubissues
    RESTARTGAP=0
    cardchecks() { :; }
    archivejob() { :; }
    turnupkeep() { :; }
    stale() { [ -e "$STUB/moved" ]; }
    turndue() { due=""; if stale; then due=$STUB/replacement; fi; }
    turnwait() {
      [ "$started" = 2 ] || exit 2
      echo "[]" > "$STUB/issues.json"
      : > "$STUB/moved"
      deadline=$SECONDS
    }
    card() {
      # Only the new loop writes its own PID (serveeng runs the old loop in a subshell).
      if [ "$2" = 7 ]; then
        wait_until "jq -e \".pid == $loopid and .running == 2\" \"\$SAYS\" >/dev/null" || return 1
        ev_signal adopted
      else
        ev_wait adopted 30 || return 1
      fi
      record "$1" "$2" closed ok
    }
    run 2 serve' > "$STUB/run.out" 2>&1 &&
    grep -q "2 cards in flight carry on" "$STUB/run.out" &&
    [ "$(st 'select(.step == "closed") | .issue' | sort)" = $'7\n8' ] ||
    fail "restart lost a card: $(tail "$STUB/run.out")"
}

# The replacement loop must inherit sessions started while the old worker drains.
t_restartfresh() {
  sessionturn 'FOLLOW="" RAN=abc123 self=x new=$STUB/adopt
    echo "echo \"\$CONVEYOR_KIDS\"" > "$new"
    pushjoin() { session=1; }
    cardcode() { echo abc123; }
    turnrestart'
  [ "$RC" = 0 ] && grep -qx "900001 900002 started" "$T/$CASE/run.out" \
    || fail "restart lost the session started during pushjoin: $(tail "$T/$CASE/run.out")"
}

# After a cap cut, the first end left no room and the stuck card's end went unrecorded.
t_dispatchcapend() {
  setup '[]'
  fx_in 'declare -A mine=() took=() ranon=() kids=() stuck=()
    asking=1 left=1 pct="" cap=2 started=0 now=running issues="" ctl=$(ctl)
    ev_wait stop8 & active=$!
    mine[$active]="c8 8"
    ev_wait stop7 & first=$!
    mine[$first]="c7 7"
    cardsbusy && [ "$building" = 2 ] || exit 1
    cap=1
    stdb() { echo true; }
    ev_signal stop7 && wait "$first" && turnended && cardsbusy && [ "$building" = 1 ] || exit 2
    # Restoring the cap must not bring back the earlier end.
    cap=2
    stuck[$active]=build
    endcard() { ENDELSE=""; ev_signal stop8; }
    earliest=${EPOCHREALTIME/[.,]/}
    turnended && cardsbusy || exit 3
    latest=${EPOCHREALTIME/[.,]/}
    fresh() { echo "c9 9 false"; }
    cardrun() { :; }
    turnpick && wait "$!" || exit 4
    jq -e ".kind == \"end\" and .event >= $earliest and .event <= $latest" "$DISPATCHLOG"'
  [ "$RC" = 0 ] || fail "expected the stuck card end after the cap cut ($RC): $(cat "$ST/dispatch.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# A loop that restarts adopts a card that landed an hour ago after a new end. The next start took the old landing as
# its event, and the log gave it a wait of an hour.
t_dispatcholdland() {
  setup '[]'
  fx_in 'cap=1 building=0 releases=("end ${EPOCHREALTIME/[.,]/} ")
    mkdir -p "$CARDS" && echo land > "$CARDS/c7.nocap" &&
      touch -d "2026-01-01T00:00:00Z" "$CARDS/c7.nocap" || exit 2
    slotrecount "" c7
    [ "${#releases[@]}" = 1 ] && [[ ${releases[0]} == "end "* ]] || { printf "<%s>\\n" "${releases[@]}"; exit 1; }'
  [ "$RC" = 0 ] || fail "expected the newest release ($RC): $(cat "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry hd22841eec916. Bug it catches: the loop's card c7 started a session after the turn that last listed
# what ran under it, then its own process died. turnended() ended only the processes of that older list, blocked the
# card, and left the session running in its worktree; `retry` then skips a blocked card, so nothing ever ended it.
# The session is a stand-in with the card's mark (CONVEYOR_CARDRUN) working in the card's worktree, as leftin() finds one.
t_turnendedleft() {
  local c=c20260101T000000-t-7 ended kid
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard $c 7 $ended "$(date)"; wtchange $c
  (cd "$T/$CASE/cards/$c" && CONVEYOR_CARDRUN=$c exec sleep 600) & kid=$! # sleep: the session the card started, still running
  fx_in "declare -A mine=([$ended]='$c 7') took=() ranon=() kids=(); now=running; turnended"
  case $(ps -o stat= -p $kid) in
    ""|*Z*) wait $kid 2>/dev/null ;;
    *) kill $kid; wait $kid 2>/dev/null; fail "turnended() blocked $c and left the session it started after the last turn running: $(cat "$T/$CASE/run.out")" ;;
  esac
  [ "$(st "select(.card == \"$c\") | .step" | tail -n 1)" = blocked ] || fail "turnended() did not block $c: $(st "select(.card == \"$c\")") $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hee449d8bf326. Bug it catches: `retry 7` (and `retry 8`) ended and moved out a card of the loop's
# while the loop's turn ended it too, after the turn read the card's step and before its block(). block() then left
# the card (exit 2), but the turn still said the card was blocked and that `retry` takes the issue again: the issue was
# back in the queue already. c7's process is gone (turnended()'s own block); c8's process lives with no process of its
# step for longer than the pack's stuck (its block through endcard()). retry acts at that point: gonewt(), the one
# step between the two, is wrapped to block the card as retry's endcard() does and move it out (retry()).
t_turnendedretried() {
  local c7=c20260101T000000-t-7 c8=c20260101T000000-t-8 ended alive
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for c7's process, ended
  sleep 600 & alive=$! # sleep: a stand-in for c8's process, alive and doing nothing
  gonecard $c7 7 $ended "$(date)"; gonecard $c8 8 $alive "$(p_started $alive)"; wtchange $c7; wtchange $c8
  touch -d @1000000000 "$T/$CASE/cards/$c8" # nothing written in c8's worktree for longer than stuck and reviewPause
  fx_in "eval \"real_\$(declare -f gonewt)\"
    gonewt() { real_gonewt \"\$@\" || return; ( block \"\$1\" \"\${1##*-}\" \"\$2\" 'retry ended it' ) >/dev/null 2>&1; locked retry \"\${1##*-}\" >/dev/null 2>&1; }
    declare -A mine=([$alive]='$c8 8') took=() ranon=() kids=(); now=running
    touch -d @1000000000 \"\$CARDS/$c8.live\"
    declare -A stuck=()
    stdbkeeps || exit 1
    CONVEYOR_AWAKE_CMD='echo 100' stuckscan mine
    rm -f \"\$CARDS/$c8.live\"
    mine[$ended]='$c7 7'
    scanat=0 scanner='' new=restart reviver='' lostat=0
    CONVEYOR_AWAKE_CMD='echo 100000' recorddir=\$STUB cardchecks mine stuck
    wait \"\$scanner\"
    recorddir=\$STUB cardchecks mine stuck && turnended"
  kill $alive 2>/dev/null; wait $alive 2>/dev/null
  ! grep -q 'takes issue #' "$T/$CASE/run.out" \
    || fail "turnended() said a card retry had moved out is blocked and that retry takes its issue again: $(cat "$T/$CASE/run.out")"
  [ -z "$(st "select(.card == \"$c7\" or .card == \"$c8\")")" ] && [ "$(jq -r 'select(.step == "blocked") | .reason' "$ST/retried.jsonl" | sort -u)" = 'retry ended it' ] \
    || fail "the cards retry moved out are not each blocked once, by retry: $(cat "$ST/cards.jsonl" "$ST/retried.jsonl")"
}

# Self-heals entry h248aea99db68. Bug it catches: a loop's start deleted the record of a push whose process was gone
# (a loop killed during its push), so with no push after it (push turned off), `conveyor.sh health` showed no push at
# all, not the stale one with its log. The record stays until the next push writes its own (pushended(), lib/push.sh).
t_runpushstale() {
  local ended
  setup "[]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the killed push's process, ended
  printf '{"pid":%d,"since":"2026-01-01T00:00:00Z","sha":"abc1234","stage":"hook"}\n' "$ended" > "$ST/pushing"
  # run() itself: the record is read at the loop's start, which no part of a turn reaches.
  serveeng "$SRC" 'nojobs; run 1' > "$STUB/run.out" 2>&1
  [ "$(jq -r .pid "$ST/pushing" 2>/dev/null)" = "$ended" ] || fail "the loop's start deleted the stale push record: $(cat "$STUB/run.out")"
}

# Self-heals entry h8532fbcface7. Bug it catches: a `conveyor.sh land-branch` card runs in that command's process, not as
# a job of the loop, so the loop's count against the cap left it out: with cap 1 and that card building, the loop
# picked #7 too. The land-branch card is a stand-in: an open card of #9 whose worktree line names a live process.
t_runcapother() {
  local alive
  setup "[$(issue 7 2026-01-01)]"; loop control cap 1 > /dev/null || fail "cap 1 was refused"
  sleep 600 & alive=$! # sleep: the land-branch command's process, alive
  gonecard c20260101T000000-t-9 9 $alive "$(p_started $alive)"
  # run() itself: the count and the pick it holds are two parts of its turn.
  serveeng "$SRC" 'nojobs; card() { record "$1" "$2" closed ok; }; run 1' > "$STUB/run.out" 2>&1
  kill $alive 2>/dev/null; wait $alive 2>/dev/null
  [ -z "$(st 'select(.issue == 7)')" ] || fail "cap 1 with a land-branch card building: the loop picked #7 beside it: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(cat "$STUB/run.out")"
}

# Issue 3164. Bug it catches: the turn ran the Self-heals upkeep (healsexpire() and the steps beside it) in the loop's
# own process before its pick, so with a step that took 30 s the released #7 waited that long for its card.
# Here healsexpire() waits up to 30 s for the event the card's start signals.
t_turnupkeepbg() {
  local t0
  setup "[$(issue 7 2026-01-01)]"
  jq -cn '{id: "h-old", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F", why: "w", effect: "self-heals", from: "review", time: "2020-01-01T00:00:00Z"}' > "$ST/selfheals.jsonl"
  echo 1 > "$ST/selfheals.healed" # the judge's pass (healsrejudge()) is done: no judge to stub
  # loop: only run starts the job beside the pick and waits for it before returning.
  serveeng "$SRC" 'nojobs; stubissues
    card() { record "$1" "$2" closed ok; ev_signal picked; }
    eval "real_$(declare -f turnask)"
    turnask() { [ -e "$STUB/firstask" ] || echo "$EPOCHSECONDS" > "$STUB/firstask"; real_turnask; }
    eval "real_$(declare -f healsexpire)"; healsexpire() { echo "$BASHPID" >> "$STUB/upkeep"; ev_wait picked 30 && real_healsexpire; }
    run 1' > "$STUB/run.out" 2>&1
  read -r t0 < "$STUB/firstask" || fail "no upkeep turn: $(cat "$STUB/run.out")"
  # The issue's 10 s, scaled with the run's load, stays under the step's 30 s, which a pick that waits for it takes.
  [ "$(st "select(.issue == 7 and .step == \"picked\") | .time | fromdateiso8601 - $t0 < $(loadlimit 10 30)" | sed -n 1p)" = true ] \
    || fail "with an upkeep step of 30 s, #7 was not picked in under $(loadlimit 10 30) s:$(st 'select(.issue == 7) | [.step, .time] | join(" ")' | tr '\n' ';') $(cat "$STUB/run.out")"
  [ "$(wc -l < "$STUB/upkeep")" = 1 ] || fail "a turn in the 60 s after the upkeep job started a second one: $(wc -l < "$STUB/upkeep") jobs $(cat "$STUB/run.out")"
  ! grep -q '"h-old"' "$ST/selfheals.jsonl" && grep -q '"h-old"' "$ST/healsdropped.jsonl" \
    || fail "the upkeep job's expiry of h-old is not in the Self-heals list after the job ended: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
}

# A merge just after take waited both for the next remote look and for a timed pick.
t_prwake() {
  local old merged out
  setup '[]'; la_prstub; codeenv; newloop
  export XDG_CONFIG_HOME=$T/$CASE/config
  tune '.push.landAs = "pr" | del(.plugin.commit) | .plugin.follow = "main"'
  ln -s "$SRC/../.claude/scripts" "$R/.claude/scripts" && copy_engine "$R/conveyor" &&
    git -C "$R" add -f conveyor ':!conveyor/state' .conveyor/project.json &&
    git -C "$R" commit -qm engine && git -C "$R" push -qu origin main &&
    old=$(git -C "$R" rev-parse HEAD) || fail "could not publish the first engine"
  printf '\n# Engine change\n' >> "$R/conveyor/lib/run.sh"
  # Record which install starts the Board without touching a service.
  printf 'echo "$HERE" > "$STUB/board-start"\n' > "$R/conveyor/commands/board.sh"
  la_land 1
  la_eng push c1 1 || fail "could not push the engine change"
  # A live shell must receive URG from the separate merge command and exec the selected install.
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$R/conveyor" '
    cd "$R" && take && [ "$(enginecommit "$ENGINE")" = "$old" ] || { echo "first take failed for $old"; exit 1; }
    OWN=$old RAN=$old FOLLOW="" serve=1 left=1 ttook=$SECONDS
    declare -A mine=() kids=()
    runtraps
    pid=$BASHPID
    self=$(p_started "$pid") || exit 2
    jq -n --argjson pid "$pid" --arg started "$self" \
      "{pid: \$pid, started: \$started}" > "$SAYS" || exit 2
    # Restarting the Board from its own Merge killed the request.
    echo OPEN > "$STUB/state.1"
    foreground_board "$old"
    bash "$HERE/conveyor.sh" pr merge 7 > "$STUB/merge.out" && [ -n "$nudged" ] || { echo "merge or URG failed"; exit 3; }
    BASH=$STUB/newloop eventkind=wake
    turnopen() { restartdue; restartcheck; }
    cardchecks() { :; }; turnended() { :; }
    turncount() { old=$due; }
    turnask() { exit 4; }
    dispatchpick
    exit 5
  ' 2>&1) || fail "merge did not wake and restart the loop: $out"
  merged=$(git -C "$T/$CASE/origin" rev-parse main)
  grep -qx 1 "$STUB/closed" && [ ! -e "$STUB/board-start" ] ||
    fail "Merge failed to close issue 1 or restarted its own Board: $out"
  [ "$(tail -1 "$STUB/merge.out")" = "conveyor: pull request #7 is merged into origin/main" ] ||
    fail "the Board would show install output instead of the merge result: $(cat "$STUB/merge.out")"
  [ "$merged" != "$old" ] && [ "$(cat "$STUB/newloop.args")" = "$V/$merged/conveyor/conveyor.sh serve" ] \
    || fail "loop did not start the merged engine $merged: $out"
  # The next look used to leave the Board behind because Merge had already taken the commit.
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$V/$merged/conveyor" '
    foreground_board "$old"
    cd "$R" || exit 6
    # A hook logged the notice first and silenced the loop for the entire release.
    mkdir -p "$CARDS/release" && exec {lock}>>"$CARDS/release/lock" && flock -n "$lock" || exit 7
    bash "$HERE/conveyor.sh" take > "$STUB/hook.log" 2>&1 &&
      grep -qF "release run of $REPO" "$STUB/hook.log" || { cat "$STUB/hook.log"; exit 10; }
    serve=1
    # Repeated looks gave manual restart advice every minute while renewal was unsafe.
    take && take || exit 11
    exec {lock}>&-
    (relanywhere() { return 2; }; take && take) || exit 8
    [ ! -e "$STUB/board-start" ] || exit 9
    take
  ' 2>&1) && [ "$(cat "$STUB/board-start")" = "$V/$merged/conveyor" ] ||
    fail "the next look did not restart the older Board on $merged: $out"
  [ "$(grep -cF 'release run of ' <<<"$out")" = 1 ] &&
    [ "$(grep -cF 'cannot read the project records' <<<"$out")" = 1 ] &&
    [[ $out != *"run conveyor.sh board"* ]] ||
    fail "expected one automatic restart notice per reason: $out"
}

# A restart waited for repeatable upkeep. It must stop and reap that job before
# the next loop can start a second one.
t_upkeeprestart() {
  setup '[]'
  # fx_in loads state-dir, which skips the card records that run creates before turnopen checks them.
  : >> "$ST/cards.jsonl" || fail "could not create the card records"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in '
    turndue() { due=/new/conveyor/conveyor.sh; }
    packturn() { ! upkeeps && [ "$new" = /new/conveyor/conveyor.sh ]; exit $?; }
    pusher="" FOLLOW="" serve=1
    ( ev_signal started && ev_wait never 30 ) & keeper=$!
    ev_wait started || exit 1
    turnopen'
  [ "$RC" = 0 ] || fail "restart waited for or left upkeep running: $(cat "$T/$CASE/run.out")"
}

# Before the first dispatch a missing log used to report a read error.
t_turnstatsmissing() {
  setup '[]'
  local out rc=0
  out=$(loop history turns 2>&1) || rc=$?
  [ "$rc" = 1 ] && [ "$out" = "conveyor: no dispatch is recorded in $ST/dispatch.jsonl" ] \
    || fail "missing dispatch log gave $rc: $out"
}

# Doctor omitted dispatch waits even with both actions recorded.
t_doctorwaits() {
  setup '[]'
  local out
  { echo '{"action":"push","card":"c1","kind":"landed","event":1000000,"choice":2000000,"started":6000000}'
    echo '{"action":"start","card":"c2","kind":"end","event":1000000,"choice":1500000,"started":4000000}'
  } > "$ST/dispatch.jsonl"
  out=$(cd "$R" && loop doctor --no-project-commands 2>&1) || :
  grep -q 'start wait: 3 s' <<<"$out" && grep -q 'push wait: 5 s' <<<"$out" ||
    fail "doctor omitted start or push wait: $out"
}

# A tail of two physical lines loses a wait across junk or a chunk boundary.
t_turnstatslast() {
  setup '[]'
  { echo '{"action":"start","card":"old","kind":"run","event":1,"choice":2,"started":3}'
    printf '{"action":"start","card":"c1","kind":"end","event":1000000,"choice":2500000,"started":4000000,"pad":"%070000d"}\n' 0
    printf 'broken\n{}\n{"action":"push","card":"c2","kind":"landed","event":1000000,"choice":2000000,"started":6000000}'
  } > "$ST/dispatch.jsonl"
  local out
  out=$(loop history turns --last 2) && [ "$(tail -n +2 <<<"$out")" = $'start\tc1\tend\t1.5\t1.5\t3\npush\tc2\tlanded\t1\t4\t5' ] \
    || fail "wrong last two dispatch waits: $out"
}

# Issue 3164. Bug it catches: the upkeep job outlived a stop of the loop. The loop is a process group of its own, as the
# machine's Conveyor starts each loop, and is stopped as the machine's stop ends it (a TERM to the whole group) while
# the job's healsexpire() runs; that step holds the only writer of a pipe, so the pipe's end shows the step is gone.
t_turnupkeepstop() {
  local p a rc
  setup '[]'; mkfifo "$T/$CASE/alive"
  # loop: the job of a real run(), stopped mid-step; no direct call has a loop's process group to stop.
  set -m
  serveeng "$SRC" 'nojobs; stubissues; healsexpire() { ev_signal upkeep; exec 7> "$T/$CASE/alive"; ev_wait never 30; }; run 1' > "$STUB/run.out" 2>&1 & p=$!
  set +m
  ev_wait upkeep || { kill -TERM -- "-$p"; fail "the loop's upkeep job did not start: $(cat "$STUB/run.out")"; }
  exec {a}< "$T/$CASE/alive"
  kill -TERM -- "-$p"; wait "$p" 2>/dev/null
  timeout "$(loadlimit 20 30)" cat <&"$a" > /dev/null; rc=$?; exec {a}<&- # under the step's own end at 30 s, which would close the pipe too
  [ "$rc" = 0 ] || fail "a stop of the loop left the upkeep job's step running (timeout $rc): $(cat "$STUB/run.out")"
  loopend
}
