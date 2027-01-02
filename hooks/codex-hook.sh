#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -uo pipefail
event=${1:-}
codex_interactive_session() {
  local tty cli args i
  local -a words
  # The hook reads a pipe even when the Codex session owns a terminal.
  read -r tty cli args < <(ps -ww -o tty= -o args= -p "$CONVEYOR_FOREMAN_SESSION_PID") || return 1
  case ${cli##*/} in
    codex | codex-*)
      # Stop at the first positional word so prompt text cannot become a subcommand.
      read -ra words <<<"$args"
      for ((i=0; i<${#words[@]}; i++)); do
        case ${words[i]} in
          exec | e | --non-interactive) return 1 ;;
          -- | -) break ;;
          -c | --config | --enable | --disable | --remote | --remote-auth-token-env | --env | \
          -i | --image | -m | --model | --local-provider | -p | --profile | -s | --sandbox | \
          -C | --cd | --add-dir | -a | --ask-for-approval) ((++i)) ;;
          -*) ;;
          *) break ;;
        esac
      done
      # IDE and desktop sessions use app-server without a terminal.
      case $tty in '?' | '??') [[ ${words[i]:-} == app-server ]] || return 1 ;; esac
      ;;
  esac
  return 0
}
codex_state_allowed() {
  [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || return 1
  codex_interactive_session || return 1
  jq -e '
    def non_empty: if . == null or . == false or . == "" then false else (tostring | length > 0) end;
    type == "object" and ((.agent_id | non_empty) | not) and ((.parent_session_id | non_empty) | not)
  ' <<<"$hook" >/dev/null 2>&1
}
emit_state_top() {
  codex_state_allowed || return 0
  emit_state "$@"
}
codex_tool_note() {
  jq -r '
    def basename: if type == "string" and length > 0 then (split("/") | last) else "" end;
    (.tool_name // "" | strings) as $t |
    (if (.tool_input | type) == "object" then .tool_input else {} end) as $ti |
    (if $t == "Bash" then
      (($ti.command // "") | strings) as $c | if $c != "" then "Bash: \($c)" else "Bash" end
     elif ($t == "Edit" or $t == "Write" or $t == "MultiEdit" or $t == "NotebookEdit") then
      (($ti.file_path // $ti.notebook_path // $ti.path // "") | basename) as $f |
      if $f != "" then "\($t): \($f)" else $t end
     else $t end) | gsub("[\t\r\n]+"; " ")
  ' <<<"$hook" 2>/dev/null || true
}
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
. "${here:?}/../lanes/reports.sh" || exit 1

research_lane_dir() {
  local top real_top real_main rec w
  top=$(git -C "${cwd:?}" rev-parse --show-toplevel 2>/dev/null) || return 1
  real_top=$(cd "$top" 2>/dev/null && pwd -P) || return 1
  real_main=$(cd "${main:?}" 2>/dev/null && pwd -P) || return 1
  [ "$real_top" != "$real_main" ] || return 1
  ! git -C "$top" symbolic-ref -q HEAD >/dev/null 2>&1 || return 1
  if [ -f "${HOSTF:-}" ]; then
    while IFS=$'\t' read -r rec w; do
      [ -n "$w" ] || continue
      [ "$rec" = "$main" ] || { [[ $rec == /* ]] && [ "$rec" -ef "$main" ]; } || continue
      case $w in \~/*) w=$HOME/${w#??} ;; esac
      [ -d "$w" ] && [ "$w" -ef "$real_top" ] && { printf '%s\n' "$real_top"; return 0; }
    done < <(jq -r '.records | arrays | .[] | objects | select((.main | type) == "string" and (.lanes.research.worktree | type) == "string") | "\(.main)\t\(.lanes.research.worktree)"' "$HOSTF" 2>/dev/null)
    w=$(jq -r '.lanes.research.worktree // empty | strings' "$HOSTF" 2>/dev/null)
    case $w in \~/*) w=$HOME/${w#??} ;; esac
    [ -n "$w" ] && [ -d "$w" ] && [ "$w" -ef "$real_top" ] && { printf '%s\n' "$real_top"; return 0; }
  fi
  if { [ -f "$real_top/$REPORT_DIR/.gitignore" ] || [ -f "$real_top/$OLD_REPORTS/.gitignore" ]; } &&
    { [ "$real_top" = "$real_main-research" ] || [ "${main%/}-research" -ef "$real_top" ]; }; then
    printf '%s\n' "$real_top"
    return 0
  fi
  return 1
}

research_state_dir() {
  local st
  st=$(CONVEYOR_MAIN=${main:?} bash "${here:?}/../conveyor.sh" state-dir 2>/dev/null) || return 1
  [ -n "$st" ] || return 1
  printf '%s\n' "$st/lanes/research"
}

research_guard_check() {
  local tool=$1 payload=$2 out rc=0 reason updated
  out=$(CONVEYOR_LANE=research CONVEYOR_MAIN=${main:?} CONVEYOR_RESEARCH_CLI=codex \
    CONVEYOR_RESEARCH_REPORTS=$research_wt/$REPORT_DIR CONVEYOR_RESEARCH_DIR=$research_ld \
    bash "${here:?}/../lanes/research.sh" guard <<<"$payload" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s\n' "${out:-Refused in the research lane: guard failed.}"
    return 1
  fi
  [ -n "$out" ] || return 0
  if jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null 2>&1; then
    reason=$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out" 2>/dev/null) || reason=''
    printf '%s\n' "${reason:-Refused in the research lane.}"
    return 1
  fi
  if [ "$tool" = Bash ] && updated=$(jq -ce '.hookSpecificOutput.updatedInput | objects | select(.command | type == "string")' <<<"$out" 2>/dev/null); then
    printf '%s\n' "$updated"
    return 0
  fi
  printf '%s\n' "Refused in the research lane: unexpected guard output: $out"
  return 1
}

run_research_guard() {
  local tool=$1 payload=$2 out
  if ! out=$(research_guard_check "$tool" "$payload"); then
    deny_codex "${out:-Refused in the research lane.}"
  fi
  if [ "$tool" = Bash ] && [ -n "$out" ]; then
    guard_out=$out
    hook=$(jq -c --argjson ti "$out" '.tool_input = $ti' <<<"$hook") || :
  fi
}

research_filing_hook() {
  if [ -n "${research_wt:-}" ]; then
    if [ -n "${research_ld:-}" ]; then
      CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$research_ld filing_hook "$1"
    else
      CONVEYOR_LANE=research filing_hook "$1"
    fi
  else
    filing_hook "$1"
  fi
}

case $event in
  SessionStart | UserPromptSubmit)
    action=start
    if [ "$event" = SessionStart ]; then
      hook=$(jq -ce '.source //= "startup" |
        select(.agent_id == null and .parent_session_id == null and
          (.source | IN("startup", "resume", "clear", "compact")))' <<<"$hook") || pass
      codex_interactive_session || pass
      emit_state --start idle
    else
      emit_state_top working
      action=words
    fi
    context "$action" | jq -Rs --arg event "$event" 'rtrimstr("\n") | if length > 0 then
      {hookSpecificOutput:{hookEventName:$event,additionalContext:.}} else {} end'
    ;;
  PreToolUse)
    tool=$(jq -r '.tool_name // empty | strings' <<<"$hook")
    if [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] && codex_state_allowed; then
      note=$(codex_tool_note)
      if [ -n "$note" ]; then emit_state --note "$note" working; else emit_state working; fi
    fi
    research_wt='' research_ld=''
    if research_wt=$(research_lane_dir); then
      # Sessions started with `lane research create` already enforce research.sh guard via -c hooks.PreToolUse (codex/guard.mjs).
      [ "${CONVEYOR_CODEX_RESEARCH_GUARD:-}" != 1 ] || pass
      research_ld=$(research_state_dir) || research_ld=''
    fi
    case $tool in
      Bash)
        guard_payload=$(bash_guard_payload) || deny_codex "Could not read Bash payload."
        if ! guard_out=$(run_shared_guards Bash "$guard_payload"); then
          deny_codex "${guard_out:-Refused by Conveyor guard.}"
        fi
        hook=$guard_payload
        if [ -n "$guard_out" ]; then
          hook=$(jq -c --argjson ti "$guard_out" '.tool_input = $ti' <<<"$hook") || :
          guard_payload=$(jq -c --argjson ti "$guard_out" '.tool_input = $ti' <<<"$guard_payload") || :
        fi
        [ -z "$research_wt" ] || run_research_guard Bash "$guard_payload"
        if ! reply=$(research_filing_hook filing); then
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
      Edit | Write | MultiEdit | NotebookEdit)
        guard_payload=$(edit_guard_payload) || deny_codex "Could not read $tool payload."
        if ! guard_out=$(run_shared_guards "$tool" "$guard_payload"); then
          deny_codex "${guard_out:-Refused by Conveyor guard.}"
        fi
        [ -z "$research_wt" ] || run_research_guard "$tool" "$guard_payload"
        pass
        ;;
      apply_patch)
        extra_guard=''
        [ -z "$research_wt" ] || extra_guard=research_guard_check
        if ! guard_out=$(run_patch_guards "$hook" "$extra_guard"); then
          deny_codex "${guard_out:-Refused by Conveyor guard.}"
        fi
        pass
        ;;
      *) pass ;;
    esac
    ;;
  PostToolUse)
    if [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] && codex_state_allowed; then
      note=$(codex_tool_note)
      if [ -n "$note" ]; then emit_state --note "$note" working; else emit_state working; fi
    fi
    reply=''
    if jq -e '.tool_name == "Bash"' <<<"$hook" >/dev/null; then
      research_wt='' research_ld=''
      if research_wt=$(research_lane_dir); then
        research_ld=$(research_state_dir) || research_ld=''
      fi
      if ! resolved=$(bash_guard_payload PostToolUse); then
        reply=$(jq -cn '{decision:"block",reason:"The post-filing hold check failed. Check and hold any issues you filed in Conveyor."}')
      else
        hook=$resolved
        if ! reply=$(research_filing_hook filed); then
          reply=$(jq -cn --arg reason "${reply:-The post-filing hold check failed. Check and hold any issues you filed in Conveyor.}" \
            '{decision:"block",reason:$reason}')
        fi
      fi
    fi
    check
    bash "${here:?}/../browser/auto-watch.sh" <<<"$hook" >/dev/null 2>&1 || true
    jq -cs 'first(.[] | objects) // {}' <<<"$reply" || pass
    ;;
  Stop)
    check
    jq -e '.stop_hook_active == false' <<<"$hook" >/dev/null || { emit_state_top --stop idle; pass; }
    drain_out=$(drain | jq -cRs 'rtrimstr("\n") | if length > 0 then {decision:"block",reason:.} else {} end') || { emit_state_top --stop idle; pass; }
    if [ "$drain_out" = '{}' ]; then emit_state_top --stop idle; else emit_state_top working; fi
    printf '%s\n' "$drain_out"
    ;;
  *) pass ;;
esac
