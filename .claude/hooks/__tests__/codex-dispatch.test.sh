#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# codex-dispatch.sh checkout resolution: keep silent exit 0 only when cwd has no .git entry in it or above it.
# Bugs it catches: git rev-parse --show-toplevel failures inside a broken worktree link (including a symlink to a
# target ending in a newline), a dubious-ownership refusal, or a dangling .git symlink silently exited 0 and read as a
# clean guarded turn.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
DISPATCH=$SRC/.claude/hooks/codex-dispatch.sh
. "$SRC/conveyor/lib/testgit.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
testgit "$T/gitconfig"
mkdir -p "$T/home/.codex" "$T/cache" "$T/plain" "$T/repo/.claude" "$T/dangling"
git init -q "$T/repo"
git -C "$T/repo" commit -q --allow-empty -m init
git -C "$T/repo" worktree add -q "$T/wt" -b wt
NLWT=$T/wt-nl$'\n'
git -C "$T/repo" worktree add -q "$NLWT" -b wt-nl
mkdir -p "$T/wt/.claude" "$T/wt/sub" "$NLWT/.claude"
ln -s "$T/wt/sub" "$T/wt-link"
ln -s "$NLWT" "$T/wt-nl-link"
ln -s "$T/missing-git-dir" "$T/dangling/.git"

HOOK_CMD="touch '$T/hook-ran'; echo 'hook ran' >&2; exit 2"
jq -n --arg c "$HOOK_CMD" '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: $c}]}]}}' > "$T/repo/.claude/settings.json"
cp "$T/repo/.claude/settings.json" "$T/wt/.claude/settings.json"
cp "$T/repo/.claude/settings.json" "$NLWT/.claude/settings.json"
# Break the linked worktrees after copying settings.json so only checkout resolution stops the hook.
rm -rf "$T/repo/.git/worktrees"

RP=$(cd "$T/repo" && pwd -P)
WP=$(cd "$T/wt" && pwd -P)
printf '[projects."%s"]\ntrust_level = "trusted"\n[projects."%s"]\ntrust_level = "trusted"\n' "$RP" "$WP" > "$T/home/.codex/config.toml"

FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input

run_dispatch() { # <cwd> [extra env...]
  local cwd=$1; shift
  rm -f "$T/hook-ran" "$T/out" "$T/err"
  local rc=0
  jq -cn --arg d "$cwd" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: "echo hi"}, cwd: $d}' | said_tee \
    | (cd "$T" && env -u CODEX_HOME HOME="$T/home" XDG_CACHE_HOME="$T/cache" CONVEYOR_HOOK_FIRE_LOG=/dev/null "$@" bash "$DISPATCH") > "$T/out" 2> "$T/err" || rc=$?
  return "$rc"
}

check_case() { # <label> <cwd> <want_rc> <want_err_or_empty> <want_ran:0|1> [extra env...]
  local label=$1 cwd=$2 want_rc=$3 want_err=$4 want_ran=$5; shift 5
  local rc=0 ok=1
  run_dispatch "$cwd" "$@" || rc=$?
  if [ "$rc" != "$want_rc" ]; then
    echo "FAIL $label: exit $rc, wanted $want_rc$(said)"; ok=0
  fi
  if [ -z "$want_err" ]; then
    if [ -s "$T/out" ] || [ -s "$T/err" ]; then
      echo "FAIL $label: expected silent output, got stdout='$(cat "$T/out")' stderr='$(cat "$T/err")'$(said)"; ok=0
    fi
  elif ! grep -qF -- "$want_err" "$T/err"; then
    echo "FAIL $label: stderr missing '$want_err'$(said)"; sed 's/^/     /' "$T/err"; ok=0
  fi
  if [ "$want_ran" = 1 ] && [ ! -e "$T/hook-ran" ]; then
    echo "FAIL $label: expected registered hook to run$(said)"; ok=0
  elif [ "$want_ran" = 0 ] && [ -e "$T/hook-ran" ]; then
    echo "FAIL $label: registered hook must not run$(said)"; ok=0
  fi
  [ "$ok" = 1 ] && echo "ok   $label" || FAIL=1
}

check_case "plain folder exits 0 silently" "$T/plain" 0 "" 0
check_case "valid trusted checkout runs its hook" "$T/repo" 2 "hook ran" 1
check_case "broken worktree link exits 1" "$T/wt" 1 "hooks did NOT run" 0
check_case "subdirectory of broken worktree exits 1" "$T/wt/sub" 1 "hooks did NOT run" 0
check_case "symlink into broken worktree exits 1" "$T/wt-link" 1 "hooks did NOT run" 0
check_case "symlink to broken worktree ending in newline exits 1" "$T/wt-nl-link" 1 "hooks did NOT run" 0
check_case "ownership refusal exits 1" "$T/repo" 1 "hooks did NOT run" 0 GIT_TEST_ASSUME_DIFFERENT_OWNER=1
check_case "dangling .git symlink exits 1" "$T/dangling" 1 "hooks did NOT run" 0

exit "$FAIL"
