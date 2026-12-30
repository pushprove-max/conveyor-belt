#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh in a card's session with the rule Only the Test step runs tests on (CONVEYOR_TESTSTEPONLY=1, set
# by conveyor/lib/session.sh builder()). Bugs it catches: with the rule on, a session still ran its cases, a file
# through the pack's one-file runner (test.fileCommand) or a named node test file, time the Test step spends again
# after the session; or the rule refused a command that runs no test, or refused a test command with the rule off or
# outside a card session.
set -u
HOOK=$(cd "$(dirname "$0")/../../../conveyor/guards" && pwd)/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/p/.conveyor" "$T/p/conveyor" "$T/state"
# A pack shaped as this project's: the engine's case runner is a whole-suite command, test-file.sh the one-file runner.
# Its test.full names a script no other setting names, so only a guard that reads test.full refuses it.
printf '%s\n' '{"test": {"command": "bash .conveyor/test-full.sh", "fileCommand": "bash .conveyor/test-file.sh", "full": "bash .conveyor/full-run.sh", "wholeCommands": ["conveyor/conveyor.test.sh"]}}' > "$T/p/.conveyor/project.json"
FAIL=0
N=0
# <rule: 1 on, 0 off> <card, or empty for no card session> <expected exit> <command> <why it matters>
check() {
  local rc=0; N=$((N + 1))
  jq -cn --arg c "$4" --arg d "$T/p" --arg s "s$N" '{tool_input: {command: $c}, cwd: $d, session_id: $s}' \
    | (cd "$T/p" && CONVEYOR_DEADLINE='' CONVEYOR_TESTSTEPONLY=$1 CONVEYOR_CARD=$2 CLAUDE_PROJECT_DIR=$T/p CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > /dev/null 2> "$T/err" || rc=$?
  if [ "$rc" = "$3" ] && { [ "$3" = 0 ] || grep -qF "${6:-the Test step runs the tests}" "$T/err"; }; then echo "ok   rule=$1 card=${2:-none} $4"
  else echo "FAIL rule=$1 card=${2:-none} $4 (exit $rc, wanted $3): $5"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
check 1 c1 2 'bash conveyor/conveyor.test.sh rerun' 'a named engine case is still a test run'
check 1 c1 2 'timeout 600 bash .conveyor/test-file.sh conveyor/tests/control.test.sh' 'a file through the one-file runner is still a test run'
check 1 c1 2 'node --max-old-space-size=4096 --test tests/one.test.mjs' 'a named node test file is still a test run'
# The retired selection script's hand-over, which main's pack still names: no pack line of this one names it, and it
# ran a file or the whole suite past the rule; with --checks it runs the project's checks alone (.conveyor/checks.sh,
# which the loop runs at the Test step too): no test file, though the changed engine files' unit cases among them.
check 1 c1 2 'bash .conveyor/test-changed.sh --file conveyor/tests/control.test.sh' 'a file through the hand-over is still a test run'
check 1 c1 2 'cd conveyor && bash ../.conveyor/test-changed.sh' 'the hand-over with no argument runs the whole suite'
check 1 c1 0 'bash .conveyor/test-changed.sh --checks' 'the hand-over with --checks runs the checks, no test file'
check 1 c1 0 'bash -n tests/a.test.sh' 'a syntax check does not run the test script'
check 1 c1 2 'bash -in tests/a.test.sh' 'interactive bash ignores the syntax-only flag'
check 1 c1 0 'pytest --version' 'a runner version query runs no tests'
for runner in 'python3 -m pytest' 'python -m pytest' 'npx vitest' 'pnpx jest' 'bunx pytest'; do
  check 1 c1 0 "$runner --version" 'the guard mistook a wrapped version query for a test run'
  check 1 c1 2 "$runner" 'the version exception must leave wrapped test runs blocked'
done
check 1 c1 2 'pytest --version && pytest' 'a version query must not excuse the next test run'
check 1 c1 0 'git status && ls conveyor' 'a command that runs no test is not this rule'
# Test commands the rule let run: a package test script, a Python test file, the unittest runner (as a pylib test
# file's header gives it: the guard read `unittest` after -S -m as no test), and the pack's test.full.
check 1 c1 2 'npm run test:files -- tests/one.test.mjs' 'a package test script is still a test run'
check 1 c1 2 'python3 tests/stream.test.py' 'a Python test file is still a test run'
check 1 c1 2 'python3 -S -m unittest conveyor/pylib/tests/test_testsel.py' 'python3 -m unittest is still a test run'
check 1 c1 2 'bash .conveyor/full-run.sh' "the pack's test.full is still a test run"
check 1 c1 0 'npm run build' 'a package script that is no test is not this rule'
# A line of node -e text is no option: the rule read its `--test` line as node's test runner.
check 1 c1 0 "node -e \$'1\\n--test'" 'node -e text that holds a --test line runs no test'
check 0 c1 0 'bash conveyor/conveyor.test.sh rerun' 'with the rule off a named case runs'
check 0 c1 0 'bash .conveyor/test-file.sh conveyor/tests/control.test.sh' 'with the rule off a file runs through the one-file runner'
check 0 c1 0 'node --max-old-space-size=4096 --test tests/one.test.mjs' 'with the rule off a named test file runs'
check 1 '' 0 'bash conveyor/conveyor.test.sh rerun' 'outside a card session (the owner, the Foreman) tests are not this rule'
# The pack loop used to refuse the same checks-only call a second time.
echo '{"test":{"changed":".conveyor/test-changed.sh"}}' > "$T/p/.conveyor/project.json"
check 1 c1 0 'bash .conveyor/test-changed.sh --checks' 'pack membership must not turn checks into tests'
check 1 c1 2 'bash .conveyor/test-changed.sh --file tests/a.test.sh' 'the listed runner still runs a file'
for cmd in 'pytest tests/a.py; pytest --version' 'bash conveyor/tests/control.test.sh && bash .conveyor/test-changed.sh --checks'; do
  echo 4000 > "$T/state/c1-s$((N + 1))_.testsec"
  check 0 c1 2 "$cmd" 'a trailing non-test must not erase an earlier test from the budget' 'over its test budget'
done
# Bug it catches (#4527): the default session test budget stayed at 3600 CPU s or ignored test.sessionBudget.
echo '{}' > "$T/p/.conveyor/project.json"
echo 1201 > "$T/state/c1-s$((N + 1))_.testsec"
check 0 c1 2 'pytest tests/a.py' 'with no test.sessionBudget, 1201 CPU s must be refused at the 1200 default' 'over its test budget of 1200 CPU s'
echo 1199 > "$T/state/c1-s$((N + 1))_.testsec"
check 0 c1 0 'pytest tests/a.py' 'with no test.sessionBudget, 1199 CPU s must run under the 1200 default'
echo '{"test":{"sessionBudget":3600}}' > "$T/p/.conveyor/project.json"
echo 1201 > "$T/state/c1-s$((N + 1))_.testsec"
check 0 c1 0 'pytest tests/a.py' 'with test.sessionBudget 3600, 1201 CPU s must run'
exit $FAIL
