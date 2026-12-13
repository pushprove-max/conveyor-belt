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
if [ "$event" = PreInvocation ]; then
  jq -e '.invocationNum == 0' <<<"$input" >/dev/null || pass
fi
cwd=$(jq -er '.cwd | strings | select(length > 0)' <<<"$input") || pass
main=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || pass
main=${main%/.git}
[ -f "$main/.conveyor/project.json" ] || pass
sid=$(jq -er '.conversationId | strings | select(length > 0)' <<<"$input") || pass
here=$(cd "${BASH_SOURCE[0]%/*}/../conveyor/foreman" && pwd -P) || pass
cd "$cwd" || pass
export CONVEYOR_MAIN=$main CONVEYOR_HOOK=1 CLAUDE_PROJECT_DIR=$main
. "$here/lib.sh"
session_pid

check() { bash "$here/waiter.sh" --check <<<"$hook" >/dev/null 2>&1; }

# A Stop waiter relays its own wakes. A held waiter leaves them for this hook.
drain() (
  local pid owner name
  foreman "$sid" && [ -d "$PENDING" ] || return 0
  exec 9>>"$FD/claim.lock" && lockturn || return 0
  trap lockfree EXIT
  foreman "$sid" || return 0
  if read -r pid _ _ owner 2>/dev/null < "$FD/waiter.pid" && [ "$owner" = "$sid" ] &&
    waiter_matches "$pid" && ! held "$pid"; then return 0; fi
  while IFS= read -r -d '' name; do
    cat "$PENDING/$name" && rm -f "$PENDING/$name"
  done < <(bash "$here/waiter.sh" --pending "$sid")
)

hook=$(jq -c '{session_id:.conversationId, cwd, transcript_path:.transcriptPath, source:"startup",
  prompt:(.lastUserInput // "" | if test("^\\s*take\\s+on\\s+(the\\s+)?foreman\\s+role[\\s.!]*$";"i")
    then "you are the foreman" else . end),
  tool_name:"Bash", tool_use_id:.toolCall.id, tool_input:{command:.toolCall.args.CommandLine},
  tool_response:.toolResponse}' <<<"$input") || pass
case $event in
  SessionStart | PreInvocation)
    action=start
    [ "$event" = SessionStart ] || action=words
    reply=$(bash "$here/foreman.sh" "$action" <<<"$hook")
    check
    {
      jq -r '[.hookSpecificOutput.additionalContext, .systemMessage] | map(strings | select(length > 0)) | first // empty' <<<"$reply"
      [ "$action" != words ] || drain
    } | jq -Rs 'rtrimstr("\n") | if length > 0 then {injectSteps:[{systemMessage:{systemMessage:.}}]} else {} end'
    ;;
  PreToolUse | PostToolUse)
    if jq -e '.toolCall.name == "run_command" and (.toolCall.args.CommandLine | strings | length > 0)' <<<"$input" >/dev/null; then
      if [ "$event" = PreToolUse ]; then
        if ! reply=$(bash "$here/filing-hook.sh" filing <<<"$hook"); then
          jq -cn --arg reason "${reply:-The filing check failed.}" '{decision:"deny", reason:$reason}'
          exit 0
        fi
        jq -ce '(.hookSpecificOutput.permissionDecision // .decision) as $d |
          select($d == "deny" or $d == "block") |
          {decision:"deny", reason:(.hookSpecificOutput.permissionDecisionReason // .reason // "Filing refused.")}' <<<"$reply" && exit 0
      else
        bash "$here/filing-hook.sh" filed <<<"$hook" >/dev/null
      fi
    fi
    [ "$event" != PostToolUse ] || check
    pass
    ;;
  Stop)
    check
    jq -e '.continuationActive == false and .terminationReason == "NO_TOOL_CALL"' <<<"$input" >/dev/null || pass
    drain | jq -Rs 'rtrimstr("\n") | if length > 0 then {decision:"continue",reason:.} else {decision:""} end'
    ;;
  *) pass ;;
esac
