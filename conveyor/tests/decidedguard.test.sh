#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: card-session writes refused by conveyor/guards/decided-write-guard.sh, including <card>.decided and
# <card>.answered marks and MultiEdit per-edit edits[].file_path payloads.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# #3041 E3 of its review. Bug it catches: a card session's Write of another card's <card>.answered mark was let
# through by the card sessions' hook (conveyor/guards/decided-write-guard.sh), as only <card>.decided was refused.
t_decideansweredhook() {
  local p out rc h=$SRC/guards/decided-write-guard.sh
  for p in /x/conveyor-cards/c1-belt-7.answered /x/conveyor-cards/c1-belt-7.ANSWERED /x/conveyor-cards/c1-belt-7.decided; do
    out=$(jq -cn --arg p "$p" '{tool_name: "Write", tool_input: {file_path: $p, content: ""}}' | bash "$h" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == BLOCKED:* ]] || fail "the hook let a Write of $p through: exit $rc: $out"
  done
  out=$(jq -cn '{tool_name: "Write", tool_input: {file_path: "/x/conveyor-cards/c1-belt-7/a.answered.txt", content: ""}}' | bash "$h" 2>&1) \
    || fail "the hook refused a Write of /x/conveyor-cards/c1-belt-7/a.answered.txt, no mark: $out"
}

# Bug (#3787): decided-write-guard.sh read only top-level tool_input.file_path, so MultiEdit calls with a benign
# top-level path and a per-edit edits[].file_path targeting .decided or .answered bypassed it.
t_multieditdecided() {
  local h=$SRC/guards/decided-write-guard.sh p out rc d=$T/$CASE
  for p in /x/c1.decided /x/c1.ANSWERED /x/sub/../c1.decided; do
    out=$(jq -cn --arg p "$p" '{tool_name:"MultiEdit",tool_input:{file_path:"/x/a.txt",edits:[{file_path:$p,old_string:"",new_string:""}]}}' | bash "$h" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == BLOCKED:* ]] || fail "decided-write-guard let MultiEdit per-edit $p through: exit $rc: $out"
  done
  for p in \
    '{"tool_name":"MultiEdit","tool_input":{"file_path":"/x/a.txt","edits":[{"file_path":"","old_string":"","new_string":""}]}}' \
    '{"tool_name":"MultiEdit","tool_input":{"edits":[{"file_path":"/x/c1.decided","old_string":"","new_string":""}]}}' \
    '{"tool_name":"MultiEdit","tool_input":{"file_path":"/x/a.txt","edits":"bad"}}' \
    'not json'; do
    out=$(bash "$h" <<<"$p" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == BLOCKED:* ]] || fail "decided-write-guard accepted malformed payload $p: exit $rc: $out"
  done
  out=$(jq -cn '{tool_name:"MultiEdit",tool_input:{file_path:"/x/a.txt",edits:[{old_string:"1",new_string:"2"},{file_path:"/x/b.txt",old_string:"1",new_string:"2"}]}}' | bash "$h" 2>&1) \
    || fail "decided-write-guard refused benign MultiEdit with per-edit file_path: $out"
  mkdir -p "$d/guards"
  cp "$h" "$d/guards/decided-write-guard.sh"
  out=$(jq -cn '{tool_name:"Write",tool_input:{file_path:"/x/a.txt",content:""}}' | bash "$d/guards/decided-write-guard.sh" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == BLOCKED:*edit-payload.sh* ]] \
    || fail "decided-write-guard did not fail closed without edit-payload.sh: exit $rc: $out"
}
