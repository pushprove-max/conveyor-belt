#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: every card lands alone (cardland(), lib/cardland.sh; land(), lib/claim.sh): two ready cards with no
# shared file land one after the other, each with its own land() call and its own commit on main.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a card ready to land took the other ready cards with it (a batch, up to landBatch cards), so two
# cards landed in one landing turn, and a red check of one held the other back. #7 changes a.txt and #8 changes b.txt;
# the pack still has landBatch 8, a setting the engine no longer reads. Both cards are ready at once: a card off the
# belt (hold: its claim, no files, kept alive by a sleep) has the landing turn (land.turn) as the run starts, so each
# card, its tests passed, waits on it: queued for the next batch where a batch could form (its claim's turn true:
# gather(), which took a card of no shared file only so), or at its land step (landwait(), lib/claim.sh, its live
# record waiting on hold). The turn ends only once both cards wait so ($STUB/both): a batch would take both there.
# Main's pre-commit hook, which land() runs just before it lands, writes for each landing the
# card of its index, main's commit then, whose landing turn the landing is in (alone: no card's, or the landing card's
# own; else the card that has it) and the files of the landing. Each card lands in a land() of its own: two hook lines,
# one file each, both alone, the second on main as the first landed it. Which card lands first is not fixed.
alonefile() { case $1 in 7) echo a.txt ;; *) echo b.txt ;; esac; } # <issue>: the file the card changes
t_landalone() {
  local out rc base h first second hp hold w=$T/$CASE/cards
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"; for i in $(seq 8); do echo "$GO" > "$STUB/review.$i"; done
  seq 20 > "$R/a.txt"; seq 20 > "$R/b.txt"; git -C "$R" add a.txt b.txt; git -C "$R" commit -qm "a.txt and b.txt"
  tune '.landBatch = 8'
  base=$(git -C "$R" rev-parse HEAD)
  # stub: the build of each card changes its own file
  printf '%s\n' 'case $PWD in *-7) sed -i 8s/.*/seven/ a.txt ;; *) sed -i 8s/.*/eight/ b.txt ;; esac' > "$STUB/build"
  mkdir -p "$w"; sleep 600 & hold=$! # sleep: the turn holder's live pid, a stand-in that runs until it is killed
  echo "{\"pid\":$hold,\"paths\":[],\"held\":true}" > "$w/hold.claim"; echo "{\"card\":\"hold\",\"pid\":$hold}" > "$w/land.turn"
  # The stand-in turn holder, stopped below: it waits on both cards' waits for its turn, which it cannot be told of by
  # an event. It ends the turn at the ceiling in any case, so a card that takes another path fails the case, not hangs it.
  ( wait_until "for n in 7 8; do jq -e '.turn == true' $w/*-\$n.claim || jq -e '.waits.on == \"hold\"' $w/*-\$n.live || exit 1; done" \
      && touch "$STUB/both"; rm -f "$w/land.turn" "$w/hold.claim"; kill "$hold" ) > /dev/null 2>&1 & hp=$!
  # stub: main's pre-commit hook, run by land(), writes what each landing holds and whose landing turn it is in
  { printf '#!/usr/bin/env bash\nTURN=%q OUT=%q\n' "$T/$CASE/cards/land.turn" "$STUB/landings"; cat <<'EOF'
c=${GIT_INDEX_FILE##*-}; c=${c%%.index}
t=$(jq -r '.card // "none"' "$TURN" 2>/dev/null) || t=none
case $t in none | *-"$c") t=alone ;; esac
echo "$c $(git rev-parse HEAD) $t $(git diff --cached --name-only | tr '\n' ' ')" >> "$OUT"
EOF
  } > "$R/.git/hooks/pre-commit"
  chmod +x "$R/.git/hooks/pre-commit"
  # loop: only the real loop runs two ready cards to their landings, where the batch took both in one.
  out=$(loop run 2>&1); rc=$?; kill "$hp" "$hold" 2>/dev/null; wait "$hp" "$hold" 2>/dev/null; [ $rc = 0 ] || fail "run exited $rc: $out"
  [ -e "$STUB/both" ] || fail "the stand-in turn holder did not hold both cards, each ready, waiting on its landing turn"
  first=$(st 'select(.step == "landed") | .issue' | tr '\n' ' ')
  case $first in "7 8 ") first=7 second=8 ;; "8 7 ") first=8 second=7 ;;
    *) fail "#7 and #8 did not both land: $(st '"\(.issue) \(.step) \(.result) \(.reason)"' | tr '\n' ,)" ;; esac
  [ "$(wc -l < "$STUB/landings")" = 2 ] || fail "not one landing for each card: $(cat "$STUB/landings")"
  h=$(git -C "$R" rev-parse HEAD~1)
  [ "$(sed -n 1p "$STUB/landings")" = "$first $base alone $(alonefile "$first") " ] \
    && [ "$(sed -n 2p "$STUB/landings")" = "$second $h alone $(alonefile "$second") " ] \
    || fail "#7 and #8 did not land one after the other, each alone (base $base, then $h): $(cat "$STUB/landings")"
  [ "$(git -C "$R" rev-parse HEAD~2)" = "$base" ] || fail "main did not move once for each card: $(git -C "$R" log --oneline -4)"
  [ "$(st 'select(.step == "landed") | keys | map(select(IN("batch", "mates", "stacked"))) | length' | tr '\n' ' ')" = "0 0 " ] \
    || fail "a landed line names other cards: $(st 'select(.step == "landed")')"
}
