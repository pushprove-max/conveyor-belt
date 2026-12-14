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
  if [ -n "${AGY_WORKER_PID:-}" ]; then
    [ "$(cat "$FD/agy.pid" 2>/dev/null)" = "$AGY_WORKER_PID $owner" ] || return 1
  fi
  waiter_matches "$pid" || return 1
}

check() (
  local pid owner parent relay script CODEX_BIN
  if foreman "$sid"; then
    # Tabs share a host. Refresh the holder's worker after an idle restart.
    if [ -n "${AGY_WORKER_PID:-}" ]; then
      printf '%s %s\n' "$AGY_WORKER_PID" "$sid" > "$FD/agy.pid.$$" && mv -f "$FD/agy.pid.$$" "$FD/agy.pid"
    fi
    if [ -f "${ORCA_CLI_COMMAND:-}" ] && [ -x "$ORCA_CLI_COMMAND" ] &&
      [ -n "${ORCA_AGENT_SESSION_ID:-}${ORCA_TERMINAL_HANDLE:-}" ]; then
      script=$here/../../hooks/orca-relay.sh
    elif [ "${CONVEYOR_INTERACTIVE_CLI:-}" = codex ] &&
      CODEX_BIN=${CONVEYOR_CODEX_CMD:-$(command -v codex)} && [ -f "$CODEX_BIN" ] && [ -x "$CODEX_BIN" ]; then
      export CODEX_BIN
      script=$here/../../hooks/codex-relay.sh
    fi
  fi
  if [ -z "${script:-}" ]; then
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
  unset ORCA_PROVIDER_TREE
  p_execsid bash "$script" "$sid" </dev/null >/dev/null 2>&1 &
)
filing_hook() { bash "$here/filing-hook.sh" "$1" <<<"$hook"; }

# A Stop waiter relays its own wakes. A held waiter leaves them here unless agy resumes.
drain() (
  local pid owner name
  foreman "$sid" && [ -d "$PENDING" ] || return 0
  exec 9>>"$FD/claim.lock" && lockturn || return 0
  trap lockfree EXIT
  foreman "$sid" || return 0
  # A background resume keeps its wakes pending until agy accepts them.
  if [ -f "$FD/agy-send.lock" ]; then
    exec 8>>"$FD/agy-send.lock" && flock -n 8 || return 0
  fi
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
  check
  jq -r '[.hookSpecificOutput.additionalContext, .systemMessage] | map(strings | select(length > 0)) | first // empty' <<<"$reply"
  [ "$action" != words ] || drain
}
