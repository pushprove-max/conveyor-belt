#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: healsseen() (lib/healslist.sh) notes all the findings of one call on the self-heals list with one read of
# the list (healsmany()), not one read per finding under the list's lock (issue 3234).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# healsseen() with 10 findings in one call, on a list of 500 entries and a record of expired ones, leaves both files as
# 10 calls of one finding each do. The findings: exact, at another line, with backticks, one of an expired entry, one of
# a live and an expired entry, one of two live entries at two lines, one twice, and one of no entry.
# Bug it catches: a single read of the list for all findings that drops a sighting, applies one to the wrong entry, or
# does not let a later finding see what an earlier one of the same call did to the entries. The one call also reads each
# file once: a jq function in front of jq logs each run given the list or the record as a file. Bug it catches: each
# finding of a call reads the whole list and record again (one healsagain() per finding), so the time under the lock
# grows with findings x list size (issue 3234).
t_healsseenmany() {
  local a=('[P2] a1.sh:3 finding number 1' '[P2] a2.sh:7 finding number 2' '[P2] `a3.sh:3`: finding number 3' '[P2] d1.sh:3 dropped 1'
    '[P2] a5.sh:3 finding number 5' '[P2] a10.sh:3 finding number 10' '[P2] a1.sh:3 finding number 1' 'no entry has this finding'
    '[P2] a300.sh:3 finding number 300' '[P2] a499.sh:9 finding number 499')
  setup '[]'
  jq -cn 'range(500) | {id: "h\(.)", card: "c1-\(.)", issue: 7, area: "area:engine", finding: "[P2] a\(if . == 11 then "10.sh:4" else "\(.).sh:3" end) finding number \(if . == 11 then 10 else . end)",
    why: "w", effect: "self-heals", from: "review", time: "2026-11-01T00:00:00Z"}' > "$T/$CASE/list0"
  jq -cn '(range(3) | {id: "hd\(.)", card: "c1-\(.)", issue: 7, finding: "[P2] d\(.).sh:3 dropped \(.)"}), {id: "hd5", card: "c1-5", issue: 7, finding: "[P2] a5.sh:3 finding number 5"}
    | . + {why: "w", effect: "self-heals", from: "review", dropped: {time: "2026-11-01T00:00:00Z", why: "expired"}}' > "$T/$CASE/dropped0"
  cp "$T/$CASE/list0" "$ST/selfheals.jsonl" && cp "$T/$CASE/dropped0" "$ST/healsdropped.jsonl" || fail "the lists"
  fx_in "export CONVEYOR_NOW=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601')
    jq() { local a; for a; do [ \"\$a\" != \"\$SELFHEALS\" ] && [ \"\$a\" != \"\$HEALSDROPPED\" ] || echo \"\${a##*/}\" >> $(printf %q "$T/$CASE/reads"); done; command jq \"\$@\"; }
    healsseen c9-9 9 $(printf '%q ' "${a[@]}")"
  [ "$RC" = 0 ] || fail "healsseen of 10 findings failed: $(cat "$T/$CASE/run.out")"
  [ "$(sort "$T/$CASE/reads" 2>/dev/null | tr '\n' ' ')" = 'healsdropped.jsonl selfheals.jsonl ' ] \
    || fail "healsseen of 10 findings did not read the list and the record once each: $(sort "$T/$CASE/reads" 2>/dev/null | uniq -c | tr '\n' ' ')"
  cp "$ST/selfheals.jsonl" "$T/$CASE/list1" && cp "$ST/healsdropped.jsonl" "$T/$CASE/dropped1" || fail "the lists after one call"
  cp "$T/$CASE/list0" "$ST/selfheals.jsonl" && cp "$T/$CASE/dropped0" "$ST/healsdropped.jsonl" || fail "the lists"
  fx_in "export CONVEYOR_NOW=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601'); for f in $(printf '%q ' "${a[@]}"); do healsseen c9-9 9 \"\$f\" || exit 1; done"
  [ "$RC" = 0 ] || fail "healsseen of one finding failed: $(cat "$T/$CASE/run.out")"
  cmp -s "$T/$CASE/list1" "$ST/selfheals.jsonl" && cmp -s "$T/$CASE/dropped1" "$ST/healsdropped.jsonl" \
    || fail "one call of 10 findings left other lists than 10 calls of one: $(diff "$T/$CASE/list1" "$ST/selfheals.jsonl"; diff "$T/$CASE/dropped1" "$ST/healsdropped.jsonl")"
  # Not a vacuous match: the entries each finding names were seen, and no other.
  [ "$(jq -sr 'map(select(.sightings) | "\(.id):\(.sightings)") | join(" ")' "$T/$CASE/list1")" = 'h1:2 h2:1 h3:1 h5:1 h10:1 h300:1 h499:1' ] \
    && [ "$(jq -sr 'map(select(.sightings) | "\(.id):\(.sightings)") | join(" ")' "$T/$CASE/dropped1")" = 'hd1:1 hd5:1' ] \
    || fail "the entries seen are not those the findings name: $(jq -c 'select(.sightings) | [.id, .sightings]' "$T/$CASE/list1" "$T/$CASE/dropped1")"
}

# HEALSONE's one (lib/paths.sh) skips its gsub on a text whose white space is single spaces alone, and gives what the
# gsub gives on every other text. Bug it catches: a text with a tab, a newline, a no-break space or two spaces in a row
# kept them, so its entry no longer matched the same finding written on one line.
t_healsone() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'jq -nc "$HEALSONE"'"'"'["  a  b ", "a\tb", "a\nb\r\nc", "a b", "a   b", "　a", "a b c", " a b ", ""] | map(one)'"'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["a b","a b","a b c","a b","a b","a","a b c","a b",""]' ] \
    || fail "one did not make each text one line with single spaces (rc $RC): $(cat "$T/$CASE/run.out")"
}
