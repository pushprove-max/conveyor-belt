#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|status|retry` (issue #3960), part 2: credentials (E2/E3), push lock (E5),
# dead worker reconciliation and cleanup (E6/E14), URL with a non-GitHub pack (E12), retry start lock (E13),
# Linear URL forge check (E18), pack authRef without answers.tracker (E19), folder retry machine check (E20),
# and systemd-run ack file cleanup (E21).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/linear.sh"

# Only the worker shows whether the service can see an old queue and releases when host.json first names the folder.
t_projectaddoldqueue() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST ans id ctl snapshot
  pa_fresh_sample "$CASE"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  jq 'del(.preset)' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans" || fail "remove preset"
  ctl=$S/conveyor/state/control.json
  mkdir -p "${ctl%/*}"
  # Earlier setup excludes its state folder from the wizard's clean-tree check.
  echo /conveyor/state/ >> "$S/.git/info/exclude" || fail "exclude setup state"
  printf '[{"number":3,"state":"open"},{"number":8,"state":"open"}]\n' > "$G/issues"
  jq 'del(.defaults) | .start = "queue" | .cap = 2 | .startSeen = [3,8]
    | .released = {"3":"2026-12-01T00:00:00Z","8":"2026-12-01T00:00:00Z"}' \
    "$SRC/lib/control-defaults.json" > "$ctl" || fail "seed old releases"
  snapshot=$T/$CASE/before-host
  cat > "$PA_BIN/mv" <<EOF
#!/usr/bin/env bash
if [[ \${!#} == ${PA_HOST@Q} && ! -e ${snapshot@Q} ]]; then
  cat ${ctl@Q} > ${snapshot@Q} || exit 1
fi
exec $(type -P mv) "\$@"
EOF
  chmod +x "$PA_BIN/mv"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans") || fail "add old folder"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and any(.steps[]; .name == "doctor" and .heldCount == 2)' <<<"$PA_ST" >/dev/null \
    || fail "missing held issues on finish page: $PA_ST"
  jq -e --arg m "$S" 'any(.records[]; .main == $m)' "$PA_HOST" >/dev/null || fail "folder not registered"
  jq -se 'length == 2 and all(.[]; .start == "held" and .held == [3,8] and .released == {} and .startSeen == []
    and .startHeld == [{"from":8,"to":null}] and .cap == 2)' "$snapshot" "$ctl" >/dev/null \
    || fail "wrong holds before host registration or after setup: $(cat "$snapshot" "$ctl")"
}

# A different record name must not let a second wizard job reset a live project's releases.
t_projectaddlivefolder() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST ans id
  pa_fresh_sample "$CASE"
  mkdir -p "${PA_HOST%/*}"
  jq -n --arg m "$S" '{records:[{repo:"other-name",main:$m}]}' > "$PA_HOST"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans") || fail "start duplicate add"
  pa_wait_terminal "$id"
  jq -e 'any(.steps[]; .name == "check" and .state == "failed" and (.reason | contains("this project is on the Board already")))
    and any(.steps[]; .name == "setup" and .state == "waiting")' <<<"$PA_ST" >/dev/null || fail "live folder accepted: $PA_ST"
}

# Plain setup must not reset a live project's queue or erase releases.
t_setupkeeplivequeue() {
  local ctl before out
  doctordone
  ctl=$S/conveyor/state/control.json
  before=$(jq -c '.start = "queue" | .startHeld = [] | .held = [] | .released = {"3":"2026-12-01T00:00:00Z"}' "$ctl") || fail "read control"
  printf '%s\n' "$before" > "$ctl"
  out=$(cd "$S" && bash "$X" setup --fast-lane no --research-lane no --spine no --survey no --pin 2>&1) || fail "repeat setup: $out"
  [ "$(cat "$ctl")" = "$before" ] || fail "plain setup changed live control: $(cat "$ctl")"
}

# Set up the sample repo with a local Azure DevOps stand-in server for credential cases.
pa2_azdo_setup() { # <base> <tok>
  pa_fresh_sample "$1" "https://dev.azure.com/acme/myproj/_git/app"
  pa_write_azdo_server "$T/$CASE/az.py"
  pa_start_azdo "$T/$CASE/az.py" "$2"
}

# Validate <target> with <answers>, initialize <job_id>, and run check then credential.
pa2_run_auth_steps() { # <target> <answers> <job_id> <fail_label>
  pa_validate_add "$1" --answers "$2"
  pa_init_job "$PA_SPEC" "$3"
  pa_run_step check
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "check") | .state == "done"' <<<"$PA_ST" >/dev/null \
    || fail "$4 check (rc=$PA_STEP_RC): $PA_ST"
  pa_run_step credential
}

# Bug caught: E2 unset envVar passed check or new env authRef failed check before credential saved it.
t_projectaddcredenv() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PA_SRV_PID='' PA_SRV_PORT='' base=$CASE
  local tok='pa_env_tok_123456' ans had_tok=0 old_tok=''
  [ -z "${PA_E2_TOK+x}" ] || { had_tok=1; old_tok=$PA_E2_TOK; }
  trap 'if [ "$had_tok" = 1 ]; then export PA_E2_TOK=$old_tok; else unset PA_E2_TOK; fi; pa_stop_pid "${PA_SRV_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa2_azdo_setup "$base" "$tok"
  ans=$T/$CASE/answers.json

  # E2 env: unset envVar fails check naming it; set envVar passes without being saved yet.
  jq -n --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"azure-devops",host:$h,org:"acme",project:"myproj"},
    authRef: {ref:"ado-env",type:"azure-devops",method:"env",host:$h,org:"acme",envVar:"PA_E2_TOK"}
  }' > "$ans"
  pa_validate_add "$S" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-e2-unset
  unset PA_E2_TOK
  pa_run_step check
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("PA_E2_TOK")))' <<<"$PA_ST" >/dev/null \
    || fail "E2: unset env var did not fail check (rc=$PA_STEP_RC): $PA_ST"
  PA_E2_TOK="$tok" pa2_run_auth_steps "$S" "$ans" pa-e2-set "E2: new env authRef failed"
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "credential") | .state == "done"' <<<"$PA_ST" >/dev/null \
    || fail "E2: new env authRef failed (rc=$PA_STEP_RC): $PA_ST"
  pa_assert_no_token_leak "$tok"
}

# Bug caught: E2 cli authRef failed check on a custom ADO host or let a mismatched host through.
t_projectaddcredcli() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PA_SRV_PID='' PA_SRV_PORT='' base=$CASE
  local tok='pa_env_tok_123456' ans
  trap 'pa_stop_pid "${PA_SRV_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa2_azdo_setup "$base" "$tok"
  ans=$T/$CASE/answers.json

  # E2 cli: new cli authRef on a non-dev.azure.com host keeps its host binding and uses az CLI (not AZDO_PAT).
  # stub: stand-in az CLI returns a bearer token for custom ADO host reach checks.
  cat > "$PA_BIN/az" <<EOF
#!/usr/bin/env bash
case "\$*" in "account get-access-token"*) printf '{"accessToken":"%s"}\n' ${tok@Q}; exit 0 ;; esac
exit 1
EOF
  chmod +x "$PA_BIN/az" || fail "could not chmod az stub"
  jq -n --arg td "$T/$CASE/e2-cli" --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    targetDir: $td,
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"azure-devops",host:$h,org:"acme",project:"myproj"},
    authRef: {ref:"ado-cli",type:"azure-devops",method:"cli",host:$h,org:"acme"}
  }' > "$ans"
  AZDO_PAT="wrong-pat" pa2_run_auth_steps "$PA_URL" "$ans" pa-e2-cli "E2 cli: custom-host cli authRef failed"
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "credential") | .state == "done"' <<<"$PA_ST" >/dev/null \
    || fail "E2 cli: custom-host cli authRef failed (rc=$PA_STEP_RC): $PA_ST"
  jq -n --arg td "$T/$CASE/e2-cli-bad" --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    targetDir: $td,
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"azure-devops",host:$h,org:"acme",project:"myproj"},
    authRef: {ref:"ado-cli-bad",type:"azure-devops",method:"cli",host:"http://127.0.0.1:1",org:"acme"}
  }' > "$ans"
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-e2-cli-bad
  pa_run_step check
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("scoped to")))' <<<"$PA_ST" >/dev/null \
    || fail "E2 cli: mismatched host was not refused in check (rc=$PA_STEP_RC): $PA_ST"
}

# Bug caught: E3 already-saved token authRef demanded --token-stdin again on project add.
t_projectaddcredsaved() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PA_SRV_PID='' PA_SRV_PORT='' base=$CASE
  local tok='pa_env_tok_123456' ans
  trap 'pa_stop_pid "${PA_SRV_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa2_azdo_setup "$base" "$tok"
  ans=$T/$CASE/answers.json

  printf '%s\n' "$tok" | PATH="$PA_BIN:$PATH" bash "$X" tracker auth set ado-saved --type azure-devops --method token --host "http://127.0.0.1:$PA_SRV_PORT" --org acme --token-stdin >/dev/null \
    || fail "E3: could not pre-save token authRef"
  jq -n --arg td "$T/$CASE/e3-app" --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    targetDir: $td,
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"azure-devops",host:$h,org:"acme",project:"myproj"},
    authRef: {ref:"ado-saved",type:"azure-devops",method:"token",host:$h,org:"acme"}
  }' > "$ans"
  pa2_run_auth_steps "$PA_URL" "$ans" pa-e3-saved "E3: saved token ref failed"
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "credential") | .state == "done" and (.lastLine | test("using saved credential"))' <<<"$PA_ST" >/dev/null \
    || fail "E3: saved token ref did not succeed without --token-stdin (rc=$PA_STEP_RC): $PA_ST"
}

# Bug caught: E3 saved token authRef demanded --token-stdin on project retry after check failed.
t_projectaddcredretry() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST PA_SRV_PID='' PA_SRV_PORT='' base=$CASE
  local tok='pa_env_tok_123456' ans id rc
  trap 'pa_stop_pid "${PA_SRV_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa2_azdo_setup "$base" "$tok"
  ans=$T/$CASE/answers.json

  printf '%s\n' "$tok" | PATH="$PA_BIN:$PATH" bash "$X" tracker auth set ado-saved --type azure-devops --method token --host "http://127.0.0.1:$PA_SRV_PORT" --org acme --token-stdin >/dev/null \
    || fail "E3 retry: could not pre-save token authRef"
  jq -n --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    name: "ado-retry-saved",
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"azure-devops",host:$h,org:"acme",project:"myproj"},
    authRef: {ref:"ado-saved",type:"azure-devops",method:"token",host:$h,org:"acme"}
  }' > "$ans"
  printf 'dirty\n' >> "$S/CLAUDE.md"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E3 retry: job did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed") and (.steps[] | select(.name == "credential") | .state == "waiting")' <<<"$PA_ST" >/dev/null \
    || fail "E3 retry: expected check failure with credential waiting: $PA_ST"
  git -C "$S" checkout -- CLAUDE.md
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "E3 retry: saved token ref was rejected without --token-stdin"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and (.steps[] | select(.name == "credential") | .state == "done" and (.lastLine | test("using saved credential")))' <<<"$PA_ST" >/dev/null \
    || fail "E3 retry: job did not finish using saved credential: $PA_ST"
}

# A job must stay at commit while pre-push runs and release PA_LOCK when the job ends.
t_projectaddpushlock() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST base=$CASE ans id rc p_enter p_rel=''
  trap '[ -z "${p_rel:-}" ] || [ ! -p "$p_rel" ] || (printf "go\n" > "$p_rel" 2>/dev/null &); chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base" "file://$T/$base/origin.git"
  ans=$T/$CASE/answers.json
  git -C "$T/$CASE/origin.git" config receive.denyCurrentBranch ignore || true
  p_enter=$T/$CASE/push.enter; p_rel=$T/$CASE/push.rel
  mkfifo "$p_enter" "$p_rel" || fail "E5: could not create push fifos"
  cat > "$S/.git/hooks/pre-push" <<HOOK
#!/usr/bin/env bash
printf 'entered\n' > ${p_enter@Q}
IFS= read -r _ < ${p_rel@Q} || :
exit 0
HOOK
  chmod +x "$S/.git/hooks/pre-push"
  local sha
  sha=$(git -C "$S" rev-parse HEAD) || fail "E5: could not read the commit to approve"
  jq -n --arg sha "$sha" '{setupArgs:["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker:{type:"local",storage:"state",forge:"none"}, preset:"factory-default", reviewed:{commit:$sha, commands:true}}' > "$ans" || fail "E5: could not write answers"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || { rm -f "$p_enter" "$p_rel"; p_rel=''; fail "E5: job did not start: rc=$rc id=$id"; }
  # The worker runs setup and applies the preset before it reaches the hook.
  [ "$(timeout "$WAIT_CEILING" cat "$p_enter" 2>/dev/null || :)" = entered ] || { rm -f "$p_enter" "$p_rel"; p_rel=''; fail "E5: pre-push hook did not run"; }
  PATH="$PA_BIN:$PATH" bash "$X" project status "$id" --json | jq -e 'any(.steps[]; .name == "commit" and .state == "running")' >/dev/null \
    || fail "job left commit before pre-push finished"
  printf 'go\n' > "$p_rel"; rm -f "$p_enter" "$p_rel"; p_rel=''
  pa_wait_terminal "$id"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null || fail "E5: job did not finish: $PA_ST"
  ( flock -n 9 ) 9>>"$PA_MACH/project-add.lock" || fail "E5: PA_LOCK held after job finished"
}

# Bug caught: E6 killed worker stayed running in project status; E14 orphaned setup/gh must stop before the case ends.
t_projectadddeadworker() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST base=$CASE ans id rc enter release pid_file wpid='' gh_pid='' gh_pgid='' my_pgid=''
  trap 'if [[ ${wpid:-} =~ ^[0-9]+$ ]] && [ "$wpid" -gt 1 ]; then kill -KILL -- "-$wpid" 2>/dev/null || :; fi; if [[ ${gh_pgid:-} =~ ^[0-9]+$ ]] && [ "$gh_pgid" -gt 1 ] && [ "$gh_pgid" != "${my_pgid:-}" ]; then kill -KILL -- "-$gh_pgid" 2>/dev/null || :; fi; pa_stop_pid "${gh_pid:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  my_pgid=$(ps -o pgid= -p "$$" 2>/dev/null | tr -d ' ' || :)
  pa_fresh_sample "$base"
  ans=$T/$CASE/answers.json
  enter=$T/$CASE/dead.enter; release=$T/$CASE/dead.rel; pid_file=$T/$CASE/gh.pid
  mkfifo "$enter" "$release" || fail "E6: could not create fifos"
  pa_answers_github "$ans"
  # A later lint write left the retry comparing against the initial pack.
  jq '.setupArgs += ["--lint", "true {files}", "--lint-files", "*.sh"]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans" || fail "lint answers"
  id=$(PA_BARRIER_ENTER="$enter" PA_BARRIER_RELEASE="$release" PA_BARRIER_PID="$pid_file" PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || { rm -f "$enter" "$release"; fail "E6: job did not start: rc=$rc id=$id"; }
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = entered ] || { rm -f "$enter" "$release"; fail "E6: barrier did not fire"; }
  gh_pid=$(cat "$pid_file" 2>/dev/null || :)
  [ -z "$gh_pid" ] || gh_pgid=$(ps -o pgid= -p "$gh_pid" 2>/dev/null | tr -d ' ' || :)
  wpid=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$id" --json | jq -r '.workerPid')
  [[ $wpid =~ ^[0-9]+$ ]] && [ "$wpid" -gt 1 ] || fail "E6: missing workerPid"
  # Only killing the worker here prevents the parent from saving setup's generated command.
  jq -e '.test.command == "t" and any(.lint.commands[]; .run == "true {files}")' "$S/.conveyor/project.json" >/dev/null || fail "setup stopped before writing the pack"
  kill -9 "$wpid" 2>/dev/null || :
  WAIT_CEILING=10 wait_until '! kill -0 "$wpid" 2>/dev/null' || fail "E6: worker still alive"
  PA_ST=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$id" --json)
  jq -e '.state == "failed" and (.steps[] | select(.name == "setup") | .state == "failed" and (.reason | test("worker stopped")))' <<<"$PA_ST" >/dev/null \
    || fail "E6: dead worker stayed running in status: $PA_ST"
  # Stop the orphaned worker group and timeout's separate gh group without letting setup continue writing.
  kill -KILL -- "-$wpid" 2>/dev/null || :
  if [[ $gh_pgid =~ ^[0-9]+$ ]] && [ "$gh_pgid" -gt 1 ] && [ "$gh_pgid" != "$my_pgid" ]; then
    kill -KILL -- "-$gh_pgid" 2>/dev/null || :
  fi
  [ -z "$gh_pid" ] || kill -KILL "$gh_pid" 2>/dev/null || :
  [ -z "$gh_pid" ] || WAIT_CEILING=10 wait_until '! kill -0 "$gh_pid" 2>/dev/null' || fail "E14: orphaned gh barrier child still alive"
  rm -f "$enter" "$release" "$pid_file"
  wpid='' gh_pid='' gh_pgid=''
  # Retry must recognize setup's own pack even when the user supplied no reviewed commit.
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "interrupted setup retry did not start"
  pa_wait_terminal "$id"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null && git -C "$S" show HEAD:.conveyor/project.json | jq -e '.test.command == "t"' >/dev/null \
    || fail "retry after worker stopped did not commit the generated pack: $PA_ST"
}

# Bug caught: E12 default GitHub check before clone refused a URL whose committed pack uses a non-GitHub tracker.
t_projectaddurlpack() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST dst ans id rc
  pa_fresh_sample "$CASE" "https://gitlab.com/acme/app.git"
  mkdir -p "$S/.conveyor"
  jq -n '{
    owner: {name: "Dana"},
    productPaths: ["src/"],
    test: {command: "t", full: "t", slowIssues: false},
    defaultBranch: "trunk",
    labels: {built: "awaiting-deploy", followup: "conveyor-followup", type: "bug", priorities: ["P0","P1","P2"], areaPrefix: "area:", nonProductAreas: []},
    linkFromMain: [], push: {env: {}}, remote: "origin", models: {},
    privacy: {mode: "public"}, auto: {standing: []},
    tracker: {type: "local", storage: "state", forge: "none"}
  }' > "$S/.conveyor/project.json"
  git -C "$S" add .conveyor/project.json && git -C "$S" commit -q -m "add local pack"
  git -C "$S" push -q "$T/$CASE/origin.git" trunk || fail "could not push pack to origin.git"
  dst=$T/$CASE/gitlab-local
  ans=$T/$CASE/answers.json
  jq -n --arg td "$dst" '{
    targetDir: $td,
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"]
  }' > "$ans"
  id=$(PA_FAIL_AUTH=1 PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E12: job did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and all(.steps[]; .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "E12: URL with non-GitHub pack failed: $PA_ST log=$(cat "$PA_JOBS/$id.log" 2>/dev/null || :)"
}

# Bug caught: E13 project status marked a job failed and cleared PA_ACTIVE while PA_START_LOCK was held during start/retry.
t_projectaddretrylock() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST base=$CASE ans id rc enter release hpid='' st
  trap 'pa_stop_pid "${hpid:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  id=$(PA_FAIL_AUTH=1 PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E13: job did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  enter=$T/$CASE/lock.enter; release=$T/$CASE/lock.rel
  mkfifo "$enter" "$release" || fail "E13: could not create lock fifos"
  # Simulate retry holding PA_START_LOCK after setting state=running before the worker acquires PA_LOCK.
  (
    exec 9>>"$PA_MACH/project-add.start.lock"
    flock 9
    printf 'locked\n' > "$enter"
    IFS= read -r _ < "$release" || :
  ) &
  hpid=$!
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = locked ] || fail "E13: lock holder did not start"
  jq -c '.state = "running" | .workerPid = 999999 | .workerStarted = "Mon Jan  1 00:00:00 1990" | .completedAt = null' "$PA_JOBS/$id.state.json" > "$PA_JOBS/$id.state.json.new" \
    && mv "$PA_JOBS/$id.state.json.new" "$PA_JOBS/$id.state.json"
  printf '%s\n' "$id" > "$PA_MACH/project-add.active"
  st=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$id" --json)
  jq -e '.state == "running"' <<<"$st" >/dev/null || fail "E13: status marked job failed while PA_START_LOCK was held: $st"
  [ "$(cat "$PA_MACH/project-add.active" 2>/dev/null || :)" = "$id" ] || fail "E13: status removed PA_ACTIVE while PA_START_LOCK was held"
  printf 'go\n' > "$release"
  wait "$hpid" 2>/dev/null || :; hpid=''
  rm -f "$enter" "$release"
  st=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$id" --json)
  jq -e '.state == "failed" and (.steps[] | select(.state == "failed") | .reason | test("worker stopped"))' <<<"$st" >/dev/null \
    || fail "E13: status did not reconcile dead job after PA_START_LOCK was released: $st"
  [ ! -e "$PA_MACH/project-add.active" ] || fail "E13: PA_ACTIVE not cleared after reconciling dead job"
}

# Bug caught: E18 URL with Linear tracker (default forge=auto) failed check outside a git checkout.
t_projectaddlinearurl() {
  # shellcheck disable=SC2034 # LIN_PORT, LIN_PORT_FILE, LIN_LOG are set by lin_mock_start
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST base=$CASE LIN_PID='' LIN_PORT='' LIN_URL='' LIN_PORT_FILE='' LIN_LOG=''
  local tok='lin_api_secret_e18' dst ans id rc
  trap 'pa_stop_pid "${LIN_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base" "https://github.com/acme/app.git"
  LIN_EXPECT_AUTH="$tok" lin_mock_start "$T/$CASE/lin" "$T/$CASE/lin.log"
  dst=$T/$CASE/lin-app
  ans=$T/$CASE/answers.json
  jq -n --arg td "$dst" --arg h "$LIN_URL" '{
    targetDir: $td,
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"linear",host:$h,team:"ENG"},
    authRef: {ref:"lin-e18",type:"linear",method:"token",host:$h}
  }' > "$ans"
  id=$(printf '%s\n' "$tok" | PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans" --token-stdin); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "E18: job did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and all(.steps[]; .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "E18: Linear URL with default forge=auto failed: $PA_ST log=$(cat "$PA_JOBS/$id.log" 2>/dev/null || :)"
  pa_assert_no_token_leak "$tok"
}

# Bug caught: E19 folder whose committed pack names an authRef failed check with a new env authRef and no answers.tracker.
t_projectaddpackauthref() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PA_SRV_PID='' PA_SRV_PORT='' base=$CASE tok='pa_e19_tok_12345' ans
  trap 'pa_stop_pid "${PA_SRV_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base" "https://dev.azure.com/acme/myproj/_git/app"
  pa_write_azdo_server "$T/$CASE/az.py"
  pa_start_azdo "$T/$CASE/az.py" "$tok"
  mkdir -p "$S/.conveyor"
  jq -n --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    owner: {name: "Dana"},
    productPaths: ["src/"],
    test: {command: "t", full: "t", slowIssues: false},
    defaultBranch: "trunk",
    labels: {built: "awaiting-deploy", followup: "conveyor-followup", type: "bug", priorities: ["P0","P1","P2"], areaPrefix: "area:", nonProductAreas: []},
    linkFromMain: [], push: {env: {}}, remote: "origin", models: {},
    privacy: {mode: "public"}, auto: {standing: []},
    tracker: {type: "azure-devops", host: $h, org: "acme", project: "myproj", authRef: "ado-pack"}
  }' > "$S/.conveyor/project.json"
  git -C "$S" add .conveyor/project.json && git -C "$S" commit -q -m "add ado pack with authRef"
  ans=$T/$CASE/answers.json
  jq -n --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    authRef: {ref:"ado-pack",type:"azure-devops",method:"env",host:$h,org:"acme",envVar:"PA_E19_TOK"}
  }' > "$ans"
  PA_E19_TOK="$tok" pa2_run_auth_steps "$S" "$ans" pa-e19-pack "E19: folder pack authRef failed"
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "credential") | .state == "done"' <<<"$PA_ST" >/dev/null \
    || fail "E19: folder pack authRef failed with unsaved env authRef and no answers.tracker (rc=$PA_STEP_RC): $PA_ST log=$(cat "$PA_JOBS/$PA_JOB_ID.log" 2>/dev/null || :)"
  pa_assert_no_token_leak "$tok"
}

# Bug caught: E20 project retry on a folder skipped the machine check and could restart the running loop on a newer release.
t_projectaddfolderretrymach() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST base=$CASE ans fail_once id rc loop_pid='' loop_start rel_a rel_b
  trap 'pa_stop_pid "${loop_pid:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base"
  rel_a=000000000000000000000000000000000000000a
  rel_b=000000000000000000000000000000000000000b
  mkdir -p "$PA_MACH"
  sleep 60 & # sleep: keeps stand-in loop PID alive until the case finishes
  loop_pid=$!
  loop_start=$(p_started "$loop_pid") || fail "could not read loop start time"
  jq -n --argjson p "$loop_pid" --arg s "$loop_start" --arg c "$rel_a" '{pid:$p,started:$s,commit:$c}' > "$PA_MACH/loop.json"
  fail_once=$T/$CASE/fail-label-once
  : > "$fail_once"
  ans=$T/$CASE/answers.json
  jq -n '{setupArgs:["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no"], tracker:{type:"github"}}' > "$ans"
  id=$(PA_RELEASE_TAG=v1.0.0 PA_RELEASE_SHA="$rel_a" PA_FAIL_LABEL_ONCE="$fail_once" PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E20: job did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "done") and (.steps[] | select(.name == "setup") | .state == "failed")' <<<"$PA_ST" >/dev/null \
    || fail "E20: expected failure in setup after check passed: $PA_ST"
  cp "$S/.conveyor/project.json" "$T/$CASE/pack.before"
  PA_RELEASE_TAG=v1.2.0 PA_RELEASE_SHA="$rel_b" PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "E20: retry did not start"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "setup") | .state == "failed" and (.reason | test("update Conveyor") and (contains("\n") | not)))' <<<"$PA_ST" >/dev/null && cmp -s "$T/$CASE/pack.before" "$S/.conveyor/project.json" \
    || fail "E20: folder retry did not stop with one update Conveyor line and unchanged pack: $PA_ST"
  p_alive "$loop_pid" "$loop_start" || fail "E20: running loop lost its pid $loop_pid"
}

# Bug caught: E21 foreground systemd-run --user --scope wrote a stray <job id>.ack file when a job failed after writing ok.
t_projectaddsystemdack() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST base=$CASE ans id rc done_mark
  pa_fresh_sample "$base"
  done_mark=$T/$CASE/sd.done
  cat > "$PA_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
case "$*" in "--user show-environment"*) exit 0 ;; esac
exit 1
EOF
  chmod +x "$PA_BIN/systemctl" || fail "could not chmod systemctl stub"
  cat > "$PA_BIN/systemd-run" <<EOF
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do
  if [ "\$1" = "--" ]; then shift; break; fi
  shift
done
if [ "\${PA_FAIL_SDRUN:-0}" = 1 ]; then echo "stub systemd-run failed" >&2; exit 1; fi
if [ "\${1:-}" = setsid ] && ! command -v setsid >/dev/null 2>&1; then
  shift; [ "\${1:-}" != -w ] || shift
fi
"\$@"; rc=\$?
printf '%s\n' "\$rc" > ${done_mark@Q}
exit "\$rc"
EOF
  chmod +x "$PA_BIN/systemd-run" || fail "could not chmod systemd-run stub"
  printf 'dirty\n' >> "$S/CLAUDE.md"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  id=$(CONVEYOR_HOST_OS=Linux PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E21: job did not start: rc=$rc id=$id"
  WAIT_CEILING=30 wait_until '[ -s "$done_mark" ]' || fail "E21: systemd-run stub did not finish"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed")' <<<"$PA_ST" >/dev/null \
    || fail "E21: expected check failure: $PA_ST"
  [ ! -e "$PA_JOBS/$id.ack" ] || fail "E21: stray $id.ack file left after failed job"
  if CONVEYOR_HOST_OS=Linux PA_FAIL_SDRUN=1 PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans" >/dev/null 2>&1; then
    fail "E21: failing systemd-run unexpectedly succeeded"
  fi
  [ -z "$(find "$PA_JOBS" -maxdepth 1 -name '*.ack' 2>/dev/null)" ] || fail "E21: stray .ack file left after failed systemd-run launch"
}

# Bug caught: F1 systemd-run --user --scope kept worker in starter's session so SIGHUP on starter's group killed it.
t_projectaddsystemdsession() {
  command -v setsid >/dev/null 2>&1 || return 0
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST base=$CASE ans enter release id_file spid='' id wpid wsid wpgid ssid
  trap 'pa_stop_pid "${spid:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base"
  cat > "$PA_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
case "$*" in "--user show-environment"*) exit 0 ;; esac
exit 1
EOF
  chmod +x "$PA_BIN/systemctl" || fail "could not chmod systemctl stub"
  cat > "$PA_BIN/systemd-run" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  if [ "$1" = "--" ]; then shift; break; fi
  shift
done
exec "$@"
EOF
  chmod +x "$PA_BIN/systemd-run" || fail "could not chmod systemd-run stub"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  enter=$T/$CASE/sd.enter; release=$T/$CASE/sd.rel; id_file=$T/$CASE/sd.id
  mkfifo "$enter" "$release" || fail "F1: could not create fifos"
  # Run starter as its own session leader, matching ssh -t.
  CONVEYOR_HOST_OS=Linux PA_BARRIER_ENTER="$enter" PA_BARRIER_RELEASE="$release" \
    PATH="$PA_BIN:$PATH" setsid -w bash "$X" project add "$S" --answers "$ans" > "$id_file" &
  spid=$!
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = entered ] || { kill -HUP -- "-$spid" 2>/dev/null || :; fail "F1: barrier did not fire"; }
  WAIT_CEILING=10 wait_until '[ -s "$id_file" ]' || fail "F1: starter did not print job id"
  id=$(cat "$id_file")
  wpid=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$id" --json | jq -r '.workerPid')
  [[ $wpid =~ ^[0-9]+$ ]] || fail "F1: missing workerPid"
  read -r wsid wpgid < <(ps -o sid=,pgid= -p "$wpid")
  ssid=$(ps -o sid= -p "$spid" 2>/dev/null | tr -d ' ' || printf '%s' "$spid")
  kill -HUP -- "-$ssid" 2>/dev/null || :
  wait "$spid" 2>/dev/null || :; spid=''
  printf 'go\n' > "$release"
  rm -f "$enter" "$release"
  [ "$wsid" = "$wpid" ] && [ "$wpgid" = "$wpid" ] && [ "$wsid" != "$ssid" ] \
    || fail "F1: worker stayed in starter session (worker=$wpid sid=$wsid pgid=$wpgid starter_sid=$ssid)"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and all(.steps[]; .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "F1: worker did not finish after SIGHUP on starter group: $PA_ST"
}

# Bug caught: a retry with an old token reset a finished credential step and saved that token over the valid one that
# another retry had saved. One that read the steps before the start lock ran the credential step again and failed there.
t_projectaddretrytoken() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST PA_SRV_PID='' PA_SRV_PORT='' base=$CASE
  local old_tok='pa_old_stale_111' new_tok='pa_new_valid_222' ans id rc late='' enter release
  local other store=$XDG_CONFIG_HOME/conveyor/tracker-auth.json
  trap 'pa_stop_pid "${late:-}"; pa_stop_pid "${PA_SRV_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  # The first issue query is the check step's; the next two are the setup step's, which fails in two retries.
  PA_AZ_REFUSE='2 3' pa2_azdo_setup "$base" "$old_tok $new_tok"
  ans=$T/$CASE/answers.json
  printf '%s\n' "$old_tok" | bash "$X" tracker auth set unrelated --type azure-devops --method token \
    --host "http://127.0.0.1:$PA_SRV_PORT" --org acme --token-stdin >/dev/null || fail "save unrelated login"
  jq -n --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"azure-devops",host:$h,org:"acme",project:"myproj"},
    authRef: {ref:"ado-rot",type:"azure-devops",method:"token",host:$h,org:"acme"}
  }' > "$ans"
  printf 'dirty\n' >> "$S/CLAUDE.md"
  id=$(printf '%s\n' "$old_tok" | PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans" --token-stdin); rc=$?
  [ "$rc" = 0 ] || fail "job did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and any(.steps[]; .name == "credential" and .state == "waiting")' <<<"$PA_ST" >/dev/null \
    || fail "expected a check failure with the credential step waiting: $PA_ST"
  git -C "$S" checkout -- CLAUDE.md

  # The late retry has the old token. It stops where it asks for the start lock, until the other retry has ended.
  enter=$T/$CASE/late.enter; release=$T/$CASE/late.rel
  mkdir "$T/$CASE/late" && mkfifo "$enter" "$release" || fail "could not create the late retry's barrier"
  # stub: the real flock, but the late retry's wait for the start lock (-w 15) first stops on the barrier, one time.
  cat > "$T/$CASE/late/flock" <<EOF
#!/usr/bin/env bash
if [ "\$1 \$2" = "-w 15" ] && [ -p ${enter@Q} ]; then
  echo entered > ${enter@Q}; read -r _ < ${release@Q}; rm -f ${enter@Q}
fi
exec $(type -P flock) "\$@"
EOF
  chmod +x "$T/$CASE/late/flock" || fail "could not chmod the flock stub"
  printf '%s\n' "$old_tok" > "$T/$CASE/late.tok"
  PATH="$T/$CASE/late:$PA_BIN:$PATH" bash "$X" project retry "$id" --token-stdin \
    < "$T/$CASE/late.tok" > "$T/$CASE/late.out" 2>&1 &
  late=$!
  read -r -t "$(loadlimit 60)" _ <> "$enter" || fail "the late retry did not ask for the start lock: $(cat "$T/$CASE/late.out")"
  printf '%s\n' "$new_tok" | PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" --token-stdin >/dev/null \
    || fail "a waiting credential step refused the token"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and any(.steps[]; .name == "credential" and .state == "done")
    and any(.steps[]; .name == "setup" and .state == "failed")' <<<"$PA_ST" >/dev/null \
    || fail "expected setup failure after credential done: $PA_ST"
  jq -e --arg old "$old_tok" --arg new "$new_tok" '.refs["ado-rot"].token == $new and .refs.unrelated.token == $old' \
    "$store" >/dev/null || fail "a retry with a waiting credential step must save its token to its own login only"

  # A tab that saw the credential step as waiting sends the old token after the other retry ended.
  printf '%s\n' "$old_tok" | PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" --token-stdin >/dev/null 2>&1 \
    || fail "a retry with an old token did not start"
  pa_wait_terminal "$id"
  jq -e --arg new "$new_tok" '.refs["ado-rot"].token == $new' "$store" >/dev/null \
    || fail "an old token that came in last replaced the valid one"

  # A second project could overwrite the first login even before setup ran.
  jq --arg dir "$T/$CASE/second" '.targetDir = $dir' "$ans" > "$T/$CASE/second.json" || fail "second answers"
  other=$(printf '%s\n' "$old_tok" | PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" \
    --answers "$T/$CASE/second.json" --token-stdin) || fail "second project did not start"
  # Only the worker's terminal state shows which step stopped the second project.
  pa_wait_terminal "$other"
  jq -e '.state == "failed" and any(.steps[]; .name == "credential" and .state == "failed"
    and (.reason | contains("a login named ado-rot exists already")))
    and any(.steps[]; .name == "setup" and .state == "waiting")' <<<"$PA_ST" >/dev/null \
    || fail "duplicate login did not stop before setup: $PA_ST"
  jq -e --arg new "$new_tok" '.refs["ado-rot"].token == $new' "$store" >/dev/null || fail "first login changed"

  echo go > "$release"
  wait "$late" || fail "the late retry did not start: $(cat "$T/$CASE/late.out")"
  late=''
  pa_wait_terminal "$id"
  jq -e --arg new "$new_tok" '.refs["ado-rot"].token == $new' "$store" >/dev/null \
    || fail "the late retry saved its old token over the valid one"
  jq -e '.state == "done" and all(.steps[]; .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "the late retry did not finish with the saved login: $PA_ST log=$(cat "$PA_JOBS/$id.log" 2>/dev/null || :)"
  grep -qF "uses that login, not the token on stdin" "$T/$CASE/late.out" \
    || fail "the late retry did not say that its token was not used: $(cat "$T/$CASE/late.out")"
  pa_assert_no_token_leak "$old_tok"
  pa_assert_no_token_leak "$new_tok"
}
