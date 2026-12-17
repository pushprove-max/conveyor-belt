#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PreToolUse hook on Edit|Write|MultiEdit of a card session: plan before edit. With CONVEYOR_PLAN_REQUIRED=1 it refuses
# each file write until the session has written its design plan to $CONVEYOR_BRIEFS/plan, a Markdown file with a
# `## Cause` (or `## Design`), a `## Invariants`, a `## Reuse` and a `## Tests` section, each of them holding at least 20 characters
# that are not white space or a placeholder line (one that starts with TODO, TBD, FIXME or XXX, with or without
# emphasis or code marks, or is only `...`, `<...>`, `[...]` or a fence). Unset, empty or 0, it lets every call
# through; any other value is refused. It changes no tool list (--tools, --disallowedTools), so the session's prompt
# cache stays whole.
# Always let through a call whose every path (hook_edit_paths, lib/edit-payload.sh) is the plan itself (the path as it
# resolves now, p_realpath, is $CONVEYOR_BRIEFS/plan resolved, so a link that leads out of the briefs folder is not it)
# or the card's decision file (ASKFILE in conveyor/lib/paths.sh, .conveyor/decision.json in the project), so an owner's
# question mid-build never deadlocks.
# Refused, naming the line: a call hook_edit_paths does not read, a plan that is a link or changes between its open
# and its check, a plan the one fence reader (unfenced(), conveyor/lib/issueform.sh) does not read (an HTML comment or
# block, inside which GitHub shows no heading), and a plan with a required heading twice. A heading counts only on its
# own line outside a code fence and a quote; a heading of level 1 or 2 ends a section. A required heading may carry a
# leading number (`## 1. Design`) and a trailing colon (`## Cause:`); any other word on its line makes it no match.
set -uo pipefail

INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
block() { printf 'BLOCKED (plan-before-edit): %s\n' "$@" >&2; exit 2; }

case ${CONVEYOR_PLAN_REQUIRED:-} in
  '' | 0) exit 0 ;;
  1) ;;
  *) block "CONVEYOR_PLAN_REQUIRED is '$CONVEYOR_PLAN_REQUIRED': only unset, 0 or 1 is read, so this hook cannot tell whether a plan is required." ;;
esac

. "${BASH_SOURCE[0]%/*}/lib/edit-payload.sh" 2>/dev/null
hook_payload_loaded 2>/dev/null || block "could not load conveyor/guards/lib/edit-payload.sh, so it cannot read the paths of this call. Restore that file and retry."
. "${BASH_SOURCE[0]%/*}/../lib/portable.sh" 2>/dev/null
. "${BASH_SOURCE[0]%/*}/../lib/issueform.sh" 2>/dev/null
type p_realpath p_fdis unfenced > /dev/null 2>&1 \
  || block "could not load conveyor/lib/portable.sh or conveyor/lib/issueform.sh, so it cannot resolve a path or read the plan. Restore those files and retry."

P64=$(hook_edit_paths "$INPUT") \
  || block "read no JSON object with a tool_input.file_path string (and an edits[] of objects, each with no file_path or a string one) in this call, so it cannot tell which file the call writes."
ROOT=${CONVEYOR_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null)}}
ASK='' PLAN='' BR='' RP=''
# rp <path>: p_realpath's path in RP, with the path's own trailing newlines (the `x` keeps them from $(); only
# p_realpath's one newline goes), so a path with a newline at its end never compares equal to the path without it.
rp() { RP=$(p_realpath "$1" && printf x) && RP=${RP%x} && RP=${RP%$'\n'}; }
[ -z "$ROOT" ] || { rp "$ROOT" && ASK=$RP/.conveyor/decision.json; }
[ -z "${CONVEYOR_BRIEFS:-}" ] || { rp "$CONVEYOR_BRIEFS" && BR=$RP && PLAN=$BR/plan; }
# first: the first path of the call that is neither the plan nor the decision file; with none, the call passes.
first=''
while IFS= read -r p; do
  # The `x` keeps a path's own trailing newlines, which $() would strip.
  p=$(printf '%s' "$p" | base64 -d 2>/dev/null && printf x) || block "could not decode a path of this call."
  p=${p%x}
  case $p in /*) rp "$p" ;; *) [ -n "$ROOT" ] || block "$p is relative and no project folder is known."; rp "$ROOT/$p" ;; esac
  [ -n "$ASK" ] && [ "$RP" = "$ASK" ] && continue
  [ -n "$PLAN" ] && [ "$RP" = "$PLAN" ] && [ ! -L "$PLAN" ] && continue
  first=$p; break
done <<<"$P64"
[ -n "$first" ] || exit 0
[ -n "$PLAN" ] || block "CONVEYOR_PLAN_REQUIRED=1 but CONVEYOR_BRIEFS is not set, so there is no plan file to read."

need="Write your design plan to $PLAN first: a '## Cause' (or '## Design'), a '## Invariants', a '## Reuse' and a '## Tests' section, each with at least 20 characters of real content (spaces do not count)."
{ exec 3< "$PLAN"; } 2>/dev/null || block "there is no plan yet, so $first may not be written. $need"
# Each check of the plan is made after the open, on what was opened: the descriptor is the file now at the plan's path
# (p_fdis), which is no link and still resolves to itself. A check before the open would let a link put in the plan's
# place after it be read.
{ [ ! -L "$PLAN" ] && [ -f "$PLAN" ] && p_fdis 3 "$PLAN" && rp "$PLAN" && [ "$RP" = "$PLAN" ]; } \
  || block "$PLAN is a link, is not a plain file inside $BR, or changed after it was opened. $need"
TEXT=$(cat <&3)
exec 3<&-
# With mark 1 the fence reader keeps each line (so line numbers hold): \001 before a line in a fenced block, \002
# before its opening fence.
MARKED=$(unfenced 0 '' "$TEXT" 1) || block "$PLAN cannot be read: $(unfenced 0 '' "$TEXT")" "$need"

RE_HEAD='^ {0,3}##?([[:space:]]|$)' RE_NEED='^ {0,3}##[[:space:]]+([0-9]+\.[[:space:]]+)?(Cause|Design|Invariants|Reuse|Tests):?[[:space:]]*$'
# A placeholder line, after any list mark and any emphasis or code marks (*, _, `, ~; compared in lower case): one that
# starts with a placeholder word (closing marks after it allowed), or holds only an ellipsis, a <...> or [...]
# stand-in, or a fence (a block's closing fence, which the reader leaves unmarked).
RE_STUB='^[[:space:]]*([-*+]|[0-9]+[.)])?[[:space:]]*[*_`~]*((todo|tbd|fixme|xxx)[*_`~]*([^[:alnum:]_].*)?|n/a|\.\.\.|…|<[^>]*>|\[[^]]*\]|[`~]+)?[.:]?[[:space:]]*$'
declare -A AT=() FILL=()
sec='' ln=0
while IFS= read -r line; do
  ln=$((ln + 1))
  case $line in
    $'\002'*) continue ;;
    $'\001'*) line=${line#$'\001'} ;;
    *)
      if [[ $line =~ $RE_HEAD ]]; then
        sec=''
        if [[ $line =~ $RE_NEED ]]; then
          sec=${BASH_REMATCH[2]}
          [ -z "${AT[$sec]:-}" ] || block "$PLAN line $ln: a second '## $sec' heading (the first is on line ${AT[$sec]}); keep one of each."
          AT[$sec]=$ln FILL[$sec]=0
        fi
        continue
      fi ;;
  esac
  [ -n "$sec" ] || continue
  [[ ${line,,} =~ $RE_STUB ]] && continue
  r=${line//[[:space:]]/}
  FILL[$sec]=$((FILL[$sec] + ${#r}))
done <<<"$MARKED"

bad=()
[ -n "${AT[Cause]:-}${AT[Design]:-}" ] || bad+=("no '## Cause' or '## Design' heading")
[ -n "${AT[Invariants]:-}" ] || bad+=("no '## Invariants' heading")
[ -n "${AT[Reuse]:-}" ] || bad+=("no '## Reuse' heading")
[ -n "${AT[Tests]:-}" ] || bad+=("no '## Tests' heading")
for s in Cause Design Invariants Reuse Tests; do
  [ -z "${AT[$s]:-}" ] || [ "${FILL[$s]}" -ge 20 ] || bad+=("line ${AT[$s]}: '## $s' holds ${FILL[$s]} characters of real content, under 20")
done
[ "${#bad[@]}" = 0 ] && exit 0
block "$PLAN is not a full plan yet, so $first may not be written:" "${bad[@]/#/  - }" "$need"
