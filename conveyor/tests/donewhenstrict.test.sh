#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"

# A retired mutation setting must not send a card with only mutation targets to build or close its issue.
t_dwmutblock() {
  setup '[]'
  fx_wt : page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'c=c7 n=7 wt=$FXWT br="" mode=""
    CARDCTL="{\"rules\":{\"mutwhen\":\"both\"}}"
    issue="{\"body\":\"## Done when\\n- Mutation score 90%\\n- Kill all mutants\"}"
    block() { echo "$4"; }
    keptrep() { exit 2; }
    cardbuild'
  [ "$RC" = 0 ] && [ ! -s "$STUB/closed" ] && grep -q "Mutation checks.*## Owner decisions.*retry.*close the issue" "$T/$CASE/run.out" \
    || fail "expected a block before build with both choices, no issue close (exit $RC): $(cat "$T/$CASE/run.out" "$STUB/closed" 2>/dev/null)"
}

# A blocked user bus used to spend the Done-when fix before Test could catch a real failure.
t_dwcage() {
  setup '[]'
  fx_wt 'echo "grep -qx two b.txt" > a.test.sh' b.txt one
  echo 'bash a.test.sh' > "$STUB/test-cmd"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT br="" docpass="" parsecheck="" tmain="" tfix=$TESTFIXES
    issue="{\"body\":\"## Done when\\n- The line test passes\"}"
    sprompt=$(cardprompt c7 "header" "$(cardrules "$issue")" "brief") || exit 2
    [[ $sprompt == *"systemd-run --user"*"D<n> met: [likely]"* ]] || exit 3
    lastreply() { cat "$1"; }
    session() { echo "unexpected fix" >&2; return 1; }
    block() { echo "$4"; }
    printf "## Done when\nD1 met: [likely] a.test.sh line (sandbox blocked systemd-run --user, pending Conveyor Test)\n" > "$wt.out"
    checked "$c" "$n" "$wt" "$issue" "$sprompt" build "{}" || exit 4
    settle() { :; }
    verdicts() { echo "{\"verdicts\":[]}"; }
    cardlanding'
  grep -qF "the changed tests failed again" "$T/$CASE/run.out" &&
    jq -se 'any(.step == "test" and .result == "fail") and all(.step != "fix" and .of != "fix")' "$ST/cards.jsonl" >/dev/null \
    || fail "expected Test without a Done-when fix and a block on the failing line (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A builder's not met line used to reach review without a fix or a block.
t_dwunmet() {
  setup '[]'
  fx_wt 'echo new > page.md' page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lastreply() { cat "$1"; }
    began() { :; }
    ownerwait() { :; }
    record() { :; }
    block() { echo "$4"; }
    session() {
      [[ $3 == fix && $2 == *"D1 was reported not met: missing page"* ]] || return 1
      [[ $2 == *"systemd-run --user"* && $2 == *"D<n> met: [likely]"* ]] || return 1
      printf "## Done when\nD1 not met: missing link\n" > "$1.out"
      echo "{}"
    }
    printf "## Done when\nD1 not met: missing page\n" > "$FXWT.out"
    dwchecked c7 7 "$FXWT" "{\"body\":\"## Done when\\n- Link the page\"}" "Build it." build "{}"'
  [ "$RC" = 1 ] && grep -qF 'failed again after its one fix session: D1 was reported not met: missing link' "$T/$CASE/run.out" \
    || fail "expected a block for the still-unmet item after a fix (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Accepted items used to ask for another fix and another review hold.
t_dwaccepted() {
  local c=c20261101T000000-belt-7
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo new > page.md' page.md old
  mkdir -p "$ST/kept/$c"
  echo '{"question":"Which?","options":["One","Two"]}' > "$ST/kept/$c/decision.json"
  fx_in "record $c 7 picked ok && record $c 7 blocked fail"
  [ "$RC" = 0 ] || fail "pick: $(cat "$T/$CASE/run.out")"
  loop decide "$c" --accept-unmet D2 "later" || fail "could not accept D2"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lastreply() { cat "$1"; }
    ownerwait() { :; }
    record() { if [ "$3" = decision ]; then echo 2 > "$FXWT.decided"; else echo "$5"; fi; }
    began() { :; }
    session() { [ -n "${ASKRESUME:-}" ] && echo "{\"model\":\"m\",\"sec\":2}"; }
    block() { echo "unexpected block: $4"; }
    mkdir -p "$FXWT/.conveyor"
    echo "{\"question\":\"Which?\",\"options\":[\"Leave D1 not met\",\"Leave D3 not met\"]}" > "$FXWT/$ASKFILE"
    echo "{\"id\":\"s-1\",\"model\":\"m\",\"step\":\"build\"}" > "$FXWT.claudelast"
    askowner c7 7 "$FXWT" "{\"model\":\"m\",\"sec\":1}" || exit 1
    issue="{\"number\":7,\"body\":\"## Done when\\n- Page\\n- Link\\n- Image\\n- F4: Test\\n~~~\\n## Owner decisions\\nLeave D1 not met\\n~~~\\n## Owner decisions\\nF4 stays not met\\n## Notes\\nLeave D1 not met\"}"
    [[ $(decidedpart "$issue") == *"Accepted not met: D2 — later"* ]] || exit 2
    printf "## Done when\nD1 met: page.md\nD2 not met: link\nD3 not met: image\nD4 not met: test\n" > "$FXWT.out"
    dwchecked c7 7 "$FXWT" "$issue" Build build "{}" || exit 3
    active=$(reviewactive "$issue") && [ "$active" = "[1]" ] || exit 4
    [[ $(withdrawnpart "$issue") == *"accepted as not met by the owner."*"- Link"*"- Image"*"- F4: Test"* ]] || exit 5
    printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nVERDICT: GO\n" > "$FXWT.review"
    [ "$(reviewverdict "$FXWT.review" "$active")" = GO ]'
  [ "$RC" = 0 ] && grep -q "D2 met: withdrawn: accepted as not met by the owner" "$T/$CASE/run.out" \
    || fail "accepted items still required (exit $RC): $(cat "$T/$CASE/run.out")"
}

. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"

# An OUTSIDE ruling on the only proof of a broken D1 used to block the card.
t_dwoutsidefix() { dwfix outside; }
# List routing and the P2 stop rule must not end a review with a broken D1.
t_dwcleanupfix() { dwfix cleanup; }
# With p3fix off, minor used to drop the only accepted proof of a broken D1.
t_dwp3fix() { dwfix harm; }
# A P3 that minor would drop must not hide the OUTSIDE blocker on retry.
t_dwmixedfix() { dwfix mixed; }
dwfix() {
  ckpt after_build
  if [[ $1 == harm || $1 == mixed ]]; then
    loop control rules p3fix=off >/dev/null || fail "could not turn p3fix off"
  fi
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$PREREVIEW scenario=$1
  "'issue="{\"body\":\"## Done when\\n- Return 503 on error\\n- Log errors\"}"
    REVIEW_PAUSE=0 vmode="" rv=$REVIEW pretold="" fixtree="" rounds=0
    pretest() { :; }; prereview() { go=""; }; began() { :; }; warmon() { :; }; warmoff() { :; }
    review() {
      : > "$1.events"
      local priority=P2
      [[ $scenario != harm && $scenario != mixed ]] || priority=P3
      printf "%s\n" "[$priority] old.sh:1 catches errors and returns 200" > "$1.review"
      [[ $scenario != mixed ]] || echo "[P3] old.sh:3 logs twice" >> "$1.review"
      printf "%s\n" "DONE-WHEN: D2 holds" "USER-VISIBLE: no" "VERDICT: NO-GO" >> "$1.review"
      echo "{}"
    }
    judgeon() { echo "[]"; }
    judgecall() {
      [[ $2 == *"answer ACCEPT and name D<n>"* && $3 == *"Active Done-when items: [1,2]"* ]] || exit 4
      case $scenario in
        outside|mixed) echo "F1 OUTSIDE: harm: unchanged handler" > "$1.judge" ;;
        *) echo "F1 ACCEPT: $scenario: D1 does not hold. Cost to every card: none" > "$1.judge" ;;
      esac
      [[ $scenario != mixed ]] || echo "F2 ACCEPT: harm: duplicate log. Cost to every card: none" >> "$1.judge"
      echo "{}"
    }
    reviewlines() { :; }
    cardreview
    [ "$go" = "" ] && [ "$res" = NO-GO ] || exit 2
    earlier="" rebased="" tfix="" lfix="" privfix="" p1fix=""
    afterreview
    [ "$after" = fix ] || exit 3
    fixlines "$wt" "$(numbered "$wt")" >> "$o"
    [ ! -s "$wt.outside" ] || exit 5
    [[ $scenario == outside ]] || exit 0
    # With both holds, an unrelated old defect must still reach follow-up filing.
    printf "%s\n" "[P2] old.sh:2 loses a setting" "DONE-WHEN: D1 holds" "DONE-WHEN: D2 holds" "VERDICT: NO-GO" > "$wt.review"
    judged "$c" "$n" "$wt" brief "{}" "$issue" "" "" "[1,2]" >/dev/null
    grep -q "^OUTSIDE: .*loses a setting" "$wt.review" && [ "$(verdict "$wt.review")" = GO ] || exit 6
    followups "$c" "$(jq -c ".[0]" "$STUB/issues.json")" "$wt.review" || exit 7
    grep -q "loses a setting" "$STUB/filed"'
  allset
  [ "$RC" = 0 ] && grep -qE "^E[0-9]+ .*old.sh:1 catches errors and returns 200" "$T/$CASE/order" \
    && grep -q "missing DONE-WHEN: D1 holds$" "$T/$CASE/order" \
    || fail "expected a fix round with the old handler and D1 (exit $RC): $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

# Bug caught: promoted GO via $5 did not name missing DONE-WHEN holds on retry and masked attempt 2's reason;
# truly missing verdicts on attempt 2 must still say no clear verdict, and rc=2 retries must keep instructions unchanged.
dwreviewholds_retry() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'wt=$FXWT REVIEW_PAUSE=17
    # A missing hold must skip sleep entirely, even for a promoted GO.
    sleep() { echo "$1" >> "$wt.pauses"; }
    printf "DECLINED: [P2] a.txt:1 not an issue\nDONE-WHEN: D1 holds\nUSER-VISIBLE: no\nVERDICT: GO\n" > "$wt.review"
    review() {
      printf "%s\n" "$3" > "$wt.ins.prom"
      printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nVERDICT: GO\n" > "$1.review"
      echo "{}"
    }
    why=$(reviewed "$wt" brief "" "[1,3,5]" "{\"model\":\"m\"}") && exit 1
    grep -qF "The first attempt returned GO without these required lines: DONE-WHEN: D3 holds, DONE-WHEN: D5 holds." "$wt.ins.prom" \
      && ! grep -qF "DONE-WHEN: D1 holds" "$wt.ins.prom" || { echo "promoted ins: $(cat "$wt.ins.prom")"; exit 2; }
    [[ $why == *"the GO is missing DONE-WHEN: D3 holds, DONE-WHEN: D5 holds"*"run again after 0s: the GO is missing DONE-WHEN: D3 holds, DONE-WHEN: D5 holds"* ]] \
      && [[ $why != *"the review ended without one clear verdict"* ]] || { echo "promoted why: $why"; exit 3; }
    # Attempt 2 with truly no verdict still reports no clear verdict.
    review() {
      printf "%s\n" "$3" > "$wt.ins.nov"
      printf "No verdict line here.\n" > "$1.review"
      echo "{}"
    }
    printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nVERDICT: GO\n" > "$wt.review"
    why=$(reviewed "$wt" brief "" "[1,3]" "{\"model\":\"m\"}") && exit 4
    [[ $why == *"the GO is missing DONE-WHEN: D3 holds"*"run again after 0s: the review ended without one clear verdict"* ]] \
      || { echo "no-verdict why: $why"; exit 5; }
    [ ! -e "$wt.pauses" ] || exit 8
    reviewed "$wt" brief "" "[1,3]" && exit 9
    [ "$(cat "$wt.pauses")" = 17 ] || exit 10
    # Non-zero exit (rc=2) on attempt 1 leaves retry instructions unchanged even if stale GO is in $wt.review.
    printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nVERDICT: GO\n" > "$wt.review"
    rm -f "$wt.rc1" "$wt.ins.rc.1" "$wt.ins.rc.2"
    review() {
      if [ ! -e "$wt.rc1" ]; then
        : > "$wt.rc1"
        [ -z "${stall:-}" ] || echo now > "$wt.stalled"
        printf "%s\n" "$3" > "$wt.ins.rc.1"
        echo "review timed out"
        return 2
      fi
      printf "%s\n" "$3" > "$wt.ins.rc.2"
      printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nDONE-WHEN: D3 holds\nVERDICT: GO\n" > "$1.review"
      echo "{}"
    }
    reviewed "$wt" brief "" "[1,3]" >/dev/null || exit 6
    [ -s "$wt.ins.rc.2" ] && ! grep -qF "The first attempt returned GO" "$wt.ins.rc.2" || { echo "rc=2 ins: $(cat "$wt.ins.rc.2")"; exit 7; }
    [ "$(paste -sd , "$wt.pauses")" = 17,17 ] || exit 11
    rm -f "$wt.rc1"
    stall=1 reviewed "$wt" brief "" "[1,3]" >/dev/null || exit 12
    [ "$(paste -sd , "$wt.pauses")" = 17,17,17 ] || exit 13'
  [ "$RC" = 0 ] || fail "promoted GO retry, true no-verdict reason, or rc=2 retry instructions (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: reviewholds() rejected harmless Markdown wrappers and NOTFINDING let counts()/minor() treat them as findings,
# while negations, prose, D0, and malformed wrappers must still be rejected.
dwreviewholds_wrap() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'wt=$FXWT
    ctl() { echo "{\"rules\":{\"p3fix\":false}}"; }
    while IFS= read -r line; do
      printf "USER-VISIBLE: no\n%s\nVERDICT: GO\n" "$line" > "$wt.review"
      [ "$(reviewholds "$wt.review")" = "[5]" ] || { echo "good reviewholds ($line): $(reviewholds "$wt.review")"; exit 1; }
      [ "$(reviewverdict "$wt.review" "[5]")" = GO ] || { echo "good reviewverdict ($line)"; exit 2; }
      [ -z "$(grep -Ev "$UNRECORDED" "$wt.review")" ] || { echo "good UNRECORDED ($line): $(grep -Ev "$UNRECORDED" "$wt.review")"; exit 3; }
      printf "[P2] a.txt:1 real bug\n%s\nUSER-VISIBLE: no\nVERDICT: NO-GO\n" "$line" > "$wt.review"
      [ "$(counts "$wt.review")" = "{\"P0\":0,\"P1\":0,\"P2\":1,\"P3\":0}" ] || { echo "good counts ($line): $(counts "$wt.review")"; exit 4; }
    done <<'\''GOOD'\''
`DONE-WHEN: D5 holds`
- DONE-WHEN: D5 holds
* DONE-WHEN: D5 holds
DONE-WHEN: D5 holds.
- `DONE-WHEN: D5 holds.`
  - **DONE-WHEN: D5 holds.**  
- **`DONE-WHEN: D5 holds`**
GOOD
    # Multi-item numeric sorting + deduplication + minor() promotion with a wrapped hold.
    cat <<'\''MINOR'\'' > "$wt.review"
[P3] a.txt:2 redundant word
- DONE-WHEN: D10 holds
`DONE-WHEN: D2 holds`
- `DONE-WHEN: D2 holds.`
VERDICT: NO-GO
MINOR
    minor "$wt"
    [ "$(reviewholds "$wt.review")" = "[2,10]" ] && [ "$(reviewverdict "$wt.review" "[2,10]")" = GO ] \
      && [ "$(counts "$wt.review")" = "{\"P0\":0,\"P1\":0,\"P2\":0,\"P3\":1}" ] || { echo "minor wrap: $(cat "$wt.review")"; exit 8; }
    while IFS= read -r line; do
      printf "USER-VISIBLE: no\n%s\nVERDICT: GO\n" "$line" > "$wt.review"
      [ "$(reviewholds "$wt.review")" = "[]" ] || { echo "bad reviewholds ($line): $(reviewholds "$wt.review")"; exit 5; }
      [ "$(reviewverdict "$wt.review" "[5]")" = none ] || { echo "bad reviewverdict ($line)"; exit 6; }
      printf "%s\nUSER-VISIBLE: no\nVERDICT: NO-GO\n" "$line" > "$wt.review"
      [ "$(counts "$wt.review")" = "{\"P0\":0,\"P1\":1,\"P2\":0,\"P3\":0}" ] || { echo "bad counts ($line): $(counts "$wt.review")"; exit 7; }
    done <<'\''BAD'\''
DONE-WHEN: D5 does not hold
- DONE-WHEN: D5 does not hold
DONE-WHEN: D5 holds (maybe)
Note: DONE-WHEN: D5 holds
DONE-WHEN: D0 holds
`DONE-WHEN: D5 holds
`DONE-WHEN: D5 holds**
DONE-WHEN: D5 holds..
BAD'
  [ "$RC" = 0 ] || fail "Markdown wrappers in reviewholds/NOTFINDING/counts (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Contract matrix: a GO could omit D3 or count withdrawn D2 in its place, even on a kept review;
# retry instructions also omitted the missing D<n> holds line and attempt 2 masked it as no clear verdict.
dwreviewholds_confirm() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$PREREVIEW"'issue="{\"body\":\"## Done when\\n- Link the page\\n- Mutation score 90%\\n- Check the link\"}"
    REVIEW_PAUSE=17 vmode="" mode=land
    sleep() { echo "unexpected delay of ${1}s" >> "$o"; }
    review() {
      echo try >> "$o"
      printf "%s\n" "$3" > "$wt.ins.$(grep -cx try "$o")"
      if [ "$2" != brief ]; then
        # A cold retry repeated the brief and lost D1 and the visibility answer when only D3 came back.
        [[ $2 == "D3: Check the link" && $3 != *"full instructions"* ]] || { echo "cold retry: $2 $3"; return 1; }
        printf "%b\n" "$reply" > "$1.review"
      else
        printf "The page is linked.\nUSER-VISIBLE: no\nDONE-WHEN: D1 holds\nDONE-WHEN: D2 holds\nVERDICT: GO\n" > "$1.review"
      fi
      echo "{}"
    }
    reply="VERDICT: GO"
    why=$(reviewed "$wt" brief "" "[1,3]") && exit 1
    ! grep -qF "The first attempt returned GO" "$wt.ins.1" || { echo "attempt 1 ins unexpected: $(cat "$wt.ins.1")"; exit 5; }
    grep -qF "The first attempt returned GO without these required lines: DONE-WHEN: D3 holds." "$wt.ins.2" \
      && ! grep -qF "DONE-WHEN: D1 holds" "$wt.ins.2" || { echo "attempt 2 ins: $(cat "$wt.ins.2")"; exit 6; }
    [[ $why == *"the GO is missing DONE-WHEN: D3 holds"*"run again after 0s: the GO is missing DONE-WHEN: D3 holds"* ]] \
      && [[ $why != *"the review ended without one clear verdict"* ]] || { echo "$why"; exit 4; }
    cardreview
    [ "$go" = end ] || exit 2
    # A disputed D3 must not turn the first GO prose into a second finding.
    reply="[P2] page.md:1 D3 link is broken\nVERDICT: NO-GO"
    reviewed "$wt" brief "full instructions" "[1,3]" || exit 8
    [ "$(reviewverdict "$wt.review" "[1,3]")" = NO-GO ] &&
      counts "$wt.review" | jq -e ".P2 == 1 and add == 1" || exit 9
    reply="DONE-WHEN: D3 holds\nVERDICT: GO"
    reviewed "$wt" brief "full instructions" "[1,3]" || exit 3
    [ "$(visible "$wt.review")" = no ] && [ "$(grep -c "^VERDICT:" "$wt.review")" = 1 ] || exit 7
    cardreview
    [ -z "$go" ] && [ "$res" = GO ] || exit 10
    # When both lines were missing the engine repeated the whole review.
    review() {
      if [ ! -e "$wt.firsttry" ]; then
        echo "VERDICT: GO"
      elif [[ $2 == "D1: Link the page" && $3 != *"full instructions"* && $3 == *"USER-VISIBLE: no"*"DONE-WHEN: D1 holds"* ]]; then
        printf "DONE-WHEN: D1 holds\nUSER-VISIBLE: no\n"
      fi > "$1.review"
      echo "{}"
    }
    rm -f "$wt.firsttry"
    reviewed "$wt" brief "full instructions" "[1]" "" "" normal && [ "$(visible "$wt.review")" = no ]'
  [ "$RC" = 0 ] && [ "$(paste -sd "|" "$T/$CASE/order")" = "try|try|block: review 0: the GO is missing DONE-WHEN: D3 holds|try|try|try|try" ] \
    || fail "expected missing D3 to block, disputed D3 to give one P2, then GO with D1 and D3 (exit $RC): $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}
# A confirmation that reworded the same visibility answer blocked an otherwise complete GO.
t_dwconfirmvisible() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$PREREVIEW"'issue="{\"body\":\"## Done when\\n- Check the link\"}"
    review() {
      : > "$1.events"
      : > "$1.err"
      if [ "$2" = brief ]; then
        printf "USER-VISIBLE: %s\nVERDICT: GO\n" "$original"
      else
        printf "DONE-WHEN: D1 holds\nUSER-VISIBLE: %s\nVERDICT: GO\n" "$answer"
      fi > "$1.review"
      echo "{}"
    }
    original=no answer="yes: new link"
    why=$(reviewed "$wt" brief "" "[1]" "" "" normal) && exit 1
    [[ $why == *"exactly one USER-VISIBLE"* ]] || exit 2
    checkanswer() {
      local vmode=$1 original=$2 answer=$3
      reviewed "$wt" brief "" "[1]" "" "" "$vmode" && [ "$(visible "$wt.review" "$vmode")" = "$original" ] || exit 3
    }
    checkanswer normal no no
    checkanswer normal "yes: The card page shows a new link" "yes: Staff see a new link on the card page"
    checkanswer held matches matches
    checkanswer held "differs: The link is missing" "differs: Staff cannot see the link"'
  [ "$RC" = 0 ] || fail "confirmation must agree with the first visibility answer (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A confirmation lost the builder's proof and cleared the first review's trust marker.
t_dwconfirmtrust() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$PREREVIEW"'issue="{\"body\":\"## Done when\\n- Check the command\"}"
    printf "subprocess.run(cmd)\n" > "$wt/run.py"
    git -C "$wt" add run.py || exit 1
    rv=$REVIEW active="[1]" vmode="" pretold="" fixtree="" more=$(printf "\n\nD1 met: run.py:1")
    warmon() { :; }; warmoff() { :; }
    seat() { echo "{\"model\":\"claude-test\",\"effort\":\"low\",\"agent\":\"claude\"}"; }
    seatwait() { :; }
    claudereview() {
      if [[ $3 == *"$SECURITYCHECK"* ]]; then
        printf "USER-VISIBLE: no\nVERDICT: GO\n"
      elif [[ $2 == "D1: Check the command$more" ]]; then
        printf "DONE-WHEN: D1 holds\nVERDICT: GO\n"
      else
        echo "unexpected brief: $2"
      fi > "$1.review"
      echo "{}"
    }
    freshreview
    [ "$tb" = true ] && [ "$(reviewverdict "$wt.review" "$active")" = GO ]'
  [ "$RC" = 0 ] || fail "confirmation lost trust or proof: $(cat "$T/$CASE/run.out" "$FXWT.review")"
}

t_dwreviewholds() {
  ckpt after_build
  dwreviewholds_confirm
  dwreviewholds_retry
  dwreviewholds_wrap

  # GO prose invented findings, but ignoring all GO lines also lost minor P3s.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'wt=$FXWT
    ctl() { echo "{\"rules\":{\"p3fix\":false}}"; }
    for row in prose minor; do
      echo "$row"
      if [ "$row" = prose ]; then
        printf "%s\n" "Status: I read the diff." "ALREADY-DONE: Main already covers this." "The check passes." "VERDICT: GO" > "$wt.review"
        check="all(.[]; . == 0)"
      else
        printf "%s\n" "[P3] a.txt:2 redundant word" "VERDICT: NO-GO" > "$wt.review"
        minor "$wt"
        grep -q "^MINOR: \[P3\]" "$wt.review" || exit 1
        check=".P3 >= 1"
      fi
      [ "$(reviewverdict "$wt.review" "[]")" = GO ] && counts "$wt.review" | jq -e "$check" || exit 2
    done'
  [ "$RC" = 0 ] || fail "GO counts (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.review")"

  # An omitted result lost earlier proof, while an explicit retraction or owner decision must replace it.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'wt=$FXWT
    lastreply() { cat "$1"; }
    began() { :; }
    ownerwait() { :; }
    session() { echo "{}"; }
    block() { echo "$4"; }
    step=build
    body="## Done when\n- Page\n- Link"
    for row in build omitted retracted accepted; do
      echo "$row"
      case $row in
        build) reply="D1 met: page.md\nD2 not met: missing link"; reason="D2 was reported not met"; open="[\"D2: Link\"]" ;;
        omitted) reply="D2 met: link added"; reason="D1: no"; open="[]" ;;
        retracted) reply="D1 not met: removed\nD2 met: link added"; reason="D1 was reported not met"; open="[\"D1: Page\"]" ;;
        accepted) body+="\n## Owner decisions\nLeave D1 not met"; open="[]" ;;
      esac
      printf "## Done when\n%b\n" "$reply" > "$wt.out"
      if why=$(dwchecked c7 7 "$wt" "{\"number\":7,\"body\":\"$body\"}" Build "$step" "{}"); then
        [ "$row" = accepted ] || exit 1
      else
        [[ $row != accepted && $why == *"$reason"* ]] || { echo "$why"; exit 2; }
      fi
      got=$(dwopen c7) && [ "$got" = "$open" ] || { echo "$got"; exit 3; }
      step=fix
    done'
  [ "$RC" = 0 ] || fail "builder or open items (exit $RC): $(cat "$T/$CASE/run.out")"

  # A decline or a sweep of findings outside the diff could turn a lone blocker into GO.
  loop control judge on || fail "enable judge"
  loop control judge skip-p01 off || fail "enable judging P0/P1"
  ctlset '.judgeRare = ["P0","P1","P2"]' # Older records could include P0 and P1.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'wt=$FXWT
    record c7 7 review NO-GO "{}" || exit 1
    judgecall() { echo "F1 $ruling" > "$1.judge"; echo "{}"; }
    for level in P0 P1; do
      for ruling in "DECLINE: rare case: cold start" "DECLINE: other: unlikely" "ACCEPT: self-heals: stale read. Cost to every card: none"; do
        echo "$level $ruling"
        printf "[%s] b.txt:1 lost write\nVERDICT: NO-GO\n" "$level" > "$wt.review"
        fields=$(judged c7 7 "$wt" brief "{}") || exit 2
        jq -e ".judge | .failed == null and .accepted[0].place == \"outside\"" <<<"$fields" || { echo "$fields"; exit 3; }
        [ "$(reviewverdict "$wt.review" "[]")" = NO-GO ] && grep -qF "[$level] b.txt:1" "$wt.review" || exit 4
      done
    done'
  [ "$RC" = 0 ] || fail "Judge dropped a blocker (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.review")"
}

# Full-suite certification Done-when items (local-checks.sh --full, test.full, test.wholeCommands) used to block
# sandbox build/fix/review, while compound, targeted, shell-metachar, and ordinary unmet items must still block.
t_dwfullsuite() {
  setup '[]'
  tune '.test.full = "bash scripts/verify-all.sh" | .test.wholeCommands = ["conveyor/conveyor.test.sh"]'
  fx_wt 'echo new > page.md' page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'wt=$FXWT
    lastreply() { cat "$1"; }
    began() { :; }
    ownerwait() { :; }
    session() { echo "unexpected fix session" >&2; return 1; }
    block() { echo "blocked: $4"; }
    issue="{\"number\":7,\"body\":\"## Done when\\n- Update page.md\\n- \`scripts/ci/local-checks.sh --full\` passes\\n- \`scripts/verify-all.sh\` passes cleanly.\\n- \`bash conveyor/conveyor.test.sh\` passes\"}"
    wp=$(withdrawnpart "$issue") || exit 1
    [[ $wp == *"Conveyor-owned:"*"scripts/ci/local-checks.sh --full"*"scripts/verify-all.sh"*"conveyor/conveyor.test.sh"* ]] || { echo "wp: $wp"; exit 2; }
    [[ $wp != *"Update page.md"* ]] || { echo "wp included D1: $wp"; exit 3; }
    # Full-suite-only issue must not trigger mutation-off dwallgone block before build.
    ! dwallgone "{\"number\":8,\"body\":\"## Done when\\n- scripts/ci/local-checks.sh --full passes\"}" || exit 4
    # Builder reports D1 met, D2 not met (sandbox cannot run full suite), omits D3 and D4: precheck and dwchecked pass without fix.
    printf "## Done when\nD1 met: page.md updated\nD2 not met: sandbox cannot run full suite\n" > "$wt.out"
    git -C "$wt" add -A
    [ -z "$(dwform "$wt" "$issue" "$wt.out")" ] || { echo "dwform failed: $(dwform "$wt" "$issue" "$wt.out")"; exit 5; }
    dwchecked c7 7 "$wt" "$issue" Build build "{}" || exit 6
    [ "$(dwopen c7)" = "[]" ] || { echo "dwopen: $(dwopen c7)"; exit 7; }
    grep -qF "D2 met: withdrawn: Conveyor-owned full-suite check" "$wt.donewhen" || { cat "$wt.donewhen"; exit 8; }
    # Review requires DONE-WHEN holds only for active D1, not Conveyor-owned D2..D4.
    active=$(reviewactive "$issue") && [ "$active" = "[1]" ] || { echo "active: $active"; exit 9; }
    REVIEW_PAUSE=0
    review() { printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nVERDICT: GO\n" > "$1.review"; echo "{}"; }
    reviewed "$wt" brief "" "$active" >/dev/null && [ "$(reviewverdict "$wt.review" "$active")" = GO ] || exit 10
    review() { printf "USER-VISIBLE: no\nVERDICT: GO\n" > "$1.review"; echo "{}"; }
    why=$(reviewed "$wt" brief "" "$active") && exit 13
    [[ $why == *"the GO is missing DONE-WHEN: D1 holds"* ]] || { echo "why: $why"; exit 14; }
    # Strict allowlist: targeted tests, compound clauses, non-pass predicates, metachars, and .. stay active and block when unmet.
    strict="{\"number\":9,\"body\":\"## Done when\\n- \`scripts/ci/local-checks.sh --full\` passes and page.md has link\\n- \`scripts/ci/local-checks.sh --only lint\` passes\\n- \`scripts/ci/local-checks.sh --full\` logs timing\\n- \`bash conveyor/conveyor.test.sh dwunmet\` passes\\n- \`scripts/ci/local-checks.sh --full; echo ok\` passes\\n- \`scripts/ci/local-checks.sh --full && true\` passes\\n- \`scripts/ci/local-checks.sh --full | cat\` passes\\n- \`../scripts/ci/local-checks.sh --full\` passes\\n- Link the page\"}"
    sactive=$(reviewactive "$strict") && [ "$sactive" = "[1,2,3,4,5,6,7,8,9]" ] || { echo "strict active: $sactive"; exit 11; }
    # Ordinary unmet Done-when item still triggers fix and blocks when still unmet.
    session() { printf "## Done when\nD1 not met: still missing\n" > "$1.out"; echo "{}"; }
    ord="{\"number\":10,\"body\":\"## Done when\\n- Link the page\\n- scripts/ci/local-checks.sh --full passes\"}"
    printf "## Done when\nD1 not met: missing link\n" > "$wt.out"
    ! dwchecked c10 10 "$wt" "$ord" Build build "{}" || exit 12
    # Bug caught: fullsuitecmds() and dwgoneargs() used to hide a broken pack behind [], leaving a test.full item active
    # and blocking as "not met" with no pack diagnostic.
    printf "{bad\n" > "$MAIN/.conveyor/project.json"
    err=$(fullsuitecmds 2>&1) && { echo "fullsuitecmds succeeded on broken pack: $err"; exit 15; }
    [[ $err == *"conveyor pack:"* ]] || { echo "fullsuitecmds missing pack error: $err"; exit 16; }
    err=$(withdrawnpart "$issue" 2>&1) && { echo "withdrawnpart succeeded on broken pack: $err"; exit 17; }
    [[ $err == *"conveyor pack:"* ]] || { echo "withdrawnpart missing pack error: $err"; exit 18; }
    err=$(reviewactive "$issue" 2>&1) && { echo "reviewactive succeeded on broken pack: $err"; exit 19; }
    [[ $err == *"conveyor pack:"* ]] || { echo "reviewactive missing pack error: $err"; exit 20; }
    err=$(dwform "$wt" "$issue" "$wt.out" 2>&1) && { echo "dwform succeeded on broken pack: $err"; exit 21; }
    [[ $err == *"conveyor pack:"* ]] || { echo "dwform missing pack error: $err"; exit 22; }
    session() { echo "unexpected fix session on broken pack" >&2; return 1; }
    fullonly="{\"number\":11,\"body\":\"## Done when\\n- \`scripts/verify-all.sh\` passes\"}"
    printf "## Done when\nD1 not met: sandbox cannot run full suite\n" > "$wt.out"
    ! dwchecked c11 11 "$wt" "$fullonly" Build build "{}" || exit 23'
  [ "$RC" = 0 ] && grep -qF 'blocked: the Done-when check failed again after its one fix session: D1 was reported not met: still missing' "$T/$CASE/run.out" \
    && grep -qF 'blocked: the engine could not run the Done-when check: dwgoneargs: exit 1: conveyor pack:' "$T/$CASE/run.out" \
    && ! grep -qF 'unexpected fix session on broken pack' "$T/$CASE/run.out" \
    || fail "full-suite Done-when handling or strict enforcement failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: standalone placeholder phrases (pending, not verified, unverified, should work, should pass,
# looks right, looks correct, seems to work, to be verified, will verify) passed the Done-when evidence gate,
# while substantive evidence mentioning those words or citing a test awaiting Conveyor Test must stay accepted.
t_dwplaceholder() {
  setup '[]'
  fx_wt 'echo new > page.md' page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'wt=$FXWT
    git -C "$wt" add -A
    issue="{\"number\":12,\"body\":\"## Done when\\n- Update page.md\"}"
    # Standalone placeholders (empty, existing, all 10 new phrases, case/punctuation/wrapper/whitespace/tag variants).
    while IFS= read -r ev; do
      printf "## Done when\nD1 met: %s\n" "$ev" > "$wt.out"
      got=$(dwform "$wt" "$issue" "$wt.out") || { echo "dwform failed on ($ev)"; exit 1; }
      [ "$got" = "D1: met, with no evidence" ] || { echo "dwform accepted ($ev): [$got]"; exit 2; }
      res=$(donewhen "$wt" "$issue" "$(cat "$wt.out")") || { echo "donewhen failed on ($ev)"; exit 3; }
      jq -e ".failed == [\"D1: met, with no evidence\"] and .met == 0 and .items == 1" <<<"$res" >/dev/null || { echo "donewhen accepted ($ev): $res"; exit 4; }
    done <<'\''BAD'\''

none
N/A
TBD.
pending
Pending!
PENDING?
pending...
pending —
(pending)
[unverified]
"should work"
'\''should pass'\''
**looks right**
_looks correct_
`seems to work`
not   verified
to	be verified
will verify:
[likely] pending
[uncertain] should work.
[likely]
BAD
    # Substantive evidence containing placeholder words or citing a test awaiting Conveyor Test stays accepted.
    while IFS= read -r ev; do
      printf "## Done when\nD1 met: %s\n" "$ev" > "$wt.out"
      got=$(dwform "$wt" "$issue" "$wt.out") || { echo "dwform failed on good ($ev)"; exit 5; }
      [ -z "$got" ] || { echo "dwform rejected good ($ev): [$got]"; exit 6; }
      res=$(donewhen "$wt" "$issue" "$(cat "$wt.out")") || { echo "donewhen failed on good ($ev)"; exit 7; }
      jq -e ".failed == [] and .met == 1 and .items == 1" <<<"$res" >/dev/null || { echo "donewhen rejected good ($ev): $res"; exit 8; }
    done <<'\''GOOD'\''
[likely] a.test.sh line (sandbox blocked systemd-run --user, pending Conveyor Test)
pending Conveyor Test: page.md updated and checked
not verified live; unit test page.test.sh passes
unverified in sandbox, code at page.md:1 reviewed
should work; verified by page.test.sh case t_page
should pass in Test step (page.test.sh:10)
looks right, diff at page.md:1 inspected
looks correct per bash page.test.sh output (exit 0)
seems to work based on page.test.sh result: 1 passed
to be verified by Conveyor Test: page.test.sh
will verify in Conveyor Test (page.test.sh:4)
GOOD'
  [ "$RC" = 0 ] || fail "done-when placeholder evidence check failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Passing the test list as one jq argument blocked code changes above 128 KiB.
t_dwlargepaths() {
  setup '[]'
  local i path
  for ((i=1; i<=650; i++)); do
    printf -v path '%0210d.test.sh' "$i"
    : > "$R/$path"
  done
  git -C "$R" add -- '*.test.sh' || fail "stage the large test list"
  fx_wt 'echo new > app.sh' app.sh old
  # The test runner's jq builtin has no argument limit.
  fx_in 'if [ "$(type -t jq)" = builtin ]; then enable -n jq || exit 1; fi
    [ "$(testtracked -z "$FXWT" | wc -c)" -gt 131072 ] || exit 2
    issue="{\"body\":\"## Done when\\n- Change the code\\n- Check the result\"}"
    reply=$(printf "## Done when\nD1 met: app.sh:1 changed\nD2 met: %0210d.test.sh passed\n" 650)
    donewhen "$FXWT" "$issue" "$reply"'
  [ "$RC" = 0 ] && jq -e '.met == 2 and .failed == []' "$T/$CASE/run.out" >/dev/null &&
    [ "$(grep '^Note:' "$FXWT.donewhen")" = 'Note: D1 cites no test file.' ] ||
    fail "large test list blocked Done-when or changed citation notes (exit $RC): $(cat "$T/$CASE/run.out")"
}
