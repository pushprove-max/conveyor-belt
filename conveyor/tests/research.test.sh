#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: research lane.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A stale research model used to reach the lane settings and fail only when Claude started.
t_researchmodel() {
  local out models
  setup '[]'
  tune '.lanes.research = {model:"claude-stale", effort:"medium"}'
  models=$(jq -r '.models.allowed.claude | join(", ")' "$R/.conveyor/project.json")
  out=$(loop lane research create 2>&1) && fail "lane research create accepted claude-stale"
  [[ $out == *"the research lane's model claude-stale is not one of the models in force ($models)"* ]] \
    || fail "lane research create did not name claude-stale and the Claude models ($models): $out"
  [ ! -e "$R-research" ] || fail "lane research create made a worktree for claude-stale"
}
