#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the stop of the loop (run(), lib/run.sh) while its Self-heals upkeep job (turnupkeep()) runs.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs(), loopend()
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Issue 3164. Bug it catches: the Self-heals upkeep job outlived a stop that sent TERM to the loop's process alone, as
# the machine's Conveyor stops the loop of a project taken off its list (machine.sh): no signal reached the job, and it
# holds no run lock that a next loop would reap. The job's healsexpire() holds the only writer of a pipe while it
# runs, so the pipe's end shows the step is gone.
t_upkeepterm() {
  local p a rc
  setup '[]'; mkfifo "$T/$CASE/alive"
  # loop: the job of a real run(), stopped mid-step; no direct call has the loop's TERM trap and its job to stop.
  set -m # a group of its own, as the machine starts each loop, so the case can end all of it at its end
  serveeng "$SRC" 'nojobs; echo "$BASHPID" > "$T/$CASE/loop.pid"; healsexpire() { ev_signal upkeep; exec 7> "$T/$CASE/alive"; ev_wait never 30; }; run 1' > "$STUB/run.out" 2>&1 & p=$!
  set +m
  ev_wait upkeep 20 || { kill -TERM -- "-$p"; fail "the loop's upkeep job did not start: $(cat "$STUB/run.out")"; }
  exec {a}< "$T/$CASE/alive"
  kill -TERM "$(cat "$T/$CASE/loop.pid")"
  timeout "$(loadlimit 20 30)" cat <&"$a" > /dev/null; rc=$?; exec {a}<&- # under the step's own end at 30 s, which would close the pipe too
  kill -TERM -- "-$p" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$rc" = 0 ] || fail "a TERM to the loop's process alone left the upkeep job's step running (timeout $rc): $(cat "$STUB/run.out")"
  loopend
}

# Bug it catches: a TERM to the loop's process alone (a project taken off the machine's list) killed the upkeep job
# between the docs sweep's `gh issue create` and the save of its number on the docs list, so the entry still looked
# open and the next sweep filed a second issue for it. The stub's create, the issue made, waits for the case's go,
# which comes once the stopped loop finds the list locked: the docs entry must then
# be marked with the issue's number.
t_upkeeptermsweep() {
  local p lp f g n
  setup '[]'
  loop control rules followupissues=on docsweeps=on >/dev/null || fail "control rules did not take followupissues=on docsweeps=on"
  jq -cn '{id: "d00000000000a", time: "2026-11-22T00:00:00Z", card: "c5", issue: 5, repo: "r", area: "area:board", finding: "[P3] docs/x.md:3 an old word. Proof: docs/x.md:3", why: "stale", effect: "docs drift", from: "review"}' > "$ST/docsdrift.jsonl"
  mkfifo "$STUB/filed-ev" "$STUB/go"; exec {f}<> "$STUB/filed-ev" {g}<> "$STUB/go"
  # stub: the issue is made (its line in $STUB/filed, as the stub's own create writes it), then the create says so
  # and waits for the case's go before it prints the issue's address.
  echo 'jq -cn --argjson n "$n" '"'"'{number: $n, title: "Docs sweep", body: "", labels: []}'"'"' >> "$STUB/filed"; echo >> "$STUB/filed-ev"; read -r -t 60 _ <> "$STUB/go"; echo "https://github.com/$ghrepo/issues/$n"; exit 0' > "$STUB/create-cmd"
  # loop: the TERM trap of a real run() and its upkeep job; no direct call has the loop's trap and its job to stop.
  set -m # a group of its own, as the machine starts each loop, so the case can end all of it at its end
  serveeng "$SRC" 'nojobs
    parent=$BASHPID
    echo "$parent" > "$T/$CASE/loop.pid"
    flock() {
      if [[ $BASHPID == "$parent" && $# == 1 && /dev/fd/$1 -ef $DOCSDRIFT.lock ]]; then
        command flock -n "$1" && return 0
        echo > "$STUB/go"
      fi
      command flock "$@"
    }
    run 1' > "$STUB/run.out" 2>&1 & p=$!
  set +m
  read -r -t 30 -u "$f" _ || { kill -TERM -- "-$p"; fail "the upkeep job's docs sweep filed no issue: $(cat "$STUB/run.out")"; }
  lp=$(cat "$T/$CASE/loop.pid"); kill -TERM "$lp"
  wait "$p" 2>/dev/null; exec {f}<&- {g}<&-
  kill -TERM -- "-$p" 2>/dev/null
  n=$(jq -r '.number' "$STUB/filed")
  [ -n "$n" ] && [ "$(jq -r '.batched' "$ST/docsdrift.jsonl")" = "$n" ] \
    || fail "a TERM to the loop's process alone, after the sweep filed #$n, left the docs entry open: $(cat "$ST/docsdrift.jsonl" "$STUB/run.out")"
  loopend
}

# Bug it catches: upkeepend() killed the batch filing job as soon as SELFHEALS.lock was released, before healsholdnow()
# ran `locked control release` for the new issue and before healsbatchareas() printed its output. With new issues
# starting held, the issue stayed un-released so adopted() held it while its entries stayed marked batched.
t_upkeeptermbatch() {
  local p lp n held
  setup '[]'
  loop control start held >/dev/null || fail "could not set new issues to start held"
  loop control rules followupissues=on harmbatch=on >/dev/null || fail "could not enable harm batches"
  jq -cn '{id:"h-1", time:(now | todate), card:"c0-1", issue:1, repo:"r", area:"area:board",
    finding:"[P2] src/a.sh:3 fault. Proof: p", why:"w", effect:"harm", from:"review"}' > "$ST/selfheals.jsonl"
  jq -cn '{id:"h-2", time:(now | todate), card:"c0-1", issue:1, repo:"r", area:"area:engine",
    finding:"[P2] src/b.sh:3 fault. Proof: p", why:"w", effect:"harm", from:"review"}' >> "$ST/selfheals.jsonl"
  ev_open release-at; ev_open release-go
  # loop: the TERM trap of a real run() and its batch filing job; no direct call has the loop's trap and batcher.
  set -m # a group of its own, as the machine starts each loop, so the case can end all of it at its end
  serveeng "$SRC" 'nojobs
    # Give dispatchpick an idle slot immediately, without waiting for the first issue list.
    turnask() { asking=1 now=running; }
    turnpickstep() { return 1; }
    parent=$BASHPID sent=""
    echo "$parent" > "$T/$CASE/loop.pid"
    _rl=$(declare -f locked); eval "${_rl/locked ()/real_locked ()}"
    locked() {
      if [[ ${1:-} == control && ${2:-} == release ]]; then
        ev_signal release-at
        ev_wait release-go 30
      fi
      real_locked "$@"
    }
    wait() {
      if [[ $BASHPID == "$parent" && -z $sent && $# == 1 && -n ${batcher:-} && $1 == "$batcher" ]]; then
        sent=1
        ev_signal release-go
      fi
      builtin wait "$@"
    }
    run 1' > "$STUB/run.out" 2>&1 & p=$!
  set +m
  ev_wait release-at 30 || { kill -TERM -- "-$p"; wait "$p" 2>/dev/null; fail "batcher did not reach healsholdnow() release: $(cat "$STUB/run.out")"; }
  lp=$(cat "$T/$CASE/loop.pid"); kill -TERM "$lp"
  wait "$p" 2>/dev/null
  kill -TERM -- "-$p" 2>/dev/null
  [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 1 ] \
    || fail "TERM during batch filing did not stop after the in-flight area: $(cat "$STUB/filed" "$STUB/run.out")"
  n=$(jq -r '.number' "$STUB/filed")
  [ -n "$n" ] && [ "$(jq -r 'select(.id == "h-1") | .batched' "$ST/selfheals.jsonl")" = "$n" ] \
    && [ "$(jq -r 'select(.id == "h-2") | .batched // ""' "$ST/selfheals.jsonl")" = "" ] \
    || fail "TERM after filing #$n left wrong batched marks: $(cat "$ST/selfheals.jsonl" "$STUB/run.out")"
  jq -e --argjson n "$n" '(.startSeen | index($n)) != null' "$ST/control.json" >/dev/null \
    || fail "TERM killed batcher before healsholdnow() released #$n: $(cat "$ST/control.json" "$STUB/run.out")"
  fx_in 'adopted "$(ctl)" "$(jq -cn --argjson n "'"$n"'" '"'"'[{number:$n,labels:[],authorAssociation:"OWNER"}]'"'"')"'
  held=$(jq -r '.held | length' "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$held" = 0 ] \
    || fail "adopted() held batch issue #$n after TERM: $(cat "$T/$CASE/run.out" "$ST/control.json")"
  grep -q "conveyor: filed $n " "$STUB/run.out" \
    || fail "TERM killed batcher before healsbatchareas() printed its result for #$n: $(cat "$STUB/run.out")"
  loopend
}

# Self-heals entry h07dc70021416. Bug it catches: upkeepend() locked SELFHEALS.lock while holding DOCSDRIFT.lock, so a
# project stop (TERM) waited for an unrelated `heals batch` holding SELFHEALS.lock and blocked docs sweeps meanwhile,
# even though turnupkeep() only files docs sweeps under DOCSDRIFT.lock.
t_upkeeptermselflock() {
  local p s a rc
  setup '[]'; mkfifo "$T/$CASE/alive"
  # loop: the TERM trap of a real run() and its upkeep job; no direct call has the loop's trap and its job to stop.
  set -m # a group of its own, as the machine starts each loop, so the case can end all of it at its end
  serveeng "$SRC" 'nojobs; echo "$BASHPID" > "$T/$CASE/loop.pid"; healsexpire() { ev_signal upkeep; exec 7> "$T/$CASE/alive"; ev_wait never 30; }; run 1' > "$STUB/run.out" 2>&1 & p=$!
  set +m
  ev_wait upkeep 20 || { kill -TERM -- "-$p"; fail "the loop's upkeep job did not start: $(cat "$STUB/run.out")"; }
  # Earlier upkeep steps can take this lock. Hold it only once healsexpire is waiting at the pipe.
  exec {s}>>"$ST/selfheals.jsonl.lock" && flock "$s" || { kill -TERM -- "-$p"; fail "SELFHEALS.lock could not be held"; }
  exec {a}< "$T/$CASE/alive"
  kill -TERM "$(cat "$T/$CASE/loop.pid")"
  # The pipe closes only when endall() kills the upkeep job; with the bug, upkeepend() blocks on SELFHEALS.lock first.
  timeout "$(loadlimit 10 20)" cat <&"$a" > /dev/null; rc=$?; exec {a}<&- # under the step's own end at 30 s, which would close the pipe too
  exec {s}>&-
  kill -TERM -- "-$p" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$rc" = 0 ] || fail "TERM to the loop waited on unrelated SELFHEALS.lock (timeout $rc): $(cat "$STUB/run.out")"
  loopend
}

# Self-heals entry h27e1525d161a. Bug it catches: run()'s TERM trap (lib/run.sh) stopped the upkeep job, not the turn's
# idle timer, so a TERM to the serve shell left the timer running until it expired. The stub
# sleep in runpause holds the only writer of a pipe; the pipe closes at once only when the TERM trap kills it.
t_upkeeptermtimer() {
  local p a rc sb
  sb=$(type -P sleep) || fail "sleep not found"
  setup '[]'; mkfifo "$T/$CASE/alive"
  # loop: the TERM trap and idle timer of a real `serve` run(); no direct call starts the timer and installs the trap.
  set -m # a group of its own so the case can end all of it on failure
  # sleep: the timer stand-in holds the pipe open for 30 s unless the TERM trap kills it; turnupkeep is stubbed so no
  # upkeep job ends during turnwait and wakes the turn early.
  serveeng "$SRC" 'nojobs; turnupkeep() { :; }; IDLE=30; echo "$BASHPID" > "$T/$CASE/loop.pid"
    sleep() { [ "${FUNCNAME[1]}" = runpause ] || { "'"$sb"'" "$@"; return; }; ev_signal timer; exec 7> "$T/$CASE/alive"; echo go >&7; exec "'"$sb"'" 30; }
    run -1 serve' > "$STUB/run.out" 2>&1 & p=$!
  set +m
  ev_wait timer 20 || { kill -TERM -- "-$p"; fail "the serve loop did not start its idle timer: $(cat "$STUB/run.out")"; }
  exec {a}< "$T/$CASE/alive"
  read -r -t 10 _ <&"$a" || { exec {a}<&-; kill -TERM -- "-$p"; fail "the idle timer did not open its pipe: $(cat "$STUB/run.out")"; }
  kill -TERM "$(cat "$T/$CASE/loop.pid")"
  timeout "$(loadlimit 5 20)" cat <&"$a" > /dev/null; rc=$?; exec {a}<&- # under the timer's 30 s sleep, which would close the pipe too
  kill -TERM -- "-$p" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$rc" = 0 ] || fail "a TERM to the serve shell left its idle timer running (timeout $rc): $(cat "$STUB/run.out")"
  loopend
}
