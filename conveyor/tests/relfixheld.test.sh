#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the restart of a red release run once each fix card has landed (relfixes(), lib/fulltest.sh), while
# the commit the suite would run on (relhead(), lib/push.sh: here the remote's main) does not hold a landed fix's
# commit yet: the hold the release record keeps (held) and the line the loop's log prints.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug (issue 3122): a look of the loop that held the restart of release-prep 1.1.0 for fix #20's commit, which the
# remote did not have yet, wrote no hold and printed nothing, so nobody could tell why the run did not start or that it
# was looked at again. The first look writes held (looks 1, the remote's head, the missing commit), prints the reason
# line with both commit ids and starts no run; once the remote has the commit, the next look starts release-prep, and
# the record has restarted and no held.
t_relfixheld() {
  setup "[$(issue 20 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  local run=$T/$CASE/cards/release/run.json fix hd go
  git -C "$R" commit -q --allow-empty -m 'fix #20' && fix=$(git -C "$R" rev-parse HEAD) && hd=$(git -C "$T/$CASE/origin" rev-parse main) \
    && jq -cn --arg s "$fix" '{card: "c20261119T113000-p-20", issue: 20, step: "landed", time: "2026-11-19T12:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl" \
    && mkdir -p "${run%/*}" && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: []}' > "$run" || fail "the fixture could not be made"
  # The start of the run, `bash conveyor.sh release-run prep 1.1.0` (relfixgo()), noted and not run: the case checks
  # that the look starts it, not release-prep itself.
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  # The release limit's read (`relfixes record`) before the loop's first look writes all fixes landed: it must leave
  # held null, not missing, as the watcher reads a record with no held as an older engine's and wakes at once.
  fx_in "$go record"
  [ "$RC" = 0 ] && ! [ -e "$STUB/release-run" ] && jq -e 'has("held") and .held == null and .fixes[0].state == "landed"' "$run" > /dev/null \
    || fail "relfixes record (exit $RC) started a run, or left the record with no held: null: $(cat "$run" "$T/$CASE/run.out" 2>/dev/null)"
  fx_in "$go"
  [ "$RC" = 0 ] && ! [ -e "$STUB/release-run" ] \
    && jq -e --arg h "$hd" --arg s "$fix" '.restarted == null and .held == {reason: "commit", head: $h, missing: [$s], looks: 1}' "$run" > /dev/null \
    && grep -qF "conveyor: release-prep 1.1.0 does not start again yet: the commit the suite would run on (${hd:0:12}) does not hold #20 (${fix:0:12}); looked at again in 60 s" "$T/$CASE/run.out" \
    || fail "with fix #20's commit $fix not on the remote ($hd), the look (exit $RC) started a run, or the record's held or the log line is wrong: $(cat "$run" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
  git -C "$R" push -q origin main || fail "main could not be pushed to the case's origin"
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '(.restarted | type) == "string" and has("held") == false' "$run" > /dev/null \
    || fail "with fix #20's commit on the remote, the next look (exit $RC) did not start release-prep 1.1.0, or the record kept held or has no restarted: $(cat "$run" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}
