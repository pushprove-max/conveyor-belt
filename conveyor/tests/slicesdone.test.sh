#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1920): the umbrella of a split into cards with no GitHub issue (umbrellas(), lib/slices.sh) closes,
# with no hand step, once each slice landed, ended ALREADY-DONE, or was shut with `shut <card> --done`
# (partdone(), lib/partwait.sh); a slice shut without landing keeps it open. `retry <umbrella>` gives back its slices
# that are blocked, shut or lost from the queue, and none that landed (umbrellaback(), lib/partwait.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The helpers are named sd*: every case file is sourced into one shell.
SDA=c20261101T000001-main-0 SDB=c20261101T000002-main-0 SDC=c20261101T000003-main-0
# sdline <card> <step> [<extra json>]: one line of the records, of a card with no GitHub issue.
sdline() {
  local x='{}'; [ -z "${3:-}" ] || x=$3
  jq -cn --arg c "$1" --arg s "$2" --argjson x "$x" \
    '{card: $c, issue: 0, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"} + $x'
}

# Bug it catches (#1920): an umbrella whose slices were each done on main stays open until the owner closes it by
# hand (TADONE, lib/testaction.sh, no longer reading a closed ALREADY-DONE line or partdone()'s landed line with no
# commit as done), or one closes with a slice shut without landing (TADONE reading the owner's shut as done).
# The open umbrella #7 is split into the slice cards A, B and C: A landed at main's commit, B ended ALREADY-DONE (a
# closed line whose reason is no shut), and C was shut by the owner (a plain shut: no landed line). With C only shut,
# #7 stays open; once `shut C --done` writes C its landed line, the next turn closes #7 and releases it from held.
t_slicesdoneclose() {
  local h out
  setup "[$(issue 7 2026-11-01)]"; mkdir -p "$ST/testactions"; h=$(git -C "$R" rev-parse HEAD)
  jq -c '.held = [7]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  jq -cn --arg a "$SDA" --arg b "$SDB" --arg c "$SDC" '{cards: [$a, $b, $c] | to_entries | map({title: "Part \(.key + 1)", body: "Do it.",
    time: "2026-11-01T00:00:00Z", id: .value, card: .value, label: "Split part of #7", parent: 7})}' > "$ST/testactions/cards.json"
  { jq -cn --arg a "$SDA" --arg b "$SDB" --arg c "$SDC" '{card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0},
      result: "split", sha: "", reason: "", repo: "main", split: {mode: "on", hash: "h", verdict: "split", why: "", size: {doneWhen: 3, files: 1, areas: 0, chars: 9}, cards: [$a, $b, $c], filed: []}}'
    sdline c1-7 closed | jq -c '.issue = 7 | .reason = "split into three parts"'
    sdline "$SDA" picked; sdline "$SDA" landed "$(jq -cn --arg h "$h" '{sha: $h, product: false}')"
    sdline "$SDB" picked; sdline "$SDB" closed '{"reason": "ALREADY-DONE: src/app.sh does it"}'
    sdline "$SDC" picked; sdline "$SDC" closed '{"reason": "shut by the owner"}'; } > "$ST/cards.jsonl"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] \
    || fail "umbrellas() closed #7 with its slice C only shut, not landed (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
  out=$(loop shut "$SDC" --done 2>&1) || fail "shut $SDC --done failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    || fail "umbrellas() did not close and release #7 with A landed, B ALREADY-DONE and C shut --done (exit $RC): $(cat "$STUB/closed" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# The open umbrella #7, held, split into the slice cards A, B and C, C depending on B: A landed at main's commit (its
# entry trimmed off the queue), B was blocked and then shut by the owner, with kept work (its entry still in the queue), and C was given
# back once and then lost its entry to a shut (its lines in the retried file alone).
sdback() {
  local h
  setup "[$(issue 7 2026-11-01)]"; mkdir -p "$ST/testactions" "$ST/kept/$SDB"; h=$(git -C "$R" rev-parse HEAD)
  jq -c '.held = [7]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  jq -cn --arg b "$SDB" '{cards: [{title: "Part 2", body: "Do it.", time: "2026-11-01T00:00:00Z", id: $b, card: $b, label: "Split part of #7", parent: 7}]}' > "$ST/testactions/cards.json"
  { jq -cn --arg a "$SDA" --arg b "$SDB" --arg c "$SDC" '{card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0},
      result: "split", sha: "", reason: "", repo: "main", split: {mode: "on", hash: "h", verdict: "split", why: "", size: {doneWhen: 3, files: 1, areas: 0, chars: 9},
      slices: [range(3) as $i | {title: "Part \($i + 1)", doneWhen: ["part \($i + 1) is done"], covers: [$i + 1], dependsOn: (if $i == 2 then [2] else [] end)}], cards: [$a, $b, $c], filed: []}}'
    sdline c1-7 closed | jq -c '.issue = 7 | .reason = "split into three parts"'
    sdline "$SDA" picked '{"noIssue": "Split part of #7"}'; sdline "$SDA" landed "$(jq -cn --arg h "$h" '{sha: $h, product: false}')"
    sdline "$SDB" picked '{"noIssue": "Split part of #7"}'; sdline "$SDB" blocked '{"reason": "the build failed"}'
    sdline "$SDB" closed '{"reason": "shut by the owner"}'; } > "$ST/cards.jsonl"
  { sdline "$SDC" picked '{"noIssue": "Split part of #7"}'; sdline "$SDC" blocked '{"reason": "the build failed", "retriedAt": "2026-11-01T00:02:00Z"}'; } > "$ST/retried.jsonl"
}
# sdafter <line>: of the retry's output on stdin, the lines that follow <line> (it must be there) up to the next slice's line.
sdafter() {
  awk -v l="$1" 'f && /^conveyor: slice / {exit} f {print} $0 == l {f = 1; n = 1} END {exit !n}'
}
# Bug it catches (#1920): `retry <umbrella>` was refused, as the umbrella's own card closed when it split, so a slice
# that was shut or lost its entry stayed off the queue, and the umbrella stayed open for good. Now the retry gives
# back B (shut) and C (lost: its entry put back from the split line, with its id, so its `Depends on:` still names B),
# one line each, leaves A (landed) off the queue, releases #7; once B and C land, the next turn closes #7.
t_slicesdoneback() {
  local h out cb cc
  sdback; h=$(git -C "$R" rev-parse HEAD)
  out=$(loop retry 7 2>&1) || fail "retry 7 of the umbrella failed: $out"
  [ "$(grep -c '^conveyor: slice ' <<<"$out")" = 2 ] \
    && sdafter "conveyor: slice 2 of #7, card $SDB, is given back: it was shut without landing" <<<"$out" | grep -q "^conveyor: card $SDB can be picked again" \
    && sdafter "conveyor: slice 3 of #7, card $SDC, is given back: it had no entry in the queue, which is put back from the split line" <<<"$out" | grep -q "^conveyor: card $SDC had no entry in the record" \
    && [ -d "$ST/kept/$SDB" ] \
    || fail "retry 7 did not print one line for each of B and C given back, each followed by its retry's own lines, or did not keep B's kept work: $out"
  [ "$(jq -c '[.cards[].id] | sort' "$ST/testactions/cards.json")" = "$(jq -cn --arg b "$SDB" --arg c "$SDC" '[$b, $c] | sort')" ] \
    && [ "$(jq -r --arg c "$SDC" '.cards[] | select(.id == $c) | .body | splits("\n") | select(startswith("Depends on:"))' "$ST/testactions/cards.json")" = "Depends on: $SDB" ] \
    || fail "retry 7 did not queue exactly B and C, C keeping its id and its Depends on: $SDB: $(cat "$ST/testactions/cards.json")"
  [ -z "$(jq -c --arg b "$SDB" 'select(.card == $b)' "$ST/cards.jsonl")" ] && [ -n "$(jq -c --arg a "$SDA" 'select(.card == $a and .step == "landed")' "$ST/cards.jsonl")" ] \
    && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    || fail "retry 7 left B's lines in the records, moved A's landed line, or released #7, which its split holds until each slice lands: $(cat "$ST/cards.jsonl") $(jq -c .held "$ST/control.json")"
  cb=$(jq -r --arg b "$SDB" '.cards[] | select(.id == $b) | .card' "$ST/testactions/cards.json"); cc=$(jq -r --arg c "$SDC" '.cards[] | select(.id == $c) | .card' "$ST/testactions/cards.json")
  { sdline "$cb" picked; sdline "$cb" landed "$(jq -cn --arg h "$h" '{sha: $h, product: false}')"
    sdline "$cc" picked; sdline "$cc" landed "$(jq -cn --arg h "$h" '{sha: $h, product: false}')"; } >> "$ST/cards.jsonl"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] \
    || fail "umbrellas() did not close #7 once its given-back slices B and C landed (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
}
# Bug it catches: `retry <umbrella> --fresh` gave the slices back with their kept work, so B's next card started from
# the work the owner asked to drop. Now B's kept folder moves to a dated folder, and the line says it builds from nothing.
# Here B is blocked, not shut (a slice left blocked is given back too), and C was never picked (no line in the retried
# file): a slice shut before its pick lost its entry with no card line, and partrestore() found no picked line to
# rebuild it from, so it stayed off the queue. Now it is put back too.
t_slicesdonefresh() {
  local out
  sdback; : > "$ST/retried.jsonl"
  jq -c --arg b "$SDB" 'select((.card == $b and .step == "closed") | not)' "$ST/cards.jsonl" > "$STUB/cards.new" && mv "$STUB/cards.new" "$ST/cards.jsonl"
  out=$(loop retry 7 --fresh 2>&1) || fail "retry 7 --fresh of the umbrella failed: $out"
  [ ! -e "$ST/kept/$SDB" ] && compgen -G "$ST/kept-dropped/*/$SDB" > /dev/null \
    && sdafter "conveyor: slice 2 of #7, card $SDB, is given back: it was blocked" <<<"$out" | grep -q '^conveyor: its next card builds from nothing; its kept work is in ' \
    || fail "retry 7 --fresh did not drop B's kept work, or did not say B builds from nothing: $out $(ls -R "$ST/kept" "$ST/kept-dropped" 2>&1)"
  sdafter "conveyor: slice 3 of #7, card $SDC, is given back: it had no entry in the queue, which is put back from the split line" <<<"$out" | grep -qxF 'conveyor: its next card builds from nothing; it had no kept work' \
    && [ "$(jq -r --arg c "$SDC" '.cards[] | select(.id == $c) | "\(.card) \(.title)"' "$ST/testactions/cards.json")" = "$SDC Part 3" ] \
    || fail "retry 7 --fresh did not put back C, never picked, from its split line: $out $(cat "$ST/testactions/cards.json")"
}
# Review E1. Bug it catches: a slice landed by `land-branch <slice id>` is landed by a card whose picked line names
# the slice's branch, not its entry (pickbranch()): once the trim drops the entry (tcput()), nothing linked that card
# to the slice, so `retry <umbrella>` gave the slice back as blocked and `retry <slice>` rebuilt its entry
# (partrestore()). Here A was picked and blocked (its lines given back), then landed by the land-branch card L.
t_slicesdonebranch() {
  local h out l=c20261101T000009-main-0
  sdback; h=$(git -C "$R" rev-parse HEAD)
  jq -c --arg a "$SDA" 'select(.card != $a)' "$ST/cards.jsonl" > "$STUB/cards.new" && mv "$STUB/cards.new" "$ST/cards.jsonl"
  { sdline "$SDA" picked '{"noIssue": "Split part of #7"}'; sdline "$SDA" blocked '{"reason": "the build failed", "retriedAt": "2026-11-01T00:02:00Z"}'; } >> "$ST/retried.jsonl"
  { sdline "$l" picked "$(jq -cn --arg a "$SDA" '{branch: $a, title: "Part 1", base: "x"}')"
    sdline "$l" landed "$(jq -cn --arg h "$h" '{sha: $h, product: false}')"; } >> "$ST/cards.jsonl"
  out=$(loop retry "$SDA" 2>&1) && fail "retry $SDA of the slice landed by land-branch card $l did not refuse: $out"
  grep -qF "its part was done already, as card $l" <<<"$out" && [ -z "$(jq -c --arg a "$SDA" '.cards[] | select(.id == $a)' "$ST/testactions/cards.json")" ] \
    || fail "retry $SDA did not refuse, naming land-branch card $l, or put A's entry back: $out $(cat "$ST/testactions/cards.json")"
  out=$(loop retry 7 2>&1) || fail "retry 7 of the umbrella failed: $out"
  ! grep -q "^conveyor: slice 1 of #7" <<<"$out" && [ -z "$(jq -c --arg a "$SDA" '.cards[] | select(.id == $a)' "$ST/testactions/cards.json")" ] \
    || fail "retry 7 gave back slice A, landed by land-branch card $l: $out $(cat "$ST/testactions/cards.json")"
}
# Review F1 of #1920's follow-up. Bug it catches: the link from a land-branch card to the slice took one step only, so
# when `land-branch <slice id>` left card L1 blocked and `land-branch L1` (a branch named as that card) landed the
# slice as L2, nothing linked L2 to the slice once the trim dropped its entry: `retry <umbrella>` gave L1 back
# (umbrellaback()) and `retry <slice>` rebuilt the slice's entry (partrestore()). Here A was picked and blocked (its
# lines given back), then L1 (branch A) was blocked and L2 (branch L1) landed.
t_slicesdonebranchchain() {
  local h out l1=c20261101T000008-main-0 l2=c20261101T000009-main-0
  sdback; h=$(git -C "$R" rev-parse HEAD)
  jq -c --arg a "$SDA" 'select(.card != $a)' "$ST/cards.jsonl" > "$STUB/cards.new" && mv "$STUB/cards.new" "$ST/cards.jsonl"
  { sdline "$SDA" picked '{"noIssue": "Split part of #7"}'; sdline "$SDA" blocked '{"reason": "the build failed", "retriedAt": "2026-11-01T00:02:00Z"}'; } >> "$ST/retried.jsonl"
  { sdline "$l1" picked "$(jq -cn --arg a "$SDA" '{branch: $a, title: "Part 1", base: "x"}')"; sdline "$l1" blocked '{"reason": "the review found a fault"}'
    sdline "$l2" picked "$(jq -cn --arg b "$l1" '{branch: $b, title: "Part 1", base: "x"}')"
    sdline "$l2" landed "$(jq -cn --arg h "$h" '{sha: $h, product: false}')"; } >> "$ST/cards.jsonl"
  out=$(loop retry "$SDA" 2>&1) && fail "retry $SDA of the slice landed by land-branch card $l2 (branch $l1) did not refuse: $out"
  grep -qF "its part was done already, as card $l2" <<<"$out" && [ -z "$(jq -c --arg a "$SDA" '.cards[] | select(.id == $a)' "$ST/testactions/cards.json")" ] \
    || fail "retry $SDA did not refuse, naming land-branch card $l2 (branch $l1), or put A's entry back: $out $(cat "$ST/testactions/cards.json")"
  # #7 not held: this case is about which slices the retry gives back, not about the release of the umbrella's hold.
  jq -c '.held = []' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  out=$(loop retry 7 2>&1) || fail "retry 7 of the umbrella failed: $out"
  ! grep -q "^conveyor: slice 1 of #7" <<<"$out" && [ -n "$(jq -c --arg c "$l1" 'select(.card == $c)' "$ST/cards.jsonl")" ] \
    || fail "retry 7 gave back slice A, landed by land-branch card $l2 (branch $l1), as its blocked card $l1: $out"
}
# Review E3. Bug it catches: C, blocked waiting on its shut sibling B (partshut()), is given back with B by B's retry
# (partback()), but `retry <umbrella>` dropped that retry's lines, so C's line was never printed. Now it is.
t_slicesdonesibling() {
  local out
  sdback; : > "$ST/retried.jsonl"
  jq -c --arg c "$SDC" '.cards += [{title: "Part 3", body: "Do it.", time: "2026-11-01T00:00:00Z", id: $c, card: $c, label: "Split part of #7", parent: 7}]' \
    "$ST/testactions/cards.json" > "$STUB/tc.new" && mv "$STUB/tc.new" "$ST/testactions/cards.json"
  { sdline "$SDC" picked '{"noIssue": "Split part of #7"}'; sdline "$SDC" blocked "$(jq -cn --arg b "$SDB" '{reason: "waits on its shut sibling", waitsOn: $b}')"; } >> "$ST/cards.jsonl"
  out=$(loop retry 7 2>&1) || fail "retry 7 of the umbrella failed: $out"
  [ "$(grep -c '^conveyor: slice ' <<<"$out")" = 1 ] \
    && sdafter "conveyor: slice 2 of #7, card $SDB, is given back: it was shut without landing" <<<"$out" | grep -qxF "conveyor: card $SDC, which waits on $SDB, waits on it again" \
    || fail "retry 7 did not print, under B's line, that C (blocked on B) waits on B again: $out"
}
