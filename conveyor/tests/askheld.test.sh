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

# #3196 follow-up. Bug it catches: on an engine before the filedheld mark, the owner answered a held follow-up card
# Release it, then ran `control release` and `control hold` of it; after the upgrade the entry is held with no mark,
# and the first pass took the old answer for this hold and released it. The card stays held, the item is asked again
# and the entry gets the mark, so the owner's next Release it releases it and closes the item.
t_askheldold() {
  setup '[]'
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  local id=filedheld-c20261101T000000-belt-3-kc fc=c20261101T000000-belt-5-0 out
  d() { CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" "$@" > /dev/null || fail "decision.sh $* failed"; }
  mkdir -p "$ST/testactions" && jq -cn --arg c "$fc" '{cards: [{id: $c, title: "Fix it", body: "b", held: true}]}' > "$ST/testactions/cards.json" \
    || fail "the held follow-up card could not be written"
  d add "$id" "Card c20261101T000000-belt-3: the follow-up $fc \"Fix it\" of the chosen option 3 was filed held: it names the word security; release it with control release $fc" \
    none "conveyor engine: card c20261101T000000-belt-3 answered" --options '["Release it", "Leave it held"]'
  d answer "$id" 'Release it' --by owner
  fx_in 'askheldgone'
  [ "$RC" = 0 ] || fail "askheldgone failed ($RC): $(cat "$T/$CASE/run.out")"
  out=$(jq -c --arg c "$fc" '.cards[] | select(.id == $c) | [.held, .filedheld]' "$ST/testactions/cards.json")
  [ "$out" = '[true,true]' ] || fail "the old Release it released the hold an older engine saved, or the entry was not marked: $out $(cat "$T/$CASE/run.out")"
  out=$(jq -sc --arg i "$id" 'map(select(.id == $i)) | last | [.answer, .options]' "$CONVEYOR_LEDGER")
  [ "$out" = '[null,["Release it","Leave it held"]]' ] || fail "the item is not asked again with its options: $out $(cat "$T/$CASE/run.out")"
  d answer "$id" 'Release it' --by owner
  fx_in 'askheldgone'
  [ "$RC" = 0 ] || fail "the second askheldgone failed ($RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c --arg c "$fc" '.cards[] | select(.id == $c) | .held // false' "$ST/testactions/cards.json")" = false ] \
    || fail "the Release it given after the item was asked again did not release $fc: $(cat "$ST/testactions/cards.json") $(cat "$T/$CASE/run.out")"
  [ "$(jq -sr --arg i "$id" 'map(select(.id == $i)) | last | .answer' "$CONVEYOR_LEDGER")" = 'Closed: the follow-up is no longer held' ] \
    || fail "the item of the released card is not closed: $(cat "$CONVEYOR_LEDGER")"
}

# Split part $c of #7, filed held, then the owner's `control hold $c` and `control release $c`.
# Bug it catches (#3233): a hold of a card held already saved nothing, so the Foreman's released-but-held check
# (pylib/foreman/relheld.py) could not tell the owner's new hold from the hold the part took from #7, and refused each
# reply after it. Each hold stamps heldat with the clock; a release takes it away with held.
t_askheldat() {
  setup "[$(issue 7 2026-01-01)]"
  local c=c20261210T182707-belt-0 out
  mkdir -p "$ST/testactions" && jq -cn --arg c "$c" '{cards: [{id: $c, title: "Slice 1", body: "b", held: true, filedheld: true,
    label: "Split part of #7", parent: 7, time: "2026-01-01T00:00:00Z"}]}' > "$ST/testactions/cards.json" || fail "the held part could not be written"
  CONVEYOR_NOW=1796083200 loop control hold "$c" > "$T/$CASE/hold.out" 2>&1 || fail "control hold $c failed: $(cat "$T/$CASE/hold.out")"
  out=$(jq -c '.cards[0] | [.held, .filedheld, .heldat]' "$ST/testactions/cards.json")
  [ "$out" = '[true,true,"2026-12-01T00:00:00Z"]' ] || fail "control hold $c of the held part did not stamp heldat: $out"
  loop control release "$c" > "$T/$CASE/release.out" 2>&1 || fail "control release $c failed: $(cat "$T/$CASE/release.out")"
  out=$(jq -c '.cards[0] | [.held, .filedheld, .heldat]' "$ST/testactions/cards.json")
  [ "$out" = '[null,null,null]' ] || fail "control release $c left the hold or its heldat: $out"
}

# relstop: the refusal the Foreman's stop hook gives (unreported(), pylib/foreman/unreported.py) for this case's record,
# read on its host by the real reader (relheld.hostread() and the engine's state-dir): only what lies outside the record
# is stubbed (the records the Foreman watches, its health call, where the engine is), in an empty Foreman folder.
relstop() {
  mkdir -p "$T/$CASE/fd" && PYTHONPATH=$SRC python3 -S -c 'import sys
from pylib.foreman import common, unreported as u
common.FD, common.PENDING = sys.argv[1], sys.argv[1] + "/pending"
common.mine = lambda quiet=False, own_only=False: [("belt", "")]
common.recmain = lambda r: sys.argv[2]
common.engine_at = lambda m: "cd " + m + " && e=" + sys.argv[3]
common.blocked_now = lambda repos, both=False: {"blocked": {}, "waiting": {}} if both else {}
print(u.unreported({"uuid": "u", "opening": "", "meta": False, "owner": False, "asks": [], "reply": "Idle."}, ""))' \
    "$T/$CASE/fd" "$R" "$SRC/conveyor.sh"
}

# #3233 D1 and D2 from the default host file and pack: split part $c of #7 filed held under #7's hold, then the owner's
# `control release 7`, which does not reach the part. Bug it catches: no check read held parts, so the Foreman's "Idle."
# passed while the part stayed held for hours; after `control release $c` the reply passes.
t_askheldrelstop() {
  setup "[$(issue 7 2026-01-01)]"
  local c=c20261201T000000-belt-0 out
  CONVEYOR_NOW=1796083200 loop control hold 7 > "$T/$CASE/hold.out" 2>&1 || fail "control hold 7 failed: $(cat "$T/$CASE/hold.out")"
  mkdir -p "$ST/testactions" && jq -cn --arg c "$c" '{cards: [{id: $c, title: "Slice 1", body: "b", held: true, filedheld: true,
    label: "Split part of #7", parent: 7, time: "2026-12-01T00:00:00Z"}]}' > "$ST/testactions/cards.json" || fail "the held part could not be written"
  CONVEYOR_NOW=1796086800 loop control release 7 > "$T/$CASE/rel7.out" 2>&1 || fail "control release 7 failed: $(cat "$T/$CASE/rel7.out")"
  out=$(relstop 2>&1)
  [[ $out == *"belt: not yet reported: released but held $c (issue #7)"* ]] || fail "the stop hook did not refuse on the held part $c: $out"
  loop control release "$c" > "$T/$CASE/release.out" 2>&1 || fail "control release $c failed: $(cat "$T/$CASE/release.out")"
  out=$(relstop 2>&1)
  [ -z "$out" ] || fail "after control release $c the stop hook still refuses: $out"
}

# #3233 from the default host file and pack, with the split part filed as GitHub issue #12 (rules.splitissues): #12
# held by the split's hold, then the owner's `control release 7`. Bug it catches (review E5): the owner's `control hold
# 12` of #12 held already saved no time (moved.json keeps its time in Held), so the stop hook kept refusing on the hold
# #12 took from #7. The owner's hold now dates owned in its entry.
t_askheldissuestop() {
  setup "[$(issue 7 2026-01-01),$(issue 12 2026-01-01)]"
  local out x
  for x in 7 "12 split"; do
    CONVEYOR_NOW=1796083200 CONVEYOR_HOLDBY=${x#* } loop control hold "${x% *}" > "$T/$CASE/hold.out" 2>&1 \
      || fail "control hold ${x% *} failed: $(cat "$T/$CASE/hold.out")"
  done
  # The split line comes after the release: `control release` refuses an umbrella that a split line names.
  CONVEYOR_NOW=1796086800 loop control release 7 > "$T/$CASE/rel7.out" 2>&1 || fail "control release 7 failed: $(cat "$T/$CASE/rel7.out")"
  jq -cn '{card: "c20261201T000000-belt-7", issue: 7, step: "split", result: "split", split: {filed: [12]}}' >> "$ST/cards.jsonl" \
    || fail "the split line could not be written"
  out=$(relstop 2>&1)
  [[ $out == *"belt: not yet reported: released but held #12 (issue #7)"* ]] || fail "the stop hook did not refuse on the held part #12: $out"
  CONVEYOR_NOW=1796090400 loop control hold 12 > "$T/$CASE/hold.out" 2>&1 || fail "control hold 12 failed: $(cat "$T/$CASE/hold.out")"
  out=$(jq -c '."12" | [.at, .owned]' "$ST/moved.json")
  [ "$out" = '["2026-12-01T00:00:00Z","2026-12-01T02:00:00Z"]' ] || fail "control hold 12 of #12 held already did not date owned: $out"
  out=$(relstop 2>&1)
  [ -z "$out" ] || fail "after the owner's control hold 12 the stop hook still refuses: $out"
}

# Self-heals list hf5a089b89a28. Bug it catches: the pick's filedheld (OPENEDBY, lib/paths.sh) read the line HELDLINE
# writes anywhere in a follow-up's body, so the owner's follow-up #5, which quotes that line in a fenced example, was
# held with no hold saved. #6, older, ends with the line, as askfiled() files it: it stays held, so the pick takes #5.
# Stripping the trailing example must not make the line above it a hold.
t_askheldquoted() {
  setup '[]'; local fu c line='Filed held: it names the path conveyor/lib/. It starts once the owner releases it.'
  fx_in 'printf %s "$FOLLOWUP"'; fu=$(cat "$T/$CASE/run.out")
  [ -n "$fu" ] || fail "the pack's follow-up label could not be read"
  jq -cn --arg fu "$fu" --arg l "$line" '[{number: 6, title: "held", body: "Split b.txt\n\n\($l)\n", createdAt: "2026-01-01"},
      {number: 5, title: "quoted", body: "Example:\n```\n\($l)\n```\nFix a.txt.\n\($l)\n~~~\necho ok\n~~~", createdAt: "2026-01-02"}]
    | map(. + {milestone: null, labels: [{name: $fu}], authorAssociation: "OWNER"})' > "$STUB/issues.json" || fail "the issues could not be written"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'; c=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "${c##*-}" = 5 ] \
    || fail "the pick of #6, ending with the held line, and #5, quoting it in a fence, did not take #5 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# #3233's exception for a wait, from the default host file and pack: split part #12, released-but-held under #7, whose
# body says `Depends on: #11`. relstop reads the real live snapshot, so the wait is the pick's own.
# Bugs it catches (review E7, E8): a removed wait still hid the part after the records changed,
# and the hook took any closed line of #11's card as the end of the wait, so a shut card whose
# issue is still open, which the pick still waits on, made the hook refuse.
t_askheldwaitstop() {
  setup "[$(issue 7 2026-01-01),$(issue 11 2026-01-01),$(issue 12 2026-01-01 | jq -c '.body = "Depends on: #11"')]"
  local out x
  for x in 7 "12 split"; do
    CONVEYOR_NOW=1796083200 CONVEYOR_HOLDBY=${x#* } loop control hold "${x% *}" > "$T/$CASE/hold.out" 2>&1 \
      || fail "control hold ${x% *} failed: $(cat "$T/$CASE/hold.out")"
  done
  CONVEYOR_NOW=1796086800 loop control release 7 > "$T/$CASE/rel7.out" 2>&1 || fail "control release 7 failed: $(cat "$T/$CASE/rel7.out")"
  # The split line of #7, then #11's card shut by the owner with #11 left open: the pick still waits on #11.
  fx_in 'append "$(line c20261201T000000-belt-7 7 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":3,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[],\"filed\":[12]}}")" && append "$(line c1-11 11 picked ok)" \
    && append "$(line c1-11 11 closed ok "$(jq -cn --arg r "$OWNSHUT" "{reason: \$r}")")"'
  [ "$RC" = 0 ] || fail "the split line or the shut card of #11 could not be written: $(cat "$T/$CASE/run.out")"
  out=$(relstop 2>&1)
  [ -z "$out" ] || fail "the stop hook refused on #12, which still waits on open #11 after its card was shut: $out"
  [ -s "$ST/snapshot.live.json" ] || fail "relstop kept no live snapshot, so the next step does not test a stale one"
  # What GitHub holds after `control depends 12 remove 11` (the gh stub reads this file): #12 waits on nothing now,
  # while the kept snapshot still shows it waiting on #11.
  jq -c 'map(if .number == 12 then .body = "b" else . end)' "$STUB/issues.json" > "$STUB/issues.json.new" \
    && mv -f "$STUB/issues.json.new" "$STUB/issues.json" || fail "#12's dependency could not be taken off"
  # A new pick makes recordsNewer true. A GitHub edit alone does not invalidate kept waits.
  fx_in 'append "$(line c2-11 11 picked ok)"'
  [ "$RC" = 0 ] || fail "the new pick of #11 could not be written: $(cat "$T/$CASE/run.out")"
  out=$(relstop 2>&1)
  [[ $out == *"belt: not yet reported: released but held #12 (issue #7)"* ]] \
    || fail "the stop hook kept #12 out by a wait the kept snapshot showed and GitHub no longer has: $out"
}
