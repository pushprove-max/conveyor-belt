#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the entries a batch card or docs sweep card holds (batched) leave their list for the dropped record as
# fixed by that card once it lands, or closes for a reason that is no shut (healsbatchgone(), lib/healsrejudge.sh, at
# each turn's healsexpire(), lib/heals.sh; issue 2737). Bug they catch: no writer ever took such entries off the list,
# so it held hundreds of fixed entries for good, and the Board's "Dropped entries" left out every fix a batch card made.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"

# The clock of these cases: 2026-12-01T00:00:00Z. Every entry is dated the day before, so none expires.
HNOW=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601')
# One list line: <id> <batched: JSON> [<jq object merged in>]
bline() { jq -cn --arg i "$1" --argjson b "$2" '{id: $i, card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F \($i)", why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z", batched: $b}
  + ($ARGS.positional[0] | if . == "" then {} else fromjson end)' --args "${3:-}"; }
# One card record line: <card> <issue> <step> [<reason>]
brec() { jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --arg r "${4:-}" '{card: $c, issue: $n, step: $s, time: "2026-11-30T12:00:00Z", tokens: {claude: 0, codex: 0},
  result: (if $s == "blocked" then "blocked" else "ok" end), sha: (if $s == "landed" then "abc1234" else "" end), reason: $r, repo: "main"}'; }
# The ids of a list file, one line, in file order.
bids() { jq -rs 'map(objects | .id) | join(" ")' "$1" 2>/dev/null; }
# healsexpire(), as the loop's turn calls it (turnask(), lib/run.sh), at HNOW.
brun() { fx_in "export CONVEYOR_NOW=$HNOW; $1"; }

# D1: a batch card that landed and was pushed holds 3 entries; after the turn's check they are on the dropped record,
# fixed by that card, and off the list. A card closed for a reason that is no shut (its issue fixed already) ends its
# entry too. The entries of a blocked card, of a card shut by the engine (its closed line written, its give-back not
# yet), of a card with no record yet (filed, not picked) and an open entry stay as they are.
t_healsbatchlanded() {
  judging '[]'
  { brec cL 100101 picked; brec cL 100101 landed; brec cL 100101 pushed
    brec cB 100102 picked; brec cB 100102 blocked 'build: it failed'
    brec cC 100104 picked; brec cC 100104 closed 'the issue is fixed on main already'
    brec cE 100105 picked; brec cE 100105 closed 'shut by the engine'; } >> "$ST/cards.jsonl"
  { bline h-l1 100101; bline h-l2 100101; bline h-open null; bline h-l3 100101
    bline h-blk 100102; bline h-new 100103; bline h-cl 100104; bline h-eng 100105; } > "$ST/selfheals.jsonl"
  brun healsexpire
  [ "$RC" = 0 ] && [ "$(bids "$ST/selfheals.jsonl")" = 'h-open h-blk h-new h-eng' ] \
    || fail "the entries of the landed card and the closed card did not leave the list, or another did (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" 2>&1)"
  [ "$(jq -cs 'map([.id, .dropped.why, .dropped.filed, .batched])' "$ST/healsdropped.jsonl" 2>&1)" = '[["h-l1","fixed","cL",null],["h-l2","fixed","cL",null],["h-l3","fixed","cL",null],["h-cl","fixed","cC",null]]' ] \
    || fail "the dropped record does not keep the entries as fixed by their batch card: $(cat "$ST/healsdropped.jsonl" 2>&1)"
  [ "$(jq -cs 'map(.batched)' "$ST/selfheals.jsonl")" = '[null,100102,100103,100105]' ] \
    || fail "an entry that stays lost or changed its batch card: $(cat "$ST/selfheals.jsonl")"
}

# D2: a batch card shut before it lands (shut(), the real command) gives its entries back, and the turn's check then
# leaves them on the list with no batched and puts none on the dropped record. Cards whose closed line has the owner's
# or the hand-closed shut reason (OWNSHUT, SHUT), their give-back not written yet (a stop between the two), keep their
# entries batched too: the real shut clears batched first, so only these show the check itself. Bug it catches: a
# check that read a shut's closed line as an end dropped the entries as fixed, though the shut card fixed nothing.
t_healsbatchshut() {
  local out own hand
  judging '[]'
  fx_in 'printf "%s\n%s\n" "$OWNSHUT" "$SHUT"'; { read -r own && read -r hand; } < "$T/$CASE/run.out" || fail "the engine's shut reasons could not be read: $(cat "$T/$CASE/run.out")"
  { brec cS 100101 picked; brec cS 100101 blocked 'build: it failed'
    brec cO 100107 picked; brec cO 100107 blocked "$own"; brec cO 100107 closed "$own"
    brec cH 100108 picked; brec cH 100108 blocked 'build: it failed'; brec cH 100108 closed "$hand"; } >> "$ST/cards.jsonl"
  { bline h-a 100101; bline h-b 100101; bline h-c 100101; bline h-own 100107; bline h-hand 100108; } > "$ST/selfheals.jsonl"
  out=$(loop shut 100101 2>&1 > /dev/null) || fail "shut 100101 failed: $out"
  brun healsexpire
  [ "$RC" = 0 ] && [ "$(jq -cs 'map([.id, .batched])' "$ST/selfheals.jsonl")" = '[["h-a",null],["h-b",null],["h-c",null],["h-own",100107],["h-hand",100108]]' ] && [ ! -s "$ST/healsdropped.jsonl" ] \
    || fail "the entries of a shut batch card did not stay on the list (OWNSHUT '$own', SHUT '$hand', rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
}

# D3: lists written before this check, that hold the entries of batch cards that ended long ago, lose them at the first
# turn: a card the archive run moved to the ended list, a Tests page card with no GitHub issue (batched: its Tests page
# id), its entry already trimmed from the Tests page (tcput()) so only its picked line's entry names it, and a docs sweep
# card whose entries are on the docs list. The docs sweep's area still counts as swept for the day (healssweptnow()).
# Bug it catches: the live list held 499 entries of 60 landed batch cards, the oldest archived; a check that read the
# Tests page to find the card kept the entries of every no-issue batch card the page had trimmed.
t_healsbatchold() {
  local c=c20261101T000000-main-0
  judging '[]'
  mkdir -p "$ST/archive" "$ST/testactions"
  { brec cA 100101 picked; brec cA 100101 landed; brec cA 100101 pushed; } > "$ST/archive/ended.jsonl"
  { brec "$c" 0 picked | jq -c '. + {entry: "abcabcabcabc"}'; brec "$c" 0 landed; brec cD 100106 picked; brec cD 100106 landed; } >> "$ST/cards.jsonl"
  jq -cn '{cards: []}' > "$ST/testactions/cards.json"
  { bline h-a1 100101; bline h-a2 100101; bline h-t '"abcabcabcabc"'; } > "$ST/selfheals.jsonl"
  bline d-1 100106 '{"swept": {"area": "area:docs", "time": "2026-11-30T12:00:00Z"}}' > "$ST/docsdrift.jsonl"
  brun healsexpire
  [ "$RC" = 0 ] && [ ! -s "$ST/selfheals.jsonl" ] && [ ! -s "$ST/docsdrift.jsonl" ] \
    && [ "$(jq -cs 'map([.id, .dropped.why, .dropped.filed])' "$ST/healsdropped.jsonl" 2>&1)" = "$(jq -cn --arg c "$c" '[["h-a1","fixed","cA"],["h-a2","fixed","cA"],["h-t","fixed",$c],["d-1","fixed","cD"]]')" ] \
    || fail "the entries of the ended batch cards did not leave their lists as fixed at the first turn (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$ST/docsdrift.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
  # Bug it catches: the sweep limit read the docs list alone, so a sweep that landed let the loop file a second one of its area that day.
  brun 'healssweptnow'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["area:docs"]' ] \
    || fail "the docs sweep that landed today no longer counts against the area's daily limit (rc $RC): $(cat "$T/$CASE/run.out")"
}
