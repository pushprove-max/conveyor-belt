# SPDX-License-Identifier: Apache-2.0
# Guardian sessions are separate from the thread's own stream. Never put their command or patch text on the card.
cxchecks() { # <rollout>
  [ -n "$1" ] || { echo null; return; }
  python3 -I "$CODE/pylib/codex_checks.py" "$1" || { echo "conveyor: cannot read Codex checks for $1" >&2; echo null; }
}
CXCHECKS=' | if $ARGS.named.approvals == null then . else .stats.approvals = ($ARGS.named.approvals + {commands: (.stats.tools.command_execution // 0)}) end'
cxheal() { # <card> <issue> <step> <line>
  [[ $4 == *'"approvals"'* ]] || return 0
  local finding
  finding=$(jq -r 'if .step == "blocked" then .spent else . end | .step as $step
    | .stats.approvals | objects | select(.checks * 4 > .commands)
    | "Codex ran \(.checks) approval checks for \(.commands) commands during \($step). Most frequent reason: \(.causes | to_entries | max_by(.value) | .key)."' <<<"$4") || { echo "conveyor: cannot read $1 $3 approval counts" >&2; return; }
  [ -n "$finding" ] || return 0
  declare -F healsadd >/dev/null || . "$HERE/lib/followups.sh" || return 1
  healsadd "$1" "$2" "" "More than one approval check per four commands." "$finding" review >/dev/null \
    || echo "conveyor: could not add $1 $3 to self-heals: $finding" >&2
}
