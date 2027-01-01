#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's full test suite (the pack's test.full, .conveyor/project.json): every test file git lists but the
# engine's runner (below), each run whole, in the checkout it is started in. release-prep, release and
# the Board's full test suite run it. Exit 1 if any file fails; each file's output begins with a line `== <file>`, and
# its result is a line `-- ok <file>` or `-- FAIL <file>`, or `-- notrun <file>` for a file not started for want of room
# in the temp space or unfinished when the engine batch filled its share. The run exits 1 in either case.
# With the engine's test log folder (CONVEYOR_TEST_LOG), a file whose runner named none of its cases as ended there
# (cases/ok, cases/failed) is named there itself, its path's slashes as colons, so a whole-suite run's progress (on the
# Board and in Pulse) counts it and its failure.
# Its first line, `TESTRUN cases=<n>`, is the whole run's total of those names, for that progress's total (fulltest.sh
# suiteprog()): the engine's cases of the case files it runs and one for every other file. It does not run the engine's
# runner, conveyor/conveyor.test.sh, which runs every case of the case files under conveyor/tests/ again: each engine
# case runs once, in its case file (a run of failed cases alone, below, still runs the runner on those cases). Its
# files' own `TESTRUN cases=` lines are left out of its output, as the total names them already.
# Its second line, `TESTRUN files=<n>`, is the number of files it runs, the total of the progress's files (suiteprog()
# reads that line and the `-- ok|FAIL <file>` lines). Its files' own lines of these forms are left out of its output.
# Before each file's `-- ok|FAIL` line it prints the file's `TESTRUN sec<TAB><file><TAB><clock s><TAB><CPU s>` (an
# engine case file's as the engine's runner times it, its slot's Zygote's CPU included: runone, runpfr; else as
# conveyor/tools/testtime.sh does), which the engine keeps for the Board's Tests page (testlist.sh suiterec()); a file's
# own `TESTRUN sec` lines, of the files it starts, are left out, so each line is of a file this suite ran.
# The engine's case files it runs (conveyor/tests/<name>.test.sh, the names the engine's runner takes) run in one
# process, `conveyor/conveyor.test.sh --per-file-report <file>...` (runpfr, below), at the place of the first of them
# in its order, not one process a file: their cases run in one pool, and the runner prints each file's `== <file>`, its
# output, its `TESTRUN sec` line and its `-- ok|FAIL <file>` line as that file's last case ends (in parallel mode,
# where the run is a worker's, the suite prints them all once the worker ends: reap). Under the test cache's per-file
# contract (CONVEYOR_DEPS_DIR, below) and in a run that gives way (CONVEYOR_TEST_YIELD, below) each runs in a process
# of its own, as any other file does.
# A file named a case when a name was added, or written again (a case file runs cases the runner named already).
# With CONVEYOR_SUITE_FILES, a file of paths one a line (release-prep's run that reuses the passes of an earlier run,
# conveyor/commands/release-prep.sh), it runs only the test files of its list that git lists: a path in it that is no
# test file of the checkout is left out, and so is conveyor/conveyor.test.sh. Its case total then counts the engine's
# cases of the case files it runs.
# CONVEYOR_SUITE_MODE (release-prep's --serial or --parallel, conveyor/commands/release-prep.sh) is serial, one file
# at a time (the engine's case files, one run of the engine's runner, count as one: their cases run at once), when unset; parallel runs several at once through the machine's test slots (conveyor/lib/slots.sh, the
# library CONVEYOR_TEST_SLOTS names, else the checkout's), below. It is this run's: a test file that runs a suite of
# its own runs it in its default mode.
# CONVEYOR_SUITE_AT_ONCE (release-prep's: the control record's suiteAtOnce) is the most files parallel mode runs at
# once, 2 when unset, and at most the pool's slots. Serial mode runs one at a time whatever it is.
# In parallel mode it starts its files longest first, by CONVEYOR_SUITE_RECORD (suiteruns.jsonl, suiterec() of
# conveyor/lib/testlist.sh). Use each file's last five passes in whole full or release runs that did not yield:
# their median from three samples on, else the newest time. Files with no time start before every timed file;
# ties keep the suite's order, and so does every file when the record cannot be read. Serial mode keeps the suite's order.
# List mode (the pack's test.command is this script): with CONVEYOR_TEST_LIST set, it runs no test. It writes to that
# file the test files the change (the files git shows against HEAD, and new files) selects, one a line, and exits 0:
# release-prep's run that reuses an earlier run's passes (suitereuse(), conveyor/lib/fulltest.sh) reruns those with
# the files that failed or changed. The project keeps no test map, so only a change of test files alone selects some
# files: those it changes. A change to any other file writes no list, and the whole suite runs.
if [ -n "${CONVEYOR_TEST_LIST:-}" ]; then
  mapfile -t ch < <({ git diff --name-only --no-renames HEAD && git ls-files --others --exclude-standard; } | sort -u) || exit 1
  for f in "${ch[@]}"; do
    case $f in
      *.test.sh | *.test.mjs | *.test.py) ;;
      *.py)
        if ! declare -F share_pyunit >/dev/null; then
          # shellcheck source=.conveyor/test-share.sh
          . "${BASH_SOURCE[0]%/*}/test-share.sh" || { echo "test-full: ${BASH_SOURCE[0]%/*}/test-share.sh could not be read; nothing run" >&2; exit 2; }
        fi
        share_pyunit "$f" || exit 0 ;;
      *) exit 0 ;;
    esac
  done
  printf '%s\n' "${ch[@]}" | grep . > "$CONVEYOR_TEST_LIST"
  exit 0
fi
MODE=${CONVEYOR_SUITE_MODE:-serial}; unset CONVEYOR_SUITE_MODE
RECORD=${CONVEYOR_SUITE_RECORD:-}; unset CONVEYOR_SUITE_RECORD
case $MODE in serial | parallel) ;; *) echo "test-full: CONVEYOR_SUITE_MODE is '$MODE', not serial or parallel; nothing run" >&2; exit 2 ;; esac
AT=${CONVEYOR_SUITE_AT_ONCE:-2}; unset CONVEYOR_SUITE_AT_ONCE
[[ $AT =~ ^[1-9][0-9]{0,5}$ ]] || { echo "test-full: CONVEYOR_SUITE_AT_ONCE is '$AT', not a whole number from 1; nothing run" >&2; exit 2; }
# CONVEYOR_SUITE_PROGRESS, a file (the GitHub Actions step's, conveyor/lib/conveyor-suite.yml), turns on the run's
# watcher (suite_watch, below): each CONVEYOR_SUITE_PROGRESS_SEC seconds (60 when unset) it adds to that file the count
# of files that ended and the files that run. When no file ended for CONVEYOR_SUITE_STALL_SEC seconds (600 when unset)
# and none that runs has a longer limit of its own still to reach, it writes why, and the run's processes, there and to
# the run's output, and stops the run. Unset: no watcher.
PROGRESS=${CONVEYOR_SUITE_PROGRESS:-} EVERY=${CONVEYOR_SUITE_PROGRESS_SEC:-60} STALL=${CONVEYOR_SUITE_STALL_SEC:-600}
unset CONVEYOR_SUITE_PROGRESS CONVEYOR_SUITE_PROGRESS_SEC CONVEYOR_SUITE_STALL_SEC
if [ -n "$PROGRESS" ]; then
  [[ $EVERY =~ ^[1-9][0-9]{0,5}$ ]] || { echo "test-full: CONVEYOR_SUITE_PROGRESS_SEC is '$EVERY', not a whole number from 1; nothing run" >&2; exit 2; }
  [[ $STALL =~ ^[1-9][0-9]{0,5}$ ]] || { echo "test-full: CONVEYOR_SUITE_STALL_SEC is '$STALL', not a whole number from 1; nothing run" >&2; exit 2; }
  : >> "$PROGRESS" || { echo "test-full: CONVEYOR_SUITE_PROGRESS '$PROGRESS' cannot be written; nothing run" >&2; exit 2; }
fi
# CONVEYOR_SUITE_POOL, a command that starts one persistent test worker (the protocol of the pack's test.poolCommand,
# docs/configuration.md), runs the files whose paths match the shell pattern CONVEYOR_SUITE_POOLFILES through such
# workers (fileeach(), conveyor/lib/fileeach.sh), before the other files: one worker in serial mode, in parallel mode
# one on each slot it takes, at most CONVEYOR_SUITE_AT_ONCE. Each prints as a file run alone does (poolrun, below).
# A run of failed files alone (CONVEYOR_TEST_RERUN, below) runs each file alone, a node file's failed cases by
# `node --test --test-name-pattern`. Set empty: every file runs alone. Unset: the Board's test files
# (.claude/scripts/__tests__/*.test.mjs) run through one persistent Board pool (BOARD),
# .claude/scripts/__tests__/run-board-pool.mjs: one process in either mode, held to no slot, as its own threads run
# the cases of each file side by side. In parallel mode it gets CONVEYOR_WORKER_THREADS set to the smaller of AT and
# the cores cards may use (SLOT_CPUS), and runs on those cores with taskset where taskset is present (replacing any
# inherited value, such as slot_mine()'s 1); when taskset is present and those cores cannot be read, the suite prints
# one line and the pool keeps its inherited values. Under the per-file contract (CONVEYOR_DEPS_DIR) and in a run that gives way
# (CONVEYOR_TEST_YIELD), both below, there is no pool, and each of those files runs alone.
BOARD=''
if [ -n "${CONVEYOR_SUITE_POOL+set}" ]; then POOL=$CONVEYOR_SUITE_POOL PMATCH=${CONVEYOR_SUITE_POOLFILES:-}
else POOL='node .claude/scripts/__tests__/run-board-pool.mjs' PMATCH='.claude/scripts/__tests__/*.test.mjs' BOARD=1; fi
unset CONVEYOR_SUITE_POOL CONVEYOR_SUITE_POOLFILES
[ -z "$POOL" ] || [ -n "$PMATCH" ] || { echo "test-full: CONVEYOR_SUITE_POOL is set and CONVEYOR_SUITE_POOLFILES is not, so no file is named for the pool; nothing run" >&2; exit 2; }
# The per-file contract of the full suite's test cache (the pack's test.fullPerFile; conveyor/lib/fullcache.sh
# fullcached()): CONVEYOR_SUITE_CACHED, a file of paths one a line, names the files the cache keeps as passed, which
# do not run. With CONVEYOR_DEPS_DIR (a folder) and CONVEYOR_DEPS_LIB (the read-manifest tracer), each file runs in a
# process of its own under the tracer (runone), its read manifest CONVEYOR_DEPS_DIR/<its path, each / as :>: the
# engine's case files are not run together by one runner (batch), and the pool's files each run alone (no POOL), as
# one process that ran two files would mix their reads. A list that is not a file, or the two not set together, runs
# nothing (exit 2).
CACHED=${CONVEYOR_SUITE_CACHED:-} DEPSDIR=${CONVEYOR_DEPS_DIR:-} DEPSLIB=${CONVEYOR_DEPS_LIB:-}
unset CONVEYOR_SUITE_CACHED CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB
[ -z "$CACHED" ] || [ -f "$CACHED" ] || { echo "test-full: CONVEYOR_SUITE_CACHED is '$CACHED', not a file; nothing run" >&2; exit 2; }
[ -z "$DEPSDIR$DEPSLIB" ] || { [ -d "$DEPSDIR" ] && [ -f "$DEPSLIB" ]; } \
  || { echo "test-full: CONVEYOR_DEPS_DIR ('$DEPSDIR') must be a folder and CONVEYOR_DEPS_LIB ('$DEPSLIB') a file, set together; nothing run" >&2; exit 2; }
[ -z "$DEPSDIR" ] || POOL=''
# CONVEYOR_TEST_YIELD, a file (the Board's full run: fullrun() in conveyor/lib/fulltest.sh), makes the run give way to
# the cards: before it starts a file (giveway, below), it waits while a test run of the machine asks for a slot and has
# none yet, not one of its own runs (conveyor/lib/slots.sh slot_askwaits); the files that run go on. As it waits it adds
# lines to that file, the whole seconds it waited. Unset (a release's run, and a test file's own suite), it never waits.
# A run that gives way runs each file alone, as under the per-file contract: the engine's case files are not run
# together by one runner (batch) and the pool's files not through the pool (no POOL), as each of those starts its
# files itself, with no check before each.
YIELD=${CONVEYOR_TEST_YIELD:-}; unset CONVEYOR_TEST_YIELD
[ -z "$YIELD" ] || POOL=''
# The host file's testTmpMB (docs/setup.md) is each test file's share, in MB, of the space its temp files go in (the
# file system of TMPDIR, else /tmp), 2048 when unset. The engine batch gets one share per worker (planfile).
# With a TMPDIR under $HOME the run's scratch folder is under /tmp: an engine case file makes its cases' folder under
# /tmp then, not in a TMPDIR under $HOME (conveyor/tests/lib.sh), and nothing removed that folder when the file's run
# was killed. In a TMPDIR that is under /tmp it makes the folder there, and share_run removes it with the TMPDIR.
# shellcheck source=.conveyor/test-share.sh
. "${BASH_SOURCE[0]%/*}/test-share.sh" || { echo "test-full: ${BASH_SOURCE[0]%/*}/test-share.sh could not be read; nothing run" >&2; exit 2; }
# shellcheck source=conveyor/lib/portable.sh
. "${BASH_SOURCE[0]%/*}/../conveyor/lib/portable.sh" || { echo "test-full: ${BASH_SOURCE[0]%/*}/../conveyor/lib/portable.sh could not be read; nothing run" >&2; exit 2; }
LIVEAWK=(); read -r -a LIVEAWK < <(p_liveawk) && [ "${#LIVEAWK[@]}" -gt 0 ] \
  || { echo "test-full: p_liveawk could not choose an awk command; nothing run" >&2; exit 2; }
rc=0
tmp=$(mktemp -d "$(share_tmpbase)/tmp.XXXXXXXXXX") || exit 1
share_init "$tmp" > "$tmp/share.why" || { echo "test-full: $(cat "$tmp/share.why"); nothing run" >&2; rm -rf "$tmp"; exit 2; }
# A run stopped before its files end (the test step's timeout, testTimeout: testlist.sh testclock(), stops the whole
# process group) still names in the run's log the cases that ended in each file run in parallel that is still running
# (casecopy, below): its own log folder is gone with $tmp. timeout sends its TERM twice (to the suite, then to its
# process group): the first is caught and the next ignored, so a second one does not stop the copy, nor the copy's own
# commands. Each such file's output is printed too, once it has ended: the TERM its process group gets makes a file
# that traps it name its cases not yet passed, and that output was in a
# file of $tmp that the stop removed unread. A file that never ends on the TERM is ended by timeout's KILL.
stopped=''
trap 'trap "" TERM; stopped=1; exit 143' TERM
# u+w: a file's temp folder may hold read-only folders (an install), which rm cannot empty.
# The watcher is ended last: while the files are waited for here, it still kills the ones that outlive their TERM. A
# process of the run it stopped (watch.pids) that nothing waited for, as a pool worker, is killed here.
pathdir='' watchpid=''
trap 'for p in "${!job[@]}"; do [ -z "$stopped" ] || wait "$p"; cat "$tmp/${job[$p]}.out" 2>/dev/null; [ ! -d "$LOG" ] || casecopy "$tmp/${job[$p]}.log" "$LOG"; done; [ -z "$watchpid" ] || kill "$watchpid" 2>/dev/null; [ ! -s "$tmp/watch.pids" ] || kill -KILL $(< "$tmp/watch.pids") 2>/dev/null; chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"; [ -z "$pathdir" ] || rm -rf "$pathdir"' EXIT
# Keep PATH misses of each traced file and its children out of the manifest, as in the card runner.
if [ -n "$DEPSDIR" ]; then
  # shellcheck source=conveyor/lib/fileeach.sh
  . "${BASH_SOURCE[0]%/*}/../conveyor/lib/fileeach.sh" && pathdir=$(mktemp -d /tmp/conveyor-path.XXXXXXXX) && tracepath=$(fe_tracepath "$pathdir" "$PATH") \
    || { echo "test-full: cannot prepare PATH for traced files; nothing run" >&2; exit 2; }
fi
LOG=${CONVEYOR_TEST_LOG:-} # the run's test log folder; a file run in parallel names its cases in a folder of its own first (runone)
# The run's own log in that folder, test-full.log: its `TESTRUN cases=|files=` lines and each file's `== <file>` and
# `-- ok|FAIL <file>` lines, in the order the output prints the files (each file's output begins with its `== <file>`
# line). The engine reads which file each failed case is of from it (testrun.sh testfails()), so a run of the failed
# cases alone (fullalone()) names each under its own file: with no such log, every case is under the suite's command,
# and its run alone runs the suite whole (below). No test's own output can pass for these lines. It is written in $tmp
# and put in that folder only when every file has ended (ended): a run stopped before then (a timeout) has none, so
# its failure is the suite's, and its run alone runs the suite whole, never only the file it was in.
RUNLOG=$tmp/test-full.log
runlog() { printf '%s\n' "$@" >> "$RUNLOG"; }
ended() { [ ! -d "$LOG" ] || cp "$RUNLOG" "$LOG/test-full.log" || rc=1; exit $rc; }
marks() { find "$LOG/cases/ok" "$LOG/cases/failed" -maxdepth 1 -type f "$@" 2>/dev/null | wc -l; }
mapfile -t files < <(
  while IFS= read -r p; do
    case $p in *.test.sh | *.test.mjs | *.test.py) printf '%s\n' "$p" ;; *) ! share_pyunit "$p" || printf '%s\n' "$p" ;; esac
  done < <(git ls-files '*.test.sh' '*.test.mjs' '*.test.py' conveyor/pylib/tests conveyor/pylib/foreman/tests)
)
if [ -n "${CONVEYOR_SUITE_FILES:-}" ]; then
  mapfile -t files < <(printf '%s\n' "${files[@]}" | grep -xFf <(grep . "$CONVEYOR_SUITE_FILES" 2>/dev/null || echo /))
fi
unset CONVEYOR_SUITE_FILES # the list is this run's: a test file that runs a suite of its own runs it whole
[ -z "$CACHED" ] || mapfile -t files < <(printf '%s\n' "${files[@]}" | grep -vxFf "$CACHED")
# The engine's run of one failed case alone (conveyor/lib/fulltest.sh fullalone()) names it in the CONVEYOR_TEST_RERUN
# list as `fail<TAB><file>[<TAB><case>]`: it runs only the files of its `fail` lines, so a run alone is not the whole
# suite again. Of the engine's runner (a case of it or of an engine case file, which the runner runs), of a node test
# file and of a Python test file, only those cases alone; another shell test file has no case filter and runs whole, and
# so does any file whose `fail` line names no case (a file that timed out has no failed case to name). A
# list with no `fail` line (files kept off as passed before) is not read: the suite runs whole. Nor is a list with a
# `fail` line that names no test file of the run (a run with no per-file logs names its failure by the command, as
# testrun.sh testfails() does): selecting by it would run nothing and pass, so the suite runs whole.
RERUN=${CONVEYOR_TEST_RERUN:-}; unset CONVEYOR_TEST_RERUN
again=()
if [ -s "$RERUN" ] && grep -q $'^fail\t' "$RERUN" \
  && ! awk -F'\t' '$1 == "fail" { print $2 }' "$RERUN" | grep -vxFf <(printf '%s\n' "${files[@]}") | grep -q .; then
  mapfile -t again < <(awk -F'\t' '$1 == "fail" && $3 != "" && ($2 == "conveyor/conveyor.test.sh" || $2 ~ /^conveyor\/tests\/[^\/]+[.]test[.]sh$/) { print $3 }' "$RERUN" | sort -u)
  # A `fail` line naming the runner with no case runs it whole.
  ! grep -qxF $'fail\tconveyor/conveyor.test.sh' "$RERUN" || again=()
  mapfile -t files < <(printf '%s\n' "${files[@]}" | grep -xFf <({ awk -F'\t' '$1 == "fail" && !($3 != "" && $2 ~ /^conveyor\/tests\//) { print $2 }' "$RERUN"
    [ ${#again[@]} = 0 ] || echo conveyor/conveyor.test.sh; } | grep .))
  POOL='' # each failed file runs alone, with its case filter
else
  RERUN=''
  mapfile -t files < <(printf '%s\n' "${files[@]}" | grep -vxF -e conveyor/conveyor.test.sh -e '') # '': no file
fi
engine=0 other=0 cf=()
for t in "${files[@]}"; do case $t in conveyor/conveyor.test.sh) engine=1 ;; conveyor/tests/*.test.sh) cf+=("$t") ;; *) other=$((other + 1)) ;; esac; done
[ $engine = 0 ] || cf=(conveyor/tests/*.test.sh)
engine=0; [ ${#cf[@]} = 0 ] || engine=$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "${cf[@]}" | sort -u | wc -l)
[ ${#again[@]} = 0 ] || engine=${#again[@]}
# The cases of a node test file's `fail` lines, each matched whole by name (as the test step's runner does).
nodecases() { # <node test file>
  local k f c
  [ -s "$RERUN" ] || return 0
  while IFS=$'\t' read -r k f c; do
    [ "$k" = fail ] && [ "$f" = "$1" ] && [ -n "$c" ] || continue
    echo "--test-name-pattern=$(casepat "$c")"
  done < "$RERUN"
}
# The cases of a Python test file's `fail` lines (as .conveyor/test-file.sh passes them to unittest -k); none when a
# `fail` line names the file with no case, so the file runs whole.
pycases() { # <python test file>
  local k f c cs=()
  [ -s "$RERUN" ] || return 0
  while IFS=$'\t' read -r k f c; do
    [ "$k" = fail ] && [ "$f" = "$1" ] || continue
    [ -n "$c" ] || return 0
    cs+=("$c")
  done < "$RERUN"
  for c in "${cs[@]}"; do printf '%s\n' -k "*.${c//::/.}"; done
}
echo "TESTRUN cases=$((engine + other))"
echo "TESTRUN files=${#files[@]}"
runlog "TESTRUN cases=$((engine + other))" "TESTRUN files=${#files[@]}"
# The Board pool's runAlone starts node in a child process, so give it the same reporters as runone.
nodereport() {
  [[ ${NODE_OPTIONS:-} == *node-test.mjs* ]] && return
  [[ ${NODE_OPTIONS:-} == *--test-reporter=* ]] || NODE_OPTIONS+=" --test-reporter=spec --test-reporter-destination=stdout"
  export NODE_OPTIONS="$NODE_OPTIONS --test-reporter=\"$PWD/conveyor/tools/reporters/node-test.mjs\" --test-reporter-destination=stdout"
}
# One test file run: its output, then its `TESTRUN sec` and `-- ok|FAIL` lines; exit 1 when it failed. <n> names its
# scratch files in $tmp. Its TMPDIR is a folder of its own there, removed when it ends (share_run); a run stopped first
# (its timeout) removes it with $tmp. It does not start while share_noroom says why (the reason is its output) and no
# file of another run holds a share there (share_others): while one does, share_run waits for room (share_take). A
# file whose temp folder reaches its share fails with the reason. With OUTKB (parallel mode, below) its output, which
# goes to a file in $tmp, is cut at OUTKB KB (ulimit -f), and a file whose output reached it fails with the reason.
OUTKB=
# Why a file, or the pool's files (poolrun), cannot start, printed: the space has no room for its share (share_noroom)
# and no file of another run holds a share there, for share_run to wait for. Fails when it can start.
nostart() { share_noroom "$tmp" 0 && [ "$(share_others "$tmp")" = 0 ]; }
# notstarted <folder> <exit>: whether share_run, with temp folder <folder> and exit <exit>, did not start its command:
# the exit SHARE_NOSTART, or its <folder>.noroom note (could not take its share). Such a file, as one
# nostart refuses, is printed `-- notrun <file>`, not `-- FAIL <file>`: a problem of the host, not a failed test, so
# it is no red file of main and gets no fix card; the run still exits 1, so it does not pass. Bug: it was printed
# failed, and a whole-suite run counted it as a red file.
notstarted() { [ "$2" = "$SHARE_NOSTART" ] || [ -s "$1.noroom" ]; }
# SIGREP: node:test reporter written once per rerun so parallel workers share it without racing. It records the signal
# name from a file wrapper's test:complete event, which Node still emits when a subtest failed first (unlike the
# file-level test:fail event and TAP record, which FileTest suppresses while still exiting 1 instead of > 128).
# SIGREP_URL is a file:// URL so Node does not treat '#' in TMPDIR or the checkout path as a URL fragment.
SIGREP='' SIGREP_URL=''
if [ -n "$RERUN" ]; then
  for t in "${files[@]}"; do [[ $t == *.mjs ]] || continue; SIGREP=$tmp/nodesig.mjs; break; done
  if [ -n "$SIGREP" ]; then
    noderep=$PWD/conveyor/tools/reporters/node-test.mjs
    [ -f "$noderep" ] || { echo "test-full: $noderep not found; nothing run" >&2; exit 2; }
    sigraw=$(node --input-type=module -e 'import { pathToFileURL } from "node:url"; console.log(pathToFileURL(process.argv[1]).href); console.log(JSON.stringify(pathToFileURL(process.argv[2]).href));' "$SIGREP" "$noderep") \
      && mapfile -t sigurls <<< "$sigraw" && [ "${#sigurls[@]}" = 2 ] && [ -n "${sigurls[0]}" ] && [ -n "${sigurls[1]}" ] \
      || { echo "test-full: could not encode reporter URLs; nothing run" >&2; exit 2; }
    SIGREP_URL=${sigurls[0]}
    {
      printf 'import { wrapper } from %s;\n' "${sigurls[1]}"
      cat <<'EOF'
export default async function* (src) {
  for await (const e of src) {
    if (e.type !== 'test:complete') continue;
    const d = e.data || {};
    const err = d.details && d.details.error;
    if (d.nesting === 0 && wrapper(d)
      && d.details.passed === false && err && err.code === 'ERR_TEST_FAILURE'
      && err.exitCode === null && typeof err.signal === 'string' && /^[A-Z0-9]+$/.test(err.signal)) {
      yield `${err.signal}\n`;
    }
  }
}
EOF
    } > "$SIGREP" || { echo "test-full: could not write $SIGREP; nothing run" >&2; exit 2; }
  fi
fi
# The run's watcher (CONVEYOR_SUITE_PROGRESS, above). watched adds a line of a file runone runs to $tmp/watched, as its
# output is not read before it ends in parallel mode. The pool's files are in the pool's log and the engine batch's
# ended files in its .res, both written as they end; its running cases have marks in the test log folder.
watched() { [ -z "$PROGRESS" ] || printf '%s\n' "$1" >> "$tmp/watched"; }
# watch_read: ENDED, the run's files that ended, in that order; ACTIVE, the files that run, each once; and in RUN, each
# file, or `<file><TAB><case>` of an engine case file, that runs, as a case's limit is its own.
watch_read() {
  local k f d c
  ENDED=() ACTIVE=() RUN=()
  while IFS=$'\t' read -r k f; do
    case $k in ended) ENDED+=("$f") ;; *) ACTIVE+=("$f"); RUN+=("$f") ;; esac
  done < <(cat "$tmp/watched" "$RUNLOG" "$tmp/pool/log/files" "$tmp"/*.res "$tmp"/*.runlog 2>/dev/null | awk '
    NR == FNR { ours[$0] = 1; next }
    /^== / { f = substr($0, 4); if (f in ours && !(f in begun)) { begun[f] = 1; o[++n] = f }; next }
    /^-- (ok|FAIL|timeout|notrun) / { f = $0; sub(/^-- [a-zA-Z]+ /, "", f); if (f in ours && !(f in end)) { end[f] = 1; print "ended\t" f } }
    END { for (i = 1; i <= n; i++) if (!(o[i] in end)) print "active\t" o[i] }' "$tmp/watch.files" -)
  for d in "$LOG" "$tmp"/*.log; do
    for c in "$d"/cases/*; do
      [ -f "$c" ] && f=${WATCHCASE[${c##*/}]:-} && [ -n "$f" ] || continue
      RUN+=("$f"$'\t'"${c##*/}")
      case $'\n'$(printf '%s\n' "${ACTIVE[@]}")$'\n' in *$'\n'"$f"$'\n'*) ;; *) ACTIVE+=("$f") ;; esac
    done
  done
}
watch_names() { local IFS=,; local s="$*"; printf '%s' "${s:+${s//,/, }}"; [ -n "$s" ] || printf none; }
# watch_tree: the run's processes (but the watcher's), each under its parent with its state, the kernel function it
# waits in and its open pipes, a named pipe (a pool worker's input, fp_spawn) by its path, then the processes outside
# the run that hold one of those pipes. Their pids, but the run's own, go to $tmp/watch.pids. Only Linux shows a
# process's pipes (/proc).
watch_tree() {
  local w=wchan:32=
  ! p_darwin || w=wchan=
  LC_ALL=C ps -A -ww -o pid= -o ppid= -o stat= -o "$w" -o args= > "$tmp/watch.ps" || echo "conveyor: ps could not list every process"
  # find fails on a process that ends as it reads it, after its other lines.
  find /proc/[0-9]*/fd -maxdepth 1 \( -type d -readable -printf '%p\t\t\t\n' \) -o \( -xtype p -printf '%h\t%f\t%m\t%l\n' \) > "$tmp/watch.fds" 2>/dev/null
  awk -F '\t' -v root="$$" -v skip="$BASHPID" -v pids="$tmp/watch.pids" '
    function line(i, pad) {
      printf "%s%s parent %s state %s wait %s: %s\n", pad, pid[i], up[i], stat[i], wchan[i], substr(args[i], 1, 300)
      printf "%s  open pipes: %s\n", pad, (pid[i] in pipes) ? pipes[pid[i]] : (pid[i] in seen) ? "none" : "cannot be read"
    }
    function tree(i, pad,   j, a, m) {
      line(i, pad); shown[pid[i]] = 1
      if (pid[i] != root) print pid[i] > pids
      m = split(held[pid[i]], a, "\t"); for (j = 1; j <= m; j++) ours[a[j]] = 1
      for (j = 1; j <= n; j++) if (up[j] == pid[i] && pid[j] != skip && !(pid[j] in shown)) tree(j, pad "  ")
    }
    BEGIN { printf "" > pids }
    FILENAME == ARGV[1] {
      split($1, h, "/"); p = h[3]; seen[p] = 1
      if ($4 == "") next
      pipes[p] = (held[p] != "" ? pipes[p] ", " : "") "fd " $2 " " ($3 ~ /^[4567]/ ? "r" : "") ($3 ~ /^[2367]/ ? "w" : "") " " $4
      held[p] = (held[p] != "" ? held[p] "\t" : "") $4; next
    }
    { n++; pid[n] = $1; up[n] = $2; stat[n] = $3; wchan[n] = $4; sub(/^ *[^ ]+ +[^ ]+ +[^ ]+ +[^ ]+ */, ""); args[n] = $0; at[pid[n]] = n }
    END {
      if (root in at) tree(at[root], "")
      for (i = 1; i <= n; i++) {
        if (pid[i] in shown || pid[i] == skip || up[i] == skip) continue
        m = split(held[pid[i]], a, "\t")
        for (j = 1; j <= m; j++) if (a[j] in ours) { if (!said++) print "conveyor: processes outside the run that hold one of its pipes:"; line(i, ""); break }
      }
    }' "$tmp/watch.fds" FS=' ' "$tmp/watch.ps"
}
# suite_watch: the watcher, in a subshell of its own. A stall is acted on when two looks in a row see it: a file or a
# case ended at its own limit has its end line only after that.
suite_watch() {
  local -A since=() lim=() WATCHCASE=()
  local ENDED ACTIVE RUN k f n x now step=5 begun=$SECONDS ended=0 last=$SECONDS next=$((SECONDS + EVERY)) due=0 busy load='' what="$STALL s" pids=()
  [ $((STALL % 60)) != 0 ] || what="$((STALL / 60)) minutes"
  [ "$EVERY" -ge 60 ] && [ "$STALL" -ge 60 ] || step=1
  # The limits are read as poolgo reads them; a case of the engine batch has its limit times the load its runner read.
  eval "$(sed -n '/^FILELIMIT=/p; /^LOADSCALE=/p' conveyor/lib/testrun.sh 2>/dev/null)"
  [ ${#cf[@]} = 0 ] || while IFS=$'\t' read -r f k; do WATCHCASE[$k]=$f; done < <(
    awk '/^t_[a-z0-9]+\(\) \{/ { c = $0; sub(/^t_/, "", c); sub(/\(.*/, "", c); print FILENAME "\t" c }' "${cf[@]}")
  # sleep: nothing tells the watcher of a file that does not end
  while sleep "$step" && kill -0 "$$" 2>/dev/null; do
    now=$SECONDS; watch_read; busy=''
    [ "${#ENDED[@]}" = "$ended" ] || ended=${#ENDED[@]} last=$now
    for k in "${RUN[@]}"; do
      [ -z "${since[$k]:-}" ] || continue
      f=${k%%$'\t'*} since[$k]=$now lim[$k]=0 n='' x=${CONVEYOR_LOAD_FACTOR:-1}
      [ -z "${FILELIMIT:-}" ] || n=$(awk "$FILELIMIT" "$f")
      [ -n "$n" ] || continue
      if [ "$k" != "$f" ]; then
        [ -n "$load" ] || load=$(. conveyor/lib/loadfactor.sh && loadfactor) \
          || { load=1; echo "conveyor: the load factor cannot be read, so each case's limit is taken as its file has it" >> "$PROGRESS"; }
        x=$load
      fi
      lim[$k]=$(awk -v n="$n" -v f="$x" "$LOADSCALE")
    done
    for k in "${RUN[@]}"; do [ "${lim[$k]}" -le "$STALL" ] || [ $((since[$k] + lim[$k])) -le "$now" ] || busy=1; done
    if [ "$now" -ge "$next" ]; then
      echo "conveyor: $ended of ${#files[@]} test files completed after $((now - begun)) s; active: $(watch_names "${ACTIVE[@]}")" >> "$PROGRESS"
      while [ "$next" -le "$now" ]; do next=$((next + EVERY)); done
    fi
    if [ $((now - last)) -lt "$STALL" ] || [ -n "$busy" ]; then due=0; continue; fi
    due=$((due + 1)); [ "$due" -ge 2 ] || continue
    { echo "conveyor: no test ended for $what; the suite is stopped. $ended of ${#files[@]} test files completed"
      echo "conveyor: completed files: $(watch_names "${ENDED[@]}")"
      echo "conveyor: active files: $(watch_names "${ACTIVE[@]}")"
      echo "conveyor: the suite's processes:"
      watch_tree; } > "$tmp/watch.why" 2>&1
    cat "$tmp/watch.why" >> "$PROGRESS"; cat "$tmp/watch.why"
    mapfile -t pids < "$tmp/watch.pids"
    # The run first, so it starts no other file: its trap runs once the command it waits for has ended.
    kill -TERM "$$" "${pids[@]}" 2>/dev/null
    for ((n = 0; n < 15; n++)); do kill -0 "$$" 2>/dev/null || return 0; sleep 1; done
    watch_tree > /dev/null 2>&1; mapfile -t -O "${#pids[@]}" pids < "$tmp/watch.pids"
    kill -KILL "${pids[@]}" 2>/dev/null
    for ((n = 0; n < 15; n++)); do kill -0 "$$" 2>/dev/null || return 0; sleep 1; done
    kill -KILL "$$"; return 0
  done
}
# runone exits 0 when the file passed, 2 when it did not start (`-- notrun <file>`), else 1 (or the exit over 128 of a
# killed file when RERUN is set).
runone() { # <test file> <n>
  local t=$1 stamp=$tmp/$2.stamp tt=$tmp/$2.times c n st s e r why a ef ct='' x ns='' sigf='' sig='' sig_n=''
  case $t in
    *.mjs)
      # The suite counts one mark per Node file. Keep the reporter's per-case marks off.
      local NODE_OPTIONS=${NODE_OPTIONS:-} CONVEYOR_TEST_LOG=''
      [ -n "$RERUN" ] || nodereport
      mapfile -t c < <(nodecases "$t")
      [ ${#c[@]} = 0 ] || share_partial
      if [ -n "$RERUN" ]; then
        sigf=$tmp/$2.sig
        [[ $NODE_OPTIONS == *--test-reporter=* ]] || NODE_OPTIONS+=" --test-reporter=spec --test-reporter-destination=stdout"
        export NODE_OPTIONS
        c=(node --max-old-space-size=4096 --test "${c[@]}" --test-reporter="$SIGREP_URL" --test-reporter-destination="$sigf" "$t")
      else
        c=(node --max-old-space-size=4096 --test "${c[@]}" "$t")
      fi ;;
    *.py)
      mapfile -t c < <(pycases "$t")
      [ ${#c[@]} = 0 ] || share_partial
      if share_pyunit "$t"; then
        share_pyunit_cmd "$t" "${c[@]}"
        c=("${SHARE_PYUNIT_CMD[@]}")
      else
        c=(python3 "$t" "${c[@]}")
      fi ;;
    conveyor/conveyor.test.sh)
      c=(bash "$t")
      if [ ${#again[@]} != 0 ]; then
        share_partial
        c=(env "CONVEYOR_SHELL_TEST_CASE=$(IFS=,; echo "${again[*]}")" bash "$t")
      fi ;;
    *) c=(bash "$t") ;;
  esac
  # An engine case file run alone: the runner writes its time to the file CONVEYOR_TEST_TIMES names (case_times(),
  # conveyor/tests/lib.sh: its cases' own, with the CPU its slot's Zygote spent on them), which is its time here, as
  # runpfr's runner prints it. The shell's own `times` has no CPU of the Zygote, which the runner does not wait for.
  ! share_casefile "$t" || { ct=$tmp/$2.ctimes; rm -f "$ct"; }
  [ -z "$DEPSDIR" ] || c=(env PATH="$tracepath" LD_PRELOAD="$DEPSLIB" CONVEYOR_DEPS_ROOT="$PWD" CONVEYOR_DEPS_OUT="$DEPSDIR/${t//\//:}" "${c[@]}")
  n=$(marks); touch "$stamp"; echo "== $t"; watched "== $t"
  if why=$(nostart); then
    echo "test-full: $t did not start: $why"; st=1 ns=1
  else
    times > "$tt"; s=${EPOCHREALTIME/,/.}
    # The size limit is the awk's alone: the file's own lines below still fit after its output is cut. The awk the
    # limit kills (SIGXFSZ) ends the file's command through its pipe. With the limit, the command's errors go through
    # the awk too (ef), as they go to the same file: else a file that printed its errors without end had no limit.
    # The awk ignores a TERM (the run's stop) and ends with its input, so what the file prints on that TERM is kept.
    ef=2; [ -z "$OUTKB" ] || ef=1
    { [ -z "$ct" ] || export CONVEYOR_TEST_TIMES=$ct; share_run "test-full: $t" "$tmp/$2.tmp" "${c[@]}"; } < /dev/null 2>&"$ef" \
      | { [ -z "$OUTKB" ] || ulimit -f "$OUTKB"; trap '' TERM; "${LIVEAWK[@]}" -v f="$t" '
          /^TESTRUN skip\t/ && !index($0, "TESTRUN skip\t" f "\t") { next }
          !/^(TESTRUN (cases|files)=|TESTRUN sec\t|-- (ok|FAIL|notrun) )/ { print; fflush() }'; }
    st=${PIPESTATUS[0]} a=${PIPESTATUS[1]}; e=${EPOCHREALTIME/,/.}; times >> "$tt"
    ! notstarted "$tmp/$2.tmp" "$st" || ns=1
    [ -z "$OUTKB" ] || [ "$a" = 0 ] \
      || { echo "test-full: $t printed $OUTKB KB or more, or its output could not be written, and its output's share of the space under $SPACE is $OUTKB KB (the host file's testTmpMB, $SHARE MB): its output is cut there, and it fails"; st=1; }
    if [ -n "$sigf" ] && [ -z "$ns" ] && [ "$st" = 1 ] && { [ -z "$OUTKB" ] || [ "$a" = 0 ]; } \
      && [ -s "$sigf" ] && sig=$(head -n 1 "$sigf") && [[ $sig =~ ^[A-Z0-9]+$ ]] \
      && sig_n=$(kill -l "$sig" 2>/dev/null) && [[ $sig_n =~ ^[1-9][0-9]*$ ]]; then
      st=$((128 + sig_n))
    fi
    # The runner's line of the file, only in the form case_times() writes; else (no line: a case not timed) the shell's.
    x=; [ -z "$ct" ] || x=$(share_casetime "$t" "$ct")
    if [ -n "$ns" ]; then :; elif [ -n "$x" ]; then printf 'TESTRUN sec\t%s\t%s\n' "$t" "$x"; else
    awk -v f="$t" -v a="$s" -v b="$e" 'function c(x, a) { sub(/s$/, "", x); split(x, a, "m"); return a[1] * 60 + a[2] } { gsub(/,/, ".") }
      NR == 2 || NR == 4 { n[NR] = c($1) + c($2) } END { printf "TESTRUN sec\t%s\t%.1f\t%.1f\n", f, b - a, n[4] - n[2] }' "$tt"; fi
  fi
  [ -z "$ns" ] || { echo "-- notrun $t"; watched "-- notrun $t"; return 2; }
  if [ "$st" = 0 ]; then echo "-- ok $t"; watched "-- ok $t"; r=ok
  else
    watched "-- FAIL $t"
    [ -z "$RERUN" ] || [ "$st" -le 128 ] || echo "test-full: $t was killed (exit $st)"
    echo "-- FAIL $t"; r=failed
  fi
  [ ! -d "$LOG" ] || [ "$(marks)" != "$n" ] || [ "$(marks -newer "$stamp")" != 0 ] || { mkdir -p "$LOG/cases/$r" && : > "$LOG/cases/$r/${t//\//:}"; }
  [ -z "$RERUN" ] || [ "$st" -le 128 ] || return "$st"
  [ "$st" = 0 ]
}
# The engine's case files in one run of the engine's runner (above): PFRT, a name no file has, holds their place in
# the run's files (batch), and PFR is the files, in the run's order. A path under conveyor/tests/ that the runner does
# not take as a case file runs alone, as before, and its own run refuses it.
PFRT='conveyor/conveyor.test.sh --per-file-report' PFR=()
# ownlines <res> <file>...: a run of those files' output (stdin), less its `TESTRUN cases=|files=` lines and the
# `TESTRUN sec`, `TESTRUN skip` and `-- ok|FAIL` lines of any other file (one a file of the run started itself); each `-- ok|FAIL` line
# it keeps also goes to the file <res> ('': none). It runs at a pipe's end (a subshell of its own) and ignores a TERM
# (the run's stop), as runone's filter does: it ends with its input, so what the files print on that TERM is kept.
ownlines() {
  local o=$1; shift
  trap '' TERM
  "${LIVEAWK[@]}" -v fs=" $* " -v o="$o" '/^TESTRUN (cases|files)=/ { next }
    /^== / && current == "" && index(fs, " " substr($0, 4) " ") { current = substr($0, 4) }
    /^TESTRUN skip\t/ && (current == "" || !index($0, "TESTRUN skip\t" current "\t")) { next }
    $0 == "-- ok " current || $0 == "-- FAIL " current || index($0, "conveyor: " current " timed out:") == 1 { current = "" }
    /^TESTRUN sec\t/ { split($0, x, "\t"); if (!index(fs, " " x[2] " ")) next }
    /^-- (ok|FAIL) / { f = $0; sub(/^-- [^ ]* /, "", f); if (!index(fs, " " f " ")) next; if (o != "") { print > o; fflush(o) } }
    { print; fflush() }'
}
batch() {
  local t out=()
  for t in "${files[@]}"; do
    if [[ $t =~ ^conveyor/tests/[a-z0-9]+\.test\.sh$ ]]; then [ ${#PFR[@]} -gt 0 ] || out+=("$PFRT"); PFR+=("$t"); else out+=("$t"); fi
  done
  files=("${out[@]}")
}
# The run of PFR: one temp share per worker, its output cut at OUTKB, its runner's
# `TESTRUN cases=|files=` lines and the `TESTRUN sec` and `-- ok|FAIL` lines of no file of PFR left out, and what the
# runner prints on a TERM (a stopped case's output: conveyor/tests/lib.sh) kept. A file the
# runner printed no result line for is printed failed unless the batch filled its share. When the runner did not
# start (nostart, notstarted), each file is printed `-- notrun <file>`, there and in the run's log. A file whose
# line says ok is failed in the run's log when the runner failed and no file did, as the pool's are (poolrun). With the
# engine's test log folder, each file is named there by its result when the runner named no case. The run's log lines
# of the files go to $tmp/<n>.runlog, for its caller to add (serial loop, reap). Exit 1 when a file failed or did not run.
runpfr() { # <n>
  local stamp=$tmp/$1.stamp res=$tmp/$1.res n st=1 a why ef f r none bad=0 ord=() ns='' full=''
  local -A seen=()
  n=$(marks); touch "$stamp"; : > "$res"; : > "$tmp/$1.runlog"
  if why=$(nostart); then
    echo "test-full: the engine's case files did not start: $why"; ns=1
  else
    ef=2; [ -z "$OUTKB" ] || ef=1
    CONVEYOR_PFR_WORKERS=$workers share_run "test-full: the engine's case files" "$tmp/$1.tmp" bash conveyor/conveyor.test.sh --per-file-report "${PFR[@]}" < /dev/null 2>&"$ef" \
      | { [ -z "$OUTKB" ] || ulimit -f "$OUTKB"; ownlines "$res" "${PFR[@]}"; }
    st=${PIPESTATUS[0]} a=${PIPESTATUS[1]}
    ! notstarted "$tmp/$1.tmp" "$st" || ns=1
    [ ! -e "$tmp/$1.tmp.largest" ] || full=1
    [ -z "$OUTKB" ] || [ "$a" = 0 ] \
      || { echo "test-full: the engine's case files printed $OUTKB KB or more, or their output could not be written, and their output's share of the space under $SPACE is $OUTKB KB (the host file's testTmpMB, $SHARE MB): their output is cut there, and they fail"; st=1; }
  fi
  none=; [ ! -d "$LOG" ] || [ "$(marks)" != "$n" ] || [ "$(marks -newer "$stamp")" != 0 ] || none=1
  # The run's log names the files in the order the runner printed them (testfails() gives a line with no `== ` line of
  # its own to the file named last before it), then each file it printed no result line for.
  mapfile -t ord < <(sed 's/^-- [^ ]* //' "$res"; printf '%s\n' "${PFR[@]}")
  for f in "${ord[@]}"; do
    [[ -z ${seen[$f]} ]] || continue; seen[$f]=1
    if ! grep -qxF -e "-- ok $f" -e "-- FAIL $f" "$res"; then
      if [ -n "$ns$full" ]; then
        printf '== %s\n-- notrun %s\n' "$f" "$f"
        printf '== %s\n-- notrun %s\n' "$f" "$f" >> "$tmp/$1.runlog"
        bad=1; continue
      fi
      printf '== %s\n-- FAIL %s\n' "$f" "$f"
    fi
    if grep -qxF -- "-- ok $f" "$res" && { [ "$st" = 0 ] || [ -n "$full" ] || grep -q '^-- FAIL ' "$res"; }; then r=ok; else r=failed; bad=1; fi
    if [ $r = ok ]; then printf '== %s\n-- ok %s\n' "$f" "$f"; else printf '== %s\n-- FAIL %s\n' "$f" "$f"; fi >> "$tmp/$1.runlog"
    [ -z "$none" ] || { mkdir -p "$LOG/cases/$r" && : > "$LOG/cases/$r/${f//\//:}"; }
  done
  [ $bad = 0 ] && [ "$st" = 0 ]
}
# The files of the pool (POOL and PMATCH, above), taken out of the run's list and run through its workers: fileeach()
# side, each file with its own time limit, its output a file's whole as a file run alone prints it, with the workers'
# `TESTRUN sec` lines and less their `TESTRUN cases=|files=` lines and the `TESTRUN sec` and `-- ok|FAIL` lines of
# files the run did not select (ownlines). The pool's files hold one share of the temp space together, as runone's file does
# (share_run): its temp folder in $tmp, not started while there is no room (nostart), and stopped at its share. Each
# file is named in the run's log, and with the engine's test log folder, there as a case of its own: the workers are
# given no log folder, so they name none. A file that failed sets rc to 1, and so does each file when the pool did not
# start or failed with no file failed (its share). A file the pool printed no result line for is printed failed; when
# the pool did not start (nostart, notstarted), each file is printed `-- notrun <file>`, there and in the run's log,
# and named in no test log folder.
poolgo() { # <file>...: the pool's files through fileeach(), in share_run's subshell
  local pc=$POOL cores=() list thr
  # shellcheck source=conveyor/lib/fileeach.sh
  . conveyor/lib/fileeach.sh || exit 1
  unset CONVEYOR_TEST_LOG CONVEYOR_TEST_FAILFAST
  [ -z "$BOARD" ] || nodereport
  if [ "$MODE" = parallel ] && [ -z "$BOARD" ]; then export CONVEYOR_TEST_SLOTS=$SLOTS
  else
    unset CONVEYOR_TEST_SLOTS
    if [ "$MODE" = parallel ] && [ -n "$BOARD" ]; then
      if [ -n "${SLOT_CPUS:-}" ]; then
        read -ra cores <<<"$SLOT_CPUS"
        thr=$AT; [ "$thr" -le "${#cores[@]}" ] || thr=${#cores[@]}
        export CONVEYOR_WORKER_THREADS=$thr
        list=$(IFS=,; printf '%s' "${cores[*]}")
        pc="taskset -c $list $pc"
      elif command -v taskset >/dev/null; then
        echo "test-full: the cores for the Board pool could not be read; the pool starts with its inherited threads and cores"
      else
        export CONVEYOR_WORKER_THREADS=$AT
      fi
    fi
  fi
  # Each file's own time limit, its `# timeout:` line times the load factor, by the engine's programs for it
  # (FILELIMIT, LOADSCALE: conveyor/lib/testrun.sh), as a card's run of the file has it. With no such file (a scratch
  # copy of this script), no file has a limit of its own.
  eval "$(sed -n '/^FILELIMIT=/p; /^LOADSCALE=/p' conveyor/lib/testrun.sh 2>/dev/null)"
  CONVEYOR_TEST_POOLCMD=$pc CONVEYOR_TEST_POOLMAX=$AT fileeach side '' "${FILELIMIT:-}" "${LOADSCALE:-}" "$tmp/pool/log/files" "$@"
}
poolrun() {
  local pooled=() rest=() t r why st=1 ns=''
  [ -n "$POOL" ] || return 0
  # shellcheck disable=SC2053 # PMATCH is a shell pattern, matched as one
  for t in "${files[@]}"; do if [[ $t == $PMATCH ]]; then pooled+=("$t"); else rest+=("$t"); fi; done
  [ ${#pooled[@]} != 0 ] || return 0
  files=("${rest[@]}")
  mkdir -p "$tmp/pool/log" || { rc=1; return 1; }
  if why=$(nostart); then
    echo "test-full: the pool's files did not start: $why"; ns=1
  else
    share_run "test-full: the pool's files" "$tmp/pool/tmp" poolgo "${pooled[@]}" < /dev/null 2>&1 | ownlines '' "${pooled[@]}"
    st=${PIPESTATUS[0]}
    ! notstarted "$tmp/pool/tmp" "$st" || ns=1
  fi
  for t in "${pooled[@]}"; do
    [ -z "$ns" ] || { printf '== %s\n-- notrun %s\n' "$t" "$t"; rc=1; runlog "== $t" "-- notrun $t"; continue; }
    grep -qxF -e "-- ok $t" -e "-- FAIL $t" "$tmp/pool/log/files" 2>/dev/null || printf '== %s\n-- FAIL %s\n' "$t" "$t"
    # A file's ok counts when the pool passed, or when its failed exit has a file's own failure (FAIL, or timeout: 124).
    if grep -qxF -- "-- ok $t" "$tmp/pool/log/files" 2>/dev/null && { [ "$st" = 0 ] || grep -qE '^-- (FAIL|timeout) ' "$tmp/pool/log/files"; }; then
      r=ok; runlog "== $t" "-- ok $t"
    else r=failed; rc=1; runlog "== $t" "-- FAIL $t"; fi
    [ ! -d "$LOG" ] || { mkdir -p "$LOG/cases/$r" && : > "$LOG/cases/$r/${t//\//:}"; }
  done
}
if [ -n "$PROGRESS" ]; then
  printf '%s\n' "${files[@]}" > "$tmp/watch.files" || exit 1
  suite_watch < /dev/null & watchpid=$!
fi
# The machine's test slots: read in parallel mode (below), and in serial mode by a run that gives way (giveway).
SLOTS=${CONVEYOR_TEST_SLOTS:-conveyor/lib/slots.sh}
if [ "$MODE" = parallel ] || [ -n "$YIELD" ]; then
  # shellcheck source=/dev/null
  . "$SLOTS" && slot_pool || { echo "test-full: the test slots ($SLOTS) could not be read; nothing run" >&2; exit 1; }
fi
# A run that gives way (YIELD, above), before it starts a file: waits while another run's ask has no slot yet,
# asked once a second. While it waits and none of its files runs (filesrun), it gives its home slot up (SLOT_HOME,
# the slot the step that started it holds: flock -u, as slot_whole does, since the lock is the descriptor's, which
# that step holds too), so a card can take it when no other slot is free; once no ask waits, it takes that slot back
# on the same descriptor, waiting while a card holds it, and asks again: a card that asked while it waited there has
# its turn before the next file starts. It adds the seconds it waited to YIELD as they pass, a line
# each (yielded), so a run its time limit stops keeps the wait it had. It says so once a wait, and each line
# slot_askwaits gives of an ask it cannot read once while it is the same.
giveway() {
  local last=$SECONDS said='' out gave=''
  [ -n "$YIELD" ] || return 0
  while :; do
    while out=$(slot_askwaits "$SLOT_TAG" 2>&1); do
      [ -n "$said" ] || echo "test-full: a card's test run waits for a test slot: no new file starts until it has one" >&2
      [ "$out" = "${said#x}" ] || [ -z "$out" ] || printf '%s\n' "$out" >&2
      said=x$out
      [ -n "$gave" ] || [ -z "$SLOT_HOME" ] || filesrun || { flock -u "$SLOT_HOME" && gave=1; }
      sleep 1; yielded
    done
    [ -n "$gave" ] || return 0
    flock "$SLOT_HOME" || { echo "test-full: its test slot $SLOT_HOME_K could not be taken back" >&2; yielded; return 0; }
    gave=''; yielded
  done
}
# The seconds since giveway's last (its local), as a line of YIELD, when there are any.
yielded() {
  [ "$SECONDS" != "$last" ] || return 0
  echo $((SECONDS - last)) >> "$YIELD" || echo "test-full: the seconds it waited for the cards could not be added to $YIELD" >&2
  last=$SECONDS
}
# True while a file this run started (parallel mode's job, below) has not ended.
filesrun() { local p; for p in "${!job[@]}"; do kill -0 "$p" 2>/dev/null && return 0; done; return 1; }
planfile() {
  local free other fit cap
  if [ "$1" != "$PFRT" ]; then share_plan "$1"; return; fi
  share_plan '' || return 1
  if [ "$MODE" = serial ] && declare -F slot_pool >/dev/null; then slot_pool || return 1; fi
  workers=${SLOT_N:-1}
  if [ -n "${SLOT_CAP:-}" ]; then
    cap=$SLOT_CAPN
    [ -z "${SLOT_HOME:-}" ] || cap=$((cap + 1))
    [ "$workers" -le "$cap" ] || workers=$cap
  fi
  [ -z "${SLOT_ONE:-}" ] || workers=1
  [ "$workers" -le "${#PFR[@]}" ] || workers=${#PFR[@]}
  free=$(share_free "$tmp") || { echo "test-full: cannot read free space under $SPACE" >&2; return 1; }
  other=$(share_others "$tmp") || return 1
  fit=$(((free - other - ${runningkb:-0}) / LIMKB - 1))
  [ "$workers" -le "$fit" ] || workers=$fit
  [ "$workers" -gt 0 ] || workers=1
  RESERVEKB=$((workers * LIMKB))
}
if [ "$MODE" = serial ]; then
  poolrun; [ -n "$DEPSDIR$YIELD" ] || batch
  i=0; for t in "${files[@]}"; do i=$((i + 1)); giveway
    planfile "$t" || exit 2
    if [ "$t" = "$PFRT" ]; then runpfr "$i" || rc=1; cat "$tmp/$i.runlog" >> "$RUNLOG"; continue; fi
    runlog "== $t"; runone "$t" "$i"; st=$?; case $st in 0) runlog "-- ok $t" ;; 2) [ "$rc" -gt 128 ] || rc=1; runlog "-- notrun $t" ;; *) if [ -n "$RERUN" ] && [ "$st" -gt 128 ]; then rc=$st; elif [ "$rc" -le 128 ]; then rc=1; fi; runlog "-- FAIL $t" ;; esac; done
  ended
fi
# Parallel: at most AT files at once, and never more than the pool has slots. A file that is no engine runner holds a slot while it
# runs (the run's home slot or one of the pool, slot_take) and is pinned to its core (slot_mine); the engine's runner,
# its case files and any other bash file that reads the pool itself (a line of its own that sources the slots and calls
# slot_pool) hold none, as each of their cases takes a slot of its own: a file
# holding one would keep it from its own cases. Each file's output goes to a file of its own, printed whole once the file has ended, so no two files'
# lines are mixed, and removed then. That file is in $tmp, outside the file's temp folder, so its output is cut at
# its share (OUTKB): a file that printed without end filled the space. Its case names go to a log folder of its own, copied into the run's once it has ended: a case
# another file names meanwhile is then never taken for one of this file's (runone's marks check).
[ "$AT" -le "$SLOT_N" ] || AT=$SLOT_N
OUTKB=$LIMKB
declare -A job=() reserved=()
runningkb=0
# Longest first (above): an order the record cannot give (no jq, or a count that is not the files') keeps the suite's.
# jq's sort is stable, so ties keep the suite's order.
if [ ${#files[@]} -gt 0 ] && [ -r "$RECORD" ] && o=$(jq -rRn -L "${BASH_SOURCE[0]%/*}/../conveyor/jq" \
    --rawfile list <(printf '%s\n' "${files[@]}") '
    include "metrics";
    reduce (inputs | fromjson? | objects | select((.how == "full" or .how == "release")
      and (.wall | type == "number") and (.yieldSec == null or .yieldSec == 0))
      | .files | objects | to_entries[] | select(.value | objects | .result == "ok" and (.sec | type == "number"))) as $f
      ({}; .[$f.key] |= (. + [$f.value.sec] | .[-5:]))
    | map_values(if length >= 3 then med else .[-1] end) as $t
    | $list | split("\n")[:-1] | sort_by(if $t[.] == null then [0, 0] else [1, -$t[.]] end) | .[]' "$RECORD") \
  && [ "$(grep -c '' <<<"$o")" = ${#files[@]} ]; then
  mapfile -t files <<<"$o"
fi
# The case names <file log> (a file's own log folder) holds, copied into <run log>: each name alone, as another file's
# copy may make the same folder of the run's log at the same time. Its case records (results/, tests/lib.sh run_case)
# are copied too, each under the name of <file log> and its own, as two files may name a record the same: the judge
# of a run with no test-full.log finds a failed case's file in them (fullown(), lib/fulllimit.sh), as in serial mode.
# Fails when one could not be copied.
casecopy() { # <file log> <run log>
  local f d st=0
  for f in "$1"/cases/*/* "$1"/results/*; do
    [ -f "$f" ] || continue; d=${f%/*}
    case $d in */results) d=$2/results; mkdir -p "$d" && cp "$f" "$d/${1##*/}.${f##*/}" ;; *) d=$2/cases/${d##*/}; mkdir -p "$d" && cp "$f" "$d/" ;; esac \
      || { echo "test-full: $f could not be copied into the run's test log" >&2; st=1; }
  done
  return $st
}
reap() { # one file that ended: its output printed, its result counted
  local p='' q st t
  # A worker that ended before this wait began (while slot_take waited for a slot) is not among the jobs a bash before
  # 5.3 waits for with `wait -n`: its exit is asked for by itself, as lib/session.sh watch() does, before and after.
  for q in "${!job[@]}"; do kill -0 "$q" 2>/dev/null || { p=$q; break; }; done
  if [ -n "$p" ]; then wait "$p"; st=$?; else wait -n -p p "${!job[@]}"; st=$?; fi
  if [ -z "$p" ]; then
    for q in "${!job[@]}"; do kill -0 "$q" 2>/dev/null || { p=$q; break; }; done
    [ -n "$p" ] || { echo "test-full: no file it started could be waited for (exit $st); the run ends failed" >&2; exit 1; }
    wait "$p"; st=$?
  fi
  t=${files[${job[$p]} - 1]}
  runningkb=$((runningkb - reserved[$p]))
  unset "reserved[$p]"
  cat "$tmp/${job[$p]}.out"; [ "$st" = 0 ] || if [ -n "$RERUN" ] && [ "$st" -gt 128 ]; then rc=$st; elif [ "$rc" -le 128 ]; then rc=1; fi
  # The engine's case files (runpfr): their lines in the run's log, each failed when the worker ended before it wrote
  # them (slot_mine, below).
  if [ "$t" = "$PFRT" ]; then
    if [ -s "$tmp/${job[$p]}.runlog" ]; then cat "$tmp/${job[$p]}.runlog" >> "$RUNLOG"
    else for t in "${PFR[@]}"; do printf '== %s\n-- FAIL %s\n' "$t" "$t"; runlog "== $t" "-- FAIL $t"; done; fi
    rm -f "$tmp/${job[$p]}.out"; unset "job[$p]"; return
  fi
  # A worker that ended before its file ran (no core to pin it to: slot_mine) printed no result line of it.
  [ "$st" = 0 ] || grep -qxF -e "-- FAIL $t" -e "-- ok $t" -e "-- notrun $t" "$tmp/${job[$p]}.out" || echo "-- FAIL $t"
  # Its lines in the run's log once it ended, as its output is printed only then; a file runone did not start is not run.
  if [ "$st" = 0 ]; then runlog "== $t" "-- ok $t"
  elif grep -qxF -- "-- notrun $t" "$tmp/${job[$p]}.out"; then runlog "== $t" "-- notrun $t"
  else runlog "== $t" "-- FAIL $t"; fi
  rm -f "$tmp/${job[$p]}.out"; unset "job[$p]"
}
poolrun; [ -n "$DEPSDIR$YIELD" ] || batch
i=0
for t in "${files[@]}"; do
  planfile "$t" || exit 2
  # A file waits for one that runs to end while the space cannot hold its share (share_noroom); with none running, it
  # starts, and runone waits while files of other runs hold their shares, then gives it as not run (`-- notrun`) with
  # the reason when there is still no room.
  while [ ${#job[@]} -ge "$AT" ] || { [ ${#job[@]} -gt 0 ] && share_noroom "$tmp" "$runningkb" > /dev/null; }; do reap; done
  giveway; i=$((i + 1)); own=''
  case $t in conveyor/conveyor.test.sh | "$PFRT" | conveyor/tests/*.test.sh) own=1 ;; *.sh) ! grep -q '^\. .*slot_pool' "$t" || own=1 ;; esac
  [ -n "$own" ] || slot_take
  # The worker outlives a TERM (the run's stop, above) until its file has ended, so it prints the file's result line.
  ( trap : TERM; [ -n "$own" ] || slot_mine
    all=$LOG; LOG=''
    [ ! -d "$all" ] || { LOG=$tmp/$i.log; mkdir "$LOG" && export CONVEYOR_TEST_LOG=$LOG; } || exit 1
    if [ "$t" = "$PFRT" ]; then runpfr "$i"; else runone "$t" "$i"; fi; st=$?
    [ -z "$LOG" ] || casecopy "$LOG" "$all" || st=1
    exit $st )> "$tmp/$i.out" 2>&1 < /dev/null &
  job[$!]=$i
  reserved[$!]=$RESERVEKB
  runningkb=$((runningkb + RESERVEKB))
  [ -n "$own" ] || slot_free
done
while [ ${#job[@]} -gt 0 ]; do reap; done
ended
