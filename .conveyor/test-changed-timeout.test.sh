#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# test-changed.sh's one-file mode (`--file <path>`) stopped at the file's own time limit, as a card's Test step runs it
# (conveyor/lib/fileeach.sh fileeach(): `timeout --kill-after=10 <limit>`, which sends TERM to the run and to its whole
# process group). Bug it catches (issue 1607): the group's TERM ends the case file's worker as it reaches the run, so
# the run's `wait "$p"` can take the worker's exit just before the TERM trap (eend()) cuts it short; bash then keeps the
# worker as a running job that is no child of the shell, and the trap's bare `wait` wrote `wait: pid <n> is not a child
# of this shell` again and again until the KILL 10 s later (a card's test log of 886 MB), so the file was read as
# failed, not as timed out, and the case that passed before the limit was lost in that output.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P); ROOT=$(dirname "$HERE")
# The scratch test-changed.sh runs the engine's pylib.testsel (tsel): the scratch checkout holds no pylib/.
export CONVEYOR_TESTSEL_CODE=${HERE%/*}/conveyor
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor; p_ncpu (portable.sh)
# The runs this test starts (wk: the pids of this round's workers) are each in a process group of their own
# (timeout's), so a stop of the test from outside does not reach them, and each run's case is busy on a CPU until the
# run's limit. On its end, failed, passed or told to stop, the test ends each run's whole tree: tree() lists the pids
# under the given ones from one process list (p_procs), stopall() stops them (so none starts more), lists the tree again for any
# started before the stop, and kills them all; a second stop signal while it runs is ignored, as its exit there left
# the runs stopped and not killed. guard() sets the traps that call it, for this shell and for the guard
# case below; gone: the folder to remove at the end (empty: none).
tree() {
  p_procs | awk -v r=" $* " '{ p[NR] = $1; q[NR] = $2 }
    END { do { m = 0; for (i in p) if (index(r, " " q[i] " ") && !index(r, " " p[i] " ")) { r = r p[i] " "; m = 1 } } while (m)
      n = split(r, a, " "); for (i = 1; i <= n; i++) print a[i] }'
}
stopall() {
  local a=()
  [ ${#wk[@]} -gt 0 ] || return 0
  mapfile -t a < <(tree "${wk[@]}"); kill -STOP "${a[@]}" 2>/dev/null
  mapfile -t a < <(tree "${a[@]}"); kill -KILL "${a[@]}" 2>/dev/null; wk=()
}
guard() { trap 'trap "" TERM INT HUP; stopall; [ -z "$gone" ] || rm -rf "$gone"' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP; }
# firstline <fifo> <limit>: line= the first line read from the FIFO within the limit (non-zero: none). The read is a
# job in wk that the shell waits on with `wait`: bash runs a trap only after a foreground command ends, so a stop
# (TERM) that came during `$(timeout ... head ...)` ran no cleanup until the read ended (up to its limit), and a KILL
# in that time left the guard case's run busy on a CPU.
firstline() {
  local rc
  timeout "$2" head -n 1 "$1" > "$1.line" & wk+=("$!")
  wait "$!"; rc=$?; unset 'wk[-1]'
  [ $rc = 0 ] && IFS= read -r line < "$1.line"
}
wk=() T=$(mktemp -d); gone=$T; guard
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
unset CONVEYOR_TEST_LOG CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_FILE CONVEYOR_TEST_FILELIST BASH_ENV CONVEYOR_TEST_RERUN CONVEYOR_TEST_SLOT CONVEYOR_TEST_SLOTS CONVEYOR_TEST_POOL CONVEYOR_TEST_CASES
fails=0
no() { echo "not ok - $1"; fails=1; }

# A scratch repo: the real script, a map of two areas (a: x.sh and a.test.sh's two cases, with a time limit of 8 s;
# c: z.sh and c.test.sh's one, which the change does not select, so a is not every case file), and a runner stub that
# passes aone, then outlives the limit in atwo, busy on a CPU at the lowest priority (below). The change touches x.sh.
# A run starts its case in 1 to 2 s on an idle machine; on a loaded one, 3 s was too short for most runs to get there.
# The stub marks that aone passed (.git/aone, which no git command of the run sees): a run that got no further than its
# start before the limit has no case that passed to keep.
R=$T/r; mkdir -p "$R/.conveyor" "$R/conveyor/tests"
cp "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/lint-shell.sh" "$HERE/test-lint.sh" "$HERE/no-browser-tests.sh" "$HERE/no-records-split.sh" "$R/.conveyor/"
mkdir -p "$R/conveyor/lib" && cp "$HERE/../conveyor/lib/code.awk" "$R/conveyor/lib/"
printf '%s\n' '{"outside": "conveyor/lib/code.awk"}' '{"area": "a", "file": "conveyor/x.sh"}' '{"area": "a", "test": "a.test.sh"}' \
  '{"area": "c", "file": "conveyor/z.sh"}' '{"area": "c", "test": "c.test.sh"}' > "$R/.conveyor/engine-areas.json"
atest() { printf '# timeout: %s\nt_aone() {\n  :\n}\nt_atwo() {\n  :\n}\n' "$1"; } # a.test.sh, with the limit <seconds>
atest 8 > "$R/conveyor/tests/a.test.sh"
printf 't_cone() {\n  :\n}\n' > "$R/conveyor/tests/c.test.sh"
# Only in the guard case (below), the stub opens HOLD (which waits for its reader), then tells its pid on HOLD_UP, and
# holds HOLD open while it is busy.
printf '%s\n' 'echo "ok aone"; : > .git/aone' '[ -z "${HOLD_UP:-}" ] || { exec 3> "$HOLD"; echo $$ > "$HOLD_UP"; }' 'exec nice -n 19 bash -c "while :; do :; done"' > "$R/conveyor/conveyor.test.sh"
echo one > "$R/conveyor/x.sh"; echo one > "$R/conveyor/z.sh"
echo '{"test": {"files": {"conveyor/conveyor.test.sh": {"wholeOnly": true}}}}' > "$R/.conveyor/project.json"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init
echo two >> "$R/conveyor/x.sh"
# The checks, run once for the tree as the loop's Test step runs them before its one-file runs (test.checkCommand:
# conveyor/lib/donewhen.sh treecheck()) and kept for each run as checks/<commit>-<tree> of its log folder (checkskept()):
# twelve runs of them side by side took past a 3 s limit before a case ran, so the runs reuse this one.
(cd "$R" && bash .conveyor/test-changed.sh --checks > "$T/checks.out" 2>&1); echo $? > "$T/checks.rc"
key=$(git -C "$R" rev-parse HEAD)-$(. "$ROOT/conveyor/lib/donewhen.sh" && treeof "$R") || no "the tree key of the scratch repo"

# The engine's own run of the file: fileeach() with the pack's fileCommand and the time limits as testrun.sh reads them,
# so the limit is the file's 8 s (times the load factor) and the KILL comes 10 s after it.
# Why many real runs, not one: the bug needs the TERM to reach the run just after its `wait` took the worker's exit,
# within microseconds, and nothing outside bash can force that order. A worker that is asleep at the TERM wakes as late
# as the run does (about one run in twenty hits it); with the stand-in case busy on a CPU, the worker ends first in 6
# to 9 runs of 24 with a bare `wait` in eend(). One round of 24 then missed it about one time in 150, and the test passed
# with the bug. So the runs go in rounds of N side by side, each run on a copy of the scratch repo, until NEED of them
# got to their case (.git/aone) before the limit: at one run in five, all 60 miss it about one time in 650,000. A test
# with fewer in MAXR rounds (120 runs, rounded up to whole rounds of N) fails, as its runs could not show the bug. The busy case's low priority
# keeps the other runs' starts within the limit.
# N (workers()) is 8 at most, and no more than the CPUs the test may run on (nproc: a test its slot pins to one core
# counts one; p_ncpu where nproc is missing), but 2 at least, so the NEED runs fit in the test's time (the owner's
# choice): 24 busy runs at once beside a loaded host's other work took past the 8 s limit before their case, or past
# the 10 s KILL at the TERM, and the test failed with no bug.
# Under a tracer (the engine's input trace, strace -f -e trace=%file, follows each process of the test), every file
# open stops for the one tracer: at the TERM each run's eend() pkill reads /proc whole, thousands of opens, and many of
# them at once queued past the 10 s KILL, so the runs "did not end on its TERM". Traced, the runs go 2 side by side.
# Each output is cut at 20 MB (ulimit -f): a run that writes the error again and again ends there.
# runone <k> [<limit>]: one run in the background on the copy k of the scratch repo, its pid added to wk. With
# <limit>, the copy's a.test.sh has that limit, and the kept checks go under the copy's own tree key.
runone() {
  local kk=$key
  cp -a "$R" "$T/r$1" && mkdir -p "$T/log$1/checks" && echo conveyor/tests/a.test.sh > "$T/list$1" || return 1
  if [ -n "${2:-}" ]; then
    atest "$2" > "$T/r$1/conveyor/tests/a.test.sh" \
      && kk=$(git -C "$T/r$1" rev-parse HEAD)-$(. "$ROOT/conveyor/lib/donewhen.sh" && treeof "$T/r$1") || return 1
  fi
  cp "$T/checks.out" "$T/log$1/checks/$kk.out" && cp "$T/checks.rc" "$T/log$1/checks/$kk.rc" || return 1
  # fileeach() ends with exit: its own subshell.
  ( ( cd "$T/r$1" && . "$ROOT/conveyor/lib/fileeach.sh" && eval "$(grep -E '^(FILELIMIT|LOADSCALE)=' "$ROOT/conveyor/lib/testrun.sh")" \
      && export CONVEYOR_TEST_LOG=$T/log$1 CONVEYOR_TEST_FILELIST=$T/list$1 && ulimit -f 20480 \
      && fileeach one "bash .conveyor/test-changed.sh --file" "$FILELIMIT" "$LOADSCALE" "$T/log$1/files" conveyor/tests/a.test.sh )
    echo $? > "$T/rc$1" ) > "$T/out$1" 2>&1 &
  wk+=("$!")
}
# workers <cpus> <traced: 1 or 0>: N, the runs that go side by side; a <cpus> that is no whole number fails.
workers() {
  [[ $1 =~ ^[0-9]+$ ]] && [[ $2 =~ ^[01]$ ]] || return 1
  local n=$((10#$1))
  [ $n -le 8 ] || n=8
  [ $n -ge 2 ] || n=2
  [ "$2" = 0 ] || n=2
  echo $n
}
# Bug it catches: a floor of 4 raised the one CPU of a test its slot pins to one core to 4 busy runs on that core,
# the same 4 as a traced run, and a 3-CPU host to 4; a traced run on a host of more CPUs went 4 side by side.
for w in 1:0:2 1:1:2 2:1:2 3:0:3 3:1:2 4:0:4 4:1:2 16:0:8 16:1:2 08:0:8; do
  IFS=: read -r wc wt ww <<<"$w"; got=$(workers "$wc" "$wt")
  [ "$got" = "$ww" ] || no "workers $wc $wt (CPUs $wc, traced $wt) gave '$got', $ww wanted"
done
for w in '' x 2x -1; do workers "$w" 0 >/dev/null && no "workers '$w' 0 (CPUs '$w', no whole number) did not fail"; done
NEED=60 began=0 round=0 tr=0
[ "$(awk '/^TracerPid:/ { print $2 }' /proc/self/status 2>/dev/null)" -gt 0 ] 2>/dev/null && tr=1
c=$(nproc 2>/dev/null || p_ncpu); N=$(workers "$c" $tr) || { no "the CPU count of the test was '$c', no whole number"; N=2; }
MAXR=$(((120 + N - 1) / N))
while [ "$began" -lt $NEED ] && [ $round -lt $MAXR ] && [ $fails = 0 ]; do
  ks=$(seq $((round * N + 1)) $((round * N + N))); round=$((round + 1))
  for k in $ks; do runone "$k" || { no "the copy $k of the scratch repo"; break; }; done
  wait; wk=()
  for k in $ks; do
    o=$T/out$k l=$T/log$k; rc=$(cat "$T/rc$k" 2>/dev/null)
    grep -q 'their result is kept' "$o" || no "the one-file run $k ran the checks again, not the kept ones of its tree $key: $(head -c 1000 "$o")"
    # A run ended at the KILL exits 137 (timeout's), which fileeach() logs as `-- FAIL`: the timeout line, and the run's
    # exit 124, say it ended on its TERM, within the kill time.
    grep -qxF -- '-- timeout conveyor/tests/a.test.sh' "$l/files" && [ "$rc" = 124 ] \
      || no "the one-file run $k past its time limit did not end on its TERM: exit $rc: $(head -c 1000 "$l/files"): $(head -c 1000 "$o")"
    n=$(grep -c 'not a child' "$o")
    [ "$n" = 0 ] || no "the one-file run $k past its time limit wrote $n 'not a child' lines: $(grep -m 3 'not a child' "$o")"
    [ -e "$T/r$k/.git/aone" ] || continue
    began=$((began + 1))
    grep -qxF '== conveyor/tests/a.test.sh (cases: aone atwo)' "$o" && grep -qxF 'ok aone' "$o" \
      && grep -qxF '== conveyor/tests/a.test.sh' "$l/test-changed.log" && ! grep -q '^-- ' "$l/test-changed.log" \
      || no "the one-file run $k past its time limit lost the case that passed before it: $(head -c 1000 "$o"): $(head -c 1000 "$l/test-changed.log")"
  done
done
# Too few runs at their case at the TERM could all have missed the race: a pass would then show nothing of the bug.
[ $fails = 1 ] || [ "$began" -ge $NEED ] || no "only $began of $((round * N)) one-file runs got to their case (.git/aone) within the 8 s limit, in $round rounds; $NEED are needed: $(head -c 1000 "$T/out1")"

# The guard: a test stopped from outside (its own timeout's TERM) as a run's case is busy ends that run at once, not
# at the run's limit. Bug it catches: with no trap but the folder's removal, the busy case of each run outlived the test
# until its run's limit, on a CPU of a host the test had already left. The guard's shell is a subshell with the same
# traps; the stub holds the FIFO HOLD open while busy, so its end is the read's end of file, with no poll.
# The guard's run has a limit of 600 s, far past the waits here (up, at most 180 s), so only the guard's stop can end
# its case in time: with the 8 s limit, the run's own timeout ended the case within the wait on a loaded host, and the
# check passed with no guard. The read of HOLD is a process under its own timeout (up), started before the stub opens
# HOLD, so a run that ends before its case leaves no open of this shell's own waiting on it. This shell's own stop
# (TERM) ends the guard case's tree too: wk names the guard's shell and the read, and the case once it told its pid.
# guardrun <case>: starts the guard case's run <case> (HOLD_UP and HOLD: the FIFOs $T/up<case> and $T/hold<case>, made
# before) and its read of HOLD, adds both to wk, and waits (firstline) for the case's pid, as line.
guardrun() {
  timeout "$up" cat "$T/hold$1" > /dev/null & hp=$!
  ( gone='' wk=(); guard; export HOLD_UP=$T/up$1 HOLD=$T/hold$1; runone "$1" 600 && wait ) & gp=$!
  wk+=("$gp" "$hp")
  firstline "$T/up$1" "$up"
}
mkfifo "$T/upw" "$T/holdw" "$T/upg" "$T/holdg"
up=$(loadlimit 60) end=$(loadlimit 4)
# A stop (TERM) of the test shell alone as guardrun waits for its run's case (as test-share.sh sends it when the run
# waits for temp space in share_take) ends the shell within end s, with its read and its run. Bug it catches: with the
# read in `$(...)`, bash ran the trap only when the read ended, at its limit (up), and a KILL in that time left the run
# busy for its 600 s. The shell here is a subshell with the guard's traps that runs guardrun w, its run's host file
# (XDG_CONFIG_HOME) with a share (testTmpMB) no space holds and a wait for room (testTmpWaitSec) past up, so the run
# waits in share_take and never tells a pid: with a run that told one, the read in `$(...)` ended within end s too, and
# the check passed with the bug. The write end of upw opens only once the read has the FIFO open, so the TERM comes as
# the shell waits on it. After the shell's end, a write to upw fails (EPIPE) when no read is left, and no process of
# the shell's tree at the TERM is left but a zombie (its parent killed, not yet reaped).
mkdir -p "$T/cfg/conveyor" && echo '{"testTmpMB": 9999999, "testTmpWaitSec": 3600}' > "$T/cfg/conveyor/host.json" \
  || no "the guardrun check's host file"
( gone='' wk=(); guard; export XDG_CONFIG_HOME=$T/cfg; guardrun w ) & sp=$!
wk=("$sp"); exec 9> "$T/upw"; mapfile -t was < <(tree "$sp")
kill -TERM "$sp"; at=$SECONDS; wait "$sp"; src=$? took=$((SECONDS - at))
if (trap '' PIPE; echo x >&9) 2>/dev/null; then left=1; else left=0; fi
exec 9>&-; wk=()
alive=$(p_procs | awk -v r=" ${was[*]} " 'index(r, " " $1 " ") && !/<defunct>/')
[ "$src" = 143 ] && [ "$took" -le "$end" ] && [ $left = 0 ] && [ -z "$alive" ] \
  || no "a stop (TERM) of the test shell as guardrun w waited for its case on $T/upw: its exit was $src (143 wanted), it ended $took s after it ($end s at most), its read was left: $left (0 wanted), and these of its processes were left: ${alive:-none}: $(head -c 1000 "$T/outw" 2>/dev/null)"
if guardrun g; then
  pid=$line; wk+=("$pid"); kill -TERM "$gp"; wait "$gp"; grc=$?; at=$SECONDS
  wait "$hp"; hrc=$?; took=$((SECONDS - at))
  [ "$grc" = 143 ] && [ "$hrc" = 0 ] && [ "$took" -le "$end" ] && wk=() \
    || no "a stop (TERM) of the test as its run's case $pid was busy: the test's exit was $grc (143 wanted), and the case ran $took s after it ($end s at most; read exit $hrc, 0 wanted): $(head -c 1000 "$T/outg")"
else
  kill -TERM "$gp" 2>/dev/null; wait "$gp"; no "the guard case's run did not get to its case in $up s: $(head -c 1000 "$T/outg")"
fi

[ $fails = 0 ] && echo "ok - test-changed's one-file run past its time limit ends on its TERM" || exit 1
