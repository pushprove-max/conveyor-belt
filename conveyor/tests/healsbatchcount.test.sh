#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: `heals batch <area> --count` (the Board's batch sheet asks it on each redraw, healsbatch(), lib/heals.sh)
# ends at once while a filing of the same list runs, and prints the number of cards the filing would make.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A retry with no next card held review entries forever, even after the issue closed on GitHub.
t_healsbatchretryclosed() {
  setup "[$(issue 2 2026-01-01)]"
  { landed 1; landed 2; } | jq -c '.step = "blocked" | .result = "blocked"' > "$ST/retried.jsonl"
  jq -c '{id: "h-\(.issue)", card, issue, repo, area: "area:engine", finding: "[P2] src/a.sh:3 fault. Proof: p",
    why: "w", effect: "self-heals", from: "review", time}' "$ST/retried.jsonl" > "$ST/selfheals.jsonl"
  fx_in 'healsbatch area:engine "" --count'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 1 ] || fail "closed retry #1 did not count: $(cat "$T/$CASE/run.out")"
  fx_in 'healsbatch area:engine ""'
  [ "$RC" = 0 ] && jq -se 'map(select(.batched) | .issue) == [1]' "$ST/selfheals.jsonl" >/dev/null \
    || fail "expected only closed retry #1 to batch and open retry #2 to wait: $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl")"
}

# Bug it catches (#3541): healsbatch(), healsitems() and HEALSENDEDJQ (healssweepopen()) checked only landed/closed,
# leaving completed whole-<issue> review cards (step "whole" with result kept, none or failed) busy forever.
t_healsbatchwhole() {
  local is11 is15
  is11=$(issue 11 2026-01-01 | jq -c '.title = "[P2] a.sh:1 fault 11. Proof: a.sh:1"')
  is15=$(issue 15 2026-01-01 | jq -c '.title = "[P2] a.sh:2 fault 15. Proof: a.sh:2"')
  setup "[$is11,$is15]"
  jq -cn '{card: "whole-11", issue: 11, step: "whole", result: "kept", time: "2026-11-01T00:00:00Z"},
    {card: "whole-12", issue: 12, step: "whole", result: "none", time: "2026-11-01T00:00:00Z"},
    {card: "whole-13", issue: 13, step: "whole", result: "failed", time: "2026-11-01T00:00:00Z"},
    {card: "whole-14", issue: 14, step: "start", result: "ok", time: "2026-11-01T00:00:00Z"},
    {card: "whole-15", issue: 15, step: "whole", result: "unfiled", time: "2026-11-01T00:00:00Z"}' >> "$ST/cards.jsonl"
  jq -cn '(11, 12, 13, 14, 15 | {id: "h-\(.)", card: "whole-\(.)", issue: ., repo: "r", area: "area:engine",
      finding: "[P2] src/a.sh:\(.) fault \(.). Proof: p", why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z"}),
    {id: "h-sw11", card: "c0-1", issue: 1, repo: "r", area: "area:board", finding: "[P2] src/b.sh:1 f. Proof: p",
      why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z", batched: 11},
    {id: "h-sw15", card: "c0-2", issue: 2, repo: "r", area: "area:docs", finding: "[P2] src/c.sh:1 f. Proof: p",
      why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z", batched: 15}' > "$ST/selfheals.jsonl"
  fx_in 'healsbatch area:engine "" --count'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 1 ] \
    || fail "completed whole-<issue> entries did not count as 1 batch card (rc $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'healsbatch area:engine ""'
  [ "$RC" = 0 ] && [ "$(jq -cs 'map(select(.area == "area:engine" and .batched != null) | .id) | sort' "$ST/selfheals.jsonl")" = '["h-11","h-12","h-13"]' ] \
    || fail "expected only completed whole-<issue> entries h-11..h-13 to batch and in-progress h-14,h-15 to wait (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl")"
  fx_in "healsitems '[$is11,$is15]'"
  [ "$RC" = 0 ] && [ "$(jq -cs 'map(.issue)' "$T/$CASE/run.out")" = '[11]' ] \
    || fail "healsitems() did not treat completed whole-11 as ended and in-progress whole-15 as busy (rc $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'healssweepopen area:board "$SELFHEALS" self && echo "11 open" || echo "11 ended"
    healssweepopen area:docs "$SELFHEALS" self && echo "15 open" || echo "15 ended"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'11 ended\n15 open' ] \
    || fail "healssweepopen() via HEALSENDEDJQ did not treat completed whole-11 as ended and unfiled whole-15 as open (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3541): healsbatch() omitted archive/ended.jsonl (endedrecs) from $ec, so retried no-issue TACARDS
# cards whose replacement .card landed or closed and was archived stayed busy forever.
t_healsbatcharchivedretry() {
  setup '[]'
  mkdir -p "$ST/archive" "$ST/testactions"
  jq -cn '("c-old-land", "c-old-close", "c-old-open", "c-old-blk"
    | {card: ., issue: 0, step: "blocked", result: "blocked", time: "2026-11-01T00:00:00Z", repo: "main"})' > "$ST/retried.jsonl"
  jq -cn '{card: "c-new-land", issue: 0, step: "landed", result: "ok", sha: "abc", time: "2026-11-02T00:00:00Z", repo: "main"},
    {card: "c-new-close", issue: 0, step: "closed", result: "ok", time: "2026-11-02T00:00:00Z", repo: "main"},
    {card: "c-new-blk", issue: 0, step: "blocked", result: "blocked", time: "2026-11-02T00:00:00Z", repo: "main"}' > "$ST/archive/ended.jsonl"
  jq -cn '{card: "c-new-open", issue: 0, step: "picked", result: "ok", time: "2026-11-02T00:00:00Z", repo: "main"}' >> "$ST/cards.jsonl"
  jq -cn '{cards: [
    {id: "ta-land", card: "c-new-land", was: ["c-old-land"], title: "t", body: "b", time: "2026-11-01T00:00:00Z"},
    {id: "ta-close", card: "c-new-close", was: ["c-old-close"], title: "t", body: "b", time: "2026-11-01T00:00:00Z"},
    {id: "ta-open", card: "c-new-open", was: ["c-old-open"], title: "t", body: "b", time: "2026-11-01T00:00:00Z"},
    {id: "ta-blk", card: "c-new-blk", was: ["c-old-blk"], title: "t", body: "b", time: "2026-11-01T00:00:00Z"}
  ]}' > "$ST/testactions/cards.json"
  jq -cn '["land", "close", "open", "blk"][] | {id: "h-\(.)", card: "c-old-\(.)", issue: 0, repo: "r", area: "area:engine",
    finding: "[P2] src/a.sh:1 fault \(.). Proof: p", why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z"}' > "$ST/selfheals.jsonl"
  fx_in 'healsbatch area:engine "" --count'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 1 ] \
    || fail "archived retried TACARDS entries did not count as 1 batch card (rc $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'healsbatch area:engine ""'
  [ "$RC" = 0 ] && [ "$(jq -cs 'map(select(.batched != null) | .id) | sort' "$ST/selfheals.jsonl")" = '["h-close","h-land"]' ] \
    || fail "expected only archived landed/closed replacements h-close,h-land to batch while open/blocked wait (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl")"
}

# Bug it catches: the count took the list's lock, as a filing does, so it waited for each filing and each earlier count
# to end (a traced run on the build machine spent 12.5 seconds in that wait). The test holds the lock as a filing does.
# 100 entries of 30 files, of 10 cards. Card c0-1 is in flight, and so is c9-2, the Tests page's new card for c0-2
# (its was): the 20 entries of the two wait (the entries' one pass looks both up). The other 80 pack into 9 cards: the
# number the count printed before the change, with no lock held (10 with c0-2's entries, 12 with c0-1's too).
# noCache: true (this file's test.files entry, .conveyor/project.json): the case reads the clock, so a kept pass of a
# faster run says nothing of this one.
t_healsbatchcount() {
  local out rc s e fd i ms ids=()
  setup '[]'
  for ((i = 0; i < 100; i++)); do
    ids+=("h-$i")
    jq -cn --arg i "h-$i" --argjson n $((i % 10 + 1)) --arg f "[P2] src/f$((i % 30)).sh:$((i % 7 + 1)) fault $i. Proof: p" \
      '{id: $i, card: "c0-\($n)", issue: $n, repo: "r", area: "area:engine", finding: $f, why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z"}'
  done > "$ST/selfheals.jsonl"
  { for ((i = 2; i <= 10; i++)); do landed "$i"; done; landed 1 | jq -c '.step = "picked"'; landed 2 | jq -c '.card = "c9-2" | .step = "picked"'; } >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{id: "abcabcabcabc", card: "c9-2", was: ["c0-2"], title: "t", body: "b", time: "2026-11-30T00:00:00Z"}]}' > "$ST/testactions/cards.json"
  exec {fd}>>"$ST/selfheals.jsonl.lock" && flock "$fd" || fail "the list's lock could not be taken"
  s=$EPOCHREALTIME
  out=$(timeout "$(loadlimit 10)" bash -c 'CONVEYOR_MAIN=$1 CONVEYOR_CARDS=$2 bash "$3/conveyor.sh" heals batch area:engine --count "${@:4}"' _ "$R" "$T/$CASE/cards" "$SRC" "${ids[@]}" 2>&1 {fd}>&-); rc=$?
  e=$EPOCHREALTIME
  exec {fd}>&-
  [ "$rc" = 0 ] && [ "$out" = 9 ] || fail "the count did not print 9 while a filing held the list's lock (rc $rc): $out"
  ms=$(loadlimit 2000 10000)
  (( (${e/./} - ${s/./}) / 1000 < ms )) || fail "the count of 100 entries took $(( (${e/./} - ${s/./}) / 1000 )) ms (limit $ms: 2000 times the load factor $CASE_LOAD)"
}

# Bugs it catches: (1) the count, which holds no lock, read the list once to check the named ids and again for the
# entries, so a filing that marked the one named entry between the two reads made it print 0 with exit 0, where it
# refuses that id (exit 2) or counts it. The filing marks it (as healsbatchone() does: a new file moved in place) in
# the card records' read, which runs between the two. (2) The exit trap ran healsholdnow(), which exits, before it
# removed its temporary folder, so each count and filing left one in TMPDIR.
t_healsbatchcountsnap() {
  local tmp=$T/$CASE/tmp
  setup '[]'
  jq -cn '{id: "h-1", card: "c0-1", issue: 1, repo: "r", area: "area:engine", finding: "[P2] src/a.sh:3 fault. Proof: p", why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z"}' > "$ST/selfheals.jsonl"
  landed 1 >> "$ST/cards.jsonl"
  mkdir -p "$tmp"
  fx_in 'export TMPDIR=$T/$CASE/tmp; eval "realstdb() $(declare -f stdb | tail -n +2)"
    stdb() { jq -c '\''.batched = 99'\'' "$SELFHEALS" > "$SELFHEALS.new" && mv -f "$SELFHEALS.new" "$SELFHEALS" && realstdb "$@"; }
    healsbatch area:engine "" --count h-1'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 1 ] \
    || fail "healsbatch area:engine --count h-1, with h-1 marked by a filing during the count: not the count of the list it read (rc $RC): $(cat "$T/$CASE/run.out")"
  [ -z "$(ls -A "$tmp")" ] || fail "healsbatch area:engine --count h-1 left in TMPDIR: $(ls -A "$tmp")"
}

# Bug it catches: this repository's pack did not mark this file noCache, so a card's run (cacheoff(), lib/testcache.sh)
# kept off this file on a pass the cache held from a faster run, and t_healsbatchcount's clock was never read again.
# The real cacheoff() runs with this repository's pack (in $SRC/..) and a kept pass of this file at commit abc
# (cachehits(), as the cache gives one): it runs the file, saying why, and writes no pass or off line to keep it off.
t_healsbatchcountnocache() {
  local f=conveyor/tests/healsbatchcount.test.sh w=$T/$CASE/wt
  setup '[]'
  fx_in 'PACK='"$(printf %q "$SRC/../.conveyor/project.json")"'; cachehits() { printf "%s\tabc\n" '"$f"'; }; TEST_FILES='"$f"' cacheoff '"$(printf %q "$w")"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "TESTRUN why"$'\t'"$f"$'\t'"its test.files entry sets noCache, so no kept pass of it is used and the test runs" ] \
    && ! grep -q "$f" "$w.rerun" 2>/dev/null \
    || fail "cacheoff with this repository's pack and a kept pass of $f did not run it as noCache (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$w.rerun" 2>/dev/null)"
}
