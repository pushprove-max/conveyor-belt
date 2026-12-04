#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the answer to a build session's question (askowner(), lib/decision.sh) is kept as a decision of the
# card, so the card's later review and fix sessions are told it, not only the resumed build session.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/decision.sh" # ASKJSON, askcard, asksetup, askdirect: askowner() run as cardbuild() runs it

# The section of the owner's decisions with option 2 of ASKJSON chosen by the owner, as the issue part of a prompt holds it.
DRKEPT=$'## Owner decisions\n\nScope: the text above is the card, as it was filed.'
DRCHOSE=$'> The build session asked: Which line goes in a.txt?\n> The owner chose option 2: two'

# #2808. Bug it catches: the answer reached only the resumed build session. The review after it and the fix session
# that a NO-GO starts were told the issue alone, so a fix could follow a finding that asks for the option the owner
# did not pick. Card 7's build asks, `decide <card> 2` answers it, the review is a NO-GO and the fix session follows:
# the review's prompt and the fix session's prompt each hold option 2 under the owner's decisions, after the issue.
t_decisionround() {
  local c
  # shellcheck disable=SC2016 # expanded by the stub, in the worktree
  asksetup 'if [ ! -e "$STUB/asked" ]; then : > "$STUB/asked"; mkdir -p .conveyor && cp "$STUB/ask.json" .conveyor/decision.json
    elif [ "$(head -n 1 "$STUB/brief")" = "# The owner'"'"'s decision" ]; then echo two >> a.txt
    else cp "$STUB/brief" "$STUB/fixbrief"; echo fixed >> a.txt; fi'
  sed -i 's|^cat > /dev/null; echo x >> "$STUB/reviews";|echo x >> "$STUB/reviews"; cat > "$STUB/prompt.$(wc -l < "$STUB/reviews")";|' "$STUB/codex"
  printf '%s\n' '[P1] a.txt:1 use option 1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  printf '%s\n' 'EARLIER: E1 holds' 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/review.2"
  # loop: the answer, the review and the fix session after it are steps of one card's process, in that order; only a
  # loop: real run shows the prompts the review and the fix get after the build took the answer.
  loop run --only 7 > "$T/$CASE/run.log" 2>&1 & local run=$!
  wait_until '[ -n "$(askcard)" ]' "cat '$T/$CASE/run.log'" || fail "the build session wrote the decision file and the card got no decision line"
  c=$(askcard)
  loop decide "$c" 2 > /dev/null 2>&1 || fail "decide $c 2 failed"
  wait "$run" || fail "the loop run with card $c failed after its answer: $(tail -n 20 "$T/$CASE/run.log")"
  [ -s "$STUB/prompt.1" ] && [ -s "$STUB/fixbrief" ] || fail "card $c had no review or no fix session: $(cat "$STUB/sessions")"
  local f
  for f in "$STUB/prompt.1" "$STUB/fixbrief"; do
    [[ $(<"$f") == *"$DRKEPT"*"$DRCHOSE"* ]] \
      || fail "the prompt in ${f##*/} of card $c does not hold option 2 under the owner's decisions: $(grep -n -A8 '^## Owner decisions' "$f" || head -c 600 "$f")"
  done
}

# #2808. Bug it catches: a main-red fix card's answer was kept nowhere, so the issue body its next sessions read
# (redissue(), which redbrief() reads before each session) held no answer. A won't-fix answer that is not the owner's
# is kept too, with who chose it.
t_decisionroundred() {
  # shellcheck disable=SC2034 # ASKJSON: read by askstart(), through askdirect()
  local c=c20260101T000000-main-0 out ASKJSON='{"question": "Which line goes in a.txt?", "options": ["WONT-FIX: leave a.txt", "two"]}'
  setup '[]'; echo : > "$STUB/build"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'jq -cn --arg c '"$c"' '\''{reds: [{sha: "abc", card: $c, cases: [{case: "x.test.sh: t_one", files: ["x.test.sh"], by: "c1", last: ""}]}]}'\'' > "$MAINRED" \
    && append "$(line '"$c"' 0 picked ok "{\"title\": \"Main is red: x\", \"mainRed\": \"abc\"}")"'
  [ "$RC" = 0 ] || fail "the main-red fixture could not be made: $(cat "$T/$CASE/run.out")"
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  git -C "$R" worktree add -q --detach "$CARDS/$c" refs/heads/main || fail "the worktree of card $c could not be made"
  # shellcheck disable=SC2034 # ASKN: read by askstart(), through askdirect()
  local ASKN=0
  # The prompt as card() makes it before the build (the issue part between other parts of the brief); after askowner(),
  # redbrief() makes the next session's prompt from it, as card() does before each review and fix session.
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  CONVEYOR_DECIDEBY=decision askdirect "$c" 'wt=$w; issue=$(redissue "$ASKC") && sprompt="# Rules"$'\''\n'\''"$(issuepart "$issue")"$'\''\n'\''"# Tail" || exit 1
    [[ $sprompt != *"The build session asked"* ]] || exit 1' 'redbrief "$ASKC" 0 "" && printf "%s\n" "$sprompt"'
  out=$(cat "$T/$CASE/run.out")
  # Bug it catches too: a redbrief() that does not put the entry's new body in sprompt, so the next session of the card
  # is not told the answer, though redissue() holds it.
  [[ $out == "# Rules"$'\n'"# Issue #0: Main is red: "*"$DRKEPT"*"> The build session asked: Which line goes in a.txt?"$'\n'"> An answer not the owner's (auto decide's or a Foreman's) chose option 1: WONT-FIX: leave a.txt"*"# Tail"$'\n'"ask: 0" ]] \
    || fail "the prompt redbrief() gives the next session of main-red fix card $c does not hold the answer and who chose it after askowner() took it: $out"
}
