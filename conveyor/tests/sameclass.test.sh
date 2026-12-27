#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the mark of a review that finds more of the same kind after a fix round (sameclass(), lib/donewhen.sh),
# which cardreview() (lib/card.sh) puts on the review line as sameClass for the next fix brief.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

# One worktree holds README.md, conveyor/README.md and a.sh; fix round 1's diff (1.diff) changed conveyor/README.md
# alone, and its records hold what that round was told. Each check writes the review and the records, then prints
# sameclass() for <round>.
# Bugs it catches, one a check:
# - tie: the round was told one P2 and no P0 or P1, the review holds one P2 elsewhere: 0 P0 and P1 after 0 is no fewer,
#   so the mark is true; `severe > 0` made it false.
# - nested: the round was told two P1 (so the count fell to 0), the review holds two P2 in the root README.md: the fix
#   did not change that file, so false; `endswith("/" + $p)` matched it to conveyor/README.md and made it true.
t_sameclass() {
  setup '[]'
  fx_wt 'mkdir -p conveyor && printf "one\ntwo\n" > README.md && printf "one\n" > conveyor/README.md && echo a > a.sh' b.txt b
  mkdir -p "$FXWT.rounds" && printf '%s\n' 'diff --git a/conveyor/README.md b/conveyor/README.md' '--- a/conveyor/README.md' '+++ b/conveyor/README.md' \
    '@@ -1 +1 @@' '-one' '+One' > "$FXWT.rounds/1.diff" || fail "fix round 1's diff could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'mark() { printf "%s\n" "$1" > "$FXWT.review"; printf "%s\n" "${@:3}" > "$FXWT.rounds/findings.jsonl"; echo "$(sameclass "$FXWT" "$2")"; }
    mark "[P2] a.sh:1 the name x says nothing. Proof: a.sh:1" 1 "{\"round\":1,\"id\":\"E1\",\"level\":\"P2\"}"
    mark "$(printf "[P2] README.md:1 the page omits a step. Proof: README.md:1\n[P2] README.md:2 the page names an old flag. Proof: README.md:2")" 1 \
      "{\"round\":1,\"id\":\"E1\",\"level\":\"P1\"}" "{\"round\":1,\"id\":\"E2\",\"level\":\"P1\"}"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'true\nfalse' ] \
    || fail "sameclass() (exit $RC) gave, for the tie at 0 P0 and P1 and the root README.md beside a fix of conveyor/README.md (want true, false): $(cat "$T/$CASE/run.out")"
}

# Bug (review of card 0): a review after a landing lint fix answers no fix round, but sameclass() took the highest
# round, which the review before had answered, so the same P1 was marked as more of the same kind. Card c7 after its
# build: review 1, fix round 1 told its P1 (told()), review 2 answers that round (its P1, no fewer: true), a lint fix's
# change, then review 3 (false). The real cardreview(), sameclass() and judged(); the review session is stubbed and the
# judge is off (judgeon fails), so each review stands as written. Each review also notes REVIEWWHOLE as judged() gets
# it (healsnone() stubbed): yes for a review of the whole change, empty for one of the fix alone.
t_sameclassafterlint() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$(declare -f told)"'
    from="" fromk=""
    c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=1 rounds=0 rv=$REVIEW prv="" refix="" fixtree=""
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }; minor() { :; }; judgeon() { return 1; }
    healsnone() { echo "whole=${REVIEWWHOLE:-}" >> "$T/$CASE/whole"; }
    reviewed() { printf "%s\n" "[P1] a.txt:1 the lock is read late" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
    mark() { cardreview && jq -r ".sameClass // false" <<<"$rline"; } # rline: the review line, which card() writes after it (reviewlines()); it has sameClass only when true
    mark && fixtree=$(git -C "$wt" write-tree) && told 1 "echo three >> a.txt" && refix=1 && pass=2 && mark \
      && echo four >> "$wt/a.txt" && git -C "$wt" add a.txt && pass=3 && mark || exit 3'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'false\ntrue\nfalse' ] \
    || fail "the review lines' sameClass (exit $RC) for review 1, review 2 after fix round 1 and review 3 after a lint fix were not false, true, false: $(cat "$T/$CASE/run.out")"
  [ "$(tr '\n' ' ' < "$T/$CASE/whole")" = 'whole=yes whole= whole=yes ' ] \
    || fail "judged() was not told REVIEWWHOLE=yes for the reviews of the whole change (1 and 3) and empty for the review of the fix alone (2): $(cat "$T/$CASE/whole")"
}
