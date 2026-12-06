#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The retired test selection script, kept only as a hand-over to the two runners: the loop reads the pack of main's
# checkout, so until the change that retires the script lands, main's pack runs this path in the card's worktree as
# test.checkCommand (--checks), test.fileCommand (--file <file>), test.command and test.changed. Once main's pack
# names .conveyor/checks.sh and .conveyor/test-file.sh, no caller is left and this file can go.
#   --checks         .conveyor/checks.sh
#   --file <file>    .conveyor/test-file.sh <file>
#   no argument      with CONVEYOR_TEST_LIST set (a request for a selection), no list and exit 0, so the caller starts
#                    every file of its list, or runs the whole suite; else the suite runner, .conveyor/test-full.sh
# Any other argument exits 2.
set -u
d=$(dirname "$0")
case ${1-} in
  --checks) [ $# = 1 ] && exec bash "$d/checks.sh" ;;
  --file) [ $# = 2 ] && exec bash "$d/test-file.sh" "$2" ;;
  '') [ $# = 0 ] && { [ -z "${CONVEYOR_TEST_LIST:-}" ] || exit 0; exec bash "$d/test-full.sh"; } ;;
esac
echo "test-changed: retired; only --checks, --file <file> and no argument are handed on, not: $*" >&2
exit 2
