# SPDX-License-Identifier: Apache-2.0
# Case helpers from testfails.test.sh that other case files use too: each file that uses one sources this file.

# What a failed run says went wrong, as a card's test line holds it (lib/testrun.sh testfails(), the line's .failures):
# the test command $T/$CASE/cmd run as a card's test step runs it, its output and its runners' logs where a card's
# worktree <w> has them (<w>.test, <w>.testlog), then read with the given exit and the step's timeout. A whole loop run
# to read them cost each case about 2 s more; testruns.test.sh's t_testfails proves a card's test line holds them.
logfails() { # <exit> [<testTimeout>]
  allfails "$@" | jq -c 'del(.passed, .okcases, .passcases)'
}
# The readers of a test's output (lib/failat.sh): the frame patterns, their jq, tapjq() (the jq of TAP's result lines),
# partjq() (a failure's other parts), atsource(), failout() (a failed file's own output) and wtline(), for eval.
frameread() { sed -n '/^FRAMERX=/p; /^PYFRAMERX=/p; /^FRAMEJQ=/p; /^CUTJQ=/p; /^tapjq() {/p; /^partjq() {/p; /^atsource() {/,/^}/p; /^failout() {/,/^}/p; /^wtline() {/,/^}/p' "$SRC/lib/failat.sh"; }
# The test fix's prompt: testfixprompt() (lib/card.sh) and the notes it gives, failnotes() (lib/failat.sh), for eval.
fixpromptread() { sed -n '/^testfixprompt() {/,/^}/p' "$SRC/lib/card.sh"; sed -n '/^FAILNOTESMAX=/p; /^failnotes() {/,/^}/p' "$SRC/lib/failat.sh"; }
# logfails() with the files and cases the run passed.
allfails() { # <exit> [<testTimeout>]
  local w=$T/$CASE/wt; mkdir -p "$w.testlog"
  (cd "$T/$CASE" && CONVEYOR_TEST_LOG=$w.testlog bash cmd > "$w.test" 2>&1 < /dev/null)
  ( eval "$(frameread; sed -n '/^testfails() {/,/^}/p; /^RECJQ=/p' "$SRC/lib/testrun.sh"; sed -n '/^testlogs() {/,/^}/p' "$SRC/lib/session.sh")"
    packget() { [ -n "${PACKCMD:-}" ] && printf -v "$2" '%s' "$PACKCMD"; } # the pack's test.command: $PACKCMD, else none
    TEST_TIMEOUT=${2:-600} testfails "$w.test" "$1" )
}
