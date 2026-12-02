#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Runs the blocking guard hooks of one PreToolUse matcher group of a card session, in their order, in this one process.
# cardsettings() (lib/prompts.sh) puts the hooks of each group that are marked `onFailure: block` behind this script,
# as one hook, for Claude, OpenCode and Codex sessions alike (opencode/guard.sh runs the same settings file). It reads
# the call once, and each hook gets the call as it came. A passing call makes no temporary file.
# Each hook's failure is guardrun.sh's, from the same code (lib/guardfail.sh): a hook that crashes, runs past its
# time-out or is missing refuses the call with the same text, writes the same <hook>\t<why> line to
# <worktree>.guardfail, and on its second failure in the session stops the session ("continue": false and the deny).
# The answers: the first hook that refuses (exit 2, or a JSON answer that blocks, denies, asks or stops) ends the run,
# and its answer is passed through as it is; no later hook runs. Its name alone is added to <worktree>.refusals
# (guardrefused(), lib/guardfail.sh), for the step's stats.refusedBy. When every hook allows, one answer is passed through
# as it is; the JSON answers of more than one hook are joined into one (their additionalContext and systemMessage texts
# one after the other), with the plain text of any other on stderr. Two hooks that both rewrite the call
# (updatedInput) refuse it: only one rewrite can run. The stderr of an allowing hook is passed through on an allow only.
# Fast-paths (fast()): five stock hooks are not started on a call that their own first check lets pass. A hook is stock
# only when its command is exactly the one cardsettings() writes for it, '<engine checkout>'/.claude/hooks/<name>.sh,
# and that file is there; a pack's own hook (.conveyor/hooks.json) is always run. The call is parsed once, at the first
# stock hook; a call that is not one JSON object of the shape fast() reads runs every hook.
# Usage: guard-dispatch.sh <timeout in seconds> <hook command> [<timeout in seconds> <hook command>]... < <the call>
set -uo pipefail
no() { printf '%s\n' "$1" >&2; exit 2; }
here=${BASH_SOURCE[0]%/*}; [ "$here" != "${BASH_SOURCE[0]}" ] || here=.
# shellcheck source=lib/guardfail.sh
. "$here/lib/guardfail.sh" || no "conveyor: the guard dispatcher cannot load lib/guardfail.sh, so no guard ran: the call is refused"
[ $# -gt 0 ] && [ $(($# % 2)) = 0 ] || no "conveyor: the guard dispatcher was given no time-out or no hook command, so no guard ran: the call is refused"
for ((i = 1; i < $#; i += 2)); do
  j=$((i + 1))
  [[ ${!i} =~ ^[0-9]+$ ]] && [ -n "${!j}" ] || no "conveyor: the guard dispatcher was given no time-out or no hook command, so no guard ran: the call is refused"
done
# The jq builtin (tools/sh-accel/load.sh), here and through BASH_ENV in each bash hook, when its build is in the cache
# already: --cached-only never compiles, and with no build, a bad one or no libjq.so.1, each jq call runs the jq on PATH.
# shellcheck source=tools/sh-accel/load.sh
[ ! -f "$here/tools/sh-accel/load.sh" ] || . "$here/tools/sh-accel/load.sh" --cached-only
in=$(cat && printf x) || no "conveyor: the guard dispatcher cannot read the call: the call is refused"
in=${in%x}
# fast <hook command>: the hook is a stock one and this call is on its fast-path, so it need not run. Each test is the
# hook's own first one or a wider one (a hook that would refuse the call is always run): the text with the quotes,
# backslashes and line ends a shell would drop taken off, which only adds matches, then no word the hook looks for.
# git-safety.sh: no git (.git included). machine-service-guard.sh: no systemctl, and not both a $ and a \ (a $'...'
# escape). adversarial-review-gate.sh: no deploy.sh, its one trigger. dependency-addition-guard.sh: a Bash call with
# no npm, yarn, pip or uv (pnpm and pip3 included), or another call whose path names no package.json, requirements or
# pyproject. ruling-cite-gate.sh: no path, or an absolute one with no .claude and no .. in it, where no folder or file
# on the way is a symlink (it could land in .claude/rules), and its lib/edit-payload.sh there (missing, it refuses).
# A per-edit file_path (MultiEdit) is a shape fast() does not read: every hook runs.
root=${here%/*} stock='' call=()
[[ $here != /* ]] || printf -v stock "'%s'/.claude/hooks/" "${root//\'/\'\\\'\'}"
fast() {
  local n=${1#"$stock"} t c f p
  [ -n "$stock" ] && [ "$1" = "$stock$n" ] && [ -f "$root/.claude/hooks/$n" ] && [ -x "$root/.claude/hooks/$n" ] || return 1
  case $n in git-safety.sh | machine-service-guard.sh | adversarial-review-gate.sh | dependency-addition-guard.sh | ruling-cite-gate.sh) ;;
    *) return 1 ;; esac
  [ ${#call[@]} -gt 0 ] || mapfile -d '' -t call < <(printf '%s' "$in" | jq -sj 'def str($k): (.tool_input | has($k) | not)
      or (.tool_input[$k] | type) == "string";
    if length == 1 and (.[0] | type == "object" and (.tool_name | type) == "string" and (.tool_input | type) == "object") then .[0]
      else error("shape") end
    | if str("command") and str("file_path") and ((.tool_input.edits // []) | type == "array" and all(.[]; type == "object"
        and (has("file_path") | not))) then "\(.tool_name)\u0000\(.tool_input.command // "")\u0000\(.tool_input.file_path // "")\u0000ok\u0000"
      else error("shape") end' 2>/dev/null)
  # A value holding a NUL reads as more fields: not the shape either.
  [ ${#call[@]} = 4 ] && [ "${call[3]}" = ok ] || { call=(bad); return 1; }
  t=${call[0]} c=${call[1]} f=${call[2]}
  case $n in
    git-safety.sh) p=${c//[\'\"\\]/}; [[ $p != *git* ]] ;;
    machine-service-guard.sh) p=${c//[\'\"\$\\$'\n']/}; [[ ($c != *'$'* || $c != *'\'*) && $p != *systemctl* ]] ;;
    adversarial-review-gate.sh) p=${c//[\'\"\\$'\n']/}; [[ $p != *deploy.sh* ]] ;;
    dependency-addition-guard.sh)
      if [ "$t" = Bash ]; then p=${c//[\'\"\\\$\`$'\n']/}; [[ $p != *npm* && $p != *yarn* && $p != *pip* && $p != *uv* ]]
      else [[ $f != *package.json* && $f != *requirements* && $f != *pyproject* ]]; fi ;;
    ruling-cite-gate.sh)
      [ -f "$root/.claude/hooks/lib/edit-payload.sh" ] || return 1
      [ -n "$f" ] || return 0
      [[ $f == /* && $f != *.claude* && /$f/ != */../* ]] || return 1
      p=$f
      while [ -n "$p" ]; do [ ! -L "$p" ] || return 1; p=${p%/*}; done ;;
  esac
}
# The mark between a hook's stderr, its exit and its stdout in one capture: a hook cannot know it, so cannot print it.
mk=$'\x1e'"conveyor-guard-$SRANDOM$SRANDOM"$'\x1e'
outs=() names=() errs=''
while [ $# -gt 0 ]; do
  t=$1 cmd=$2; shift 2
  ! fast "$cmd" || continue
  # The hook's stderr goes to fd 3, captured before the mark; its stdout, kept whole by the x, after its exit.
  r=$({ o=$(printf '%s' "$in" 2>/dev/null | timeout --kill-after=5 "$t" bash -c "$cmd" 2>&3; e=${PIPESTATUS[1]}; printf x; exit "$e")
    e=$?; printf '%s%s%s%sx' "$mk" "$e" "$mk" "${o%x}"; } 3>&1)
  err=${r%%"$mk"*} r=${r#*"$mk"}; rc=${r%%"$mk"*} o=${r#*"$mk"}; o=${o%x}
  [[ $rc =~ ^[0-9]+$ ]] || rc=1
  if [ "$rc" = 2 ]; then guardrefused "$cmd"; printf '%s' "$o"; printf '%s' "$err" >&2; exit 2; fi
  [ "$rc" = 0 ] || guardfail "$t" "$cmd" "$rc" "$err" "$in"
  [ -n "$o" ] || { errs+=$err; continue; }
  k=$(printf '%s' "$o" | jq -rs 'if length == 1 and (.[0] | type) == "object" then (if .[0] | .decision == "block" or .continue == false
      or ((.hookSpecificOutput.permissionDecision // "") | IN("deny", "ask")) then "refuse" else "json" end) else "text" end' 2>/dev/null) || k=text
  if [ "$k" = refuse ]; then guardrefused "$cmd"; printf '%s' "$o"; printf '%s' "$err" >&2; exit 0; fi
  errs+=$err
  outs+=("$k" "$o"); names+=("$(guardname "$cmd")")
done
[ ${#outs[@]} -gt 2 ] || { printf '%s' "$errs" >&2; [ ${#outs[@]} = 0 ] || printf '%s' "${outs[1]}"; exit 0; }
json=() text='' rw=()
for ((i = 0; i < ${#outs[@]}; i += 2)); do
  if [ "${outs[i]}" = text ]; then text+=${outs[i + 1]}; continue; fi
  json+=("${outs[i + 1]}")
  ! printf '%s' "${outs[i + 1]}" | jq -e '.hookSpecificOutput.updatedInput != null' >/dev/null || rw+=("${names[i / 2]}")
done
[ ${#rw[@]} -lt 2 ] || no "conveyor: the guards ${rw[*]} each rewrote the call, and only one rewrite can run: the call is refused"
printf '%s' "$errs" >&2
[ ${#json[@]} -gt 0 ] || { printf '%s' "$text"; exit 0; }
printf '%s' "$text" >&2
printf '%s\n' "${json[@]}" | jq -cs 'def join2(f): [.[] | f | strings] | if length == 0 then null else join("\n") end;
  (reduce .[] as $o ({}; . * $o)) as $m | join2(.hookSpecificOutput.additionalContext) as $c | join2(.systemMessage) as $s
  | $m | if $c == null then . else .hookSpecificOutput.additionalContext = $c end | if $s == null then . else .systemMessage = $s end' \
  || no "conveyor: the guard dispatcher cannot join the answers of the guards ${names[*]}: the call is refused"
