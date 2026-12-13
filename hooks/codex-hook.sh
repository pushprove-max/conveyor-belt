#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -uo pipefail
event=${1:-}
pass() {
  echo '{}'
  exit 0
}
hook=$(cat)
export CONVEYOR_INTERACTIVE_CLI=codex
. "${BASH_SOURCE[0]%/*}/interactive.sh"

case $event in
  SessionStart | UserPromptSubmit)
    action=start
    if [ "$event" = SessionStart ]; then
      hook=$(jq -c '.source //= "startup"' <<<"$hook") || pass
    else
      action=words
    fi
    context "$action" | jq -Rs --arg event "$event" 'rtrimstr("\n") | if length > 0 then
      {hookSpecificOutput:{hookEventName:$event,additionalContext:.}} else {} end'
    ;;
  PreToolUse)
    jq -e '.tool_name == "Bash"' <<<"$hook" >/dev/null || pass
    if ! reply=$(filing_hook filing); then
      jq -cn --arg reason "${reply:-The filing check failed.}" '{hookSpecificOutput:{
        hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$reason}}'
    else
      jq -cs 'first(.[] | objects) // {}' <<<"$reply" || pass
    fi
    ;;
  PostToolUse)
    if jq -e '.tool_name == "Bash"' <<<"$hook" >/dev/null; then
      filing_hook filed >/dev/null
    fi
    check
    pass
    ;;
  Stop)
    check
    jq -e '.stop_hook_active == false' <<<"$hook" >/dev/null || pass
    drain | jq -Rs 'rtrimstr("\n") | if length > 0 then {decision:"block",reason:.} else {} end'
    ;;
  *) pass ;;
esac
