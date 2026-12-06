#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (issue 2706): a card that lands with Done-when items not met keeps its issue open (lib/dwopen.sh): its
# commit says Refs, not Closes (landone(), lib/claim.sh), and the push comments on the issue with the unmet items and
# waits for no close (dwkept(), pushone() in lib/push.sh), nor does the merge of the pull request with Land as pr
# (mergeone()). A retry that lands a kept patch reads the check of the card it came from, in the card records or the
# retried file; a trailer that would close
# the issue refuses the landing. A card with every item met still closes its issue.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh" # la_prstub() and la_eng(), for Land as pr

# A fix line of c7 (or <card> of issue 7) with a Done-when check of its three items, as dwchecked() writes it
# (lib/donewhen.sh): <met> the count met, <failed> the failed texts and <said> each item's reply line (null for none),
# all JSON; <texts>, a JSON list, the issue's text of each item in place of "item <n> of the issue".
dw_fix() { # <met> <failed> <said> [<card>] [<texts>]
  jq -cn --argjson m "$1" --argjson f "$2" --argjson s "$3" --argjson t "${5:-[]}" \
    '{doneWhen: {items: 3, met: $m, failed: $f}, doneWhenItems: [range(3) as $i | {n: ($i + 1), text: ($t[$i] // "item \($i + 1) of the issue"), said: $s[$i]}]}' > "$STUB/dw.json" \
    || fail "the fix line's fields"
  echo "${4:-c7}" > "$STUB/dw.card"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'record "$(cat "$STUB/dw.card")" 7 fix ok "$(cat "$STUB/dw.json")"'
  [ "$RC" = 0 ] || fail "${4:-c7}'s fix line could not be written: $(cat "$T/$CASE/run.out")"
}
# A worktree line of <card> of issue 7 whose note is <note> (resumeplan(), lib/card.sh).
dw_wt() { # <card> <note>
  jq -cn --arg r "$2" '{reason: $r}' > "$STUB/wt.json" && echo "$1" > "$STUB/wt.card" || fail "the worktree line's fields"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'record "$(cat "$STUB/wt.card")" 7 worktree ok "$(cat "$STUB/wt.json")"'
  [ "$RC" = 0 ] || fail "$1's worktree line could not be written: $(cat "$T/$CASE/run.out")"
}
# c7 lands with the message its ready file holds (cardsubject(): "Closes #7"), and the push carries it.
dw_landpush() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" && land c7 7 "$FXWT" "$(jq -r .msg "$FXWT.ready")" && read -r c n _ <<<"$(owed)" && push "$c" "$n"; echo "rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" || fail "c7 did not land and push: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a card whose landed change left Done-when items unmet closed its issue all the same (its commit's
# "Closes #7"), so the unmet items were lost. Its newest check (1 of 3: D2 a "not met" line, D3 no line) counts, not
# the older one that met all three. The commit must say "Refs #7" and no "Closes #7"; the issue gets one comment that
# names D2 and D3, not D1; the landed and issue lines name both (open), and the push asks GitHub to close nothing.
t_dwopenkept() {
  local msg
  ckpt ready_to_land
  dw_fix 3 '[]' '["D1 met: a.txt", "D2 met: a.txt", "D3 met: a.txt"]'
  dw_fix 1 '["D3: no `D3 met:` or `D3 not met:` line in the `## Done when` section that ends the reply"]' '["D1 met: a.txt", "D2 not met: left for later", null]'
  dw_landpush
  msg=$(git -C "$T/$CASE/origin" log -1 --format=%B main) || fail "origin's main cannot be read"
  grep -qx 'Refs #7' <<<"$msg" && ! grep -q 'Closes #7' <<<"$msg" || fail "the pushed commit of c7, with D2 and D3 not met, closes #7 or does not name it: $msg"
  [ "$(grep -c '^7 --body Conveyor card c7 landed' "$STUB/comments" 2>/dev/null)" = 1 ] && grep -qx -- '- D2: item 2 of the issue' "$STUB/comments" \
    && grep -qx -- '- D3: item 3 of the issue' "$STUB/comments" && ! grep -q 'D1:' "$STUB/comments" \
    || fail "#7 did not get one comment naming D2 and D3 alone: $(cat "$STUB/comments" 2>&1)"
  [ "$(jq -sc '[.[] | select(.card == "c7" and (.step == "landed" or .step == "issue")) | [.step, .result, .open]]' "$ST/cards.jsonl")" \
    = '[["landed","ok",["D2: item 2 of the issue","D3: item 3 of the issue"]],["issue","ok",["D2: item 2 of the issue","D3: item 3 of the issue"]]]' ] \
    || fail "c7's landed and issue lines do not name D2 and D3 as open: $(grep '"c7"' "$ST/cards.jsonl" | tail -n 3)"
  [ ! -e "$STUB/closed" ] || fail "the push closed an issue: $(cat "$STUB/closed")"
  recok "$ST/cards.jsonl" "the landing and push of a card with unmet items"
}

# Bug it catches: the change that keeps an issue open for unmet items also kept it open, or commented, when every item
# was met. With 3 of 3 met, the commit keeps "Closes #7", the issue gets no comment, and the issue line is the closed
# one (ok, no open). After it, a check whose count (2 of 3 met) its item lines do not add up to (D2 not met, D3 no
# line) refuses the read, naming that line, so a card never lands on a guess of which items are met.
t_dwopenmet() {
  ckpt ready_to_land
  dw_fix 3 '[]' '["D1 met: a.txt", "D2 met [likely]: a.txt", "D3 met: withdrawn: the rule Mutation checks is off"]'
  dw_landpush
  git -C "$T/$CASE/origin" log -1 --format=%B main | grep -qx 'Closes #7' || fail "the pushed commit of c7, with every item met, does not close #7: $(git -C "$T/$CASE/origin" log -1 --format=%B main)"
  [ ! -e "$STUB/comments" ] || fail "#7 got a comment though every item was met: $(cat "$STUB/comments")"
  [ "$(jq -sc '[.[] | select(.card == "c7" and (.step == "landed" or .step == "issue")) | [.step, .result, has("open")]]' "$ST/cards.jsonl")" \
    = '[["landed","ok",false],["issue","ok",false]]' ] || fail "c7's landed or issue line names open items: $(grep '"c7"' "$ST/cards.jsonl" | tail -n 3)"
  dw_fix 2 '[]' '["D1 met: a.txt", "D2 not met: left for later", null]'
  fx_in 'dwopen c7; echo "rc $?"'
  grep -qx 'rc 1' "$T/$CASE/run.out" && grep -q 'the fix line of .* counts 1 Done-when items not met, but its item lines show 2' "$T/$CASE/run.out" \
    || fail "a Done-when check whose count its item lines do not add up to was read, or its error does not name the line: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a retry that lands a kept patch with no build and no review (resumeplan(): "landing from the kept
# patch of card <id>") has no Done-when check of its own, so its unmet items were read as none and its commit closed
# the issue. c7 carries c5's patch, and c5 carries c6's, whose check left D2 and D3 unmet: c7's commit must say Refs
# and its landed line name D2 and D3. A chain that goes round (c7 to c5 to c7) is refused, naming it.
t_dwopenchain() {
  local msg
  ckpt ready_to_land
  dw_fix 1 '[]' '["D1 met: a.txt", "D2 not met: left for later", "D3 not met: left for later"]' c6
  dw_wt c7 'landing from the kept patch of card c5: no build and no review'
  dw_wt c5 'resumed from the kept patch of card c7: one session, then review'
  fx_in 'dwopen c7; echo "rc $?"'
  grep -qx 'rc 1' "$T/$CASE/run.out" && grep -q 'card c5 carries the kept patch of card c7, which is already in the chain of card c7' "$T/$CASE/run.out" \
    || fail "a kept-patch chain that goes round (c7, c5, c7) was not refused by name: $(cat "$T/$CASE/run.out")"
  dw_wt c5 'landing from the kept patch of card c6: no build and no review'
  dw_landpush
  msg=$(git -C "$T/$CASE/origin" log -1 --format=%B main) || fail "origin's main cannot be read"
  grep -qx 'Refs #7' <<<"$msg" && ! grep -q 'Closes #7' <<<"$msg" || fail "c7, landing c6's kept patch with D2 and D3 not met, closes #7: $msg"
  [ "$(jq -sc '[.[] | select(.card == "c7" and .step == "landed") | .open]' "$ST/cards.jsonl")" = '[["D2: item 2 of the issue","D3: item 3 of the issue"]]' ] \
    || fail "c7's landed line does not name c6's unmet D2 and D3: $(grep '"c7"' "$ST/cards.jsonl" | tail -n 2)"
}

# Bug it catches: retry() moves the blocked card's lines from the card records to the retried file, and dwopen() read
# the card records alone, so the card that lands the kept patch read no check and its commit closed the issue. Blocked
# c7's check leaves D2 and D3 unmet; once the real retry of issue 7 has moved its lines, c8, landing c7's kept patch,
# must still read D2 and D3 as not met.
t_dwopenretried() {
  ckpt blocked_kept
  dw_fix 1 '[]' '["D1 met: a.txt", "D2 not met: left for later", "D3 not met: left for later"]'
  fx_in 'retry 7 && ! jq -e "select(.card == \"c7\")" "$ST/cards.jsonl" > /dev/null; echo "rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" || fail "the retry of issue 7 did not move c7's lines out of the card records: $(cat "$T/$CASE/run.out")"
  dw_wt c8 'landing from the kept patch of card c7: no build and no review'
  fx_in 'dwopen c8; echo "rc $?"'
  grep -qx '\["D2: item 2 of the issue","D3: item 3 of the issue"\]' "$T/$CASE/run.out" && grep -qx 'rc 0' "$T/$CASE/run.out" \
    || fail "c8, landing the kept patch of retried c7 with D2 and D3 not met, does not read them as open: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the Closes line said Refs, but a commit trailer the builder wrote (`Fixes: #7`, added to the message
# before land()) still closed #7 on GitHub. The landing of a card with unmet items whose message still holds a
# closing word before an issue's reference is refused, naming that line, and nothing lands.
t_dwopentrailer() {
  local head
  ckpt ready_to_land
  dw_fix 2 '[]' '["D1 met: a.txt", "D2 not met: left for later", "D3 met: a.txt"]'
  head=$(git -C "$R" rev-parse main) || fail "main's head"
  { jq -r .msg "$FXWT.ready" && echo 'Fixes: #7'; } > "$STUB/msg" || fail "the message with the trailer"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" && land c7 7 "$FXWT" "$(cat "$STUB/msg")"; echo "rc $?"'
  grep -qx 'rc 1' "$T/$CASE/run.out" && grep -q 'card c7 lands with Done-when items not met, but line [0-9]*, "Fixes: #7" of its commit message would close an issue on GitHub' "$T/$CASE/run.out" \
    || fail "land of c7 with D2 not met and the trailer 'Fixes: #7' was not refused by its line: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" rev-parse main)" = "$head" ] && ! jq -e 'select(.card == "c7" and .step == "landed")' "$ST/cards.jsonl" > /dev/null \
    || fail "c7 landed though its trailer 'Fixes: #7' would close #7: $(grep '"c7"' "$ST/cards.jsonl" | tail -n 2)"
}

# Bug it catches: with Land as pr, the entry of a card with D2 and D3 not met said Refs, but the merge of the pull
# request (mergeone(), the Board's Merge) still closed its issue. The body's head must not say every issue closes, and
# the merge asks GitHub to close no issue and writes no issue line past the push's kept-open one.
t_dwopenmerge() {
  local out body rc=0
  ckpt ready_to_land
  la_prstub; tune '.push.landAs = "pr"'
  dw_fix 1 '[]' '["D1 met: a.txt", "D2 not met: left for later", null]'
  dw_landpush
  body=$(jq -r .body "$STUB/pr.7") || fail "the pull request's body"
  grep -qx 'Refs #7' <<<"$body" && ! grep -q 'Closes #7' <<<"$body" && grep -q 'Merging it closes their issues, except each one an entry names with Refs\.' <<<"$body" \
    || fail "the pull request's body closes #7, or its head says every issue closes: $body"
  echo OPEN > "$STUB/state.7"
  out=$(la_eng prmerge owner 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "prmerge owner, c7 kept open, exited $rc: $out"
  [ ! -e "$STUB/closed" ] || fail "the merge of pull request 7 closed issue $(cat "$STUB/closed"), whose card landed with D2 and D3 not met: $out"
  [ "$(jq -sc '[.[] | select(.card == "c7" and .step == "issue") | [.result, .open]]' "$ST/cards.jsonl")" = '[["ok",["D2: item 2 of the issue","D3: item 3 of the issue"]]]' ] \
    || fail "c7's issue lines are not the push's one kept-open line: $(grep '"issue"' "$ST/cards.jsonl")"
}

# A test line of c7 whose Test step ran no test, as cardtest() writes it (skiprec(), lib/skiptests.sh), its reason
# <reason>: a variable of the engine (TESTSKIPON, the rule Skip the Test step; TESTSKIPSOLO, Test step at Off).
dw_skip() { # <reason variable>
  fx_in "record c7 7 test skipped \"\$(skiprec \"\$$1\" 0)\""
  [ "$RC" = 0 ] || fail "c7's skipped test line could not be written: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: with the rule Skip the Test step on, an item that asks only that the pack's changed-test command
# passes had no proof (no Test step ran), so a landed card never closed its issue. With the rule's skipped test line
# and D2 "`<test.changed>` passes", the commit keeps "Closes #7", the landed line names no open item, and the issue
# gets one comment that names D2 as not run by the engine. D2's line is the met line the brief asks for (header()):
# a comment that named only the items the session left unmet missed it, and the issue closed with no word of it.
t_dwruleclose() {
  local msg
  ckpt ready_to_land
  tune '.test.changed = ".conveyor/test-changed.sh"'
  # Bug it catches: the rule cleared a test-command item only while other items stayed open, so a card whose sole
  # unmet item is D2 kept its issue open. D2 is open before the rule's skipped test line, and not after it.
  dw_fix 2 '[]' '["D1 met: a.txt", "D2 not met: not run", "D3 met: a.txt"]' c7 \
    '["item 1 of the issue", "`.conveyor/test-changed.sh` passes", "item 3 of the issue"]'
  fx_in 'dwopen c7; echo "rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -qxF '["D2: `.conveyor/test-changed.sh` passes"]' "$T/$CASE/run.out" \
    || fail "with no skipped test line, D2 (not met) is not the one open item: $(cat "$T/$CASE/run.out")"
  dw_skip TESTSKIPON
  fx_in 'dwopen c7; echo "rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -qx '\[\]' "$T/$CASE/run.out" \
    || fail "with the rule Skip the Test step on, the sole unmet test-command item D2 is still open: $(cat "$T/$CASE/run.out")"
  dw_fix 3 '[]' '["D1 met: a.txt", "D2 met: not run by the engine (the rule Skip the Test step is on)", "D3 met: a.txt"]' c7 \
    '["item 1 of the issue", "`.conveyor/test-changed.sh` passes", "item 3 of the issue"]'
  dw_landpush
  msg=$(git -C "$T/$CASE/origin" log -1 --format=%B main) || fail "origin's main cannot be read"
  grep -qx 'Closes #7' <<<"$msg" && ! grep -q 'Refs #7' <<<"$msg" || fail "the commit of c7, whose only unmet item is the test command under the rule, does not close #7: $msg"
  [ "$(grep -c '^7 --body Conveyor card c7 landed .* counts them as met' "$STUB/comments" 2>/dev/null)" = 1 ] \
    && grep -qxF -- '- D2: `.conveyor/test-changed.sh` passes: not run by the engine (the rule Skip the Test step is on)' "$STUB/comments" \
    && ! grep -q 'D[13]:' "$STUB/comments" || fail "#7 did not get one closing comment naming D2 alone as not run by the engine: $(cat "$STUB/comments" 2>&1)"
  [ "$(jq -sc '[.[] | select(.card == "c7" and .step == "landed") | has("open")]' "$ST/cards.jsonl")" = '[false]' ] \
    || fail "c7's landed line names open items: $(grep '"c7"' "$ST/cards.jsonl" | tail -n 3)"
}

# Bug it catches: the rule's pass for a test-command item reached past what it may meet. With the rule off (the Test
# step skipped by Test step at Off, so no Test step passed), the test-command item stays unmet and the issue open.
# With the rule on, an item with the command and one more clause, and one that names a test file of its own, are
# still judged by the session's line (not met here), while a labelled command-only item ("passes cleanly.") is met.
# Then the session judges the clause item on its clause alone (met, as header() tells it): only the test-file item
# stays open, so a held clause no longer keeps the issue open for the command no Test step ran.
t_dwrulejudged() {
  ckpt ready_to_land
  tune '.test.changed = ".conveyor/test-changed.sh"'
  dw_skip TESTSKIPSOLO
  dw_fix 0 '[]' '["D1 not met: no page names it", "D2 not met: not run", "D3 not met: not run"]' c7 \
    '["`.conveyor/test-changed.sh` passes and docs/cards.md names the rule", "`bash conveyor/tests/dwopen.test.sh` passes", "**Tests:** `.conveyor/test-changed.sh` passes cleanly."]'
  fx_in 'dwopen c7; echo "rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -qF '"D3: **Tests:** `.conveyor/test-changed.sh` passes cleanly."]' "$T/$CASE/run.out" \
    || fail "with the rule Skip the Test step off, the test-command item D3 was not kept open: $(cat "$T/$CASE/run.out")"
  dw_skip TESTSKIPON
  fx_in 'dwopen c7; echo "rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -qxF '["D1: `.conveyor/test-changed.sh` passes and docs/cards.md names the rule","D2: `bash conveyor/tests/dwopen.test.sh` passes"]' "$T/$CASE/run.out" \
    || fail "with the rule on, the item with one more clause and the one naming a test file are not open, or D3 is: $(cat "$T/$CASE/run.out")"
  dw_fix 2 '[]' '["D1 met: docs/cards.md names the rule", "D2 not met: not run", "D3 met: not run by the engine (the rule Skip the Test step is on)"]' c7 \
    '["`.conveyor/test-changed.sh` passes and docs/cards.md names the rule", "`bash conveyor/tests/dwopen.test.sh` passes", "**Tests:** `.conveyor/test-changed.sh` passes cleanly."]'
  fx_in 'dwopen c7; echo "rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -qxF '["D2: `bash conveyor/tests/dwopen.test.sh` passes"]' "$T/$CASE/run.out" \
    || fail "with the rule on and the clause of D1 met, D1 is still open, or the test-file item D2 is not: $(cat "$T/$CASE/run.out")"
}
