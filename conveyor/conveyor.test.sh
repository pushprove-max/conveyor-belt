#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The Conveyor loop and its report against a scratch repo, with gh, claude and codex stubbed on PATH.
# The runner only: the shared setup is tests/lib.sh and each case is in the area file it belongs to, tests/*.test.sh.
# A new case goes in its area's file, or a new one, never here. CONVEYOR_SHELL_TEST_CASE=<case>[,<case>] runs only
# those cases, as do case names given as arguments when it is not set; an unknown name exits 2.
# CONVEYOR_SHELL_TEST_FILE=<case file> (an area file's self-exec line, when the file is run alone) keeps the run to
# that file: its cases are the run's, and it is the one case file sourced; a path that is not a case file of tests/
# exits 2. Else the run sources only the case files that define the cases it runs, or all of them for a whole run.
# A case file sources the helpers it shares with other case files itself (tests/helpers/*.sh), so it needs no other.
# `--per-file-report <case file>...` runs every case of those files (each sourced once, a file named twice runs once)
# in one pool, the slowest first as any run, and reports by file: as each file's last case ends, `== <file>`, its
# cases' output, `TESTRUN sec<TAB><file><TAB><seconds><TAB><CPU seconds>` (case_times()) and `-- ok <file>` or
# `-- FAIL <file>`, each file as it was named, under the print lock (pfr_done()). A path that is not a case file of
# tests/, no file, or CONVEYOR_SHELL_TEST_FILE or CONVEYOR_SHELL_TEST_CASE set with it exits 2.
set -uo pipefail
. "$(dirname "$0")/tests/lib.sh"
# <path> as a case file of tests/ (a name of lowercase words and digits, one hyphen between two), or an error that names it (after <what>) and the run's exit 2.
pfr_casefile() { # <what> <path>
  [[ ${2##*/} =~ ^[a-z0-9]+(-[a-z0-9]+)*\.test\.sh$ ]] && [ -f "$2" ] && [ "$(cd "$(dirname "$2")" && pwd -P)" = "$SRC/tests" ] \
    || { echo "$1$2: not a case file of $SRC/tests" >&2; exit 2; }
}
# ONE: the run is kept to one file, so it is never a whole-suite run (slot_whole, below), though it runs all ALL names.
# A --per-file-report run is ONE too: the files it is given are its own, never the whole suite's turn.
ONE=
# PFR: a --per-file-report run; PFR_FILES each file as named, CASEFILES[i] its path; PFR_CASES[i] its cases;
# PFR_OF[<case>] its file's index.
PFR=; PFR_FILES=(); declare -A PFR_OF=() PFR_CASES=()
if [ "${1:-}" = --per-file-report ]; then
  shift
  [ $# -gt 0 ] && [ -z "${CONVEYOR_SHELL_TEST_FILE:-}${CONVEYOR_SHELL_TEST_CASE:-}" ] \
    || { echo "--per-file-report: name one or more case files of $SRC/tests, and set no CONVEYOR_SHELL_TEST_FILE or CONVEYOR_SHELL_TEST_CASE" >&2; exit 2; }
  ONE=1; CASEFILES=()
  # shellcheck disable=SC2034 # PFR is read by run_case (tests/lib.sh)
  PFR=1
  for f; do
    pfr_casefile '--per-file-report ' "$f"
    case " ${CASEFILES[*]##*/} " in *" ${f##*/} "*) continue ;; esac # the same file named again: sourced once
    CASEFILES+=("$SRC/tests/${f##*/}"); PFR_FILES+=("$f")
  done
  set --
elif [ -n "${CONVEYOR_SHELL_TEST_FILE:-}" ]; then
  ONE=1
  f=$CONVEYOR_SHELL_TEST_FILE
  pfr_casefile CONVEYOR_SHELL_TEST_FILE= "$f"
  CASEFILES=("$SRC/tests/${f##*/}")
else
  CASEFILES=("$SRC"/tests/*.test.sh)
fi
ALL=$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "${CASEFILES[@]}" | tr '\n' ' ')
for i in "${!PFR_FILES[@]}"; do
  PFR_CASES[$i]=$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "${CASEFILES[i]}" | tr '\n' ' ')
  for CASE in ${PFR_CASES[$i]}; do PFR_OF[$CASE]=$i; done
done
# File <index>'s report, once: `== <file>`, the output of each of its cases, its `TESTRUN sec` line (when every case
# was timed) and `-- ok <file>`, or `-- FAIL <file>` when a case failed or has no exit (it did not run or end).
pfr_report() { # <file index>
  local i=$1 c got r=ok s u
  : > "$T/pfr.$i"
  echo "== ${PFR_FILES[i]}"
  for c in ${PFR_CASES[$i]}; do
    [ ! -e "$T/$c.out" ] || cat "$T/$c.out"
    got=; { read -r got < "$T/$c.rc"; } 2>/dev/null; [ "$got" = 0 ] || r=FAIL
  done
  while IFS=$'\t' read -r _ s u; do printf 'TESTRUN sec\t%s\t%s\t%s\n' "${PFR_FILES[i]}" "$s" "$u"; done < <(case_times "${CASEFILES[i]}")
  echo "-- $r ${PFR_FILES[i]}"
}
# The end of case CASE in a --per-file-report run (run_case, in place of its own print): under the print lock, so two
# of a file's cases ending at once report it once, its file's report when each of the file's cases has ended.
pfr_done() {
  local c lk i=${PFR_OF[$CASE]}
  exec {lk}>> "$T/print.lock" && flock "$lk" || return 1
  : > "$T/$CASE.done"
  for c in ${PFR_CASES[$i]}; do [ -e "$T/$c.done" ] || return 0; done
  [ -e "$T/pfr.$i" ] || pfr_report "$i"
}
# Each case's limit in seconds, its file's `# timeout:` line, the same in a card's run of that file and in a
# whole-suite run (run_case, case_keep): a case past it is stopped and fails as timed out, and the run goes on (but with FAST, below). In one
# process for all cases, no file's limit applied: one hung case stood a release still for 43 minutes with no error.
declare -A CASE_LIMITS=()
# shellcheck disable=SC2034 # CASE_LIMITS is read by run_case (tests/lib.sh)
while read -r LIMIT_CASE LIMIT_SEC; do CASE_LIMITS[$LIMIT_CASE]=$LIMIT_SEC; done < <(awk 'FNR == 1 { n = "" }
  n == "" && /^# timeout: [0-9]+$/ { n = $3 }
  n != "" && /^t_[a-z0-9]+\(\) \{/ { c = $0; sub(/^t_/, "", c); sub(/\(.*/, "", c); print c, n }' "${CASEFILES[@]}")
unset LIMIT_CASE LIMIT_SEC
SEL=${CONVEYOR_SHELL_TEST_CASE:-${*:-$ALL}}; SEL=${SEL//,/ }
# The files that define the cases named, each once (one awk for all of them: a program a case cost a whole run time).
[ "$SEL" = "$ALL" ] || mapfile -t CASEFILES < <(awk -v sel=" $SEL " '/^t_[a-z0-9]+\(\) \{/ { c = $0; sub(/^t_/, "", c)
  sub(/\(.*/, "", c); if (index(sel, " " c " ") && !(FILENAME in got)) { got[FILENAME] = 1; print FILENAME } }' "${CASEFILES[@]}")
# Record each file's helpers separately and map each case to its file index (case_fns_load) so run_case() sends each
# case only shared functions, its own file's helpers, and itself.
case_fns_begin || exit 1
for _cf_i in "${!CASEFILES[@]}"; do case_fns_load "$_cf_i" "${CASEFILES[_cf_i]}" || exit 1; done
case_fns_clear; unset _cf_i
# The selection is this run's, not its cases': a case that starts a runner of its own (t_slotwhole) names its cases, or
# runs them all. The Test step's run again of the failed cases names them here (.conveyor/test-changed.sh).
# CONVEYOR_TEST_TIMES names a file it writes, once its cases end, the time of each case file whose every case it ran
# (case_times()), for the times the Test step records of a test file. The run's own, not its cases'.
TIMES=${CONVEYOR_TEST_TIMES:-}
# CONVEYOR_TEST_FAILFAST=1 (a card's run with the rule Stop a card's tests at the first failure on: lib/fileeach.sh)
# stops the run at its first failed case: no case starts after it, each case still running is ended (case_halt()),
# and the output names the cases not run. The run's own, not its cases': a loop a case runs reads its own rule.
FAST=${CONVEYOR_TEST_FAILFAST:-}
# CONVEYOR_TEST_SLOTWAIT (a file's run of its own, lib/fileeach.sh) names a file where the runner keeps the seconds it
# waited for a test slot for its cases: `<seconds>`, and while a wait goes on, ` <epoch second it began>` after them.
# The file's own `# timeout:` limit does not count them (fe_clock). The run's own, not its cases': a runner a case
# starts writes no wait of its own there. WAITUS: the microseconds waited so far, from the seconds already in the file:
# the file's runner's wait for room in the temp space (share_take, .conveyor/test-share.sh) before this run began.
# Bug #3085: it began at 0, and its first write erased that wait.
SLOTWAIT=${CONVEYOR_TEST_SLOTWAIT:-}; WAITUS=0
[ -z "$SLOTWAIT" ] || { read -r WAITUS _ < "$SLOTWAIT"; } 2>/dev/null
[[ $WAITUS =~ ^(0|[1-9][0-9]{0,8})$ ]] && WAITUS=$((WAITUS * 1000000)) || WAITUS=0
unset CONVEYOR_SHELL_TEST_CASE CONVEYOR_SHELL_TEST_FILE CONVEYOR_TEST_TIMES CONVEYOR_TEST_FAILFAST CONVEYOR_TEST_SLOTWAIT
for CASE in $SEL; do case " $ALL " in *" $CASE "*) ;; *) echo "unknown case $CASE" >&2; exit 2 ;; esac; done
# As many cases at once as it gets of the machine's test slots (lib/slots.sh), never a number of its own: a case
# starts once the runner holds a slot for it (the run's home slot, or one of the pool), and the slot is the case's from
# there (run_case). A run started inside a card's session gets at most the pack's tunables.sessionTestSlots of them
# (slot_session, read by slot_pool in tests/lib.sh before that file unsets the session's mark). The slowest
# (conveyor.slowest) start first. What the runner does before its first case and after its
# last starts no program a case (a grep or cat each): 300 of each held a whole-suite run up for about 1.3 s.
FIRST=$(for CASE in $(sed -n 's/^\([a-z0-9]*\) .*/\1/p' "$SRC/conveyor.slowest"); do case " $SEL " in *" $CASE "*) echo "$CASE" ;; esac; done)
REST=$(for CASE in $SEL; do case $'\n'$FIRST$'\n' in *$'\n'$CASE$'\n'*) ;; *) echo "$CASE" ;; esac; done)
# Told to end (its timeout's TERM, an interrupt), the runner tells each case's worker, which ends its case and all the
# case started (run_case), and is gone only when they are: no loop of a case outlives the run. Killed with its
# workers and no word (KILL to its group), it tells no one: each case's keeper sees its worker gone and ends the case.
trap 'trap "" TERM INT HUP; kill -TERM $(jobs -p) 2>/dev/null; wait; exit 143' TERM INT HUP
# A run of every case is a whole-suite run: it waits for its turn (lib/slots.sh slot_whole), at most two at once, before
# its first case starts. A run of chosen cases, or of one file's cases (ONE), takes no turn.
# How many cases it selected, for a loop's live record of the run (conveyor.sh watch()): a case named twice runs once.
N=$(tr ' ' '\n' <<<"$SEL" | grep . | sort -u | wc -l); echo "TESTRUN cases=$((N))"
[ -n "$ONE" ] || [ "$N" -ne "$(wc -w <<<"$ALL")" ] || slot_whole || exit 1
# With FAST: RUN is each case started whose end has not been read (its worker), RED the first that failed.
declare -A RUN=(); RED=
# A case that ended failed (its exit in $T/<case>.rc not 0, or its worker gone with none): RED names it. Read with the
# shell's own read, no program a case.
case_red() {
  local c got
  for c in "${!RUN[@]}"; do
    got=; { read -r got < "$T/$c.rc"; } 2>/dev/null || { ! kill -0 "${RUN[$c]}" 2>/dev/null || continue; read -r got < "$T/$c.rc"; } 2>/dev/null
    [ "$got" = 0 ] || { RED=$c; return 0; }
    unset "RUN[$c]"
  done
  return 1
}
# The first failed case's stop: each case still running (no exit written) is ended as at the run's end (run_case),
# and is named, with each case not started, as not run.
case_halt() {
  local c no=()
  for c in "${!RUN[@]}"; do [ -e "$T/$c.rc" ] || { kill -TERM "${RUN[$c]}" 2>/dev/null; [ ! -d "${CONVEYOR_TEST_LOG:-}" ] || rm -f "$CONVEYOR_TEST_LOG/cases/$c"; }; done
  wait
  for c in $SEL; do [ -e "$T/$c.rc" ] || no+=("$c"); done
  [ ${#no[@]} = 0 ] || echo "conveyor: the run stopped at its first failed case, $RED; not run: ${no[*]}"
}
# With FAST, the wait for a slot looks for a failed case too (SLOT_STOP): a push that takes each slot coming free
# would else hold the runner in slot_take while the cases still running go on.
for CASE in $FIRST $REST; do
  w0=${EPOCHREALTIME//[!0-9]/}; [ -z "$SLOTWAIT" ] || echo "$((WAITUS / 1000000)) $EPOCHSECONDS" > "$SLOTWAIT"
  SLOT_STOP=${FAST:+case_red} slot_take; took=$?
  WAITUS=$((WAITUS + ${EPOCHREALTIME//[!0-9]/} - w0)); [ -z "$SLOTWAIT" ] || echo "$((WAITUS / 1000000))" > "$SLOTWAIT"
  [ "$took" = 0 ] || break
  [ -z "$FAST" ] || ! case_red || { slot_free; break; }
  run_case &
  [ -z "$FAST" ] || RUN[$CASE]=$!
  slot_free
done
# sleep: with FAST, the run looks for a failed case among those still running, as a case's own end says nothing to it
if [ -n "$FAST" ]; then while [ -z "$RED" ] && [ ${#RUN[@]} -gt 0 ]; do case_red || sleep 0.2; done; fi
[ -z "$RED" ] || case_halt
wait
# A file whose last case never reported it (a case stopped, or not run as the run stopped at its first failure) is
# reported now, failed.
for i in "${!PFR_FILES[@]}"; do [ -e "$T/pfr.$i" ] || pfr_report "$i"; done
[ -z "$TIMES" ] || case_times "${CASEFILES[@]}" > "$TIMES"
for CASE in $SEL; do got=; read -r got < "$T/$CASE.rc"; [ "$got" = 0 ] || exit 1; done
