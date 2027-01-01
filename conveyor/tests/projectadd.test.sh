#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|status|retry` (issue #3960): one complete folder add, refusals that leave the user's
# folder as it is, tokens kept out of job files and process arguments, the single-job lock, and retries that do no
# finished step again.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"

# Bugs caught: a refused push of the pack's commit looked like success, also with the rule "Push when a card lands" off;
# its reason showed the credentials of an address; or the retry ran setup again or made another commit.
t_projectaddpushretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC before sha log bare=$T/$CASE/origin.git
  pa_after_setup "$CASE"
  log=$PA_JOBS/$PA_JOB_ID.log
  jq -e '.rules.push == false' "$S/conveyor/state/control.json" >/dev/null || fail "the fixture's push rule is not off"
  before=$(git -C "$bare" rev-parse trunk)
  printf '%s\n' '#!/bin/sh' 'echo "settings rejected https://user:private@example.com/repo" >&2' 'exit 1' > "$bare/hooks/pre-receive"
  chmod +x "$bare/hooks/pre-receive" || fail "could not install rejecting hook"
  pa_run_step commit
  sha=$(git -C "$S" rev-parse HEAD)
  [ "$PA_STEP_RC" != 0 ] && [ "$sha" != "$before" ] && [ "$(git -C "$bare" rev-parse trunk)" = "$before" ] \
    && jq -e 'any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains("settings rejected")))' \
      <<<"$PA_ST" >/dev/null || fail "refused push did not fail the step and keep the commit (rc=$PA_STEP_RC): $PA_ST"
  [[ $PA_ST != *private@* ]] && ! grep -q 'private@' "$log" || fail "push reason exposed credentials"
  rm "$bare/hooks/pre-receive"
  # Only the retry's worker chooses which steps run again. preset, which sets the push rule, and doctor are not under test.
  pa_steps_done preset doctor
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null || fail "push retry failed: $PA_ST"
  [ "$(git -C "$bare" rev-parse trunk)" = "$sha" ] && [ "$(git -C "$S" rev-parse HEAD)" = "$sha" ] \
    && git -C "$bare" cat-file -e trunk:.conveyor/project.json \
    && [ "$(grep -cx '=== setup ===' "$log")" = 1 ] || fail "retry changed the commit or repeated setup"
  jq -e '.rules.push == false' "$S/conveyor/state/control.json" >/dev/null || fail "the job changed the push rule"
}

# Bug caught: folder project add failed to write pack, host record, run doctor, hold open issues, or apply preset.
t_projectaddfolder() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST ans id rc
  pa_fresh_sample "$CASE"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project add folder failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "credential", "setup", "preset", "commit", "doctor"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "folder job did not finish cleanly: $PA_ST"
  [ -f "$S/.conveyor/project.json" ] || fail "missing pack after folder project add"
  jq -e --arg m "$S" 'any(.records[]; .main == $m)' "$PA_HOST" >/dev/null \
    || fail "missing host file record: $(cat "$PA_HOST")"
  jq -e '.start == "held" and .held == [3] and .preset.id == "factory-default"' "$S/conveyor/state/control.json" >/dev/null \
    || fail "open issues not held or preset missing: $(cat "$S/conveyor/state/control.json")"
  [ "$(git -C "$S" log -1 --format=%s)" = "Add the Conveyor pack" ] \
    || fail "settings pack was not committed: $(git -C "$S" log -1 --oneline)"
}

# Bugs caught: a token on stdin showed in the arguments of a process, in the job's files or in its log; or the refusal of
# an address with a password in it printed the password.
t_projectaddurltoken() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PA_STEP_RC PA_SRV_PID='' PA_SRV_PORT='' base=$CASE
  local tok='pa_secret_tok_987654321' url_tok='ghp_secret_abc' ans id rc enter release arg_leak='' addr row err
  local -a args=() new=()
  trap 'pa_stop_pid "${PA_SRV_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base" "https://dev.azure.com/acme/myproj/_git/app"
  pa_write_azdo_server "$T/$CASE/az.py"
  enter=$T/$CASE/enter.fifo; release=$T/$CASE/release.fifo
  mkfifo "$enter" "$release" || fail "could not create barrier fifos"
  # After the pause the server refuses the check step's request, so the worker ends there.
  PA_AZ_ENTER="$enter" PA_AZ_RELEASE="$release" pa_start_azdo "$T/$CASE/az.py" "$tok"
  ans=$T/$CASE/answers.json
  jq -n --arg td "$T/$CASE/cloned-app" --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    targetDir: $td,
    setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "t", "--fast-lane", "no", "--research-lane", "no", "--spine", "no", "--survey", "no", "--pin"],
    tracker: {type: "azure-devops", host: $h, org: "acme", project: "myproj"},
    authRef: {ref: "ado-pa", type: "azure-devops", method: "token", host: $h, org: "acme"}
  }' > "$ans"
  # Only a real start passes the token through the starter to the worker.
  id=$(printf '%s\n' "$tok" | PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans" --token-stdin); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || { rm -f "$enter" "$release"; fail "project add url failed: rc=$rc id=$id"; }
  # Sample live process arguments while the worker, which has the token, pauses in check.
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = entered ] || { rm -f "$enter" "$release"; fail "azdo barrier did not fire"; }
  arg_leak=$(p_procs | grep -F -- "$tok" | grep -v grep || :)
  rm -f "$enter"
  printf 'go\n' > "$release"
  rm -f "$release"
  [ -z "$arg_leak" ] || fail "token appeared in process arguments: $arg_leak"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and .steps[0].name == "check" and .steps[0].state == "failed" and all(.steps[1:][]; .state == "waiting")' \
    <<<"$PA_ST" >/dev/null || fail "the refused request did not stop the job in check: $PA_ST"
  PA_TOKEN=$tok pa_run_step credential "$id"
  [ "$PA_STEP_RC" = 0 ] || fail "credential step failed (rc=$PA_STEP_RC): $PA_ST"
  PATH="$PA_BIN:$PATH" bash "$X" tracker auth list --json | jq -e 'any(.[]; .ref == "ado-pa" and .method == "token")' >/dev/null \
    || fail "credential was not saved to tracker-auth.json"
  pa_assert_no_token_leak "$tok"

  addr="https://user:$url_tok@github.example.com/example/sample.git"
  pa_answers_github "$ans" "$T/$CASE/u-dst"
  printf '{}\n' > "$T/$CASE/create.json"
  new=(create --name demo --folder "$T/$CASE/new" --answers "$T/$CASE/create.json")
  for row in add home starter; do
    case $row in
      add) args=(add "$addr" --answers "$ans") ;;
      home) args=("${new[@]}" --starter empty --home "$addr") ;;
      starter) args=("${new[@]}" --starter "$addr" --home local) ;;
    esac
    rc=0
    err=$(PATH="$PA_BIN:$PATH" bash "$X" project "${args[@]}" 2>&1) || rc=$?
    [ "$rc" = 2 ] && [[ $err == *password* && $err != *"$url_tok"* ]] || fail "$row: password address not refused cleanly: rc=$rc err=$err"
  done
}

# Run the check step for <target>; it must refuse with <text> and leave $S as it was.
pa1_refused() { # <what> <text> <target> <answers>
  local PA_CHK_OUT PA_CHK_RC before after
  before=$(git -C "$S" rev-parse HEAD; git -C "$S" status --porcelain 2>&1; cat "$S/CLAUDE.md")
  pa_check_add "$3" --answers "$4"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"$2"* ]] || fail "$1 did not fail in check with '$2' (rc=$PA_CHK_RC): $PA_CHK_OUT"
  after=$(git -C "$S" rev-parse HEAD; git -C "$S" status --porcelain 2>&1; cat "$S/CLAUDE.md")
  [ "$after" = "$before" ] && [ ! -e "$S/.conveyor/project.json" ] || fail "$1: the refused check changed the folder: $after"
}

# Bug caught: the check step let a job go on to change a folder that is not ready for it: a project on the Board already,
# a taken name, a target folder with files, another branch, a detached HEAD, uncommitted work, or an index git cannot read.
t_projectaddcheckrefuse() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST ans=$T/$CASE/answers.json url_ans=$T/$CASE/url.json nonempty=$T/$CASE/nonempty
  pa_fresh_sample "$CASE"
  pa_answers_github "$ans"
  mkdir -p "${PA_HOST%/*}"
  jq -n --arg n "${S##*/}" '{records: [{repo: $n, main: "/nonexistent/other"}]}' > "$PA_HOST"
  pa1_refused "a taken name" "taken" "$S" "$ans"
  jq -n --arg m "$S" '{records: [{repo: "other-name", main: $m}]}' > "$PA_HOST"
  pa1_refused "a project on the Board" "this project is on the Board already" "$S" "$ans"
  echo '{}' > "$PA_HOST"

  mkdir -p "$nonempty" && printf 'keep-me\n' > "$nonempty/existing.txt" || fail "could not fill the target folder"
  pa_answers_github "$url_ans" "$nonempty"
  pa1_refused "a target folder with files" "not empty" "$PA_URL" "$url_ans"
  [ "$(cat "$nonempty/existing.txt")" = "keep-me" ] || fail "existing file in target folder was altered or deleted"
  [ ! -e "$T/$CASE/clone.count" ] || fail "clone ran despite non-empty target folder"

  git -C "$S" switch -q feature || fail "could not switch branch"
  pa1_refused "a feature branch" "trunk" "$S" "$ans"
  git -C "$S" switch -q trunk && git -C "$S" switch -q --detach || fail "could not detach HEAD"
  pa1_refused "a detached HEAD" "detached HEAD" "$S" "$ans"
  git -C "$S" switch -q trunk && printf 'dirty\n' >> "$S/CLAUDE.md" || fail "could not change CLAUDE.md"
  pa1_refused "uncommitted work" "uncommitted changes" "$S" "$ans"
  git -C "$S" checkout -q -- CLAUDE.md && printf 'corrupt-index-bytes' > "$S/.git/index" || fail "could not damage the index"
  pa1_refused "a corrupt index" "could not read git status" "$S" "$ans"
}

# Bug caught: setup, or its retry after a failed label lookup, ran a lint command of the repository that the user declined.
t_projectaddunapprovedretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC
  local marker=$T/$CASE/lint.ran ans=$T/$CASE/answers.json fail_once=$T/$CASE/fail-label-once
  pa_fresh_sample "$CASE"
  pa3_write_lint_pack "$S" "$marker"
  pa_answers_github "$ans"
  pa_review "$ans" "$(git -C "$S" rev-parse HEAD)" false
  pa_validate_add "$S" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-declined
  : > "$fail_once"
  PA_FAIL_LABEL_ONCE="$fail_once" pa_run_step setup
  [ "$PA_STEP_RC" != 0 ] && [ ! -e "$fail_once" ] && jq -e '.plugin' "$S/.conveyor/project.json" >/dev/null \
    || fail "expected label failure after setup wrote plugin (rc=$PA_STEP_RC): $PA_ST"
  pa_run_step setup
  [ "$PA_STEP_RC" = 0 ] || fail "setup did not finish on its retry (rc=$PA_STEP_RC): $PA_ST"
  [ ! -e "$marker" ] || fail "setup or its retry ran the declined lint command"
}

# Bug caught: project retry re-cloned after setup failed, or the failure deleted the cloned project folder.
t_projectaddretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC dst=$T/$CASE/retry-app ans=$T/$CASE/answers.json
  pa_fresh_sample "$CASE"
  pa_answers_github "$ans" "$dst"
  pa_validate_add "$PA_URL" --answers "$ans"
  # setup stops at a flag it does not know, before it does any work.
  pa_init_job "$(jq -c '.setupArgs = ["--no-such-setup-flag"]' <<<"$PA_SPEC")" pa-retry
  pa_steps_done check
  pa_run_step clone
  [ "$PA_STEP_RC" = 0 ] && [ "$(cat "$T/$CASE/clone.count")" = 1 ] || fail "clone step failed (rc=$PA_STEP_RC): $PA_ST"
  # Only the retry's worker chooses which steps run again.
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "project retry failed"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '.state == "failed" and ([.steps[] | select(.name == "clone" or .name == "credential") | .state] == ["done", "done"])
    and any(.steps[]; .name == "setup" and .state == "failed")' <<<"$PA_ST" >/dev/null || fail "expected the retry to stop in setup: $PA_ST"
  [ "$(cat "$T/$CASE/clone.count")" = 1 ] || fail "project retry cloned again (count=$(cat "$T/$CASE/clone.count"))"
  [ -d "$dst/.git" ] && [ -f "$dst/a.test.sh" ] && [ -f "$dst/CLAUDE.md" ] || fail "failed setup deleted project folder or files"
}

# Bug caught: killing the starter process stopped the background job, or a second project add ran concurrently
# instead of refusing with the running job id.
t_projectaddkillandlock() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST ans enter release id_file spid id err2 rc2
  pa_fresh_sample "$CASE"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans" "$T/$CASE/locked-app"
  enter=$T/$CASE/enter.fifo; release=$T/$CASE/release.fifo; id_file=$T/$CASE/job.id
  mkfifo "$enter" "$release" || fail "could not create barrier fifos"
  (
    PA_CLONE_BARRIER_ENTER="$enter" PA_CLONE_BARRIER_RELEASE="$release" \
      PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans" > "$id_file"
  ) &
  spid=$!
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = entered ] || { kill -9 "$spid" 2>/dev/null || :; wait "$spid" 2>/dev/null || :; fail "worker did not enter clone barrier"; }
  WAIT_CEILING=10 wait_until '[ -s "$id_file" ]' || fail "starter did not print job id"
  id=$(cat "$id_file")
  [[ $id == pa-* ]] || fail "unexpected job id: $id"

  # Second project add while first holds the lock must fail naming the running job id.
  err2=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans" 2>&1); rc2=$?
  [ "$rc2" != 0 ] && [[ $err2 == *"$id"* ]] \
    || { printf 'go\n' > "$release"; fail "second add did not refuse naming $id: rc=$rc2 err=$err2"; }

  # Kill the starter process (if still alive) and release the worker barrier.
  kill -9 "$spid" 2>/dev/null || :
  wait "$spid" 2>/dev/null || :
  printf 'go\n' > "$release"
  pa_wait_terminal "$id"
  # After its pause the stand-in's clone fails on its own partial files, and only a live worker can record that reason.
  jq -e 'any(.steps[]; .name == "clone" and .state == "failed" and (.reason | startswith("clone failed: ")))' <<<"$PA_ST" >/dev/null \
    || fail "worker did not go on after starter kill: $PA_ST"
  rm -f "$enter" "$release"
}

# Bugs caught: a failed clone removed the user's empty target folder, or left files in it (here in a parent folder that
# cannot be written); or a clone into a symlink to an empty folder replaced the symlink.
t_projectaddcloneempty() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC ro_parent dst fail_once ans link base=$CASE
  trap 'chmod u+w "$T/$base/ro-parent" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base"
  ro_parent=$T/$CASE/ro-parent
  dst=$ro_parent/app
  mkdir -p "$dst" && chmod 555 "$ro_parent" || fail "could not prepare read-only parent"
  fail_once=$T/$CASE/fail-checkout-once
  : > "$fail_once"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans" "$dst"
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-clone-empty
  PA_FAIL_CHECKOUT_ONCE="$fail_once" CONVEYOR_CARDS="$T/$CASE/cards" pa_run_step clone
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and (.steps[] | select(.name == "clone") | .state == "failed" and (.reason | test("checkout failed")))' <<<"$PA_ST" >/dev/null \
    || fail "ro-parent: expected checkout failure (rc=$PA_STEP_RC): $PA_ST"
  [ -d "$dst" ] && [ -z "$(ls -A "$dst/")" ] || fail "ro-parent: existing empty targetDir was removed or left dirty"
  CONVEYOR_CARDS="$T/$CASE/cards" pa_run_step clone
  [ "$PA_STEP_RC" = 0 ] && [ -d "$dst/.git" ] || fail "ro-parent: retry into existing empty targetDir failed (rc=$PA_STEP_RC): $PA_ST"
  chmod u+w "$ro_parent" || fail "could not restore ro-parent mode"

  link=$T/$CASE/link-app
  mkdir -p "$T/$CASE/real-empty" && ln -s "$T/$CASE/real-empty" "$link" || fail "link: could not prepare symlink"
  pa_answers_github "$ans" "$link"
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-clone-link
  pa_run_step clone
  [ "$PA_STEP_RC" = 0 ] && [ -L "$link" ] && [ -d "$link/.git" ] \
    || fail "link: clone failed, or the symlink was replaced (rc=$PA_STEP_RC): $PA_ST"
}

# Bugs caught: the refusal of an expired GitHub token, which has the token in its text, put it in the job's files; or the
# check step did not try the token, from the environment or saved, and let the job go on.
t_projectaddghauthcheck() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC
  local ans=$T/$CASE/answers.json hits=$T/$CASE/gh.hits method exp
  pa_fresh_sample "$CASE"
  # stub: Let repo and label reads succeed so they cannot mask an ignored 401.
  cat > "$PA_BIN/gh" <<EOF
#!/usr/bin/env bash
REAL_GH=${G@Q}/gh
case "\${1:-} \${2:-}" in
  "api user")
    printf '%s\n' "\${GH_TOKEN:-}" >> ${hits@Q}
    case \${GH_TOKEN:-} in ghp_expired_*) echo "HTTP 401: Bad credentials (\${GH_TOKEN})" >&2; exit 1 ;; esac
    echo "saved-bot"; exit 0 ;;
  "repo view") echo '{"nameWithOwner":"example/sample","visibility":"PRIVATE"}'; exit 0 ;;
  "label list")
    case " \$* " in *" --limit 1 "*) echo '[]'; exit 0 ;; esac ;;
esac
exec "\$REAL_GH" "\$@"
EOF
  chmod +x "$PA_BIN/gh" || fail "could not chmod gh stub"
  printf '%s\n' ghp_expired_token | PATH="$PA_BIN:$PATH" bash "$X" tracker auth set gh-token --type github --method token --token-stdin >/dev/null \
    || fail "could not save token"
  for method in env token; do
    exp=ghp_expired_$method
    pa_answers_github "$ans"
    jq --arg m "$method" '.tracker.authRef = "gh-" + $m
      | .authRef = ({ref: ("gh-" + $m), type: "github", method: $m} + (if $m == "env" then {envVar: "PA_GH_PAT"} else {} end))' \
      "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans" || fail "$method: could not write answers"
    pa_validate_add "$S" --answers "$ans"
    pa_init_job "$PA_SPEC" "pa-auth-$method"
    PA_GH_PAT=ghp_expired_env pa_run_step check
    [ "$PA_STEP_RC" != 0 ] && jq -e '.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("tracker could not be reached"))' <<<"$PA_ST" >/dev/null \
      || fail "$method: expired token passed check (rc=$PA_STEP_RC): $PA_ST"
    grep -qxF "$exp" "$hits" || fail "$method: gh api user was not called with the token"
    pa_assert_no_token_leak "$exp"
  done
}
