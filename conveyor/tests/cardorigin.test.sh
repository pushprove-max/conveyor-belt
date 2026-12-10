#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the origin each picked line names (cardorigin(), lib/cardlanes.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug it catches (self-heals list): cardorigin() read a slice header of its own, so a GitHub issue whose author opened
# its body with "Follow-up of #2: slice 1 of 2." (no follow-up label, no filing card) was counted a split slice. The
# header is read by sliceby() (lib/grow.sh) on the body's first line, with the follow-up label: #4 is that issue, #5
# a slice as splitfile() files it, #6 the same header with no label, #7 a slice header after the first line (a quote),
# with the label, so a review follow-up, and an entry labelled "Split part of #3" stays a split slice.
t_cardoriginslice() {
  ( eval "$(grep '^LANE' "$SRC/lib/control.sh")"; . "$SRC/lib/cardlanes.sh" || exit 1
    h='Follow-up of #2: slice 1 of 2. Conveyor card c20261101T000000-p-2 split #2 under the rule Split large issues.'
    jq -nc --arg fu conveyor-followup --arg h "$h" "$CARDKIND"'[{number: 4, body: "Follow-up of #2: slice 1 of 2.\n\nDo it."},
      {number: 5, labels: [{name: "conveyor-followup"}], body: "\($h)\n\nDo it."}, {number: 6, body: $h},
      {number: 7, labels: [{name: "conveyor-followup"}], body: "Fix it.\n\($h)"}, {label: "Split part of #3", labels: ["conveyor-followup"]}]
      | map(cardorigin($fu))' ) > "$T/$CASE/got" 2>&1
  [ "$(cat "$T/$CASE/got")" = '["github-issue","split-slice","github-issue","review-followup","split-slice"]' ] \
    || fail "the origins of #4 (header, no label), #5 (a slice), #6 (full header, no label), #7 (label, header on line 2) and a split part were $(cat "$T/$CASE/got")"
}
