#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh precheck` (commands/precheck.sh), what the engine checks after a session (the project's
# checks, the commit trailers the pack requires, the form of the Done-when lines), run in the card's worktree before the
# session ends.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# One issue (7) with two Done-when items; the pack's checks fail on a file holding BAD, and its trailer rule asks for
# `Mutation-verified:` of an added test file. Card c7's worktree, $W, is made on main's commit; its change adds
# t.test.sh with <the text of a.txt> in a.txt, and the reply file $T/$CASE/reply holds <the reply>.
prewt() { # <a.txt text> <reply>
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "body"+"\n\n## Done when\n- the first thing\n- the second thing"')]"
  tune --arg c 'if grep -q BAD a.txt; then echo "a.txt holds BAD"; exit 1; fi' \
    '.test.checkCommand = $c | .commit.trailers = [{token: "Mutation-verified", when: "\\.test\\.sh$", ask: "Say what you broke to see the test fail."}]'
  git -C "$R" add -f .conveyor/project.json && { git -C "$R" commit -qm pack || :; } && W=$T/$CASE/cards/c7 && git -C "$R" worktree add -q --detach "$W" || fail "the card's worktree"
  printf '%s\n' "$1" > "$W/a.txt"; echo x > "$W/t.test.sh"; printf '%s\n' "$2" > "$T/$CASE/reply"
  git -C "$W" status --porcelain > "$T/$CASE/status.before"
}
preout() { # [<reply file as the command is given it>]
  out=$(cd "$W" && CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" precheck 7 "${1:-$T/$CASE/reply}" 2>&1); RC=$?; }

PDW=$'## Done when\nD1 met: t.test.sh case one\nD2 met: a.txt:1 holds the second thing'
# The heading precheck prints above the docs hits.
PDOCS='Docs lines that name a changed name (change the page, or end the reply with `Docs kept: <page>:<line> <why>`):'
# Card c7's worktree with every other check passing, on a commit that adds lib/f.sh (which defines foo()),
# conveyor/conveyor.sh (one `cmd run` line; the test checkout ignores conveyor/, so it is added with -f) and
# docs/x.md, whose line 3 names foo.
prepages() {
  prewt 'fine' "$PDW"
  echo 'Mutation-verified: broke X, the test went red' > "$W.trailers"
  mkdir -p "$W/lib" "$W/docs" "$W/conveyor" && printf 'foo() {\n  :\n}\n' > "$W/lib/f.sh" && printf "cmd run run.sh 'run'\n" > "$W/conveyor/conveyor.sh" \
    && printf '# X\n\nCall foo to start.\n' > "$W/docs/x.md" && git -C "$W" add -f lib/f.sh conveyor/conveyor.sh docs/x.md && git -C "$W" commit -qm pages \
    || fail "the commit of the pages"
}

# Bug it catches: a change that removes foo() leaves docs/x.md naming it, and precheck passes, so only a review finds
# the untrue page. A `Docs kept:` line for that hit in the reply answers it.
t_precheckdocs() {
  prepages; echo ': no function here' > "$W/lib/f.sh"
  preout
  [ "$RC" = 1 ] && grep -qxF 'docs/x.md:3: names foo, which this change removed' <<<"$out" \
    || fail "precheck 7, on a change that removes foo() named by docs/x.md:3, did not list that line and exit 1 (exit $RC): $out"
  printf '%s\nDocs kept: docs/x.md:3 the page names the old name on purpose\n' "$PDW" > "$T/$CASE/reply"
  preout
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] || fail "precheck 7, with a reply that keeps docs/x.md:3, did not pass (exit $RC): $out"
}

# Bug it catches: a change that removes foo() and changes the page too still gets the page's line as a hit.
t_precheckdocspage() {
  prepages; echo ': no function here' > "$W/lib/f.sh"; echo 'A new line.' >> "$W/docs/x.md"
  preout
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] || fail "precheck 7, on a change that removes foo() and changes docs/x.md, listed a docs hit (exit $RC): $out"
}

# Bug it catches: a change that adds the command newcmd, which no page names, passes precheck with no word of it.
t_precheckdocsadd() {
  prepages; echo "cmd newcmd newcmd.sh 'newcmd'" >> "$W/conveyor/conveyor.sh"
  preout
  [ "$RC" = 1 ] && [ "$out" = "$PDOCS"$'\n''newcmd: no page names it' ] \
    || fail "precheck 7, on a change that adds 'cmd newcmd' to conveyor/conveyor.sh, did not list 'newcmd: no page names it' alone and exit 1 (exit $RC): $out"
}

# Bug it catches: a change to a file under docs/ that is no page of the hit (here a new docs/demo/t.mjs and
# docs/other.md) silences every docs hit, so the untrue docs/x.md:3 goes unreported.
t_precheckdocsother() {
  prepages; echo ': no function here' > "$W/lib/f.sh"; mkdir -p "$W/docs/demo" && echo 'x' > "$W/docs/demo/t.mjs" && echo 'Other.' > "$W/docs/other.md"
  preout
  [ "$RC" = 1 ] && [ "$out" = "$PDOCS"$'\n''docs/x.md:3: names foo, which this change removed' ] \
    || fail "precheck 7, on a change that removes foo() and adds docs/demo/t.mjs and docs/other.md, did not list docs/x.md:3 alone and exit 1 (exit $RC): $out"
}

# Bug it catches: the draft reply, left out of the change, is read as a page, so a reply that names newcmd hides
# `newcmd: no page names it`.
t_precheckdocsreply() {
  prepages; echo "cmd newcmd newcmd.sh 'newcmd'" >> "$W/conveyor/conveyor.sh"; printf '%s\nI added newcmd.\n' "$PDW" > "$W/docs/reply.md"
  preout "$W/docs/reply.md"
  [ "$RC" = 1 ] && [ "$out" = "$PDOCS"$'\n''newcmd: no page names it' ] \
    || fail "precheck 7 with the reply file docs/reply.md (which names newcmd), on a change that adds 'cmd newcmd', did not list 'newcmd: no page names it' alone and exit 1 (exit $RC): $out"
}

# Bug it catches: a change that removes one of two `cmd run` usage lines (the other still dispatches run) is said to
# remove the command, so docs/x.md's line that names run is listed as untrue. Removing the last line still lists it.
t_precheckdocscmd() {
  prepages; printf "cmd run run.sh 'run'\ncmd run run.sh 'run --once'\n" > "$W/conveyor/conveyor.sh"; echo 'Type run to start.' >> "$W/docs/x.md"
  git -C "$W" add -f conveyor/conveyor.sh docs/x.md && git -C "$W" commit -qm usage || fail "the commit of the second usage line"
  printf "cmd run run.sh 'run'\n" > "$W/conveyor/conveyor.sh"
  preout
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] \
    || fail "precheck 7, on a change that removes one of two 'cmd run' lines, listed a docs hit (exit $RC): $out"
  : > "$W/conveyor/conveyor.sh"
  preout
  [ "$RC" = 1 ] && [ "$out" = "$PDOCS"$'\n''docs/x.md:4: names run, which this change removed' ] \
    || fail "precheck 7, on a change that removes the last 'cmd run' line, did not list docs/x.md:4 alone and exit 1 (exit $RC): $out"
}

# Bug it catches: a change that rewrites the read `rule rules.flakyheld` as `rule 'rules["flakyheld"]'` (the rule still read, and
# still set in lib/c.sh) is said to remove the rule, so docs/x.md's line that names it is listed as untrue.
t_precheckdocsrule() {
  prepages; printf 'set() { case $1 in flakyheld) :;; esac; }\n' > "$W/lib/c.sh"; echo 'r=$(rule rules.flakyheld)' > "$W/lib/r.sh"
  echo 'The rule rules.flakyheld holds a flaky card.' >> "$W/docs/x.md"; git -C "$W" add -f lib docs && git -C "$W" commit -qm rule || fail "the commit of the rule"
  echo "r=\$(rule 'rules[\"flakyheld\"]')" > "$W/lib/r.sh"
  preout
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] \
    || fail "precheck 7, on a change of lib/r.sh from rules.flakyheld to rules[\"flakyheld\"], listed a docs hit (exit $RC): $out"
}

# Bug it catches: a change removes the setting test.rules.on but keeps the `on` of each rule, and the `on` that is left
# hides the removal, so docs/x.md's line 4 that names test.rules.on goes unreported. A change that only splits the line
# `"on": {` of test.rules.on in two takes no property away and lists nothing.
t_precheckdocssetting() {
  local s a='{"properties": {"test": {"properties": {"rules": {"properties": {' \
    b='  "rules": {"items": {"properties": {' c='    "on": { "type": "boolean" }' d='}}}}}}}}}'
  prepages; s=$W/conveyor/schema/pack.schema.json; mkdir -p "$W/conveyor/schema" && printf '%s\n' "$a" '  "on": { "type": "boolean" },' "$b" "$c" "$d" > "$s"
  echo 'Set test.rules.on to start the rules.' >> "$W/docs/x.md"
  git -C "$W" add -f conveyor/schema docs && git -C "$W" commit -qm schema || fail "the commit of the schema"
  printf '%s\n' "$a" "$b" "$c" "$d" > "$s"
  preout
  [ "$RC" = 1 ] && [ "$out" = "$PDOCS"$'\n''docs/x.md:4: names test.rules.on, which this change removed' ] \
    || fail "precheck 7, on a change that removes test.rules.on and keeps the per-rule on, did not list docs/x.md:4 alone and exit 1 (exit $RC): $out"
  printf '%s\n' "$a" '  "on":' '  { "type": "boolean" },' "$b" "$c" "$d" > "$s"
  preout
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] \
    || fail "precheck 7, on a change that splits the line of test.rules.on in two, listed a docs hit (exit $RC): $out"
}

# The schema lines of test.rules.on (PSON), of test.rules.list with the per-rule on (PSRON) and name, as in
# conveyor/schema/pack.schema.json; prerules writes PSHEAD, the per-rule on and PSTAIL to <worktree>/conveyor/schema
# and commits it with docs/x.md, whose section Test rules names the per-rule on as a page does: by its key alone, in
# a field list (line 7) and a JSON example (line 9). Line 4, in another section, names `on` too.
PSHEAD='{"properties": {"test": {"properties": {"rules": {"properties": {'
PSON='  "on": { "type": "boolean" },'
PSLIST='  "list": {"type": "array", "items": {"properties": {'
PSRON='    "on": { "type": "boolean" },'
PSTAIL=$'    "name": { "type": "string" }\n}}}}}}}}}'
prerules() {
  prepages; mkdir -p "$W/conveyor/schema" && printf '%s\n' "$PSHEAD" "$PSON" "$PSLIST" "$PSRON" "$PSTAIL" > "$W/conveyor/schema/pack.schema.json"
  printf '%s\n' 'Turn the pane `on` to see it.' '## Test rules' 'Set `test.rules.on` to start the rules.' 'A rule has a `name` and `on`.' \
    '```json' '{"test": {"rules": {"list": [{"name": "slow", "on": true}]}}}' '```' >> "$W/docs/x.md"
  git -C "$W" add -f conveyor/schema docs && git -C "$W" commit -qm rules || fail "the commit of the schema and docs/x.md"
}

# Bug it catches (F1): a change removes the per-rule on and keeps test.rules.on; precheck searched the pages for the
# dotted name test.rules.list.on, which no page writes (a page names a field of a list's item by its key), so the
# field list (docs/x.md:7) and the JSON example (docs/x.md:9) went unreported. The `on` of another section stays out.
t_precheckdocsitemkey() {
  prerules; printf '%s\n' "$PSHEAD" "$PSON" "$PSLIST" "$PSTAIL" > "$W/conveyor/schema/pack.schema.json"
  preout
  [ "$RC" = 1 ] && [ "$out" = "$PDOCS"$'\n''docs/x.md:7: names test.rules.list.on, which this change removed'$'\n''docs/x.md:9: names test.rules.list.on, which this change removed' ] \
    || fail "precheck 7, on a change that removes the per-rule on and keeps test.rules.on, did not list docs/x.md:7 and docs/x.md:9 alone and exit 1 (exit $RC): $out"
}

# Bug it catches (F2): a change removes test.rules.on and edits the per-rule on's line; the diff both removes and adds
# an `"on": {` line, so the key was never checked and docs/x.md:6, which names test.rules.on, went unreported.
t_precheckdocskeyboth() {
  prerules; printf '%s\n' "$PSHEAD" "$PSLIST" '    "on": { "description": "The rule'"'"'s switch.", "type": "boolean" },' "$PSTAIL" > "$W/conveyor/schema/pack.schema.json"
  preout
  [ "$RC" = 1 ] && [ "$out" = "$PDOCS"$'\n''docs/x.md:6: names test.rules.on, which this change removed' ] \
    || fail "precheck 7, on a change that removes test.rules.on and edits the per-rule on's line, did not list docs/x.md:6 alone and exit 1 (exit $RC): $out"
}

# Bug: a failing check, a missing trailer or a Done-when item without its line goes unreported in the session, so the
# engine finds it after the session and starts a fix session. All three are in this worktree: each must be named.
t_precheckfail() {
  prewt 'BAD' $'## Done when\nD1 met: t.test.sh case one'
  # Bug: reading the new files adds their objects to the repository's object folder, where a build session may not write
  # (a Codex sandbox): the folder must hold the same files after the command as before it.
  objs=$(git -C "$W" rev-parse --path-format=absolute --git-path objects); find "$objs" -type f | sort > "$T/$CASE/objs.before"
  preout
  [ "$(find "$objs" -type f | sort)" = "$(cat "$T/$CASE/objs.before")" ] || fail "precheck added objects to $objs, which a session may not write"
  [ "$RC" = 1 ] && grep -q 'a.txt holds BAD' <<<"$out" && grep -q 'Mutation-verified' <<<"$out" && grep -q 'D2: no `D2 met:' <<<"$out" \
    || fail "precheck did not report the failing check, the missing trailer and the missing D2 line (exit $RC): $out"
  [ "$(git -C "$W" status --porcelain)" = "$(cat "$T/$CASE/status.before")" ] && [ -z "$(git -C "$W" diff --cached --name-only)" ] \
    || fail "precheck staged or changed the worktree: $(git -C "$W" status --porcelain)"
}

# Bug: precheck fails a worktree that holds no failure (a trailer written, checks passing, every item answered).
t_precheckpass() {
  prewt 'fine' $'## Done when\nD1 met: t.test.sh case one\nD2 met: a.txt:1 holds the second thing'
  echo 'Mutation-verified: broke X, the test went red' > "$W.trailers"
  preout
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] || fail "precheck did not pass a worktree with no failure (exit $RC): $out"
  # Bug: it keeps the checks' result beside the worktree, where a build session may not write (a Codex sandbox).
  [ ! -e "$W.checks" ] || fail "precheck wrote $W.checks, outside the worktree"
}

# Bug: an open-work marker the change adds, which the reply must name, passes the form check when only the D<n> lines
# are read, so the engine finds it after the session and starts a fix session. The marker is written in pieces here, so
# this file adds none itself.
t_precheckmarker() {
  prewt 'fine' $'## Done when\nD1 met: t.test.sh case one\nD2 met: a.txt:1 holds the second thing'
  echo 'Mutation-verified: broke X, the test went red' > "$W.trailers"; printf '# T%s later\n' ODO >> "$W/a.txt"
  preout
  [ "$RC" = 1 ] && grep -q '[T]ODO added in a.txt is not named' <<<"$out" || fail "precheck did not report the unnamed marker (exit $RC): $out"
}

# Bug: a reply file given as a relative path is read from the main checkout (the command changes folder), not from the
# worktree it was called in.
t_precheckrel() {
  prewt 'fine' $'## Done when\nD1 met: t.test.sh case one\nD2 met: a.txt:1 holds the second thing'
  echo 'Mutation-verified: broke X, the test went red' > "$W.trailers"; cp "$T/$CASE/reply" "$W/reply.md"
  preout reply.md
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] || fail "precheck did not read the relative reply file reply.md from the worktree (exit $RC): $out"
}

# Bug: a worktree with no change (the card's work is already on main) holds an ALREADY-DONE one line, which is not a
# Done-when form; the engine checks none on a clean worktree, and precheck must not ask for D<n> lines there.
t_precheckdone() {
  prewt 'fine' 'ALREADY-DONE: a.txt on main holds it'
  rm -f "$W/t.test.sh"; git -C "$W" show HEAD:a.txt > "$W/a.txt" || fail "a.txt is not in the worktree's commit"
  [ -z "$(git -C "$W" status --porcelain)" ] || fail "the worktree is not clean: $(git -C "$W" status --porcelain)"
  preout
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] || fail "precheck failed an ALREADY-DONE reply in a worktree with no change (exit $RC): $out"
}

# Bug: a draft reply saved in the worktree is read as part of the change, so the marker it names is reported as one
# added in the reply file itself. The marker is written in pieces here, so this file adds none itself.
t_precheckdraft() {
  prewt 'fine' "$(printf '## Done when\nD1 met: t.test.sh case one\nD2 met: a.txt:1 holds the second thing\nT%s in a.txt: left for the next card' ODO)"
  echo 'Mutation-verified: broke X, the test went red' > "$W.trailers"; printf '# T%s later\n' ODO >> "$W/a.txt"; cp "$T/$CASE/reply" "$W/reply.md"
  preout reply.md
  [ "$RC" = 0 ] && [ "$out" = 'precheck: passed' ] || fail "precheck counted the draft reply reply.md as part of the change (exit $RC): $out"
}

# R171. Bug it catches: precheck left an untracked draft reply in the worktree out of the change, but the engine staged
# it (donewhen(), git add -A), so an ALREADY-DONE card's clean worktree had a change with no D<n> lines for the issue's
# Done-when items: a fix session. The build session writes reply.md in the worktree and runs precheck on it; after the
# session (session()), donewhen() sees no change and the worktree is clean, the draft moved beside it.
# Bug it catches too: a second precheck, on reply-final.md, replaced the first draft's name, so only reply-final.md was
# moved and donewhen() staged reply.md. The session runs precheck on each draft: both are moved, in that order.
t_precheckengine() {
  prewt 'fine' 'ALREADY-DONE: a.txt on main holds it'
  rm -f "$W/t.test.sh"; git -C "$W" show HEAD:a.txt > "$W/a.txt" || fail "a.txt is not in the worktree's commit"
  local pc; pc="bash $(printf %q "$SRC/conveyor.sh") precheck 7"
  # shellcheck disable=SC2016 # expanded by the stub's shell, in the worktree
  printf '%s\n' 'echo "ALREADY-DONE: a.txt on main holds it" > reply.md' "$pc"' reply.md > "$STUB/pre.out" 2>&1' \
    'printf "Checked again.\nALREADY-DONE: a.txt on main holds it\n" > reply-final.md' "$pc"' reply-final.md >> "$STUB/pre.out" 2>&1' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'session "$W" "Build the issue." > /dev/null; donewhen "$W" "$(gh issue view 7 --json number,title,body,labels,milestone)"; git -C "$W" status --porcelain'
  [ "$(cat "$STUB/pre.out" 2>&1 | paste -sd ' ')" = 'precheck: passed precheck: passed' ] || fail "precheck, given each untracked draft reply in a clean worktree, did not pass: $(cat "$STUB/pre.out" 2>&1)"
  [ ! -s "$T/$CASE/run.out" ] && [ "$(cat "$W.reply.kept" 2>&1)" = 'ALREADY-DONE: a.txt on main holds it' ] \
    && [ "$(head -n 1 "$W.reply.kept-2" 2>&1)" = 'Checked again.' ] \
    || fail "after the session, donewhen() checked a draft reply as a change, or the worktree is not clean: $(cat "$T/$CASE/run.out") $(ls "$W".reply.kept* 2>&1)"
}
# E13 (review). Bug it catches: a session whose reply is outside the worktree (precheck names no draft, so there is
# no <worktree>.briefs/reply) had replyout() print bash's missing-file error to the session's log after each session.
t_precheckoutside() {
  prewt 'fine' 'ALREADY-DONE: a.txt on main holds it'
  preout
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'replyout "$W"'
  [ "$RC" = 0 ] && [ ! -e "$W.briefs/reply" ] && [ ! -s "$T/$CASE/run.out" ] \
    || fail "replyout on a worktree whose precheck, given $T/$CASE/reply outside it, named no draft printed or failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# E2. Bug it catches: precheck wrote the reply's name beside the worktree, where a Codex session's sandbox may not
# write, and passed when the write failed: the engine then staged the draft reply. A briefs folder that cannot be
# written (here a file in its place) must fail the precheck, not pass it.
t_precheckmarkfail() {
  prewt 'fine' 'ALREADY-DONE: a.txt on main holds it'
  rm -f "$W/t.test.sh"; git -C "$W" show HEAD:a.txt > "$W/a.txt" || fail "a.txt is not in the worktree's commit"
  cp "$T/$CASE/reply" "$W/reply.md"; echo x > "$W.briefs"
  preout reply.md
  [ "$RC" = 2 ] && [[ $out == *'could not be named'* ]] || fail "precheck 7 reply.md, with the reply's name not writable, did not fail (exit $RC): $out"
}

# #2961. Bug it catches: a session that made no change ended with a DONE-OUTSIDE line naming a picture in /tmp, and
# precheck passed it, so the review of the line read no evidence and blocked the card (three cards in 30 days).
# Precheck must refuse that line in the session, which can still make the change.
t_precheckdoneout() {
  prewt 'fine' $'DONE-OUTSIDE: took the picture: `/tmp/rp/page390.png`\n\n'"$PDW"
  rm -f "$W/t.test.sh"; git -C "$W" show HEAD:a.txt > "$W/a.txt" || fail "a.txt is not in the worktree's commit"
  [ -z "$(git -C "$W" status --porcelain)" ] || fail "the worktree is not clean: $(git -C "$W" status --porcelain)"
  preout
  [ "$RC" = 1 ] && [[ $out == *'names /tmp/rp/page390.png, which is not in conveyor/state/'* ]] \
    || fail "precheck 7 on the reply $(cat "$T/$CASE/reply") did not refuse its /tmp evidence (exit $RC): $out"
}

# #2961. Bug it catches: each DONE-OUTSIDE line the review could not read went to a review. outsidebad() refuses a path
# outside conveyor/state/ (the three blocked cards' /tmp picture, ../ shots folder and card .trailers file) and a line
# with no record and no #<number>, and passes a line that names only those, a reply with no such line, and a line
# inside the Done-when section.
t_outsidebad() {
  local r o
  # shellcheck source=../lib/outsidehold.sh
  . "$SRC/lib/outsidehold.sh" || fail "lib/outsidehold.sh could not be sourced"
  for r in 'DONE-OUTSIDE: filed #12 to #14; the hold is in `conveyor/state/control.json`.' 'DONE-OUTSIDE: filed #12' \
    "DONE-OUTSIDE: wrote (conveyor/state/cards.jsonl)"$'\n\n## Done when\nD1 met: #12' 'ALREADY-DONE: a.txt on main' '' \
    $'## Done when\nDONE-OUTSIDE: /tmp/x'; do
    o=$(outsidebad "$r") && [ -z "$o" ] || fail "outsidebad refused the reply <$r>: $o"
  done
  o=$(outsidebad $'Done.\nDONE-OUTSIDE: wrote a Rollout line in conveyor-cards/c1.trailers (it replaces #1537), see `/tmp/a.png` and ../c1.shots/p.png, also conveyor/state/../x\n## Done when\nD1 met: x')
  [ "$(grep -c 'which is not in conveyor/state/' <<<"$o")" = 4 ] && [[ $o == *'names conveyor-cards/c1.trailers,'* && $o == *'names /tmp/a.png,'* && $o == *'names ../c1.shots/p.png,'* && $o == *'names conveyor/state/../x,'* ]] \
    && [[ $o != *'no record'* ]] || fail "outsidebad on a line with four paths outside conveyor/state/ did not name each one: $o"
  o=$(outsidebad 'DONE-OUTSIDE: no tracked file changed; the owner decided to close it')
  [[ $o == *'names no record in conveyor/state/ and no issue'* ]] || fail "outsidebad passed a DONE-OUTSIDE line with no evidence: $o"
  # #2971: a card's .trailers file named with no folder passed, as only words with a `/` were read as paths.
  o=$(outsidebad 'DONE-OUTSIDE: shortened c1.trailers and <card>.trailers:1 for #4455, as plugin 1.30.0 asks, e.g. the rollout')
  [ "$(grep -c 'which is not in conveyor/state/' <<<"$o")" = 2 ] && [[ $o == *'names c1.trailers,'* && $o == *'names card>.trailers:1,'* ]] \
    || fail "outsidebad on a line naming two .trailers files with no folder did not name each one (or named 1.30.0 or e.g): $o"
}

# #2971. Bug it catches: the engine sent a DONE-OUTSIDE line whose only file was a card's .trailers file to its review,
# which cannot read it, so each such card blocked on a NO-GO (three in 30 days). nochange() must block it before any
# review, naming the file, and must not close the issue.
t_outsidenoreview() {
  prewt 'fine' ''
  rm -f "$W/t.test.sh"; git -C "$W" show HEAD:a.txt > "$W/a.txt" || fail "a.txt is not in the worktree's commit"
  mkdir -p "$ST" && landed 7 | jq -c '.step = "picked" | .sha = "" | .card = "c7"' >> "$ST/cards.jsonl" || fail "the picked line of c7"
  jq -cn --arg r $'I shortened the trailer.\n\nDONE-OUTSIDE: shortened c7.trailers for #7' '{type: "result", is_error: false, result: $r}' > "$W.out" && : > "$W.err"
  echo "$GO" > "$STUB/review.1"
  fx_in 'cd "$R" && nochange c7 7 "$CONVEYOR_CARDS/c7" "the brief of # Issue #7:"'
  [ "$RC" = 0 ] || fail "nochange exited $RC: $(cat "$T/$CASE/run.out")"
  st 'select(.issue == 7 and .step == "blocked") | .reason' | grep -qF "the session made no change and said that it did the issue's work outside the repository, but its line names no evidence that the review can read, so it was not reviewed: The DONE-OUTSIDE line names c7.trailers, which is not in conveyor/state/" \
    || fail "nochange on 'DONE-OUTSIDE: shortened c7.trailers for #7' did not block naming the file: $(st 'select(.issue == 7) | "\(.step) \(.reason)"')"
  [ ! -e "$STUB/reviews" ] && [ ! -e "$STUB/closed" ] || fail "nochange on 'DONE-OUTSIDE: shortened c7.trailers for #7' asked a reviewer or closed issue #7"
}
