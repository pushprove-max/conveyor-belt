#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a run of the Board's Release that ends early: stopped (`conveyor.sh release-run stop`), or refused
# when main moved while its suite ran. Their fixture is releaseboard.test.sh's runsetup (release.test.sh's cutsetup);
# relsnap is releaserun.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaserun.sh"

# Bug: Stop leaves the run going, or ends more than that run's processes: the run shares this case's process group, so
# a stop that ended the group would end this case before its checks. Bug: Stop returned while the run's release-prep
# still held the release lock as it ended (its TERM trap), unseen by the stop: its bash shows no mark, and it leaves the
# tree of the run's pid once that pid has ended. A release-prep started then was refused ("already running"), and the
# snapshot showed the stopped run as running. The suite's stand-in for it: a process of the run with no mark, out of
# the run's tree (its timeout: a process group of its own, which the end of the suite's group does not reach), holding
# the lock it inherited until the case ends it (its pid in $STUB/holder), once the stop waits for the lock. A stand-in that let go of the lock after a fixed time made the case flaky: the stop's own reap can take
# up to 10 s, so
# a stop that returned without waiting for the lock often passed. Bug (E1): a release-prep that took the lock first
# wrote its own record while the stop waited, and the stop then marked that new run stopped; a second stop refused the
# live run. The case writes such a record while the stop waits (the record that it says stopped is relstopgroup's).
t_relstop() {
  local O RUN out lock sp
  runsetup '( env -u CONVEYOR_RELEASE_RUN timeout '"$(loadlimit 60)"' sleep 60 & echo $! > "$STUB/holder" ); sleep 300 & echo $! > "$STUB/sleeper"; wait' # sleep: stand-in suite processes, which only the stop or the case ends
  lock=$T/$CASE/cards/release/lock
  out=$(loop release-run 1.1.0 2>&1) || fail "release-run did not start the run: $out"
  wait_until '[ -s "$STUB/sleeper" ]' || fail "the suite did not start: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  ( loop release-run stop > "$STUB/stop.out" 2>&1; echo $? > "$STUB/stop.rc" ) & sp=$!
  # The stop ends, or waits for the lock (a flock in the stop's own process tree): only then is the stand-in let go.
  wait_until "[ -s '$STUB/stop.rc' ] || under $sp flock" \
    || fail "the stop neither ended nor waited for the release lock: $(cat "$STUB/stop.out")"
  ! { [ -s "$STUB/stop.rc" ] && ! flock -n "$lock" true; } || fail "the stop returned while a process of the run still held the release lock"
  jq -c --argjson p "$(cat "$STUB/sleeper")" '.pid = $p | .since = "2099-01-01T00:00:00Z"' "$RUN" > "$RUN.new" && mv "$RUN.new" "$RUN" \
    || fail "the next run's record could not be written"
  kill "$(cat "$STUB/holder")"
  wait_until "[ -s '$STUB/stop.rc' ]" || fail "the stop did not end once the release lock was free"
  [ "$(cat "$STUB/stop.rc")" = 0 ] || fail "the stop failed: $(cat "$STUB/stop.out")"
  flock -n "$lock" true || fail "the release lock is held after the stop"
  ! kill -0 "$(cat "$STUB/sleeper")" 2>/dev/null || fail "the suite's process still runs after the stop"
  jq -e '.state == "running" and .ended == null and .since == "2099-01-01T00:00:00Z"' "$RUN" > /dev/null || fail "the stop marked the next run's record stopped: $(cat "$RUN")"
  out=$(loop release-run stop 2>&1); [ $? = 2 ] && grep -q 'no release run is under way' <<<"$out" || fail "a stop with no run under way was not refused: $out"
  # Bug: a run ended from outside before its record said so (killed, the machine restarted) shows as running for ever,
  # on the Board and in /units.
  jq '.state = "running" | .ended = null' "$RUN" > "$RUN.new" && mv "$RUN.new" "$RUN" || fail "the record could not be changed"
  relsnap "a record left running with no run behind it is not shown stopped, with when" '.state == "stopped" and .ended != null'
}
# Bug (E1): a stop whose wait for the release lock timed out wrote the record without the lock, so it could write its
# stale copy over the result that the lock's holder (the run's own end, or the next run) wrote at the same time. The
# stand-in of relstop holds the lock past the stop's wait: the stop fails and leaves the record as it is. A flock on
# PATH makes the stop's 10 s wait 1 s: the wait's length is not under test, and the case waited through it whole.
t_relstopheld() {
  local O RUN out f
  runsetup '( env -u CONVEYOR_RELEASE_RUN timeout '"$(loadlimit 60)"' sleep 60 & echo $! > "$STUB/holder" ); sleep 300 & echo $! > "$STUB/sleeper"; wait' # sleep: stand-in suite processes, which only the stop or the case ends
  out=$(loop release-run 1.1.0 2>&1) || fail "release-run did not start the run: $out"
  wait_until '[ -s "$STUB/sleeper" ]' || fail "the suite did not start: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  f=$(command -v flock) && printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != -w ] || set -- -w 1 "${@:3}"' "exec $f \"\$@\"" > "$STUB/flock" \
    && chmod +x "$STUB/flock" || fail "the flock with a short wait could not be made"
  out=$(loop release-run stop 2>&1); [ $? = 1 ] && grep -q 'still holds' <<<"$out" || { kill "$(cat "$STUB/holder")"; fail "a stop that could not take the release lock did not fail: $out"; }
  kill "$(cat "$STUB/holder")"
  jq -e '.state == "running" and .ended == null' "$RUN" > /dev/null || fail "the stop wrote the record without the release lock: $(cat "$RUN")"
}
# The suite of relstopgroup and relendleft (a runsetup command), on its first run: a process left out from under the
# run, as a suite's own timeout leaves one: a process group of its own whose parent has ended, holding the descriptors
# it inherited (the release lock's too). Its pid is in $STUB/left. The suite then waits (<wait>: sleep 300) or ends.
RELLEFT='[ -e "$STUB/left" ] || { ( timeout '"$(loadlimit 300)"' sleep 300 & echo $! > "$STUB/left" ); ' # sleep: the left process, which the run's end must end
# Bug (#335): Stop ended the tree of the run's pid alone, so the suite's process in a group of its own ran on, kept the
# release lock, and the next release-prep was refused ("already running") until it was killed by hand.
t_relstopgroup() {
  local O RUN out
  runsetup "$RELLEFT sleep 300; }" # sleep: the suite runs until the case ends the run
  out=$(loop release-run prep 1.1.0 2>&1) || fail "release-run did not start the run: $out"
  wait_until '[ -s "$STUB/left" ]' || fail "the suite did not start: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  out=$(loop release-run stop 2>&1) || fail "the stop failed: $out"
  ! kill -0 "$(cat "$STUB/left")" 2>/dev/null || fail "the suite's process in a group of its own still runs after the stop"
  jq -e '.state == "stopped" and .ended != null' "$RUN" > /dev/null || fail "the record does not say stopped: $(cat "$RUN")"
  out=$(loop release-run prep 1.1.0 2>&1) || fail "the next release-prep did not start at once after the stop: $out"
  relwait "the next release-prep did not pass" '.state == "passed"'
}
# Bug (#596): the reaps of the run's own end and of its watcher, which carry the run's mark, found a process of their
# own scan as a process of the run, so they never saw the run gone and ran all 20 KILL rounds, each a scan of the
# process table (two ps), 2 to 4 s and the CPU of 40 ps a reap. A ps on PATH counts the scans (its env listing) of the whole stop, of a
# run whose processes all end on the TERM: each reap needs two (the processes, then none left). Bug: the ps, awk, sort
# and sleeps of the run's own end's reap carried the mark, so the stop's reap, at the same time, found them as
# processes of the run and took more rounds; the ps writes the mark it carries, which must be none.
t_relstopscans() {
  local O RUN out ps p
  runsetup "$RELLEFT sleep 300; }" # sleep: the suite runs until the case ends the run
  ps=$(command -v ps) && printf '%s\n' '#!/usr/bin/env bash' "[[ \" \$* \" != *' axeww '* ]] || echo \"scan \${CONVEYOR_RELEASE_RUN:-}\" >> \"\$STUB/scans\"" "exec $ps \"\$@\"" > "$STUB/ps" \
    && chmod +x "$STUB/ps" || fail "the ps that counts could not be made"
  out=$(loop release-run prep 1.1.0 2>&1) || fail "release-run did not start the run: $out"
  wait_until '[ -s "$STUB/left" ]' || fail "the suite did not start: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  p=$(jq .pid "$RUN") && rm -f "$STUB/scans"
  out=$(loop release-run stop 2>&1) || fail "the stop failed: $out"
  # The reaps of the run's own end and its watcher end with the last process that carries the run's mark ([ ]: the
  # grep's own command line does not match).
  wait_until "! $ps axeww -o command= | grep -q '[ ]CONVEYOR_RELEASE_RUN=$p '" || fail "a process of the run still runs after the stop"
  ! grep -q '^scan .' "$STUB/scans" || fail "a reap's ps carried the run's mark: $(sort "$STUB/scans" | uniq -c)"
  [ "$(wc -l < "$STUB/scans")" -le 6 ] || fail "the stop's three reaps scanned the process table $(wc -l < "$STUB/scans") times, more than twice each"
}
# Bug (#335): a run whose pid was killed (KILL, which runs no trap) left its release-prep and the suite's process in a
# group of its own running, holding the lock.
t_relkilled() {
  local O RUN out
  runsetup "$RELLEFT sleep 300; }" # sleep: the suite runs until the case ends the run
  out=$(loop release-run prep 1.1.0 2>&1) || fail "release-run did not start the run: $out"
  wait_until '[ -s "$STUB/left" ]' || fail "the suite did not start: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  kill -KILL "$(jq .pid "$RUN")" || fail "the run's pid could not be killed"
  wait_until "! kill -0 $(cat "$STUB/left") 2>/dev/null && flock -n '$T/$CASE/cards/release/lock' true" \
    || fail "the suite's process in a group of its own still runs, or the lock is held, after the run's pid was killed"
  out=$(loop release-run prep 1.1.0 2>&1) || fail "the next release-prep did not start once the killed run's processes ended: $out"
  relwait "the next release-prep did not pass" '.state == "passed"'
}
# Bug: a child the run's shell had just forked and at once ended (watch()'s timer, ended as its step ends; it had
# already ended for the run, which waits on it no more) took the TERM before it reset its traps and ran the run's EXIT
# trap: bash printed "wait_for: No record of process <pid>" to the run's stderr, the record of a passed release-prep
# gave that as its reason (release 1.6.0), and the child's reap ended the run's processes. The run here (relrun() on a
# stand-in step) ends 50 children each as it forks them, which lands the TERM in that window nearly every time. It
# runs in a bash of its own, as conveyor.sh does, since the run reaps the tree of its $$. Nothing reaches its output
# or record, a process of the run outlives the children, and the run's end ends that process.
t_relforked() {
  local RUN=$T/$CASE/cards/release/run.json
  setup '[]'
  mkdir -p "${RUN%/*}" || fail "the fixture could not be made"
  local kept='forks() { local i; relstart release-prep "$1"; sleep 300 & echo $! > "$STUB/kept"' # sleep: a process of the run, ended by the run's end
  local ended='  for ((i = 0; i < 50; i++)); do sleep 5 & kill $!; wait $! 2>/dev/null; done' # sleep: children the run ends as it forks them
  printf '%s\n' '. "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(sed "/^shift\$/,\$d" "$SRC/commands/release-prep.sh")" || exit 9' \
    "$kept" "$ended" \
    '  kill -0 "$(cat "$STUB/kept")" 2>/dev/null || touch "$STUB/reaped"; }' \
    'relrun forks 1.1.0; rc=$?; kill -0 "$(cat "$STUB/kept")" 2>/dev/null && touch "$STUB/left"; exit $rc' > "$T/$CASE/forks.sh" || fail "the fixture could not be made"
  SRC=$SRC STUB=$STUB CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$T/$CASE/forks.sh" > "$T/$CASE/run.out" 2>&1 \
    || fail "the stand-in run failed: $(cat "$T/$CASE/run.out")"
  ! grep -F 'wait_for' "$T/$CASE/run.out" || fail "a bash warning reached the run's output: $(cat "$T/$CASE/run.out")"
  jq -e '.state == "passed" and .reasons == []' "$RUN" > /dev/null || fail "the passed run's record has a reason: $(cat "$RUN")"
  [ ! -e "$STUB/reaped" ] || fail "a child the run ended reaped the run's processes"
  # Checked by the run itself as relrun() returns: its watcher, which ends what is left once the run's pid has ended,
  # has not run yet.
  [ ! -e "$STUB/left" ] || { kill "$(cat "$STUB/kept")"; fail "the run's end left a process of the run running"; }
}
# Bug (#335): a run that ended on its own left the suite's process in a group of its own running, holding the lock.
t_relendleft() {
  local O RUN out p
  runsetup "$RELLEFT }"
  out=$(loop release-run prep 1.1.0 2>&1) || fail "release-run did not start the run: $out"
  relwait "the run did not end" '.ended != null'
  p=$(jq .pid "$RUN")
  wait_until "! kill -0 $p 2>/dev/null" || fail "the run's process did not end"
  ! kill -0 "$(cat "$STUB/left")" 2>/dev/null || fail "the suite's process in a group of its own still runs after the run ended"
  out=$(loop release-run prep 1.1.0 2>&1) || fail "the next release-prep did not start once the run ended: $out"
  relwait "the next release-prep did not end" ".pid != $p and .ended != null"
}
# Bug: a card that lands and is pushed while the Board's release-prep runs its suite moves main, and release then runs
# the suite again and releases the new main, with no second press by the owner.
t_relboardmoved() {
  local O RUN out
  runsetup 'git -C "$R" commit -q --allow-empty -m "landed meanwhile" && git -C "$R" push -q origin main'
  out=$(loop release-run 1.1.0 2>&1) || fail "release-run did not start the run: $out"
  relwait "the run did not end" '.step == "release" and .ended != null'
  jq -e --arg o "$O" '.state == "refused" and .moved == true and .sha == $o and any(.reasons[]; test("moved while the suite ran"))' "$RUN" > /dev/null \
    || fail "release did not refuse the moved main, with the moved reason: $(cat "$RUN") $(cat "$T/$CASE/cards/release/run.log")"
  [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && ! grep -q '^release' "$STUB/gh-calls" && [ "$(wc -l < "$STUB/runs")" = 1 ] \
    || fail "the moved main was tested again or released: $(cat "$STUB/gh-calls")"
}
