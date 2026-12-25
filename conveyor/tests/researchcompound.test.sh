#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=researchcompound \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A pipeline that feeds a cloned script to a shell used to fail the command text check.
t_researchcompound() {
  local out cmd='git clone https://example.com/repo.git reports/research/x && { cat reports/research/x/run.sh; } | sh'
  setup '[]'
  local -x CLAUDE_CODE_SHELL=$SRC/lanes/research-bash CONVEYOR_RESEARCH_REPORTS=$R/reports/research
  mkdir -p "$CONVEYOR_RESEARCH_REPORTS"
  out=$(jq -cn --arg d "$R" --arg c "$cmd" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}' |
    bash "$SRC/lanes/research.sh" guard) || fail "guard failed for $cmd"
  [ -z "$out" ] || fail "guard refused $cmd: $out"
}
