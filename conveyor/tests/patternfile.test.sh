#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `pattern-scan file` (psfile() and spfile(), lib/patternscan.sh and lib/suiteplan.sh) and a scan that
# ends while it files: the patterns store's lock that both take (psstore() and psmark()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A full audit wave exceeds Linux's single-argument limit in spfile(). Even with issues off, the last
# edit must reach validation before any card is queued, not report a missing audit or skip the check.
t_ssotfilelargeedits() {
  setup '[]'
  local id=abcdef012345 edits=() title body n out rc
  mkdir -p "$ST/testactions" || fail "test actions folder"
  jq -cn --arg id "$id" '{id: $id, action: "ssot-audit", state: "done", cards: [range(1;41) |
    {n: ., pairId: ("duplicate-helper:" + ("0000000000000000" + tostring)[-16:]), condition: "Diverged",
     title: "Original", body: "## Done when\n- Fixed"}]}' > "$ST/testactions/$id.json" || fail "seed audit wave"
  loop control rules testissues=off >/dev/null || fail "testissues off"
  title=$(jq -nr '"€" * 200')
  body=$(jq -nr '"€" * 2400')
  for ((n=1; n<40; n++)); do
    edits+=(--edit "$n" "$title" "$body"$'\n\n## Done when\n- Fixed')
  done
  out=$(loop ssot-audit file "$id" "${edits[@]}" --edit 40 "$title" "$body" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card 40 of the SSOT audit $id has no ## Done when"*"; nothing filed"* ]] \
    || fail "large wave missed the invalid final edit ($rc): $out"
}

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

# A second filing erased a dependency on a card already filed by the first request.
t_patternfilewaves() {
  pflfix
  local f=$ST/testactions/0000000000c5.json
  jq '.cards += [.cards[0] + {n: 16, tier: "AREA-RULE", depends: [1]}]' "$f" > "$f.next" && mv "$f.next" "$f" || fail "seed dependent card"
  fx_in '. "'"$SRC"'/lib/suiteplan.sh" || exit 1
    gh_write() { printf "%s\n" "${!#}" > "$T/$CASE/body"; echo "https://github.com/o/r/issues/$issue"; }
    issue=77 psfile file 0000000000c5 --cards 1 --queue && issue=78 psfile file 0000000000c5 --cards 16 --queue'
  jq -e '([77,78] - .startSeen == []) and (.held | index(77) == null and index(78) == null)' "$ST/control.json" >/dev/null \
    || fail "confirmed prevention cards did not reach the queue: $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && grep -qF "Card 16, wave 2" "$T/$CASE/run.out" && grep -qxF "Depends on: #77" "$T/$CASE/body" \
    || fail "second request lost the wave or dependency: $(cat "$T/$CASE/run.out")"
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

# Bug it catches: psmark() and ca_mark() leaked their lock fd when flock failed, duplicated the store-update frame
# and #<n>/filedIssues jq logic, or broke ref parsing, legacy filedIssue folding, dedup, pslockfd skip, unreadable-store
# preservation, filedEvidence recording, or Open/protected-status semantics during extraction into psstoreupdate().
t_psstoreupdate() {
  setup '[]'
  local ta=$ST/testactions pid=duplicate-helper:1111111111111111
  mkdir -p "$ta" || fail "the test actions' folder could not be made"
  jq -n '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "g1", status: "filed", filedIssue: 11, target: "a.sh"}]}' > "$ta/patterns.json" \
    && jq -n '{id: "0000000000c5", action: "pattern-scan", area: "ops", patterns: [{id: "g1", signature: "sig1", match: "foo", matchGlob: "*.sh", baselinePerWeek: 2, healIds: ["h1"]}]}' > "$ta/0000000000c5.json" \
    && jq -n --arg p "$pid" '{id: "0000000000c6", action: "ssot-audit", area: "core", commit: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      findings: [{pairId: $p, summary: "dup"}], cards: [{n: 1, pairId: $p, title: "T", body: "B"}]}' > "$ta/0000000000c6.json" \
    || fail "fixtures could not be written"
  fx_in '. "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    pid="'"$pid"'"
    # 1. flock failure must close the opened lock descriptor in both psmark() and ca_mark() (no fd leak).
    badfd=""; flock() { badfd=$1; return 1; }
    psmark 0000000000c5 g1 filed "#77"; rc1=$?
    [ "$rc1" != 0 ] && [ -n "$badfd" ] && ! { : >&"$badfd"; } 2>/dev/null || { echo "psmark leaked fd $badfd (rc=$rc1)"; exit 1; }
    badfd=""; ca_mark 0000000000c6 "$pid" filed "#88"; rc2=$?
    [ "$rc2" != 0 ] && [ -n "$badfd" ] && ! { : >&"$badfd"; } 2>/dev/null || { echo "ca_mark leaked fd $badfd (rc=$rc2)"; exit 1; }
    unset -f flock
    # 2. Both callers must route through psstoreupdate().
    calls=()
    eval "orig_$(declare -f psstoreupdate)" || { echo "missing psstoreupdate"; exit 1; }
    psstoreupdate() { calls+=("$1|$2"); orig_psstoreupdate "$@"; }
    # Unreadable store is left untouched (return 1).
    printf "{bad" > "$TESTACTS/bad.json"
    psstoreupdate bad.json bad.lock "$PSEMPTY" "$PSSTOREOK" "." && { echo "accepted unreadable store"; exit 1; }
    [ "$(cat "$TESTACTS/bad.json")" = "{bad" ] || { echo "overwrote unreadable store"; exit 1; }
    # psmark(): #<n> -> number, legacy filedIssue folded, dedup on repeat, filedEvidence recorded, dismissed kept.
    psmark 0000000000c5 g1 filed "#77" && psmark 0000000000c5 g1 filed "#77" \
      && psmark 0000000000c5 g1 dismissed "accepted" && psmark 0000000000c5 g1 filed "c1-0" || { echo "psmark failed"; exit 1; }
    jq -e '\''.patterns[0] | .status == "dismissed" and .dismissReason == "accepted" and .filedIssue == "c1-0"
      and .filedIssues == [11, 77, "c1-0"]
      and ([.filedEvidence[].ref] == [77, "c1-0"])
      and (.filedEvidence[0] == {ref: 77, signature: "sig1", match: "foo", matchGlob: "*.sh", baselinePerWeek: 2, healIds: ["h1"], area: "ops"})'\'' "$TESTACTS/patterns.json" > /dev/null \
      || { echo "bad pattern store: $(cat "$TESTACTS/patterns.json")"; exit 1; }
    # ca_mark(): seeds missing store with Open->Filed and null timestamps; skips flock when pslockfd is already held.
    ca_mark 0000000000c6 "$pid" filed "#88" || { echo "ca_mark seed failed"; exit 1; }
    jq -e --arg p "$pid" '\''.findings[0] | .pairId == $p and .status == "Filed" and .filedIssue == 88 and .filedIssues == [88]
      and (.writtenAt | type == "string") and .dismissReason == null and .dismissedAt == null and .restoredAt == null
      and .landedSha == null and .landedAt == null and .verifiedSha == null and .verifiedAt == null and .verifyReason == null'\'' "$TESTACTS/ssot/findings.json" > /dev/null \
      || { echo "bad ssot seed: $(cat "$TESTACTS/ssot/findings.json")"; exit 1; }
    pslockfd=""
    { exec {pslockfd}>>"$TESTACTS/$SSOTLOCK"; } 2>/dev/null && command flock "$pslockfd" || { echo "hold pslockfd"; exit 1; }
    flock() { echo "unexpected flock while pslockfd held"; return 99; }
    ca_mark 0000000000c6 "$pid" filed "c2-0" && ca_mark 0000000000c6 "$pid" filed "#88" || { exec {pslockfd}>&-; echo "ca_mark under pslockfd failed"; exit 1; }
    { : >&"$pslockfd"; } 2>/dev/null || { echo "psstoreupdate closed caller pslockfd"; exit 1; }
    exec {pslockfd}>&-; pslockfd=""; unset -f flock
    jq -e '\''.findings[0] | .status == "Filed" and .filedIssue == 88 and .filedIssues == [88, "c2-0"]'\'' "$TESTACTS/ssot/findings.json" > /dev/null \
      || { echo "bad ssot dedup/ref: $(cat "$TESTACTS/ssot/findings.json")"; exit 1; }
    # Protected status (Dismissed) is preserved by ca_mark().
    jq '\''.findings[0].status = "Dismissed"'\'' "$TESTACTS/ssot/findings.json" > "$TESTACTS/ssot/f.tmp" && mv "$TESTACTS/ssot/f.tmp" "$TESTACTS/ssot/findings.json"
    ca_mark 0000000000c6 "$pid" filed "#99" || { echo "ca_mark on Dismissed failed"; exit 1; }
    jq -e '\''.findings[0] | .status == "Dismissed" and .filedIssue == 99 and .filedIssues == [88, "c2-0", 99]'\'' "$TESTACTS/ssot/findings.json" > /dev/null \
      || { echo "ca_mark overwrote Dismissed: $(cat "$TESTACTS/ssot/findings.json")"; exit 1; }
    printf "%s\n" "${calls[@]}"'
  [ "$RC" = 0 ] && [ "$(grep -c '^patterns.json|patterns.lock$' "$T/$CASE/run.out")" = 4 ] \
    && [ "$(grep -c '^ssot/findings.json|ssot/findings.lock$' "$T/$CASE/run.out")" = 4 ] \
    || fail "psstoreupdate contract check failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
