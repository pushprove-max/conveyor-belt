#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the notes a test fix is told on its failed run (failnotes(), lib/failat.sh, in testfixprompt(),
# lib/card.sh), and the prompt a warm test fix is told (cardfailed(), lib/cardland.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testfails.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/warmfix.sh"

# Issue 2896. Bug it catches: the test fix's prompt gave only the case lines and the last 200 lines of the output, so
# an earlier file's assertion values (expected, actual) and a failed file's own output, which 250 lines of a later
# file pushed out of that end, were lost, as were the verdicts of the run on main, the files not run and the whole
# output's path. A TAP case with its values in a.test.mjs, a shell file failing with no case in b.test.sh, then 250
# lines of c.test.sh.
t_testfixnotes() {
  local w=$T/$CASE/wt p notes
  mkdir -p "$w"; cat > "$T/$CASE/cmd" <<'EOF'
echo "== a.test.mjs" | tee -a "$CONVEYOR_TEST_LOG/a.log"
printf '%s\n' 'not ok 1 - adds' '  ---' '  expected: EXPECTED-3' '  actual: ACTUAL-4' '  ...'
echo "-- FAIL a.test.mjs" >> "$CONVEYOR_TEST_LOG/a.log"
echo "== b.test.sh" | tee -a "$CONVEYOR_TEST_LOG/b.log"; echo 'B-OWN-LINE'; echo 'FAIL: B-BROKE'; echo "-- FAIL b.test.sh" >> "$CONVEYOR_TEST_LOG/b.log"
echo "== c.test.sh" | tee -a "$CONVEYOR_TEST_LOG/c.log"; seq 250 | sed 's/^/late /'; echo "-- ok c.test.sh" >> "$CONVEYOR_TEST_LOG/c.log"; exit 1
EOF
  logfails 1 | jq -c '. + {notRun: ["d.test.sh", "e.test.sh"]}' > "$T/$CASE/fails" || fail "the failures could not be read"
  ! tail -n 200 "$w.test" | grep -qE 'EXPECTED-3|B-OWN-LINE|B-BROKE' || fail "the fixture's later file did not push the earlier failures out of the last 200 lines"
  p=$(eval "$(fixpromptread)"; attemptsin() { printf '%s' "$1"; }; testfixprompt 'CARD' "$w" 1 "$(cat "$T/$CASE/fails")" '' \
    '{"verdicts":[{"case":"a.test.mjs: adds","verdict":"card"},{"case":"b.test.sh","verdict":"main"},{"case":"x.test.sh: y","verdict":"flaky"}]}')
  notes=$(sed -n '/^# What the engine read of the failures/,/^# The changed tests fail (exit 1): fix that and nothing else. The end of the test output:$/p' <<<"$p")
  [ "$(head -n 1 <<<"$notes")" = "# What the engine read of the failures (the whole test output is in $w.test):" ] \
    || fail "the notes do not start with the whole output's path, or do not come before the output's end: $p"
  grep -qx '## a.test.mjs: not ok 1 - adds' <<<"$notes" && grep -qx 'expected: EXPECTED-3' <<<"$notes" && grep -qx 'actual: ACTUAL-4' <<<"$notes" \
    || fail "the notes lack a.test.mjs's case with its expected and actual values: $notes"
  grep -qx '## b.test.sh failed, naming no case: FAIL: B-BROKE' <<<"$notes" && grep -qx 'B-OWN-LINE' <<<"$notes" \
    || fail "the notes lack b.test.sh's first FAIL: line and its own output: $notes"
  # A card verdict claims no pass on main: a test file the change adds is the card's with no run on main (verdicts()).
  grep -qx "## Each case's verdict (card: the change's own failure, as it did not fail on main or main has no such test; main: it fails on main too):" <<<"$notes" \
    || fail "the verdicts' heading does not say a card verdict may have no run on main: $notes"
  grep -qx -- '- a.test.mjs: adds: card' <<<"$notes" && grep -qx -- '- b.test.sh: main' <<<"$notes" && ! grep -q 'flaky' <<<"$notes" \
    || fail "the notes do not give the card and main verdicts alone: $notes"
  grep -qx '## The run stopped at its first failure, so these files did not run: d.test.sh, e.test.sh' <<<"$notes" || fail "the notes lack the files not run: $notes"
  # The case list keeps its form, ended by a blank line (testfails.test.sh t_testfixprompt reads it so).
  [ "$(sed -n '/^# The failing cases/,/^$/p' <<<"$p" | sed '1d;$d')" = $'- a.test.mjs: not ok 1 - adds\n- b.test.sh' ] || fail "the case list changed: $p"
}
# Issue 2896. Bug it catches: notes over FAILNOTESMAX (6,000) characters filled the prompt, or the cut lost the whole
# output's path; or a record that is empty, null or not JSON gave no path, or broke the prompt. A failed file's own
# output whose notes are 6,000 characters is kept whole; one more character cuts them to 6,000, the path first.
t_failnotescap() {
  local base n s
  eval "$(fixpromptread)"
  rec() { jq -cn --arg o "$1" '{files: [{file: "b.test.sh", cases: [], output: $o}]}'; }
  base=$(failnotes "$(rec x)" '' /p/wt.test); base=$((${#base} - 1)); n=$((6000 - base))
  s=$(failnotes "$(rec "$(printf "%0${n}d" 0)")" '' /p/wt.test)
  [ ${#s} = 6000 ] && [ "${s: -1}" = 0 ] || fail "notes of 6,000 characters were not kept whole: ${#s} characters, ending ${s: -20}"
  s=$(failnotes "$(rec "$(printf "%0$((n + 1))d" 0)")" '' /p/wt.test)
  [ ${#s} = 6000 ] && [ "${s: -1}" = … ] && [ "$(head -n 1 <<<"$s")" = '# What the engine read of the failures (the whole test output is in /p/wt.test):' ] \
    || fail "notes of 6,001 characters were not cut to 6,000 with the path kept: ${#s} characters: $(head -c 200 <<<"$s")"
  for r in '' null 'not json' '{"files":[]}' '[1,2]'; do
    s=$(failnotes "$r" "$r" /p/wt.test) && [ "$s" = '# What the engine read of the failures (the whole test output is in /p/wt.test):' ] \
      || fail "the record '$r' did not give the path alone: $s"
  done
}
# Issue 2896. Bug it catches: a test fix that resumed a warm session that did not compact (fixresume(), fixwarm(),
# lib/claudelast.sh) was told the card prompt again, as cardfailed() gave session() no delta. The real cardfailed()
# (lib/cardland.sh) on a failed run whose route is a fix round; what it reads of the run (testfails(), verdicts(),
# testroute()) and the steps around the session are stubs. The session is told the delta: the notes and the output's
# end, and not the card prompt ("brief", what the build was told).
t_testfixdelta() {
  warmfix 60000 'cl ".end -= 100"
    fixrun() {
      local c=c7 n=7 br="" wt=$1 issue="{}" sprompt=brief rc=1 sec=1 tfix=0 fixed=0 own="" go="" t out route held
      printf "%s\n" "== a.test.sh" "FAIL [one]: it broke" > "$wt.test"
      depsmissing() { :; }; voidrun() { return 1; }; testfails() { echo "{\"files\":[{\"file\":\"a.test.sh\",\"cases\":[{\"name\":\"one\",\"line\":\"FAIL [one]: it broke\"}]}]}"; }
      verdicts() { echo "{\"verdicts\":[{\"case\":\"a.test.sh: one\",\"verdict\":\"card\"}]}"; }; testroute() { [ "$1" = verdicts ] || echo fix; }
      record() { :; }; failline() { echo "{}"; }; beforemark() { cat; }; mutmark() { cat; }; testrulespass() { :; }; redbrief() { :; }
      locked() { :; }; began() { :; }; attemptkey() { :; }; testattempt() { :; }; mutsession() { echo "$7"; }; checked() { :; }
      cardfailed; [ "$go" = next ]; }' 0 testFix
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "the test fix 100 s after a build of context 60000 did not resume it: $(cat "$STUB/sessions")"
  ! grep -qx 'brief' "$STUB/brief" && grep -qx '# The changed tests fail (exit 1): fix that and nothing else. The end of the test output:' "$STUB/brief" \
    && grep -qx -- '- a.test.sh: one: card' "$STUB/brief" && [ "$(head -n 1 "$STUB/brief")" = '# The failing cases of the changed tests, each with its file and the place it failed:' ] \
    || fail "the warm test fix was not told the delta alone (the failing cases first, the notes, the output's end, no card prompt): $(cat "$STUB/brief")"
}
