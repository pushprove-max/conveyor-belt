#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the deployment test of a release (lib/reldeploy.sh), through `release` and `release-run`, against a
# GitHub stand-in.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/reldeploy.sh"

# Bugs: a release that started the deployment test twice, before the suite passed, or again for a commit that passed; one
# that went out before it. The first release passes the suite and the deployment and stops at its push; the second reuses both.
t_deploypass() {
  local out hook=$T/$CASE/origin/hooks/pre-receive id
  dtsetup; mkdir -p "${hook%/*}" && printf '#!/bin/sh\nexit 1\n' > "$hook" && chmod +x "$hook" || fail "the hook could not be made"
  out=$(loop release 1.1.0 2>&1) && fail "the release was not stopped at its push: $out"
  id=$(jq -r '"release-1.1.0-\(.pid)-\(.since | gsub("[-:]"; ""))"' "$RUN")
  [ "$(cat "$STUB/runs")" = run ] && [ "$(dt '[.runs[] | [.in.ref, .in.inputs, .suite]]')" = "[[\"main\",{\"conveyor_run\":\"$id\",\"commit\":\"$O\"},\"success\"]]" ] \
    || fail "not one run of the commit $O for the release $id: $(dt .runs) $out"
  [ "$(jq -c '.deploy | [.workflow, .sha, .runId, .url, .status, .done, .of]' "$RUN")" = "[\".github/workflows/deploy.yml\",\"$O\",\"501\",\"https://github.com/o/r/actions/runs/501\",\"passed\",1,1]" ] \
    || fail "the run's record does not show the deployment test: $(jq -c .deploy "$RUN")"
  rm "$hook"
  out=$(loop release 1.1.0 2>&1) && tagged v1.1.0 || fail "the release did not go on after its deployment passed: $out"
  [ "$(cat "$STUB/runs")" = run ] && [ "$(dt '.runs | length')" = 1 ] && grep -q "the deployment test passed on ${O:0:12} already" <<<"$out" \
    || fail "the pass of ${O:0:12} was not reused: $(dt .runs) $out"
}

# Bug: a deployment that failed or was cancelled let the release go on, or stopped it without saying where.
t_deployred() {
  local out c
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtset '.jobs = [{id: 1, name: "build", status: "completed", conclusion: "success", steps: []},
    {id: 2, name: "staging", status: "completed", conclusion: "failure", steps: [{name: "Set up job", conclusion: "success"}, {name: "Deploy to staging", conclusion: "failure"}]}]'
  for c in failure cancelled; do
    dtset ".next.conclusion = \"$c\""
    out=$(loop release 1.1.0 2>&1) && fail "release went on after a deployment that ended as $c: $out"
    grep -qE "refused, nothing tagged or released: the deployment test (failed|was cancelled on GitHub) on ${O:0:12} \(job staging, step Deploy to staging\): https://github.com/o/r/actions/runs/50" <<<"$out" \
      || fail "the refusal does not say where the deployment ended as $c: $out"
    [ "$(jq -c '.deploy | [.status, .job, .step]' "$RUN")" = "[\"${c/failure/failed}\",\"staging\",\"Deploy to staging\"]" ] || fail "the record of a deployment that ended as $c: $(jq -c .deploy "$RUN")"
  done
  ! tagged v1.1.0 && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$O" ] || fail "a release with no deployment pass was tagged or pushed"
}

# Bug: a deployment that never ends held the release for ever, or went on on GitHub after the release gave up.
t_deploylimit() {
  local out
  dtsetup '.tunables.testTimeout = 1'; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtset '.next = {status: "in_progress", conclusion: null}'
  out=$(loop release 1.1.0 2>&1) && fail "release went on with no end of its deployment: $out"
  grep -q 'the deployment test went past the time limit of a test run, 1 s (testTimeout)' <<<"$out" && [ "$(dt .cancelled)" = '[501]' ] \
    && [ "$(jq -r .deploy.status "$RUN")" = 'timed out' ] && ! tagged v1.1.0 || fail "a deployment past the time limit: $(dt .cancelled) $(jq -c .deploy "$RUN") $out"
}

# Bug: a run that failed, but ended past the time limit, was refused with no job and step.
t_deploylate() {
  local out
  dtsetup '.tunables.testTimeout = 1'; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtset '.next = {status: "completed", conclusion: "failure", updated_at: "2099-01-01T00:00:00Z"} | .jobs[0] |= (.conclusion = "failure" | .steps[1].conclusion = "failure")'
  out=$(loop release 1.1.0 2>&1) && fail "release went on after a deployment that ended too late: $out"
  [ "$(jq -c '.deploy | [.status, .job, .step]' "$RUN")" = '["timed out","staging","Deploy to staging"]' ] && grep -qF '(job staging, step Deploy to staging)' <<<"$out" \
    || fail "a failure past the time limit: $(jq -c .deploy "$RUN") $out"
}

# Bug: a pull request merged on GitHub while the suite ran was deployed: a workflow is started on a branch, and the
# commit was compared only once the run had started.
t_deploymoved() {
  local out new
  # shellcheck disable=SC2016 # the suite's own command: it moves origin's main, as a merge on GitHub does
  dtsetup '' 'g="git --git-dir=$STUB/../origin"; $g update-ref refs/heads/main "$($g -c user.name=t -c user.email=t@example.com commit-tree -p main -m merged "main^{tree}")"'
  out=$(loop release 1.1.0 2>&1) && fail "release went on from a branch that moved: $out"
  new=$(git -C "$T/$CASE/origin" rev-parse main)
  [ "$new" != "$O" ] && [ "$(cat "$STUB/runs")" = run ] && [ "$(dt .runs)" = '[]' ] && ! tagged v1.1.0 \
    && grep -qF "the deployment test could not start: main on GitHub is at ${new:0:12} now, not at ${O:0:12}" <<<"$out" || fail "the commit ${new:0:12}, which no suite tested, was deployed: $(dt .runs) $out"
}

# Bug: with a run-name of the project's own, a run a person started on the same commit was judged, or cancelled, as the
# release's. Theirs (501) passed; the release's (502) fails. With no id from GitHub, none is taken for the release's.
t_deployother() {
  local out
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtset ".title = \"Custom\" | .next.conclusion = \"failure\" | .runs = [{id: 501, display_title: \"Custom\", event: \"workflow_dispatch\", head_sha: \"$O\", status: \"completed\", conclusion: \"success\", updated_at: (now | floor | todate), html_url: \"https://github.com/o/r/actions/runs/501\"}]"
  out=$(loop release 1.1.0 2>&1) && fail "release went out on the run of a person: $out"
  [ "$(jq -c '.deploy | [.status, .runId]' "$RUN")" = '["failed","502"]' ] || fail "not the release's own run was judged: $(jq -c .deploy "$RUN") $out"
  dtset '.noid = true | .runs = [.runs[-1]]'
  out=$(loop release 1.1.0 2>&1) && fail "release went out on a run it cannot tell: $out"
  [ "$(jq -c '.deploy | [.status, .runId]' "$RUN")" = '["unverified",""]' ] && [ "$(dt .cancelled)" = '[]' ] && ! tagged v1.1.0 \
    && grep -qF 'cannot be followed: GitHub gave no id of its run' <<<"$out" || fail "a run with no id: $(dt .cancelled) $(jq -c .deploy "$RUN") $out"
}

# Bug: GitHub gives a run the conclusion success when its only deployment step was skipped (here by runner.os), and the
# release went out with nothing deployed.
t_deployskipped() {
  local out
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtset '(.jobs[0].steps[] | select(.name == "Deploy to staging")).conclusion = "skipped"'
  out=$(loop release 1.1.0 2>&1) && fail "release went on with its deployment step skipped: $out"
  grep -qF "a step was skipped by its condition, runner.os == 'Windows' (job staging, step Deploy to staging)" <<<"$out" \
    && [ "$(jq -r .deploy.status "$RUN")" = unverified ] && ! tagged v1.1.0 || fail "a green run with its deployment step skipped: $(jq -c .deploy "$RUN") $out"
}

# Bugs: the wait on GitHub held the release hold, so no card landed; a card that landed in it went out on the pass of
# the commit before it.
t_deployland() {
  local new
  dtsetup; dtblock
  loop release-run 1.1.0 > "$STUB/run.out" 2>&1 || fail "release-run did not start: $(cat "$STUB/run.out")"
  dtwaits
  [ "$(jq -c '.deploy | [.status, .done, .of, .job, .step]' "$RUN")" = '["running",1,2,"staging","Deploy to staging"]' ] || fail "the record while the deployment runs: $(jq -c .deploy "$RUN")"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" && w=$CARDS/c9 && git worktree add -q --detach "$w" main && echo nine > "$w/9.txt" && git -C "$w" add -A || exit 3
    locked land c9 9 "$w" "title 9 (#9)" "{}"'
  new=$(git -C "$R" rev-parse main)
  [ "$RC" = 0 ] && [ "$new" != "$O" ] || fail "no card landed while the deployment test ran: $(cat "$T/$CASE/run.out")"
  dtpass; dtset '.next = {status: "completed", conclusion: "success"}'
  dtgo; relwait "the release did not end" '.step == "release" and .ended != null'
  jq -e '.state == "refused" and .moved == true and .deploy.status == "passed" and any(.reasons[]; test("a card landed, and that commit has no pass"))' "$RUN" > /dev/null \
    && ! tagged v1.1.0 || fail "the pass of ${O:0:12} stood for ${new:0:12}: $(cat "$RUN")"
  # The record has its end before the run's process lets the release lock go, and a release started between is refused.
  flock -w 60 "$T/$CASE/cards/release/lock" true || fail "the ended release still holds its lock"
  git -C "$R" push -q "$T/$CASE/origin" main && loop release 1.1.0 > "$STUB/run.out" 2>&1 && tagged v1.1.0 || fail "the release of the new commit: $(cat "$STUB/run.out")"
  [ "$(dt '[.runs[].head_sha]')" = "[\"$new\",\"$O\"]" ] || fail "the new commit went out with no deployment test of its own: $(dt .runs)"
}

# Bugs: release-prep was refused while a release waited on GitHub, or ended that release; the two wrote one record; the
# release went on (its checks, tag and push) while the release-prep still ran. The test on GitHub passes while the
# release-prep is held at the end of its suite.
t_deployprep() {
  local pid rel=$T/$CASE/cards/release
  dtsetup; dtblock
  loop release-run 1.1.0 > "$STUB/run.out" 2>&1 || fail "release-run did not start: $(cat "$STUB/run.out")"
  dtwaits; prepblock
  loop release-prep 1.2.0 > "$STUB/prep.out" 2>&1 & pid=$!
  prepwaits; dtpass; dtgo
  relwait "the release did not end its wait" '.version == "1.1.0" and .deploy.status == "passed"'
  prepgo; wait "$pid" || fail "the release-prep beside the release failed: $(cat "$STUB/prep.out")"
  [ "$(jq -c '[.step, .version, .state]' "$rel/prep.json")" = '["release-prep","1.2.0","passed"]' ] || fail "the record of the release-prep: $(cat "$rel/prep.json")"
  # The run's process holds the release lock to its end.
  flock -w 60 "$rel/lock" true && [ "$(jq -c '[.step, .version, .state]' "$RUN")" = '["release","1.1.0","released"]' ] && tagged v1.1.0 && [ "$(dt '[.runs[].id]')" = '[501]' ] \
    || fail "the release did not go out on its own test: $(cat "$RUN" "$rel/run.log")"
  grep -qF 'the release goes on once the release-prep beside it ends' "$rel/run.log" || fail "the release did not wait for the release-prep: $(cat "$rel/run.log")"
}

# Bugs: a release-prep that outlived its release let another run, or an engine restart, start beside it; the stop of the
# release ended the release-prep too, or left the test on GitHub; no stop reached the release-prep.
t_deployprepstop() {
  local out rel=$T/$CASE/cards/release
  dtsetup; dtblock
  loop release-run 1.1.0 > "$STUB/run.out" 2>&1 || fail "release-run did not start: $(cat "$STUB/run.out")"
  dtwaits; prepblock
  out=$(loop release-run prep 1.2.0 2>&1) && grep -qF "$rel/prep.log" <<<"$out" || fail "release-run prep was refused while a release waits on GitHub: $out"
  prepwaits
  out=$(loop release-prep 1.3.0 2>&1) && fail "a second release-prep ran beside the first: $out"
  out=$(loop release-run stop 1.1.0 2>&1) || fail "the stop of the release failed: $out"
  [ "$(jq -c '[.version, .state, .deploy.status]' "$RUN")" = '["1.1.0","stopped","cancelled"]' ] && [ "$(dt .cancelled)" = '[501]' ] && [ "$(jq .ended "$rel/prep.json")" = null ] \
    || fail "the stop of the release: $(dt .cancelled) $(cat "$RUN" "$rel/prep.json")"
  out=$(loop release-run 1.1.0 2>&1) && fail "a release started beside the release-prep: $out"
  grep -qF 'is already running; this one is not started' <<<"$out" || fail "the refusal beside the release-prep: $out"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'relunder || exit 3; relfreeze; [ "$?:$RELBUSY" = "1:$REPO" ]'; [ "$RC" = 0 ] || fail "an engine restart does not wait for the release-prep ($RC): $(cat "$T/$CASE/run.out")"
  out=$(loop release-run stop 1.2.0 2>&1) && [ "$(jq -c '[.version, .state]' "$rel/prep.json")" = '["1.2.0","stopped"]' ] && flock -n "$rel/prep.lock" true \
    || fail "the release-prep was not stopped: $(cat "$rel/prep.json") $out"
}

# Bug: a descriptor open on prep.lock stood for a lock that nobody held through it, so a second release, or a second
# release-prep, ran beside a release that waits on GitHub and wrote its records.
t_deploylock() {
  local out pid held open rel=$T/$CASE/cards/release
  dtsetup; dtblock; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  loop release 1.1.0 > "$STUB/run.out" 2>&1 & pid=$!
  dtwaits; dtpass # passed on GitHub, so a second release that is let in ends too
  cp "$rel/deploy.json" "$STUB/deploy.was"
  exec {open}>>"$rel/prep.lock"
  out=$(CONVEYOR_RELEASE_LOCK=$open loop release 1.1.0 2>&1) && fail "a second release ran on an open prep.lock: $out"
  grep -qF 'is already running; this one is not started' <<<"$out" && cmp -s "$rel/deploy.json" "$STUB/deploy.was" && ! tagged v1.1.0 \
    || fail "the second release on an open prep.lock: $(cat "$rel/deploy.json") $out"
  # Another process's release-prep holds prep.lock: a descriptor of a second open does not hold it.
  exec {held}>>"$rel/prep.lock"; flock -n "$held" || fail "prep.lock could not be taken"
  out=$(CONVEYOR_RELEASE_LOCK=$open loop release-prep 1.2.0 2>&1) && fail "a second release-prep ran on an open prep.lock: $out"
  grep -qF 'is already running; this one is not started' <<<"$out" || fail "the second release-prep on an open prep.lock: $out"
  exec {held}>&- {open}>&-
  dtgo; wait "$pid" && tagged v1.1.0 || fail "the release that waited did not go out: $(cat "$STUB/run.out")"
}

# Bug: a release-prep given an open, unlocked prep.lock began beside a release that was not waiting on GitHub, and wrote
# its version into that release's hold. The release is held in its suite while the release-prep is asked.
t_deploylocksuite() {
  local out pid hold open rc='' rel=$T/$CASE/cards/release
  # shellcheck disable=SC2016 # expanded in the suite
  dtsetup '' 'echo suite > "$STUB/suitein"; read -r _ < "$STUB/suitego"'
  mkfifo "$STUB/suitein" "$STUB/suitego" "$STUB/prepend" && exec 5<> "$STUB/suitein" 6<> "$STUB/prepend" || fail "the suite's wait could not be set up"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'echo "$RELHOLD"'; hold=$(tail -n 1 "$T/$CASE/run.out")
  loop release 1.1.0 > "$STUB/run.out" 2>&1 & pid=$!
  read -r -t 120 _ <&5 || fail "the release's suite did not start: $(cat "$STUB/run.out")"
  exec {open}>>"$rel/prep.lock"
  { CONVEYOR_RELEASE_LOCK=$open loop release-prep 1.2.0 > "$STUB/prep.out" 2>&1; echo $? >&6; } &
  # A release-prep that is let in waits for the release's hold, and so gives no exit here.
  read -r -t 60 rc <&6; out=$(cat "$STUB/prep.out")
  [ "$rc" = 2 ] && grep -qF 'is already running; this one is not started' <<<"$out" && [ "$(cat "$hold")" = 1.1.0 ] && [ ! -e "$rel/prep.json" ] \
    || fail "release-prep on an open prep.lock beside a release in its suite (exit $rc, hold $(cat "$hold")): $out"
  exec {open}>&- 5<&- 6<&-
  echo go > "$STUB/suitego"; wait "$pid" && tagged v1.1.0 || fail "the release did not go out: $(cat "$STUB/run.out")"
}

# The notes of 1.2.0 saved, and a push under way: it holds its share of the landing lock, as holdtake() takes it, until
# pushends.
pushes() {
  local x
  mkdir -p "$ST/release" && printf '# 1.2.0\n\n## Fixes\n\n- A fix\n' > "$ST/release/1.2.0.md" && mkfifo "$STUB/pushup" "$STUB/pushgo" || fail "the push could not be set up"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'holdtake; echo "$?" > "$STUB/pushup"; read -r _ < "$STUB/pushgo"' &
  read -r x < "$STUB/pushup" && [ "$x" = 0 ] || fail "the push did not take its share of the landing lock"
}
pushends() { echo go > "$STUB/pushgo"; }

# Bugs: with no release running, a release-prep given open descriptors of prep.lock and the release hold wrote prep.json,
# which the Board does not show, as if it ran beside a release; and it began its suite while a push was under way.
t_deployprepalone() {
  local open hold land hf line='' out='' rel=$T/$CASE/cards/release
  dtsetup; mkdir -p "$rel"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'echo "$RELHOLD"'; hf=$(tail -n 1 "$T/$CASE/run.out")
  pushes
  exec {open}>>"$rel/prep.lock" {hold}>>"$hf" {land}>>"${hf%.hold}.landing" || fail "the locks could not be opened"
  exec 5< <(CONVEYOR_RELEASE_LOCK=$open CONVEYOR_RELEASE_HOLD=$hf CONVEYOR_RELEASE_HOLD_FDS="$hold $land" loop release-prep 1.2.0 2>&1)
  exec {open}>&- {hold}>&- {land}>&-
  while [[ $line != *'a push runs: the run starts once it ends'* ]]; do
    read -r -t 60 line <&5 || fail "release-prep did not wait for the push: $out"
    out+=$line$'\n'
  done
  [ ! -e "$RUN" ] && [[ $out != *'the suite runs on'* ]] || fail "release-prep began while a push was under way: $out"
  pushends; out+=$(cat <&5); exec 5<&-
  [ "$(jq -c '[.step, .version, .state]' "$RUN")" = '["release-prep","1.2.0","passed"]' ] && [ ! -e "$rel/prep.json" ] \
    || fail "the record of a release-prep with no release beside it: $(cat "$RUN" "$rel/prep.json" 2>&1) $out"
}

# Bug: a release-run prep begun beside a release wrote over that release's record, which `release-run deploy again` reads,
# when its deployment failed before the release-prep read the record. A push holds the release-prep there meanwhile.
t_deployprephanded() {
  local pid out rel=$T/$CASE/cards/release
  dtsetup; dtblock; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  loop release 1.1.0 > "$STUB/run.out" 2>&1 & pid=$!
  dtwaits; pushes
  out=$(loop release-run prep 1.2.0 2>&1) || fail "release-run prep did not start: $out"
  dtset '.runs[0] += {status: "completed", conclusion: "failure"} | .jobs[1] += {status: "completed", conclusion: "failure"} | .jobs[1].steps[0].conclusion = "failure"'
  dtgo; wait "$pid" && fail "the release went out over a failed deployment: $(cat "$STUB/run.out")"
  [ ! -e "$rel/prep.json" ] || fail "the release-prep did not wait for the push: $(cat "$rel/prep.log")"
  pushends; flock -w 120 "$rel/prep.lock" true || fail "the release-prep did not end: $(cat "$rel/prep.log")"
  [ "$(jq -c '[.step, .version, .state, .deploy.status]' "$RUN")" = '["release","1.1.0","refused","failed"]' ] \
    && [ "$(jq -c '[.step, .version, .state]' "$rel/prep.json")" = '["release-prep","1.2.0","passed"]' ] \
    || fail "the records of a release-prep whose release failed first: $(cat "$RUN" "$rel/prep.json" "$rel/prep.log" 2>&1)"
}

# Bug: a release tagged a commit whose suite failed during its wait: the pass it began on was a box's, and the suite of
# a release-prep on this machine then posted a failure on the same commit.
t_deployprepred() {
  local out pid
  dtsetup '' false; dtblock; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  loop release 1.1.0 > "$STUB/run.out" 2>&1 & pid=$!
  dtwaits; prepblock
  out=$(loop release-run prep 1.2.0 --machine local 2>&1) || fail "release-run prep did not start: $out"
  prepwaits; dtpass; dtgo
  relwait "the release did not end its wait" '.version == "1.1.0" and .deploy.status == "passed"'
  prepgo; wait "$pid" && fail "the release went out over a suite that failed in its wait: $(cat "$STUB/run.out")"
  grep -qF "the newest conveyor/release-suite status of that commit is failure" "$STUB/run.out" && ! tagged v1.1.0 \
    && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$O" ] && [ "$(jq -r .state "$RUN")" = refused ] || fail "the release over a suite that failed in its wait: $(cat "$RUN" "$STUB/run.out")"
}

# Bug: release-prep started beside a release that was past its wait and could be tagging: its record can still say that
# the test runs, but it holds the release hold again. The other actor is a process with that record, lock and hold.
t_deployprephold() {
  local out hold pid
  dtsetup; mkdir -p "$T/$CASE/cards/release" && mkfifo "$STUB/up" "$STUB/end" || fail "the release could not be set up"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'echo "$RELHOLD"'; hold=$(tail -n 1 "$T/$CASE/run.out")
  # shellcheck disable=SC2016 # expanded in the script
  printf '%s\n' 'exec 5>> "$1" 6>> "$2" && flock 5 && flock 6 && echo up > "$STUB/up"' 'read -r _ < "$STUB/end"' > "$STUB/conveyor.sh"
  bash "$STUB/conveyor.sh" "$T/$CASE/cards/release/lock" "$hold" & pid=$!
  read -r _ < "$STUB/up"
  jq -n --argjson p "$pid" '{kind: "release", step: "release", version: "1.1.0", since: "2026-12-30T10:00:00Z", ended: null, state: "running", pid: $p, deploy: {status: "running"}}' > "$RUN"
  out=$(loop release-prep 1.1.0 2>&1) && fail "release-prep ran beside a release past its wait: $out"
  grep -qF 'is already running; this one is not started' <<<"$out" && kill -0 "$pid" && [ "$(jq .ended "$RUN")" = null ] || fail "a release past its wait was ended: $(cat "$RUN") $out"
  echo end > "$STUB/end"; wait "$pid"
}

# Bug: a stopped release left its deployment running on GitHub.
t_deploystop() {
  local out
  dtsetup; dtblock
  loop release-run 1.1.0 > "$STUB/run.out" 2>&1 || fail "release-run did not start: $(cat "$STUB/run.out")"
  dtwaits
  out=$(loop release-run stop 1.1.0 2>&1) || fail "the stop failed: $out"
  [ "$(dt .cancelled)" = '[501]' ] && [ "$(jq -c '[.state, .deploy.status]' "$RUN")" = '["stopped","cancelled"]' ] && ! tagged v1.1.0 \
    || fail "the stop left the deployment test: $(dt .cancelled) $(cat "$RUN") $out"
}

# Bug: a release killed in its wait left a deployment on GitHub, and the next release started a second one beside it.
t_deployleft() {
  local out f=$T/$CASE/cards/release/deploy.json
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtset '.jobs[0].steps[1].conclusion = "failure" | .next.conclusion = "failure"'
  loop release 1.1.0 > "$STUB/run.out" 2>&1 && fail "the first release did not stop: $(cat "$STUB/run.out")"
  # The record a killed release leaves, of the same commit: its run is read, and no other one starts.
  left() { jq -c "$1" "$f" > "$f.new" && mv "$f.new" "$f"; }
  left '.status = "running"'
  loop release 1.1.0 > "$STUB/run.out" 2>&1 && fail "the release went on over the run that failed: $(cat "$STUB/run.out")"
  [ "$(dt '.runs | length')" = 1 ] || fail "a second deployment started beside the one left: $(dt .runs)"
  # Of another commit: it is cancelled before a new one starts.
  left '.status = "running" | .sha = "0000000000000000000000000000000000000000"'
  dtset '.jobs[0].steps[1].conclusion = "success" | .next.conclusion = "success"'
  out=$(loop release 1.1.0 2>&1) && tagged v1.1.0 && [ "$(dt .cancelled)" = '[501]' ] && [ "$(dt '.runs | length')" = 2 ] \
    || fail "the deployment left on another commit was not cancelled first: $(dt '[.cancelled, (.runs | length)]') $out"
}

# Bugs: a project with no workflow chosen asked Actions of GitHub; Release without tests waited on the deployment test,
# or did not say that it left it out.
t_deploynone() {
  local out
  dtsetup
  out=$(loop release-run skip 1.1.0 --by owner 2>&1) && tagged v1.1.0 && grep -qF 'without the test suite, remote CI checks or the deployment test' <<<"$out" \
    || fail "release-run skip with a workflow chosen: $out"
  ctlset '.deployChecksWorkflow = null'
  out=$({ printf '# 1.2.0\n\n## Fixes\n\n- A fix\n' > "$R/docs/releases/1.2.0.md" && git -C "$R" add -A && git -C "$R" commit -qm 'fix: A fix' && git -C "$R" push -q "$T/$CASE/origin" main; } 2>&1) || fail "the notes could not be committed: $out"
  out=$(loop release 1.2.0 2>&1) && tagged v1.2.0 || fail "release with no workflow chosen: $out"
  [ ! -e "$STUB/dt.calls" ] || fail "a release with no deployment test asked GitHub's Actions: $(cat "$STUB/dt.calls")"
}

# Bugs: release-prep omitted suiteEnded, snapshot dropped concurrent release/prep.json, or omitted githubJobs
# (setup jobs, unknown future *-job.json files, suite probe asOf, and card github check outcomes).
t_deploysnapjobs() {
  local out snap st rel=$T/$CASE/cards/release ghc
  dtsetup
  fx_in 'printf "%s\n" "${STATE%/*}"'
  st=$(cat "$T/$CASE/run.out")
  ghc=$st/github-checks
  mkdir -p "$ghc"
  jq -cn --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{purpose:"card",kind:"setup",state:"running",step:"test",startedAt:$t,endedAt:null}' > "$ghc/card-job.json"
  jq -cn --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{kind:"canary-job",state:"awaiting-quorum",startedAt:$t}' > "$ghc/canary-job.json"
  jq -cn '{blob:"abc123",runId:"probe-1",state:"passed",at:"2027-01-01T11:00:00Z",checkedAt:"2027-01-01T11:05:00Z",url:"https://github.com/o/r/actions/runs/77"}' \
    > "$st/suite-actions-probe.json"
  jq -cn --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{card:"c-gh1",issue:7,step:"github",result:"skipped",time:$t,tokens:{claude:0,codex:0},sha:"",repo:"main",title:"gh test",runId:"88",url:"https://github.com/o/r/actions/runs/88",commit:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",reason:"skipped by owner",skippedBy:"owner"}' \
    >> "$st/cards.jsonl"
  out=$(loop release 1.1.0 2>&1) && tagged v1.1.0 || fail "release did not finish: $out"
  jq -e '.suiteEnded | type == "string" and length > 0' "$RUN" >/dev/null || fail "release record lacks suiteEnded: $(cat "$RUN")"
  jq -cn --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{kind:"release",step:"release-prep",version:"1.2.0",state:"running",since:$t,ended:null,sha:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",pid:999999}' \
    > "$rel/prep.json"
  snap=$(loop snapshot --fresh) || fail "snapshot failed"
  jq -e '(.suites[] | select(.kind == "release" and .step == "release") | (.suiteEnded | type == "string") and (.prep.version == "1.2.0"))
    and (.suites | any(.kind == "release" and .step == "release-prep" and .version == "1.2.0"))' <<<"$snap" >/dev/null \
    || fail "snapshot lacks suiteEnded or prep.json: $(jq -c '.suites' <<<"$snap")"
  jq -e '(.health.githubJobs.jobs | any(.id == "card" and .kind == "setup" and .state == "running"))
    and (.health.githubJobs.jobs | any(.kind == "canary-job" and .state == "awaiting-quorum"))
    and (.health.githubJobs.probe | .state == "passed" and .checkedAt == "2027-01-01T11:05:00Z")
    and (.health.githubJobs.cardChecks | any(.card == "c-gh1" and .result == "skipped" and .runId == "88"))' <<<"$snap" >/dev/null \
    || fail "snapshot health.githubJobs missing expected records: $(jq -c '.health.githubJobs' <<<"$snap")"
}
