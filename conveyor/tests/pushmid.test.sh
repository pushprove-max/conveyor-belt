#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# A push must make progress even when the pick never returns.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"

workerfixture() {
  setup '[]'
  loop control rules "push=${1:-on}" >/dev/null || fail "push rule"
  : > "$STUB/pushcalls"
}

# loop: the worker can be the first reader after a kill. Losing it also stops the next turn.
t_pushrecordrestart() {
  workerfixture
  local out
  out=$(serveeng "$SRC" '
    nojobs
    ev_open ask
    ev_open failed
    eval "orig_$(declare -f pushturn)"
    pushturn() {
      if [ -z "${askedonce:-}" ]; then
        askedonce=1
        ev_wait ask 10 || return 1
        orig_pushturn
        status=$?
        ev_signal failed
        return "$status"
      fi
      orig_pushturn
    }
    turnask() {
      asking=""
      [ -z "${killed:-}" ] || return 0
      killed=1
      kill -KILL "$recordpid" || exit 3
      wait "$recordpid" 2>/dev/null
      ev_signal ask && ev_wait failed 10 || exit 4
    }
    run 1' 2>&1) && [[ $out == *"restarting the record server"* ]] \
    || fail "the push worker did not survive the record restart: $out"
}

# Bug: one failed read of the card records ended the loop with no message, and with it every card
# in flight. A read that never works must still end it, with the reason.
t_turnreadretry() {
  workerfixture
  local out
  out=$(serveeng "$SRC" '
    nojobs
    eval "orig_$(declare -f stdbkeeps)"
    stdbkeeps() { [ -e "$STUB/readfailed" ] || { : > "$STUB/readfailed"; return 1; }; orig_stdbkeeps; }
    turnask() { asking=""; echo recovered; }
    # loop: only run can show that the retry reaches turnask after a failed read.
    run 1' 2>&1) && [[ $out == *"the step 'open' failed. The loop tries again in 1 second."*recovered* ]] \
    || fail "one failed read ended the loop: $out"
  out=$(serveeng "$SRC" '
    nojobs; sleep() { :; }
    stdbkeeps() { return 1; }
    # loop: run owns the failure count and must keep it until the fifth failure.
    run 1' 2>&1) && fail "a loop that can never read the records did not end: $out"
  [[ $out == *"failed 5 times in a row. The loop ends."* ]] || fail "the loop ended without its reason: $out"
}

# Unless the case pushes to the fixture's origin, a failed transport leaves main owed after joining.
workerturn() {
  local out rc target=${2:-}
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$SRC" '
    cd "$R" || exit 1
    nojobs
    # Either job keeps runends open for another turn and repeats the scripted pick.
    cardchecks() { :; }
    archivejob() { :; }
    ev_open pushed
    push() {
      echo "$1" >> "$STUB/pushcalls"
      if [ "$target" = origin ]; then git push -q origin main && ev_signal pushed; return; fi
      ev_signal pushed
      return 1
    }
    # A landing wakes the loop. Spend the single start as a real pick would.
    turnask() { turneligible; }
    turneligible() { asking=""; if [ "$left" != 0 ]; then asking=pick; fi; }
    turnpickstep() { pickstandin; left=0; return 1; }
    '"$1"'
    # loop: run must start the worker before the pick and join it before checking what is still owed.
    run 1
  ' 2>&1); rc=$?
  if [ "$target" = origin ]; then
    [ "$rc" = 0 ] && [ "$(ftmain)" = "$(ftorigin)" ] || fail "worker missed the landing: $out"
    [[ $out == *"$3"* ]] || fail "missing worker message $3: $out"
  elif [ "$target" = off ]; then
    [ "$rc" = 0 ] || fail "push disabled: $out"
  else
    [ "$rc" = 1 ] && [[ $out == *"is not pushed"* ]] || fail "expected the failed push after the pick: $out"
  fi
}

# A failed record read must leave the same worker to push only after a fresh answer.
t_pushreadretry() {
  workerfixture
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerturn '
    eval "real$(declare -f recordask)"
    recordask() {
      local answer
      if [ "$1" != owed ]; then realrecordask "$@"; return; fi
      answer=$(realrecordask "$@") || return 1
      if [ -n "$answer" ]; then
        if [ ! -s "$STUB/pushcalls" ]; then
          echo failed >> "$STUB/pushcalls"
          return 1
        fi
        echo read >> "$STUB/pushcalls"
        echo "$answer"
      fi
    }
    pickstandin() { stubland 1 && ev_wait pushed 8 || exit 3; }
  ' origin "the push worker's pass failed at owed; it tries again"
  [ "$(head -3 "$STUB/pushcalls")" = $'failed\nread\nc1' ] || fail "push before a good read: $(cat "$STUB/pushcalls")"
}

# Losing the worker between turns used to end the loop and its live card job.
t_pushworkerlost() {
  workerfixture
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerturn '
    turnpickstep() {
      if [ -z "${cardpid:-}" ]; then
        ev_open release
        ev_wait release 12 & cardpid=$!
        mine[$cardpid]="c2 2"
        kill -KILL "$worker" || exit 3
        wait "$worker" 2>/dev/null
        stubland 1 || exit 3
        return 0
      fi
      ev_wait pushed 8 && ev_signal release && wait "$cardpid" || exit 3
      unset "mine[$cardpid]"
      left=0
      running=0
      return 1
    }
  ' origin "the push worker exited unexpectedly"
  [ "$(cat "$STUB/pushcalls")" = c1 ] || fail "replacement worker missed the landing"
}

# A blocked pick used to keep the loop from reaching its next push check.
t_pushblockedpick() {
  workerfixture
  workerturn 'pickstandin() { stubland 1 && ev_wait pushed 5 || exit 3; }'
  [ "$(cat "$STUB/pushcalls")" = c1 ] || fail "blocked pick held the push"
}

# A bad line after turnopen used to stop the worker before the loop could check again.
t_pushbadrecord() {
  workerfixture
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerturn 'pickstandin() {
    echo broken >> "$STATE" && stubland 1 && ev_wait pushed 5 || exit 3
  }'
  jq -se 'map(.record) == ["broken"]' "$ST/quarantined.jsonl" || fail "worker did not set aside the bad line"
  [ "$(cat "$STUB/pushcalls")" = c1 ] || fail "bad line stopped the owed push"
}

# Two landings during a push must start just one more push after the first ends.
t_pushmidbusy() {
  workerfixture
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerturn '
    ev_open release
    push() {
      echo "$1" >> "$STUB/pushcalls"
      ev_signal pushed
      if [ "$1" = c1 ]; then
        ev_wait release 15 || return 1
        echo ended >> "$STUB/pushcalls"
      fi
      return 1
    }
    pickstandin() {
      stubland 1 && ev_wait pushed 5 && stubland 2 && stubland 3 && ev_signal release && ev_wait pushed 5 || exit 3
    }'
  [ "$(cat "$STUB/pushcalls")" = $'c1\nended\nc3' ] || fail "pushes overlapped or missed the last landing: $(cat "$STUB/pushcalls")"
}

# A push turned off in the control record must stay off through the last check of a run.
t_pushmidoff() {
  workerfixture off
  workerturn 'pickstandin() { stubland 1 || exit 3; }' off
  [ ! -s "$STUB/pushcalls" ] || fail "push started with the rule off"
}

# A worker that watches only new landings misses the push when the owner turns the rule back on.
t_pushworkercontrol() {
  workerfixture off
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerturn '
    stubland 1 || exit 2
    ev_open checked
    eval "orig_$(declare -f pushheld)"
    pushheld() { orig_pushheld "$@" && ev_signal checked; }
    pickstandin() {
      ev_wait checked 5 && [ ! -s "$STUB/pushcalls" ] || exit 3
      loop control rules push=on && ev_wait pushed 5 || exit 4
    }'
  [ "$(cat "$STUB/pushcalls")" = c1 ] || fail "changing the push rule did not release the landing"
}

# A multiline fetch refusal used to break both the final read and the next worker's retry hold.
t_pushmidretry() {
  workerfixture
  local reason=$'fetch failed\n\ncheck access'
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerturn '
    push() {
      echo "$1" >> "$STUB/pushcalls"
      pwhy=$reason pcheck="" plog="" pushlast "$@"
      return 1
    }
    pickstandin() { stubland 1 || exit 3; }'
  workerturn 'pickstandin() { :; }'
  [ "$(cat "$STUB/pushcalls")" = c1 ] && jq -e --arg why "$reason" '.held | contains("pushRetry") and contains($why)' "$ST/pushwait" >/dev/null \
    || fail "second worker lost the retry hold: $(cat "$STUB/pushcalls" "$ST/pushwait")"
}

workerpipe() {
  setup '[]'
  serveeng "$SRC" '
    IDLE=600
    check() { :; }
    packturn() { :; }
    restartdue() { new=""; }
    pushturn() { echo "$msg" >> "$STUB/passes"; }
    '"$1"'
  ' && [ "$(cat "$STUB/passes")" = $'start\nfinish' ] || fail "expected one last pass after start"
}

# A timed read used to treat each half of finish as a separate wake.
t_pushsplitfinish() {
  workerpipe '
    ev_open sent && ev_open timed && ev_open ended || exit 1
    # The second file check follows the real one-second read timeout.
    p_mtimens() {
      if [ "$msg" = start ]; then ev_wait sent 5; else ev_signal timed; fi
      echo unchanged
    }
    {
      printf fin && ev_signal sent && ev_wait timed 5 && echo ish && ev_wait ended 5
    } | (pushworker && ev_signal ended)
  '
}

# EOF without a command used to skip the last decision.
t_pushworkereof() {
  workerpipe 'pushworker </dev/null'
}

# Only the final pass can push this landing before run checks origin.
t_pushlastlanding() {
  workerfixture
  workerturn '
    eval "real_$(declare -f pushturn)"
    pushturn() { [ "$msg" != finish ] || real_pushturn; }
    pickstandin() { stubland 1 || exit 3; }
  ' origin ""
}

# A writer held by the loop or its background job would keep the worker waiting after a lost command.
t_pushjoinchild() {
  setup '[]'
  serveeng "$SRC" '
    pushworker() {
      read -r msg && [ "$msg" = finish ] || return 1
      read -r -t 5 msg
      [ "$?" = 1 ]
    }
    ev_open release && pushstart || exit 1
    ev_wait release 10 &
    child=$!
    pushjoin finish && kill -0 "$child"
    joined=$?
    ev_signal release && wait "$child" && exit "$joined"
    exit 1
  ' || fail "the worker did not see EOF while a loop child was alive"
}

# The worker's final write can wake the parent while it joins a successful push.
t_pushjoinwake() {
  setup '[]'
  serveeng "$SRC" '
    left=-1 dispatch="" parent=$BASHPID
    runtraps
    pushworker() {
      read -r msg && [ "$msg" = finish ] || return 1
      kill -USR1 "$parent" && kill -USR2 "$parent"
    }
    pushstart && pushjoin finish && [ -z "$dispatch" ]
  ' || fail "a record or control wake interrupted the last push"
}

# The worker must check the same pack and checkout without repeating the loop's notices.
t_pushworkernotices() {
  workerfixture
  local out
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$SRC" '
    cd "$R" || exit 1
    names() { echo "bad pack" >&2; return 1; }
    noengine() { return 0; }
    jqranmove() { :; }
    serve=1 FOLLOW=serve OWN="" HERE=$R RAN=old told=""
    pushstart || exit 1
    packturn
    restartdue
    pushjoin stop
  ' 2>&1) || fail "worker failed: $out"
  [ "$(grep -c "bad pack" <<<"$out")" = 1 ] && [ "$(grep -c "changes no engine code" <<<"$out")" = 1 ] \
    || fail "expected one pack error and one checkout notice: $out"
}

# Bug it catches: the worker's mark was exported, so a test file that a push ran took itself for the push worker and
# printed no notice (pushworkernotices failed in each run before a push, and passed alone).
t_pushworkerenv() {
  workerfixture
  local out
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(unset inpushworker; serveeng "$SRC" '
    cd "$R" || exit 1
    pushworker() { echo "shell=${inpushworker:-} child=$(printenv inpushworker)"; }
    pushstart || exit 1
    wait "$worker"
  ' 2>&1) || fail "worker failed: $out"
  grep -qx "shell=1 child=" <<<"$out" || fail "the push worker's mark is missing in it or reaches its programs: $out"
}

# A stale checkout still pushes during the gap. Once restart is due, even a broken pick
# must let the next turn pick while that push is in flight.
t_pushgapbusy() {
  workerfixture
  newloop
  local out
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$SRC" '
    cd "$R" || exit 1
    nojobs
    BASH=$STUB/newloop FOLLOW=serve RESTARTGAP=600
    ev_open startedpush
    ev_open release
    turndue() { due=$HERE/conveyor.sh; }
    push() {
      echo "$1" >> "$STUB/pushcalls"
      ev_signal startedpush
      ev_wait release 12 && echo ended >> "$STUB/pushcalls"
    }
    turncount() { old=due; running=0; }
    # The landing can request the second pick before the next clock tick.
    turnask() { turneligible; }
    turneligible() { asking=pick; }
    turnpickstep() {
      if [ "$RESTARTGAP" != 0 ]; then
        stubland 1 && ev_wait startedpush 5 || exit 3
        RESTARTGAP=0
      elif [ ! -e "$STUB/pickedagain" ]; then
        : > "$STUB/pickedagain"
        echo picked >> "$STUB/pushcalls"
        ev_signal release
      fi
      return 0
    }
    # loop: the push can finish only if run reaches the next pick before restarting.
    run 1 serve
  ' 2>&1) || fail "checkout push or restart failed: $out"
  [ -s "$STUB/newloop.args" ] && [ "$(cat "$STUB/pushcalls")" = $'c1\npicked\nended' ] \
    || fail "restart stopped picks during the push: $(cat "$STUB/pushcalls") $out"
}

workerbatch() {
  workerfixture
  loop control rules pushbatch=on pushbatchwhen=5 >/dev/null || fail "batch rule"
  workerturn '
    stubland 1 || exit 2
    record c2 2 picked ok || exit 2 # Keep the batch open while the worker counts turns.
    pushfillturn() { return 1; }
    # Keep the finite run open for the next maintenance check without waiting on wall time.
    nextcheck() {
      if [ "$picks" -ge "$1" ]; then left=0; return 1; fi
      waits=1 deadline=$SECONDS
    }
    '"$1"
}

# A count batch used to rerun the whole decision and report three turns during a single pick.
t_pushheldturns() {
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerbatch '
    ev_open checked
    eval "orig_$(declare -f pushturn)"
    pushturn() { echo decision >> "$STUB/decisions"; orig_pushturn; }
    eval "orig_$(declare -f p_mtimens)"
    p_mtimens() {
      if [ "$1" = "$STATE" ] && [ "${4:-}" = "$PUSHLOOP" ] && [ -s "$PUSHWAIT" ]; then
        ev_signal checked
      fi
      orig_p_mtimens "$@"
    }
    pickstandin() {
      ev_wait checked 5 && jq -r .at "$PUSHWAIT" > "$STUB/firstturn" && ev_wait checked 5 && ev_wait checked 5 || exit 3
      [ "$(cat "$STUB/decisions")" = decision ] || exit 4
    }'
  jq -e '.turns == 1 and (.held | contains("pushbatchwhen"))' "$ST/pushwait" >/dev/null \
    || fail "file checks counted as turns: $(cat "$ST/pushwait")"
  [ "$(jq -r .at "$ST/pushwait")" = "$(cat "$STUB/firstturn")" ] || fail "worker checks hid a stalled turn from health"
}

# Maintenance checks during the first push must not count against the next batch.
t_pushbusyturns() {
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerbatch '
    ev_open release
    batchdue() { [[ $owed == c1\ * ]]; }
    # Start the worker clock in the past so a pre-push timestamp cannot pass.
    eval "orig_$(declare -f pushread)"
    pushread() { pushturnat=1; orig_pushread; }
    push() {
      ev_signal pushed
      # Let the fifth pick end the push even under load.
      ev_wait release && echo "$1" >> "$STUB/pushcalls"
      return 1
    }
    picks=0
    turnpickstep() {
      picks=$((picks + 1))
      if [ "$picks" = 1 ]; then
        ev_wait pushed 5 && stubland 2 || exit 3
      elif [ "$picks" = 5 ]; then
        ev_signal release
      fi
      echo "$recorddir" > "$STUB/busy-recorddir"
      nextcheck 5
    }'
  [ "$(cat "$STUB/pushcalls")" = c1 ] || fail "first push did not span the checks"
  [ -s "$STUB/busy-recorddir" ] && [ ! -d "$(<"$STUB/busy-recorddir")" ] ||
    fail "the busy push timestamp kept the record folder after exit"
  jq -e '(.at | fromdate) > 1' "$ST/pushwait" >/dev/null || fail "a busy push hid later loop turns"
  jq -e --arg sha "$(git -C "$R" rev-parse HEAD)" '.sha == $sha and .turns == 1' "$ST/pushwait" >/dev/null \
    || fail "checks during the push counted against the next batch: $(cat "$ST/pushwait")"
}

# A held push with unchanged marks must still reach the health warning on the third check.
t_pushwaithealth() {
  # shellcheck disable=SC2016 # evaluated by serveeng
  workerbatch '
    ev_open held
    eval "orig_$(declare -f pushheld)"
    pushheld() { orig_pushheld "$@" && ev_signal held; }
    picks=0
    turnpickstep() {
      picks=$((picks + 1))
      ev_wait held 5 || exit 3
      nextcheck 3
    }'
  jq -e '.turns == 3 and (.held | contains("pushbatchwhen"))' "$ST/pushwait" >/dev/null \
    || fail "worker missed a held check: $(cat "$ST/pushwait")"
}

# A restart due during a pick must hold the landing for the new worker, even before the next turn.
t_pushworkerrestart() {
  workerfixture
  newloop
  local out
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$SRC" '
    cd "$R" || exit 1
    nojobs
    BASH=$STUB/newloop RESTARTGAP=0
    ev_open held
    turndue() { due=""; [ ! -e "$STUB/due" ] || due=$HERE/conveyor.sh; }
    eval "orig_$(declare -f pushheld)"
    pushheld() { orig_pushheld "$@" && { [ "$1" != "$PUSHRESTART" ] || ev_signal held; }; }
    push() { echo "old $1" >> "$STUB/pushcalls"; }
    turnask() { asking=pick; }
    turnpickstep() {
      : > "$STUB/due"
      stubland 1 && ev_wait held 5 || exit 3
      turndue; new=$due
      turnrestart
    }
    # loop: the old worker must see a restart that became due while its parent was inside the pick.
    run 1 serve
  ' 2>&1) || fail "old loop did not hold for restart: $out"
  [ -s "$STUB/newloop.args" ] && [ ! -s "$STUB/pushcalls" ] || fail "old loop pushed or never restarted: $out"
  workerturn 'pickstandin() { ev_wait pushed 5 || exit 3; }'
  [ "$(cat "$STUB/pushcalls")" = c1 ] || fail "new loop did not push the held landing"
}

# A checker can hand the delay to a reviver due at every check, keeping the old loop alive forever.
t_restartdrain() {
  workerfixture
  newloop
  local out
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$SRC" '
    cd "$R" || exit 1
    nojobs
    BASH=$STUB/newloop RESTARTGAP=0 checks=0
    turndue() { due=$HERE/conveyor.sh; }
    stale() { return 0; }
    ev_open finishcheck
    eval "orig_$(declare -f dispatchpick)"
    dispatchpick() {
      eventkind=timer lostat=0
      (( ++checks <= 2 )) || exit 2
      if (( checks == 1 )); then
        ev_wait finishcheck 10 & checker=$!
        checkerstart=$(p_started "$checker") || exit 1
      fi
      orig_dispatchpick || exit 3
      [ -z "$reviver" ] && (( checks == 1 )) || exit 4
      ev_signal finishcheck && wait "$checker" || exit 5
      deadline=$SECONDS
    }
    revive() { echo ran >> "$STUB/revived"; }
    # loop: the first check must drain the checker and the second must exec before another revive.
    run 1 serve
  ' 2>&1) && [ -s "$STUB/newloop.args" ] && [ ! -e "$STUB/revived" ] &&
    grep -q "restart waits for the issue check" <<<"$out" || fail "jobs prevented restart: $out"
}

# Another live child can reuse a finished reviver pid. Its start time must not match the old mark.
t_restartreusedpid() {
  workerfixture
  newloop
  local out
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$SRC" '
    cd "$R" || exit 1
    nojobs
    BASH=$STUB/newloop RESTARTGAP=0
    turndue() { due=$HERE/conveyor.sh; }
    stale() { return 0; }
    eval "orig_$(declare -f dispatchpick)"
    dispatchpick() {
      reviver=$worker reviverstart="Sun Jan  1 00:00:00 2017"
      p_jobruns "$reviver" || exit 2
      orig_dispatchpick
      exit 3
    }
    # loop: use the actual worker as the unrelated child and require exec on the first check.
    run 1 serve
  ' 2>&1) && [ -s "$STUB/newloop.args" ] || fail "reused pid held the restart: $out"
}

# A whole review that cannot release its lock used to hold landed work forever.
t_restartpushlimit() {
  workerfixture
  local out
  # shellcheck disable=SC2016 # evaluated by serveeng
  out=$(serveeng "$SRC" '
    cd "$R" && stubland 1 || exit 1
    nojobs
    RESTARTGAP=0
    ev_open pushed
    turndue() { due=$HERE/conveyor.sh; }
    stale() { return 0; }
    exec 7>>"$WHOLE.lock"
    flock -n 7 || exit 2
    eval "orig_$(declare -f pushworker)"
    pushworker() { unset SECONDS; SECONDS=0; orig_pushworker; }
    eval "orig_$(declare -f pushheld)"
    pushheld() {
      orig_pushheld "$@" || return 1
      if [ "$1" = "$PUSHRESTART" ]; then
        [ "$deadline" = 300 ] && [ "$SECONDS" = 0 ] || exit 3
        SECONDS=300
      fi
    }
    push() { echo "$1 $SECONDS" >> "$STUB/pushcalls"; ev_signal pushed; }
    turnask() {
      jq -e ".restart.since > 0 and (.restart.reason | contains(\"whole\"))" "$SAYS" &&
        ev_wait pushed 10 && pushjoin stop || exit 4
      exit 0
    }
    # loop: hold the real review lock while the independent worker reaches its deadline.
    run 1 serve
  ' 2>&1) && [ "$(cat "$STUB/pushcalls")" = "c1 300" ] || fail "review hid the reason or held the push: $out"
}
