#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine/commands, each through `conveyor.sh snapshot` (commands/snapshot.sh):
# the map file a failed build read, and the step a split card that filed its slices has begun (done.step) in a fresh
# build, and a kept snapshot's live slot count beside a `land-branch` card. (healscommands2.test.sh holds the batch's
# first cases.)
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh" # ctlset()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh" # utcat(), keptsnap(), keptline(), keptread()

# A stale commit must not close an issue or mark a queued card done for its dependants.
t_ovlclose() {
  local id=c20261101T000100-p-0
  setup "[$(issue 5 2000-01-01T00:00:00Z P1)]"
  ctlset '.held=[5] | .covered={"5":{sha:"abc"}}'
  mkdir -p "$ST/testactions" && jq -cn --arg id "$id" '{cards:[{id:$id,title:"Fix",body:"b",held:true,covered:{sha:"abc"}}]}' > "$ST/testactions/cards.json" || fail "queue covered card"
  loop shut 5 --covered bad && fail "a stale commit closed #5"
  loop shut "$id" --covered bad && fail "a stale commit closed $id"
  loop shut "$id" --covered abc &&
    jq -es --arg id "$id" 'any(.[]; .card==$id and .step=="landed" and .done=="main" and (.reason | contains("abc")))' "$ST/cards.jsonl" >/dev/null &&
    jq -e --arg id "$id" 'any(.cards[]; .id==$id and .card==$id and (.held | not))' "$ST/testactions/cards.json" >/dev/null ||
    fail "the queued card was not shut as done on main in abc"
}

# Closing #5 must leave the records lock free and preserve a concurrent hold on #6.
t_ovllock() {
  setup "[$(issue 5 2000-01-01T00:00:00Z P1),$(issue 6 2000-01-02T00:00:00Z P1)]"
  ctlset '.held=[5] | .covered={"5":{sha:"abc"}}'
  fx_in 'ghgate() {
      unset GHGATE
      flock -n "$STATE" true && locked control hold 6
    }
    GHGATE=ghgate; set -- shut 5 --covered abc; . "$CODE/commands/shut.sh"'
  [ "$RC" = 0 ] && grep -qx 5 "$STUB/closed" &&
    grep -qx -- '--comment Already done on main in abc.' "$STUB/close-comments" &&
    jq -e '(.held | sort) == [5,6] and .covered["5"] == null' "$ST/control.json" >/dev/null ||
    fail "closing #5 blocked or lost the concurrent hold: $(cat "$T/$CASE/run.out")"
}

# The kept Board offered both actions again after a release or close, even when close kept the issue held.
t_snapkeptcovered() {
  setup "[$(issue 5 2000-01-01T00:00:00Z P1)]"
  local id=c20261210T182707-belt-0 s
  jq -cn '{held:[5,6],covered:{"5":{sha:"abc"},"6":{sha:"def"}}}' > "$ST/control.json"
  mkdir -p "$ST/testactions" && jq -cn --arg id "$id" '{cards:[($id,"cQ") | {id:.,title:"Fix",body:"b",held:true,covered:{sha:"abc"}}]}' > "$ST/testactions/cards.json" || fail "queue covered cards"
  keptsnap '{"needsYou":{"covered":[{"issue":5,"sha":"abc"},{"issue":6,"sha":"def"},{"card":"'"$id"'","sha":"abc"},{"card":"cQ","sha":"abc"}]}}'
  loop shut 5 --covered abc && loop control release "$id" || fail "close #5 and release $id"
  s=$(keptread | jq -c '.needsYou.covered | map(.issue // .card)')
  [ "$s" = '[6,"cQ"]' ] || fail "stale or missing coverage after close and release: $s"
}

# Review finding of entry h3164f5c29698. Bug it catches: a build wrote its record of the map file the project keeps
# itself (KEPTMAP: the path, and 1 or 0 for there or not) before it ran, so one that failed after the map was removed
# left the old snapshot, which still shows the map, with a record that the map was gone: snapinputs() then counted the
# removal as unchanged. The record must stay the kept build's. The build fails as in t_recsetasidefail: its pause hook
# (CONVEYOR_SNAP_HOOK, at health) removes its watch feed folder.
t_hc3mapfailed() {
  local f=$T/$CASE/feed s
  setup '[]'
  tune '.test.map = "own-map.json"'
  echo '{}' > "$R/own-map.json" || fail "the map could not be written"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  s=$(cat "$ST/snapshot.json.map" 2>&1)
  [ "$s" = "$R/own-map.json"$'\n'1 ] || fail "the kept build's map record is not the map, there: $s"
  rm "$R/own-map.json" || fail "the map could not be removed"
  mkdir -p "$f" && loop github "$f" || fail "the feed could not be read"
  printf '#!/bin/sh\n[ "$1" != health ] || rm -rf "%s"\n' "$f" > "$T/$CASE/hook" && chmod +x "$T/$CASE/hook" || fail "the hook could not be written"
  ! CONVEYOR_GITHUB=$f CONVEYOR_SNAP_HOOK=$T/$CASE/hook loop snapshot --fresh > /dev/null 2>&1 || fail "the build with its feed removed did not fail"
  s=$(cat "$ST/snapshot.json.map" 2>&1)
  [ "$s" = "$R/own-map.json"$'\n'1 ] || fail "a failed build since the map was removed changed the kept build's map record to: $s"
}

# Review finding of entry h0fabb44ed2d3. Bug it catches: a fresh build's row log keeps no split line's split
# (rowsview.logline()), and begun() (pylib/snapshot/snapbelt.py) read only the log, so a split card that filed its
# slices and has not closed got done.step null, and Stop now counted it as put back though halt() (lib/runjobs.sh) keeps
# it running.
t_hc3splitfresh() {
  local c=c20261117T100000-r-7 s
  setup '[]'
  keptline "$c" 7 picked 2026-11-17T10:00:00Z
  keptline "$c" 7 start 2026-11-17T10:01:00Z '{"of": "file"}'
  keptline "$c" 7 split 2026-11-17T10:02:00Z '{"result": "split", "split": {"hash": "h", "mode": "on", "verdict": "split", "why": "two parts",
    "size": {"areas": 2, "chars": 1, "doneWhen": 2, "files": 2}, "filed": [12, 13]}}'
  s=$(loop snapshot --fresh 2> "$T/$CASE/snap.err") || fail "no snapshot: $(cat "$T/$CASE/snap.err")"
  [ ! -s "$ST/quarantined.jsonl" ] || fail "the record check set a line aside: $(cat "$ST/quarantined.jsonl")"
  s=$(jq -c --arg c "$c" '[.belt[] | select(.card == $c) | .done.step]' <<<"$s")
  [ "$s" = '["file"]' ] || fail "$c, its slices filed and not yet closed: its freshly built row's done.step is $s"
}

# Self-heals entries hd65056e12999 and h71942758c9f0. Bug it catches: the loop counts a live `land-branch` card in
# building (cardsother(), lib/run.sh), but loop.json's cards name only its own, so one picked in loop.json's write second
# was counted again as picked since: building 2 for one card (/units showed 2/4 slots). loop.json's others names it now.
# Entry hacb4aa6c2fbd: with no loop.json ($loop null), the picked-since count must stay behind the guard on running
# (main has it), or jq iterates $loop.cards[] and recordsNow is null; the first read fails if that guard goes.
# e is read after keptsnap, so the picked line is never older than the kept snapshot, however long setup takes.
t_snapkeptbuildother() {
  local c=c20261117T100000-r-9 t s e
  setup '[]'; keptsnap '{"health": {"blocked": []}, "needsYou": {"blocked": []}}'
  e=$EPOCHSECONDS
  rm -f "$ST/loop.json"
  keptline "$c" 9 picked "$(utcat "$e")" '{"title": "t"}'
  s=$(keptread | jq -c '.recordsNow | if . == null then null else [.started[].card, has("building")] end')
  [ "$s" = "[\"$c\",false]" ] || fail "with no loop.json and $c picked since: recordsNow [started cards, has building] are $s"
  printf -v t '%(%Y%m%d%H%M.%S)T' "$e"
  jq -cn --argjson p "$$" --arg c "$c" '{pid: $p, state: "running", building: 1, waiting: 0, running: 0, cards: [], others: [$c]}' > "$ST/loop.json" \
    && touch -t "$t" "$ST/loop.json" || fail "loop.json could not be written"
  s=$(keptread | jq -c '.recordsNow.building')
  [ "$s" = 1 ] || fail "with loop.json (building 1, others [$c]) and $c, a land-branch card, picked in its second: recordsNow.building is $s, not 1"
}

# Self-heals entry h43b266e21c08. Bug it catches: recordsnow() omitted part on recordsNow.blocked rows, so an ordinary
# split part blocking between snapshots lost Change Done-when until the next snapshot; a grown-change part must keep
# grown true (or no part when cut since the snapshot) so amendable() still refuses it.
t_snapkeptpart() {
  local e e1=c20261117T100001-r-0 e2=c20261117T100002-r-0 e3=c20261117T100003-r-0 c2=c20261117T100020-r-0
  local c4=c20261117T100040-r-0 c5=c20261117T100050-r-0 sp=c20261117T100030-r-7 s
  setup '[]'
  keptsnap "{\"health\": {\"blocked\": []}, \"needsYou\": {\"blocked\": []},
    \"belt\": [
      {\"card\": \"$e1\", \"issue\": 0, \"name\": \"Split part of #7\", \"title\": \"Belt part\", \"part\": {\"n\": 1, \"of\": 2}},
      {\"card\": \"$e3\", \"issue\": 0, \"name\": \"Split part of #7\", \"title\": \"Grown part\", \"part\": {\"n\": 3, \"of\": 3, \"grown\": true}}
    ],
    \"queue\": {\"cards\": [{\"card\": \"$e2\", \"pins\": [\"$e2\"], \"part\": {\"n\": 2, \"of\": 2}}]}}"
  e=$EPOCHSECONDS
  keptline "$e1" 0 blocked "$(utcat "$e")" '{"reason": "stuck"}'
  keptline "$c2" 0 picked "$(utcat "$e")" "{\"noIssue\": \"Split part of #7\", \"entry\": \"$e2\", \"title\": \"Queued part\"}"
  keptline "$c2" 0 blocked "$(utcat "$e")" '{"reason": "stuck"}'
  keptline "$e3" 0 blocked "$(utcat "$e")" '{"reason": "stuck"}'
  keptline "$sp" 7 split "$(utcat "$e")" "{\"result\": \"split\", \"split\": {\"cards\": [\"$c4\"]}}"
  keptline "$c4" 0 picked "$(utcat "$e")" "{\"noIssue\": \"Split part of #7\", \"entry\": \"$c4\", \"title\": \"Fresh split\"}"
  keptline "$c4" 0 blocked "$(utcat "$e")" '{"reason": "stuck"}'
  keptline "$c5" 0 picked "$(utcat "$e")" "{\"noIssue\": \"Split part of #7\", \"entry\": \"$c5\", \"title\": \"Fresh grown\"}"
  keptline "$c5" 0 blocked "$(utcat "$e")" '{"reason": "stuck"}'
  s=$(keptread | jq -c '[.recordsNow.blocked[] | [.card, (.part // null)]]')
  [ "$s" = "[[\"$e1\",{\"n\":1,\"of\":2}],[\"$e3\",{\"n\":3,\"of\":3,\"grown\":true}],[\"$c2\",{\"n\":2,\"of\":2}],[\"$c4\",{\"n\":1,\"of\":1}],[\"$c5\",null]]" ] \
    || fail "recordsNow.blocked parts: $s"
}
