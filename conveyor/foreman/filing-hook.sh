#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-hook.sh filing | filed -- the plugin's hook line for foreman.sh filing (PreToolUse, Bash) and filed
# (PostToolUse and PostToolUseFailure, Bash), run from the plugin copy itself (hooks/hooks.json). Nearly every Bash
# call files no issue, and for one the two have nothing to do, so this reads the hook's input whole and ends at once,
# printing nothing, when its command files no issue (files.jq, the test foreman.sh files makes): the shim's look for
# the project's engine, and the engine, never start. Any other input goes on to `shim.sh conveyor/foreman/foreman.sh
# <filing | filed>` whole, which tests it again with the engine's own files.jq. Both hooks of a call run this same
# copy, so a filing it lets through has its filed too. A filing hook for a command naming `testissue` goes on too: the
# engine reads it by its allowlist and checks that the fix issue it files has a Cause section (foreman.sh filing:
# pylib/foreman/filing_cause.py filing_read, issue_no_cause). So does one naming `card`: the engine's plan gate reads an
# `ask <project> card` (pylib/foreman/filing_plan.py). Successful issue edits also reach filed to refresh releases.
# In a Fast lane (CONVEYOR_LANE=fast or lanefastmain from lanefast.sh), every filing call reaches the
# engine so PreToolUse checks never depend on a command regex.
set -u
case ${1:-} in filing | filed) ;; *) echo "usage: filing-hook.sh filing | filed" >&2; exit 2 ;; esac
in=$(cat)
is_fast() {
  [ "${CONVEYOR_LANE:-}" = fast ] && return 0
  local lib="${BASH_SOURCE[0]%/*}/lanefast.sh" d
  # shellcheck source=lanefast.sh
  . "$lib" || { echo "conveyor: missing $lib" >&2; exit 2; }
  d=$(jq -r '(.cwd | strings) // empty' <<<"$in" 2>/dev/null)
  lanefastmain "${d:-$PWD}" >/dev/null
}
jq -e -f "${BASH_SOURCE[0]%/*}/files.jq" <<<"$in" >/dev/null 2>&1 \
  || { [ "$1" = filed ] && [[ $in == *PostToolUse* ]] && jq -e '.hook_event_name == "PostToolUse" and ((.tool_input.command // "") | gsub("\\\\\\n|[\"'\''\\\\]+"; "") | (test("\\bgh\\b") and test("\\bissue\\b") and test("\\bedit\\b")))' <<<"$in" >/dev/null 2>&1; } \
  || { [ "$1" = filing ] && jq -e '.tool_input.command // "" | test("testissue|\\bcard\\b")' <<<"$in" >/dev/null 2>&1; } \
  || { [ "$1" = filing ] && { [ "${CONVEYOR_LANE:-}" = research ] || is_fast; }; } || exit 0
exec "${BASH_SOURCE[0]%/*}/../../shim.sh" conveyor/foreman/foreman.sh "$1" <<<"$in"
