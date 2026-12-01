#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's status (watch-conveyor.sh --status) of a release made with no suite run (`conveyor.sh release-run skip
# <version> --by <who>`, issue 2070), whose record keeps skipped: {by, at}. Apart from status.test.sh, which is at its
# 600 lines, with the same fixture as status-relnotes.test.sh.
# Bug caught: the status said "last release 9.9.9 released", the same as a release whose suite passed, so the Foreman
# could not tell the owner that the release went out with no suite.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [status-relskip]: $*" >&2; exit 1; }
M=$T/alpha
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/state/foreman
export CONVEYOR_FOREMAN_NOW; CONVEYOR_FOREMAN_NOW=$(jq -n '"2026-12-01T04:00:00Z" | fromdate')
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$M/.conveyor" && git init -q "$M" && echo '{}' > "$M/.conveyor/project.json" \
  && jq -n --arg s "$T/state" --arg m "$M" '{stateDir: $s, records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  || fail "the fixture was not made"
export CONVEYOR_FOREMAN_ASK="cat $T/snap"
# status <skipped>: the status of a snapshot whose last suite is release 9.9.9, released, with that skipped; its output is in OUT.
status() {
  jq -n --argjson k "$1" '{belt: [], queue: {next: [], waiting: []}, open: {held: []},
    suites: [{kind: "release", version: "9.9.9", step: "release", sha: "abcdef0123456789", since: "2026-12-01T03:50:00Z", ended: "2026-12-01T03:51:00Z",
      state: "released", skipped: $k, moved: false, reasons: []}],
    health: {time: "2026-12-01T04:00:00Z", loop: true, gh: true, blocked: [], waiting: [], stuck: [], pushFailingSince: null}}' > "$T/snap" \
    || fail "the snapshot was not made ($1)"
  OUT=$(CONVEYOR_MAIN=$M bash "$SRC/watch-conveyor.sh" --status 2>&1) || fail "the status failed ($1): $OUT"
}
status '{"by": "owner", "at": "2026-12-01T03:51:00Z"}'
grep -qxF 'last release 9.9.9 released without the test suite on abcdef012345 at 2026-12-01T03:51:00Z' <<<"$OUT" \
  || fail "with skipped {by: owner}, the status does not say release 9.9.9 was released without the test suite: $OUT"
for k in null '"owner"'; do
  status "$k"
  grep -qxF 'last release 9.9.9 released on abcdef012345 at 2026-12-01T03:51:00Z' <<<"$OUT" \
    || fail "with skipped $k (no {by, at} record), the status does not show release 9.9.9 as a release with its suite: $OUT"
done
echo "ok [status-relskip]"
