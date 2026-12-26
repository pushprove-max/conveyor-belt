#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the checks with no model call before a review is spent (cardreview(), lib/card.sh, and prereview(),
# lib/cardland.sh): a pending parse check of a merge onto main (mergeparse()), lint policy, the commit trailers
# (trailergate(), lib/cardtrail.sh) and the persisted-contract check (contractgate(), lib/contract.sh). A fix session
# here is a fix round with no review; cardready() still checks the trailers of the change that lands. Also the review
# gate's lint fix after a split's fix (lintfixed).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"

# An unrequested policy edit used to spend a review before the builder could undo it.
# Leaving it in place gets one fix only and still requires the owner's yes.
t_prereviewpolicy() {
  ckpt after_build
  tune '.lint = {commands: [{files: ["*.txt"], run: "true"}], policy: ["a.txt"]}'
  fx_in "$PREREVIEW"'issue=$(jq -c ".[0]" "$STUB/issues.json")
    visgate() { :; }
    cardreview; echo "$go $pass" >> "$o"
    pass=1; prereview; [ -z "$go" ] || exit 3
    go=end; cardready'
  allset
  [ "$(head -2 "$T/$CASE/order")" = $'session: # Lint policy change\nnext 0' ] &&
    grep -q "^block: .*it changes lint policy: a.txt" "$T/$CASE/order" ||
    fail "policy fix did not precede review or replaced approval: $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

# Stray lines must not spend a session. A dropped duplicate still matters for a
# required token, even when its first line satisfied owing(). Markdown must not hide either token.
t_prereviewdrops() {
  ckpt after_build
  tune '.commit.trailers = [{when: "^c.txt$", token: "Checked-by", ask: "Say who checked it."}]'
  echo c > "$FXWT/c.txt" && git -C "$FXWT" add c.txt || fail "stage c.txt"
  printf 'stray\nChecked-by: test\nNote: %0300d\n- **Note:** stray\n' 1 > "$FXWT.trailers"
  fx_in "$PREREVIEW"'prereview; [ -z "$go$tsess" ] || exit 3
    printf "Rollout: %0291d\nchecked-by:missing space\n" 1 >> "$wt.trailers"
    printf "%s\n" "- Rollout: migrate" "**Checked-by:** test" "* **Rollout**: deploy" >> "$wt.trailers"
    trailergate; echo "$go" >> "$o"
    printf "%s\n" "$tdrop" >> "$o"'
  allset
  [ "$RC" = 0 ] && grep -q "ignored dropped commit trailer" "$T/$CASE/run.out" &&
    grep -q "^session: # A commit trailer is dropped" "$T/$CASE/order" &&
    grep -q "^block: .*still dropped" "$T/$CASE/order" &&
    [ "$(tail -6 "$T/$CASE/order")" = "$(printf 'end\nRollout: %0291d\nchecked-by:missing space\n- Rollout: migrate\n**Checked-by:** test\n* **Rollout**: deploy' 1)" ] ||
    fail "wrong dropped lines stopped the card: $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

# Empty paths must skip the checker, even when the hook is installed.
t_contractempty() {
  ckpt after_build
  tune '.guards.contract = {paths: [], deployScript: "deploy", contentPattern: "writer"}'
  fx_in "$PREREVIEW"'contracthook() { echo called >> "$o"; return 1; }
    prereview; [ -z "$go" ]'
  [ "$RC" = 0 ] && [ ! -e "$T/$CASE/order" ] || fail "empty contract invoked hook or blocked: $(cat "$T/$CASE/run.out")"
}

# The landing test repeated the prereview walk. Reuse only a clean pass and
# invalidate it for a changed tree, push history or checker.
t_contractpass() {
  ckpt after_build
  tune '.guards.contract = {paths: ["a.txt"], deployScript: "deploy", contentPattern: "writer"}'
  cat > "$T/$CASE/checker" <<EOF
if [ "\$1" = --base-only ]; then git rev-parse HEAD; exit; fi
echo walk >> "$T/$CASE/order"
EOF
  fx_in "$PREREVIEW"'contracthook() { echo "$T/$CASE/checker"; }
    began() { :; }; pushgate() { echo test >> "$o"; return 1; }
    prereview; [ -z "$go" ] || exit 3
    cardtest
    echo changed >> "$wt/a.txt"; git -C "$wt" add a.txt || exit 4
    cardtest
    git -C "$R" commit -qm advance --allow-empty || exit 5
    cardtest
    echo "echo BLOCKED: writer; exit 2" >> "$T/$CASE/checker"
    contractwaived() { echo waived; }
    cardtest; cardtest'
  allset
  [ "$(paste -sd "|" "$T/$CASE/order")" = "walk|test|walk|test|walk|test|walk|test|walk|test" ] ||
    fail "wrong contract walks across prereview and cardtest: $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

# shellcheck disable=SC2016 # expanded in fx_in
CEILING=$PREREVIEW'vmode="" rv=$REVIEW pretold="" fixtree="" rounds=2 earlier="" rebased="" tfix="" lfix="" privfix="" p1fix=""
    pretest() { :; }; prereview() { go=""; }; began() { :; }
    reviewed() {
      echo review >> "$o"
      printf "%s\n" "[P1] a.txt:1 drops the change" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"
      echo "{}"
    }
    judgeon() { return 1; }
    cardreview
    [ -z "$go" ] || exit 2
    afterreview || exit 3
'
# A rebase, test fix or landing lint fix used to start a review even after the last allowed round.
t_reviewceiling() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in "$CEILING"'
    [ "$after:$stop" = last:max-reviews ] || { echo "default P1 added a review: $after $stop"; exit 1; }
    for path in rebased tfix lfix; do
      ( rounds=0 pass=1
        printf -v "$path" 1
        cardreview
        [ "$go" = end ] || { echo "$path started another review"; exit 1; }
      ) || exit 1
    done'
  [ "$RC" = 0 ] && [ "$(grep -c ^review "$T/$CASE/order")" = 1 ] && [ "$(grep -c "^block: .*reviewsmax" "$T/$CASE/order")" = 3 ] \
    || fail "review limit after rebase, test fix or lint fix: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# The ceiling blocked the opted-in P1 review, or let a later test fix spend a fifth review.
t_finalreview() {
  ckpt after_build
  tune '.review.extraReview = true'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in "$CEILING"'
    [ "$after" = fix ] || exit 4
    p1fix=1 pass=2
    cardreview
    [ -z "$go" ] && afterreview && [ "$after" = last ] || exit 5
    tfix=1 pass=3
    cardreview
    [ "$go" = end ]'
  [ "$RC" = 0 ] && [ "$(grep -cx review "$T/$CASE/order")" = 2 ] && grep -q "^block: .*after 4 reviews" "$T/$CASE/order" \
    || fail "wrong P1 review allowance (exit $RC): $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

# These fixes used to start after the last review and block only on the changed tree.
t_landingfixlimit() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in "$PREREVIEW"'reviewcount=3 go=end tmain="" sec=0 HIDDENFAIL=failed
    began() { [ "$3" != fix ] || { echo fix >> "$o"; exit 5; }; }
    record() { :; }; testrec() { echo "{}"; }; stepwait() { :; }
    pushgate() { :; }; checks() { :; }; hiddenbegin() { :; }; fitpassed() { return 1; }
    contractrun() { CONTRACT_OUT=""; }; cardcheck() { out=failed; return 1; }
    cardtest
    contractrun() { CONTRACT_OUT="BLOCKED: writer"; return 2; }; contractwaived() { return 1; }
    cardtest
    parsecheck=1; parses() { echo broken; return 1; }
    cardtest
    testsigseen() { return 1; }
    hiddenfailed
    zerobounce failed
    [ $? = 1 ] && [ "$go" = end ]'
  [ "$RC" = 0 ] && [ "$(grep -c '^block: .*reviewsmax' "$T/$CASE/order")" = 5 ] ||
    fail "a fix ran without a review left: $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

# A kept patch spent a new build session with all its reviews already used.
t_retrybuildlimit() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in "$PREREVIEW"'mode=session from=c1 was=blocked reviewcount=3
    began() { echo "$3" >> "$o"; exit 1; }
    cardbuild'
  [ "$(head -1 "$T/$CASE/order")" != build ] && grep -q '^block: .*reviewsmax' "$T/$CASE/order" ||
    fail "retry started a build with no reviews left: $(tail "$T/$CASE/run.out")"
}

# A retry lost both the reviews before a port and the review of the port itself.
t_portreviewlimit() {
  resumesetup 7
  portkept 7 c1-7 'review 2: the change needs another review after 3 reviews' 'echo changed > a.txt' '' "$(
    kline c1-7 7 review NO-GO
    kline c1-7 7 review GO
    kline c1-7 7 rebase ok '{"port":true}'
    kline c1-7 7 review NO-GO '{"portDiff":true}'
  )"
  loop retry 7 >/dev/null || fail "retry of the port failed"
  # shellcheck disable=SC2016 # expanded after resumeplan in the retry worktree
  resumed 7 'FXWT=$wt
    '"$PREREVIEW"'c=c9
    cardreview'
  grep -q "^block: .*after 3 reviews" "$T/$CASE/order" || fail "retry reset the review count: $RESUMED $(cat "$T/$CASE/run.out")"
}

# The queue switch used to decide whether the same P3 review reached the fixer.
t_p3minor() { p3review on off; }
t_p3repair() { p3review off on; }
p3review() {
  ckpt after_build
  loop control rules "P3=$1" "p3fix=$2" minorstop=off >/dev/null || fail "could not set P3=$1 p3fix=$2"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in "$PREREVIEW fixes=$2
  "'vmode="" rv=$REVIEW pretold="" fixtree="" rounds=0 earlier="" rebased="" tfix="" lfix="" privfix="" p1fix=""
    pretest() { :; }; prereview() { go=""; }; began() { :; }
    reviewed() { printf "%s\n" "[P3] a.txt:1 typo" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
    judgeon() { return 1; }
    cardreview
    [ -z "$go" ] || exit 2
    afterreview
    if [ "$fixes" = off ]; then
      [ "$res $after" = "GO go" ] && grep -Fxq "MINOR: [P3] a.txt:1 typo" "$wt.review"
    else
      [ "$res $after" = "NO-GO fix" ]
    fi || { echo "$res $after: $(cat "$wt.review")"; exit 3; }'
  [ "$RC" = 0 ] || fail "p3fix=$2 gave the wrong review outcome (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (issue 2938): a fast resolver's merge (fastfit()) or a landing conflict set parsecheck and went back
# to cardreview(), where only pretest() ran mergeparse(), and pretest() returns first once the tests before a review
# ran (pretested) or do not run: a merged file that does not parse went to a review and its judge. c7's change gains
# b.sh, which does not parse; the parse fix must come first, as a fix round with no review (pass not counted), and the
# next pass is reviewed with the check cleared.
t_prereviewparse() {
  ckpt after_build; echo 'if' > "$FXWT/b.sh" && git -C "$FXWT" add b.sh || fail "c7's file that does not parse could not be staged"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'parsecheck=1 pretested=1 FIX="echo true > b.sh && git add b.sh"
    go=end; cardreview; echo "go=$go pass=$pass parsecheck=$parsecheck" >> "$o"; pass=$((pass + 1)); go=end; cardreview'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "session: # A file no longer parses after the card's change was merged onto main: fix that and nothing else|go=next pass=0 parsecheck=1|review" ] \
    || fail "cardreview() with parsecheck set and its tests run (pretested) did not run the merge's parse fix before the review, as a round with no review: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entries h434dc0963867 and hca12cc00a23d. Bug it catches: the review gate (lintgate()) ran before the
# pending parse check of a merge, so a pack's lint read the merged b.sh that does not parse as a finding and its lint
# fix ran first, with no word of the merge; on a pass with a kept review too. The parse fix must come first, alone.
t_prereviewparselint() {
  ckpt after_build; echo 'if' > "$FXWT/b.sh" && git -C "$FXWT" add b.sh || fail "c7's file that does not parse could not be staged"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'parsecheck=1 kept=1 LINTFIX=1 FIX="echo true > b.sh && git add b.sh"
    go=end; cardreview; echo "go=$go pass=$pass" >> "$o"'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "session: # A file no longer parses after the card's change was merged onto main: fix that and nothing else|go=next pass=0" ] \
    || fail "cardreview() with parsecheck set and a kept review ran the review gate's lint fix before the merge's parse fix: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry h616751f96e65. Bug it catches: cardreview() held the staged tree (heldtree(), a ref
# refs/conveyor/reviewed/<tree>) before pretest(); a pass that pretest() ended with no review (go next) left that ref,
# which keeps a tree no review read through git gc.
t_prereviewheld() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'pretest() { go=next; return 0; }; go=end; cardreview; echo "go=$go" >> "$o"'
  allset; [ "$(cat "$T/$CASE/order" 2>/dev/null)" = "go=next" ] || fail "pretest() did not end the pass with no review: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
  [ -z "$(git -C "$FXWT" for-each-ref refs/conveyor/reviewed/)" ] \
    || fail "a pass that pretest() ended with no review held its tree: $(git -C "$FXWT" for-each-ref refs/conveyor/reviewed/)"
}

# Bugs it catches (issue 2938): a missing commit trailer and a refusal of the persisted-contract check were found only
# in cardready() and cardtest(), after the review: their fix voided that review and its judge. The pack asks a
# Checked-by trailer of an added c.txt. 1: the trailer session runs before the review, a round with no review. 2: the
# contract check (its checker stubbed to refuse, no waiver) gets its fix session before the review the same way.
# 3: the trailer gone again after the first session: the check before the review still runs and gives the last
# session (bug it catches: once tsess was set, a missing trailer went on to a review). Then the change that lands,
# the trailer gone once more: cardready() itself blocks it (bug it catches: the check before the review left the
# landing unchecked). Then, the last session spent (tsess 1), cardreview() blocks it before a review (bug it catches:
# the check before the review skipped once tsess was 1).
# 4: a waived refusal goes on to the review with no fix session.
t_prereviewchecks() {
  ckpt after_build; echo c > "$FXWT/c.txt" && git -C "$FXWT" add c.txt || fail "c7's added file could not be staged"
  tune '.commit.trailers = [{"when": "^c\\.txt$", "token": "Checked-by", "ask": "Say who checked it."}]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'FIX="echo \"Checked-by: the test\" > \"$wt.trailers\""
    go=end; cardreview; echo "1 go=$go pass=$pass tsess=$tsess" >> "$o"
    contractrun() { CONTRACT_OUT="BLOCKED: writer w needs a test"; return 2; }; contractwaived() { return 1; }; FIX="echo fixed >> a.txt"
    pass=1; go=end; cardreview; echo "2 go=$go pass=$pass" >> "$o"
    rm -f "$wt.trailers"; FIX="echo \"Checked-by: the test\" > \"\$wt.trailers\""; pass=1; go=end; cardreview; echo "3 go=$go pass=$pass tsess=$tsess" >> "$o"
    rm -f "$wt.trailers"; visgate() { return 0; }; lintrule() { return 1; }; go=end; cardready; echo "3 landing: go=$go" >> "$o"
    pass=1; go=end; cardreview; echo "3 review: go=$go" >> "$o"
    eval "$FIX"; contractwaived() { echo "the owner let it"; }; pass=1; go=end; cardreview'
  local want="session: # A commit trailer is missing: write it and change nothing else|1 go=next pass=0 tsess=pre"
  want+="|session: # Persisted-contract check: fix it and nothing else|2 go=next pass=0"
  want+="|session: # A commit trailer is missing: write it and change nothing else|3 go=next pass=0 tsess=1"
  want+="|block: a commit trailer the pack requires is missing after its one fix session|3 landing: go=end"
  want+="|block: a commit trailer the pack requires is missing after its one fix session|3 review: go=end|review"
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "$want" ] \
    || fail "the trailer and contract checks did not each run their fix before the review, or a trailer missing after the first session reached the review, or cardready() did not block the change that lands with no trailer: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (issue 2938): the checks ran at the top of cardreview() and skipped a pass with a kept review; the
# review gate's lint fix then voided that review (kept cleared) and a new review read a change with no trailer.
t_prereviewafterlint() {
  ckpt after_build; echo c > "$FXWT/c.txt" && git -C "$FXWT" add c.txt || fail "c7's added file could not be staged"
  tune '.commit.trailers = [{"when": "^c\\.txt$", "token": "Checked-by", "ask": "Say who checked it."}]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'kept=1 LINTFIX=1 FIX="echo \"Checked-by: the test\" > \"\$wt.trailers\""
    go=end; cardreview; echo "go=$go pass=$pass" >> "$o"'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "lintfix|session: # A commit trailer is missing: write it and change nothing else|go=next pass=0" ] \
    || fail "a kept review that the review gate's lint fix voided went to a new review with no trailer check first: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: the review gate that runs again after a split's fix (growcheck(), lib/slices.sh, returns 2) did not
# set lintfixed when its lint fix ran, so a P1 of the review after that lint fix alone still got a fix round
# (afterreview()). The first gate passes here; the second fixes lint, and the review must start with lintfixed set.
t_prereviewgrowlint() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'grown="" lintfixed="" GROWN=""; growcheck() { GROWN=1; return 2; }
    lintgate() { [ -n "$GROWN" ] || return 0; echo lintfix >> "$o"; return 2; }; pretest() { echo "review lintfixed=$lintfixed" >> "$o"; exit 0; }
    go=end; cardreview'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "lintfix|review lintfixed=1" ] \
    || fail "the review after the lint fix of the gate after a split's fix did not start with lintfixed set: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (#3186): the proof check of a changed proved test (bugreproof(), lib/bugcase.sh) ran only before the
# split's fix, so a lint finding in a proved test, unlocked for the lint fix after that split, went to review unproved.
# The first gate passes; the second fixes lint; bugreproof() records each call and whether that lint fix came first.
t_prereviewgrowproof() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'grown="" lintfixed="" GROWN=""; growcheck() { GROWN=1; return 2; }
    lintgate() { [ -n "$GROWN" ] || return 0; echo lintfix >> "$o"; return 2; }; bugreproof() { echo proof >> "$o"; }
    go=end; cardreview'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "proof|lintfix|proof|review" ] \
    || fail "the proof check did not run again after the lint fix of the gate after a split's fix, before the review: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry hf9d13139e0ee. Bug it catches: a failed test before the review fitted the card onto a moved main
# that is red (pretest(): again), and the card went straight to its review: the merge settle() made (parsecheck) was
# never parsed, so b.sh that does not parse reached the review. The parse fix must run first, a round with no review.
t_pretestfitparse() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PRETEST"'FIT="echo if > b.sh && git add b.sh && parsecheck=1 RED=1"; FIX="echo true > b.sh && git add b.sh"
    go=end; pretest; echo "go=$go pass=$pass" >> "$o"'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "tests 1|session: # A file no longer parses after the card's change was merged onto main: fix that and nothing else|go=next pass=0" ] \
    || fail "pretest() sent a card fitted onto a red main to its review with the merge's files not parsed: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry h58271f12fea5. Bug it catches: a failed test before the review fitted the card onto a moved main
# (pretest(): again) and its tests ran again there, but the persisted-contract check (contractgate()) had run only on
# the tree before the fit, so the review read a change the check never saw. Its refusal must come before the tests run
# again, as a fix round with no review.
t_pretestfitcontract() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PRETEST"'FIT="echo moved >> a.txt && git add a.txt"; FIX="echo fixed >> a.txt"
    contractrun() { CONTRACT_OUT="BLOCKED: writer w needs a test"; return 2; }; contractwaived() { return 1; }
    go=end; pretest; echo "go=$go pass=$pass" >> "$o"'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "tests 1|session: # Persisted-contract check: fix it and nothing else|go=next pass=0" ] \
    || fail "pretest() ran the tests on a card fitted onto a moved main, and went on to review, with no persisted-contract check of the fitted tree: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry hd3f1d3c64677. Bug it catches: if began() stops adding `before: "review"` when tbefore=review, a
# machine hold during pretest() (cardfailed() at lib/cardland.sh) writes an unmarked `start test` line and the Board
# shows Review as skipped. Runs real pretest(), cardfailed() and began().
t_pretestmachinehold() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=1 rounds=0
    pretested="" tmain="" voids=0 tbefore="" tfix="" pretfix="" fc="" TN=0
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    testskip() { return 1; }; owntests() { echo a.test.sh; }; treecheck() { :; }; stepwait() { :; }; slowtests() { :; }
    voidrun() { return 1; }; passrec() { echo "{}"; }; pretestseen() { :; }; testrulespass() { :; }; depsmissing() { :; }
    testfails() { echo "{}"; }; failline() { echo "{}"; }; redbrief() { :; }; giveway() { :; }; switchcode() { :; }; capmark() { :; }
    tests() { TN=$((TN + 1)); [ "$TN" != 1 ]; }
    verdicts() { echo "{\"verdicts\":[{\"case\":\"t1\",\"verdict\":\"machine\"}]}"; }
    repairlane() { REPAIRED="not a repair"; return 1; }
    holdwaited() { :; }; settle() { return 0; }
    go=end; pretest'
  local lines
  lines=$(jq -sc '[.[] | select(.card == "c7" and ((.step == "start" and .of == "test") or .step == "test")) | [.step, .result, (.before // null)]]' "$ST/cards.jsonl")
  [ "$RC" = 0 ] && [ "$lines" = '[["start","ok","review"],["test","held","review"],["start","ok","review"],["start","ok","review"],["test","pass","review"]]' ] \
    || fail "machine hold in pretest() did not mark the held start test line with before review: rc=$RC lines=$lines out=$(cat "$T/$CASE/run.out" 2>&1)"
}
