#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A product file outside the test map used to count as proof without a test.
t_unmappedbug() {
  setup '[]'
  fx_wt 'echo true > unmapped.sh' b.txt one
  # shellcheck disable=SC2016
  fx_in 'CARDCTL="{\"rules\":{\"bugproof\":true}}" bugproof c7 "$FXWT" "$(issue 7 2026-01-01)"; r=$?; echo "$BUGWHY"; exit $r'
  [ "$RC" = 1 ] && grep -q 'focused test' "$T/$CASE/run.out" || fail "unmapped bug returned $RC: $WHY $(cat "$T/$CASE/run.out")"
}

# Solo used to skip the hidden run, even though the builder could not run it.
t_solohidden() {
  setup '[]'
  fx_wt 'echo two >> a.txt' b.txt one
  # shellcheck disable=SC2016
  fx_in 'c=c7 n=7 wt=$FXWT issue=$(issue 7 2026-01-01) docpass="" br="" sprompt="" mk="" sec=0
    redbrief() { :; }; settle() { :; }
    CARDCTL="{\"cap\":1,\"rules\":{\"teststep\":\"solo\",\"teststeponly\":false}}"
    ctl() { echo "$CARDCTL"; }
    parsecheck=""
    lintgate() { :; }; contractgate() { :; }; began() { :; }; pushgate() { :; }; checks() { :; }
    orderfix() { :; }; treecheck() { :; }; ownland() { return 1; }
    hiddentest() { HIDDENREC="{\"pass\":true}"; }
    record() { echo "$5"; exit; }
    cardlanding'
  jq -e '.hidden.pass and (.reason | contains("Off with 1 card"))' "$T/$CASE/run.out" >/dev/null || fail "solo bypassed hidden tests: $(cat "$T/$CASE/run.out")"
}

# A failed pack or history read must not clear a push or replace the previous pass.
t_pushreadfail() {
  setup '[]'
  local reader
  for reader in packget stdb "git rev-list"; do
    # shellcheck disable=SC2016
    fx_in 'cd "$R"; reader="'"$reader"'"; echo previous > "$PUSHED.tested"
      pushcheck() { return 0; }; pushall() { return 1; }
      packget() { [ "$reader" != packget ] || return 1; fc=bash; tc=bash; lm=""; }
      stdb() { [ "$reader" != stdb ]; }
      git() { [ "$reader" != "git $1" ] && command git "$@"; }
      pushtests c7 7 HEAD; r=$?
      [ "$r" = 1 ] && [ "$(cat "$PUSHED.tested")" = previous ]'
    [ "$RC" = 0 ] && grep -Fq "$reader" "$T/$CASE/run.out" || fail "$reader failure did not hold push and preserve pass: $(cat "$T/$CASE/run.out")"
  done
}

ownerlandblock() {
  ckpt after_build
  loop control rules reviewsmin=1 reviewsmax=1 p2followups=batch >/dev/null || fail "could not set the review limit"
  printf '%s\n' '[P2] a.txt:2 second line needs a period' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  # shellcheck disable=SC2016
  fx_in 'record c7 7 review NO-GO "$(jq -cn --arg reason "$(head -1 "$FXWT.review")" --argjson counts "$(counts "$FXWT.review")" "{\"reason\":\$reason,\"counts\":\$counts}")" &&
    c=c7 n=7 wt=$FXWT reviewcount=1 reviewblock "review 2"'
  [ "$RC" = 0 ] && [ -s "$ST/kept/c7/c7.patch" ] || fail "no kept review block: $(cat "$T/$CASE/run.out")"
}

# A conditional yes sent Land it back to the review limit. Batch would divert the P2 to self-heals.
t_ownerland() {
  ownerlandblock
  issue 7 2026-01-01 | jq '[.body += "\nVisible change approved: yes; condition: keep the label"]' > "$STUB/issues.json"
  loop retry 7 --land || fail "owner could not land the kept review"
  # loop: check the pick consumes the retry, lands the patch and releases the finding after landing.
  loop run >/dev/null
  ownerlanded
}

ownerlanded() {
  local fu
  fu=$(st 'select(.issue == 7 and .step == "filed") | .followups[]')
  [ "$(git -C "$R" show main:a.txt | tail -1)" = two ] &&
    jq -se 'map(select(.issue == 7)) | any(.step == "landed") and any(.step == "test" and .result == "pass") and all(.step != "build" and .step != "review")' "$ST/cards.jsonl" >/dev/null ||
    fail "kept patch did not land directly: $(st 'select(.issue == 7) | [.step,.result,.reason]')"
  [[ $fu =~ ^[0-9]+$ ]] && jq -e --argjson n "$fu" '(.startSeen | index($n)) != null and (.held | index($n)) == null' "$ST/control.json" >/dev/null ||
    fail "expected one released follow-up ($fu): $(jq '{startSeen,held}' "$ST/control.json")"
}

# A new filing process lost Land it and sent the P2 to the batch instead of releasing it.
t_ownerlandrefile() {
  ownerlandblock
  echo "echo 'HTTP 502: Bad Gateway' >&2; exit 1" > "$STUB/create-cmd"
  loop retry 7 --land || fail "retry refused the kept review"
  # loop: the landed record must carry the choice across a failed filing into a separate retry.
  loop run >/dev/null
  jq -se 'any(.step == "landed") and any(.step == "blocked" and .filing == true)' "$ST/cards.jsonl" >/dev/null ||
    fail "filing did not block after landing"
  rm -f "$STUB/create-cmd"
  loop retry 7 || fail "could not retry the failed filing"
  ownerlanded
}

# Main moves after the kept patch applied. The review limit must still allow one port review.
t_ownerlandclash() {
  ownerlandblock
  G=$STUB sandboxstubs
  echo '[ -e "$STUB/moved" ] || { : > "$STUB/moved"; echo main >> "$R/a.txt"; git -C "$R" commit -qam "main moves"; }' > "$STUB/test-cmd"
  echo "$GO" > "$STUB/review.1"
  loop retry 7 --land || fail "retry refused the kept review"
  # loop: only the real landing sees the competing commit made during Test and starts the port.
  loop run >/dev/null
  jq -se 'map(select(.issue == 7)) | any(.step == "rebase" and .port == true) and
    ([.[] | select(.step == "review")] | length) == 1 and any(.step == "landed")' "$ST/cards.jsonl" >/dev/null &&
    [ "$(git -C "$R" show main:a.txt | tail -2)" = $'main\ntwo' ] ||
    fail "the port did not land after one review: $(st '[.step,.result,.reason]')"
}

# Land it at reviewsmax blocked the merge when a competing claim moved main before Test.
t_ownerlandwait() { ownerlandwait session; }
# The fast resolver also sent high-consequence merges back to the exhausted limit.
t_ownerlandfast() { ownerlandwait judge; }
# An ordered card passing during Test left a small resolver merge blocked at reviewsmax.
t_ownerlandordered() { ownerlandwait judge ordered; }

# A second port after a NO-GO replaced the owner's kept finding with the first port's finding.
t_ownerlandtwice() { ownerlandtwice session; }
# A second fast merge lost the first merge review's finding when the next review said GO.
t_ownerlandfasttwice() { ownerlandtwice judge; }

ownerlandtwice() {
  ownerlandwait "$1" twice
  jq -se --arg kind "$1" 'map(select(.issue == 7)) | (map(select(.step == "fit" and .fitKind == $kind and .result == "ok")) | length) == 2 and
    (map(select(.step == "review") | .result) == ["NO-GO","GO"]) and any(.step == "landed")' "$ST/cards.jsonl" >/dev/null ||
    fail "the second port did not land: $(st '[.step,.result,.reason]')"
  jq -se 'length == 2 and any(.title | contains("second line needs a period")) and any(.title | contains("missing heading"))' "$STUB/filed" >/dev/null ||
    fail "the second port lost a finding: $(jq -r .title "$STUB/filed")"
}

ownerlandwait() {
  ownerlandblock
  G=$STUB sandboxstubs
  rulewt c8-8 'echo main >> a.txt'
  echo 'printf "one\nmain\ntwo\n" > a.txt' > "$STUB/build"
  echo "$GO" > "$STUB/review.1"
  loop retry 7 --land || fail "retry refused the kept review"
  local resolver=''
  if [ "$1" = judge ]; then
    # shellcheck disable=SC2016 # The judge runs in the engine shell.
    resolver='
      judgeon() { :; }
      judgecall() {
        jq -cn --arg text "$(tail -n +2 "$R/a.txt")" "{\"1\":\"combined\\nchanges\\n\" + \$text + \"\\ntwo\"}" > "$1.judge"
        echo "{\"sec\":1}"
      }'
    [ "${2:-}" = ordered ] || resolver+=$'\nFITLINES=1'
  fi
  if [ "${2:-}" = twice ]; then
    # A saved test pass defers the second fit to the locked landing instead of settle.
    loop control rules testskip=on >/dev/null || fail "could not select the fit before landing"
    echo 'git show HEAD:a.txt > a.txt && echo two >> a.txt' > "$STUB/build"
    # shellcheck disable=SC2016 # Take the turn while the first port is under review.
    resolver+='
      reviewed() {
        if [ "$pass" = 1 ]; then
          local peer=$CARDS/c9-9
          git -C "$R" worktree add -q --detach "$peer" main &&
            echo third >> "$peer/a.txt" && git -C "$peer" add a.txt &&
            record c9-9 9 picked ok &&
            record c9-9 9 review GO "{\"patch\":\"$(cardpatch "$CARDS/c9-9")\"}" &&
            echo "{}" > "$peer.ready" && tested "$peer" &&
            locked claim c9-9 "$peer" "$$" &&
            jq -e ".to == 9" "$1.claim" >/dev/null &&
            echo third >> "$R/a.txt" && git -C "$R" commit -qam "main moves again" &&
            record c9-9 9 landed ok || return 1
          printf "%s\n" "[P2] a.txt:1 missing heading" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"
        else cat "$STUB/review.1" > "$1.review"; fi
        echo "{}"
      }'
  fi
  # shellcheck disable=SC2016 # The peer claims and commits in the engine shell.
  resolver+='
    cd "$R" || exit 3
    peerclaim() { record c8-8 8 picked ok && locked claim c8-8 "$CARDS/c8-8" "$$" || exit 3; }
    peerland() { echo main >> "$R/a.txt" && git -C "$R" commit -qam "main moves" && record c8-8 8 landed ok || exit 3; }'
  if [ "${2:-}" = ordered ]; then
    loop control order 8 >/dev/null || fail "could not put the competing card first"
    # shellcheck disable=SC2016 # Only the first Test loses its claim to the ordered card.
    resolver+='
      tests() {
        if [ "$pass" = 0 ]; then
          peerclaim
          jq -e ".passed" "$wt.claim" >/dev/null || exit 3
          peerland
        fi
      }'
  else
    # shellcheck disable=SC2016 # Forward other waits in the engine shell.
    local timer='command sleep "$@"' # sleep: preserve engine timers outside the claim wait
    # shellcheck disable=SC2016 # The wait runs in the engine shell.
    resolver+='
      peerclaim
      sleep() {
        if [ "${FUNCNAME[1]}" = settle ]; then peerland
        else '"$timer"'; fi
      }'
  fi
  rulecard 7 "$resolver"
  [ "${2:-}" != twice ] || return 0
  jq -se --arg kind "$1" 'map(select(.issue == 7)) | any(.step == "fit" and .fitKind == $kind and .result == "ok") and
    ([.[] | select(.step == "review")] | length) == 1 and any(.step == "test" and .result == "pass") and
    any(.step == "landed") and any(.step == "filed" and (.followups | length) == 1)' "$ST/cards.jsonl" >/dev/null &&
    [ "$(git -C "$R" show main:a.txt | tail -2)" = $'main\ntwo' ] ||
    fail "merge before Test did not land after one review: $(st '[.step,.result,.reason]')"
}

# Land it must neither fix nor land a patch that turns a test red.
t_ownerlandred() {
  ownerlandblock
  echo 'exit 1' > "$STUB/test-cmd"
  loop retry 7 --land || fail "retry refused the kept patch"
  # loop: the picked retry must reach Test and stop there before main moves.
  loop run >/dev/null
  jq -se 'any(.step == "test" and .result == "fail") and any(.step == "blocked" and (.reason | startswith("test:"))) and all(.step != "landed" and .step != "fix")' "$ST/cards.jsonl" &&
    [ "$(git -C "$R" show main:a.txt | tail -1)" != two ] || fail "red test did not stop Land it: $(st '.step,.reason')"
}

# Missing work must not move even one record to the retried list.
t_ownerlandmissing() {
  local before why
  ckpt blocked_kept
  before=$(cat "$ST/cards.jsonl")
  rm "$ST/kept/c7/c7.patch"
  why=$(loop retry 7 --land 2>&1) && fail "land accepted a missing patch"
  [[ $why == *"kept patch"* ]] && [ "$before" = "$(cat "$ST/cards.jsonl")" ] && [ ! -s "$ST/retried.jsonl" ] ||
    fail "missing patch changed the card or gave no reason: $why"
}

# The owner releases even pipeline P0 and P1 findings, each once when the merge repeats one.
t_ownerlandfindings() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.pipelineFiles = ["b.txt"]'
  local p1='[P1] b.txt:1 reads the wrong file'
  printf '%s\n' "$p1" '[P0] a.txt:2 drops a record' "$p1" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  # shellcheck disable=SC2016
  fx_in 'rland=owner-land followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && jq -e --slurpfile ids "$T/$CASE/run.out" '($ids[0] | unique) as $f
    | ($f | length) == 2 and ($ids[0] | length) == 2 and ($f - .startSeen) == [] and ($f - .held) == $f' "$ST/control.json" >/dev/null ||
    fail "P0 and P1 were grouped, held or duplicated: $(cat "$T/$CASE/run.out")"
}

# Full auto gave the second review block back to land without review.
t_noreviewland() {
  setup "[$(issue 7 2026-01-01)]"
  local c=c20261101T000300-main-7 ledger=$T/$CASE/ledger.jsonl
  CONVEYOR_LEDGER=$ledger loop auto on >/dev/null && loop auto standing review-retry on >/dev/null || fail "could not start review-retry"
  mkdir -p "$ST/kept/c2" && echo patch > "$ST/kept/c2/$c.patch" || fail "could not keep the blocked patch"
  jq -cn --arg c "$c" '{card:$c, issue:7, repo:"main", step:"blocked", result:"blocked", kept:"kept/c2",
    sha:"", tokens:{claude:0,codex:0}, time:"2026-12-01T00:00:00Z",
    reason:"the fix for [P1] a.txt did not hold after 3 rounds"}' > "$ST/cards.jsonl"
  jq -c '. + {card:"c20261101T000000-main-7", time:"2026-11-01T00:01:00Z", retriedAt:"2026-11-01T00:02:00Z",
    retriedBy:"review-retry", kept:"kept/c1"}' "$ST/cards.jsonl" > "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl; needsjob'
  jq -es --arg c "$c" 'all(.card != $c)' "$ST/retried.jsonl" >/dev/null || fail "auto retried $c to land"
  CONVEYOR_LEDGER=$ledger CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" list | jq -e --arg id "blocked-$c" \
    'any(.[]; .id == $id and (.question | contains("blocked by its review again")))' >/dev/null \
    || fail "no second review decision for $c: $(cat "$T/$CASE/run.out")"
}

# The engine already reviews Markdown edits. Only the comments still said the old review stood.
t_rebuildguidance() {
  local file
  for file in "$SRC/lib/card.sh" "$SRC/lib/claim.sh"; do
    grep -Ei '^ *#.*(markdown|\.md).*edit.*(needs|requires).*review' "$file" >/dev/null \
      || fail "$file must explain that a Markdown edit needs review even when tests still stand"
  done
}

# Code and Markdown conflicts spent a session with no review left or lost the reason and body needed on retry.
t_conflictreviewlimit() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.review.maxReviews = 3 | .review.extraReview = false'
  # shellcheck disable=SC2016 # expanded in conflicted
  conflicted 7 '
    land1 || exit 3
    t=$(printf "%s\nsecond conflict" "$t")
    reviewcount=3 pass=3 go=end from=""
    changed=$(jq -c ".body = \"## What customers or staff will see\\nA new page.\"" <<<"$issue")
    locked() { :; }
    caphold() { echo "$res reserved $4"; exit 0; }
    block() {
      echo "$res $(keptway "$changed" "$wt.body") $4"
      if [ -f "$wt.body" ]; then mv "$wt.body" "$wt.$res.body"; fi
    }
    (landconflict)
    (last=1 res=NO-GO; landconflict)
    git -C "$wt" restore --staged --worktree a.txt || exit 3
    echo card >> "$wt/b.txt"
    echo card > "$wt/README.md"
    echo main > README.md; git add README.md && git commit -qm docs || exit 3
    land1; t=${t/a.txt/README.md}
    (landconflict)'
  local verdict
  for verdict in GO NO-GO; do
    grep -q "^$verdict build rebase onto main conflicts: .*a.txt.*after 3 reviews.*reviewsmax" "$T/$CASE/run.out" ||
      fail "landing conflict after $verdict lost its retry state: $(cat "$T/$CASE/run.out")"
  done
  [ "$(grep -cx "second conflict" "$T/$CASE/run.out")" = 2 ] || fail "lost the rest of the conflict output"
  grep -q "^GO build rebase onto main conflicts: .*README.md.*after 3 reviews.*reviewsmax" "$T/$CASE/run.out" ||
    fail "Markdown conflict did not stop before rebase with retry state: $(cat "$T/$CASE/run.out")"
}

# A Markdown resolution needs review even when the rest of the patch is unchanged and the merge is not in doubt.
t_reviewmarkdown() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in conflicted
  conflicted 7 '
    git -C "$wt" restore --staged --worktree a.txt || exit 3
    echo card >> "$wt/b.txt"; echo card > "$wt/README.md"
    echo main > README.md; git add README.md && git commit -qm docs || exit 3
    land1; t=${t/a.txt/README.md}
    session() { echo card >> "$1/b.txt"; echo resolved > "$1/README.md"; echo "{}"; }
    checked() { :; }
    go=end; landconflict; outcome; test ! -s "$wt.whole"'
  jq -e '.go == "next" and .rebased == "1" and .kept == ""' <<<"$OUTCOME" >/dev/null || fail "Markdown rebuild skipped review: $OUTCOME"
}
