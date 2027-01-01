#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the patterns store of the pattern scan (psstore() and pssnap(), lib/patternscan.sh): what a scan that
# ended done keeps of the count of each landed pattern (commitaudit.py landed()), and what the snapshot gives of it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"

# Bugs (issue 3094): psstore() kept only afterPerWeek, a rate a week, of a landed pattern's count, so the hits and
# exposed commits before and after its landing (c1) and its outcome were lost; a count the time limit ended (c2) was
# not kept as such; a pattern of no known signature (n1) kept its old rate as an estimate. And a record with only the
# old keys (o1, which this scan did not count) lost its old numbers, or showed them as a count, not an estimate. And a
# scan whose dossier has a count the time limit ended (c2) did not end done: psend(), the scan's end, which tarun()
# fails on a non-zero return, is run with the state done.
t_patternstorecount() {
  setup '[]'
  local l ta out
  l=$(printf 'a%.0s' {1..40}) ta=$ST/testactions
  mkdir -p "$ta" || fail "the test actions' folder could not be made"
  jq -n --arg l "$l" '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: ([("c1", "c2", "n1") | {id: ., status: "landed", landedSha: $l, baselinePerWeek: 2, afterPerWeek: 0.5}]
    + [{id: "o1", status: "landed", landedSha: $l, baselinePerWeek: 3, afterPerWeek: 1}])}' > "$ta/patterns.json" || fail "the store could not be written"
  jq -n --arg l "$l" '{mode: "history", landed: [{id: "c1", before: {hits: 2, exposed: 50}, after: {hits: 0, exposed: 120}, outcome: "Lower after"},
    {id: "c2", before: null, after: null, outcome: "Rate not available: time limit"}, {id: "n1", before: null, after: null, outcome: null}]
    | map(. + {landedSha: $l, baselineHealsPerWeek: null, afterHealsPerWeek: null})}' > "$ta/0000000000c1.facts" || fail "the dossier could not be written"
  : > "$ta/0000000000c1.txt" || fail "the scan's text could not be written"
  fx_in 'psend "$TESTACTS/0000000000c1.txt" "{\"id\": \"0000000000c1\", \"mode\": \"diff\"}" done > /dev/null && pssnap | jq -c .tracked'
  [ "$RC" = 0 ] || fail "the scan did not end done, or pssnap failed: $(cat "$T/$CASE/run.out")"
  out=$(jq -c '[.patterns[] | {id, before, after, outcome, signatureKnown}]' "$ta/patterns.json")
  [ "$out" = '[{"id":"c1","before":{"hits":2,"exposed":50},"after":{"hits":0,"exposed":120},"outcome":"Lower after","signatureKnown":true},{"id":"c2","before":null,"after":null,"outcome":"Rate not available: time limit","signatureKnown":true},{"id":"n1","before":null,"after":null,"outcome":null,"signatureKnown":false},{"id":"o1","before":null,"after":null,"outcome":null,"signatureKnown":null}]' ] \
    || fail "the store did not keep each count: $out"
  jq -e --arg l "$l" '. == [{id: "c1", landedSha: $l, before: {hits: 2, exposed: 50}, after: {hits: 0, exposed: 120}, outcome: "Lower after", estimate: null},
    {id: "c2", landedSha: $l, before: null, after: null, outcome: "Rate not available: time limit", estimate: null},
    {id: "o1", landedSha: $l, before: null, after: null, outcome: null, estimate: {baselinePerWeek: 3, afterPerWeek: 1}}]' "$T/$CASE/run.out" > /dev/null \
    || fail "pssnap's tracked is not each count, and o1's old rates as an estimate: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry he96665f67fe8. Bug it catches: a stop (tastop()'s TERM) that came while the scan's text was read and
# counted (psparse(), after its session ended done) set tarun()'s stopped only once that read ended, so psend() still
# kept the scan's patterns and tarun() saved the scan done. The session is a stand-in (ocrun()) that reads its prompt
# and ends; psparse() sends the TERM to tarun()'s shell as it starts, at the weak point. The scan must end stopped,
# with the store not written.
t_patternstorestop() {
  setup '[]'
  local ta=$ST/testactions r='{"id": "0000000000c3", "action": "pattern-scan", "cli": "opencode", "model": "m", "effort": "low", "mode": "diff", "state": "running"}'
  mkdir -p "$ta" "$T/$CASE/wt" || fail "the test actions' folder could not be made"
  fx_in 'ocrun() { cat > /dev/null; }; eval "ps_$(declare -f psparse)"; psparse() { kill -TERM "$me"; ps_psparse "$@"; }
    tarun '"$(printf '%q' "$r")"' "'"$T/$CASE/wt"'" prompt; jq -r .state "$TESTACTS/0000000000c3.json"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = stopped ] && [ ! -e "$ta/patterns.json" ] \
    || fail "the scan stopped while its text was read did not end stopped with no patterns kept (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$ta/patterns.json" 2>&1)"
}

# A stop delivered as the store lock becomes available must still prevent the scan from writing.
t_patternstoplock() {
  setup '[]'
  local ta=$ST/testactions r='{"id":"0000000000c3","action":"pattern-scan","cli":"opencode","model":"m","effort":"low","mode":"diff","state":"running"}'
  mkdir -p "$ta" "$T/$CASE/wt" || fail "scan folders"
  fx_in 'ocrun() { cat > /dev/null; }
    flock() {
      command flock "$@" || return
      if [ "${1:-}" = "${lock:-none}" ] && [ -n "${hv:-}" ]; then kill -TERM "$me"; fi
    }
    tarun '"$(printf '%q' "$r")"' "'"$T/$CASE/wt"'" prompt; jq -r .state "$TESTACTS/0000000000c3.json"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = stopped ] && [ ! -e "$ta/patterns.json" ] \
    || fail "scan wrote after stop at the store lock: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (issue 3258): a proposed pattern stayed proposed for good, though its target file was gone from main,
# and `pattern-scan file` still filed its card. The scan ends through the real tarun() (its session a stand-in,
# ocrun(), that gives no text): the store's proposed g1, whose target main's head lacks, must be closed with the reason
# that names the path and listed in the record's closed; p1, whose target main has, stays proposed; f1, filed with a
# gone target, keeps its status. Then `pattern-scan file` of a scan with a card for g1 must refuse it with the reason.
t_patternstoreclosed() {
  setup '[]'
  local ta=$ST/testactions head here out r='{"id": "0000000000c4", "action": "pattern-scan", "cli": "opencode", "model": "m", "effort": "low", "mode": "diff", "state": "running"}'
  mkdir -p "$ta" "$T/$CASE/wt" || fail "the test actions' folder could not be made"
  head=$(git -C "$R" rev-parse HEAD) here=$(git -C "$R" ls-files | sed -n 1p)
  [ -n "$here" ] || fail "main has no file"
  jq -n --arg h "$here" '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "g1", status: "proposed", target: "gone/lint.sh"},
    {id: "p1", status: "proposed", target: $h, severity: "P2", summary: "p one", area: null}, {id: "f1", status: "filed", target: "gone/rule.md", severity: "P2", summary: "f one", area: null}]}' > "$ta/patterns.json" || fail "the store could not be written"
  jq -n --arg h "$head" '{headSha: $h, range: "x"}' > "$ta/0000000000c4.facts" || fail "the dossier could not be written"
  fx_in 'ocrun() { cat > /dev/null; }; tarun '"$(printf '%q' "$r")"' "'"$T/$CASE/wt"'" prompt; jq -c "{state, closed}" "$TESTACTS/0000000000c4.json"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '{"state":"done","closed":[{"id":"g1","reason":"its target gone/lint.sh is no longer in the project"}]}' ] \
    || fail "the scan's record does not list g1 in closed (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(jq -c '[.patterns[] | {id, status, closedReason, at: (.closedAt | type)}]' "$ta/patterns.json")
  [ "$out" = '[{"id":"g1","status":"closed","closedReason":"its target gone/lint.sh is no longer in the project","at":"string"},{"id":"p1","status":"proposed","closedReason":null,"at":"null"},{"id":"f1","status":"filed","closedReason":null,"at":"null"}]' ] \
    || fail "the store did not close g1 alone: $out"
  # The build brief's pattern warnings (willcheck()) read a store with a closed pattern, which is not active: before,
  # the status closed failed willcheck(), so each build was blocked.
  fx_in 'willcheck c1 "{\"title\": \"t\", \"body\": \"gone/lint.sh '"$here"'\"}"'
  [ "$RC" = 0 ] && grep -q 'Pattern \[p1\]' "$T/$CASE/run.out" && ! grep -q 'Pattern \[g1\]' "$T/$CASE/run.out" \
    || fail "willcheck() did not warn of p1 alone with g1 closed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -n '{id: "0000000000c5", action: "pattern-scan", state: "done", patterns: [{id: "g1"}], cards: [{n: 1, title: "Lint it", pattern: "g1", tier: "LINT",
    target: "gone/lint.sh", proof: [], rule: null, body: "Lint it.\n\n## Done when\n- it is linted", note: null}]}' > "$ta/0000000000c5.json" || fail "the scan could not be written"
  out=$(loop pattern-scan file 0000000000c5 2>&1) && fail "pattern-scan file filed a card of the closed pattern g1: $out"
  [[ $out == *"its target gone/lint.sh is no longer in the project"* ]] || fail "pattern-scan file did not give g1's closed reason: $out"
  jq -e '.patterns[0].status == "closed"' "$ta/patterns.json" > /dev/null || fail "pattern-scan file changed g1's status: $(cat "$ta/patterns.json")"
}

# Chain (issue 3259), bug it catches: the Board's Tests route did not give a closed pattern's closedReason, so the
# Closed patterns fold could not say why the pattern left the list. A real `testaction pattern-scan` (its session the
# Tests stand-in, tasetup()) closes g1, whose target is gone; then one real collect of the Board (dashboard.sh, on one
# machine, reading the engine's snapshot) builds data.js; then GET /part?repo=p0&tab=tests, through the page server's
# own request handler (dashboard_handlers.py, on the Board's virtualenv), must answer 200 with g1 closed and its reason.
t_patternstoreroute() {
  local py=$BOARDPY web=$SRC/../.claude/scripts board=$T/$CASE/board id out
  "$py" -c 'import pyotp, segno, cryptography' 2> /dev/null || fail "the Board's virtualenv $py lacks its packages: run conveyor.sh setup"
  tasetup; : > "$STUB/ta-go"
  mkdir -p "$ST/testactions" && jq -n '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "g1", status: "proposed", target: "gone/lint.sh",
    severity: "P2", summary: "g one", area: null}]}' > "$ST/testactions/patterns.json" || fail "the store could not be written"
  id=$(loop testaction pattern-scan --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "the pattern scan did not start: $id"
  # wait_until: the scan's session runs in the background, as the Board starts one; only its record says it ended.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'" || fail "the pattern scan did not end done"
  # The Board on one machine: the host file of the checkout names the one record p0. The usage limit read
  # (dashboard_limit.py) fails at once, as in dashboard.test.sh, so the collect reads no account of this machine.
  jq -n --arg m "$R" '{host: "devbox", main: $m, records: [{repo: "p0", main: $m}]}' > "$R/conveyor/host.json" \
    && printf '#!/usr/bin/env bash\ncase "${1-}" in */dashboard_limit.py) exit 1 ;; esac\nexec %q "$@"\n' "$(command -v python3)" > "$STUB/python3" \
    && chmod +x "$STUB/python3" || fail "the Board's host file or limit stand-in could not be written"
  CONVEYOR_MAIN=$R CONVEYOR_WORKSPACES=$T/$CASE/ws CONVEYOR_SCRATCH=$T/$CASE/scratch CONVEYOR_DASHBOARD_DIR=$board CONVEYOR_HOST_OS=Linux \
    timeout "$(loadlimit 120)" bash "$web/dashboard.sh" > "$T/$CASE/collect.out" 2>&1 || fail "the Board's collect failed: $(tail -n 5 "$T/$CASE/collect.out")"
  # dashboard_handlers sets its own empty checkout. The on-demand Tests read needs the same host file as the collect.
  out=$("$py" -I -c 'import json, os, sys; sys.path.insert(0, sys.argv[1]); import dashboard_handlers as dh
dh.fresh(); jar = dh.login(trust=True, label="chain")[1]; dh.ds.FEED[0] = dh.ds.Feed(sys.argv[2])
os.environ["CONVEYOR_MAIN"] = sys.argv[3]
feed = dh.ds.FEED[0]
import time
feed.look()
path = "/part?repo=p0&tab=tests"
# The panels of the tab finish one by one, each with a new version, and the part is whole at 200.
end = time.monotonic() + 30
while True:
    version = feed.version
    r = dh.get(path, jar)
    left = end - time.monotonic()
    if r.status != 202: break
    if left <= 0: sys.exit(f"Tests part did not finish: {r.body}")
    feed.wait(version, min(left, 1))
if r.status != 200: sys.exit(f"{r.status} {r.body}")
ps = r.json()["panels"]["tests"]["data"]
print(r.status, json.dumps([x for x in ps.get("tests", {}).get("patternScan", {}).get("patterns", []) if x.get("id") == "g1"]))' "$web/__tests__" "$board" "$R" 2>&1)
  [[ $out == '200 [{'*'"status": "closed"'*'"closedReason": "its target gone/lint.sh is no longer in the project"'* ]] \
    || fail "GET /part?repo=p0&tab=tests after the scan does not give g1 closed with its closedReason: $out"
}

# One pattern card fixture for mx/a.sh, shared by t_patternstoregone and t_patternstorestale.
psmxcard() { printf '%s\n' "PATTERN: $1 | LINT | P2 | mx/a.sh | none | 1 | $1 again" 'CARD: Lint it' "FOR: $1" "PROOF: $2, $3" 'Add a lint.' ${4:+"$4"} '## Done when' '- The lint fails it.' 'END CARD'; }

# A scan silently lost valid cards after the fifteenth, along with their patterns.
t_patternallcards() {
  setup '[]'
  local ta=$ST/testactions a b n
  a=$(printf 'a%.0s' {1..40}) b=$(printf 'b%.0s' {1..40})
  mkdir -p "$ta" || fail "test actions folder"
  printf '%s\n' "$a" "$b" > "$ta/0000000000c7.shas"
  echo '{}' > "$ta/0000000000c7.facts"
  for n in {1..22}; do
    psmxcard "topic-$n" "$a" "$b"
  done > "$ta/0000000000c7.txt"
  fx_in 'psend "$TESTACTS/0000000000c7.txt" "{\"id\": \"0000000000c7\", \"mode\": \"history\"}" done'
  [ "$RC" = 0 ] && jq -e '(.cards | length) == 22 and all(.cards[]; .wave == 1) and .skipped == []' "$T/$CASE/run.out" >/dev/null \
    || fail "the scan did not keep all 22 first-wave cards: $(jq -c .skipped "$T/$CASE/run.out")"
}

# Bugs it catches (issue 3258): a scan's model could not say a known pattern no longer holds, so x-topic, for a gate
# the owner turned off, stayed proposed for good; and a closed pattern that a later scan gave again stayed closed. The
# scans end as a real one does (psend() with the state done). The first gives `GONE: x-topic | ...`: x-topic must be
# closed with that reason and listed in the record's closed; the GONE of y-topic, which that scan gives again, and of
# f1, which is filed, close neither. The GONE of x-topic is in bold: the closing ** is not part of its reason. The
# GONE of v-topic keeps the backtick that ends its reason. The GONE in the text of y-topic's card stays the card's
# text, so the card is kept and w-topic stays proposed. The second gives x-topic again with a card: it must be
# proposed, with no reason. The third has a GONE of w-topic in a comment, which the fence reader refuses: w-topic
# stays proposed, and skipped names that GONE line.
t_patternstoregone() {
  setup '[]'
  local ta=$ST/testactions a b out
  a=$(printf 'a%.0s' {1..40}) b=$(printf 'b%.0s' {1..40})
  mkdir -p "$ta" || fail "the test actions' folder could not be made"
  printf '%s\n' "$a" "$b" > "$ta/0000000000c6.shas" && echo '{}' > "$ta/0000000000c6.facts" || fail "the dossier could not be written"
  jq -n '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "x-topic", status: "proposed", target: "mx/a.sh"},
    {id: "y-topic", status: "proposed", target: "mx/b.sh"}, {id: "f1", status: "filed", target: "mx/c.sh"},
    {id: "u-topic", status: "proposed", target: "mx/u.sh"},
    {id: "v-topic", status: "proposed", target: "mx/v.sh"}, {id: "w-topic", status: "proposed", target: "mx/w.sh"}]}' > "$ta/patterns.json" || fail "the store could not be written"
  { psmxcard y-topic "$a" "$b" 'GONE: w-topic | an example in a card'
    # A literal backtick in a code span used to leave the closing ** in the reason.
    printf '%s\n' '**GONE: x-topic | the gate is turned off**' 'GONE: y-topic | gone too' 'GONE: f1 | filed and gone' 'GONE: v-topic | the project removed `mx/v.sh`' \
      '**GONE: u-topic | the parser no longer accepts `` ` ``**'; } > "$ta/0000000000c6.txt"
  fx_in 'psend "$TESTACTS/0000000000c6.txt" "{\"id\": \"0000000000c6\", \"mode\": \"history\"}" done'
  [ "$RC" = 0 ] && [ "$(jq -c '[.closed, (.cards | length)]' "$T/$CASE/run.out")" = '[[{"id":"x-topic","reason":"the gate is turned off"},{"id":"v-topic","reason":"the project removed `mx/v.sh`"},{"id":"u-topic","reason":"the parser no longer accepts `` ` ``"}],1]' ] \
    || fail "the scan's record does not list x-topic, v-topic and u-topic alone in closed, with y-topic's card kept (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(jq -c '[.patterns[] | [.id, .status, .closedReason, (.closedAt | type)]] | sort' "$ta/patterns.json")
  [ "$out" = '[["f1","filed",null,"null"],["u-topic","closed","the parser no longer accepts `` ` ``","string"],["v-topic","closed","the project removed `mx/v.sh`","string"],["w-topic","proposed",null,"null"],["x-topic","closed","the gate is turned off","string"],["y-topic","proposed",null,"null"]]' ] \
    || fail "the store did not close x-topic, v-topic and u-topic alone with the reasons of their GONE lines: $out"
  psmxcard x-topic "$a" "$b" > "$ta/0000000000c6.txt"
  fx_in 'psend "$TESTACTS/0000000000c6.txt" "{\"id\": \"0000000000c6\", \"mode\": \"history\"}" done > /dev/null'
  out=$(jq -c '.patterns[] | select(.id == "x-topic") | [.status, .closedReason, .closedAt]' "$ta/patterns.json")
  [ "$RC" = 0 ] && [ "$out" = '["proposed",null,null]' ] || fail "the scan that gave x-topic again did not set it proposed with no reason (exit $RC): $out"
  printf '%s\n' '<!--' 'GONE: w-topic | hidden in a comment' '-->' > "$ta/0000000000c6.txt"
  fx_in 'psend "$TESTACTS/0000000000c6.txt" "{\"id\": \"0000000000c6\", \"mode\": \"history\"}" done'
  out=$(jq -c '.patterns[] | select(.id == "w-topic") | .status' "$ta/patterns.json")
  [ "$RC" = 0 ] && [ "$out" = '"proposed"' ] && jq -e '.closed == [] and any(.skipped[]; .line == 2 and (.why | startswith("GONE: the fence reader")))' "$T/$CASE/run.out" > /dev/null \
    || fail "a GONE line in a comment the fence reader refuses closed w-topic, or was not skipped (exit $RC, w-topic $out): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (issue 3258): a proposed pattern that no scan gave again for weeks stayed proposed for good. The scans
# end as a real one does (psend() with the state done), at a fixed clock (CONVEYOR_NOW). s15, last written 15 days
# before, must stay proposed after a scan with --diff and one with --area, and be closed by the history scan of every
# file and both sources, with the reason "not found again by the scan of <date>", and listed in its closed; s13, last
# written 13 days before, stays proposed; o1, with no time the store wrote it, stays proposed and takes this scan's
# time; f1, filed 15 days before, keeps its status.
# Bugs it catches too (review of issue 3258, self-heals h0e854b9849f1): a history scan whose record has no source (queued before --source, which
# psfacts() reads as a scan of the commits alone) closed s15 though it could not check its self-heals; a full scan
# of both sources that gave s15 again with a card, in a text that ends with a comment the fence reader refuses, kept
# no card and closed s15; and an incremental (watermark SHA) or windowed (7d) scan closed s15 even though older
# commit-backed proof lies outside the scanned range. Only a whole-history scan (since "all") may close s15.
t_patternstorestale() {
  setup '[]'
  local ta=$ST/testactions now=1765497600 out a b
  a=$(printf 'a%.0s' {1..40}) b=$(printf 'b%.0s' {1..40})
  mkdir -p "$ta" && echo '{}' > "$ta/0000000000c7.facts" && : > "$ta/0000000000c7.txt" && echo '{}' > "$ta/0000000000c8.facts" \
    && printf '%s\n' "$a" "$b" > "$ta/0000000000c8.shas" || fail "the scan could not be written"
  { psmxcard s15 "$a" "$b"; printf '%s\n' '<!-- a note -->'; } > "$ta/0000000000c8.txt" || fail "the scan's text could not be written"
  jq -n --argjson n "$now" '($n - 15 * 86400 | todate) as $a | ($n - 13 * 86400 | todate) as $b
    | {watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "s15", status: "proposed", writtenAt: $a},
      {id: "s13", status: "proposed", writtenAt: $b}, {id: "o1", status: "proposed"}, {id: "f1", status: "filed", writtenAt: $a}]}' > "$ta/patterns.json" \
    || fail "the store could not be written"
  fx_in 'export CONVEYOR_NOW='"$now"'; for r in "{\"mode\": \"diff\"}" "{\"mode\": \"history\", \"area\": \"mx\", \"since\": \"all\"}" "{\"mode\": \"history\", \"since\": \"all\"}" \
      "{\"mode\": \"history\", \"source\": \"both\", \"since\": \"'"$a"'\"}" "{\"mode\": \"history\", \"source\": \"both\", \"since\": \"7d\"}" \
      "{\"mode\": \"history\", \"source\": \"both\", \"since\": \"all\", \"id\": \"0000000000c8\"}" "{\"mode\": \"history\", \"source\": \"both\", \"since\": \"all\"}"; do
      r=$(jq -c "{id: \"0000000000c7\"} + ." <<<"$r") && psend "$TESTACTS/$(jq -r .id <<<"$r").txt" "$r" done | jq -c .closed || exit 1; done'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'[]\n[]\n[]\n[]\n[]\n[]\n[{"id":"s15","reason":"not found again by the scan of 2025-12-12"}]' ] \
    || fail "the scans with --diff, --area, no source, incremental/windowed --since or a text the fence reader refuses did not leave s15, or the whole-history scan of both sources did not list s15 alone in closed (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(jq -c '[.patterns[] | [.id, .status, .closedReason, .writtenAt]]' "$ta/patterns.json")
  [ "$out" = '[["s15","closed","not found again by the scan of 2025-12-12","2025-11-27T00:00:00Z"],["s13","proposed",null,"2025-11-29T00:00:00Z"],["o1","proposed",null,"2025-12-12T00:00:00Z"],["f1","filed",null,"2025-11-27T00:00:00Z"]]' ] \
    || fail "the full history scan did not close s15 alone, or o1 did not take the scan's time: $out"
}

# Bug it catches (issue 3261): a scan whose prompt named proposed patterns as known, and which did not give one of them
# again, kept it proposed for good, with no card and no reason. A real `testaction pattern-scan` (its session the Tests
# stand-in, tasetup(), whose answer gives a-topic alone) must close b-topic with the reason "the newest scan did not
# find it again" and a closedAt, keep a-topic proposed and f-topic filed, and keep proposed c-topic, which another
# scan wrote after this scan's prompt was made (a closure from the store at the scan's end would close it). Then the
# scan's end (psend()) on a text that gives b-topic again sets it proposed with no reason; the end of that full scan's
# record as failed leaves b-topic proposed, and so does a real scan of the whole history with --area tests and the same answer. Last, a done scan of
# the whole history (since all) of the commits alone, whose text the fence reader refuses (a comment), closes b-topic too: the issue makes no exception.
t_patternstoreknown() {
  local ta id c1 c2 out
  tasetup
  ta=$ST/testactions
  c1=$(git -C "$R" rev-parse HEAD) && c2=$(git -C "$R" rev-parse -q --verify HEAD~1) || fail "main has fewer than 2 commits"
  pscard() { printf '%s\n' "PATTERN: $1 | LINT | P2 | tests/x.test.sh | none | 1 | $1 again" 'CARD: Lint it' "FOR: $1" "PROOF: $c1, $c2" 'Add a lint.' '## Done when' '- The lint fails it.' 'END CARD'; }
  mkdir -p "$ta" && pscard a-topic > "$STUB/ta-last" && { pscard a-topic; pscard b-topic; } > "$T/$CASE/ab.txt" \
    && jq -n '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [
      {id: "a-topic", status: "proposed", tier: "LINT", severity: "P2", target: "tests/x.test.sh", summary: "a", area: null},
      {id: "b-topic", status: "proposed", tier: "LINT", severity: "P2", target: "tests/x.test.sh", summary: "b", area: null},
      {id: "f-topic", status: "filed", tier: "LINT", severity: "P2", target: "tests/x.test.sh", summary: "f", area: null}]}' > "$ta/patterns.json" \
    || fail "the store or the scan's answer could not be written"
  id=$(loop testaction pattern-scan --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "the pattern scan did not start: $id"
  # wait_until: the scan's session runs in the background and holds on $STUB/ta-go; its arguments file says it has
  # its prompt, so the known list is made. Then another scan's pattern goes into the store, and the session goes on.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ta/$id.json'" || fail "the pattern scan's session did not start"
  jq '.patterns += [{id: "c-topic", status: "proposed", tier: "LINT", severity: "P2", target: "tests/x.test.sh", summary: "c", area: null}]' \
    "$ta/patterns.json" > "$T/$CASE/st.json" && mv "$T/$CASE/st.json" "$ta/patterns.json" && : > "$STUB/ta-go" || fail "c-topic could not be added"
  # wait_until: only the scan's record says it ended.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "the pattern scan did not end done"
  out=$(jq -c '[.patterns[] | [.id, .status, .closedReason, (.closedAt | type)]] | sort' "$ta/patterns.json")
  [ "$out" = '[["a-topic","proposed",null,"null"],["b-topic","closed","the newest scan did not find it again","string"],["c-topic","proposed",null,"null"],["f-topic","filed",null,"null"]]' ] \
    || fail "the full scan that gave a-topic alone did not close b-topic alone with its reason: $out; the scan: $(cat "$ta/$id.json")"
  fx_in 'psend "'"$T/$CASE/ab.txt"'" "$(cat "$TESTACTS/'"$id"'.json")" done > /dev/null'
  out=$(jq -c '.patterns[] | select(.id == "b-topic") | [.status, .closedReason]' "$ta/patterns.json")
  [ "$RC" = 0 ] && [ "$out" = '["proposed",null]' ] || fail "a scan that gave b-topic again did not set it proposed with no reason (exit $RC): $out"
  # The full scan's own record (no --area, no --diff), so only the failed state can keep b-topic proposed.
  fx_in 'psend "$STUB/ta-last" "$(cat "$TESTACTS/'"$id"'.json")" failed > /dev/null'
  out=$(jq -c '.patterns[] | select(.id == "b-topic") | [.status, .closedReason]' "$ta/patterns.json")
  [ "$RC" = 0 ] && [ "$(tarec "$id" .area)" = null ] && [ "$out" = '["proposed",null]' ] \
    || fail "the end of a full scan that failed closed b-topic (exit $RC, area $(tarec "$id" .area)): $out"
  # Of the whole history (--since all), so only its --area can keep b-topic proposed.
  id=$(loop testaction pattern-scan --area tests --since all --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "the --area scan did not start: $id"
  # wait_until: only the scan's record says it ended.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "the --area scan did not end done"
  out=$(jq -c '.patterns[] | select(.id == "b-topic") | [.status, .closedReason]' "$ta/patterns.json")
  [ "$(tarec "$id" .area)" = tests ] && [ "$(tarec "$id" .since)" = all ] && [ "$out" = '["proposed",null]' ] \
    || fail "a done scan of the whole history with --area tests closed b-topic (area $(tarec "$id" .area), since $(tarec "$id" .since)): $out"
  { cat "$STUB/ta-last"; echo '<!-- a note -->'; } > "$T/$CASE/note.txt" || fail "the refused text could not be written"
  fx_in 'psend "'"$T/$CASE/note.txt"'" "$(jq -c ".area = null | .since = \"all\" | .source = \"commits\"" "$TESTACTS/'"$id"'.json")" done > /dev/null'
  out=$(jq -c '.patterns[] | select(.id == "b-topic") | [.status, .closedReason]' "$ta/patterns.json")
  [ "$RC" = 0 ] && [ "$out" = '["closed","the newest scan did not find it again"]' ] \
    || fail "a done scan of the commits alone, whose text the fence reader refused, did not close b-topic (exit $RC): $out"
}

# Bug it catches (issue 3264): a scan with no options after an earlier scan reads only the commits since that scan,
# yet the rule of issue 3261 closed each known proposed pattern it did not give again, so a scan of 2 commits closed
# all the proposed patterns. A first real scan (of the whole history) leaves its record and the store's watermark;
# then main gets 2 more commits, which a-topic's card cites as proof. Real `testaction pattern-scan` runs, each from a
# store of proposed a-topic and b-topic with that earlier scan and watermark, and an answer that gives a-topic alone:
# with no options (the 2 new commits) and with --since 7d, the scan updates a-topic's summary and b-topic
# stays proposed; with --since all, b-topic is closed with the reason "the newest scan did not find it again". A scan
# with no options whose answer holds a GONE line for b-topic closes it with that line's reason.
t_patternstoresince() {
  local ta c1 c2 w et eid x out got=''
  tasetup
  ta=$ST/testactions
  pscard() { printf '%s\n' 'PATTERN: a-topic | LINT | P2 | tests/x.test.sh | none | 1 | a again' 'CARD: Lint it' 'FOR: a-topic' "PROOF: $c1, $c2" \
    'Add a lint.' '## Done when' '- The lint fails it.' 'END CARD'; }
  c1=$(git -C "$R" rev-parse HEAD) && c2=$(git -C "$R" rev-parse -q --verify HEAD~1) || fail "main has fewer than 2 commits"
  mkdir -p "$ta" && : > "$STUB/ta-go" && pscard > "$STUB/ta-last" || fail "the earlier scan's answer could not be written"
  eid=$(loop testaction pattern-scan --model claude:m:low 2>&1) && [[ $eid =~ ^[0-9a-f]{12}$ ]] || fail "the earlier scan did not start: $eid"
  # wait_until: the scan's session runs in the background; only its record says it ended.
  wait_until "[ \"\$(tarec $eid .state)\" = done ]" "cat '$ta/$eid.json' '$ta/$eid.err'" || fail "the earlier scan did not end done"
  w=$(jq -r '.watermarkSha | strings' "$ta/patterns.json") && et=$(jq -r '.lastScanAt | strings' "$ta/patterns.json") && [ "$w" = "$c1" ] \
    || fail "the earlier scan did not set the watermark to $c1: $w"
  for x in 1 2; do echo "echo $x" > "$R/tests/x.test.sh" && git -C "$R" commit -qam "change $x" || fail "commit $x could not be made"; done
  c1=$(git -C "$R" rev-parse HEAD) && c2=$(git -C "$R" rev-parse HEAD~1) || fail "the new commits could not be read"
  # Require the new summary because the store fills in writtenAt even when the scan drops a-topic.
  psrun() {
    local x=$1 id; shift
    { pscard; [ -z "$x" ] || echo "$x"; } > "$STUB/ta-last" \
      && jq -n --arg w "$w" --arg e "$eid" --arg t "$et" '{watermarkSha: $w, lastScanId: $e, lastScanAt: $t, patterns: [
        {id: "a-topic", status: "proposed", tier: "LINT", severity: "P2", target: "tests/x.test.sh", summary: "a", area: null},
        {id: "b-topic", status: "proposed", tier: "LINT", severity: "P2", target: "tests/x.test.sh", summary: "b", area: null}]}' > "$ta/patterns.json" \
      || fail "the store or the scan's answer could not be written"
    id=$(loop testaction pattern-scan "$@" --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "the pattern scan $* did not start: $id"
    # wait_until: the scan's session runs in the background; only its record says it ended.
    wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "the pattern scan $* did not end done"
    printf '%s %s\n' "$(tarec "$id" .since)" "$(jq -c '[(.patterns[] | select(.id == "a-topic" and .summary == "a again") | .writtenAt | type)] + [.patterns[] | select(.id == "b-topic") | .status, .closedReason]' "$ta/patterns.json")"
  }
  out=$(psrun '') && got+="$out"$'\n'
  out=$(psrun 'GONE: b-topic | the lint landed') && got+="$out"$'\n'
  out=$(psrun '' --since 7d) && got+="$out"$'\n'
  out=$(psrun '' --since all) && got+="$out"
  [ "$got" = "$w [\"string\",\"proposed\",null]
$w [\"string\",\"closed\",\"the lint landed\"]
7d [\"string\",\"proposed\",null]
all [\"string\",\"closed\",\"the newest scan did not find it again\"]" ] \
    || fail "a scan of the commits since the last scan or of 7 days closed b-topic or did not give a-topic, or a GONE line or a scan of the whole history did not close b-topic: $got"
}

# A stopped or failed second window must neither publish the first nor charge for it again.
t_patternwindows() {
  local ta head base i id
  tasetup
  ta=$ST/testactions
  head=$(git -C "$R" rev-parse HEAD)
  base=$(git -C "$R" rev-parse HEAD~1)
  mkdir -p "$ta" && jq -n '{patterns: ([range(101) | {id: ("topic-" + tostring), status:"proposed",
    tier:"LINT", summary:"known", target:"tests/x.test.sh"}] + [{id:"accepted",status:"dismissed"}])}' > "$ta/patterns.json" || fail "known topics"
  { psmxcard topic-100 "$head" "$base"; psmxcard topic-0 "$head" "$base"; } > "$STUB/answer1"
  {
    for i in {0..25}; do psmxcard "topic-$i" "$head" "$base"; done
    psmxcard accepted "$head" "$base"
    psmxcard topic-bad "$head" 1234567
  } > "$STUB/answer2"
  printf '%s\n' "$ta" > "$STUB/actions"
  # stub: the reviewer must stop the real action or return an exit code on a chosen window.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
prompt=$(cat)
[[ $prompt =~ Review\ window\ ([0-9]+)\ of\ 2 ]] || exit 7
n=${BASH_REMATCH[1]}
[[ $prompt == *"topic-$((200 - 100*n)) | LINT | tests/x.test.sh | known"* ]] || exit 8
# A full page of known topics must not hide the owner's dismissal from the reviewer.
[[ $prompt == *"do not propose them, or a card for them, again: accepted."* ]] || exit 9
echo "$n" >> "$STUB/windows"
if [ "$n" = 2 ]; then
  jq -se 'any(.[]; .id == "topic-100" and .summary == "topic-100 again")' "$PWD.rv/reviewed.jsonl" >/dev/null || exit 10
  case $(cat "$STUB/mode") in
    stop) kill -TERM "$(jq -r 'select(.state=="running") | .pid' "$(cat "$STUB/actions")"/*.json)"; exit 1 ;;
    timeout) exit 124 ;;
    fail)
      [[ $prompt == *'"mode":"diff"'* ]] || exit 8
      echo '{"type":"result","is_error":true,"result":"quota exceeded"}'
      exit 0 ;;
  esac
fi
jq -cn --rawfile t "$STUB/answer$n" '{type:"assistant",message:{content:[{type:"text",text:$t}]}}'
EOF
  scanwindows() {
    local mode=$1 state=$2
    shift 2
    echo "$mode" > "$STUB/mode"
    if [ "$1" != --continue ]; then set -- --model claude:m:low --source commits "$@"; fi
    id=$(loop testaction pattern-scan "$@" 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "start $mode: $id"
    # wait_until: only the background action can publish its final state after the reviewer exits.
    wait_until "jq -e '.end != null' '$ta/$id.json' >/dev/null" "cat '$ta/$id.err'" || fail "$mode did not end"
    [ "$(tarec "$id" .state)" = "$state" ] || fail "$mode: $(head -c 700 "$ta/$id.json") $(tail -c 400 "$ta/$id.err")"
    if [ "$state" != done ]; then
      jq -e '.reviewed == 1 and .remaining == 1 and .canContinue and .partialReason != null' "$ta/$id.json" >/dev/null &&
        jq -e '.watermarkSha == null and .lastScanId == null and all(.patterns[]; .status != "closed")' "$ta/patterns.json" >/dev/null ||
        fail "$mode lost progress or published partial coverage"
    fi
  }
  scanwindows stop stopped --since all
  scanwindows timeout 'timed out' --continue "$id"
  scanwindows fail failed --diff "$head"
  jq -e '.partialReason | contains("quota_exceeded")' "$ta/$id.json" >/dev/null &&
    [ "$(cat "$ta/$id.shas")" = "$head" ] || fail "the diff lost its scope or failed to report the quota hold"
  scanwindows ok done --since all
  [ "$(paste -sd, "$STUB/windows")" = 1,2,2,1,2,2 ] || fail "scope reused or reviewed twice: $(cat "$STUB/windows")"
  jq -e '.reviewed == .total and .remaining == 0 and (.canContinue | not) and
    (.patterns | length) == 27 and (.cards | length) == 27 and ([.cards[].n] | unique | length) == 27
    and any(.patterns[]; .id == "topic-100") and any(.patterns[]; .id == "topic-25") and all(.patterns[]; .id != "accepted" and .id != "topic-bad")' "$ta/$id.json" >/dev/null &&
    jq -e --arg h "$head" '.watermarkSha == $h and any(.patterns[]; .id == "topic-0" and .status == "proposed")
      and any(.patterns[]; .id == "accepted" and .status == "dismissed")' "$ta/patterns.json" >/dev/null ||
    fail "resumed scan lost valid proposals, duplicated cards or accepted dismissed or invalid proof"
}
