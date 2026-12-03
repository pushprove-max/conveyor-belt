#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the store of the pattern scan (lib/patternscan.sh) as the owner files cards and one lands: psmark()
# keeps the evidence of the scan of each card filed, and psland() gives the pattern the evidence of the card that landed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Scan a0 proposes p-x with self-heal proof; the later scan b0 proposes it again with commit-only proof. Both are stored
# by psstore(), so the store holds b0's proposal.
psmarkscans() {
  setup '[]'; mkdir -p "$ST/testactions" || fail "no test actions' folder"
  jq -cn '{id: "0000000000a0", action: "pattern-scan", mode: "diff", area: null, state: "done", patterns: [{id: "p-x", tier: "LINT", severity: "P2",
    summary: "s", target: "a.sh", signature: "sig-a", baselinePerWeek: 3, healIds: ["h000000000001", "h000000000002"]}]}' > "$ST/testactions/0000000000a0.json"
  jq -c '.id = "0000000000b0" | .patterns[0] += {signature: "sig-b", baselinePerWeek: 1, healIds: []}' "$ST/testactions/0000000000a0.json" > "$ST/testactions/0000000000b0.json" \
    || fail "the scans could not be written"
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; for s in a0 b0; do r=$(cat "$TESTACTS/0000000000$s.json"); psstore "$r" "$r" || exit 3; done'
  [ "$RC" = 0 ] || fail "the scans could not be stored ($RC): $(cat "$T/$CASE/run.out")"
}
psmarkev() { jq -c '[.patterns[] | [.id, .status, .signature, .baselinePerWeek, .healIds]]' "$ST/testactions/patterns.json"; }

# Bugs caught: the owner filed the older scan's card after a newer scan proposed the pattern again, and psmark() set
# filed the newer proposal, so the store lost the older scan's healIds, signature and baselinePerWeek; and when then a
# second card (b0's, commit-only) was filed and it alone landed, psland() paired its landing SHA with a0's evidence.
t_psmarkold() {
  psmarkscans; local out
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000a0 p-x filed "#5" || exit 4'
  out=$(psmarkev)
  [ "$RC" = 0 ] && [ "$out" = '[["p-x","filed","sig-a",3,["h000000000001","h000000000002"]]]' ] \
    || fail "psmark 0000000000a0 p-x filed #5, after b0 proposed p-x again, did not keep a0's evidence for p-x ($RC): $out $(cat "$T/$CASE/run.out")"
  jq -cn '{card: "c-b0", issue: 6, step: "landed", result: "ok", sha: "'"$(git -C "$R" rev-parse HEAD)"'"}' >> "$ST/cards.jsonl" # b0's card alone lands
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000b0 p-x filed "#6" && psland || exit 4'
  out=$(psmarkev)
  [ "$RC" = 0 ] && [ "$out" = '[["p-x","landed","sig-b",1,[]]]' ] \
    || fail "p-x, filed as #5 from a0 and #6 from b0, did not take b0's evidence when #6 alone landed ($RC): $out $(cat "$T/$CASE/run.out")"
}

# Bug caught: the newer scan's commit-only card was filed first, then the older scan's card, filed as a card with no
# GitHub issue, landed; the pattern kept the first filing's evidence, so its healIds stayed empty and both heal rates
# null though the landed card cited self-heals.
t_psmarknew() {
  psmarkscans; local out
  jq -cn '{card: "c-a0", step: "landed", result: "ok", sha: "'"$(git -C "$R" rev-parse HEAD)"'"}' >> "$ST/cards.jsonl" # a0's card alone lands
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000b0 p-x filed "#5" && psmark 0000000000a0 p-x filed c-a0 && psland || exit 4'
  out=$(psmarkev)
  [ "$RC" = 0 ] && [ "$out" = '[["p-x","landed","sig-a",3,["h000000000001","h000000000002"]]]' ] \
    || fail "p-x, filed as #5 from b0 and c-a0 from a0, did not take a0's evidence when c-a0 alone landed ($RC): $out $(cat "$T/$CASE/run.out")"
}

# Bug caught: a0 scanned the area conveyor and b0 the whole repository; p-x was filed from both and only b0's card
# landed, so the pattern took b0's whole-repository baseline but kept a0's area, and the next history scan counted
# only the commits under conveyor against it. Odd data: a store whose evidence has no area keeps the pattern's.
t_pslandarea() {
  psmarkscans; local out
  jq -c '.area = "conveyor"' "$ST/testactions/0000000000a0.json" > "$ST/a0" && mv "$ST/a0" "$ST/testactions/0000000000a0.json" || fail "a0's area was not set"
  jq -cn '{card: "c-b0", issue: 6, step: "landed", result: "ok", sha: "'"$(git -C "$R" rev-parse HEAD)"'"}' >> "$ST/cards.jsonl" # b0's card alone lands
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000a0 p-x filed "#5" && psmark 0000000000b0 p-x filed "#6" || exit 4
    jq -c "[.patterns[0].filedEvidence[].area]" "$TESTACTS/patterns.json"; jq -c ".patterns[0].filedEvidence |= map(del(.area))" "$TESTACTS/patterns.json" > "$TESTACTS/old.json"
    psland && jq -c "[.patterns[0] | .status, .signature, .area]" "$TESTACTS/patterns.json"
    mv "$TESTACTS/old.json" "$TESTACTS/patterns.json" && psland && jq -c "[.patterns[0] | .status, .signature, .area]" "$TESTACTS/patterns.json"'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$out" = '["conveyor",null]
["landed","sig-b",null]
["landed","sig-b","conveyor"]' ] \
    || fail "p-x, filed as #5 from a0 (area conveyor) and #6 from b0 (no area), did not keep each scan's area in filedEvidence and take b0's (null) when #6 alone landed, or an older store with no area in filedEvidence did not keep the pattern's ($RC): $out"
}

# Bug caught: a landing the archive run moved to the ended list before the next scan was never seen, so its pattern
# stayed filed with no rate. Here #5's landed line is in the ended list alone.
t_pslandarchived() {
  psmarkscans
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000a0 p-x filed "#5" || exit 4
    mkdir -p "${ENDED%/*}" && jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" "{card: \"c-a0\", issue: 5, step: \"landed\", result: \"ok\", sha: \$s}" >> "$ENDED" || exit 5
    [ ! -s "$ST/cards.jsonl" ] || exit 6; psland && jq -r ".patterns[0] | [.status, .landedSha] | join(\" \")" "$TESTACTS/patterns.json"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "landed $(git -C "$R" rev-parse HEAD)" ] \
    || fail "p-x, filed as #5, was not set landed by #5's landed line in the ended list alone ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: psland() took the last landing in read order, the ended list first, so an older live landing (#5, kept
# by the archive as its follow-up is open) beat a newer archived one (#6) of the same pattern: p-x took #5's SHA and
# a0's evidence, not #6's and b0's.
t_pslandnewest() {
  psmarkscans; local a b out
  a=$(git -C "$R" rev-parse HEAD) && git -C "$R" commit -q --allow-empty -m 'prevention b' && b=$(git -C "$R" rev-parse HEAD) || fail "the second commit on main"
  jq -cn --arg s "$a" '{card: "c-a0", issue: 5, step: "landed", result: "ok", sha: $s, time: "2026-11-01T00:00:00Z"}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000a0 p-x filed "#5" && psmark 0000000000b0 p-x filed "#6" || exit 4
    mkdir -p "${ENDED%/*}" && jq -cn --arg s '"$b"' "{card: \"c-b0\", issue: 6, step: \"landed\", result: \"ok\", sha: \$s, time: \"2026-11-02T00:00:00Z\"}" >> "$ENDED" || exit 5
    psland'
  out=$(jq -c '[.patterns[0] | .status, .landedSha, .signature]' "$ST/testactions/patterns.json")
  [ "$RC" = 0 ] && [ "$out" = "[\"landed\",\"$b\",\"sig-b\"]" ] \
    || fail "p-x, landed as #5 (live, older) and #6 (archived, newer), did not take #6's SHA and b0's evidence ($RC): $out $(cat "$T/$CASE/run.out")"
}

# Bug caught: psland() gave jq the landed lines as one argument, which Linux refuses over 128 KiB, so once the ended
# list held that much no pattern was set landed again. Here 200 other landed lines of 1,000 padding characters each
# (about 220 KiB) come before #5's. The jq builtin the tests load has no such limit: enable -n puts the real program back.
t_pslandbig() {
  psmarkscans
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000a0 p-x filed "#5" || exit 4
    mkdir -p "${ENDED%/*}" && jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" --arg p "$(printf "%01000d" 0)" \
      "(range(200) as \$i | {card: \"c-x\(\$i)\", issue: (1000 + \$i), step: \"landed\", result: \"ok\", sha: \$s, reason: \$p}),
        {card: \"c-a0\", issue: 5, step: \"landed\", result: \"ok\", sha: \$s}" >> "$ENDED" || exit 5
    [ "$(wc -c < "$ENDED")" -gt 131072 ] || exit 6
    enable -n jq 2> /dev/null || :; psland && jq -r ".patterns[0].status" "$TESTACTS/patterns.json"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = landed ] \
    || fail "p-x, filed as #5, was not set landed when the ended list of 201 landed lines (#5's last) is over 128 KiB ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: with the pack's defaultBranch on main, a landing at a commit main does not hold (x, on no branch: as a
# landing on another branch reads) set p-x landed at x, which commitaudit.py never measures, and the later landing on
# main was never read. Here x alone leaves it filed; then a store an older engine set landed at x, and the landing on
# main (h), set it landed at h.
t_pslandoffmain() {
  psmarkscans; local h x out
  h=$(git -C "$R" rev-parse HEAD) && x=$(git -C "$R" commit-tree "HEAD^{tree}" -p HEAD -m 'off main') || fail "the commit off main"
  jq -cn --arg s "$x" '{card: "c-a0", issue: 5, step: "landed", result: "ok", sha: $s}' >> "$ST/cards.jsonl"
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000a0 p-x filed "#5" && psland || exit 4
    jq -r ".patterns[0].status" "$TESTACTS/patterns.json"'
  out=$(cat "$T/$CASE/run.out")
  jq -c --arg s "$x" '.patterns[0] |= (.status = "landed" | .landedSha = $s)' "$ST/testactions/patterns.json" > "$ST/p" && mv "$ST/p" "$ST/testactions/patterns.json" || fail "the old store"
  jq -cn --arg s "$h" '{card: "c-a1", issue: 5, step: "landed", result: "ok", sha: $s}' >> "$ST/cards.jsonl"
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psland && jq -r ".patterns[0] | [.status, .landedSha] | join(\" \")" "$TESTACTS/patterns.json"'
  [ "$RC" = 0 ] && [ "$out" = filed ] && [ "$(cat "$T/$CASE/run.out")" = "landed $h" ] \
    || fail "p-x, filed as #5: its landing at $x (off main) did not leave it filed, or, set landed at $x, its landing on main at $h did not set it landed at $h ($RC): $out / $(cat "$T/$CASE/run.out")"
}

# Bug caught: a store can hold a landed pattern whose signature no scan counts (raw-fsyn, kept by a parser from before
# the signature check). The history scan's dossier gives it commits null, psstore() kept only its null afterPerWeek, and
# the Board showed it Waiting for commits for ever. psstore() now keeps signatureKnown: false for p-legacy (a store
# from before the field, with no signatureKnown key: the record the Board met) and p-typo (over a stale true), true for
# p-ok, whose signature the dossier counts (0 commits); p-moved, landed again at another commit while the scan ran, and
# p-none, which the dossier did not measure, keep no key ("absent": jq gives null for a missing key too).
t_psstoresigknown() {
  setup '[]'; local st=$ST/testactions l=1111111111111111111111111111111111111111 m=2222222222222222222222222222222222222222
  mkdir -p "$st" || fail "no test actions' folder"
  jq -cn --arg l "$l" --arg m "$m" '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [
    {id: "p-legacy", status: "landed", landedSha: $l, signature: "raw-fsyn", afterPerWeek: null},
    {id: "p-typo", status: "landed", landedSha: $l, signature: "raw-fsyn", signatureKnown: true, afterPerWeek: null},
    {id: "p-ok", status: "landed", landedSha: $l, signature: "raw-fsync", afterPerWeek: null},
    {id: "p-moved", status: "landed", landedSha: $m, signature: "raw-fsyn", afterPerWeek: null},
    {id: "p-none", status: "landed", landedSha: $l, signature: "raw-fsyn", afterPerWeek: null}]}' > "$st/patterns.json"
  echo '{"id": "0000000000c0", "action": "pattern-scan", "mode": "history", "area": null, "patterns": []}' > "$st/0000000000c0.json"
  jq -cn --arg l "$l" 'def e($id; $n): {id: $id, landedSha: $l, commits: $n, weeks: (if $n == null then null else 1 end),
    afterPerWeek: $n, baselineHealsPerWeek: null, afterHealsPerWeek: null};
    {headSha: null, range: null, landed: [e("p-legacy"; null), e("p-typo"; null), e("p-ok"; 0), e("p-moved"; null)]}' > "$st/0000000000c0.facts"
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; r=$(cat "$TESTACTS/0000000000c0.json"); psstore "$r" "$r" || exit 3
    jq -c "[.patterns[] | [.id, (if has(\"signatureKnown\") then .signatureKnown else \"absent\" end), .afterPerWeek]]" "$TESTACTS/patterns.json"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[["p-legacy",false,null],["p-typo",false,null],["p-ok",true,0],["p-moved","absent",null],["p-none","absent",null]]' ] \
    || fail "a history scan whose dossier counts no commits of raw-fsyn did not keep signatureKnown false on p-legacy (no key before) and p-typo, true on p-ok, and no key on p-moved and p-none ($RC): $(cat "$T/$CASE/run.out")"
}
