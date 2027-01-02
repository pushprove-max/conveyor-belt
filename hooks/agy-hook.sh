#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Interactive Antigravity hooks are synchronous. Only the event reply goes to stdout.
set -uo pipefail
event=${1:-}
agy_stop_mode=''
agy_is_top_level() {
  jq -e --arg event "${1:-}" --arg root "${ANTIGRAVITY_ROOT_CONVERSATION_ID:-}" '
    ($event != "PreInvocation" or .invocationNum == 0 or
      ((.invocationNum | type == "number" and floor == .) and .invocationNum > 0)) and
    ((.parentConversationId // "") == "") and
    ($root == "" or $root == .conversationId) and
    ((.rootConversationId // "") == "" or .rootConversationId == .conversationId)
  ' <<<"$input" >/dev/null
}
agy_emit_state() {
  if [ -n "${agy_transcript:-}" ]; then
    if [ "${1:-}" = --start ]; then
      shift
      emit_state --start --transcript "$agy_transcript" "$@"
    else
      emit_state --transcript "$agy_transcript" "$@"
    fi
  else
    emit_state "$@"
  fi
}
emit_state_top() {
  [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || return 0
  agy_is_top_level 2>/dev/null || return 0
  agy_emit_state "$@"
}
agy_tool_note() {
  jq -r '
    def basename: if type == "string" and length > 0 then (split("/") | last) else "" end;
    (.tool_name // "" | strings) as $t |
    (if (.tool_input | type) == "object" then .tool_input else {} end) as $ti |
    (if $t == "ask_question" then
      ((($ti.questions | arrays | first | objects | .header) // ($ti.questions | arrays | first | objects | .question) // "") | strings) as $q |
      if $q != "" then "Ask: \($q)" else "Ask" end
     elif $t == "Bash" then
      (($ti.command // "") | strings) as $c | if $c != "" then "Bash: \($c)" else "Bash" end
     elif ($t == "Edit" or $t == "Write" or $t == "MultiEdit" or $t == "Read") then
      (($ti.file_path // $ti.path // "") | basename) as $f |
      if $f != "" then "\($t): \($f)" else $t end
     else $t end) | gsub("[\t\r\n]+"; " ")
  ' <<<"$hook" 2>/dev/null || true
}
agy_question_prompt() {
  jq -c '
    def valid_tuid:
      if type == "string" and test("^[A-Za-z0-9._:-]{1,120}$") then . else "" end;
    (if (.tool_input | type) == "object" then .tool_input else {} end) as $ti |
    (if ($ti.questions | type) == "array" then $ti.questions else [] end) as $qs |
    def question:
      (if type == "object" then . else {} end) as $q |
      (if ($q.options | type) == "array" then $q.options else [] end) as $opts |
      {
        header: ($q.header // ""),
        body: ($q.question // ""),
        choices: (if ($opts | length) <= 12 then
          [$opts | to_entries[] |
            (if (.value | type) == "string" then {label: .value}
             elif (.value | type) == "object" then .value else {} end) as $opt |
            {id: ((.key + 1) | tostring), label: $opt.label, description: ($opt.description // "")}]
          | if all(.label | type == "string" and test("\\S")) then . else [] end
          else [] end),
        multiSelect: ($q.is_multi_select == true or $q.multiSelect == true or $q.multi_select == true or $q.multiple == true),
        allowOther: true
      };
    ($qs[0] | question) as $q |
    (.tool_use_id | valid_tuid) as $tuid |
    ($q | del(.header)) + {
      id: (if $tuid != "" then "agy:\($tuid)" else "" end),
      kind: "question", cli: "antigravity", command: "",
      title: (if $q.header != "" then $q.header else "Question" end)
    } |
    if ($qs | length) == 1 then .
    elif ($qs | length) >= 2 and ($qs | length) <= 4 then .choices = [] | .questions = ($qs | map(question))
    else .choices = [] end
  ' <<<"$hook" 2>/dev/null || true
}
pass() {
  case $event in
    Stop)
      case $agy_stop_mode in
        reactive) agy_emit_state --clear-prompt '*' --note "Running background task" working ;;
        canceled) agy_emit_state --clear-prompt '*' idle ;;
        normal|other) agy_emit_state --stop idle ;;
      esac
      echo '{"decision":""}'
      ;;
    PreToolUse) echo '{"decision":"allow"}' ;;
    *) echo '{}' ;;
  esac
  exit 0
}
input=$(cat)
if [ "$event" = SessionStart ] || [ "$event" = PreInvocation ] || [ "$event" = Stop ]; then
  agy_is_top_level "$event" || pass
fi
hook=$(jq -c --arg event "$event" '
  def abs($d): if type == "string" and length > 0 and (startswith("/") | not) then ($d | rtrimstr("/")) + "/" + . else . end;
  (.cwd // "") as $cwd | (.toolCall.name // "") as $raw |
  (if (.toolCall.args | type) == "object" then .toolCall.args else {} end) as $a |
  (if $raw == "run_command" then
     ["Bash", ({command:$a.CommandLine, run_in_background:($a.IsDaemon == true)}
       + (if ($a.Cwd | type) == "string" and ($a.Cwd | length) > 0 then {workdir:$a.Cwd} else {} end))]
   elif $raw == "write_to_file" or $raw == "write_file" then
     ["Write", {file_path:(($a.TargetFile // $a.Path) | abs($cwd)), content:($a.CodeContent // $a.Content)}]
   elif $raw == "replace_file_content" then
     ["Edit", {file_path:(($a.TargetFile // $a.Path) | abs($cwd)),
       old_string:($a.TargetContent // $a.Target), new_string:($a.ReplacementContent // $a.Replacement),
       replace_all:($a.AllowMultiple == true)}]
   elif $raw == "edit_file" then
     if ($a.Edits | type) == "array" and ($a.Edits | length) > 0 then
       ["MultiEdit", {file_path:(($a.Path // $a.TargetFile) | abs($cwd)),
         edits:[$a.Edits[] | objects | {old_string:(.Target // .TargetContent),
           new_string:(.Replacement // .ReplacementContent), replace_all:(.replace_all == true or .AllowMultiple == true)}]}]
     else
       ["Edit", {file_path:(($a.Path // $a.TargetFile) | abs($cwd)),
         old_string:($a.Target // $a.TargetContent), new_string:($a.Replacement // $a.ReplacementContent),
         replace_all:($a.replace_all == true or $a.AllowMultiple == true)}]
     end
   elif $raw == "multi_replace_file_content" then
     ["MultiEdit", {file_path:(($a.TargetFile // $a.Path) | abs($cwd)),
       edits:[($a.ReplacementChunks // $a.Edits // [])[] | objects | {old_string:(.TargetContent // .Target),
         new_string:(.ReplacementContent // .Replacement), replace_all:(.AllowMultiple == true or .replace_all == true)}]}]
   else [$raw, $a] end) as [$tool, $ti] |
  {session_id:.conversationId, cwd, transcript_path:.transcriptPath, source:"startup",
    hook_event_name:$event, prompt:.lastUserInput, tool_name:$tool, tool_use_id:.toolCall.id,
    tool_input:$ti, tool_response:.toolResponse} +
  (if (.error // .toolError) != null then {error:(.error // .toolError)} else {} end)
' <<<"$input") || pass
[ -n "$hook" ] || pass
agy_transcript=$(jq -r '.transcript_path // empty | strings | select(startswith("/") and (test("[\t\r\n]") | not))' <<<"$hook" 2>/dev/null) || agy_transcript=''
export CONVEYOR_INTERACTIVE_CLI=agy
. "${BASH_SOURCE[0]%/*}/interactive.sh"
native_hook() {
  if [ "${1:-}" = reactive ]; then
    CONVEYOR_FOREMAN_REACTIVE=1 bash "${here:?}/foreman.sh" native "$event" "${sid:?}" <<<"$hook"
  else
    bash "${here:?}/foreman.sh" native "$event" "${sid:?}" <<<"$hook"
  fi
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
      agy_emit_state --start idle
    elif jq -e '.invocationNum == 0' <<<"$input" >/dev/null; then
      agy_emit_state --clear-prompt '*' working
      action=words
    else
      agy_emit_state working
      foreman "$sid" && repair=$(native_hook reactive) && [ -n "$repair" ] || pass
      jq -cn --arg msg "$repair" '{injectSteps:[{systemMessage:{systemMessage:$msg}}]}'
      exit 0
    fi
    context "$action" | jq -Rs 'rtrimstr("\n") | if length > 0 then {injectSteps:[{systemMessage:{systemMessage:.}}]} else {} end'
    ;;
  PreToolUse | PostToolUse)
    filed_msg=''
    tool=$(jq -r '.tool_name // empty | strings' <<<"$hook")
    note=''
    if [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] && agy_is_top_level 2>/dev/null; then
      note=$(agy_tool_note)
    fi
    if [ "$event" = PreToolUse ]; then
      if [ "$tool" = ask_question ]; then
        prompt_args=()
        if [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] && agy_is_top_level 2>/dev/null; then
          pjson=$(agy_question_prompt)
          [ -z "$pjson" ] || prompt_args=(--prompt "$pjson")
        fi
        if [ -n "$note" ]; then emit_state_top "${prompt_args[@]}" --note "$note" waiting question; else emit_state_top "${prompt_args[@]}" waiting question; fi
      else
        if [ -n "$note" ]; then emit_state_top --note "$note" working; else emit_state_top working; fi
      fi
      case $tool in
        Bash)
          if jq -e '.tool_input.command | strings | length > 0' <<<"$hook" >/dev/null; then
            guard_payload=$(bash_guard_payload PreToolUse) || {
              jq -cn '{decision:"deny", reason:"Could not read Bash payload."}'
              exit 0
            }
            if ! guard_out=$(run_shared_guards Bash "$guard_payload"); then
              jq -cn --arg reason "${guard_out:-Refused by Conveyor guard.}" '{decision:"deny", reason:$reason}'
              exit 0
            fi
            hook=$guard_payload
            rewrite_cmd=''
            if [ -n "$guard_out" ]; then
              hook=$(jq -c --argjson ti "$guard_out" '.tool_input = $ti' <<<"$hook") || :
              rewrite_cmd=$(jq -r '.command // empty | strings' <<<"$guard_out" 2>/dev/null) || rewrite_cmd=''
            fi
            if ! reply=$(filing_hook filing); then
              jq -cn --arg reason "${reply:-The filing check failed.}" '{decision:"deny", reason:$reason}'
              exit 0
            fi
            jq -ce '(.hookSpecificOutput.permissionDecision // .decision) as $d |
              select($d == "deny" or $d == "block") |
              {decision:"deny", reason:(.hookSpecificOutput.permissionDecisionReason // .reason // "Filing refused.")}' <<<"$reply" && exit 0
            if [ -n "$rewrite_cmd" ]; then
              jq -cn --arg cmd "$rewrite_cmd" '{decision:"allow", overwrite:{CommandLine:$cmd}}'
              exit 0
            fi
          fi
          ;;
        Edit | Write | MultiEdit)
          if ! guard_out=$(run_shared_guards "$tool"); then
            jq -cn --arg reason "${guard_out:-Refused by Conveyor guard.}" '{decision:"deny", reason:$reason}'
            exit 0
          fi
          ;;
      esac
    else
      clear_args=()
      if [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] && agy_is_top_level 2>/dev/null; then
        tuid=$(jq -r '.tool_use_id // empty | strings | select(test("^[A-Za-z0-9._:-]{1,120}$"))' <<<"$hook" 2>/dev/null) || tuid=''
        if [ -n "$tuid" ]; then
          clear_args=(--clear-prompt "agy:$tuid")
        elif [ "$tool" = ask_question ]; then
          clear_args=(--clear-prompt-kind antigravity:question)
        fi
      fi
      if [ -n "$note" ]; then emit_state_top "${clear_args[@]}" --note "$note" working; else emit_state_top "${clear_args[@]}" working; fi
      if [ "$tool" = Bash ] && jq -e '.tool_input.command | strings | length > 0' <<<"$hook" >/dev/null; then
        if ! resolved=$(bash_guard_payload PostToolUse); then
          filed_msg='The post-filing hold check failed. Check and hold any issues you filed in Conveyor.'
        else
          hook=$resolved
          if reply=$(filing_hook filed); then
            filed_msg=$(jq -sr '[.[] | objects | .reason, .hookSpecificOutput.additionalContext, .systemMessage]
              | map(strings | select(length > 0)) | first // empty' <<<"$reply" 2>/dev/null) || filed_msg=$reply
          else
            filed_msg=${reply:-The post-filing hold check failed. Check and hold any issues you filed in Conveyor.}
          fi
        fi
      fi
      if foreman "$sid" && native_hook; then check; fi
      bash "${here:?}/../browser/auto-watch.sh" <<<"$hook" >/dev/null 2>&1 || true
      if [ -n "$filed_msg" ]; then
        jq -cn --arg msg "$filed_msg" '{injectSteps:[{systemMessage:{systemMessage:$msg}}]}'
        exit 0
      fi
    fi
    pass
    ;;
  Stop)
    agy_stop_mode=$(jq -r '
      if .terminationReason == "USER_CANCELED" then "canceled"
      elif .terminationReason != "NO_TOOL_CALL" then "other"
      elif .continuationActive == false then "normal"
      elif .continuationActive == true then "reactive"
      else "other" end
    ' <<<"$input") || pass
    case $agy_stop_mode in
      normal|reactive) foreman "$sid" && repair=$(native_hook "$agy_stop_mode") && [ -n "$repair" ] || pass ;;
      *) pass ;;
    esac
    agy_emit_state --clear-prompt '*' working
    jq -cn --arg reason "$repair" '{decision:"continue",reason:$reason}'
    ;;
  *) pass ;;
esac
