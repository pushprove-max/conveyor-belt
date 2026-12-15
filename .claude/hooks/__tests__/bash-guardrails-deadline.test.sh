#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh in a card's session that has a deadline (CONVEYOR_DEADLINE, set by conveyor/lib/session.sh
# builder() to the end of the session's own timeout). Bugs it catches, each of which blocked a card on "build: session
# failed (exit 124, the 3600s timeout)": a session with 9 minutes left started a background run under the Bash tool's
# default 600 s limit, ended its turn, and the CLI waited on that run until the timeout stopped the session; and
# sessions went on with new work, with no word that their time was nearly out, until the timeout stopped them.
set -u
HOOK=$(cd "$(dirname "$0")/../../../conveyor/guards" && pwd)/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/p/.conveyor" "$T/state"
printf '%s\n' '{"test": {"command": "bash t/all.sh"}}' > "$T/p/.conveyor/project.json"
git init -q "$T/p" # a checkout, so the hook rewrites an unbounded search (and exits 0) there rather than refusing it
FAIL=0
NOW=$(printf '%(%s)T' -1) # one base for every check: two calls of one session must share one deadline, as in a card
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
# <seconds the session has left, or "unset"> <session id> <tool_input as JSON> <expected exit> <text the refusal says,
# or empty> <why it matters>
check() {
  local rc=0 d=''
  [ "$1" = unset ] || d=$((NOW + $1))
  jq -cn --argjson i "$3" --arg d "$T/p" --arg s "$2" '{tool_input: $i, cwd: $d, session_id: $s}' | said_tee \
    | (cd "$T/p" && CONVEYOR_DEADLINE=$d CONVEYOR_CARD=c1 CLAUDE_PROJECT_DIR=$T/p CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > /dev/null 2> "$T/err" || rc=$?
  if [ "$rc" = "$4" ] && { [ -z "$5" ] || grep -qF "$5" "$T/err"; }; then echo "ok   left=$1 $3"
  else echo "FAIL left=$1 (exit $rc, wanted $4): $6$(said)"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
check 550 s1 '{"command": "bash t/one.sh", "run_in_background": true}' 2 "the Bash tool's timeout" \
  'a background run under the default limit, started with 550 s left, would hold the session past its deadline'
check 3000 s2 '{"command": "bash t/one.sh", "run_in_background": true, "timeout": 300000}' 0 '' \
  'a background run whose limit ends well before the deadline runs'
check 700 s2 '{"command": "bash t/one.sh", "run_in_background": true, "timeout": 900000}' 2 'may go on for 900s' \
  'the limit the call gives is the one judged, not the 600 s default, which would fit in 700 s'
check 550 s6 '{"command": "rg --files", "run_in_background": true}' 2 "the Bash tool's timeout" \
  'a search the hook rewrites to the checkout root keeps its background flag, so it is judged before the rewrite lets it run'
check 3000 s3 '{"command": "bash t/one.sh", "run_in_background": true, "timeout": "300000"}' 2 'cannot read the Bash tool' \
  'a limit that is not a number of milliseconds is refused, not read as one'
check 300 s4 '{"command": "git status"}' 2 'this notice comes once' \
  'a session with 300 s left is told to finish and end'
check 300 s4 '{"command": "git status"}' 0 '' \
  'the notice comes once: the same session then runs the command it needs to end'
# Bug they catch: the brief's wait loop (conveyor/lib/waittext.sh WAITLOOP, up to 225 s of `sleep 5`) run in the
# foreground with under 4 minutes left was let through, and the session's timeout stopped it mid-sleep.
WAIT='i=0; while [ ! -s /tmp/x.rc ] && [ $i -lt 45 ]; do sleep 5; i=$((i + 1)); done'
check 200 s7 "$(jq -cn --arg c "$WAIT" '{command: $c}')" 2 'this command waits (sleep)' \
  'the wait loop started with 200 s left can outlast the session'
check 200 s7 '{"command": "git status | head -n 3 && /usr/bin/sleep 5"}' 2 'this command waits (sleep)' \
  'a sleep by its path after a pipe and && is a wait too'
check 300 s4 "$(jq -cn --arg c "$WAIT" '{command: $c}')" 0 '' \
  'the wait loop started with 300 s left ends before the session does, so it runs (the notice of s4 is spent)'
# Bug they catch: the brief's background run (conveyor/lib/waittext.sh WAITBG, under `timeout 240`, with no Bash tool
# timeout) was judged at the tool's 600 s default and refused on each try, though its own timeout ends it in time.
BG='rm -f /tmp/x.rc; timeout 240 bash t/one.sh > /tmp/x.out 2>&1; echo $? > /tmp/x.rc'
check 300 s4 "$(jq -cn --arg c "$BG" '{command: $c, run_in_background: true}')" 0 '' \
  "the brief's background run, bounded to 240 s by its own timeout, runs with 300 s left"
check 300 s4 "$(jq -cn --arg c "$BG; bash t/two.sh" '{command: $c, run_in_background: true}')" 2 'may go on for 600s' \
  'a command after it that no timeout bounds leaves the Bash tool limit as the one judged'
check unset s5 '{"command": "bash t/one.sh", "run_in_background": true}' 0 '' \
  'a session with no deadline (outside a card build) is not this rule'
exit $FAIL
