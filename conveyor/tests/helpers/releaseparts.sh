# SPDX-License-Identifier: Apache-2.0
# Case helpers from releaseparts.test.sh that other case files use too: each file that uses one sources this file.

# A stand-in run under way for `release-run stop`: a process whose command line names conveyor.sh, as releasestop()
# requires of the record's pid, sleeping until the stop ends it, and its record (version 1.1.0) with the jq <changes>
# made to it. Its pid is in FAKE.
fakerun() { # [<jq changes>]
  ( exec -a "bash conveyor.sh release-run 1.1.0" sleep 60 ) & FAKE=$! # sleep: the stand-in run, ended by the stop
  RUN=$T/$CASE/cards/release/run.json
  mkdir -p "${RUN%/*}" && jq -n --argjson p "$FAKE" '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-01-01T00:00:00Z", ended: null,
    state: "running", sha: null, pid: $p, reasons: [], done: 0, failed: 0} | '"${1:-.}" > "$RUN" || fail "the fixture could not be made"
}
