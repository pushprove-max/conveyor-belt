# SPDX-License-Identifier: Apache-2.0
# Case helpers from suiteruns.test.sh that other case files use too: each file that uses one sources this file.

# srlines: the lines of the cards folder's suite-runs.jsonl, each as jq -c prints it ([] fields: <jq filter>).
srlines() { jq -c "${1:-.}" "$T/$CASE/cards/suite-runs.jsonl" 2>/dev/null; }
# srcases <case>...: a suite's line that marks each case passed, as a runner does (cases/ok, suiteprog()'s done).
srcases() { printf 'mkdir -p "$CONVEYOR_TEST_LOG/cases/ok" && for c in %s; do touch "$CONVEYOR_TEST_LOG/cases/ok/$c"; done' "$*"; }
