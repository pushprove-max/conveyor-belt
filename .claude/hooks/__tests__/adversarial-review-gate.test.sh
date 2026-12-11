#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Pins which commands the review gate reads as a run of deploy.sh. With CONVEYOR_REVIEW_GATE_BYPASS=1 exported the
# gate says "REVIEW GATE BYPASSED" only for a command it read as a deploy, and exits before it reads git, so each case
# reads the reader's answer alone. A missed deploy ships code with no converged review.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CONVEYOR_HOOK_FIRE_LOG=/dev/null XDG_DATA_HOME=$T/data TMPDIR=$T/tmp CONVEYOR_REVIEW_GATE_BYPASS=1
mkdir -p "$T/tmp"
HOOK=$SRC/.claude/hooks/adversarial-review-gate.sh
PASS=0 FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the command the hook was given
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL $1 (expected $2, got $3)$(said)"; fi }
# read_as <command>: deploy when the gate read the command as a run of deploy.sh, else none.
read_as() {
  local err
  err=$(jq -cn --arg c "$1" --arg d "$T" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}' | bash "$HOOK" 2>&1 >/dev/null)
  case "$err" in *'REVIEW GATE BYPASSED'*) echo deploy ;; *) echo none ;; esac
}
Q="'"

# Bug: the body of a here-document with a plain end word was dropped whole as data, but bash runs a `$(...)` in it,
# so this deploy passed the gate unreviewed.
check "a deploy in a substitution in a here-document body is read" deploy "$(read_as 'cat <<EOF
$(./deploy.sh)
EOF')"
# Under a quoted end word bash expands nothing in the body, so the same text there is data and runs nothing.
check "the same body under a quoted end word stays data" none "$(read_as "cat <<${Q}EOF${Q}
\$(./deploy.sh)
EOF")"
# Bug: a double quote inside a substitution inside a backtick pair of a body cleared the reader's open-pair mark, so the
# literal deploy.sh after the pair's end read as the next backtick command. Bash prints okdeploy.shok and runs nothing.
check "literal text after a backtick pair with a quoted substitution stays data" none "$(read_as 'cat <<EOF
`echo $(printf "%s" ok)`deploy.sh`printf ok`
EOF')"

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
