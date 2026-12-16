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

# Bug it catches (self-heals list): capask() skipped every issue-0 card with empty br (follow-ups, heals, slices, Tests
# page cards), not only main-red fix cards, so an issue-0 follow-up ran its landing checks beside the card holding the
# one slot under the cap. Here c7 with issue 0 and empty br is NOT in MAINRED, so it waits and gives the turn back;
# once MAINRED names c7 as a main-red fix card, it skips the wait, runs its check and lands.
t_landroomzero() {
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
    printf "land\n" > "$FXWT.nocap"; landturn "$me" c7 0 "$FXWT" "$m" "{}"; echo "fu: $? ran=$(cat "$STUB/ran" 2> /dev/null) t=$t"
    jq -cn --arg s "$(git rev-parse HEAD)" "{reds:[{sha:\$s,cases:[],card:\"c7\"}]}" > "$MAINRED"
    echo more > p.txt && git add p.txt && git commit -qm "main moves again" || exit 3
    printf "land\n" > "$FXWT.nocap"; landturn "$me" c7 0 "$FXWT" "$m" "{}"; echo "red: $? ran=$(cat "$STUB/ran" 2> /dev/null)"'
  grep -qx 'fu: 1 ran= t=main moved since its checks and tests ran; nothing was landed' "$T/$CASE/run.out" \
    || fail "issue-0 follow-up c7 ran its landing checks over the cap while c9 held the slot: $(cat "$T/$CASE/run.out")"
  grep -qx 'red: 0 ran=check' "$T/$CASE/run.out" \
    || fail "main-red fix card c7 did not skip the cap wait and land: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals list): cardsbusy() called capfree() before counting live land-branch cards (cardsother()),
# so under a cap of 1 with a land-branch card filling the slot, capfree() released a held card to run beside it.
t_landroomother() {
  setup '[]'
  local op ost now
  now=$(date -u +%FT%TZ)
  sleep 60 & op=$! # sleep: live stand-in process for the land-branch card's worktree PID
  ost=$(p_started "$op") || { kill "$op" 2>/dev/null; wait "$op" 2>/dev/null; fail "p_started failed"; }
  jq -cn --arg t "$now" --arg r "${R##*/}" '{card: "c_lb", issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: $r}' >> "$ST/cards.jsonl"
  jq -cn --arg t "$now" --arg r "${R##*/}" --argjson p "$op" --arg s "$ost" '{card: "c_lb", issue: 0, step: "worktree", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: $r, pid: $p, started: $s}' >> "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards" && : > "$T/$CASE/cards/c7.capheld"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'declare -A mine=([$$]="c7 7") took=([$$]=1); cap=1; cliwake() { :; }
    cardsbusy wake; echo "busy: held=$([ -e "$CARDS/c7.capheld" ] && echo yes || echo no) building=$building others=$others"'
  kill "$op" 2>/dev/null; wait "$op" 2>/dev/null || :
  grep -qx 'busy: held=yes building=2 others=1' "$T/$CASE/run.out" \
    || fail "capfree() released held card c7 while land-branch card c_lb held the one slot: $(cat "$T/$CASE/run.out")"
  # Once the land-branch card ends, cardsbusy wake must release c7.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'declare -A mine=([$$]="c7 7") took=([$$]=1); cap=1; cliwake() { :; }
    cardsbusy wake; echo "free: held=$([ -e "$CARDS/c7.capheld" ] && echo yes || echo no) others=$others"'
  grep -qx 'free: held=no others=0' "$T/$CASE/run.out" \
    || fail "after land-branch card c_lb ended, cardsbusy wake did not release c7: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hfffff6ddb999. Bug it catches: at cap 1 with a loop card held waiting for room after a failed landing
# and a `land-branch` card alive in review, cardsbusy() called capfree() before counting cardsother(), and capfree()
# counted only the loop's own cards, so it released the held loop card while the branch card already filled cap 1.
t_capfreelandbranch() {
  local bp
  setup '[]'
  ev_wait branch & bp=$! # alive process standing in for the land-branch card in review
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8; mkdir -p "$CARDS"
    bp='"$bp"'; bs=$(p_started "$bp") || exit 8
    append "$(line c20260101T000000-r-0 0 picked ok "{\"title\":\"branch\"}")" || exit 8
    append "$(line c20260101T000000-r-0 0 worktree ok "{\"pid\":$bp,\"started\":\"$bs\"}")" || exit 8
    printf "review\n" > "$CARDS/c20260101T000000-r-0.nocap"
    : > "$CARDS/c20260101T000001-r-7.capheld"; : > "$CARDS/c20260101T000001-r-7.idle"
    ev_wait c7 & p7=$!; declare -A mine=([$p7]="c20260101T000001-r-7 7") took=()
    cap=1; cardsbusy wake
    echo "with-branch: held=$([ -e "$CARDS/c20260101T000001-r-7.capheld" ] && echo yes || echo no) building=$building others=$others"
    printf "land\n" > "$CARDS/c20260101T000000-r-0.nocap"
    cardsbusy wake
    echo "branch-landing: held=$([ -e "$CARDS/c20260101T000001-r-7.capheld" ] && echo yes || echo no) building=$building others=$others"
    ev_signal c7; wait "$p7"'
  ev_signal branch; wait "$bp" 2>/dev/null
  grep -qx 'with-branch: held=yes building=2 others=1' "$T/$CASE/run.out" \
    && grep -qx 'branch-landing: held=no building=1 others=0' "$T/$CASE/run.out" \
    || fail "at cap 1 with a land-branch card in review, cardsbusy wake did not keep c7 held until the branch card left the cap: $(cat "$T/$CASE/run.out")"
}
