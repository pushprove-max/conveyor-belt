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

# A turn reused a saved closed part to close its parent after the owner reopened the part.
t_savedparent() {
  setup "[$(issue 4 2026-01-01)]"
  echo "4 5" > "$STUB/subs"
  issue 5 2026-01-02 > "$STUB/reopened"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 1
    openissues "$FIELDS" > "$ISSUES" &&
      jq -e ".[0].parts[0].open == false" "$ISSUES" >/dev/null || exit 2
    jq -cs ".[0] + [.[1]]" "$STUB/issues.json" "$STUB/reopened" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json" || exit 3
    declare -A shuts=() took=() mine=()
    building=0 others=0 cap=1 left=-1 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl)
    turnask
    [ "$asking" = 1 ] && asked >/dev/null && jq -e "any(.number == 4 and .parts[0].open)" "$ISSUES" >/dev/null'
  [ "$RC" = 0 ] && [ ! -s "$STUB/closed" ] ||
    fail "turn or reader closed #4 after #5 reopened (exit $RC): $(cat "$T/$CASE/run.out")"
}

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
    --arg e "$e" --arg w "$w" --arg p "$p" '
    {id: null, card: null, title: "t", body: "Do it.", label: "Split part of #7", parent: 7, foreman: false} as $x
    | {cards: [$x + {id: $a, held: true, filedheld: true}, $x + {id: $b, held: true, filedheld: true, body: "Do b.\n\nDepends on: \($a)"},
        $x + {id: $o, held: true, reheld: true, body: ("x" * 140000)}, $x + {id: $v, card: $vc}, $x + {id: $d, card: $dc},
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

# Bug it catches (F1 of the review of #3230): the release of #7 printed no line for part $b, which the pick had given a
# card blocked on its shut sibling $a, as the line of a waiting part needed a part with no card. The split of #7: $b
# depends on $a, $a's card $ac is shut by the owner, and $b has card $bc blocked on it (the picked and blocked lines
# partshut(), lib/partwait.sh, writes); no part is held.
t_umbrellashutwait() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"
  local a=c20261201T000001-x-0 b=c20261201T000002-x-0 ac=c20261201T000003-x-0 bc=c20261201T000004-x-0 rc=0 err
  { recln c1-7 7 split | jq -c --arg a "$a" --arg b "$b" '.split = {verdict: "split", filed: [], cards: [$a, $b]}'
    recln "$ac" 0 picked | jq -c --arg a "$a" '.entry = $a'
    recln "$ac" 0 closed "shut by the owner"
    recln "$bc" 0 picked | jq -c --arg b "$b" '.entry = $b'
    recln "$bc" 0 blocked "waits on $ac (t), which was shut without landing: retry the sibling, or shut this part" | jq -c --arg k "$ac" '.waitsOn = $k'; } > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg a "$a" --arg b "$b" --arg ac "$ac" --arg bc "$bc" '
    {title: "t", label: "Split part of #7", parent: 7, foreman: false, file: null} as $x
    | {cards: [$x + {id: $a, card: $ac, body: "Do a."}, $x + {id: $b, card: $bc, depBlocks: [$bc], body: "Do b.\n\nDepends on: \($a)"}]}' \
    > "$ST/testactions/cards.json" || fail "the parts could not be written"
  loop control hold 7 >/dev/null 2>&1 || fail "hold 7 was refused"
  err=$(loop control release 7 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] || fail "control release 7 exited $rc: $err"
  grep -qxF "conveyor: card $b, a part of #7, stays blocked: it waits on card $ac, which was shut without landing; retry that card with \`conveyor.sh retry $ac\`, or shut this part" <<<"$err" \
    || fail "control release 7 did not name part $b, blocked on the shut card $ac: $err"
}

# Bug it catches (F2 of the review of #3230): the Board's Order first, `release --plain 7`, on the umbrella of a split
# into cards released its parts but kept #7 held, so the Undo's `hold --released` skipped #7 and the parts stayed
# released. Now it is refused as before, and nothing changes: the parts keep #7's hold and #7 has no release date.
t_umbrellaplain() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"
  local a=c20261201T000001-x-0 rc=0 err
  loop control hold 7 >/dev/null 2>&1 || fail "hold 7 was refused"
  recln c1-7 7 split | jq -c --arg a "$a" '.split = {verdict: "split", filed: [], cards: [$a]}' > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg a "$a" '{cards: [{id: $a, card: null, title: "t", body: "Do a.", label: "Split part of #7",
    parent: 7, foreman: false, file: null, held: true, filedheld: true}]}' > "$ST/testactions/cards.json" || fail "the part could not be written"
  err=$(loop control release --plain 7 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 2 ] && grep -qF "conveyor: #7 is the umbrella of the split of card c1-7" <<<"$err" \
    || fail "control release --plain 7, the umbrella of a split into cards, was not refused (exit $rc): $err"
  [ "$(jq -c '[.cards[0].held, .cards[0].filedheld]' "$ST/testactions/cards.json")" = '[true,true]' ] \
    || fail "control release --plain 7 released part $a: $(cat "$ST/testactions/cards.json")"
  [ "$(jq -c '[.held, .released["7"]]' "$ST/control.json")" = '[[7],null]' ] \
    || fail "control release --plain 7 changed the record of #7: $(cat "$ST/control.json")"
}

# Bug it catches (the owner's hold of an issue the loop has picked): `control hold 7` while a card of #7 was in flight
# printed only "saved", which the Foreman read as a stop, though the card ran on and split. Now a line on stderr names
# the card, says it runs on and that the hold can miss its split parts but counts for the next card. #8, whose card landed, gets
# no such line, and the hold is saved for both.
t_holdflight() {
  setup "$(jq -cs . <(issue 7 2026-01-01) <(issue 8 2026-01-01))"
  { recln c20261201T000001-x-7 7 picked; recln c20261201T000001-x-7 7 worktree
    recln c20261201T000002-x-8 8 picked; recln c20261201T000002-x-8 8 landed; } > "$ST/cards.jsonl"
  local rc=0 out err
  out=$(loop control hold 7 8 2>"$T/holdflight.err") || rc=$?; err=$(<"$T/holdflight.err")
  [ "$rc" = 0 ] && [ "$out" = "conveyor: control hold 7 8: saved" ] || fail "control hold 7 8 exited $rc, printing: $out $err"
  grep -qxF "conveyor: #7 has card c20261201T000001-x-7 in flight, and the hold does not stop it: the card runs on. The hold counts for the next card of #7. Split parts inherit it only if the split has yet to read the hold." <<<"$err" \
    || fail "control hold 7, with card c20261201T000001-x-7 in flight, did not say that the card runs on: $err"
  ! grep -q '#8' <<<"$err" || fail "control hold 8, whose card landed, named a card in flight: $err"
  jq -e '.held | contains([7, 8])' "$ST/control.json" >/dev/null || fail "control hold 7 8 did not save both holds: $(cat "$ST/control.json")"
}

# Bug it catches (hf89f0a9d5f95): holding a released collaborator issue (kept body in RELBODIES) after pick and before
# the card reads its brief (no worktree line yet) drops the released sum so cardopen() blocks it; holdflight() still
# printed that the card runs on. Once the card has a worktree line it truly runs on.
t_holdflightrelbody() {
  setup "$(jq -cs . <(issue 7 2026-01-01) <(issue 8 2026-01-01))"
  mkdir -p "$ST/released-bodies" && printf 'body of 7\n' > "$ST/released-bodies/7.md" && printf 'body of 8\n' > "$ST/released-bodies/8.md"
  { recln c20261201T000001-x-7 7 picked
    recln c20261201T000002-x-8 8 picked; recln c20261201T000002-x-8 8 worktree; } > "$ST/cards.jsonl"
  local rc=0 out err
  out=$(loop control hold 7 8 2>"$T/holdflightrel.err") || rc=$?; err=$(<"$T/holdflightrel.err")
  [ "$rc" = 0 ] && [ "$out" = "conveyor: control hold 7 8: saved" ] || fail "control hold 7 8 exited $rc, printing: $out $err"
  grep -qxF "conveyor: #7 has card c20261201T000001-x-7 in flight: the hold drops your release, so if the card has not read its brief yet it will block before the build and ask for another release; else it runs on. The hold counts for the next card of #7." <<<"$err" \
    || fail "control hold 7 (with kept released body, before worktree) did not warn of the pre-build block: $err"
  grep -qxF "conveyor: #8 has card c20261201T000002-x-8 in flight, and the hold does not stop it: the card runs on. The hold counts for the next card of #8. Split parts inherit it only if the split has yet to read the hold." <<<"$err" \
    || fail "control hold 8 (after worktree) did not print the runs-on notice: $err"
}

# Bug it catches (hb836e49cd651 & h9d293c27a563): when part B depended on A and C, B blocked on shut A, and A was then
# marked done with `shut <A> --done` before the next pick while C still waited, `control release 7` told the owner to
# retry A even though A was already done. It must say B waits on C and never tell the owner to retry A.
t_umbrellashutdone() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"
  local a=c20261201T000001-x-0 b=c20261201T000002-x-0 c=c20261201T000003-x-0 ac=c20261201T000004-x-0 bc=c20261201T000005-x-0 rc=0 err
  { recln c20261201T000000-x-7 7 split | jq -c --arg a "$a" --arg b "$b" --arg c "$c" '.result = "split" | .split = {mode: "on", hash: "h", size: {areas: 1, chars: 100, doneWhen: 1, files: 1}, verdict: "split", why: "w", filed: [], cards: [$a, $b, $c]}'
    recln "$ac" 0 picked | jq -c --arg a "$a" '.entry = $a'
    recln "$ac" 0 closed "shut by the owner"
    recln "$bc" 0 picked | jq -c --arg b "$b" '.entry = $b'
    recln "$bc" 0 blocked "waits on $ac (t), which was shut without landing: retry the sibling, or shut this part" | jq -c --arg k "$ac" '.waitsOn = $k'; } > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg a "$a" --arg b "$b" --arg c "$c" --arg ac "$ac" --arg bc "$bc" '
    {title: "t", label: "Split part of #7", parent: 7, foreman: false, file: null} as $x
    | {cards: [$x + {id: $a, card: $ac, body: "Do a."}, $x + {id: $c, card: null, body: "Do c."},
        $x + {id: $b, card: $bc, depBlocks: [$bc], body: "Do b.\n\nDepends on: \($a)\nDepends on: \($c)"}]}' \
    > "$ST/testactions/cards.json" || fail "the parts could not be written"
  loop shut "$ac" --done >/dev/null 2>&1 || fail "shut $ac --done was refused"
  loop control hold 7 >/dev/null 2>&1 || fail "hold 7 was refused"
  err=$(loop control release 7 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] || fail "control release 7 exited $rc: $err"
  ! grep -qF "retry $ac" <<<"$err" || fail "control release 7 told the owner to retry already-done card $ac: $err"
  grep -qxF "conveyor: card $b, a part of #7, stays held: it waits on card $c, which has not landed; it is picked in its turn once that card lands" <<<"$err" \
    || fail "control release 7 did not report that part $b now waits on $c: $err"
}

# Bug it catches (F6): umbrellaparts() treated a damaged cards.json as [], reporting that no part is held and returning 0
# when the owner released an umbrella issue. Damaged file must fail and say parts were not released; missing file keeps
# the present message and exit 0.
t_umbrellabadcards() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"
  local a=c20261201T000001-x-0 rc=0 err
  recln c1-7 7 split | jq -c --arg a "$a" '.split = {verdict: "split", filed: [], cards: [$a]}' > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && printf '{broken\n' > "$ST/testactions/cards.json" || fail "could not write damaged cards.json"
  loop control hold 7 >/dev/null 2>&1 || fail "hold 7 was refused"
  err=$(loop control release 7 2>&1 >/dev/null) || rc=$?
  [ "$rc" != 0 ] && grep -q 'were not released; run the release again' <<<"$err" \
    && ! grep -q 'none of its parts is held' <<<"$err" \
    && [ "$(cat "$ST/testactions/cards.json")" = '{broken' ] \
    || fail "control release 7 did not fail closed on damaged cards.json (rc=$rc): $err"
  rm -f "$ST/testactions/cards.json"
  rc=0; err=$(loop control release 7 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] && grep -qxF "conveyor: #7 is the umbrella of a split: none of its parts is held by its hold, so no part was released" <<<"$err" \
    || fail "control release 7 with no cards.json did not keep present message (rc=$rc): $err"
  # Bug it catches (E10): a FIFO at cards.json must fail immediately instead of blocking in jq.
  mkfifo "$ST/testactions/cards.json" || fail "could not create FIFO cards.json"
  rc=0; err=$(timeout "$(loadlimit 10)" env CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" control release 7 2>&1 >/dev/null) || rc=$?
  rm -f "$ST/testactions/cards.json"
  [ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q 'were not released; run the release again' <<<"$err" \
    || fail "control release 7 did not fail fast on FIFO cards.json (rc=$rc): $err"
}
