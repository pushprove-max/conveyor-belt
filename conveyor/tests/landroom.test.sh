#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: room under the card cap for the checks of a landing turn (landturn(), lib/claim.sh; capask(),
# lib/cardland.sh), by a direct call of landturn() from the ready-to-land checkpoint.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: card c7, off the cap at its land step (<worktree>.nocap: land), had no slot kept, and the loop could
# start card c9 in it; c7 then ran its checks in its landing turn beside c9, two cards at work under a cap of one. Main
# moves on another file, so land() gives c7 the turn (REFIT). The loop's wake is a stand-in that runs the loop's real
# capfree() with c9 at work (no mark, so it counts): c7 stays held, its product check never runs, and within the limit
# (1 s) it gives the turn back (STALE) with main as it was. Then main moves again and c9 has ended: the same wake lets
# c7 go at once, and it runs its check and lands in its turn.
t_landroom() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded by the stub check, which runs with the case's STUB
  printf '%s\n' 'echo check >> "$STUB/ran"' > "$STUB/check" && chmod +x "$STUB/check" || fail "the stub check could not be written"
  tune --arg k "$STUB/check" '.checks = [$k]'
  echo other > "$R/o.txt" && git -C "$R" add o.txt && git -C "$R" commit -qm "main moves on another file" || fail "main could not move"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 3; me=$BASHPID
    jq -c ".pid = $me" "$FXWT.claim" > "$FXWT.claim.new" && mv -f "$FXWT.claim.new" "$FXWT.claim" && tested "$FXWT" || exit 3
    LOOPCARD=1 LIVE=0.1 TURNCHECKSEC=1 br="" m=$(jq -r .msg "$FXWT.ready") ats="$me c7"$'"'"'\n'"'"'"$me c9"
    wakeloop() { capfree "$ats" 1; }
    printf "land\n" > "$FXWT.nocap"; landturn "$me" c7 7 "$FXWT" "$m" "{}"; echo "full: $? ran=$(cat "$STUB/ran" 2> /dev/null) t=$t"
    echo more > p.txt && git add p.txt && git commit -qm "main moves again" || exit 3
    ats="$me c7"; printf "land\n" > "$FXWT.nocap"; landturn "$me" c7 7 "$FXWT" "$m" "{}"; echo "room: $? ran=$(cat "$STUB/ran" 2> /dev/null)"'
  grep -q '^conveyor: card c7: it found no room under the card cap within 1s in its landing turn' "$T/$CASE/run.out" \
    && grep -qx 'full: 1 ran= t=main moved since its checks and tests ran; nothing was landed' "$T/$CASE/run.out" \
    || fail "c7 ran its checks, or kept the turn, while c9 held the one slot under the cap: $(cat "$T/$CASE/run.out")"
  local a; a=$(git -C "$R" show main:a.txt)
  grep -qx 'room: 0 ran=check' "$T/$CASE/run.out" && grep -qx two <<<"$a" \
    || fail "c7, let go with room under the cap, did not run its check and land in its turn: $(cat "$T/$CASE/run.out")"
}
