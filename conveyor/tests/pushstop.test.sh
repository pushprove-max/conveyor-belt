#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of `conveyor.sh push-stop` (commands/push-stop.sh): what it ends and what it leaves alive, when it
# refuses, its standing yes, and when the push after it starts (pushturn(), pushstopped(), lib/push.sh); and a push,
# stopped or not, whose result cannot be written (pushlast(), lib/push.sh). The pushes and the worker are
# the engine's own; the test files they run are stubs that block on a pipe.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# <n> <test file> <its text>: card c<n> landed a commit that adds the file. Sets tip to that commit.
psland() {
  mkdir -p "$R/lib" && printf '%s\n' "$3" > "$R/$2" && git -C "$R" add -A && git -C "$R" commit -qm "c$1" \
    && tip=$(git -C "$R" rev-parse HEAD) || fail "the landing c$1 could not be made"
  fx_in "record c$1 $1 landed ok '{\"sha\":\"$tip\",\"product\":false}'"
  [ "$RC" = 0 ] || fail "the landing c$1 could not be recorded: $(cat "$T/$CASE/run.out")"
}
# The project of each case with a real push: each test file it runs is noted with its commit.
psfix() {
  setup '[]'
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; bash "$1"' > "$STUB/one"
  tune '.push.check = true | .test.fileCommand = "bash \"$STUB/one\""'
}
pslive() { [[ $(ps -o stat= -p "$1" 2>/dev/null) =~ ^[[:space:]]*[^TZ[:space:]] ]]; } # <pid>: it runs, and is not stopped
psended() { [[ $(ps -o stat= -p "$1" 2>/dev/null) =~ ^[[:space:]]*(Z.*)?$ ]]; } # <pid>: it is gone or a zombie; a frozen one is not
# A process that is no push of the engine: each signal it can catch is a line of $STUB/got. Sets the caller's other, its
# pid, go, the pipe that ends it, and otherout, its output.
psother() {
  local evp
  ev_pipe go; go=$evp
  printf '%s\n' 'trap "echo signal >> \"$STUB/got\"" TERM CONT HUP INT' "exec 3<> $(printf %q "$go")" 'echo up' 'until read -r _ <&3; do :; done' > "$STUB/other"
  exec {otherout}< <(exec bash "$STUB/other"); other=$!
  read -r -t 30 -u "$otherout" _ || fail "the other process did not start"
}
psotherend() { echo 1 1<> "$go"; read -r -t 30 -u "$otherout" _; exec {otherout}<&-; }
psrecord() { # <pid> <its start>: the push record of a push in its tests
  jq -cn --argjson p "$1" --arg s "$2" '{pid: $p, since: "2026-11-18T10:00:00Z", started: "2026-11-18T10:00:00Z", sha: "abc1234", stage: "tests", base: [],
    card: "c1", issue: 1, by: "loop", procStarted: $s, job: "1.1"}' > "$ST/pushing"
}
# A blocked process that stands for a push in its tests, with its push record. Sets the caller's push.
psfake() {
  local evp
  ev_pipe hold
  bash -c 'read -r _ <> "$0"' "$evp" & push=$!
  psrecord "$push" "$(p_started "$push")"
}

# Bugs it catches: a test in a session of its own, or one whose parent had ended, lived on and held a test slot; a
# signal to the process group ended the loop, its worker and a card, which share it with the push; the stop blamed a
# landing and made a fix card; and the next push ran fewer files than it owed.
t_pushstopends() {
  local tip old at hold msgs evp serve out p
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  ev_open msgs; ev_pipe msgs; msgs=$evp
  ev_open held; ev_open cardgo
  # own ignores TERM, so only KILL ends it. orphan's parent ends at once, so only the push's mark names it.
  printf '%s\n' '[ "$1" != own ] || trap "" TERM' 'echo $$ > "$STUB/$1.pid"' "echo 1 > $(printf %q "$at")" "read -r _ <> $(printf %q "$hold")" > "$STUB/block"
  psland 1 lib/a.test.sh "[ ! -e \"\$STUB/free\" ] || exit 0
. $(printf %q "$SRC/lib/portable.sh")
( p_execsid bash \"\$STUB/block\" own ) &
( ( p_execsid bash \"\$STUB/block\" orphan ) & )
wait"
  psland 2 lib/b.test.sh 'exit 0'
  old=$tip
  # shellcheck disable=SC2016 # evaluated by serveeng
  serveeng "$SRC" '
    cd "$R" || exit 1
    nojobs; IDLE=600 PUSH_RETRY=600
    unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=2:$STUB/pool
    check() { :; }
    packturn() { nopack=""; }
    restartdue() { new=""; }
    eval "orig_$(declare -f pushheld)"
    pushheld() { orig_pushheld "$@"; [ -z "$1" ] || ev_signal held; }
    ( ev_wait cardgo ) & echo $! > "$STUB/card.pid"
    echo "$BASHPID" > "$STUB/loop.pid"
    pushworker <> '"$(printf %q "$msgs")"' & echo $! > "$STUB/worker.pid"
    wait $!' > "$T/$CASE/serve.out" 2>&1 & serve=$!
  ev_wait at && ev_wait at || fail "the two blocked tests did not start: $(cat "$T/$CASE/serve.out" "$T/$CASE/cards/pushtest.log" 2>&1)"
  p=$(jq .pid "$ST/pushing")
  out=$(USER=sam loop push-stop --why 'a fix is on main' 2>&1) || fail "push-stop failed: $out"
  for p in "$p" "$(cat "$STUB/own.pid")" "$(cat "$STUB/orphan.pid")"; do psended "$p" || fail "process $p of the push still runs or is frozen: $(ps -o pid,args -p "$p")"; done
  for p in loop worker card; do pslive "$(cat "$STUB/$p.pid")" || fail "push-stop ended or froze the $p: $out"; done
  out=$(git -C "$R" worktree list)
  [ ! -e "$ST/pushing" ] && [ ! -e "$T/$CASE/cards/pushtest" ] && [[ $out != */pushtest* ]] \
    || fail "the push record or a push worktree is left: $(cat "$ST/pushing" 2>&1) $out"
  for p in 1 2; do flock -n "$STUB/pool/$p" true || fail "test slot $p is still held"; done
  [ "$(st 'select(.step == "push") | "\(.card) \(.result) \(.sha) \(.reason)"')" = "c2 stopped $old by sam: a fix is on main" ] \
    || fail "the push line does not say who stopped it and why: $(st 'select(.step == "push")')"
  jq -e '.ok == false and .check == null and .stopped == {by: "sam", why: "a fix is on main"}' "$ST/pushlast" > /dev/null || fail "the push result is wrong: $(cat "$ST/pushlast")"
  [ "$(jq -c '[.reds[]?]' "$ST/mainred.json" 2>/dev/null || echo '[]')" = '[]' ] || fail "the stop made a fix card's entry: $(cat "$ST/mainred.json")"
  recok "$ST/cards.jsonl" push-stop
  ev_wait held && jq -e '.held | contains("push-stop") and contains("pushRetry")' "$ST/pushwait" > /dev/null || fail "the worker does not wait while main has not moved: $(cat "$ST/pushwait")"
  ! pslive "$(jq '.pid // 0' "$ST/pushing" 2>/dev/null || echo 0)" || fail "a push started though main has not moved"
  # A fix lands: the next push starts with no wait and runs every file it owes, the stopped one too.
  : > "$STUB/free"
  psland 3 lib/c.test.sh 'exit 0'
  echo wake >&"${EV_FD[$msgs]}"; echo finish >&"${EV_FD[$msgs]}"
  wait "$serve" || fail "the worker failed: $(cat "$T/$CASE/serve.out")"
  ev_signal cardgo
  [ "$(awk -v s="$tip" '$1 == s { print $2 }' "$STUB/ran" | sort | xargs)" = 'lib/a.test.sh lib/b.test.sh lib/c.test.sh' ] \
    || fail "the push after the stop did not run each file it owes once: $(cat "$STUB/ran" "$T/$CASE/serve.out")"
  [ "$(ftorigin)" = "$tip" ] || fail "the push after the stop did not reach origin: $(st 'select(.step == "push")')"
}

# Bug it catches: push-stop read the stage before `git push`, the push went on to it, and push-stop then ended a push
# that may have reached GitHub. push-stop is held just after its read (its first ps of the push's process) while the push goes
# on; the push must then wait for push-stop's lock and never start its hook.
t_pushstoprace() {
  local tip at go reached stopread stopgo evp push stop rc ps
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe go; go=$evp
  ev_open reached; ev_pipe reached; reached=$evp
  ev_open stopread; ev_pipe stopread; stopread=$evp
  ev_pipe stopgo; stopgo=$evp
  psland 1 lib/a.test.sh "echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$go")"
  printf '%s\n' '#!/usr/bin/env bash' 'echo run >> "$STUB/hookruns"' "echo 1 > $(printf %q "$reached")" > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" || fail "no hook"
  ps=$(command -v ps)
  printf '%s\n' '#!/usr/bin/env bash' 'if [ -e "$STUB/pushpid" ] && [[ " $* " == *" -p $(cat "$STUB/pushpid") "* ]]; then' \
    "  rm -f \"\$STUB/pushpid\"; echo 1 > $(printf %q "$stopread"); read -r _ <> $(printf %q "$stopgo")" fi "exec $ps \"\$@\"" > "$STUB/ps" && chmod +x "$STUB/ps" || fail "no ps wrapper"
  # The wrapper of flock only says that the push, past its tests, asks for a lock on push-stop's file.
  # shellcheck disable=SC2016 # run in the engine's shell
  pushnow 'flock() { if p_fdis "${*: -1}" "$PUSHED.gate" && [ "$(jq -r .stage "$PUSHING" 2>/dev/null)" = ready ]; then ev_signal reached; fi; command flock "$@"; }
    push c1 1' & push=$!
  ev_wait at || fail "the push's test did not start: $(cat "$T/$CASE/push.out")"
  jq .pid "$ST/pushing" > "$STUB/pushpid"
  loop push-stop > "$T/$CASE/stop.out" 2>&1 & stop=$!
  ev_wait stopread || fail "push-stop did not read the push record: $(cat "$T/$CASE/stop.out")"
  echo 1 1<> "$go"
  ev_wait reached || fail "the push went no further: $(cat "$T/$CASE/push.out")"
  [ ! -e "$STUB/hookruns" ] || fail "git push started while push-stop ended the push"
  echo 1 1<> "$stopgo"
  wait "$stop"; rc=$?
  wait "$push"
  [ "$rc" = 0 ] && [ "$(st 'select(.step == "push") | .result')" = stopped ] && [ ! -e "$STUB/hookruns" ] && [ "$(ftorigin)" != "$tip" ] \
    || fail "the held push was not stopped before git push (exit $rc): $(cat "$T/$CASE/stop.out" "$T/$CASE/push.out")"
}

# Bug it catches: push-stop with nothing to stop, or in the middle of `git push`, ended something or recorded a stop.
t_pushstoprefuses() {
  local tip at go evp push out rc
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe go; go=$evp
  out=$(loop push-stop 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"no push runs"* ]] || fail "push-stop with no push was not refused with the reason (exit $rc): $out"
  psland 1 lib/a.test.sh 'exit 0'
  printf '%s\n' '#!/usr/bin/env bash' "echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$go")" > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" || fail "no hook"
  pushnow 'push c1 1' & push=$!
  ev_wait at || fail "git push did not start: $(cat "$T/$CASE/push.out")"
  out=$(loop push-stop 2>&1); rc=$?
  echo 1 1<> "$go"; wait "$push"
  [ "$rc" = 2 ] && [[ $out == *"git push to origin has started"* ]] || fail "push-stop during git push was not refused with the reason (exit $rc): $out"
  [ "$(ftorigin)" = "$tip" ] && [ -z "$(st 'select(.step == "push")')" ] || fail "the refused stop changed the push: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
}

# <command> [<argument>...]: the command as `foreman.sh ask <project>` runs it on the record's machine; stubbed is only
# which engine the record has (the checkout's).
psask() {
  CONVEYOR_CARDS=$T/$CASE/cards PYTHONPATH=$SRC python3 -S -c 'import sys
from pylib.foreman import common
common.engine_at = lambda m: "cd " + m + " && e=" + sys.argv[2]
rc, out = common.ask("belt", sys.argv[1], *sys.argv[3:], merge=True, host="")
print(out, end="")
sys.exit(rc)' "$R" "$SRC/conveyor.sh" "$@"
}

# Bugs it catches: push-stop was off in a project set up before it, whose pack has the empty list that setup writes; the
# Foreman ended a push while the kind was off, by a stop with no id and reason or with both, or a later push that had got
# the pid of the one it looked at, or for a reason that holds a word of auto.reserved; its reason was not in the ruling
# log, or was there twice; and another kind turned on turned push-stop on again.
t_pushstopstanding() {
  local push out rc job
  local -x CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  setup '[]'
  tune '.auto = {standing: []}'
  psfake
  out=$(loop auto standing) && [[ $out == *$'\n- push-stop: '* ]] || fail "push-stop is not on in a pack that does not name it: $out"
  loop auto standing push-stop off > /dev/null && loop auto standing asked-fix on > /dev/null || fail "the kinds could not be set"
  out=$(loop auto standing) && [[ $out == *'- asked-fix: '* && $out != *'- push-stop: '* ]] || fail "push-stop did not stay off: $out"
  job=$(loop health | jq -r .pushing.job)
  out=$(psask push-stop 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'needs --job'* ]] || fail "the Foreman's stop with no id and reason was not refused (exit $rc): $out"
  out=$(psask push-stop --job "$job" --why 'its result is not needed' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'push-stop is off'* ]] || fail "a stop with the kind off was not refused (exit $rc): $out"
  loop auto standing push-stop on > /dev/null || fail "push-stop could not be turned on"
  # A later push, with the same pid, takes the record between the Foreman's look and its stop.
  jq -c '.job = "1.2"' "$ST/pushing" > "$ST/pushing.new" && mv "$ST/pushing.new" "$ST/pushing"
  out=$(psask push-stop --job "$job" --why 'its result is not needed' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'job 1.2, of abc1234, not 1.1'* ]] || fail "a stop of a later push was not refused (exit $rc): $out"
  loop auto reserved add deploy > /dev/null || fail "the keyword could not be added"
  out=$(psask push-stop --job 1.2 --why 'the Deploy was canceled, so its result is not needed' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'always waits for the owner (deploy)'* ]] || fail "a stop whose reason holds a reserved word was not refused (exit $rc): $out"
  pslive "$push" && [ -e "$ST/pushing" ] && [ -z "$(st 'select(.step == "push")')" ] && [ ! -e "$CONVEYOR_RULING_LOG" ] \
    || fail "a refused stop touched the push or the ruling log: $(cat "$CONVEYOR_RULING_LOG" 2>&1)"
  out=$(psask push-stop --job 1.2 --why 'its result is not needed' 2>&1) && psended "$push" || fail "the stop did not end the push: $out"
  [[ $out == *'Done without asking (push-stop): Stopped the push of abc1234: its result is not needed; logged as '* ]] || fail "the stop gives the owner no line: $out"
  [ "$(st 'select(.step == "push") | .reason')" = 'by the Foreman: its result is not needed' ] || fail "the push line does not name the Foreman and the reason: $(st 'select(.step == "push")')"
  ! out=$(loop auto act push-stop 'Stopped the push of abc1234' 2>&1) || fail "the act was logged a second time: $out"
  jq -es 'length == 1 and (.[0] | .source == "standing" and .kind == "push-stop" and .answer == "Stop the push of abc1234: its result is not needed")' \
    "$CONVEYOR_RULING_LOG" > /dev/null || fail "the ruling log does not hold the one stop: $(cat "$CONVEYOR_RULING_LOG")"
}

# Bug it catches: the owner turned the kind off while a stop had read it as on, `off` returned, and the stop then ended
# the push. The stop is held as it writes its reason, after its read of the kind and before its first signal; `off` must
# wait for the pack's lock until the push has ended. reached comes from `off` at that lock, or from its end.
t_pushstopoff() {
  local push evp reached stopread stopgo stop off
  local -x CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  setup '[]'
  psfake
  ev_open reached; ev_pipe reached; reached=$evp
  ev_open stopread; ev_pipe stopread; stopread=$evp
  ev_pipe stopgo; stopgo=$evp
  # standinglog() (lib/standing.sh) makes the row's id with od, the stop's one use of it.
  printf '%s\n' '#!/usr/bin/env bash' "echo 1 > $(printf %q "$stopread"); read -r _ <> $(printf %q "$stopgo")" "exec $(type -P od) \"\$@\"" > "$STUB/od" \
    && chmod +x "$STUB/od" || fail "no od wrapper"
  loop push-stop --job 1.1 --why 'its result is not needed' > "$T/$CASE/stop.out" 2>&1 & stop=$!
  ev_wait stopread || fail "push-stop did not come to its ruling: $(cat "$T/$CASE/stop.out")"
  # The wrapper of flock only says that off finds the pack's lock held. A function, as the engine's flock can be a builtin.
  { export PSLOCK=$ST/pack.lock PSREACHED=$reached
    flock() { ! p_fdis "$1" "$PSLOCK" || command flock -n "$1" || echo 1 > "$PSREACHED"; command flock "$@"; }; export -f flock
    loop auto standing push-stop off; if psended "$push"; then echo "push ended"; else echo "push runs"; fi; ev_signal reached; } > "$T/$CASE/off.out" 2>&1 & off=$!
  ev_wait reached || fail "off neither waited nor ended: $(cat "$T/$CASE/off.out")"
  echo 1 1<> "$stopgo"
  wait "$stop" || fail "the stop that had read the kind as on failed: $(cat "$T/$CASE/stop.out")"
  wait "$off"
  [ "$(tail -n 1 "$T/$CASE/off.out")" = 'push ended' ] || fail "off returned before the stop had ended the push: $(cat "$T/$CASE/off.out")"
  [ "$(jq .auto.pushStop "$R/.conveyor/project.json")" = false ] && [ "$(st 'select(.step == "push") | .result')" = stopped ] \
    && [ "$(jq -r .kind "$CONVEYOR_RULING_LOG")" = push-stop ] || fail "the kind is not off, or the stop or its reason is not recorded: $(cat "$T/$CASE/off.out" "$T/$CASE/stop.out")"
}

# Bugs it catches: a stop by the Foreman ended the push, then found that the log could not be written; and the owner's own
# stop was refused while the kind was off, or was logged as the Foreman's.
t_pushstopunlogged() {
  local push out rc
  setup '[]'
  psfake
  # A folder in place of the log: the row cannot be written.
  out=$(CONVEYOR_RULING_LOG=$T/$CASE loop push-stop --job 1.1 --why 'a fix is on main' 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'not in the ruling log; nothing stopped'* ]] && pslive "$push" && [ -e "$ST/pushing" ] && [ -z "$(st 'select(.step == "push")')" ] \
    || fail "a stop that could not be logged was not refused, or touched the push (exit $rc): $out"
  tune '.auto = {pushStop: false}'
  out=$(CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl loop push-stop --why 'not needed' 2>&1) && psended "$push" || fail "the owner's stop did not end the push: $out"
  [ ! -e "$T/$CASE/rulings.jsonl" ] && [[ $out != *'Done without asking'* ]] || fail "the owner's stop was logged as the Foreman's: $out"
}

# Bug it catches: a push record left by a push that had died named a pid that another process has now, and push-stop
# signaled that process.
t_pushstopstale() {
  local go other otherout rc
  setup '[]'
  psother
  psrecord "$other" 'Wed Nov 18 10:00:00 2026'
  loop push-stop > "$T/$CASE/stop.out" 2>&1; rc=$?
  pslive "$other" || fail "push-stop ended or froze a process that is not the push"
  psotherend
  [ "$rc" = 2 ] && grep -q 'no push runs' "$T/$CASE/stop.out" && [ ! -e "$STUB/got" ] && [ -z "$(st 'select(.step == "push")')" ] \
    || fail "a stale push record was not refused with no signal (exit $rc): $(cat "$T/$CASE/stop.out" "$STUB/got" 2>&1)"
}

# Bug it catches: push-stop froze each pid it found under the push before it checked the pid's start time, so another
# process that had taken the pid of an ended test was signaled. The wrappers of ps and pgrep list such a process under the
# push; ps gives it the start time of the ended test, and its real one when asked for that pid alone.
t_pushstopreused() {
  local go other otherout push rc
  setup '[]'
  psother
  psfake
  printf '%s\n' '#!/usr/bin/env bash' "if [[ \"\$*\" == '-A '*ppid=*lstart=* ]]; then echo '$other $push Wed Nov 18 10:00:00 2026'; fi" \
    "exec $(printf %q "$(type -P ps)") \"\$@\"" > "$STUB/ps"
  printf '%s\n' '#!/usr/bin/env bash' "[ \"\$*\" != '-P $push' ] || echo $other" "exec $(printf %q "$(type -P pgrep)") \"\$@\"" > "$STUB/pgrep"
  chmod +x "$STUB/ps" "$STUB/pgrep" || fail "no wrappers"
  loop push-stop > "$T/$CASE/stop.out" 2>&1; rc=$?
  pslive "$other" || { kill -KILL "$other"; fail "push-stop ended or froze a process that has the pid of an ended test"; }
  psotherend
  [ "$rc" = 0 ] && psended "$push" && [ ! -e "$STUB/got" ] \
    || fail "push-stop (exit $rc) did not end the push alone: $(cat "$T/$CASE/stop.out" "$STUB/got" 2>&1)"
}

# The write of a push's result fails, with an older result there: a wrapper of mv refuses $ST/pushlast.
psnoresult() {
  echo '{"time":"2026-11-18T09:00:00Z","ok":true}' > "$ST/pushlast"
  printf '%s\n' '#!/usr/bin/env bash' '[[ "${*: -1}" != */pushlast ]] || exit 1' "exec $(printf %q "$(type -P mv)") \"\$@\"" > "$STUB/mv" && chmod +x "$STUB/mv" || fail "no mv wrapper"
}

# Bug it catches: a push that no one stopped reached the remote, its result could not be written, and push() returned
# success and left the push record, so a push that had ended stood as the one that runs; or cleared that record, and
# health showed the older result, or no push at all, as the last one with no warning.
t_pushnoresult() {
  local tip how lost='.pushing == null and (.pushLast | keys == ["unknown"] and (.unknown | contains("could not be written")))'
  psfix
  psland 1 lib/a.test.sh true
  psnoresult
  pushnow 'push c1 1; echo "push exit $?"'
  [ "$(ftorigin)" = "$tip" ] || fail "the push did not reach the remote: $(cat "$T/$CASE/push.out")"
  grep -qx 'push exit 1' "$T/$CASE/push.out" && grep -qF "could not be written to $ST/pushlast" "$T/$CASE/push.out" && [ ! -e "$ST/pushing" ] \
    || fail "a push whose result was not written passed for a recorded one, or left its push record: $(cat "$ST/pushing" "$T/$CASE/push.out" 2>&1)"
  loop health | jq -e "$lost" > /dev/null || fail "health does not say that the push's result is lost: $(loop health | jq -c '{pushing, pushLast}')"
  # A refused Push now with no result before it writes its own through the same function.
  rm "$ST/pushlast"
  pushnow 'nowrefused "a release run is under way"'
  rm "$STUB/mv"
  for how in --fresh --live; do
    loop snapshot "$how" | jq -e ".health | $lost" > /dev/null || fail "snapshot $how does not say that the refused push's result is lost: $(loop snapshot "$how" | jq -c '.health | {pushing, pushLast}')"
  done
}

# Bug it catches: the stopped push's result could not be written, and push-stop cleared the push record and said that the
# push was stopped, so the result before it stood as the last one with nothing to show that it was old.
t_pushstopnoresult() {
  local push out rc
  setup '[]'
  psfake
  psnoresult
  out=$(loop push-stop 2>&1); rc=$?
  rm "$STUB/mv"
  psended "$push" && [ "$rc" = 1 ] && [[ $out == *"could not be written to $ST/pushlast"* && $out != *"is stopped by"* ]] && [ "$(jq .pid "$ST/pushing")" = "$push" ] \
    || fail "a stop whose result was not written passed for a recorded one (exit $rc): $out"
}

# Bug it catches: a push of the loop that waited for the lock of a Push now started as soon as push-stop had ended that
# one, though main had not moved: the loop had read the stop record before the stop. The queued push asks for the lock
# before push-stop runs; both are the engine's own.
t_pushstopqueued() {
  local tip evp at hold push out
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  ev_open queued
  psland 1 lib/a.test.sh "! mkdir \"\$STUB/first\" 2>/dev/null || { echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold"); }"
  loop control rules push=off > /dev/null && out=$(loop push-now 2>&1) || fail "push-now did not start: $out"
  ev_wait at || fail "the test of push-now did not start: $(cat "$ST/pushnow.log" 2>&1)"
  loop control rules push=on > /dev/null || fail "the push rule could not be set"
  # shellcheck disable=SC2016 # run in the loop's shell; its flock only says that the queued push asks for the push lock
  pushnow 'flock() { ! p_fdis "${*: -1}" "$PUSHED.lock" || ev_signal queued; command flock "$@"; }
    nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600
    pushturn; wait "$pusher"; pushended; jq -r .why "$PUSHLOOP"; pushturn; [ -z "$pusher" ] || wait "$pusher"; jq -r .held "$PUSHWAIT"' & push=$!
  ev_wait queued || fail "the loop's push did not wait for the lock: $(cat "$T/$CASE/push.out")"
  out=$(loop push-stop 2>&1) || fail "push-stop failed: $out"
  wait "$push"
  [ "$(wc -l < "$STUB/ran")" -eq 1 ] && [ "$(ftorigin)" != "$tip" ] && grep -q '^push-stop ended the push before it' "$T/$CASE/push.out" \
    && [[ $(tail -n 1 "$T/$CASE/push.out") == *"stopped by push-stop"*pushRetry* ]] \
    || fail "the queued push did not wait for pushRetry on unchanged main: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}

# <its output in the case's push.out>: three turns of the worker after a stop, each a line "<calls> <held>".
# shellcheck disable=SC2016 # run by pushnow in the loop's shell
PSTURNS=$STUBPUSH'nopack="" new="" pusher="" PUSH_RETRY=600; readowed; tip=$(git rev-parse HEAD)
  psturn() { # <the stopped commit> <seconds since the stop> <seconds since that push started>
    rm -f "$STUB/pushcalls"; tried=$owed triedat=$((SECONDS - $3)) pusher="" deadline=""
    jq -cn --arg s "$1" --argjson n "$2" "{sha: \$s, time: (now - \$n | todate)}" > "$PUSHSTOP"
    pushturn; [ -z "$pusher" ] || wait "$pusher"
    echo "turn $([ -e "$STUB/pushcalls" ] && echo pushed || echo waits) $([ -n "$deadline" ] && [ $((deadline - SECONDS)) -gt 500 ] && echo later) $([ -e "$PUSHSTOP" ] && echo kept)"
  }
  psturn "$tip" 0 700; psturn "$(git rev-parse "$tip^")" 0 0; psturn "$tip" 601 700'

# Bugs it catches: after a stop on unchanged main the next push started at once, as the retry time counted from the start
# of a push that had run for longer than it (the batch rule skips that time too); and with main moved by a commit that is no landing, it waited, as the owed landing was the one last tried.
t_pushstopretry() {
  local base l1 l2 rule
  pushfix true
  for rule in off on; do
    loop control rules push=on pushbatch=$rule pushbatchwhen=1 > /dev/null || fail "the batch rule could not be set"
    pushnow "$PSTURNS"
    [ "$(grep '^turn' "$T/$CASE/push.out")" = $'turn waits later kept\nturn pushed  \nturn pushed  ' ] \
      || fail "batch rule $rule: the push after a stop did not wait on unchanged main, start on moved main, and start once pushRetry had passed: $(cat "$T/$CASE/push.out")"
  done
}

# Bug it catches: a Push now stopped on a commit whose checks had failed hid that failure, so the loop pushed the
# commit again beside its fix card.
t_pushstopheld() {
  local base l1 l2
  pushfix true
  fx_in "record c2 2 push fail '{\"sha\":\"$l2\",\"reason\":\"a check failed\",\"sec\":1,\"kind\":\"check\",\"check\":\"lint\"}' && record c2 2 push stopped '{\"sha\":\"$l2\",\"reason\":\"by sam: not needed\",\"sec\":1}'"
  [ "$RC" = 0 ] || fail "the two pushes could not be recorded: $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && grep -q "failed its check on main's commit" "$T/$CASE/push.out" || fail "the stop let the failed commit be pushed again: $(cat "$T/$CASE/push.out")"
}

# Bug it catches: the push of a full test run was the run's own process, so a stop of it ended the run with no result.
t_pushstopfull() {
  local out
  ftnow
  # shellcheck disable=SC2016 # run in the engine's shell; push: ends as push-stop leaves it, killed with its line written
  out=$(la_eng eval 'push() { record "$1" "$2" push stopped "{\"reason\":\"by sam: not needed\",\"sec\":1}"; kill -TERM "$BASHPID"; }; fullpush '"$(ftmain)"' c0-7 7' 2>/dev/null)
  jq -e '. == {ok: false, reason: "the push was stopped by sam: not needed"}' <<<"$out" > /dev/null || fail "the full test run has no result of its stopped push: $out"
}
