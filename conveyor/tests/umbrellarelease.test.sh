#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: `control release <issue>` of the umbrella of a split into cards with no GitHub issue
# (splitrefuse --cards, lib/control.sh; umbrellaparts(), lib/testcardact.sh), and `control hold <issue>` of an issue
# with a card in flight (holdflight(), lib/control.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A card record line: <card> <issue> <step> [<reason>].
recln() { jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --arg r "${4:-}" '{card: $c, issue: $n, step: $s, time: "2026-12-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: $r}'; }

# Bug it catches (the owner's release of a held, split issue): `control release 7` on the umbrella of a split into
# cards stopped at the umbrella and released nothing, so its parts kept the hold they were made with and the loop went
# idle. Now the release is saved on #7 (dated in released), #7 stays held as the umbrella, and each part held by its
# hold (filedheld) loses it, one line each. A part that waits on a part not done stays held by that wait and its line
# says so, whether the issue's hold held it ($b) or not ($w); a part that waits on a part closed ALREADY-DONE is done
# waiting, as the pick reads it ($e). A part with a hold of its own, and one whose card waits for the owner's yes to a
# visible change, stay as they are, and their lines say why. The record is over 128 KiB ($o's body): Linux refuses an
# argument that long, so a record passed as one left the parts held. A second release of #8, whose one part the first
# released, says that none is held, with #8 in the line (bug: an empty card field shifted the fields of the line).
t_umbrellarelease() {
  setup "$(jq -cs . <(issue 7 2026-01-01) <(issue 8 2026-01-01))"
  loop control hold 7 8 >/dev/null || fail "hold 7 8 was refused"
  local a=c20261201T000001-x-0 b=c20261201T000002-x-0 o=c20261201T000003-x-0 v=c20261201T000004-x-0 vc=c20261201T000005-x-0
  local d=c20261201T000006-x-0 dc=c20261201T000007-x-0 e=c20261201T000008-x-0 w=c20261201T000009-x-0 p=c20261201T000010-x-0
  { recln c1-7 7 split | jq -c --arg a "$a" --arg b "$b" --arg o "$o" --arg v "$v" --arg d "$d" --arg e "$e" --arg w "$w" \
      '.split = {verdict: "split", filed: [], cards: [$a, $b, $o, $v, $d, $e, $w]}'
    recln c1-8 8 split | jq -c --arg p "$p" '.split = {verdict: "split", filed: [], cards: [$p]}'
    recln "$vc" 0 picked | jq -c --arg v "$v" '.entry = $v'
    recln "$vc" 0 blocked "visible to customers or staff: needs Dana's yes: the page shows prices"
    recln "$dc" 0 picked | jq -c --arg d "$d" '.entry = $d'
    recln "$dc" 0 closed "ALREADY-DONE: main does it"; } > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg a "$a" --arg b "$b" --arg o "$o" --arg v "$v" --arg vc "$vc" --arg d "$d" --arg dc "$dc" \
    --arg e "$e" --arg w "$w" --arg p "$p" --arg big "$(head -c 140000 /dev/zero | tr '\0' x)" '
    {id: null, card: null, title: "t", body: "Do it.", label: "Split part of #7", parent: 7, foreman: false} as $x
    | {cards: [$x + {id: $a, held: true, filedheld: true}, $x + {id: $b, held: true, filedheld: true, body: "Do b.\n\nDepends on: \($a)"},
        $x + {id: $o, held: true, reheld: true, body: $big}, $x + {id: $v, card: $vc}, $x + {id: $d, card: $dc},
        $x + {id: $e, held: true, filedheld: true, body: "Do e.\n\nDepends on: \($d)"}, $x + {id: $w, body: "Do w.\n\nDepends on: \($a)"},
        $x + {id: $p, held: true, filedheld: true, label: "Split part of #8", parent: 8}]}' > "$ST/testactions/cards.json" || fail "the parts could not be written"
  rc=0; err=$(loop control release 7 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] || fail "control release 7, the umbrella of a split into cards, exited $rc: $err"
  for want in "conveyor: card $a, a part of #7, is released: it is picked in its turn" \
    "conveyor: card $b, a part of #7, is released from the hold of #7 but stays held: it waits on card $a, which has not landed; it is picked in its turn once that card lands" \
    "conveyor: card $w, a part of #7, stays held: it waits on card $a, which has not landed; it is picked in its turn once that card lands" \
    "conveyor: card $e, a part of #7, is released: it is picked in its turn" \
    "conveyor: card $o, a part of #7, stays held: it has a hold of its own; release it with \`conveyor.sh control release $o\`" \
    "conveyor: card $v, a part of #7, stays held: its card $vc waits for your yes to a visible change; answer it in Needs you on the Board"; do
    grep -qxF "$want" <<<"$err" || fail "control release 7 did not print the line: $want; it printed: $err"
  done
  [ "$(jq -c '[.held, (.released["7"] | type)]' "$ST/control.json")" = '[[7,8],"string"]' ] \
    || fail "control release 7 did not keep #7 held as the umbrella with its release dated: $(cat "$ST/control.json")"
  [ "$(jq -c '[.cards[] | .held // false]' "$ST/testactions/cards.json")" = '[false,false,true,false,false,false,false,true]' ] \
    || fail "control release 7 did not release only the parts held by #7's hold: $(jq -c '[.cards[] | {id, held}]' "$ST/testactions/cards.json")"
  loop control release 8 >/dev/null 2>&1 || fail "the first control release 8 was refused"
  rc=0; err=$(loop control release 8 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] && grep -qxF "conveyor: #8 is the umbrella of a split: none of its parts is held by its hold, so no part was released" <<<"$err" \
    || fail "a second control release 8 (exit $rc) did not say that no part of #8 is held: $err"
}

# Bug it catches (the owner's hold of an issue the loop has picked): `control hold 7` while a card of #7 was in flight
# printed only "saved", which the Foreman read as a stop, though the card ran on and split. Now a line on stderr names
# the card, says it runs on and that the hold counts for its split parts and the next card. #8, whose card landed, gets
# no such line, and the hold is saved for both.
t_holdflight() {
  setup "$(jq -cs . <(issue 7 2026-01-01) <(issue 8 2026-01-01))"
  { recln c20261201T000001-x-7 7 picked; recln c20261201T000001-x-7 7 worktree
    recln c20261201T000002-x-8 8 picked; recln c20261201T000002-x-8 8 landed; } > "$ST/cards.jsonl"
  local rc=0 out err
  out=$(loop control hold 7 8 2>"$T/holdflight.err") || rc=$?; err=$(<"$T/holdflight.err")
  [ "$rc" = 0 ] && [ "$out" = "conveyor: control hold 7 8: saved" ] || fail "control hold 7 8 exited $rc, printing: $out $err"
  grep -qxF "conveyor: #7 has card c20261201T000001-x-7 in flight, and the hold does not stop it: the card runs on. The hold counts for the split parts of that card and for the next card of #7" <<<"$err" \
    || fail "control hold 7, with card c20261201T000001-x-7 in flight, did not say that the card runs on: $err"
  ! grep -q '#8' <<<"$err" || fail "control hold 8, whose card landed, named a card in flight: $err"
  jq -e '.held | contains([7, 8])' "$ST/control.json" >/dev/null || fail "control hold 7 8 did not save both holds: $(cat "$ST/control.json")"
}
