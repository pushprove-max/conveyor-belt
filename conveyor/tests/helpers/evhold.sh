# SPDX-License-Identifier: Apache-2.0
# Case helpers of foremanfirst.test.sh and foremanfirstboard.test.sh: a real command held at one of the programs it runs,
# with the event barriers of tests/lib.sh, or run at a set time.

# ev_hold <program> <bash condition>: a program of that name in $T/$CASE/bin that signals held and waits for go, once,
# when the condition holds for its arguments, then runs the real one. Run the command with that folder first in PATH,
# and with ZYG_LOOP='', which makes it a process of its own that takes this PATH.
ev_hold() {
  local b=$T/$CASE/bin evp
  mkdir -p "$b" && ev_open held && ev_open go || fail "no barrier"
  printf '%s\n' '#!/bin/bash' "T='$T' CASE='$CASE'; declare -gA EV_FD=()" "$(declare -f ev_pipe ev_open ev_signal ev_wait)" \
    "if $2 && mkdir '$b/once' 2>/dev/null; then ev_signal held && ev_wait go 60 || exit 1; fi" "exec '$(type -P "$1")' \"\$@\"" > "$b/$1" \
    && chmod +x "$b/$1" || fail "the $1 of the case could not be written"
}
# ev_date <time>: a date in $T/$CASE/bin that gives this time for now() of decision.sh and for foremanat(), and runs the
# real one for the rest. Run the command with that folder first in PATH.
ev_date() {
  local b=$T/$CASE/bin
  mkdir -p "$b" && printf '%s\n' '#!/bin/bash' "[ \"\$*\" != '-u +%Y-%m-%dT%H:%M:%SZ' ] || { echo '$1'; exit; }" "exec '$(type -P date)' \"\$@\"" > "$b/date" \
    && chmod +x "$b/date" || fail "the date of the case could not be written"
}
