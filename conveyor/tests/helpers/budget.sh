# SPDX-License-Identifier: Apache-2.0
# Case helpers from budget.test.sh that other case files use too: each file that uses one sources this file.

# A test command that, in a worktree, times each <name>.test at the clock and CPU seconds its last line holds
# (`<sec> <cpu>`), as a runner does in its log (`TESTRUN sec`): the time is the file's own, so main's s.test and a
# card's edit of it time apart. Each file it runs is noted in $STUB/timedruns, `<folder> <file>`. It runs as the card's
# one given file (a.test.sh, through test.fileCommand), so its log has no `== <file>` or `-- ok <file>` line of a .test:
# with one, the run reports a file it was not given, and the engine stops it as a wide run (watch(), lib/session.sh).
budgetcmd() { echo 'for f in *.test; do [ ! -f "$f" ] || { echo "$PWD $f" >> "$STUB/timedruns"; printf "TESTRUN sec\t%s\t%s\t%s\n" "$f" $(tail -n 1 "$f") >> "$CONVEYOR_TEST_LOG/r.log"; }; done' >> "$STUB/test-cmd"; }
# Issues 7 and 8, every review a GO. With '<main seconds> <main CPU seconds>', main has s.test of those, before any card.
budgetsetup() { # [main seconds and CPU seconds]
  setup "$(jq -cs . <(issue 7 2026-01-01) <(issue 8 2026-01-02))"
  for i in 1 2 3 4; do echo "$GO" > "$STUB/review.$i"; done
  [ -z "${1:-}" ] || { echo "$1" > "$R/s.test"; git -C "$R" add s.test; git -C "$R" commit -qm s; git -C "$R" push -q origin main; }
  budgetcmd
}
reviews() { st "select(.step == \"review\" and .issue == $1) | .result" | tr '\n' ' '; } # <issue>
slowof() { st "select(.step == \"test\" and .issue == $1 and .before == null) | .slow | tojson" | head -n 1; } # <issue>: its Test step's first test line's slow (not the run before the review: pretest())
timesof() { st "select(.step == \"test\" and .issue == $1 and .before == null) | [.times, .timed] | tojson" | head -n 1; } # <issue>: its Test step's first test line's times
landedone() { [ "$(st "select(.step == \"landed\" and .issue == $1) | .issue")" = "$1" ]; } # <issue>
