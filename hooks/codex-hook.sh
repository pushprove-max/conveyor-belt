#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -uo pipefail
event=${1:-}
pass() {
  echo '{}'
  exit 0
}
deny_codex() {
  jq -cn --arg reason "$1" '{hookSpecificOutput:{
    hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$reason}}'
  exit 0
}
hook=$(cat)
export CONVEYOR_INTERACTIVE_CLI=codex
. "${BASH_SOURCE[0]%/*}/interactive.sh"

case $event in
  SessionStart | UserPromptSubmit)
    action=start
    if [ "$event" = SessionStart ]; then
      hook=$(jq -ce '.source //= "startup" |
        select(.agent_id == null and .parent_session_id == null and
          (.source | IN("startup", "resume", "clear", "compact")))' <<<"$hook") || pass
      # The hook reads a pipe even when the Codex session owns a terminal.
      read -r tty cli args < <(ps -ww -o tty= -o args= -p "$CONVEYOR_FOREMAN_SESSION_PID") || pass
      case ${cli##*/} in
        codex | codex-*)
          # Stop at the first positional word so prompt text cannot become a subcommand.
          read -ra words <<<"$args"
          for ((i=0; i<${#words[@]}; i++)); do
            case ${words[i]} in
              exec | e | --non-interactive) pass ;;
              -- | -) break ;;
              -c | --config | --enable | --disable | --remote | --remote-auth-token-env | --env | \
              -i | --image | -m | --model | --local-provider | -p | --profile | -s | --sandbox | \
              -C | --cd | --add-dir | -a | --ask-for-approval) ((++i)) ;;
              -*) ;;
              *) break ;;
            esac
          done
          # IDE and desktop sessions use app-server without a terminal.
          case $tty in '?' | '??') [[ ${words[i]:-} == app-server ]] || pass ;; esac
          ;;
      esac
    else
      action=words
    fi
    context "$action" | jq -Rs --arg event "$event" 'rtrimstr("\n") | if length > 0 then
      {hookSpecificOutput:{hookEventName:$event,additionalContext:.}} else {} end'
    ;;
  PreToolUse)
    tool=$(jq -r '.tool_name // empty | strings' <<<"$hook")
    case $tool in
      Bash)
        guard_payload=$(jq -c '
          def abs($d): if type == "string" and length > 0 and (startswith("/") | not) then ($d | rtrimstr("/")) + "/" + . else . end;
          .hook_event_name = "PreToolUse" |
          if (.tool_input | type) == "object" and (.tool_input.workdir | type) == "string" and (.tool_input.workdir | length) > 0 then
            .cwd = (.tool_input.workdir | abs(.cwd))
          else . end' <<<"$hook") || guard_payload=$hook
        if ! guard_out=$(run_shared_guards Bash "$guard_payload"); then
          deny_codex "${guard_out:-Refused by Conveyor guard.}"
        fi
        if [ -n "$guard_out" ]; then
          hook=$(jq -c --argjson ti "$guard_out" '.tool_input = $ti' <<<"$hook") || :
        fi
        if ! reply=$(filing_hook filing); then
          deny_codex "${reply:-The filing check failed.}"
        fi
        reply=$(jq -cs 'first(.[] | objects) // empty' <<<"$reply" 2>/dev/null) || reply=''
        if [ -n "$reply" ]; then
          printf '%s\n' "$reply"
        elif [ -n "$guard_out" ]; then
          jq -cn --argjson ti "$guard_out" '{hookSpecificOutput:{
            hookEventName:"PreToolUse",permissionDecision:"allow",updatedInput:$ti}}'
        else
          pass
        fi
        ;;
      Edit | Write | MultiEdit)
        guard_payload=$(jq -c '
          def abs($d): if type == "string" and length > 0 and (startswith("/") | not) then ($d | rtrimstr("/")) + "/" + . else . end;
          (.cwd // "") as $d | .hook_event_name = "PreToolUse" |
          if (.tool_input | type) == "object" then
            .tool_input |= (
              (if .file_path != null then .file_path |= abs($d) else . end) |
              (if (.edits | type) == "array" then .edits |= map(if type == "object" and .file_path != null then .file_path |= abs($d) else . end) else . end)
            )
          else . end' <<<"$hook") || deny_codex "Could not read $tool payload."
        if ! guard_out=$(run_shared_guards "$tool" "$guard_payload"); then
          deny_codex "${guard_out:-Refused by Conveyor guard.}"
        fi
        pass
        ;;
      apply_patch)
        patch_calls=$(node --input-type=module -e '
          import { readFileSync } from "node:fs"
          import { pathToFileURL } from "node:url"
          try {
            const { patchcalls } = await import(pathToFileURL(process.argv[1]).href)
            const h = JSON.parse(readFileSync(0, "utf8"))
            const a = h.tool_input && typeof h.tool_input === "object" ? h.tool_input : {}
            const raw = a.command ?? a.input ?? a.patch
            for (const [t, ti] of patchcalls(raw, h.cwd || process.cwd())) {
              process.stdout.write(JSON.stringify({
                session_id: h.session_id, cwd: h.cwd, hook_event_name: "PreToolUse",
                tool_name: t, tool_input: ti
              }) + "\n")
            }
          } catch (e) {
            process.stderr.write((e && e.message ? e.message : String(e)) + "\n")
            process.exit(1)
          }
        ' "${here:?}/../opencode/screen.mjs" <<<"$hook" 2>&1) || deny_codex "${patch_calls:-Could not read apply_patch payload.}"
        while IFS= read -r item; do
          [ -n "$item" ] || continue
          item_tool=$(jq -r '.tool_name' <<<"$item")
          if ! guard_out=$(run_shared_guards "$item_tool" "$item"); then
            deny_codex "${guard_out:-Refused by Conveyor guard.}"
          fi
        done <<<"$patch_calls"
        pass
        ;;
      *) pass ;;
    esac
    ;;
  PostToolUse)
    reply=''
    if jq -e '.tool_name == "Bash"' <<<"$hook" >/dev/null; then
      if ! reply=$(filing_hook filed); then
        reply=$(jq -cn --arg reason "${reply:-The post-filing hold check failed. Check and hold any issues you filed in Conveyor.}" \
          '{decision:"block",reason:$reason}')
      fi
    fi
    check
    jq -cs 'first(.[] | objects) // {}' <<<"$reply" || pass
    ;;
  Stop)
    check
    jq -e '.stop_hook_active == false' <<<"$hook" >/dev/null || pass
    drain | jq -Rs 'rtrimstr("\n") | if length > 0 then {decision:"block",reason:.} else {} end'
    ;;
  *) pass ;;
esac
