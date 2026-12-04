#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: card ids in the control record's order (`control order`, lib/control.sh), and the pick of the cards with
# no GitHub issue by them (testpick(), lib/testaction.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"

# Bugs it catches: testpick() took the cards with no issue oldest first and never read `order`, so a card the owner put
# first waited behind every older one; or an ordered card went past a hold; or the pinned cards went first but in record
# order, not in the order's. Four ready-or-held cards, A oldest: issue 12, D (held), C and B are in the order, in that
# order. The picks are C then B (pinned, by their place, though B is older), then A, unpinned; D, held, never.
# Bug it catches too: the control record check took an order of issue numbers or of card ids, and refused one that
# holds both, so an issue and a card could not be pinned together.
t_cardorder() {
  setup '[]'; mkdir -p "$ST/testactions"
  local out a=c20261101T000000-x-0 b=c20261101T000001-x-0 c=c20261101T000002-x-0 d=c20261101T000003-x-0
  jq -cn --arg a "$a" --arg b "$b" --arg c "$c" --arg d "$d" '{cards: [
    {file: null, title: "a", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: null},
    {file: null, title: "b", body: "Do b.", time: "2026-11-01T00:00:01Z", id: $b, card: null},
    {file: null, title: "c", body: "Do c.", time: "2026-11-01T00:00:02Z", id: $c, card: null},
    {file: null, title: "d", body: "Do d.", time: "2026-11-01T00:00:03Z", id: $d, card: null, held: true}]}' > "$ST/testactions/cards.json"
  out=$(loop control order 12 "$d" "$c" "$b" 2>&1) || fail "control order 12 $d $c $b was refused: $out"
  [ "$(loop control | jq -c .order)" = "[12,\"$d\",\"$c\",\"$b\"]" ] || fail "control order 12 $d $c $b did not store the issue and the three card ids: $(loop control | jq -c .order)"
  fx_in 'for i in 1 2 3 4; do p=$(locked pick "" "" "[]") || exit 1; echo "pick $i: $p"; done'
  # The pick lines alone: the first pick also logs once why the release limit is off (rellimit(), lib/pick.sh).
  [ "$RC" = 0 ] && [ "$(grep '^pick ' "$T/$CASE/run.out")" = "pick 1: $c 0 false"$'\n'"pick 2: $b 0 false"$'\n'"pick 3: $a 0 false"$'\n''pick 4: ' ] \
    || fail "with order [12, $d (held), $c, $b], the picks were not $c, $b, $a and then none: $(cat "$T/$CASE/run.out")"
  # Bug it catches: `control unpin` took issue numbers alone, so a pinned card id could not be taken out by itself.
  out=$(loop control unpin "$b" 2>&1) && [ "$(loop control | jq -c .order)" = "[12,\"$d\",\"$c\"]" ] || fail "control unpin $b did not leave the order [12, $d, $c]: $out $(loop control | jq -c .order)"
}

# Bug it catches: a card's place in `order` was its own id alone, so ordering an umbrella issue did not move its split
# parts: a part waited behind every older card. With `order` [9], ten older cards, then P (a split part of #9, parent
# 9) and Q (a follow-up of #20, whose umbrella is #9), the picks are P, Q, then the oldest unordered card.
t_cardorderumb() {
  setup "$(jq -cs . <(issue 9 2026-01-01) <(issue 20 2026-01-01 | jq -c '.umbrella = 9'))"; mkdir -p "$ST/testactions"
  local p=c20261101T000100-x-0 q=c20261101T000101-x-0
  jq -cn --arg p "$p" --arg q "$q" '{cards: ([range(10) | {file: null, title: "old \(.)", body: "Do it.", time: "2026-11-01T00:00:0\(.)Z", id: "c20261101T00000\(.)-x-0", card: null}]
    + [{file: null, title: "p", body: "Do p.", time: "2026-11-01T00:01:00Z", id: $p, card: null, parent: 9},
       {file: null, title: "q", body: "Do q.", time: "2026-11-01T00:01:01Z", id: $q, card: null, parent: 20}])}' > "$ST/testactions/cards.json"
  # The umbrella stays open and held while its parts are built.
  loop control hold 9 > /dev/null && loop control order 9 > /dev/null || fail "control hold 9 or control order 9 was refused"
  [ "$(loop control | jq -c .order)" = '[9]' ] || fail "control order 9 did not store [9]: $(loop control | jq -c .order)"
  fx_in 'for i in 1 2 3; do p=$(locked pick "" "" "$(cat "$STUB/issues.json")") || exit 1; echo "pick $i: $p"; done'
  [ "$RC" = 0 ] && [ "$(grep '^pick ' "$T/$CASE/run.out")" = "pick 1: $p 0 false"$'\n'"pick 2: $q 0 false"$'\n''pick 3: c20261101T000000-x-0 0 false' ] \
    || fail "with order [9], the split part $p of #9 and the follow-up $q of #20 (umbrella #9) were not picked first, before the ten older cards: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: once #20 closes, the open issues list it only in #9's parts (openissues(), no #20 with its umbrella),
# and a pick that read the umbrella alone, not the parts, left the follow-up $q of #20 unordered behind an older card.
t_cardorderumbshut() {
  setup "$(jq -cs . <(issue 9 2026-01-01 | jq -c '.parts = [{number: 20}]'))"; mkdir -p "$ST/testactions"
  local o=c20261101T000000-x-0 q=c20261101T000101-x-0
  jq -cn --arg o "$o" --arg q "$q" '{cards: [{file: null, title: "old", body: "Do it.", time: "2026-11-01T00:00:00Z", id: $o, card: null},
    {file: null, title: "q", body: "Do q.", time: "2026-11-01T00:01:01Z", id: $q, card: null, parent: 20}]}' > "$ST/testactions/cards.json"
  loop control hold 9 > /dev/null && loop control order 9 > /dev/null || fail "control hold 9 or control order 9 was refused"
  fx_in 'for i in 1 2; do p=$(locked pick "" "" "$(cat "$STUB/issues.json")") || exit 1; echo "pick $i: $p"; done'
  [ "$RC" = 0 ] && [ "$(grep '^pick ' "$T/$CASE/run.out")" = "pick 1: $q 0 false"$'\n'"pick 2: $o 0 false" ] \
    || fail "with order [9] and #20 closed, a part of #9 only, the follow-up $q of #20 was not picked before the older $o: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: an ordered issue went after every ordered card, or the unordered cards went before an ordered one:
# `order` [5, C] must start #5, then C, then the older unordered cards A and B.
t_cardordermix() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1))"; mkdir -p "$ST/testactions"
  local a=c20261101T000000-x-0 b=c20261101T000001-x-0 c=c20261101T000002-x-0
  jq -cn --arg a "$a" --arg b "$b" --arg c "$c" '{cards: [
    {file: null, title: "a", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: null},
    {file: null, title: "b", body: "Do b.", time: "2026-11-01T00:00:01Z", id: $b, card: null},
    {file: null, title: "c", body: "Do c.", time: "2026-11-01T00:00:02Z", id: $c, card: null}]}' > "$ST/testactions/cards.json"
  loop control order 5 "$c" > /dev/null || fail "control order 5 $c was refused"
  fx_in 'for i in 1 2 3 4; do p=$(locked pick "" "" "$(cat "$STUB/issues.json")") || exit 1; echo "pick $i: $p"; done'
  [ "$RC" = 0 ] && [[ $(grep '^pick ' "$T/$CASE/run.out") == "pick 1: c"*"-5 5 false"$'\n'"pick 2: $c 0 false"$'\n'"pick 3: $a 0 false"$'\n'"pick 4: $b 0 false" ]] \
    || fail "with order [5, $c], the picks were not #5, $c, $a, $b: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the order [C, 5] read as "an ordered issue goes first": card C is placed before #5, so it starts first.
t_cardordermixc() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1))"; mkdir -p "$ST/testactions"
  local c=c20261101T000002-x-0
  jq -cn --arg c "$c" '{cards: [{file: null, title: "c", body: "Do c.", time: "2026-11-01T00:00:02Z", id: $c, card: null}]}' > "$ST/testactions/cards.json"
  loop control order "$c" 5 > /dev/null || fail "control order $c 5 was refused"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'
  [ "$RC" = 0 ] && [ "$(grep -v '^conveyor:' "$T/$CASE/run.out")" = "$c 0 false" ] || fail "with order [$c, 5], the pick was not $c: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: pick() took the first ready issue's place from the order it read before adopt() took the closed
# issues out of it, and testpick() compared that old place with the new order's. With order [2, 3, 5, C] and #2 and #3
# closed, adopt() in the same pick saves [5, C]: the old place of #5 (2) let C (1 in the new order) start before #5.
t_cardorderadopt() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1))"; mkdir -p "$ST/testactions"
  local c=c20261101T000002-x-0
  jq -cn --arg c "$c" '{cards: [{file: null, title: "c", body: "Do c.", time: "2026-11-01T00:00:02Z", id: $c, card: null}]}' > "$ST/testactions/cards.json"
  loop control order 2 3 5 "$c" > /dev/null || fail "control order 2 3 5 $c was refused"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'
  [ "$(loop control | jq -c .order)" = "[5,\"$c\"]" ] || fail "the pick's adopt() did not take the closed #2 and #3 out of the order: $(loop control | jq -c .order)"
  [ "$RC" = 0 ] && [[ $(grep -v '^conveyor:' "$T/$CASE/run.out") == c*-5\ 5\ false ]] || fail "with order [2, 3, 5, $c] and #2 and #3 closed, the pick was not #5: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a card that more than one pin matches took the place of its own id, not the first place of any of
# them. With order [9, 5, P], P a split part of the held umbrella #9 and #5 ready, P is placed at 0 by #9, so it starts
# before #5; a rule that took P's id first would place it at 2 and start #5.
t_cardorderfirst() {
  setup "$(jq -cs . <(issue 9 2026-01-01) <(issue 5 2026-01-01 P1))"; mkdir -p "$ST/testactions"
  local p=c20261101T000100-x-0
  jq -cn --arg p "$p" '{cards: [{file: null, title: "p", body: "Do p.", time: "2026-11-01T00:01:00Z", id: $p, card: null, parent: 9}]}' > "$ST/testactions/cards.json"
  loop control hold 9 > /dev/null && loop control order 9 5 "$p" > /dev/null || fail "control hold 9 or control order 9 5 $p was refused"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'
  [ "$RC" = 0 ] && [ "$(grep -v '^conveyor:' "$T/$CASE/run.out")" = "$p 0 false" ] || fail "with order [9, 5, $p], #9 held and $p a part of #9, the pick was not $p: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the Board's Undo of a pin change sent a whole `control order` worked out from the pins its tab last
# saw, so a pin another tab set since (a tab at another address of the Board, which hears no answer of this one) was
# dropped. With --was, the order is saved only while the record holds those pins, checked under the lock.
t_cardorderwas() {
  setup '[]'
  local c=c20261101T000002-x-0 before out rc
  out=$(loop control order --was '[]' 7 2>&1) && [ "$(loop control | jq -c .order)" = '[7]' ] \
    || fail "control order --was [] 7 on a record with no pins was not saved: $out $(loop control | jq -c .order)"
  loop control order 7 "$c" > /dev/null || fail "control order 7 $c was refused"
  out=$(loop control order --was "[\"7\",\"$c\"]" "$c" 7 2>&1) && [ "$(loop control | jq -c .order)" = "[\"$c\",7]" ] \
    || fail "control order --was [7, $c] $c 7, sent while the record held [7, $c], was not saved: $out $(loop control | jq -c .order)"
  # Another tab pinned 9 since: an Undo worked out from [$c, 7] would drop it.
  loop control order "$c" 7 9 > /dev/null || fail "control order $c 7 9 was refused"
  before=$(cat "$ST/control.json")
  for w in "[\"$c\",\"7\"]" '[]' "[\"7\",\"$c\",\"9\"]"; do
    rc=0; out=$(loop control order --was "$w" 7 2>&1) || rc=$?
    [ "$rc" = 2 ] && [[ $out == *'the pins changed since this order was worked out; nothing changed'* ]] \
      || fail "control order --was $w 7, sent while the record held [$c, 7, 9], was not refused (exit $rc): $out"
  done
  for w in '7' '{"order":[]}' '[7]' 'not json'; do
    rc=0; out=$(loop control order --was "$w" 7 2>&1) || rc=$?
    [ "$rc" = 2 ] && [[ $out == *"--was: \"$w\" is not a JSON list of pins"* ]] || fail "control order --was '$w' 7 was not refused naming it (exit $rc): $out"
  done
  rc=0; out=$(loop control order --was "[\"$c\",\"7\",\"9\"]" 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == usage:* ]] || fail "control order --was with no issue was not refused with the usage (exit $rc): $out"
  [ "$(cat "$ST/control.json")" = "$before" ] || fail "a refused control order --was changed the control record: $(cat "$ST/control.json")"
}

# Bug it catches: `control order` took a word that is neither an issue number nor a card id, or stored part of the list
# before it refused. `control order 12 cfoo` is refused naming cfoo, and the record keeps its order as it was.
t_cardorderbad() {
  setup '[]'
  loop control order 7 > /dev/null || fail "control order 7 was refused"
  local before out rc=0; before=$(cat "$ST/control.json")
  out=$(loop control order 12 cfoo 2>&1) || rc=$?
  [ "$rc" != 0 ] && [[ $out == *'"cfoo" is not an issue number or a card id'* ]] || fail "control order 12 cfoo was not refused naming cfoo (exit $rc): $out"
  [ "$(cat "$ST/control.json")" = "$before" ] || fail "control order 12 cfoo changed the control record: $(cat "$ST/control.json")"
}
# Bug it catches: the Board's Undo of an Unpin sends a whole order worked out from the pins its tab last saw. Card A
# and card B pinned; A unpinned, then #22 put first: [22, B]. Another tab pins #23, and the first tab, not seeing it
# yet, sends the Undo as `control order --was '["22","B"]' 22 A B`: with no check, the order dropped #23. It is refused
# and the record stays; with the pins it names, it is set. --was on unpin is refused. (The other shapes of --was are in
# t_cardorderwas.)
t_cardorderif() {
  setup '[]'
  local a=c20261101T000001-alpha-0 b=c20261101T000002-alpha-0 before out rc=0
  loop control order 22 "$b" 23 > /dev/null || fail "control order 22 B 23 was refused"
  before=$(cat "$ST/control.json")
  out=$(loop control order --was "[\"22\",\"$b\"]" 22 "$a" "$b" 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == *'the pins changed since this order was worked out; nothing changed'* ]] && [ "$(cat "$ST/control.json")" = "$before" ] \
    || fail "control order --was [22, B] 22 A B, with pins [22, B, 23]: exit $rc, said: $out; record $(jq -c .order "$ST/control.json")"
  [ "$(ctlrec order --was "[\"22\",\"$b\",\"23\"]" 22 "$a" "$b" 23 | jq -c .order)" = "[22,\"$a\",\"$b\",23]" ] \
    || fail "control order --was [22, B, 23] 22 A B 23, with those pins, did not set them: $(jq -c .order "$ST/control.json")"
  before=$(cat "$ST/control.json"); rc=0
  out=$(loop control unpin --was "[\"22\",\"$a\",\"$b\",\"23\"]" 22 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == *'"--was" is not an issue number or a card id'* ]] && [ "$(cat "$ST/control.json")" = "$before" ] \
    || fail "control unpin --was [22, A, B, 23] 22 was not refused naming --was, or changed the record (exit $rc): $out"
  # Bug it catches: a --was check that refuses only a stale list missing a pin. From [22, B, 23], another tab unpins
  # #23; the first tab, still seeing [22, B, 23], moves #23 up. The stale list holds one pin more than the record, and
  # the move must not pin #23 again.
  loop control order 22 "$b" 23 > /dev/null && loop control unpin 23 > /dev/null || fail "control order 22 B 23 or control unpin 23 was refused"
  before=$(cat "$ST/control.json"); rc=0
  out=$(loop control order --was "[\"22\",\"$b\",\"23\"]" 22 23 "$b" 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == *'the pins changed since this order was worked out; nothing changed'* ]] && [ "$(cat "$ST/control.json")" = "$before" ] \
    || fail "control order --was [22, B, 23] 22 23 B, with pins [22, B] after #23 was unpinned: exit $rc, said: $out; record $(jq -c .order "$ST/control.json")"
}

# Bug (issue 2095): `control order` sent the running loop nothing, so an issue pinned first waited for the loop's turn
# to end on its own. An order wakes (URG) the process loop.json names, as a hold or a release does. The stand-in loop
# notes each URG its trap gets.
t_cardorderwake() {
  setup "$(jq -cs . <(issue 4 2026-01-01))"
  # The stand-in writes its timer's pid as it is ready, so the case stops the timer as well as the stand-in.
  bash -c 'trap "echo urg >> \"\$0.urg\"" URG; sleep 60 & s=$!; echo "$s" > "$0.ready"; while kill -0 "$s" 2>/dev/null; do wait "$s"; done' "$STUB/loop" & e=$! # sleep: the stand-in loop's own wait
  wait_until '[ -s "$STUB/loop.ready" ]' || fail "the stand-in loop did not start"
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$ST/loop.json"
  loop control order 4 > /dev/null || fail "control order 4 was refused"
  WAIT_CEILING=$(loadlimit 10) wait_until '[ -s "$STUB/loop.urg" ]' || fail "control order 4 did not wake the loop loop.json names: $(cat "$ST/loop.json")"
  kill "$(cat "$STUB/loop.ready")" "$e" 2>/dev/null; wait "$e" 2>/dev/null; return 0
}
