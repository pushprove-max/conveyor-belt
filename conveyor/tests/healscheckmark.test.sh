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
    healscheckstep() { if [ "$1" = first ]; then : > "$w/first.v" && healsagain "$SELFHEALS" "" "$(cat "'"$T/$CASE/seen.json"'")" 2026-12-01T00:00:00Z 1
      else echo "{\"id\": \"h-1\", \"v\": \"FIXED\", \"why\": \"main has no such code\"}" > "$w/second.v"; fi; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json" 2>&1)" = "done" ] && [ "$(jq -r .sightings "$ST/selfheals.jsonl")" = 1 ] \
    || fail "the check with h-1 listed again during it did not end done, or the listing did not reach the list (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" "$ST/selfheals.jsonl" 2>&1)"
  [ "$(jq -c .check "$ST/selfheals.jsonl")" = null ] || fail "the check marked h-1 on the code before the review listed it again: $(cat "$ST/selfheals.jsonl")"
  out=$(loop heals check keep h-1 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "heals check keep h-1 took the mark the check made before the review listed it again (exit $rc): $out"
}

# Bug it catches: a check dropped h-1 as fixed and marked h-2 open, and each entry's check kept only the run's id; the
# next check writes over the record (healscheck.json), so the Board could no longer name the readers that did the work
# and said "the second reader". Each check must keep the models of its run. The check runs for real
# (healscheckstart()); its reads and its file step stand in with the result they give.
t_healscheckmarkmodels() {
  local want
  setup '[]'
  jq -cn '{id: "h-1", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F h-1", why: "w", effect: "self-heals",
    from: "review", time: "2026-11-30T00:00:00Z", batched: null} | ., (.id = "h-2" | .finding = "F h-2")' > "$ST/selfheals.jsonl"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    healscheckstep() { : > "$w/$1.v"; }
    healscheckfiles() { printf "%s\n" "{\"id\": \"h-1\", \"verdict\": \"fixed\", \"why\": \"main has no such code\", \"by\": \"second\", \"file\": null}" \
      "{\"id\": \"h-2\", \"verdict\": \"open\", \"why\": \"still there\", \"by\": \"first\"}" > "$1/result"; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  want=$(jq -c '.models | {first: {model: .first.model}, second: {model: .second.model}}' "$ST/healscheck.json" 2>&1)
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json" 2>&1)" = "done" ] && [ "$(jq -r '.first.model | type' <<<"$want" 2>&1)" = string ] \
    || fail "the check did not end done with the model of each reader (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" 2>&1)"
  [ "$(jq -c 'select(.id == "h-1") | .check.models' "$ST/healsdropped.jsonl" 2>&1)" = "$want" ] \
    || fail "h-1, dropped as fixed, does not keep the models of the readers ($want): $(cat "$ST/healsdropped.jsonl" 2>&1)"
  [ "$(jq -c 'select(.id == "h-2") | .check.models' "$ST/selfheals.jsonl" 2>&1)" = "$want" ] \
    || fail "h-2, marked open, does not keep the models of the readers ($want): $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# Bug it catches: the record kept only each reader's model, so after `control heals check.second <model> high` the
# Board still priced the next check from a check run at medium effort, as if nothing had changed. The record must keep
# the effort each reader ran at. The check runs for real (healscheckstart()); its reads and its file step stand in.
t_healscheckmarkeffort() {
  setup '[]'
  jq -cn '{id: "h-1", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F h-1", why: "w", effect: "self-heals",
    from: "review", time: "2026-11-30T00:00:00Z", batched: null}' > "$ST/selfheals.jsonl"
  loop control heals check.second claude-sonnet-5-5 high > /dev/null || fail "control heals check.second claude-sonnet-5-5 high was refused"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    healscheckstep() { : > "$w/$1.v"; }
    healscheckfiles() { echo "{\"id\": \"h-1\", \"verdict\": \"open\", \"why\": \"still there\", \"by\": \"first\"}" > "$1/result"; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  [ "$RC" = 0 ] && [ "$(jq -c '[.state, .models.first.effort, .models.second.model, .models.second.effort]' "$ST/healscheck.json" 2>&1)" = '["done","medium","claude-sonnet-5-5","high"]' ] \
    || fail "the record does not keep each reader's effort (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" 2>&1)"
}
