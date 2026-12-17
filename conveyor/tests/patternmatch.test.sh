#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the MATCH line of a pattern scan's text (psparse() and psmatches(), lib/patternscan.sh), which a LINT
# pattern with no fixed signature may give, tested on the commits its cards cite (tools/detectors.py), and what the
# store keeps of a matched one (psmark()); the note on a card whose RULE line is like a rule of the project (psnotes());
# and the area of a CLUSTER-BATCH line (psparse()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs (issue 3094): a pattern with no fixed signature had no detector, so nobody could tell if its card helped. A
# MATCH line cut at its last | (or by the tag strip) lost a part of a regular expression that holds | (date-calls); a
# MATCH line under a TEST-INVARIANT pattern (inv) or one with a fixed signature (fixed) was kept, or dropped its
# pattern's signature; a match its proof commits do not show (weak) was kept, or took its pattern or card with it; and
# the store's record and its filedEvidence entry lost the match and its glob, so the counter could not count with them.
# And a match that never ends on a proof commit's long line (slow) held the scan, or did not let it end done: the case
# runs the scan's real end, psend() with the state done, and so waits out the real 10-second limit of its test (a
# shorter limit would test a seam, not the limit the scan has).
t_patternmatchline() {
  setup '[]'
  local ta=$ST/testactions a b c i rx='(\bdate\s+-d\b|\bstat\s+-c\b)' out
  mkdir -p "$ta" "$R/mx" || fail "the test actions' folder could not be made"
  printf 'a%.0s' {1..60} > "$R/mx/s.sh" && echo '!' >> "$R/mx/s.sh"
  git -C "$R" add mx && git -C "$R" commit -qm 'feat: a long line' && c=$(git -C "$R" rev-parse HEAD) || fail "the long line's commit"
  { for i in $(seq 1 60); do echo "echo $i"; done; echo 't=$(date -d now)'; } > "$R/mx/a.sh"
  git -C "$R" add mx && git -C "$R" commit -qm 'feat: a GNU date call' && a=$(git -C "$R" rev-parse HEAD) || fail "the first proof commit"
  { for i in $(seq 1 60); do echo "echo $i"; done; echo 't=$(p_date now)'; } > "$R/mx/a.sh"
  git -C "$R" commit -qam 'fix: p_date' && b=$(git -C "$R" rev-parse HEAD) || fail "the second proof commit"
  printf '%s\n' "$c" "$a" "$b" > "$ta/0000000000d1.shas"
  jq -n --arg h "$b" '{headSha: $h, diffSignatures: [{id: "gnu-only-call"}]}' > "$ta/0000000000d1.facts" || fail "the dossier"
  { printf '%s\n' 'PATTERN: date-calls | LINT | P2 | mx/a.sh | none | 1 | GNU date calls' "MATCH: *.sh | $rx" \
      'PATTERN: weak | LINT | P2 | mx/a.sh | none | 1 | a match of the fix' '- MATCH: *.sh | \bp_date\b' \
      'PATTERN: inv | TEST-INVARIANT | P2 | mx/a.sh | none | 1 | an invariant' 'MATCH: *.sh | date' \
      'PATTERN: fixed | LINT | P2 | mx/a.sh | gnu-only-call | 1 | a fixed one' 'MATCH: *.sh | date' \
      'PATTERN: slow | LINT | P2 | mx/s.sh | none | 1 | a match that never ends' 'MATCH: *.sh | ^(a|aa)+$'
    for i in date-calls weak; do printf '%s\n' "CARD: Lint $i" "FOR: $i" "PROOF: $a, $b" 'Add a lint.' '## Done when' '- The lint fails the call.' 'END CARD'; done
    printf '%s\n' 'CARD: Lint slow' 'FOR: slow' "PROOF: $c, $a" 'Add a lint.' '## Done when' '- The lint fails the line.' 'END CARD'
    # A pattern with no card is left out (issue 3257), so inv and fixed each get one; fixed's cites c and b, not a.
    printf '%s\n' 'CARD: Hold inv' 'FOR: inv' "PROOF: $a, $b" 'Add a test.' '## Done when' '- The test fails the call.' 'END CARD'
    printf '%s\n' 'CARD: Lint fixed' 'FOR: fixed' "PROOF: $c, $b" 'Add a lint.' '## Done when' '- The lint fails the call.' 'END CARD'
  } > "$ta/0000000000d1.txt"
  fx_in 'out=$(psend "$TESTACTS/0000000000d1.txt" "{\"id\": \"0000000000d1\", \"mode\": \"history\"}" done) && printf "%s\n" "$out" \
    && jq "{id: \"0000000000d1\", action: \"pattern-scan\", area: null, patterns}" <<<"$out" > "$TESTACTS/0000000000d1.json" \
    && psmark 0000000000d1 date-calls filed "#5"'
  [ "$RC" = 0 ] || fail "the scan did not end done (psend), or psmark failed: $(cat "$T/$CASE/run.out")"
  out=$(head -n 1 "$T/$CASE/run.out")
  jq -e --arg rx "$rx" '[.patterns[] | {id, signature, match, matchGlob, matchProof}] == [
      {id: "date-calls", signature: null, match: $rx, matchGlob: "*.sh", matchProof: {shows: 2, of: 2}},
      {id: "weak", signature: null, match: null, matchGlob: null, matchProof: null},
      {id: "inv", signature: null, match: null, matchGlob: null, matchProof: null},
      {id: "fixed", signature: "gnu-only-call", match: null, matchGlob: null, matchProof: null},
      {id: "slow", signature: null, match: null, matchGlob: null, matchProof: null}]' <<<"$out" > /dev/null \
    || fail "the MATCH lines were not read so (date-calls matched with its whole expression, the others none, fixed keeping its signature): $out"
  [ "$(jq -c '[.cards[].pattern]' <<<"$out")" = '["date-calls","weak","slow","inv","fixed"]' ] || fail "a card of a pattern whose match was not matched was dropped: $out"
  # Bug (issue 3093): the record had no alsoFits, so the drawer could not show what a detector fits beyond its proof
  # commits. Of the 5 commits (setup's 2, c, a, b), date-calls (matched) reads the 3 that are not its proofs a and b,
  # and fits none; fixed (the signature gnu-only-call, whose card cites c and b) reads the other 3 and fits a's
  # `date -d` line; the others have no detector.
  jq -e --arg h "$b" --arg a "$a" '[.patterns[] | [.id, (.alsoFits | if . then {hits, commits, head, partial, s: [.sample[].sha]} else . end)]] == [
      ["date-calls", {hits: 0, commits: 3, head: $h, partial: false, s: []}], ["weak", null], ["inv", null],
      ["fixed", {hits: 1, commits: 3, head: $h, partial: false, s: [$a]}], ["slow", null]]' <<<"$out" > /dev/null \
    || fail "the record's alsoFits was not the pass of each pattern's detector (null with none): $(jq -c '[.patterns[] | {id, alsoFits}]' <<<"$out")"
  jq -e '.skipped == [{line: 4, why: "MATCH of PATTERN weak is not matched: shows in 0 of 2 proof commits"},
      {line: 6, why: "MATCH of PATTERN inv is skipped: only a LINT pattern takes one, not one of the tier TEST-INVARIANT"},
      {line: 8, why: "MATCH of PATTERN fixed is skipped: the pattern has the fixed signature gnu-only-call"},
      {line: 10, why: "MATCH of PATTERN slow is not matched: its test ran over the 10-second time limit"}]' <<<"$out" > /dev/null \
    || fail "each MATCH line left out was not named with why: $(jq -c .skipped <<<"$out")"
  [ "$(jq -c '[.patterns[].id]' "$ta/patterns.json")" = '["date-calls","weak","inv","fixed","slow"]' ] \
    || fail "the scan that ended done did not keep its patterns, slow's too, in the store: $(jq -c . "$ta/patterns.json")"
  out=$(jq -c '.patterns[] | select(.id == "date-calls") | {match, matchGlob, signatureKnown, e: [.filedEvidence[] | {match, matchGlob}]}' "$ta/patterns.json")
  [ "$out" = "$(jq -cn --arg rx "$rx" '{match: $rx, matchGlob: "*.sh", signatureKnown: true, e: [{match: $rx, matchGlob: "*.sh"}]}')" ] \
    || fail "the store's record of the matched pattern, or its filedEvidence entry, did not keep the match and its glob: $out"
  # The record as an earlier scan that gave no match filed it (match and signatureKnown null); its filedEvidence entry,
  # of the card that lands, keeps the match. Bug: psland() took the entry's match but left signatureKnown null.
  jq '.patterns |= map(if .id == "date-calls" then .match = null | .matchGlob = null | .signatureKnown = null else . end)' "$ta/patterns.json" > "$ta/p.json" \
    && mv "$ta/p.json" "$ta/patterns.json" || fail "the store could not be set as filed with no match"
  echo "{\"card\":\"c5-5\",\"issue\":5,\"step\":\"landed\",\"result\":\"ok\",\"sha\":\"$a\",\"time\":\"2026-12-07T00:00:00Z\"}" >> "$ST/cards.jsonl"
  # Landed at a (psland(), which psfacts() runs first), the next scan's dossier counts it with its match: after a, b
  # changes mx/a.sh (exposed) and adds no `date -d` line (no hit). With no match passed to commitaudit.py, a pattern of
  # no signature is not counted (null).
  # psfacts() runs under tastart()'s queue lock (TALOCK), whose descriptor it keeps from commitaudit.py: one is opened.
  fx_in 'r="{\"since\": \"all\", \"area\": null, \"diffSpec\": null, \"diffs\": \"none\", \"commit\": \"'"$b"'\", \"source\": \"commits\"}"
    exec {TALOCK}>>"$TESTACTS/queue.lock" && psfacts 0000000000d2 && jq -c "[.landed[] | {id, after}]" "$TESTACTS/0000000000d2.facts"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '[{"id":"date-calls","after":{"hits":0,"exposed":1}}]' ] \
    || fail "the dossier did not count the landed pattern with its match: $(cat "$T/$CASE/run.out")"
  out=$(jq -c '.patterns[] | select(.id == "date-calls") | {status, landedSha, match, signatureKnown}' "$ta/patterns.json")
  [ "$out" = "$(jq -cn --arg a "$a" --arg rx "$rx" '{status: "landed", landedSha: $a, match: $rx, signatureKnown: true}')" ] \
    || fail "psland() did not land the pattern with its card's match and signatureKnown true: $out"
}

# Bug (issue 3092): no code compared a card's RULE line with the project's rule files, so a card that repeats a rule
# had no note. psparse() runs the comparison (tools/commitaudit.py --similar) on main's checkout: the card whose RULE
# says the pack's card rule in other words gets the note, with the added sentence of a LINT card, and keeps its title
# and text (the RULE line is no part of the text; a fenced RULE example in the text stays text, where it once
# skipped the card as a second RULE line); a card with no RULE line is kept with note null; a card whose RULE names an
# email is refused by psprivate(), where the RULE once went to the record unchecked. The core card
# rules are a file of the case, so the engine's own rules give no note.
t_patternrulenote() {
  setup '[]'
  local ta=$ST/testactions a b out want
  mkdir -p "$ta" "$R/mx" "$R/.conveyor" || fail "the test actions' folder could not be made"
  echo a > "$R/mx/a.sh" && git -C "$R" add mx && git -C "$R" commit -qm 'feat: a' && a=$(git -C "$R" rev-parse HEAD) || fail "the first proof commit"
  echo b > "$R/mx/a.sh" && git -C "$R" commit -qam 'fix: b' && b=$(git -C "$R" rev-parse HEAD) || fail "the second proof commit"
  printf '%s\n' "$a" "$b" > "$ta/0000000000e1.shas" && jq -n --arg h "$b" '{headSha: $h}' > "$ta/0000000000e1.facts" || fail "the dossier"
  echo 'A test names the bug it catches in its name or in a comment beside it.' > "$R/.conveyor/card-rules.md"
  echo 'A card writes no secret into a file.' > "$T/$CASE/core.md"
  { echo 'PATTERN: test-names | LINT | P2 | mx/a.sh | none | 1 | tests that name no bug'
    printf '%s\n' 'CARD: Lint test names' 'FOR: test-names' "PROOF: $a, $b" 'RULE: Each test names in its name or a comment the bug it catches.' \
      'Add a lint.' '```' 'RULE: <one sentence>' '```' '## Done when' '- [ ] The lint fails a test that names no bug.' 'END CARD'
    printf '%s\n' 'CARD: Lint test names again' 'FOR: test-names' "PROOF: $a, $b" 'Add a lint.' '## Done when' '- [ ] The lint fails it.' 'END CARD'
    printf '%s\n' 'CARD: Send reports' 'FOR: test-names' "PROOF: $a, $b" 'RULE: Send failure reports to qa@example.com.' 'Add a lint.' '## Done when' '- [ ] It holds.' 'END CARD'
  } > "$ta/0000000000e1.txt"
  fx_in 'export CONVEYOR_CARD_RULES="$T/$CASE/core.md"; psparse "$TESTACTS/0000000000e1.txt" "{\"id\": \"0000000000e1\", \"mode\": \"history\"}"'
  [ "$RC" = 0 ] || fail "psparse failed: $(cat "$T/$CASE/run.out")"
  out=$(jq -c '[.cards[] | {title, rule, note, body}]' "$T/$CASE/run.out")
  want=$(jq -cn '[{title: "Lint test names", rule: "Each test names in its name or a comment the bug it catches.",
      note: "Similar to a rule you have, in .conveyor/card-rules.md: A test names the bug it catches in its name or in a comment beside it. If this check replaces that rule, say so in the card'"'"'s text before you file it.",
      body: "Add a lint.\n```\nRULE: <one sentence>\n```\n## Done when\n- [ ] The lint fails a test that names no bug."},
    {title: "Lint test names again", rule: null, note: null, body: "Add a lint.\n## Done when\n- [ ] The lint fails it."}]')
  [ "$out" = "$want" ] || fail "the card that repeats the pack's rule did not get the note with its title and text kept (a fenced RULE example is text, not a second RULE line), or the card with no RULE line was not kept with no note, or the card whose RULE names an email was kept: $out"
  jq -e '[.skipped[].why] | index("CARD 3 names a person, an email, a link or a handle")' "$T/$CASE/run.out" > /dev/null \
    || fail "the card whose RULE names an email was not refused by the privacy check: $(jq -c .skipped "$T/$CASE/run.out")"
}

# Self-heals entry hace3cd129347. Bug it catches: psparse() had a fence reader of its own, which took any ``` line for
# the end of a block, so a ``` line inside a ```` block closed it there and the RULE: example after it read as a second
# RULE line: the card was dropped. The text now goes through the one fence reader, pylib/fences.py. The proof commits
# are two SHAs of the range file alone: no git commit is read.
t_patternfence() {
  setup '[]'
  local ta=$ST/testactions a b out
  a=$(printf 'a%.0s' {1..40}) b=$(printf 'b%.0s' {1..40})
  mkdir -p "$ta" && printf '%s\n' "$a" "$b" > "$ta/0000000000e2.shas" && echo '{}' > "$ta/0000000000e2.facts" || fail "the dossier could not be written"
  # Review E5: a fenced END CARD, CARD or PATTERN example in a card ended it, or began another; one outside a card was
  # read as a PATTERN of the scan.
  { echo 'PATTERN: test-names | LINT | P2 | mx/a.sh | none | 1 | tests that name no bug'
    printf '%s\n' '```' 'PATTERN: an-example | LINT | P2 | mx/b.sh | none | 1 | an example' '```' \
      'CARD: Lint test names' 'FOR: test-names' "PROOF: $a, $b" 'RULE: Each test names the bug it catches.' \
      'Add a lint.' '````' '```' 'RULE: <one sentence>' 'END CARD' 'CARD: <title>' '````' '## Done when' '- [ ] The lint fails a test that names no bug.' 'END CARD'
  } > "$ta/0000000000e2.txt"
  fx_in 'psparse "$TESTACTS/0000000000e2.txt" "{\"id\": \"0000000000e2\", \"mode\": \"diff\"}"'
  # skipped is held too: a fenced PATTERN read as a line would be left out for having no card (issue 3257), and only
  # skipped would show it was read (review E2).
  out=$(jq -c '[.patterns[].id], [.cards[] | {title, rule, body}], .skipped' "$T/$CASE/run.out" 2>&1)
  [ "$RC" = 0 ] && [ "$out" = "$(jq -cn '["test-names"], [{title: "Lint test names", rule: "Each test names the bug it catches.",
      body: "Add a lint.\n````\n```\nRULE: <one sentence>\nEND CARD\nCARD: <title>\n````\n## Done when\n- [ ] The lint fails a test that names no bug."}], []')" ] \
    || fail "the card with RULE:, END CARD and CARD: examples after a \`\`\` line in a \`\`\`\` block was not kept whole, or a fenced PATTERN example was kept (exit $RC): $out $(jq -c .skipped "$T/$CASE/run.out" 2>&1)"
}

# A stale ceiling drops a valid rule card while the core still has room for one word.
t_patterncorelimit() {
  setup '[]'
  local f=$ST/testactions/0000000000e5
  mkdir -p "$ST/testactions" && printf '%040d\n' 1 2 > "$f.shas" || fail "could not write the scanned range"
  printf '%s\n' 'PATTERN: rules | AREA-RULE | P2 | conveyor/rules/card-core.md | none | 1 | missing rule' \
    'CARD: Add a rule' 'FOR: rules' "PROOF: $(paste -sd, "$f.shas")" 'Add a rule.' '## Done when' '- The rule applies.' 'END CARD' > "$f.txt"
  fx_in '
    f=$TESTACTS/0000000000e5
    for words in 2559 2560; do
      echo "{\"defenses\":{\"cardCoreWords\":$words}}" > "$f.facts" &&
      psparse "$f.txt" "{\"id\":\"0000000000e5\",\"mode\":\"history\"}" || exit 1
    done'
  [ "$RC" = 0 ] && jq -se '.[0].cards[0].title == "Add a rule" and .[1].cards == [] and
    any(.[1].skipped[]; .why | contains("2560 or more"))' "$T/$CASE/run.out" >/dev/null \
    || fail "expected a core rule card only below 2560 words: $(cat "$T/$CASE/run.out")"
}

# Bug (issue 3256): psparse() held a CLUSTER-BATCH line's area to a fixed form with no colon, so a batch for an area of
# the project (area:engine, the form the dossier's selfHeals.byArea gives the model) was skipped. The area is now kept
# when it is multi or one the dossier's self-heals name; any other, area:board here or none (the name of no area), is
# skipped with the area in the reason.
t_patternbatcharea() {
  setup '[]'
  local ta=$ST/testactions h1=h000000000001 h2=h000000000002 out
  mkdir -p "$ta" && : > "$ta/0000000000e3.shas" || fail "the test actions' folder could not be made"
  jq -n --arg a "$h1" --arg b "$h2" '{selfHeals: {byArea: {"area:engine": 2, none: 1}, clusters: [{id: "c", sampleIds: [$a, $b]}]}}' \
    > "$ta/0000000000e3.facts" || fail "the dossier could not be written"
  printf '%s\n' "CLUSTER-BATCH: eng | area:engine | 2 | $h1, $h2 | one cause" "CLUSTER-BATCH: all | multi | 1 | $h1 | one cause" \
    "CLUSTER-BATCH: brd | area:board | 1 | $h1 | one cause" "CLUSTER-BATCH: nil | none | 1 | $h2 | one cause" > "$ta/0000000000e3.txt"
  fx_in 'psparse "$TESTACTS/0000000000e3.txt" "{\"id\": \"0000000000e3\", \"mode\": \"history\"}"'
  out=$(jq -c '[.clusterBatches[] | [.id, .area]], .skipped' "$T/$CASE/run.out" 2>&1)
  [ "$RC" = 0 ] && [ "$out" = "$(jq -cn '[["eng", "area:engine"], ["all", "multi"]],
      [{line: 3, why: "CLUSTER-BATCH brd has the area area:board, not multi or an area of the dossier'"'"'s self-heals"},
       {line: 4, why: "CLUSTER-BATCH nil has the area none, not multi or an area of the dossier'"'"'s self-heals"}]')" ] \
    || fail "the batch of the dossier's area area:engine (and multi) was not kept, or one of an area the dossier does not name was not skipped with it (exit $RC): $out"
  # The same area:engine line, read with a dossier that names area:board but not area:engine, is skipped: an area is
  # kept because this scan's dossier names it, not for its form.
  jq -n --arg a "$h1" --arg b "$h2" '{selfHeals: {byArea: {"area:board": 2}, clusters: [{id: "c", sampleIds: [$a, $b]}]}}' \
    > "$ta/0000000000e4.facts" && : > "$ta/0000000000e4.shas" || fail "the second dossier could not be written"
  printf '%s\n' "CLUSTER-BATCH: eng | area:engine | 2 | $h1, $h2 | one cause" > "$ta/0000000000e4.txt"
  fx_in 'psparse "$TESTACTS/0000000000e4.txt" "{\"id\": \"0000000000e4\", \"mode\": \"history\"}"'
  out=$(jq -c '.clusterBatches, .skipped' "$T/$CASE/run.out" 2>&1)
  [ "$RC" = 0 ] && [ "$out" = "$(jq -cn '[],
      [{line: 1, why: "CLUSTER-BATCH eng has the area area:engine, not multi or an area of the dossier'"'"'s self-heals"}]')" ] \
    || fail "the area:engine batch read with a dossier that names only area:board was kept, or skipped with no area in the reason (exit $RC): $out"
}

# Bugs (issue 3257): a scan kept a PATTERN that no CARD names (no-card), so the page offered nothing to file for it; and
# the prompt did not name the store's proposed patterns, so a scan gave a known topic a new id and the store kept one
# entry a scan. Each scan ends as a real one does (psend() with the state done), and the prompt is psfacts()'s own.
# The proof commits are two SHAs of the range file alone.
t_patternnocard() {
  setup '[]'
  local ta=$ST/testactions a b i out
  a=$(printf 'a%.0s' {1..40}) b=$(printf 'b%.0s' {1..40})
  mkdir -p "$ta" || fail "the test actions' folder could not be made"
  for i in f1 f3; do printf '%s\n' "$a" "$b" > "$ta/0000000000$i.shas" && echo '{}' > "$ta/0000000000$i.facts" || fail "the dossier $i"; done
  printf '%s\n' 'PATTERN: x-topic | LINT | P2 | mx/a.sh | none | 1 | old summary' 'PATTERN: no-card | AREA-RULE | P3 | mx/b.sh | none | 1 | many findings, no prevention' \
    'CARD: Lint x' 'FOR: x-topic' "PROOF: $a, $b" 'Add a lint.' '## Done when' '- The lint fails it.' 'END CARD' > "$ta/0000000000f1.txt"
  fx_in 'psend "$TESTACTS/0000000000f1.txt" "{\"id\": \"0000000000f1\", \"mode\": \"history\"}" done'
  out=$(jq -c '[.patterns[].id], [.cards[].pattern], .skipped' "$T/$CASE/run.out" 2>&1)
  [ "$RC" = 0 ] && [ "$out" = "$(jq -cn '["x-topic"], ["x-topic"], [{line: 2, why: "PATTERN no-card has no card"}]')" ] \
    || fail "the scan kept the pattern with no card, or did not name it in skipped (exit $RC): $out"
  [ "$(jq -c '[.patterns[] | [.id, .status]]' "$ta/patterns.json")" = '[["x-topic","proposed"]]' ] \
    || fail "the store did not keep x-topic alone, proposed: $(jq -c . "$ta/patterns.json")"
  # A new scan's prompt names the proposed x-topic with its summary. psfacts() runs under tastart()'s queue lock
  # (TALOCK), whose descriptor it keeps from commitaudit.py: one is opened.
  fx_in 'r="{\"since\": \"all\", \"area\": null, \"diffSpec\": null, \"diffs\": \"none\", \"commit\": \"'"$(git -C "$R" rev-parse HEAD)"'\", \"source\": \"commits\"}"
    exec {TALOCK}>>"$TESTACTS/queue.lock" && psfacts 0000000000f2 && printf "%s\n" "$p"'
  [ "$RC" = 0 ] && grep -qxF 'x-topic | LINT | mx/a.sh | old summary' "$T/$CASE/run.out" \
    && grep -qF 'These patterns are known. For the same topic, use the same id.' "$T/$CASE/run.out" \
    || fail "the new scan's prompt did not name the proposed x-topic with its summary (exit $RC): $(head -c 3000 "$T/$CASE/run.out")"
  # Issue 3258: after the list of known patterns, the prompt asks for a GONE line for each that no longer holds.
  out=$(grep -A1 -xF 'x-topic | LINT | mx/a.sh | old summary' "$T/$CASE/run.out" | tail -n 1)
  [[ $out == *'GONE: <id> | <one-line reason>'* ]] || fail "the prompt did not ask for GONE lines after the known patterns: $(head -c 3000 "$T/$CASE/run.out")"
  # That scan gives x-topic again with a new summary: the store writes its one entry again, still proposed. A later
  # proposed y-topic is in the store first: the entry written again moves after it (review E1: it was replaced in
  # place, so a prompt of the newest PSMAXKNOWN left out the pattern the store had just written).
  out=$(jq '.patterns += [.patterns[0] | .id = "y-topic" | .summary = "y summary"]' "$ta/patterns.json") \
    && printf '%s\n' "$out" > "$ta/patterns.json" || fail "the store's y-topic could not be written"
  printf '%s\n' 'PATTERN: x-topic | LINT | P1 | mx/a.sh | none | 2 | new summary' \
    'CARD: Lint x again' 'FOR: x-topic' "PROOF: $a, $b" 'Add a lint.' '## Done when' '- The lint fails it.' 'END CARD' > "$ta/0000000000f3.txt"
  fx_in 'psend "$TESTACTS/0000000000f3.txt" "{\"id\": \"0000000000f3\", \"mode\": \"history\"}" done > /dev/null'
  out=$(jq -c '[.patterns[] | [.id, .summary, .status]]' "$ta/patterns.json" 2>&1)
  [ "$RC" = 0 ] && [ "$out" = '[["y-topic","y summary","proposed"],["x-topic","new summary","proposed"]]' ] \
    || fail "the store did not hold one x-topic with the new summary, proposed, after y-topic (exit $RC): $out"
  # With room for one known pattern, the next prompt names x-topic, the one the store wrote last, not y-topic.
  fx_in 'r="{\"since\": \"all\", \"area\": null, \"diffSpec\": null, \"diffs\": \"none\", \"commit\": \"'"$(git -C "$R" rev-parse HEAD)"'\", \"source\": \"commits\"}"
    PSMAXKNOWN=1; exec {TALOCK}>>"$TESTACTS/queue.lock" && psfacts 0000000000f4 && printf "%s\n" "$p"'
  [ "$RC" = 0 ] && grep -qxF 'x-topic | LINT | mx/a.sh | new summary' "$T/$CASE/run.out" && ! grep -qF 'y-topic' "$T/$CASE/run.out" \
    || fail "the prompt with room for one known pattern did not name the x-topic the store wrote last (exit $RC): $(head -c 3000 "$T/$CASE/run.out")"
}

# Self-heals entry hf3aab18a9780. Bug it catches: psfacts() named only proposed and filed patterns in the scan prompt,
# omitting closed ones, so rediscovering a closed topic created a second id instead of reopening the closed row. Closed
# patterns must appear in their own reuse-id section (also when no proposed/filed pattern exists), never crowd proposed
# patterns out of PSMAXKNOWN, never enter <id>.known, and returning a closed id in psend() must reopen the one row.
t_patternclosedprompt() {
  setup '[]'
  local ta=$ST/testactions head a b out
  head=$(git -C "$R" rev-parse HEAD) a=$(printf 'a%.0s' {1..40}) b=$(printf 'b%.0s' {1..40})
  mkdir -p "$ta" && printf '%s\n' "$a" "$b" > "$ta/0000000000f7.shas" && echo '{}' > "$ta/0000000000f7.facts" \
    || fail "the dossier could not be written"
  jq -n '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [
    {id: "old-closed", status: "closed", tier: "LINT", severity: "P2", target: "mx/a.sh", summary: "closed topic", closedAt: "2026-12-01T00:00:00Z", closedReason: "gone"},
    {id: "open-one", status: "proposed", tier: "AREA-RULE", severity: "P2", target: "mx/b.sh", summary: "open topic"}]}' > "$ta/patterns.json" \
    || fail "the store could not be written"
  fx_in 'r="{\"since\": \"all\", \"area\": null, \"diffSpec\": null, \"diffs\": \"none\", \"commit\": \"'"$head"'\", \"source\": \"commits\"}"
    PSMAXKNOWN=1; exec {TALOCK}>>"$TESTACTS/queue.lock" && psfacts 0000000000f5 && printf "%s\n" "$p"'
  [ "$RC" = 0 ] && grep -qxF 'open-one | AREA-RULE | mx/b.sh | open topic' "$T/$CASE/run.out" \
    && grep -qxF 'old-closed | LINT | mx/a.sh | closed topic' "$T/$CASE/run.out" \
    && grep -qF 'do not give GONE for it' "$T/$CASE/run.out" \
    && [ "$(jq -c . "$ta/0000000000f5.known")" = '["open-one"]' ] \
    || fail "psfacts() did not name closed old-closed without crowding open-one or polluting .known (exit $RC): $(head -c 3000 "$T/$CASE/run.out"); known=$(cat "$ta/0000000000f5.known" 2>&1)"
  # A store with only a closed pattern still tells the prompt its id so a rediscovery reopens it.
  jq '.patterns |= map(select(.id == "old-closed"))' "$ta/patterns.json" > "$ta/patterns.tmp" && mv "$ta/patterns.tmp" "$ta/patterns.json" || fail "store trim"
  fx_in 'r="{\"since\": \"all\", \"area\": null, \"diffSpec\": null, \"diffs\": \"none\", \"commit\": \"'"$head"'\", \"source\": \"commits\"}"
    exec {TALOCK}>>"$TESTACTS/queue.lock" && psfacts 0000000000f6 && printf "%s\n" "$p"'
  [ "$RC" = 0 ] && grep -qxF 'old-closed | LINT | mx/a.sh | closed topic' "$T/$CASE/run.out" \
    || fail "psfacts() with only closed patterns did not name old-closed (exit $RC): $(head -c 3000 "$T/$CASE/run.out")"
  printf '%s\n' 'PATTERN: old-closed | LINT | P2 | mx/a.sh | none | 1 | back again' \
    'CARD: Lint it' 'FOR: old-closed' "PROOF: $a, $b" 'Add a lint.' '## Done when' '- The lint fails it.' 'END CARD' > "$ta/0000000000f7.txt"
  fx_in 'psend "$TESTACTS/0000000000f7.txt" "{\"id\": \"0000000000f7\", \"mode\": \"history\", \"since\": \"all\"}" done > /dev/null'
  out=$(jq -c '[.patterns[] | [.id, .status, .closedReason]]' "$ta/patterns.json")
  [ "$RC" = 0 ] && [ "$out" = '[["old-closed","proposed",null]]' ] \
    || fail "reusing old-closed did not reopen its one row (exit $RC): $out"
}

# Bug (issue 3666): without the SSOT-to-LINT instruction in PSASK, pattern scans did not direct the model to prefer
# LINT-tier proposals naming the project's canonical replacement for reliably detectable recurring reuse/SSOT violations.
t_patternssotlint() {
  setup '[]'
  local head f=$T/$CASE/run.out
  mkdir -p "$ST/testactions" || fail "the test actions' folder could not be made"
  head=$(git -C "$R" rev-parse HEAD) || fail "main's head"
  fx_in 'r="{\"since\": \"all\", \"area\": null, \"diffSpec\": null, \"diffs\": \"none\", \"commit\": \"'"$head"'\", \"source\": \"commits\"}"
    exec {TALOCK}>>"$TESTACTS/queue.lock" && psfacts 0000000000c1 && printf "%s\n" "$p"'
  [ "$RC" = 0 ] || fail "psfacts failed (exit $RC): $(cat "$f")"
  grep -qF 'repeat a reuse/SSOT violation' "$f" \
    && grep -qF 'prefer proposing a LINT pattern and card' "$f" \
    && grep -qF "project's linter config, ast-grep or a pack lint command" "$f" \
    && grep -qF 'naming the canonical replacement' "$f" \
    && grep -qF 'keeping the other tiers for patterns a lint check cannot reliably detect' "$f" \
    || fail "the pattern-scan prompt did not include the SSOT-to-LINT instruction: $(head -c 2500 "$f")"
  grep -qF 'LINT (a lint rule), AREA-RULE (a rule of one area), BRIEF-HINT (a hint in the build brief), TEST-INVARIANT (a test that holds an invariant), REFACTOR (a change of the code that removes the cause) or RULE-AUDIT (a rule to change or remove)' "$f" \
    && grep -qF 'MATCH: <a file glob, or *> | <a Python regular expression>' "$f" \
    && grep -qF 'it must fit a line that a fix commit removed' "$f" \
    || fail "the pattern-scan prompt lost the existing tiers or MATCH validation instructions: $(head -c 2500 "$f")"
}
