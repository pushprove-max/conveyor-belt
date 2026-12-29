#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"

# A missing visibility line repeated the review. Author credits added security checks and the shell warning omitted pipes.
t_visibleshort() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "$PREREVIEW"'seat() { echo "{\"model\":\"claude-test\",\"effort\":\"low\",\"agent\":\"claude\"}"; }
    seatwait() { :; }
    acctenv() { :; }
    claudedyn() { :; }
    sgbindir() { echo "$wt"; }
    serenaargs() { SERENA_SAY=""; }
    # Capture the assembled Claude prompt before the CLI starts.
    syssplit() {
      if [[ $1 == *"full brief"* ]]; then
        printf "%s\n" "$1" > "$wt.full"
        printf "%b\n" "$reply" > "$wt.review"
      else
        printf "%s\n" "$1" > "$wt.short"
        echo "$answer" > "$wt.review"
      fi
      echo "{}"
      exit 0
    }
    echo "author = authored_by" > "$wt/credits.py"
    git -C "$wt" add credits.py || exit 1
    reply="DONE-WHEN: D1 holds\nVERDICT: GO" answer="USER-VISIBLE: no"
    reviewed "$wt" "full brief" "$REVIEW" "[1]" "" "" normal || exit 2
    [[ $(<"$wt.full") == *"pipes"*"chains"*"redirects"*"environment variable prefixes"* && $(<"$wt.full") != *"$SECURITYCHECK"* ]] || exit 3
    [[ $(<"$wt.short") == *"USER-VISIBLE: no"* && $(<"$wt.short") != *"$REVIEWHEAD"* ]] &&
      [ "$(reviewverdict "$wt.review" "[1]")" = GO ] || exit 4
    echo "author = authorize(user)" >> "$wt/credits.py"
    git -C "$wt" add credits.py || exit 5
    sect="Show the link" nyes=0 heldto=1
    reply="[P2] credits.py:1 wrong link\nVERDICT: NO-GO" answer="USER-VISIBLE: matches"
    reviewed "$wt" "full brief" "$REVIEW" "[]" "" "" held || exit 6
    [[ $(<"$wt.full") == *"$SECURITYCHECK"* && $(<"$wt.short") == *"$sect"* && $(<"$wt.short") == *"USER-VISIBLE: matches"* ]] &&
      [ "$(verdict "$wt.review")" = NO-GO ] && grep -qF "wrong link" "$wt.review"'
  [ "$RC" = 0 ] || fail "wrong confirmation, security check or shell guidance (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A short visibility request lost the parent's yes, so visgate stopped an approved follow-up.
t_visibleinheritconfirm() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "$PREREVIEW"'vrule=on heldto="" nyes=0 seen=none yesfrom="" ph="" pf=""
    inh="{\"from\":6,\"line\":\"Visible change approved: yes\",\"sentence\":\"Show the order link\"}"
    echo "show_link()" > "$wt/page.py"
    git -C "$wt" add page.py || exit 1
    PRODUCT="^page[.]py$"
    review() {
      if [[ $3 == *"$REVIEWHEAD"* ]]; then
        echo "VERDICT: GO"
      else
        [[ $2 == *"Show the order link"* && $3 == *"INHERITED: part"* ]] || return 1
        printf "INHERITED: part\nUSER-VISIBLE: yes: The link opens the order.\n"
      fi > "$1.review"
      echo "{}"
    }
    reviewed "$wt" "$(inherited_brief "$inh")" "$REVIEW $INHERIT" "[]" "" "" normal || exit 2
    vis=$(visible "$wt.review" normal)
    visgate && [ "$yesfrom" = 6 ]'
  [ "$RC" = 0 ] || fail "visibility confirmation lost the inherited yes (exit $RC): $(cat "$T/$CASE/run.out")"
}

# With approval off, an optional visibility line cost a full review and the evidence asked for every item again.
# A blank line or prose between confirmations also lost the original GO.
t_visibleoptionalholds() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'wt=$FXWT vrule=off heldto="" issue="{\"body\":\"## Done when\\n- Show the page\\n- Link the page\\n- Name the link\"}"
    printf "D1 met: page.md\nD2 met: index.md:4\nD3 met: index.md:5\n" > "$wt.donewhen"
    more=$(reviewseen "$wt" proof) || exit 1
    review() {
      if [ "$2" = brief ]; then
        printf "DONE-WHEN: D1 holds\nVERDICT: GO\n"
      else
        [[ $2 == "D2: Link the page"*"D2 met: index.md:4"* && $2 != *"$DONEWHENREVIEW"* &&
           $3 != *USER-VISIBLE* && $3 != *"DONE-WHEN: D1 holds"* ]] || return 1
        printf "DONE-WHEN: D2 holds\n\nThe link has a name.\nDONE-WHEN: D3 holds\n"
      fi > "$1.review"
      echo "{}"
    }
    reviewed "$wt" brief "" "[1,2,3]" "" "$more" any && [ "$(reviewverdict "$wt.review" "[1,2,3]")" = GO ]'
  [ "$RC" = 0 ] || fail "missing D2 repeated the review or lost evidence (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A missing visibility answer discarded a finished GO even with approval off, and never got a format retry.
t_visibleformat() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "$PREREVIEW"'REVIEW_PAUSE=0 rv=$REVIEW pretold="" fixtree="" rounds=0
    pretest() { :; }; prereview() { go=""; }; began() { :; }; warmon() { :; }; warmoff() { :; }
    judgeon() { return 1; }
    review() {
      echo try >> "$o"; : > "$1.events"
      echo "$3" > "$wt.instructions"
      echo "VERDICT: GO" > "$1.review"
      echo "{}"
    }
    vrule=off heldto="" vmode=any
    cardreview
    [ "$res" = GO ] && jq -e ".visible == \"unknown\"" <<<"$rline" && [ "$(cat "$o")" = try ] || exit 2
    vrule=on vmode="" pass=1 go="" res="" rv="Review the change."
    cardreview
    [ "$(grep -cx try "$o")" = 3 ] && grep -q USER-VISIBLE "$wt.instructions" && grep -q "^block: .*USER-VISIBLE" "$o"'
  allset
  [ "$RC" = 0 ] || fail "wrong visibility verdict or retry (exit $RC): $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

# An approved lint patch restarted a session because its kept GO omitted the optional line.
t_visiblelintkept() {
  setup "$(issue 7 2026-01-01 | jq -s '.[0].body = "Visible change approved: owner"')"
  loop control rules visible=off >/dev/null || fail "could not turn off visible"
  fx_in 'printf %s "$LINTYES"'
  portkept 7 c1-7 "$(cat "$T/$CASE/run.out")it changes lint policy: lint.sh" 'echo check > lint.sh' 'VERDICT: GO'
  jq '.[0] | .body = ""' "$STUB/issues.json" > "$K/c1-7.body"
  # Before cardopen, retry and splitforce lost a GO without USER-VISIBLE.
  local out
  out=$(loop retry 7) && [[ $out == *"with no build and no review"* ]] || fail "retry missed the approved lint patch: $out"
  fx_in 'vrule=on; splitforce 7 changed "$(jq -c ".[0]" "$STUB/issues.json")"'
  [ "$RC" = 2 ] || fail "approved patch could be split: $(cat "$T/$CASE/run.out")"
  resumed 7
  jq -e '.rc == 0 and .mode == "land" and .staged == ["lint.sh"]' <<<"$RESUMED" >/dev/null || fail "approved GO was lost: $RESUMED"
}

# With approval off, every retry used to stop again for the same difference.
t_visibleretry() {
  local n reason section=$'## What customers or staff will see\nShow Pay' yes='Visible change approved: owner'
  setup "$(for n in 7 8; do issue "$n" 2026-01-01; done | jq -s --arg s "$section" --arg y "$yes" '
    .[0].body = ($s + "\n" + $y) | .[1].body = ($y + "; condition: staff only\n" + $y)')"
  loop control rules visible=off >/dev/null || fail "could not turn off visible"
  fx_in 'printf %s "$YES"'
  reason=$(cat "$T/$CASE/run.out")
  for n in 7 8; do
    portkept "$n" "c1-$n" "${reason}it differs from the change approved before the build: other wording" 'echo pay > pay.txt' $'USER-VISIBLE: differs: other wording\nVERDICT: GO'
    jq --argjson n "$n" '.[] | select(.number == $n) | .body |= sub("\n[^\n]+$"; "")' "$STUB/issues.json" > "$K/c1-$n.body"
    if [ "$n" = 7 ]; then echo 0; else echo 1; fi > "$K/c1-$n.approvals"
    loop retry "$n" >/dev/null || fail "could not retry issue $n"
  done
  # shellcheck disable=SC2016 # Read the retry plan after cardopen loads the kept review.
  fx_in 'cd "$R" || exit 1
    cardbuild() { echo "$mode $vmode" > "$wt.plan"; }
    card c7 7
    card c8 8'
  grep -Fxq 'land any' "$T/$CASE/cards/c7.plan" || fail "a new yes did not release the kept difference"
  grep -Fxq 'review any' "$T/$CASE/cards/c8.plan" || fail "a new yes must leave only the condition check"
}
