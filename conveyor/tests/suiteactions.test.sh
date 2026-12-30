#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Tests for the GitHub Actions release suite machine choice, workflow template, workflow PR creation, and readiness check.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

sa_setup() {
  setup '[]'
  tune '.test.full = "bash .conveyor/test-full.sh"'
  git -C "$R" remote set-url origin https://github.com/o/r.git 2>/dev/null \
    || git -C "$R" remote add origin https://github.com/o/r.git
  mkdir -p "$STUB/sa"
  printf 'PUBLIC\n' > "$STUB/visibility"
  cat > "$STUB/sa/config.json" <<'EOF'
{
  "default_branch": "main",
  "private": false,
  "permissions": {"push": true, "maintain": false, "admin": false},
  "actions_enabled": true,
  "scopes_header": "present",
  "scopes": "repo, workflow",
  "open_prs": [],
  "branches": {"main": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
  "files": {},
  "runs": []
}
EOF
  # stub: GitHub CLI stand-in serving JSON fixtures and recording every write without hitting the network
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
SA="$STUB/sa"
CFG="$SA/config.json"
LOG="$SA/writes.jsonl"
printf '%s\n' "$*" >> "$SA/calls.log"
if [ "${1:-}" = repo ] && [ "${2:-}" = view ]; then
  v=$(cat "$STUB/visibility" 2>/dev/null || echo PUBLIC)
  printf '{"visibility":"%s"}\n' "$v"
  exit 0
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = create ]; then
  body=$(cat)
  jq -cn --arg cmd "pr create" --arg args "$*" --arg body "$body" '{cmd: $cmd, args: $args, body: $body}' >> "$LOG"
  n=$(jq -r '(.open_prs | length) + 41' "$CFG")
  url="https://github.com/o/r/pull/$n"
  jq -c --argjson n "$n" --arg url "$url" \
    '.open_prs += [{number: $n, html_url: $url, head: {ref: "conveyor/suite-workflow", repo: {full_name: "o/r"}}}]' \
    "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
  printf '%s\n' "$url"
  exit 0
fi
if [ "${1:-}" = api ]; then
  shift
  inc=0
  [ "${1:-}" != -i ] || { inc=1; shift; }
  ep=$1; shift
  method=GET
  input=''
  fields=()
  while [ $# -gt 0 ]; do
    case $1 in
      -X|--method) method=$2; shift 2 ;;
      --input)
        if [ "$2" = - ]; then input=$(cat); else input=$(cat "$2"); fi
        shift 2 ;;
      -f|-F|--field|--raw-field) fields+=("$2"); shift 2 ;;
      *) shift ;;
    esac
  done
  if [ "$ep" = rate_limit ]; then
    [ "$inc" = 0 ] || {
      printf 'HTTP/2.0 200 OK\r\n'
      if [ "$(jq -r .scopes_header "$CFG")" = present ]; then
        printf 'X-OAuth-Scopes: %s\r\n' "$(jq -r .scopes "$CFG")"
      fi
      printf '\r\n'
    }
    printf '{"resources":{"core":{"remaining":4999,"reset":2000000000}}}\n'
    exit 0
  fi
  if [ "$method" = GET ]; then
    case $ep in
      repos/o/r)
        jq -c '{default_branch, private, permissions}' "$CFG"; exit 0 ;;
      repos/o/r/actions/permissions)
        jq -c '{enabled: .actions_enabled}' "$CFG"; exit 0 ;;
      repos/o/r/pulls\?*)
        perr=$(jq -r '.pulls_error // ""' "$CFG")
        if [ -n "$perr" ]; then printf '%s\n' "$perr" >&2; exit 1; fi
        jq -c '.open_prs' "$CFG"; exit 0 ;;
      repos/o/r/git/ref/heads/*)
        br=${ep#repos/o/r/git/ref/heads/}
        sha=$(jq -r --arg b "$br" '.branches[$b] // ""' "$CFG")
        if [ -n "$sha" ]; then
          jq -cn --arg b "$br" --arg s "$sha" '{ref: ("refs/heads/" + $b), object: {sha: $s}}'
          exit 0
        fi
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/contents/*)
        rest=${ep#repos/o/r/contents/}
        path=${rest%%\?*}
        ref=${rest#*\?ref=}
        ref=${ref//%2F/\/}
        entry=$(jq -c --arg k "$ref:$path" '.files[$k] // empty' "$CFG")
        if [ -n "$entry" ]; then printf '%s\n' "$entry"; exit 0; fi
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/actions/workflows/conveyor-suite.yml/runs\?*)
        jq -c '{workflow_runs: .runs}' "$CFG"; exit 0 ;;
    esac
  else
    jq -cn --arg method "$method" --arg ep "$ep" --arg input "$input" --arg f "${fields[*]-}" \
      '{method: $method, ep: $ep, input: $input, fields: $f}' >> "$LOG"
    case $ep in
      repos/o/r/git/refs)
        ref=''; sha=''
        for kv in "${fields[@]}"; do
          case $kv in ref=*) ref=${kv#ref=} ;; sha=*) sha=${kv#sha=} ;; esac
        done
        br=${ref#refs/heads/}
        jq -c --arg b "$br" --arg s "$sha" '.branches[$b] = $s' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        jq -cn --arg r "$ref" --arg s "$sha" '{ref: $r, object: {sha: $s}}'
        exit 0 ;;
      repos/o/r/contents/*)
        path=${ep#repos/o/r/contents/}
        br=$(jq -r .branch <<<"$input")
        content=$(jq -r .content <<<"$input")
        jq -c --arg k "$br:$path" --arg c "$content" \
          '.files[$k] = {sha: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", content: $c}' \
          "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        printf '{"content":{"path":"%s"}}\n' "$path"
        exit 0 ;;
      repos/o/r/actions/workflows/conveyor-suite.yml/dispatches)
        exit 0 ;;
    esac
  fi
fi
printf 'unexpected gh call: %s\n' "$*" >&2
exit 2
EOF
  chmod +x "$STUB/gh"
  [ "$(command -v gh)" = "$STUB/gh" ] || fail "gh on PATH is not the stub: $(command -v gh)"
}

sa_cfg() { # <jq filter> [jq args...]
  local f=$1; shift
  jq -c "$@" "$f" "$STUB/sa/config.json" > "$STUB/sa/config.json.new" && mv "$STUB/sa/config.json.new" "$STUB/sa/config.json"
}

# Bugs caught: wrong default machines count (not 12 from control-defaults.json); boundary 1 or 256 refused;
# invalid machines (0, 257, -1, 1.5, abc, 01, missing value, unknown flag) accepted or mutating the record.
t_suitemachineactions() {
  setup '[]'
  local C=$ST/control.json out rc
  out=$(loop control suite-machine actions 2>&1) \
    && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"actions","machines":12}' ] \
    || fail "control suite-machine actions did not save default 12: $(jq -c .suiteMachine "$C") ($out)"
  for n in 1 256; do
    loop control suite-machine actions --machines "$n" >/dev/null \
      && [ "$(jq -c .suiteMachine "$C")" = "{\"kind\":\"actions\",\"machines\":$n}" ] \
      || fail "control suite-machine actions --machines $n failed: $(jq -c .suiteMachine "$C")"
  done
  for bad in '--machines 0' '--machines 257' '--machines -1' '--machines 1.5' '--machines abc' '--machines 01' '--machines' '--extra 1'; do
    rc=0
    # shellcheck disable=SC2086 # intentionally split bad flag pairs
    out=$(loop control suite-machine actions $bad 2>&1) || rc=$?
    [ "$rc" = 2 ] && [ -n "$out" ] && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"actions","machines":256}' ] \
      || fail "control suite-machine actions $bad exited $rc (out=$out), record=$(jq -c .suiteMachine "$C")"
  done
}

# Bugs caught: extra triggers beside workflow_dispatch; missing read-only contents permission; any mention of secrets;
# unpinned action tag instead of 40-hex commit SHA; missing run-name/probe input; input interpolated into run: text;
# pack worktree.setup/test.full with quotes and $VAR not safely rendered.
t_suitemachinewfshow() {
  sa_setup
  tune '.worktree.setup = "echo \"hi\" && echo '\''$HOME'\''" | .test.full = "bash .conveyor/test-full.sh --flag"'
  local out
  out=$(loop suite-machine workflow show 2>&1) || fail "workflow show failed: $out"
  python3 - "$out" <<'PY' || fail "workflow validation failed"
import re, sys
text = sys.argv[1]
assert not re.search(r"secrets", text, re.I), f"found secrets reference in workflow:\n{text}"
assert re.search(r"^run-name:.*\$\{\{\s*inputs\.run_id\s*\}\}", text, re.M), "run-name missing inputs.run_id"
assert re.search(r"^permissions:\n  contents: read\b", text, re.M), "missing permissions: contents: read"
on_block = re.search(r"^on:\n((?:  .*\n|\n)+)", text, re.M)
assert on_block, "missing on: block"
triggers = re.findall(r"^  ([A-Za-z0-9_-]+):", on_block.group(1), re.M)
assert triggers == ["workflow_dispatch"], f"triggers must be workflow_dispatch only, got {triggers}"
assert re.search(r"^      probe:\n", text, re.M), "missing probe input"
uses = re.findall(r"^\s*(?:-\s*)?uses:\s*(\S+)", text, re.M)
assert uses, "expected at least one uses: action"
for u in uses:
    assert re.fullmatch(r"[^@\s]+@[0-9a-f]{40}", u), f"unpinned action: {u}"
assert 'echo \\"hi\\" && echo \'$HOME\'' in text, "worktree.setup not safely rendered"
assert '"bash .conveyor/test-full.sh --flag"' in text, "test.full not safely rendered"
# Ensure no ${{ expression appears inside any run: block.
lines = text.splitlines()
in_run = False
run_indent = 0
for i, line in enumerate(lines, 1):
    m = re.match(r"^(\s*)(?:-\s*)?run:\s*(.*)$", line)
    if m:
        run_indent = len(m.group(1))
        tail = m.group(2)
        if tail in ("|", ">", "|-", ">-"):
            in_run = True
        else:
            assert "${{" not in tail, f"line {i}: expression in run line: {line}"
            in_run = False
        continue
    if in_run:
        if line.strip() == "":
            continue
        indent = len(line) - len(line.lstrip(" "))
        if indent <= run_indent:
            in_run = False
        else:
            assert "${{" not in line, f"line {i}: expression in run block: {line}"
PY
}

# Bugs caught: workflow add writing to main; omitting gh_write; not printing PR number and link;
# second workflow add while PR is open opening a duplicate PR or writing again.
t_suitemachinewfadd() {
  sa_setup
  local out1 out2 w1 w2
  out1=$(loop suite-machine workflow add 2>&1) || fail "first workflow add failed: $out1"
  grep -qE '#41: https://github\.com/o/r/pull/41' <<<"$out1" \
    || fail "first workflow add did not print PR number and link: $out1"
  w1=$(wc -l < "$STUB/sa/writes.jsonl")
  [ "$w1" = 3 ] || fail "expected 3 writes (branch, file, PR), got $w1: $(cat "$STUB/sa/writes.jsonl")"
  ! grep -q '"ref":"refs/heads/main"' "$STUB/sa/writes.jsonl" || fail "workflow add wrote to main"
  grep -q 'conveyor/suite-workflow' "$STUB/sa/writes.jsonl" || fail "workflow add did not use conveyor/suite-workflow"
  out2=$(loop suite-machine workflow add 2>&1) || fail "second workflow add failed: $out2"
  grep -qE '#41: https://github\.com/o/r/pull/41' <<<"$out2" \
    || fail "second workflow add did not return same PR: $out2"
  w2=$(wc -l < "$STUB/sa/writes.jsonl")
  [ "$w2" = "$w1" ] || fail "second workflow add performed extra writes: $(cat "$STUB/sa/writes.jsonl")"
}

# Bugs caught: check missing any state (Actions disabled, login push/scope/fine-grained, workflow missing/in_pr/outdated/on_default,
# probe not_run/running/passed/failed with link); probe dispatched more than once for same blob SHA; probe not re-run for new blob SHA;
# test.passEnv or private-repo minutes note failing check.
t_suitemachinecheckactions() {
  sa_setup
  loop control suite-machine actions >/dev/null || fail "could not set actions suite machine"
  local out wf b64 rc

  # 1. Actions disabled, workflow missing -> probe not_run
  sa_cfg '.actions_enabled = false'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.kind == "actions" and (.ok | not) and (.needs[] | select(.need == "Actions enabled") | .ok | not) and .workflow.state == "missing" and .probe.state == "not_run"' <<<"$out" >/dev/null \
    || fail "expected disabled+missing+not_run (rc=$rc): $out"

  # 2. Actions enabled, missing workflow scope, workflow in PR #41, passEnv + private repo notes stop nothing
  sa_cfg '.actions_enabled = true | .scopes = "repo" | .private = true | .open_prs = [{number: 41, html_url: "https://github.com/o/r/pull/41", head: {ref: "conveyor/suite-workflow", repo: {full_name: "o/r"}}}]'
  tune '.test.passEnv = ["API_KEY", "OTHER_TOKEN"]'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '(.needs[] | select(.need == "GitHub login") | (.ok | not) and (.detail | contains("workflow")))
    and .workflow.state == "in_pr" and .workflow.pr == 41
    and (.needs[] | select(.need == "test.passEnv") | .ok and (.detail | contains("API_KEY")) and (.detail | contains("OTHER_TOKEN")))
    and (.needs[] | select(.need == "Actions minutes") | .ok and (.detail | contains("private")))
    and .probe.state == "not_run"' <<<"$out" >/dev/null \
    || fail "expected missing scope + in_pr + notes (rc=$rc): $out"

  # 3. Workflow on main but outdated, classic token with repo + workflow scopes
  sa_cfg '.scopes = "repo, workflow" | .open_prs = [] | .files["main:.github/workflows/conveyor-suite.yml"] = {sha: "1111111111111111111111111111111111111111", content: "b2xkCg=="}'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '(.needs[] | select(.need == "GitHub login") | .ok) and .workflow.state == "outdated" and .probe.state == "not_run"' <<<"$out" >/dev/null \
    || fail "expected ok scopes + outdated+not_run (rc=$rc): $out"

  # 4. Workflow current + fine-grained token (no X-OAuth-Scopes header) -> starts probe ONCE
  wf=$(loop suite-machine workflow show) || fail "workflow show failed"
  b64=$(printf '%s\n' "$wf" | base64 | tr -d '\n\r')
  sa_cfg '.scopes_header = "absent" | .files["main:.github/workflows/conveyor-suite.yml"] = {sha: "2222222222222222222222222222222222222222", content: $c}' --arg c "$b64"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.workflow.state == "on_default" and (.needs[] | select(.need == "GitHub login") | .ok) and .probe.state == "running"' <<<"$out" >/dev/null \
    || fail "expected on_default + probe dispatched/running (rc=$rc): $out"
  local rid disp_n
  rid=$(jq -r .probe.runId <<<"$out")
  disp_n=$(grep -c 'dispatches' "$STUB/sa/writes.jsonl" || true)
  [ "$disp_n" = 1 ] || fail "expected 1 probe dispatch, got $disp_n"

  # 5. Same blob SHA, probe running -> NO second dispatch
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "in_progress", conclusion: null, html_url: "https://github.com/o/r/actions/runs/99"}]' --arg id "$rid"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "running" and .probe.url == "https://github.com/o/r/actions/runs/99"' <<<"$out" >/dev/null \
    || fail "expected probe running with url (rc=$rc): $out"
  disp_n=$(grep -c 'dispatches' "$STUB/sa/writes.jsonl" || true)
  [ "$disp_n" = 1 ] || fail "probe dispatched twice for same blob SHA ($disp_n)"

  # 6. Probe failed with link
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "completed", conclusion: "failure", html_url: "https://github.com/o/r/actions/runs/99"}]' --arg id "$rid"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "failed" and .probe.url == "https://github.com/o/r/actions/runs/99" and (.needs[] | select(.need == "Probe job") | (.ok | not) and (.detail | contains("failure")))' <<<"$out" >/dev/null \
    || fail "expected probe failed with link (rc=$rc): $out"

  # 7. Probe passed -> overall ok true, exit 0 (even with passEnv and private repo notes!)
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "completed", conclusion: "success", html_url: "https://github.com/o/r/actions/runs/99"}]' --arg id "$rid"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 0 ] && jq -e '.ok and .probe.state == "passed" and .probe.url == "https://github.com/o/r/actions/runs/99"' <<<"$out" >/dev/null \
    || fail "expected overall ok with passed probe (rc=$rc): $out"

  # 8. New blob SHA on default branch -> starts a new probe once
  sa_cfg '.files["main:.github/workflows/conveyor-suite.yml"].sha = "3333333333333333333333333333333333333333"' --arg c "$b64"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "running"' <<<"$out" >/dev/null \
    || fail "expected new probe started for new blob SHA (rc=$rc): $out"
  disp_n=$(grep -c 'dispatches' "$STUB/sa/writes.jsonl" || true)
  [ "$disp_n" = 2 ] || fail "expected 2 probe dispatches after blob SHA change, got $disp_n"
}

# Bugs caught: E2 (--no-create dropped by hostcheck() so suite-machine check --json --no-create still dispatched a probe
# and wrote suite-actions-probe.json); E7 (probe detail blamed workflow not current even when workflow is on main and
# Actions is disabled or login check failed).
t_suitemachinechecknocreate() {
  sa_setup
  loop control suite-machine actions >/dev/null || fail "could not set actions suite machine"
  local wf b64 out rc pf="$ST/suite-actions-probe.json"
  wf=$(loop suite-machine workflow show) || fail "workflow show failed"
  b64=$(printf '%s\n' "$wf" | base64 | tr -d '\n\r')
  sa_cfg '.files["main:.github/workflows/conveyor-suite.yml"] = {sha: "4444444444444444444444444444444444444444", content: $c}' --arg c "$b64"

  # --no-create must not dispatch a probe or create suite-actions-probe.json when workflow is current and no probe exists.
  rc=0; out=$(loop suite-machine check --json --no-create 2>&1) || rc=$?
  [ "$rc" = 0 ] && jq -e '.ok and .workflow.state == "on_default" and .probe.state == "not_run" and (.probe.runId == null) and (.needs[] | select(.need == "Probe job") | .ok and (.detail | contains("does not start a probe")))' <<<"$out" >/dev/null \
    || fail "expected --no-create to skip probe dispatch (rc=$rc): $out"
  [ ! -e "$pf" ] || fail "--no-create wrote $pf"
  ! grep -q 'dispatches' "$STUB/sa/writes.jsonl" 2>/dev/null || fail "--no-create dispatched a workflow run"

  # Workflow current on main, Actions disabled -> probe detail names Actions, not workflow not current.
  sa_cfg '.actions_enabled = false'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.workflow.state == "on_default" and (.needs[] | select(.need == "Probe job") | (.ok | not) and (.detail | contains("Actions is not enabled")) and (.detail | contains("workflow is not current") | not))' <<<"$out" >/dev/null \
    || fail "expected probe detail to blame Actions, not workflow (rc=$rc): $out"

  # Workflow current on main, login check failed -> probe detail names login check, not workflow not current.
  sa_cfg '.actions_enabled = true | .scopes = "repo"'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.workflow.state == "on_default" and (.needs[] | select(.need == "Probe job") | (.ok | not) and (.detail | contains("GitHub login check failed")) and (.detail | contains("workflow is not current") | not))' <<<"$out" >/dev/null \
    || fail "expected probe detail to blame login check, not workflow (rc=$rc): $out"
}

# Bugs caught: E3 (sa_privacy_check_yaml skipped plaintext scan for a private repo when GH_HOST pointed to another host);
# E5 (sa_repo_slug accepted non-GitHub remotes like git@gitlab.com:owner/repo.git via a loose regex).
t_suitemachinesecurity() {
  sa_setup
  local out rc

  # E3: private repo cached on github.com + GH_HOST=ghe.example.com + home path in worktree.setup must be refused before upload.
  printf 'PRIVATE\n' > "$STUB/visibility"
  local fake_home="/ho""me/alice/setup.sh"
  tune --arg hp "$fake_home" '.worktree.setup = ("bash " + $hp)'
  rc=0; out=$(GH_HOST=ghe.example.com loop suite-machine workflow add 2>&1) || rc=$?
  [ "$rc" = 3 ] && grep -q 'privacy check refused workflow file' <<<"$out" \
    || fail "expected privacy refusal with private repo and foreign GH_HOST (rc=$rc): $out"
  [ ! -s "$STUB/sa/writes.jsonl" ] || fail "workflow add wrote despite privacy refusal: $(cat "$STUB/sa/writes.jsonl")"

  # E5: non-GitHub remote must be rejected by ghpackhost()/ghslug() before any gh api call.
  loop control suite-machine actions >/dev/null || fail "could not set actions suite machine"
  git -C "$R" remote set-url origin git@gitlab.com:owner/repo.git
  rc=0; out=$(loop suite-machine workflow add 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'not on GitHub host github.com' <<<"$out" \
    || fail "expected non-GitHub remote refusal (rc=$rc): $out"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q 'not on GitHub host github.com' <<<"$out" \
    || fail "expected check to reject non-GitHub remote (rc=$rc): $out"
}

# Bugs caught: E4 (sa_check swallowed errors from sa_open_pr() and sa_workflow_show(), reporting missing or generic errors
# instead of what failed).
t_suitemachinecheckerrors() {
  sa_setup
  loop control suite-machine actions >/dev/null || fail "could not set actions suite machine"
  local out rc

  # 1. sa_workflow_show fails (test.full unset) -> workflow.state is error with exact reason (even when file is 404).
  tune 'del(.test.full)'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.workflow.state == "error" and (.needs[] | select(.need == "Workflow file") | (.ok | not) and (.detail | contains("test.full is not set")))' <<<"$out" >/dev/null \
    || fail "expected test.full error from check (rc=$rc): $out"

  # 2. Workflow file 404 and pulls API fails with HTTP 500 -> workflow.state is error, not missing.
  tune '.test.full = "bash .conveyor/test-full.sh"'
  sa_cfg '.pulls_error = "gh: Internal Server Error (HTTP 500)"'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.workflow.state == "error" and (.needs[] | select(.need == "Workflow file") | (.ok | not) and (.detail | contains("HTTP 500")))' <<<"$out" >/dev/null \
    || fail "expected pulls HTTP 500 error from check, not missing (rc=$rc): $out"
}

# Bugs caught: E6 (presetdevbox() actions default-fill branch in preset.sh not exercised by preset save or preset import).
t_suitemachinepreset() {
  setup '[]'
  local out imp="$T/$CASE/import.json"
  out=$(loop preset save "Actions Default" --set '{"suiteMachine":{"kind":"actions"}}' 2>&1) \
    && jq -e '.set.suiteMachine == {kind: "actions", machines: 12}' <<<"$out" >/dev/null \
    || fail "preset save did not fill actions default machines 12: $out"
  out=$(loop preset save "Actions Custom" --set '{"suiteMachine":{"kind":"actions","machines":8}}' 2>&1) \
    && jq -e '.set.suiteMachine == {kind: "actions", machines: 8}' <<<"$out" >/dev/null \
    || fail "preset save did not keep explicit actions machines 8: $out"
  printf '{"conveyorPreset":1,"name":"Imported Actions","set":{"suiteMachine":{"kind":"actions"}}}\n' > "$imp"
  out=$(loop preset import "$imp" 2>&1) \
    && jq -e '.preset.set.suiteMachine == {kind: "actions", machines: 12} and .skipped == []' <<<"$out" >/dev/null \
    || fail "preset import did not fill actions default machines 12: $out"
}
