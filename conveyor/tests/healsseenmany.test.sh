#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: healsseen() (lib/healslist.sh) notes all the findings of one call on the self-heals list with one read of
# the list (healsmany()), not one read per finding under the list's lock (issue 3234).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A review used to parse the dropped record for each finding. Later sightings must see earlier additions.
t_healsputmany() {
  setup '[]'
  jq -cn '{d:[range(3) | {n:.,heals:true,effect:"self-heals",reason:"why",finding: (if . == 1 then "other" else "same" end)}]}' > "$ST/decisions"
  fx_in 'eval "real_$(declare -f healsmany)"
    healsmany() { echo read >> "$SELFHEALS.reads"; real_healsmany "$@"; }
    healsput c1-1 1 "" "${STATE%/*}/decisions" "$MAIN"'
  [ "$RC" = 0 ] && [ "$(cat "$ST/selfheals.jsonl.reads")" = read ] &&
    jq -se 'map([.finding,.sightings]) == [["same",1],["other",null]]' "$ST/selfheals.jsonl" >/dev/null \
    || fail "healsput read more than once or lost a sighting: $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl")"
}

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

# Bug it catches: repeat healsadd() rulings and healsfree() wrote .seen to docsdrift.jsonl, which healsexpiry() never
# reads. Only selfheals.jsonl gets .seen; docsdrift.jsonl keeps .seen absent on both paths.
t_healsdocsnoseen() {
  local f='[P3] docs/a.md:1 stale guide. Proof: docs/a.md:1'
  setup '[]'
  fx_in "export CONVEYOR_NOW=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601')
    healsadd c1-7 7 area:docs w1 $(printf %q "$f") review 'docs drift' >/dev/null || exit 1
    healsadd c1-7 7 area:docs w2 $(printf %q "$f") review 'docs drift' >/dev/null || exit 1
    jq -c '.batched = 100101' \"\$DOCSDRIFT\" > \"\$DOCSDRIFT.new\" && mv -f \"\$DOCSDRIFT.new\" \"\$DOCSDRIFT\" || exit 1
    healsfree '' 100101 || exit 1
    jq -c '{seen: has(\"seen\"), sightings, freed}' \"\$DOCSDRIFT\""
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '{"seen":false,"sightings":1,"freed":[100101]}' ] \
    || fail "repeat healsadd or healsfree wrote .seen to docsdrift.jsonl (rc $RC): $(cat "$T/$CASE/run.out" "$ST/docsdrift.jsonl" 2>&1)"
}

# Bug it catches: healsmove()'s failed-close note still said every finding is on the list when some had expired
# (HEALSDROPPED), and healsbrief() said expired findings were on a list and fixed by a batch card.
t_healsmovefailnote() {
  local body=$'- **F1 [P3]** a.sh:1 first.\n- **F2 [P3]** a.sh:2 second.' item
  setup '[]'
  jq -cn '{id: "h-exp", card: "#7", issue: 7, repo: "main", area: "area:engine", finding: "F1 [P3] a.sh:1 first.", why: "w", effect: "self-heals", from: "sort", dropped: {time: "2026-11-01T00:00:00Z", why: "expired"}}' > "$ST/healsdropped.jsonl"
  item=$(jq -cn '{kind: "part", issue: 7, area: "area:engine", from: "#7", head: "- **F2 [P3]** a.sh:2 second.", fid: "F2", finding: "F2 [P3] a.sh:2 second.", why: "w", effect: "self-heals"}')
  fx_in "healsnow() { jq -cn --arg b $(printf %q "$body") '{number: 7, state: \"OPEN\", title: \"audit\", body: \$b}'; }
    healsclose() { return 1; }
    healsmove $(printf %q "$item") | tail -n 1 | jq -r .note
    healsbrief 7"
  grep -qF 'every finding of it is on the list or has expired from it' "$T/$CASE/run.out" \
    && grep -qxF '# Findings of this issue that the sort moved to the self-heals list or the docs list' "$T/$CASE/run.out" \
    && grep -qF 'fixes those still on a list, and an entry marked expired left the list unfixed' "$T/$CASE/run.out" \
    || fail "healsmove failed-close note or healsbrief still misstates expired entries (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (E1): HEALSSAME matched a row held by the listing batch card itself (by issue number or Tests page id),
# so a finding left unfixed by that batch card's own review merged into its held row and was dropped as fixed by
# healsbatchgone() when the batch card landed, while another card's sighting of the held row must still reuse it.
t_healsbatchselflist() {
  local now ids=() id0 id1 id2 id3
  now=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601')
  setup '[]'
  : > "$ST/healsdropped.jsonl"
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [{id: "tc-batch-1", card: "c-noissue"}]}' > "$ST/testactions/cards.json"
  { jq -cn '{id: "h-a", card: "c1-7", issue: 7, repo: "main", area: "area:engine", finding: "[P2] a.sh:1 stale state", why: "w", effect: "self-heals", from: "review", batched: 100101, time: "2026-11-01T00:00:00Z"}'
    jq -cn '{id: "h-b", card: "c1-8", issue: 8, repo: "main", area: "area:engine", finding: "[P2] b.sh:2 stale state", why: "w", effect: "self-heals", from: "review", batched: "tc-batch-1", time: "2026-11-01T00:00:00Z"}'; } > "$ST/selfheals.jsonl"
  fx_in "export CONVEYOR_NOW=$now
    healsadd c2-9 9 area:engine w '[P2] a.sh:1 stale state. Proof: a.sh:1' review self-heals
    healsadd c-100101 100101 area:engine w '[P2] a.sh:1 stale state. Proof: a.sh:1' review self-heals
    healsadd c-100101 100101 area:engine w '[P2] a.sh:1 stale state. Proof: a.sh:1' review self-heals
    healsadd c-noissue 0 area:engine w '[P2] b.sh:2 stale state. Proof: b.sh:2' review self-heals"
  [ "$RC" = 0 ] || fail "healsadd on batch cards failed (rc $RC): $(cat "$T/$CASE/run.out")"
  mapfile -t ids < "$T/$CASE/run.out"
  id0=${ids[0]:-} id1=${ids[1]:-} id2=${ids[2]:-} id3=${ids[3]:-}
  [ "$id0" = h-a ] && [ -n "$id1" ] && [ "$id1" != h-a ] && [ "$id2" = "$id1" ] && [ -n "$id3" ] && [ "$id3" != h-b ] \
    || fail "held row matching failed (ids: ${ids[*]}): $(cat "$ST/selfheals.jsonl")"
  jq -cn '{card: "c-100101", issue: 100101, step: "picked", time: "2026-11-30T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"},
    {card: "c-100101", issue: 100101, step: "landed", time: "2026-11-30T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"},
    {card: "c-noissue", issue: 0, step: "picked", entry: "tc-batch-1", time: "2026-11-30T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"},
    {card: "c-noissue", issue: 0, step: "landed", time: "2026-11-30T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}' >> "$ST/cards.jsonl"
  fx_in "export CONVEYOR_NOW=$now; healsbatchgone \"\$SELFHEALS\""
  [ "$RC" = 0 ] || fail "healsbatchgone failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -cs 'map([.id, .batched, .card])' "$ST/selfheals.jsonl")" = "[[\"$id1\",null,\"c-100101\"],[\"$id3\",null,\"c-noissue\"]]" ] \
    && [ "$(jq -cs 'map([.id, .dropped.why, .dropped.batch])' "$ST/healsdropped.jsonl")" = '[["h-a","fixed",100101],["h-b","fixed","tc-batch-1"]]' ] \
    || fail "unbatched rows from batch cards' own reviews did not outlive healsbatchgone: open=$(cat "$ST/selfheals.jsonl") dropped=$(cat "$ST/healsdropped.jsonl")"
}
