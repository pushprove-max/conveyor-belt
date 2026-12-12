# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# pollwait.sh -- waitpoll(), the wait of the Foreman's Conveyor watcher between two polls; watch_conveyor.py runs it.

# The wait is the Board cycle's own (pause and idle, dashboard_service.sh): 60 s, and while the Board's live feed says
# idle (its idle.json, under IDLE_FRESH s old) more 60 s ticks up to IDLE_CYCLE s in all; the first tick after the flag
# clears ends it (issue 2673). OUT is the folder of the Board installed on this machine (board_dir_, board-open.sh:
# read from the Board's job, never from this project's state folder, as one Board serves every project here). Both
# files are read and OUT named at the first wait (--once and --status never wait). The poll itself counts toward
# the first tick, the only tick without a Board folder. Each tick that goes on waiting renews the Foreman's notes
# (renewnotes, lib.sh), as each poll does: a note's lease (NOTELEASE, commands/foreman-note.sh) is shorter than an
# idle wait. GAP is then the wait's length counted in ticks, never by the clock: "polls in a row" are polls under
# 3 * GAP s apart, so the 600 s polls while the Board is idle still count in a row, and a machine asleep during a wait
# does not make its gap count as one.
# shellcheck disable=SC2034 # GAP is read by watch_conveyor.py waitpoll()
OUT='' OUTREAD='' TICKS=0
waittick() { TICKS=$((TICKS + 1)); renewnotes "$RECS"; }
waitpoll() { # <seconds left in first tick>
  [ -n "$OUTREAD" ] || { OUTREAD=1; . "$FHERE/../../.claude/scripts/dashboard_service.sh" \
    && . "$FHERE/../../.claude/hooks/lib/board-open.sh" && OUT=$(board_dir_) || OUT=''; }
  TICKS=1
  if [ -n "$OUT" ]; then pause "$1" waittick; else sleep "$1"; fi
  GAP=$((TICKS * POLL))
}
