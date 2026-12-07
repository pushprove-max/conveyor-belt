#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: what the end of a `heals check` (healscheckmark(), lib/healscheck.sh) marks on the self-heals list.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a review listed h-1 again while a `heals check` ran on its earlier copy of main, and the check's end
# still marked h-1 fixed-unchanged on that earlier code, so `heals check keep` (and `heals fixed`) took the mark. The
# check runs for real (healscheckstart()), its model calls stood in for: the Haiku step is where the review's listing
# (healsagain(), lib/healslist.sh) acts, after the check read the list; Sonnet calls h-1 fixed. The runner's lock is
# the barrier that waits for the check's end.
t_healscheckseen() {
  local out rc
  setup '[]'
  jq -cn '{id: "h-1", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F h-1", why: "w", effect: "self-heals",
    from: "review", time: "2026-11-30T00:00:00Z", batched: null}' > "$ST/selfheals.jsonl"
  jq -cn '{card: "c2-8", issue: 8, repo: "r", finding: "F h-1", effect: "self-heals", why: "w", from: "review"}' > "$T/$CASE/seen.json"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    healscheckstep() { if [ "$1" = haiku ]; then : > "$w/haiku.v" && healsagain "$SELFHEALS" "" "$(cat "'"$T/$CASE/seen.json"'")" 2026-12-01T00:00:00Z 1
      else echo "{\"id\": \"h-1\", \"v\": \"FIXED\", \"why\": \"main has no such code\"}" > "$w/sonnet.v"; fi; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json" 2>&1)" = "done" ] && [ "$(jq -r .sightings "$ST/selfheals.jsonl")" = 1 ] \
    || fail "the check with h-1 listed again during it did not end done, or the listing did not reach the list (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" "$ST/selfheals.jsonl" 2>&1)"
  [ "$(jq -c .check "$ST/selfheals.jsonl")" = null ] || fail "the check marked h-1 on the code before the review listed it again: $(cat "$ST/selfheals.jsonl")"
  out=$(loop heals check keep h-1 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "heals check keep h-1 took the mark the check made before the review listed it again (exit $rc): $out"
}
