#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: land-branch.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branch.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# A manual landing reviewed stale text from the last pick. Only the branch needs another issue read.
t_branchissuefresh() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'jq ".[0].body = \"old\"" "$STUB/issues.json" > "$ISSUES" &&
    cardissueof c1-7 7 "" "" > "$STUB/picked" && [ ! -e "$STUB/viewed" ] &&
    cardissueof c2-7 7 c1-7 "" > "$STUB/branch"'
  [ "$RC" = 0 ] && jq -e '.body == "old"' "$STUB/picked" >/dev/null &&
    jq -e '.body == "body of 7"' "$STUB/branch" >/dev/null && [ "$(cat "$STUB/viewed")" = 7 ] \
    || fail "expected the saved issue for the pick and one fresh read for the branch: $(cat "$T/$CASE/run.out" "$STUB/picked" "$STUB/branch")"
}

# A path in a branch commit message cannot require a mockup for issue 0.
t_mockupbranch() {
  branchsetup
  lane design note change "copy to reports/ui.html" || fail "cannot make branch"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'block() { echo "$4"; exit 1; }
    resumeplan() { [[ $issue == *reports/ui.html* ]] && echo "reached resume"; exit; }
    c=c1-0 n=0 wt=$T/$CASE/nowt br=design tip=design vrule=on rv="" sf="" ib="" inh="" mline="" go=end
    cardopen'
  [ "$RC" = 0 ] && grep -qx "reached resume" "$T/$CASE/run.out" \
    || fail "branch with a mockup path did not reach resume: $(cat "$T/$CASE/run.out")"
}

# Bugs: a branch landed by land-branch runs a build session, skips the review, the visible-change check or the
# changed tests, or lands on a NO-GO without its fix session; its lines are not a card's (no card id, no branch on the
# picked line, the wrong issue); the branch itself is moved; a refusal (no branch, no change, a conflict with main, an
# issue whose card is open) leaves a card behind; a card of no issue posts on issue 0.
# One case for each part (t_branch, t_branchfix, t_branchtests, t_branchvisible, t_branchrefused, t_branchnolink), so
# they run side by side, each on a main of its own (branchsetup). count is of the part's own sessions, reviews and
# test runs. t_branchfix and t_branchrefused are in branchfix.test.sh, t_branchtests in branchtests.test.sh and
# t_branchvisible in branchvisible.test.sh, using this file's branchsetup (helpers/branch.sh, which each sources): the
# six cost about 17 CPU s together, over a file's CPU budget (test.fileBudget).
t_branch() {
  branchsetup; linkset '{"a.txt": ["a.test.sh"], "b.txt": ["a.test.sh"]}'; init=$(git -C "$R" rev-parse HEAD) # b.txt's change runs the stub test file
  # A good change on a branch that names no issue: one review, the changed tests, landed. No build session.
  # These reviews run stub CLIs. A real private mount hides the trace from the reviewer.
  G=$STUB sandboxstubs
  lane fast-lane b.txt bee; tip=$(git -C "$R" rev-parse fast-lane); echo "$GO" > "$STUB/review.1"
  out=$(loop land-branch fast-lane) || fail "a good branch did not land: $out"
  c=$(newest); count "0 1 1"
  [ "$(steps "$c")" = "picked worktree deps brief start review start test start landed relnotes " ] || fail "steps of a good branch: $(steps "$c")"
  [ "$(st 'select(.step == "picked") | [.issue, .branch, .title] | join("|")')" = "0|fast-lane|fix(tooling): fast-lane change" ] || fail "picked line: $(st 'select(.step == "picked")')"
  [ "$(st 'select(.step == "landed") | .sha')" = "$(git -C "$R" rev-parse main)" ] && [ "$(cat "$R/b.txt")" = bee ] && [ -z "$(git -C "$R" status --porcelain)" ] \
    && [ "$(git -C "$R" rev-parse main~1)" = "$init" ] || fail "main is not its old head plus one commit holding the branch's change"
  [ "$(git -C "$R" log -1 --format=%B main)" = "fix(tooling): fast-lane change"$'\n\n'"Conveyor card $c, branch fast-lane" ] || fail "commit message: $(git -C "$R" log -1 --format=%B main)"
  [ "$(git -C "$R" rev-parse fast-lane)" = "$tip" ] && grep -q "card $c, branch fast-lane: landed" <<<"$out" && [ -z "$(ls "$T/$CASE/cards")" ] || fail "the branch moved, the landing was not reported, or the worktree or its files are left: $out $(ls "$T/$CASE/cards")"
  recok "$ST/cards.jsonl" "a land-branch card (its picked line with branch)"
  [ "$(loop cards | jq -c '[.landed, (.cards | map("\(.issue) \(.step) \(.reviews)"))]')" = '[1,["0 landed 1"]]' ] || fail "dashboard row of a branch card: $(loop cards)"
  # A branch card that has its brief line is in review 1, not in a build.
  jq -c 'select(.step | IN("picked", "worktree", "brief")) | .card = "c1-0"' "$ST/cards.jsonl" > "$STUB/open" && cat "$STUB/open" >> "$ST/cards.jsonl"
  [ "$(loop cards | jq -c '.cards | map(select(.card == "c1-0") | [.step, .stage])')" = '[["review",2]]' ] || fail "a branch card after its brief is not shown in review 1: $(loop cards)"
  grep -v '"c1-0"' "$ST/cards.jsonl" > "$STUB/open"; cat "$STUB/open" > "$ST/cards.jsonl"
  # Landed already: the same branch holds no change against main now, and no card is made for it.
  out=$(loop land-branch fast-lane) && grep -q 'nothing to land' <<<"$out" && [ "$(newest)" = "$c" ] || fail "a branch main already holds made a card or failed: $out"
}
# #3110. Bug it catches: `lane fast land` called with the main checkout named through a symlink (a home folder's
# repos link) gave the reviewer a last-message path (-o) with that symlink in it, which codex 0.173 refuses ("Not a
# directory"), so the card blocked at review 1 before any work. An ordinary card's review (t_branch) still passes.
t_lanelandlink() {
  local v out c
  branchsetup; v=$T/$CASE/via; ln -s . "$v"
  G=$STUB sandboxstubs
  # stub: codex refuses an -o path with a symlink in it, as codex 0.173 does
  printf '%s\n' '[ "$(cd "${out%/*}" && pwd -P)/${out##*/}" = "$out" ] || { echo "Error: Failed to open last message file \"$out\": Not a directory (os error 20)" >&2; exit 1; }' > "$STUB/review-cmd"
  lv() { (cd "$v/main" && CONVEYOR_MAIN=$v/main CONVEYOR_CARDS=$v/cards bash "$SRC/conveyor.sh" lane fast "$@"); }
  out=$(lv create 2>&1) || fail "lane fast create failed: $out"
  echo bee > "$v/main-fast-lane/b.txt" && git -C "$v/main-fast-lane" add b.txt && git -C "$v/main-fast-lane" commit -qm 'fix(tooling): lane change' \
    || fail "the lane's change could not be committed"
  echo "$GO" > "$STUB/review.1"
  out=$(lv land 2>&1) || fail "lane fast land through a symlinked main did not land: $out $(cat "$T/$CASE/cards"/*.err 2>/dev/null)"
  c=$(newest); [[ $(steps "$c") == *" review "*" landed relnotes " ]] && grep -q "card $c, branch fast-lane: landed" <<<"$out" && [ "$(cat "$R/b.txt")" = bee ] \
    || fail "the lane card was not reviewed and landed, or main lacks the change: $(steps "$c") $out"
}
# #3110, the judge of that review step. Bug it catches: judgecodex() gave codex its answer file (-o) by the worktree's
# path through the symlink, which codex refuses as it refuses the review's.
t_lanejudgelink() {
  local w
  branchsetup; ln -s . "$T/$CASE/via"; w=$T/$CASE/via/cards/c7-7
  # stub: codex refuses an -o path with a symlink in it, as codex 0.173 does
  printf '%s\n' '[ "$(cd "${out%/*}" && pwd -P)/${out##*/}" = "$out" ] || { echo "Error: Failed to open last message file \"$out\": Not a directory (os error 20)" >&2; exit 1; }' > "$STUB/review-cmd"
  echo '{"ok":1}' > "$STUB/review.1"
  fx_in "w=$w && git -C \"\$MAIN\" worktree add -q --detach \"\$w\" && CALLSEAT='{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}' judgecall \"\$w\" instructions findings"
  # The call succeeds and its answer reaches <worktree>.judge, the file judgecall reads (not only a path codex took).
  [ "$RC" = 0 ] && [ "$(cat "$w.judge" 2>/dev/null)" = '{"ok":1}' ] && [ "$(wc -l < "$STUB/reviews")" = 1 ] && ! grep -qs 'Not a directory' "$w.judge.err" \
    || fail "judgecall on a worktree named through a symlink failed (exit $RC) or gave codex an answer file it refuses or judgecall does not read: $(cat "$w.judge.err" 2>&1) $(cat "$T/$CASE/run.out" 2>&1)"
}
t_branchnolink() {
  branchsetup
  # Bug: a branch merged into the card's worktree, then the dependencies could not be linked
  # (here a folder the branch tracks is where the link goes), and the block threw the staged change away. It is
  # kept as a patch.
  P=$R/.conveyor/project.json; jq '.linkFromMain += ["sub/node_modules"]' "$P" > "$P.new" && mv "$P.new" "$P"
  lane nolink g.txt gee; mkdir -p "$T/$CASE/lane-nolink/sub/node_modules/node_modules" "$R/sub/node_modules"
  echo '{}' > "$T/$CASE/lane-nolink/sub/package.json"; echo x > "$T/$CASE/lane-nolink/sub/node_modules/node_modules/x"
  git -C "$T/$CASE/lane-nolink" add -f sub; git -C "$T/$CASE/lane-nolink" commit -qm 'fix(tooling): nolink, its package'
  out=$(loop land-branch nolink 2>&1) && fail "a branch card whose dependencies could not be linked exited zero: $out"
  c=$(newest); k=$(st "select(.card == \"$c\" and .step == \"blocked\") | \"\\(\$ENV.ST)/\\(.kept)\"")
  grep -q "^worktree: the engine could not link the dependencies of the main checkout" <<<"$(st "select(.card == \"$c\" and .step == \"blocked\") | .reason")" \
    && [ "$(steps "$c")" = "picked worktree blocked " ] && [ "$(git -C "$R" apply --numstat "$k/$c.patch" 2>&1 | cut -f3 | tr '\n' ' ')" = "g.txt sub/node_modules/node_modules/x sub/package.json " ] && [ "$(cat "$k/$c.base" 2>&1)" = "$(git -C "$R" rev-parse main)" ] \
    || fail "a branch card whose dependencies could not be linked did not keep its merged change as a patch: $(st "select(.card == \"$c\")") $(ls "$k" 2>&1)"
  [ -z "$(ls "$T/$CASE/cards")" ] || fail "that blocked card left files beside its worktree: $(ls "$T/$CASE/cards")"
  rm -rf "$R/sub"; loop check || fail "the record check fails after the card whose dependencies could not be linked"
}

# Bug (#1457): a land-branch card started its processes with no card's mark (CONVEYOR_CARDRUN), which only a card of
# the loop had (cardrun()). So a review it started, left running once the card's shell was gone, was no process of the
# card's to retry or shut (leftin(), lib/stuck.sh), and they took its worktree from under it. A process the card starts
# (card() a stand-in that runs one) carries the card's id.
t_branchmark() {
  local c
  branchsetup; lane seven s.txt ess
  fx_in 'card() { printenv CONVEYOR_CARDRUN > "$STUB/mark"; }; landbranch seven'
  c=$(newest)
  [ -n "$c" ] && [ "$(cat "$STUB/mark" 2>/dev/null)" = "$c" ] \
    || fail "land-branch seven: a process its card ${c:-(none picked)} started carried the mark '$(cat "$STUB/mark" 2>/dev/null)', not the card's id: $(cat "$T/$CASE/run.out")"
}

# Bug (review follow-up of #1727): branchissue() gave a branch card's stand-in issue no labels, so with the pack's area
# map its review area had none, not even the map's other. Its area is that of the first file the card lands, the tip
# squash-merged into main, else other: not that of a file of the branch main took since (review E1: docs/a.md, landed by
# another branch, gave area:docs to a card that lands lib/x.sh alone), nor of a file its commit message names (tcput()
# gives an entry with no area label that one). A card given back by `retry` with a kept patch (branchback()) or given
# the owner's yes before it (cardyeson(), lib/testcardact.sh) joins with the area of that patch, which the next card
# lands, not of the tip.
t_branchareas() {
  local tip
  branchsetup; tune '.labels.areaPaths = {"paths": {"lib/": "area:engine", "docs/": "area:docs"}, "other": "area:plugin"}'
  # main takes mapped's first commit as a squash commit, as land-branch lands one: a fast-forward made it an ancestor of
  # mapped, so a lookup from the merge base (git diff main...mapped) also left docs/a.md out (a self-heals finding).
  lane mapped docs/a.md ay 'docs: mapped first'; git -C "$R" merge -q --squash mapped >/dev/null && git -C "$R" commit -qm 'docs: mapped first, squashed' \
    || fail "main could not take the first commit of mapped"
  mkdir -p "$T/$CASE/lane-mapped/lib" && echo ex > "$T/$CASE/lane-mapped/lib/x.sh" && git -C "$T/$CASE/lane-mapped" add lib/x.sh \
    && git -C "$T/$CASE/lane-mapped" commit -qm 'fix(tooling): mapped, see docs/a.md' || fail "mapped's second commit"
  lane plain p.txt pee; lane kept docs/b.md bee; tip=$(git -C "$R" rev-parse mapped)
  # Each card's lines: picked of branch mapped, then blocked for the yes with the kept patch kp/<card>.patch (docs/b.md).
  fx_in 'mkdir -p "$ST/kp" && git diff main kept > "$ST/kp/c1-0.patch" && cp "$ST/kp/c1-0.patch" "$ST/kp/c2-0.patch" || exit 3
    lns() { line "$1" 0 picked ok "{\"branch\":\"mapped\",\"title\":\"mapped\",\"tip\":\"'"$tip"'\"}"; line "$1" 0 blocked fail "$(jq -cn --arg r "${YES}x" "{reason: \$r, kept: \"kp\"}")"; }
    lb() { jq -c --arg c "$1" ".cards[] | select(.card == \$c) | .labels" "$TACARDS"; }
    branchissue mapped '"$tip"' | jq -c "[.labels[].name]"; branchissue plain "$(git rev-parse plain)" | jq -c "[.labels[].name]"
    branchback c1-0 "$(lns c1-0)" && lb c1-0
    . "$SRC/lib/testcardact.sh"; while read -r l; do append "$l"; done < <(lns c2-0); cardyeson c2-0 "Visible change approved: x" >/dev/null && lb c2-0'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["area:engine"]'$'\n''["area:plugin"]'$'\n''["area:docs"]'$'\n''["area:docs"]' ] \
    || fail "with the map {lib/: area:engine, docs/: area:docs, other: area:plugin}: branchissue of mapped (docs/a.md, which main took, then lib/x.sh) and of plain (p.txt), then branchback c1-0 and cardyeson c2-0 of mapped with the kept patch of docs/b.md, gave the labels (want [\"area:engine\"], [\"area:plugin\"], [\"area:docs\"], [\"area:docs\"]; exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: branchkepttip(), the tip whose commit messages stand in for the issue when the next card lands a
# card's kept patch, gave a name that is no commit to branchissue() (git log failed, so retry failed), or the branch's
# tip now. Review E1 and E2 of #1853's follow-up: a picked line with no tip (one from before lines named it) or with a
# tip git has not gave the branch's tip now, or a tip from the branch's reflog, and an amend before or after the pick
# can have stripped either of a `Depends on:` line the kept patch needs. It gives the picked line's tip (NEW, the
# amended tip now, is never given). Refused (nothing, exit 1, a line that names it): no tip, a tip that is no commit
# id and one git has not. A second bug: with the branch gone (tip now "", renamed or deleted), no tip and a tip git has
# not gave "" with exit 0, so branchjoin() wrote a body with no `Depends on:` line at all. Both are refused too, with
# a line that says the branch is gone and names shutting the card or putting the branch back; a tip git still has is
# given as with the branch there.
t_branchkepttip() {
  local tip new
  branchsetup; lane one o.txt oh; tip=$(git -C "$R" rev-parse one)
  git -C "$T/$CASE/lane-one" commit -q --amend -m 'fix(tooling): one, amended' && new=$(git -C "$R" rev-parse one) \
    && [ "$new" != "$tip" ] || fail "branch one could not be amended"
  fx_in 'lp() { line c1-0 0 picked ok "$1"; }
    for p in "{\"branch\":\"one\",\"tip\":\"'"$tip"'\"}|'"$new"'" "{\"branch\":\"one\"}|'"$new"'" "{\"branch\":\"one\",\"tip\":\"one\"}|'"$new"'" "{\"branch\":\"one\",\"tip\":\"'"${tip//?/0}"'\"}|'"$new"'" \
      "{\"branch\":\"one\"}|" "{\"branch\":\"one\",\"tip\":\"'"${tip//?/0}"'\"}|" "{\"branch\":\"one\",\"tip\":\"'"$tip"'\"}|"; do
      t=$(branchkepttip c1-0 "$(lp "${p%|*}")" "${p##*|}" 2>> "$ST/kt.err"); echo "[$t] $?"; done; cat "$ST/kt.err"'
  local want="[$tip] 0"$'\n''[] 1'$'\n''[] 1'$'\n''[] 1'$'\n''[] 1'$'\n''[] 1'$'\n'"[$tip] 0"
  [ "$RC" = 0 ] && [ "$(head -n 7 "$T/$CASE/run.out")" = "$want" ] \
    && grep -qF "card c1-0 was picked before its picked line named the tip of its branch" <<<"$(sed -n 8p "$T/$CASE/run.out")" \
    && [ "$(sed -n 9p "$T/$CASE/run.out")" = "conveyor: the picked line of card c1-0 names tip one, which is no commit id; nothing changed" ] \
    && grep -qF "names tip ${tip//?/0}, which git no longer has" <<<"$(sed -n 10p "$T/$CASE/run.out")" \
    && grep -qF "its branch is gone: put the branch back" <<<"$(sed -n 11p "$T/$CASE/run.out" | grep -F "card c1-0 was picked before its picked line named the tip of its branch")" \
    && grep -qF "its branch is gone: put the branch back" <<<"$(sed -n 12p "$T/$CASE/run.out" | grep -F "names tip ${tip//?/0}, which git no longer has")" \
    && [ "$(wc -l < "$T/$CASE/run.out")" = 12 ] \
    || fail "branchkepttip c1-0 <tip now> of picked lines (tip now NEW=$new, branch one amended from $tip): tip $tip, no tip, tip 'one', tip ${tip//?/0}, then with the branch gone no tip, tip ${tip//?/0} and tip $tip, gave (want $(tr '\n' ' ' <<<"$want")then the five refusals naming no tip, tip one, tip ${tip//?/0}, then no tip and tip ${tip//?/0} with the branch gone; exit $RC): $(cat "$T/$CASE/run.out")"
}

# Review E1, and E2 of #1853's follow-up. Bug it catches: a land-branch card picked before picked lines named their
# tip, whose kept patch was made from a commit that says `Depends on: #7`, was given back by `retry` (branchback()) or
# the Board's Approve (cardyeson()) with a body of the branch's tip now (or of a reflog tip), and the branch amended
# since no longer says it: testpick() could pick the patch while #7 was open. Both now refuse the card, name
# `retry <card> --fresh`, and add no entry. Review E3 of the follow-up, a second bug: that refusal also failed the
# Board's Decline with a reason (cardyes, then shut), so the card stayed open. A decline (c3-0) now joins with the
# branch's tip now and moves the kept patch under kept-dropped; a later `retry` of it (branchback(), if the shut fails
# and the owner approves after all) makes the patch from that tip, with that tip's body and the declined line kept.
t_brancholdtip() {
  branchsetup; lane dep d.txt dee 'fix(tooling): dep'$'\n\n''Depends on: #7'
  git -C "$T/$CASE/lane-dep" commit -q --amend -m 'fix(tooling): dep, amended' || fail "branch dep could not be amended"
  fx_in 'mkdir -p "$ST/kp" "$TESTACTS" && git diff main dep > "$ST/kp/c1-0.patch" && for c in c2-0 c3-0; do cp "$ST/kp/c1-0.patch" "$ST/kp/$c.patch"; done && echo "{\"cards\":[]}" > "$TACARDS" || exit 3
    lns() { line "$1" 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\"}"; line "$1" 0 blocked fail "$(jq -cn --arg r "${YES}x" "{reason: \$r, kept: \"kp\"}")"; }
    bd() { jq -r ".cards[] | select(.card == \"c3-0\") | .body | [test(\"dep, amended\"), test(\"\\n\\nVisible change declined: y\\n\")] | map(tostring) | join(\" \")" "$TACARDS"; }
    branchback c1-0 "$(lns c1-0)" 2>&1; echo "back $?"
    . "$SRC/lib/testcardact.sh"; while read -r l; do append "$l"; done < <(lns c2-0); cardyeson c2-0 "Visible change approved: x" 2>&1; echo "yes $?"
    jq -c "[.cards[].card]" "$TACARDS"
    while read -r l; do append "$l"; done < <(lns c3-0); cardyeson c3-0 "Visible change declined: y" >/dev/null 2>&1; echo "decline $? $(bd) $(ls "$ST"/kept-dropped/*-c3-0/c3-0.patch "$ST/kp" 2>/dev/null | grep -c c3-0)"
    branchback c3-0 "$(lns c3-0)" 2>&1; echo "retried $? $(bd) $([ -s "$ST/kept/c3-0/c3-0.patch" ] && echo patch)"'
  local o; o=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'back 1' <<<"$o" && grep -qx 'yes 1' <<<"$o" && grep -qx '\[\]' <<<"$o" \
    && [ "$(grep -c "was picked before its picked line named the tip of its branch.*retry c[12]-0 --fresh. lands the branch's tip now" <<<"$o")" = 2 ] \
    && [ "$(tail -n 2 <<<"$o")" = 'decline 0 true true 1'$'\n''retried 0 true true patch' ] \
    || fail "branchback c1-0 and cardyeson c2-0 (approve) and c3-0 (decline) of picked lines with no tip and a kept patch, branch dep amended since to drop Depends on: #7, then branchback c3-0, gave (want back 1 and yes 1 refused with a line naming retry --fresh, no entry [], then decline 0 true true 1: an entry of the amended tip with the declined line, its kept patch only under kept-dropped, then retried 0 true true patch; exit $RC): $o"
}

# Bug it catches: a land-branch card whose kept patch was made from a commit that says `Depends on: #7`, picked before
# picked lines named their tip (c1-0, c2-0) or at a tip git no longer has (c3-0), its branch renamed since, was given
# back by plain `retry` (branchback()) or the Board's Approve (cardyeson()) with an entry whose body names the branch
# alone, no `Depends on: #7`: testpick() could pick the patch while #7 was open. Each is now refused, names shutting the
# card or putting its branch back, adds no entry, and keeps its patch where it was.
t_branchgonetip() {
  branchsetup; lane dep d.txt dee 'fix(tooling): dep'$'\n\n''Depends on: #7'
  fx_in 'mkdir -p "$ST/kp" "$TESTACTS" && git diff main dep > "$ST/kp/c1-0.patch" && for c in c2-0 c3-0; do cp "$ST/kp/c1-0.patch" "$ST/kp/$c.patch"; done \
      && echo "{\"cards\":[]}" > "$TACARDS" && git branch -m dep moved || exit 3
    lns() { line "$1" 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\"${2:-}}"; line "$1" 0 blocked fail "$(jq -cn --arg r "${YES}x" "{reason: \$r, kept: \"kp\"}")"; }
    branchback c1-0 "$(lns c1-0)" 2>&1; echo "back $?"
    . "$SRC/lib/testcardact.sh"; while read -r l; do append "$l"; done < <(lns c2-0); cardyeson c2-0 "Visible change approved: x" 2>&1; echo "yes $?"
    branchback c3-0 "$(lns c3-0 ",\"tip\":\"'"$(printf '0%.0s' {1..40})"'\"")" 2>&1; echo "gone $?"
    jq -c "[.cards[].card]" "$TACARDS"; ls "$ST/kp"'
  local o; o=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'back 1' <<<"$o" && grep -qx 'yes 1' <<<"$o" && grep -qx 'gone 1' <<<"$o" && grep -qx '\[\]' <<<"$o" \
    && [ "$(grep -c "cannot be read; nothing changed. its branch is gone: put the branch back, then .retry c[123]-0 --fresh. lands its tip, or shut the card$" <<<"$o")" = 3 ] \
    && [ "$(tail -n 3 <<<"$o" | tr '\n' ' ')" = 'c1-0.patch c2-0.patch c3-0.patch ' ] \
    || fail "branchback c1-0 (no tip), cardyeson c2-0 approve (no tip) and branchback c3-0 (a tip git has not), each with a kept patch of a commit saying Depends on: #7, branch dep renamed to moved, gave (want back 1, yes 1 and gone 1, each refused naming shut and putting the branch back, no entry [], the three patches still in kp; exit $RC): $o"
}

# Bug it catches: an entry "Branch: dep" that the old engine's Approve (cardyes) made before the upgrade, its body of
# the branch's tip then (renamed: no commit messages, no `Depends on: #7`), was kept as it was by plain `retry`
# (branchback() returned when the card had an entry and its kept patch was there), so testpick() could pick the kept
# patch, of a commit that says `Depends on: #7`, while #7 was open. Now a picked line with no tip (c1-0) is refused, as
# with no entry, and its entry and patch stay; one with a tip git has (c2-0, given back already) gets that tip's body,
# its yes line kept. A split part's entry (c3-0, its body the part's own) stays as it is.
t_brancholdentry() {
  local tip
  branchsetup; lane dep d.txt dee 'fix(tooling): dep'$'\n\n''Depends on: #7'; tip=$(git -C "$R" rev-parse dep)
  fx_in 'mkdir -p "$ST/kp" "$TESTACTS" && git diff main dep > "$ST/kp/c1-0.patch" && for c in c2-0 c3-0; do cp "$ST/kp/c1-0.patch" "$ST/kp/$c.patch"; done && git branch -m dep moved || exit 3
    jq -n "{cards: [{id: \"e1\", card: \"c1-0\", label: \"Branch: dep\", body: \"old\n\nVisible change approved: x\n\"}, {id: \"e2\", card: \"c2-0\", label: \"Branch: dep\", body: \"old\n\nVisible change approved: x\n\"},
      {id: \"e3\", card: \"c3-0\", label: \"Split part of #7\", body: \"part\"}]}" > "$TACARDS" || exit 3
    lns() { line "$1" 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\"${2:-}}"; line "$1" 0 blocked fail "$(jq -cn --arg r "${YES}x" "{reason: \$r, kept: \"kp\"}")"; }
    bd() { jq -r --arg c "$1" ".cards[] | select(.card == \$c) | .body | if startswith(\"old\") then \"old\" else [test(\"\\nDepends on: #7\\n\\nVisible change approved: x\\n$\"), test(\"part\")] | map(tostring) | join(\" \") end" "$TACARDS"; }
    branchback c1-0 "$(lns c1-0)" 2>&1; echo "notip $? $(bd c1-0)"
    branchback c2-0 "$(lns c2-0 ",\"tip\":\"'"$tip"'\"")" "" 1 2>&1; echo "tip $? $(bd c2-0)"
    branchback c3-0 "$(lns c3-0)" 2>&1; echo "part $? $(bd c3-0)"; ls "$ST/kp"'
  local o; o=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'notip 1 old' <<<"$o" && grep -qx 'tip 0 true false' <<<"$o" && grep -qx 'part 0 false true' <<<"$o" \
    && [ "$(grep -c "card c1-0 was picked before its picked line named the tip of its branch.*its branch is gone: put the branch back" <<<"$o")" = 1 ] \
    && [ "$(tail -n 3 <<<"$o" | tr '\n' ' ')" = 'c1-0.patch c2-0.patch c3-0.patch ' ] \
    || fail "branch dep (its commit says Depends on: #7) renamed to moved; entries Branch: dep of c1-0 and c2-0 with the old body 'old' and a yes, and a split part of c3-0, each with a kept patch; branchback c1-0 (no tip), c2-0 (tip $tip, given back already) and c3-0 (no tip) gave (want notip 1 old with the no-tip line, tip 0 true false: the tip's body with Depends on: #7 and the yes, part 0 false true, the three patches still in kp; exit $RC): $o"
}

# Bug it catches: on the same upgraded state, the Board's Approve (cardyes, run before `retry`) of a card whose entry
# "Branch: dep" the old engine made skipped the kept-tip check that a card with no entry gets (cardyeson(),
# lib/testcardact.sh): with a picked line of no tip (c1-0) it saved the yes and succeeded, and the yes stayed on the
# entry through a later `retry --fresh` of another tip. Now it is refused, as with no entry, and the body is unchanged;
# so is one whose picked line names a tip git no longer has (c5-0, stale). A decline (c2-0) is still saved, as the
# Board shuts the card after it; a tip git has (c3-0), a split part's entry (c4-0, its body the part's own) and an entry
# with no kept patch (c6-0: no file; c7-0: an empty one; `retry` makes the patch from the branch's tip then) take the
# yes as before.
t_brancholdentryyes() {
  local tip
  branchsetup; lane dep d.txt dee 'fix(tooling): dep'$'\n\n''Depends on: #7'; tip=$(git -C "$R" rev-parse dep)
  fx_in 'mkdir -p "$ST/kp" "$TESTACTS" && git diff main dep > "$ST/kp/c1-0.patch" && for c in c2-0 c3-0 c4-0 c5-0; do cp "$ST/kp/c1-0.patch" "$ST/kp/$c.patch"; done && : > "$ST/kp/c7-0.patch" || exit 3
    jq -n "{cards: ([\"c1-0\", \"c2-0\", \"c3-0\", \"c5-0\", \"c6-0\", \"c7-0\"] | map({id: (\"e\" + .), card: ., label: \"Branch: dep\", body: \"old\n\nVisible change approved: x\n\"})) + [{id: \"e4\", card: \"c4-0\", label: \"Split part of #7\", body: \"part\"}]}" > "$TACARDS" && was=$(jq -c .cards "$TACARDS") || exit 3
    lns() { line "$1" 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\"${2:-}}"; line "$1" 0 blocked fail "$(jq -cn --arg r "${YES}x" "{reason: \$r, kept: \"kp\"}")"; }
    yn() { jq -r --arg c "$1" ".cards[] | select(.card == \$c) | .body | [scan(\"Visible change (?:approved|declined): \")] | length" "$TACARDS"; }
    # A refused card: its whole entry as the fixture wrote it before the approvals ($was: id, label and body), or the entry it has now.
    same() { jq -r --arg c "$1" --argjson was "$was" "[.cards[] | select(.card == \$c)] | if . == [\$was[] | select(.card == \$c)] then \"same\" else \"changed \(tojson)\" end" "$TACARDS"; }
    . "$SRC/lib/testcardact.sh"
    while read -r l; do append "$l"; done < <(lns c1-0; lns c2-0; lns c3-0 ",\"tip\":\"'"$tip"'\""; lns c4-0; lns c5-0 ",\"tip\":\"'"${tip//?/0}"'\""; lns c6-0; lns c7-0)
    cardyeson c1-0 "Visible change approved: x" 2>&1; echo "notip $? $(same c1-0)"
    cardyeson c2-0 "Visible change declined: y" >/dev/null 2>&1; echo "decline $? $(yn c2-0)"
    cardyeson c3-0 "Visible change approved: x" >/dev/null 2>&1; echo "tip $? $(yn c3-0)"
    cardyeson c4-0 "Visible change approved: x" >/dev/null 2>&1; echo "part $? $(yn c4-0)"
    cardyeson c5-0 "Visible change approved: x" 2>&1; echo "stale $? $(same c5-0)"
    cardyeson c6-0 "Visible change approved: x" >/dev/null 2>&1; echo "nopatch $? $(yn c6-0)"
    cardyeson c7-0 "Visible change approved: x" >/dev/null 2>&1; echo "emptypatch $? $(yn c7-0)"; ls "$ST/kp"'
  local o; o=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'notip 1 same' <<<"$o" && grep -qx 'decline 0 2' <<<"$o" && grep -qx 'tip 0 2' <<<"$o" && grep -qx 'part 0 1' <<<"$o" \
    && grep -qx 'stale 1 same' <<<"$o" && grep -qx 'nopatch 0 2' <<<"$o" && grep -qx 'emptypatch 0 2' <<<"$o" \
    && [ "$(grep -c "card c1-0 was picked before its picked line named the tip of its branch.*retry c1-0 --fresh. lands the branch's tip now" <<<"$o")" = 1 ] \
    && [ "$(grep -c "picked line of card c5-0 names tip ${tip//?/0}, which git no longer has.*retry c5-0 --fresh. lands the branch's tip now" <<<"$o")" = 1 ] \
    && [ "$(tail -n 6 <<<"$o" | tr '\n' ' ')" = 'c1-0.patch c2-0.patch c3-0.patch c4-0.patch c5-0.patch c7-0.patch ' ] \
    || fail "entries Branch: dep of c1-0, c2-0, c3-0, c5-0, c6-0 and c7-0 with the old body and one yes, a split part of c4-0, kept patches for c1-0 to c5-0, none for c6-0 and an empty one for c7-0; cardyeson c1-0 approve (picked line with no tip), c2-0 decline (no tip), c3-0 approve (tip $tip), c4-0 approve (no tip), c5-0 approve (tip ${tip//?/0}, which git has not), c6-0 and c7-0 approve (no tip) gave (want notip 1 same and stale 1 same: refused naming retry --fresh, each entry as the fixture wrote it, body 'old' and its one yes; decline 0 2; tip 0 2; part 0 1; nopatch 0 2; emptypatch 0 2; the patches still in kp; exit $RC): $o"
}

# Review F1 of #1853 and E1 of its follow-up. Bugs it catches: a branch whose first commit's subject (and so its
# messages) is over 128 KiB, the last line `Depends on: #7`, gave the subject or the body to jq as one argument, which
# Linux refuses: `retry --fresh` of a card with an entry (c2-0) had moved its kept work away and made the new patch but
# left the old body (or, the new patch taken out again, no patch at all), and a card with none (c1-0: branchjoin(),
# tcput()) could not join. Both bodies now end with that line, and the title is the subject's first 200 characters.
# When the body cannot be written (c3-0: branchrebody() fails) the new patch goes and the kept work --fresh moved
# comes back; when it cannot be read (c4-0: branchissue() fails) nothing moves. Each keeps its old body and old patch.
t_branchbigbody() {
  local m=$T/$CASE/msg
  branchsetup; lane dep d.txt dee
  { echo 'fix(tooling): dep, long'; head -c 140000 /dev/zero | tr '\0' x | fold -w 100; printf '\n\nDepends on: #7\n'; } > "$m"
  git -C "$T/$CASE/lane-dep" commit -q --amend -F "$m" || fail "branch dep's first commit could not be amended to its long message"
  fx_in 'mkdir -p "$TESTACTS" && jq -n "{cards: [\"c2-0\", \"c3-0\", \"c4-0\"] | map({id: \"e\" + ., card: ., label: \"Branch: dep\", body: \"old\"})}" > "$TACARDS" || exit 3
    for c in c2-0 c3-0 c4-0; do mkdir -p "$ST/kept/$c" && echo oldpatch > "$ST/kept/$c/$c.patch" || exit 3; done
    lns() { line "$1" 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\"}"; line "$1" 0 blocked fail "{\"reason\": \"x\", \"kept\": \"kept/$1\"}"; }
    bd() { jq -r --arg c "$1" ".cards[] | select(.card == \$c) | .body | if . == \"old\" then \"old\" else test(\"\\nDepends on: #7$\") end" "$TACARDS"; }
    pt() { if [ "$(cat "$ST/kept/$1/$1.patch" 2>/dev/null)" = oldpatch ]; then echo oldpatch; elif [ -s "$ST/kept/$1/$1.patch" ]; then echo newpatch; else echo nopatch; fi; }
    echo "title $(branchissue dep "$(git rev-parse dep)" | jq ".title | length")"
    branchback c1-0 "$(lns c1-0)"; echo "join $? $(bd c1-0)"
    branchback c2-0 "$(lns c2-0)" "$ST/drop2"; echo "fresh $? $(bd c2-0) $(pt c2-0)"
    ( branchrebody() { return 1; }; branchback c3-0 "$(lns c3-0)" "$ST/drop3" 2>/dev/null; echo "unwritten $? $(bd c3-0) $(pt c3-0) $(ls "$ST/drop3" 2>/dev/null | wc -l)" )
    ( branchissue() { return 1; }; branchback c4-0 "$(lns c4-0)" "$ST/drop4" 2>/dev/null; echo "unread $? $(bd c4-0) $(pt c4-0) $(ls "$ST/drop4" 2>/dev/null | wc -l)" )'
  local want='title 200'$'\n''join 0 true'$'\n''fresh 0 true newpatch'$'\n''unwritten 1 old oldpatch 0'$'\n''unread 1 old oldpatch 0'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "with branch dep's first subject over 128 KiB and its messages ending in Depends on: #7: the title's length, branchback c1-0 (no entry), branchback c2-0 --fresh (its entry Branch: dep, old kept patch), the same for c3-0 with branchrebody() failing and c4-0 with branchissue() failing gave (want $(tr '\n' ',' <<<"$want"); exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: `retry <card id> --fresh` of a card whose entry was made already (a retry before, or cardyes()) from a
# kept patch of README.md dropped that patch for the tip's, of lib/lane.sh only, but its entry kept area:docs, so the
# next card was filed and reviewed in the wrong area. The entry now carries the tip's area, area:engine.
t_branchfreshlabel() {
  branchsetup; lane dep lib/lane.sh x
  tune '.labels.areaPaths = {paths: {"README.md": "area:docs", "lib/": "area:engine"}, other: "area:plugin"}'
  fx_in 'mkdir -p "$TESTACTS" "$ST/kept/c1-0" && echo "{\"cards\": [{\"id\": \"e1\", \"card\": \"c1-0\", \"label\": \"Branch: dep\", \"body\": \"old\", \"labels\": [\"area:docs\"]}]}" > "$TACARDS" \
      && echo readme-patch > "$ST/kept/c1-0/c1-0.patch" || exit 3
    branchback c1-0 "$(line c1-0 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\"}"; line c1-0 0 blocked fail "{\"reason\": \"x\", \"kept\": \"kept/c1-0\"}")" "$ST/drop1" \
      && jq -c ".cards[0].labels" "$TACARDS"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["area:engine"]' ] \
    || fail "branchback c1-0 --fresh (entry Branch: dep labelled area:docs, the tip changing lib/lane.sh only) left the entry's labels (want [\"area:engine\"]; exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: branchjoin() of a card with a kept patch asked branchissue() for the tip's area too (branchrange(): a
# squash merge of the tip into main and a diff), then threw that label away for the patch's. With a patch, no area
# lookup of the tip is needed, even on a second retry when branchback() refreshes the existing entry's body.
t_branchjoinnoarea() {
  local tip
  branchsetup; lane dep lib/x.sh x; tip=$(git -C "$R" rev-parse dep)
  tune '.labels.areaPaths = {paths: {"lib/": "area:engine"}, other: "area:plugin"}'
  fx_in 'mkdir -p "$ST/kp" && git diff main dep > "$ST/kp/c1-0.patch" || exit 3
    eval "orig_$(declare -f branchrange)"; branchrange() { echo "$1" >> "$T/$CASE/ranges"; orig_branchrange "$@"; }
    lines=$(line c1-0 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\",\"tip\":\"'"$tip"'\"}"; line c1-0 0 blocked fail "{\"reason\": \"x\", \"kept\": \"kp\"}")
    branchback c1-0 "$lines" \
      && jq -e ".cards[0].labels == [\"area:engine\"]" "$TACARDS" >/dev/null \
      && branchback c1-0 "$lines" "" 1 \
      && jq -c ".cards[0].labels" "$TACARDS"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["area:engine"]' ] && [ ! -e "$T/$CASE/ranges" ] \
    || fail "branchback c1-0 with a kept patch of lib/x.sh gave the labels (want [\"area:engine\"]; exit $RC) $(cat "$T/$CASE/run.out"), or looked up the tip's area (branchrange of: $(cat "$T/$CASE/ranges" 2>/dev/null))"
}

# Review F1 of #1853's second follow-up. Bug it catches: with the owner's yes in a commit message (as t_branchvisible),
# the entry's body already holds that `Visible change approved:` line from git. `retry <card id> --fresh`
# (branchrebody()) kept it from the old body and added it after the new body, which holds it from git again, so each
# --fresh gave visplan() one more yes than the owner gave. An owner's line that git does not hold (from cardyes()) and
# one that repeats a git line are still kept once each.
t_branchfreshyes() {
  branchsetup; lane dep d.txt dee $'fix(tooling): dep\n\nVisible change approved: Dana, r-1'
  fx_in 'mkdir -p "$TESTACTS" "$ST/kept/c2-0" && echo oldpatch > "$ST/kept/c2-0/c2-0.patch" || exit 3
    b=$(branchissue dep "$(git rev-parse dep)" | jq -r .body) || exit 3
    jq -n --arg b "$b"$'"'"'\n\nVisible change approved: Dana, r-1\n\nVisible change approved: Dana, r-2\n'"'"' "{cards: [{id: \"e1\", card: \"c2-0\", label: \"Branch: dep\", body: \$b}]}" > "$TACARDS" || exit 3
    lns() { line c2-0 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\"}"; line c2-0 0 blocked fail "{\"reason\": \"x\", \"kept\": \"kept/c2-0\"}"; }
    yes() { jq -c ".cards[0] | [($SEE approvals), (.body | [splits(\"\\n\")] | map(select(startswith(\"Visible change\"))))]" "$TACARDS"; }
    echo "before $(yes)"
    for i in 1 2; do
      git -C "$T/$CASE/lane-dep" commit -q --allow-empty -m "fix(tooling): more $i" || exit 3
      branchback c2-0 "$(lns)" "$ST/drop$i"; echo "fresh$i $? $(yes)"
    done'
  local y='[3,["Visible change approved: Dana, r-1","Visible change approved: Dana, r-1","Visible change approved: Dana, r-2"]]'
  local want="before $y"$'\n'"fresh1 0 $y"$'\n'"fresh2 0 $y"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "branch dep's commit says Visible change approved: Dana, r-1; its entry's body is that commit's body plus the owner's r-1 (again) and r-2; a commit added and branchback c2-0 --fresh run twice gave (want the same three approvals each time: $(tr '\n' ',' <<<"$want"); exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: `retry <card id> --fresh` of a card given back already (its entry Branch: dep) moved its kept work
# away before it wrote the new patch, so a write that failed (a full disk: here `git diff` writes a few bytes and
# fails) left a cut patch in its place under the old body, for the loop to pick. Now the old patch stays, nothing
# moves to the drop folder, and no part-written file is left in the state folder.
t_branchfreshwritefail() {
  branchsetup; lane dep d.txt dee
  fx_in 'mkdir -p "$TESTACTS" && jq -n "{cards: [{id: \"e1\", card: \"c1-0\", label: \"Branch: dep\", body: \"old\"}]}" > "$TACARDS" || exit 3
    mkdir -p "$ST/kept/c1-0" && echo oldpatch > "$ST/kept/c1-0/c1-0.patch" || exit 3
    lns=$(line c1-0 0 picked ok "{\"branch\":\"dep\",\"title\":\"dep\"}"; line c1-0 0 blocked fail "{\"reason\": \"x\", \"kept\": \"kept/c1-0\"}")
    ( git() { if [ "$1" = diff ]; then command git "$@" | head -c 3; return 1; fi; command git "$@"; }
      branchback c1-0 "$lns" "$ST/drop" 2>&1; echo "rc $?" )
    echo "patch $(cat "$ST/kept/c1-0/c1-0.patch") body $(jq -r ".cards[0].body" "$TACARDS") dropped $(ls "$ST/drop" 2>/dev/null | wc -l) left $(ls -A "$ST" | grep -c "\.new$")"'
  local o; o=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'rc 1' <<<"$o" && grep -qF 'could not be kept as the patch of card c1-0; nothing changed' <<<"$o" \
    && [ "$(tail -n 1 <<<"$o")" = 'patch oldpatch body old dropped 0 left 0' ] \
    || fail "branchback c1-0 --fresh (entry Branch: dep, kept patch oldpatch) with git diff writing 3 bytes and failing gave (want rc 1, the could-not-be-kept line, then patch oldpatch body old dropped 0 left 0; exit $RC): $o"
}

# Review E2. Bugs it catches: when `retry --fresh` makes the patch of a card with an entry again (branchback()), a new
# body that lost the owner's yes lines, or one written over a split part's entry (landed by hand, its body the part's
# own) or another card's. The "Branch: <branch>" entry takes the tip's body, the yes lines kept after it; the others stay.
t_branchrebody() {
  branchsetup; lane dep d.txt dee 'fix(tooling): dep'$'\n\n''Depends on: #7'
  fx_in 'mkdir -p "$TESTACTS" && jq -n "{cards: [{id: \"e1\", card: \"c1-0\", label: \"Branch: dep\", body: \"old\n\nVisible change approved: x\n\nVisible change declined: y\n\"},
      {id: \"e2\", card: \"c2-0\", label: \"Split part of #7\", body: \"part\"}, {id: \"e3\", card: \"c3-0\", label: \"Branch: dep\", body: \"other\"}]}" > "$TACARDS" || exit 3
    bi=$(branchissue dep "$(git rev-parse dep)") && branchrebody c1-0 dep "$bi" && branchrebody c2-0 dep "$bi" && jq -c "[.cards[].body]" "$TACARDS"'
  local want; want=$(jq -cn --arg b "No issue: this card lands the change of branch dep against main. The commit messages of the branch say what the change is for:"$'\n\n''fix(tooling): dep'$'\n\n''Depends on: #7' \
    '[$b + "\n\nVisible change approved: x\n\nVisible change declined: y\n", "part", "other"]')
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "branchrebody c1-0 dep and c2-0 dep (entries: c1-0 Branch: dep with two yes lines, c2-0 a split part, c3-0 another card) gave the bodies (want $want; exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug (#1674): #7 split into two slices that are cards with no GitHub issue; slice a blocked and the owner shut it, and
# its change landed by hand with `land-branch <a's card id>`. That card was a new card of issue 0 that no slice knew, so
# umbrellas() never counted a as done: #7 stayed open and held. And the snapshot gave #7 no slices, so `foreman status`
# called the split's hold the owner's. Now the snapshot names the slices (a shut, b landed); land-branch refuses the
# branch while a's card is open, and once a is shut lands it as slice a, so #7 is closed and released.
t_branchslice() {
  local a b c sd
  branchsetup
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" '"'"'[{"title":"First part","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"Second part","doneWhen":["b"],"covers":[2],"dependsOn":[1]}]'"'"' 1'
  a=$(jq -r '.cards[0].id' "$(nicards)"); b=$(jq -r '.cards[1].id' "$(nicards)")
  [ "$(nipick)" = "$a 0 false" ] || fail "the pick did not take the first slice $a: $(cat "$T/$CASE/run.out")"
  loop control hold 7 > /dev/null || fail "control hold 7 failed"
  lane "$a" s.txt ess
  fx_in 'card() { append "$(line "$1" "$2" landed ok "{\"sha\":\"abe\",\"product\":false}")"; }; landbranch '"$a"
  [ "$RC" != 0 ] && grep -qF "slice $a has its card $a still open" "$T/$CASE/run.out" && [ "$(newest)" = "$a" ] \
    || fail "land-branch $a was taken while the slice's own card $a was open (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.step == "picked") | .card')"
  # b landed as a commit main does not hold yet (a side branch's), as after the pack's defaultBranch changed.
  lane side t.txt tee; sd=$(git -C "$R" rev-parse side)
  fx_in 'append "$(line c1-7 7 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":3,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[\"'"$a"'\",\"'"$b"'\"],\"filed\":[]}}")"
    append "$(line c1-7 7 closed ok "{\"reason\":\"split\"}")"
    append "$(line '"$a"' 0 blocked fail "{\"reason\":\"the review found a fault\"}")"
    append "$(line '"$a"' 0 closed ok "$(jq -cn --arg r "$OWNSHUT" "{reason: \$r}")")"
    append "$(line '"$b"' 0 landed ok "{\"sha\":\"'"$sd"'\",\"product\":false}")"; umbrellas "$(asked)"'
  [ ! -e "$STUB/closed" ] || fail "the umbrella #7 closed with its slice $b landed off main: $(cat "$STUB/closed")"
  # Bugs: the snapshot counted b landed though main does not hold its commit (umbrellas() does not count it), and gave
  # #7's split hold to the owner, so the Board grouped it under Held by you. (Each slice entry may also carry
  # its card's name, which the snapshot adds to every object that names a card; only card and state are in question.)
  [ "$(loop snapshot --fresh | jq -c '.open.held[] | select(.issue == 7) | [.reasons, (.sliceCards | map({card, state}))]')" = "[[{\"kind\":\"split\",\"cards\":[\"$a\",\"$b\"],\"waiting\":1}],[{\"card\":\"$a\",\"state\":\"ended\"},{\"card\":\"$b\",\"state\":\"waiting\"}]]" ] \
    || fail "the snapshot does not give #7 the split's hold and its slice cards, $a ended (a plain shut) and $b waiting (its commit off main):$(loop snapshot --fresh | jq -c '.open.held')"
  git -C "$R" merge -q --ff-only side || fail "main could not take the side branch"
  # The land-branch of slice a, with two bugs forced. A competing writer of the record of the cards with no GitHub
  # issue (tcadd()) acts at once after the card's id is picked, before the slice's entry keeps it, with the clock held
  # so it would pick the same id: it waits for the record's lock when pickbranch() holds it, else it runs then. And
  # the card stand-in keeps the issue the card is reviewed against (cardissueof()), which was the branch's commit
  # messages in place of the slice's own Done-when items. Bug (#2040): while the new card is on the belt (the card
  # stand-in, after slicetake() made it the slice's card), a turn closed #7, as the plain shut of a's first card still
  # ended the slice, and the snapshot named slice a shut, not waiting.
  fx_in 'date() { if [ "${2:-}" = +%Y%m%dT%H%M%S ]; then k=$(( $(cat "$STUB/dates" 2>/dev/null || echo 0) + 1 )); echo "$k" > "$STUB/dates"; printf "20990101T0000%02d\n" "$(( k < 3 ? 0 : k ))"; else command date "$@"; fi; }
    eval "real$(declare -f slicetake)"
    slicetake() { if ( [ -z "${lock:-}" ] || exec {lock}>&-; flock -n "$TACARDS.lock" true ); then tcadd "" Other "other body" > "$STUB/tcid"
      else ( exec {lock}>&-; tcadd "" Other "other body" > "$STUB/tcid" ) & fi; realslicetake "$@"; }
    card() { cardissueof "$1" "$2" "$3" "$4" > "$STUB/issue"; umbrellas "$(asked)"; [ ! -e "$STUB/closed" ] || cp "$STUB/closed" "$STUB/early"
      loop snapshot --fresh | jq -c ".open.held[] | select(.issue == 7) | .sliceCards | map([.card, .state])" > "$STUB/midsnap"
      append "$(line "$1" "$2" landed ok "{\"sha\":\"abe\",\"product\":false}")"; }; landbranch '"$a"'; umbrellas "$(asked)"'
  c=$(newest)
  [ ! -e "$STUB/early" ] && [ "$(cat "$STUB/midsnap")" = "[[\"$a\",\"waiting\"],[\"$b\",\"landed\"]]" ] \
    || fail "with a's first card plainly shut and land-branch $a's card on the belt, a turn closed #7 or the snapshot did not name slice a waiting: $(cat "$STUB/early" "$STUB/midsnap" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$c" != "$a" ] && [ "$(jq -c --arg a "$a" '.cards[] | select(.id == $a) | [.card, .was]' "$(nicards)")" = "[\"$c\",[\"$a\"]]" ] \
    || fail "land-branch $a did not land as slice $a (its entry's card the new card ${c:-none}, $a in its was): $(cat "$T/$CASE/run.out") $(cat "$(nicards)")"
  [ -s "$STUB/tcid" ] && [ "$(cat "$STUB/tcid")" != "$c" ] && [ "$(jq -c --arg t "$(cat "$STUB/tcid")" '[.cards[] | select(.id == $t) | .title]' "$(nicards)")" = '["Other"]' ] \
    || fail "tcadd() at the handoff of land-branch $a took the slice card's id $c (it got '$(cat "$STUB/tcid" 2>&1)'): $(cat "$(nicards)")"
  [ "$(jq -c '[.title, .body]' "$STUB/issue")" = "$(jq -c --arg a "$a" '.cards[] | select(.id == $a) | [.title, .body]' "$(nicards)")" ] \
    || fail "land-branch $a was reviewed against $(cat "$STUB/issue" 2>&1), not slice $a's own issue: $(cat "$(nicards)")"
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(loop control | jq -c '.held | index(7)')" = null ] \
    || fail "the umbrella #7 was not closed and released once slice $a landed by land-branch and $b landed: $(cat "$STUB/closed" 2>&1) $(loop control | jq -c .held) $(cat "$T/$CASE/run.out")"
  # Bug it catches: the closed #7 stayed in the open issues kept (ISSUES), which a turn at a full cap reads
  # (turnask()), so each such turn closed it again until a turn asked GitHub.
  [ "$(jq -c 'map(.number) | index(7)' "$ST/issues.json")" = null ] || fail "the closed umbrella #7 is still in the kept open issues: $(jq -c 'map(.number)' "$ST/issues.json")"
  # Bug: a second land-branch of a's branch, with one more commit, made a new card the slice's: a card that may block,
  # which a card that depends on slice a would wait on again. Slice a is done: it is refused.
  echo more > "$T/$CASE/lane-$a/s.txt" && git -C "$T/$CASE/lane-$a" commit -qam 'fix(tooling): more' || fail "branch $a could not take a commit"
  fx_in 'card() { append "$(line "$1" "$2" landed ok "{\"sha\":\"abf\",\"product\":false}")"; }; landbranch '"$a"
  [ "$RC" != 0 ] && grep -qF "slice $a is done already, as card $c" "$T/$CASE/run.out" && [ "$(jq -r --arg a "$a" '.cards[] | select(.id == $a) | .card' "$(nicards)")" = "$c" ] \
    || fail "a second land-branch $a, after slice $a landed as $c, was not refused, or took the slice (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$(nicards)")"
}

# Bug it catches: in a public repository, a branch landed as a slice of no GitHub issue took its commit message from
# the slice's title (card() put it in place of cardsubject()'s masked message), so a private term in the title landed
# and the push sent it with no privacy check. cardsubject() now makes the branch's message and masks it.
# The case lands, through land-branch and the real card(), the branch of a registered slice (an entry splitcards()
# made, which landbranch() takes as that slice) whose title holds a private term and a home path, and reads the
# commit on main: a check of cardsubject() alone, or a land of a plain branch, passed with card()'s own override of a
# slice's message put back (self-heals findings).
t_branchprivmsg() {
  H=/home; export XDG_CONFIG_HOME=$T/$CASE/config # the home path is put together here, so this file holds none itself
  branchsetup; mkdir -p "$XDG_CONFIG_HOME/conveyor"; echo 'case:Zed' > "$STUB/terms"
  G=$STUB sandboxstubs
  jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"; echo PUBLIC > "$STUB/visibility"
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$(jq -cn --arg t "Slice for Zed in '"$H"'/x" "[{title: \$t, doneWhen: [\"a\"], covers: [1], dependsOn: []}]")" 1'
  local out a c; a=$(jq -r '.cards[0].id' "$(nicards)")
  [ "$RC" = 0 ] && [ -n "$a" ] && [ "$a" != null ] || fail "splitcards could not register the slice (exit $RC): $(cat "$T/$CASE/run.out")"
  lane "$a" b.txt bee 'fix(tooling): the slice'
  printf '%s\n' 'DONE-WHEN: D1 holds' "$GO" > "$STUB/review.1"
  out=$(loop land-branch "$a") || fail "land-branch $a (a registered slice) in a public repository did not land: $out"
  c=$(newest)
  [ "$(jq -c --arg a "$a" '.cards[] | select(.id == $a) | .card' "$(nicards)")" = "\"$c\"" ] \
    || fail "land-branch $a did not land as the registered slice $a (its entry's card is not the new card $c): $(cat "$(nicards)")"
  [ "$(git -C "$R" log -1 --format=%B main)" = "Slice for <private term> in <home path>"$'\n\n'"Conveyor card $c, branch $a" ] \
    || fail "land-branch $a (slice title 'Slice for Zed in <home>/x') in a public repository landed a commit message that is not the masked one: $(git -C "$R" log -1 --format=%B main)"
}

# The same-file probe counted a first block that retry refuses when both branch and patch are gone.
t_branchprobe() {
  setup '[]'
  mkdir -p "$ST/testactions" "$ST/kept/cB"
  echo patch > "$ST/kept/cB/cB.patch"
  jq -cn '{cards: ["cA","cB"] | map({id: ., card: ., title: ., body: "Do it."})}' > "$(nicards)"
  fx_in 'for c in cA cB; do
      append "$(line "$c" 0 picked ok "{\"branch\":\"gone-$c\",\"entry\":\"$c\"}")" || exit 4
      append "$(line "$c" 0 blocked ok "{\"reason\":\"build failed\",\"kept\":\"kept/$c\"}")" || exit 4
    done
    LOCKHELD="" TCPROBE=id testpick "[]"'
  grep -q '^c:cB ' "$T/$CASE/run.out" && ! grep -q '^c:cA ' "$T/$CASE/run.out" \
    || fail "with both branches gone the probe should count only cB with its kept patch: $(cat "$T/$CASE/run.out")"
}

# Push off: split part A landed a commit of the branch side, which main does not hold (as after the pack's defaultBranch
# was set to a branch from before A landed), and part C landed main's own commit. Cards B and D, not picked yet, depend
# on A and on C by their card ids. Bug caught: the pick of the cards with no GitHub issue (testpick()) counted A's
# landed line done whatever its commit, so B could start while the Board and umbrellas() still showed A waiting. D,
# whose dependency is on main, can still be picked (so the probe itself reads a dependency that is done).
t_testpickoffmain() {
  local h sd a=c20261201T000000-ex-1 c=c20261201T000000-ex-3
  setup "[]"
  h=$(git -C "$R" rev-parse HEAD) && git -C "$R" switch -qc side && git -C "$R" commit -q --allow-empty -m 'part a' \
    && sd=$(git -C "$R" rev-parse HEAD) && git -C "$R" switch -q main || fail "the side branch's commit could not be made"
  mkdir -p "$ST/testactions" && jq -cn --arg a "$a" --arg c "$c" '{cards: [{id: $a, card: $a, title: "a", body: "Do a."}, {id: $c, card: $c, title: "c", body: "Do c."},
    {id: "B", title: "b", body: "Do b.\n\nDepends on: \($a)"}, {id: "D", title: "d", body: "Do d.\n\nDepends on: \($c)"}]}' > "$(nicards)" \
    || fail "the record of the cards with no GitHub issue could not be written"
  fx_in 'append "$(line '"$a"' 0 picked ok "{}")"; append "$(line '"$a"' 0 landed ok "{\"sha\":\"'"$sd"'\"}")"
    append "$(line '"$c"' 0 picked ok "{}")"; append "$(line '"$c"' 0 landed ok "{\"sha\":\"'"$h"'\"}")"
    LOCKHELD="" TCPROBE=id testpick "[]"; echo "rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -q '^c:D ' "$T/$CASE/run.out" && ! grep -q '^c:B ' "$T/$CASE/run.out" \
    || fail "testpick took B, whose dependency $a landed $sd, which main does not hold, or did not take D, whose dependency landed main's $h: $(cat "$T/$CASE/run.out")"
}

# Push off: slice cOff landed a commit of the branch side, which main does not hold (as after the pack's defaultBranch
# was set to a branch from before the slice landed), and slice cOn landed main's own commit. Bug caught: slicetake()
# counted any landed line done (TADONE), so land-branch of cOff was refused as done already, though umbrellas() and
# the snapshot count it as waiting. cOn, on main, is still refused. Slice cWas was taken over twice: its first card
# cWas only picked, cWasA landed main's commit, and cWasB, its card now, landed off main (cWas and cWasA in its was).
# Bug caught: slicetake() read only its card's lines, so it took cWas again, though umbrellas() and the Board count it
# landed by cWasA. cWasA is in no field but .was, so the check fails if the lookup leaves the was out.
t_branchoffmain() {
  local h sd
  setup "[]"
  h=$(git -C "$R" rev-parse HEAD) && git -C "$R" switch -qc side && git -C "$R" commit -q --allow-empty -m 'slice' \
    && sd=$(git -C "$R" rev-parse HEAD) && git -C "$R" switch -q main || fail "the side branch's commit could not be made"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{id: "cOff", card: "cOff", title: "off", body: "Do off."}, {id: "cOn", card: "cOn", title: "on", body: "Do on."}, {id: "cWas", card: "cWasB", was: ["cWas", "cWasA"], title: "was", body: "Do was."}]}' > "$(nicards)"
  fx_in 'append "$(line cOff 0 picked ok "{}")"; append "$(line cOff 0 landed ok "{\"sha\":\"'"$sd"'\"}")"
    append "$(line cOn 0 picked ok "{}")"; append "$(line cOn 0 landed ok "{\"sha\":\"'"$h"'\"}")"
    append "$(line cWas 0 picked ok "{}")"
    append "$(line cWasA 0 picked ok "{}")"; append "$(line cWasA 0 landed ok "{\"sha\":\"'"$h"'\"}")"
    append "$(line cWasB 0 picked ok "{}")"; append "$(line cWasB 0 landed ok "{\"sha\":\"'"$sd"'\"}")"
    slicetake cOn cNewOn; echo "on $?"; slicetake cOff cNewOff; echo "off $?"; slicetake cWas cNewWas; echo "was $?"'
  grep -qx 'on 1' "$T/$CASE/run.out" && grep -qF 'slice cOn is done already, as card cOn' "$T/$CASE/run.out" \
    || fail "slicetake cOn cNewOn did not refuse slice cOn, whose landed commit $h main holds: $(cat "$T/$CASE/run.out")"
  grep -qx 'was 1' "$T/$CASE/run.out" && grep -qF 'slice cWas is done already, as card cWasA' "$T/$CASE/run.out" \
    || fail "slicetake cWas cNewWas did not refuse slice cWas, whose earlier card cWasA, only in its was, landed $h, which main holds: $(cat "$T/$CASE/run.out")"
  grep -qx 'off 0' "$T/$CASE/run.out" && [ "$(jq -c '[.cards[] | [.id, .card, .was]]' "$(nicards)")" = '[["cOff","cNewOff",["cOff"]],["cOn","cOn",null],["cWas","cWasB",["cWas","cWasA"]]]' ] \
    || fail "slicetake cOff cNewOff refused slice cOff, whose landed commit $sd main does not hold, or did not give it the new card: $(cat "$T/$CASE/run.out") $(cat "$(nicards)")"
}
