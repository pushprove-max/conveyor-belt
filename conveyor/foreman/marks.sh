#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The machine's index of marked Foreman sessions, sourced by lib.sh: MARKS holds a file for each session id (letters,
# digits, _ and - only, at most 128) that holds the Foreman's folder (FD) it was last marked in. A claim
# (claim_ in pylib/foreman/common_claim.py) writes the new session's file before it moves the mark and removes the
# old session's file afterward, so no mark names a session with no file. shim.sh (waitercheck, noindex) ends the
# hook `waiter.sh --check` of a session with no file once it finds that the engine has this file and waiter.sh of an
# engine with marks.sh checked the session (saved per session, not per engine) since its last claim on an older engine. shim.sh reads the same folder and id form.
MARKS=${XDG_STATE_HOME:-$HOME/.local/state}/conveyor/foreman-marks
# markfile <session id>: prints the session's file in MARKS; nonzero for an id that cannot name one (the shim reads no
# such id, and leaves its hooks to waiter.sh).
markfile() { [[ ${1:-} =~ ^[A-Za-z0-9_-]{1,128}$ ]] && printf '%s' "$MARKS/$1"; }
# markindex <session id>: writes the session's file in MARKS, with FD; nonzero when it cannot.
markindex() {
  local f; f=$(markfile "$1") || return 0
  { mkdir -p "$MARKS" && printf '%s\n' "$FD" > "$f.$$" && mv -f "$f.$$" "$f"; } 2>/dev/null || { rm -f "$f.$$"; return 1; }
}
