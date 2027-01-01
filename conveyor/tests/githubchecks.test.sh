#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Tests for `conveyor.sh github-checks` (list, show, setup), YAML patching and untrusted deploy validation,
# deploy secret gating, admin-only control record fields, and control.pushChecks overriding push.ci in lib/ci.sh.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteactions.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/githubchecks.sh"

# Bugs caught: non-GitHub forge not refused before any write; list --json missing workflows, canStart, or checks from
# default and landing branches.
t_ghclistandforge() {
  ghc_setup_stub
  local wf_ok wf_no b64_ok b64_no out rc
  wf_ok=$'name: Dispatchable\non:\n  workflow_dispatch:\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n'
  wf_no=$'name: Push Only\non:\n  push:\n    branches: [main]\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n'
  b64_ok=$(printf '%s' "$wf_ok" | base64 | tr -d '\n\r')
  b64_no=$(printf '%s' "$wf_no" | base64 | tr -d '\n\r')
  sa_cfg '.branches["conveyor/landing"] = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    | .files["main:.github/workflows/a.yml"] = {sha: "1111111111111111111111111111111111111111", content: $ok}
    | .files["main:.github/workflows/b.yml"] = {sha: "2222222222222222222222222222222222222222", content: $no}' \
    --arg ok "$b64_ok" --arg no "$b64_no"
  ghc_cfg '.check_runs["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"] = [{name: "Build", status: "completed", conclusion: "success"}]
    | .statuses["bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"] = [{context: "Lint", state: "pending"}]'
  out=$(loop github-checks list --json 2>&1) || fail "github-checks list --json failed: $out"
  jq -e '(.workflows | length == 2)
    and (.workflows[] | select(.path == ".github/workflows/a.yml") | .name == "Dispatchable" and .canStart == true)
    and (.workflows[] | select(.path == ".github/workflows/b.yml") | .name == "Push Only" and .canStart == false)
    and (.checks | map(.name) == ["Build", "Lint"])' <<<"$out" >/dev/null \
    || fail "unexpected list --json output: $out"

  # Non-GitHub forge refused with reason and zero writes.
  git -C "$R" remote set-url origin git@gitlab.com:owner/repo.git
  for sub in 'list' 'show card new' 'setup card new'; do
    rc=0
    # shellcheck disable=SC2086 # intentionally split subcommand args
    out=$(loop github-checks $sub 2>&1) || rc=$?
    [ "$rc" = 1 ] && grep -q 'not on GitHub host github.com' <<<"$out" \
      || fail "expected non-GitHub refusal for '$sub' (rc=$rc): $out"
  done
  [ ! -s "$STUB/sa/writes.jsonl" ] || fail "non-GitHub remote performed writes: $(cat "$STUB/sa/writes.jsonl")"
}

# Bugs caught: show card new missing default linux, rejecting --os linux,windows,macos, interpolating inputs into run:,
# omitting full SHA pin, or leaking secrets.
t_ghcshowcardnew() {
  ghc_setup_stub
  tune '.worktree.setup = "echo \"hi\"" | .test.full = "bash .conveyor/test-full.sh"'
  local out rc
  out=$(loop github-checks show card new 2>&1) || fail "show card new failed: $out"
  grep -qF '["ubuntu-latest"]' <<<"$out" || fail "default --os should be linux: $out"
  grep -qF 'actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683' <<<"$out" || fail "missing SHA-pinned checkout: $out"
  ! grep -qi 'secrets' <<<"$out" || fail "card workflow must not reference secrets: $out"
  out=$(loop github-checks show card new --os linux,windows,macos 2>&1) || fail "show card new multi-os failed: $out"
  grep -qF '["ubuntu-latest","windows-latest","macos-latest"]' <<<"$out" || fail "missing multi-os matrix: $out"
  rc=0; out=$(loop github-checks show card new --os freebsd 2>&1) || rc=$?
  [ "$rc" = 2 ] && grep -q 'unknown OS' <<<"$out" || fail "expected unknown OS error (rc=$rc): $out"
}

# Bugs caught: show card use rewriting comments/order/existing run-name, or reporting a diff on a file that already has
# workflow_dispatch.inputs.conveyor_run and run-name.
t_ghcshowuse() {
  ghc_setup_stub
  local wf_comments wf_full b64_c b64_f out
  wf_comments=$'# Top comment stays\nname: CI\non:\n  # Keep push comment\n  push:\n    branches: [main]\n  pull_request:\n\n# Jobs comment stays\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok # inline comment\n'
  wf_full=$'name: CI\nrun-name: existing-name-${{ inputs.conveyor_run }}\non:\n  push:\n  workflow_dispatch:\n    inputs:\n      conveyor_run:\n        description: Conveyor run id\n        required: false\n        type: string\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n'
  b64_c=$(printf '%s' "$wf_comments" | base64 | tr -d '\n\r')
  b64_f=$(printf '%s' "$wf_full" | base64 | tr -d '\n\r')
  sa_cfg '.files["main:.github/workflows/ci.yml"] = {sha: "1111111111111111111111111111111111111111", content: $c}
    | .files["main:.github/workflows/ready.yml"] = {sha: "2222222222222222222222222222222222222222", content: $f}' \
    --arg c "$b64_c" --arg f "$b64_f"

  out=$(loop github-checks show card use ci.yml 2>&1) || fail "show card use ci.yml failed: $out"
  grep -qF '+run-name: conveyor-card ${{ inputs.conveyor_run }}' <<<"$out" || fail "diff missing run-name: $out"
  grep -qF '+  workflow_dispatch:' <<<"$out" || fail "diff missing workflow_dispatch: $out"
  grep -qF '+      conveyor_run:' <<<"$out" || fail "diff missing conveyor_run input: $out"
  # No removed lines and no touched comment lines.
  ! grep -qE '^-[^-]' <<<"$out" || fail "diff removed existing lines: $out"
  ! grep -qE '^[+-].*#' <<<"$out" || fail "diff modified a comment line: $out"

  # Already complete file needs no change: it is shown whole, as the Board's Show the file prints it (bug: only a note).
  [ "$(loop github-checks show card use ready.yml 2>/dev/null)" = "${wf_full%$'\n'}" ] || fail "a file that needs no change is not shown"
  out=$(loop github-checks show card use ready.yml 2>&1) || fail "show card use ready.yml failed: $out"
  grep -qF 'needs no change' <<<"$out" || fail "complete file should need no change: $out"
  ! grep -q '^--- ' <<<"$out" || fail "complete file should print no diff: $out"

  # Existing run-name is preserved even when workflow_dispatch needs to be added.
  local wf_rn b64_rn
  wf_rn=$'name: CI\nrun-name: Custom ${{ github.sha }}\non:\n  push:\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n'
  b64_rn=$(printf '%s' "$wf_rn" | base64 | tr -d '\n\r')
  sa_cfg '.files["main:.github/workflows/rn.yml"] = {sha: "3333333333333333333333333333333333333333", content: $c}' --arg c "$b64_rn"
  out=$(loop github-checks show card use rn.yml 2>&1) || fail "show card use rn.yml failed: $out"
  ! grep -qE '^[+-]run-name:' <<<"$out" || fail "existing run-name was modified: $out"
}

# Bugs caught: setup card new not opening 1 PR, not merging at exact head SHA, not dispatching 1 test run,
# or re-opening a duplicate PR / re-dispatching when resumed after a stop at merge or wait.
t_ghcsetupresume() {
  ghc_setup_stub
  local out rc pr_creates merges dispatches
  # Stop at merge step on first call.
  ghc_cfg '.merge_fail = 1 | .wait_miss = 1'
  rc=0; out=$(CONVEYOR_GHCHECKS_WAIT_TRIES=1 CONVEYOR_GHCHECKS_POLL_SEC=0 loop github-checks setup card new 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'could not merge pull request' <<<"$out" \
    || fail "expected merge stop on first call (rc=$rc): $out"
  [ "$(jq -r .step "$ST/github-checks/card-setup.json")" = merge ] \
    || fail "expected saved step=merge: $(cat "$ST/github-checks/card-setup.json")"

  # Second call resumes at merge, merges PR, stops at wait step because file is not on main yet.
  rc=0; out=$(CONVEYOR_GHCHECKS_WAIT_TRIES=1 CONVEYOR_GHCHECKS_POLL_SEC=0 loop github-checks setup card new 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'is not yet on main' <<<"$out" \
    || fail "expected wait stop on second call (rc=$rc): $out"
  [ "$(jq -r .step "$ST/github-checks/card-setup.json")" = wait ] \
    || fail "expected saved step=wait: $(cat "$ST/github-checks/card-setup.json")"

  # Third call resumes at wait, finds file on main, dispatches exactly 1 test run, reaches done.
  out=$(CONVEYOR_GHCHECKS_WAIT_TRIES=1 CONVEYOR_GHCHECKS_POLL_SEC=0 loop github-checks setup card new 2>&1) \
    || fail "third setup call failed: $out"
  [ "$(jq -r .step "$ST/github-checks/card-setup.json")" = done ] \
    || fail "expected saved step=done: $(cat "$ST/github-checks/card-setup.json")"

  pr_creates=$(jq -s '[.[] | select(.cmd == "pr create")] | length' "$STUB/sa/writes.jsonl")
  merges=$(jq -s '[.[] | select(.cmd == "pr merge" and .ok == true)] | length' "$STUB/sa/writes.jsonl")
  dispatches=$(wc -l < "$STUB/sa/dispatches.jsonl")
  [ "$pr_creates" = 1 ] && [ "$merges" = 1 ] && [ "$dispatches" = 1 ] \
    || fail "expected 1 PR, 1 successful merge, 1 dispatch; got pr=$pr_creates merge=$merges dispatch=$dispatches"
  # Confirm exact match-head-commit SHA was passed and identical across retry.
  jq -se '([.[] | select(.cmd == "pr merge")] | length == 2)
    and ([.[] | select(.cmd == "pr merge") | .pr] | unique | length == 1)
    and ([.[] | select(.cmd == "pr merge") | .match] | unique | length == 1)
    and (all(.[] | select(.cmd == "pr merge"); .match | test("^[0-9a-f]{40}$")))' "$STUB/sa/writes.jsonl" >/dev/null \
    || fail "pr merge did not retry exact same PR and head commit SHA: $(cat "$STUB/sa/writes.jsonl")"

  # Fourth call after done performs no extra writes or dispatches.
  out=$(CONVEYOR_GHCHECKS_WAIT_TRIES=1 CONVEYOR_GHCHECKS_POLL_SEC=0 loop github-checks setup card new 2>&1) \
    || fail "fourth setup call failed: $out"
  grep -q 'already complete' <<<"$out" || fail "fourth call did not report already complete: $out"
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" = 1 ] || fail "fourth call dispatched again"
}

# Bugs caught: E1 — after a merge stop, rerunning setup with a changed workflow (e.g. --os linux,windows)
# reused and merged the stale open PR without updating the branch file, then stopped at wait on every retry.
t_ghcsetupstalepr() {
  ghc_setup_stub
  local out rc pr_sha1 pr_sha2 main_yml
  ghc_cfg '.merge_fail = 1'
  rc=0; out=$(CONVEYOR_GHCHECKS_WAIT_TRIES=1 CONVEYOR_GHCHECKS_POLL_SEC=0 loop github-checks setup card new 2>&1) || rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r .step "$ST/github-checks/card-setup.json")" = merge ] \
    || fail "expected merge stop on linux-only setup (rc=$rc): $out"
  pr_sha1=$(jq -r .headSha "$ST/github-checks/card-setup.json")

  out=$(CONVEYOR_GHCHECKS_WAIT_TRIES=1 CONVEYOR_GHCHECKS_POLL_SEC=0 loop github-checks setup card new --os linux,windows 2>&1) \
    || fail "setup card new --os linux,windows after merge stop failed: $out"
  [ "$(jq -r .step "$ST/github-checks/card-setup.json")" = done ] \
    || fail "expected done after stale PR update: $(cat "$ST/github-checks/card-setup.json")"
  pr_sha2=$(jq -r .headSha "$ST/github-checks/card-setup.json")
  [ -n "$pr_sha2" ] && [ "$pr_sha2" != "$pr_sha1" ] \
    || fail "expected PR head SHA to advance from $pr_sha1, got $pr_sha2"
  [ "$(jq -s '[.[] | select(.cmd == "pr create")] | length' "$STUB/sa/writes.jsonl")" = 1 ] \
    || fail "expected single PR reused: $(cat "$STUB/sa/writes.jsonl")"
  jq -se --arg s "$pr_sha2" '([.[] | select(.cmd == "pr merge" and .ok == true)] | length == 1)
    and ([.[] | select(.cmd == "pr merge" and .ok == true)][0].match == $s)' "$STUB/sa/writes.jsonl" >/dev/null \
    || fail "merge did not target updated head SHA $pr_sha2: $(cat "$STUB/sa/writes.jsonl")"
  main_yml=$(jq -r '.files["main:.github/workflows/conveyor-card-checks.yml"].content // ""' "$STUB/sa/config.json" | base64 -d)
  grep -qF '["ubuntu-latest","windows-latest"]' <<<"$main_yml" \
    || fail "merged file on main lacks windows-latest: $main_yml"
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" = 1 ] || fail "expected 1 test dispatch"
}

# Bugs caught: untrusted deploy workflow with branch name (@main), tag (@v4), bad secret syntax, missing permissions,
# or unused write permission accepted and saved; no_target writing a file; valid draft not recording spend.
t_ghcdeploywritevalidate() {
  ghc_setup_stub
  loop control model claude claude-opus-5-6 medium >/dev/null || fail "could not set builder seat"
  # stub: emits scripted Claude stream-json output from $STUB/agent_reply.json for show deploy write
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
text=$(cat "$STUB/agent_reply.json")
jq -cn --arg t "$text" '{type:"assistant",message:{content:[{type:"text",text:$t}]}}'
jq -cn '{type:"result",is_error:false,result:"ok",usage:{input_tokens:100,output_tokens:50,cache_read_input_tokens:0,cache_creation_input_tokens:0}}'
EOF
  chmod +x "$STUB/claude"
  local out rc df="$ST/github-checks/deploy-draft.json"

  # 1. Branch name instead of full 40-hex commit SHA -> refused and not saved.
  jq -cn '{status:"ok",summary:"Deploys staging.",secrets:[],workflow:"name: D\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  d:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@main\n"}' > "$STUB/agent_reply.json"
  rc=0; out=$(loop github-checks show deploy write 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'not pinned to a full 40-character commit SHA' <<<"$out" && [ ! -e "$df" ] \
    || fail "branch-pinned action should be refused (rc=$rc): $out"

  # 2. Bad secret syntax (secrets['TOKEN']) -> refused.
  jq -cn '{status:"ok",summary:"Deploys staging.",secrets:["TOKEN"],workflow:"name: D\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  d:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683\n        env:\n          T: ${{ secrets[\u0027TOKEN\u0027] }}\n"}' > "$STUB/agent_reply.json"
  rc=0; out=$(loop github-checks show deploy write 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'secrets.<NAME>' <<<"$out" && [ ! -e "$df" ] \
    || fail "bracket secret syntax should be refused (rc=$rc): $out"

  # 3. Unused write permission -> refused.
  jq -cn '{status:"ok",summary:"Deploys staging.",secrets:[],workflow:"name: D\non:\n  workflow_dispatch:\npermissions:\n  contents: read\n  packages: write\njobs:\n  d:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683\n"}' > "$STUB/agent_reply.json"
  rc=0; out=$(loop github-checks show deploy write 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'unused write permission' <<<"$out" && [ ! -e "$df" ] \
    || fail "unused write permission should be refused (rc=$rc): $out"

  # 4. no_target -> prints summary and saves no file.
  jq -cn '{status:"no_target",summary:"No staging environment configured.",secrets:[],workflow:""}' > "$STUB/agent_reply.json"
  rc=0; out=$(loop github-checks show deploy write 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'no staging or preview target found' <<<"$out" && [ ! -e "$df" ] \
    || fail "no_target should not save draft (rc=$rc): $out"

  # 5. Valid workflow using built-in GITHUB_TOKEN + STAGING_TOKEN -> saved, GITHUB_TOKEN omitted from Secrets,
  # and spend recorded in testactions-spend.jsonl (E2, E3).
  jq -cn '{status:"ok",summary:"Runs staging smoke deploy.",secrets:["GITHUB_TOKEN","STAGING_TOKEN"],workflow:"name: Deploy Test\nrun-name: conveyor-deploy ${{ inputs.conveyor_run }}\non:\n  workflow_dispatch:\n    inputs:\n      conveyor_run:\n        required: false\n        type: string\npermissions:\n  contents: read\njobs:\n  deploy:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683\n      - name: Smoke deploy staging\n        env:\n          GH_TOK: ${{ secrets.GITHUB_TOKEN }}\n          TOK: ${{ secrets.STAGING_TOKEN }}\n        run: echo staging\n"}' > "$STUB/agent_reply.json"
  out=$(loop github-checks show deploy write 2>&1) || fail "valid deploy write failed: $out"
  [ -s "$df" ] && grep -q 'Secrets: STAGING_TOKEN$' <<<"$out" \
    || fail "valid draft not saved or GITHUB_TOKEN not excluded from secrets: $out"
  [ -s "$ST/testactions-spend.jsonl" ] && jq -e '.step.of == "deploy-write"' "$ST/testactions-spend.jsonl" >/dev/null \
    || fail "deploy write session spend not recorded in testactions-spend.jsonl: $(cat "$ST/testactions-spend.jsonl" 2>/dev/null)"
  [ ! -e "$ST/githubchecks-spend.jsonl" ] \
    || fail "deploy write session wrote unused githubchecks-spend.jsonl"
}

# Bugs caught: setup deploy starting (creating branch/PR/dispatch) while a required repository secret is missing,
# failing to name the missing secret and GitHub's new-secret URL, or (E2) treating built-in GITHUB_TOKEN as missing.
t_ghcdeploymissingsecret() {
  ghc_setup_stub
  local out rc df="$ST/github-checks/deploy-draft.json" wf_tok b64_tok
  mkdir -p "${df%/*}"
  jq -cn '{status:"ok",summary:"Runs staging smoke deploy.",secrets:["STAGING_TOKEN","SMOKE_KEY"],workflow:"name: Deploy Test\nrun-name: conveyor-deploy ${{ inputs.conveyor_run }}\non:\n  workflow_dispatch:\n    inputs:\n      conveyor_run:\n        required: false\n        type: string\npermissions:\n  contents: read\njobs:\n  deploy:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683\n      - name: Deploy\n        env:\n          G: ${{ secrets.GITHUB_TOKEN }}\n          A: ${{ secrets.STAGING_TOKEN }}\n          B: ${{ secrets.SMOKE_KEY }}\n        run: echo ok\n"}' > "$df"
  ghc_cfg '.secrets = ["STAGING_TOKEN"]'
  rc=0; out=$(loop github-checks setup deploy write 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'SMOKE_KEY' <<<"$out" \
    && ! grep -q 'GITHUB_TOKEN' <<<"$out" \
    && grep -q 'https://github.com/o/r/settings/secrets/actions/new' <<<"$out" \
    || fail "expected only SMOKE_KEY missing and new-secret URL (rc=$rc): $out"
  [ ! -s "$STUB/sa/writes.jsonl" ] || fail "setup deploy wrote despite missing secret: $(cat "$STUB/sa/writes.jsonl")"

  # E2: deploy workflow referencing only built-in GITHUB_TOKEN passes secret check with zero repository secrets.
  wf_tok=$'name: Deploy\nrun-name: conveyor-deploy ${{ inputs.conveyor_run }}\non:\n  workflow_dispatch:\n    inputs:\n      conveyor_run:\n        required: false\n        type: string\njobs:\n  d:\n    runs-on: ubuntu-latest\n    steps:\n      - env:\n          T: ${{ secrets.GITHUB_TOKEN }}\n        run: echo ok\n'
  b64_tok=$(printf '%s' "$wf_tok" | base64 | tr -d '\n\r')
  sa_cfg '.files["main:.github/workflows/deploy.yml"] = {sha: "1111111111111111111111111111111111111111", content: $c}' --arg c "$b64_tok"
  "$STUB/ghc_origin" || fail "could not put deploy.yml on origin"
  ghc_cfg '.secrets = []'
  out=$(CONVEYOR_GHCHECKS_WAIT_TRIES=1 CONVEYOR_GHCHECKS_POLL_SEC=0 loop github-checks setup deploy use deploy.yml 2>&1) \
    || fail "setup deploy use with GITHUB_TOKEN failed: $out"
  [ "$(jq -r .step "$ST/github-checks/deploy-setup.json")" = done ] \
    || fail "expected deploy setup done with GITHUB_TOKEN: $(cat "$ST/github-checks/deploy-setup.json")"
}

# Bugs caught: a job that sets the card check while its test run failed, also when someone else starts the same workflow on
# the same commit just before the job does, or after it with the title of the job's run, and that run passes; Try again opening a second pull request in place of a new
# test run; a second start beside a running job; a process that is gone shown as running for ever; an Undo of the setting
# refused as no setting.
t_ghcjobsetup() {
  ghc_setup_stub
  local out rc=0 wf=.github/workflows/conveyor-card-checks.yml fd job="$ST/github-checks/card-job.json"
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  ghc_cfg '.run_ends = ["failure", "success"] | .rival = true | .copy = true'
  sa_cfg '.jobs["201"] = [{id: 7, name: "test <img src=x>", conclusion: "failure", steps: [{name: "Run tests", conclusion: "failure"}]}]'
  out=$(loop github-checks start setup card new --os linux 2>&1) || fail "start setup did not start: $out"
  ghc_job_end card
  out=$(loop github-checks state --json) || fail "state --json failed: $out"
  jq -e '.deploy == null and (.card | .state == "failed" and .step == "test" and .adds == true and .url == "https://github.com/o/r/actions/runs/201"
      and (.reason | contains("test <img src=x>, Run tests")))' <<<"$out" >/dev/null || fail "failed test run is not the job's reason: $out"
  [ "$(loop control | jq -r .cardChecksWorkflow)" = null ] || fail "a failed test run set the card check"

  # Try again: the same start goes on at the test run.
  loop github-checks start setup card new --os linux >/dev/null || fail "second start refused"
  ghc_job_end card
  jq -e --arg w "$wf" '.state == "done" and .workflow == $w and .reason == ""' "$job" >/dev/null || fail "second start did not end done: $(cat "$job")"
  [ "$(loop control | jq -r .cardChecksWorkflow)" = "$wf" ] || fail "a passed test run did not set the card check"
  [ "$(jq -s '[.[] | select(.cmd == "pr create")] | length' "$STUB/sa/writes.jsonl")" = 1 ] && [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" -eq 2 ] \
    || fail "Try again did not go on at the test run: $(cat "$STUB/sa/writes.jsonl")"
  CONVEYOR_UNDOES="[[\"card-checks\",[\"workflow\",\"$wf\"]]]" loop control card-checks workflow clear >/dev/null || fail "Undo of the card check refused"

  # The lock is held: running, and no second job. The lock is free: the process is gone.
  jq -c '.state = "running"' "$job" > "$job.new" && mv "$job.new" "$job"
  exec {fd}>>"$ST/github-checks/card-job.lock"
  flock "$fd"
  out=$(loop github-checks start setup card new --os linux 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == *'running already'* ]] || fail "a second job was not refused (rc=$rc): $out"
  [ "$(loop github-checks state --json | jq -r .card.state)" = running ] || fail "a job that holds its lock is not running"
  exec {fd}>&-
  loop github-checks state --json | jq -e '.card.state == "failed" and .card.reason == "it stopped before it ended"' >/dev/null \
    || fail "a job with no process is shown as running"
  rc=0; CONVEYOR_CARD=c1 loop github-checks start write >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && [ ! -e "$ST/github-checks/deploy-job.json" ] || fail "a card session could start a job"
}

# Bug caught: a workflow whose own run-name does not show conveyor_run is set by another run of the same commit that
# passed, or never set, as its runs have no title to know them by.
t_ghcjobrunid() {
  ghc_setup_stub
  local wf=$'name: Deploy\nrun-name: Deploy it\non:\n  workflow_dispatch:\n    inputs:\n      conveyor_run:\n        type: string\njobs:\n  d:\n    runs-on: x\n    steps:\n      - run: echo ok\n'
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  sa_cfg '.files["main:.github/workflows/deploy.yml"] = {sha: "2222222222222222222222222222222222222222", content: $c}' --arg c "$(printf '%s' "$wf" | base64 | tr -d '\n\r')"
  "$STUB/ghc_origin" || fail "could not put deploy.yml on origin"
  ghc_cfg '.run_ends = ["cancelled", "success"] | .run_title = "Deploy it" | .rival = true'
  loop github-checks start setup deploy use deploy.yml >/dev/null || fail "start refused"
  ghc_job_end deploy
  loop github-checks state --json | jq -e '.deploy.state == "failed" and .deploy.reason == "the test run of deploy.yml ended as cancelled"' >/dev/null \
    || fail "the job took another run for its own: $(loop github-checks state --json)"
  loop github-checks start setup deploy use deploy.yml >/dev/null || fail "second start refused"
  ghc_job_end deploy
  [ "$(loop control | jq -r .deployChecksWorkflow)" = .github/workflows/deploy.yml ] || fail "a passed run did not set the check: $(loop github-checks state --json)"
}

# Bug caught: the card check set while the workflow is on GitHub's main alone, so the next card, made from main here, has
# a commit without the file. A card that landed here since the last push stays on main.
t_ghcjobmain() {
  ghc_setup_stub
  local wf=.github/workflows/conveyor-card-checks.yml landed
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  : > "$R/landed.txt" && git -C "$R" add landed.txt && git -C "$R" commit -qm landed || fail "could not commit"
  landed=$(git -C "$R" rev-parse main)
  # A file of the user's in the way: main here cannot take GitHub's.
  mkdir -p "$R/.github/workflows" && echo mine > "$R/$wf"
  loop github-checks start setup card new --os linux >/dev/null || fail "start refused"
  ghc_job_end card
  loop github-checks state --json | jq -e '.card.state == "failed" and .card.step == "merge" and (.card.reason | contains("main here could not be brought to it"))' >/dev/null \
    || fail "main without the file did not stop the setup: $(loop github-checks state --json)"
  [ ! -e "$STUB/sa/dispatches.jsonl" ] && [ "$(loop control | jq -r .cardChecksWorkflow)" = null ] && [ "$(cat "$R/$wf")" = mine ] \
    || fail "the setup went on without the file on main here"
  rm "$R/$wf"
  loop github-checks start setup card new --os linux >/dev/null || fail "second start refused"
  ghc_job_end card
  [ "$(loop control | jq -r .cardChecksWorkflow)" = "$wf" ] || fail "Try again did not set the card check: $(loop github-checks state --json)"
  git -C "$R" cat-file -e "main:$wf" && git -C "$R" merge-base --is-ancestor "$landed" main || fail "main here has not both the file and the landed card"
  [ -z "$(git -C "$R" status --porcelain -- .github landed.txt)" ] || fail "the checkout is not at main: $(git -C "$R" status --porcelain)"
  [ "$(jq -s '[.[] | select(.cmd == "pr create")] | length' "$STUB/sa/writes.jsonl")" = 1 ] || fail "Try again opened a second pull request"
}

# Bug caught: a test run that passed the time limit and succeeded later counts for Try again, which starts no new run.
t_ghcjobtimeout() {
  ghc_setup_stub
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  tune '.tunables.testTimeout = 1'
  ghc_cfg '.run_status = "in_progress"'
  loop github-checks start setup card new --os linux >/dev/null || fail "start refused"
  ghc_job_end card
  loop github-checks state --json | jq -e '.card.state == "failed" and .card.step == "test" and (.card.reason | contains("did not end in 1 s (testTimeout); it was cancelled on GitHub (run 201)"))' >/dev/null \
    || fail "the time limit did not stop the setup: $(loop github-checks state --json)"
  # GitHub ended run 201 well after all; the run of Try again, 202, fails.
  tune '.tunables.testTimeout = 60'
  ghc_cfg '.run_status = "completed" | .run_ends = ["success", "cancelled"]'
  loop github-checks start setup card new --os linux >/dev/null || fail "second start refused"
  ghc_job_end card
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" -eq 2 ] && [ "$(loop control | jq -r .cardChecksWorkflow)" = null ] \
    || fail "Try again took the late run for its own: $(loop github-checks state --json)"
}

# Bug caught: GitHub takes the start and shows its run only after the setup gave up, and Try again starts a second
# deployment test beside it. What must stay true: no second start while GitHub can still run the first.
t_ghcjobpending() {
  ghc_setup_stub
  local starts="$STUB/sa/dispatches.jsonl"
  again() { # <poll seconds> <the reason of the failure>
    CONVEYOR_GHCHECKS_POLL_SEC=$1 loop github-checks start setup card new --os linux >/dev/null || fail "start refused"
    ghc_job_end card
    loop github-checks state --json | jq -e --arg w "$2" '.card.state == "failed" and .card.step == "test" and (.card.reason | contains($w))' >/dev/null \
      || fail "the reason is not \"$2\": $(loop github-checks state --json)"
    [ "$(wc -l < "$starts")" -eq 1 ] || fail "a second test run started while the first was pending ($2)"
  }
  ghc_cfg '.run_hidden = true'
  again 0 'does not show its test run yet'
  tune '.tunables.testTimeout = 1'
  again 1 'did not end in 1 s (testTimeout)'
  tune '.tunables.testTimeout = 60'
  again 0 'GitHub took its start but does not show it yet'
  # Now GitHub shows the first run: it is cancelled, and a new one waits until it has ended.
  ghc_cfg '.run_hidden = false | .run_status = "in_progress"'
  again 0 'it was cancelled on GitHub (run 201), but it has not ended'
  ghc_cfg '.run_status = "completed"'
  loop github-checks start setup card new --os linux >/dev/null || fail "last start refused"
  ghc_job_end card
  [ "$(wc -l < "$starts")" -eq 2 ] && [ "$(loop control | jq -r .cardChecksWorkflow)" != null ] \
    || fail "no new test run after the first ended: $(loop github-checks state --json)"
  unset -f again
}

# The start after newer runs of the workflow pushed the ended run 201 off GitHub's first page makes a new test run.
ghc_paged_out_start() {
  ghc_cfg '.run_hidden = false | .run_status = "completed" | .paged_out = 201'
  loop github-checks start setup card new --os linux >/dev/null || fail "last start refused"
  ghc_job_end card
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" -eq 2 ] && [ "$(loop control | jq -r .cardChecksWorkflow)" != null ] \
    || fail "the ended run 201 still holds Try again: $(loop github-checks state --json)"
}

# Bug caught: the job finds its run and does not keep GitHub's id, so after the time limit Try again cannot find the ended
# run behind newer ones, and starts none for a day.
t_ghcjobpaged() {
  ghc_setup_stub
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  tune '.tunables.testTimeout = 1'
  ghc_cfg '.run_status = "in_progress"'
  loop github-checks start setup card new --os linux >/dev/null || fail "start refused"
  ghc_job_end card
  loop github-checks state --json | jq -e '.card.reason | contains("did not end in 1 s (testTimeout)")' >/dev/null \
    || fail "the time limit did not stop the setup: $(loop github-checks state --json)"
  tune '.tunables.testTimeout = 60'
  ghc_paged_out_start
}

# Bug caught: the same, where GitHub shows the run only after the time limit, so a Try again is the first to find it.
t_ghcjobpagedlate() {
  ghc_setup_stub
  tune '.tunables.testTimeout = 1'
  ghc_cfg '.run_hidden = true'
  CONVEYOR_GHCHECKS_POLL_SEC=1 loop github-checks start setup card new --os linux >/dev/null || fail "start refused"
  ghc_job_end card
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  tune '.tunables.testTimeout = 60'
  ghc_cfg '.run_hidden = false | .run_status = "in_progress"'
  loop github-checks start setup card new --os linux >/dev/null || fail "second start refused"
  ghc_job_end card
  loop github-checks state --json | jq -e '.card.reason | contains("(run 201), but it has not ended")' >/dev/null \
    || fail "Try again did not find run 201: $(loop github-checks state --json)"
  ghc_paged_out_start
}

# Bug caught: the check is turned Off and set up again, and the passed run of the first setup turns it on with no new run.
t_ghcjobfresh() {
  ghc_setup_stub
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  ghc_cfg '.run_ends = ["success", "cancelled"]'
  loop github-checks start setup card new --os linux >/dev/null || fail "start refused"
  ghc_job_end card
  loop control card-checks workflow clear >/dev/null || fail "could not turn the card check off"
  loop github-checks start setup card new --os linux >/dev/null || fail "second start refused"
  ghc_job_end card
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" -eq 2 ] && [ "$(loop control | jq -r .cardChecksWorkflow)" = null ] \
    || fail "a new setup took the run of the setup before it: $(loop github-checks state --json)"
}

# Bug caught: a test run that GitHub makes some time after the start, and that ends well after the time limit, turns the
# check on with no failure shown, as the run itself (40 s) took less than the limit (60 s from the start).
t_ghcjoblate() {
  ghc_setup_stub
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  tune '.tunables.testTimeout = 60'
  ghc_cfg '.run_wait = 30 | .run_secs = 40'
  loop github-checks start setup card new --os linux >/dev/null || fail "start refused"
  ghc_job_end card
  loop github-checks state --json | jq -e '.card.state == "failed" and .card.step == "test" and (.card.reason | contains("only after the time limit of a test run, 60 s (testTimeout)"))' >/dev/null \
    || fail "a late success is not a failure: $(loop github-checks state --json)"
  [ "$(loop control | jq -r .cardChecksWorkflow)" = null ] || fail "a late success turned the check on"
  # A run that ends in the limit counts.
  ghc_cfg '.run_secs = 10'
  loop github-checks start setup card new --os linux >/dev/null || fail "second start refused"
  ghc_job_end card
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" -eq 2 ] && [ "$(loop control | jq -r .cardChecksWorkflow)" != null ] \
    || fail "Try again did not start a new run that counts: $(loop github-checks state --json)"
}

# Bug caught: GitHub stops answering while the test run goes, and the reason shown is the run's id of the read before.
t_ghcjobreadfail() {
  ghc_setup_stub
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  ghc_cfg '.run_status = "in_progress" | .runs_down = true'
  loop github-checks start setup card new --os linux >/dev/null || fail "start refused"
  ghc_job_end card
  loop github-checks state --json | jq -e '.card.state == "failed" and (.card.reason | contains("could not be read: gh: Bad Gateway (HTTP 502)"))' >/dev/null \
    || fail "GitHub's error is not the reason: $(loop github-checks state --json)"
}

# Bug caught: the Board's reads of a project on another GitHub host ask github.com when no GH_HOST is set.
t_ghchostreads() {
  ghc_setup_stub
  unset GH_HOST
  tune '.tracker = {type: "github", host: "ghe.example.com"}'
  git -C "$R" remote set-url origin https://ghe.example.com/o/r.git
  ghc_cfg '.host = "ghe.example.com"'
  sa_cfg '.files["main:.github/workflows/a.yml"] = {sha: "1111111111111111111111111111111111111111", content: $c}' \
    --arg c "$(printf 'name: A\non:\n  push:\njobs: {}\n' | base64 | tr -d '\n\r')"
  local out
  out=$(loop github-checks list --json 2>&1) && jq -e '.workflows[0].name == "A"' <<<"$out" >/dev/null || fail "list asked another host: $out"
  out=$(loop github-checks show card use a.yml 2>&1) && [[ $out == *'+run-name:'* ]] || fail "show asked another host: $out"
}

# Bugs caught: "no staging target" shown as a failed session, or its reason lost; folders without their / (a glob of them
# matches no file); a missing key not named to the Board; a draft written again after the user opened it added in place of
# the one they saw.
t_ghcjobwrite() {
  ghc_setup_stub
  loop control model claude claude-opus-5-6 medium >/dev/null || fail "could not set builder seat"
  # stub: the session's reply, as in t_ghcdeploywritevalidate
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
jq -cn '{type:"assistant",message:{content:[{type:"text",text:({status:"no_target",summary:"Only production.",secrets:[],workflow:""} | tojson)}]}}'
jq -cn '{type:"result",is_error:false,result:"ok",usage:{input_tokens:1,output_tokens:1}}'
EOF
  chmod +x "$STUB/claude"
  loop github-checks start write >/dev/null || fail "start write refused"
  ghc_job_end deploy
  loop github-checks state --json | jq -e '.draft == null and .deploy.state == "no_target" and .deploy.reason == "Only production."' >/dev/null \
    || fail "no_target is not the job's end: $(cat "$ST/github-checks/deploy-job.json" "$ST/github-checks/deploy-job.log")"
  jq -cn '{status:"ok",summary:"S.",secrets:["FLY"],workflow:"run-name: d ${{ inputs.conveyor_run }}\non:\n  workflow_dispatch:\n    inputs:\n      conveyor_run:\n        type: string\npermissions: {}\njobs:\n  d:\n    runs-on: x\n    steps:\n      - run: echo ${{ secrets.FLY }}\n"}' > "$ST/github-checks/deploy-draft.json"
  [ "$(loop github-checks secrets deploy write --json)" = '{"missing":["FLY"],"url":"https://github.com/o/r/settings/secrets/actions/new"}' ] \
    || fail "missing key not named: $(loop github-checks secrets deploy write --json 2>&1)"
  local seen draft="$ST/github-checks/deploy-draft.json"
  ghc_cfg '.secrets = ["FLY"]'
  seen=$(loop github-checks state --json | jq -r .draft.hash)
  jq -c '.workflow |= sub("echo "; "echo again ")' "$draft" > "$draft.new" && mv "$draft.new" "$draft"
  loop github-checks start setup deploy write --draft "$seen" >/dev/null || fail "start of the draft refused"
  ghc_job_end deploy
  loop github-checks state --json | jq -e --arg h "$seen" '.deploy.state == "failed" and (.deploy.reason | contains("written again")) and .draft.hash != $h' >/dev/null \
    || fail "another draft than the one seen was set up: $(loop github-checks state --json)"
  [ ! -s "$STUB/sa/writes.jsonl" ] || fail "a draft that was not seen was sent to GitHub: $(cat "$STUB/sa/writes.jsonl")"
  export CONVEYOR_GHCHECKS_POLL_SEC=0
  loop github-checks start setup deploy write --draft "$(loop github-checks state --json | jq -r .draft.hash)" >/dev/null || fail "start of the new draft refused"
  ghc_job_end deploy
  jq -e 'select(.cmd == "pr create")' "$STUB/sa/writes.jsonl" >/dev/null || fail "the draft that was seen was not set up: $(loop github-checks state --json)"
  mkdir -p "$R/app/a b" && : > "$R/app/a b/f" && git -C "$R" add -A && git -C "$R" commit -qm folders
  loop github-checks paths --json | jq -e '.paths | index(["app/"]) and index(["app/a b/"]) and (map(select(test("app/a b/f"))) == [])' >/dev/null \
    || fail "folders not listed: $(loop github-checks paths --json)"
}

# Bugs caught: control.pushChecks failing to override push.ci during release checks, empty pushChecks breaking push.ci,
# card/Foreman callers changing new admin-only fields, or invalid values accepted.
t_ghcpushchecksandcontrol() {
  local out rc sha
  cutsetup 'exit 0'
  mkdir -p "$STUB/ci"
  printf '#!/usr/bin/env bash\n[[ " $* " == *" remote get-url -- "* ]] && { echo https://github.com/o/r.git; exit 0; }\nexec %q "$@"\n' \
    "$(type -P git)" > "$STUB/git" && chmod +x "$STUB/git"
  mv "$STUB/gh" "$STUB/gh.base"
  # stub: returns green for "OldGate" and red for "NewGate" to verify which check list release waits for
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$1 $2 $3" == "api -i repos/"*"/check-runs"* ]]; then
  if [[ $3 == *"NewGate"* ]]; then
    printf 'HTTP/2 200\r\n\r\n{"total_count":1,"check_runs":[{"id":1,"name":"NewGate","status":"completed","conclusion":"failure","app":{"slug":"ci","id":1},"html_url":"https://github.com/o/r/runs/2"}]}\n'
  elif [[ $3 == *"OldGate"* ]]; then
    printf 'HTTP/2 200\r\n\r\n{"total_count":1,"check_runs":[{"id":2,"name":"OldGate","status":"completed","conclusion":"success","app":{"slug":"ci","id":1},"html_url":"https://github.com/o/r/runs/1"}]}\n'
  else
    printf 'HTTP/2 200\r\n\r\n{"total_count":0,"check_runs":[]}\n'
  fi
  exit 0
fi
if [[ "$1 $2 $3" == "api -i repos/"*"/statuses"* ]]; then
  printf 'HTTP/2 200\r\n\r\n[]\n'
  exit 0
fi
exec "$STUB/gh.base" "$@"
EOF
  chmod +x "$STUB/gh"

  sha=$(git -C "$R" rev-parse HEAD)
  tune '.push.ci = ["OldGate"]'

  # 1. With pushChecks empty, push.ci ("OldGate", green) works as before.
  out=$(la_eng eval "cireleasegate '$sha' 1" 2>&1) || fail "empty pushChecks should pass green push.ci: $out"

  # 2. Admin-only guards block card session and Foreman.
  for cmd in 'card-checks wait 5' 'deploy-checks workflow .github/workflows/d.yml' 'push-checks NewGate'; do
    rc=0
    # shellcheck disable=SC2086 # intentionally split control args
    out=$(CONVEYOR_CARD=c1 loop control $cmd 2>&1) || rc=$?
    [ "$rc" = 2 ] || fail "card session allowed control $cmd: rc=$rc $out"
    rc=0
    # shellcheck disable=SC2086 # intentionally split control args
    out=$(CONVEYOR_FOREMAN=1 loop control $cmd 2>&1) || rc=$?
    [ "$rc" = 2 ] || fail "Foreman allowed control $cmd: rc=$rc $out"
  done

  # 3. With pushChecks set to NewGate (red), release gate refuses even though push.ci OldGate is green.
  loop control push-checks NewGate >/dev/null || fail "control push-checks NewGate failed"
  rc=0; out=$(la_eng eval "cireleasegate '$sha' 1" 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'NewGate' <<<"$out" \
    || fail "release gate did not wait for control.pushChecks NewGate (rc=$rc): $out"

  # 4. Clearing pushChecks restores push.ci behavior.
  loop control push-checks clear >/dev/null || fail "control push-checks clear failed"
  out=$(la_eng eval "cireleasegate '$sha' 1" 2>&1) || fail "cleared pushChecks did not restore push.ci: $out"

  # 5. Card checks defaults and bounds validation.
  [ "$(loop control | jq -c '{w:.cardChecksWorkflow,p:.cardChecksPaths,n:.cardChecksWait,r:.cardChecksRepair,d:.deployChecksWorkflow,c:.pushChecks}')" \
    = '{"w":null,"p":[],"n":3,"r":true,"d":null,"c":[]}' ] || fail "unexpected default control values: $(loop control)"
  rc=0; out=$(loop control card-checks wait 21 2>&1) || rc=$?
  [ "$rc" = 2 ] || fail "expected wait=21 refused (rc=$rc): $out"
  loop control card-checks workflow .github/workflows/c.yml >/dev/null || fail "set card-checks workflow failed"
  loop control card-checks paths src/ lib/ >/dev/null || fail "set card-checks paths failed"
  loop control card-checks wait 20 >/dev/null || fail "set card-checks wait 20 failed"
  loop control card-checks repair off >/dev/null || fail "set card-checks repair off failed"
  loop control deploy-checks workflow .github/workflows/d.yml >/dev/null || fail "set deploy-checks workflow failed"
  [ "$(loop control | jq -c '{w:.cardChecksWorkflow,p:.cardChecksPaths,n:.cardChecksWait,r:.cardChecksRepair,d:.deployChecksWorkflow}')" \
    = '{"w":".github/workflows/c.yml","p":["src/","lib/"],"n":20,"r":false,"d":".github/workflows/d.yml"}' ] \
    || fail "unexpected saved control values: $(loop control)"
  la_eng eval '. "$HERE/lib/preset.sh" && jq -e "(index(\"cardChecksWorkflow\") == null) and (index(\"pushChecks\") == null) and (index(\"deployChecksWorkflow\") == null)" <<<"$PRESETTOP" >/dev/null' \
    || fail "github-checks control keys must stay out of PRESETTOP"
}
