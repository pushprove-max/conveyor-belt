#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Tests for the GitHub Actions release suite machine choice, workflow template, workflow PR creation, and readiness check.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteactions.sh"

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

  # 3b. Outdated workflow with open PR from workflow add reports in_pr so Update it can merge and resume
  sa_cfg '.open_prs = [{number: 42, html_url: "https://github.com/o/r/pull/42", head: {ref: "conveyor/suite-workflow", repo: {full_name: "o/r"}}}]'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.workflow.state == "in_pr" and .workflow.pr == 42 and .workflow.url == "https://github.com/o/r/pull/42" and .workflow.blob == null' <<<"$out" >/dev/null \
    || fail "expected outdated + open PR to report in_pr #42 (rc=$rc): $out"

  # 4. Workflow current + fine-grained token (no X-OAuth-Scopes header) -> starts probe ONCE
  wf=$(loop suite-machine workflow show) || fail "workflow show failed"
  b64=$(printf '%s\n' "$wf" | base64 | tr -d '\n\r')
  sa_cfg '.scopes_header = "absent" | .open_prs = [] | .files["main:.github/workflows/conveyor-suite.yml"] = {sha: "2222222222222222222222222222222222222222", content: $c}' --arg c "$b64"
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

# Bugs caught: 3-machine Actions run through release-prep not splitting longest-first with median for untimed files,
# missing shard outputs/logs in run.json, wrong machine.run/url/done/running/failed fields, missing status post, or
# running coverage map on GitHub Actions.
t_suiteactionsgreen() {
  sa_setup
  git -C "$R" rm -qf a.test.sh 2>/dev/null || :
  mkdir -p "$R/t" && tee "$R/t/a.test.sh" "$R/t/b.test.sh" "$R/t/c.test.sh" "$R/t/d.test.sh" <<<'echo ok' >/dev/null \
    && git -C "$R" add t && git -C "$R" commit -qm "add four tests" || fail "commit failed"
  tune '.coverageMap = {command: "echo map", file: "cov.json"}'
  mkdir -p "$ST/release" && printf '# 1.0.0\n\n- Initial release.\n' > "$ST/release/1.0.0.md"
  sa_ready_actions 3
  loop suite-machine check --json >/dev/null || fail "could not confirm the setup probe"
  sa_cfg '.runs = []' || fail "could not remove the passed probe from the release run list"
  # Last times: a=100, b=50, c=20, d=untimed (median 50). LPT across 3 machines -> [a], [b, c], [d].
  jq -cn '{time:"t1",how:"release",sha:"0000",files:{"t/a.test.sh":{result:"ok",sec:10},"t/b.test.sh":{result:"ok",sec:50},"t/c.test.sh":{result:"ok",sec:20}}}' > "$ST/suiteruns.jsonl"
  jq -cn '{time:"t2",how:"release",sha:"0001",files:{"t/a.test.sh":{result:"ok",sec:100}}}' >> "$ST/suiteruns.jsonl"
  cat > "$STUB/sa/on_dispatch" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$STUB/sa/config.json"
SA="$STUB/sa"
. "$SA/make_zip.sh"
run_id=$(jq -r .inputs.run_id <<<"$1")
lists=$(jq -r .inputs.lists <<<"$1")
n=$(jq 'length' <<<"$lists")
gh_id=$(jq -r .next_run_id "$CFG")
jobs='[{"id":99,"name":"probe","status":"completed","conclusion":"skipped"}]'; arts='[]'
for ((i = 0; i < n; i++)); do
  b64=$(jq -r --argjson i "$i" '.[$i]' <<<"$lists")
  files=$(printf '%s' "$b64" | base64 -d | gzip -dc)
  fc=$(grep -c . <<<"$files")
  wt=''; tl="TESTRUN files=$fc"$'\n'; oks=''
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    wt+="== $f"$'\n'"ok $f"$'\n'"-- ok $f"$'\n'
    tl+="== $f"$'\n'"TESTRUN sec"$'\t'"$f"$'\t'"5"$'\t'"3"$'\n'"-- ok $f"$'\n'
    oks+="${oks:+,}${f//\//:}"
  done <<<"$files"
  aid=$((gh_id * 10 + i))
  sa_make_zip "$SA/artifacts/$aid.zip" 0 "$wt" "$tl" "$oks"
  jobs=$(jq -c --argjson j "$((i + 1))" --arg n "suite ($i)" '. + [{id: $j, name: $n, status: "completed", conclusion: "success"}]' <<<"$jobs")
  arts=$(jq -c --argjson id "$aid" --arg n "conveyor-suite-${run_id}-${i}" '. + [{id: $id, name: $n}]' <<<"$arts")
done
url="https://github.com/o/r/actions/runs/$gh_id"
jq -c --arg r "$gh_id" --arg u "$url" --arg rid "$run_id" --argjson id "$gh_id" --argjson j "$jobs" --argjson a "$arts" '
  .next_run_id = ($id + 1)
  | .runs += [{id: $id, name: ("conveyor-suite " + $rid), display_title: ("conveyor-suite " + $rid), status: "completed", conclusion: "success", html_url: $u}]
  | .run_details[$r] = {id: $id, status: "completed", conclusion: "success", html_url: $u}
  | .jobs[$r] = $j | .artifacts[$r] = $a' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
EOF
  chmod +x "$STUB/sa/on_dispatch"
  local out rc=0 rj="$T/$CASE/cards/release/run.json"
  mkdir -p "$T/$CASE/cards/release"
  jq -cn --arg v "1.0.0" '{kind:"release",step:"release-prep",version:$v,since:"2026-12-30T00:00:00Z",ended:null,state:"running",sha:null,reasons:[]}' > "$rj"
  out=$(CONVEYOR_ACTIONS_POLL_SEC=0 loop release-prep 1.0.0 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "release-prep on 3 GitHub Actions machines failed (rc=$rc): $out"
  grep -q 'coverage map (cov.json) is not made on GitHub Actions' <<<"$out" \
    || fail "expected coverage map skipped message: $out"
  jq -e '.state == "passed" and .done == 4 and .failed == 0 and .files.done == 4 and .files.of == 4
    and .machine.kind == "actions" and .machine.run == 101 and .machine.workflow == "conveyor-suite.yml"
    and .machine.url == "https://github.com/o/r/actions/runs/101"
    and .machine.machines == 3 and .machine.done == 3 and .machine.running == 0 and .machine.failed == 0' "$rj" >/dev/null \
    || fail "unexpected release run.json: $(cat "$rj")"
  # Verify LPT shard assignment: [t/a.test.sh], [t/b.test.sh, t/c.test.sh], [t/d.test.sh].
  local shards
  shards=$(jq -r '.inputs.lists' "$STUB/sa/dispatches.jsonl" | jq -r '.[]' | while IFS= read -r b; do printf '%s' "$b" | base64 -d | gzip -dc | paste -sd, -; done | paste -sd'|' -)
  [ "$shards" = 't/a.test.sh|t/b.test.sh,t/c.test.sh|t/d.test.sh' ] \
    || fail "unexpected LPT shard split: $shards"
  jq -e '.state == "success" and (.description | contains("GitHub Actions"))' "$STUB/sa/statuses.jsonl" >/dev/null \
    || fail "commit status not posted for GitHub Actions: $(cat "$STUB/sa/statuses.jsonl" 2>&1)"
}

# Catch a lost colon-bearing case in a packed shard, a missing rerun or a record that omits the failed file.
t_suiteactionsredalone() {
  sa_setup
  git -C "$R" rm -qf a.test.sh 2>/dev/null || :
  mkdir -p "$R/a" && tee "$R/a/a.test.sh" "$R/a/b.test.sh" <<<'echo ok' >/dev/null \
    && git -C "$R" add a && git -C "$R" commit -qm "add two tests" || fail "commit failed"
  mkdir -p "$ST/release" && printf '# 1.0.0\n\n- Fix.\n' > "$ST/release/1.0.0.md"
  sa_ready_actions 2
  sa_pack_step
  cat > "$STUB/sa/on_dispatch" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$STUB/sa/config.json"
SA="$STUB/sa"
. "$SA/make_zip.sh"
run_id=$(jq -r .inputs.run_id <<<"$1")
lists=$(jq -r .inputs.lists <<<"$1")
n=$(jq 'length' <<<"$lists")
gh_id=$(jq -r .next_run_id "$CFG")
jobs='[]'; arts='[]'; conc=success
for ((i = 0; i < n; i++)); do
  b64=$(jq -r --argjson i "$i" '.[$i]' <<<"$lists")
  f=$(printf '%s' "$b64" | base64 -d | gzip -dc)
  aid=$((gh_id * 10 + i))
  if [ "$f" = a/b.test.sh ]; then
    rc=1; conc=failure; jconc=failure
    wt="== $f"$'\n'"FAIL [beta]: boom"$'\n'"-- FAIL $f"$'\n'
    tl="TESTRUN files=1"$'\n'"== $f"$'\n'"-- FAIL $f"$'\n'
    okc=''; failc=${f//\//:}
  else
    rc=0; jconc=success
    wt="== $f"$'\n'"ok alpha"$'\n'"-- ok $f"$'\n'
    tl="TESTRUN files=1"$'\n'"== $f"$'\n'"-- ok $f"$'\n'
    okc='alpha'; failc=''
  fi
  sa_make_zip "$SA/artifacts/$aid.zip" "$rc" "$wt" "$tl" "$okc" "$failc" "$SA/pack.sh"
  jobs=$(jq -c --argjson j "$((i + 1))" --arg n "suite ($i)" --arg c "$jconc" '. + [{id: $j, name: $n, status: "completed", conclusion: $c}]' <<<"$jobs")
  arts=$(jq -c --argjson id "$aid" --arg n "conveyor-suite-${run_id}-${i}" '. + [{id: $id, name: $n}]' <<<"$arts")
done
url="https://github.com/o/r/actions/runs/$gh_id"
jq -c --arg r "$gh_id" --arg u "$url" --arg rid "$run_id" --arg c "$conc" --argjson id "$gh_id" --argjson j "$jobs" --argjson a "$arts" '
  .next_run_id = ($id + 1)
  | .runs += [{id: $id, name: ("conveyor-suite " + $rid), display_title: ("conveyor-suite " + $rid), status: "completed", conclusion: $c, html_url: $u}]
  | .run_details[$r] = {id: $id, status: "completed", conclusion: $c, html_url: $u}
  | .jobs[$r] = $j | .artifacts[$r] = $a' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
EOF
  chmod +x "$STUB/sa/on_dispatch"
  local out rc=0 rj="$T/$CASE/cards/release/run.json"
  out=$(CONVEYOR_ACTIONS_POLL_SEC=0 loop release-prep 1.0.0 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "expected red release-prep (rc=$rc): $out"
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" = 2 ] \
    || fail "expected 2 dispatches (suite + rerun alone), got $(wc -l < "$STUB/sa/dispatches.jsonl")"
  local rerun_files
  rerun_files=$(sed -n '2p' "$STUB/sa/dispatches.jsonl" | jq -r '.inputs.lists' | jq -r '.[]' | base64 -d | gzip -dc)
  [ "$rerun_files" = a/b.test.sh ] || fail "rerun dispatch did not send only a/b.test.sh: $rerun_files"
  jq -e '.state == "failed" and .cases == ["a:b.test.sh"] and (.files.failed == ["a/b.test.sh"])
    and (.alone | length == 1) and (.alone[0].case == "a/b.test.sh: beta") and (.alone[0].verdict == "failed")' "$rj" >/dev/null \
    || fail "run.json missing red rerun record: $(cat "$rj")"
}

# Bugs caught: a machine with no artifact passing the suite, omitting its files, or dispatching per-file reruns for it.
t_suiteactionsnoartifact() {
  sa_setup
  git -C "$R" rm -qf a.test.sh 2>/dev/null || :
  mkdir -p "$R/t" && tee "$R/t/a.test.sh" "$R/t/b.test.sh" <<<'echo ok' >/dev/null \
    && git -C "$R" add t && git -C "$R" commit -qm "add two tests" || fail "commit failed"
  mkdir -p "$ST/release" && printf '# 1.0.0\n\n- Fix.\n' > "$ST/release/1.0.0.md"
  sa_ready_actions 2
  cat > "$STUB/sa/on_dispatch" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$STUB/sa/config.json"
SA="$STUB/sa"
. "$SA/make_zip.sh"
run_id=$(jq -r .inputs.run_id <<<"$1")
gh_id=$(jq -r .next_run_id "$CFG")
sa_make_zip "$SA/artifacts/$((gh_id * 10)).zip" 0 $'== t/a.test.sh\n-- ok t/a.test.sh\n' $'TESTRUN files=1\n== t/a.test.sh\n-- ok t/a.test.sh\n' alpha
url="https://github.com/o/r/actions/runs/$gh_id"
jq -c --arg r "$gh_id" --arg u "$url" --arg rid "$run_id" --argjson id "$gh_id" --argjson aid "$((gh_id * 10))" '
  .next_run_id = ($id + 1)
  | .runs += [{id: $id, name: ("conveyor-suite " + $rid), display_title: ("conveyor-suite " + $rid), status: "completed", conclusion: "success", html_url: $u}]
  | .run_details[$r] = {id: $id, status: "completed", conclusion: "success", html_url: $u}
  | .jobs[$r] = [{id: 1, name: "suite (0)", status: "completed", conclusion: "success"}, {id: 2, name: "suite (1)", status: "completed", conclusion: "success"}]
  | .artifacts[$r] = [{id: $aid, name: ("conveyor-suite-" + $rid + "-0")}]' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
EOF
  chmod +x "$STUB/sa/on_dispatch"
  local out rc=0 rj="$T/$CASE/cards/release/run.json"
  out=$(CONVEYOR_ACTIONS_POLL_SEC=0 loop release-prep 1.0.0 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "expected red release-prep when shard 1 has no artifact (rc=$rc): $out"
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "missing artifact must not dispatch reruns: $(wc -l < "$STUB/sa/dispatches.jsonl")"
  grep -q 'machine 1 ended with no result.*t/b.test.sh' <<<"$out" \
    || fail "output did not name missing shard 1 and t/b.test.sh: $out"
  jq -e '.state == "failed" and (.files.failed == ["t/b.test.sh"]) and (.cases == ["t/b.test.sh"])' "$rj" >/dev/null \
    || fail "run.json did not record missing artifact shard files: $(cat "$rj")"
  sa_refuse_artifacts
}

# Bugs caught: reused whole pass still dispatching a workflow on GitHub; not-ready check or missing commit not ending
# "not started"; 6 failed GitHub reads not ending and cancelling the run on GitHub; release-run stop not cancelling.
t_suiteactionsguards() {
  sa_setup
  mkdir -p "$R/t" && printf 'echo ok\n' > "$R/t/a.test.sh" && git -C "$R" add t && git -C "$R" commit -qm "add test" || fail "commit failed"
  mkdir -p "$ST/release" && printf '# 1.0.0\n\n- Notes.\n' > "$ST/release/1.0.0.md"
  local sha rj="$T/$CASE/cards/release/run.json" out rc
  sha=$(git -C "$R" rev-parse HEAD)

  # 1. Reused whole pass dispatches nothing.
  sa_ready_actions 3
  jq -cn --arg s "$sha" '{sha: $s, time: "2026-12-30T00:00:00Z", by: "full test", machine: "actions", files: {"t/a.test.sh": "ok"}}' > "$ST/suites.jsonl"
  rc=0; out=$(CONVEYOR_ACTIONS_POLL_SEC=0 loop release-prep 1.0.0 2>&1) || rc=$?
  [ "$rc" = 0 ] && [ ! -s "$STUB/sa/dispatches.jsonl" ] \
    || fail "reused whole pass failed or dispatched (rc=$rc): $out"
  rm -f "$ST/suites.jsonl"

  # 2. Not-ready check ends "not started" with reason.
  sa_cfg '.actions_enabled = false'
  rc=0; out=$(CONVEYOR_ACTIONS_POLL_SEC=0 loop release-prep 1.0.0 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.state == "not started" and (.machine.reason | contains("Actions enabled"))' "$rj" >/dev/null \
    || fail "expected not started on disabled Actions (rc=$rc): $out $(cat "$rj")"

  # 3. Commit missing on GitHub ends "not started" naming commit.
  sa_ready_actions 3
  sa_cfg '.commits = []'
  rc=0; out=$(CONVEYOR_ACTIONS_POLL_SEC=0 loop release-prep 1.0.0 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.state == "not started" and (.machine.reason | contains("not on GitHub"))' "$rj" >/dev/null \
    || fail "expected not started on missing commit (rc=$rc): $out $(cat "$rj")"

  # 4. 6 consecutive failed GitHub reads cancel the run and end failed.
  sa_ready_actions 1
  sa_cfg '.read_failures = 6'
  cat > "$STUB/sa/on_dispatch" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$STUB/sa/config.json"
run_id=$(jq -r .inputs.run_id <<<"$1")
gh_id=$(jq -r .next_run_id "$CFG")
url="https://github.com/o/r/actions/runs/$gh_id"
jq -c --arg r "$gh_id" --arg u "$url" --arg rid "$run_id" --argjson id "$gh_id" '
  .next_run_id = ($id + 1)
  | .runs += [{id: $id, name: ("conveyor-suite " + $rid), display_title: ("conveyor-suite " + $rid), status: "in_progress", conclusion: null, html_url: $u}]
  | .run_details[$r] = {id: $id, status: "in_progress", conclusion: null, html_url: $u}' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
EOF
  chmod +x "$STUB/sa/on_dispatch"
  rc=0; out=$(CONVEYOR_ACTIONS_POLL_SEC=0 loop release-prep 1.0.0 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -q '6 failed reads in a row' <<<"$out" && grep -qxF '101' "$STUB/sa/cancels.log" \
    || fail "expected cancel after 6 failed reads (rc=$rc): $out; cancels=$(cat "$STUB/sa/cancels.log" 2>&1)"

  # 5. release-run stop cancels an in-flight GitHub Actions run through releasestop() -> hoststop().
  local bg stop_id
  rm -f "$STUB/sa/cancels.log" "$STUB/prep.out"
  sa_cfg '.read_failures = 0'
  ( CONVEYOR_ACTIONS_POLL_SEC=5 loop release-prep 1.0.0 > "$STUB/prep.out" 2>&1 ) & bg=$!
  if ! wait_until 'jq -e ".state == \"running\" and (.machine.run | numbers)" "'"$rj"'" >/dev/null 2>&1' 'cat "$STUB/prep.out" 2>&1'; then
    kill "$bg" 2>/dev/null; wait "$bg" 2>/dev/null || :
    fail "release-prep did not record an in-flight GitHub Actions run id: $(cat "$rj" "$STUB/prep.out" 2>&1)"
  fi
  stop_id=$(jq -r .machine.run "$rj")
  rc=0; out=$(loop release-run stop 2>&1) || rc=$?
  wait "$bg" 2>/dev/null || :
  [ "$rc" = 0 ] && grep -qxF "$stop_id" "$STUB/sa/cancels.log" && jq -e '.state == "stopped"' "$rj" >/dev/null \
    || fail "release-run stop did not cancel GitHub Actions run $stop_id (rc=$rc): $out; cancels=$(cat "$STUB/sa/cancels.log" 2>&1); run=$(cat "$rj" 2>&1)"
}

# Bugs caught: E1 (sa_collect_files letting log-less bash .conveyor/test-full.sh pass on rerun or dispatching deleted/non-test
# paths from CONVEYOR_SUITE_FILES), E3 (6 failed reads or testTimeout dropping unfinished shards from testlog),
# E4 (/artifacts HTTP 503 failures never reaching 6), and E6 (live progress advancing when no new artifact arrived).
t_suiteactionsedge() {
  sa_setup
  git -C "$R" rm -qf a.test.sh 2>/dev/null || :
  mkdir -p "$R/t" && tee "$R/t/a.test.sh" "$R/t/b.test.sh" "$R/t/c.test.sh" <<<'echo ok' >/dev/null \
    && git -C "$R" add t && git -C "$R" commit -qm "add three tests" || fail "commit failed"
  sa_ready_actions 3
  local wt="$T/$CASE/wt" sha out rc
  sha=$(git -C "$R" rev-parse HEAD)
  rm -rf "$wt" "$wt".*
  git -C "$R" worktree add -q --detach "$wt" "$sha" || fail "worktree add failed"

  # E1a: log-less suite failure in wt.rerun must fail without dispatching.
  printf 'fail\tbash .conveyor/test-full.sh\n' > "$wt.rerun"
  fx_in '. "$HERE/lib/suitehost.sh" && SH_KIND=actions SH_MACHINES=1 SH_NAME="GitHub Actions (1 machines)" && sa_tests "'"$wt"'" test.full alone'
  [ "$RC" = 1 ] && [ ! -s "$STUB/sa/dispatches.jsonl" ] && grep -q 'bash .conveyor/test-full.sh' "$wt.test" \
    || fail "E1a: log-less rerun did not fail without dispatch (rc=$RC): $(cat "$wt.test" 2>&1)"

  # E1b: CONVEYOR_SUITE_FILES filters out deleted and non-test paths.
  printf 'src/app.sh\nt/gone.test.sh\nt/a.test.sh\n' > "$wt.files"
  cat > "$STUB/sa/on_dispatch" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$STUB/sa/config.json"; SA="$STUB/sa"; . "$SA/make_zip.sh"
run_id=$(jq -r .inputs.run_id <<<"$1"); gh_id=$(jq -r .next_run_id "$CFG")
sa_make_zip "$SA/artifacts/$((gh_id * 10)).zip" 0 $'== t/a.test.sh\n-- ok t/a.test.sh\n' $'TESTRUN files=1\n== t/a.test.sh\n-- ok t/a.test.sh\n' a
url="https://github.com/o/r/actions/runs/$gh_id"
jq -c --arg r "$gh_id" --arg u "$url" --arg rid "$run_id" --argjson id "$gh_id" --argjson aid "$((gh_id * 10))" '
  .next_run_id = ($id + 1) | .runs += [{id: $id, name: ("conveyor-suite " + $rid), display_title: ("conveyor-suite " + $rid), status: "completed", conclusion: "success", html_url: $u}]
  | .run_details[$r] = {id: $id, status: "completed", conclusion: "success", html_url: $u}
  | .jobs[$r] = [{id: 1, name: "suite (0)", status: "completed", conclusion: "success"}]
  | .artifacts[$r] = [{id: $aid, name: ("conveyor-suite-" + $rid + "-0")}]' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
EOF
  chmod +x "$STUB/sa/on_dispatch"
  fx_in '. "$HERE/lib/suitehost.sh" && SH_KIND=actions SH_MACHINES=3 SH_NAME="GitHub Actions (3 machines)" && CONVEYOR_SUITE_FILES="'"$wt.files"'" CONVEYOR_ACTIONS_POLL_SEC=0 sa_tests "'"$wt"'" test.full'
  [ "$RC" = 0 ] && [ "$(jq -r '.inputs.lists | fromjson | length' "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "E1b: partial rerun dispatched wrong shards (rc=$RC): $(cat "$STUB/sa/dispatches.jsonl" "$wt.test" 2>&1)"

  # E3 + E4 + E6: shard 0 ok, shard 1 fail, shard 2 still running (no artifact).
  cat > "$STUB/sa/on_dispatch" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$STUB/sa/config.json"; SA="$STUB/sa"; . "$SA/make_zip.sh"
run_id=$(jq -r .inputs.run_id <<<"$1"); gh_id=$(jq -r .next_run_id "$CFG")
sa_make_zip "$SA/artifacts/$((gh_id * 10)).zip" 0 $'== t/a.test.sh\n-- ok t/a.test.sh\n' $'TESTRUN files=1\n== t/a.test.sh\n-- ok t/a.test.sh\n' a
sa_make_zip "$SA/artifacts/$((gh_id * 10 + 1)).zip" 1 $'== t/b.test.sh\n-- FAIL t/b.test.sh\n' $'TESTRUN files=1\n== t/b.test.sh\n-- FAIL t/b.test.sh\n' '' b
url="https://github.com/o/r/actions/runs/$gh_id"
jq -c --arg r "$gh_id" --arg u "$url" --arg rid "$run_id" --argjson id "$gh_id" --argjson a0 "$((gh_id * 10))" --argjson a1 "$((gh_id * 10 + 1))" '
  .next_run_id = ($id + 1) | .runs += [{id: $id, name: ("conveyor-suite " + $rid), display_title: ("conveyor-suite " + $rid), status: "in_progress", conclusion: null, html_url: $u}]
  | .run_details[$r] = {id: $id, status: "in_progress", conclusion: null, html_url: $u}
  | .jobs[$r] = [{id: 1, name: "suite (0)", status: "completed", conclusion: "success"}, {id: 2, name: "suite (1)", status: "completed", conclusion: "failure"}, {id: 3, name: "suite (2)", status: "in_progress", conclusion: null}]
  | .artifacts[$r] = [{id: $a0, name: ("conveyor-suite-" + $rid + "-0")}, {id: $a1, name: ("conveyor-suite-" + $rid + "-1")}]' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
EOF
  rm -f "$STUB/sa/cancels.log"
  sa_cfg '.artifacts_failures = 6 | .complete_after_art_poll = false'
  fx_in '. "$HERE/lib/suitehost.sh" && SH_KIND=actions SH_MACHINES=3 SH_NAME="GitHub Actions (3 machines)" && CONVEYOR_ACTIONS_POLL_SEC=0 sa_tests "'"$wt"'" test.full && :; rc=$?; suitekeep "'"$wt"'" "'"$sha"'" "$rc" release-prep >/dev/null || :; exit "$rc"'
  [ "$RC" = 1 ] && grep -q '6 failed reads in a row' "$wt.test" && grep -qxF '102' "$STUB/sa/cancels.log" \
    || fail "E4: /artifacts 503 failures did not cancel after 6 reads (rc=$RC): $(cat "$wt.test" "$STUB/sa/cancels.log" 2>&1)"
  jq -e --arg s "$sha" '.sha == $s and .files["t/c.test.sh"] == "fail"' "$ST/suites.jsonl" >/dev/null \
    || fail "E3: unfinished shard t/c.test.sh missing from suites.jsonl: $(cat "$ST/suites.jsonl" 2>&1)"

  # E3b: shards 0/1 done, shard 2 still running when testTimeout hits -> shard 2 marked fail in suites.jsonl, run cancelled.
  rm -f "$STUB/sa/cancels.log" "$ST/suites.jsonl"
  sa_cfg '.artifacts_failures = 0 | .complete_after_art_poll = false'
  fx_in '. "$HERE/lib/suitehost.sh" && SH_KIND=actions SH_MACHINES=3 SH_NAME="GitHub Actions (3 machines)" && TEST_TIMEOUT=1 CONVEYOR_ACTIONS_POLL_SEC=1 sa_tests "'"$wt"'" test.full; rc=$?; suitekeep "'"$wt"'" "'"$sha"'" "$rc" release-prep >/dev/null || :; exit "$rc"'
  [ "$RC" = 124 ] && grep -qxF '103' "$STUB/sa/cancels.log" && jq -e --arg s "$sha" '.sha == $s and .files["t/a.test.sh"] == "ok" and .files["t/b.test.sh"] == "fail" and .files["t/c.test.sh"] == "fail"' "$ST/suites.jsonl" >/dev/null \
    || fail "E3b: testTimeout did not keep partial results with t/c.test.sh failed (rc=$RC): $(cat "$ST/suites.jsonl" "$wt.test" 2>&1)"

  # E6: no new artifact keeps .live progress empty across polls.
  cat > "$STUB/sa/on_dispatch" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="$STUB/sa/config.json"; run_id=$(jq -r .inputs.run_id <<<"$1"); gh_id=$(jq -r .next_run_id "$CFG")
url="https://github.com/o/r/actions/runs/$gh_id"
jq -c --arg r "$gh_id" --arg u "$url" --arg rid "$run_id" --argjson id "$gh_id" '
  .next_run_id = ($id + 1) | .runs += [{id: $id, name: ("conveyor-suite " + $rid), display_title: ("conveyor-suite " + $rid), status: "in_progress", conclusion: null, html_url: $u}]
  | .run_details[$r] = {id: $id, status: "in_progress", conclusion: null, html_url: $u}
  | .jobs[$r] = [{id: 1, name: "suite (0)", status: "completed", conclusion: "success"}]
  | .artifacts[$r] = []' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
EOF
  sa_cfg '.artifacts_failures = 0 | .complete_after_art_poll = true'
  fx_in '. "$HERE/lib/suitehost.sh" && SH_KIND=actions SH_MACHINES=1 SH_NAME="GitHub Actions (1 machines)" && CONVEYOR_ACTIONS_POLL_SEC=0 sa_tests "'"$wt"'" test.full'
  [ "$RC" = 1 ] && [ "$(jq -r .progress "$wt.live")" = "" ] \
    || fail "E6: .live progress advanced without any new artifact (rc=$RC): $(cat "$wt.live" 2>&1)"
  git -C "$R" worktree remove --force "$wt" 2>/dev/null || :
  rm -rf "$wt" "$wt".*
}
