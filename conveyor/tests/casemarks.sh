# SPDX-License-Identifier: Apache-2.0
# A case's running mark at its end, sourced by the shared setup (tests/lib.sh) with T set and CASE the case: the mark
# (run_case: <worktree>.testlog/cases/<case>) goes, and the case is named in cases/ok, cases/failed or cases/timedout.

# A case's end in the loop's live record (conveyor.sh watch()), <mark> its running mark (run_case): it is named in
# cases/ok or cases/failed (run_case's end, by its status in $T/<case>.rc: none is failed) before its running mark
# goes, so the record counts the cases done and failed while the run goes on. One stopped at a time limit (its own:
# case_keep's $T/<case>.late; its file's: <late> given) is named in cases/timedout too, before it is named failed: a
# release's result says "timed out" for it (fulltest.sh suiteprog()). It sets run_case's `end` (its record's result).
case_named() { # <mark> [late]
  if [ -n "${2:-}" ] || [ -e "$T/$CASE.late" ]; then
    # The file timer can stop the worker before other selected cases even start.
    local selected=$SEL
    [ -z "${PFR:-}" ] || selected=${PFR_CASES[${PFR_OF[$CASE]}]}
    mkdir -p "${1%/*}/timedout" && jq -cn --arg f "$CASE_RUNFILE" --arg c "$CASE" --arg sel "$selected" \
      '{file:$f, case:$c, selected:($sel | [scan("[^[:space:]]+")])}' > "${1%/*}/timedout/$CASE"
  fi
  end=failed; [ "$(cat "$T/$CASE.rc" 2>/dev/null)" != 0 ] || end=ok
  mkdir -p "${1%/*}/$end" && : > "${1%/*}/$end/$CASE"; rm -f "$1"
}
# A case whose worker was told to end (run_case's trap), once its keeper is gone: its running mark <mark> goes, as
# the worker never reaches its own end (#2176: a mark left read as a case still running, session.sh testcases()). A
# case that wrote its status (case_keep, before its cleanup) is named by it, as at its own end. One with none, that
# another file's failure or the run's end stopped (fileeach.sh fe_halt or fe_stop: the file's stop mark,
# CONVEYOR_TEST_STOP, is made), or another case's failure (case_halt), is named neither, as case_halt does: it did not
# fail, it was not run to its end. The stop mark is read before the clock: such a stop can come once the file's
# CONVEYOR_TEST_END second has begun but before its timeout ends it. One with none that its file's time limit stopped
# (the epoch second CONVEYOR_TEST_END reached) is named timed out and failed.
case_stopped() { # <mark>
  [ -n "$1" ] && [ -e "$1" ] || return 0
  if [ -e "$T/$CASE.rc" ]; then case_named "$1"
  elif [ -n "${CONVEYOR_TEST_STOP:-}" ] && [ -e "$CONVEYOR_TEST_STOP" ]; then rm -f "$1"
  elif [[ ${CONVEYOR_TEST_END:-} =~ ^[0-9]+$ ]] && [ "$EPOCHSECONDS" -ge "$CONVEYOR_TEST_END" ]; then case_named "$1" late
  else rm -f "$1"; fi
}
