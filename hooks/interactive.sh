#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Synchronous Foreman hooks share the session and leave live waiter deliveries alone.
cwd=$(jq -er '.cwd | strings | select(length > 0)' <<<"$hook") || pass
main=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || pass
main=${main%/.git}
[ -f "$main/.conveyor/project.json" ] || pass
sid=$(jq -er '.session_id | strings | select(length > 0)' <<<"$hook") || pass
here=$(cd "${BASH_SOURCE[0]%/*}/../conveyor/foreman" && pwd -P) || pass
cd "$cwd" || pass
export CONVEYOR_MAIN=$main CONVEYOR_HOOK=1 CLAUDE_PROJECT_DIR=$main
. "$here/lib.sh"
session_pid

same_process_holder() {
  local pid spid owner
  read -r pid _ spid owner 2>/dev/null < "$FD/waiter.pid" || return 1
  [ -n "$owner" ] && [ "$owner" != "$sid" ] && [ "$spid" = "$CONVEYOR_FOREMAN_SESSION_PID" ] || return 1
  waiter_matches "$pid" || return 1
}

check() (
  local pid owner parent relay script CODEX_BIN
  if [ "${CONVEYOR_INTERACTIVE_CLI:-}" = codex ] && foreman "$sid" &&
    CODEX_BIN=${CONVEYOR_CODEX_CMD:-$(command -v codex)} && [ -f "$CODEX_BIN" ] && [ -x "$CODEX_BIN" ]; then
    export CODEX_BIN
    script=$here/../../hooks/codex-relay.sh
  else
    bash "$here/waiter.sh" --check <<<"$hook" >/dev/null 2>&1
    return
  fi
  exec 9>>"$FD/claim.lock" && lockturn || return 0
  trap lockfree EXIT
  foreman "$sid" || return 0
  if read -r pid _ parent owner 2>/dev/null < "$FD/waiter.pid" && [ "$owner" = "$sid" ] &&
    [ "$parent" = "$CONVEYOR_FOREMAN_SESSION_PID" ] && waiter_matches "$pid" && ! held "$pid"; then return 0; fi
  relay=${script##*/}
  if read -r pid owner parent 2>/dev/null < "$FD/${relay%.sh}.pid" && [ "$owner" = "$sid" ] &&
    [ "$parent" = "$CONVEYOR_FOREMAN_SESSION_PID" ] && [[ $pid =~ ^[1-9][0-9]*$ ]] &&
    [[ $(ps -ww -o args= -p "$pid" 2>/dev/null) == *"/hooks/$relay "* ]]; then return 0; fi
  # The relay inherits claim.lock until its PID is visible to the next hook.
  trap - EXIT
  codex_state_allowed || unset TMUX_PANE
  p_execsid bash "$script" "$sid" </dev/null >/dev/null 2>&1 &
)
filing_hook() { bash "$here/filing-hook.sh" "$1" <<<"$hook"; }
emit_state() {
  local -a args=()
  [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || return 0
  if [ "${1:-}" = --start ]; then
    shift
    args+=(--start)
  fi
  [ -z "${sid:-}" ] || args=(--session "$sid" "${args[@]}")
  timeout -k 1 2 bash "${here:?}/../../hooks/term-state.sh" set "${args[@]}" "$@" >/dev/null 2>&1 || true
}

# Run shared PreToolUse guards from hooks/hooks.json matching <tool_name> (excluding filing-hook.sh and term-state.sh) via guard.sh.
# Exit 1 with the refusal reason on stdout when denied or a blocking guard fails; exit 0 when allowed (stdout carries
# updatedInput JSON only when a guard rewrote tool_input).
run_shared_guards() (
  local tool=$1 payload=${2:-$hook} root hooks_file guard_sh dir gd settings err out rc
  case $tool in
    Bash | Edit | Write | MultiEdit) ;;
    *) return 0 ;;
  esac
  root=$(cd "$here/../.." && pwd -P) || {
    printf '%s\n' "conveyor: cannot resolve plugin root for shared guards: call refused"
    return 1
  }
  hooks_file=$root/hooks/hooks.json
  guard_sh=$root/conveyor/opencode/guard.sh
  if [ ! -f "$hooks_file" ] || [ ! -r "$hooks_file" ]; then
    printf '%s\n' "conveyor: cannot read shared guards from $hooks_file: call refused"
    return 1
  fi
  if [ ! -f "$guard_sh" ] || [ ! -r "$guard_sh" ]; then
    printf '%s\n' "conveyor: cannot read shared guard runner $guard_sh: call refused"
    return 1
  fi
  payload=$(jq -ce --arg t "$tool" 'objects | .hook_event_name = "PreToolUse" | .tool_name = $t' <<<"$payload" 2>/dev/null) || {
    printf '%s\n' "conveyor: invalid PreToolUse hook payload for $tool: call refused"
    return 1
  }
  dir=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || dir=$main
  # Direct Codex starts detect the worktree. Antigravity inherits it from lane research exec.
  if [[ ${research_wt:-} -ef $dir ||
        ( ${CONVEYOR_RESEARCH_CLI:-} == antigravity && ${CONVEYOR_PROJECT_DIR:-} -ef $dir ) ]]; then
    export CONVEYOR_LANE=research
  fi
  if [ ! -f "$dir/.conveyor/project.json" ] && ! {
    gd=$(git -C "$dir" rev-parse --path-format=absolute --git-dir 2>/dev/null) \
      && [ -f "$gd/config.worktree" ] \
      && [ "$(git -C "$dir" config --file "$gd/config.worktree" --get protocol.allow 2>/dev/null)" = never ]
  }; then
    dir=$main
  fi
  settings=$(mktemp) || {
    printf '%s\n' "conveyor: cannot create temporary file for shared guards: call refused"
    return 1
  }
  err=$(mktemp) || {
    rm -f "$settings"
    printf '%s\n' "conveyor: cannot create temporary file for shared guards: call refused"
    return 1
  }
  trap 'rm -f "$settings" "$err"' EXIT
  if ! jq -c '
    if (type != "object") or (.hooks | type != "object") or (.hooks.PreToolUse | type != "array") then
      error("invalid PreToolUse list")
    else
      {hooks: {PreToolUse: [
        .hooks.PreToolUse[]
        | if (type != "object") or (.hooks | type != "array") then error("invalid PreToolUse entry")
          else .hooks |= map(
            if (type != "object") or ((.type | type) != "string") then error("invalid hook entry")
            elif .type != "command" then empty
            elif ((.command | type) != "string") then error("invalid hook command")
            elif (.command | contains("conveyor/foreman/filing-hook.sh")) or (.command | contains("hooks/term-state.sh")) then empty
            else .
            end)
          end
      ]}}
    end' "$hooks_file" >"$settings" 2>"$err"; then
    out=$(tail -c 400 "$err")
    printf '%s\n' "conveyor: cannot read PreToolUse guards from $hooks_file (${out:-invalid JSON}): call refused"
    return 1
  fi
  rc=0
  out=$(CLAUDE_PLUGIN_ROOT=$root CONVEYOR_PROJECT_DIR=$dir CLAUDE_PROJECT_DIR=$dir CONVEYOR_HOOK=1 \
    bash "$guard_sh" "$settings" <<<"$payload" 2>"$err") || rc=$?
  if [ "$rc" != 0 ]; then
    out=$(cat "$err")
    [ -n "${out//[[:space:]]/}" ] || out="conveyor: shared guard refused this call (exit $rc)."
    printf '%s\n' "$out"
    return 1
  fi
  if [ -n "$out" ]; then
    jq -ce '.updatedInput | objects' <<<"$out" 2>/dev/null || {
      printf '%s\n' "conveyor: shared guard rewrote the call and the rewrite cannot be read: call refused"
      return 1
    }
  fi
  return 0
)

# Resolve .tool_input.workdir (if present) into .cwd and set hook_event_name (default PreToolUse).
bash_guard_payload() {
  local ev=${1:-PreToolUse} payload=${2:-$hook}
  jq -c --arg ev "$ev" '
    def abs($d): if type == "string" and length > 0 and (startswith("/") | not) and ($d | length) > 0 then ($d | rtrimstr("/")) + "/" + . else . end;
    ((.cwd | strings) // "") as $d | .hook_event_name = $ev |
    if (.tool_input | type) == "object" and (.tool_input.workdir | type) == "string" and (.tool_input.workdir | length) > 0 then
      .cwd = (.tool_input.workdir | abs($d))
    else . end' <<<"$payload"
}

# Resolve relative file_path fields on Edit/Write/MultiEdit payloads against .cwd and set hook_event_name to PreToolUse.
edit_guard_payload() {
  local payload=${1:-$hook}
  jq -c '
    def abs($d): if type == "string" and length > 0 and (startswith("/") | not) then ($d | rtrimstr("/")) + "/" + . else . end;
    (.cwd // "") as $d | .hook_event_name = "PreToolUse" |
    if (.tool_input | type) == "object" then
      .tool_input |= (
        (if .file_path != null then .file_path |= abs($d) else . end) |
        (if .notebook_path != null then .notebook_path |= abs($d) else . end) |
        (if (.edits | type) == "array" then .edits |= map(if type == "object" and .file_path != null then .file_path |= abs($d) else . end) else . end)
      )
    else . end' <<<"$payload"
}

# Screen each file operation in a patch/apply_patch payload via conveyor/opencode/screen.mjs patchcalls().
run_patch_guards() (
  local payload=${1:-$hook} extra=${2:-} patch_calls item item_tool guard_out
  patch_calls=$(node --input-type=module -e '
    import { readFileSync } from "node:fs"
    import { pathToFileURL } from "node:url"
    try {
      const { patchcalls } = await import(pathToFileURL(process.argv[1]).href)
      const h = JSON.parse(readFileSync(0, "utf8"))
      const a = h.tool_input && typeof h.tool_input === "object" ? h.tool_input : {}
      const raw = a.patchText ?? a.command ?? a.input ?? a.patch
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
  ' "${here:?}/../opencode/screen.mjs" <<<"$payload" 2>&1) || {
    printf '%s\n' "${patch_calls:-Could not read patch payload.}"
    return 1
  }
  while IFS= read -r item; do
    [ -n "$item" ] || continue
    item_tool=$(jq -er '.tool_name | strings' <<<"$item" 2>/dev/null) || {
      printf '%s\n' "conveyor: could not read patch item tool name: call refused"
      return 1
    }
    if ! guard_out=$(run_shared_guards "$item_tool" "$item"); then
      printf '%s\n' "${guard_out:-Refused by Conveyor guard.}"
      return 1
    fi
    if [ -n "$guard_out" ]; then
      printf '%s\n' "conveyor: a shared guard rewrote a $item_tool in this patch call, and only a command's rewrite can be applied here: refused"
      return 1
    fi
    if [ -n "$extra" ] && ! guard_out=$("$extra" "$item_tool" "$item"); then
      printf '%s\n' "${guard_out:-Refused by Conveyor guard.}"
      return 1
    fi
  done <<<"$patch_calls"
  return 0
)

# A Stop waiter relays its own wakes.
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

hook=$(jq -c '.prompt |= (. // "" | if test("^\\s*take\\s+on\\s+(the\\s+)?foreman\\s+role[\\s.!]*$";"i")
  then "you are the foreman" else . end)' <<<"$hook") || pass

context() {
  local action=$1 reply
  reply=$(bash "$here/foreman.sh" "$action" <<<"$hook")
  jq -r '[.hookSpecificOutput.additionalContext, .systemMessage] | map(strings | select(length > 0)) | first // empty' <<<"$reply"
  if [ "${CONVEYOR_INTERACTIVE_CLI:-}" = agy ]; then
    [ "$action" != words ] || native_hook || return
    check
  else
    check
    [ "$action" != words ] || drain
  fi
}
