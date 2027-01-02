#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Tests for pre-push tests on GitHub Actions (control push-tests-on, lib/pushactions.sh, push-stop cancellation).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteactions.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushactions.sh"

# Bugs caught: default pushTestsOn is not local; invalid value accepted or mutates control.json.
t_pushtestsoncontrol() {
  setup '[]'
  local C=$ST/control.json out rc=0
  [ "$(loop control | jq -r .pushTestsOn)" = local ] || fail "default pushTestsOn was not local"
  loop control push-tests-on actions >/dev/null && [ "$(jq -r .pushTestsOn "$C")" = actions ] \
    || fail "push-tests-on actions did not persist"
  loop control push-tests-on local >/dev/null && [ "$(jq -r .pushTestsOn "$C")" = local ] \
    || fail "push-tests-on local did not persist"
  out=$(loop control push-tests-on bogus 2>&1) || rc=$?
  [ "$rc" = 2 ] && [ -n "$out" ] && [ "$(jq -r .pushTestsOn "$C")" = local ] \
    || fail "invalid push-tests-on accepted (rc=$rc): $out"
}

# Bugs caught: commit not pushed to conveyor/push-test before dispatch; wrong files/machines dispatched;
# temp branch left behind after passing run; tested commit not pushed to origin/main.
t_pushactionspass() {
  pa_setup 4
  local sha
  sha=$(pa_land_test 'a.test.sh')
  pa_on_dispatch 0 $'TESTRUN files=1\n== a.test.sh\n-- ok a.test.sh\n' success
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" = 0 ] && [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$sha" ] \
    || fail "push failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  ! pa_branch_exists || fail "conveyor/push-test branch was left behind after passing run"
  [ ! -s "$STUB/sa/branch_err.log" ] || fail "branch check failed at dispatch: $(cat "$STUB/sa/branch_err.log")"
  grep -qxF "$sha" "$STUB/sa/branch_ok.log" || fail "conveyor/push-test did not hold $sha at dispatch"
  [ "$(cat "$STUB/sa/dispatched_files.log")" = "a.test.sh" ] \
    || fail "expected dispatched file a.test.sh, got: $(cat "$STUB/sa/dispatched_files.log")"
  jq -e '(.inputs.lists | fromjson | length) == 1' "$STUB/sa/dispatches.jsonl" >/dev/null \
    || fail "expected 1 shard for 1 file: $(cat "$STUB/sa/dispatches.jsonl")"
  jq -e --arg s "$sha" '.inputs.commit == $s' "$STUB/sa/dispatches.jsonl" >/dev/null \
    || fail "dispatch did not test commit $sha: $(cat "$STUB/sa/dispatches.jsonl")"
}

# Bugs caught: failed file on GitHub not retried once alone; repeat failure does not hold push with kind check + actionsUrl;
# temp branch left behind after failed run.
t_pushactionsfail() {
  pa_setup 2
  local sha prev line
  prev=$(git -C "$R" rev-parse HEAD)
  sha=$(pa_land_test 'bad.test.sh' 'exit 1')
  pa_on_dispatch 1 $'TESTRUN files=1\n== bad.test.sh\nboom\n-- FAIL bad.test.sh\n' failure
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" != 0 ] && [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$prev" ] \
    || fail "origin/main moved despite failed GitHub test (rc=$RC): $(cat "$T/$CASE/run.out")"
  ! pa_branch_exists || fail "conveyor/push-test branch was left behind after failed run"
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" -eq 2 ] \
    || fail "expected initial dispatch + 1 retry dispatch: $(cat "$STUB/sa/dispatches.jsonl")"
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.kind == "check" and .actions == true and .failedChecks == ["bad.test.sh"] and (.actionsChosen == 1) and ((.actionsUrl // "") | startswith("https://"))' <<<"$line" >/dev/null \
    || fail "push fail record wrong: line=[$line] out=$(cat "$T/$CASE/run.out")"
}

# Bugs caught: readiness failure falls back locally or pushes conveyor/push-test instead of waiting with kind transport + actionsWait + githubReason.
t_pushactionswait() {
  pa_setup 2
  local sha prev line
  prev=$(git -C "$R" rev-parse HEAD)
  sha=$(pa_land_test 'w.test.sh')
  sa_cfg '.actions_enabled = false'
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" != 0 ] && [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$prev" ] \
    || fail "push fell back locally and moved origin/main (rc=$RC): $(cat "$T/$CASE/run.out")"
  ! pa_branch_exists || fail "conveyor/push-test branch pushed despite failed readiness check"
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.kind == "transport" and .actions == true and .actionsWait == true and (.githubReason | contains("Actions")) and ((.retryAt // "") | length > 0)' <<<"$line" >/dev/null \
    || fail "waiting record missing expected fields: line=[$line] out=$(cat "$T/$CASE/run.out")"
  # Verify --local override runs this one push locally without changing pushTestsOn.
  pa_push 'c-pa' 7 "$sha" 'PUSHLOCAL=1'
  [ "$RC" = 0 ] && [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$sha" ] \
    || fail "one-shot local push failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ "$(loop control | jq -r .pushTestsOn)" = actions ] || fail "one-shot local push changed pushTestsOn"
}

# Bugs caught: commit with privacy hit pushed to conveyor/push-test before privacy check runs.
t_pushactionsprivacy() {
  pa_setup 2
  local sha prev line hit
  prev=$(git -C "$R" rev-parse HEAD)
  hit="/Us""ers/ex""ample/secret"
  printf '%s\n' "$hit" > "$R/leak.txt"
  mkdir -p "$R" && printf '#!/usr/bin/env bash\necho ok\n' > "$R/leak.test.sh" && chmod +x "$R/leak.test.sh"
  git -C "$R" add leak.txt leak.test.sh
  git -C "$R" commit -qm "add leak"
  sha=$(git -C "$R" rev-parse HEAD)
  printf '{"card":"c-leak","issue":7,"step":"landed","time":"2027-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"%s","reason":"","product":false}\n' "$sha" >> "$ST/cards.jsonl"
  pa_push 'c-leak' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" != 0 ] || fail "expected privacy check to block push: $(cat "$T/$CASE/run.out")"
  ! pa_branch_exists || fail "conveyor/push-test received a commit with a privacy hit"
  [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$prev" ] || fail "origin/main moved despite privacy hit"
  [ ! -s "$STUB/sa/dispatches.jsonl" ] || fail "workflow dispatched despite privacy hit: $(cat "$STUB/sa/dispatches.jsonl")"
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.kind == "check" and .check == "privacy" and .actions == true' <<<"$line" >/dev/null \
    || fail "privacy fail record wrong: line=[$line] out=$(cat "$T/$CASE/run.out")"
}

# Bugs caught: push-stop does not cancel the running GitHub Actions workflow or delete conveyor/push-test.
t_pushactionsstop() {
  pa_setup 2
  local sha sleeper spid sstart out
  sha=$(pa_land_test 's.test.sh')
  git -C "$R" push --no-verify --force "$SA_ORIG" "$sha:refs/heads/conveyor/push-test" >/dev/null 2>&1
  pa_branch_exists || fail "setup did not create conveyor/push-test"
  sleep 60 & spid=$! # sleep: dummy live push process for push-stop to signal
  sstart=$(LC_ALL=C ps -p "$spid" -o lstart= | sed 's/^ *//')
  mkdir -p "$ST"
  jq -cn --argjson p "$spid" --arg st "$sstart" --arg s "$sha" --arg j "$spid.12345" \
    '{pid:$p, procStarted:$st, job:$j, sha:$s, card:"c-pa", issue:7, by:"loop", stage:"tests", closing:false,
      started:"2027-01-01T00:00:00Z", since:"2027-01-01T00:00:00Z",
      actions:true, actionsRun:4242, actionsSlug:"o/r", actionsBranch:"conveyor/push-test",
      actionsRemote:"https://github.com/o/r.git"}' > "$ST/pushing"
  out=$(loop push-stop --why "owner cancelled" 2>&1) || fail "push-stop failed: $out"
  grep -qxF '4242' "$STUB/sa/cancels.log" \
    || fail "push-stop did not cancel GitHub run 4242: $(cat "$STUB/sa/cancels.log" 2>/dev/null)"
  ! pa_branch_exists || fail "push-stop left conveyor/push-test behind"
}

# Bugs caught (E1): temporary push goes to a different pushurl than fetch URL before privacy check.
t_pushactionsurlmismatch() {
  pa_setup 2
  local sha other=$T/$CASE/other.git line
  git init --bare -q "$other"
  git -C "$R" remote set-url --push origin "$other"
  sha=$(pa_land_test 'u.test.sh')
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" != 0 ] || fail "expected pushurl mismatch to wait: $(cat "$T/$CASE/run.out")"
  ! pa_branch_exists || fail "conveyor/push-test pushed to fetch repo"
  ! git -C "$other" show-ref --verify --quiet refs/heads/conveyor/push-test || fail "conveyor/push-test pushed to mismatched pushurl"
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.kind == "transport" and .actionsWait == true and (.githubReason | contains("another address"))' <<<"$line" >/dev/null \
    || fail "mismatch wait record wrong: line=[$line]"
}

# Bugs caught (E2): green suite accepted even though outcome lines do not match selected push files.
t_pushactionscoverage() {
  pa_setup 2
  local sha prev line
  prev=$(git -C "$R" rev-parse HEAD)
  sha=$(pa_land_test 'cov.test.sh')
  pa_on_dispatch 0 $'TESTRUN files=1\n== other.test.sh\n-- ok other.test.sh\n' success
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" != 0 ] && [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$prev" ] \
    || fail "origin/main moved despite mismatched GitHub results: $(cat "$T/$CASE/run.out")"
  ! pa_branch_exists || fail "conveyor/push-test left behind after coverage mismatch"
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.kind == "transport" and .actionsWait == true and (.githubReason | contains("cov.test.sh"))' <<<"$line" >/dev/null \
    || fail "coverage wait record wrong: line=[$line]"
}

# Bugs caught (E3): repeat failure on GitHub loses failed case names when recording mainred.json.
t_pushactionscases() {
  pa_setup 2
  local sha
  sha=$(pa_land_test 'case.test.sh' 'exit 1')
  pa_on_dispatch 1 $'TESTRUN files=1\n== case.test.sh\nnot ok 1 - broken case name\n-- FAIL case.test.sh\n' failure
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" != 0 ] || fail "expected push to fail"
  jq -e '.reds[]? | .cases[]? | select(.case == "case.test.sh" and (.failed | index("broken case name") != null))' "$ST/mainred.json" >/dev/null \
    || fail "mainred.json lost failed case name: $(cat "$ST/mainred.json" 2>/dev/null)"
}

# Bugs caught (E4): GitHub failure files a fix card even after a newer landing changed the failed file.
t_pushactionsmoved() {
  pa_setup 2
  local sha sha2
  sha=$(pa_land_test 'mv.test.sh' 'exit 1')
  cat > "$STUB/sa/on_dispatch" <<EOF
#!/usr/bin/env bash
set -euo pipefail
SA="$STUB/sa"
CFG="\$SA/config.json"
input=\$1
run_id=\$(jq -r '.inputs.run_id' <<<"\$input")
rid=\$(jq -r '.next_run_id // 101' "\$CFG")
# On the retry dispatch (2nd dispatch), land a newer commit modifying mv.test.sh before completing.
n_disp=\$(wc -l < "\$SA/dispatches.jsonl")
rc_out=1
wt_out=\$'TESTRUN files=1\n== mv.test.sh\n-- FAIL mv.test.sh\n'
conc_out=failure
if [ "\$n_disp" -eq 2 ]; then
  printf '#!/usr/bin/env bash\necho fixed\n' > "$R/mv.test.sh"
  git -C "$R" add mv.test.sh
  git -C "$R" commit -qm "fix mv.test.sh"
  s2=\$(git -C "$R" rev-parse HEAD)
  printf '{"card":"c-fix-mv","issue":8,"step":"landed","time":"2027-01-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"%s","reason":"","product":false}\n' "\$s2" >> "$ST/cards.jsonl"
elif [ "\$n_disp" -ge 3 ]; then
  rc_out=0
  wt_out=\$'TESTRUN files=1\n== mv.test.sh\n-- ok mv.test.sh\n'
  conc_out=success
fi
. "\$SA/make_zip.sh"
aid=\$((rid * 10))
sa_make_zip "\$SA/artifacts/\$aid.zip" "\$rc_out" "\$wt_out" 'log'
url="https://github.com/o/r/actions/runs/\$rid"
jq -c --argjson rid "\$rid" --arg nm "conveyor-suite \$run_id" --arg url "\$url" --argjson aid "\$aid" --arg anm "conveyor-suite-\${run_id}-0" --arg conc "\$conc_out" '
  .next_run_id = (\$rid + 1)
  | .runs += [{id: \$rid, name: \$nm, display_title: \$nm, status: "completed", conclusion: \$conc, html_url: \$url}]
  | .run_details[(\$rid | tostring)] = {id: \$rid, status: "completed", conclusion: \$conc, html_url: \$url}
  | .jobs[(\$rid | tostring)] = [{name: "suite-0", status: "completed", conclusion: \$conc}]
  | .artifacts[(\$rid | tostring)] = [{id: \$aid, name: \$anm}]' "\$CFG" > "\$CFG.new" && mv "\$CFG.new" "\$CFG"
EOF
  chmod +x "$STUB/sa/on_dispatch"
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  sha2=$(git -C "$R" rev-parse HEAD)
  [ "$sha2" != "$sha" ] || fail "setup did not advance main during retry"
  grep -qF "the push starts again on main at ${sha2:0:12}" "$T/$CASE/run.out" \
    || fail "expected push to restart on newer main ${sha2:0:12} (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$sha2" ] \
    || fail "expected restarted push on $sha2 to succeed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$ST/mainred.json" ] || ! jq -e '.reds[]? | .cases[]? | select(.case == "mv.test.sh")' "$ST/mainred.json" >/dev/null \
    || fail "filed mainred fix for stale commit after newer landing: $(cat "$ST/mainred.json")"
}

# Bugs caught (E5): suite-machine check --json --actions returns local host when release suite runs on This machine.
t_pushactionscheck() {
  pa_setup 2
  loop control suite-machine local >/dev/null || fail "could not switch suite-machine to local"
  local out
  out=$(loop suite-machine check --json --no-create --actions) || fail "actions check failed: $out"
  jq -e '.kind == "actions" and (.workflow | type) == "object" and (.probe | type) == "object"' <<<"$out" >/dev/null \
    || fail "actions check returned wrong shape: $out"
}

# Bugs caught (E6): push-stop leaves an accepted run queued when only actionsRunId (not numeric actionsRun) is in pushing.
t_pushactionsstoprunid() {
  pa_setup 2
  local sha sleeper spid sstart out
  sha=$(pa_land_test 'sr.test.sh')
  sa_cfg '.runs += [{id: 7777, name: "conveyor-suite rel-pending-99", display_title: "conveyor-suite rel-pending-99", status: "queued", conclusion: null, html_url: "https://github.com/o/r/actions/runs/7777"}]'
  sleep 60 & spid=$! # sleep: dummy live push process for push-stop to signal
  sstart=$(LC_ALL=C ps -p "$spid" -o lstart= | sed 's/^ *//')
  mkdir -p "$ST"
  jq -cn --argjson p "$spid" --arg st "$sstart" --arg s "$sha" --arg j "$spid.54321" \
    '{pid:$p, procStarted:$st, job:$j, sha:$s, card:"c-pa", issue:7, by:"loop", stage:"tests", closing:false,
      started:"2027-01-01T00:00:00Z", since:"2027-01-01T00:00:00Z",
      actions:true, actionsRunId:"rel-pending-99", actionsSlug:"o/r", actionsBranch:"conveyor/push-test",
      actionsRemote:"https://github.com/o/r.git"}' > "$ST/pushing"
  out=$(CONVEYOR_ACTIONS_CANCEL_POLL_SEC=0 loop push-stop --why "owner cancelled" 2>&1) || fail "push-stop failed: $out"
  grep -qxF '7777' "$STUB/sa/cancels.log" \
    || fail "push-stop did not cancel queued GitHub run 7777 by runId: $(cat "$STUB/sa/cancels.log" 2>/dev/null)"
}

# Bugs caught (E7): failed deletion of conveyor/push-test returns success and lets push update origin/main.
t_pushactionsdeletefail() {
  pa_setup 2
  local sha prev orig line
  orig=$SA_ORIG
  prev=$(git -C "$R" rev-parse HEAD)
  sha=$(pa_land_test 'df.test.sh')
  pushact_git_stub 'https://github.com/o/r.git' "$orig" \
    'for a in "$@"; do if [ "$a" = "--delete" ]; then echo "remote: error: protected branch conveyor/push-test" >&2; exit 1; fi; done'
  pa_on_dispatch 0 $'TESTRUN files=1\n== df.test.sh\n-- ok df.test.sh\n' success
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" != 0 ] && [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$prev" ] \
    || fail "push proceeded despite failed branch delete (rc=$RC): $(cat "$T/$CASE/run.out")"
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.actionsWait == true and (.githubReason | contains("conveyor/push-test"))' <<<"$line" >/dev/null \
    || fail "failed delete wait record wrong: line=[$line]"
}

# Bugs caught (E8): alone retry exceeds GitHub machines at once when multiple files fail.
t_pushactionsretrycap() {
  pa_setup 1
  local sha retry_shards
  pa_land_test 'r1.test.sh' 'exit 1' >/dev/null
  sha=$(pa_land_test 'r2.test.sh' 'exit 1')
  pa_on_dispatch 1 $'TESTRUN files=2\n== r1.test.sh\n-- FAIL r1.test.sh\n== r2.test.sh\n-- FAIL r2.test.sh\n' failure
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$(wc -l < "$STUB/sa/dispatches.jsonl")" -eq 2 ] \
    || fail "expected 2 dispatches (initial + retry): $(cat "$STUB/sa/dispatches.jsonl")"
  retry_shards=$(sed -n '2p' "$STUB/sa/dispatches.jsonl" | jq -r '.inputs.lists | fromjson | length')
  [ "$retry_shards" = 1 ] \
    || fail "retry exceeded machines cap of 1 (got $retry_shards shards)"
}

# Bugs caught (E10): retryAt computed from end of attempt rather than pstart (attempt start time).
t_pushactionsretrytime() {
  pa_setup 2
  local sha line retry_at started exp_at
  sha=$(pa_land_test 'rt.test.sh')
  sa_cfg '.actions_enabled = false'
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0 PUSH_RETRY=600'
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '((.retryAt | fromdate) - (.started | fromdate)) == 600' <<<"$line" >/dev/null \
    || fail "retryAt did not equal started + 600: line=[$line]"
  # Verify an older attempt start (pstart) produces an earlier retryAt, not now + PUSH_RETRY.
  fx_in "c=c-pa n=7 sha='$sha' took=\$SECONDS owed='' pstart='2027-01-01T00:00:00Z' PUSH_RETRY=600; pa_wait_fail 'test reason'"
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  retry_at=$(jq -r '.retryAt // ""' <<<"$line")
  exp_at='2027-01-01T00:10:00Z'
  [ "$retry_at" = "$exp_at" ] \
    || fail "expected retryAt=$exp_at from pstart, got [$retry_at] (line=$line)"
}

# Bugs caught (E7, E8): real test-full.sh rejected by static gate; unfiltered test.full runs unselected files after
# filter; empty test.fileCommand not refused before dispatch.
t_pushactionsunfiltered() {
  pa_setup 2
  local sha prev line wf b64 step=$T/$CASE/step.sh d=$T/$CASE/wf list_b64
  prev=$(git -C "$R" rev-parse HEAD)
  pa_land_test 'u1.test.sh' >/dev/null
  sha=$(pa_land_test 'u2.test.sh')
  pa_on_dispatch 0 $'TESTRUN files=2\n== u1.test.sh\n-- ok u1.test.sh\n== u2.test.sh\n-- ok u2.test.sh\n' success
  # Missing test.fileCommand waits without pushing or dispatching.
  tune 'del(.test.fileCommand)'
  wf=$(loop suite-machine workflow show) || fail "workflow show failed"
  b64=$(printf '%s\n' "$wf" | base64 | tr -d '\n\r')
  sa_cfg '.files["main:.github/workflows/conveyor-suite.yml"].content = $c' --arg c "$b64"
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" != 0 ] && [ "$(git -C "$SA_ORIG" rev-parse refs/heads/main)" = "$prev" ] && ! pa_branch_exists && [ ! -s "$STUB/sa/dispatches.jsonl" ] \
    || fail "dispatched with empty test.fileCommand (rc=$RC): $(cat "$T/$CASE/run.out")"
  line=$(jq -c 'select(.step == "push" and .result == "fail")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.actionsWait == true and (.githubReason | contains("test.fileCommand"))' <<<"$line" >/dev/null \
    || fail "empty test.fileCommand wait record wrong: line=[$line]"
  # Real test-full.sh shape (list mode before filter) and unfiltered test.full both dispatch with file_mode: true.
  tune '.test.fileCommand = "true" | .test.full = "bash .conveyor/test-full.sh"'
  printf '#!/usr/bin/env bash\nif [ -n "${CONVEYOR_TEST_LIST:-}" ]; then exit 0; fi\nnode --test\n' > "$R/.conveyor/test-full.sh"
  git -C "$R" add -f .conveyor/test-full.sh && git -C "$R" commit -qm "real-shape test-full.sh"
  sha=$(git -C "$R" rev-parse HEAD)
  wf=$(loop suite-machine workflow show) || fail "workflow show failed"
  b64=$(printf '%s\n' "$wf" | base64 | tr -d '\n\r')
  sa_cfg '.files["main:.github/workflows/conveyor-suite.yml"].content = $c' --arg c "$b64"
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  jq -e '.inputs.file_mode == true and .inputs.mode == "parallel" and .inputs.at_once == "2"' "$STUB/sa/dispatches.jsonl" >/dev/null \
    || fail "push dispatch did not set file_mode/parallel/at_once=2 (rc=$RC): $(cat "$STUB/sa/dispatches.jsonl" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  # Run the real shard step from conveyor-suite.yml with FILE_MODE=true and prove only the listed file runs.
  awk '/^      - name: / { on = ($0 ~ /: Run suite shard$/); run = 0 } on && run { sub(/^          /, ""); print } on && /^        run: \|$/ { run = 1 }' \
    "$SRC/lib/conveyor-suite.yml" > "$step" && [ -s "$step" ] || fail "cannot extract shard step"
  mkdir -p "$d/run" "$d/repo"
  list_b64=$(printf 'u1.test.sh\n' | gzip -nc | base64 | tr -d '\n')
  (cd "$d/repo" && RUNNER_TEMP="$d/run" FILE_MODE=true MODE=serial AT_ONCE=1 LIST_B64="$list_b64" SHARD=0 \
    TEST_CMD='echo RAN_UNFILTERED_TEST_FULL >> "'"$d/ran"'"' \
    TEST_FILE_CMD='printf "%s\n" "${CONVEYOR_TEST_FILE:-UNSET_RAN_ALL}" >> "'"$d/ran"'"; :' bash -e "$step") >/dev/null 2>&1 || fail "file_mode shard step failed: $(cat "$d/run/conveyor-suite-out/wt.test" 2>/dev/null)"
  [ "$(cat "$d/ran")" = "u1.test.sh" ] || fail "file_mode ran wrong files or omitted CONVEYOR_TEST_FILE: [$(cat "$d/ran" 2>/dev/null)]"
  grep -qxF -- '-- ok u1.test.sh' "$d/run/conveyor-suite-out/wt.test" \
    || fail "file_mode missing ok line: $(cat "$d/run/conveyor-suite-out/wt.test")"
  # Parallel FILE_MODE must honor MODE=parallel AT_ONCE=2 (overlap p1+p2 via FIFO barrier, cap at 2 with p3) and order output.
  mkfifo "$d/bar" && printf '0\n' > "$d/cur" && printf '0\n' > "$d/max"
  cat > "$d/fc.sh" <<'EOF'
#!/usr/bin/env bash
d=$1; f=$2
upd() { flock "$d/lk" bash -c 'c=$(<"$1/cur"); m=$(<"$1/max"); c=$((c+$2)); [ "$c" -le "$m" ] || m=$c; printf "%s\n" "$c" > "$1/cur"; printf "%s\n" "$m" > "$1/max"' _ "$d" "$1"; }
upd 1
case $f in
  p1.test.sh) printf '1\n' > "$d/bar" ;;
  p2.test.sh) read -r _ < "$d/bar" ;;
esac
printf 'ran %s\n' "$f"
upd -1
EOF
  list_b64=$(printf 'p1.test.sh\np2.test.sh\np3.test.sh\n' | gzip -nc | base64 | tr -d '\n')
  mkdir -p "$d/run2" "$d/run3" "$d/run4" "$d/run5"
  (cd "$d/repo" && RUNNER_TEMP="$d/run2" FILE_MODE=true MODE=parallel AT_ONCE=2 LIST_B64="$list_b64" SHARD=0 \
    TEST_CMD=: TEST_FILE_CMD="bash '$d/fc.sh' '$d'" timeout "$(loadlimit 10)" bash -e "$step") >/dev/null 2>&1 \
    || fail "parallel file_mode shard step failed or deadlocked: $(cat "$d/run2/conveyor-suite-out/wt.test" 2>/dev/null)"
  [ "$(cat "$d/max")" = 2 ] || fail "parallel file_mode max concurrency was $(cat "$d/max"), expected 2"
  [ "$(grep '^-- ok ' "$d/run2/conveyor-suite-out/wt.test")" = $'-- ok p1.test.sh\n-- ok p2.test.sh\n-- ok p3.test.sh' ] \
    || fail "parallel file_mode output order wrong: $(cat "$d/run2/conveyor-suite-out/wt.test")"
  (cd "$d/repo" && RUNNER_TEMP="$d/run3" FILE_MODE=true MODE=parallel AT_ONCE=0 LIST_B64="$list_b64" SHARD=0 \
    TEST_CMD=: TEST_FILE_CMD=: bash -e "$step") >/dev/null 2>&1 && fail "invalid AT_ONCE=0 succeeded"
  [ "$(cat "$d/run3/conveyor-suite-out/wt.rc")" = 2 ] && grep -q 'invalid at_once' "$d/run3/conveyor-suite-out/wt.test" \
    || fail "invalid AT_ONCE=0 error wrong: $(cat "$d/run3/conveyor-suite-out/wt.test" 2>/dev/null)"
  # Explicitly empty AT_ONCE="" and MODE="" must be rejected rather than replaced by defaults.
  (cd "$d/repo" && RUNNER_TEMP="$d/run4" FILE_MODE=true MODE=parallel AT_ONCE='' LIST_B64="$list_b64" SHARD=0 \
    TEST_CMD=: TEST_FILE_CMD=: bash -e "$step") >/dev/null 2>&1 && fail "empty AT_ONCE succeeded"
  [ "$(cat "$d/run4/conveyor-suite-out/wt.rc")" = 2 ] && grep -q "invalid at_once value ''" "$d/run4/conveyor-suite-out/wt.test" \
    || fail "empty AT_ONCE error wrong: $(cat "$d/run4/conveyor-suite-out/wt.test" 2>/dev/null)"
  (cd "$d/repo" && RUNNER_TEMP="$d/run5" FILE_MODE=true MODE='' AT_ONCE=1 LIST_B64="$list_b64" SHARD=0 \
    TEST_CMD=: TEST_FILE_CMD=: bash -e "$step") >/dev/null 2>&1 && fail "empty MODE succeeded"
  [ "$(cat "$d/run5/conveyor-suite-out/wt.rc")" = 2 ] && grep -q "invalid mode value ''" "$d/run5/conveyor-suite-out/wt.test" \
    || fail "empty MODE error wrong: $(cat "$d/run5/conveyor-suite-out/wt.test" 2>/dev/null)"
}

# Bugs caught (E1, E9): credentialed HTTPS remote URL written world-readable (0644) or exposed in git fetch/push
# remote-http/https argv; username-only HTTPS URL clearing the operator's credential helper.
t_pushactionscredmode() {
  pa_setup 2
  local sha real_git orig mode py tr_out
  real_git=$(pa_real_git) || return 1; py=$(command -v python3); orig=$SA_ORIG
  chmod 755 "$ST"
  "$real_git" -C "$R" remote set-url origin "https://user:secret-tok@github.com/o/r.git"
  pushact_git_stub 'https://user:secret-tok@github.com/o/r.git' "$orig" \
    "if [ \"\${1:-}\" = fetch ] || [[ \" \$* \" == *\" fetch \"* ]]; then printf '%s\\n' \"\$*\" >> \"$STUB/fetch.log\"; fi; for a in \"\$@\"; do [[ \$a != *secret-tok* ]] || { echo \"LEAK_ARGV:\$a\" >&2; exit 1; }; done; for k in \$(compgen -e GIT_CONFIG_); do [[ \${!k} != *secret-tok* ]] || { echo \"LEAK_CFG:\$k\" >&2; exit 1; }; done"
  sha=$(pa_land_test 'cred.test.sh')
  pa_on_dispatch 0 $'TESTRUN files=1\n== cred.test.sh\n-- ok cred.test.sh\n' success
  printf '\n"%s" -c "import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])" "%s" > "%s/pushing.mode"\n' "$py" "$ST/pushing" "$STUB" >> "$STUB/sa/on_dispatch"
  local old_umask; old_umask=$(umask)
  umask 022
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  umask "$old_umask"
  [ "$RC" = 0 ] || fail "credentialed push failed or leaked token (rc=$RC): $(cat "$T/$CASE/run.out")"
  grep -qF 'conveyor-pa-' "$STUB/fetch.log" 2>/dev/null \
    || fail "fetch bypassed pa_target_env stand-in URL: $(cat "$STUB/fetch.log" 2>/dev/null)"
  mode=$(cat "$STUB/pushing.mode" 2>/dev/null || echo missing)
  [ "$mode" = "600" ] || fail "expected pushing record mode 600 while Actions ran with credentialed URL, got [$mode]"
  # Verify real git remote-http never receives credentials in argv (user:pass) and preserves operator helper (user@).
  tr_out=$("$py" - "$real_git" "$SRC/lib/pushactions.sh" <<'PY'
import base64, http.server, os, shlex, subprocess, sys, tempfile, threading
real_git, lib = sys.argv[1], sys.argv[2]
seen = []
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        seen.append((self.path, self.headers.get("Authorization")))
        if self.headers.get("Authorization") == "Basic " + base64.b64encode(b"user:secret-tok").decode():
            self.send_response(200); self.end_headers()
        else:
            self.send_response(401); self.send_header("WWW-Authenticate", 'Basic realm="t"'); self.end_headers()
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
port = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()
want = "Basic " + base64.b64encode(b"user:secret-tok").decode()
helper = '!f() { [ "$1" != get ] || printf "password=%s\\n" "$TEST_TOK"; }; f'
try:
    def run_case(url, extra_cfg="", cfg_file="/dev/null"):
        seen.clear()
        cmd = f'PUSH_ACTIONS_BRANCH=conveyor/push-test; eval "$(sed -n "/^pa_target_env()/,/^}}/p" "{lib}")"; {extra_cfg} pa_target_env pe "{url}" && export "${{pe[@]}}" && TEST_TOK=secret-tok GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="{cfg_file}" HOME=/tmp/nonexistent-pa-home GIT_TRACE=1 "{real_git}" ls-remote "$PA_PLACE"'
        return subprocess.run(["bash", "-c", cmd], capture_output=True, text=True)
    r = run_case(f"http://user:secret-tok@127.0.0.1:{port}/o/r.git", 'pe=(); PA_PLACE="";')
    assert r.returncode == 0 and "secret-tok" not in r.stderr and any(a == want for _, a in seen), (r.returncode, r.stderr, seen)
    for k in ("credential.helper", f"credential.http://user@127.0.0.1:{port}.helper"):
        hv = shlex.quote(f"GIT_CONFIG_VALUE_0={helper}")
        r2 = run_case(f"http://user@127.0.0.1:{port}/o/r.git", f'pe=("GIT_CONFIG_COUNT=1" "GIT_CONFIG_KEY_0={k}" {hv}); PA_PLACE="";')
        assert r2.returncode == 0 and f"http://user@127.0.0.1:{port}" not in r2.stderr and any(a == want for _, a in seen), (k, r2.returncode, r2.stderr, seen)
    with tempfile.TemporaryDirectory() as td:
        gcfg = os.path.join(td, "gitconfig")
        subprocess.run(["git", "config", "--file", gcfg, f"credential.http://user@127.0.0.1:{port}.helper", helper], check=True)
        r3 = run_case(f"http://user@127.0.0.1:{port}/o/r.git", 'pe=(); PA_PLACE="";', gcfg)
        assert r3.returncode == 0 and f"http://user@127.0.0.1:{port}" not in r3.stderr and any(a == want for _, a in seen), ("global", r3.returncode, r3.stderr, seen)
    print("OK")
finally:
    srv.shutdown()
PY
) || fail "real git remote-http credential check failed: $tr_out"
  [ "$tr_out" = OK ] || fail "unexpected credential check output: $tr_out"
}

# Bugs caught (F3, E3): changing origin URL or adding url.<new>.insteadOf while Actions runs leaves conveyor/push-test in the original repo.
t_pushactionsoriginchanged() {
  pa_setup 2
  local sha other=$T/$CASE/other.git real_git orig spid sstart out
  real_git=$(pa_real_git) || return 1; orig=$SA_ORIG
  git init --bare -q "$other"
  pushact_git_stub 'https://github.com/o/r.git' "$orig"
  sha=$(pa_land_test 'oc.test.sh')
  pa_on_dispatch 0 $'TESTRUN files=1\n== oc.test.sh\n-- ok oc.test.sh\n' success
  printf '\n"%s" -C "%s" remote set-url origin "%s"\n"%s" -C "%s" config "url.%s.insteadOf" "%s"\n' "$real_git" "$R" "$other" "$real_git" "$R" "$other" "$orig" >> "$STUB/sa/on_dispatch"
  pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0'
  [ "$RC" = 0 ] || fail "push failed when origin changed during Actions run (rc=$RC): $(cat "$T/$CASE/run.out")"
  ! pa_branch_exists || fail "conveyor/push-test remained in original repo after origin changed/insteadOf during Actions run"
  "$real_git" -C "$R" config --unset-all "url.$other.insteadOf"
  "$real_git" -C "$R" remote set-url origin https://github.com/o/r.git
  "$real_git" -C "$R" push --no-verify --force "$orig" "$sha:refs/heads/conveyor/push-test" >/dev/null 2>&1
  pa_branch_exists || fail "setup did not recreate conveyor/push-test"
  "$real_git" -C "$R" remote set-url origin "$other"
  "$real_git" -C "$R" config "url.$other.insteadOf" "$orig"
  sleep 60 & spid=$! # sleep: dummy live push process for push-stop to signal
  sstart=$(LC_ALL=C ps -p "$spid" -o lstart= | sed 's/^ *//')
  mkdir -p "$ST"
  jq -cn --argjson p "$spid" --arg st "$sstart" --arg s "$sha" --arg j "$spid.67890" \
    '{pid:$p, procStarted:$st, job:$j, sha:$s, card:"c-pa", issue:7, by:"loop", stage:"tests", closing:false,
      started:"2027-01-01T00:00:00Z", since:"2027-01-01T00:00:00Z",
      actions:true, actionsRun:4243, actionsSlug:"o/r", actionsBranch:"conveyor/push-test",
      actionsRemote:"https://github.com/o/r.git"}' > "$ST/pushing"
  out=$(loop push-stop --why "origin changed" 2>&1) || fail "push-stop failed after origin changed/insteadOf: $out"
  ! pa_branch_exists || fail "push-stop left conveyor/push-test in original repo after origin changed/insteadOf"
}

# Bugs caught (E4): push-stop arriving after GitHub accepts conveyor/push-test but before git push returns leaves the branch published.
t_pushactionsstopduringpush() {
  pa_setup 2
  local sha orig=$SA_ORIG real_git ready=$T/$CASE/push.ready bpid out
  real_git=$(pa_real_git) || return 1
  mkfifo "$ready"
  sha=$(pa_land_test 'sp.test.sh')
  # stub: pause git push right after updating the bare repo until push-stop terminates it
  pushact_git_stub 'https://github.com/o/r.git' "$orig" \
    "if [[ \" \$* \" == *\" push \"* ]] && [[ \" \$* \" == *\"conveyor/push-test\"* ]] && [[ \" \$* \" != *\" --delete \"* ]]; then
       \"$real_git\" push -q --no-verify --force \"$orig\" \"$sha:refs/heads/conveyor/push-test\" || exit 1
       printf 'ready\\n' > '$ready'
       cat < '$ready' >/dev/null
       exit 0
     fi"
  (pa_push 'c-pa' 7 "$sha" 'CONVEYOR_ACTIONS_POLL_SEC=0' >/dev/null 2>&1) & bpid=$!
  read -r _ < "$ready" || fail "git push stub never reached the barrier"
  pa_branch_exists || fail "setup did not publish conveyor/push-test before push-stop"
  out=$(loop push-stop --why "stopped mid push" 2>&1) || fail "push-stop failed during push: $out"
  wait "$bpid" 2>/dev/null || :
  rm -f "$ready"
  ! pa_branch_exists || fail "push-stop left conveyor/push-test published when stopping mid-push"
}

# Bugs caught (E11): pushtests() called without push() (as idleone() and relbranch() do) published conveyor/push-test
# with no $PUSHING stop record; pa_push_patch() silently returned 0 when $PUSHING was absent.
t_pushactionsidle() {
  pa_setup 2
  local sha base ready=$T/$CASE/idle.ready bpid out
  base=$(git -C "$R" rev-parse HEAD)
  sha=$(pa_land_test 'idle.test.sh')
  pa_on_dispatch 0 $'TESTRUN files=1\n== idle.test.sh\n-- ok idle.test.sh\n' success
  # Missing $PUSHING must refuse pa_push_patch() instead of succeeding silently.
  rm -f "$ST/pushing"
  fx_in "pa_push_patch '.actions = true'"
  [ "$RC" != 0 ] || fail "pa_push_patch succeeded without a matching \$PUSHING record"
  # Unreadable/missing-procStarted record must be refused without overwriting.
  printf '{"pid":99999,"job":"99999.1"}\n' > "$ST/pushing"
  fx_in "printf 'https://github.com/o/r.git' > '$T/$CASE/rm'; CONVEYOR_PUSH_JOB=\"\$BASHPID.9\" pa_ensure_pushing 1 o/r conveyor/push-test '$T/$CASE/rm'"
  [ "$RC" != 0 ] && [ "$(jq -r .pid "$ST/pushing")" = 99999 ] || fail "pa_ensure_pushing overwrote record missing procStarted"
  rm -f "$ST/pushing"
  # Normal pushtests() call outside push() creates $PUSHING while running and removes it when done.
  fx_in "PUSHTESTED='$ST/prtested' CONVEYOR_ACTIONS_POLL_SEC=0 pushtests c-pa 7 '$sha' '$base'"
  [ "$RC" = 0 ] || fail "idle-style pushtests failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$ST/pushing" ] || fail "idle-style pushtests left \$PUSHING behind after completion"
  # Stale $PUSHING with the same PID as the idle worker (PID reuse) must not be reused: pa_push_patch refuses it,
  # and pushtests() replaces it with the live worker's procStarted and job so push-stop succeeds.
  mkfifo "$ready"
  cat >> "$STUB/sa/on_dispatch" <<EOF
printf 'ready\n' > '$ready'
cat < '$ready' >/dev/null
EOF
  (fx_in "jq -cn --argjson p \"\$BASHPID\" --arg j \"\$BASHPID.1\" --arg s '$sha' '{pid:\$p, procStarted:\"Mon Jan  1 00:00:00 1999\", job:\$j, sha:\$s, card:\"old\", issue:1, by:\"loop\", stage:\"tests\", closing:false}' > '$ST/pushing'; CONVEYOR_PUSH_JOB=\"\$BASHPID.1\" pa_push_patch '.actions = true' && exit 99; PUSHTESTED='$ST/prtested2' CONVEYOR_ACTIONS_POLL_SEC=0 pushtests c-pa 7 '$sha' '$base'" >/dev/null 2>&1) & bpid=$!
  read -r _ < "$ready" || fail "on_dispatch never reached barrier"
  jq -e '(.pid | type == "number") and (.procStarted | length > 0) and (.procStarted != "Mon Jan  1 00:00:00 1999") and (.job | test("^[1-9][0-9]*\\.[0-9]+$")) and (.job != ((.pid | tostring) + ".1")) and .actionsBranch == "conveyor/push-test" and (.actionsRemote | length > 0)' "$ST/pushing" >/dev/null \
    || fail "idle-style pushtests reused stale same-PID record or wrote invalid stop record: $(cat "$ST/pushing" 2>/dev/null)"
  out=$(loop push-stop --why "stopped idle actions" 2>&1) || fail "push-stop failed on idle-style Actions run: $out"
  wait "$bpid" 2>/dev/null || :
  rm -f "$ready"
  ! pa_branch_exists || fail "push-stop left conveyor/push-test behind for idle-style Actions run"
}

# Bugs caught (E12): pa_git() dropped remote.<remote>.proxy for fetch, push and push --delete because it used a bare stand-in URL.
t_pushactionsproxy() {
  pa_setup 2
  local real_git py out
  real_git=$(pa_real_git) || return 1; py=$(command -v python3)
  out=$("$py" - "$real_git" "$SRC/lib/push.sh" "$SRC/lib/pushactions.sh" <<'PY'
import http.server, subprocess, sys, tempfile, threading
real_git, push_lib, pa_lib = sys.argv[1], sys.argv[2], sys.argv[3]
seen = []
class Proxy(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        seen.append(("GET", self.path))
        self.send_response(200); self.end_headers()
    def do_POST(self):
        seen.append(("POST", self.path))
        self.send_response(200); self.end_headers()
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), Proxy)
port = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()
try:
    with tempfile.TemporaryDirectory() as td:
        subprocess.run([real_git, "init", "-q", td], check=True)
        subprocess.run([real_git, "-C", td, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "--allow-empty", "-qm", "init"], check=True)
        subprocess.run([real_git, "-C", td, "config", "remote.origin.proxy", f"http://127.0.0.1:{port}"], check=True)
        for op in ("fetch -q @PA_PLACE@ HEAD", "push --no-verify --force @PA_PLACE@ HEAD:refs/heads/conveyor/push-test", "push --no-verify --delete @PA_PLACE@ conveyor/push-test"):
            seen.clear()
            cmd = (
                f'REMOTE=origin; PUSH_ACTIONS_BRANCH=conveyor/push-test; '
                f'pushenv() {{ local -n _e=$1; _e=(); }}; '
                f'eval "$(sed -n "/^remotecfg()/,/^}}/p" "{push_lib}")"; '
                f'eval "$(sed -n "/^pa_target_env()/,/^}}/p" "{pa_lib}")"; '
                f'eval "$(sed -n "/^pa_git()/,/^}}/p" "{pa_lib}")"; '
                f'GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 '
                f'pa_git "{td}" "http://127.0.0.1:1/o/r.git" "" {op}'
            )
            subprocess.run(["bash", "-c", cmd], capture_output=True, text=True)
            assert any("/o/r.git" in p for _, p in seen), (op, seen)
    print("OK")
finally:
    srv.shutdown()
PY
) || fail "remote.origin.proxy check failed: $out"
  [ "$out" = OK ] || fail "unexpected proxy check output: $out"
}
