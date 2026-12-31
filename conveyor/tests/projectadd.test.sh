#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|status|retry` (issue #3960): folder and URL add flows, held open issues,
# check-step refusals with no mutations, stale running-loop refusal without restarting it, retry resuming from
# setup without re-cloning, survival after killing the starter, single-job lock, token redaction/isolation,
# and keeping project folders after failure.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectcreate.sh"

# A remote rejection used to look like success. Retry must push the saved commit without repeating setup.
t_projectaddpushretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST id sha bare=$T/$CASE/origin.git ans=$T/$CASE/answers.json
  pa_fresh_sample "$CASE"
  printf '%s\n' '#!/bin/sh' 'echo "settings rejected https://user:private@example.com/repo" >&2' 'exit 1' > "$bare/hooks/pre-receive"
  chmod +x "$bare/hooks/pre-receive" || fail "could not install rejecting hook"
  pa_answers_github "$ans"
  jq --arg sha "$(git -C "$S" rev-parse HEAD)" '.reviewed = {commit: $sha, commands: true}' "$ans" > "$ans.tmp" \
    && mv "$ans.tmp" "$ans" || fail "could not prepare answers"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans") || fail "project add failed"
  # Only the worker records the step and reason the wizard receives.
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains("settings rejected")))' \
    <<<"$PA_ST" >/dev/null || fail "missing push rejection: $PA_ST"
  [[ $PA_ST != *private@* ]] && ! grep -q 'private@' "$PA_JOBS/$id.log" || fail "push reason exposed credentials"
  sha=$(git -C "$S" rev-parse HEAD)
  git -C "$S" cat-file -e "$sha:.conveyor/project.json" || fail "missing local settings commit"
  rm "$bare/hooks/pre-receive"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "retry failed to start"
  # Check the resumed worker's remote effect and step history together.
  pa_wait_terminal "$id"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null || fail "push retry failed: $PA_ST"
  [ "$(git -C "$bare" rev-parse trunk)" = "$sha" ] && [ "$(git -C "$S" rev-parse HEAD)" = "$sha" ] \
    && [ "$(grep -cx '=== setup ===' "$PA_JOBS/$id.log")" = 1 ] || fail "retry changed the commit or repeated setup"
}

# A successful push to a separate push URL says nothing about the branch Conveyor reads.
t_projectaddpushverify() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC other=$T/$CASE/other.git ctl
  pa_after_setup "$CASE"
  ctl=$S/conveyor/state/control.json
  jq '.rules.push = true' "$ctl" > "$ctl.tmp" && mv "$ctl.tmp" "$ctl" || fail "could not enable rules.push"
  # The push URL has the project's earlier commits: with one that lacks them, the job does not push (projectaddpush.test.sh).
  git clone -q --bare "$T/$CASE/origin.git" "$other" && git -C "$S" config remote.origin.pushurl "$other" || fail "could not set push URL"
  pa_run_step commit
  [ "$PA_STEP_RC" != 0 ] || fail "commit step succeeded with stale remote branch: $PA_ST"
  [ "$(git -C "$other" rev-parse trunk)" = "$(git -C "$S" rev-parse HEAD)" ] || fail "push did not reach the push URL"
  jq -e '.state == "failed" and any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains("does not point to")))' \
    <<<"$PA_ST" >/dev/null || fail "job accepted a stale remote branch: $PA_ST"
}

# A feature checkout was changed by setup before the commit step refused it.
t_projectaddwrongbranch() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC ans=$T/$CASE/answers.json
  pa_fresh_sample "$CASE"
  git -C "$S" switch -q feature || fail "could not switch branch"
  pa_answers_github "$ans"
  jq --arg sha "$(git -C "$S" rev-parse HEAD)" '.reviewed = {commit: $sha, commands: true}' "$ans" > "$ans.tmp" \
    && mv "$ans.tmp" "$ans" || fail "could not prepare answers"
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *feature* && $PA_CHK_OUT == *trunk* ]] \
    || fail "check missed feature branch (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ -z "$(git -C "$S" status --porcelain)" ] || fail "check changed the folder"
}

# A detached HEAD can match the default branch's commit without being on that branch.
t_projectadddetached() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC ans=$T/$CASE/answers.json
  pa_fresh_sample "$CASE"
  git -C "$S" switch -q --detach || fail "could not detach HEAD"
  pa_answers_github "$ans"
  jq --arg sha "$(git -C "$S" rev-parse HEAD)" '.reviewed = {commit: $sha, commands: true}' "$ans" > "$ans.tmp" \
    && mv "$ans.tmp" "$ans" || fail "could not prepare answers"
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"detached HEAD"* ]] \
    || fail "check accepted detached HEAD (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ -z "$(git -C "$S" status --porcelain)" ] || fail "check changed the folder"
}

# Bug caught: with the rule "Push when a card lands" off, the job kept the pack local, so a clone had none. A refused
# push must fail the step and keep the commit, and the retry must push that commit.
t_projectaddpushoff() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC before sha bare=$T/$CASE/origin.git
  pa_after_setup "$CASE"
  jq -e '.rules.push == false' "$S/conveyor/state/control.json" >/dev/null || fail "the fixture's push rule is not off"
  before=$(git -C "$bare" rev-parse trunk)
  printf '%s\n' '#!/bin/sh' 'echo "trunk is protected" >&2' 'exit 1' > "$bare/hooks/pre-receive"
  chmod +x "$bare/hooks/pre-receive" || fail "could not install rejecting hook"
  pa_run_step commit
  sha=$(git -C "$S" rev-parse HEAD)
  [ "$PA_STEP_RC" != 0 ] && [ "$sha" != "$before" ] && [ "$(git -C "$bare" rev-parse trunk)" = "$before" ] \
    && jq -e 'any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains("trunk is protected")))' \
      <<<"$PA_ST" >/dev/null || fail "refused push did not fail the step and keep the commit (rc=$PA_STEP_RC): $PA_ST"
  rm "$bare/hooks/pre-receive"
  pa_run_step commit
  [ "$PA_STEP_RC" = 0 ] && [ "$(git -C "$S" rev-parse HEAD)" = "$sha" ] && [ "$(git -C "$bare" rev-parse trunk)" = "$sha" ] \
    && git -C "$bare" cat-file -e trunk:.conveyor/project.json || fail "retry did not push the same commit (rc=$PA_STEP_RC): $PA_ST"
  jq -e '.rules.push == false' "$S/conveyor/state/control.json" >/dev/null || fail "the job changed the push rule"
}

# Saved post-setup copies must not share files, job records, or host records.
t_projectaddstageiso() {
  local base=$CASE PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST s_a jobs_a host_a id_a orig_a s_b jobs_b host_b id_b orig_b pb sb hb
  pa_after_setup "$base/a"
  s_a=$S jobs_a=$PA_JOBS host_a=$PA_HOST id_a=$PA_JOB_ID orig_a=$T/$CASE/origin.git
  pa_after_setup "$base/b"
  s_b=$S jobs_b=$PA_JOBS host_b=$PA_HOST id_b=$PA_JOB_ID orig_b=$T/$CASE/origin.git
  export CASE=$base
  [ "$s_a" != "$s_b" ] && [ "$jobs_a" != "$jobs_b" ] && [ "$host_a" != "$host_b" ] && [ "$orig_a" != "$orig_b" ] || fail "copies shared path(s)"
  jq -e --arg m "$s_a" '.targetDir == $m and .source == $m' "$jobs_a/$id_a.job.json" >/dev/null \
    && jq -e --arg m "$s_b" '.targetDir == $m and .source == $m' "$jobs_b/$id_b.job.json" >/dev/null \
    && jq -e --arg m "$s_a" '.targetDir == $m and any(.steps[]; .name == "setup" and .state == "done") and any(.steps[]; .name == "commit" and .state == "waiting")' "$jobs_a/$id_a.state.json" >/dev/null \
    && jq -e --arg m "$s_b" '.targetDir == $m and any(.steps[]; .name == "setup" and .state == "done") and any(.steps[]; .name == "commit" and .state == "waiting")' "$jobs_b/$id_b.state.json" >/dev/null \
    || fail "job records do not point to their own copy"
  jq -e --arg m "$s_a" --arg t "$T/$base/a/terms" '.terms == $t and any(.records[]; .main == $m)' "$host_a" >/dev/null \
    && jq -e --arg m "$s_b" --arg t "$T/$base/b/terms" '.terms == $t and any(.records[]; .main == $m)' "$host_b" >/dev/null \
    || fail "host records do not point to their own copy"
  pb=$T/$base/pb sb=$T/$base/sb hb=$T/$base/hb
  cp -- "$s_b/.conveyor/project.json" "$pb" && cp -- "$jobs_b/$id_b.state.json" "$sb" && cp -- "$host_b" "$hb" || fail "snapshot copy B"
  printf '\n' >> "$s_a/.conveyor/project.json" && : > "$s_a/only-in-a"
  jq '.state = "failed"' "$jobs_a/$id_a.state.json" > "$jobs_a/$id_a.state.json.tmp" && mv "$jobs_a/$id_a.state.json.tmp" "$jobs_a/$id_a.state.json"
  jq '.records[0].repo = "mutated-a"' "$host_a" > "$host_a.tmp" && mv "$host_a.tmp" "$host_a"
  cmp -s -- "$pb" "$s_b/.conveyor/project.json" && [ ! -e "$s_b/only-in-a" ] \
    && cmp -s -- "$sb" "$jobs_b/$id_b.state.json" && cmp -s -- "$hb" "$host_b" \
    || fail "mutating copy A changed copy B"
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

# Bug caught: URL project add with --token-stdin failed to clone/save auth/setup/doctor, hold open issues,
# or leaked the token into job file, state file, log, or process argv.
t_projectaddurltoken() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PA_SRV_PID='' PA_SRV_PORT='' base=$CASE
  local tok='pa_secret_tok_987654321' dst ans id rc enter release arg_leak=''
  trap 'pa_stop_pid "${PA_SRV_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base" "https://dev.azure.com/acme/myproj/_git/app"
  pa_write_azdo_server "$T/$CASE/az.py"
  enter=$T/$CASE/enter.fifo; release=$T/$CASE/release.fifo
  mkfifo "$enter" "$release" || fail "could not create barrier fifos"
  PA_AZ_ENTER="$enter" PA_AZ_RELEASE="$release" pa_start_azdo "$T/$CASE/az.py" "$tok"
  dst=$T/$CASE/cloned-app
  ans=$T/$CASE/answers.json
  jq -n --arg td "$dst" --arg h "http://127.0.0.1:$PA_SRV_PORT" '{
    targetDir: $td,
    setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "t", "--fast-lane", "no", "--research-lane", "no", "--spine", "no", "--survey", "no", "--pin"],
    tracker: {type: "azure-devops", host: $h, org: "acme", project: "myproj"},
    authRef: {ref: "ado-pa", type: "azure-devops", method: "token", host: $h, org: "acme"}
  }' > "$ans"
  id=$(printf '%s\n' "$tok" | PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans" --token-stdin); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || { rm -f "$enter" "$release"; fail "project add url failed: rc=$rc id=$id"; }
  # Sample live process arguments while the worker pauses in check (before credential saves/clears token).
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = entered ] || { rm -f "$enter" "$release"; fail "azdo barrier did not fire"; }
  arg_leak=$(p_procs | grep -F -- "$tok" | grep -v grep || :)
  # Second GET happens during setup (heldstart); remove enter first so only check pauses.
  rm -f "$enter"
  printf 'go\n' > "$release"
  rm -f "$release"
  [ -z "$arg_leak" ] || fail "token appeared in process arguments: $arg_leak"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "clone", "credential", "setup", "commit", "doctor"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "url job did not finish cleanly: $PA_ST"
  [ -f "$dst/.conveyor/project.json" ] || fail "missing pack in cloned target"
  jq -e --arg m "$dst" 'any(.records[]; .main == $m)' "$PA_HOST" >/dev/null \
    || fail "missing host file record for cloned target: $(cat "$PA_HOST")"
  jq -e '.start == "held" and .held == [4]' "$dst/conveyor/state/control.json" >/dev/null \
    || fail "open issues not held in cloned project: $(cat "$dst/conveyor/state/control.json")"
  [ "$(cat "$T/$CASE/clone.count")" = 1 ] || fail "expected 1 clone, got $(cat "$T/$CASE/clone.count")"
  pa_assert_no_token_leak "$tok"
  PATH="$PA_BIN:$PATH" bash "$X" tracker auth list --json | jq -e 'any(.[]; .ref == "ado-pa" and .method == "token")' >/dev/null \
    || fail "credential was not saved to tracker-auth.json"
}

# Bug caught: check step allowed a taken record name or non-empty target folder, or mutated files before failing.
t_projectaddcheckrefuse() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PA_CHK_OUT PA_CHK_RC PA_HOST_F PA_HOST_EXISTED PA_HOST_SNAP
  local ans id rc nonempty claude_before status_before
  pa_fresh_sample "$CASE"
  mkdir -p "${PA_HOST%/*}"
  jq -n --arg n "${S##*/}" '{records: [{repo: $n, main: "/nonexistent/other"}]}' > "$PA_HOST"
  pa_snap_host
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  # Keep one whole job that fails in check to prove the worker records the failed step and leaves later steps waiting.
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "expected job to start and fail in check: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[0].name == "check" and .steps[0].state == "failed" and (.steps[0].reason | test("taken")))
    and (.steps | length > 1)
    and all(.steps[1:][]; .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "taken name did not fail in check: $PA_ST"
  pa_assert_host_unchanged "taken name failed check"
  [ ! -e "$S/.conveyor/project.json" ] && [ -z "$(git -C "$S" status --porcelain)" ] || fail "folder changed despite failed check"

  # Non-empty target folder for URL source fails in check and keeps existing files untouched.
  echo '{}' > "$PA_HOST"
  nonempty=$T/$CASE/nonempty
  mkdir -p "$nonempty"
  printf 'keep-me\n' > "$nonempty/existing.txt"
  pa_answers_github "$ans" "$nonempty"
  pa_check_add "$PA_URL" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"not empty"* ]] \
    || fail "non-empty target did not fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ "$(cat "$nonempty/existing.txt")" = "keep-me" ] || fail "existing file in target folder was altered or deleted"
  [ ! -e "$T/$CASE/clone.count" ] || fail "clone ran despite non-empty target folder"

  # Uncommitted changes, missing git identity, and unreachable tracker all fail in check with no pack written.
  pa_answers_github "$ans"
  GIT_CONFIG_GLOBAL=/dev/null pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"git user.name"* ]] \
    || fail "missing git user.name did not fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"

  PA_FAIL_AUTH=1 pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"tracker could not be reached"* ]] \
    || fail "unreachable tracker did not fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"

  printf 'dirty\n' >> "$S/CLAUDE.md"
  claude_before=$T/$CASE/claude.before
  status_before=$T/$CASE/status.before
  cp -- "$S/CLAUDE.md" "$claude_before" || fail "could not snapshot CLAUDE.md"
  git -C "$S" status --porcelain > "$status_before" || fail "could not snapshot git status"
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"uncommitted changes"* ]] \
    || fail "dirty folder did not fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  cmp -s -- "$claude_before" "$S/CLAUDE.md" || fail "dirty folder refusal altered CLAUDE.md"
  git -C "$S" status --porcelain | cmp -s -- "$status_before" - || fail "dirty folder refusal altered git status"
  [ ! -e "$S/.conveyor/project.json" ] || fail "pack created despite failed checks"
}

# Bug caught: check step refused a compatible older parent, restarted it on an absent target, or did not refuse an incompatible one with one line.
t_projectaddoldmachine() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC ans
  pa_fresh_sample "$CASE"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  jq '.setupArgs -= ["--pin"]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans" || fail "could not take --pin out of the answers"
  pa_check_oldmachine_matrix "$ans"
}

# Declining project commands lost setup's pack checkpoint when label lookup failed, blocking retry.
t_projectaddunapprovedretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local marker=$T/$CASE/lint.ran ans=$T/$CASE/answers.json fail_once=$T/$CASE/fail-label-once id
  pa_fresh_sample "$CASE"
  pa3_write_lint_pack "$S" "$marker"
  pa_answers_github "$ans"
  jq --arg sha "$(git -C "$S" rev-parse HEAD)" '.reviewed = {commit: $sha, commands: false}' "$ans" > "$ans.tmp" \
    && mv "$ans.tmp" "$ans" || fail "could not decline project commands"
  : > "$fail_once"
  id=$(PA_FAIL_LABEL_ONCE="$fail_once" PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans") || fail "project add failed to start"
  pa_wait_terminal "$id"
  [ ! -e "$fail_once" ] && jq -e 'any(.steps[]; .name == "setup" and .state == "failed")' <<<"$PA_ST" >/dev/null \
    && jq -e '.plugin' "$S/.conveyor/project.json" >/dev/null || fail "expected label failure after setup wrote plugin: $PA_ST"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "retry failed to start"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and any(.steps[]; .name == "doctor" and .commandsNotRun == true)' <<<"$PA_ST" >/dev/null \
    || fail "retry failed to recognize setup's pack or keep commands disabled: $PA_ST"
  [ ! -e "$marker" ] || fail "setup or retry ran the declined lint command"
}

# Only the worker retry shows whether saved --no-tests answers reject the pack written before label lookup failed.
t_projectaddnotestsretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  pa_fresh_sample "$CASE"
  pa_retry_no_tests "$S" add "$S"
}

# Only a real create retry checks that a built-in starter recognizes its own pack after label lookup fails.
t_projectcreatenotestsretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST dst=$T/$CASE/new-app
  pa_fresh_sample "$CASE"
  pc_write_github_stub "$PA_BIN" "$T/$CASE/gh-state"
  pa_retry_no_tests "$dst" create --name new-app --folder "$dst" --starter empty --home github
}

# Bug caught: project retry re-cloned after setup failed, or deleted the project folder on failure.
t_projectaddretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST dst ans fail_once id rc
  pa_fresh_sample "$CASE"
  dst=$T/$CASE/retry-app
  fail_once=$T/$CASE/fail-label-once
  : > "$fail_once"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans" "$dst"
  id=$(PA_FAIL_LABEL_ONCE="$fail_once" PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "project add retry fixture failed to start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "check") | .state == "done")
    and (.steps[] | select(.name == "clone") | .state == "done")
    and (.steps[] | select(.name == "credential") | .state == "done")
    and (.steps[] | select(.name == "setup") | .state == "failed")
    and (.steps[] | select(.name == "doctor") | .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "expected failure in setup after clone done: $PA_ST"
  [ -d "$dst/.git" ] && [ -f "$dst/a.test.sh" ] && [ -f "$dst/CLAUDE.md" ] || fail "failed setup deleted project folder or files"
  [ "$(cat "$T/$CASE/clone.count")" = 1 ] || fail "expected 1 clone before retry, got $(cat "$T/$CASE/clone.count")"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "project retry failed"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "retried job did not finish cleanly: $PA_ST"
  [ "$(cat "$T/$CASE/clone.count")" = 1 ] || fail "project retry cloned again (count=$(cat "$T/$CASE/clone.count"))"
}

# Bug caught: killing the starter process stopped the background job, or a second project add ran concurrently
# instead of refusing with the running job id.
t_projectaddkillandlock() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST ans enter release id_file spid id err2 rc2
  pa_fresh_sample "$CASE"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  enter=$T/$CASE/enter.fifo; release=$T/$CASE/release.fifo; id_file=$T/$CASE/job.id
  mkfifo "$enter" "$release" || fail "could not create barrier fifos"
  # Keep release writer fd open across the test so killing starter cannot break the barrier.
  (
    PA_BARRIER_ENTER="$enter" PA_BARRIER_RELEASE="$release" \
      PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans" > "$id_file"
  ) &
  spid=$!
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = entered ] || { kill -9 "$spid" 2>/dev/null || :; wait "$spid" 2>/dev/null || :; fail "worker did not enter setup barrier"; }
  WAIT_CEILING=10 wait_until '[ -s "$id_file" ]' || fail "starter did not print job id"
  id=$(cat "$id_file")
  [[ $id == pa-* ]] || fail "unexpected job id: $id"

  # Second project add while first holds the lock must fail naming the running job id.
  err2=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans" 2>&1); rc2=$?
  [ "$rc2" != 0 ] && [[ $err2 == *"$id"* ]] \
    || { printf 'go\n' > "$release"; fail "second add did not refuse naming $id: rc=$rc2 err=$err2"; }

  # Kill the starter process (if still alive) and release the worker barrier.
  kill -9 "$spid" 2>/dev/null || :
  wait "$spid" 2>/dev/null || :
  printf 'go\n' > "$release"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and all(.steps[]; .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "worker did not complete after starter kill: $PA_ST"
  rm -f "$enter" "$release"
}

# Bug caught: E1 wrong target commit for no-pin/follow-no-engine, E4 --token-stdin exit 0 on refusal,
# E7 unused name / false taken check, E8 unchecked default GitHub tracker, E9 https userinfo URL allowed.
t_projectaddcheckmore() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PA_CHK_OUT PA_CHK_RC ans id rc err loop_pid='' loop_start rel_a rel_b
  pa_fresh_sample "$CASE"
  ans=$T/$CASE/answers.json

  # E4: refused project add --token-stdin must exit non-zero (2), not 0.
  printf '{"unknownKey":1}\n' > "$ans"
  err=$(printf 'tok\n' | PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans" --token-stdin 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "E4: refused --token-stdin exited $rc (want 2): $err"

  # E9: https URL with token in username is refused with exit 2 and no leak.
  pa_answers_github "$ans" "$T/$CASE/u-dst"
  err=$(PATH="$PA_BIN:$PATH" bash "$X" project add 'https://ghp_secret_abc@github.example.com/example/sample.git' --answers "$ans" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $err != *'ghp_secret_abc'* ]] || fail "E9: https userinfo URL not refused cleanly: rc=$rc err=$err"

  # E8: no tracker in answers, no pack, GitHub origin, signed-out gh fails in check before writing pack.
  jq -n '{setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"]}' > "$ans"
  PA_FAIL_AUTH=1 pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"tracker could not be reached"* ]] \
    || fail "E8: default GitHub tracker not checked (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ -z "$(git -C "$S" status --porcelain)" ] || fail "E8: folder changed despite unreachable default tracker"

  # E1: loop on release A, release B published, no --pin (and pack following releases with no engine record) stops in check.
  rel_a=000000000000000000000000000000000000000a
  rel_b=000000000000000000000000000000000000000b
  mkdir -p "$PA_MACH"
  sleep 60 & # sleep: keeps stand-in loop PID alive until the case ends
  loop_pid=$!
  trap 'pa_stop_pid "${loop_pid:-}"; chmod -R u+w "$T/$CASE" 2>/dev/null || :' EXIT
  loop_start=$(p_started "$loop_pid") || fail "could not read loop start time"
  jq -n --argjson p "$loop_pid" --arg s "$loop_start" --arg c "$rel_a" '{pid:$p,started:$s,commit:$c}' > "$PA_MACH/loop.json"
  jq -n '{setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no"], tracker: {type:"github"}}' > "$ans"
  PA_RELEASE_TAG=v1.2.0 PA_RELEASE_SHA="$rel_b" pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"update Conveyor"* ]] \
    || fail "E1: no-pin add did not compare loop against latest release (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ -z "$(git -C "$S" status --porcelain)" ] || fail "E1: folder changed on failed check"
  p_alive "$loop_pid" "$loop_start" || fail "E1: loop did not keep its pid"
  mkdir -p "$S/.conveyor"
  printf '{"plugin":{"follow":"releases"}}\n' > "$S/.conveyor/project.json"
  git -C "$S" add .conveyor/project.json && git -C "$S" commit -q -m "add follow pack"
  local pack_before=$T/$CASE/follow-pack.before head_before
  cp -- "$S/.conveyor/project.json" "$pack_before" || fail "E1 follow: could not snapshot pack"
  head_before=$(git -C "$S" rev-parse HEAD) || fail "E1 follow: could not read HEAD"
  PA_RELEASE_TAG=v1.2.0 PA_RELEASE_SHA="$rel_b" pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"update Conveyor"* ]] \
    || fail "E1: follow pack with no engine record skipped check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  cmp -s -- "$pack_before" "$S/.conveyor/project.json" || fail "E1 follow: pack changed on failed check"
  [ "$(git -C "$S" rev-parse HEAD)" = "$head_before" ] && [ -z "$(git -C "$S" status --porcelain)" ] \
    || fail "E1 follow: checkout changed on failed check"
  p_alive "$loop_pid" "$loop_start" || fail "E1 follow: loop did not keep its pid"
  pa_stop_pid "$loop_pid"; loop_pid=''
  rm -f "$PA_MACH/loop.json"
  git -C "$S" reset -q --hard HEAD~1

  # E7: custom name used in host.json even when folder basename is taken; URL default uses targetDir basename.
  local PA_JOB_ID PA_STEP_RC PA_SPEC
  mkdir -p "${PA_HOST%/*}"
  jq -n --arg n "${S##*/}" '{records: [{repo: $n, main: "/nonexistent/a"}, {repo: "sample", main: "/nonexistent/b"}]}' > "$PA_HOST"
  pa_answers_github "$ans"
  jq '.name = "custom-shop" | .setupArgs += ["--claude-key","none","--codex-key","none"]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  pa_validate_add "$S" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-e7-folder
  pa_run_step check && [ "$PA_STEP_RC" = 0 ] && pa_run_step setup && [ "$PA_STEP_RC" = 0 ] \
    || fail "E7 folder: check or setup failed (rc=$PA_STEP_RC): $PA_ST"
  jq -e --arg m "$S" 'any(.records[]; .repo == "custom-shop" and .main == $m)' "$PA_HOST" >/dev/null \
    || fail "E7: custom name not recorded in host.json: $(cat "$PA_HOST") state=$PA_ST log=$(cat "$PA_JOBS/$PA_JOB_ID.log" 2>/dev/null || :)"
  pa_answers_github "$ans" "$T/$CASE/sample-2"
  jq '.setupArgs += ["--claude-key","none","--codex-key","none"]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-e7-url
  pa_run_step check && [ "$PA_STEP_RC" = 0 ] && pa_run_step clone && [ "$PA_STEP_RC" = 0 ] && pa_run_step setup && [ "$PA_STEP_RC" = 0 ] \
    || fail "E7 url: check, clone, or setup failed (rc=$PA_STEP_RC): $PA_ST"
  jq -e --arg m "$T/$CASE/sample-2" 'any(.records[]; .repo == "sample-2" and .main == $m)' "$PA_HOST" >/dev/null \
    || fail "E7: URL targetDir basename not recorded when remote name taken: $(cat "$PA_HOST") state=$PA_ST"
}

# Bug caught: F2 clone failing after creating targetDir left partial files and broke project retry.
t_projectaddcloneretry() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC dst ans fail_once stage
  pa_fresh_sample "$CASE"
  dst=$T/$CASE/clone-retry-app
  fail_once=$T/$CASE/fail-checkout-once
  : > "$fail_once"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans" "$dst"
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-clone-retry
  PA_FAIL_CHECKOUT_ONCE="$fail_once" pa_run_step clone
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and (.steps[] | select(.name == "clone") | .state == "failed" and (.reason | test("checkout failed")))' <<<"$PA_ST" >/dev/null \
    || fail "F2: expected checkout failure in clone (rc=$PA_STEP_RC): $PA_ST"
  [ ! -e "$dst" ] || fail "F2: failed clone left partial files in targetDir $dst"
  stage="$T/$CASE/.clone-retry-app.conveyor-clone-$PA_JOB_ID"
  mkdir -p "$stage/.git" && printf 'stale\n' > "$stage/stale.txt"
  pa_run_step clone
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "clone") | .state == "done" and .reason == null' <<<"$PA_ST" >/dev/null \
    || fail "F2: retry after checkout failure did not finish (rc=$PA_STEP_RC): $PA_ST"
  [ -d "$dst/.git" ] && [ ! -e "$stage" ] || fail "F2: targetDir missing or staging folder left behind"
  [ "$(cat "$T/$CASE/clone.count")" = 2 ] || fail "F2: expected 2 clone attempts, got $(cat "$T/$CASE/clone.count")"
}

# Bug caught: E1 cloning via a sibling temp dir broke empty targetDir in a read-only parent.
t_projectaddcloneempty() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC ro_parent dst fail_once ans base=$CASE
  trap 'chmod u+w "$T/$base/ro-parent" 2>/dev/null || :' EXIT
  pa_fresh_sample "$base"
  ro_parent=$T/$CASE/ro-parent
  dst=$ro_parent/app
  mkdir -p "$dst" && chmod 555 "$ro_parent" || fail "E1: could not prepare read-only parent"
  fail_once=$T/$CASE/fail-checkout-once
  : > "$fail_once"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans" "$dst"
  jq '.name = "ro-app"' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-clone-empty
  PA_FAIL_CHECKOUT_ONCE="$fail_once" CONVEYOR_CARDS="$T/$CASE/cards" pa_run_step clone
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and (.steps[] | select(.name == "clone") | .state == "failed" and (.reason | test("checkout failed")))' <<<"$PA_ST" >/dev/null \
    || fail "E1 ro-parent: expected checkout failure (rc=$PA_STEP_RC): $PA_ST"
  [ -d "$dst" ] && [ -z "$(ls -A "$dst/")" ] || fail "E1 ro-parent: existing empty targetDir was removed or left dirty"
  CONVEYOR_CARDS="$T/$CASE/cards" pa_run_step clone
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "clone") | .state == "done" and .reason == null' <<<"$PA_ST" >/dev/null \
    || fail "E1 ro-parent: retry into existing empty targetDir failed (rc=$PA_STEP_RC): $PA_ST"
  [ -d "$dst/.git" ] || fail "E1 ro-parent: cloned .git missing"
  [ "$(cat "$T/$CASE/clone.count")" = 2 ] || fail "E1 ro-parent: expected 2 clone attempts, got $(cat "$T/$CASE/clone.count")"
  chmod u+w "$ro_parent" || fail "E1: could not restore ro-parent mode"
}

# Bug caught: E1 refusing symlinks broke clones into symlinked empty directories.
t_projectaddclonelink() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC real_empty link ans
  pa_fresh_sample "$CASE"
  ans=$T/$CASE/answers.json
  real_empty=$T/$CASE/real-empty
  link=$T/$CASE/link-app
  mkdir -p "$real_empty" && ln -s "$real_empty" "$link" || fail "E1 link: could not prepare symlink"
  pa_answers_github "$ans" "$link"
  jq '.name = "link-app"' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-clone-link
  pa_run_step clone
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "clone") | .state == "done" and .reason == null' <<<"$PA_ST" >/dev/null \
    || fail "E1 link: clone into symlinked empty folder failed (rc=$PA_STEP_RC): $PA_ST"
  [ -L "$link" ] && [ -d "$link/.git" ] || fail "E1 link: symlink was replaced or .git missing"
}

# Bug caught: F3 GitHub env and saved token authRef skipped contacting GitHub in the check step.
t_projectaddghauthcheck() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PA_HOST_F PA_HOST_EXISTED PA_HOST_SNAP head_before
  local ans id rc hits=$T/$CASE/gh.hits exp_env='ghp_expired_env_999' exp_tok='ghp_expired_saved_888'
  pa_fresh_sample "$CASE"
  # stub: Let repo and label reads succeed so they cannot mask an ignored 401.
  cat > "$PA_BIN/gh" <<EOF
#!/usr/bin/env bash
REAL_GH=${G@Q}/gh
case "\${1:-} \${2:-}" in
  "api user")
    printf '%s\n' "\${GH_TOKEN:-}" >> ${hits@Q}
    if [ "\${GH_TOKEN:-}" = ${exp_env@Q} ] || [ "\${GH_TOKEN:-}" = ${exp_tok@Q} ]; then
      echo "HTTP 401: Bad credentials (\${GH_TOKEN})" >&2; exit 1
    fi
    echo "saved-bot"; exit 0 ;;
  "repo view") echo '{"nameWithOwner":"example/sample","visibility":"PRIVATE"}'; exit 0 ;;
  "label list")
    case " \$* " in *" --limit 1 "*) echo '[]'; exit 0 ;; esac ;;
esac
exec "\$REAL_GH" "\$@"
EOF
  chmod +x "$PA_BIN/gh" || fail "F3: could not chmod gh stub"
  ans=$T/$CASE/answers.json
  head_before=$(git -C "$S" rev-parse HEAD) || fail "F3: could not read HEAD"
  jq -n '{
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"github",authRef:"gh-env"},
    authRef: {ref:"gh-env",type:"github",method:"env",envVar:"PA_GH_PAT"}
  }' > "$ans"
  pa_snap_host
  id=$(PA_GH_PAT="$exp_env" PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "F3 env: job did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("tracker could not be reached"))) and (.steps[] | select(.name == "credential") | .state == "waiting") and (.steps[] | select(.name == "setup") | .state == "waiting")' <<<"$PA_ST" >/dev/null \
    || fail "F3 env: expired GH_PAT passed check: $PA_ST"
  grep -qxF "$exp_env" "$hits" || fail "F3 env: gh api user was not called with PA_GH_PAT"
  pa_assert_host_unchanged "F3 env failed check"
  [ ! -e "$S/.conveyor/project.json" ] && [ "$(git -C "$S" rev-parse HEAD)" = "$head_before" ] \
    && [ -z "$(git -C "$S" status --porcelain)" ] || fail "F3 env: folder changed on failed check"
  pa_assert_no_token_leak "$exp_env"

  printf '%s\n' "$exp_tok" | PATH="$PA_BIN:$PATH" bash "$X" tracker auth set gh-tok --type github --method token --token-stdin >/dev/null || fail "F3 tok: could not save token"
  jq -n '{
    setupArgs: ["--owner","Dana","--product","src/","--test","t","--fast-lane","no","--research-lane","no","--spine","no","--survey","no","--pin"],
    tracker: {type:"github",authRef:"gh-tok"},
    authRef: {ref:"gh-tok",type:"github",method:"token"}
  }' > "$ans"
  pa_snap_host
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "F3 tok: job did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("tracker could not be reached"))) and (.steps[] | select(.name == "setup") | .state == "waiting")' <<<"$PA_ST" >/dev/null \
    || fail "F3 tok: expired saved token passed check: $PA_ST"
  grep -qxF "$exp_tok" "$hits" || fail "F3 tok: gh api user was not called with saved token"
  pa_assert_host_unchanged "F3 tok failed check"
  [ ! -e "$S/.conveyor/project.json" ] && [ "$(git -C "$S" rev-parse HEAD)" = "$head_before" ] \
    && [ -z "$(git -C "$S" status --porcelain)" ] || fail "F3 tok: folder changed on failed check"
  pa_assert_no_token_leak "$exp_tok"
}

# Bug caught: F5 failing git status --porcelain (e.g. corrupt .git/index) read as a clean folder in check.
t_projectaddbadindex() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC ans
  pa_fresh_sample "$CASE"
  printf 'corrupt-index-bytes' > "$S/.git/index"
  git -C "$S" rev-parse --show-toplevel >/dev/null || fail "F5: fixture rev-parse unexpectedly failed"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"could not read git status"* ]] \
    || fail "F5: corrupt .git/index passed git status check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$S/.conveyor/project.json" ] || fail "F5: pack created despite corrupt .git/index"
}
