#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the reply a review fix round's attempts entry records (fixattempt(), lib/attempts.sh, from cardfix(),
# lib/card.sh) after the rule Mutation checks resumed the fix (mutsession(), lib/mutate.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"

# Bug it catches: mutsession() allows two resumes, and each empties <worktree>.out as it starts (session1()). When
# the first resume replied and the second exited before it replied, cardfix() recorded the fix's own reply, not the
# first resume's, so the entry the next fix prompt and a retry's brief show told an approach the round replaced.
# One review pass as card() runs it (jpasses()); the mutation check is stubbed to fail each time, the first resume
# (its brief holds MUTFIX's heading) replies, and the second exits 1 before it replies.
t_mutreplysecond() {
  judging "[$(issue 7 2026-01-01)]" off
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    'r="Moved the check to line 1."; if grep -q "^# The mutation check of your changed test files failed" "$STUB/brief"; then [ ! -e "$STUB/resumed" ] || exit 1; : > "$STUB/resumed"; r="Added a case that kills the mutant."; fi' \
    "jq -cn --arg r \"\$r\" '{type: \"result\", is_error: false, result: \$r, usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build" # stub: a fix whose first mutation resume replies and whose second fails
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  jpasses 1 'mutin() { return 0; }; mutgate() { MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }'
  [ -e "$STUB/resumed" ] || fail "no mutation resume ran after the fix: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.kind == "fix") | .approach' "$ST/attempts/7.jsonl" 2>/dev/null)" = 'Added a case that kills the mutant.' ] \
    || fail "the fix round's attempts entry lost the first resume's reply after the second resume failed: $(cat "$ST/attempts/7.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a mutation resume that failed after it printed the provider's error as its result (is_error true,
# as Claude Code does on a limit) left that error in <worktree>.out, and cardfix() took it as the round's approach,
# not the fix's reply before the resume. One review pass as card() runs it (jpasses()); the mutation check is stubbed
# to fail, and the resume (its brief holds MUTFIX's heading) prints an error result and exits 1.
t_mutreplyerror() {
  judging "[$(issue 7 2026-01-01)]" off
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    "! grep -q '^# The mutation check of your changed test files failed' \"\$STUB/brief\" || { jq -cn '{type: \"result\", is_error: true, result: \"The provider ended the session.\"}'; exit 1; }" \
    "jq -cn '{type: \"result\", is_error: false, result: \"Moved the check to line 1.\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build" # stub: a fix whose mutation resume prints an error result and fails
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  jpasses 1 'mutin() { return 0; }; mutgate() { MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }'
  grep -q '^# The mutation check of your changed test files failed' "$STUB/brief" 2>/dev/null \
    || fail "no mutation resume ran after the fix: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.kind == "fix") | .approach' "$ST/attempts/7.jsonl" 2>/dev/null)" = 'Moved the check to line 1.' ] \
    || fail "the fix round's attempts entry took the failed resume's error, not the fix's reply: $(cat "$ST/attempts/7.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry he2523e569e96. Bug it catches (cardfix(), lib/card.sh): when a fix edits files and ends with an empty
# reply (no .mutreply written) and its mutation resume fails with a provider error in <worktree>.out, cardfix() fell
# back to lastreply(<worktree>.out) and recorded the provider error as the fix's approach instead of leaving it empty.
t_mutreplyempty() {
  judging "[$(issue 7 2026-01-01)]" off
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    "! grep -q '^# The mutation check of your changed test files failed' \"\$STUB/brief\" || { jq -cn '{type: \"result\", is_error: true, result: \"Weekly limit reached.\"}'; exit 1; }" \
    "jq -cn '{type: \"result\", is_error: false, result: \"\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build" # stub: a fix with an empty reply whose mutation resume fails with a provider error
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  jpasses 1 'mutin() { return 0; }; mutgate() { MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }'
  grep -q '^# The mutation check of your changed test files failed' "$STUB/brief" 2>/dev/null \
    || fail "no mutation resume ran after the fix: $(cat "$T/$CASE/run.out")"
  jq -se 'map(select(.kind == "fix")) | length == 1 and .[0].approach == ""' "$ST/attempts/7.jsonl" >/dev/null 2>&1 \
    || fail "the fix round's attempts entry recorded the failed resume's error instead of empty approach: $(cat "$ST/attempts/7.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a test fix's (or build's) mutation resume wrote <worktree>.mutreply, which only cardfix() removed,
# so it stayed beside the card after the card ended. mutsession() as a Test-step fix runs it (cardland(),
# lib/cardland.sh), the check failing once, then the card's end (tidy(), which clean() and a landing run).
t_mutreplyclear() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> b.txt' b.txt one
  jq -cn '{type: "result", is_error: false, result: "Fixed the test.", usage: {input_tokens: 10, output_tokens: 5}}' > "$FXWT.out"
  echo "jq -cn '{type: \"result\", is_error: false, result: \"Killed the mutant.\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build" # stub: the resume replies
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'mutin() { return 0; }; mutgate() { [ ! -e "$T/$CASE/failed" ] || { MUTLINE="[]"; return 0; }; : > "$T/$CASE/failed"; MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }
    mutsession c7 7 "$FXWT" "fix the test" fix testFix "{}" > /dev/null || exit 3; [ -s "$FXWT.mutreply" ] || exit 4; tidy "$FXWT"'
  [ "$RC" = 0 ] || fail "the mutation resume or the card's end did not run (exit $RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$FXWT.mutreply" ] || fail "the card's end left the mutation resume's reply file $FXWT.mutreply"
}
