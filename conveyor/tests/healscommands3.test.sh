#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine/commands, each through `conveyor.sh snapshot` (commands/snapshot.sh):
# the map file a failed build read, and the step a split card that filed its slices has begun (done.step) in a fresh
# build. (healscommands2.test.sh holds the batch's first cases.)
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh" # keptline()

# Review finding of entry h3164f5c29698. Bug it catches: a build wrote its record of the map file the project keeps
# itself (KEPTMAP: the path, and 1 or 0 for there or not) before it ran, so one that failed after the map was removed
# left the old snapshot, which still shows the map, with a record that the map was gone: snapinputs() then counted the
# removal as unchanged. The record must stay the kept build's. The build fails as in t_recsetasidefail: its pause hook
# (CONVEYOR_SNAP_HOOK, at health) removes its watch feed folder.
t_hc3mapfailed() {
  local f=$T/$CASE/feed s
  setup '[]'
  tune '.test.map = "own-map.json"'
  echo '{}' > "$R/own-map.json" || fail "the map could not be written"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  s=$(cat "$ST/snapshot.json.map" 2>&1)
  [ "$s" = "$R/own-map.json"$'\n'1 ] || fail "the kept build's map record is not the map, there: $s"
  rm "$R/own-map.json" || fail "the map could not be removed"
  mkdir -p "$f" && loop github "$f" || fail "the feed could not be read"
  printf '#!/bin/sh\n[ "$1" != health ] || rm -rf "%s"\n' "$f" > "$T/$CASE/hook" && chmod +x "$T/$CASE/hook" || fail "the hook could not be written"
  ! CONVEYOR_GITHUB=$f CONVEYOR_SNAP_HOOK=$T/$CASE/hook loop snapshot --fresh > /dev/null 2>&1 || fail "the build with its feed removed did not fail"
  s=$(cat "$ST/snapshot.json.map" 2>&1)
  [ "$s" = "$R/own-map.json"$'\n'1 ] || fail "a failed build since the map was removed changed the kept build's map record to: $s"
}

# Review finding of entry h0fabb44ed2d3. Bug it catches: a fresh build's row log keeps no split line's split
# (rowsview.logline()), and begun() (pylib/snapshot/snapbelt.py) read only the log, so a split card that filed its
# slices and has not closed got done.step null, and Stop now counted it as put back though halt() (lib/run.sh) keeps
# it running.
t_hc3splitfresh() {
  local c=c20261117T100000-r-7 s
  setup '[]'
  keptline "$c" 7 picked 2026-11-17T10:00:00Z
  keptline "$c" 7 start 2026-11-17T10:01:00Z '{"of": "file"}'
  keptline "$c" 7 split 2026-11-17T10:02:00Z '{"result": "split", "split": {"hash": "h", "mode": "on", "verdict": "split", "why": "two parts",
    "size": {"areas": 2, "chars": 1, "doneWhen": 2, "files": 2}, "filed": [12, 13]}}'
  s=$(loop snapshot --fresh 2> "$T/$CASE/snap.err") || fail "no snapshot: $(cat "$T/$CASE/snap.err")"
  [ ! -s "$ST/quarantined.jsonl" ] || fail "the record check set a line aside: $(cat "$ST/quarantined.jsonl")"
  s=$(jq -c --arg c "$c" '[.belt[] | select(.card == $c) | .done.step]' <<<"$s")
  [ "$s" = '["file"]' ] || fail "$c, its slices filed and not yet closed: its freshly built row's done.step is $s"
}
