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
# settle() runs for <issue> as claim() runs it, its exit in run.out.
fitheld() { # <main's c.txt> <issue> <test file> <main's test file> [<commands before settle>]
  local i
  setup '[]'
  echo 'bash "$CONVEYOR_TEST_FILE"' > "$STUB/test-cmd"
  fx_wt 'printf "one\ncard\nthree\n" > c.txt; mkdir -p "$(dirname "'"$3"'")"; echo "grep -qx card c.txt" > "'"$3"'"' c.txt $'one\ntwo\nthree'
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
