#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The limit is the whole file's in a card's test step, where it gets one test slot and its 11 release fixtures run one
# at a time: 84 s on an idle machine, and past 120 s under a busy step's load (issue 1766: no case failed, the file ran
# out of time with 6 of them done).
# Engine cases: the coverage map each release makes again and commits (issue 1593; the pack's coverageMap,
# lib/relcov.sh). Their fixture is covsetup, below, on releaseboard.test.sh's runsetup (release.test.sh's cutsetup);
# t_relcovdevbox's is suitehost.test.sh's devboxsetup.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseafter.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseanyway.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suitehost.sh"

# covcmd <command lines>...: the pack's coverageMap a command that notes the folder it runs in ($STUB/cov-at), then
# runs <command lines>, its map cov.jsonl. covsetup <command lines>...: runsetup with a passing suite, and covcmd.
covcmd() {
  tune '.coverageMap = {command: ". \"$STUB/cov-cmd\"", file: "cov.jsonl"}'
  printf '%s\n' 'echo "$PWD" >> "$STUB/cov-at"' "$@" > "$STUB/cov-cmd"
}
covsetup() { runsetup true; covcmd "$@"; }
# Bug: no release made the coverage map again, so it went stale as functions changed. release-prep's pass runs the
# command in the worktree of the commit it tested; the release after it, which runs no suite on that pass, commits the
# map in its release commit. The command fails after it wrote the map (as coverage.sh does when a unit fails): it is
# named, and its map is still committed.
# Bug (issue 1708): the map was made before the suite's status was posted and its result reported, so a long map held
# the result back. The status is posted and the result printed before the map starts, and the run's record says the suite
# passed, the run ended and the map runs (the Release panel's Suite passed, not Suite running) while the map is made.
# Bug (review of issue 1708): the run's end (ended) was written only after the map, and the Foreman's report and wake go
# by it, as do the fix cards (relfixes(): those filed after it), so a fix filed while the map ran was not counted. The
# end is in the record while the map runs, the run's own end keeps that time, and the record says nothing of the map
# once it is made.
t_relcovmap() {
  local O out t a b rr=$T/$CASE/cards/release/run.json
  # The command checks the record and the status while it runs, then rewrites the end to a marked time, so the end the
  # run writes after the map cannot pass for the one written before it.
  covsetup 'grep -qF state=success "$STUB/gh-calls" || echo "no status posted" >> "$STUB/cov-at"' 'git rev-parse HEAD > cov.jsonl' \
    "jq -e '(.ended | type) == \"string\" and .state == \"passed\" and .coverage == \"running\"' '$rr' > /dev/null || echo 'the record does not say the run ended with its suite passed and the map runs' >> \"\$STUB/cov-at\"" \
    "jq -c '.ended = \"2000-01-01T00:00:00Z\"' '$rr' > '$rr.t' && mv '$rr.t' '$rr'" \
    'echo "a unit failed"; exit 1'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed: $out"
  jq -e '.state == "passed" and has("coverage") == false and .ended == "2000-01-01T00:00:00Z"' "$rr" > /dev/null \
    || fail "the ended run's record is not passed, still says the map runs, or its end is not the one written before the map: $(cat "$rr")"
  a=$(grep -nF 'the whole suite passed on' <<<"$out" | cut -d: -f1) b=$(grep -nF 'makes the coverage map' <<<"$out" | cut -d: -f1)
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] || fail "the suite's result was not reported before the coverage map step started: $out"
  grep -qF "the coverage map's command failed (exit 1)" <<<"$out" && grep -qF 'a unit failed' <<<"$out" \
    || fail "release-prep did not name the coverage command's failure and its output: $out"
  [ "$(grep -c . "$STUB/cov-at" 2>/dev/null)" = 1 ] && [ "$(cat "$STUB/cov-at")" != "$R" ] \
    || fail "the coverage command did not run once, in the suite's worktree: $(cat "$STUB/cov-at" 2>&1)"
  out=$(loop release 1.1.0 2>&1) || fail "the release was refused: $out"
  [ "$(wc -l < "$STUB/runs")" = 1 ] && [ "$(grep -c . "$STUB/cov-at")" = 1 ] || fail "the release ran the suite or the coverage command again: $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "origin has no tag v1.1.0: $out"
  [ "$(git -C "$R" show "$t:cov.jsonl" 2>&1)" = "$O" ] && [ "$(git -C "$R" rev-parse "$t^")" = "$O" ] \
    || fail "the release commit $t does not hold the map the command wrote on $O: $(git -C "$R" show --stat "$t" 2>&1)"
}
# Bug (issue 1712): a release whose suite failed still made its coverage map, and the release's hold on landing lasted
# to the map's end, for a map the release commits no use of. The failed suite starts no map (the command never runs, so
# nothing is written to $STUB/cov-at), says so, ends the run with no map mark in its record, and a release over the
# failed suite (--anyway) goes on and commits none.
t_relcovanyway() {
  local O out t rr=$T/$CASE/cards/release/run.json
  anysetup; covcmd 'git rev-parse HEAD > cov.jsonl'
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep did not fail on the red suite: $out"
  [ ! -e "$STUB/cov-at" ] || fail "the failed suite ran the coverage command: $(cat "$STUB/cov-at") $out"
  grep -qF 'the whole suite failed, so no coverage map is made' <<<"$out" || fail "the failed suite did not say it makes no coverage map: $out"
  ! grep -qF 'makes the coverage map' <<<"$out" || fail "the failed suite started the coverage map: $out"
  jq -e '.state == "failed" and has("coverage") == false and (.ended | type) == "string"' "$rr" > /dev/null \
    || fail "the failed run's record is not ended failed with no map mark: $(cat "$rr")"
  out=$(loop release 1.1.0 --anyway --by 'the owner' 2>&1) || fail "--anyway over the red suite was refused: $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "origin has no tag v1.1.0: $out"
  ! git -C "$R" cat-file -e "$t:cov.jsonl" 2>/dev/null || fail "the release over the failed suite committed a map: $(git -C "$R" show --stat "$t" 2>&1)"
  [ ! -e "$STUB/cov-at" ] || fail "the release over the failed suite ran the coverage command: $(cat "$STUB/cov-at")"
}
# Bug (review of issue 1712): the map was skipped when only the status post failed, though the suite passed: the skip went
# by release-prep's result, not the suite's. The suite passes, the post fails, and the map is still made.
# Bug (review of a slice of issue 1707): the end written before the map made the run's state refused, so while the map
# ran the record no longer held the suite's result (the Release panel showed a suite that runs). While the map runs, the
# record names the step (coverage: "running") and holds the suite's result (suiteResult) and its counts.
# Bug (review of the slice that keeps the suite's result): the end written before the map still made the state refused
# when the post failed, so the record read refused while the map ran. The state stays passed until the map is made, and
# the run still ends refused. Bug it catches too: the counts kept no files done (suiteprog()'s .files.done, here the
# two files the suite's log names as passed), or the wrong number, and the assertion did not see it.
t_relcovposted() {
  local out rr=$T/$CASE/cards/release/run.json
  runsetup 'mkdir -p "$CONVEYOR_TEST_LOG" && printf "%s\n" "TESTRUN files=2" "-- ok a.test" "-- ok b.test" > "$CONVEYOR_TEST_LOG/run.log"'
  covcmd 'echo map > cov.jsonl' \
    "jq -e '.state == \"passed\" and .coverage == \"running\" and .suiteResult == \"passed\" and (.done | type) == \"number\" and .failed == 0 and .cases == [] and .files == {done: 2, of: 2, failed: []}' '$rr' > /dev/null || cat '$rr' >> \"\$STUB/cov-bad\""
  # stub: gh whose status post fails while the suite passed
  printf '%s\n' '#!/usr/bin/env bash' 'if [[ " $* " == *" -X POST "* ]] && [[ " $* " == *statuses* ]]; then exit 1; fi' 'echo "[]"' > "$STUB/gh" \
    || fail "the fixture could not be made"
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] && grep -qF 'could not be posted (the suite passed)' <<<"$out" || fail "release-prep did not fail on the status post: $out"
  [ "$(grep -c . "$STUB/cov-at" 2>/dev/null)" = 1 ] && ! grep -qF 'the whole suite failed, so no coverage map' <<<"$out" \
    || fail "the passed suite's coverage map was skipped when its status could not be posted: $(cat "$STUB/cov-at" 2>&1) $out"
  [ ! -e "$STUB/cov-bad" ] || fail "while the map ran, the record's state was not passed, or it did not name the step and hold the suite's result and counts: $(cat "$STUB/cov-bad")"
  jq -e '.state == "refused" and .suiteResult == "passed" and has("coverage") == false and has("endState") == false' "$rr" > /dev/null \
    || fail "the ended run's record is not refused with its suite's result kept: $(cat "$rr")"
}
# Bug (review of the slice that keeps the suite's state while the map runs): relcov() took the map's mark off and left
# the refused end in endState, so through the cleanup after the map (the machine given back, the worktree removed) the
# record read passed with no mark, and the snapshot showed a passed prep that the Board offers to release. A run that
# died there stayed passed for good. A git stand-in keeps the record as it is when relsuite() removes the worktree after
# the map; that record, its process gone, is what such a death leaves, and the snapshot shows it refused.
t_relcovpostcleanup() {
  local out real p rr=$T/$CASE/cards/release/run.json
  covsetup 'echo map > cov.jsonl'
  # stub: gh whose status post fails while the suite passed
  printf '%s\n' '#!/usr/bin/env bash' 'if [[ " $* " == *" -X POST "* ]] && [[ " $* " == *statuses* ]]; then exit 1; fi' 'echo "[]"' > "$STUB/gh" \
    || fail "the fixture could not be made"
  # stub: git that keeps the record at the first worktree removal after the map ran (relsuite()'s), then runs the real git
  real=$(command -v git) && printf '%s\n' '#!/usr/bin/env bash' \
    "case \" \$* \" in *' worktree remove '*) [ ! -s \"\$STUB/cov-at\" ] || [ -e \"\$STUB/at-cleanup\" ] || cp '$rr' \"\$STUB/at-cleanup\" ;; esac" \
    "exec $real \"\$@\"" > "$STUB/git" && chmod +x "$STUB/git" || fail "the git stand-in could not be made"
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep did not fail on the status post: $out"
  rm -f "$STUB/git"
  jq -e '.state == "refused" and .suiteResult == "passed" and has("coverage") == false and has("endState") == false' "$STUB/at-cleanup" > /dev/null \
    || fail "at the worktree removal after the map, the record was not refused with the mark off: $(cat "$STUB/at-cleanup" 2>&1) $out"
  true & p=$!; wait "$p" # a process that has ended: the run that died in the cleanup
  jq -c --argjson p "$p" '.pid = $p' "$STUB/at-cleanup" > "$rr" || fail "the dead run's record could not be written"
  [ "$(loop snapshot --fresh | jq -r '.suites[] | select(.kind == "release") | .state')" = refused ] \
    || fail "the snapshot of the run that died in the cleanup after the map does not show it refused: $(loop snapshot --fresh | jq -c '.suites[] | select(.kind == "release")')"
}
# Bug (review of the slice that keeps the suite's state while the map runs): `release-run stop` while the map ran after
# the status post failed ends the run before its own end writes refused, and the stop took off only the map's mark, so
# the record stayed a passed release-prep, which the next release-run takes as its suite's pass. The stop makes the state
# the one the end before the map held: refused.
t_relcovpoststop() {
  local O RUN out
  runsetup true
  covcmd 'timeout '"$(loadlimit 300)"' sleep 300 & echo $! > "$STUB/map-unit"; wait' # sleep: the map's unit, which only the stop ends
  # stub: gh whose status post fails while the suite passed
  printf '%s\n' '#!/usr/bin/env bash' 'if [[ " $* " == *" -X POST "* ]] && [[ " $* " == *statuses* ]]; then exit 1; fi' 'echo "[]"' > "$STUB/gh" \
    || fail "the fixture could not be made"
  out=$(loop release-run prep 1.1.0 2>&1) || fail "release-run prep did not start the run: $out"
  # wait_until: the map starts in the run's background process; only its note shows when it runs.
  wait_until '[ -s "$STUB/map-unit" ]' || fail "the map did not start: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  jq -e '.state == "passed" and .endState == "refused" and .coverage == "running"' "$RUN" > /dev/null \
    || fail "while the map runs after the failed status post, the record is not passed with a refused end held: $(cat "$RUN")"
  out=$(loop release-run stop 2>&1) || fail "the stop failed: $out"
  jq -e '.state == "refused" and .suiteResult == "passed" and has("coverage") == false and has("endState") == false
    and (.reasons | index("the coverage map was stopped by the owner"))' "$RUN" > /dev/null \
    || fail "release-run stop during the map after the failed status post did not leave the run refused: $(cat "$RUN")"
}
# Bug (same review): a run killed while the map ran after the status post failed leaves its record passed with the map's
# mark on. The snapshot showed it as a passed release-prep, and the next release-run took it as the suite's pass and ran
# release with no suite. The record is as such a kill leaves it (its process gone, the lock free): the snapshot shows it
# refused, and release-run runs release-prep's suite again.
t_relcovpostkilled() {
  local O RUN out p
  runsetup true
  true & p=$!; wait "$p" # a process that has ended: the killed run's
  mkdir -p "${RUN%/*}" && jq -n --arg o "$O" --argjson p "$p" '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-29T09:00:00Z",
    ended: "2026-11-29T10:00:00Z", state: "passed", suiteResult: "passed", endState: "refused", coverage: "running", sha: $o, pid: $p,
    mode: "serial", atOnce: 1, machine: {kind: "local"}, moved: false, done: 1, failed: 0, cases: [], reasons: []}' > "$RUN" || fail "the fixture could not be made"
  [ "$(loop snapshot --fresh | jq -r '.suites[] | select(.kind == "release") | "\(.state) \(has("coverage")) \(has("endState"))"')" = "refused false false" ] \
    || fail "the snapshot of the run killed during the map after the failed status post does not show it refused: $(loop snapshot --fresh | jq -c '.suites[] | select(.kind == "release")')"
  out=$(loop release-run 1.1.0 2>&1) || fail "release-run did not start: $out"
  # relwait: the run goes on in its background process; only its record shows when it has ended.
  relwait "the run did not end released" '.step == "release" and .ended != null'
  grep -qF 'release-prep 1.1.0 is running, then release' <<<"$out" && [ "$(wc -l < "$STUB/runs")" = 1 ] \
    || fail "release-run took the killed run's refused prep as the suite's pass: $out; suite runs: $(cat "$STUB/runs" 2>&1)"
}
# Bug (follow-up of issue 1707): an older engine that died in the cleanup after it took off the map's mark (coverage)
# but before it gave the end's state left an ended record passed with endState refused. The snapshot fixed the state
# only with the mark on, so the Board showed the refused prep as Ready to release. The snapshot shows it refused.
t_relcovoldleft() {
  local O RUN
  runsetup true
  mkdir -p "${RUN%/*}" && jq -n --arg o "$O" '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-29T09:00:00Z",
    ended: "2026-11-29T10:00:00Z", state: "passed", suiteResult: "passed", endState: "refused", sha: $o,
    mode: "serial", atOnce: 1, machine: {kind: "local"}, moved: false, done: 1, failed: 0, cases: [], reasons: []}' > "$RUN" || fail "the fixture could not be made"
  [ "$(loop snapshot --fresh | jq -r '.suites[] | select(.kind == "release") | "\(.state) \(has("endState"))"')" = "refused false" ] \
    || fail "the snapshot of an ended prep with endState refused and no coverage mark does not show it refused: $(loop snapshot --fresh | jq -c '.suites[] | select(.kind == "release")')"
}
# Bug (review of issue 1712): the skip went by the suite's raw result, so a suite that failed in the whole run and passed
# once each failed case ran alone (judged flaky: the suite passes) still made no map. The failing case passes alone, the
# suite passes, and the map is made.
t_relcovflaky() {
  local out
  runsetup '[ -n "${CONVEYOR_TEST_RERUN:-}" ] || { echo "FAIL [flips]: off"; exit 1; }'; covcmd 'echo map > cov.jsonl'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed on a case that passes alone: $out"
  grep -qF 'judged flaky: flips' <<<"$out" || fail "the case was not judged flaky, so the fixture does not test the path: $out"
  [ "$(grep -c . "$STUB/cov-at" 2>/dev/null)" = 1 ] && ! grep -qF 'the whole suite failed, so no coverage map' <<<"$out" \
    || fail "the suite that passed after its flaky case passed alone made no coverage map: $(cat "$STUB/cov-at" 2>&1) $out"
}
# Bug: a release whose push fails left the map it put in the checkout there, staged, so the checkout was not as the
# release found it. The command moves origin's main (as a card that lands meanwhile does), so the push fails.
t_relcovundo() {
  local O out
  covsetup 'echo map > cov.jsonl' 'git commit -q --allow-empty -m landed && git push -q origin HEAD:refs/heads/main'
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] && grep -qF 'could not be pushed' <<<"$out" || fail "the release's push did not fail: $out"
  [ ! -e "$R/cov.jsonl" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] && [ -z "$(git -C "$R" status --porcelain --untracked-files=no)" ] \
    || fail "the undone release left the map or a change in the checkout: $(git -C "$R" status --porcelain 2>&1) $(git -C "$R" log --oneline -2)"
}
# Bug (issue 1943): in a project that is not a plugin (no .claude-plugin/, plainsetup in releaseafter.test.sh), the
# release commit holds only the map; it is tagged and is the main pushed, with no marketplace commit after it.
t_relcovplain() {
  local O out t; covsetup 'git rev-parse HEAD > cov.jsonl'; plainsetup .claude-plugin
  out=$(loop release 1.1.0 2>&1) || fail "release refused a project with no .claude-plugin/ (release 1.1.0): $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$t" ] \
    && [ "$(git -C "$R" rev-parse "$t^")" = "$O" ] && [ "$(git -C "$R" diff --name-only "$O" "$t")" = cov.jsonl ] \
    || fail "the tag and main are not one release commit on $O holding only cov.jsonl (release 1.1.0): $(git -C "$R" log --stat --oneline -2 2>&1) $out"
}
# Bug: in a project that is not a plugin, a kept map equal to the one the released commit tracks left the release
# nothing to commit, so its `git commit` failed and the release was refused. It makes no release commit: the tag and
# the main pushed are the commit released.
t_relcovplainsame() {
  local O out t; covsetup 'echo map > cov.jsonl'
  echo map > "$R/cov.jsonl" && git -C "$R" add -- cov.jsonl || fail "the fixture could not be made"; plainsetup .claude-plugin
  out=$(loop release 1.1.0 2>&1) || fail "release refused a project with no .claude-plugin/ whose map is unchanged (release 1.1.0): $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') && [ "$t" = "$O" ] && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$O" ] \
    || fail "the tag ($t) or main is not the commit released, $O, with no release commit (release 1.1.0): $(git -C "$R" log --stat --oneline -2 2>&1) $out"
}
# Bug (issue 1943): the undo of a failed push in a project that is not a plugin restores the plugin's two files, which
# it does not track, so git fails on them (its pathspec error). It undoes the map alone.
t_relcovplainundo() {
  local O out
  covsetup 'echo map > cov.jsonl' 'git commit -q --allow-empty -m landed && git push -q origin HEAD:refs/heads/main'; plainsetup .claude-plugin
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] && grep -qF 'could not be pushed' <<<"$out" || fail "the release's push did not fail (release 1.1.0): $out"
  ! grep -qF 'pathspec' <<<"$out" && [ ! -e "$R/cov.jsonl" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] && [ -z "$(git -C "$R" status --porcelain --untracked-files=no)" ] \
    || fail "the undone release failed on the plugin's files, or left the map or a change in the checkout (release 1.1.0): $out $(git -C "$R" status --porcelain 2>&1)"
}
# Bugs: a suite run on a devbox (or a box over ssh) made no map; then (issue 1708) it made it on the build machine, 4
# units at a time, after the box was given back and before the suite's result was posted or reported. The command runs
# on the devbox, in its checkout of the tested commit, with the lease still held and the suite's status posted; the
# older map the commit holds is not there for it (only a map this run wrote comes back); the map comes back and is kept,
# and the lease is given back once after it.
t_relcovdevbox() {
  local O out a b
  runsetup "$BOXSUITE"; devboxsetup 3
  covcmd '[ -e "$STUB/devbox-leased" ] || echo "lease given back" >> "$STUB/cov-at"' '[ ! -e cov.jsonl ] || echo "an older map is there" >> "$STUB/cov-at"' \
    'grep -qF context=conveyor/release-suite "$STUB/gh-calls" || echo "no status posted" >> "$STUB/cov-at"' 'echo map > cov.jsonl'
  echo old > "$R/cov.jsonl" && git -C "$R" add cov.jsonl && git -C "$R" commit -qm 'an older map' && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) \
    || fail "the fixture could not be made"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep on the devbox failed: $out"
  [ "$(cat "$STUB/full-pwd" 2>&1)" = "$BOX/wt" ] || fail "the suite did not run on the devbox: $(cat "$STUB/full-pwd" 2>&1)"
  [ "$(cat "$STUB/cov-at" 2>&1)" = "$BOX/wt" ] || fail "the coverage command did not run once on the devbox's checkout, with the lease held, the status posted and no older map: $(cat "$STUB/cov-at" 2>&1): $out"
  [ "$(cat "$T/$CASE/cards/release/coverage."* 2>&1)" = map ] && grep -qF "the coverage map of ${O:0:12} is kept for its release to commit" <<<"$out" \
    || fail "the map the devbox wrote did not come back and was not kept: $(cat "$T/$CASE/cards/release/coverage."* 2>&1): $out"
  [ "$(cat "$STUB/devbox-released" 2>&1)" = lease-1274 ] && [ ! -e "$STUB/devbox-leased" ] || fail "the lease was not given back once after the map: $(cat "$STUB/devbox-released" 2>&1)"
  a=$(grep -nF 'the whole suite passed on' <<<"$out" | cut -d: -f1) b=$(grep -nF 'makes the coverage map' <<<"$out" | cut -d: -f1)
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] || fail "the suite's result was not reported before the coverage map step started: $out"
}
# Bug (review of issue 1708): when the devbox call that removes the old map and runs the command failed before it ran
# (a lost connection), the next call still brought back the map the commit holds, and it was kept as fresh. No map
# comes back from a call that did not run there, and the output says none is kept.
t_relcovdevboxlost() {
  local O out
  runsetup "$BOXSUITE"; devboxsetup 3; covcmd 'echo map > cov.jsonl'
  echo old > "$R/cov.jsonl" && git -C "$R" add cov.jsonl && git -C "$R" commit -qm 'an older map' && git -C "$R" push -q origin main \
    && O=$(git -C "$R" rev-parse HEAD) && mv "$STUB/devbox" "$STUB/devbox-real" || fail "the fixture could not be made"
  # stub: the stand-in devbox, whose call that runs the coverage command fails before it runs there, as a lost connection does
  printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *cov-cmd*) exit 255 ;; esac' 'exec "$STUB/devbox-real" "$@"' > "$STUB/devbox" && chmod +x "$STUB/devbox" \
    || fail "the fixture could not be made"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep on the devbox failed: $out"
  [ ! -e "$STUB/cov-at" ] && ! compgen -G "$T/$CASE/cards/release/coverage.*" > /dev/null && grep -qF "the coverage map's command wrote no cov.jsonl" <<<"$out" \
    || fail "a map came back from a call that did not run there, or the output did not say none is kept: $(cat "$T/$CASE/cards/release/coverage."* 2>&1): $out"
}
# Bugs (review of issue 1708): release-run stop while a box made the map left the map's units running there: each runs
# under `timeout` (.conveyor/coverage.sh), which starts a process group of its own, and the stop signalled only the
# group in wt.pid. And a run whose end is written before the map is one the stop must still find, whose suite's result
# it keeps. The record's machine step says the map runs, not the suite. A whole release-run, as only it starts the map
# in the background, holds the lock and is stopped by `release-run stop`; the box's processes carry no mark of the run
# (boxsetup), so only the stop sent over ssh ends them. The session read is the box's /proc: a Linux box.
t_relcovboxstop() {
  local O RUN out
  [ "$(uname -s)" = Linux ] || return 0
  runsetup "$BOXSUITE"; boxsetup 3; boxrule
  covcmd 'timeout '"$(loadlimit 300)"' sleep 300 & echo $! > "$STUB/map-unit"; wait' # sleep: the map's unit, under timeout as coverage.sh runs one, which only the stop ends
  out=$(loop release-run prep 1.1.0 2>&1) || fail "release-run prep did not start the run: $out"
  # wait_until: the map starts on the box in the background; only its note there shows when it runs.
  wait_until '[ -s "$STUB/map-unit" ]' || fail "the map did not start on the box: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  jq -e '.state == "passed" and (.ended | type) == "string" and .coverage == "running" and .machine.step == "map"' "$RUN" > /dev/null \
    || fail "while the map runs, the record does not say the suite passed, the run ended and the box makes the map: $(cat "$RUN")"
  out=$(loop release-run stop 2>&1) || fail "the stop failed: $out"
  # wait_until: a process sent TERM ends a moment later; only a check of it shows when it has.
  wait_until "! kill -0 $(cat "$STUB/map-unit") 2>/dev/null" || { kill "$(cat "$STUB/map-unit")"; fail "the map's unit still runs on the box after release-run stop: $out"; }
  jq -e '.state == "passed" and has("coverage") == false and (.reasons | index("the coverage map was stopped by the owner"))' "$RUN" > /dev/null \
    || fail "the stop did not keep the suite's pass and say the map was stopped: $(cat "$RUN")"
}
# Bug (review of issue 1708): release-prep posts the suite's status before it makes the map, so a run stopped while the
# map is made, or a command that writes none, leaves a passed status and no map; the release after it reuses that
# status and runs no suite, and it committed no map with no word of it. It says it commits none.
t_relcovnone() {
  local O out t
  covsetup ':'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed: $out"
  out=$(loop release 1.1.0 2>&1) || fail "the release was refused: $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "origin has no tag v1.1.0: $out"
  grep -qF "no coverage map of ${O:0:12} is kept" <<<"$out" && ! git -C "$R" cat-file -e "$t:cov.jsonl" 2>/dev/null \
    || fail "the release with no map kept did not say it commits none, or committed one: $out"
}
# Bug: a release replaced a map in the checkout that no commit holds (the Foreman's first map, made by hand), and its
# undo then deleted it. The release leaves it as it is and commits no map; its push fails (the command moves origin's
# main), so its undo runs too.
t_relcovhand() {
  local O out
  covsetup 'echo new > cov.jsonl' 'git commit -q --allow-empty -m landed && git push -q origin HEAD:refs/heads/main'
  echo hand > "$R/cov.jsonl"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] && grep -qF 'could not be pushed' <<<"$out" || fail "the release's push did not fail: $out"
  grep -qF 'holds a cov.jsonl that' <<<"$out" && [ "$(cat "$R/cov.jsonl" 2>&1)" = hand ] && [ -z "$(git -C "$R" ls-files cov.jsonl)" ] \
    || fail "the release did not leave the hand-made map as it was, or did not say so: $(cat "$R/cov.jsonl" 2>&1): $out"
}
# Bug: the release pushed the map with no privacy check: the checks of the tracked files run before the map is put in
# the checkout. A map with a person's email is not committed, and the release goes out without it.
t_relcovprivacy() {
  local O out t AT=@
  covsetup "echo 'a case of other${AT}mail.io' > cov.jsonl"
  out=$(loop release 1.1.0 2>&1) || fail "the release was refused: $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "origin has no tag v1.1.0: $out"
  grep -qF 'the privacy check finds something in the coverage map' <<<"$out" && ! git -C "$R" cat-file -e "$t:cov.jsonl" 2>/dev/null && [ ! -e "$R/cov.jsonl" ] \
    || fail "the release committed a map the privacy check finds a hit in, or did not say why it left it out: $(git -C "$R" show --stat "$t" 2>&1): $out"
}
# sincesetup <earlier tags> <passed release suites>: covsetup with a command that notes the form it was given
# ($STUB/cov-env, `<CONVEYOR_COVERAGE_SINCE> <CONVEYOR_COVERAGE_INPUTS>`, `-` for one not set); that many tags v1.0.1
# and up on main's head, after covsetup's v1.0.0; a tag v1.0.5, the last one, on a commit that holds a cov.jsonl; and that many passed release
# suites in the suite record. TAG is that commit.
sincesetup() {
  local b
  covsetup 'echo "${CONVEYOR_COVERAGE_SINCE:--} ${CONVEYOR_COVERAGE_INPUTS:--}" >> "$STUB/cov-env"' 'echo map > cov.jsonl'
  for ((b = 1; b <= $1; b++)); do git -C "$R" tag "v1.0.$b" HEAD && git -C "$R" push -q origin "v1.0.$b" || fail "the tag v1.0.$b could not be made"; done
  b=$(echo old | git -C "$R" hash-object -w --stdin) && GIT_INDEX_FILE=$T/$CASE/idx git -C "$R" read-tree HEAD \
    && GIT_INDEX_FILE=$T/$CASE/idx git -C "$R" update-index --add --cacheinfo "100644,$b,cov.jsonl" \
    && TAG=$(git -C "$R" commit-tree "$(GIT_INDEX_FILE=$T/$CASE/idx git -C "$R" write-tree)" -p HEAD -m 'Release 1.0.5') \
    && git -C "$R" tag v1.0.5 "$TAG" && git -C "$R" push -q origin v1.0.5 || fail "the fixture could not be made"
  for ((b = 0; b < $2; b++)); do
    jq -cn --arg s "s$b" '{time: "2026-11-01T00:00:00Z", how: "release", sha: $s, files: {"a.test.sh": {result: "ok", sec: 1, cpu: 1}}}' >> "$ST/suiteruns.jsonl"
  done
}
# Issue 1847. Bug: each release traced every unit again (about 50 minutes) though most rows had not changed. A release
# after one whose tag holds the map runs the command with that tag's commit, and the test results cache as the inputs
# record, so coverage.sh keeps the rows no change since can affect. Four passed release suites in the record make it no
# 5th release: two tags (v1.0.0, v1.0.5), so this is the 3rd.
t_relcovsince() {
  local O out TAG
  sincesetup 0 4
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed: $out"
  [ "$(cat "$STUB/cov-env" 2>&1)" = "$TAG $ST/testpasses.tsv" ] && grep -qF "keeps the rows of v1.0.5's map" <<<"$out" \
    || fail "the coverage command was not given v1.0.5's commit $TAG and the test results cache: '$(cat "$STUB/cov-env" 2>&1)': $out"
}
# Issue 2073. Bug: on a box over ssh or a devbox the map's command got no inputs record (relcov() gave the test results
# cache only here), so coverage.sh kept no row and each release traced every unit. relcov() called on a devbox whose
# hostssh runs its script here, in a box folder: the cache is sent to the box's in/testpasses.tsv and the command gets
# that path; with no cache, or an empty one, or a send that fails, it gets none, the output says why for the failed
# send, and the map is still made.
t_relcovboxinputs() {
  local W=$T/$CASE/w BOX=$T/$CASE/box out
  mkdir -p "$W" "$BOX/wt" "$T/$CASE/cards/release" "$T/$CASE/bin" && git -C "$W" init -q && echo old > "$W/cov.jsonl" && git -C "$W" add cov.jsonl \
    && git -C "$W" commit -qm map && git -C "$W" tag v1.0.0 && git -C "$W" commit -q --allow-empty -m next || fail "the fixture could not be made"
  printf 'abc\tdef\tconveyor/tests/a.test.sh\n' > "$T/$CASE/cache"; : > "$T/$CASE/empty"
  # A devbox whose upload copies the file to the box path, else (devbox-down) fails, as a lost connection does.
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1" = upload ] && [ ! -e "${0%/*}/devbox-down" ] || { echo "no route to the box" >&2; exit 1; }' \
    'mkdir -p "$(dirname "$4")" && cp "$3" "$4"' > "$T/$CASE/bin/devbox" && chmod +x "$T/$CASE/bin/devbox" || fail "the fixture could not be made"
  # map <cache>: relcov() on the devbox with TESTCACHE=<cache>; prints its output, then the env the command saw. A
  # stale copy from an earlier run stays on the box (hostfinish() removes in/ only on a box over ssh): the command must
  # get the path only after this run's send, never because an old file is there.
  map() {
    rm -f "$BOX/env"; mkdir -p "$BOX/in" && echo stale > "$BOX/in/testpasses.tsv" || exit 1
    # shellcheck disable=SC2034 # the variables are relcov()'s and suitehost.sh's
    (cd "$W" && PATH=$T/$CASE/bin:$PATH CARDS=$T/$CASE/cards TESTCACHE=$1; . "$SRC/lib/suitehost.sh" && . "$SRC/lib/relcov.sh" || exit 1
      relrec() { :; }; lasttag() { echo v1.0.0; }; hostssh() { bash -c "$1"; }
      packget() { printf -v "$2" %s 'echo "${CONVEYOR_COVERAGE_INPUTS:--}" > ../env; echo map > cov.jsonl'; printf -v "$4" %s cov.jsonl; }
      SH_KIND=devbox SH_BOX=hand-made SH_NAME=hand-made SH_D="D=$(printf %q "$BOX")" relcov release-prep "$W" HEAD) 2>&1
    echo "env=$(cat "$BOX/env" 2>&1)"
  }
  out=$(map "$T/$CASE/cache")
  grep -qxF "env=$BOX/in/testpasses.tsv" <<<"$out" && cmp -s "$T/$CASE/cache" "$BOX/in/testpasses.tsv" && grep -qF 'is kept for its release to commit' <<<"$out" \
    || fail "with the cache $T/$CASE/cache, the devbox did not get it at in/testpasses.tsv, or the command not its path: $out"
  out=$(map "$T/$CASE/none")
  grep -qxF 'env=-' <<<"$out" && grep -qF 'is kept for its release to commit' <<<"$out" \
    || fail "with no cache file ($T/$CASE/none) and a stale copy on the box, the command got an inputs record or the map was not made: $out"
  out=$(map "$T/$CASE/empty")
  grep -qxF 'env=-' <<<"$out" || fail "with an empty cache ($T/$CASE/empty) and a stale copy on the box, the command got an inputs record: $out"
  : > "$T/$CASE/bin/devbox-down"; out=$(map "$T/$CASE/cache")
  grep -qxF 'env=-' <<<"$out" && grep -qF 'the test results cache could not be sent to hand-made, so the map is made with no inputs record: ' <<<"$out" \
    && grep -qF 'no route to the box' <<<"$out" && grep -qF 'is kept for its release to commit' <<<"$out" \
    || fail "with the cache $T/$CASE/cache, an upload that fails and a stale copy on the box, the command got an inputs record, the output did not say why, or no map was made: $out"
}
# Issue 1847: a release whose last tag holds no map, and every RELCOVFULL-th release (counted by the release tags, this
# one too), makes the whole map. Bug it catches: a map kept from release to release forever keeps a row a change could
# not show stale; and a count of the release suites in the record missed each release that reused a green run (it
# writes no such line), so the fifth, with no release suite in the record, kept the map.
t_relcovwhole() {
  local O out TAG
  covsetup 'echo "${CONVEYOR_COVERAGE_SINCE:--} ${CONVEYOR_COVERAGE_INPUTS:--}" >> "$STUB/cov-env"' 'echo map > cov.jsonl'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed: $out"
  [ "$(cat "$STUB/cov-env" 2>&1)" = "- -" ] && grep -qF 'no release tag holds a cov.jsonl, so the whole map is made' <<<"$out" \
    || fail "with no tag that holds a map, the command was given a form: '$(cat "$STUB/cov-env" 2>&1)': $out"
}
t_relcovfifth() {
  local O out TAG
  sincesetup 2 0
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed: $out"
  [ "$(cat "$STUB/cov-env" 2>&1)" = "- -" ] && grep -qF 'as each 5th release does (release 5, by its release tags)' <<<"$out" \
    || fail "the 5th release (4 tags, no release suite in the record) did not make the whole map: '$(cat "$STUB/cov-env" 2>&1)': $out"
}
