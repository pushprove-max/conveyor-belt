#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: cardorigin() (lib/cardlanes.sh) on each shape of issue, entry and picked line that the pickers give it.
# The origins the pickers write on their picked lines, with the lanes off, are cardorigin.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs: a GitHub slice issue with the follow-up label counted as review-followup (the label read before the body); a
# body that names a slice below its first line counted as a slice; a split part with no GitHub issue counted as
# review-followup or other; a release fix or a main-red card with no GitHub issue counted as other; a self-heals batch,
# a land-branch card tied to an issue or a Tests page card counted as github-issue; an empty or label-less shape failed.
t_pickoriginshapes() {
  eval "$(grep '^LANE' "$SRC/lib/control.sh")"; . "$SRC/lib/cardlanes.sh"
  local got want='["other","github-issue","split-slice","review-followup","review-followup","review-followup","split-slice","split-slice","release-fix","release-fix","main-red","other","other","other","other"]'
  got=$(jq -nc --arg fu conveyor-followup "$CARDKIND"'[{}, {number: 3, labels: [{name: "bug"}]},
    {number: 5, body: "Follow-up of #2: slice 1 of 2. Conveyor card c1 split #2.\n\nDo it.", labels: [{name: "conveyor-followup"}]},
    {number: 6, body: "Do it.\n\nFollow-up of #2: slice 1 of 2.", labels: [{name: "conveyor-followup"}]},
    {number: 7, labels: [{name: "conveyor-followup"}, {name: "bug"}]}, {label: "Review follow-up of #4", labels: ["conveyor-followup"]},
    {label: "Split part of #4", labels: ["conveyor-followup"]}, {label: "Split part of #4"},
    {number: 8, body: "Fix it.\n\nRelease fix: 1.2.0"}, {body: "Fix it.\n\nRelease fix: 1.2.0"}, {mainRed: "abc"},
    {label: "Self-heals batch: area:engine"}, {branch: "b", number: 9}, {file: "a.test.sh"}, {title: "x", labels: null}]
    | map(cardorigin($fu))')
  [ "$got" = "$want" ] || fail "the origins were $got, not $want"
}
