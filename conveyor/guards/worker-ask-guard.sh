#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The owner sees the picker in the main checkout and in a lane's own terminal.
set -uo pipefail

INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
. "${BASH_SOURCE[0]%/*}/lib/rulings.sh"
ROOT=${CONVEYOR_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null)}}
# Outside any git checkout there is no card or worker to stop.
git -C "${ROOT:-.}" rev-parse --git-dir >/dev/null 2>&1 || exit 0
owner_session "${ROOT:-.}" && exit 0
. "${BASH_SOURCE[0]%/*}/../foreman/lanefast.sh" || exit 2
if [[ ${CONVEYOR_LANE:-} == research || ${CONVEYOR_LANE:-} == fast ||
      ${CONVEYOR_RESEARCH_REPORTS:-} == "$ROOT/"* ]] ||
    lanefastmain "$ROOT" >/dev/null; then
  jq -e 'type == "object" and (.agent_id // "") == "" and (.parent_session_id // "") == ""
    and .source != "subagent"' <<<"$INPUT" >/dev/null && exit 0
  echo "BLOCKED: Only the lane session can ask the owner a question. Return the question to that session." >&2
  exit 2
fi

# The ways a card asks, as conveyor/rules/card-core.md words them. The decision file (ASKFILE in conveyor/lib/paths.sh)
# reaches the owner only from a session the engine starts with ASKOK (a build session, lib/decision.sh); session()
# in lib/session.sh deletes it after any other session, so that session is told NEEDS-OWNER alone.
ASK="change nothing and write one line NEEDS-OWNER: <the decision>."
[ -z "${ASKOK:-}" ] \
  || ASK="write .conveyor/decision.json as {\"question\": \"...\", \"options\": [\"...\", \"...\"]} (2 to 4 options) and end your turn."
printf '%s\n' \
  "BLOCKED: do not ask. AskUserQuestion in a card or worker session is never seen by the owner: it draws in this session only, so you would wait forever." \
  "If the issue has a safe reading, build it and name it in your reply on one line: Assumed: <the reading>: <why>." \
  "If the owner must make a product or design choice that the issue and rules do not settle, $ASK" >&2
exit 2
