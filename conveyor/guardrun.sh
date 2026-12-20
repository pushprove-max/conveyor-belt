#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Runs one guard hook of a card session and makes its failure loud. cardsettings() (lib/prompts.sh) puts each
# Stop hook of the card's settings that is marked `onFailure: block` behind this script, and each such PreToolUse hook
# behind guard-dispatch.sh, which keeps this script's failure contract (lib/guardfail.sh), for Claude, OpenCode and
# Codex sessions alike (opencode/guard.sh runs the same settings file's PreToolUse hooks). A hook that answers (exit 0, or exit 2: a
# refusal) is passed through as it is. A hook that fails to run refuses the call, and the refusal (stderr, exit 2: the
# text the session sees) names the hook and why it failed: it crashed (its exit code and its last error line), it ran
# past its time-out, or its file is missing. Each failure is one line, <hook>\t<why>, in <worktree>.guardfail (the
# worktree is CLAUDE_PROJECT_DIR). The second failure of one hook in a session also stops the session (a JSON answer
# with "continue": false, which Claude Code obeys, and for a PreToolUse call, not a Stop hook's (the input's
# hook_event_name), the deny; OpenCode and Codex read only its deny, so watch() in lib/session.sh
# ends them at its look after the one that saw the second line, once the session has had the deny), and session1()
# then blocks the card with the reason "guard <hook> is failing: <why>".
# Usage: guardrun.sh <timeout in seconds> <the hook's command> < <the call>
set -uo pipefail
t=${1:-60} cmd=${2:-}
no() { printf '%s\n' "$1" >&2; exit 2; }
# shellcheck source=lib/guardfail.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/guardfail.sh" || no "conveyor: the guard runner cannot load lib/guardfail.sh, so no guard ran: the call is refused"
guardbin_exec run "$@"
[[ $t =~ ^[0-9]+$ ]] && [ -n "$cmd" ] || no "conveyor: the guard runner was given no time-out or no hook command, so no guard ran: the call is refused"
o=$(mktemp) && err=$(mktemp) && in=$(mktemp) || no "conveyor: the guard runner cannot make a temporary file: the call is refused"
trap 'rm -f "$o" "$err" "$in"' EXIT
cat > "$in" || no "conveyor: the guard runner cannot read the call: the call is refused"
timeout --kill-after=5 "$t" bash -c "$cmd" < "$in" > "$o" 2> "$err"; rc=$?
if [ $rc = 0 ] || [ $rc = 2 ]; then cat "$o"; cat "$err" >&2; exit $rc; fi
# The refusal, the .guardfail line and the second failure's stop (lib/guardfail.sh, as guard-dispatch.sh gives them).
guardfail "$t" "$cmd" "$rc" "$(tr -d '\0' < "$err")" "$(tr -d '\0' < "$in")"
