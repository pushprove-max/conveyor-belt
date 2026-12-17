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
if [ "$event" = SessionStart ] || [ "$event" = PreInvocation ]; then
  jq -e --arg event "$event" --arg root "${ANTIGRAVITY_ROOT_CONVERSATION_ID:-}" '
    ($event == "SessionStart" or .invocationNum == 0) and
    ((.parentConversationId // "") == "") and
    ($root == "" or $root == .conversationId) and
    ((.rootConversationId // "") == "" or .rootConversationId == .conversationId)
  ' <<<"$input" >/dev/null || pass
fi
hook=$(jq -c '{session_id:.conversationId, cwd, transcript_path:.transcriptPath, source:"startup",
  prompt:.lastUserInput, tool_name:"Bash", tool_use_id:.toolCall.id,
  tool_input:{command:.toolCall.args.CommandLine, run_in_background:(.toolCall.args.IsDaemon == true)},
  tool_response:.toolResponse}' <<<"$input") || pass
[ -n "$hook" ] || pass
export CONVEYOR_INTERACTIVE_CLI=agy
. "${BASH_SOURCE[0]%/*}/interactive.sh"
native_hook() {
  bash "${here:?}/foreman.sh" native "$event" "${sid:?}" <<<"$hook"
}
case $event in
  SessionStart | PreInvocation)
    action=start
    if [ "$event" = SessionStart ]; then
      if [[ ${ANTIGRAVITY_APP_DATA_DIR:-} == /* && -d $ANTIGRAVITY_APP_DATA_DIR ]]; then
        python3 -IS - <<'PY' || echo "Could not register the Antigravity data directory for the Board." >&2
import fcntl
import json
import os
import tempfile
import time
from pathlib import Path

folder = Path(os.environ["ANTIGRAVITY_APP_DATA_DIR"]).resolve(strict=True)
state = Path(os.getenv("XDG_STATE_HOME") or Path.home() / ".local/state") / "conveyor"
state.mkdir(mode=0o700, parents=True, exist_ok=True)
registry = state / "agy-data-dirs.json"
repair = f"Repair or delete {registry}, then start a new Antigravity session."
# Concurrent starts must keep each other's entries while the Board reads without a lock.
with registry.with_suffix(".lock").open("a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        entries = json.loads(registry.read_text())
    except FileNotFoundError:
        entries = {}
    except ValueError as error:
        raise SystemExit(f"Invalid registry data ({error}). {repair}") from error
    if not isinstance(entries, dict):
        raise SystemExit(f"Expected a registry object. {repair}")
    now = int(time.time())
    recent = {str(folder): now}
    for path, seen in entries.items():
        if type(seen) is not int or not os.path.isabs(path):
            raise SystemExit(f"Invalid registry entry. {repair}")
        if now - 30 * 86400 <= seen <= now:
            recent.setdefault(path, seen)
    newest = sorted(recent.items(), key=lambda item: item[1], reverse=True)
    with tempfile.NamedTemporaryFile(dir=state, mode="w", delete=False) as tmp:
        json.dump(dict(newest[:32]), tmp)
    os.replace(tmp.name, registry)
PY
      fi
      same_process_holder && pass
    else
      action=words
    fi
    context "$action" | jq -Rs 'rtrimstr("\n") | if length > 0 then {injectSteps:[{systemMessage:{systemMessage:.}}]} else {} end'
    ;;
  PreToolUse | PostToolUse)
    filed_msg=''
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
        if reply=$(filing_hook filed); then
          filed_msg=$(jq -sr '[.[] | objects | .reason, .hookSpecificOutput.additionalContext, .systemMessage]
            | map(strings | select(length > 0)) | first // empty' <<<"$reply" 2>/dev/null) || filed_msg=$reply
        else
          filed_msg=${reply:-The post-filing hold check failed. Check and hold any issues you filed in Conveyor.}
        fi
      fi
    fi
    if [ "$event" = PostToolUse ]; then
      if foreman "$sid" && native_hook; then check; fi
      if [ -n "$filed_msg" ]; then
        jq -cn --arg msg "$filed_msg" '{injectSteps:[{systemMessage:{systemMessage:$msg}}]}'
        exit 0
      fi
    fi
    pass
    ;;
  Stop)
    jq -e '.continuationActive == false and .terminationReason == "NO_TOOL_CALL"' <<<"$input" >/dev/null || pass
    foreman "$sid" && repair=$(native_hook) && [ -n "$repair" ] || pass
    jq -cn --arg reason "$repair" '{decision:"continue",reason:$reason}'
    ;;
  *) pass ;;
esac
