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

# Override sa_setup's git stub so push/fetch/ls-remote all redirect to the fixture's bare repo.
pa_setup() {
  local machines=${1:-2} real_git orig
  real_git=$(command -v git)
  sa_setup
  orig=$SA_ORIG
  # stub: redirect git fetch/ls-remote/push of the fake GitHub origin URL to the fixture bare repo
  cat > "$STUB/git" <<EOF
#!/usr/bin/env bash
cmd=''
for a in "\$@"; do
  case \$a in
    fetch|ls-remote|push) cmd=\$a; break ;;
  esac
done
if [ -n "\$cmd" ]; then
  args=()
  for a in "\$@"; do
    if [ "\$a" = origin ] || [ "\$a" = https://github.com/o/r.git ]; then
      args+=("$orig")
    else
      args+=("\$a")
    fi
  done
  exec "$real_git" "\${args[@]}"
fi
exec "$real_git" "\$@"
EOF
  chmod +x "$STUB/git"
  # Set push.check and test commands so pushtests() selects changed test files.
  tune '.test.command = "true" | .test.fileCommand = "true" | .push.check = true | .test.full = "bash .conveyor/test-full.sh"'
  sa_ready_actions "$machines"
  loop control push-tests-on actions >/dev/null || fail "could not set push-tests-on actions"
}

pa_land_test() { # <test file> [content]
  local f=$1 body=${2:-'echo ok'} sha
  mkdir -p "$R/$(dirname "$f")"
  printf '#!/usr/bin/env bash\n%s\n' "$body" > "$R/$f"
  chmod +x "$R/$f"
  git -C "$R" add "$f"
  git -C "$R" commit -qm "add $f"
  sha=$(git -C "$R" rev-parse HEAD)
  printf '{"card":"c-pa-%s","issue":7,"step":"landed","time":"2027-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"%s","reason":"","product":false}\n' "${sha:0:8}" "$sha" >> "$ST/cards.jsonl"
  printf '%s\n' "$sha"
}

pa_push() { # <card> <issue> <sha> [env prefix]
  fx_in "${4:-} push '$1' '$2' '$3'"
}

pa_branch_exists() {
  git -C "$SA_ORIG" show-ref --verify --quiet refs/heads/conveyor/push-test
}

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

pa_on_dispatch() { # <rc> <wt_test> <conclusion>
  local rc=$1 wtest=$2 conc=$3
  cat > "$STUB/sa/on_dispatch" <<EOF
#!/usr/bin/env bash
set -euo pipefail
SA="$STUB/sa"
CFG="\$SA/config.json"
input=\$1
run_id=\$(jq -r '.inputs.run_id' <<<"\$input")
commit=\$(jq -r '.inputs.commit' <<<"\$input")
bsha=\$(git -C "$SA_ORIG" rev-parse --verify refs/heads/conveyor/push-test 2>/dev/null || echo "")
if [ "\$bsha" != "\$commit" ]; then
  echo "MISSING_OR_WRONG_BRANCH expected=\$commit got=\$bsha" >> "\$SA/branch_err.log"
  exit 1
fi
printf '%s\n' "\$bsha" >> "\$SA/branch_ok.log"
n=\$(jq -r '.inputs.lists | fromjson | length' <<<"\$input")
rid=\$(jq -r '.next_run_id // 101' "\$CFG")
. "\$SA/make_zip.sh"
jobs='[]' arts='[]'
for ((i = 0; i < n; i++)); do
  b64=\$(jq -r --argjson i "\$i" '.inputs.lists | fromjson | .[\$i]' <<<"\$input")
  printf '%s' "\$b64" | base64 -d | gzip -dc >> "\$SA/dispatched_files.log"
  aid=\$((rid * 10 + i))
  sa_make_zip "\$SA/artifacts/\$aid.zip" "$rc" $(printf '%q' "$wtest") 'log'
  jobs=\$(jq -c --argjson i "\$i" '. + [{name: ("suite-" + (\$i | tostring)), status: "completed", conclusion: "$conc"}]' <<<"\$jobs")
  arts=\$(jq -c --argjson id "\$aid" --arg nm "conveyor-suite-\${run_id}-\$i" '. + [{id: \$id, name: \$nm}]' <<<"\$arts")
done
url="https://github.com/o/r/actions/runs/\$rid"
jq -c --argjson rid "\$rid" --arg nm "conveyor-suite \$run_id" --arg url "\$url" --argjson jobs "\$jobs" --argjson arts "\$arts" '
  .next_run_id = (\$rid + 1)
  | .runs += [{id: \$rid, name: \$nm, display_title: \$nm, status: "completed", conclusion: "$conc", html_url: \$url}]
  | .run_details[(\$rid | tostring)] = {id: \$rid, status: "completed", conclusion: "$conc", html_url: \$url}
  | .jobs[(\$rid | tostring)] = \$jobs
  | .artifacts[(\$rid | tostring)] = \$arts' "\$CFG" > "\$CFG.new" && mv "\$CFG.new" "\$CFG"
EOF
  chmod +x "$STUB/sa/on_dispatch"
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
      actions:true, actionsRun:4242, actionsSlug:"o/r", actionsBranch:"conveyor/push-test"}' > "$ST/pushing"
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
      actions:true, actionsRunId:"rel-pending-99", actionsSlug:"o/r", actionsBranch:"conveyor/push-test"}' > "$ST/pushing"
  out=$(CONVEYOR_ACTIONS_CANCEL_POLL_SEC=0 loop push-stop --why "owner cancelled" 2>&1) || fail "push-stop failed: $out"
  grep -qxF '7777' "$STUB/sa/cancels.log" \
    || fail "push-stop did not cancel queued GitHub run 7777 by runId: $(cat "$STUB/sa/cancels.log" 2>/dev/null)"
}

# Bugs caught (E7): failed deletion of conveyor/push-test returns success and lets push update origin/main.
t_pushactionsdeletefail() {
  pa_setup 2
  local sha prev real_git orig line
  real_git=$(command -v git)
  orig=$SA_ORIG
  prev=$(git -C "$R" rev-parse HEAD)
  sha=$(pa_land_test 'df.test.sh')
  # stub: fail only --delete of conveyor/push-test while forwarding other git commands
  cat > "$STUB/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "--delete" ]; then
    echo "remote: error: protected branch conveyor/push-test" >&2
    exit 1
  fi
done
cmd=''
for a in "\$@"; do
  case \$a in
    fetch|ls-remote|push) cmd=\$a; break ;;
  esac
done
if [ -n "\$cmd" ]; then
  args=()
  for a in "\$@"; do
    if [ "\$a" = origin ] || [ "\$a" = https://github.com/o/r.git ]; then
      args+=("$orig")
    else
      args+=("\$a")
    fi
  done
  exec "$real_git" "\${args[@]}"
fi
exec "$real_git" "\$@"
EOF
  chmod +x "$STUB/git"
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
