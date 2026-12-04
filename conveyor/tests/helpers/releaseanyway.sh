# SPDX-License-Identifier: Apache-2.0
# Case helpers from releaseanyway.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/releaseboard.sh"

# anysetup: runsetup with a suite that fails one file (a.test) and one case of it (breaks), as the engine's runner
# names them, and a gh that keeps each conveyor/release-suite status it is sent and the GitHub release's body
# ($STUB/body).
anysetup() {
  runsetup 'mkdir -p "$CONVEYOR_TEST_LOG/cases/failed" && printf "%s\n" "TESTRUN files=2" "-- ok b.test" "-- FAIL a.test" > "$CONVEYOR_TEST_LOG/run.log" && : > "$CONVEYOR_TEST_LOG/cases/failed/breaks"; exit 1'
  printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1" = release ] || [[ " $* " == *" -X POST "* ]]; then printf "%s\n" "$*" >> "$STUB/gh-calls"' \
    '[[ " $* " =~ \ state=([a-z]+)\  ]] && printf "[{\"context\":\"conveyor/release-suite\",\"state\":\"%s\"}]\n" "${BASH_REMATCH[1]}" > "$STUB/statuses" || :' \
    'while [ $# -gt 0 ]; do [ "$1" != --notes-file ] || cp "$2" "$STUB/body"; shift; done' \
    'elif [ "$1 $2" = "repo view" ]; then echo "{\"visibility\": \"$(cat "$STUB/visibility" 2>/dev/null || echo PRIVATE)\"}"' \
    'else cat "$STUB/statuses" 2>/dev/null || echo "[]"; fi' > "$STUB/gh" # stub: the shared gh has no releases or commit statuses; the visibility as the shared gh gives it
}
