#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card that finishes the split an earlier card stopped making as cards with no GitHub issue
# (splitmade(), splitcards(), lib/slices.sh), when a part of it landed and its entry is gone from the queue: an engine
# before the queue's trim kept split parts (tcput(), lib/testaction.sh) took it out. What must stay true: each part of
# the plan is made once; the part with no entry is found by its picked line (live, retried or ended records), and a
# picked part whose place in the plan cannot be told blocks the card. The fixtures (slices, big, SPLIT2, nicards,
# stopline, splitline) are those of slices.test.sh, testcards.test.sh and splitresume.test.sh: the runner sources
# every case file into one shell.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitresume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# Card c6 makes both parts of #7 and stops before its split line. Its first part is picked as c-part1 and lands; its
# lines go to the ended list (archived), and an older engine's trim took its entry out of the queue. <title> is the
# title of c-part1's picked line. With <how> "branch", c-part1 is the card that `land-branch` picked for the branch
# named as the part's entry id (pickbranch(), lib/lane.sh): its picked line has the branch and no label or entry. With
# <how> "tests", part 1 was never picked (its slice is not made yet); instead a newer Tests page card (entry TP) was
# picked as c-tp, landed and left the queue, and c-lb is `land-branch` of a branch named TP.
# Sets GONE to the ids of c6's two parts.
gonepart() { # <title> [<how>]
  # shellcheck disable=SC2034 # read by the fx_in command below
  local title=$1 one f='{title: $t, noIssue: "Split part of #7", entry: $e}'
  # shellcheck disable=SC2034 # read by the fx_in command below
  [ "${2:-}" != branch ] || f='{title: $t, branch: $e, base: "0000000000000000000000000000000000000000"}'
  slices on "$SPLIT2" "[$(big 7)]"
  loop control rules splitissues=off > /dev/null || fail "control rules splitissues=off failed"
  stopline
  GONE=$(jq -c '[.cards[].id]' "$(nicards)")
  [ "$(jq length <<<"$GONE")" = 2 ] || fail "card c6 did not make two parts: $(cat "$(nicards)")"
  # shellcheck disable=SC2034 # read by the fx_in command below
  one=$(jq -r '.[0]' <<<"$GONE")
  jq -c '.cards |= .[1:]' "$(nicards)" > "$STUB/n.new" && mv "$STUB/n.new" "$(nicards)" || fail "the first part's entry could not be taken out"
  # shellcheck disable=SC2034 # read by the fx_in command below
  [ "${2:-}" != tests ] || { TP="c29991231T235959${one#c????????T??????}"; fx_in 'mkdir -p "${ENDED%/*}" && {
    line c-tp 0 picked ok "$(jq -cn --arg e "$TP" "{title: \"a test file\", testFile: \"t/a.test.sh\", entry: \$e}")"; line c-tp 0 landed ok
    line c-lb 0 picked ok "$(jq -cn --arg b "$TP" "{title: \"a commit subject\", branch: \$b, base: \"0000000000000000000000000000000000000000\"}")"; line c-lb 0 landed ok; } >> "$ENDED"'
    [ "$RC" = 0 ] || fail "c-tp's and c-lb's lines could not be written to the ended list: $(cat "$T/$CASE/run.out")"; return; }
  fx_in 'mkdir -p "${ENDED%/*}" && { line c-part1 0 picked ok "$(jq -cn --arg t "$title" --arg e "$one" "$f")"; line c-part1 0 landed ok; } >> "$ENDED"'
  [ "$RC" = 0 ] || fail "c-part1's lines could not be written to the ended list: $(cat "$T/$CASE/run.out")"
}

# Bug caught: splitmade() read the queue alone, so c7-7 made part 1 again and its work was built twice. c7-7 makes no
# part, and its split line names c6's two parts, the landed one by its picked line.
t_splitresumegone() {
  gonepart "part one"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(jq -c '[.cards[] | select(.label == "Split part of #7") | .id]' "$(nicards)")" = "$(jq -c '.[1:]' <<<"$GONE")" ] \
    || fail "splitcheck c7-7 7, with c6's landed part 1 gone from the queue, made a part again (exit $RC): $(cat "$(nicards)") $(cat "$T/$CASE/run.out")"
  [ "$(splitline)" = "[[],$GONE,\"c6\"]" ] || fail "c7-7's split line does not name c6's parts $GONE: $(cat "$ST/cards.jsonl")"
}

# Bug caught: a picked part whose title is no slice title of the plan (the slice was renamed) was taken for no part,
# and its slice was made again. c7-7 is blocked with the part named, and makes no part.
t_splitresumegoneunknown() {
  gonepart "part renamed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(jq -c '[.cards[] | select(.label == "Split part of #7") | .id]' "$(nicards)")" = "$(jq -c '.[1:]' <<<"$GONE")" ] \
    && st 'select(.card == "c7-7" and .step == "blocked") | .reason' | grep -qF "$(jq -r '.[0]' <<<"$GONE")" \
    || fail "splitcheck c7-7 7, with a landed part of #7 of no slice title, did not block naming it, or made a part (exit $RC): $(cat "$(nicards)") $(cat "$ST/cards.jsonl")"
}

# Bug caught: a part landed with `land-branch` has a picked line with its branch alone (no label, entry or slice
# title), so it was taken for no part and its slice was made again. c7-7 is blocked with the branch named, and makes
# no part.
t_splitresumegonebranch() {
  gonepart "a commit subject" branch
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(jq -c '[.cards[] | select(.label == "Split part of #7") | .id]' "$(nicards)")" = "$(jq -c '.[1:]' <<<"$GONE")" ] \
    && st 'select(.card == "c7-7" and .step == "blocked") | .reason' | grep -qF "landed branch $(jq -r '.[0]' <<<"$GONE") with land-branch" \
    || fail "splitcheck c7-7 7, with c6's part 1 landed with land-branch and gone from the queue, did not block naming it, or made a part (exit $RC): $(cat "$(nicards)") $(cat "$ST/cards.jsonl")"
}

# Bug caught: only a picked line with a label ruled its entry out, so `land-branch` of a landed Tests page card's id
# (picked with its test file, no label) was taken for a part of the split, and c7-7 was blocked. c7-7 is not blocked,
# and makes the missing slice 1 again, after part 2.
t_splitresumegonetests() {
  gonepart "" tests
  fx_in 'splitcheck c7-7 7'
  [ -z "$(st 'select(.card == "c7-7" and .step == "blocked") | .reason')" ] \
    && [ "$(jq -c '[.cards[] | select(.label == "Split part of #7") | .id] | .[0:1]' "$(nicards)")" = "$(jq -c '.[1:]' <<<"$GONE")" ] \
    && [ "$(jq '[.cards[] | select(.label == "Split part of #7")] | length' "$(nicards)")" = 2 ] \
    || fail "splitcheck c7-7 7, with slice 1 missing and land-branch of landed Tests page card $TP, blocked or did not make slice 1 (exit $RC): $(cat "$(nicards)") $(cat "$ST/cards.jsonl")"
}

# The owner sets Split large issues Off before c7-7 runs. Bug caught: splitdrop() found no entry for the landed part 1,
# took part 2 out, and c7-7 built #7 whole beside part 1's landed work. c7-7 is blocked with part 1 named, and part 2
# stays in the queue.
t_splitresumegoneoff() {
  gonepart "part one"
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(jq -c '[.cards[] | select(.label == "Split part of #7") | .id]' "$(nicards)")" = "$(jq -c '.[1:]' <<<"$GONE")" ] \
    && st 'select(.card == "c7-7" and .step == "blocked") | .reason' | grep -qF "$(jq -r '.[0]' <<<"$GONE") left it before" \
    && ! st 'select(.card == "c7-7" and .step == "blocked") | .reason' | grep -qF "are taken out of the queue" \
    || fail "splitcheck c7-7 7 under Off, with c6's part 1 landed and gone from the queue, built #7 whole or took part 2 out (exit $RC): $(cat "$(nicards)") $(cat "$ST/cards.jsonl")"
}

# Part 1 landed as c-part1, a later card of its entry (a retry), and its entry is gone. Bug caught: part 2's
# `Depends on:` names part 1's entry id, which no entry maps to c-part1 any more, so the pick never took part 2. After
# c7-7's recovery, the pick takes part 2.
t_splitresumegonedepends() {
  local two
  gonepart "part one"
  two=$(jq -r '.[1]' <<<"$GONE")
  jq -e --arg d "Depends on: $(jq -r '.[0]' <<<"$GONE")" --arg t "$two" '.cards[] | select(.id == $t) | .body | split("\n") | index($d) != null' "$(nicards)" > /dev/null \
    || fail "part 2 does not depend on part 1: $(cat "$(nicards)")"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] || fail "splitcheck c7-7 7 did not finish c6's split (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'locked testpick "[]"'
  [ "$(cat "$T/$CASE/run.out")" = "$two 0 false" ] \
    || fail "locked testpick \"[]\", with part 1 landed as c-part1 and its entry gone, did not take part 2 ($two): $(cat "$T/$CASE/run.out")"
}
