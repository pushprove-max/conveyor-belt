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
SPLIT4='{"verdict":"split","why":"two parts","slices":[{"title":"part one","files":["src/app.sh"],"doneWhen":["one done"],"covers":[1,2]},{"title":"part two","files":["src/test.sh"],"doneWhen":["two done"],"covers":[3,4],"dependsOn":[1]}]}'

# Issue 7, the rule On, the judge splitting it (SPLIT4). The owner released #7 with one Done-when item (its released
# entry has that body's sum); GitHub now shows four, an edit made after the release. <mode>: kept, the released body
# is kept (RELBODIES), as `control release` keeps it; lost, it is not kept; held, it is kept and the owner then runs
# `control hold 7` (the real command), which takes the released entry out while the picked card stays on the belt;
# closed, as held, and then #7 closes and a later pick's cleanup of the kept bodies (rehold(), lib/pick.sh) runs with
# #7 no longer open, before the card's split check. The card's split check then runs as card() calls it.
relsplit() { # <mode: kept, lost, held or closed>
  local b=$'Change src/app.sh.\n\nDone when:\n- only'
  slices on "$SPLIT4" "[$(big 7 | jq -c '.body += "\n- fourth"')]"
  jq -c --arg s "$(printf '%s' "$b" | p_sha256)" '.released["7"] = {at: "2026-11-01T00:00:00Z", sum: $s}' \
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

# Bug caught (review of #2605): the split's own hold of #7, an outside issue the owner released, took its released entry
# out. A queued part's brief (brief(), lib/session.sh, as the part's card makes it) then read its parent #7 as held
# after the yes and said it could not be read; once #7 closed and a later pick (rehold()) removed the kept body and
# title, a retried part's brief, made the same way, held the title and body the author wrote after the yes. The
# split's hold keeps the entry, so both briefs hold the released title and body, whole.
t_slicesrelbodysplit() {
  slices on "$SPLIT2" "[$(big 7 | jq -c '.authorAssociation = "NONE"')]"
  jq -c --arg s "$(jq -j '.[0].body' "$STUB/issues.json" | p_sha256)" '.rules.splitissues = false | .released["7"] = {at: "2026-11-01T00:00:00Z", sum: $s}' \
    "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" && mkdir -p "$ST/released-bodies" \
    && jq -j '.[0].body' "$STUB/issues.json" > "$ST/released-bodies/7.md" && printf 'big 7' > "$ST/released-bodies/7.title" || fail "the release of #7 could not be written"
  fx_in 'splitcheck c1-7 7'
  # The closed line ends #7's one card, so the later pick's cleanup (rehold()) finds no open card of #7.
  [ "$RC" = 1 ] && [ "$(st 'select(.step == "split" or .step == "closed") | .step' | tr '\n' ' ')" = 'split closed ' ] && jq -e '.held | index(7)' "$ST/control.json" >/dev/null \
    || fail "splitcheck c1-7 7 did not split #7 into cards, close its card and hold #7 (exit $RC): $(cat "$T/$CASE/run.out")"
  local was p w b
  # The first part is picked as card cP (testpick() gives it its card id), as t_parentonce in parentbrief.test.sh does.
  p=cP; was=$(jq -r '.[0].body' "$STUB/issues.json") && jq -e '.cards[0].body | startswith("Follow-up of #7: slice 1 of 2.")' "$ST/testactions/cards.json" >/dev/null \
    && jq '.cards[0].card = "cP"' "$ST/testactions/cards.json" > "$STUB/tc.new" && mv "$STUB/tc.new" "$ST/testactions/cards.json" \
    || fail "the parts of #7 were not filed as cards: $(cat "$ST/testactions/cards.json" 2>/dev/null)"
  jq -c 'map(.title = "drop X now" | .body += "\n- fourth")' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json" || fail "#7 could not be edited"
  # The second brief runs after #7 left the open issues (closed) and a pick's cleanup of the kept texts (rehold "[]").
  for w in queued 'closed, cleaned up by a later pick and retried'; do
    rm -f "$T/$CASE/brief"
    fx_in "$([ "$w" = queued ] || echo 'rehold "[]" || exit 4;') "'brief "'"$p"'" "$(testcardissue "'"$p"'")" HDR > "$T/$CASE/brief"'
    b=$(cat "$T/$CASE/brief" 2>/dev/null)
    [ "$RC" = 0 ] && [[ $b == *$'## The parent issue #7 (as it is now)\nIts rulings'*$'\n### #7: big 7\n\n'"$was"$'\n'* && $b != *'drop X'* && $b != *fourth* ]] \
      || fail "the brief of part $p of #7, $w after #7 was retitled 'drop X now' and given a fourth item after the yes, did not hold the released title and body alone (exit $RC): $b $(cat "$T/$CASE/run.out")"
  done
}
