#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1920): the umbrella of a split into cards with no GitHub issue (umbrellas(), lib/slices.sh) closes,
# with no hand step, once each slice landed, ended ALREADY-DONE, or was shut with `shut <card> --done`
# (partdone(), lib/partwait.sh); a slice shut without landing keeps it open.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# The helpers are named sd*: every case file is sourced into one shell.
SDA=c20261101T000001-main-0 SDB=c20261101T000002-main-0 SDC=c20261101T000003-main-0
# sdline <card> <step> [<extra json>]: one line of the records, of a card with no GitHub issue.
sdline() {
  local x='{}'; [ -z "${3:-}" ] || x=$3
  jq -cn --arg c "$1" --arg s "$2" --argjson x "$x" \
    '{card: $c, issue: 0, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"} + $x'
}

# Bug it catches (#1920): an umbrella whose slices were each done on main stays open until the owner closes it by
# hand (TADONE, lib/testaction.sh, no longer reading a closed ALREADY-DONE line or partdone()'s landed line with no
# commit as done), or one closes with a slice shut without landing (TADONE reading the owner's shut as done).
# The open umbrella #7 is split into the slice cards A, B and C: A landed at main's commit, B ended ALREADY-DONE (a
# closed line whose reason is no shut), and C was shut by the owner (a plain shut: no landed line). With C only shut,
# #7 stays open; once `shut C --done` writes C its landed line, the next turn closes #7 and releases it from held.
t_slicesdoneclose() {
  local h out
  setup "[$(issue 7 2026-11-01)]"; mkdir -p "$ST/testactions"; h=$(git -C "$R" rev-parse HEAD)
  jq -c '.held = [7]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  jq -cn --arg a "$SDA" --arg b "$SDB" --arg c "$SDC" '{cards: [$a, $b, $c] | to_entries | map({title: "Part \(.key + 1)", body: "Do it.",
    time: "2026-11-01T00:00:00Z", id: .value, card: .value, label: "Split part of #7", parent: 7})}' > "$ST/testactions/cards.json"
  { jq -cn --arg a "$SDA" --arg b "$SDB" --arg c "$SDC" '{card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0},
      result: "split", sha: "", reason: "", repo: "main", split: {mode: "on", hash: "h", verdict: "split", why: "", size: {doneWhen: 3, files: 1, areas: 0, chars: 9}, cards: [$a, $b, $c], filed: []}}'
    sdline c1-7 closed | jq -c '.issue = 7 | .reason = "split into three parts"'
    sdline "$SDA" picked; sdline "$SDA" landed "$(jq -cn --arg h "$h" '{sha: $h, product: false}')"
    sdline "$SDB" picked; sdline "$SDB" closed '{"reason": "ALREADY-DONE: src/app.sh does it"}'
    sdline "$SDC" picked; sdline "$SDC" closed '{"reason": "shut by the owner"}'; } > "$ST/cards.jsonl"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] \
    || fail "umbrellas() closed #7 with its slice C only shut, not landed (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
  out=$(loop shut "$SDC" --done 2>&1) || fail "shut $SDC --done failed: $out"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    || fail "umbrellas() did not close and release #7 with A landed, B ALREADY-DONE and C shut --done (exit $RC): $(cat "$STUB/closed" 2>&1) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}
