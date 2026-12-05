#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PreToolUse hook on AskUserQuestion: only the owner's session (the main checkout, where the Foreman runs) may ask the
# owner. A card, worker or reviewer session runs in a linked worktree: its picker draws in that session alone, never
# reaches the owner, and the session waits on nobody. Questions to the owner go through the main checkout, where
# ruling-log.sh logs each answer with an id.
#
# Self-test: bash .claude/hooks/__tests__/worker-ask-guard.test.sh
set -uo pipefail

INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
. "${BASH_SOURCE[0]%/*}/lib/rulings.sh"
ROOT=${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd // empty' <<<"$INPUT")}
# Outside any git checkout there is no card or worker to stop.
git -C "${ROOT:-.}" rev-parse --git-dir >/dev/null 2>&1 || exit 0
owner_session "${ROOT:-.}" && exit 0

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
