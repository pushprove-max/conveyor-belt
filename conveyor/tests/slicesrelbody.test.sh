#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the split before the build (splitcheck(), lib/slices.sh) of an outside issue the owner released, whose
# body changed after the release. The helpers (slices, big, FXWT, judged) are slices.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# A valid split of the edited body's four items: slice 1 covers D1 and D2, slice 2 covers D3 and D4. Without the fix
# each case below gives the judge those four items and files these two slices.
SPLIT4='{"verdict":"split","why":"two parts","slices":[{"title":"part one","doneWhen":["one done"],"covers":[1,2]},{"title":"part two","doneWhen":["two done"],"covers":[3,4],"dependsOn":[1]}]}'

# Issue 7, the rule On, the judge splitting it (SPLIT4). The owner released #7 with one Done-when item (its released
# entry has that body's sum); GitHub now shows four, an edit made after the release. <mode>: kept, the released body
# is kept (RELBODIES), as `control release` keeps it; lost, it is not kept; held, it is kept and the owner then runs
# `control hold 7` (the real command), which takes the released entry out while the picked card stays on the belt;
# closed, as held, and then #7 closes and a later pick's cleanup of the kept bodies (rehold(), lib/pick.sh) runs with
# #7 no longer open, before the card's split check. The card's split check then runs as card() calls it.
relsplit() { # <mode: kept, lost, held or closed>
  local b=$'Change src/app.sh.\n\nDone when:\n- only'
  slices on "$SPLIT4" "[$(big 7 | jq -c '.body += "\n- fourth"')]"
  jq -c --arg s "$(printf '%s' "$b" | sha256sum | cut -d' ' -f1)" '.released["7"] = {at: "2026-11-01T00:00:00Z", sum: $s}' \
    "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  mkdir -p "$ST/released-bodies"; [ "$1" = lost ] || printf '%s' "$b" > "$ST/released-bodies/7.md"
  jq -j '.[] | select(.number == 7) | .title' "$STUB/issues.json" > "$ST/released-bodies/7.title" || fail "the released title of #7 could not be kept"
  [ "$1" = kept ] || [ "$1" = lost ] || loop control hold 7 > /dev/null || fail "control hold 7 was refused"
  [ "$1" != closed ] || { jq -cn --arg t "$(date -u +%FT%TZ)" '{card: "c1-7", issue: 7, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
    fx_in 'rehold "[]" && splitcheck c1-7 7'; return; }
  fx_in 'splitcheck c1-7 7'
}
# Nothing went to the judge and nothing was filed, the card goes on (0), and run.out has the refusal <why>.
unsplit() { # <case text> <why>
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] && [ ! -s "$STUB/filed" ] && grep -q "$2" "$T/$CASE/run.out" \
    || fail "splitcheck c1-7 7, $1, asked the judge $(judged) times, filed slices or did not say \"$2\" (exit $RC): $(cat "$STUB/filed" 2>/dev/null); $(cat "$T/$CASE/run.out")"
}

# Bug caught (review of #1807): the split check read the body GitHub shows, so four Done-when items added after the
# owner's yes went to the judge and were filed as slices. It reads the released body: its one item is under
# split.doneWhen 3, so its split line says kept and under, with one item; no judge call, nothing filed, the card goes on.
t_slicesrelbodykept() {
  relsplit kept
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] && [ ! -s "$STUB/filed" ] \
    || fail "splitcheck c1-7 7, released with one item and edited to four, asked the judge $(judged) times or filed slices (exit $RC): $(cat "$STUB/filed" 2>/dev/null); $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "split") | [.result, .split.verdict, .split.size.doneWhen] | @json')" = '["kept","under",1]' ] \
    || fail "splitcheck c1-7 7 did not size the released body of one item: $(st 'select(.step == "split")')"
}

# Bug caught (review of #1807): with the released body not kept, the edited body was split. Now no split is made from
# text the owner did not approve, and the card goes on to its own read of the issue (cardissueof()), which refuses it
# the same way.
t_slicesrelbodylost() {
  relsplit lost
  unsplit "edited after its release with the released text not kept" "its text then is not kept"
}

# Bug caught (review of #1807's follow-up): `control hold` after the pick took the released sum out, so the split check
# took the edited body of four items as approved and filed slices from it. A kept body with no released sum is refused.
t_slicesrelbodyheld() {
  relsplit held
  unsplit "edited after its release, then held" "was held after your yes"
}

# Bug caught (review of the held case's follow-up): after the hold, #7 closed and a later pick removed its kept body
# (rehold()), as its entry had no sum, while its card was still on the belt; the split check then found neither the sum
# nor the body and split the edited text of four items. The body is kept while a card of #7 is open, so it is refused.
t_slicesrelbodyclosed() {
  relsplit closed
  unsplit "edited after its release, held, then closed and cleaned up by a later pick" "was held after your yes"
}
