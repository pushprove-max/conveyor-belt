#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh on a cp of image files into a tracked folder (#3040). Bugs it catches: the guard refused
# `cp shot.png .claude/plans/<name>-evidence/` and told the session to use the Edit tool, which writes no image; it
# refused the same cp again once the images existed, so evidence could not be refreshed; a pass for images that lets a
# text file, a move or a glob past the guard; and a passed cp that writes through a symlink or a hard link at the
# destination onto code, also one made after the hook approved the call.
set -u
HOOK=$(cd "$(dirname "$0")/.." && pwd)/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
EV=.claude/plans/x-evidence
mkdir -p "$T/p/.conveyor" "$T/p/conveyor" "$T/p/$EV" "$T/state"
printf '%s\n' '{"test": {"command": "bash t/all.sh"}}' > "$T/p/.conveyor/project.json"
echo code > "$T/p/conveyor/conveyor.sh"; : > "$T/p/.claude/plans/keep.md"
echo old > "$T/p/$EV/a.png"; echo old > "$T/p/$EV/b.jpg" # ordinary images an earlier cp made
ln -s conveyor.sh "$T/p/conveyor/x.png" # a symlink named as an image, onto conveyor/conveyor.sh
ln "$T/p/conveyor/conveyor.sh" "$T/p/$EV/h.png" # a hard link named as an image, onto the same code
[ "$T/p/conveyor/x.png" -ef "$T/p/conveyor/conveyor.sh" ] || { echo 'FAIL fixture: conveyor/x.png does not lead to conveyor/conveyor.sh'; exit 1; }
git init -q "$T/p" && git -C "$T/p" add -A # tracked top-level folders: .claude, .conveyor and conveyor
for F in a.png b.jpg h.png n.png; do echo "new $F" > "$T/p/$F"; done # the sources
FAIL=0
N=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
# <expected exit> <command> <why it matters> [AGENT_KIND]; OUT = the command the hook has the tool run ('' for none)
check() {
  local rc=0; N=$((N + 1))
  jq -cn --arg c "$2" --arg d "$T/p" --arg s "s$N" '{tool_input: {command: $c}, cwd: $d, session_id: $s}' | said_tee \
    | (cd "$T/p" && AGENT_KIND=${4-} CONVEYOR_DEADLINE='' CONVEYOR_CARD=c1 CLAUDE_PROJECT_DIR=$T/p CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > "$T/out" 2> "$T/err" || rc=$?
  OUT=$(jq -r '.hookSpecificOutput.updatedInput.command // empty' "$T/out" 2>/dev/null)
  if [ "$rc" = "$1" ] && { [ "$1" = 0 ] || grep -qF 'an in-place write to' "$T/err"; }; then echo "ok   $2"
  else echo "FAIL $2 (exit $rc, wanted $1): $3$(said)"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
# <path under p> <want>: the code file is unchanged and the destination holds the new image, after the hook's command ran
# with POSIXLY_CORRECT set (with it, GNU cp opens through a symlink).
ran_safe() {
  if [ -z "$OUT" ]; then echo "FAIL no rewrite to run: $(said)"; FAIL=1; return; fi
  (cd "$T/p" && POSIXLY_CORRECT=1 bash -c "$OUT") 2> "$T/cperr" || { echo "FAIL the rewritten cp failed: $OUT$(said)"; sed 's/^/     /' "$T/cperr"; FAIL=1; }
  if [ "$(cat "$T/p/conveyor/conveyor.sh")" = code ] && [ ! -L "$T/p/$1" ] && [ "$(cat "$T/p/$1")" = "$2" ]; then echo "ok   the hook's command left the code as it was and wrote $1"
  else echo "FAIL ran $OUT: conveyor/conveyor.sh holds '$(cat "$T/p/conveyor/conveyor.sh")', $1 holds '$(cat "$T/p/$1")'$(said)"; FAIL=1; fi
}
# F2 of #3040's review: the images exist from an earlier cp; a refresh used to be refused.
check 0 "cp a.png b.jpg $EV/" 'image files copied again into an existing tracked folder pass'
ran_safe "$EV/b.jpg" 'new b.jpg'
check 0 "cp -t $EV a.webp" 'the -t folder is judged as the last operand is'
check 2 'cp a.png conveyor/conveyor.sh' 'an image source onto a code file is still a write of code'
check 2 "cp a.sh $EV/" 'a text file copied into a tracked folder stays refused'
check 2 "cp a.png a.sh $EV/" 'one text source among images stays refused'
check 2 "mv a.png $EV/" 'the pass is for cp alone: mv stays refused'
check 2 "cp *.png $EV/" 'a glob can match any file, so it is no image name'
check 2 "ln -s ../../../conveyor/conveyor.sh $EV/n.png; cp n.png $EV/" \
  'an earlier segment of the same command makes the link after the check, so the cp is not the only segment'
check 2 "timeout 9 cp a.png $EV/" 'the run form is built from the cp words, so a wrapper keeps the refusal'
check 2 "cp a.png $EV/" 'Codex drops the hook rewrite, so the plain cp that would run is refused' codex
# The pass runs cp in a form that unlinks the destination and creates the file anew, never a write through a link.
check 0 'cp a.png conveyor/x.png' 'a symlink named as an image is replaced, not written through'
ran_safe conveyor/x.png 'new a.png'
check 0 "cp h.png $EV/" 'a hard link named as an image is replaced, not the code file it shares'
ran_safe "$EV/h.png" 'new h.png'
# F1 of #3040's review: the link appears after the hook approved the call and before cp opens the destination.
check 0 "cp n.png $EV/" 'no file is at the destination when the hook checks'
ln -s ../../../conveyor/conveyor.sh "$T/p/$EV/n.png"
ran_safe "$EV/n.png" 'new n.png'
exit $FAIL
