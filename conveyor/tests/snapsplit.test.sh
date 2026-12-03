#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the snapshot's rows of a split's parts give each one its place in the split. That its copy of the
# control record and of the card records agree on a split's hold of its umbrella (records.copy() of
# pylib/snapshot/records.py) is test_control_read_before_records in conveyor/pylib/tests/test_snapshot_assemble.py.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# #7 split into slice cards a, b and c (in that order on its split line: the reverse of the order their card ids sort
# in, so a snapshot that sorts the ids gives them the wrong places); a stray card labelled "Split part of #7" that no
# split line names (s) and a card of another label (o) that the split line names as its fourth card wait beside them.
# a is blocked and given back by `retry`, b landed, c is blocked and s is on the belt; then the pick takes a again under a new card id (a2), as
# testpick() does: the entry's card moves to was. Bugs it catches: a part row of belt, queue, landed or blocked with no
# place in its split, or the wrong one (counted in another order, or lost when the part comes back under a new card
# id, or taken from the sort of the card ids); a part field on a row of another label (o, though the split line names
# it: a part matched by card id alone; the issue card of #7) or on a part no split line names (s).
t_snapsplitpart() {
  local a b c s o h out q exp
  setup "[$(issue 7 2026-01-01)]"; loop control hold 7 > /dev/null || fail "control hold 7 failed"
  h=$(git -C "$R" rev-parse HEAD)
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" '"'"'[{"title":"First part","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"Second part","doneWhen":["b"],"covers":[2],"dependsOn":[]},{"title":"Third part","doneWhen":["c"],"covers":[3],"dependsOn":[]}]'"'"' 1 > /dev/null || exit 7
    tcadd "" "Stray part" "a part no split line names" held "Split part of #7" "[]" 7 > /dev/null || exit 8
    tcadd "" "Other card" "a card of another label" held "Card" "[]" > /dev/null || exit 9'
  [ "$RC" = 0 ] || fail "the fixture's splitcards or tcadd failed (exit $RC): $(cat "$T/$CASE/run.out")"
  # splitcards() gives its cards rising ids in the order it files them: c is the first one, a the last.
  c=$(jq -r '.cards[0].id' "$(nicards)"); b=$(jq -r '.cards[1].id' "$(nicards)"); a=$(jq -r '.cards[2].id' "$(nicards)")
  s=$(jq -r '.cards[3].id' "$(nicards)"); o=$(jq -r '.cards[4].id' "$(nicards)")
  jq -c '.cards[:4] |= map(.card = .id)' "$(nicards)" > "$STUB/n.new" && mv "$STUB/n.new" "$(nicards)" || fail "the parts could not be marked picked"
  fx_in 'append "$(line c1-7 7 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":3,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[\"'"$a"'\",\"'"$b"'\",\"'"$c"'\",\"'"$o"'\"],\"filed\":[]}}")"
    append "$(line c1-7 7 closed ok "{\"reason\":\"split\"}")"
    for k in '"$a $b $c $s"'; do append "$(line "$k" 0 picked ok "{\"noIssue\":\"Split part of #7\",\"entry\":\"$k\"}")"; done
    append "$(line '"$a"' 0 blocked blocked "{\"reason\":\"tests failed\"}")"
    append "$(line '"$b"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"
    append "$(line '"$c"' 0 blocked blocked "{\"reason\":\"tests failed\"}")"'
  out=$(loop retry "$a" 2>&1) || fail "retry $a failed: $out"
  # Each row of the four lists as [list, card, its part or "none" when it has no part field], sorted.
  q='[(.belt[] | ["belt", .]), (.queue.cards[] | ["queue", .]), (.landed[] | ["landed", .]), (.needsYou.blocked[] | ["blocked", .])]
    | map([.[0], .[1].card, (.[1] | if has("part") then .part else "none" end)]) | sort'
  exp=$(jq -cn --arg a "$a" --arg b "$b" --arg c "$c" --arg s "$s" --arg o "$o" '[["queue", $a, {n: 1, of: 4}], ["landed", $b, {n: 2, of: 4}],
    ["blocked", $c, {n: 3, of: 4}], ["belt", $s, "none"], ["queue", $o, "none"], ["landed", "c1-7", "none"]] | sort')
  out=$(loop snapshot --fresh | jq -c "$q")
  [ "$out" = "$exp" ] || fail "after retry $a, the snapshot's rows of the split of #7 into $a, $b and $c (stray part $s, other card $o) are not given their places: want $exp, got $out"
  # The pick takes a again under a new card id: its belt row keeps place 1.
  jq -c --arg a "$a" '.cards[2] |= ((if .card == null then . else .was = (.was // []) + [.card] end) | .card = ($a + "-again"))' "$(nicards)" > "$STUB/n.new" \
    && mv "$STUB/n.new" "$(nicards)" || fail "the part $a could not be marked picked again"
  fx_in 'append "$(line '"$a"'-again 0 picked ok "{\"noIssue\":\"Split part of #7\",\"entry\":\"'"$a"'\"}")"'
  out=$(loop snapshot --fresh | jq -c --arg a "$a-again" '[.belt[] | select(.card == $a) | .part]')
  [ "$out" = '[{"n":1,"of":4}]' ] || fail "the belt row of $a-again, part $a of #7 picked again under a new card id after retry, does not keep place 1 of 4: $out"
}
