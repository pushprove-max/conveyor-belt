# SPDX-License-Identifier: Apache-2.0
# The seconds the Board's full run gave way to the cards' test runs: its fulltest.jsonl line's yieldSec (fullrun(),
# lib/fulltest.sh). Sourced by lib/fulltest.sh.
# fullyield <file>: the sum of the lines the runs of the suite added to <file> as they waited (CONVEYOR_TEST_YIELD,
# which .conveyor/test-full.sh reads), each a whole number of seconds. 0 with no file: no run of the suite waited (or
# the run reused a green run, or the pack's test.full does not give way). null, with the line it could not read on stderr, when
# a line is anything else or the file cannot be read.
fullyield() { # <file>
  local s
  [ -e "$1" ] || { echo 0; return 0; }
  s=$(awk '!/^(0|[1-9][0-9]{0,8})$/ { printf "conveyor: full-test: %s, line %d, is \"%s\", not a whole number of seconds: yieldSec is null\n", FILENAME, NR, $0 > "/dev/stderr"; bad = 1; exit }
    { s += $0 } END { if (!bad) print s + 0 }' "$1") && [ -n "$s" ] || s=null
  echo "$s"
}
