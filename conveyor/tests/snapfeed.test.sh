#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the kept snapshot (commands/snapshot.sh) when the `watch` feed folder a call names (CONVEYOR_GITHUB)
# does not exist: a one-time build reads its own feed (snapgh), and a background writer ends.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The fixture (snapkept_setup, snapkept_quiet, snapkept_line, snapkept_new), the build's pause hook (snapkept_hook),
# the writers' pipes and the held stub are in helpers/snapkept.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapkept.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# Bug (#2214): a call with CONVEYOR_GITHUB naming a removed watch feed built the kept snapshot from that folder: no
# ghreach file there read as GitHub not reached, and the Foreman was woken with "GitHub not reached" while gh answered.
# Such a call builds as a call with no feed: ghReached follows the snapshot's own feed (snapgh), true while the stub's
# gh answers and false once its gh auth status times out ($STUB/unreached).
t_snapfeedgone() {
  local gone=$T/$CASE/gone
  setup "[$(issue 1 2026-11-01)]"; mkdir -p "$ST"
  [ "$(CONVEYOR_GITHUB=$gone loop snapshot --fresh | jq -c '.health.ghReached')" = true ] \
    || fail "a call with a removed feed ($gone) said GitHub not reached: snapgh/ghreach $(cat "$ST/snapgh/ghreach" 2>&1)"
  [ "$(jq -c '.health.ghReached' "$ST/snapshot.json")" = true ] || fail "the kept snapshot of a call with a removed feed says GitHub not reached"
  : > "$STUB/unreached"
  [ "$(CONVEYOR_GITHUB=$gone loop snapshot --fresh | jq -c '.health.ghReached')" = false ] \
    || fail "a call with a removed feed ($gone) did not follow snapgh/ghreach once gh auth status timed out: $(cat "$ST/snapgh/ghreach" 2>&1)"
  [ ! -e "$gone" ] || fail "a call with a removed feed made the feed folder $gone"
}

# Bug (#2214): a background writer started with a watch feed kept building from it after the folder was removed, each
# build with ghReached false. Its first build is held (the hook, at its pause point copied) while the case removes the
# feed and adds c9 to the records, an input change that makes the writer build again. A build that was still running when the feed was
# removed can have read it after the removal (in use, watch.py can remove it before health reads ghreach), so it is not
# put in place: the kept snapshot stays as it was before the removal, and the writer ends with no second build.
# Run with both builds (snapboth and snaploop, helpers/snapboth.sh).
t_snapfeedwriter() { snapboth snapfeedwritercase; }
snapfeedwritercase() {
  local g=$T/$CASE/github
  snapkept_setup; mkdir -p "$g" && loop github "$g" || fail "the feed folder could not be filled"
  snapkept_quiet 20; snapkept_line c8 3 picked ok 05 '{"title": "eight"}' >> "$ST/cards.jsonl"
  cp "$ST/snapshot.json" "$T/$CASE/before.json" || fail "the kept snapshot could not be copied"
  snapkept_hook "echo build >> '$T/$CASE/builds'; $(snapkept_hold build)"
  # The real command: the writer is the background process a reader starts, and the feed goes while it runs.
  snapkept_pipe writers
  CONVEYOR_GITHUB=$g CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot > /dev/null 7> "$T/$CASE/writers.pipe" || fail "the reader exited non-zero"
  ev_wait build_held || fail "the writer's first build did not begin"
  rm -rf "$g" && snapkept_new || fail "the feed could not be removed"
  ev_signal build_go; snapkept_ended writers
  [ "$(wc -l < "$T/$CASE/builds")" = 1 ] || fail "the writer built $(wc -l < "$T/$CASE/builds") times, not once, after its feed $g was removed"
  cmp -s "$T/$CASE/before.json" "$ST/snapshot.json" \
    || fail "the writer put a snapshot in place after its feed $g was removed: $(jq -c '{belt: [.belt[].card], ghReached: .health.ghReached}' "$ST/snapshot.json")"
}

# Bug (#2214 follow-up): watch.py removes its feed with shutil.rmtree, which removes the files first and the folder
# last. A build that read the feed once ghreach was gone (ghReached false) still found the folder when it ended, and
# the writer put that build in place. Here the held build's feed loses its files and keeps its folder, the point inside
# that removal: the build is not put in place, and the kept snapshot stays as it was. Run with both builds (snapboth).
t_snapfeedfiles() { snapboth snapfeedfilescase; }
snapfeedfilescase() {
  local g=$T/$CASE/github
  snapkept_setup; mkdir -p "$g" && loop github "$g" || fail "the feed folder could not be filled"
  snapkept_quiet 20; snapkept_line c8 3 picked ok 05 '{"title": "eight"}' >> "$ST/cards.jsonl"
  cp "$ST/snapshot.json" "$T/$CASE/before.json" || fail "the kept snapshot could not be copied"
  snapkept_hook "echo build >> '$T/$CASE/builds'; $(snapkept_hold build)"
  # The real command: the writer is the background process a reader starts, and the feed's files go while it runs.
  snapkept_pipe writers
  CONVEYOR_GITHUB=$g CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot > /dev/null 7> "$T/$CASE/writers.pipe" || fail "the reader exited non-zero"
  ev_wait build_held || fail "the writer's first build did not begin"
  rm -f "$g"/* && [ -d "$g" ] || fail "the feed's files could not be removed with the folder left"
  ev_signal build_go; snapkept_ended writers
  [ "$(wc -l < "$T/$CASE/builds")" = 1 ] || fail "the writer built $(wc -l < "$T/$CASE/builds") times, not once, after its feed $g lost its files"
  cmp -s "$T/$CASE/before.json" "$ST/snapshot.json" \
    || fail "the writer put a snapshot in place after its feed $g lost its files (the folder left): $(jq -c '{belt: [.belt[].card], ghReached: .health.ghReached}' "$ST/snapshot.json")"
}
