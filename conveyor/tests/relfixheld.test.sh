#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the restart of a red release run once each fix card has landed (relfixes(), lib/fulltest.sh), while
# the commit the suite would run on (relhead(), lib/push.sh: here the remote's main) does not hold a landed fix's
# commit yet: the hold the release record keeps (held) and the line the loop's log prints. And the kind of run the
# restart starts: a full release-run again when a full one (its record's full) failed, else release-run prep. A record
# whose wait the owner stopped is read only while a listed fix can still land. And when a red suite fails release prep.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaselimit.sh"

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
  go='IDLE=5; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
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

# Issue 3169. Bug it catches: once the fix cards of a red run that a full `release-run 1.1.0` started had all landed,
# the restart ran `release-run prep 1.1.0`, the suite alone, and nothing was released until the owner ordered the
# release again. With full in the red record, the look starts `release-run 1.1.0` (the suite, then the release), with
# no --anyway, by "fixes landed". The file's other case (t_relfixheld, a record with no full) starts prep.
t_relfixfull() {
  setup "[$(issue 20 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  local run=$T/$CASE/cards/release/run.json fix
  git -C "$R" commit -q --allow-empty -m 'fix #20' && git -C "$R" push -q origin main && fix=$(git -C "$R" rev-parse HEAD) \
    && jq -cn --arg s "$fix" '{card: "c20261119T113000-p-20", issue: 20, step: "landed", time: "2026-11-19T12:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl" \
    && mkdir -p "${run%/*}" && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: [], full: true}' > "$run" || fail "the fixture could not be made"
  # The start of the run noted with what started it, and not run: the case checks the command the look gives.
  fx_in 'IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s|%s\n" "${*:2}" "${CONVEYOR_RELEASE_BY:-}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run 1.1.0|fixes landed' ] \
    && grep -qF 'release-prep 1.1.0 starts again, then release 1.1.0 once its suite passes' "$T/$CASE/run.out" \
    || fail "a red record of a full release-run (full: true), its fix landed and pushed, did not start release-run 1.1.0 by fixes landed (exit $RC): $(cat "$STUB/release-run" "$T/$CASE/run.out" 2>/dev/null)"
}

# Bugs it catches: once the owner stopped the wait of red release-prep 1.1.0 (waitStopped), each look of the loop (every
# UPKEEPGAP seconds) still asked GitHub for the fix issues though no listed fix could land: #20 landed, or #20 closed (as a
# deleted fix issue is kept) with no card on the belt. And a look that skipped a closed #20 whose card was still on the
# belt, so the Board never showed it land. The gh stub refuses every read (its rate limit): a look that asks nothing
# ends 0 with no line that the fixes could not be read; a look that reads fails and says so.
t_relfixstopped() {
  setup '[]'
  local run=$T/$CASE/cards/release/run.json st
  echo 4102444800 > "$STUB/ratelimit" && mkdir -p "${run%/*}" || fail "the fixture could not be made"
  for st in landed closed open belt; do
    # belt: #20 closed, its card still on the belt (built, not landed).
    [ "$st" != belt ] || jq -cn '{card: "c20261119T113000-p-20", issue: 20, step: "build", time: "2026-11-19T12:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl" || fail "the card record could not be written"
    jq -n --arg st "${st/belt/closed}" '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: [], waitStopped: "2026-11-19T11:00:00Z", fixes: [{issue: 20, state: $st}], fixesRead: 1}' > "$run" \
      || fail "the record could not be written"
    fx_in 'IDLE=60; cd "$R" && relfixes'
    case $st in
      landed|closed) [ "$RC" = 0 ] && ! grep -q 'could not be read' "$T/$CASE/run.out" \
        || fail "a stopped record whose one fix #20 is $st with no card on the belt was read from GitHub again (exit $RC): $(cat "$T/$CASE/run.out")" ;;
      # A filter that fails (jq: error) also reads: not the check the case is for.
      *) [ "$RC" = 1 ] && grep -q 'could not be read' "$T/$CASE/run.out" && ! grep -q '^jq: ' "$T/$CASE/run.out" \
        || fail "a stopped record whose fix #20 can still land ($st) was not read from GitHub (exit $RC): $(cat "$T/$CASE/run.out")" ;;
    esac
  done
}

# Bug it catches: once the owner stopped the wait of red release-prep 1.1.0, fix #20 stored closed, the card of #20
# landed and so left the belt; the next look skipped the read before it wrote landed, and the record (and the Board)
# kept #20 closed for good. The look reads it once more and writes #20 landed, and the stopped run does not restart.
t_relfixstoppedland() {
  setup "[$(issue 20 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  local run=$T/$CASE/cards/release/run.json
  jq -cn '{card: "c20261119T113000-p-20", issue: 20, step: "landed", time: "2026-11-19T12:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: "", reason: "", product: false}' >> "$ST/cards.jsonl" \
    && mkdir -p "${run%/*}" && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: [], waitStopped: "2026-11-19T11:00:00Z", fixes: [{issue: 20, state: "closed"}], fixesRead: 1}' > "$run" \
    || fail "the fixture could not be made"
  fx_in 'IDLE=60; cd "$R" && relfixes'
  [ "$RC" = 0 ] && jq -e '.fixes == [{issue: 20, state: "landed"}] and .restarted == null' "$run" > /dev/null \
    || fail "a stopped record whose fix #20 landed after the stop still did not store #20 landed (exit $RC): $(cat "$run" "$T/$CASE/run.out" 2>/dev/null)"
}

# Self-heals entry h6f7394e60fae. Bug it catches: once a stopped release's fixes are all stored as landed, every idle
# poll of relfixes() still read stdb cards and endedrecs() and ran onbelt before returning. When all fixes are already
# landed, relfixes() must return 0 without calling endedrecs() or reading cards.
t_relfixstoppednoarchive() {
  setup '[]'
  local run=$T/$CASE/cards/release/run.json
  mkdir -p "${run%/*}" && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
    state: "failed", restarted: null, sha: "abc", reasons: [], waitStopped: "2026-11-19T11:00:00Z", fixes: [{issue: 20, state: "landed"}], fixesRead: 1}' > "$run" \
    || fail "the fixture could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'IDLE=60
    endedrecs() { echo ended >> "$T/$CASE/reads"; }
    eval "real_$(declare -f stdb)"; stdb() { echo stdb >> "$T/$CASE/reads"; real_stdb "$@"; }
    cd "$R" && relfixes'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/reads" ] \
    || fail "relfixes() on a stopped release with all fixes landed still read records or archive (exit $RC, reads: $(cat "$T/$CASE/reads" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3169. Bug it catches: the record of a run did not say whether a full `release-run` or `release-run prep`
# started it, so the restart after its fix cards could not tell an ordered release from the suite alone. A full run's
# record has full: true; a prep run's has no full key.
t_relfullrec() {
  setup '[]'
  local run=$T/$CASE/cards/release/run.json lock=$T/$CASE/cards/release/lock
  tune '.test.full = "exit 1"' # a red suite: no release runs after it
  # The real command, not a direct call: the mark goes from releasego() to relstart() in another process, through the
  # environment, which no call of one function shows. The run goes on detached, holding the release lock to its end
  # (releasego()): taking the lock is the barrier for the end of the run, whose record relstart() writes.
  loop release-run 9.9.9 > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    && jq -e '.step == "release-prep" and .state == "failed" and .full == true' "$run" > /dev/null || fail "release-run 9.9.9 wrote no full: true in its record: $(cat "$run" "$T/$CASE/out" "${run%/*}/run.log" 2>/dev/null)"
  loop release-run prep 9.9.9 > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    && jq -e '.step == "release-prep" and has("full") == false' "$run" > /dev/null || fail "release-run prep 9.9.9 wrote a full key in its record: $(cat "$run" "$T/$CASE/out" 2>/dev/null)"
}

# Review E2 of self-heals list h15e6b5edc48d. Bug it catches: release prep passed a suite when every failed case was
# judged flaky, though a file of the run never started (skip.test, `-- notrun`). Its record is failed.
t_relprepnotrun() {
  setup '[]'
  local run=$T/$CASE/cards/release/run.json lock=$T/$CASE/cards/release/lock
  ftflakynotrun
  # The real command, as t_relfullrec runs it: release prep goes on detached, holding the release lock to its end, so
  # taking the lock is the barrier for the end of the run, whose record it writes.
  loop release-run prep 9.9.9 > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    && jq -e '.step == "release-prep" and .state == "failed" and .suiteResult == "failed"' "$run" > /dev/null \
    || fail "release prep with skip.test not run and its only failed case flaky did not fail: $(cat "$run" "$T/$CASE/out" "${run%/*}/run.log" 2>/dev/null)"
}

# Issue 3784 (D1). Bug it catches: relsuite() had no rc = 124 guard, so when test.full timed out partway through and
# testfails() emitted timeout.file/stopped without notRun, fulljudge() reran the killed file; if it passed alone,
# relsuite() promoted the timed-out suite to green, posted success, and let releasego() run release <v>.
t_relpreptimeout() {
  local lock=$T/$CASE/cards/release/lock wh=$T/$CASE/cards/suite-runs.jsonl
  runsetup '
    log=$CONVEYOR_TEST_LOG/run.log
    if [ -n "${CONVEYOR_TEST_RERUN:-}" ]; then echo rerun >> "$STUB/reruns"; echo "== slow.test" | tee -a "$log"; echo "ok slow"; echo "-- ok slow.test" >> "$log"; exit 0; fi
    printf "%s\n" "TESTRUN files=2" "== slow.test" | tee -a "$log"
    exit 124'
  # The real command runs release-prep then release only if release-prep passed, holding the release lock to its end.
  loop release-run 1.1.0 > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    || fail "release-run 1.1.0 did not start or finish (exit $?): $(cat "$T/$CASE/out" "${RUN%/*}/run.log" 2>/dev/null)"
  jq -e '.step == "release-prep" and .state == "failed" and .suiteResult == "failed" and (.alone | length > 0 and all(.[]; .verdict == "cut" and .runs == []))' "$RUN" > /dev/null \
    || fail "timed-out release-prep did not fail with cut verdicts and no reruns: $(cat "$RUN" "${RUN%/*}/run.log" 2>/dev/null)"
  [ ! -e "$STUB/reruns" ] \
    || fail "timed-out release-prep reran the killed file instead of cutting: $(cat "$STUB/reruns" "${RUN%/*}/run.log" 2>/dev/null)"
  grep -q 'state=failure' "$STUB/gh-calls" && ! grep -q 'state=success' "$STUB/gh-calls" \
    || fail "timed-out release-prep did not post failure status (or posted success): $(cat "$STUB/gh-calls" 2>/dev/null)"
  ! grep -q '^release ' "$STUB/gh-calls" && [ "$(git -C "$T/$CASE/origin" tag -l)" = v1.0.0 ] \
    || fail "timed-out release-prep triggered release 1.1.0: $(cat "$STUB/gh-calls" 2>/dev/null) $(git -C "$T/$CASE/origin" tag -l)"
  jq -se 'any(.[]; .kind == "release" and .version == "1.1.0" and .state == "stopped")' "$wh" > /dev/null \
    || fail "timed-out release-prep did not record a stopped line in suite-runs.jsonl: $(cat "$wh" 2>/dev/null)"
}

# Issue 3784 (D1). Bug it catches: relsuite() promoted an incomplete suite run (files.done < files.of) to green when
# exit 1's failed case passed rerun alone, and allowed an exit 0 run with files.done < files.of to pass.
t_relprepincomplete() {
  local lock=$T/$CASE/cards/release/lock
  runsetup '
    log=$CONVEYOR_TEST_LOG/run.log
    if [ -n "${CONVEYOR_TEST_RERUN:-}" ]; then echo "== flaky.test" | tee -a "$log"; echo "ok flips"; echo "-- ok flaky.test" >> "$log"; exit 0; fi
    printf "%s\n" "TESTRUN files=2" "== flaky.test" "FAIL [flips]: at random" "-- FAIL flaky.test" | tee -a "$log"
    exit 1'
  # Real release-run: verifies failure status, run record, and that release 1.1.0 is not triggered.
  loop release-run 1.1.0 > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    || fail "release-run 1.1.0 (exit 1 incomplete) did not finish: $(cat "$T/$CASE/out" "${RUN%/*}/run.log" 2>/dev/null)"
  jq -e '.step == "release-prep" and .state == "failed" and .suiteResult == "failed"' "$RUN" > /dev/null \
    && grep -q 'the suite was not promoted to green: files ended: 1 of 2' "${RUN%/*}/run.log" \
    && grep -q 'state=failure' "$STUB/gh-calls" && ! grep -q 'state=success' "$STUB/gh-calls" \
    && ! grep -q '^release ' "$STUB/gh-calls" \
    || fail "incomplete exit-1 suite with flaky failure was promoted or triggered release: $(cat "$RUN" "${RUN%/*}/run.log" "$STUB/gh-calls" 2>/dev/null)"
  # Exit 0 with only 1 of 2 files ended must also fail and post failure.
  rm -f "$STUB/gh-calls" "$STUB/statuses"
  printf '%s\n' 'git rev-parse HEAD > "$STUB/full-at"' 'log=$CONVEYOR_TEST_LOG/run.log' \
    'printf "%s\n" "TESTRUN files=2" "== a.test" "-- ok a.test" | tee -a "$log"' 'exit 0' > "$STUB/full-cmd"
  loop release-run 1.1.0 > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    || fail "release-run 1.1.0 (exit 0 incomplete) did not finish: $(cat "$T/$CASE/out" "${RUN%/*}/run.log" 2>/dev/null)"
  jq -e '.step == "release-prep" and .state == "failed" and .suiteResult == "failed"' "$RUN" > /dev/null \
    && grep -q 'the suite exited 0 after only 1 of 2 files; it is not a pass' "${RUN%/*}/run.log" \
    && grep -q 'state=failure' "$STUB/gh-calls" && ! grep -q 'state=success' "$STUB/gh-calls" \
    && ! grep -q '^release ' "$STUB/gh-calls" \
    || fail "incomplete exit-0 suite passed or triggered release: $(cat "$RUN" "${RUN%/*}/run.log" "$STUB/gh-calls" 2>/dev/null)"
}

# Issue 3685. Bug it catches: under rules.pushbatch: true with pushbatchwhen unmet, pushturn() held landed fix commits
# of a failed release-prep behind PUSHBATCHWAIT instead of pushing them immediately, deadlocking relfixes(). Also checks
# that open fixes, waitStopped, restarted, unreadable run.json, rules.push: false, and fixes already at origin do not
# bypass pushbatch, while both archived issue fixes (endedrecs()) and no-issue card fixes (.ids) do.
t_relfixpushbatch() {
  setup "[$(issue 20 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  local run=$T/$CASE/cards/release/run.json c_fix=c20261119T113000-p-0 c_run=c20261119T113100-p-0 fix20 fixc other go turn
  tune '.test.fileCommand = "true"'
  loop control rules push=on pushbatch=on pushbatchwhen=5 > /dev/null || fail "control rules pushbatch=on failed"
  mkdir -p "${run%/*}" "$ST/testactions" "$ST/archive" \
    && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: []}' > "$run" \
    && jq -n --arg f "$c_fix" '{cards: [
      {file: null, label: "Release fix", labels: [], parent: null, title: "Fix card", body: "Fix it.\n\nRelease fix: 1.1.0", time: "2026-11-19T11:30:00Z", id: $f, card: null, held: false}]}' \
      > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  # Land fix #20 on local main while c_fix is still open; pushturn() must still hold for pushbatchwhen=5.
  echo fix20 > "$R/f20.txt" && git -C "$R" add -A && git -C "$R" commit -qm 'fix #20' && fix20=$(git -C "$R" rev-parse HEAD) \
    && jq -cn --arg s "$fix20" '{card: "c20261119T112000-p-20", issue: 20, step: "landed", time: "2026-11-19T11:25:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl" || fail "fix #20 could not be landed"
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  turn='cd "$R"; nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600; pushturn; [ -z "$pusher" ] || wait "$pusher"; jq -r .held "$PUSHWAIT"' # wait: pushturn starts push() in the background; wait for it before reading PUSHWAIT and origin
  fx_in "$go record"
  [ "$RC" = 0 ] && jq -e '.fixes | length == 2 and any(.[]; .state == "open")' "$run" > /dev/null \
    || fail "relfixes record did not list both fixes with one open (exit $RC): $(cat "$run" "$T/$CASE/run.out" 2>/dev/null)"
  fx_in "$turn"
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'the rule Push after a combined test run holds the push until its run is due (pushbatchwhen)' ] \
    && ! git -C "$T/$CASE/origin" merge-base --is-ancestor "$fix20" main 2>/dev/null \
    || fail "pushturn did not hold behind pushbatch while c_fix was still open (exit $RC): $(cat "$T/$CASE/run.out")"
  # Move #20's landed line to ended.jsonl (exercising endedrecs()) and land c_fix under a distinct card id c_run (exercising .ids).
  mv -f "$ST/cards.jsonl" "$ST/archive/ended.jsonl" && : > "$ST/cards.jsonl" \
    && echo fixc > "$R/fc.txt" && git -C "$R" add -A && git -C "$R" commit -qm 'fix card' && fixc=$(git -C "$R" rev-parse HEAD) \
    && jq -cn --arg f "$c_run" --arg s "$fixc" '{card: $f, issue: 0, step: "picked", time: "2026-11-19T11:31:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""},
      {card: $f, issue: 0, step: "landed", time: "2026-11-19T11:35:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl" \
    && jq -c --arg f "$c_fix" --arg r "$c_run" '.cards |= map(if .id == $f then .card = $r else . end)' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" \
    && mv -f "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "c_fix could not be landed"
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .held.reason == "commit" and all(.fixes[]; .state == "landed")' "$run" > /dev/null \
    || fail "relfixes did not record all fixes landed and hold for commit (exit $RC): $(cat "$run" "$T/$CASE/run.out" 2>/dev/null)"
  # Prove both recorded-fixes matching paths independently of live TACARDS (archived .issue via endedrecs(), and
  # no-issue .ids in live cards.jsonl) plus guard checks (waitStopped, restarted, empty fixes with no live TACARDS
  # fixes, malformed run.json). Live TACARDS with stale .fixes is covered by t_relfixpushbatchlive (#3697).
  cp "$run" "$run.bak" || fail "could not back up run.json"
  jq '.fixes |= map(select(.issue == 20))' "$run.bak" > "$run"
  fx_in 'cd "$R" && TACARDS=/dev/null pushfixowed'; [ "$RC" = 0 ] || fail "pushfixowed did not match archived issue fix via endedrecs()"
  jq '.fixes |= map(select(.issue == null))' "$run.bak" > "$run"
  fx_in 'cd "$R" && TACARDS=/dev/null pushfixowed'; [ "$RC" = 0 ] || fail "pushfixowed did not match no-issue fix card via .ids"
  jq '.fixes = []' "$run.bak" > "$run"
  fx_in 'cd "$R" && TACARDS=/dev/null pushfixowed'; [ "$RC" != 0 ] || fail "pushfixowed bypassed pushbatch when .fixes was empty and TACARDS had no fixes"
  jq '.waitStopped = "2026-11-19T11:40:00Z"' "$run.bak" > "$run"
  fx_in 'cd "$R" && pushfixowed'; [ "$RC" != 0 ] || fail "pushfixowed bypassed pushbatch when waitStopped was set"
  jq '.restarted = "2026-11-19T11:40:00Z"' "$run.bak" > "$run"
  fx_in 'cd "$R" && pushfixowed'; [ "$RC" != 0 ] || fail "pushfixowed bypassed pushbatch when restarted was set"
  printf '{broken' > "$run"
  fx_in 'cd "$R" && pushfixowed'; [ "$RC" != 0 ] || fail "pushfixowed bypassed pushbatch on malformed run.json"
  mv -f "$run.bak" "$run" || fail "could not restore run.json"
  # Exception: rules.push: false still waits for the owner to push.
  loop control rules push=off > /dev/null || fail "control rules push=off failed"
  fx_in "$turn"
  ! git -C "$T/$CASE/origin" merge-base --is-ancestor "$fixc" main 2>/dev/null \
    || fail "pushturn pushed while rules.push was off: $(cat "$T/$CASE/run.out")"
  loop control rules push=on > /dev/null || fail "control rules push=on failed"
  # Now pushturn() must bypass pushbatchwhen=5 and push both landed release fixes immediately to origin.
  fx_in "$turn"
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = null ] \
    && git -C "$T/$CASE/origin" merge-base --is-ancestor "$fix20" main 2>/dev/null \
    && git -C "$T/$CASE/origin" merge-base --is-ancestor "$fixc" main 2>/dev/null \
    || fail "pushturn did not push landed release fixes immediately past pushbatchwhen=5 (exit $RC): $(cat "$T/$CASE/run.out")"
  # Once all release fix commits are at origin (even before relfixes marks restarted), an unrelated landing stays held by pushbatch.
  echo other > "$R/other.txt" && git -C "$R" add -A && git -C "$R" commit -qm 'other #30' && other=$(git -C "$R" rev-parse HEAD) \
    && jq -cn --arg s "$other" '{card: "c20261119T115000-p-30", issue: 30, step: "landed", time: "2026-11-19T11:50:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl" || fail "unrelated card could not be landed"
  fx_in "$turn"
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'the rule Push after a combined test run holds the push until its run is due (pushbatchwhen)' ] \
    && ! git -C "$T/$CASE/origin" merge-base --is-ancestor "$other" main 2>/dev/null \
    || fail "pushturn bypassed pushbatch for unrelated landing after all release fixes were already at origin (exit $RC): $(cat "$T/$CASE/run.out")"
  # relfixes() now sees both fix commits at origin/main and restarts release-prep 1.1.0.
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '(.restarted | type) == "string" and has("held") == false' "$run" > /dev/null \
    || fail "relfixes did not restart release-prep 1.1.0 after pushturn pushed the fixes (exit $RC): $(cat "$run" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# Issue 3697. Bugs it catches: (1) when gh issue list --search failed or hit rate limits, relfixes() aborted before
# reading TACARDS even with rules.releaseissues: false and no GitHub fix issues in run.json.fixes, blocking both
# relfixes record and automatic release-run prep restart; (2) when rules.releaseissues is true or run.json.fixes holds
# a GitHub issue, a failing gh issue list must still fail closed and log the exact failing step and stderr; (3) other
# failing steps (such as corrupt TACARDS) must name the failing step instead of a 3-way catch-all.
t_relfixnoissueghfail() {
  setup '[]'
  local run=$T/$CASE/cards/release/run.json c_fix=c20261119T113000-p-0 c_run=c20261119T113100-p-0 fixc go
  echo 4102444800 > "$STUB/ratelimit" \
    && mkdir -p "${run%/*}" "$ST/testactions" \
    && echo fixc > "$R/fc.txt" && git -C "$R" add -A && git -C "$R" commit -qm 'no-issue fix' \
    && git -C "$R" push -q origin main && fixc=$(git -C "$R" rev-parse HEAD) \
    && jq -cn --arg f "$c_run" --arg s "$fixc" '{card: $f, issue: 0, step: "picked", time: "2026-11-19T11:31:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""},
      {card: $f, issue: 0, step: "landed", time: "2026-11-19T11:35:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl" \
    && jq -n --arg f "$c_fix" --arg r "$c_run" '{cards: [
      {file: null, label: "Release fix", labels: [], parent: null, title: "Fix card", body: "Fix it.\n\nRelease fix: 1.1.0", time: "2026-11-19T11:30:00Z", id: $f, card: $r, held: false}]}' \
      > "$ST/testactions/cards.json" \
    && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: []}' > "$run" || fail "the fixture could not be made"
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  # Default rules.releaseissues: true must fail closed and report gh issue list + stderr.
  fx_in "$go"
  [ "$RC" = 1 ] && [ ! -e "$STUB/release-run" ] \
    && grep -qF "could not be read (gh issue list: GraphQL: API rate limit already exceeded for user ID 1.)" "$T/$CASE/run.out" \
    || fail "with rules.releaseissues true under gh rate limit, relfixes did not fail closed naming gh issue list and stderr (exit $RC): $(cat "$T/$CASE/run.out")"
  # With rules.releaseissues: false, if run.json.fixes lists a GitHub issue, relfixes must still fail closed.
  loop control rules releaseissues=off > /dev/null || fail "control rules releaseissues=off failed"
  cp "$run" "$run.base" || fail "could not back up run.json"
  jq '.fixes = [{issue: 20, state: "landed"}]' "$run.base" > "$run"
  fx_in "$go"
  [ "$RC" = 1 ] && [ ! -e "$STUB/release-run" ] \
    && grep -qF "could not be read (gh issue list: GraphQL: API rate limit already exceeded for user ID 1.)" "$T/$CASE/run.out" \
    || fail "with a GitHub issue in run.json.fixes under gh rate limit, relfixes did not fail closed naming gh issue list (exit $RC): $(cat "$T/$CASE/run.out")"
  # Corrupt TACARDS must fail closed naming TACARDS rather than silently skipping no-issue cards.
  cp "$run.base" "$run" && cp "$ST/testactions/cards.json" "$ST/testactions/cards.bak" && printf '{"cards":[' > "$ST/testactions/cards.json" || fail "could not corrupt TACARDS"
  fx_in "$go"
  [ "$RC" = 1 ] && [ ! -e "$STUB/release-run" ] && grep -q 'could not be read (TACARDS:' "$T/$CASE/run.out" \
    || fail "corrupt TACARDS did not fail closed naming TACARDS (exit $RC): $(cat "$T/$CASE/run.out")"
  mv -f "$ST/testactions/cards.bak" "$ST/testactions/cards.json" || fail "could not restore TACARDS"
  # With rules.releaseissues: false and no GitHub issues in run.json.fixes, relfixes record updates .fixes from TACARDS...
  fx_in "$go record"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '(.fixes | length) == 1 and .fixes[0].issue == null and .fixes[0].state == "landed"' "$run" > /dev/null \
    && grep -qF "warning: gh issue list failed for release 1.1.0 (GraphQL: API rate limit already exceeded for user ID 1.)" "$T/$CASE/run.out" \
    || fail "relfixes record with rules.releaseissues false under gh rate limit did not record TACARDS fix landed (exit $RC): $(cat "$run" "$T/$CASE/run.out" 2>/dev/null)"
  # ...and relfixes restarts release-run prep 1.1.0 even while gh issue list stays rate-limited.
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '(.restarted | type) == "string" and has("held") == false and all(.fixes[]; .state == "landed")' "$run" > /dev/null \
    || fail "relfixes with rules.releaseissues false under gh rate limit did not restart release-run prep 1.1.0 (exit $RC): $(cat "$run" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# Issue 3697. Bug it catches: under rules.pushbatch: true with pushbatchwhen unmet, right after a no-issue release fix
# card landed on local main while run.json.fixes was still stale ([] or open), pushfixowed() returned 1 and pushturn()
# held the commit behind PUSHBATCHWAIT instead of pushing immediately. Also checks that an open sibling no-issue fix in
# TACARDS, an open GitHub fix in run.json.fixes, or corrupt TACARDS still holds behind pushbatch.
t_relfixpushbatchlive() {
  setup '[]'
  local run=$T/$CASE/cards/release/run.json c_fix=c20261119T113000-p-0 c_run=c20261119T113100-p-0 c_open=c20261119T113200-p-0 fixc turn
  tune '.test.fileCommand = "true"'
  loop control rules push=on pushbatch=on pushbatchwhen=5 releaseissues=off > /dev/null || fail "control rules failed"
  mkdir -p "${run%/*}" "$ST/testactions" \
    && echo fixc > "$R/fc.txt" && git -C "$R" add -A && git -C "$R" commit -qm 'no-issue fix' && fixc=$(git -C "$R" rev-parse HEAD) \
    && jq -cn --arg f "$c_run" --arg s "$fixc" '{card: $f, issue: 0, step: "picked", time: "2026-11-19T11:31:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""},
      {card: $f, issue: 0, step: "landed", time: "2026-11-19T11:35:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl" \
    && jq -n --arg f "$c_fix" --arg r "$c_run" --arg o "$c_open" '{cards: [
      {file: null, label: "Release fix", labels: [], parent: null, title: "Fix 1", body: "Fix it.\n\nRelease fix: 1.1.0", time: "2026-11-19T11:30:00Z", id: $f, card: $r, held: false},
      {file: null, label: "Release fix", labels: [], parent: null, title: "Fix 2", body: "Fix more.\n\nRelease fix: 1.1.0", time: "2026-11-19T11:32:00Z", id: $o, card: null, held: false}]}' \
      > "$ST/testactions/cards.json" \
    && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: [], fixes: []}' > "$run" || fail "the fixture could not be made"
  turn='cd "$R"; nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600; pushturn; [ -z "$pusher" ] || wait "$pusher"; jq -r .held "$PUSHWAIT"' # wait: pushturn starts push() in the background; wait for it before reading PUSHWAIT and origin
  # While sibling no-issue fix card c_open in TACARDS is still open, pushfixowed must not bypass pushbatch.
  fx_in 'cd "$R" && pushfixowed'; [ "$RC" != 0 ] || fail "pushfixowed bypassed pushbatch while sibling no-issue fix c_open was still open"
  # Remove c_open so c_fix is the only no-issue fix (landed), then check guards before pushing.
  jq -c --arg o "$c_open" '.cards |= map(select(.id != $o))' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" \
    && mv -f "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "could not remove c_open"
  # An open GitHub fix issue recorded in run.json.fixes must still hold behind pushbatch.
  cp "$run" "$run.empty" || fail "could not back up run.json"
  jq '.fixes = [{issue: 20, state: "open"}]' "$run.empty" > "$run"
  fx_in 'cd "$R" && pushfixowed'; [ "$RC" != 0 ] || fail "pushfixowed bypassed pushbatch while run.json.fixes recorded open GitHub fix #20"
  # Corrupt TACARDS must fail closed (not bypass pushbatch).
  cp "$run.empty" "$run" && cp "$ST/testactions/cards.json" "$ST/testactions/cards.bak" && printf '{"cards":[' > "$ST/testactions/cards.json" || fail "could not corrupt TACARDS"
  fx_in 'cd "$R" && pushfixowed'; [ "$RC" != 0 ] || fail "pushfixowed bypassed pushbatch on corrupt TACARDS"
  mv -f "$ST/testactions/cards.bak" "$ST/testactions/cards.json" || fail "could not restore TACARDS"
  # With stale run.json.fixes ([]) and stale open entry both, pushfixowed must return 0.
  fx_in 'cd "$R" && pushfixowed'; [ "$RC" = 0 ] || fail "pushfixowed did not return 0 when run.json.fixes was stale [] and TACARDS fix had landed"
  jq --arg f "$c_fix" '.fixes = [{issue: null, card: $f, ids: [$f], state: "open"}]' "$run.empty" > "$run"
  fx_in 'cd "$R" && pushfixowed'; [ "$RC" = 0 ] || fail "pushfixowed did not return 0 when run.json.fixes was stale open and TACARDS fix had landed"
  # And pushturn() must push fixc immediately to origin/main instead of holding behind PUSHBATCHWAIT.
  fx_in "$turn"
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = null ] \
    && git -C "$T/$CASE/origin" merge-base --is-ancestor "$fixc" main 2>/dev/null \
    || fail "pushturn did not push landed no-issue release fix immediately while run.json.fixes was stale open (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Issue 3824. Bug it catches: onbelt in relfixes() did not exclude step "whole" records, so a failed whole-feature
# review record (whole-3801) with no terminal card step kept busy=true and blocked release-prep auto-restart after all
# release fix cards landed. Also checks that a whole line on an active card does not mark that card finished.
t_relfixwhole() {
  setup "[$(issue 20 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  local run=$T/$CASE/cards/release/run.json fix go
  git -C "$R" commit -q --allow-empty -m 'fix #20' && git -C "$R" push -q origin main && fix=$(git -C "$R" rev-parse HEAD) \
    && jq -cn --arg s "$fix" '{card: "c20261119T113000-p-20", issue: 20, step: "landed", time: "2026-11-19T12:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: $s, reason: "", product: false},
      {card: "whole-3801", issue: 3801, step: "whole", time: "2026-11-19T12:05:00Z", tokens: {claude: 0, codex: 0},
      result: "failed", sha: "", reason: "CLI failed", followups: []},
      {card: "c20261119T121000-p-99", issue: 99, step: "picked", time: "2026-11-19T12:10:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: "", reason: ""},
      {card: "c20261119T121000-p-99", issue: 99, step: "whole", time: "2026-11-19T12:11:00Z", tokens: {claude: 0, codex: 0},
      result: "failed", sha: "", reason: "CLI failed", followups: []}' >> "$ST/cards.jsonl" \
    && mkdir -p "${run%/*}" && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: []}' > "$run" || fail "the fixture could not be made"
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  # An active card that also has a whole line must still keep the belt busy.
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and all(.fixes[]; .state == "landed")' "$run" > /dev/null \
    || fail "relfixes ignored active card c20261119T121000-p-99 that also had a whole line (exit $RC): $(cat "$run" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
  # Remove the active card so only landed fix #20 and failed whole-3801 remain; relfixes must restart release-prep.
  jq -c 'select(.card != "c20261119T121000-p-99")' "$ST/cards.jsonl" > "$ST/cards.new" && mv -f "$ST/cards.new" "$ST/cards.jsonl" || fail "could not rewrite cards.jsonl"
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '(.restarted | type) == "string" and has("held") == false' "$run" > /dev/null \
    || fail "with fix #20 landed and only failed whole-3801 remaining, relfixes (exit $RC) stayed busy or did not restart release-prep 1.1.0: $(cat "$run" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# Issue 3984. Bug it catches: testonce() always called slot_mine() even for a single-command release suite
# (test.fullPerFile not true), pinning it to 1 core with thread caps of 1 regardless of suiteAtOnce in parallel mode.
# Checks parallel (chosen core count, no thread caps, reserveCores respected), serial (1 core, thread caps, cut reason
# names cores), test.fullPerFile true (still 1 core, no false cut note), and a card's own test step (still 1 core).
t_relsuitecores() {
  command -v taskset >/dev/null || return 0
  local lock=$T/$CASE/cards/release/lock log=$T/$CASE/cards/release/run.log usable=() total want gotcaps ncpu host hostbak=''
  local probe='l=$(taskset -cp "$$"); l=${l##*: }; n=0; IFS=, read -ra r <<<"$l"; cs=""
    for x in "${r[@]}"; do for ((i = 10#${x%-*}; i <= 10#${x#*-}; i++)); do cs="$cs $i"; n=$((n + 1)); done; done
    printf "count=%d\ncores=%s\nGOMAXPROCS=%s\nRAYON_NUM_THREADS=%s\nOMP_NUM_THREADS=%s\nOPENBLAS_NUM_THREADS=%s\nUV_THREADPOOL_SIZE=%s\nCONVEYOR_WORKER_THREADS=%s\n" \
      "$n" "${cs# }" "${GOMAXPROCS-unset}" "${RAYON_NUM_THREADS-unset}" "${OMP_NUM_THREADS-unset}" \
      "${OPENBLAS_NUM_THREADS-unset}" "${UV_THREADPOOL_SIZE-unset}" "${CONVEYOR_WORKER_THREADS-unset}" > "$STUB/env"'
  runsetup "$probe"$'\nexit "$(cat "$STUB/exit" 2>/dev/null || echo 0)"'
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "${host%/*}"
  [ ! -f "$host" ] || hostbak=$(cat "$host")
  mapfile -t usable < <(slot_cpus)
  total=${#usable[@]}
  ncpu=$(p_ncpu)
  # Use a private pool with no inherited CONVEYOR_TEST_SLOT so SLOT_HOME is empty and testonce() runs the real
  # production slot_mine() / slot_suite() branch (never touches the machine's /tmp/conveyor-test-slots pool).
  local pool=$T/$CASE/ownpool
  export CONVEYOR_TEST_POOL="$total:$pool"
  unset CONVEYOR_TEST_SLOT
  unset GOMAXPROCS RAYON_NUM_THREADS OMP_NUM_THREADS OPENBLAS_NUM_THREADS UV_THREADPOOL_SIZE CONVEYOR_WORKER_THREADS

  # 1. Parallel mode with suiteAtOnce=4 (single-command test.full, test.fullPerFile not true).
  want=$((total < 4 ? total : 4))
  loop control atonce 4 > /dev/null 2>&1 || fail "could not set suiteAtOnce 4"
  rm -f "$ST/suites.jsonl" "$STUB/env" "$STUB/exit"
  loop release-run prep 1.1.0 --parallel > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    || fail "parallel release-prep did not finish: $(cat "$T/$CASE/out" "$log" 2>/dev/null)"
  gotcaps=$(cat "$STUB/env" 2>/dev/null)
  grep -qx "count=$want" <<<"$gotcaps" \
    && grep -qx 'GOMAXPROCS=unset' <<<"$gotcaps" && grep -qx 'RAYON_NUM_THREADS=unset' <<<"$gotcaps" \
    && grep -qx 'OMP_NUM_THREADS=unset' <<<"$gotcaps" && grep -qx 'OPENBLAS_NUM_THREADS=unset' <<<"$gotcaps" \
    && grep -qx 'UV_THREADPOOL_SIZE=unset' <<<"$gotcaps" && grep -qx 'CONVEYOR_WORKER_THREADS=unset' <<<"$gotcaps" \
    || fail "parallel single-command suite did not get $want cores with no thread caps: $gotcaps"

  # 2. reserveCores caps usable cores below suiteAtOnce: never pins to a reserved core.
  if [ "$ncpu" -ge 3 ]; then
    jq -cn --argjson r "$((ncpu - 2))" '($h // {}) + {reserveCores: $r}' --argjson h "${hostbak:-null}" > "$host"
    loop control atonce 8 > /dev/null 2>&1 || fail "could not set suiteAtOnce 8"
    rm -f "$ST/suites.jsonl" "$STUB/env" "$STUB/exit"
    loop release-run prep 1.1.0 --parallel > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
      || fail "reserved-core release-prep did not finish: $(cat "$T/$CASE/out" "$log" 2>/dev/null)"
    gotcaps=$(cat "$STUB/env" 2>/dev/null)
    grep -qx 'count=2' <<<"$gotcaps" && grep -qx 'cores=0 1' <<<"$gotcaps" && grep -qx 'GOMAXPROCS=unset' <<<"$gotcaps" \
      || fail "parallel suite did not respect reserveCores (expected 2 cores: 0 1, no caps): $gotcaps"
    if [ -n "$hostbak" ]; then printf '%s\n' "$hostbak" > "$host"; else rm -f "$host"; fi
  fi

  # 3. Serial mode keeps 1 core with thread caps and reports core count when cut at time limit (exit 124).
  rm -f "$ST/suites.jsonl" "$STUB/env"
  echo 124 > "$STUB/exit"
  loop release-run prep 1.1.0 --serial > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    || fail "serial cut release-prep did not finish: $(cat "$T/$CASE/out" "$log" 2>/dev/null)"
  gotcaps=$(cat "$STUB/env" 2>/dev/null)
  grep -qx 'count=1' <<<"$gotcaps" && grep -qx 'GOMAXPROCS=1' <<<"$gotcaps" && grep -qx 'CONVEYOR_WORKER_THREADS=1' <<<"$gotcaps" \
    || fail "serial single-command suite did not keep 1 core with thread caps: $gotcaps"
  if [ "$total" -gt 1 ]; then
    grep -qF "; ran on 1 of $total cores" "$log" \
      || fail "serial cut suite did not report 1 of $total cores: $(cat "$log" 2>/dev/null)"
  fi

  # 4. test.fullPerFile true in parallel mode stays on 1 core with thread caps and does not falsely note 1 core on cut.
  tune '.test.fullPerFile = true'
  loop control atonce 4 > /dev/null 2>&1 || fail "could not set suiteAtOnce 4"
  rm -f "$ST/suites.jsonl" "$STUB/env"
  echo 124 > "$STUB/exit"
  loop release-run prep 1.1.0 --parallel > "$T/$CASE/out" 2>&1 && flock -w 120 "$lock" true \
    || fail "fullPerFile release-prep did not finish: $(cat "$T/$CASE/out" "$log" 2>/dev/null)"
  gotcaps=$(cat "$STUB/env" 2>/dev/null)
  grep -qx 'count=1' <<<"$gotcaps" && grep -qx 'GOMAXPROCS=1' <<<"$gotcaps" \
    || fail "fullPerFile suite did not keep slot_mine 1 core with thread caps: $gotcaps"
  ! grep -qF 'ran on 1 of' "$log" \
    || fail "fullPerFile suite falsely reported ran on 1 of N cores: $(cat "$log" 2>/dev/null)"

  # 5. A card's own test step still runs on 1 core with slot_mine thread caps.
  tune '.test.fullPerFile = false | .test.fileCommand = ". \"$STUB/full-cmd\""'
  mkdir -p "$R/t" && fx_wt 'echo "# change" >> t/a.test.sh' t/a.test.sh 'exit 0'
  rm -f "$STUB/env" "$STUB/exit"
  fx_in "export CONVEYOR_TEST_POOL='$total:$pool'; unset CONVEYOR_TEST_SLOT GOMAXPROCS RAYON_NUM_THREADS OMP_NUM_THREADS OPENBLAS_NUM_THREADS UV_THREADPOOL_SIZE CONVEYOR_WORKER_THREADS; tests '$FXWT'"
  [ "$RC" = 0 ] && [ -s "$STUB/env" ] || fail "card test step failed or did not run (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.test" 2>/dev/null)"
  gotcaps=$(cat "$STUB/env" 2>/dev/null)
  grep -qx 'count=1' <<<"$gotcaps" && grep -qx 'GOMAXPROCS=1' <<<"$gotcaps" \
    || fail "card test step did not keep slot_mine 1 core with thread caps: $gotcaps"
}

# Issue 3985. Bug it catches: relfixlist() compared issue createdAt and card time against the run's end (.ended)
# instead of its start (.since) and required a time test even for open fixes, so fixes filed during the run (or open
# issues tagged during the run) were omitted from fixes, never started under the release limit, and risked a restart
# without them. Also checks that fixes landed before .since (including one still OPEN on GitHub) are not listed, and
# that a pre-start open issue stays in fixes once it lands after .since so the restart runs.
t_relfixduringrun() {
  local run=$T/$CASE/cards/release/run.json c_dur=c20261119T093000-p-0 c_old=c20261119T080000-p-0 c_oldr=c20261119T080500-p-0 go fix got n
  setup "$(jq -cs . \
    <(issue 5 2026-01-01 P1) \
    <(issue 21 2026-11-19T08:00:00Z P1 | jq -c '.body = "Old.\n\nRelease fix: 1.1.0" | .state = "CLOSED"') \
    <(issue 22 2026-11-19T08:10:00Z P1 | jq -c '.body = "Old open.\n\nRelease fix: 1.1.0" | .state = "OPEN"') \
    <(issue 24 2026-11-19T07:00:00Z P1 | jq -c '.body = "Tagged during run.\n\nRelease fix: 1.1.0" | .state = "OPEN"') \
    <(issue 25 2026-11-19T09:20:00Z P1 | jq -c '.body = "Filed during run.\n\nRelease fix: 1.1.0" | .state = "OPEN"'))"
  mkdir -p "${run%/*}" "$ST/testactions" \
    && jq -n --arg c "$c_dur" --arg o "$c_old" --arg r "$c_oldr" '{cards: [
      {file: null, label: "Release fix", labels: [], parent: null, title: "Old card", body: "Old.\n\nRelease fix: 1.1.0", time: "2026-11-19T08:00:00Z", id: $o, card: $r, held: false},
      {file: null, label: "Release fix", labels: [], parent: null, title: "During run card", body: "During.\n\nRelease fix: 1.1.0", time: "2026-11-19T09:30:00Z", id: $c, card: null, held: false}]}' \
      > "$ST/testactions/cards.json" \
    && jq -cn --arg r "$c_oldr" '
      {card: "c20261119T080100-p-21", issue: 21, step: "landed", time: "2026-11-19T08:20:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "old1", reason: "", product: false},
      {card: "c20261119T081100-p-22", issue: 22, step: "landed", time: "2026-11-19T08:25:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "old2", reason: "", product: false},
      {card: $r, issue: 0, step: "landed", time: "2026-11-19T08:30:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "old3", reason: "", product: false}' \
      >> "$ST/cards.jsonl" \
    && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: []}' > "$run" || fail "the fixture could not be made"
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg c "$c_dur" '.restarted == null and .fixes == [{issue: 24, state: "open"}, {issue: 25, state: "open"}, {issue: null, card: $c, ids: [$c], state: "open"}]' "$run" > /dev/null \
    || fail "relfixes did not list #24, #25 and $c_dur open (without old #21, #22 or $c_old) or restarted early (exit $RC): $(cat "$run" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
  # Pick starts the during-run fix card and both open fix issues, never unrelated #5.
  local picked=()
  for n in "0 $c_dur" 24 25 ''; do
    got=$(rlpick) || exit 1
    [ "$(if [ "${n%% *}" = 0 ]; then echo "$got"; else echo "${got%% *}"; fi)" = "$n" ] \
      || fail "expected pick '$n', got '$got': $(cat "$T/$CASE/run.out")"
    [ -z "$got" ] || picked+=("${got#* }")
  done
  # Land all three after the run's end; relfixes must keep all three (including pre-start #24) as landed and restart.
  git -C "$R" commit -q --allow-empty -m 'fixes' && git -C "$R" push -q origin main && fix=$(git -C "$R" rev-parse HEAD) || fail "could not commit fix"
  jq -cn --arg c0 "${picked[0]}" --arg c1 "${picked[1]}" --arg c2 "${picked[2]}" --arg s "$fix" '
    {card: $c0, issue: 0, step: "landed", time: "2026-11-19T10:30:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false},
    {card: $c1, issue: 24, step: "landed", time: "2026-11-19T10:31:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false},
    {card: $c2, issue: 25, step: "landed", time: "2026-11-19T10:32:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl"
  jq -c 'map(if .number | IN(24, 25) then .state = "CLOSED" else . end)' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json" || fail "could not close issues"
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e --arg c "$c_dur" --arg r "${picked[0]}" '(.restarted | type) == "string" and .fixes == [{issue: 24, state: "landed"}, {issue: 25, state: "landed"}, {issue: null, card: $c, ids: [$c, $r], state: "landed"}]' "$run" > /dev/null \
    || fail "after #24, #25 and $c_dur landed, relfixes did not keep all three landed and restart release-prep 1.1.0 (exit $RC): $(cat "$run" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}
