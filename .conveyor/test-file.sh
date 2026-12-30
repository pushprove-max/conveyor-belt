#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's runner of one test file (the pack's test.fileCommand, .conveyor/project.json): `bash
# .conveyor/test-file.sh <file>` runs that file alone, in the checkout, with the runner of its kind:
#   conveyor/tests/<name>.test.sh  bash <file>: an engine case file, the cases named in CONVEYOR_SHELL_TEST_CASE; with
#                                  only cases named that it does not have, its start-up alone (no case)
#   *.mjs                          node --max-old-space-size=4096 --test --test-concurrency=1 <file>, each case named matched whole
#                                  (--test-name-pattern) and each case kept off skipped (--test-skip-pattern)
#   *.py                           python3 <file> (unittest.main()), or for a unit module under conveyor/pylib/tests/
#                                  or conveyor/pylib/foreman/tests/ (test_*.py), python3 -S -m unittest <module> from
#                                  conveyor/ with PYTHONPATH=$PWD (matching conveyor/unit/unit.sh), each case named
#                                  matched as the last part of its test id (-k '*.<case>', a <class>::<name> as
#                                  <class>.<name>); the cases kept off still run. A helper file (a name not
#                                  test_*.py, *.test.py or *_test.py, with no TestCase class, test_ function or
#                                  __main__ block) runs nothing and passes
#   *.sh                           bash <file>, the cases named in CONVEYOR_SHELL_TEST_CASE (a file that reads it, as
#                                  its `SEL=${CONVEYOR_SHELL_TEST_CASE:-...}` line does, runs those; any other runs
#                                  whole). Sourced shell helpers under conveyor/tests/helpers/*.sh (excluding *.test.sh)
#                                  run nothing and pass
# The cases named: of the run's list (CONVEYOR_TEST_RERUN), the `fail<TAB><file><TAB><case>` lines of the file, unless
# a `fail` line names the file with no case; else the `<file><TAB><case>` lines of CONVEYOR_TEST_CASES (the cases a
# card's change adds or changes); else none, and the file runs every case. A case an `off<TAB><file><TAB><case>` line
# of the list names (one the loop keeps off as flaky) does not run in an engine case file or a node file. An ok case
# also stays out unless the card or main changed or the file has a forced retry. A file
# an `off` line names with no case does not run at all. A path that is no file, a runner of the whole suite and a file
# of another kind run nothing (exit 2), but for the engine's CLI stubs (conveyor/tests/stubs/claude, codex, gh,
# opencode) and a .json data file with no .test. in its name, which run nothing and pass.
set -u
[ $# -gt 0 ] || { echo "test-file: no test file given" >&2; exit 2; }
f=${!#}; f=${f#./}
cd "$(dirname "$0")/.." || exit 2
# shellcheck source=.conveyor/test-share.sh
. .conveyor/test-share.sh || { echo "test-file: .conveyor/test-share.sh could not be read; nothing run" >&2; exit 2; }
[ -n "$f" ] && [ -f "$f" ] || { echo "test-file: no such test file: '$f'" >&2; exit 2; }
case $f in conveyor/conveyor.test.sh | .conveyor/test-full.sh) echo "test-file: $f is a runner of the whole suite, not a test file: not run" >&2; exit 2 ;; esac
RERUN=${CONVEYOR_TEST_RERUN:-} CASES=${CONVEYOR_TEST_CASES:-}
unset CONVEYOR_TEST_RERUN CONVEYOR_TEST_CASES CONVEYOR_SHELL_TEST_CASE
list=''; [ ! -f "$RERUN" ] || list=$(<"$RERUN")
# The cases the <kind> lines of the list name of the file, one a line; `-` for a line that names the file with no case.
of() { # <kind>
  awk -F'\t' -v k="$1" -v f="$f" '$1 == k && $2 == f { print ($3 == "" ? "-" : $3) }' <<<"$list"
}
! of off | grep -qx -- - || { echo "test-file: the run's list keeps $f off: not run"; exit 0; }
mapfile -t off < <(of off)
off_count=${#off[@]}
want=$(of fail)
if grep -qx -- - <<<"$want"; then want=''
elif [ -z "$want" ]; then
  if [[ $list == *$'ok\t'* ]] && ! grep -qE $'^(changed|main)(\t|$)' <<<"$list"; then
    mapfile -t -O "$off_count" off < <(of ok)
  fi
  want=$(awk -F'\t' -v f="$f" '$1 == f && $2 != "" { print $2 }' <<<"$CASES")
fi
mapfile -t want < <(grep . <<<"$want" | LC_ALL=C sort -u)
case $f in
  conveyor/tests/*.test.sh)
    if [ ${#want[@]} != 0 ]; then
      # A case named that the file does not have (the split check's conveyor-no-case, conveyor/lib/speedproof.sh) is
      # left out; with none left, the runner runs no case (a case list of one space): the file's start-up alone.
      mapfile -t want < <(printf '%s\n' "${want[@]}" | grep -xF -f <(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$f"))
      [ ${#want[@]} != 0 ] || want=(' ')
    fi
    if [ ${#off[@]} != 0 ] && [ "${want[*]}" != ' ' ]; then
      # With cases kept off and none named: every case of the file but those.
      [ ${#want[@]} != 0 ] || mapfile -t want < <(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$f")
      mapfile -t want < <(printf '%s\n' "${want[@]}" | grep -vxF -f <(printf '%s\n' "${off[@]}"))
      if (( ${#off[@]} > off_count )) && [ -d "${CONVEYOR_TEST_LOG:-}" ]; then
        # An empty selection also needs a partial marker or fe_finish times it as a whole file.
        for c in "${want[@]-}"; do
          printf 'TESTRUN case\t%s\t%s\n' "$f" "$c" || exit 2
        done >> "$CONVEYOR_TEST_LOG/test-file.log" || exit 2
      fi
      [ ${#want[@]} != 0 ] || { echo "test-file: the run's list keeps off each case of $f it would run: none run"; exit 0; }
    fi
    [ ${#want[@]} = 0 ] || export CONVEYOR_SHELL_TEST_CASE="${want[*]}"
    cmd=(bash "$f") ;;
  *.mjs)
    args=()
    for c in "${want[@]}"; do args+=("--test-name-pattern=$(casepat "$c")"); done
    for c in "${off[@]}"; do args+=("--test-skip-pattern=$(casepat "$c")"); done
    # One file needs one worker. Let only the test itself query the machine's CPU limit.
    cmd=(node --max-old-space-size=4096 --test --test-concurrency=1 "${args[@]}" "$f") ;;
  *.py)
    # A Python file in a tests folder that is no test of its own (data or helpers that the test files import, such
    # as golden_snapshot_tests.py): the default test patterns take it for a test file, and run alone it fails on its
    # relative import or runs nothing. It has no case to run: the test files that import it run it.
    case "${f##*/}" in test_*.py|*.test.py|*_test.py) ;; *)
      if ! grep -qE "^(class [A-Za-z_0-9]+\\(.*TestCase|def test_|if __name__ == .__main__.)" "$f"; then
        echo "test-file: $f has no test case of its own (a helper of the test files beside it); nothing to run"; exit 0
      fi ;;
    esac
    args=()
    # A case named as the engine names it, <class>::<name> (pytest's node id), is unittest's <class>.<name>.
    for c in "${want[@]}"; do args+=(-k "*.${c//::/.}"); done
    if share_pyunit "$f"; then
      share_pyunit_cmd "$f" "${args[@]}"
      cmd=("${SHARE_PYUNIT_CMD[@]}")
    else
      # The engine's Python tests import pylib from conveyor/: a file run alone has no such path of its own, as
      # conveyor/unit/unit.sh gives it (PYTHONPATH). Without it 17 unit files failed on their import in a Test step.
      PYTHONPATH="$PWD/conveyor${PYTHONPATH:+:$PYTHONPATH}"; export PYTHONPATH
      cmd=(python3 "$f" "${args[@]}")
    fi ;;
  # Sourced shell helpers of the engine's test files (conveyor/tests/helpers/*.sh; *.test.sh is matched above): the
  # default test patterns (tests/) take each for a test file, but it has no case to run; the test files that source it
  # run it.
  conveyor/tests/helpers/*.sh)
    echo "test-file: $f has no test case of its own (a helper of the test files beside it); nothing to run"; exit 0 ;;
  *.sh)
    if [ ${#want[@]} != 0 ]; then CONVEYOR_SHELL_TEST_CASE=$(IFS=,; echo "${want[*]}"); export CONVEYOR_SHELL_TEST_CASE; fi
    cmd=(bash "$f") ;;
  # The engine's CLI stubs (conveyor/tests/stubs/README.md): the default test patterns (tests/) take each for a test
  # file, but it has no case to run; the test files that use it run it. Before, each failed with exit 2, and main was
  # red. Only these paths pass: any other file of a kind this runner does not know is still refused.
  conveyor/tests/stubs/claude|conveyor/tests/stubs/codex|conveyor/tests/stubs/gh|conveyor/tests/stubs/opencode)
    echo "test-file: $f has no test case of its own (a helper of the test files beside it); nothing to run"; exit 0 ;;
  # A JSON data file of a tests folder (a fixture its test files read, as conveyor/pylib/tests/steppills-card.fixture.json):
  # the default test patterns (tests/) take it for a test file, and a card that changed it failed its test step with
  # exit 2. A name with .test. in it is still refused below: it is meant as a test file.
  *.json) [[ ${f##*/} == *.test.* ]] || { echo "test-file: $f has no test case of its own (data of the test files beside it); nothing to run"; exit 0; }
    echo "test-file: $f is no test file this runner knows (.sh, .mjs or .py)" >&2; exit 2 ;;
  *) echo "test-file: $f is no test file this runner knows (.sh, .mjs or .py)" >&2; exit 2 ;;
esac
# The file runs with its share of the temp space and a TMPDIR of its own, removed when it ends, as the full suite runs
# each file (share_run, .conveyor/test-share.sh): it waits for room for its share, or does not start, with the reason;
# one that writes past its share fails alone.
# nostart <why>: the file is not started for a problem of the host (no temp folder, host file settings the share
# refuses, or no room for its share: atexit): it is logged `TESTRUN host<TAB><file><TAB><why>` in the run's log folder
# (CONVEYOR_TEST_LOG), which the engine's voidrun() (hostonly(), lib/testlist.sh) reads as no result, and the runner
# exits 2. Bug: with no such line the run's `-- FAIL` line was taken for a failed test, and `tests run` recorded the
# file as failed.
# hostline <why>: that host line alone, for a reason share_run has printed already.
hostline() { [ ! -d "${CONVEYOR_TEST_LOG:-}" ] || printf 'TESTRUN host\t%s\t%s\n' "$f" "$1" >> "$CONVEYOR_TEST_LOG/test-file.log"; }
nostart() { hostline "$1"; echo "test-file: $1; $f not run" >&2; exit 2; }
# atexit, the runner's EXIT trap: removes its temp folder; and when share_run did not start the file (st, its exit,
# is SHARE_NOSTART: its folder, or the note below, could not be made, a space out of room or inodes; or its
# <folder>.noroom note, the `<label> did not start: <why>` line, is there: could not take the share), logs the host line
# and exits 2 as nostart does, with no second print of the reason share_run printed. It is the one place each way of running the file ends, so no way of them can leave the host line out.
# Bug #3187: share_run returned 1 with no host line, so a card's test step took the file for a failed test and, as it
# passed when run again, recorded it as flaky.
atexit() {
  local w=''
  if [ "${st:-}" = "$SHARE_NOSTART" ]; then w="its temp folder $tmp/f, or the note beside it that it had no room, could not be made"
  elif [ -s "$tmp/f.noroom" ]; then read -r w < "$tmp/f.noroom"; w=${w#"test-file: $f did not start: "}; fi
  chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"
  [ -z "$w" ] || { hostline "$w"; exit 2; }
}
tmp=$(mktemp -d "$(share_tmpbase)/test-file.XXXXXXXXXX") || nostart "its temp folder could not be made"
trap atexit EXIT
share_init "$tmp" > "$tmp/why" || nostart "$(cat "$tmp/why")"
share_plan "$f" || nostart "its temp space reservation could not be read"
(( ${#want[@]} + ${#off[@]} == 0 )) || share_partial
# In a run of the engine's Test step, share_run logs the file's wait for room (`TESTRUN wait<TAB><file>`) and its start
# to the log of its host line: the engine's hostwaited() (lib/testlist.sh) reads that wait line, so a run whose file
# waited for room and did not start is not counted toward the card's block. Bug: with no such line, it was counted.
# Not exported: a test the file starts is no run of this log.
# shellcheck disable=SC2034 # read by share_run (.conveyor/test-share.sh)
if [ -d "${CONVEYOR_TEST_LOG:-}" ]; then SHARE_LOG=$CONVEYOR_TEST_LOG/test-file.log SHARE_FILE=$f; fi
# In a run of the engine's Test step (CONVEYOR_TEST_LOG, a folder), the file's time goes to the run's log as
# `TESTRUN sec<TAB><file><TAB><seconds><TAB><CPU seconds>`, for the times its test line records (conveyor/README.md,
# Test file times). An engine case file's is its runner's (CONVEYOR_TEST_TIMES, case_times() of conveyor/tests/lib.sh),
# read as .conveyor/test-full.sh reads it; none when the run left a case of the file out, as some cases are no time of
# the file. Any other file's is conveyor/tools/testtime.sh's: its line, the last of the output, goes to the log, not to
# the output; with no such file (a checkout that has this runner alone), it is not timed. Bug: with no such line, no
# card test line had times, and Health warned that the test command prints none.
[ -d "${CONVEYOR_TEST_LOG:-}" ] && { share_casefile "$f" || [ -f conveyor/tools/testtime.sh ]; } \
  || { share_run "test-file: $f" "$tmp/f" "${cmd[@]}"; st=$?; exit "$st"; }
if share_casefile "$f"; then
  export CONVEYOR_TEST_TIMES=$tmp/ctimes
  share_run "test-file: $f" "$tmp/f" "${cmd[@]}"; st=$?
  x=$(share_casetime "$f" "$tmp/ctimes")
  [ -z "$x" ] || printf 'TESTRUN sec\t%s\t%s\n' "$f" "$x" >> "$CONVEYOR_TEST_LOG/test-file.log"
  exit "$st"
fi
# The output, one line behind: the last line is held, and testtime.sh's line, at its end (after output with no last
# newline too), goes to the log.
# shellcheck source=conveyor/lib/portable.sh
declare -F p_liveawk > /dev/null || . "${BASH_SOURCE[0]%/*}/../conveyor/lib/portable.sh" \
  || { echo "test-file: ${BASH_SOURCE[0]%/*}/../conveyor/lib/portable.sh could not be read; nothing run" >&2; exit 2; }
liveawk=(); read -r -a liveawk < <(p_liveawk) && [ "${#liveawk[@]}" -gt 0 ] \
  || { echo "test-file: p_liveawk could not choose an awk command; nothing run" >&2; exit 2; }
share_run "test-file: $f" "$tmp/f" bash conveyor/tools/testtime.sh "$f" -- "${cmd[@]}" \
  | "${liveawk[@]}" -v k="TESTRUN sec\t$f\t" -v l="$CONVEYOR_TEST_LOG/test-file.log" 'NR > 1 { print p; fflush() } { p = $0 }
    END { if (NR == 0) exit; i = index(p, k)
      if (i && substr(p, i + length(k)) ~ /^[0-9]+\.[0-9]\t[0-9]+\.[0-9]$/) { if (i > 1) print substr(p, 1, i - 1); print substr(p, i) >> l } else print p }'
st=${PIPESTATUS[0]}
exit "$st"
