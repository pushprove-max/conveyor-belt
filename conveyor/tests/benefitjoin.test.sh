#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: whether a risk part after "and" joins the denial before it (benefitnamed's join, BENEFIT in lib/pick.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Each pair is a want (true: held, the part joins the denial; false: free, the part names a risk of its own) and the end
# of a body after "<a denial> and data loss". The rule cannot tell a noun from a verb in general; these pin the cases a
# review proved wrong. One jq call reads all bodies, so a FAIL line names each body whose hold is wrong.
t_benefitjoin() {
  local held=$'Speed up the cache.\n\nNo live case known. This cache change does not address latency and data loss '
  local free=$'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss '
  local -a want=(
    # Bug: an adverb off the closed list after a clause with its own subject split the risk off the denial.
    true 'that the old write order can cause overnight.'
    # Bug: `[a-z]+ly` read the main verb `multiply` as an adverb, so the separate claim stayed denied.
    false 'risks that the old write order caused multiply.'
    # Bug: a main verb in -ed (`doubled`) after such a clause joined it, so the separate claim stayed denied.
    false 'risks that the old write order caused doubled.'
    # Bug: a phrase of during, in, ... after such a clause took the main verb `multiply` as one of its words.
    false 'risks that the old write order caused during upgrades multiply.'
    # Bug: the bare guard verbs `stop` and `block` read as part of the subject, after a plural in -s or not.
    false 'that retries stop can recur.'
    false 'that people block can recur.'
    # Bug: a guard verb after the verb of a clause with no subject of its own read as the clause's object.
    false 'that occurs prevents recovery.'
    false 'that occurs avoids detection.'
    # Bug: the guard-verb check of that fix also refused the noun `stop` in a phrase of during, in, ... and freed it.
    true 'that can occur during an emergency stop.'
    # A bare guard form after a determiner and words that are no plural is a noun: the clause keeps its subject.
    true 'that the quick fix can cause.'
    # A guard verb in a clause with no verb of its own is its verb: the clause joins.
    true 'that the cache prevents.'
  )
  local -a body exp
  local i
  for ((i = 0; i < ${#want[@]}; i += 2)); do
    exp+=("${want[i]}")
    if [ "${want[i]}" = true ]; then body+=("$held${want[i + 1]}"); else body+=("$free${want[i + 1]}"); fi
  done
  setup '[]'
  fx_in 'jq -cn --args "$BENEFIT \$ARGS.positional[] | {body: .} | benefitwait" "${body[@]}"'
  local -a got; mapfile -t got < "$T/$CASE/run.out"
  local bad=''
  for i in "${!body[@]}"; do
    [ "${got[i]:-}" = "${exp[i]}" ] || bad+="benefitwait on body $(jq -Rn --arg b "${body[i]}" '$b') gave ${got[i]:-nothing} (want ${exp[i]}); "
  done
  [ -z "$bad" ] || fail "${bad}whole output: $(cat "$T/$CASE/run.out")"
}
