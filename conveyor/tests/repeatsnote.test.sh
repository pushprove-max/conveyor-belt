#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: repeat issues in the plugin's own repository with shared notes in plugin-bugs.md (lib/repeats.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/loopstdb.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/repeats.sh"

# Different stall times looked like the same reason with unexplained N placeholders.
t_repeatstallbody() {
  setup '[]'
  local reason='stalled at build: no progress since'
  rpblocks c20261101T000000-x-1 "$reason 10:01" c20261101T000000-x-2 "$reason 11:02" c20261101T000000-x-3 "$reason 12:03"
  jq -e --arg r "$reason N:N" '(.body | contains($r)) and (.body | contains("digits, paths, commit ids and card ids"))' "$STUB/filed" >/dev/null \
    || fail "repeat issue did not explain the normalized stall times"
}

# The issue claimed it removed digits even though the CLI status distinguishes two session failures.
t_repeatsessionbody() {
  setup '[]'
  local reason='fix: session failed (exit 1): The provider could not complete the request (403)'
  rpblocks c20261101T000000-x-1 "$reason" c20261101T000000-x-2 "$reason" c20261101T000000-x-3 "$reason"
  jq -e '(.body | contains("request (403)")) and (.body | contains("digits") | not)' "$STUB/filed" >/dev/null \
    || fail "repeat issue lost the CLI status or claimed it removed digits"
}

# Self-heals entry h9d0e3ed9cb0a. Bug it catches (repeatcount(), lib/repeats.sh): in the plugin's own repository,
# repeatcount() did not check plugin-bugs.md for a host project's note of the same signature, and its cap count excluded
# that signature, so with 3 host notes (one matching the blocked cards' signature) it filed a duplicate fourth report.
t_repeatownnoted() {
  local r="build: the process was gone (pid 4242)" b orig filed
  setup '[]'
  orig=$(jq -r .repository "$SRC/../.claude-plugin/plugin.json") \
    && git -C "$R" remote set-url origin "$orig" || fail "main's origin could not be set to the plugin's repository"
  b=$ST/foreman/plugin-bugs.md
  mkdir -p "$ST/foreman"
  printf '%s\n\n%s\n%s\n%s\n' '# Plugin problems the Foreman noted (for the conveyor-belt repo)' \
    '- 2026-12-01T00:00:00Z · card c20261201T000000-y-1 · Repeated block: build: the process was gone (pid N) (3 cards in 30 days): build: the process was gone (pid 7) · evidence: repeats.json in the state folder' \
    '- 2026-12-01T00:00:00Z · card c20261201T000000-y-2 · Repeated block: review N: cause 1 (3 cards in 30 days): review 1: cause 1 · evidence: -' \
    '- 2026-12-01T00:00:00Z · card c20261201T000000-y-3 · Repeated block: review N: cause 2 (3 cards in 30 days): review 1: cause 2 · evidence: -' > "$b" \
    || fail "plugin-bugs.md could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8; r="'"$r"'"
    for n in 1 2 3; do block "c20261101T000000-x-$n" "$n" "$CARDS/c20261101T000000-x-$n" "$r" || exit 1; wait; done'
  [ "$RC" = 0 ] || fail "block() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  filed=$([ -s "$STUB/filed" ] && jq -c 'select(.title | startswith("Repeated block: "))' "$STUB/filed" | wc -l || echo 0)
  [ "$filed" = 0 ] || fail "with a host project's 3 notes (one of the same signature) in plugin-bugs.md, the plugin's own repository filed $filed issue(s): $(cat "$STUB/filed" "$T/$CASE/run.out" 2>&1)"
  jq -e '.noted | length == 1 and .[0].sig == "build: the process was gone (pid N)" and .[0].time == "2026-12-01T00:00:00Z"' "$ST/repeats.json" >/dev/null 2>&1 \
    || fail "the plugin's own repository did not keep the shared note's time on its repeat record: $(cat "$ST/repeats.json" 2>&1)"
}

# Bug it catches (repeatfile(), lib/repeats.sh): blocks stopped at a configured dollar limit (USDSTOPAT, lib/records.sh)
# normalized to one signature and filed a Repeated block engine issue. A prefixed or unprefixed dollar-limit block must
# not count, while another failure that only mentions the phrase later in its line still counts.
t_repeatdollarlimit() {
  setup '[]'
  echo OPEN > "$STUB/state"
  local ri='build: stopped at the dollar limit of issue #4645: its cards have $0.82 of $50 left, less than the $1 a session needs'
  local rc='stopped at the dollar limit of the card: it spent $12 of $10'
  local ro='build: other cause: stopped at the dollar limit note'
  rpblocks c20261101T000000-x-1 "$ri" c20261101T000000-x-2 "$ri" c20261101T000000-x-3 "$ri" \
    c20261101T000000-x-4 "$rc" c20261101T000000-x-5 "$rc" c20261101T000000-x-6 "$rc"
  [ "$(rpfiled)" = 0 ] || fail "blocks stopped at a dollar limit filed a repeat issue: $(cat "$STUB/filed")"
  rpblocks c20261101T000000-x-7 "$ro" c20261101T000000-x-8 "$ro" c20261101T000000-x-9 "$ro"
  [ "$(rpfiled)" = 1 ] && jq -e '.title | startswith("Repeated block: build: other cause: stopped at the dollar ")' "$STUB/filed" >/dev/null \
    || fail "three non-dollar-limit blocks that mention the phrase later did not file one repeat issue: $(cat "$STUB/filed" 2>&1)"
}

# A card stopped at a dollar limit (USDSTOPAT, usdstop(), lib/records.sh) waits for the owner to raise the limit or
# retry with --usd: it is no engine fault. Bug it catches (#4696): repeatfile() did not leave out USDSTOPAT, so three
# cards stopped in the same step filed a repeat issue such as "fix: stopped at the dollar limit of issue N: its cards
# have " that no engine fix could close. A reason that mentions the text only after another prefix still counts.
t_repeatusdstop() {
  setup '[]'
  echo OPEN > "$STUB/state"
  rpblocks \
    c20261101T000000-x-1 'fix: stopped at the dollar limit of issue #10: its cards have $0.34 of $50 left, less than the $1 a session needs' \
    c20261101T000000-x-2 'fix: stopped at the dollar limit of issue #11: its cards have $0.20 of $25 left, less than the $1 a session needs' \
    c20261101T000000-x-3 'fix: stopped at the dollar limit of issue #12: its cards have $0.50 of $30 left, less than the $1 a session needs' \
    c20261101T000000-x-4 'build: stopped at the dollar limit of the card: it spent $12 of $10' \
    c20261101T000000-x-5 'build: stopped at the dollar limit of the card: it spent $11 of $10' \
    c20261101T000000-x-6 'build: stopped at the dollar limit of the card: it spent $10 of $10' \
    c20261101T000000-x-7 'rebase: stopped at the dollar limit of issue #13 (raised for this issue): its cards spent $40 of $40' \
    c20261101T000000-x-8 'rebase: stopped at the dollar limit of issue #14 (raised for this issue): its cards spent $35 of $35' \
    c20261101T000000-x-9 'rebase: stopped at the dollar limit of issue #15 (raised for this issue): its cards spent $30 of $30' \
    c20261101T000000-x-10 'stopped at the dollar limit of the card: it spent $10 of $10' \
    c20261101T000000-x-11 'stopped at the dollar limit of the card: it spent $10 of $10' \
    c20261101T000000-x-12 'stopped at the dollar limit of the card: it spent $10 of $10'
  [ "$(rpfiled)" = 0 ] && [ ! -e "$ST/repeats.json" ] \
    || fail "three blocks stopped at a dollar limit filed a repeat issue: $(cat "$STUB/filed" "$ST/repeats.json" 2>&1)"
  rpblocks \
    c20261101T000000-x-13 'fix: other error: stopped at the dollar limit of issue #16' \
    c20261101T000000-x-14 'fix: other error: stopped at the dollar limit of issue #17' \
    c20261101T000000-x-15 'fix: other error: stopped at the dollar limit of issue #18'
  [ "$(rpfiled)" = 1 ] \
    || fail "three blocks with another error before the dollar-limit text filed no repeat issue: $(cat "$STUB/filed" "$T/$CASE/block.out" 2>&1)"
}
