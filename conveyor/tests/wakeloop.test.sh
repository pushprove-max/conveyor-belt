#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the wake of the running loop is coalesced, at most one each 2 s, by the stamp loop.wake beside
# loop.json (wakeloop() in lib/control.sh); a card's end (cardrun(), lib/run.sh) and a ready card queued (tcadd(),
# lib/testaction.sh) wake it. Its cases call serveeng() and nojobs(), from helpers/serve.sh, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug it catches: tcadd() queued a ready card and sent the loop nothing, so a loop asleep on its idle timer picked the
# card only once the timer ended. A held card waits for its release, which wakes the loop then: its queueing sends
# nothing. The held card is queued first, so a wrong wake from it is counted, not hidden by the 2 s coalescing. kill is
# wrapped to count each URG wakeloop() sends.
t_wakeloopqueued() {
  local e out
  setup '[]'
  sleep 60 & e=$! # sleep: the stand-in loop, a live process loop.json names; URG's default is to ignore it
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$ST/loop.json"
  fx_in 'kill() { [ "$1" != -URG ] || echo "$2" >> "$T/$CASE/urgs"; command kill "$@"; }; : > "$T/$CASE/urgs"
    tcadd "" "A held card" "Its body." held > /dev/null || echo "held card refused"
    echo "held $(wc -l < "$T/$CASE/urgs")"
    tcadd "" "A ready card" "Its body." "" > /dev/null || echo "ready card refused"
    echo "ready $(wc -l < "$T/$CASE/urgs")"'
  kill "$e" 2>/dev/null; wait "$e" 2>/dev/null
  out=$(cat "$T/$CASE/run.out")
  [ "$(jq -c '[.cards[] | [.title, (.held // false)]]' "$ST/testactions/cards.json")" = '[["A held card",true],["A ready card",false]]' ] \
    || fail "tcadd() did not queue the held card and the ready card: $(cat "$ST/testactions/cards.json") $out"
  grep -qx 'held 0' <<<"$out" || fail "tcadd \"\" \"A held card\" \"Its body.\" held woke the loop: $out"
  grep -qx 'ready 1' <<<"$out" || fail "tcadd \"\" \"A ready card\" \"Its body.\" \"\" did not wake the loop once: $out"
  [ "$(sort -u "$T/$CASE/urgs")" = "$e" ] || fail "a wake went to a process other than the one loop.json names ($e): $(cat "$T/$CASE/urgs")"
}

# Bug it catches: cardrun() sent no wake when its card ended. A loop that adopted the card at its restart (run(),
# CONVEYOR_ADOPT) has no job of it to wait on, so its slot stayed taken until the turn's timer ended. Here the loop's
# timer is 10 s, and its next turn must open within 3 s of the card's end. Real processes, with no poll: the wake is a
# signal from the card's process to the loop's, which no function call shows. The card is the real cardrun() in a
# process the loop did not start, its card() a stand-in that ends once the loop's first wait writes the FIFO go.
# sayself() names $$ in loop.json, the case's own shell in serveeng(), so the first wait names the loop's shell there.
t_wakeloopadopted() {
  local c rc d timer
  setup '[]'; mkdir -p "$T/$CASE/cards"; mkfifo "$STUB/go"
  serveeng "$SRC" 'card() { read -r _ < "$STUB/go"; echo "${EPOCHREALTIME/[.,]/}" > "$STUB/ended"; }; cardrun c-1 1 -1' > "$STUB/card.out" 2>&1 & c=$!
  # The turn's timer (run()'s own sleep "$t" &): its first one names the loop's shell in loop.json and ends the card.
  timer='sleep() { [ "${FUNCNAME[1]:-}" = run ] && [ "$1" != 0.1 ] || { command sleep "$@"; return; }; [ -e "$STUB/went" ] || { : > "$STUB/went"; jq -cn --argjson p "$me" --arg t "$(p_started "$me")" "{pid: \$p, started: \$t}" > "$SAYS"; echo > "$STUB/go"; }; exec sleep 10; }' # sleep: any other sleep runs as called; the timer is 10 s, longer than the 3 s the wake must beat
  # loop: the wake ends the wait of run()'s own turn, its trap and turnwait(); the loop is killed as its second turn opens.
  CONVEYOR_ADOPT="$c c-1 1 $(git -C "$SRC" rev-parse HEAD)" serveeng "$SRC" 'nojobs; me=$BASHPID
    eval "realmark() $(declare -f turnmark | tail -n +2)"
    turnmark() { [ "$1" != open ] || { echo "${EPOCHREALTIME/[.,]/}" >> "$STUB/opens"; [ "$(wc -l < "$STUB/opens")" -lt 2 ] || kill -KILL "$me"; }; realmark "$@"; }
    '"$timer"'; run "" serve' 8>>"$ST/cards.jsonl.run" > "$STUB/run.out" 2>&1; rc=$?
  wait "$c"
  [ "$rc" = 137 ] && [ "$(wc -l < "$STUB/opens")" = 2 ] || fail "the loop did not open a second turn ($rc): $(cat "$STUB/opens" "$STUB/run.out" 2>&1)"
  [ "$(cat "$T/$CASE/cards/c-1.exit")" = 0 ] || fail "the adopted card did not end with 0: $(cat "$STUB/card.out")"
  d=$(($(tail -n 1 "$STUB/opens") - $(cat "$STUB/ended")))
  [ "$d" -ge 0 ] && [ "$d" -lt 3000000 ] || fail "the loop's next turn opened $d µs after its adopted card ended, not within 3 s: $(cat "$STUB/run.out")"
}

# Bug it catches: each wakeloop() call sent the loop its own URG, so a burst of control writes (the Board's, a preset's)
# ended the loop's turn wait again and again, one new turn each. 10 calls within 1 s now send one URG; a stamp older
# than 2 s, or one that is empty, not a number or later than now, does not stop the next wake; a loop that is not
# running is sent nothing and leaves the stamp as it was. kill is wrapped to count each URG wakeloop() sends: the count
# is then exact, with no wait for a signal's delivery.
t_wakeloopcoalesce() {
  setup '[]'
  sleep 60 & e=$! # sleep: the stand-in loop, a live process loop.json names; URG's default is to ignore it
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$ST/loop.json"
  fx_in 'kill() { [ "$1" != -URG ] || echo "$2" >> "$T/$CASE/urgs"; command kill "$@"; }
    stamp=${SAYS%.json}.wake; now() { echo "${EPOCHREALTIME//[!0-9]/}"; }
    for _ in 1 2 3 4 5 6 7 8 9 10; do wakeloop; done
    echo "burst $(wc -l < "$T/$CASE/urgs")"
    echo "$(($(now) - 3000000))" > "$stamp"; wakeloop; echo "old $(wc -l < "$T/$CASE/urgs")"
    : > "$stamp"; wakeloop; echo "empty $(wc -l < "$T/$CASE/urgs")"
    echo x1 > "$stamp"; wakeloop; echo "word $(wc -l < "$T/$CASE/urgs")"
    echo "$(($(now) + 60000000))" > "$stamp"; wakeloop; echo "later $(wc -l < "$T/$CASE/urgs")"
    echo "$(($(now) - 1000000))" > "$stamp"; wakeloop; echo "recent $(wc -l < "$T/$CASE/urgs")"
    echo 5 > "$stamp"; jq -c ".started = \"Thu Jan  1 00:00:00 1970\"" "$SAYS" > "$SAYS.x" && mv "$SAYS.x" "$SAYS"
    wakeloop; echo "gone $(wc -l < "$T/$CASE/urgs") $(cat "$stamp")"'
  kill "$e" 2>/dev/null; wait "$e" 2>/dev/null
  out=$(cat "$T/$CASE/run.out")
  grep -qx 'burst 1' <<<"$out" || fail "10 wakeloop() calls within 1 s did not send the loop exactly one URG: $out"
  grep -qx 'old 2' <<<"$out" || fail "a wake stamp 3 s old stopped the next wake: $out"
  grep -qx 'empty 3' <<<"$out" || fail "an empty wake stamp stopped the next wake: $out"
  grep -qx 'word 4' <<<"$out" || fail "a wake stamp that is not a number (x1) stopped the next wake: $out"
  grep -qx 'later 5' <<<"$out" || fail "a wake stamp 60 s later than now stopped the next wake: $out"
  grep -qx 'recent 5' <<<"$out" || fail "a wake stamp 1 s old did not stop the next wake: $out"
  grep -qx 'gone 5 5' <<<"$out" || fail "a loop.json whose start time is not its process's was sent a wake, or its call changed the stamp (5): $out"
  [ "$(sort -u "$T/$CASE/urgs")" = "$e" ] || fail "a wake went to a process other than the one loop.json names ($e): $(cat "$T/$CASE/urgs")"
}
