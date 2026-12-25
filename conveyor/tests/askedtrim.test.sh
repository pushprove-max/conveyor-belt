#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the cards of the same work as a card with no GitHub issue (askwork(), lib/decision.sh) once the trim of
# the record of the cards with no GitHub issue (tcput(), lib/testaction.sh) dropped its entry.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Review E1 of the follow-up of #3235. Bug it catches: the trim may run between a landed card's landed line and the
# blocked line its failed filing step writes (a `conveyor.sh card` order while block() keeps its work). It saw a landed
# card and dropped the entry, so askwork() lost the entry's earlier card (.was), and `retry <card>` wrote a filed line
# naming only the last card's issue. Entry e0 is {card: c2, was: [c1]}, each with a kept filed list (#100101,
# #100102), its cards' picked lines naming e0 (tctake(), lib/testaction.sh); 201 newer picked entries put it past the
# newest 200. A real tcadd() trims while c2's last end line is landed and drops e0. Then c2's blocked line is written,
# with the reason landfile() gives it (ASKEDUNREAD), and `retry <c2>` must write one filed line naming both issues.
t_askedtrimrace() {
  local c1=c20261101T000000-belt-0 c2=c20261102T000000-belt-0 l table
  setup "[]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  for l in "$c1 picked" "$c1 blocked" "$c2 picked" "$c2 landed"; do
    table=cards
    [[ $l != "$c1 "* ]] || table=retried
    jq -cn --arg c "${l% *}" --arg s "${l#* }" \
      '{card: $c, issue: 0, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: (if $s == "landed" then "abc" else "" end), reason: ""}
      + (if $s == "picked" then {entry: "e0"} elif $s == "landed" then {product: true} else {} end)' >> "$ST/$table.jsonl"
  done
  mkdir -p "$ST/kept/$c1" "$ST/kept/$c2" && printf '%064d\t#100101\n' 1 > "$ST/kept/$c1/filed" && printf '%064d\t#100102\n' 2 > "$ST/kept/$c2/filed" \
    || fail "the kept filed lists could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'mkdir -p "$TESTACTS" && jq -cn --arg c1 '"$c1"' --arg c2 '"$c2"' "{cards: ([{id: \"e0\", card: \$c2, was: [\$c1], title: \"t\", body: \"b\", time: \"2026-11-01T00:00:00Z\"}]
      + [range(201) | {id: \"n\\(.)\", card: \"c20261103T000000-n\\(.)-0\", title: \"t\", body: \"b\", time: \"2026-11-01T00:00:00Z\"}])}" > "$TACARDS" \
    && tcadd "" "new card" "body" held "Card" >/dev/null && ! jq -e "any(.cards[]; .id == \"e0\")" "$TACARDS" >/dev/null \
    && jq -cn --arg c '"$c2"' --arg r "$ASKEDUNREAD" "{card: \$c, issue: 0, step: \"blocked\", time: \"2026-11-01T00:00:00Z\", tokens: {claude: 0, codex: 0}, result: \"ok\", sha: \"\", filing: true, reason: (\$r + \": a line of another shape\")}" >> "$ST/cards.jsonl"'
  [ "$RC" = 0 ] || fail "the trim of tcadd() did not drop e0 while its card's last end line was landed (exit $RC): $(cat "$T/$CASE/run.out")"
  loop retry "$c2" > "$T/$CASE/retry.out" 2>&1 || fail "retry $c2 failed: $(cat "$T/$CASE/retry.out")"
  l=$(st "select(.card == \"$c2\" and (.step | IN(\"filed\", \"blocked\"))) | [.step, .asked]" | jq -sc .)
  [ "$l" = '[["filed",[100101,100102]]]' ] \
    || fail "retry $c2, its entry trimmed before its blocked line, did not end it with one filed line naming #100101 and #100102 (those of its entry's earlier card too): $l $(cat "$T/$CASE/retry.out")"
}
