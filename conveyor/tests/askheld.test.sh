#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the Needs-you items of follow-up issues filed held (askfiled(), lib/decision.sh) and what the loop's
# needs job does with their answers (askheldgone(), lib/needsask.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Held follow-up issues 7 to 11, each with its item as askfiled() adds it, answered, then one askheldgone() pass.
# Bugs it catches (review of #3196's follow-up):
#   #7, "Release it" with no --by owner (auto decide's, a Foreman's), released the issue, though only the owner's
#       answer releases a held issue: it stays held and is asked again.
#   #8, "Release it" by the owner, then the owner's own `control release 8` and `control hold 8` before the pass: the
#       old answer released the new hold. It stays held and the item is closed.
#   #9, the owner's typed answer, the text of the engine's own close: the pass took it for closed and the issue stayed
#       held with nothing in Needs you. It is asked again.
#   #10, the owner's "Release<tab>it": read with its tab made a space, it released the issue. It is asked again.
#   #11, the owner's "Release it": the issue is released and the item closed, so the four above stay held for the
#       reasons named, not because the pass releases nothing.
#   Card $fc, a follow-up with no GitHub issue (followupissues=off) filed held: as #8, the owner's "Release it", then
#       `control release` and `control hold` of the card before the pass. A card's release leaves no HOLDLOG line, so the
#       pass read only that it is held now and the old answer released the new hold. It stays held and the item is closed.
#   HOLDLOG of over 128 KiB (old drops of other issues): passed as one jq argument it went over Linux's limit for one
#       argument, jq could not start and the pass skipped each issue's row, so #11 stayed held.
t_askheldanswers() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-01),$(issue 9 2026-01-01),$(issue 10 2026-01-01),$(issue 11 2026-01-01)]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  local n out gone='Closed: the follow-up is no longer held' fc=c20261101T000000-belt-5-0
  d() { CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" "$@" > /dev/null || fail "decision.sh $* failed"; }
  loop control hold 7 8 9 10 11 > /dev/null || fail "control hold 7 8 9 10 11 failed"
  jq -cn '{at: "2026-01-01T00:00:00Z", issue: range(1000; 5000), by: "owner"}' >> "$ST/holds-dropped.jsonl" \
    && [ "$(wc -c < "$ST/holds-dropped.jsonl")" -gt 131072 ] || fail "HOLDLOG could not be filled past 128 KiB"
  mkdir -p "$ST/testactions" && jq -cn --arg c "$fc" '{cards: [{id: $c, title: "Fix it", body: "b", held: true}]}' > "$ST/testactions/cards.json" \
    || fail "the held follow-up card could not be written"
  d add "filedheld-c20261101T000000-belt-3-kc" "Card c20261101T000000-belt-3: the follow-up $fc \"Fix it\" of the chosen option 3 was filed held: it names the word security; release it with control release $fc" \
    none "conveyor engine: card c20261101T000000-belt-3 answered" --options '["Release it", "Leave it held"]'
  d answer filedheld-c20261101T000000-belt-3-kc 'Release it' --by owner
  loop control release "$fc" > /dev/null 2>&1 && loop control hold "$fc" > /dev/null 2>&1 || fail "control release $fc, then control hold $fc, failed"
  for n in 7 8 9 10 11; do
    d add "filedheld-c20261101T000000-belt-3-k$n" "Card c20261101T000000-belt-3: the follow-up #$n \"Split part $n\" of the chosen option 3 was filed held: it names the word security; release it with control release $n" \
      none "conveyor engine: card c20261101T000000-belt-3 answered" --options '["Release it", "Leave it held"]'
  done
  d answer filedheld-c20261101T000000-belt-3-k7 'Release it'
  d answer filedheld-c20261101T000000-belt-3-k8 'Release it' --by owner
  loop control release 8 > /dev/null 2>&1 && loop control hold 8 > /dev/null 2>&1 || fail "control release 8, then control hold 8, failed"
  d answer filedheld-c20261101T000000-belt-3-k9 "$gone" --by owner
  d answer filedheld-c20261101T000000-belt-3-k10 $'Release\tit' --by owner
  d answer filedheld-c20261101T000000-belt-3-k11 'Release it' --by owner
  # The jq builtin (tools/sh-accel/load.sh) is off, so jq runs as a program, as on a host with no builtin: only a
  # program's arguments have the limit.
  fx_in 'enable -n jq 2>/dev/null; askheldgone'
  [ "$RC" = 0 ] || fail "askheldgone failed ($RC): $(cat "$T/$CASE/run.out")"
  out=$(jq -sc '[group_by(.id)[] | last | [(.id | ltrimstr("filedheld-c20261101T000000-belt-3-k")), .answer, .options]]' "$CONVEYOR_LEDGER")
  [ "$out" = '[["10",null,["Release it","Leave it held"]],["11","'"$gone"'",["Release it","Leave it held"]],["7",null,["Release it","Leave it held"]],["8","'"$gone"'",["Release it","Leave it held"]],["9",null,["Release it","Leave it held"]],["c","'"$gone"'",["Release it","Leave it held"]]]' ] \
    || fail "the items of 7, 9 and 10 are not asked again with their options, or those of 8, 11 and $fc are not closed: $out $(cat "$T/$CASE/run.out")"
  [ "$(jq -r --arg c "$fc" '.cards[] | select(.id == $c) | .held' "$ST/testactions/cards.json")" = true ] \
    || fail "the old Release it released the new hold of $fc: $(cat "$ST/testactions/cards.json") $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '.held | map(select(IN(7, 8, 9, 10, 11)))' "$ST/control.json")" = '[7,8,9,10]' ] \
    || fail "the pass did not release 11 alone: $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}
