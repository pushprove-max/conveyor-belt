#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|status|retry` (issue #3960), part 2: a folder's old queue and releases, the start
# lock against `project status`, and retries with an old token.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"

# Bug caught: when host.json first named the folder, the service could still see the folder's old queue and releases, and
# build issues that the user had not released.
t_projectaddoldqueue() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC ans ctl snapshot
  pa_fresh_sample "$CASE"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  ctl=$S/conveyor/state/control.json
  mkdir -p "${ctl%/*}"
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
  pa_validate_add "$S" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-old-queue
  pa_run_step setup
  [ "$PA_STEP_RC" = 0 ] && jq -e 'any(.steps[]; .name == "setup" and .heldCount == 2)' <<<"$PA_ST" >/dev/null \
    || fail "setup did not hold both issues (rc=$PA_STEP_RC): $PA_ST"
  jq -e --arg m "$S" 'any(.records[]; .main == $m)' "$PA_HOST" >/dev/null || fail "folder not registered"
  jq -se 'length == 2 and all(.[]; .start == "held" and .held == [3,8] and .released == {} and .startSeen == []
    and .startHeld == [{"from":8,"to":null}] and .cap == 2)' "$snapshot" "$ctl" >/dev/null \
    || fail "wrong holds before host registration or after setup: $(cat "$snapshot" "$ctl")"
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

# Bug caught: project status marked a job failed and cleared PA_ACTIVE while PA_START_LOCK was held during start/retry, so
# a second job could take its place.
t_projectaddretrylock() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_SPEC id enter release hpid='' st
  trap 'pa_stop_pid "${hpid:-}"' EXIT
  pa_fresh_sample "$CASE"
  pa_answers_github "$T/$CASE/answers.json"
  pa_validate_add "$S" --answers "$T/$CASE/answers.json"
  pa_init_job "$PA_SPEC" pa-dead
  id=$PA_JOB_ID
  enter=$T/$CASE/lock.enter; release=$T/$CASE/lock.rel
  mkfifo "$enter" "$release" || fail "could not create lock fifos"
  # Simulate retry holding PA_START_LOCK after setting state=running before the worker acquires PA_LOCK.
  (
    exec 9>>"$PA_MACH/project-add.start.lock"
    flock 9
    printf 'locked\n' > "$enter"
    IFS= read -r _ < "$release" || :
  ) &
  hpid=$!
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = locked ] || fail "lock holder did not start"
  pa_edit_json "$PA_JOBS/$id.state.json" '.workerPid = 999999 | .workerStarted = "Mon Jan  1 00:00:00 1990"'
  printf '%s\n' "$id" > "$PA_MACH/project-add.active"
  st=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$id" --json)
  jq -e '.state == "running"' <<<"$st" >/dev/null || fail "status marked job failed while PA_START_LOCK was held: $st"
  [ "$(cat "$PA_MACH/project-add.active" 2>/dev/null || :)" = "$id" ] || fail "status removed PA_ACTIVE while PA_START_LOCK was held"
  printf 'go\n' > "$release"
  wait "$hpid" 2>/dev/null || :; hpid=''
  rm -f "$enter" "$release"
  st=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$id" --json)
  jq -e '.state == "failed" and (.steps[] | select(.state == "failed") | .reason | test("worker stopped"))' <<<"$st" >/dev/null \
    || fail "status did not reconcile dead job after PA_START_LOCK was released: $st"
  [ ! -e "$PA_MACH/project-add.active" ] || fail "PA_ACTIVE not cleared after reconciling dead job"
}

# Bug caught: a retry with an old token reset a finished credential step and saved that token over the valid one that
# another retry had saved. One that read the steps before the start lock ran the credential step again and failed there.
t_projectaddretrytoken() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC base=$CASE
  local old_tok='pa_old_stale_111' new_tok='pa_new_valid_222' host=http://127.0.0.1:1 ans id late='' enter release store
  trap 'pa_stop_pid "${late:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base" "https://dev.azure.com/acme/myproj/_git/app"
  store=$XDG_CONFIG_HOME/conveyor/tracker-auth.json
  ans=$T/$CASE/answers.json
  printf '%s\n' "$old_tok" | bash "$X" tracker auth set unrelated --type azure-devops --method token \
    --host "$host" --org acme --token-stdin >/dev/null || fail "save unrelated login"
  jq -n --arg h "$host" '{
    setupArgs: ["--owner","Dana"],
    tracker: {type:"azure-devops",host:$h,org:"acme",project:"myproj"},
    authRef: {ref:"ado-rot",type:"azure-devops",method:"token",host:$h,org:"acme"}
  }' > "$ans"
  pa_validate_add "$S" --answers "$ans" --has-token <<<"$old_tok"
  # Each worker stops in setup, at a flag that setup does not know. No step before the credential step runs.
  id=pa-rotated
  pa_init_job "$(jq -c '.setupArgs = ["--no-such-setup-flag"]' <<<"$PA_SPEC")" "$id"
  pa_steps_done check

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
  pa_validate_add "$PA_URL" --answers "$T/$CASE/second.json" --has-token <<<"$old_tok"
  pa_init_job "$PA_SPEC" pa-second
  PA_TOKEN=$old_tok pa_run_step credential
  [ "$PA_STEP_RC" != 0 ] && jq -e 'any(.steps[]; .name == "credential" and .state == "failed"
    and (.reason | contains("a login named ado-rot exists already")))' <<<"$PA_ST" >/dev/null \
    || fail "duplicate login was not refused (rc=$PA_STEP_RC): $PA_ST"
  jq -e --arg new "$new_tok" '.refs["ado-rot"].token == $new' "$store" >/dev/null || fail "first login changed"

  echo go > "$release"
  wait "$late" || fail "the late retry did not start: $(cat "$T/$CASE/late.out")"
  late=''
  pa_wait_terminal "$id"
  jq -e --arg new "$new_tok" '.refs["ado-rot"].token == $new' "$store" >/dev/null \
    || fail "the late retry saved its old token over the valid one"
  jq -e 'any(.steps[]; .name == "credential" and .state == "done") and any(.steps[]; .name == "setup" and .state == "failed")' <<<"$PA_ST" >/dev/null \
    || fail "the late retry did not go on with the saved login: $PA_ST log=$(cat "$PA_JOBS/$id.log" 2>/dev/null || :)"
  grep -qF "uses that login, not the token on stdin" "$T/$CASE/late.out" \
    || fail "the late retry did not say that its token was not used: $(cat "$T/$CASE/late.out")"
  pa_assert_no_token_leak "$old_tok"
  pa_assert_no_token_leak "$new_tok"
}
