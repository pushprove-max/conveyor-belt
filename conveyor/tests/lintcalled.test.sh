#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Both lintyes cases run a card to its policy stop, retry it and run it through landing.
# Engine cases: a change of a lint policy file that the card's issue names (or the issue it comes from) needs no
# owner's yes (lintcalled(), conveyor/lib/lint.sh), at the landing gate (cardready(), lib/cardland.sh) and after a fast
# merge (settle(), lib/claim.sh); a policy file it does not name stops as before. So too one that the caller of
# `land-branch --lint-policy yes` approved (landbranch(), lib/lane.sh). A card approved after that stop goes on from
# the step after it (resumeplan(), lib/card.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branch.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/loopstdb.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/rerun.sh"

# Main with issue #7 whose body is <body> (and the issues <more json>, one object a line), a pack whose lint policy is
# .conveyor/lint-traps.sh and .lintrc, and card c7's worktree ($FXWT) with <change> staged.
calledsetup() { # <body> <change> [<more json>]
  setup "$(jq -cs . <(issue 7 2026-01-01 | jq -c --arg b "$1" '.body = $b') <(printf '%s' "${3:-}"))"
  tune '.lint = {commands: [{files: ["*.txt"], run: "true"}], policy: [".conveyor/lint-traps.sh", ".lintrc"]}'
  # The fixture's .gitignore leaves .conveyor/ out: the traps file and the pack are added by force, and once tracked
  # their edits stage (a card's change of the pack's lint field is policy too).
  echo old > "$R/.conveyor/lint-traps.sh" && git -C "$R" add -f .conveyor/lint-traps.sh .conveyor/project.json || fail "main's .conveyor/lint-traps.sh"
  fx_wt "$2" .lintrc old
}
# A read-only main checkout blocked lint's new blobs and the builder's own index updates.
t_lintbuilder() {
  calledsetup 'Edit a.txt' :
  mkdir "$STUB/stage"
  # stub: run the brief's lint command and stage a new blob inside the builder sandbox.
  printf '%s\n' > "$STUB/stage/claude" '#!/usr/bin/env bash' 'echo edited > edited.txt' \
    'bash "$ENGINE" lint && git add edited.txt'
  chmod +x "$STUB/stage/claude"
  fx_in 'export ENGINE=$HERE/conveyor.sh PATH=$STUB/stage:$PATH
    builder "$FXWT" prompt m medium "" claude'
  [ "$RC" = 0 ] && [ "$(git -C "$FXWT" show :edited.txt)" = edited ] \
    || fail "builder could not lint and stage edited.txt ($RC): $(cat "$T/$CASE/run.out" "$FXWT.err" 2>&1)"
}
# The split line of card c1 that split #5, filing its part #6, and, given <card>, that card as a part of #5 with no
# GitHub issue (its entry in the cards record, as splitcards(), lib/slices.sh, writes it).
splitof5() { # [<card>]
  jq -cn '{card: "c1", issue: 5, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: {verdict: "split", filed: [6]}}' >> "$ST/cards.jsonl" || return 1
  [ -n "${1:-}" ] || return 0
  mkdir -p "$ST/testactions" && jq -cn --arg c "$1" '{cards: [{card: $c, parent: 5, label: "Split part of #5"}]}' > "$ST/testactions/cards.json"
}
# The landing gates, cardready(), as card() calls them after a GO review of card c7 that shows no visible change, for
# the issue json in $STUB/<file> (issue #7 of $STUB/issues.json by default; number 0 makes it a card with no issue).
# block() prints `blocked: <reason>`, a card that passes every gate prints `ready`, in $T/$CASE/run.out.
readygate() { # [<file>] [picked]
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'c=c7 wt=$FXWT vis=no from="" heldto="" fromk=$STUB
    if [ "'"${2:-}"'" = picked ]; then CARDQUEUE=$(jq -c "map(select(.state != \"CLOSED\"))" "$STUB/issues.json") || exit 1; fi
    if [ -n "'"${1:-}"'" ]; then issue=$(jq -c . "$STUB/'"${1:-}"'"); else issue=$(jq -c ".[0]" "$STUB/issues.json"); fi; n=$(jq -r .number <<<"$issue")
    vrule=on; yesrule || vrule=off; nyes=$(jq -r "$SEE"" approvals" <<<"$issue")
    seen=none ybase="" inh="" yesfrom="" tsess="" msg=m pro="[]" last="" waitsec=0 mainsec=0 br="" sprompt=""
    block() { echo "blocked: $4"; }
    rm -f "$wt.body" "$wt.ready"; cardready; [ ! -e "$wt.ready" ] || echo ready'
}
readied() { sed -n 's/^blocked: //p; /^ready$/p' "$T/$CASE/run.out"; }
CALLED='conveyor: card c7: lint policy: called for by the issue: .conveyor/lint-traps.sh'
STOPPED="lint policy: needs Dana's yes: it changes lint policy:"

# Bug (#3014): a card whose issue asks for a change of .conveyor/lint-traps.sh stopped for the owner's yes, and again
# after a fix round changed the file once more (a new hash). It lands with no stop and the record line, in each round.
t_lintcalled() {
  calledsetup 'Add a trap check to `.conveyor/lint-traps.sh`.' 'echo t1 >> .conveyor/lint-traps.sh'
  readygate
  [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    || fail "a change of the lint policy file its issue names did not go on with the record line: $(cat "$T/$CASE/run.out")"
  # A fix round edits the file again: the policy diff has a new hash, and still needs no yes.
  (cd "$FXWT" && echo t2 >> .conveyor/lint-traps.sh && git add -A) || fail "the fix round's edit of .conveyor/lint-traps.sh"
  readygate
  [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    || fail "after a fix round changed the named policy file again, the card stopped or gave no record line: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a body that does not name the policy file let the change through with no yes. It stops, and the
# reason names the file.
t_lintcallednot() {
  calledsetup 'Add a trap check to the lint.' 'echo t1 >> .conveyor/lint-traps.sh'
  readygate
  [ "$(readied)" = "$STOPPED .conveyor/lint-traps.sh" ] \
    || fail "a policy change its issue does not name did not stop for the yes naming the file: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: one named policy file freed the whole change, or the stop's reason named the called-for file too. A
# change of two policy files, one named, stops with only the other in its reason.
t_lintcalledtwo() {
  calledsetup 'Add a trap check to .conveyor/lint-traps.sh.' 'echo t1 >> .conveyor/lint-traps.sh; echo strict >> .lintrc'
  readygate
  [ "$(readied)" = "$STOPPED .lintrc" ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    || fail "a change of a named and an unnamed policy file did not stop for the unnamed one alone: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a split part's own body does not name the file, only its parent #5 does; the part read only its own
# body and stopped. It takes the name from the issue it was split from.
t_lintcalledslice() {
  calledsetup 'body of 7' 'echo t1 >> .conveyor/lint-traps.sh' "$(issue 5 2026-01-01 | jq -c '.body = "Add a check to .conveyor/lint-traps.sh"')"
  splitof5 c7 && jq -cn '{number: 0, title: "part of 5", labels: [], milestone: null, body: "Follow-up of #5: slice 1 of 2. Conveyor card c1 split #5 under the rule Split large issues.\n\n## Done when\n- the check is built"}' > "$STUB/slice.json" \
    || fail "the split line of #5 or its part could not be written"
  readygate slice.json
  [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    || fail "a split part whose parent names the policy file stopped for the yes: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the owner wrote a line above a split part's note; the pick reads the note on any line of the part's
# own text (snapshot/upnext/ splitwait), but sliceparent() (lib/paths.sh) read only the first line, so the part lost its
# parent #5, which names the policy file, and stopped for the yes.
t_lintcalledsliceprose() {
  calledsetup 'body of 7' 'echo t1 >> .conveyor/lint-traps.sh' "$(issue 5 2026-01-01 | jq -c '.body = "Add a check to .conveyor/lint-traps.sh"')"
  splitof5 c7 && jq -cn '{number: 0, title: "part of 5", labels: [], milestone: null, body: "Do this part first.\n\nFollow-up of #5: slice 1 of 2. Conveyor card c1 split #5 under the rule Split large issues.\n\n## Done when\n- the check is built"}' > "$STUB/slice.json" \
    || fail "the split line of #5 or its part could not be written"
  readygate slice.json
  [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    || fail "a split part with a line above its note stopped for the yes its parent's text gives: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: sliceget() (lib/paths.sh) read the parent #5 once any card had split it, never asking whether the
# split made this part, so an issue that only claims to be a slice of #5 took #5's name of the policy file and skipped
# the stop: #9, which the split did not file, and card c7 with no issue and no part entry. #6, which it filed, goes on.
t_lintcallednotpart() {
  calledsetup 'body of 7' 'echo t1 >> .conveyor/lint-traps.sh' "$(issue 5 2026-01-01 | jq -c '.body = "Add a check to .conveyor/lint-traps.sh"')"
  splitof5 || fail "the split line of #5 could not be written"
  local n
  for n in 9 0 6; do
    jq -cn --argjson n "$n" '{number: $n, title: "part of 5", labels: [], milestone: null, body: "Follow-up of #5: slice 1 of 2. Conveyor card c1 split #5 under the rule Split large issues.\n\n## Done when\n- the check is built"}' > "$STUB/slice.json" \
      || fail "the claimed part #$n could not be written"
    readygate slice.json
    if [ "$n" = 6 ]; then
      [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" || fail "part #6, which the split of #5 filed, stopped for the yes: $(cat "$T/$CASE/run.out")"
    else
      [ "$(readied)" = "$STOPPED .conveyor/lint-traps.sh" ] \
        || fail "issue #$n, which only claims to be a slice of #5, took the name from #5 and did not stop for the yes: $(cat "$T/$CASE/run.out")"
    fi
  done
}

# Bug (review E3): the part's body and its parent's were joined before they were read, so a part naming
# .conveyor/project.json and a parent with the word lint freed a change of the pack's lint field. One body must name
# both.
t_lintcalledfield() {
  calledsetup 'body of 7' "jq '.lint.policy += [\"x.cfg\"]' .conveyor/project.json > p.new && mv p.new .conveyor/project.json" \
    "$(issue 5 2026-01-01 | jq -c '.body = "Improve the lint output."')"
  splitof5 c7 && jq -cn '{number: 0, title: "part of 5", labels: [], milestone: null, body: "Follow-up of #5: slice 1 of 2. Conveyor card c1 split #5 under the rule Split large issues.\n\nUpdate .conveyor/project.json settings."}' > "$STUB/slice.json" \
    || fail "the split line of #5 or its part could not be written"
  readygate slice.json
  [ "$(readied)" = "$STOPPED .conveyor/project.json" ] \
    || fail "a lint field change whose pack path and word lint are in two bodies did not stop for the yes: $(cat "$T/$CASE/run.out")"
  # Control: the part's own body naming both frees it, so the stop above is the split of the two words alone.
  jq '.body += " Add a lint policy entry."' "$STUB/slice.json" > "$STUB/slice.new" && mv "$STUB/slice.new" "$STUB/slice.json" || fail "the part's body"
  readygate slice.json
  [ "$(readied)" = ready ] && grep -qxF 'conveyor: card c7: lint policy: called for by the issue: .conveyor/project.json' "$T/$CASE/run.out" \
    || fail "a part whose body names the pack and the word lint stopped for the yes: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a review follow-up of #5 read only its own body, which does not name the file, and stopped. It takes
# the name from the issue it follows up, a GitHub issue and a card with no issue alike, once the records show that a
# card of #5 filed it.
t_lintcalledfollowup() {
  calledsetup 'Follow-up to #5 (Conveyor card c1). Fix the finding below.' 'echo t1 >> .conveyor/lint-traps.sh' \
    "$(issue 5 2026-01-01 | jq -c '.body = "Add a check to .conveyor/lint-traps.sh"')"
  # Bug (review E1): an issue's opening line is only a claim. With no record that a card of #5 filed #7, #7 borrowed
  # #5's text and skipped the stop.
  readygate
  [ "$(readied)" = "$STOPPED .conveyor/lint-traps.sh" ] \
    || fail "an issue that only claims to follow up #5, with no filed line, did not stop for the yes: $(cat "$T/$CASE/run.out")"
  jq -cn '{card: "c1", issue: 5, step: "filed", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", followups: [7]}' >> "$ST/cards.jsonl" \
    || fail "the filed line of #5 could not be written"
  readygate
  [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    || fail "the follow-up issue #7 that a card of #5 filed did not take the name from #5: $(cat "$T/$CASE/run.out")"
  # The same follow-up as a card with no issue: its entry in the cards record names #5 as its parent.
  jq -cn '{number: 0, title: "follow-up of 5", labels: [], milestone: null, body: "Follow-up to #5 (Conveyor card c1). Fix the finding below."}' > "$STUB/fu.json" \
    || fail "the follow-up card of #5 could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'mkdir -p "${TACARDS%/*}" && jq -cn "{cards: [{card: \"c7\", parent: 5, label: \"Review follow-up of #5\"}]}" > "$TACARDS"'
  [ "$RC" = 0 ] || fail "the cards record could not be written: $(cat "$T/$CASE/run.out")"
  readygate fu.json
  [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    || fail "a follow-up card with no issue whose parent names the policy file stopped for the yes: $(cat "$T/$CASE/run.out")"
}

# A picked follow-up lost the lint file its parent named when the parent closed and left the open queue.
t_lintcalledclosed() {
  local body='Add a check to .conveyor/lint-traps.sh'
  calledsetup 'Follow-up to #5 (Conveyor card c0-5).' 'echo t1 >> .conveyor/lint-traps.sh' \
    "$(issue 5 2026-01-01 | jq -c --arg b "$body" '.body = $b')"
  landed 5 '[7]' >> "$ST/cards.jsonl" || fail "record follow-up #7"
  readygate '' picked
  [ "$(readied)" = ready ] && [ ! -e "$STUB/viewed" ] && [ ! -e "$STUB/issue-asked" ] ||
    fail "queued #5 blocked #7 or asked GitHub: $(cat "$T/$CASE/run.out")"
  jq '.[1].state = "CLOSED"' "$STUB/issues.json" > "$STUB/new" && mv "$STUB/new" "$STUB/issues.json" || fail "close #5"
  readygate '' picked
  [ "$(readied)" = ready ] || fail "owner-opened closed #5 blocked #7: $(cat "$T/$CASE/run.out")"
  jq '.[1].authorAssociation = "NONE" | .[1].author = "outside"' "$STUB/issues.json" > "$STUB/new" &&
    mv "$STUB/new" "$STUB/issues.json" || fail "set outside author of #5"
  readygate '' picked
  [ "$(readied)" = "$STOPPED .conveyor/lint-traps.sh" ] || fail "unapproved #5 let #7 through: $(cat "$T/$CASE/run.out")"
  mkdir -p "$ST/released-bodies" && printf '%s' "$body" > "$ST/released-bodies/5.md" && printf 'title 5' > "$ST/released-bodies/5.title" &&
    jq --arg s "$(printf '%s' "$body" | p_sha256)" '.released["5"] = {at: "2026-11-01T00:00:00Z", sum: $s}' "$ST/control.json" > "$STUB/new" &&
    mv "$STUB/new" "$ST/control.json" || fail "release #5"
  readygate '' picked
  [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" ||
    fail "closed released #5 lost its lint file for #7: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (review E4): a split part of #5 with no issue files its follow-up #7 on a filed line under issue 0,
# so the search of #5's records missed it and #7 stopped for a yes the policy file named in #5 frees.
t_lintcalledfupart() {
  calledsetup 'Follow-up to #5 (Conveyor card c2). Fix the finding below.' 'echo t1 >> .conveyor/lint-traps.sh' \
    "$(issue 5 2026-01-01 | jq -c '.body = "Add a check to .conveyor/lint-traps.sh"')"
  jq -cn '{card: "c2", issue: 0, step: "filed", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", followups: [7]}' >> "$ST/cards.jsonl" \
    || fail "the filed line of card c2 could not be written"
  # With no entry that makes c2 a part of #5, its filed line does not link #7 to #5.
  readygate
  [ "$(readied)" = "$STOPPED .conveyor/lint-traps.sh" ] \
    || fail "a follow-up filed by a card with no issue and no parent took the name from #5: $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'mkdir -p "${TACARDS%/*}" && jq -cn "{cards: [{card: \"c2\", parent: 5, label: \"Part 1 of #5\"}]}" > "$TACARDS"'
  [ "$RC" = 0 ] || fail "the cards record could not be written: $(cat "$T/$CASE/run.out")"
  readygate
  [ "$(readied)" = ready ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    || fail "the follow-up #7 that a split part of #5 filed did not take the name from #5: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a path quoted in a fenced code block (a log, a command's output) counted as the issue calling for
# the file. Named only there, the change stops for the yes. Review E2: a fence opened on a list item's line was missed.
t_lintcalledfence() {
  calledsetup $'The lint run says:\n\n```\n.conveyor/lint-traps.sh:3: T2\n```\n\n- ```\n  .conveyor/lint-traps.sh:4: T2\n  ```\n\nFix the code.' 'echo t1 >> .conveyor/lint-traps.sh'
  readygate
  [ "$(readied)" = "$STOPPED .conveyor/lint-traps.sh" ] \
    || fail "a policy file named only in a fenced block freed the change of the yes: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a path only in a fenced block inside a quote (`> ```` lines, code on GitHub) was read as text, so it
# freed the change of the yes. The fence reader refuses such a body: it names nothing, and the change stops.
t_lintcalledquote() {
  calledsetup $'The lint run says:\n\n> ```\n> .conveyor/lint-traps.sh:3: T2\n> ```\n\nFix the code.' 'echo t1 >> .conveyor/lint-traps.sh'
  readygate
  [ "$(readied)" = "$STOPPED .conveyor/lint-traps.sh" ] \
    || fail "a policy file named only in a quoted fenced block freed the change of the yes: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: after a fast merge with main the policy diff has a new hash, and settle() stopped for the yes even
# when the issue names the file. It goes on with the record line.
t_lintcalledfit() {
  calledsetup 'Set .conveyor/lint-traps.sh to strict.' 'echo strict > .conveyor/lint-traps.sh'
  landed 7 | jq -c '.card = "c7" | .step = "picked"' >> "$ST/cards.jsonl"
  echo main > "$R/.conveyor/lint-traps.sh" && git -C "$R" commit -qam "main sets the traps file" || fail "main's change of the traps file"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck=""
    packget lint l && ph=$(lintpolicy "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" "$l") && ph=$(head -n 1 <<<"$ph") && [ -n "$ph" ] || exit 7
    judgeon() { echo true; }
    judgecall() { jq -cn "{\"1\": \"main\nstrict\"}" > "$1.judge"; } # judgecall: the stub judge merges both sides
    settle c7 7 "$FXWT" "Build the issue." land "$(jq -c ".[0]" "$STUB/issues.json")"; echo "settle: $?"'
  grep -q '^conveyor: card c7: the fast resolver merged its conflicts with main' "$T/$CASE/run.out" \
    || fail "the fast resolver did not merge the card's traps file with main's: exit $RC: $(cat "$T/$CASE/run.out")"
  [ "$(tail -n 1 "$T/$CASE/run.out")" != 'settle: 1' ] && grep -qxF "$CALLED" "$T/$CASE/run.out" \
    && [ -z "$(st 'select(.card == "c7" and .step == "blocked") | .reason')" ] \
    || fail "the merged change of the named policy file stopped for the yes: $(cat "$T/$CASE/run.out")"
}

# Bug (#3014): a hand branch the owner ordered had no way to give the yes to its lint policy change, so its card
# stopped after its review said go. `land-branch <branch> --lint-policy yes` lands it with no stop and the record line,
# also after a fix round changes the file again; the same call with no flag stops. Through land-branch and the real
# card(), as the flag is read at the call and must reach the landing gate after the fix round.
t_lintcalledland() {
  branchsetup; linkset '{".lintrc": ["a.test.sh"]}' # the change runs the stub test file
  tune '.lint = {commands: [{files: ["*.txt"], run: "true"}], policy: [".lintrc"]}'
  echo old > "$R/.lintrc" && git -C "$R" add .lintrc && git -C "$R" commit -qm "main's lint config" || fail "main's .lintrc"
  lane nolint .lintrc strict && lane yeslint .lintrc strict || fail "the branches that change .lintrc"
  echo "$GO" > "$STUB/review.1"
  out=$(loop land-branch nolint 2>&1) && fail "land-branch with no flag landed a lint policy change: $out"
  [ "$(st 'select(.step == "blocked") | .reason')" = "$STOPPED .lintrc" ] \
    || fail "land-branch with no flag did not stop for the yes naming .lintrc: $(st 'select(.step == "blocked")') $out"
  # The flag's card: a NO-GO, a fix session that changes .lintrc again (a new policy hash), then a GO.
  echo "$NOGO" > "$STUB/review.2"; echo "$GO" > "$STUB/review.3"; echo 'echo stricter >> .lintrc' > "$STUB/build"
  out=$(loop land-branch yeslint --lint-policy yes 2>&1) || fail "land-branch --lint-policy yes did not land: $out"
  [ "$(cat "$R/.lintrc")" = $'strict\nstricter' ] && grep -qxF "conveyor: card $(newest): lint policy: approved at land-branch: .lintrc" <<<"$out" \
    || fail "the flag's card did not land the fix round's .lintrc with the record line: $(cat "$R/.lintrc") $out"
}

# rerunsetup's main (helpers/rerun.sh: the test files a.test, b.test and c.test) with a pack whose lint policy is
# .lintrc, and #7's build, which changes a.test and .lintrc; #7's body does not name .lintrc. A first loop run passes
# the card's tests and its review and stops for the owner's yes; then the yes (an approval line in #7's body) and
# `retry 7`.
yesstop() {
  rerunsetup; echo old > "$R/.lintrc"; git -C "$R" add .lintrc || fail "main's .lintrc"; rerunfiles
  printf 'l%s\n' 1 2 3 4 5 6 7 8 > "$R/a.test" && git -C "$R" commit -qam "a.test of eight lines" || fail "main's a.test"
  tune '.lint = {commands: [{files: ["*.txt", "*.test"], run: "true"}], policy: [".lintrc"]}'
  # The change is of its own test file (a.test) alone with .lintrc: its changed tests run before its review
  # (pretest(), lib/cardland.sh: a run marked before "review", not the Test step) on its whole selection, and $STUB/pretests has the fixture's command run its tests
  # there (filemode(), lib.sh).
  echo 'echo more >> a.test; echo new > .lintrc' > "$STUB/build"; : > "$STUB/pretests"
  # loop: the stop comes after a whole card's path (its tests, its review, the landing gate) that the yes resumes from
  loop run 1 > "$T/$CASE/run1.out" 2>&1 || fail "the first run exited non-zero"
  [[ $(st 'select(.step == "blocked") | .reason') == "lint policy: needs "*"it changes lint policy: .lintrc" ]] \
    && [ "$(cat "$STUB/n" 2>&1)" = 1 ] && [ "$(ran 1)" = "one two" ] && [ "$(st 'select(.step == "review") | .result')" = GO ] \
    || fail "#7 did not stop for the yes to its change of .lintrc after one test run and a review: $(ran 1): $(st '"\(.step) \(.result) \(.reason)"' | tr '\n' ,)"
  yesapprove
  jq -e 'any(.[]; .number == 7 and (.body | contains("Visible change approved:") | not))' "$ST/issues.json" >/dev/null \
    || fail "the saved list did not have #7 from before the approval"
  loopstdb retry 7 > /dev/null || fail "the retry of #7 exited non-zero"
}
yesapprove() {
  jq -c '.[0].body += "\n\nVisible change approved: o, 2026-01-03 (Board user o)"' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "the approval line"
}
# A read in flight put back the unapproved body. Even after a fresh read, an older turn must pass over #7 for #8.
t_retryread() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'asked > "$STUB/old" && record c7 7 picked ok && record c7 7 blocked blocked'
  [ "$RC" = 0 ] || fail "could not block #7: $(cat "$T/$CASE/run.out")"
  yesapprove
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'old=$(cat "$STUB/old")
    ( queueissues() { bash "$HERE/conveyor.sh" retry 7 >&2 && echo "$old"; }
      asked >/dev/null ) || exit 2
    issuequeue=1
    jq -e "map(.number) == [8]" "$ISSUES" && [[ $(locked pick "" "" "$old") == c*-8\ 8\ false ]] || exit 3
    asked >/dev/null && jq -e "any(.[]; .number == 7 and (.body | contains(\"Visible change approved:\")))" "$ISSUES" || exit 4
    locked pick "" "" "$old"'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "picked") | .issue')" = 8 ] \
    || fail "retry during a read did not leave #8 ready ahead of stale #7 (exit $RC): $(cat "$T/$CASE/run.out")"
}
# The records of #7's card after the yes (`retry` takes the stopped card's lines out of the records): <step> <reason>,
# one a line.
yeslines() { st 'select(.issue == 7 and .step != "blocked") | "\(.step) \(.reason)"'; }

# Bug (#3014): a card approved after its lint policy stop ran its Test step and its review again, though main had
# changed none of its files: about an hour for a change already tested and reviewed. It lands from the kept patch with
# no review, and its tests' passes stand: the test command does not run again. Nor does lint: its pass from before the
# stop stands (a lint line after the yes was the review gate running lint again on the unchanged change).
t_lintyesresume() {
  yesstop
  # loop: the resumed card's whole path from the yes to its landing, which steps it runs and which it does not
  loop run 1 > "$T/$CASE/run2.out" 2>&1 || fail "the run after the yes exited non-zero"
  [ "$(yeslines | grep -c '^lint ')" = 0 ] || fail "the approved card ran lint again though main changed none of its files: $(yeslines | tr '\n' '|')"
  [[ $(yeslines | sed -n 's/^worktree //p') == "landing from the kept patch of card "*": no build and no review" ]] \
    && [ "$(yeslines | grep -c '^review ')" = 0 ] && grep -q '^landed ' <<<"$(yeslines)" \
    || fail "the approved card did not land from its kept patch with no review: $(yeslines | tr '\n' '|')"
  [ "$(cat "$STUB/n")" = 1 ] || fail "the approved card ran its tests again (run $(cat "$STUB/n"): $(ran 2)) though main changed none of its files"
}

# Bug it catches: a card approved after its stop kept every pass from before it, though main changed a file of its
# change (its test file a.test, far from the card's lines) since: a pass on the old main stood for the new one. Its
# Test step runs a.test again on main as it is now.
t_lintyesmainmoved() {
  yesstop
  sed -i.bak 's/^l1$/main/' "$R/a.test" && rm "$R/a.test.bak" && git -C "$R" commit -qam "main changes a.test" || fail "main's change of a.test"
  # loop: the resumed card's whole path from the yes to its landing, which steps it runs and which it does not
  loop run 1 > "$T/$CASE/run2.out" 2>&1 || fail "the run after the yes exited non-zero"
  [ "$(ran 2)" = "one two" ] && grep -q '^landed ' <<<"$(yeslines)" \
    || fail "the approved card did not run a.test again after main changed it, or did not land: $(ran 2): $(yeslines | tr '\n' '|')"
  # a.test is a file lint reads (*.test): the lint pass from before the stop no longer stands, and lint runs again.
  grep -q '^lint ' <<<"$(yeslines)" || fail "the approved card kept its lint pass though main changed a.test, a file lint reads: $(yeslines | tr '\n' '|')"
}

# Bug caught: card edits to push.ci in .conveyor/project.json bypassed Lint check approval.
t_lintcalledpushci() {
  calledsetup 'Update settings.' "jq '.push.ci = [\"Gate\"]' .conveyor/project.json > p.new && mv p.new .conveyor/project.json"
  readygate
  [ "$(readied)" = "$STOPPED .conveyor/project.json" ] \
    || fail "an unauthorized push.ci edit did not stop for approval: $(cat "$T/$CASE/run.out")"
  # Mentioning .conveyor/project.json and push.ci in one body frees a push.ci-only edit.
  jq '.[0].body = "Update .conveyor/project.json to add push.ci."' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"
  readygate
  [ "$(readied)" = ready ] && grep -qxF 'conveyor: card c7: lint policy: called for by the issue: .conveyor/project.json' "$T/$CASE/run.out" \
    || fail "a push.ci edit named in the issue stopped for approval: $(cat "$T/$CASE/run.out")"
}

# Bug caught: editing both lint and push.ci bypassed approval when the issue body named only push.ci.
t_lintcalledpushciboth() {
  calledsetup 'Update .conveyor/project.json to add push.ci.' "jq '.push.ci = [\"Gate\"] | .lint.policy += [\"x.cfg\"]' .conveyor/project.json > p.new && mv p.new .conveyor/project.json"
  readygate
  [ "$(readied)" = "$STOPPED .conveyor/project.json" ] \
    || fail "editing both lint and push.ci bypassed approval when only push.ci was named: $(cat "$T/$CASE/run.out")"
}
