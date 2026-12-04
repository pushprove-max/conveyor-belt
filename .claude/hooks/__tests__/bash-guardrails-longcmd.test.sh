#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh on a long command of quoted text (issue #2815): a Foreman files an approved split with one
# `foreman.sh ask <project> parts <n> --new` call holding every part's title and body. The guard's readers took one
# bash step a character, and in a UTF-8 locale each step counted the whole text again: on 44 parts of 1 KB it ran past
# its 30 s hook limit, and Claude Code blocked the call with no rule named, so nothing was filed.
set -u
HOOK=$(cd "$(dirname "$0")/.." && pwd)/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/p/.conveyor"
printf '%s\n' '{"test": {"command": "bash t/all.sh"}}' > "$T/p/.conveyor/project.json"
FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
fail() { local m=$1; echo "FAIL$(said) ${m//$'\n'/\\n}"; FAIL=1; }
# guard <command>: the hook's exit in RC, its stdout in OUT, its stderr in ERR and its run time in ms in MS. The hook
# runs under a 10 s timeout, so a guard as slow as before fails here in 10 s, not after the 30 s Claude Code allows.
guard() {
  local s=$EPOCHREALTIME
  RC=0
  OUT=$(jq -cn --arg c "$1" --arg d "$T/p" '{tool_input: {command: $c}, cwd: $d, session_id: "s1"}' | said_tee \
    | (cd "$T/p" && LC_ALL=C.UTF-8 CONVEYOR_CARD=c1 CONVEYOR_DEADLINE='' CONVEYOR_TESTSTEPONLY='' AGENT_KIND='' \
      CLAUDE_PROJECT_DIR=$T/p CONVEYOR_GUARD_STATE=$T/state timeout 10 bash "$HOOK") 2> "$T/err") || RC=$?
  ERR=$(cat "$T/err")
  s=${s/./}; local e=${EPOCHREALTIME/./}; MS=$(( (e - s) / 1000 ))
}
# 44 parts, as in the split that could not be filed: a title and a 1 KB body each, the body with a code span, double
# quotes, a `$` and a Done-when list over several lines. The text runs under a UTF-8 locale (guard above), where the
# old readers were slowest.
UNIT='Part body: `conveyor.sh lint` runs on "each file", at $0 cost; é ü. '
BODY=''; while [ ${#BODY} -lt 960 ]; do BODY+=$UNIT; done
LONG='bash conveyor/foreman/foreman.sh ask alpha parts 2795 --new'
for ((i = 1; i <= 44; i++)); do
  LONG+=" 'Part $i of the split' '${BODY:0:960}"$'\n\n'"## Done when"$'\n\n'"- Part $i is done.'"
done
SHORT="bash conveyor/foreman/foreman.sh ask alpha parts 2795 --new 'Part 1 of the split' 'Short body.'"
[ ${#LONG} -gt 44000 ] || fail "the long command is ${#LONG} characters, not the 44 KB the case is about"

# D1, D2. Bug caught: the guard on the 44-part command ran past its hook limit (and here past the 10 s timeout, exit
# 124), so the call was blocked with no rule named. It ends in under 5 s with the answer it gives the short command:
# the same exit, no refusal, and the same rewrite with only the command text in it differing.
guard "$SHORT"; S_RC=$RC S_OUT=$OUT S_ERR=$ERR
guard "$LONG"
[ "$RC" != 124 ] || fail "the guard did not end within 10 s on a ${#LONG}-character ask parts command"
[ "$MS" -lt 5000 ] || fail "the guard took $MS ms on a ${#LONG}-character ask parts command, not under 5000 ms"
[ "$RC" = "$S_RC" ] && [ "$ERR" = "$S_ERR" ] \
  || fail "the long command's answer (exit $RC, stderr: ${ERR:0:300}) is not the short one's (exit $S_RC, stderr: ${S_ERR:0:300})"
L_CMD=$(jq -r '.hookSpecificOutput.updatedInput.command // empty' <<<"$OUT")
S_CMD=$(jq -r '.hookSpecificOutput.updatedInput.command // empty' <<<"$S_OUT")
[ -n "$S_CMD" ] && [[ $L_CMD == *"$LONG"* ]] && [ "${L_CMD//"$LONG"/"$SHORT"}" = "$S_CMD" ] \
  || fail "the long command's rewrite is not the short one's with the command text changed: ${L_CMD:0:300} / ${S_CMD:0:300}"
[ "$FAIL" = 0 ] && echo "ok   a 44-part ask parts command is judged in $MS ms, as the short one is"
exit $FAIL
