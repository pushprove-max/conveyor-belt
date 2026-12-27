#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Room under the card cap at landing.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A full cap used to stop a passed card after another card took its slot.
t_landroom() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded by the stub check, which runs with the case's STUB
  printf '%s\n' 'echo check >> "$STUB/ran"' > "$STUB/check" && chmod +x "$STUB/check" || fail "the stub check could not be written"
  tune --arg k "$STUB/check" '.checks = [$k]'
  echo other > "$R/o.txt" && git -C "$R" add o.txt && git -C "$R" commit -qm "main moves on another file" || fail "main could not move"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 3; me=$BASHPID
    jq -c ".pid = $me" "$FXWT.claim" > "$FXWT.claim.new" && mv -f "$FXWT.claim.new" "$FXWT.claim" && tested "$FXWT" || exit 3
    LOOPCARD=1 LIVE=0.1 br="" cmsg=$(jq -r .msg "$FXWT.ready") ats="$me c7"$'"'"'\n'"'"'"$me c9"
    c=c7 n=7 wt=$FXWT issue="{}" last="" left="" dec="" yesfrom="" ro="[]" tskip="" cland="" fileup="" cwaived=""
    releasewait() { :; }; began() { :; }; redbrief() { :; }; reading() { :; }; landextra() { :; }
    # A successful landing wakes the push worker and schedules checks on main.
    poststart() { :; }
    wakeloop() { [ ! -e "$FXWT.capheld" ] || { echo asked; capfree "$ats" 1; }; }
    printf "land\n" > "$FXWT.nocap"
    cardland; [ "$go" = landed ] || exit 4'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] && [ ! -e "$STUB/ran" ] && [ ! -e "$FXWT.capheld" ] \
    && grep -qx two "$R/a.txt" \
    || fail "c7 waited or repeated checks while c9 held the only slot: $(cat "$T/$CASE/run.out")"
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
