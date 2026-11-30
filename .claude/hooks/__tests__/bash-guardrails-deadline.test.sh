#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh in a card's session that has a deadline (CONVEYOR_DEADLINE, set by conveyor/lib/session.sh
# builder() to the end of the session's own timeout): a command whose `timeout` reaches the deadline is refused. Bug it
# catches: a build session started `(timeout 7000 bash .conveyor/coverage.sh ...) &` in a 3600 s session and waited on
# it, so the engine killed the session and the card blocked on "build: session failed (exit 124, the 3600s timeout)".
set -u
HOOK=$(cd "$(dirname "$0")/.." && pwd)/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/p/.conveyor" "$T/state"
printf '%s\n' '{"test": {"command": "bash t/all.sh"}}' > "$T/p/.conveyor/project.json"
FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
N=0
# <seconds the session has left, or "unset", or a raw CONVEYOR_DEADLINE after "raw:"> <expected exit> <text the refusal
# says, or empty> <command> <why it matters>
check() {
  local rc=0 d; N=$((N + 1))
  case $1 in unset) d='' ;; raw:*) d=${1#raw:} ;; *) d=$(($(date +%s) + $1)) ;; esac
  jq -cn --arg c "$4" --arg d "$T/p" --arg s "s$N" '{tool_input: {command: $c}, cwd: $d, session_id: $s}' | said_tee \
    | (cd "$T/p" && CONVEYOR_DEADLINE=$d CONVEYOR_TESTSTEPONLY=0 CONVEYOR_CARD=c1 CLAUDE_PROJECT_DIR=$T/p CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > /dev/null 2> "$T/err" || rc=$?
  if [ "$rc" = "$2" ] && { [ -z "$3" ] || grep -qF -- "$3" "$T/err"; }; then echo "ok   left=$1 $4"
  else echo "FAIL$(said) left=$1 (exit $rc, wanted $2${3:+ saying $3}): $5"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
check 3600 2 'run until or past the end of this session' \
  'rm -f /tmp/c.rc; (timeout 7000 bash .conveyor/coverage.sh > /tmp/c.out 2>&1; echo $? > /tmp/c.rc) &' \
  'the blocked card'"'"'s own background run outlives the session'
check 3600 0 '' '(timeout 600 bash t/one.sh > /tmp/c.out 2>&1; echo $? > /tmp/c.rc) &' 'a run that ends before the session runs'
check 300 2 'which has ' 'timeout 10m bash t/one.sh' 'minutes are read as 60 s each'
check 3600 0 '' 'timeout 59m bash t/one.sh' 'a duration with a unit that ends before the session runs'
check 3600 2 'which has ' 'timeout 1h bash t/one.sh' 'a timeout that ends just when the session does is refused (the bound is strict)'
check 3600 2 'which has ' 'out=$(timeout 7000 bash t/one.sh)' 'a timeout inside $( ) is read too'
check 3600 2 'which has ' 'timeout -k 5 --preserve-status 2h bash t/one.sh' 'the duration is found past timeout'"'"'s options'
check 3600 2 'which has ' 'timeout 0 bash t/one.sh' 'a 0 duration sets no timeout at all'
check 3600 2 'cannot read the duration' 'timeout $T bash t/one.sh' 'a duration the guard cannot read is refused, not let through'
check 3600 0 '' 'grep -n timeout 7000 notes.txt' 'a timeout word that is no command is not a duration'
check unset 0 '' 'timeout 7000 bash t/one.sh' 'a session with no deadline (outside a card build) is not this rule'
check raw:soon 2 'is not a time in epoch seconds' 'timeout 60 bash t/one.sh' 'a deadline the guard cannot read is refused'
exit $FAIL
