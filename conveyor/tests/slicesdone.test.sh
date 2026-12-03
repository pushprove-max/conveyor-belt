#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1920): the umbrella of a split into cards with no GitHub issue (umbrellas(), lib/slices.sh) closes,
# with no hand step, once each slice landed, ended ALREADY-DONE, or was shut with `shut <card> --done`
# (partdone(), lib/partwait.sh), or its first card was shut with a plain `shut <card>`: the close comment then names it
# (#2040). A slice the engine shut keeps it open. `retry <umbrella>` gives back its slices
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

# sdgone: GONECLOSE, the reason goneclose() (lib/dwgone.sh) closes a card with, read from its one source.
sdgone() { (. "$SRC/lib/dwgone.sh" && printf '%s' "$GONECLOSE"); }

# sdclose <B's last line> [<C's blocked reason>]: the open umbrella #7, held, split into the slice cards A, B and C: A
# landed at main's commit, B ended with <B's last line> and C, its first card, is blocked (not shut yet).
sdclose() {
  local h
  setup "[$(issue 7 2026-11-01)]"; mkdir -p "$ST/testactions"; h=$(git -C "$R" rev-parse HEAD)
  jq -c '.held = [7]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  jq -cn --arg a "$SDA" --arg b "$SDB" --arg c "$SDC" '{cards: [$a, $b, $c] | to_entries | map({title: "Part \(.key + 1)", body: "Do it.",
    time: "2026-11-01T00:00:00Z", id: .value, card: .value, label: "Split part of #7", parent: 7})}' > "$ST/testactions/cards.json"
  { jq -cn --arg a "$SDA" --arg b "$SDB" --arg c "$SDC" '{card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0},
      result: "split", sha: "", reason: "", repo: "main", split: {mode: "on", hash: "h", verdict: "split", why: "", size: {doneWhen: 3, files: 1, areas: 0, chars: 9}, cards: [$a, $b, $c], filed: []}}'
    sdline c1-7 closed | jq -c '.issue = 7 | .reason = "split into three parts"'
    sdline "$SDA" picked '{"noIssue": "Split part of #7"}'; sdline "$SDA" landed "$(jq -cn --arg h "$h" '{sha: $h, product: false}')"
    sdline "$SDB" picked '{"noIssue": "Split part of #7"}'; sdline "$SDB" closed "$1"
    sdline "$SDC" picked '{"noIssue": "Split part of #7"}'; sdline "$SDC" blocked "$(jq -cn --arg r "${2:-the build failed}" '{reason: $r}')"; } > "$ST/cards.jsonl"
}

# Bug it catches (#1920): an umbrella whose slices were each done on main stays open until the owner closes it by
# hand (TADONE, lib/paths.sh, no longer reading a closed ALREADY-DONE line or partdone()'s landed line with no
# commit as done), or one closes while a slice is still blocked. B ended ALREADY-DONE (a closed line whose reason is
# no shut). With C blocked, #7 stays open; once `shut C --done` writes C its landed line, the next turn closes #7 with
# the comment that each Done-when item is built (no slice named as shut) and releases it from held.
t_slicesdoneclose() {
  local out
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] \
    || fail "umbrellas() closed #7 with its slice C still blocked (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
  out=$(loop shut "$SDC" --done 2>&1) || fail "shut $SDC --done failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    && grep -qF "the last follow-up of this issue is done ($SDA, $SDB, $SDC), so each of its Done-when items is built." "$STUB/close-comments" \
    && ! grep -qF 'shut without landing' "$STUB/close-comments" \
    || fail "umbrellas() did not close and release #7 with A landed, B ALREADY-DONE and C shut --done, with the comment that each item is built (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#2040): a plain `shut <card>` of a slice's first card (no --done, no retry) kept its umbrella open
# and held for good, `foreman status` showing it as "held as the umbrella of a split" while no slice was open. B was
# shut by the engine (ENGSHUT, not the owner's plain shut), so it still holds #7 open after `shut C`; the snapshot,
# which `foreman status` and the Board read, names B shut (still waited for) and C ended (bug: C showed as shut, a
# slice the umbrella still waits for).
# Once `shut B --done` ends B, the next turn closes #7 with a comment naming C, the slice shut without landing, and
# `conveyor.sh retry 7`, releases it, and the snapshot no longer holds #7.
t_slicesdoneshut() {
  local out
  sdclose '{"reason": "shut by the engine"}'
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  # SHUT (lib/issues.sh): the reason of a plain shut of a blocked card.
  [ "$(jq -sr --arg c "$SDC" 'map(select(.card == $c and .step == "closed")) | last | .reason' "$ST/cards.jsonl")" = 'the issue was closed by hand while the card was blocked' ] \
    || fail "shut $SDC of the blocked slice card did not close it as a plain shut: $(cat "$ST/cards.jsonl")"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] \
    || fail "umbrellas() closed #7 with its slice B shut by the engine, not landed (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$(loop snapshot --fresh | jq -c '.open.held[] | select(.issue == 7) | .sliceCards | map([.card, .state])')" = "[[\"$SDA\",\"landed\"],[\"$SDB\",\"shut\"],[\"$SDC\",\"ended\"]]" ] \
    || fail "the snapshot does not name #7's slices A landed, B (the engine's shut) shut and C (a plain shut) ended:$(loop snapshot --fresh | jq -c '.open.held')"
  out=$(loop shut "$SDB" --done 2>&1) || fail "shut $SDB --done failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    && grep -qF "each follow-up of this issue ended ($SDA, $SDB, $SDC), so this issue is closed. These were shut without landing, so their Done-when items are not built: $SDC. \`conveyor.sh retry 7\` builds them again." "$STUB/close-comments" \
    || fail "umbrellas() did not close and release #7 with C shut, naming C and the retry (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
  # GitHub's open list after that close: the gh stub's list does not leave out the issues it closed.
  echo '[]' > "$STUB/issues.json"
  [ "$(loop snapshot --fresh | jq -c '[.open.held[] | select(.issue == 7)]')" = '[]' ] \
    || fail "the snapshot still holds #7 after umbrellas() closed it, so foreman status shows it held as the umbrella of a split: $(loop snapshot --fresh | jq -c '.open.held')"
}

# Bug it catches (self-heals list): a slice closed before its build because the rule Mutation checks withdrew each of
# its items (goneclose(), lib/dwgone.sh) counts as done, and the umbrella's close comment then said each Done-when item
# was built. A landed, B closed so and C (shut --done): #7 closes, and the comment names B as not built.
t_slicesdonegone() {
  local out gone
  gone=$(sdgone) && [ -n "$gone" ] || fail "GONECLOSE could not be read from lib/dwgone.sh"
  sdclose "$(jq -cn --arg r "$gone" '{reason: $r}')"
  out=$(loop shut "$SDC" --done 2>&1) || fail "shut $SDC --done failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] \
    && grep -qF "each follow-up of this issue ended ($SDA, $SDB, $SDC), so this issue is closed. These were closed before their build because $gone, so their Done-when items are not built: $SDB." "$STUB/close-comments" \
    && ! grep -qF 'each of its Done-when items is built' "$STUB/close-comments" \
    || fail "umbrellas() with A landed, B closed as '$gone' and C shut --done did not close #7 with a comment naming B as not built (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches (review E2): gonein() (lib/dwgone.sh) matched only the closing card's id, but the umbrella names a
# retried slice by its entry (its first card's id). B's first card was blocked and retried (its lines in the retried
# file); its new card L, picked for entry B, closed as GONECLOSE says. The comment named no slice as not built.
t_slicesdonegoneretry() {
  local out gone l=c20261101T000008-main-0
  gone=$(sdgone) && [ -n "$gone" ] || fail "GONECLOSE could not be read from lib/dwgone.sh"
  sdclose '{}'
  { jq -c --arg b "$SDB" 'select(.card != $b)' "$ST/cards.jsonl"
    sdline "$l" picked "$(jq -cn --arg b "$SDB" '{entry: $b, noIssue: "Split part of #7"}')"
    sdline "$l" closed "$(jq -cn --arg r "$gone" '{reason: $r}')"; } > "$STUB/cards.new" && mv "$STUB/cards.new" "$ST/cards.jsonl"
  { sdline "$SDB" picked '{"noIssue": "Split part of #7"}'; sdline "$SDB" blocked '{"reason": "the build failed", "retriedAt": "2026-11-01T00:02:00Z"}'; } > "$ST/retried.jsonl"
  out=$(loop shut "$SDC" --done 2>&1) || fail "shut $SDC --done failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] \
    && grep -qF "These were closed before their build because $gone, so their Done-when items are not built: $SDB." "$STUB/close-comments" \
    && ! grep -qF 'each of its Done-when items is built' "$STUB/close-comments" \
    || fail "umbrellas() with B retried as card $l and $l closed as '$gone' did not close #7 with a comment naming B as not built (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Review E6 (#2040). Bug it catches: umbrellas() read only SHUT, the shut of a blocked card, as a plain shut, so a
# slice card the owner stopped while it was open (shutopen() blocks it with OWNSHUT, and `shut` then closes it with
# OWNSHUT) kept #7 open for good. B ended with a plain shut of its blocked card (SHUT); once C is shut so, the next turn
# closes #7 naming both B and C. Review E9: a comment that named only the first slice so shut passed every case, as
# each had one.
t_slicesdoneownshut() {
  # OWNSHUT and SHUT (lib/issues.sh), which the engine's shell has and this one does not.
  local out own='shut by the owner'
  sdclose '{"reason": "the issue was closed by hand while the card was blocked"}' "$own: stopped while it was open"
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  [ "$(jq -sr --arg c "$SDC" 'map(select(.card == $c and .step == "closed")) | last | .reason' "$ST/cards.jsonl")" = "$own" ] \
    || fail "shut $SDC of the slice card stopped while open did not close it with OWNSHUT: $(cat "$ST/cards.jsonl")"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] \
    && grep -qF "These were shut without landing, so their Done-when items are not built: $SDB, $SDC. \`conveyor.sh retry 7\`" "$STUB/close-comments" \
    || fail "umbrellas() did not close #7 with B shut and C shut by the owner while open, naming both (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Review E8 (#2040). What must stay true: the umbrella closes only while no slice is queued again. The other writer is
# `retry 7` (umbrellaback(), under the lock), which moves C's shut line to the retried records. Bug it catches:
# umbrellas() read the records the turn kept at its start (turnopen() keeps them: stdbkeeps), so a retry that ended
# while the turn asked GitHub for the open issues queued C, and the kept shut line still closed #7. The case keeps the
# records as turnopen() does, runs the real retry, then the turn's umbrellas().
t_slicesdoneretryrace() {
  local out
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  fx_in 'stdbkeeps; loop retry 7 > "$STUB/retry.out" 2>&1 || exit 8; umbrellas "$(asked)"'
  grep -qF "conveyor: slice 3 of #7, card $SDC, is given back: it was shut without landing" "$STUB/retry.out" \
    || fail "retry 7 did not give back slice C, shut: $(cat "$STUB/retry.out")"
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    || fail "umbrellas() closed or released #7 after retry 7 queued its slice C again (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Review E8 (#2040 follow-up). Bug it catches: umbrellas() read the records, then a `retry 7` (umbrellaback(), under
# the lock) that ended before GitHub's close queued C again, and the close was still sent with no read again. The case
# runs the real retry inside the turn's gh_write(), after umbrellas() read the records and before its gate and gh.
t_slicesdoneretrygate() {
  local out
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  fx_in 'eval "sd_$(declare -f gh_write)"; gh_write() { loop retry 7 > "$STUB/retry.out" 2>&1 || exit 8; sd_gh_write "$@"; }; umbrellas "$(asked)"'
  grep -qF "conveyor: slice 3 of #7, card $SDC, is given back: it was shut without landing" "$STUB/retry.out" \
    || fail "retry 7 inside the close of #7 did not give back slice C, shut: $(cat "$STUB/retry.out" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    && grep -qF "#7 is an umbrella whose follow-ups have all landed, are already done on main or were shut, and it could not be closed (conveyor: a slice card it names as shut ($SDC) was given back" "$T/$CASE/run.out" \
    || fail "umbrellas() closed or released #7, or did not say why not, after retry 7 queued slice C again between its read and the close (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Bug it catches: umbrellagate() read only that C still had a plain shut line, so `land-branch C` after umbrellas() read
# the records (pickbranch() under the lock, which makes a new card C's current card: slicetake()) still let #7 close
# while that card was open. The case runs land-branch's own locked pickbranch inside the turn's gh_write(), after the
# read and before the gate: the whole land-branch command also builds and reviews the card, which proves nothing here.
t_slicesdonetakegate() {
  local out
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  fx_in 'eval "sd_$(declare -f gh_write)"; gh_write() { locked pickbranch "$SDC" 0 "Part 3" "$(git rev-parse HEAD)" "$SDC" > "$STUB/take.out" || exit 8; sd_gh_write "$@"; }; umbrellas "$(asked)"'
  [ "$(jq -r --arg c "$SDC" '.cards[] | select(.id == $c) | .was' "$ST/testactions/cards.json" 2>/dev/null | jq -c .)" = "[\"$SDC\"]" ] \
    || fail "pickbranch inside the close of #7 did not make a new card current for slice C: $(cat "$ST/testactions/cards.json" "$STUB/take.out" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    && grep -qF "(conveyor: a slice card it names as shut ($SDC) was given back, taken over by another card or ended otherwise" "$T/$CASE/run.out" \
    || fail "umbrellas() closed #7, or did not say why not, after pickbranch made $(cat "$STUB/take.out") slice C's current card between its read and the close (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: umbrellagate() read only that C still had a plain shut line, so `shut C --done` after umbrellas() read
# the records left that line, and #7 closed with a comment that said C was shut without landing, so not built.
t_slicesdonedonegate() {
  local out
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  fx_in 'eval "sd_$(declare -f gh_write)"; gh_write() { loop shut "$SDC" --done > "$STUB/done.out" 2>&1 || exit 8; sd_gh_write "$@"; }; umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] \
    && grep -qF "(conveyor: a slice card it names as shut ($SDC) was given back, taken over by another card or ended otherwise" "$T/$CASE/run.out" \
    || fail "umbrellas() closed #7 as with C shut without landing, or did not say why not, after shut $SDC --done between its read and the close (exit $RC): $(cat "$STUB/done.out" "$STUB/closed" "$STUB/close-comments" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: umbrellagate() gave jq the Tests page card record as an argument, so once split entries and their
# bodies grew it past Linux's 128 KiB argument limit, jq did not start and #7 never closed with C plainly shut.
t_slicesdonebiggate() {
  local out
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  jq -c '.cards[0].body = ("Do it. " * 30000)' "$ST/testactions/cards.json" > "$STUB/cards.new" && mv "$STUB/cards.new" "$ST/testactions/cards.json"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] \
    || fail "umbrellas() did not close #7 with C plainly shut and a cards record of $(wc -c < "$ST/testactions/cards.json") bytes (exit $RC): $(cat "$STUB/closed" 2>&1) $(cut -c1-600 "$T/$CASE/run.out")"
}

# Bug it catches: umbrellagate() let the card records lock go before gh had ended, so a `retry 7` (which takes that
# lock) could queue C again while gh still sent the close. The gh stub's close (close-cmd) tries the lock without a wait.
t_slicesdonegatelock() {
  local out
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  printf 'if flock -n %q true; then echo free; else echo held; fi > %q\n' "$ST/cards.jsonl" "$STUB/lock-at-close" > "$STUB/close-cmd"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(cat "$STUB/lock-at-close" 2>/dev/null)" = held ] \
    || fail "umbrellas() did not close #7 with C plainly shut while it held the card records lock over gh's close (exit $RC, lock at the close: $(cat "$STUB/lock-at-close" 2>&1)): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Review E4 (#2040). Bug it catches: C landed as a commit main does not hold, then `land-branch C` gave the slice the
# new card L (slicetake(): its entry's card L, C in its was), and L was shut. umbrellas() reads C's landing as not
# landed and L's plain shut as the slice's end, so it closes #7 and says `retry 7` builds C again; but umbrellaback()
# read C's landing as done and gave nothing back. Now it reads landings as umbrellas() does, and gives back L.
t_slicesdoneoffmain() {
  local out l=c20261101T000009-main-0
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  git -C "$R" branch "$SDC" || fail "branch $SDC could not be made"
  jq -c --arg c "$SDC" --arg l "$l" '(.cards[] | select(.id == $c)) |= (.card = $l | .was = [$c])' "$ST/testactions/cards.json" > "$STUB/tc.new" && mv "$STUB/tc.new" "$ST/testactions/cards.json"
  { jq -c --arg c "$SDC" 'select((.card == $c and .step == "blocked") | not)' "$ST/cards.jsonl"
    # A commit git does not have: offmain() (lib/lane.sh) reads it as off main, as one a side branch holds.
    sdline "$SDC" landed '{"sha": "1111111111111111111111111111111111111111", "product": false}'
    sdline "$l" picked "$(jq -cn --arg c "$SDC" '{branch: $c, title: "Part 3", base: "x", time: "2026-11-01T00:01:00Z"}')"
    sdline "$l" blocked '{"reason": "the review found a fault", "time": "2026-11-01T00:01:00Z"}'; } > "$STUB/cards.new" && mv "$STUB/cards.new" "$ST/cards.jsonl"
  out=$(loop shut "$l" 2>&1) || fail "shut $l failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && grep -qF "so their Done-when items are not built: $SDC. \`conveyor.sh retry 7\` builds them again." "$STUB/close-comments" \
    || fail "umbrellas() did not close #7 naming C, landed off main and its card $l shut: $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(cat "$T/$CASE/run.out")"
  out=$(loop retry 7 2>&1)
  grep -qF "conveyor: slice 3 of #7, card $l, is given back: it was shut without landing" <<<"$out" \
    || fail "retry 7, as the close comment says, did not give back slice C as its shut card $l: $out"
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

# sdparts: sdclose's umbrella #7 (B ALREADY-DONE, C blocked), given the part #8 too (a sub-issue), which landed on main
# with push off, so it is still open; #9 depends on #7.
sdparts() {
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  echo "[$(issue 7 2026-11-01), $(issue 8 2026-11-02), $(issue 9 2026-11-03 | jq -c '.body = "body\nDepends on: #7"')]" > "$STUB/issues.json"
  echo '7 8' > "$STUB/subs"
  jq -c '.rules.push = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  landed 8 | jq -c --arg h "$(git -C "$R" rev-parse HEAD)" '.sha = $h' >> "$ST/cards.jsonl"
}

# Review E1 (#2620). Bug it catches: the close of an umbrella with parts dropped the slices of its split that were
# plainly shut, so with C shut by a plain `shut` the comment did not name C nor say `retry 7` builds it again.
t_slicesdonepartsshut() {
  local out
  sdparts
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] \
    && grep -qF "each part of this issue is closed or landed (#8; landed, not closed yet: #8), so this issue is closed too. Slices of its split were shut without landing, so their Done-when items are not built: $SDC. \`conveyor.sh retry 7\` builds them again." "$STUB/close-comments" \
    || fail "umbrellas() did not close #7, its part #8 landed and its slice C plainly shut, with a comment naming C and the retry (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Review E1 (#2620). What must stay true: an umbrella with parts closes only while no slice of its split is queued
# again. The other writer is `retry 7` (umbrellaback(), under the lock). Bug it catches: the parts close sent no
# umbrellagate, so a retry that queued the shut slice C after umbrellas() read the records still closed #7. The case
# runs the real retry inside the turn's gh_write(), after the read and before the gate and gh.
t_slicesdonepartsgate() {
  local out
  sdparts
  out=$(loop shut "$SDC" 2>&1) || fail "shut $SDC failed: $out"
  fx_in 'eval "sd_$(declare -f gh_write)"; gh_write() { loop retry 7 > "$STUB/retry.out" 2>&1 || exit 8; sd_gh_write "$@"; }; umbrellas "$(asked)"'
  grep -qF "conveyor: slice 3 of #7, card $SDC, is given back: it was shut without landing" "$STUB/retry.out" \
    || fail "retry 7 inside the close of #7 did not give back slice C, shut: $(cat "$STUB/retry.out" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    && grep -qF "#7 is a parent whose parts are all closed or landed, and it could not be closed (conveyor: a slice card it names as shut ($SDC) was given back" "$T/$CASE/run.out" \
    || fail "umbrellas() closed or released #7, or did not say why not, after retry 7 queued slice C again between its read and the close (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Review E2 (#2620). Bug it catches: an umbrella with parts that a slice landed off main kept open said nothing, as
# the `unlanded` line was printed only for an umbrella with no parts. C's landing is a commit main does not hold.
t_slicesdonepartsoffmain() {
  sdparts
  { jq -c --arg c "$SDC" 'select((.card == $c and .step == "blocked") | not)' "$ST/cards.jsonl"
    sdline "$SDC" landed '{"sha": "1111111111111111111111111111111111111111", "product": false}'; } > "$STUB/cards.new" && mv "$STUB/cards.new" "$ST/cards.jsonl"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] \
    && grep -qF "conveyor: #7 is not closed: each of its slices has a landed line, but the landed commit of $SDC is not on main" "$T/$CASE/run.out" \
    || fail "umbrellas() closed #7, or did not say that its slice C landed off main keeps it open (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#2620): an umbrella split twice, first into slice cards (its split line) and then into parts
# (GitHub sub-issues, `ask parts`), was closed once each part landed, while a slice of the first split was still
# blocked: umbrellas() read the split line only for an issue with no parts. #9 depends on #7, so the close let it start
# before the blocked slice's work. Here #7's part #8 landed (push off: still open) and slice C is blocked: #7 stays
# open and held, and #9 is not picked. Once `shut C --done` ends C, the next turn closes #7.
t_slicesdoneparts() {
  local out
  sdparts
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    || fail "umbrellas() closed or released #7, whose part #8 landed, while its slice C was still blocked (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
  out=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST") || fail "pick --dry failed: $out"
  [ "$out" != 9 ] || fail "#9, which depends on the open umbrella #7, was picked while #7's slice C was still blocked"
  out=$(loop shut "$SDC" --done 2>&1) || fail "shut $SDC --done failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    || fail "umbrellas() did not close and release #7 once its part #8 landed and its last slice C ended (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# #2674. Bug it catches: the parts branch of umbrellas() closed a parent once its GitHub sub-issues were each closed,
# without reading its split line, so a slice card with no GitHub issue and no landed line did not hold it, and an
# issue that depends on the parent read it as met. sdclose's umbrella #7 (C blocked) with the part #8, closed on
# GitHub (not in the open list): #7 stays open and held; once C lands on main, the next turn closes it.
t_slicesdonepartsclosed() {
  sdclose '{"reason": "ALREADY-DONE: src/app.sh does it"}'
  echo '7 8' > "$STUB/subs"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    || fail "umbrellas() closed or released #7, whose part #8 is closed, while its slice C had no landed line (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
  sdline "$SDC" landed "$(jq -cn --arg h "$(git -C "$R" rev-parse HEAD)" '{sha: $h, product: false}')" >> "$ST/cards.jsonl"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && grep -qF 'each part of this issue is closed or landed (#8), so this issue is closed too.' "$STUB/close-comments" \
    && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    || fail "umbrellas() did not close and release #7 once its part #8 was closed and its last slice C landed on main (exit $RC): $(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}
