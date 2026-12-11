#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the check session a card blocked before its OpenCode session began its work gets before it is put back
# (startnow(), startagain()), on the seat its issue runs on; and the main-red fix cards startagain() puts back.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocsetup()

# Bug it catches: issue 7's builder is set to the project's OpenCode model at medium, which OpenCode refused; the
# check before the card is put back (startagain()) read the project's builder seat, with no effort, so the check passed
# and the card was put back to fail again at #medium. The check is of issue 7's own seat: its effort, medium.
t_ocstartnowissue() {
  ocsetup
  loop control card 7 builder opencode:prov/mod-1 medium > "$T/$CASE/set" 2>&1 || fail "control card 7 builder opencode:prov/mod-1 medium was refused: $(cat "$T/$CASE/set")"
  # turncards: issue 7's card, blocked an hour ago by a session that did not start (its spent's start, as nostart()
  # writes it); startcheck: records the check it is asked for and fails, as OpenCode refuses medium, so no retry runs.
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'turncards() { jq -cn "{card: \"c1-7\", issue: 7, step: \"blocked\", time: (now - 3600 | todate), spent: {start: {seat: \"builder\", cli: \"opencode\", model: \"opencode:prov/mod-1\"}}}"; }
    startcheck() { printf "%s\n" "$1" >> "$T/$CASE/checks"; return 1; }
    startagain "[{\"number\": 7}]"'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map([.model, .effort])' "$T/$CASE/checks" 2>/dev/null)" = '[["opencode:prov/mod-1","medium"]]' ] \
    || fail "startagain() of issue 7, whose builder is opencode:prov/mod-1 at medium, did not check that effort: $RC $(cat "$T/$CASE/checks" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: startagain() read only the issues of the open GitHub list, so a main-red fix card (issue 0) whose
# session never reached its model (a fix the API refused at each try, its spent's start the fix seat, as apitries()
# writes it) stayed blocked once a check session on that seat started. The main-red card is put back by its id; the
# Tests page card of issue 0 beside it, which startonce() never lets through, is not.
t_ocstartnowmainred() {
  setup '[]'
  jq -cn '{start: {seat: "fix", cli: "claude", model: "m"}} as $s | (now - 3600 | todate) as $t
    | ["c20261209T010321-p-0", "x"], ["c20261209T010324-p-0", null] | . as [$c, $r]
    | {card: $c, issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + (if $r then {mainRed: $r} else {} end),
      {card: $c, issue: 0, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "api", spent: $s}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'startcheck() { printf "%s\n" "$1" >> "$T/$CASE/checks"; }; retry() { echo "retried $1"; }
    startagain "[{\"number\": 7}]"'
  [ "$(grep '^retried' "$T/$CASE/run.out")" = 'retried c20261209T010321-p-0' ] && [ "$(jq -sc 'map(.seat)' "$T/$CASE/checks" 2>/dev/null)" = '["fix"]' ] \
    || fail "startagain() with main-red fix card c20261209T010321-p-0 blocked on the fix seat did not put it back alone after one check: $(cat "$T/$CASE/checks" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry hb259a0d3ffaf. Bug it catches: startonce() let only a main-red fix card of issue 0 through, so a
# Self-heals batch card (noIssue) the API refused at each try stayed blocked once a check session started. Each card
# below is the second of its entry: the first card of entry e1 was given back by testpick()'s own first retry
# (TCRETRY), which is no such put-back, so e1's card goes back; the first card of entry e2 was put back so already
# (a blocked line with the seat, no TCRETRY), so e2's card stays blocked.
t_ocstartnowheals() {
  setup '[]'
  local tc
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'echo "$TCRETRY"'; tc=$(<"$T/$CASE/run.out") && [ -n "$tc" ] || fail "the engine's TCRETRY could not be read"
  jq -cn --arg tc "$tc" '{start: {seat: "fix", cli: "claude", model: "m"}} as $s | (now - 7200 | todate) as $t
    | ["c20261209T010000-p-0", "e1", $tc], ["c20261209T010001-p-0", "e2", null] | . as [$c, $e, $w]
    | {card: $c, issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", noIssue: "Self-heals batch: area:engine", entry: $e},
      {card: $c, issue: 0, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "api", spent: $s} + if $w then {retriedWhy: $w} else {} end' \
    >> "$ST/retried.jsonl" || fail "the first cards of e1 and e2 could not be written"
  jq -cn '{start: {seat: "fix", cli: "claude", model: "m"}} as $s | (now - 3600 | todate) as $t
    | ["c20261209T020000-p-0", "e1"], ["c20261209T020001-p-0", "e2"] | . as [$c, $e]
    | {card: $c, issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", noIssue: "Self-heals batch: area:engine", entry: $e},
      {card: $c, issue: 0, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "api", spent: $s}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'startcheck() { printf "%s\n" "$1" >> "$T/$CASE/checks"; }; retry() { echo "retried $1"; }
    startagain "[{\"number\": 7}]"'
  [ "$(grep '^retried' "$T/$CASE/run.out")" = 'retried c20261209T020000-p-0' ] \
    || fail "startagain() did not put back e1's Self-heals batch card alone (e2's was put back once already): $(cat "$T/$CASE/run.out")"
}
