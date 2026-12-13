#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Interactive Antigravity hooks are synchronous. Only the event reply goes to stdout.
set -uo pipefail
event=${1:-}
pass() {
  case $event in
    Stop) echo '{"decision":""}' ;;
    PreToolUse) echo '{"decision":"allow"}' ;;
    *) echo '{}' ;;
  esac
  exit 0
}
input=$(cat)
# A print-mode resume belongs to the existing holder. Keep its filing checks.
if [ "${CONVEYOR_AGY_RESUME:-}" = 1 ] && [ "$event" != PreToolUse ] && [ "$event" != PostToolUse ]; then pass; fi
if [ "$event" = SessionStart ] || [ "$event" = PreInvocation ]; then
  jq -e --arg event "$event" --arg root "${ANTIGRAVITY_ROOT_CONVERSATION_ID:-}" '
    ($event == "SessionStart" or .invocationNum == 0) and
    ((.parentConversationId // "") == "") and
    ($root == "" or $root == .conversationId) and
    ((.rootConversationId // "") == "" or .rootConversationId == .conversationId)
  ' <<<"$input" >/dev/null || pass
fi
hook=$(jq -c '{session_id:.conversationId, cwd, transcript_path:.transcriptPath, source:"startup",
  prompt:.lastUserInput, tool_name:"Bash", tool_use_id:.toolCall.id, tool_input:{command:.toolCall.args.CommandLine},
  tool_response:.toolResponse}' <<<"$input") || pass
[ -n "$hook" ] || pass
export CONVEYOR_INTERACTIVE_CLI=agy
. "${BASH_SOURCE[0]%/*}/interactive.sh"
idle=$FD/agy-idle
holder="$CONVEYOR_FOREMAN_SESSION_PID ${sid:?}"
if [ "${CONVEYOR_AGY_RESUME:-}" != 1 ] && [ -f "$idle" ] && [ "$(<"$idle")" = "$holder" ]; then
  rm -f "$idle"
fi
agy_idle() {
  foreman "$sid" && printf '%s\n' "$holder" > "$idle"
  return 0
}
case $event in
  SessionStart | PreInvocation)
    action=start
    if [ "$event" = SessionStart ]; then
      same_process_holder && pass
    else
      action=words
    fi
    context "$action" | jq -Rs 'rtrimstr("\n") | if length > 0 then {injectSteps:[{systemMessage:{systemMessage:.}}]} else {} end'
    [ "$event" != SessionStart ] || agy_idle
    ;;
  PreToolUse | PostToolUse)
    if jq -e '.toolCall.name == "run_command" and (.toolCall.args.CommandLine | strings | length > 0)' <<<"$input" >/dev/null; then
      if [ "$event" = PreToolUse ]; then
        if ! reply=$(filing_hook filing); then
          jq -cn --arg reason "${reply:-The filing check failed.}" '{decision:"deny", reason:$reason}'
          exit 0
        fi
        jq -ce '(.hookSpecificOutput.permissionDecision // .decision) as $d |
          select($d == "deny" or $d == "block") |
          {decision:"deny", reason:(.hookSpecificOutput.permissionDecisionReason // .reason // "Filing refused.")}' <<<"$reply" && exit 0
      else
        filing_hook filed >/dev/null
      fi
    fi
    [ "$event" != PostToolUse ] || [ "${CONVEYOR_AGY_RESUME:-}" = 1 ] || check
    pass
    ;;
  Stop)
    check
    jq -e '.continuationActive == false and .terminationReason == "NO_TOOL_CALL"' <<<"$input" >/dev/null || pass
    wake=$(drain) || pass
    if [ -z "$wake" ]; then agy_idle; pass; fi
    jq -Rsc '{decision:"continue",reason:rtrimstr("\n")}' <<<"$wake"
    ;;
  *) pass ;;
esac
