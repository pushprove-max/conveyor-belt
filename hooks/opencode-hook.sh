#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -uo pipefail
if [ "${1:-}" = state ]; then
  [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || exit 0
  hook=$(cat 2>/dev/null) || exit 0
  parsed=$(jq -r '
    def line: (. // "" | strings) | gsub("[\t\r\n]"; " ");
    def valid_sid:
      if . == null or . == "" then ""
      elif type == "string" and (test("[\t\r\n]") | not) then .
      else error("bad session_id") end;
    def valid_pid:
      if . == null then ""
      elif (tostring | test("^[1-9][0-9]*$")) then tostring
      else "" end;
    def valid_rev:
      if . == null then ""
      elif (type == "number" and floor == . and . >= 1) then tostring
      else "" end;
    select(type == "object") |
    (.state // "" | strings) as $s |
    select($s != "") |
    "\($s)\n\(.detail | line)\n\(.session_id | valid_sid)\n\(if .start == true then "1" else "0" end)\n\(if .stop == true then "1" else "0" end)\n\(.session_pid | valid_pid)\n\(.note | line)\n\(if (.prompt | type) == "object" then (.prompt | tojson) else "" end)\n\(.clearPrompt | line)\n\(.clearPromptKind | line)\n\(.promptRev | valid_rev)"
  ' <<<"$hook" 2>/dev/null) || exit 0
  {
    IFS= read -r state
    IFS= read -r detail
    IFS= read -r sid
    IFS= read -r start
    IFS= read -r stop
    IFS= read -r pid
    IFS= read -r note
    IFS= read -r prompt_json
    IFS= read -r clear_prompt
    IFS= read -r clear_prompt_kind
    IFS= read -r prompt_rev || true
  } <<<"$parsed"
  [ -n "${state:-}" ] || exit 0
  [ -z "${pid:-}" ] || export CONVEYOR_FOREMAN_SESSION_PID=$pid
  hook_dir=${BASH_SOURCE[0]%/*}
  [ "$hook_dir" != "${BASH_SOURCE[0]}" ] || hook_dir=.
  args=()
  [ -z "${sid:-}" ] || args+=(--session "$sid")
  [ "${start:-0}" != 1 ] || args+=(--start)
  [ "${stop:-0}" != 1 ] || args+=(--stop)
  [ -z "${note:-}" ] || args+=(--note "$note")
  [ -z "${prompt_json:-}" ] || args+=(--prompt "$prompt_json")
  [ -z "${clear_prompt:-}" ] || args+=(--clear-prompt "$clear_prompt")
  [ -z "${clear_prompt_kind:-}" ] || args+=(--clear-prompt-kind "$clear_prompt_kind")
  [ -z "${prompt_rev:-}" ] || args+=(--prompt-rev "$prompt_rev")
  CONVEYOR_INTERACTIVE_CLI=opencode command bash "$hook_dir/term-state.sh" set "${args[@]}" "$state" "${detail:-}" >/dev/null 2>&1 || true
  if [ -z "${CONVEYOR_CARD:-}" ] && [[ $state == working || $state == idle || $state == clear ]]; then
    aw_rt=${CB_BROWSER_STATE_DIR:-${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/conveyor-browser}}
    aw_rt=${aw_rt:-/tmp/cb-$UID}
    if [ -d "$aw_rt/autowatch/pending" ]; then
      bash "$hook_dir/../conveyor/browser/auto-watch.sh" --check-pending <<<"$hook" >/dev/null 2>&1 || true
    fi
  fi
  exit 0
fi
pass() { exit 0; }
deny() {
  jq -cn --arg reason "$1" '{decision:"deny", reason:$reason}'
  exit 2
}
hook=$(cat)
pid=$(jq -r '.session_pid // empty' <<<"$hook") || pass
if [[ $pid =~ ^[1-9][0-9]*$ ]]; then
  export CONVEYOR_FOREMAN_SESSION_PID=$pid
fi
export CONVEYOR_INTERACTIVE_CLI=opencode
. "${BASH_SOURCE[0]%/*}/interactive.sh"

case ${1:-} in
  start)
    hook=$(jq -c '.source = "startup"' <<<"$hook") || pass
    context start
    ;;
  prompt) context words ;;
  check) check ;;
  drain) drain ;;
  pretool)
    tool=$(jq -r '.tool_name // empty | strings' <<<"$hook")
    case $tool in
      Bash)
        guard_payload=$(bash_guard_payload) || deny "Could not read Bash payload."
        if ! guard_out=$(run_shared_guards Bash "$guard_payload"); then
          deny "${guard_out:-Refused by Conveyor guard.}"
        fi
        hook=$guard_payload
        if [ -n "$guard_out" ]; then
          hook=$(jq -c --argjson ti "$guard_out" '.tool_input = $ti' <<<"$hook") || deny "Could not apply rewritten tool input."
        fi
        if ! reply=$(filing_hook filing); then
          deny "${reply:-The filing check failed.}"
        fi
        note=''
        if [ -n "$reply" ]; then
          if ! refusal=$(jq -sr '[.[] | objects |
            select((.hookSpecificOutput.permissionDecision // .decision) | IN("deny", "block")) |
            (.hookSpecificOutput.permissionDecisionReason // .reason // "Filing refused.")] | first // empty' <<<"$reply" 2>/dev/null); then
            deny "${reply:-The filing check returned unreadable output.}"
          fi
          [ -z "$refusal" ] || deny "$refusal"
          note=$(jq -sr '[.[] | objects | .hookSpecificOutput.additionalContext, .systemMessage]
            | map(strings | select(length > 0)) | first // empty' <<<"$reply" 2>/dev/null) || note=''
        fi
        if [ -n "$guard_out" ] || [ -n "$note" ]; then
          jq -cn --argjson ti "${guard_out:-null}" --arg note "$note" '
            {decision:"allow"}
            + (if $ti != null then {updatedInput:$ti} else {} end)
            + (if $note != "" then {systemMessage:$note} else {} end)'
        fi
        ;;
      Edit | Write | MultiEdit)
        guard_payload=$(edit_guard_payload) || deny "Could not read $tool payload."
        if ! guard_out=$(run_shared_guards "$tool" "$guard_payload"); then
          deny "${guard_out:-Refused by Conveyor guard.}"
        fi
        if [ -n "$guard_out" ]; then
          deny "conveyor: a shared guard rewrote this $tool call, and only a command's rewrite can be applied here: refused"
        fi
        if [ -z "${CONVEYOR_CARD:-}" ] && { [ -n "${CB_BROWSER_URL:-}" ] || [ -n "${TMUX_PANE:-}" ]; } \
            && ! jq -e '.posttool_html == true' <<<"$hook" >/dev/null 2>&1; then
          bash "${here:?}/../browser/auto-watch.sh" --after-pretool <<<"$hook" >/dev/null 2>&1 || true
        fi
        ;;
      patch | apply_patch)
        if ! guard_out=$(run_patch_guards); then
          deny "${guard_out:-Refused by Conveyor guard.}"
        fi
        if [ -z "${CONVEYOR_CARD:-}" ] && { [ -n "${CB_BROWSER_URL:-}" ] || [ -n "${TMUX_PANE:-}" ]; } \
            && ! jq -e '.posttool_html == true' <<<"$hook" >/dev/null 2>&1; then
          bash "${here:?}/../browser/auto-watch.sh" --after-pretool <<<"$hook" >/dev/null 2>&1 || true
        fi
        ;;
    esac
    ;;
  posttool)
    tool=$(jq -r '.tool_name // empty | strings' <<<"$hook")
    if [ "$tool" = Bash ]; then
      ev=PostToolUse
      if jq -e '.error != null and .error != false and .error != ""' <<<"$hook" >/dev/null 2>&1; then
        ev=PostToolUseFailure
      fi
      if ! resolved=$(bash_guard_payload "$ev"); then
        printf '%s\n' "The post-filing hold check failed. Check and hold any issues you filed in Conveyor."
        exit 0
      fi
      hook=$resolved
      if reply=$(filing_hook filed); then
        if [ -n "$reply" ]; then
          jq -sr '[.[] | objects | .reason, .hookSpecificOutput.additionalContext, .systemMessage]
            | map(strings | select(length > 0)) | first // empty' <<<"$reply" 2>/dev/null || printf '%s\n' "$reply"
        fi
      else
        printf '%s\n' "${reply:-The post-filing hold check failed. Check and hold any issues you filed in Conveyor.}"
      fi
    fi
    bash "${here:?}/../browser/auto-watch.sh" <<<"$hook" >/dev/null 2>&1 || true
    ;;
  wait)
    foreman "${sid:?}" || pass
    export CONVEYOR_NO_NOTIFY=1
    exec bash "${here:?}/waiter.sh" <<<"$hook"
    ;;
  ack|requeue)
    if [ "$1" = requeue ]; then
      file=$PENDING/opencode-relay-$EPOCHSECONDS-$$
      mkdir -p "$PENDING" && jq -er '.wake | strings | select(length > 0)' <<<"$hook" > "$file.tmp" &&
        mv "$file.tmp" "$file.wake" || exit 1
      printf '%s\n' "$file.wake"
    fi
    rm -f "$PENDING"/*.wake.sent-"$sid.$CONVEYOR_FOREMAN_SESSION_PID"
    ;;
esac
