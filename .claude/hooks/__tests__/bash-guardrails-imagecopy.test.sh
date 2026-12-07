#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh on a cp of image files into a tracked folder (#3040). Bugs it catches: the guard refused
# `cp shot.png .claude/plans/<name>-evidence/` and told the session to use the Edit tool, which writes no image; and a
# pass for images that lets a text file, a move, a glob or a write through a symlink onto code past the guard.
set -u
HOOK=$(cd "$(dirname "$0")/.." && pwd)/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/p/.conveyor" "$T/p/conveyor" "$T/p/.claude/plans/x-evidence" "$T/state"
printf '%s\n' '{"test": {"command": "bash t/all.sh"}}' > "$T/p/.conveyor/project.json"
: > "$T/p/conveyor/conveyor.sh"; : > "$T/p/.claude/plans/keep.md"
ln -s conveyor.sh "$T/p/conveyor/x.png" # a symlink named as an image, onto conveyor/conveyor.sh
ln "$T/p/conveyor/conveyor.sh" "$T/p/.claude/plans/x-evidence/h.png" # a hard link named as an image, onto the same code
[ "$T/p/conveyor/x.png" -ef "$T/p/conveyor/conveyor.sh" ] || { echo 'FAIL fixture: conveyor/x.png does not lead to conveyor/conveyor.sh'; exit 1; }
git init -q "$T/p" && git -C "$T/p" add -A # tracked top-level folders: .claude, .conveyor and conveyor
FAIL=0
N=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
# <expected exit> <command> <why it matters>
check() {
  local rc=0; N=$((N + 1))
  jq -cn --arg c "$2" --arg d "$T/p" --arg s "s$N" '{tool_input: {command: $c}, cwd: $d, session_id: $s}' | said_tee \
    | (cd "$T/p" && CONVEYOR_DEADLINE='' CONVEYOR_CARD=c1 CLAUDE_PROJECT_DIR=$T/p CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > /dev/null 2> "$T/err" || rc=$?
  if [ "$rc" = "$1" ] && { [ "$1" = 0 ] || grep -qF 'an in-place write to' "$T/err"; }; then echo "ok   $2"
  else echo "FAIL $2 (exit $rc, wanted $1): $3$(said)"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
check 0 'cp a.png b.jpg .claude/plans/x-evidence/' 'image files copied into an existing tracked folder pass'
check 0 'cp -t .claude/plans/x-evidence a.webp' 'the -t folder is judged as the last operand is'
check 2 'cp a.png conveyor/conveyor.sh' 'an image source onto a code file is still a write of code'
check 2 'cp a.sh .claude/plans/x-evidence/' 'a text file copied into a tracked folder stays refused'
check 2 'cp a.png a.sh .claude/plans/x-evidence/' 'one text source among images stays refused'
check 2 'mv a.png .claude/plans/x-evidence/' 'the pass is for cp alone: mv stays refused'
check 2 'cp *.png .claude/plans/x-evidence/' 'a glob can match any file, so it is no image name'
check 2 'cp a.png conveyor/x.png' 'cp writes through a symlink named as an image onto the code it points to'
check 2 'cp h.png .claude/plans/x-evidence/' 'cp into a folder overwrites a hard link named as an image, and so the code file it shares'
check 2 'ln -s ../../../conveyor/conveyor.sh .claude/plans/x-evidence/n.png; cp n.png .claude/plans/x-evidence/' \
  'an earlier segment of the same command makes the link after the check, so the cp is not the only segment'
exit $FAIL
