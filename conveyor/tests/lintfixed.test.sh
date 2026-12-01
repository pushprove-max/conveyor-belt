#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: card()'s lintfixed (lib/card.sh), set by a lint fix at the review or landing gate, which takes the
# last review's P1 fix round away (afterreview()), and cleared by a review fix or a test fix, which give it back.
# The cases of the landing gate's lint fix with a P1 after it are in lintgate.test.sh (lintp1), whose helpers
# (gatesetup, gatesessions, landgate) these use, from helpers/lintgate.sh, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/lintgate.sh"

# Bug: a review fix after the review gate's lint fix left lintfixed set, so the P1 of the last review (review 3,
# MAX_REVIEWS) was filed with no fix round, as after a lint-only fix. It gets its round and a review, a GO.
t_lintfixedreviewfix() {
  local i
  gatesetup "[$(issue 7 2026-01-01)]"; gatesessions 'echo seven >> a.txt; echo BAD >> a.txt' "sed -i '/BAD/d' a.txt" 'echo fixed >> a.txt'
  for i in 1 2 3; do printf '%s\n' "[P1] a.txt:$i a wrong word" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.$i"; done; echo "$GO" > "$STUB/review.4"
  # loop: only card()'s review loop shows which sessions follow the review gate's lint fix and the reviews after it
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(did)" = 'build lintfix fix fix fix' ] && [ "$(wc -l < "$STUB/reviews")" = 4 ] && [ -n "$(st 'select(.step == "landed") | .sha')" ] \
    || fail "the P1 of review 3, after two review fixes, got no fix round and review: $(did); $(wc -l < "$STUB/reviews") reviews; $(st 'select(.step == "review") | "\(.stop):\(.pass)"' | paste -sd' ')"
}

# Bug it catches: the review gate's lint fix did not set lintfixed (card(), lib/card.sh), so the P1 of the review
# right after it, the last (review 3, MAX_REVIEWS), got a fix round and a fourth review. Review fix 2 brings a lint
# finding; the review gate's lint fix before review 3 takes it out, and review 3's P1 (a.txt:9) is filed as a follow-up.
t_lintfixedreviewgate() {
  local i
  gatesetup "[$(issue 7 2026-01-01)]"; gatesessions 'echo seven >> a.txt' "sed -i '/BAD/d' a.txt" 'echo fixed >> a.txt; [ "$(grep -cx fix "$STUB/did")" != 2 ] || echo BAD >> a.txt'
  for i in 1 2; do printf '%s\n' "[P1] a.txt:$i a wrong word" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.$i"; done
  printf '%s\n' '[P1] a.txt:9 another word' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.3"; echo "$GO" > "$STUB/review.4"
  # loop: only card()'s review loop shows the review gate's lint fix between review fix 2 and the last review, and no fix after it
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(did)" = 'build fix fix lintfix' ] && [ "$(wc -l < "$STUB/reviews")" = 3 ] \
    || fail "the P1 of review 3, right after the review gate's lint fix, got a fix round: $(did); $(wc -l < "$STUB/reviews") reviews; $(st 'select(.step == "review") | "\(.stop):\(.pass)"' | paste -sd' ')"
  [ -n "$(st 'select(.step == "landed") | .sha')" ] && grep -q 'a.txt:9' "$STUB/filed" 2>/dev/null \
    || fail "the P1 a.txt:9 of the review after the lint fix was not filed as a follow-up: $(st 'select(.step | IN("landed", "blocked")) | .reason'); filed: $(cat "$STUB/filed" 2>&1)"
}

# Bug: a test fix after the landing gate's lint fix left lintfixed set, so the P1 of the review after that test fix
# (review 3, MAX_REVIEWS) was filed with no fix round. The changed tests fail once the lint fix has taken BAD out, until a
# test fix writes tfixed; the review after the test fix holds a P1, which gets its round (the fix after the test fix's build).
t_lintfixedtestfix() {
  landgate "sed -i '/BAD/d' a.txt" "$GO" "if grep -q '^# The changed tests fail' \"\$STUB/brief\"; then echo tfixed >> a.txt; else echo seven >> a.txt; echo BAD >> a.txt; fi"
  sed -i '1s/^/[ ! -f a.txt ] || grep -q BAD a.txt || grep -q tfixed a.txt || { echo "a.txt lost BAD"; return 1; }\n/' "$STUB/test-cmd" || fail "the test command"
  printf '%s\n' '[P1] a.txt:9 a wrong word' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.3"; echo "$GO" > "$STUB/review.4"
  # loop: the merge onto main between the card's tests and its landing, and the test fix after it, come only from a whole card run
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(did)" = 'build lintfix build fix' ] && [ -n "$(st 'select(.step == "landed") | .sha')" ] \
    || fail "the P1 of the review after the test fix got no fix round and review: $(did); $(wc -l < "$STUB/reviews") reviews; $(st 'select(.step == "review") | "\(.stop):\(.pass)"' | paste -sd' ')"
}
