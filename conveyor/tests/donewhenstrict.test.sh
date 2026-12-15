#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Precheck used to leave the pack's incremental build and Vite caches in linked, read-only dependencies.
t_precheckcache() {
  local out deps=$T/$CASE/deps
  setup '[]'
  mkdir -m 555 "$deps" && ln -s "$deps" "$R/node_modules" || fail "cannot link read-only dependencies"
  touch "$R/app.ts"
  # shellcheck disable=SC2016 # the pack reads the environment of precheck
  tune --arg c 'set -e
    info=${TS_BUILD_INFO_FILE:-node_modules/.tmp/app.tsbuildinfo}
    vite=${VITE_CACHE_DIR:-node_modules/.vite}
    tsc --incremental --noEmit --skipLibCheck --tsBuildInfoFile "$info" app.ts
    test -s "$info"
    mkdir -p "$vite"
    touch "$vite/metadata.json"
    [[ $info == "$TMPDIR/"* && $vite == "$TMPDIR/"* ]]
    echo "$TMPDIR" > "$STUB/cache"' '.test.checkCommand = $c'
  out=$(cd "$R" && PATH="$SRC/../node_modules/.bin:$PATH" loop precheck 2>&1) || fail "precheck with read-only node_modules: $out"
  [ -s "$STUB/cache" ] && [ ! -e "$(<"$STUB/cache")" ] || fail "precheck skipped the checks or left their cache"
}

# With mutation checks off, a card with only mutation targets closed its issue before build.
t_dwmutblock() {
  setup '[]'
  fx_wt : page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'c=c7 n=7 wt=$FXWT br="" mode=""
    issue="{\"body\":\"## Done when\\n- Mutation score 90%\\n- Kill all mutants\"}"
    block() { echo "$4"; }
    keptrep() { exit 2; }
    cardbuild'
  [ "$RC" = 0 ] && [ ! -s "$STUB/closed" ] && grep -q "Mutation checks.*mutwhen=test.*close the issue" "$T/$CASE/run.out" \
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
# Contract matrix: a GO could omit D3 or count withdrawn D2 in its place, even on a kept review.
t_dwreviewholds() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$PREREVIEW"'issue="{\"body\":\"## Done when\\n- Link the page\\n- Mutation score 90%\\n- Check the link\"}"
    REVIEW_PAUSE=0 vmode="" mode=land
    review() {
      echo try >> "$o"
      printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nDONE-WHEN: D%s holds\nVERDICT: GO\n" "$last" > "$1.review"
      echo "{}"
    }
    last=2
    why=$(reviewed "$wt" brief "" "[1,3]") && exit 1
    [[ $why == *"missing DONE-WHEN: D3 holds"* ]] || { echo "$why"; exit 4; }
    cardreview
    [ "$go" = end ] || exit 2
    last=3
    reviewed "$wt" brief "" "[1,3]" || exit 3
    cardreview
    [ -z "$go" ] && [ "$res" = GO ]'
  [ "$RC" = 0 ] && [ "$(paste -sd "|" "$T/$CASE/order")" = "try|try|block: review 0: the GO is missing DONE-WHEN: D3 holds|try" ] \
    || fail "expected two tries and a kept review block without D3, then GO with D1 and D3 (exit $RC): $(cat "$T/$CASE/order" "$T/$CASE/run.out")"

  # GO prose invented findings, but ignoring all GO lines also lost minor P3s.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'wt=$FXWT
    ctl() { echo "{\"rules\":{\"P3\":false}}"; }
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
  loop control judge rare P0 P1 P2 || fail "set rare levels"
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
