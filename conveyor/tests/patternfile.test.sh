#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `pattern-scan file` (psfile() and spfile(), lib/patternscan.sh and lib/suiteplan.sh) and a scan that
# ends while it files: the patterns store's lock that both take (psstore() and psmark()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The fixture of the two cases below: a patterns store with g1 proposed for gone/lint.sh, a file main does not have;
# a done scan 0000000000c5 with one card for g1; and the dossier of a running diff scan 0000000000c4 ($PFLSCAN) on
# main's head, whose end (tarun(), psstore()) closes g1 if it is still proposed then.
PFLSCAN='{"id": "0000000000c4", "action": "pattern-scan", "cli": "opencode", "model": "m", "effort": "low", "mode": "diff", "state": "running"}'
pflfix() {
  setup '[]'
  local ta=$ST/testactions
  mkdir -p "$ta" "$T/$CASE/wt" || fail "the test actions' folder could not be made"
  jq -n '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "g1", status: "proposed", target: "gone/lint.sh"}]}' > "$ta/patterns.json" \
    && jq -n --arg h "$(git -C "$R" rev-parse HEAD)" '{headSha: $h, range: "x"}' > "$ta/0000000000c4.facts" \
    && jq -n '{id: "0000000000c5", action: "pattern-scan", state: "done", patterns: [{id: "g1"}], cards: [{n: 1, title: "Lint it", pattern: "g1", tier: "LINT",
      target: "gone/lint.sh", proof: [], rule: null, body: "Lint it.\n\n## Done when\n- it is linted", note: null}]}' > "$ta/0000000000c5.json" \
    || fail "the store, the dossier or the scan could not be written"
}

# Bug it catches (issue 3258): a scan that ended while `pattern-scan file` filed a card closed the card's pattern
# between the check and the filing: the issue was filed all the same, and psmark() then set the closed pattern filed.
# What must stay true: a pattern a scan closed gets no card filed, and a pattern filed is never closed under it. The
# other writer is the scan's end (tarun(), psstore()), run for real at the weak point: GitHub's create (gh_write, a
# stand-in) runs it whenever the store's lock is free, as a scan that ended then would. It must find the lock held, so
# the scan, run after the filing, finds g1 filed: it closes nothing, and the store keeps g1 filed as #77.
t_patternfilelock() {
  pflfix
  # The engine that fx_in loads has no spfile(): the pattern-scan command (commands/testaction.sh) loads it so.
  fx_in '. "'"$SRC"'/lib/suiteplan.sh" || exit 1; pflrec='"$(printf '%q' "$PFLSCAN")"' pflwt="'"$T/$CASE/wt"'"; ocrun() { cat > /dev/null; }
    gh_write() { ! flock -n "$TESTACTS/patterns.lock" true || { tarun "$pflrec" "$pflwt" prompt > /dev/null 2>&1; : > "$pflwt.ended"; }; echo "https://github.com/o/r/issues/77"; }
    psfile file 0000000000c5; [ -e "$pflwt.ended" ] || tarun "$pflrec" "$pflwt" prompt > /dev/null 2>&1
    jq -c "{state, closed}" "$TESTACTS/0000000000c4.json"; jq -c "[.patterns[] | {id, status, filedIssue}]" "$TESTACTS/patterns.json"'
  [ "$RC" = 0 ] && [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = '{"state":"done","closed":[]} [{"id":"g1","status":"filed","filedIssue":77}] ' ] \
    || fail "a scan closed g1 while its card was filed, or the card was not filed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (issue 3258): the check of a card read the store before the store's lock was taken, so a scan that
# ended between that read and the lock closed the pattern and its card was filed all the same. The other writer, the
# scan's end (tarun(), psstore()), runs for real at that weak point: a stand-in for flock runs it once just before
# pscardok() waits on the lock of its descriptor ($pslockfd). The check must read the store after it holds the lock, so
# it finds g1 closed: no issue is created (gh_write, a stand-in, is not called), the command fails with the reason, and
# the store keeps g1 closed.
t_patternfilelockread() {
  pflfix
  # The engine that fx_in loads has no spfile(): the pattern-scan command (commands/testaction.sh) loads it so.
  fx_in '. "'"$SRC"'/lib/suiteplan.sh" || exit 1; pflrec='"$(printf '%q' "$PFLSCAN")"' pflwt="'"$T/$CASE/wt"'"; ocrun() { cat > /dev/null; }
    flock() { [ -z "$pslockfd" ] || [ "$1" != "$pslockfd" ] || [ -e "$pflwt.ended" ] || { : > "$pflwt.ended"; tarun "$pflrec" "$pflwt" prompt > /dev/null 2>&1; }; command flock "$@"; }
    gh_write() { : > "$pflwt.filed"; echo "https://github.com/o/r/issues/77"; }
    psfile file 0000000000c5; echo "exit $? ended $([ -e "$pflwt.ended" ] && echo y) filed $([ -e "$pflwt.filed" ] && echo y)"
    jq -c "[.patterns[] | {id, status, closedReason}]" "$TESTACTS/patterns.json"'
  [ "$RC" = 0 ] && [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = 'exit 1 ended y filed  [{"id":"g1","status":"closed","closedReason":"its target gone/lint.sh is no longer in the project"}] ' ] \
    && grep -q 'which a scan closed: its target gone/lint.sh is no longer in the project' "$T/$CASE/run.out" \
    || fail "a scan that closed g1 just before its card's check took the lock did not stop the filing (exit $RC): $(cat "$T/$CASE/run.out")"
}
