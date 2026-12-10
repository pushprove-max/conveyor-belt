#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The failure of a card's guard hook that gave no answer, for the guard runner (../guardrun.sh) and the guard
# dispatcher (../guard-dispatch.sh), which both source this file: one refusal text, one <hook>\t<why> line in
# <worktree>.guardfail and one stop on the second failure, whichever of them ran the hook (guardrun.sh's head says what
# each means to the session and to the engine).

# guardname <the hook's command>: the hook's name, the last script its command names, else the command's start. The
# OpenCode and Codex guard runner (../opencode/guard.sh) sources this file for it too.
guardname() {
  local n
  n=$(grep -oE "[^/'\" ]+\.(sh|py|mjs|js)" <<<"$1" | tail -n 1); printf '%s' "${n:-${1:0:80}}"
}

# guardrefused <the hook's command>: a hook that answered with a refusal (the dispatcher's exit 2 or refusing JSON
# answer) adds one line to <worktree>.refusals, its script's basename alone (guardname(): git-safety.sh), which
# session1() (lib/session.sh) counts as the step's stats.refusedBy. A command that names no script is "other": no
# call text, path or argument is ever written. With no worktree (CLAUDE_PROJECT_DIR), or a file it cannot write,
# nothing is counted and the refusal is passed on as it is.
guardrefused() {
  local n dir=${CLAUDE_PROJECT_DIR:-}
  [ -n "$dir" ] || return 0
  n=$(guardname "$1")
  [[ $n =~ ^[A-Za-z0-9_.-]+\.(sh|py|mjs|js)$ ]] || n=other
  printf '%s\n' "$n" >> "$dir.refusals" 2>/dev/null || :
}

# guardfail <timeout> <the hook's command> <its exit> <its stderr> <the call>: refuses the call naming the hook and
# why it failed (exit 2), or on the hook's second failure in the session prints the stop (exit 0). It never returns.
guardfail() {
  local t=$1 cmd=$2 rc=$3 name last why msg dir n ev
  name=$(guardname "$cmd")
  last=$(grep -v '^[[:space:]]*$' <<<"$4" | tail -n 1 | cut -c1-300); last=${last:-no error output}
  case $rc in
    124 | 137) why="it ran past its ${t}s time-out" ;;
    127) why="its file is missing ($last)" ;;
    *) why="it crashed with exit $rc: $last" ;;
  esac
  msg="conveyor: the guard $name failed to run: $why. The call is refused."
  dir=${CLAUDE_PROJECT_DIR:-}
  [ -n "$dir" ] || { printf '%s\n' "$msg" >&2; exit 2; }
  printf '%s\t%s\n' "$name" "$why" >> "$dir.guardfail"
  n=$(awk -F'\t' -v h="$name" '$1 == h' "$dir.guardfail" | wc -l)
  [ "$n" -ge 2 ] || { printf '%s\n' "$msg" >&2; exit 2; }
  msg+=" It failed for the second time in this session, so the session stops and the card blocks."
  ev=$(jq -r '.hook_event_name // "PreToolUse"' <<<"$5" 2>/dev/null) && [ -n "$ev" ] || ev=PreToolUse
  jq -cn --arg m "$msg" --arg ev "$ev" '{continue: false, stopReason: $m} + if $ev != "PreToolUse" then {} else
    {hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $m}} end' \
    || { printf '%s\n' "$msg" >&2; exit 2; }
  exit 0
}
