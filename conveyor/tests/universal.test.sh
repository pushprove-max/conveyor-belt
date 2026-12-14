#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The brief is prose. An external pack must not get this checkout's commands.
t_universalrules() {
  setup '[]'
  local rules
  fx_in 'CARDCTL="{}" cardrules "{}"'
  rules=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] || fail "could not read the fixture card rules: $rules"
  [[ $rules != *conveyor/conveyor.test.sh* && $rules != *'conveyor.sh run'* && $rules != *'conveyor.sh serve'* ]] \
    || fail "external card got local test or loop commands"
  [[ $rules == *"project pack's configured test command"* ]] || fail "card lacks the pack test instruction"
}

# Missing project rules must remove npm advice without disabling the heap cap.
t_universalheap() {
  local root=$T/$CASE/project hook=$SRC/../.claude/hooks/bash-guardrails.sh cmd msg rc
  git init -q "$root" && mkdir -p "$root/sub" "$root/.claude/rules" || fail "fixture setup"
  local CLAUDE_PROJECT_DIR=$root AGENT_KIND=codex
  export CLAUDE_PROJECT_DIR AGENT_KIND
  for cmd in 'node --test a.js' 'node --max-old-space-size=8192 --test a.js' 'node --test a.js && node --test b.js'; do
    [[ $cmd != *'&&'* ]] || AGENT_KIND=claude
    rc=0
    msg=$(cd "$root/sub" && bash "$hook" <<<"{\"tool_input\":{\"command\":\"$cmd\"}}" 2>&1) || rc=$?
    [[ $rc == 2 && $msg == *--max-old-space-size=4096* && $msg != *npm* && $msg != *tests.md* ]] \
      || fail "$cmd expected heap guidance alone, got $rc $msg"
  done
  touch "$root/.claude/rules/tests.md" || fail "fixture rules"
  rc=0
  msg=$(cd "$root/sub" && bash "$hook" <<<"{\"tool_input\":{\"command\":\"$cmd\"}}" 2>&1) || rc=$?
  [[ $rc == 2 && $msg == *'npm run test:files'* && $msg == *'.claude/rules/tests.md'* ]] \
    || fail "$cmd missed the root rules from a subdirectory, got $rc $msg"
}
