#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the deployment test of a release (lib/reldeploy.sh), through `release` and `release-run`, against a
# GitHub stand-in.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ghorigin.sh"

# runsetup with a suite that passes, a GitHub origin and deploy.yml on main, chosen for the deployment test. O is main's
# head, the commit to release. $STUB/dt.json is what GitHub holds: runs, by id from 501, and the runs cancelled. Its
# next field is what a run started next is (status and conclusion), jobs the jobs of every run, title the name of each
# run (else the release's id is in it), and noid true makes GitHub's answer to a start give no run id. A run's suite is
# the suite's commit status when it started. $STUB/dt.calls has each call to Actions.
dtsetup() { # [jq filter of the pack] [suite command]
  runsetup "${2:-true}"
  mkdir -p "$R/.github/workflows" && cat > "$R/.github/workflows/deploy.yml" <<'EOF'
name: deploy
run-name: conveyor-deploy ${{ inputs.conveyor_run }}
on:
  workflow_dispatch:
    inputs:
      conveyor_run: {type: string}
      commit: {type: string}
jobs:
  staging:
    runs-on: ubuntu-latest
    steps:
      - name: Deploy to staging
        if: runner.os == 'Windows'
        run: ./deploy.sh
      - name: Report
        if: failure()
        run: ./report.sh
EOF
  [ -z "${1:-}" ] || tune "$1"
  git -C "$R" add -A && git -C "$R" commit -qm 'ci: deploy to staging' && git -C "$R" push -q origin main || fail "the workflow could not be committed"
  O=$(git -C "$R" rev-parse HEAD)
  ghorigin
  ctlset '.deployChecksWorkflow = ".github/workflows/deploy.yml"'
  jq -n '{runs: [], cancelled: [], next: {status: "completed", conclusion: "success"}, jobs: [
    {id: 1, name: "staging", status: "completed", conclusion: "success", steps: [
      {name: "Set up job", status: "completed", conclusion: "success"}, {name: "Deploy to staging", status: "completed", conclusion: "success"},
      {name: "Report", status: "completed", conclusion: "skipped"}]}]}' > "$STUB/dt.json"
  mv "$STUB/gh" "$STUB/gh.fixture"
  # stub: GitHub's Actions and contents of o/r, which the fixture's gh does not hold; every other call is the fixture's
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
D=$STUB/dt.json G="$STUB/../origin"
put() { exec 9> "$D.lock"; flock 9; jq -c "$@" "$D" > "$D.new" && mv "$D.new" "$D"; }
ep=''; for x; do case $x in repos/o/r/*) ep=${x#repos/o/r}; break ;; esac; done
[ "$1" = api ] && [ -n "$ep" ] || exec "$STUB/gh.fixture" "$@"
echo "$ep" >> "$STUB/dt.calls"
case $ep in
  /contents/*) p=${ep#/contents/}; git --git-dir="$G" show "${ep#*ref=}:${p%%\?*}" | base64 | jq -Rsc '{content: .}' ;;
  */dispatches)
    in=$(p=''; for x; do [ "$p" != --input ] || cat "${x/#%-//dev/stdin}"; p=$x; done); sha=$(git --git-dir="$G" rev-parse "refs/heads/$(jq -r .ref <<<"$in")") || exit 1
    put --argjson in "$in" --arg sha "$sha" --argjson st "$(cat "$STUB/statuses" 2>/dev/null || echo '[]')" '(501 + (.runs | length)) as $id | .runs = [{updated_at: (now | floor | todate)} + .next + {id: $id, html_url: "https://github.com/o/r/actions/runs/\($id)",
      display_title: (.title // "conveyor-deploy \($in.inputs.conveyor_run)"), event: "workflow_dispatch", head_sha: $sha, in: $in, suite: $st[0].state}] + .runs'
    jq -c 'if .noid or (.runs[0].in.return_run_details | not) then empty else .runs[0] | {workflow_run_id: .id, html_url} end' "$D" ;;
  /git/ref/heads/*) jq -n --arg s "$(git --git-dir="$G" rev-parse "refs/heads/${ep#/git/ref/heads/}")" '{object: {sha: $s}}' ;;
  */runs\?*) jq -c '{workflow_runs: .runs}' "$D" ;;
  */jobs*) jq -c '{total_count: (.jobs | length), jobs}' "$D" ;;
  */cancel) put --argjson id "$(basename "${ep%/cancel}")" '.cancelled += [$id]' ;;
  /actions/runs/*)
    # The second read of a run waits, when the case asks (dtblock): the case acts while the release waits.
    if mv "$STUB/block2" "$STUB/block.done" 2>/dev/null || { mv "$STUB/block" "$STUB/block2" 2>/dev/null; false; }; then echo waits 1<> "$STUB/waits"; read -r _ < "$STUB/go"; fi
    jq -c --argjson id "${ep##*/}" '.runs[] | select(.id == $id)' "$D" ;;
  *) echo "the stand-in has no $ep" >&2; exit 1 ;;
esac
EOF
  chmod +x "$STUB/gh"
  export CONVEYOR_RELDEPLOY_POLL_SEC=0
}
dt() { jq -c "$1" "$STUB/dt.json"; }
dtset() { jq -c "$1" "$STUB/dt.json" > "$STUB/dt.new" && mv "$STUB/dt.new" "$STUB/dt.json"; }
# The next run goes on, and the release's second read of it waits until dtgo. dtwaits returns once it waits there.
dtblock() {
  dtset '.next = {status: "in_progress", conclusion: null} | .jobs = [{id: 1, name: "build", status: "completed", conclusion: "success", steps: [{name: "Compile", conclusion: "success"}]},
    {id: 2, name: "staging", status: "in_progress", conclusion: null, steps: [{name: "Deploy to staging", status: "in_progress", conclusion: null}]}]'
  mkfifo "$STUB/waits" "$STUB/go" && : > "$STUB/block" || fail "the wait could not be set up"
  exec 7<> "$STUB/waits"
}
dtwaits() { local x; read -r -t 120 x <&7 && [ "$x" = waits ] || fail "the release did not wait on GitHub: $(cat "$T/$CASE/cards/release/run.log" "$RUN" 2>&1)"; exec 7<&-; }
dtgo() { echo go > "$STUB/go"; }
tagged() { [ -n "$(git -C "$T/$CASE/origin" tag -l "$1")" ]; }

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
  dtset '.runs[0] += {status: "completed", conclusion: "success"} | .next = {status: "completed", conclusion: "success"} | .jobs[1] += {status: "completed", conclusion: "success"} | .jobs[1].steps[0].conclusion = "success"'
  dtgo; relwait "the release did not end" '.step == "release" and .ended != null'
  jq -e '.state == "refused" and .moved == true and .deploy.status == "passed" and any(.reasons[]; test("a card landed, and that commit has no pass"))' "$RUN" > /dev/null \
    && ! tagged v1.1.0 || fail "the pass of ${O:0:12} stood for ${new:0:12}: $(cat "$RUN")"
  # The record has its end before the run's process lets the release lock go, and a release started between is refused.
  flock -w 60 "$T/$CASE/cards/release/lock" true || fail "the ended release still holds its lock"
  git -C "$R" push -q "$T/$CASE/origin" main && loop release 1.1.0 > "$STUB/run.out" 2>&1 && tagged v1.1.0 || fail "the release of the new commit: $(cat "$STUB/run.out")"
  [ "$(dt '[.runs[].head_sha]')" = "[\"$new\",\"$O\"]" ] || fail "the new commit went out with no deployment test of its own: $(dt .runs)"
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
