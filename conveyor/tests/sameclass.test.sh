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

# Bug it catches (#4532 D3): past reviewsmax, slightly moved/reworded P0/P1 defects in the same touched file kept
# clearing stop="" in afterreview() and looping forever; 2 consecutive sameClass non-progress rounds must block
# with work and findings kept (never landing), while untouched-file new P1s, reduced P0/P1 counts on touched files,
# and [visible-unapproved] findings on different files must still get their fix round.
t_sameclassbreaker() {
  ckpt after_build
  printf 'one\ntwo\nthree\nfour\n' > "$FXWT/a.txt" && echo b1 > "$FXWT/b.txt" && git -C "$FXWT" add a.txt b.txt || fail "could not stage files in c7"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$(declare -f told)"'
    from="" fromk=""
    c=c7 n=7 wt=$FXWT br="" sprompt="" rprompt="" sf="" sk="" pk="" pt="" mode="" kept="" fin="" finrev="" finend="{}" earlier="" earlyend="" pretold="" vmode=normal vrule=on heldto="" vis=no vfix=""
    rounds=0 reviewcount="" atmax="" res="" rebased="" tfix="" pretfix="" lfix="" lintfixed="" privfix=0 p1fix="" p2warmed="" postmaxsc=0 rland="" tland="" rline="" ended="{}" fixed=0 refix="" fixtree="" ftree="" last="" stop="" isfu="" why="" rv=$REVIEWHEAD prv=""
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }; minor() { :; }; judgeon() { return 1; }; warmon() { :; }; warmoff() { :; }
    prereview() { go=""; }; pretest() { :; }; reviewlines() { :; }
    runrev() {
      pass=$1; go=end; shift
      REVLINES=("$@")
      reviewed() { printf "%s\n" "${REVLINES[@]}" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
      cardreview || exit 3
      afterreview || exit 4
      echo "p$pass:after=$after:stop=$stop:pm=$postmaxsc:sc=$sc"
    }
    # Pass 3 (at reviewsmax=3): 1 P1 in a.txt -> gets post-max fix round 3.
    runrev 3 "[P1] a.txt:2 lock read before write"
    fixtree=$(git -C "$wt" write-tree) && told 3 "echo f3 >> a.txt" && refix=3
    # Pass 4 (past reviewsmax): reworded P1 moved to a.txt:3 -> sameClass+non-progress round 1 -> still gets fix round 4.
    runrev 4 "[P1] a.txt:3 missing guard on lock"
    fixtree=$(git -C "$wt" write-tree) && told 4 "echo f4 >> a.txt" && refix=4
    # Pass 5 (past reviewsmax): new P1 in untouched b.txt (0 in a.txt) -> resets postmaxsc, gets fix round 5.
    runrev 5 "[P1] b.txt:1 unhandled error in sibling"
    # Verify [visible-unapproved] on a.txt then untouched b.txt does not trigger non-progress either.
    fixtree=$(git -C "$wt" write-tree) && printf "[P1][visible-unapproved] a.txt:2 extra button\nUSER-VISIBLE: no\nVERDICT: NO-GO\n" > "$wt.review" && told 5 "echo f5 >> a.txt" && refix=5
    runrev 6 "[P1][visible-unapproved] b.txt:1 different unapproved label"
    # Verify reducing P0/P1 count (2 -> 1) on touched file resets postmaxsc.
    fixtree=$(git -C "$wt" write-tree) && printf "[P1] a.txt:1 first fault\n[P1] a.txt:2 second fault\nUSER-VISIBLE: no\nVERDICT: NO-GO\n" > "$wt.review" && told 6 "echo f6 >> a.txt" && refix=6
    runrev 7 "[P1] a.txt:2 only second fault remains"
    # Now 2 consecutive non-progress sameClass rounds past reviewsmax (pass 8 then pass 9) -> escalates to blocked with kept work.
    fixtree=$(git -C "$wt" write-tree) && told 7 "echo f7 >> a.txt" && refix=7
    runrev 8 "[P1] a.txt:3 reworded fault alpha"
    fixtree=$(git -C "$wt" write-tree) && told 8 "echo f8 >> a.txt" && refix=8
    pass=9; go=end
    reviewed() { printf "%s\n" "[P1] a.txt:4 reworded fault beta" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
    cardreview || exit 5
    cardfix
    echo "p9:after=$after:stop=$stop:pm=$postmaxsc:sc=$sc"'
  [ "$RC" = 0 ] || fail "sameclassbreaker failed (exit $RC): $(cat "$T/$CASE/run.out")"
  want=$'p3:after=fix:stop=:pm=0:sc=false\np4:after=fix:stop=:pm=1:sc=true\np5:after=fix:stop=:pm=0:sc=true\np6:after=fix:stop=:pm=0:sc=true\np7:after=fix:stop=:pm=0:sc=false\np8:after=fix:stop=:pm=1:sc=true\np9:after=repeat:stop=repeat:pm=2:sc=true'
  [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "unexpected breaker sequence:\nGOT:\n$(cat "$T/$CASE/run.out")\nWANT:\n$want"
  [ -n "$(st 'select(.card == "c7" and .step == "blocked" and (.reason | startswith("the fix for [P1] a.txt:4 reworded fault beta did not hold after 8 rounds")))')" ] \
    && [ -z "$(st 'select(.card == "c7" and .step == "landed")')" ] \
    && [ -s "$ST/kept/c7/c7.patch" ] && [ -s "$ST/kept/c7/c7.review" ] \
    || fail "blocked card did not keep patch and findings or landed: $(st 'select(.card == "c7")')"
}
