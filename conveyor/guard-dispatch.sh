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
# and its answer is passed through as it is; no later hook runs. When every hook allows, one answer is passed through
# as it is; the JSON answers of more than one hook are joined into one (their additionalContext and systemMessage texts
# one after the other), with the plain text of any other on stderr. Two hooks that both rewrite the call
# (updatedInput) refuse it: only one rewrite can run. The stderr of an allowing hook is passed through on an allow only.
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
in=$(cat && printf x) || no "conveyor: the guard dispatcher cannot read the call: the call is refused"
in=${in%x}
# The mark between a hook's stderr, its exit and its stdout in one capture: a hook cannot know it, so cannot print it.
mk=$'\x1e'"conveyor-guard-$SRANDOM$SRANDOM"$'\x1e'
outs=() names=() errs=''
while [ $# -gt 0 ]; do
  t=$1 cmd=$2; shift 2
  # The hook's stderr goes to fd 3, captured before the mark; its stdout, kept whole by the x, after its exit.
  r=$({ o=$(printf '%s' "$in" 2>/dev/null | timeout --kill-after=5 "$t" bash -c "$cmd" 2>&3; e=${PIPESTATUS[1]}; printf x; exit "$e")
    e=$?; printf '%s%s%s%sx' "$mk" "$e" "$mk" "${o%x}"; } 3>&1)
  err=${r%%"$mk"*} r=${r#*"$mk"}; rc=${r%%"$mk"*} o=${r#*"$mk"}; o=${o%x}
  [[ $rc =~ ^[0-9]+$ ]] || rc=1
  if [ "$rc" = 2 ]; then printf '%s' "$o"; printf '%s' "$err" >&2; exit 2; fi
  [ "$rc" = 0 ] || guardfail "$t" "$cmd" "$rc" "$err" "$in"
  [ -n "$o" ] || { errs+=$err; continue; }
  k=$(printf '%s' "$o" | jq -rs 'if length == 1 and (.[0] | type) == "object" then (if .[0] | .decision == "block" or .continue == false
      or ((.hookSpecificOutput.permissionDecision // "") | IN("deny", "ask")) then "refuse" else "json" end) else "text" end' 2>/dev/null) || k=text
  if [ "$k" = refuse ]; then printf '%s' "$o"; printf '%s' "$err" >&2; exit 0; fi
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
