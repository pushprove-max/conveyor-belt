#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh in a card's session: the pack's changed-test command runs once a session, but
# `.conveyor/test-changed.sh --checks` and `--map` exit before they run any test file, so they spend nothing of that
# one run (F2 of #2940's review). The hook counted them: a session that ran the checks, or read the map, twice was
# refused, and one that ran them once could no longer run the changed tests at all.
set -u
HOOK=$(cd "$(dirname "$0")/.." && pwd)/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/p/.conveyor" "$T/q/.conveyor" "$T/q/ci" "$T/state"
printf '%s\n' '{"test": {"changed": ".conveyor/test-changed.sh"}}' > "$T/p/.conveyor/project.json"
# A pack whose changed command is not .conveyor/test-changed.sh: what its --map does is not known, so it still counts.
printf '%s\n' '{"test": {"changed": "ci/run-changed.sh"}}' > "$T/q/.conveyor/project.json"
FAIL=0
# <expected exit> <project folder> <session id> <command> <why it matters>
check() {
  local rc=0
  jq -cn --arg c "$4" --arg d "$2" --arg s "$3" '{tool_input: {command: $c}, cwd: $d, session_id: $s}' \
    | (cd "$2" && CONVEYOR_DEADLINE='' CONVEYOR_TESTSTEPONLY=0 CONVEYOR_CARD=c1 CLAUDE_PROJECT_DIR=$2 CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > /dev/null 2> "$T/err" || rc=$?
  if [ "$rc" = "$1" ]; then echo "ok   $4"
  else echo "FAIL $4 (exit $rc, wanted $1): $5"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
P=$T/p
check 0 "$P" s1 'bash .conveyor/test-changed.sh --checks' 'the checks run no test file'
check 0 "$P" s1 'bash .conveyor/test-changed.sh --checks' 'a second check run was refused as a second test run'
check 0 "$P" s1 'bash .conveyor/test-changed.sh --map > /tmp/map.json' 'reading the map runs no test file'
check 0 "$P" s1 'timeout 240 bash .conveyor/test-changed.sh --map' 'a second map read was refused as a second test run'
check 0 "$P" s1 'bash .conveyor/test-changed.sh' 'the checks and map reads spent the session'"'"'s one run'
check 2 "$P" s1 'bash .conveyor/test-changed.sh' 'a second real run in the session must still be refused'
check 2 "$P" s2 'bash .conveyor/test-changed.sh --checks && bash .conveyor/test-changed.sh && bash .conveyor/test-changed.sh' \
  'two real runs beside a check run are still two runs'
# Only those two words, as the first argument, are known to run no test: any other shape still counts.
check 0 "$P" s3 'bash .conveyor/test-changed.sh --mapx' 'the first run of the session'
check 2 "$P" s3 'bash .conveyor/test-changed.sh' 'an option that is not --checks or --map is a real run'
check 0 "$P" s4 'bash .conveyor/test-changed.sh x --map' 'the first run of the session'
check 0 "$P" s4 'bash .conveyor/test-changed.sh --checks' 'the checks still run after the session spent its one run'
check 2 "$P" s4 'bash .conveyor/test-changed.sh' 'a --map after another argument is a real run'
check 0 "$T/q" s5 'bash ci/run-changed.sh --map' 'the first run of the session'
check 2 "$T/q" s5 'bash ci/run-changed.sh' 'another pack'"'"'s changed command with --map is a real run'
[ "$FAIL" = 0 ]
