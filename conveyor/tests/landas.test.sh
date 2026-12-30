#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the rule Land as (lib/push.sh pushone, landas, landpr; lib/control.sh `control land-as`): with pr, the
# push sends main to conveyor/landing and keeps one pull request open from it, never pushing origin's default branch;
# with main, the push goes to the default branch and opens no pull request. And the rule Merge PR (lib/push.sh
# prmerge, idlemerge; `conveyor.sh pr merge`): who merges that pull request.
# Its last cases are release's merge with Merge PR release (#3168). Its cases with Merge PR idle and release, and
# doctor's merge commit check, were in landmerge.test.sh: the time limit
# above is for the whole file, which the test step runs one case after another when the machine's test slots are all
# taken, and the cases of the two together went past it when the load rose after the start (#2197).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/engine.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# `conveyor.sh <args>` as loop runs it, from a copy of the engine with no lib/fulltest.sh: a command that loads a lib it
# does not use (issue 465: pr.sh loaded lib/fulltest.sh) fails here, at the load.
la_nofull() { # <args...>
  # The state reader needs the pricing script beside this engine (summaries.version).
  [ -d "$T/$CASE/eng" ] || { ln -s "$SRC/../.claude" "$T/$CASE/.claude" &&
    copy_engine "$T/$CASE/eng" && rm -f "$T/$CASE/eng/lib/fulltest.sh"; } \
    || fail "the engine could not be copied"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$T/$CASE/eng/conveyor.sh" "$@"
}

# Issue 247 (the owner: cards land into one open pull request that collects them until it is merged).
# Bugs it catches: a pr push that still goes to origin's default branch; a second pull request opened while one is
# open; a body rewritten with only the cards of the last push (the earlier ones would not close on the merge); and a
# landing push not counted as pushed (atorigin), so the loop would push the same commit again at every turn; a body
# without each card's D<n> lines or its fix rounds (card 2 has two, card 1 none), or with the tests of its last test line (a
# reused pass names none, a later run that selected no case or no file none) in place of the run that ran them, or only the files and
# cases of its last run (a later run reruns only what changed) in place of those of all its runs; and a card pushed into the pull request shown on the Board's belt as
# waiting for its issue to close (Push failed once the wait ends), when it closes only when the owner merges. Issue 1965: its pushedCards entry did not name the pull request (pr), so Pulse could not draw it as waiting in it.
# The pack sets pr; cards 1 and 2 land and push, then card 3. Their issues are open, as they are until the merge.
t_landpr() {
  local o sha body want out
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01),$(issue 3 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  o=$(git -C "$T/$CASE/origin" rev-parse main)
  la_land 1; la_land 2 2; la_eng push c2 2 || fail "the push failed"
  sha=$(git -C "$R" rev-parse HEAD)
  [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing 2>/dev/null)" = "$sha" ] || fail "main was not pushed to conveyor/landing: $(cat "$ST/cards.jsonl" 2>/dev/null | tail -n 3)"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$o" ] || fail "origin's default branch moved with Land as pr"
  [ "$(cat "$STUB"/pr.* | jq -sc 'map([.number, .head, .base, .state])')" = '[[7,"conveyor/landing","main","OPEN"]]' ] || fail "not one pull request from conveyor/landing: $(cat "$STUB"/pr.* 2>/dev/null)"
  body=$(jq -r .body "$STUB/pr.7")
  [ "$(grep -o '^Closes #[0-9]*' <<<"$body" | paste -sd ' ')" = 'Closes #1 Closes #2' ] || fail "the body does not close both issues, in landing order: $body"
  [ ! -s "$STUB/comments" ] || fail "fully met cards got a Done-when comment: $(cat "$STUB/comments")"
  want=$(printf '%s\n' '## #2 T2' '' 'Closes #2' '- Card: `c2`' '- Done when: 2 of 2 met' '  - D1 met: t/a.test.sh case one' '  - D2 met: f2.txt holds 2' \
    '- Fix rounds: 2' '- Tests: passed, 2 passed, 0 failed' '  - `t/a.test.sh`: one, two' '  - `t/c.test.sh`: three')
  [ "$(awk '/^## / {p = ($0 == "## #2 T2")} p && NF' <<<"$body")" = "$(grep . <<<"$want")" ] || fail "card 2's part of the body is not its Done-when lines, its fix rounds and the tests it ran: $body"
  # Card 1 has none: with card 2's two, a count fixed at any one value fails one of these checks.
  [ "$(awk '/^## / {p = ($0 == "## #1 T1")} p && /^- Fix rounds:/' <<<"$body")" = '- Fix rounds: 0' ] || fail "card 1's part of the body does not give its zero fix rounds: $body"
  [ "$(loop snapshot --fresh | jq -c '[[.belt[] | select(.issue == 1 or .issue == 2) | .issue], [.pushedCards[] | select(.issue == 1 or .issue == 2) | .pr]]')" = '[[],[7,7]]' ] || fail "a card pushed into the pull request is on the belt, waiting for its issue, or its pushedCards entry does not name pull request 7: $(loop snapshot --fresh | jq -c '{belt: (.belt | map({issue, state})), pushedCards}')"
  # Review of issue 1965 and self-heals entry h7fa01c6a37e0: with the pull request open past midnight, landed
  # (today's) no longer lists card 1, while pushedCards keeps card 1 marked inPr: true (without building a landed row).
  out=$(CONVEYOR_NOW=$(($(date +%s) + 86400)) loop snapshot --fresh | jq -c '[([.landed[] | select(.issue == 1)] | length), (.pushedCards[] | select(.issue == 1) | [.card, .pr, .inPr, has("landed")])]')
  [ "$out" = '[0,["c1",7,true,false]]' ] || fail "the next day, the pushedCards entry of card 1 in #7 does not mark inPr without landed: $out"
  la_eng atorigin "$sha" || fail "the commit pushed to conveyor/landing does not count as pushed: the loop would push it again"
  la_land 3; la_eng push c3 3 || fail "the third push failed"
  [ "$(cat "$STUB"/pr.* | jq -s length)" = 1 ] || fail "a second pull request was opened while one was open"
  body=$(jq -r .body "$STUB/pr.7")
  [ "$(grep -o '^Closes #[0-9]*' <<<"$body" | paste -sd ' ')" = 'Closes #1 Closes #2 Closes #3' ] || fail "the updated body does not name the three cards: $body"
  [ "$(jq -r .title "$STUB/pr.7")" = 'Conveyor: 3 cards landed on main' ] || fail "the title was not rewritten: $(jq -r .title "$STUB/pr.7")"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$o" ] || fail "origin's default branch moved at the third push"
}
# Bug it catches: the control record's main not taking over from the pack's pr (`control land-as`), so a push opens
# a pull request, or misses the default branch.
t_landmain() {
  local sha
  setup '[]'; la_prstub
  tune '.push.landAs = "pr"'
  loop control land-as main > /dev/null || fail "control land-as main was refused"
  # The Board's Rules tab shows the record's value over the pack's: the snapshot gives both.
  [ "$(loop snapshot --fresh | jq -c '[.packLandAs, .control.landAs]')" = '["pr","main"]' ] || fail "the snapshot does not give the pack's and the record's Land as: $(loop snapshot --fresh | jq -c '[.packLandAs, .control.landAs]')"
  la_land 1; la_eng push c1 1 || fail "the push failed"
  sha=$(git -C "$R" rev-parse HEAD)
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$sha" ] || fail "the push did not go to origin's default branch"
  [ ! -e "$STUB/pr-calls" ] && ! git -C "$T/$CASE/origin" rev-parse -q --verify refs/heads/conveyor/landing >/dev/null || fail "Land as main touched a pull request or conveyor/landing: $(cat "$STUB/pr-calls" 2>/dev/null)"
}
# Bug it catches: the pull request body copied a card's title, its D<n> lines and its unmet items as they were, so a
# builder's `D2 not met: Fixes #7` closed issue #7 when the pull request merged. Each closing word there names its
# issue without the #; the card's own Closes line stays the body's one closing reference.
t_landprnoclose() {
  local sha body
  setup "[$(issue 9 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  echo 9 > "$R/f9.txt"; git -C "$R" add -A; git -C "$R" commit -qm 'card 9'; sha=$(git -C "$R" rev-parse HEAD)
  la_rec eval "l=\$(line c9 9 picked ok '{\"title\":\"Fixes #8 in the cart\"}' &&
    line c9 9 build ok '{\"doneWhen\":{\"items\":2,\"met\":1,\"failed\":[\"D2: closes o/r#6\"]},\"doneLines\":[\"D1 met: f9.txt holds 9\",\"D2 not met: Fixes #7\"]}' &&
    line c9 9 landed ok '{\"sha\":\"$sha\",\"product\":false,\"open\":[\"D2: closes o/r#6\"]}') && locked append \"\$l\"" || fail "card 9's lines could not be written"
  la_eng push c9 9 || fail "the push failed"
  body=$(cat "$STUB"/pr.* | jq -r .body)
  [ "$(grep -oiE '\b(close[sd]?|fix(e[sd])?|resolve[sd]?)\b:?\s+([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[0-9]+' <<<"$body" | paste -sd ' ')" = 'Closes #9' ] \
    || fail "the body has a closing reference other than card 9's own Closes #9: $body"
  grep -qxF '## #9 Fixes issue 8 in the cart' <<<"$body" && grep -qxF '  - D2 not met: Fixes issue 7' <<<"$body" && grep -qxF '  - not met: D2: closes issue o/r 6' <<<"$body" \
    || fail "the body does not keep the card's title, D<n> line and unmet item with their issues named without the #: $body"
  # An older landed line with open items must not suppress the closing line or the merge fallback.
  grep -qxF -- '- D2: closes o/r#6' "$STUB/comments" || fail "the PR push lost the reminder for #9"
  echo OPEN > "$STUB/state.9"
  la_nofull pr merge && grep -qx 9 "$STUB/closed" || fail "D2 prevented closure of #9 after merge"
}
# Bug it catches: no `default` for `control land-as` and `control pr-merge`, so the Board's setup saved the pack's
# value as a fixed setting and a later change to push.landAs or push.prMerge did not take effect; a word not listed is refused.
t_landdefault() {
  setup '[]'; tune '.push.landAs = "main" | .push.prMerge = "button"'
  loop control land-as pr > /dev/null && loop control pr-merge idle > /dev/null || fail "control land-as pr or control pr-merge idle was refused"
  loop control land-as default > /dev/null && loop control pr-merge default > /dev/null || fail "control land-as default or control pr-merge default was refused"
  # The pack still says main and button, unlike the record's pr and idle: only a cleared record gives main:button.
  [ "$(loop snapshot --fresh | jq -c '[.control.landAs, .control.prMerge]')" = '[null,null]' ] || fail "land-as default or pr-merge default left a value in the control record: $(loop snapshot --fresh | jq -c '[.control.landAs, .control.prMerge]')"
  [ "$(la_eng landas):$(la_eng prmergerule)" = main:button ] || fail "after land-as default and pr-merge default, the pack's main and button do not hold: $(la_eng landas):$(la_eng prmergerule)"
  tune '.push.landAs = "pr" | .push.prMerge = "release"'
  [ "$(la_eng landas):$(la_eng prmergerule)" = pr:release ] || fail "after land-as default and pr-merge default, the pack's pr and release do not hold: $(la_eng landas):$(la_eng prmergerule)"
  ! loop control land-as maybe 2>/dev/null && ! loop control pr-merge maybe 2>/dev/null || fail "control land-as maybe or control pr-merge maybe was not refused"
}

# Issue 248 (the owner: the rule Merge PR, button by default, and the Board's Merge, which runs `conveyor.sh pr merge`).
# Bugs it catches: with button, the loop's idle look (idlemerge()) merged the pull request by itself; health gave the
# Board no open pull request, link or card count for its Merge; Merge did not merge with a merge commit, left main here
# behind origin's default branch, or left an issue of its cards open; and the push after the merge updated the merged
# pull request (its cards would never reach the default branch) in place of opening a new one. Issue 465: Merge
# loaded lib/fulltest.sh, which it does not use (la_nofull).
t_prbutton() {
  local out
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  la_eng idlemerge
  [ "$(la_prst 7)" = OPEN ] && ! grep -q '^pr merge' "$STUB/pr-calls" || fail "with Merge PR button, the pull request merged by itself: $(cat "$STUB/pr-calls")"
  out=$(loop health | jq -c '.landingPr | [.number, .url, .cards]')
  [ "$out" = '[7,"https://github.com/o/r/pull/7",1]' ] || fail "health does not give the open pull request, its link and its card count: $out"
  echo OPEN > "$STUB/state.1"
  out=$(la_nofull pr merge 2>&1) || fail "pr merge failed (it runs with no lib/fulltest.sh, which it does not use): $out"
  grep -qx "pr merge 7 --merge --match-head-commit $(git -C "$T/$CASE/origin" rev-parse main^2)" "$STUB/pr-calls" && [ "$(la_prst 7)" = MERGED ] || fail "pull request 7 was not merged with a merge commit: $(cat "$STUB/pr-calls")"
  [ "$(git -C "$R" rev-parse main)" = "$(git -C "$T/$CASE/origin" rev-parse main)" ] && [ -z "$(git -C "$R" status --porcelain --untracked-files=no)" ] \
    || fail "main here is not origin's default branch after the merge: $out"
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 1 ] || fail "issue 1, still open after the merge, was not closed: $(cat "$STUB/closed" 2>&1)"
  [ "$(loop health | jq -c .landingPr)" = null ] || fail "the merged pull request is still shown open: $(loop health | jq -c .landingPr)"
  # R214: the Foreman's watcher tells a merged landing pull request by landingMerged, as landingPr drops it, and cites
  # it only for the issues merged by it (#1, whose pushed line names it, or an earlier one). Bug it catches too: with no
  # cards, a fix card of no issue (a Tests page card) was never seen as merged, so the wake said its commit was missing.
  [ "$(loop health | jq -c '[.landingMerged.number, .landingMerged.issues, .landingMerged.cards]')" = '[7,[1],["c1"]]' ] || fail "health does not name the merged pull request and the issue and card it carried: $(loop health | jq -c .landingMerged)"
  la_land 2; la_eng push c2 2 || fail "the push after the merge failed"
  [ "$(la_prst 8)" = OPEN ] && [ "$(la_prst 7)" = MERGED ] || fail "the push after the merge opened no new pull request: $(cat "$STUB/pr-calls")"
  [ "$(jq -r .body "$STUB/pr.8" | grep -o '^Closes #[0-9]*' | paste -sd ' ')" = 'Closes #2' ] || fail "the new pull request does not hold only the card landed since: $(jq -r .body "$STUB/pr.8")"
  # Bug it catches: landingMerged listed only the issues pushed into the last merged pull request, so with #1 merged
  # through 7 and #2 through 8, the watcher's release wake said the suite's commit lacked #1's fix; and 8 merged on
  # GitHub (not by Conveyor) gave no landingMerged at all, as prsync() marked it closed only.
  "$STUB/gh" pr merge 8 --merge || fail "the stub's GitHub merge of pull request 8 failed"
  [ "$(loop health | jq -c '[.landingMerged.number, .landingMerged.merged, .landingMerged.issues, .landingPr]')" = '[8,"2026-01-02T00:00:00Z",[1,2],null]' ] \
    || fail "health does not name pull request 8, merged on GitHub, with the issues merged through 7 too: $(loop health | jq -c '[.landingMerged, .landingPr]')"
}
# Issue 462. Bug it catches: a fork's pull request from its own conveyor/landing (gh pr list --head matches the branch
# name in any repository, newest first) taken for the landing pull request: the push wrote the cards into it (or opened
# none), health showed it on the Board, and Merge merged it into the default branch with Conveyor's credentials.
t_prfork() {
  local out
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  jq -n '{number: 7, head: "conveyor/landing", base: "main", title: "fork", body: "fork", state: "OPEN", cross: true}' > "$STUB/pr.7"
  la_land 1; la_eng push c1 1 || fail "the push failed"
  [ "$(la_prst 8)" = OPEN ] && [ "$(jq -r .body "$STUB/pr.7")" = fork ] || fail "the push did not open its own pull request beside the fork's: $(cat "$STUB/pr-calls")"
  # A fork's pull request opened after Conveyor's is listed first.
  jq -n '{number: 9, head: "conveyor/landing", base: "main", title: "fork", body: "fork", state: "OPEN", cross: true}' > "$STUB/pr.9"
  la_land 2; la_eng push c2 2 || fail "the push of card 2 failed"
  grep -qx 'Closes #2' <(jq -r .body "$STUB/pr.8") && [ "$(jq -r .body "$STUB/pr.9")" = fork ] || fail "the push did not update its own pull request: $(cat "$STUB/pr-calls")"
  rm -f "$(la_rec eval 'echo "$LANDPR"')"
  [ "$(loop health | jq -c .landingPr.number)" = 8 ] || fail "health does not show Conveyor's pull request: $(loop health | jq -c .landingPr)"
  out=$(loop pr merge 2>&1) || fail "pr merge failed: $out"
  [ "$(la_prst 8)" = MERGED ] && [ "$(la_prst 7)" = OPEN ] && [ "$(la_prst 9)" = OPEN ] || fail "Merge merged a fork's pull request: $(cat "$STUB/pr-calls")"
}
# R285. Bug it catches: landingprs() took gh's default list of 30, so 31 forks' pull requests from their own
# conveyor/landing, newer than Conveyor's #7, pushed #7 off the list: the push opened a second one and Merge found none.
t_prforkmany() {
  local out i
  setup '[]'; la_prstub
  jq -n '{number: 7, head: "conveyor/landing", base: "main", title: "ours", body: "ours", state: "OPEN"}' > "$STUB/pr.7"
  for i in $(seq 8 38); do printf '{"number":%s,"head":"conveyor/landing","base":"main","title":"fork","body":"fork","state":"OPEN","cross":true}\n' "$i" > "$STUB/pr.$i"; done
  out=$(la_eng landingprs) && [ "$(jq -c 'map(.number)' <<<"$out")" = '[7]' ] \
    || fail "with 31 forks' pull requests newer than Conveyor's #7, landingprs did not give #7: $out"
}
# R283. Bug it catches: with the landing pull request #7 closed unmerged, the next push opened #8 with only the card it
# carried, though card 1, pushed into #7, is on conveyor/landing too: merging #8 lands card 1 with no Closes line.
t_prclosed() {
  local body
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push of card 1 failed"
  jq '.state = "CLOSED"' "$STUB/pr.7" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.7" || fail "#7 could not be closed"
  la_land 2; la_eng push c2 2 || fail "the push of card 2 failed"
  body=$(jq -r .body "$STUB/pr.8" 2>&1)
  [ "$(la_prst 8)" = OPEN ] && [ "$(grep -o '^Closes #[0-9]*' <<<"$body" | paste -sd ' ')" = 'Closes #1 Closes #2' ] \
    || fail "with #7 closed unmerged, the new pull request does not list card 1, pushed into #7, and card 2: $body"
  # Bug it catches too: the carried cards were worked out only when a push opened a pull request, so with #8 closed
  # unmerged and #7 reopened on GitHub, the push of card 3 into #7 dropped card 2 (its pushed line names #8): no Closes
  # line, the Board counted 2 cards, and Merge left issue 2 open.
  jq '.state = "CLOSED"' "$STUB/pr.8" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.8" \
    && jq '.state = "OPEN"' "$STUB/pr.7" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.7" || fail "#8 could not be closed and #7 reopened"
  la_land 3; la_eng push c3 3 || fail "the push of card 3 failed"
  body=$(jq -r .body "$STUB/pr.7" 2>&1)
  [ "$(grep -o '^Closes #[0-9]*' <<<"$body" | paste -sd ' ')" = 'Closes #1 Closes #2 Closes #3' ] \
    || fail "the push of card 3 into #7, reopened, dropped card 2, pushed into #8 closed unmerged: $body"
  [ "$(loop health | jq -c '[.landingPr.number, .landingPr.cards]')" = '[7,3]' ] || fail "health does not count card 2 in #7: $(loop health | jq -c .landingPr)"
  # Review of issue 1965 and self-heals entry h7fa01c6a37e0: Pulse drew no row for card 2, carried into #7 (its pushed
  # line names #8), as it read only the pushed lines that name #7. health names it in carried, and pushedCards marks it inPr.
  body=$(loop snapshot --fresh | jq -c '[.health.landingPr.carried, [.pushedCards[] | select(.inPr == true) | [.card, .pr, has("landed")]] | sort]')
  [ "$body" = '[["c2"],[["c1",7,false],["c2",8,false],["c3",7,false]]]' ] || fail "the snapshot does not give card 2, carried into #7 from #8, as a card of #7 with inPr and no landed: $body"
  echo OPEN > "$STUB/state.2"
  body=$(loop pr merge 2>&1) || fail "pr merge failed: $body"
  grep -qx 2 "$STUB/closed" 2>/dev/null || fail "the merge of #7 left issue 2, carried from #8, open: $(cat "$STUB/closed" 2>&1)"
  # Bug it catches too: landingMerged took only pushed lines naming #7 or an earlier one, so issue 2 (its line names #8)
  # was left out, and the Foreman's watcher did not say its fix had merged.
  [ "$(loop health | jq -c '[.landingMerged.number, .landingMerged.issues]')" = '[7,[1,2,3]]' ] \
    || fail "after the merge of #7, health's landingMerged leaves out issue 2, carried from #8: $(loop health | jq -c .landingMerged)"
}
# Bug it catches: a switch of the open pull request with no push between (#8 closed and #7 reopened on GitHub, then
# back) started $LANDPR anew with no carried cards (prsync(), prstate()), so health counted only the cards whose pushed
# line names the open one, and Merge (mergeone()) left the issues of the others open.
t_prreopen() {
  local out
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push of card 1 failed"
  la_prset 7 CLOSED; la_land 2; la_eng push c2 2 || fail "the push of card 2 failed"
  la_prset 8 CLOSED; la_prset 7 OPEN
  out=$(loop health | jq -c '[.landingPr.number, .landingPr.cards]')
  [ "$out" = '[7,2]' ] || fail "with #8 closed and #7 reopened, health does not count card 2, carried from #8: $out"
  la_prset 7 CLOSED; la_prset 8 OPEN
  out=$(loop health | jq -c '[.landingPr.number, .landingPr.cards]')
  [ "$out" = '[8,2]' ] || fail "with #7 closed and #8 reopened, health does not count card 1, carried from #7: $out"
  # No health between this switch and the merge: Merge works the carried cards out itself.
  la_prset 8 CLOSED; la_prset 7 OPEN; echo OPEN > "$STUB/state.2"
  out=$(loop pr merge 2>&1) || fail "pr merge of #7, reopened, failed: $out"
  grep -qx 2 "$STUB/closed" 2>/dev/null || fail "the merge of #7, reopened with no sync, left issue 2, carried from #8, open: $(cat "$STUB/closed" 2>&1)"
}
# Bug it catches: with #7 closed unmerged and #8 opened on GitHub before Conveyor's next push, that push (into #8)
# found no carried cards, as it opened no pull request, and dropped card 1, pushed into #7.
t_prclosedopen() {
  local body
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push of card 1 failed"
  jq '.state = "CLOSED"' "$STUB/pr.7" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.7" \
    && jq -n '{number: 8, head: "conveyor/landing", base: "main", title: "by hand", body: "", state: "OPEN"}' > "$STUB/pr.8" || fail "#7 could not be closed and #8 opened"
  la_land 2; la_eng push c2 2 || fail "the push of card 2 failed"
  body=$(jq -r .body "$STUB/pr.8" 2>&1)
  [ "$(grep -o '^Closes #[0-9]*' <<<"$body" | paste -sd ' ')" = 'Closes #1 Closes #2' ] \
    || fail "the push into #8, opened on GitHub after #7 closed unmerged, dropped card 1: $body"
}
# Pause the real push inside Git, before or just after it updates the remote ref.
la_pushbarrier() {
  local hook
  setup '[]'; la_prstub
  if [ "$1" = pre-push ]; then hook=$R/.git/hooks/$1; else hook=$T/$CASE/origin/hooks/$1; fi
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the first push failed"
  la_land 2
  ev_open testing && ev_open finish || fail "cannot open push barriers"
  { echo '#!/usr/bin/env bash'
    printf 'echo testing > %q && read -rt 30 _ < %q\n' "$T/$CASE/ev/testing" "$T/$CASE/ev/finish"
  } > "$hook" && chmod +x "$hook" || fail "cannot install $hook"
  la_eng push c2 2 & p=$!
  ev_wait testing || fail "later push never reached $hook"
}
# A push held the merge lock throughout its pre-push tests. The previous head
# must merge before the later push can leave its test barrier.
t_prduringtests() {
  local p out rc=0
  la_pushbarrier pre-push
  out=$(loop pr merge 7 2>&1) || rc=$?
  ev_signal finish
  wait "$p" && [ "$rc" = 0 ] && [ "$(la_prst 7)" = MERGED ] && [ "$(la_prst 8)" = OPEN ] \
    || fail "merge waited for tests or the later push lost its own PR: $out"
}

# Git can publish the next head before its pushed lines exist. Merging it then
# misses the new issue and leaves the push trying to open an empty PR.
t_prpublishing() {
  local p out rc=0
  la_pushbarrier post-receive
  out=$(loop pr merge 7 2>&1) || rc=$?
  ev_signal finish
  wait "$p" && [ "$rc" = 1 ] && [[ $out == *"still recording its cards"* ]] &&
    [ "$(la_prst 7)" = OPEN ] && [ "$(st 'select(.card == "c2" and .step == "pushed") | .pr')" = 7 ] \
    || fail "merged before the new head's cards were recorded: $out"
}

# A failed card read after GitHub merged looked like an empty list of issues to close.
t_prcardsfailed() {
  local out
  setup '[]'; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  out=$(la_eng eval 'stdb() { echo "state read failed" >&2; return 1; }; prmerge button 7' 2>&1)
  [ "$?" = 3 ] && [ "$(la_prst 7)" = MERGED ] && [[ $out == *"state read failed"*"cannot read the cards"* ]] \
    || fail "lost the merge or the card read error: $out"
}

# A writer moves LANDING after the list reply. GitHub must reject the stale head.
t_prmoved() {
  local out
  setup '[]'; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  # shellcheck disable=SC2016 # runs in the gh fixture
  echo 'git -C "$(cat "$STUB/origin")" update-ref refs/heads/conveyor/landing refs/heads/main' > "$STUB/pulls-then"
  out=$(loop pr merge 7 2>&1)
  [ "$?" = 1 ] && [[ $out == *"head changed from"* ]] && [ "$(la_prst 7)" = OPEN ] \
    || fail "merged a moved branch or lost the reason: $out"
}

# Issue 464. Bug it catches: when a card landed on main here after the push (main and origin's default branch have
# diverged), Merge left main without origin's merge commit (prff() did not merge it in with remerge()), so the next
# push to conveyor/landing would not hold the merge, or main would lose the landed card.
t_prdiverge() {
  local out c2 o
  setup "[$(issue 1 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  la_land 2; c2=$(git -C "$R" rev-parse main)
  out=$(loop pr merge 2>&1) || fail "pr merge failed with an unpushed card on main: $out"
  o=$(git -C "$T/$CASE/origin" rev-parse main)
  [ "$(git -C "$R" rev-parse main^1 main^2 2>&1 | paste -sd ' ')" = "$c2 $o" ] || fail "main here is not card 2 merged with origin's default branch after the merge: $(git -C "$R" log --format='%H %P %s' -3 main) / origin $o"
  [ -z "$(git -C "$R" status --porcelain --untracked-files=no)" ] && [ "$(cat "$R/f2.txt")" = 2 ] || fail "main's checkout does not hold the merge: $(git -C "$R" status --porcelain)"
}
# Bugs it catches: a merge GitHub refuses (checks, conflicts) taken as done: the pull request dropped from the Board,
# main here moved or its issues closed; or the refusal shown with no reason, to the owner or the Foreman (health).
# Issue 465: this error path loaded lib/fulltest.sh, which it does not use (la_nofull).
t_prrefused() {
  local out h
  setup "[$(issue 1 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  echo OPEN > "$STUB/state.1"; h=$(git -C "$R" rev-parse main)
  # Issue 1496. Bug it catches: gh's exit 4 (sign-in needed) read as the idle merge's "idle no longer holds, nothing
  # asked" (mergecall()), so `pr merge` and the release's merge said done, with no refusal kept, though nothing merged.
  echo 'To get started with GitHub CLI, please run: gh auth login' > "$STUB/merge-refuse"; echo 4 > "$STUB/merge-exit"
  out=$(la_nofull pr merge 2>&1); [ $? = 1 ] && grep -qF 'gh auth login' <<<"$out" || fail "pr merge, with gh pr merge exiting 4, did not fail with gh's reason: $out"
  [ "$(jq -r .merge.result "$(la_rec eval 'echo "$LANDPR"')")" = refused ] || fail "pr merge, with gh pr merge exiting 4, kept no refusal"
  rm -f "$STUB/merge-exit"
  echo 'Pull request is not mergeable: the base branch policy prohibits the merge' > "$STUB/merge-refuse"
  out=$(la_nofull pr merge 2>&1); [ $? = 1 ] && grep -qF 'the base branch policy prohibits the merge' <<<"$out" || fail "the refused merge did not fail with GitHub's reason: $out"
  [ "$(la_prst 7)" = OPEN ] && [ "$(git -C "$R" rev-parse main)" = "$h" ] && [ ! -e "$STUB/closed" ] || fail "a refused merge moved main or closed an issue"
  out=$(loop health | jq -r '.landingPr | "\(.number) \(.merge.result): \(.merge.reason)"')
  [ "$out" = '7 refused: Pull request is not mergeable: the base branch policy prohibits the merge' ] || fail "health does not show the open pull request with the refusal's reason: $out"
  # Health reads GitHub's state, not only the file the push wrote: a pull request open before that file was kept shows,
  # and one merged on GitHub, not here, is gone.
  rm -f "$(la_rec eval 'echo "$LANDPR"')"
  out=$(loop health | jq -c '.landingPr | [.number, .url]')
  [ "$out" = '[7,"https://github.com/o/r/pull/7"]' ] || fail "health does not show the pull request GitHub has open: $out"
  # The owner sets Land as to main with it open, then merges it on GitHub: health must still ask GitHub, or the Board
  # keeps showing Merge for a merged pull request.
  loop control land-as main > /dev/null || fail "control land-as main was refused"
  [ "$(loop health | jq -c '.landingPr.number')" = 7 ] || fail "the pull request still open is not shown after Land as main"
  jq '.state = "MERGED"' "$STUB/pr.7" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.7"
  out=$(loop health | jq -c .landingPr)
  [ "$out" = null ] || fail "health still shows the pull request merged on GitHub as open (Land as main): $out"
}

# Bug (#3151): the landing pull request's body went to gh as one --body argument; once the body passed 131,072 bytes,
# Linux refused the command ("Argument list too long") and each push failed to open or update the pull request. The
# body now goes by --body-file: a body over 200,000 bytes is posted whole, and no argument of the call is long. Then
# the privacy check must still read a body given by file: a term of the terms file in it is refused, and gh not called.
t_landprbody() {
  local sha out body f step
  setup "[$(issue 1 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'; echo PUBLIC > "$STUB/visibility"
  la_land 1
  jq -nc '{doneWhen: {items: 800, met: 800, failed: []}, doneLines: [range(800) | "D\(. + 1) met: \("the long Done-when line of a big body " * 7)"]}' > "$T/$CASE/big.json"
  la_rec eval 'l=$(line c1 1 build ok "$(cat "$T/$CASE/big.json")") && locked append "$l"' || fail "card 1's long build line could not be written"
  la_eng push c1 1 || fail "the push with a body over 200,000 bytes failed: $(tail -n 1 "$ST/cards.jsonl")"
  # Bug it catches: pr create or pr edit given a cut body: any line lost or changed (the opening paragraph, "Closes #1",
  # a Done-when line, the tests). The body create posted is read before pr edit replaces it; each must equal, line for
  # line, the whole text landpr makes for card 1.
  { printf '%s\n' "Conveyor lands these cards on $(jq -r .base "$STUB/pr.7") through this pull request, in the order they landed. Merging it closes their issues." \
      '' '## #1 T1' '' 'Closes #1' '- Card: `c1`' '- Done when: 800 of 800 met'
    jq -r '.doneLines[] | "  - \(.)"' "$T/$CASE/big.json"
    printf '%s\n' '- Fix rounds: 0' '- Tests: passed, 2 passed, 0 failed' '  - `t/a.test.sh`: one, two' '  - `t/c.test.sh`: three'; } > "$T/$CASE/big.body"
  for step in create edit; do
    if [ "$step" = edit ]; then
      sha=$(jq -r 'select(.card == "c1" and .step == "landed") | .sha' "$ST/cards.jsonl")
      out=$(la_eng landpr "c1 1 $sha" 2>&1) || fail "the pull request edit with a body over 200,000 bytes failed: $out"
    fi
    body=$(jq -r .body "$STUB/pr.7")
    out=$(diff "$T/$CASE/big.body" <(printf '%s\n' "$body") | cut -c1-200 | head -n 6) && [ "${#body}" -gt 200000 ] \
      || fail "the body pr $step posted by file is not the whole text (${#body} bytes); diff from the expected body: $out"
  done
  ! grep -q '"step":"push","result":"fail"' "$ST/cards.jsonl" || fail "the push recorded an error: $(grep '"step":"push"' "$ST/cards.jsonl")"
  [ "$(grep -c '^pr create .*--body-file ' "$STUB/pr-calls")" = 1 ] && [ "$(grep -c '^pr edit 7 .*--body-file ' "$STUB/pr-calls")" = 1 ] \
    || fail "gh pr create and pr edit did not each get the body by --body-file: $(cut -c1-300 "$STUB/pr-calls")"
  # Bug it catches: a body (or any text) given to gh as one argument too long for the command to start.
  [ -s "$STUB/pr-arglens" ] && [ -z "$(awk '$1 > 4096' "$STUB/pr-arglens")" ] \
    || fail "a gh pr call had an argument over 4,096 bytes (lengths: $(sort -n "$STUB/pr-arglens" | tail -n 3 | tr '\n' ' ')): $(cut -c1-300 "$STUB/pr-calls")"
  # Bug it catches: a body by file that skips the privacy check would post the term.
  mkdir -p "$XDG_CONFIG_HOME/conveyor"; echo 'case:Zed' > "$STUB/terms"; jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  f=$T/$CASE/term-body; printf 'landed by Zed\n' > "$f"; : > "$STUB/pr-calls"
  out=$(loop gh-write pr edit 7 --title T --body-file "$f" 2>&1); [ $? = 3 ] && grep -q 'private term (terms file line 1)' <<<"$out" \
    && [ ! -s "$STUB/pr-calls" ] || fail "gh-write pr edit --body-file with a term of the terms file was not refused before gh: $out; calls: $(cat "$STUB/pr-calls")"
}

# Issue 3153's state: card 1 lands and is pushed into pull request 7 (the last push that worked); cards 2 and 3 land,
# and their push fails once main is on conveyor/landing (the pull request's update fails, so no pushed line); then 7
# is merged on GitHub, which puts both commits on origin's main with no push step, and origin's main is fetched here.
la_mergednopush() {
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01),$(issue 3 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 > /dev/null 2>&1 || fail "card 1's push failed: $(tail -n 1 "$ST/cards.jsonl")"
  la_land 2; la_land 3
  # shellcheck disable=SC2016 # run in the loop's shell: the update of the pull request fails after git push worked
  ! la_eng eval 'landpr() { echo "pull request #7 could not be updated: HTTP 502"; return 1; }; push c3 3' > /dev/null 2>&1 \
    && [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)" = "$(git -C "$R" rev-parse HEAD)" ] \
    || fail "the push of cards 2 and 3 did not fail after main reached conveyor/landing: $(tail -n 1 "$ST/cards.jsonl")"
  "$STUB/gh" pr merge 7 --merge > /dev/null && git -C "$R" fetch -q origin '+refs/heads/main:refs/remotes/origin/main' \
    || fail "pull request 7 could not be merged on the stub's GitHub, or origin's main fetched"
}
# Issue 3153. Bug it catches: cards whose commits reached origin's main by a merge of the pull request, after their push
# failed at the pull request's update, never got a pushed line: no push was owed (atorigin), so the loop's push turn
# wrote none, and the Board showed them at "push" with no end. A second turn checks that no card gets a second line.
t_prmergedturn() {
  local out
  la_mergednopush
  # shellcheck disable=SC2016 # run in the loop's shell, as run() keeps its push turn's variables
  out=$(la_eng eval 'nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600
    for i in 1 2; do pushturn; [ -z "$pusher" ] || { wait "$pusher"; pusher=""; }; done' 2>&1) || fail "the push turns failed: $out"
  [ "$(la_pushedof)" = 'c1:1:7 c2:1:7 c3:1:7' ] \
    || fail "after two push turns, cards 2 and 3 do not have one pushed line each naming pull request 7 (with card 1's one line): $(la_pushedof)"
  out=$(loop health | jq -c '.unpushed')
  [ "$out" = '[]' ] || fail "health lists cards on origin's main as not pushed: $out"
}
# Issue 3153. Bug it catches: in the same state Push now found no landing origin lacks and refused (exit 2, "nothing
# pushed"), writing no pushed line, so the owner's Push now could not end the cards' wait either.
t_prmergednow() {
  local out
  la_mergednopush
  out=$(loop push-now 2>&1) && grep -q 'wrote 2 pushed lines' <<<"$out" || fail "push-now did not exit 0 saying it wrote 2 pushed lines: $out"
  [ "$(la_pushedof)" = 'c1:1:7 c2:1:7 c3:1:7' ] \
    || fail "after push-now, cards 2 and 3 do not have one pushed line each naming pull request 7 (with card 1's one line): $(la_pushedof)"
}

# The stub's GitHub shows the merge of #7 on origin's main again from the next view of #7 on.
la_relshow() {
  # shellcheck disable=SC2016 # sourced by the stub's view
  printf '%s\n' 'git -C "$(cat "$STUB/origin")" update-ref refs/heads/main "$(cat "$STUB/m")"' > "$STUB/view-first"
}
# Issue 3168. Bug it catches: the fetch after the release's merge of the landing pull request read origin's main as
# before the merge, so prmain() returned 0 with main here not moved; the check after it passed (HEAD was the commit
# checked), and the release commit was made on the commit before the merge, which GitHub refused to take. Here GitHub
# shows the merge at its next read: one more try brings main here to it, the release commit's parent is the merge, and
# the push goes through.
t_relmergelag() {
  local out m
  la_relpr; la_relstale; la_relshow
  out=$(loop release 1.1.0 2>&1) || fail "release 1.1.0 failed: $out"
  m=$(cat "$STUB/m") && [ "$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}^')" = "$m" ] \
    || fail "the release commit's parent is not GitHub's merge of #7 ($m): $(git -C "$T/$CASE/origin" log --oneline -4 v1.1.0 2>&1); $out"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$(git -C "$R" rev-parse HEAD)" ] \
    || fail "origin's main is not the release's head after the push: $out"
}
# Issue 3168. Bug it catches: with main here still not at the merge after one more try, the release was made on the
# commit before the merge. It is refused before any commit or tag, naming the merge and saying main here is behind it.
t_relmergebehind() {
  local out m
  la_relpr; la_relstale
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 was not refused with main here behind the merge: $out"
  m=$(cat "$STUB/m")
  grep -qF "refused, nothing tagged or released: pull request #7 is merged as ${m:0:12}, but main here is behind it, at ${O:0:12}" <<<"$out" \
    || fail "the refusal does not name the merge and say main here is behind it: $out"
  [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] && [ -z "$(git -C "$R" tag -l v1.1.0)" ] && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] \
    && ! grep -q '^release' "$STUB/gh-calls" 2>/dev/null || fail "the refused release committed, tagged or released: $(git -C "$R" log --oneline -3); $out"
}
# Issue 3168. Bug it catches: a push refused after the release's own merge said only "did origin/main move?", naming
# no merge, though the merge had moved it. The refusal names the merge of #7 the release made.
t_relmergepush() {
  local out m
  la_relpr; la_relstale; la_relshow
  printf '#!/bin/sh\nexit 1\n' > "$T/$CASE/origin/hooks/pre-receive" && chmod +x "$T/$CASE/origin/hooks/pre-receive" || fail "the hook could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 did not fail at the refused push: $out"
  m=$(cat "$STUB/m")
  grep -qF "could not be pushed: this release's merge of pull request #7 moved origin/main to ${m:0:12}" <<<"$out" \
    || fail "the push's refusal does not name the release's merge of #7: $out"
}

# Issue 4562. Bugs it catches: (a) idleone() suppressed a refused commit forever, or reused .merge.time for the retry
# cooldown (causing a retry every idle turn once the first cooldown elapsed) or changed .merge.time when .merge.reason
# changed (duplicate Foreman wakes); (b) idlemerge() did not merge the same SHA after cooldown once the refusal cleared;
# (c) an older $LANDPR record without .merge.lastTried stopped honoring the cooldown; changing by kept the old wake time;
# missing/invalid PUSH_RETRY or an unreadable refusal timestamp failed silently.
t_pridlerefuse() {
  local sha lp t0=1800000000 ts0 ts1 ts2 ts3 tsb snap out wake keys=()
  setup '[]'; la_prstub
  tune '.push.landAs = "pr" | .push.prMerge = "idle" | .tunables.pushRetry = 600'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  sha=$(git -C "$R" rev-parse HEAD)
  lp=$(la_rec eval 'echo "$LANDPR"')
  ts0=$(jq -rn --argjson t "$t0" '$t | todate')
  ts1=$(jq -rn --argjson t "$((t0 + 600))" '$t | todate')
  ts2=$(jq -rn --argjson t "$((t0 + 1200))" '$t | todate')
  ts3=$(jq -rn --argjson t "$((t0 + 1800))" '$t | todate')
  tsb=$(jq -rn --argjson t "$((t0 + 1201))" '$t | todate')
  # Run the real Foreman watcher wake query (watch_record.problems / watch_jq.problems) on health.
  wake() {
    PYTHONPATH="$SRC" python3 -S - "$SRC/../.claude/scripts/dashboard_needs.json" "$((t0 + 1))" "$(loop health)" <<'PY'
import sys
from pylib.foreman import watch_jq, watch_record
watch_record.PROBLEMS = watch_jq.problems()
rc, out = watch_record.problems(
    sys.argv[3], "--argjson", "push", "600", "--argjson", "now", sys.argv[2], "--argjson", "poll", "60",
    "--argjson", "await", "[]", "--argjson", "kept", "[]", "--argjson", "owed", "[]",
    "--argjson", "hist", "null", "--slurpfile", "kinds", sys.argv[1], health=True)
if rc != 0:
    sys.exit(rc)
print("\n".join(l.split("\t", 1)[0] for l in out if l.startswith("prmerge:")))
PY
  }
  # (a) Three consecutive refusals on the same SHA with changing reasons obey two cooldowns and keep .merge.time fixed.
  printf 'rate limit resets in 20m\n' > "$STUB/merge-refuse"
  out=$(CONVEYOR_NOW="$t0" la_eng eval 'cd "$R" && idlemerge' 2>&1) && fail "first refused merge succeeded: $out"
  [ "$(grep -c '^pr merge' "$STUB/pr-calls")" = 1 ] && [ "$(jq -c '[.merge.time, .merge.lastTried, .merge.by, .merge.result, .merge.reason]' "$lp")" = "[\"$ts0\",\"$ts0\",\"idle\",\"refused\",\"rate limit resets in 20m\"]" ] \
    || fail "first refusal state wrong: $(cat "$lp"); calls: $(cat "$STUB/pr-calls")"
  keys+=("$(wake)") || fail "wake query 1 failed"
  snap=$(cat "$lp")
  out=$(CONVEYOR_NOW="$((t0 + 599))" la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "cooldown skip 1 failed: $out"
  [ "$(grep -c '^pr merge' "$STUB/pr-calls")" = 1 ] && [ "$(cat "$lp")" = "$snap" ] \
    || fail "retried before first cooldown or mutated LANDPR: $(cat "$lp"); calls: $(cat "$STUB/pr-calls")"
  printf 'rate limit resets in 10m\n' > "$STUB/merge-refuse"
  out=$(CONVEYOR_NOW="$((t0 + 600))" la_eng eval 'cd "$R" && idlemerge' 2>&1) && fail "second refused merge succeeded: $out"
  [ "$(grep -c '^pr merge' "$STUB/pr-calls")" = 2 ] && [ "$(jq -c '[.merge.time, .merge.lastTried, .merge.reason]' "$lp")" = "[\"$ts0\",\"$ts1\",\"rate limit resets in 10m\"]" ] \
    || fail "second refusal did not keep .merge.time or update .merge.lastTried: $(cat "$lp")"
  keys+=("$(wake)") || fail "wake query 2 failed"
  snap=$(cat "$lp")
  out=$(CONVEYOR_NOW="$((t0 + 1199))" la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "cooldown skip 2 failed: $out"
  [ "$(grep -c '^pr merge' "$STUB/pr-calls")" = 2 ] && [ "$(cat "$lp")" = "$snap" ] \
    || fail "retried before second cooldown or mutated LANDPR: $(cat "$lp"); calls: $(cat "$STUB/pr-calls")"
  printf 'checks pending\n' > "$STUB/merge-refuse"
  out=$(CONVEYOR_NOW="$((t0 + 1200))" la_eng eval 'cd "$R" && idlemerge' 2>&1) && fail "third refused merge succeeded: $out"
  [ "$(grep -c '^pr merge' "$STUB/pr-calls")" = 3 ] && [ "$(jq -c '[.merge.time, .merge.lastTried, .merge.reason]' "$lp")" = "[\"$ts0\",\"$ts2\",\"checks pending\"]" ] \
    || fail "third refusal did not keep .merge.time or update .merge.lastTried: $(cat "$lp")"
  keys+=("$(wake)") || fail "wake query 3 failed"
  [ "${keys[0]}" = "prmerge:7:$ts0" ] && [ "${keys[1]}" = "${keys[0]}" ] && [ "${keys[2]}" = "${keys[0]}" ] \
    || fail "Foreman wake keys changed across consecutive refusals: ${keys[*]}"
  # Changing by resets both .merge.time and .merge.lastTried.
  out=$(CONVEYOR_NOW="$((t0 + 1201))" la_eng eval 'cd "$R" && prmerge button' 2>&1) && fail "button refused merge succeeded: $out"
  [ "$(jq -c '[.merge.time, .merge.lastTried, .merge.by]' "$lp")" = "[\"$tsb\",\"$tsb\",\"button\"]" ] \
    || fail "changing by did not reset .merge.time and .merge.lastTried: $(cat "$lp")"
  # (c) Legacy $LANDPR without .merge.lastTried falls back to .merge.time.
  jq --arg t "$ts2" '.merge |= (del(.lastTried) | .by = "idle" | .time = $t)' "$lp" > "$lp.new" && mv -f "$lp.new" "$lp"
  snap=$(cat "$lp")
  out=$(CONVEYOR_NOW="$((t0 + 1799))" la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "legacy cooldown skip failed: $out"
  [ "$(grep -c '^pr merge' "$STUB/pr-calls")" = 4 ] && [ "$(cat "$lp")" = "$snap" ] \
    || fail "legacy record retried before cooldown or mutated LANDPR: $(cat "$lp"); calls: $(cat "$STUB/pr-calls")"
  out=$(CONVEYOR_NOW="$((t0 + 1800))" la_eng eval 'cd "$R" && idlemerge' 2>&1) && fail "legacy post-cooldown refusal succeeded: $out"
  [ "$(grep -c '^pr merge' "$STUB/pr-calls")" = 5 ] && [ "$(jq -c '[.merge.time, .merge.lastTried]' "$lp")" = "[\"$ts2\",\"$ts3\"]" ] \
    || fail "legacy retry did not keep .merge.time and record .merge.lastTried: $(cat "$lp")"
  # (b) After cooldown from .merge.lastTried with refusal cleared, idlemerge merges the same SHA.
  rm -f "$STUB/merge-refuse"
  out=$(CONVEYOR_NOW="$((t0 + 2399))" la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "pre-success cooldown skip failed: $out"
  [ "$(grep -c '^pr merge' "$STUB/pr-calls")" = 5 ] && [ "$(la_prst 7)" = OPEN ] \
    || fail "merged before lastTried cooldown elapsed: $(cat "$STUB/pr-calls")"
  out=$(CONVEYOR_NOW="$((t0 + 2400))" la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "idlemerge after cooldown failed: $out"
  [ "$(la_prst 7)" = MERGED ] && [ "$(jq -c '[.merge.result, .merge.sha, .merge.by, .merged]' "$lp")" = "[\"merged\",\"$sha\",\"idle\",\"$(jq -rn --argjson t "$((t0 + 2400))" '$t | todate')\"]" ] \
    || fail "idlemerge did not merge same SHA after cooldown: $(cat "$lp"); calls: $(cat "$STUB/pr-calls")"
  # Unreadable refusal timestamp and invalid PUSH_RETRY fail loudly instead of silently retrying or suppressing.
  jq --arg s "$sha" '.merged = null | .closed = null | .merge = {time: "not-a-date", by: "idle", sha: $s, result: "refused", reason: "x"}' "$lp" > "$lp.new" && mv -f "$lp.new" "$lp"
  out=$(CONVEYOR_NOW="$((t0 + 3000))" la_eng eval 'cd "$R" && idlemerge' 2>&1); [ $? = 1 ] && [[ $out == *"unreadable merge refusal timestamp"* ]] \
    || fail "unreadable refusal timestamp did not fail loudly: $out"
  out=$(CONVEYOR_NOW="$((t0 + 3000))" la_eng eval 'cd "$R" && PUSH_RETRY=bad idleone' 2>&1); [ $? = 1 ] && [[ $out == *"PUSH_RETRY is missing or invalid"* ]] \
    || fail "invalid PUSH_RETRY did not fail loudly: $out"
}

# Bug caught: idlemerge ignored pending push.ci, wasted pushtests, wrote a LANDPR refusal, polled check-runs on merged/closed/absent LANDPR, or blocked button.
t_prpushci() {
  local sha out
  setup '[]'; la_prstub
  tune '.push.landAs = "pr" | .push.prMerge = "idle" | .push.ci = ["Gate"] | .push.check = true'
  printf '#!/usr/bin/env bash\n[[ " $* " == *" remote get-url -- "* ]] && { echo https://github.com/o/r.git; exit 0; }\nexec %q "$@"\n' "$(type -P git)" > "$STUB/git" && chmod +x "$STUB/git"
  printf '%s\n' '#!/usr/bin/env bash' 'if [[ "$1 $2 $3" == "api -i repos/"*"/check-runs"* ]]; then echo "$3" >> "$STUB/ci-calls"; echo "HTTP/2 200"; echo; jq -cn --arg s "$(cat "$STUB/ci-status" 2>/dev/null || echo in_progress)" --arg c "$(cat "$STUB/ci-conc" 2>/dev/null)" "{total_count:1,check_runs:[{id:1,name:\"Gate\",status:\$s,conclusion:(if \$c==\"\" then null else \$c end),app:{slug:\"ci\",id:1}}]}"; exit 0; fi' 'if [[ "$1 $2 $3" == "api -i repos/"*"/statuses"* ]]; then echo "HTTP/2 200"; echo; echo "[]"; exit 0; fi' 'exec "$STUB/gh.pr" "$@"' > "$STUB/gh.ci" # stub: serve check-runs/statuses for ci_state
  mv "$STUB/gh" "$STUB/gh.pr" && mv "$STUB/gh.ci" "$STUB/gh" && chmod +x "$STUB/gh"
  echo 'echo ran >> "$STUB/ran-tests"' > "$STUB/test-cmd"
  la_land 1; la_eng push c1 1 || fail "push failed"; sha=$(git -C "$R" rev-parse HEAD)
  echo in_progress > "$STUB/ci-status"; : > "$STUB/ci-conc"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "pending idlemerge failed: $out"
  [ "$(la_prst 7)" = OPEN ] && [ ! -e "$STUB/ran-tests" ] && [ "$(jq -r '.merge // "none"' "$ST/landingpr.json")" = none ] || fail "pending idlemerge ran tests, refused, or merged: $out"
  echo completed > "$STUB/ci-status"; echo success > "$STUB/ci-conc"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "green idlemerge failed: $out"
  [ "$(la_prst 7)" = MERGED ] || fail "green idlemerge did not merge: $out"
  # After merge, closed, or absent $LANDPR, idlemerge must not call check-runs on upkeep ticks.
  : > "$STUB/ci-calls"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "merged idlemerge failed: $out"
  [ ! -s "$STUB/ci-calls" ] || fail "idlemerge queried check-runs on merged PR: $(cat "$STUB/ci-calls")"
  jq '.merged = null | .closed = "2026-01-01T00:00:00Z"' "$ST/landingpr.json" > "$ST/landingpr.json.new" && mv -f "$ST/landingpr.json.new" "$ST/landingpr.json"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "closed idlemerge failed: $out"
  [ ! -s "$STUB/ci-calls" ] || fail "idlemerge queried check-runs on closed PR: $(cat "$STUB/ci-calls")"
  rm -f "$ST/landingpr.json"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "absent LANDPR idlemerge failed: $out"
  [ ! -s "$STUB/ci-calls" ] || fail "idlemerge queried check-runs with absent LANDPR: $(cat "$STUB/ci-calls")"
  # Manual prmerge button stays allowed on red CI even under prMerge: idle.
  la_land 2; la_eng push c2 2 || fail "push 2 failed"
  echo completed > "$STUB/ci-status"; echo failure > "$STUB/ci-conc"
  out=$(la_eng eval 'cd "$R" && prmerge button' 2>&1) || fail "manual button merge was blocked by red CI: $out"
  [ "$(la_prst 8)" = MERGED ] || fail "manual button merge did not merge PR 8: $out"
}
