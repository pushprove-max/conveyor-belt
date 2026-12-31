#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases for #4521: Done-when unmet-only blocks skip automatic retry,
# resume at tests then one review once all open items are accepted, and allow
# decide --accept-unmet on a card in flight. Also the automatic retry (tcfirst()) of a card a shut is ending.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppcards()

# Bug it catches: `shut` writes a card's blocked line, then its closed line under the records' lock, and a pick between
# the two gave the card back as blocked for the first time, so the card the owner stopped was built again. The other
# writer is forced there: the real `shut` of cA (open, its process gone) runs a real pick turn as it asks for the lock
# of its closed line. cB, blocked by its review, is still given back by that turn. The turn runs again with the closed
# line never written (a shut that was cut off); then `retry <card id>` of the owner gives cA back.
t_dwushutgap() {
  setup '[]'
  local a=c20261101T000001-main-0 b=c20261101T000002-main-0 out
  printf '%s\n' "$a 2026-11-01T00:00:01Z" "$b 2026-11-01T00:00:02Z" | ppcards
  jq -c '.cards |= map(.card = .id)' "$ST/testactions/cards.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "the entries' cards were not set"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'a='"$a"' b='"$b"'
    for c in $a $b; do locked append "$(line $c 0 picked ok "{\"title\":\"t\",\"noIssue\":\"Card\",\"entry\":\"$c\"}")" || exit 4; done
    locked append "$(line $a 0 worktree ok "{\"pid\":1,\"started\":\"Mon Jan  1 00:00:00 2001\"}")" \
      && locked append "$(line $b 0 blocked ok "{\"reason\":\"review 3: no round is left for its findings\"}")" || exit 4
    turn() { ( cardrun() { echo "started for $2"; }
      asking=1 urgent="" red="" building=0 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
      declare -A mine=(); turnpick; echo "turn: $?"; wait ); }
    left() { echo "$1: A $(stdb ask card $a | jq -rs "map(.step) | join(\",\")"), B $(stdb ask card $b | jq -rs "map(.step) | join(\",\")")"; }
    eval "real$(declare -f locked)"
    ( locked() { [ "$1" != shut ] || { unset -f locked; eval "$(declare -f reallocked | sed "1s/^real//")"; turn; left gap; return 1; }; reallocked "$@"; }
      set -- shut "$a"; . "$SRC/commands/shut.sh" ); echo "shut: $?"
    turn; left again'
  out=$(cat "$T/$CASE/run.out")
  grep -qxF "gap: A picked,worktree,blocked, B " <<<"$out" && grep -q '^turn: 0$' <<<"$out" && jq -se --arg b "$b" 'any(.[]; .card == $b and .step == "blocked")' "$ST/retried.jsonl" > /dev/null \
    || fail "a pick between the two steps of \`shut\` gave back the card it stops, or did not give back the one its review blocked: $out"
  grep -qxF "again: A picked,worktree,blocked, B " <<<"$out" && [ "$(jq -r --arg a "$a" '.cards[] | select(.id == $a) | .card' "$ST/testactions/cards.json")" = "$a" ] \
    || fail "a pick after a \`shut\` that never wrote its closed line gave the card back: $out"
  loop retry "$a" > "$T/$CASE/retry.out" 2>&1 && jq -se --arg a "$a" 'any(.[]; .card == $a and .step == "blocked" and .reason == "shut by the owner")' "$ST/retried.jsonl" > /dev/null \
    && ! grep -q "\"card\":\"$a\"" "$ST/cards.jsonl" || fail "the owner's \`retry $a\` did not give the stopped card back: $(cat "$T/$CASE/retry.out")"
}

dwu_tacard() { # <card> <title> <body json string> [step: blocked|picked|build]
  mkdir -p "$ST/testactions"
  jq -n --arg c "$1" --arg t "$2" --arg b "$3" \
    '{cards: [{id: $c, card: $c, title: $t, body: $b, label: "Card", labels: [], time: "2026-12-29T00:00:00Z", held: false}]}' \
    > "$ST/testactions/cards.json" || fail "could not write TACARDS fixture"
}

dwu_issue_body() {
  printf '## Done when\n- First item\n- Second item\n- Third item\n- Fourth item\n'
}

# Bug caught (#4521 D1/D4): tcfirst() automatically retried a stand-in card with no GitHub issue
# even when it blocked only on unmet Done-when items, and dwchecked() omitted the accept command.
# Non-unmet-only Done-when blocks and other block reasons must keep their automatic retry.
t_dwunmetnoauto() {
  setup '[]'
  fx_wt 'echo new > page.md' page.md old
  local c1=c20261229T000001-belt-0 c2=c20261229T000002-belt-0 c3=c20261229T000003-belt-0 c4=c20261229T000004-belt-0 c5=c20261229T000005-belt-0
  mkdir -p "$ST/testactions"
  jq -n --arg c1 "$c1" --arg c2 "$c2" --arg c3 "$c3" --arg c4 "$c4" --arg c5 "$c5" '{cards: [
    {id: $c1, card: $c1, title: "unmet only", body: "## Done when\n- A\n- B\n- C\n- D", label: "Card", time: "2026-12-29T00:00:01Z", held: false},
    {id: $c2, card: $c2, title: "other reason", body: "## Done when\n- A", label: "Card", time: "2026-12-29T00:00:02Z", held: false},
    {id: $c3, card: $c3, title: "mixed todo", body: "## Done when\n- A\n- B\n- C\n- D", label: "Card", time: "2026-12-29T00:00:03Z", held: false},
    {id: $c4, card: $c4, title: "missing line", body: "## Done when\n- A\n- B\n- C\n- D", label: "Card", time: "2026-12-29T00:00:04Z", held: false},
    {id: $c5, card: $c5, title: "semicolon in evidence", body: "## Done when\n- A\n- B\n- C\n- D", label: "Card", time: "2026-12-29T00:00:05Z", held: false}
  ]}' > "$ST/testactions/cards.json" || fail "TACARDS fixture"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'rec=$(jq -c .cards "$TACARDS")
    l=$(
      line '"$c1"' 0 picked ok "{}"
      line '"$c1"' 0 fix ok "{\"doneWhen\":{\"items\":4,\"met\":3,\"failed\":[\"D4 was reported not met: no browser\"]}}"
      line '"$c1"' 0 blocked ok "{\"reason\":\"the Done-when check failed again after its one fix session: D4 was reported not met: no browser\"}"
      line '"$c2"' 0 picked ok "{}"
      line '"$c2"' 0 blocked ok "{\"reason\":\"build: session failed (exit 1): timeout\"}"
      line '"$c3"' 0 picked ok "{}"
      line '"$c3"' 0 fix ok "{\"doneWhen\":{\"items\":4,\"met\":2,\"failed\":[\"D4 was reported not met: no browser\",\"TODO added in a.sh is not named in the reply\"]}}"
      line '"$c3"' 0 blocked ok "{\"reason\":\"the Done-when check failed again after its one fix session: D4 was reported not met: no browser; TODO added in a.sh is not named in the reply\"}"
      line '"$c4"' 0 picked ok "{}"
      line '"$c4"' 0 fix ok "{\"doneWhen\":{\"items\":4,\"met\":3,\"failed\":[\"D4: met, with no evidence\"]}}"
      line '"$c4"' 0 blocked ok "{\"reason\":\"the Done-when check failed again after its one fix session: D4: met, with no evidence\"}"
      line '"$c5"' 0 picked ok "{}"
      line '"$c5"' 0 fix ok "{\"doneWhen\":{\"items\":4,\"met\":3,\"failed\":[\"D4 was reported not met: no browser; no display\"]}}"
      line '"$c5"' 0 blocked ok "{\"reason\":\"the Done-when check failed again after its one fix session: D4 was reported not met: no browser; no display (accept: conveyor.sh decide '"$c5"' --accept-unmet D4)\"}"
    )
    got=$(tcfirst "$rec" "$l" null)
    printf "TCFIRST:\n%s\n" "$got"
    # dwchecked() includes the exact accept command when only not-met items fail, and omits it on mixed failures.
    lastreply() { cat "$1"; }
    began() { :; }
    ownerwait() { :; }
    record() { :; }
    block() { printf "BLOCK:%s\n" "$4"; }
    session() { printf "## Done when\nD1 met: page.md\nD2 not met: nope\n" > "$1.out"; echo "{}"; }
    printf "## Done when\nD1 met: page.md\nD2 not met: nope\n" > "$FXWT.out"
    dwchecked '"$c1"' 0 "$FXWT" "{\"body\":\"## Done when\\n- A\\n- B\"}" Build build "{}" || :
    echo "DW_END"'
  [ "$RC" = 0 ] || fail "fx_in failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qxF "$c2" "$T/$CASE/run.out" && grep -qxF "$c3" "$T/$CASE/run.out" && grep -qxF "$c4" "$T/$CASE/run.out" \
    || fail "other/non-unmet-only blocks lost automatic retry: $(cat "$T/$CASE/run.out")"
  ! grep -qxF "$c1" "$T/$CASE/run.out" && ! grep -qxF "$c5" "$T/$CASE/run.out" \
    || fail "unmet-only Done-when block got automatic retry: $(cat "$T/$CASE/run.out")"
  grep -qF "(accept: conveyor.sh decide $c1 --accept-unmet D2)" "$T/$CASE/run.out" \
    || fail "dwchecked() block reason omitted accept command: $(cat "$T/$CASE/run.out")"
}

# Bug caught (#4521 D2): after deciding --accept-unmet D4 and retrying a card blocked only on D4 not met,
# resumeplan() ran mode=session (full build session) instead of starting at the tests and one review on the kept patch.
t_dwunmetaccept() {
  setup '[]'
  local old=c20261229T000010-belt-0 new=c20261229T000011-belt-0 body
  body=$(dwu_issue_body)
  echo 'echo ok' > "$R/app.sh"
  echo 'grep -qx "echo ok" app.sh' > "$R/app.test.sh"
  git -C "$R" add app.sh app.test.sh && git -C "$R" commit -qm "add app and test" || fail "commit"
  # Keep a patch that modifies ONLY app.sh (no test file changed) so we prove pretest runs even with empty owntests().
  mkdir -p "$ST/kept/$old"
  (cd "$R" && printf 'echo updated\n' > app.sh && git diff --binary --no-renames -- app.sh > "$ST/kept/$old/$old.patch" && git rev-parse HEAD > "$ST/kept/$old/$old.base" && git checkout -- app.sh) || fail "patch"
  # Configure a fileCommand that runs app.test.sh and a map linking app.sh -> app.test.sh.
  jq '.test.fileCommand = "bash {file}" | .test.command = "bash app.test.sh"' "$R/.conveyor/project.json" > "$R/.conveyor/project.json.new" \
    && mv "$R/.conveyor/project.json.new" "$R/.conveyor/project.json" || fail "pack"
  printf '{"app.sh": ["app.test.sh"]}\n' > "$R/.conveyor/test-links.json"
  dwu_tacard "$old" "unmet D4" "$body"
  fx_in "record $old 0 picked ok '{\"noIssue\":\"Card\"}' && record $old 0 fix ok '{\"doneWhen\":{\"items\":4,\"met\":3,\"failed\":[\"D4 was reported not met: no browser\"]}}' && record $old 0 blocked ok '{\"kept\":\"kept/$old\",\"reason\":\"the Done-when check failed again after its one fix session: D4 was reported not met: no browser (accept: conveyor.sh decide $old --accept-unmet D4)\"}'"
  [ "$RC" = 0 ] || fail "seed old card: $(cat "$T/$CASE/run.out")"
  out=$(loop decide "$old" --accept-unmet D4 "manual check" 2>&1) || fail "decide --accept-unmet D4 failed: $out"
  grep -qF "conveyor.sh retry $old" <<<"$out" && ! grep -qF -- "--fresh" <<<"$out" \
    || fail "decide --accept-unmet on blocked no-issue card suggested --fresh or wrong retry command: $out"
  # Simulate retry: move old card lines to retried and assign new card on the TACARDS entry.
  loop retry "$old" || fail "retry failed"
  jq --arg c "$new" --arg o "$old" '.cards[0].card = $c | .cards[0].was = [$o]' "$ST/testactions/cards.json" > "$ST/testactions/cards.json.new" \
    && mv "$ST/testactions/cards.json.new" "$ST/testactions/cards.json" || fail "update card id"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'c='"$new"' n=0 br="" tip="" wt=$CARDS/$c
    mkdir -p "$CARDS"
    git -C "$MAIN" worktree add -q -b "card-$c" "$wt" HEAD || exit 1
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 tland="" dwtest=""
    rland="" rlrev="" rlfind="" heldto="" inh="" vrule=on rv=$REVIEW vmode=normal pretested="" pretfix="" pretold=""
    pass=0 fixed=0 rebased="" tfix="" lfix="" lintfixed="" tbefore="" parsecheck="" pfix="" kept="" docpass=""
    refix="" fixtree="" ftree="" rtree="" sk="" sf="" pk="" pt="" ps="" mk="" tb=false earlier="" rl=""
    plan=0 ownertried="" yfile="" mline="" seen=none sect="" nyes=0 ybase="" rules="" sprompt="" rprompt="" hdr=""
    cc="" kwp="" active="" t="" res="" vis="" pvis="" pinh="" unclear="" sv="[]" sc=false scr="" go=""
    record "$c" 0 picked ok "{}"
    issue=$(cardissueof "$c" 0 "" "") || exit 2
    resumeplan || { echo "RESUME_ERR:$err"; exit 3; }
    echo "MODE:$mode DWTEST:${dwtest:-} NOTE:$note"
    buildsession() { echo "BUILD_CALLED"; return 1; }
    session() { echo "SESSION_CALLED"; return 1; }
    cardbuild || { echo "BUILD_ERR"; exit 4; }
    settle() { :; }
    verdicts() { echo "{\"verdicts\":[]}"; }
    cardtestplan() { :; }
    tests() { echo "TESTS_RUN:${3:-full}"; return 0; }
    slowtests() { :; }
    testrulespass() { :; }
    treecheck() { return 0; }
    redmain() { return 1; }
    testskip() { return 1; }
    began() { :; }
    warmon() { :; }
    warmoff() { :; }
    prereview() { go=""; }
    lintgate() { return 0; }
    bugreproof() { return 0; }
    reviewed() { echo "REVIEW_RUN:active=$4" >&2; printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nDONE-WHEN: D2 holds\nDONE-WHEN: D3 holds\nVERDICT: GO\n" > "$1.review"; echo "{}"; }
    judged() { echo "$5"; }
    minor() { :; }
    judgecommit() { echo "$4"; }
    judgeruled() { return 1; }
    reviewbook() { echo "{\"step\":\"review\",\"result\":\"GO\"}"; }
    block() { echo "BLOCK:$4"; return 1; }
    cardreview || { echo "REVIEW_ERR:$go"; exit 5; }
    echo "AFTER_REVIEW:$res"'
  [ "$RC" = 0 ] || fail "resume/build/review failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qF "MODE:review DWTEST:1 " "$T/$CASE/run.out" \
    || fail "did not choose mode=review dwtest=1: $(cat "$T/$CASE/run.out")"
  ! grep -qE "BUILD_CALLED|SESSION_CALLED" "$T/$CASE/run.out" \
    || fail "ran a build session when all open Done-when items were accepted: $(cat "$T/$CASE/run.out")"
  grep -qF 'REVIEW_RUN:active=[1,2,3]' "$T/$CASE/run.out" \
    || fail "review did not exclude accepted D4: $(cat "$T/$CASE/run.out")"
  local tl rl
  tl=$(grep -n '^TESTS_RUN:full$' "$T/$CASE/run.out" | sed -n 1p | cut -d: -f1)
  rl=$(grep -n '^REVIEW_RUN:' "$T/$CASE/run.out" | sed -n 1p | cut -d: -f1)
  [ -n "$tl" ] && [ -n "$rl" ] && [ "$tl" -lt "$rl" ] \
    || fail "did not run full changed tests before the review: $(cat "$T/$CASE/run.out")"
}

# Bug caught (#4521 D3): partial acceptance (D4 accepted, D5 still open), a new item added, or a kept patch
# that no longer applies cleanly to main must still run one session (mode=session / mode=port), not skip the build.
t_dwunmetpartial() {
  setup '[]'
  local old1=c20261229T000020-belt-0 new1=c20261229T000021-belt-0
  local old2=c20261229T000022-belt-0 new2=c20261229T000023-belt-0
  local old3=c20261229T000024-belt-0 new3=c20261229T000025-belt-0
  local body
  body=$(printf '## Done when\n- A\n- B\n- C\n- D\n- E\n')
  echo 'one' > "$R/c1.txt"; echo 'one' > "$R/c2.txt"; echo 'one' > "$R/c3.txt"
  git -C "$R" add c1.txt c2.txt c3.txt && git -C "$R" commit -qm "base" || fail "commit"
  # Clean patches for old1 (c1.txt) and old3 (c3.txt); conflicting patch for old2 (c2.txt).
  for pair in "$old1:c1.txt" "$old2:c2.txt" "$old3:c3.txt"; do
    old=${pair%%:*}; f=${pair#*:}
    mkdir -p "$ST/kept/$old"
    (cd "$R" && printf 'two\n' > "$f" && git diff --binary --no-renames -- "$f" > "$ST/kept/$old/$old.patch" && git rev-parse HEAD > "$ST/kept/$old/$old.base" && git checkout -- "$f") || fail "patch"
  done
  # Advance main on c2.txt alone so only old2's patch no longer applies cleanly.
  printf 'main-change\n' > "$R/c2.txt"
  git -C "$R" add c2.txt && git -C "$R" commit -qm "conflict on c2.txt" || fail "commit conflict"
  mkdir -p "$ST/testactions"
  jq -n --arg o1 "$old1" --arg n1 "$new1" --arg o2 "$old2" --arg n2 "$new2" --arg o3 "$old3" --arg n3 "$new3" --arg b "$body" \
    '{cards: [
      {id: $o1, card: $n1, was: [$o1], title: "partial", body: $b, label: "Card", labels: [], time: "2026-12-29T00:00:20Z", held: false},
      {id: $o2, card: $n2, was: [$o2], title: "conflict", body: $b, label: "Card", labels: [], time: "2026-12-29T00:00:22Z", held: false},
      {id: $o3, card: $n3, was: [$o3], title: "added item", body: ($b + "\n- F\n"), label: "Card", labels: [], time: "2026-12-29T00:00:24Z", held: false}
    ]}' > "$ST/testactions/cards.json" || fail "TACARDS"
  fx_in '
    for spec in \
      "'"$old1"'|'"$new1"'|D4 was reported not met: a; D5 was reported not met: b|5|3|[\"D4 was reported not met: a\",\"D5 was reported not met: b\"]" \
      "'"$old2"'|'"$new2"'|D4 was reported not met: a|5|4|[\"D4 was reported not met: a\"]" \
      "'"$old3"'|'"$new3"'|D4 was reported not met: a|5|4|[\"D4 was reported not met: a\"]"; do
      IFS="|" read -r old new rbody items met failj <<<"$spec"
      fl=$(line "$old" 0 fix ok "{\"doneWhen\":{\"items\":$items,\"met\":$met,\"failed\":$failj}}") || exit 1
      bl=$(line "$old" 0 blocked ok "{\"kept\":\"kept/$old\",\"reason\":\"the Done-when check failed again after its one fix session: $rbody\"}") || exit 1
      ids=$(jq -nc --argjson dw "$fl" --arg r "$(jq -r .reason <<<"$bl")" "$DWUNMETJQ dwunmetids(\$r; \$dw)") || exit 1
      echo "IDS:$old:$ids"
      printf "%s\n%s\n%s\n" "$(line "$old" 0 picked ok "{}")" "$fl" "$bl" >> "$RETRIED"
    done'
  [ "$RC" = 0 ] || fail "seed retried failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qxF "IDS:$old1:[4,5]" "$T/$CASE/run.out" && grep -qxF "IDS:$old2:[4]" "$T/$CASE/run.out" && grep -qxF "IDS:$old3:[4]" "$T/$CASE/run.out" \
    || fail "seeded lines did not parse as unmet-only Done-when blocks: $(cat "$T/$CASE/run.out")"
  loop decide "$new1" --accept-unmet D4 "later" || fail "decide partial"
  loop decide "$new2" --accept-unmet D4 "later" || fail "decide conflict"
  loop decide "$new3" --accept-unmet D4 "later" || fail "decide added"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'for c in '"$new1"' '"$new2"' '"$new3"'; do
      n=0 br="" tip="" wt=$CARDS/$c
      git -C "$MAIN" worktree add -q -b "card-$c" "$wt" HEAD || exit 1
      from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 tland="" dwtest=""
      rland="" rlrev="" rlfind="" heldto="" inh="" vrule=on
      issue=$(cardissueof "$c" 0 "" "") || exit 2
      resumeplan || { echo "ERR:$c:$err"; exit 3; }
      echo "$c:$mode:${dwtest:-}"
    done'
  [ "$RC" = 0 ] || fail "resumeplan failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qxF "$new1:session:" "$T/$CASE/run.out" \
    || fail "partial acceptance (D4 accepted, D5 open) did not run mode=session: $(cat "$T/$CASE/run.out")"
  grep -qE "^$new2:(port|session):$" "$T/$CASE/run.out" \
    || fail "conflicting kept patch did not fall back to session/port: $(cat "$T/$CASE/run.out")"
  grep -qxF "$new3:session:" "$T/$CASE/run.out" \
    || fail "added Done-when item did not run mode=session: $(cat "$T/$CASE/run.out")"
}

# Bug caught (#4521 D5): decide --accept-unmet refused cards in flight (tcfixed() blocked $end == null)
# and dwgoneargs() did not see decisions recorded while the card was in flight.
t_dwunmetinflight() {
  local c0=c20261229T000030-belt-0 c7=c20261229T000031-belt-7 body out
  body=$(dwu_issue_body)
  setup "[{\"number\":7,\"title\":\"t\",\"body\":$(jq -Rn --arg b "$body" '$b'),\"labels\":[]}]"
  dwu_tacard "$c0" "in-flight local" "$body"
  fx_in "record $c0 0 picked ok && record $c0 0 build ok && record $c7 7 picked ok && record $c7 7 build ok"
  [ "$RC" = 0 ] || fail "seed in-flight cards: $(cat "$T/$CASE/run.out")"

  # Guards must still refuse CONVEYOR_DECIDEBY, CONVEYOR_CARDRUN, landed, and closed-as-already-done.
  CONVEYOR_DECIDEBY=decision loop decide "$c0" --accept-unmet D4 "no" >/dev/null 2>&1 && fail "accepted with CONVEYOR_DECIDEBY"
  CONVEYOR_CARDRUN=$c0 loop decide "$c0" --accept-unmet D4 "no" >/dev/null 2>&1 && fail "accepted with CONVEYOR_CARDRUN"

  # No-issue card in flight: decide --accept-unmet D4 is kept and next Done-when check skips D4.
  out=$(loop decide "$c0" --accept-unmet D4 "later" 2>&1) || fail "decide --accept-unmet on in-flight no-issue card refused: $out"
  grep -qF "next Done-when check" <<<"$out" || fail "message did not say it holds from next Done-when check: $out"

  # GitHub-issue card in flight: decide --accept-unmet D4 is kept and next Done-when check skips D4.
  out=$(loop decide "$c7" --accept-unmet D4 "later" 2>&1) || fail "decide --accept-unmet on in-flight GitHub card refused: $out"
  grep -qF "next Done-when check" <<<"$out" || fail "GitHub message did not say it holds from next Done-when check: $out"

  fx_wt 'echo new > page.md' page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'body=$(printf "## Done when\n- First item\n- Second item\n- Third item\n- Fourth item\n")
    issue0=$(jq -cn --arg b "$body" "{number:0,body:\$b}")
    issue7=$(jq -cn --arg b "$body" "{number:7,body:\$b}")
    reply=$(printf "## Done when\nD1 met: page.md:1\nD2 met: page.md:1\nD3 met: page.md:1\nD4 not met: no browser\n")
    a0=$(reviewactive "$issue0" '"$c0"') || exit 1
    c='"$c0"'
    r0c=$(donewhen "$FXWT" "$issue0" "$reply" any) || exit 2
    unset c
    a7=$(reviewactive "$issue7") || exit 3
    r7=$(donewhen "$FXWT" "$issue7" "$reply" any) || exit 4
    printf "A0=%s\nR0=%s\nA7=%s\nR7=%s\n" "$a0" "$(jq -c .failed <<<"$r0c")" "$a7" "$(jq -c .failed <<<"$r7")"'
  [ "$RC" = 0 ] || fail "in-flight donewhen/reviewactive check failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qxF 'A0=[1,2,3]' "$T/$CASE/run.out" && grep -qxF 'R0=[]' "$T/$CASE/run.out" \
    || fail "no-issue in-flight card did not skip D4: $(cat "$T/$CASE/run.out")"
  grep -qxF 'A7=[1,2,3]' "$T/$CASE/run.out" && grep -qxF 'R7=[]' "$T/$CASE/run.out" \
    || fail "GitHub-issue in-flight card did not skip D4: $(cat "$T/$CASE/run.out")"
  # A landed card must still be refused.
  local cl=c20261229T000032-belt-0
  fx_in "record $cl 0 picked ok && record $cl 0 landed ok '{\"sha\":\"abc\"}'"
  loop decide "$cl" --accept-unmet D4 "no" >/dev/null 2>&1 && fail "accepted on landed card"
  return 0
}

# Bug caught (#4521 E3): a Speed-up, Optimize/Rewrite/Split, Fix-fails, or issue-0 bug card resumed with mode=review
# dwtest=1 bypassed cardproof() in cardbuild() and proceeded to review/land unproved after blocking in checked().
t_dwunmetproof() {
  setup '[]'
  local c1=c20261229T000040-belt-1 c2=c20261229T000041-belt-0
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '
    mkdir -p "$CARDS/'"$c1"'" "$CARDS/'"$c2"'"
    speedproof() { echo "speedproof ran for $4"; echo "too slow" > "$2.unfixed"; return 1; }
    bugproofed() { echo "bugproofed ran for $1"; echo "bug not proved" > "$2.unfixed"; BUGWHY="no failing case"; return 1; }
    buildsession() { echo "BUILD_CALLED"; return 1; }
    redproofFix() { echo "REDPROOFFIX_CALLED"; return 1; }
    block() { echo "BLOCKED:$BLOCKCLASS:$4"; }
    # Speed-up bug card (issue 1) with dwtest=1 must run speedproof and block instead of advancing go="".
    c='"$c1"' n=1 br="" wt=$CARDS/'"$c1"' mode=review dwtest=1 sf=app.test.sh sk="" pk="" pt="" ps="" mk="" go=end
    issue=$(jq -cn --arg t "$TYPE" --arg s "${SPEEDUP}app.test.sh" "{number:1,title:\$s,body:\"\",labels:[{name:\$t}]}")
    cardbuild
    echo "GO1=$go"
    # Issue-0 bug card with dwtest=1 must run bugproofed and block with no build session instead of advancing go="".
    c='"$c2"' n=0 br="" wt=$CARDS/'"$c2"' mode=review dwtest=1 sf="" sk="" pk="" pt="" ps="" mk="" go=end
    issue=$(jq -cn --arg t "$TYPE" "{number:0,title:\"fix: crash\",body:\"\",labels:[{name:\$t}]}")
    cardbuild
    echo "GO2=$go"'
  [ "$RC" = 0 ] || fail "dwunmetproof failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qxF "speedproof ran for app.test.sh" "$T/$CASE/run.out" \
    && grep -qxF "BLOCKED:proof check:review: too slow" "$T/$CASE/run.out" \
    && grep -qxF "GO1=end" "$T/$CASE/run.out" \
    || fail "Speed-up card with dwtest=1 bypassed speedproof: $(cat "$T/$CASE/run.out")"
  grep -qxF "bugproofed ran for $c2" "$T/$CASE/run.out" \
    && grep -qF "BLOCKED:proof check:review: no failing case" "$T/$CASE/run.out" \
    && grep -qxF "GO2=end" "$T/$CASE/run.out" \
    || fail "issue-0 bug card with dwtest=1 bypassed bugproofed: $(cat "$T/$CASE/run.out")"
  ! grep -qE "BUILD_CALLED|REDPROOFFIX_CALLED" "$T/$CASE/run.out" \
    || fail "dwtest=1 proof failure launched a build session: $(cat "$T/$CASE/run.out")"
}

# Bug caught (#4521 E4): a GitHub-issue card resumed via dwunmetkept (mode=review; dwtest=1) has no Done-when check of
# its own, so dwopen() followed DWFROM back to the old card and recorded owner-accepted D4 in landed notes.
t_dwunmetopen() {
  local old=c20261229T000050-belt-7 new=c20261229T000051-belt-7 body
  body=$(dwu_issue_body)
  setup "[{\"number\":7,\"title\":\"t\",\"body\":$(jq -Rn --arg b "$body" '$b'),\"labels\":[]}]"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '
    body=$(printf "## Done when\n- First item\n- Second item\n- Third item\n- Fourth item\n")
    items=$(jq -cn "[{n:1,text:\"First item\",said:\"D1 met: a\"},{n:2,text:\"Second item\",said:\"D2 met: a\"},{n:3,text:\"Third item\",said:\"D3 met: a\"},{n:4,text:\"Fourth item\",said:\"D4 not met: no browser\"}]")
    dw=$(jq -cn "{items:4,met:3,failed:[\"D4 was reported not met: no browser\"]}")
    printf "%s\n%s\n%s\n" \
      "$(line '"$old"' 7 picked ok "{}")" \
      "$(line '"$old"' 7 fix ok "$(jq -cn --argjson k "$dw" --argjson d "$items" "{doneWhen:\$k,doneWhenItems:\$d}")")" \
      "$(line '"$old"' 7 blocked ok "{\"kept\":\"kept/'"$old"'\",\"reason\":\"the Done-when check failed again after its one fix session: D4 was reported not met: no browser\"}")" \
      >> "$RETRIED"
    record '"$new"' 7 picked ok "{}"
    record '"$new"' 7 worktree ok "{\"reason\":\"starting at the tests from the kept patch of card '"$old"': no build, one review after\"}"
    unacc=$(jq -cn --arg b "$body" "{number:7,body:\$b}")
    acc=$(jq -cn --arg b "$body" --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" "{number:7,body:(\$b + \"\n\n\" + \$h + \"\n\n\" + \$ap + \"2026-12-29T00:01:00Z\n\n> Accepted not met: D4 — manual check\n\")}")
    echo "UNACC=$(dwopen '"$new"' "" "$unacc")"
    echo "ACC=$(dwopen '"$new"' "" "$acc")"
    echo "NOISSUE=$(dwopen '"$new"')"'
  [ "$RC" = 0 ] || fail "dwunmetopen failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qxF 'UNACC=["D4: Fourth item"]' "$T/$CASE/run.out" \
    || fail "dwopen dropped unaccepted D4: $(cat "$T/$CASE/run.out")"
  grep -qxF 'ACC=[]' "$T/$CASE/run.out" \
    || fail "dwopen kept owner-accepted D4 in landed notes: $(cat "$T/$CASE/run.out")"
  grep -qxF 'NOISSUE=["D4: Fourth item"]' "$T/$CASE/run.out" \
    || fail "dwopen changed behavior without issue json: $(cat "$T/$CASE/run.out")"
}
