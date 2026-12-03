#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: how `conveyor.sh heals batch` packs the entries of the self-heals list into cards of at most
# HEALSBATCHMAX (healsgroups(), lib/heals.sh): entries close together in one file, and an entry of a source file with
# those of the test files the pack's test map gives it, share a card.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A case's main whose pack's test map (test.map, as .conveyor/engine-areas.json's lines) maps lib/a.sh to
# tests/a.test.sh and tests/b.test.sh, and has lib/shared.sh in an area of tests all (a shared source, which the map
# gives no test of its own), then the entries <jq> writes, each of area:engine from the ended card c5, on the
# self-heals list. The map has 3000 more areas, so the sources it gives are over the 128 KiB Linux takes in one
# argument: given to jq as an argument, the batch lost every pair and line cluster on a project's real map.
packlist() { # <jq that writes {id, time, finding} objects>
  setup '[]'
  { printf '%s\n' '{"area": "a", "file": "lib/a.sh"}' '{"area": "a", "test": "tests/a.test.sh"}' '{"area": "a", "test": "tests/b.test.sh"}' \
      '{"area": "s", "file": "lib/shared.sh"}' '{"area": "s", "tests": "all"}'
    jq -cn 'range(3000) | ({area: "b\(.)", file: "lib/filler/b\(.)/source.sh"}, {area: "b\(.)", test: "tests/filler/b\(.).test.sh"})'; } > "$R/areas.json"
  [ "$(wc -c < "$R/areas.json")" -gt 131072 ] || fail "the case's test map is not over 128 KiB: $(wc -c < "$R/areas.json") bytes"
  tune '.test.map = "areas.json"'
  jq -cn "$1"' | . + {card: "c5", issue: 5, repo: "r", area: "area:engine", why: "it heals", effect: "self-heals", from: "review"}' >> "$ST/selfheals.jsonl"
}
batchof() { jq -rs --arg i "$1" 'map(objects | select(.id == $i) | .batched) | .[0] // "none"' "$ST/selfheals.jsonl"; } # <id>: the card it went into

# Bug (issue 1922): a batch cut a file's entries by the order they leave the list alone, so two findings 20 lines apart
# in one function went to two cards. Here <file> holds findings at lines 10, 30 and 60 and 9 others far from them
# (lines 200 to 1000); line 30 leaves the list last, so a cut by that order put it on the second card and line 10 on
# the first. Lines 10, 30 and 60 are one run (each within 40 lines of the one before), so they share the first card.
linecase() { # <file>
  local out
  packlist '({id: "h-l10", time: "2026-11-01T00:00:00Z", finding: "[P2] '"$1"':10 a late poll"},
    {id: "h-l30", time: "2026-11-28T00:00:00Z", finding: "[P2] '"$1"':30 a late poll"},
    {id: "h-l60", time: "2026-11-02T00:00:00Z", finding: "[P2] '"$1"':60 a late poll"},
    (range(1; 10) | {id: "h-f\(.)", time: "2026-11-0\(. + 2 | if . > 9 then 9 else . end)T0\(.):00:00Z", finding: "[P2] '"$1"':\(. * 100 + 100) a slow redraw"}))'
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch of 12 entries of $1 failed: $out"
  [ "$(batchof h-l10)" != none ] && [ "$(batchof h-l10)" = "$(batchof h-l30)" ] && [ "$(batchof h-l30)" = "$(batchof h-l60)" ] \
    || fail "heals batch of $1:10, :30 and :60 with 9 entries at lines 200 to 1000 did not put lines 10, 30 and 60 on one card: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl") ($out)"
}
t_healspackline() { linecase lib/a.sh; }
# Bug (review of issue 1922): the map's sources alone were read as the files it names, so a shared source (an area of
# tests all, which mapread() lists in shared, not in sources) had its lines cut by leave order as before.
t_healspackshared() { linecase lib/shared.sh; }
# Bug (review of issue 1922): no case had a cluster of more than HEALSBATCHMAX, so a cut of an oversized cluster by
# leave order passed. Here lib/a.sh holds one run of 12 entries at lines 10 to 120, each 10 lines from the one before,
# and the higher the line the sooner it leaves. A cut by line order puts lines 10 to 100 on one card and 110 and 120 on
# another; a cut by leave order put lines 120 to 30 on one card and 20 and 10 on the other. The entries reach the list
# in neither order (110 and 100 first, then 10 to 90, then 120). Bug it catches: with no sort by line, the list order
# put line 110 on the card of ten and line 100 on the card of two.
t_healspackbigcut() {
  local out
  packlist '(11, 10, range(1; 10), 12) | {id: "h-b\(. * 10)", time: "2026-11-\(13 - . | if . < 10 then "0\(.)" else "\(.)" end)T00:00:00Z", finding: "[P2] lib/a.sh:\(. * 10) a late poll"}'
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch of lib/a.sh:10 to :120 failed: $out"
  [ "$(batchof h-b10)" != none ] && [ "$(batchof h-b10)" = "$(batchof h-b100)" ] && [ "$(batchof h-b110)" != none ] \
    && [ "$(batchof h-b110)" = "$(batchof h-b120)" ] && [ "$(batchof h-b100)" != "$(batchof h-b110)" ] \
    || fail "heals batch of one run of lib/a.sh:10 to :120, line 120 leaving first, did not cut it by line into lines 10 to 100 and lines 110 and 120: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl") ($out)"
}

# Bug (issue 1922): a finding in a source file and one in its mapped test file went to their own groups, so when 9
# entries of other files leave the list between them, the source file's entry went to the second card and its test
# file's to the first. They are one group, the source file's entry first, and share the first card. The test file's
# entry leaves first, so a pairing that let it be a group of its own before its source took it fails here too.
t_healspackpair() {
  local out
  packlist '{id: "h-tst", time: "2026-11-01T00:00:00Z", finding: "[P2] tests/a.test.sh:7 the poll case waits too long"},
    {id: "h-src", time: "2026-11-28T00:00:00Z", finding: "[P2] lib/a.sh:5 a late poll"},
    (range(1; 10) | {id: "h-o\(.)", time: "2026-11-0\(.)T12:00:00Z", finding: "[P2] other/o\(.).sh:1 a slow redraw"})'
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch of lib/a.sh:5, tests/a.test.sh:7 and 9 entries of other/ failed: $out"
  [ "$(batchof h-src)" != none ] && [ "$(batchof h-src)" = "$(batchof h-tst)" ] \
    || fail "heals batch with the test map lib/a.sh -> tests/a.test.sh did not put h-src (lib/a.sh:5) and h-tst (tests/a.test.sh:7) on one card: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl") ($out)"
  jq -rs 'map(select(.title | contains("(1 of 2,"))) | .[0].body' "$STUB/filed" | grep -oE 'list entry h-(src|tst)' | tr '\n' ' ' | grep -qxF 'list entry h-src list entry h-tst ' \
    || fail "heals batch: the first card's body does not list the source file's entry h-src before its test file's h-tst: $(jq -rs 'map(.body)' "$STUB/filed" | head -c 2000)"
}

# Bug (review of issue 1922): a group of more than HEALSBATCHMAX was cut between its clusters in order, so with 9 close
# entries of lib/a.sh, 2 of tests/a.test.sh (leaving first) and 1 of tests/b.test.sh, the 2 did not fit beside the 9
# and the 1 went with the 2: cards of 9 and 3. Each cluster goes to the first part it fits in: the 1 joins the 9.
t_healspackfit() {
  local out
  packlist '(range(1; 10) | {id: "h-s\(.)", time: "2026-11-1\(.)T00:00:00Z", finding: "[P2] lib/a.sh:\(.) a late poll"}),
    {id: "h-a1", time: "2026-11-01T00:00:00Z", finding: "[P2] tests/a.test.sh:1 a slow case"},
    {id: "h-a2", time: "2026-11-02T00:00:00Z", finding: "[P2] tests/a.test.sh:2 a slow case"},
    {id: "h-b1", time: "2026-11-03T00:00:00Z", finding: "[P2] tests/b.test.sh:1 a slow case"}'
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch of lib/a.sh:1 to :9, tests/a.test.sh:1, :2 and tests/b.test.sh:1 failed: $out"
  [ "$(batchof h-s1)" != none ] && [ "$(batchof h-s1)" = "$(batchof h-b1)" ] && [ "$(batchof h-a1)" != "$(batchof h-s1)" ] \
    || fail "heals batch of lib/a.sh:1 to :9 (mapped to tests/a.test.sh and tests/b.test.sh), tests/a.test.sh:1, :2 and tests/b.test.sh:1 did not put tests/b.test.sh's entry on lib/a.sh's card of 10: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl") ($out)"
}

# Bug (self-heals list entry h0be8c300bbf8): lib/a.sh's first cluster to leave took every mapped test file's cluster,
# so with 10 entries of lib/a.sh at lines 10 to 19 (leaving first), 9 at lines 100 to 108, 2 of tests/a.test.sh and
# 1 of tests/b.test.sh, the 1 went with the 2 (a card of 3), though it fits beside the later 9. The clusters of
# tests/a.test.sh and tests/b.test.sh fit beside no source cluster or the 9 alone: the 1 joins the 9.
t_healspacklater() {
  local out
  packlist '(range(0; 10) | {id: "h-s\(.)", time: "2026-11-01T0\(.):00:00Z", finding: "[P2] lib/a.sh:\(10 + .) a late poll"}),
    (range(0; 9) | {id: "h-n\(.)", time: "2026-11-2\(.)T00:00:00Z", finding: "[P2] lib/a.sh:\(100 + .) a slow redraw"}),
    {id: "h-a1", time: "2026-11-10T00:00:00Z", finding: "[P2] tests/a.test.sh:1 a slow case"},
    {id: "h-a2", time: "2026-11-11T00:00:00Z", finding: "[P2] tests/a.test.sh:2 a slow case"},
    {id: "h-b1", time: "2026-11-12T00:00:00Z", finding: "[P2] tests/b.test.sh:1 a slow case"}'
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch of lib/a.sh:10 to :19, :100 to :108, tests/a.test.sh:1, :2 and tests/b.test.sh:1 failed: $out"
  [ "$(batchof h-n0)" != none ] && [ "$(batchof h-n0)" = "$(batchof h-b1)" ] && [ "$(batchof h-a1)" != "$(batchof h-b1)" ] \
    || fail "heals batch of lib/a.sh:10 to :19 (leaving first), lib/a.sh:100 to :108, tests/a.test.sh:1, :2 and tests/b.test.sh:1 did not put tests/b.test.sh's entry on the card of lib/a.sh:100 to :108: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl") ($out)"
}

# Bug (review of issue 1922): no case showed that a card fills with the group of the nearest folder, not the next to
# leave. x/p/one.sh 6, then y/q.sh 3, then x/p/two.sh 3, none in the map: the card of x/p/one.sh takes x/p/two.sh,
# which shares x/p; a fill by leave order alone took y/q.sh.
t_healspackfolder() {
  local out
  packlist '(range(1; 7) | {id: "h-o\(.)", time: "2026-11-0\(.)T00:00:00Z", finding: "[P2] x/p/one.sh:\(.) a late poll"}),
    (range(1; 4) | {id: "h-q\(.)", time: "2026-11-1\(.)T00:00:00Z", finding: "[P2] y/q.sh:\(.) a late poll"}),
    (range(1; 4) | {id: "h-t\(.)", time: "2026-11-2\(.)T00:00:00Z", finding: "[P2] x/p/two.sh:\(.) a late poll"})'
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch of x/p/one.sh 6, y/q.sh 3 and x/p/two.sh 3 failed: $out"
  [ "$(batchof h-o1)" != none ] && [ "$(batchof h-o1)" = "$(batchof h-t1)" ] && [ "$(batchof h-q1)" != "$(batchof h-o1)" ] \
    || fail "heals batch of x/p/one.sh 6, y/q.sh 3 and x/p/two.sh 3 in that leave order did not fill x/p/one.sh's card with x/p/two.sh: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl") ($out)"
}

# Bug (issue 1922): a batch card listed each entry as its own finding line, so the same finding listed twice (the same
# file:line and text) asked the build to fix it twice. Three entries at lib/a.sh:5 whose texts differ only in case,
# punctuation and spaces are one line with the three ids, the third written as a path in its card's worktree (one file
# to repopath, lib/areas.sh); one at the same line with other text and one at another line keep their own lines. So do
# lib/café.py:5 and café.py:5: other files, though a path cut at the first character out of [A-Za-z0-9_./-] read both
# as .py:5. Findings that name a clock time (10:02) and no file are never merged, though a key of the time read the
# poll and the redraw as one, and two with the same text as two. The title and the filed line count the 8 finding
# lines, not the 10 entries, and each entry is marked with the issue the gh stub filed.
t_healspackdup() {
  local out lines num
  packlist '{id: "h-d1", time: "2026-11-01T00:00:00Z", finding: "[P2] lib/a.sh:5 A late poll."},
    {id: "h-d2", time: "2026-11-02T00:00:00Z", finding: "[P1] lib/a.sh:5 a late,  poll"},
    {id: "h-d3", time: "2026-11-03T00:00:00Z", finding: "[P2] '"$T/$CASE/cards"'/c5/lib/a.sh:5 A LATE POLL!"},
    {id: "h-x", time: "2026-11-04T00:00:00Z", finding: "[P2] lib/a.sh:5 a late redraw"},
    {id: "h-y", time: "2026-11-05T00:00:00Z", finding: "[P2] lib/a.sh:6 a late poll"},
    {id: "h-n1", time: "2026-11-06T00:00:00Z", finding: "[P2] The poll stalls at 10:02. Proof: The next tick clears it."},
    {id: "h-n2", time: "2026-11-07T00:00:00Z", finding: "[P2] The redraw stalls at 10:02. Proof: The next tick clears it."},
    {id: "h-n3", time: "2026-11-07T01:00:00Z", finding: "[P2] The poll stalls at 10:02. Proof: The next tick clears it."},
    {id: "h-c1", time: "2026-11-08T00:00:00Z", finding: "[P2] lib/café.py:5 a late poll"},
    {id: "h-c2", time: "2026-11-09T00:00:00Z", finding: "[P2] café.py:5 a late poll"}'
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch of three lib/a.sh:5 'a late poll' entries (one by its worktree path), lib/a.sh:5 'a late redraw', lib/a.sh:6, three at 10:02 with no file, lib/café.py:5 and café.py:5 failed: $out"
  [ "$(jq -s length "$STUB/filed")" = 1 ] || fail "heals batch of 10 entries did not file one card: $(jq -rs 'map(.title)' "$STUB/filed") ($out)"
  lines=$(jq -r '.body | split("\n## Findings\n")[1] | split("\n\n## Done when")[0] | split("\n") | map(select(startswith("- "))) | sort | join("|")' "$STUB/filed")
  [ "$lines" = '- [P2] The poll stalls at 10:02. Proof: The next tick clears it.|- [P2] The poll stalls at 10:02. Proof: The next tick clears it.|- [P2] The redraw stalls at 10:02. Proof: The next tick clears it.|- [P2] café.py:5 a late poll|- [P2] lib/a.sh:5 A late poll. (list entries h-d1, h-d2, h-d3)|- [P2] lib/a.sh:5 a late redraw|- [P2] lib/a.sh:6 a late poll|- [P2] lib/café.py:5 a late poll' ] \
    || fail "heals batch of three lib/a.sh:5 'a late poll' entries (case, punctuation, spaces and a worktree path apart), lib/a.sh:5 'a late redraw', lib/a.sh:6, three at 10:02 with no file, lib/café.py:5 and café.py:5 gave the finding lines (sorted): $lines"
  jq -er '.title | test("^[^:]+: 8 findings of area:engine$")' "$STUB/filed" > /dev/null \
    || fail "heals batch of 10 entries in 8 finding lines gave the title: $(jq -r .title "$STUB/filed")"
  num=$(jq -r .number "$STUB/filed")
  grep -qxF "conveyor: filed $num with 8 findings of area:engine" <<<"$out" \
    || fail "heals batch of 10 entries in 8 finding lines, filed as issue $num by the gh stub, did not say it filed $num with 8 findings: $out"
  jq -es --argjson n "$num" 'map(objects | .batched) | length == 10 and all(. == $n)' "$ST/selfheals.jsonl" > /dev/null \
    || fail "heals batch of the same ten entries did not mark each with issue $num, which the gh stub filed: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl") ($out)"
}

# Bug (review of issue 1922): the snapshot gave an entry no line or test file of the batch's packing. The snapshot gives each entry the line and the test files healsgroups() packs it by: a line only in
# a file the map names (a source, a test file, a shared source), the tests of a source only.
t_healspacksnap() {
  packlist '{id: "h-1", time: "2026-11-01T00:00:00Z", finding: "[P2] lib/a.sh:5 a late poll. Proof: tests/a.test.sh:9"},
    {id: "h-2", time: "2026-11-02T00:00:00Z", finding: "[P2] tests/a.test.sh:7 a slow case"},
    {id: "h-3", time: "2026-11-03T00:00:00Z", finding: "[P2] lib/shared.sh:12 a late poll"},
    {id: "h-4", time: "2026-11-04T00:00:00Z", finding: "[P2] other/o.sh:3 a slow redraw"},
    {id: "h-5", time: "2026-11-05T00:00:00Z", finding: "[P3] `lib/a.sh` names an old default"},
    {id: "h-6", time: "2026-11-06T00:00:00Z", finding: "a wrong word"}'
  loop snapshot --fresh > "$T/$CASE/snap" 2> "$T/$CASE/snap.err"; RC=$?
  jq -c .selfheals "$T/$CASE/snap" > "$T/$CASE/run.out" 2>&1 || RC=1
  [ "$RC" = 0 ] && [ "$(jq -c '.entries | map([.id, .file, .line, .tests])' "$T/$CASE/run.out")" \
    = '[["h-6",null,null,[]],["h-5","lib/a.sh",null,["tests/a.test.sh","tests/b.test.sh"]],["h-4","other/o.sh",null,[]],["h-3","lib/shared.sh",12,[]],["h-2","tests/a.test.sh",7,[]],["h-1","lib/a.sh",5,["tests/a.test.sh","tests/b.test.sh"]]]' ] \
    || fail "the snapshot's selfheals of lib/a.sh:5, tests/a.test.sh:7, lib/shared.sh:12, other/o.sh:3, \`lib/a.sh\` and no file gave (exit $RC): $(head -c 2000 "$T/$CASE/run.out")"
}

# Bug (issue 1922): the Board's batch sheet counted the cards in the page, by a copy of healsgroups(), so its button
# could name another number than the cards the batch filed. `heals batch --count` prints the number from the batch's
# own packing and files nothing. 18 ready entries, six in each of three files, are 3 cards (a file's group goes whole
# to a card of at most 10), where a count of the ready entries by tens says 2; h-w, whose card c7 is in flight, waits
# and is not counted. So: 3 for the area, 1 for two named ids, the same 3 that the batch then files, and 0 once none
# is ready.
t_healspackcount() {
  local out n
  packlist 'range(1; 19) | {id: "h-o\(.)", time: "2026-11-\(. + 1 | tostring | if length == 1 then "0" + . else . end)T00:00:00Z", finding: "[P2] other/o\((. - 1) % 3 + 1).sh:\(.) a slow redraw"}'
  jq -cn '{id: "h-w", time: "2026-11-01T00:00:00Z", finding: "[P2] other/w.sh:1 a slow redraw", card: "c7", issue: 7, repo: "r", area: "area:engine", why: "it heals", effect: "self-heals", from: "review"}' >> "$ST/selfheals.jsonl"
  landed 7 | jq -c '.card = "c7" | .step = "picked"' >> "$ST/cards.jsonl" # c7 is in flight: h-w waits for it
  n=$(loop heals batch area:engine --count 2>&1) && [ "$n" = 3 ] || fail "heals batch area:engine --count of 18 ready entries, six in each of other/o1.sh, other/o2.sh and other/o3.sh, and h-w (card c7 in flight) printed (exit $?): $n"
  out=$(loop heals batch area:engine --count h-o1 h-o2 2>&1) && [ "$out" = 1 ] || fail "heals batch area:engine --count h-o1 h-o2 printed: $out"
  [ ! -s "$STUB/filed" ] && [ "$(batchof h-o1)" = none ] || fail "heals batch --count filed a card or marked an entry: $(cat "$STUB/filed" 2>&1) $(batchof h-o1)"
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch area:engine after --count printed $n failed: $out"
  [ "$(jq -s length "$STUB/filed")" = "$n" ] || fail "heals batch area:engine --count printed $n, but the batch filed $(jq -s length "$STUB/filed"): $(jq -rs 'map(.title)' "$STUB/filed") ($out)"
  out=$(loop heals batch area:engine --count 2>&1) && [ "$out" = 0 ] || fail "heals batch area:engine --count with each entry batched or waiting printed: $out"
  out=$(loop heals batch area:engine --count --held 2>&1); [ $? = 2 ] || fail "heals batch area:engine --count --held, which asks to file and to file nothing, was not refused: $out"
}
