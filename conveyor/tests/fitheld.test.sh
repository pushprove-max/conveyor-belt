#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a card whose fitting session (settle(), lib/claim.sh) leaves no change against main: main already holds
# the card's change, and it closes as already done (mainholds(), lib/followups.sh), or the session lost the change,
# and it is blocked saying so; a main-red fix card still goes to redfix.sh rednochange() (issue 3193).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Card c7 changes line 2 of c.txt to "card" and adds <test file>, the line "grep -qx card c.txt", which passes when
# c.txt has a line "card". Main then adds <test file> as <main's test file> and changes c.txt to <main's c.txt>, which
# conflicts with the card's change at line 1. Each test file runs as itself (test.fileCommand runs $STUB/test-cmd).
# The card's build reply, kept for issue 7 as checked() keeps it (dwsave()), says D1 met with n.test.sh. The fitting
# session (session(), a stand-in: no model) takes main's c.txt, so the worktree has no change against main. Then
# settle() runs for <issue> as claim() runs it, its exit in run.out. Main holds the page docs.md too (FHDOC), which no
# case changes but fhpage's.
FHDOC=$'# Cards\n\n## Outcome\nOld text.\n\nLater text.\n\n## Other\nOther text.'
fitheld() { # <main's c.txt> <issue> <test file> <main's test file> [<commands before settle>]
  local i
  setup '[]'
  # A .py or .mjs file runs through this project's own one-file runner, .conveyor/test-file.sh, copied into main: only
  # the cases the run's list names of it run, by the names mainholds() gives them, so a name the runner cannot match
  # (a Python <class>::<name>, a JavaScript name cut at an escaped quote) runs none, as on a real host. A copy of the
  # runner's filter here would match what the stub matches, not what the runner does.
  # shellcheck disable=SC2016 # expanded when the stub runs
  printf '%s\n' 'case $CONVEYOR_TEST_FILE in' '  *.py|*.mjs) PYTHONDONTWRITEBYTECODE=1 bash .conveyor/test-file.sh "$CONVEYOR_TEST_FILE" 2>&1 ;;' \
    '  *) bash "$CONVEYOR_TEST_FILE" ;;' 'esac' > "$STUB/test-cmd"
  for i in .conveyor/test-file.sh .conveyor/test-share.sh; do cp "$SRC/../$i" "$R/$i" && git -C "$R" add -f "$i" || fail "$i could not be copied into main"; done
  fx_wt 'printf "one\ncard\nthree\n" > c.txt; mkdir -p "$(dirname "'"$3"'")"; echo "grep -qx card c.txt" > "'"$3"'"' c.txt $'one\ntwo\nthree' docs.md "$FHDOC"
  mkdir -p "$R/$(dirname "$3")" && printf '%s\n' "$1" > "$R/c.txt" && printf '%s\n' "$4" > "$R/$3" && git -C "$R" add c.txt "$3" \
    && git -C "$R" commit -qm "main holds $3 and changes c.txt" || fail "main could not move"
  i=$(jq -cn '{number: 7, title: "title 7", body: "## Done when\n- n.test.sh passes on main"}')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" iss='"'$i'"'
    dwsave "$FXWT" "$iss" "$(printf "%s\n" "## Done when" "D1 met: n.test.sh passes")"
    fastfit() { return 2; } # the fast resolver does not run: the session fits the card
    checked() { :; }
    session() { git -C "$1" show HEAD:c.txt > "$1/c.txt"; echo "{}"; }
    '"${5:-}"'
    settle c7 '"$2"' "$FXWT" "Build the issue." land "$iss"; echo "settle: $?"'
}
fhlines() { st 'select(.card == "c7") | "\(.step) \(.reason)"' | tr '\n' ,; }

# Done when 1. Bug it catches: main already held the card's change (its line "card" and n.test.sh), the session left
# no change, and the card was blocked with "left no change". Its test file passes on main and its Done-when check
# holds, so it closes as already done, its reason saying main holds its change, and issue 7 is closed.
t_fitheldclosed() {
  fitheld $'ONE\ncard\nthree' 7 n.test.sh 'grep -qx card c.txt'
  [[ $(st 'select(.card == "c7" and .step == "closed") | .reason') == "Main already holds the card's change:"*n.test.sh* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "blocked")')" ] && grep -qx 7 "$STUB/closed" \
    || fail "settle on c7 (no change after the fit; main holds n.test.sh, which passes, and the line card) did not close it as main holding its change, or did not close issue 7: $(cat "$T/$CASE/run.out") $(fhlines) closed: $(cat "$STUB/closed" 2>&1)"
}

# Done when 2. Bug it catches: a session that lost the card's change (main's c.txt has no line "card", so n.test.sh
# fails on main) was blocked with "left no change", which does not say main lacks the change; closing it would drop
# the change. It is blocked saying the change was lost, naming the test file, and not closed.
t_fitheldlost() {
  fitheld $'ONE\nmain\nthree' 7 n.test.sh 'grep -qx card c.txt'
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == "fix: the session that brought the card's change onto main lost the change"*n.test.sh* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] && [ ! -e "$STUB/closed" ] \
    || fail "settle on c7 (no change after the fit; n.test.sh fails on main) did not block it as the change lost, or closed it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# The card also changes the first paragraph of docs.md's Outcome section, "Old text.", to "The card text."; then main's
# docs.md gets <Outcome>, <Later> and <Other> as the text of the Outcome section's two paragraphs and of the Other
# section, and the fitting session takes main's docs.md too. Main holds the rest of the card's change (n.test.sh
# passes, and its saved Done-when reply cites it).
fhpage() { # <main's Outcome text> <main's Later text> <main's Other text>
  fitheld $'ONE\ncard\nthree' 7 n.test.sh 'grep -qx card c.txt' 'printf "%s\n" "# Cards" "" "## Outcome" "The card text." "" "Later text." "" "## Other" "Other text." > "$FXWT/docs.md" && git -C "$FXWT" add docs.md \
      && printf "%s\n" "# Cards" "" "## Outcome" "'"$1"'" "" "'"$2"'" "" "## Other" "'"$3"'" > docs.md && git add docs.md && git commit -qm "main changes docs.md" || exit 8
    session() { git -C "$1" show HEAD:c.txt > "$1/c.txt"; git -C "$1" show HEAD:docs.md > "$1/docs.md"; echo "{}"; }'
}

# Bug it catches: another card landed the fix and its test, with its own paragraph in place of the card's in docs.md;
# the passing test file and the saved Done-when reply closed the card, though main does not hold its page change. It is
# blocked as lost, naming docs.md, and not closed.
t_fitheldpagelost() {
  fhpage 'Main text of its own.' 'Later text.' 'Other text.'
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == "fix: the session that brought the card's change onto main lost the change"*"its page docs.md does not hold the card's change"* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] && [ ! -e "$STUB/closed" ] \
    || fail "settle on c7 (main's docs.md has its own Outcome text, not the card's) did not block it as the change lost, naming docs.md, or closed it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Bug it catches: the page check read the whole page, so main's change of another section (Other) blocked a card whose
# Outcome section main holds as the card left it. It closes as already done.
t_fitheldpageheld() {
  fhpage 'The card text.' 'Later text.' 'Other text, changed on main.'
  [[ $(st 'select(.card == "c7" and .step == "closed") | .reason') == "Main already holds the card's change:"* ]] && [ -z "$(st 'select(.card == "c7" and .step == "blocked")')" ] \
    || fail "settle on c7 (main's docs.md holds the card's Outcome section, and changes Other) did not close it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Bug it catches: the page check read the whole section, to the next heading, so main's change of a later paragraph
# under the same heading (Later) blocked a card whose own paragraph main holds. It closes as already done.
t_fitheldpagelater() {
  fhpage 'The card text.' 'Later text, changed on main.' 'Other text.'
  [[ $(st 'select(.card == "c7" and .step == "closed") | .reason') == "Main already holds the card's change:"* ]] && [ -z "$(st 'select(.card == "c7" and .step == "blocked")')" ] \
    || fail "settle on c7 (main's docs.md holds the card's paragraph, and changes the later one under Outcome) did not close it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Bug it catches: the page check cut the section right after the card's last changed line, so it never read the line
# after it; main that holds "The card text." but still has "Old text.", the line the card deletes, after it passed the
# check, and the card closed. It is blocked as lost, naming docs.md, and not closed.
t_fitheldpagekept() {
  fhkept $'The card text.\nOld text.'
}

# A new blank line can match the trailing context while main keeps the deleted line.
t_fitheldpagekeptblank() {
  fhkept $'The card text.\n\nOld text.'
}

fhkept() {
  fhpage "$1" 'Later text.' 'Other text.'
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == "fix: the session that brought the card's change onto main lost the change"*"its page docs.md does not hold the card's change"* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] && [ ! -e "$STUB/closed" ] \
    || fail "settle on c7 (main's docs.md keeps the line Old text. that the card deletes) did not block it as the change lost, naming docs.md, or closed it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Bug it catches: main moved after the card's test file passed and before the locked close, by a commit that drops the
# product fix (c.txt's line "card") but leaves n.test.sh alone; the close checked only n.test.sh, the one file its
# reason names, and closed issue 7 though its case now fails on main. bugrun() runs as it is, then main gets that
# commit, so the move comes at the weak point. It is blocked saying main changed after the check, and not closed.
t_fitheldmoved() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fitheld $'ONE\ncard\nthree' 7 n.test.sh 'grep -qx card c.txt' 'eval "$(declare -f bugrun | sed "1s/^bugrun/realbugrun/")"
    bugrun() { local rc=0; realbugrun "$@" || rc=$?; printf "ONE\nmain\nthree\n" > "$R/c.txt" && git -C "$R" commit -qam "drop the fix" || exit 8; return $rc; }'
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == *"main changed after that check"* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] && [ ! -e "$STUB/closed" ] \
    || fail "settle on c7 (n.test.sh passed, then main dropped c.txt's line card before the close) closed it, or did not block it as main changed: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Done when 2. Bug it catches: main's copy of the card's test file lacked the card's case (main wrote its own n.test.sh,
# which passes), so the card's own case never ran, yet the passing file closed the card. It is blocked as lost, naming
# the line main lacks.
t_fitheldcaselost() {
  fitheld $'ONE\ncard\nthree' 7 n.test.sh 'true'
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == "fix: the session that brought the card's change onto main lost the change"*"n.test.sh lacks a line the card adds to it: grep -qx card c.txt"* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] && [ ! -e "$STUB/closed" ] \
    || fail "settle on c7 (main's n.test.sh is \"true\", without the card's line) did not block it as the change lost, naming the line, or closed it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Done when 2. Bug it catches: the Done-when check was not part of the proof, so a card whose test file passes on main
# while its saved reply cites a file main lacks closed. It is blocked as lost, naming the Done-when check.
t_fitheldnodw() {
  fitheld $'ONE\ncard\nthree' 7 n.test.sh 'grep -qx card c.txt' 'dwsave "$FXWT" "$iss" "$(printf "%s\n" "## Done when" "D1 met: gone.txt shows it")"'
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == "fix: the session that brought the card's change onto main lost the change"*"Done-when check does not hold"*gone.txt* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] && [ ! -e "$STUB/closed" ] \
    || fail "settle on c7 (n.test.sh passes on main; the reply cites gone.txt, not on main) did not block it as the change lost, or closed it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# The card also adds test_n.py, whose class Pid holds its case test_card (passes when c.txt has a line "card") under
# the line <deco>; main holds that file with the class Other after it, whose case test_other is under the line <other>.
# Each ends in unittest.main(), which the runner's `python3 <file>` needs.
fhpy() { # <deco> <other>
  local card main pid end
  pid=$(printf '%s\n' 'import unittest' '' '' 'class Pid(unittest.TestCase):' "    $1" '    def test_card(self):' \
    '        self.assertIn("card", open("c.txt").read().split())')
  end=$(printf '%s\n' '' '' 'if __name__ == "__main__":' '    unittest.main()')
  card="$pid$end"
  main=$(printf '%s\n' "$pid" '' '' 'class Other(unittest.TestCase):' "    $2" '    def test_other(self):' '        pass')$end
  fitheld $'ONE\ncard\nthree' 7 n.test.sh 'grep -qx card c.txt' "printf '%s\n' $(printf %q "$card") > \"\$FXWT/test_n.py\" && git -C \"\$FXWT\" add test_n.py \
    && printf '%s\n' $(printf %q "$main") > test_n.py && git add test_n.py && git commit -qm 'main adds test_n.py' || exit 8"
}

# Done when 1. Bug it catches: the card's case Pid.test_card was skipped on this host (as a class that needs
# os.pidfd_open is on macOS), and the whole file passed on Other.test_other, so the card closed as already done with
# its regression never run. Only the card's case runs, it runs none, and the card is blocked naming test_n.py.
t_fitheldskipped() {
  fhpy '@unittest.skipUnless(hasattr(unittest, "no_such_name"), "not on this host")' '# runs on each host'
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == "fix: the session that brought the card's change onto main lost the change"*"test_n.py ran none of the card's own cases"* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] && [ ! -e "$STUB/closed" ] \
    || fail "settle on c7 (test_n.py passes on main, but its case Pid.test_card is skipped there) did not block it naming test_n.py, or closed it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Done when 2. Bug it catches: a refusal of any skip would block a card whose own case ran and passed on main because
# an unrelated case of the same file (Other.test_other) is skipped there. It closes as already done.
t_fitheldskipother() {
  fhpy '# runs on each host' '@unittest.skip("not on this host")'
  [[ $(st 'select(.card == "c7" and .step == "closed") | .reason') == "Main already holds the card's change:"*test_n.py* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "blocked")')" ] && grep -qx 7 "$STUB/closed" \
    || fail "settle on c7 (test_n.py's case Pid.test_card runs and passes on main; Other.test_other is skipped) did not close it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# A body edit must select the regression even when its unchanged header and unrelated passing cases are on main.
t_fitheldbody() {
  setup '[]'
  printf '%s\n' 'class Cases:' '    def test_edit(self):' '        assert True' '    def test_other(self):' '        pass' > "$R/test_n.py"
  printf '%s\n' 'test("edit", () => {' '  check();' '});' 'test("other", () => {});' > "$R/n.test.mjs"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" && git add test_n.py n.test.mjs && tree=$(git write-tree) || exit 1
    fitcases "$R" HEAD "$tree" test_n.py "$(printf "%s\n" "@@ -3 +3 @@" "-        pass" "+        assert True")" "$T/$CASE"
    fitcases "$R" HEAD "$tree" n.test.mjs "$(printf "%s\n" "@@ -2 +2 @@" "-  old();" "+  check();")" "$T/$CASE"'
  [ "$(cat "$T/$CASE/run.out")" = $'Cases::test_edit\nedit' ] || fail "wrong edited cases: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the card's JavaScript case test('the owner\'s case') was named "the owner\" (the name cut at its
# escaped quote), so the runner's exact name filter ran no case on main and the card was blocked, though its case
# passes there. Main holds n.test.mjs with another case; the card's case runs by its whole name, and the card closes.
t_fitheldjsquote() {
  local card main
  card=$(printf '%s\n' "import test from 'node:test';" "import assert from 'node:assert';" "import fs from 'node:fs';" '' \
    "test('the owner\\'s case', () => assert.ok(fs.readFileSync('c.txt', 'utf8').split('\\n').includes('card')));")
  main=$(printf '%s\n' "$card" "test('another case', () => assert.fail('only the card\\'s case runs'));")
  fitheld $'ONE\ncard\nthree' 7 n.test.sh 'grep -qx card c.txt' "printf '%s\n' $(printf %q "$card") > \"\$FXWT/n.test.mjs\" && git -C \"\$FXWT\" add n.test.mjs \
    && printf '%s\n' $(printf %q "$main") > n.test.mjs && git add n.test.mjs && git commit -qm 'main adds n.test.mjs' || exit 8"
  [[ $(st 'select(.card == "c7" and .step == "closed") | .reason') == "Main already holds the card's change:"*n.test.mjs* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "blocked")')" ] && grep -qx 7 "$STUB/closed" \
    || fail "settle on c7 (n.test.mjs's case \"the owner's case\" passes on main) did not close it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Bug it catches: a card whose only test file is a shared stub (tests/stubs/, which runs no case of its own) closed on
# that stub passing and on its Done-when check alone, neither of which shows main holds its change. It has no test
# file of its own, so it is blocked as before, with "left no change".
t_fitheldstub() {
  fitheld $'ONE\ncard\nthree' 7 tests/stubs/n.test.sh 'grep -qx card c.txt'
  [ "$(st 'select(.card == "c7" and .step == "blocked") | .reason')" = "fix: the session that brought the card's change onto main left no change" ] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] && [ ! -e "$STUB/closed" ] \
    || fail "settle on c7 (its only test file tests/stubs/n.test.sh, a shared stub; no change after the fit) did not block it with left no change, or closed it: $(cat "$T/$CASE/run.out") $(fhlines)"
}

# Done when 3. Bug it catches: a main-red fix card (issue 0, its entry in the main-red record) went past the real
# rednochange() to the check of its test files, which here passes and would close it. rednochange() takes it: its case
# still fails on main (redproof(), the run of its cases, is the stand-in), no newer card holds it, so it is blocked
# with the old reason and that result, and not closed.
t_fitheldred() {
  fitheld $'ONE\ncard\nthree' 0 n.test.sh 'grep -qx card c.txt' 'echo "{\"reds\": [{\"sha\": \"old\", \"cases\": [{\"case\": \"n.test.sh\"}], \"card\": \"c7\"}]}" > "$MAINRED"
    redproof() { echo "n.test.sh still fails on main" > "$2.unfixed"; return 2; }'
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == "fix: the session that brought the card's change onto main left no change"*"n.test.sh still fails on main"* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] \
    || fail "settle on main-red card c7 (no change after the fit; its case still fails on main) was not blocked by rednochange() with the old reason and its result: $(cat "$T/$CASE/run.out") $(fhlines)"
}
