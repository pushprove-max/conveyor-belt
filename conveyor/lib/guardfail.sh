#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The failure of a card's guard hook that gave no answer, for the guard runner (../guardrun.sh) and the guard
# dispatcher (../guard-dispatch.sh), which both source this file: one refusal text, one <hook>\t<why> line in
# <worktree>.guardfail and one stop on the second failure, whichever of them ran the hook (guardrun.sh's head says what
# each means to the session and to the engine).

# guardbin_exec <mode: dispatch|run|eval> [args...]: honours CONVEYOR_GUARD_BIN=rust|sh (default sh).
# On sh, returns 0 immediately with zero forks or file reads. On rust, resolves the prototype binary outside
# $VERSIONS/<sha> (${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/bin/conveyor-guard) and hands off via exec before any
# hook starts. Any invalid value, missing/unusable binary, path resolving inside $VERSIONS, or exec failure refuses
# the call (exit 2) with zero fallback to sh.
guardbin_exec() {
  local mode=$1 xdg=${XDG_DATA_HOME:-} base bin real_bin vdir real_vdir home_vdir real_home_vdir libdir=${BASH_SOURCE[0]%/*}
  shift
  case ${CONVEYOR_GUARD_BIN:-sh} in
    sh) return 0 ;;
    rust) ;;
    *) printf 'conveyor: CONVEYOR_GUARD_BIN=%s is invalid (expected rust or sh): the call is refused\n' "$CONVEYOR_GUARD_BIN" >&2; exit 2 ;;
  esac
  if [ -n "$xdg" ]; then base=$xdg/conveyor
  elif [ -n "${HOME:-}" ]; then base=$HOME/.local/share/conveyor
  else printf 'conveyor: CONVEYOR_GUARD_BIN=rust needs XDG_DATA_HOME or HOME to locate conveyor-guard: the call is refused\n' >&2; exit 2; fi
  bin=$base/bin/conveyor-guard
  vdir=$base/versions
  [ "$libdir" != "${BASH_SOURCE[0]}" ] || libdir=.
  # shellcheck source=portable.sh
  declare -F p_realpath >/dev/null || . "$libdir/portable.sh" \
    || { printf 'conveyor: CONVEYOR_GUARD_BIN=rust cannot load lib/portable.sh to verify %s: the call is refused\n' "$bin" >&2; exit 2; }
  real_bin=$(p_realpath "$bin")
  real_vdir=$(p_realpath "$vdir")
  real_vdir=${real_vdir%/}
  if [[ $real_bin == "$real_vdir"/* || $real_bin == "$real_vdir" ]]; then
    printf 'conveyor: CONVEYOR_GUARD_BIN=rust refuses %s because it resolves inside %s: the call is refused\n' "$bin" "$vdir" >&2
    exit 2
  fi
  if [ -n "${HOME:-}" ] && [ "$HOME/.local/share/conveyor/versions" != "$vdir" ]; then
    home_vdir=$HOME/.local/share/conveyor/versions
    real_home_vdir=$(p_realpath "$home_vdir")
    real_home_vdir=${real_home_vdir%/}
    if [[ $real_bin == "$real_home_vdir"/* || $real_bin == "$real_home_vdir" ]]; then
      printf 'conveyor: CONVEYOR_GUARD_BIN=rust refuses %s because it resolves inside %s: the call is refused\n' "$bin" "$home_vdir" >&2
      exit 2
    fi
  fi
  [ -f "$real_bin" ] && [ -x "$real_bin" ] \
    || { printf 'conveyor: CONVEYOR_GUARD_BIN=rust cannot run %s (missing or not executable): the call is refused. Build conveyor/guard-rs (cargo build --release --manifest-path conveyor/guard-rs/Cargo.toml --locked) and copy conveyor/guard-rs/target/release/conveyor-guard there, or unset CONVEYOR_GUARD_BIN.\n' "$bin" >&2; exit 2; }
  shopt -s execfail
  exec -- "$real_bin" "$mode" "$@" \
    || { printf 'conveyor: CONVEYOR_GUARD_BIN=rust failed to exec %s: the call is refused\n' "$real_bin" >&2; exit 2; }
}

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
