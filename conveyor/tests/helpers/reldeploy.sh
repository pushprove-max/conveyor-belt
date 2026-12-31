# SPDX-License-Identifier: Apache-2.0
# Case helpers of the deployment test of a release (lib/reldeploy.sh), against a GitHub stand-in: each file that uses
# one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/ghorigin.sh"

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
# The next post of the suite's status waits, when the case asks (prepblock): the case acts while a release-prep runs.
if [[ " $* " == *" context=conveyor/release-suite "* ]] && mv "$STUB/blockpost" "$STUB/blockpost.done" 2>/dev/null; then echo posts 1<> "$STUB/posts"; read -r _ < "$STUB/postgo"; fi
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
# The run of dtblock passes on GitHub.
dtpass() { dtset '.runs[0] += {status: "completed", conclusion: "success"} | .jobs[1] += {status: "completed", conclusion: "success"} | .jobs[1].steps[0].conclusion = "success"'; }
# The next release-prep, of 1.2.0 with its notes saved, waits at the end of its suite until prepgo. prepwaits returns
# once it waits there.
prepblock() { mkdir -p "$ST/release" && printf '# 1.2.0\n\n## Fixes\n\n- A fix\n' > "$ST/release/1.2.0.md" && mkfifo "$STUB/posts" "$STUB/postgo" && : > "$STUB/blockpost" && exec 6<> "$STUB/posts" || fail "the release-prep's wait could not be set up"; }
prepwaits() { local x; read -r -t 120 x <&6 && [ "$x" = posts ] || fail "no release-prep ran: $(cat "$STUB/prep.out" "$T/$CASE/cards/release/prep.log" 2>&1)"; exec 6<&-; }
prepgo() { echo go > "$STUB/postgo"; }
tagged() { [ -n "$(git -C "$T/$CASE/origin" tag -l "$1")" ]; }
