#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Pins who may ask the owner: a card or worker session (a linked worktree) is refused, because its picker draws in
# that session alone and the session would wait forever; the main checkout, the owner's and the Foreman's, may ask.
set -u
. "$(dirname "$0")/lib/rulings-fixture.sh"
HOOK=$PLUG/.claude/hooks/worker-ask-guard.sh
ask() { jq -cn --arg cwd "$1" '{tool_name:"AskUserQuestion", cwd:$cwd, tool_input:{questions:[{question:"Which?"}]}}' | bash "$HOOK" 2>&1; echo "rc=$?"; }

# ASKOK is set by the engine for a build session only; a card's own test run inherits it, so each case sets it.
out=$(unset ASKOK; ask "$CARD")
check "a card session's question to the owner is refused" "rc=2" "$(tail -n 1 <<<"$out")"
# Bug: the refusal said to pick a default and note it in a closing note, which no reviewer reads as a ruling; a card
# must name a safe reading as an Assumed: line, or put a product choice to the owner by the decision file or NEEDS-OWNER.
check "the refusal names the Assumed: line for a safe reading" yes \
  "$(grep -qF 'Assumed: <the reading>: <why>' <<<"$out" && echo yes || echo no)"
# Bug: a fix session (no ASKOK) told to write the decision file wrote it and ended its turn, and session() deleted the
# file, so the owner never saw the question: it is told NEEDS-OWNER and not the file.
check "with no ASKOK the refusal names the NEEDS-OWNER line" yes \
  "$(grep -qF 'NEEDS-OWNER: <the decision>' <<<"$out" && echo yes || echo no)"
check "with no ASKOK the refusal does not name the decision file" no \
  "$(grep -qF 'decision.json' <<<"$out" && echo yes || echo no)"
out=$(ASKOK=1 ask "$CARD")
check "under ASKOK=1 (a build session) the refusal names the card decision file" yes \
  "$(grep -qF '.conveyor/decision.json as {"question": "...", "options": ["...", "..."]}' <<<"$out" && echo yes || echo no)"
check "a card session is refused when CLAUDE_PROJECT_DIR names it" 2 \
  "$(jq -cn '{tool_name:"AskUserQuestion", tool_input:{}}' | CLAUDE_PROJECT_DIR=$CARD bash "$HOOK" >/dev/null 2>&1; echo $?)"
check "the main checkout may ask" "rc=0" "$(ask "$MAIN")"
finish
