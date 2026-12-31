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

ghc_setup_stub() {
  sa_setup
  # Extend suiteactions gh stub with endpoints used by github-checks:
  # directory listing, PR detail/merge, check-runs, statuses, secrets, and arbitrary workflow dispatches.
  mv "$STUB/gh" "$STUB/gh.sa"
  cat > "$STUB/ghc_cfg.json" <<'EOF'
{
  "dirs": {},
  "prs": {},
  "check_runs": {},
  "statuses": {},
  "secrets": [],
  "merge_fail": 0,
  "wait_miss": 0,
  "dispatch_fail": 0
}
EOF
  # stub: GitHub CLI stand-in adding PR merge, check-runs, statuses, secrets, and workflow dispatch routes
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
SA="$STUB/sa"
CFG="$SA/config.json"
GCFG="$STUB/ghc_cfg.json"
LOG="$SA/writes.jsonl"
orig_args=("$@")

if [ "${1:-}" = pr ] && [ "${2:-}" = create ]; then
  body=$(cat)
  head_br=''
  args=("$@")
  for ((i = 0; i < ${#args[@]}; i++)); do
    [ "${args[i]}" != --head ] || head_br="${args[i + 1]}"
  done
  jq -cn --arg cmd "pr create" --arg args "$*" --arg body "$body" '{cmd: $cmd, args: $args, body: $body}' >> "$LOG"
  n=$(jq -r '(.open_prs | length) + 51' "$CFG")
  url="https://github.com/o/r/pull/$n"
  head_sha=$(jq -r --arg b "$head_br" '.branches[$b] // "cccccccccccccccccccccccccccccccccccccccc"' "$CFG")
  jq -c --argjson n "$n" --arg url "$url" --arg b "$head_br" \
    '.open_prs += [{number: $n, html_url: $url, head: {ref: $b, repo: {full_name: "o/r"}}}]' \
    "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
  jq -c --arg k "$n" --argjson n "$n" --arg url "$url" --arg b "$head_br" --arg s "$head_sha" \
    '.prs[$k] = {number: $n, html_url: $url, state: "open", merged: false, head: {ref: $b, sha: $s}}' \
    "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
  printf '%s\n' "$url"
  exit 0
fi

if [ "${1:-}" = pr ] && [ "${2:-}" = merge ]; then
  pr_n=${3:-}
  match_sha=''
  args=("$@")
  for ((i = 0; i < ${#args[@]}; i++)); do
    [ "${args[i]}" != --match-head-commit ] || match_sha="${args[i + 1]}"
  done
  jq -cn --arg cmd "pr merge" --arg n "$pr_n" --arg s "$match_sha" --arg ok "$([ "$(jq -r '.merge_fail // 0' "$GCFG")" -gt 0 ] && echo false || echo true)" '{cmd: $cmd, pr: $n, match: $s, ok: ($ok == "true")}' >> "$LOG"
  mf=$(jq -r '.merge_fail // 0' "$GCFG")
  if [ "$mf" -gt 0 ]; then
    jq -c '.merge_fail = (.merge_fail - 1)' "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
    echo "gh: merge temporarily blocked (HTTP 502)" >&2
    exit 1
  fi
  cur_sha=$(jq -r --arg k "$pr_n" '.prs[$k].head.sha // ""' "$GCFG")
  if [ -z "$cur_sha" ] || [ "$cur_sha" != "$match_sha" ]; then
    echo "gh: Head branch was modified ($cur_sha != $match_sha)" >&2
    exit 1
  fi
  br=$(jq -r --arg k "$pr_n" '.prs[$k].head.ref // ""' "$GCFG")
  # Copy workflow files from PR branch onto default branch unless wait_miss delays visibility.
  jq -c --arg k "$pr_n" '.prs[$k].merged = true | .prs[$k].state = "closed"' "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
  jq -c --arg b "$br" 'reduce (.files | to_entries[] | select(.key | startswith($b + ":"))) as $e (.;
    .files["main:" + ($e.key | ltrimstr($b + ":"))] = $e.value)' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
  printf 'merged #%s\n' "$pr_n"
  exit 0
fi

if [ "${1:-}" = api ]; then
  shift
  method=GET
  ep=''
  input=''
  while [ $# -gt 0 ]; do
    case $1 in
      -i) shift ;;
      -X|--method) method=$2; shift 2 ;;
      --input) if [ "$2" = - ]; then input=$(cat); else input=$(cat "$2"); fi; shift 2 ;;
      -f|-F|--field|--raw-field) shift 2 ;;
      *) [ -n "$ep" ] || ep=$1; shift ;;
    esac
  done
  if [ "$method" = GET ]; then
    case $ep in
      repos/o/r/git/ref/heads/*)
        br=${ep#repos/o/r/git/ref/heads/}
        br=${br//%2F/\/}
        sha=$(jq -r --arg b "$br" '.branches[$b] // ""' "$CFG")
        if [ -n "$sha" ]; then
          jq -cn --arg b "$br" --arg s "$sha" '{ref: ("refs/heads/" + $b), object: {sha: $s}}'
          exit 0
        fi
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/pulls/[0-9]*)
        pr_n=${ep#repos/o/r/pulls/}
        jq -ce --arg k "$pr_n" '.prs[$k]' "$GCFG" && exit 0
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/contents/.github/workflows\?*)
        rest=${ep#repos/o/r/contents/.github/workflows\?ref=}
        ref=${rest//%2F/\/}
        jq -c --arg p "$ref:.github/workflows/" '
          [.files | to_entries[] | select(.key | startswith($p))
            | ($p | length) as $pl
            | (.key[$pl:]) as $name
            | select($name | test("^[^/]+\\.(yml|yaml)$"))
            | {name: $name, path: (".github/workflows/" + $name), type: "file", sha: .value.sha}]' "$CFG"
        exit 0 ;;
      repos/o/r/contents/.github/workflows/*)
        wm=$(jq -r '.wait_miss // 0' "$GCFG")
        if [ "$wm" -gt 0 ] && [[ $ep == *'?ref=main' ]]; then
          jq -c '.wait_miss = (.wait_miss - 1)' "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
          printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1
        fi ;;
      repos/o/r/commits/*/check-runs\?*)
        rest=${ep#repos/o/r/commits/}
        sha=${rest%%/check-runs*}
        jq -c --arg s "$sha" '(.check_runs[$s] // []) as $r | {total_count: ($r | length), check_runs: $r}' "$GCFG"
        exit 0 ;;
      repos/o/r/commits/*/statuses\?*)
        rest=${ep#repos/o/r/commits/}
        sha=${rest%%/statuses*}
        jq -c --arg s "$sha" '.statuses[$s] // []' "$GCFG"
        exit 0 ;;
      repos/o/r/actions/secrets\?*)
        jq -c '{total_count: (.secrets | length), secrets: [.secrets[] | {name: .}]}' "$GCFG"
        exit 0 ;;
    esac
  else
    case $ep in
      repos/o/r/contents/*)
        path=${ep#repos/o/r/contents/}
        br=$(jq -r .branch <<<"$input")
        content=$(jq -r .content <<<"$input")
        new_sha=$(printf '%s:%s' "$br:$path" "$content" | (sha256sum 2>/dev/null || shasum -a 256) | cut -c1-40)
        jq -cn --arg method "$method" --arg ep "$ep" --arg input "$input" '{method: $method, ep: $ep, input: $input}' >> "$LOG"
        jq -c --arg k "$br:$path" --arg br "$br" --arg c "$content" --arg s "$new_sha" \
          '.files[$k] = {sha: $s, content: $c} | .branches[$br] = $s' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        jq -c --arg br "$br" --arg s "$new_sha" \
          '.prs |= with_entries(if .value.head.ref == $br and .value.state == "open" then .value.head.sha = $s else . end)' \
          "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
        jq -cn --arg p "$path" --arg s "$new_sha" '{content: {path: $p, sha: $s}, commit: {sha: $s}}'
        exit 0 ;;
      repos/o/r/actions/workflows/*/dispatches)
        df=$(jq -r '.dispatch_fail // 0' "$GCFG")
        if [ "$df" -gt 0 ]; then
          jq -c '.dispatch_fail = (.dispatch_fail - 1)' "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
          echo "gh: dispatch failed (HTTP 503)" >&2
          exit 1
        fi
        jq -cn --arg method "$method" --arg ep "$ep" --arg input "$input" '{method: $method, ep: $ep, input: $input}' >> "$LOG"
        printf '%s\n' "$input" >> "$SA/dispatches.jsonl"
        exit 0 ;;
    esac
  fi
fi

exec "$STUB/gh.sa" "${orig_args[@]}"
EOF
  chmod +x "$STUB/gh"
}

ghc_cfg() { # <jq filter> [jq args...]
  local f=$1; shift
  jq -c "$@" "$f" "$STUB/ghc_cfg.json" > "$STUB/ghc_cfg.json.new" && mv "$STUB/ghc_cfg.json.new" "$STUB/ghc_cfg.json"
}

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

  # Already complete file needs no change.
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
  ghc_cfg '.secrets = []'
  out=$(CONVEYOR_GHCHECKS_WAIT_TRIES=1 CONVEYOR_GHCHECKS_POLL_SEC=0 loop github-checks setup deploy use deploy.yml 2>&1) \
    || fail "setup deploy use with GITHUB_TOKEN failed: $out"
  [ "$(jq -r .step "$ST/github-checks/deploy-setup.json")" = done ] \
    || fail "expected deploy setup done with GITHUB_TOKEN: $(cat "$ST/github-checks/deploy-setup.json")"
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
