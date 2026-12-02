#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# test-changed.sh told to end by a Ctrl-C (INT) or a HUP once its engine case files run exits with that signal's
# status, as it does before they start: 130 for INT, 129 for HUP. Bug it catches: the trap of eend() (the end of the
# running case files) ended the run with 143, the TERM status, for INT and HUP too, so a Ctrl-C of
# `bash .conveyor/test-changed.sh` read as a timeout's TERM. The run must also have stopped its case file's runner
# (eend ran), as the default action of the signal gives the same status.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
# The scratch test-changed.sh runs the engine's pylib.testsel (tsel): the scratch checkout holds no pylib/.
export CONVEYOR_TESTSEL_CODE=${HERE%/*}/conveyor
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
# On its end, the test kills the group of a run still going (p, set in sigrun), with its stub, and removes its folder.
T=$(mktemp -d) p=''; trap '[ -z "$p" ] || kill -KILL -- "-$p" 2>/dev/null; rm -rf "$T"' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
unset CONVEYOR_TEST_LOG CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_FILE CONVEYOR_TEST_FILELIST BASH_ENV CONVEYOR_TEST_RERUN CONVEYOR_TEST_SLOT CONVEYOR_TEST_SLOTS CONVEYOR_TEST_POOL CONVEYOR_TEST_CASES
fails=0
no() { echo "not ok - $1"; fails=1; }
# Each run's host file (XDG_CONFIG_HOME, read by share_init in .conveyor/test-share.sh) is the test's own, cfg, with a
# share (testTmpMB) of 1 MB that any space holds; the test's own environment has a machine's host file, host, with a
# share no space holds and a long wait for room (testTmpWaitSec), as .conveyor/test-changed-timeout.test.sh uses. Bug
# it catches: a run that read the machine's host file waited for room in share_take, its case file never started, and
# the read of UP failed with no signal tested.
mkdir -p "$T/cfg/conveyor" "$T/host/conveyor" && echo '{"testTmpMB": 1}' > "$T/cfg/conveyor/host.json" \
  && echo '{"testTmpMB": 9999999, "testTmpWaitSec": 3600}' > "$T/host/conveyor/host.json" || no "the host files"
export XDG_CONFIG_HOME=$T/host

# A scratch repo: the real script, a map of two areas (a: x.sh and a.test.sh's case; c: z.sh and c.test.sh's, which
# the change does not select, so a is not every case file and runs as a case file of its own), and a runner stub that
# tells its pid on the FIFO UP, then waits in a sleep until the run ends it. The change touches x.sh.
R=$T/r; mkdir -p "$R/.conveyor" "$R/conveyor/tests" "$R/conveyor/lib"
cp "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/lint-shell.sh" "$HERE/test-lint.sh" "$HERE/no-browser-tests.sh" "$HERE/no-records-split.sh" "$R/.conveyor/"
cp "$HERE/../conveyor/lib/code.awk" "$R/conveyor/lib/"
printf '%s\n' '{"outside": "conveyor/lib/code.awk"}' '{"area": "a", "file": "conveyor/x.sh"}' '{"area": "a", "test": "a.test.sh"}' \
  '{"area": "c", "file": "conveyor/z.sh"}' '{"area": "c", "test": "c.test.sh"}' > "$R/.conveyor/engine-areas.json"
printf 't_aone() {\n  :\n}\n' > "$R/conveyor/tests/a.test.sh"
printf 't_cone() {\n  :\n}\n' > "$R/conveyor/tests/c.test.sh"
printf '%s\n' 'echo $$ > "$UP"' 'exec sleep 600 # sleep: busy until the run ends it' > "$R/conveyor/conveyor.test.sh" # stub: the runner
echo one > "$R/conveyor/x.sh"; echo one > "$R/conveyor/z.sh"
echo '{"test": {"files": {"conveyor/conveyor.test.sh": {"wholeOnly": true}}}}' > "$R/.conveyor/project.json"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init || no "the scratch repo"
echo two >> "$R/conveyor/x.sh"

# sigrun <signal> <status>: the documented command on a copy of the scratch repo, in a process group of its own
# (set -m, so the test can kill all of it), started with INT and HUP as a terminal gives them (dflt: not ignored, as a
# job in the background of a script has INT and a run under nohup has HUP, which bash cannot trap; as
# conveyor/tests/machineend.test.sh starts its service); once its case file runs (the stub's pid on UP), the signal
# to the run alone; its exit must be <status>.
# Why a real run: the status comes from the trap test-changed.sh sets once its case files start, which only a run
# that gets there sets.
dflt=(python3 -I -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL)
signal.signal(signal.SIGHUP, signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])')
sigrun() {
  local d=$T/$1 pid='' rc w
  cp -a "$R" "$d" && mkfifo "$d/up" || { no "the copy for $1"; return; }
  set -m; ( cd "$d" && UP=$d/up XDG_CONFIG_HOME=$T/cfg exec "${dflt[@]}" bash .conveyor/test-changed.sh ) > "$d.out" 2>&1 & p=$!; set +m
  read -r -t "$(loadlimit 30)" pid <> "$d/up"
  if [ -z "$pid" ]; then kill -KILL -- "-$p" 2>/dev/null; wait "$p"; no "the run for $1 did not start its case file: $(head -c 1000 "$d.out")"; return; fi
  # A run that does not end on the signal is killed with its group (its case file's stub) after the limit, and fails.
  ( sleep "$(loadlimit 30)"; kill -KILL -- "-$p" ) 2>/dev/null & w=$! # sleep: the most time a run may take to end
  kill -"$1" "$p"; wait "$p"; rc=$?
  kill "$w" 2>/dev/null; wait "$w" 2>/dev/null
  [ "$rc" = "$2" ] || no "bash .conveyor/test-changed.sh told $1 as its case file ran (stub pid $pid): its exit was $rc ($2 wanted): $(head -c 1000 "$d.out")"
  # The status alone does not show the trap ran: with INT and HUP at their default, a run with no trap for them ends
  # by the signal with the same 130 or 129. Bug it catches: eend not run, so the case file's runner (the stub) is left
  # running once the run has ended.
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL -- "-$p" 2>/dev/null
    no "bash .conveyor/test-changed.sh told $1 as its case file ran ended ($rc), but its runner stub (pid $pid) still ran: eend did not stop it: $(head -c 1000 "$d.out")"
  fi
}
sigrun INT 130
sigrun HUP 129
[ $fails = 0 ] && echo "ok - test-changed told INT or HUP as its case files run exits 130 or 129" || exit 1
