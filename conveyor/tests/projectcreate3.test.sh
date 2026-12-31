#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create`: the tracker checks of `--home github` (Linear pairing and non-target GitHub
# trackers), and the skeleton issue on a failure and a retry.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectcreate.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/linear.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

pc3_setup_github() { # -> sets PA_URL, PA_HOST, PA_MACH, PA_JOBS, PA_BIN, PC3_GH_ST, PC3_ANS
  pa_fresh_sample "$CASE"
  PC3_GH_ST=$T/$CASE/gh-state
  PC3_ANS=$T/$CASE/answers.json
  pc_write_github_stub "$PA_BIN" "$PC3_GH_ST"
}

pc3_answers_github() { # <ans_file> <tracker_json|empty>
  jq -n --arg tr "$2" '{
    setupArgs: ["--owner", "Dana",
      "--fast-lane", "no", "--research-lane", "no", "--survey", "no", "--pin"]
  } + (if $tr != "" then {tracker: ($tr | fromjson)} else {} end)' > "$1"
}

pc3_check_github() { # <ans_file> <name> <tracker_json|empty>
  local ans=$1 name=$2 tracker_json=$3
  pc3_answers_github "$ans" "$tracker_json"
  pa_check_create --name "$name" --folder "$T/$CASE/$name" --starter empty --home github --answers "$ans"
}

pc3_run_github() { # <ans_file> <name> <tracker_json|empty> [extra_env...]
  local ans=$1 name=$2 tracker_json=$3 id rc=0
  shift 3
  pc3_answers_github "$ans" "$tracker_json"
  id=$(env "$@" PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name "$name" --folder "$T/$CASE/$name" --starter empty --home github --answers "$ans") || rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "$name github create did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  PC3_ID=$id
}

# Bug caught: --home github skipped github tracker checks, letting a tracker naming another repo create the folder and repo.
t_projectcreategithubtracker() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PC3_GH_ST PC3_ANS
  pc3_setup_github
  pc3_check_github "$PC3_ANS" other-repo-app '{"type":"github","repo":"octocat/no-such-repo"}'
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"tracker could not be reached"* ]] \
    || fail "github tracker naming another repo should fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$T/$CASE/other-repo-app" ] && [ ! -e "$PC3_GH_ST/repos/octocat__other-repo-app" ] \
    || fail "refused github tracker created folder or repo"
}

# Bug caught: --home github skipped github tracker checks, letting a missing authRef pass check and create the folder and repo.
t_projectcreategithubmissingauthref() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PC3_GH_ST PC3_ANS
  pc3_setup_github
  pc3_check_github "$PC3_ANS" authref-app '{"type":"github","authRef":"missing-gh-ref"}'
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"tracker could not be reached"* ]] \
    || fail "github tracker naming a missing authRef should fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$T/$CASE/authref-app" ] && [ ! -e "$PC3_GH_ST/repos/octocat__authref-app" ] \
    || fail "refused authRef tracker created folder or repo"
}

# Bug caught: --home github ran gh repo view on the uncreated planned repo when tracker.repo matched it.
t_projectcreategithubsamerepo() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PC3_GH_ST PC3_ANS
  pc3_setup_github
  pc3_check_github "$PC3_ANS" same-app '{"type":"github","repo":"OctoCat/same-app"}'
  [ "$PA_CHK_RC" = 0 ] || fail "github tracker matching planned repo should pass check (rc=$PA_CHK_RC): $PA_CHK_OUT"
}

# Bug caught: --home github passed no planned remoteUrl for a Linear tracker, failing forge pairing outside a git checkout.
t_projectcreategithublinear() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PC3_GH_ST PC3_ANS base=$CASE
  # shellcheck disable=SC2034 # LIN_PORT, LIN_PORT_FILE, LIN_LOG are set by lin_mock_start
  local LIN_PID='' LIN_PORT='' LIN_URL='' LIN_PORT_FILE='' LIN_LOG='' tok='lin_api_secret_gh_home'
  trap 'pa_stop_pid "${LIN_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pc3_setup_github
  LIN_EXPECT_AUTH="$tok" lin_mock_start "$T/$CASE/lin" "$T/$CASE/lin.log"
  printf '%s\n' "$tok" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set lin-gh \
    --type linear --method token --host "$LIN_URL" --token-stdin >/dev/null || fail "could not save linear authRef"
  pc3_check_github "$PC3_ANS" lin-gh-app "$(jq -cn --arg h "$LIN_URL" '{type:"linear",host:$h,team:"ENG",authRef:"lin-gh"}')"
  [ "$PA_CHK_RC" = 0 ] || fail "linear tracker with --home github should pass forge pairing check (rc=$PA_CHK_RC): $PA_CHK_OUT"
}

# Bug caught: --home github rejected a valid cli GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthref() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PC3_GH_ST PC3_ANS
  pc3_setup_github
  env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-cli \
    --type github --method cli >/dev/null || fail "could not save cli github authRef"
  pc3_check_github "$PC3_ANS" cli-ref-app '{"type":"github","authRef":"my-gh-cli"}'
  [ "$PA_CHK_RC" = 0 ] || fail "valid cli github authRef should pass check (rc=$PA_CHK_RC): $PA_CHK_OUT"
}

# Bug caught: --home github rejected a valid env GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthrefenv() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PC3_GH_ST PC3_ANS
  pc3_setup_github
  env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-env \
    --type github --method env --env-var PC_GH_ENV_TOK >/dev/null || fail "could not save env github authRef"
  PC_GH_ENV_TOK=ghp_stub_env_tok_1234 pc3_check_github "$PC3_ANS" env-ref-app '{"type":"github","authRef":"my-gh-env"}'
  [ "$PA_CHK_RC" = 0 ] || fail "valid env github authRef should pass check (rc=$PA_CHK_RC): $PA_CHK_OUT"
}

# Bug caught: --home github rejected a valid token GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthreftoken() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PC3_GH_ST PC3_ANS
  pc3_setup_github
  printf '%s\n' "ghp_stub_saved_tok_5678" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-tok \
    --type github --method token --token-stdin >/dev/null || fail "could not save token github authRef"
  pc3_check_github "$PC3_ANS" tok-ref-app '{"type":"github","authRef":"my-gh-tok"}'
  [ "$PA_CHK_RC" = 0 ] || fail "valid token github authRef should pass check (rc=$PA_CHK_RC): $PA_CHK_OUT"
}

# Bug caught: --home github accepted a GitHub authRef scoped to another host instead of failing in check.
t_projectcreategithubauthrefhost() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PC3_GH_ST PC3_ANS
  pc3_setup_github
  printf '%s\n' "ghp_stub_other_host_9012" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set corp-gh-tok \
    --type github --method token --host github.example.com --token-stdin >/dev/null || fail "could not save scoped github authRef"
  pc3_check_github "$PC3_ANS" wrong-host-ref-app '{"type":"github","authRef":"corp-gh-tok"}'
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"scoped to"* ]] \
    || fail "github authRef scoped to another host should fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$T/$CASE/wrong-host-ref-app" ] && [ ! -e "$PC3_GH_ST/repos/octocat__wrong-host-ref-app" ] \
    || fail "refused wrong-host authRef tracker created folder or repo"
}

# Bug caught: interrupting after gh repo create succeeds and before the repository ID is saved let retry push to an
# unverified empty repository of the same name instead of stopping with the unfinished-create reason.
t_projectcreategithubinterrupted() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS
  pc_before_push "$CASE"
  touch "$PC_GH_ST/fail-view-after-create-once"
  pa_run_step repository
  [ "$PA_STEP_RC" != 0 ] && jq -e '
    .state == "failed" and .repository == "octocat/pc-app" and .repositoryHost == "github.com"
    and .repositoryState == "creating" and ((.repositoryId // null) == null)
    and (.steps[] | select(.name == "repository") | .state == "failed")
    and (.steps[] | select(.name == "push") | .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "expected creating state without id after interrupted view (rc=$PA_STEP_RC): $PA_ST"
  [ -d "$PC_GH_ST/repos/octocat__pc-app/bare.git" ] || fail "created repo should exist on stand-in GitHub"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "repository") | .state == "failed"
      and .reason == "The create of octocat/pc-app did not finish and a repository with that name exists. Delete it on github.com or choose another name, then retry.")
    and (.steps[] | select(.name == "push") | .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "retry should refuse existing empty repo when id was not saved: $PA_ST"
  [ ! -e "$PC_GH_ST/push.log" ] || fail "retry pushed after interrupted create: $(cat "$PC_GH_ST/push.log")"
  [ -d "$PC_GH_ST/repos/octocat__pc-app/bare.git" ] || fail "retry must never delete the repository"

  # After the user deletes the unfinished repository on GitHub, retry creates a fresh one and finishes.
  rm -rf "$PC_GH_ST/repos/octocat__pc-app"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "retry after delete failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '.state == "done" and .repositoryState == "created" and (.repositoryId | type == "string" and length > 0)' \
    <<<"$PA_ST" >/dev/null || fail "retry after deleting unfinished repo should succeed: $PA_ST"
}

# Bug caught: replacing the created repository with an empty one of the same name and another ID let retry push
# to a repository this job did not create.
t_projectcreategithubwrongid() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS old_id='' new_id='' out='' rc=0
  pc_before_push "$CASE"
  touch "$PC_GH_ST/fail-push-once"
  pa_run_step repository && [ "$PA_STEP_RC" = 0 ] || fail "repository step failed (rc=$PA_STEP_RC): $PA_ST"
  pa_run_step push
  old_id=$(jq -r '.repositoryId // ""' <<<"$PA_ST")
  [ "$PA_STEP_RC" != 0 ] && [ -n "$old_id" ] || fail "expected saved repositoryId after create (rc=$PA_STEP_RC): $PA_ST"
  jq -e '.state == "failed" and .repositoryState == "created" and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "expected failed push with created state: $PA_ST"

  rm -rf "$PC_GH_ST/repos/octocat__pc-app"
  pc_seed_github_repo "$PC_GH_ST" "octocat/pc-app" true
  new_id=$(jq -r '.id' "$PC_GH_ST/repos/octocat__pc-app/meta.json")
  [ "$new_id" != "$old_id" ] || fail "replacement repo unexpectedly reused id $old_id"

  pa_run_step push
  [ "$PA_STEP_RC" != 0 ] && jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "push") | .state == "failed"
      and .reason == "octocat/pc-app on github.com is not the repository this job created")
  ' <<<"$PA_ST" >/dev/null || fail "retry push should refuse replacement repo with another id (rc=$PA_STEP_RC): $PA_ST"
  [ ! -e "$PC_GH_ST/push.log" ] || fail "retry pushed to repository with wrong id: $(cat "$PC_GH_ST/push.log")"

  # Direct call: _pa_step_repository also refuses the replacement repository with the same message.
  out=$(pc_step_repo_direct "$PA_BIN" "$PA_JOBS" "$PA_JOB_ID") || rc=$?
  [ "$rc" != 0 ] && [ "$out" = "octocat/pc-app on github.com is not the repository this job created" ] \
    || fail "_pa_step_repository should refuse wrong id (rc=$rc): $out"
}

# Bug caught: making a private choice's repository public before the push let the job push private files to a
# public repository.
t_projectcreategithubvischanged() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS
  pc_before_push "$CASE"
  touch "$PC_GH_ST/fail-push-once"
  pa_run_step repository && [ "$PA_STEP_RC" = 0 ] || fail "repository step failed (rc=$PA_STEP_RC): $PA_ST"
  pa_run_step push
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and .repositoryState == "created" and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "expected failed push on private repo (rc=$PA_STEP_RC): $PA_ST"

  jq -c '.isPrivate = false' "$PC_GH_ST/repos/octocat__pc-app/meta.json" > "$PC_GH_ST/repos/octocat__pc-app/meta.json.new" \
    && mv "$PC_GH_ST/repos/octocat__pc-app/meta.json.new" "$PC_GH_ST/repos/octocat__pc-app/meta.json" \
    || fail "could not flip stand-in repo to public"

  pa_run_step push
  [ "$PA_STEP_RC" != 0 ] && jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "push") | .state == "failed"
      and .reason == "octocat/pc-app on github.com is public, not as you chose")
  ' <<<"$PA_ST" >/dev/null || fail "retry push should refuse repository made public (rc=$PA_STEP_RC): $PA_ST"
  [ ! -e "$PC_GH_ST/push.log" ] || fail "retry pushed to public repository: $(cat "$PC_GH_ST/push.log")"
}

# Bug caught: the new ID and visibility checks blocked retrying a legitimate push failure on the repository that
# this job created.
t_projectcreategithubpushretry() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID='' saved_id='' first_sha=''
  pc3_setup_github
  touch "$PC3_GH_ST/fail-push-once"
  pc3_run_github "$PC3_ANS" push-retry-app ""
  saved_id=$(jq -r '.repositoryId // ""' <<<"$PA_ST")
  [ -n "$saved_id" ] || fail "expected repositoryId saved before push failure: $PA_ST"
  jq -e '.state == "failed" and .repositoryState == "created" and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "expected push failure before retry: $PA_ST"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e --arg id "$saved_id" '
    .state == "done" and .repositoryState == "created" and .repositoryId == $id
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "retry after push failure with matching id and visibility should succeed: $PA_ST"
  first_sha=$(git -C "$T/$CASE/push-retry-app" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$PC3_GH_ST/repos/octocat__push-retry-app/bare.git" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "first commit ($first_sha) was not pushed to origin main on retry"
}

# The settings push and its verification lost the first push's gh sign-in, including on retry.
t_projectcreategithubsettings() {
  # shellcheck disable=SC2034 # pa_fresh_sample sets the job paths for the worker helpers.
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS id sha dst=$T/$CASE/settings-app
  pc3_setup_github
  pa_answers_github "$PC3_ANS"
  jq 'del(.setupArgs[2:6])' "$PC3_ANS" > "$PC3_ANS.tmp" && mv "$PC3_ANS.tmp" "$PC3_ANS" || fail "empty answers"
  touch "$PC3_GH_ST/reject-settings"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create --name settings-app --folder "$dst" \
    --starter empty --home github --answers "$PC3_ANS") || fail "could not start GitHub job"
  # Only the worker passes the recorded GitHub host to the separate pack-commit process.
  pa_wait_terminal "$id"
  jq -e 'any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains("settings rejected")))' \
    <<<"$PA_ST" >/dev/null || fail "authenticated settings push did not reach the server: $PA_ST"
  sha=$(git -C "$dst" rev-parse HEAD) || fail "missing settings commit"
  rm "$PC3_GH_ST/reject-settings"
  # A retry of commit skipped the identity check after push was already done.
  local repo=$PC3_GH_ST/repos/octocat__settings-app
  jq '.id = "replacement"' "$repo/meta.json" > "$repo/new" && mv "$repo/meta.json" "$repo/original" && mv "$repo/new" "$repo/meta.json" || fail "replace repo id"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "replacement retry failed to start"
  pa_wait_terminal "$id"
  jq -e 'any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains("not the repository this job created")))' <<<"$PA_ST" >/dev/null &&
    [ "$(git -C "$repo/bare.git" rev-parse main)" != "$sha" ] || fail "settings pushed to a replacement repo: $PA_ST"
  mv "$repo/original" "$repo/meta.json" || fail "restore repository id"
  GH_HOST=other.example.com PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "retry failed to start"
  # The retry worker must verify the remote with the recorded host even if GH_HOST changed.
  pa_wait_terminal "$id"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null &&
    [ "$(git -C "$PC3_GH_ST/repos/octocat__settings-app/bare.git" rev-parse main)" = "$sha" ] \
    || fail "GitHub retry did not push and verify the settings commit: $PA_ST"
}

# Bug caught: a legacy state record without repositoryState reused an empty repo instead of treating it as an
# unfinished create, or refused a repo that already held this job's own first commit.
t_projectcreategithublegacy() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS st_file='' repo_id=''
  pc_before_push "$CASE"
  touch "$PC_GH_ST/fail-view-after-create-once"
  pa_run_step repository
  [ "$PA_STEP_RC" != 0 ] || fail "expected interrupted repository step failure: $PA_ST"
  st_file=$PA_JOBS/$PA_JOB_ID.state.json
  # Simulate a state record written before repositoryState and repositoryId existed.
  jq -c 'del(.repositoryState, .repositoryId)' "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" \
    || fail "could not strip repositoryState from legacy state fixture"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "legacy empty retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "repository") | .state == "failed"
      and .reason == "The create of octocat/pc-app did not finish and a repository with that name exists. Delete it on github.com or choose another name, then retry.")
  ' <<<"$PA_ST" >/dev/null || fail "legacy record without repositoryState should refuse empty repo: $PA_ST"
  [ ! -e "$PC_GH_ST/push.log" ] || fail "legacy empty retry must not push: $(cat "$PC_GH_ST/push.log")"

  # When the remote already holds this job's exact first commit with matching visibility, retry continues and saves the id.
  git -C "$PC_GH_ST/repos/octocat__pc-app/bare.git" fetch -q "$PC_DST" main:refs/heads/main \
    || fail "could not seed job's first commit onto stand-in bare repo"
  repo_id=$(jq -r '.id' "$PC_GH_ST/repos/octocat__pc-app/meta.json")
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "legacy matching retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e --arg id "$repo_id" '
    .state == "done" and .repositoryState == "created" and .repositoryId == $id
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "legacy record matching first commit should succeed and save repositoryId: $PA_ST"
}

# Bug caught: a legacy state record with repository=done, push=failed, and no repositoryState was refused at push
# with "repository id is not recorded" even when the remote held this job's first commit, and deleting the empty repo
# could not unblock retry.
t_projectcreategithublegacypush() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS st_file='' repo_id='' new_id='' out='' rc=0
  local unfinished_msg="The create of octocat/pc-app did not finish and a repository with that name exists. Delete it on github.com or choose another name, then retry."
  pc_before_push "$CASE"
  touch "$PC_GH_ST/fail-push-once"
  pa_run_step repository && [ "$PA_STEP_RC" = 0 ] || fail "repository step failed (rc=$PA_STEP_RC): $PA_ST"
  pa_run_step push
  st_file=$PA_JOBS/$PA_JOB_ID.state.json
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and (.steps[] | select(.name == "repository") | .state == "done") and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "expected repository done and push failed: $PA_ST"

  # Strip repositoryState and repositoryId to simulate a pre-change job that failed at push.
  jq -c 'del(.repositoryState, .repositoryId)' "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" \
    || fail "could not strip repositoryState from legacy push fixture"

  # Direct push step refuses an empty legacy repo with the unfinished-create reason.
  out=$(pc_step_push_direct "$PA_BIN" "$PA_JOBS" "$PA_JOB_ID") || rc=$?
  [ "$rc" != 0 ] && [ "$out" = "$unfinished_msg" ] \
    || fail "direct _pa_step_push should refuse empty legacy repo (rc=$rc): $out"
  [ ! -e "$PC_GH_ST/push.log" ] || fail "direct legacy push must not push to empty repo: $(cat "$PC_GH_ST/push.log")"

  # project retry also refuses the empty legacy repo with the same reason and pushes nothing.
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "legacy push empty retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e --arg msg "$unfinished_msg" '
    .state == "failed"
    and (.steps[] | select(.name == "repository") | .state == "failed" and .reason == $msg)
  ' <<<"$PA_ST" >/dev/null || fail "retry on empty legacy push record should give unfinished-create reason: $PA_ST"
  [ ! -e "$PC_GH_ST/push.log" ] || fail "retry on empty legacy push record must not push: $(cat "$PC_GH_ST/push.log")"

  # Restore repository=done, push=failed with no repositoryState/repositoryId, seed the job's first commit,
  # and confirm direct _pa_step_push adopts the repo and records its id.
  git -C "$PC_GH_ST/repos/octocat__pc-app/bare.git" fetch -q "$PC_DST" main:refs/heads/main \
    || fail "could not seed job's first commit onto stand-in bare repo"
  repo_id=$(jq -r '.id' "$PC_GH_ST/repos/octocat__pc-app/meta.json")
  jq -c 'del(.repositoryState, .repositoryId) | .steps |= map(if .name == "repository" then .state = "done" | .reason = null elif .name == "push" then .state = "failed" | .reason = "old" else . end)' \
    "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" || fail "could not restore legacy push fixture"
  rc=0
  out=$(pc_step_push_direct "$PA_BIN" "$PA_JOBS" "$PA_JOB_ID") || rc=$?
  [ "$rc" = 0 ] || fail "direct _pa_step_push should adopt legacy repo holding first commit (rc=$rc): $out"
  jq -e --arg id "$repo_id" '.repositoryState == "created" and .repositoryId == $id' "$st_file" >/dev/null \
    || fail "direct _pa_step_push should save repositoryState and repositoryId: $(cat "$st_file")"

  # Confirm project retry also succeeds from repository=done, push=failed with no repositoryState when first commit matches.
  jq -c 'del(.repositoryState, .repositoryId)' "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" \
    || fail "could not strip repositoryState before retry"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "legacy push matching retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e --arg id "$repo_id" '
    .state == "done" and .repositoryState == "created" and .repositoryId == $id
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "legacy push retry matching first commit should succeed: $PA_ST"

  # Confirm deleting the empty repo after a legacy push failure lets project retry recreate it and succeed.
  rm -rf "$PC_GH_ST/repos/octocat__pc-app"
  jq -c 'del(.repositoryState, .repositoryId) | .state = "failed" | .steps |= map(if .name == "push" then .state = "failed" | .reason = "old" else . end)' \
    "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" || fail "could not prepare deleted-repo legacy fixture"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "legacy push deleted-repo retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  new_id=$(jq -r '.repositoryId // ""' <<<"$PA_ST")
  jq -e --arg old "$repo_id" '
    .state == "done" and .repositoryState == "created" and (.repositoryId | type == "string" and length > 0 and . != $old)
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "legacy push retry after deleting repo should recreate and succeed (new_id=$new_id): $PA_ST"

  # Bug caught: retrying a legacy GitHub job after push and commit were already done re-ran repository and failed
  # because refs/heads/main already held a commit after the first commit.
  # Use setup's pack commit so HEAD still matches the state doctor must verify.
  git -C "$PC_DST" rev-parse --verify HEAD^ >/dev/null \
    && git -C "$PC_GH_ST/repos/octocat__pc-app/bare.git" fetch -q "$PC_DST" main:refs/heads/main \
    || fail "could not seed second commit onto stand-in bare repo"
  jq -c 'del(.repositoryState, .repositoryId) | .state = "failed" | .steps |= map(if .name == "doctor" then .state = "failed" | .reason = "old doctor fail" else .state = "done" | .reason = null end)' \
    "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" || fail "could not prepare post-push legacy fixture"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "legacy post-push retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '
    .state == "done" and has("repositoryState") == false and has("repositoryId") == false
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "legacy retry after push is done must skip repository and finish: $PA_ST"
}

# Bugs caught: the step filed the issue on a tracker that the pack got after setup, a failure after the filing lost its
# reason, `project retry` lost the recorded issue and filed a second one or did not hold the first, a retry with no
# record filed a second issue when the owner had closed and renamed the first, a retry took an older issue with
# a copied job id on a tracker that does not name the job's login, or a missing CLI of the default builder left the issue
# on that builder, or on the project's with no word of it.
t_projectcreateskeleton() {
  # shellcheck disable=SC2034 # set by helpers/projectadd.sh and helpers/projectcreate.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PC_DST PC_CTL PC_ISSUES
  local PATH=$PATH control pack group bare why='claude is not installed on this host (not on PATH)'
  pc_local_ready
  PATH=$(without claude) || fail "without claude gave no PATH"
  pack=$PC_DST/.conveyor/project.json
  cp "$pack" "$T/$CASE/pack.kept" && jq '.tracker = {type: "github"}' "$T/$CASE/pack.kept" > "$pack" || fail "could not change the tracker"
  pa_run_step skeleton
  [ "$PA_STEP_RC" != 0 ] && jq -e --arg m "$PA_CHANGED_MSG" '.steps[-1] | .state == "failed" and (.reason | startswith($m))' <<<"$PA_ST" >/dev/null \
    || fail "took the changed tracker (rc=$PA_STEP_RC): $PA_ST"
  [ ! -e "$G/filed" ] || fail "filed on the changed tracker: $(cat "$G/filed")"
  cp "$T/$CASE/pack.kept" "$pack" || fail "could not restore the pack"
  pc_local "$PC_DST" 'tracker_call create_issue "{\"title\":\"older\"}"' >/dev/null || fail "could not file the older issue"
  control=$(CONVEYOR_MAIN=$PC_DST bash "$X" state-dir)/control.json
  cp "$control" "$T/$CASE/control.kept" && echo '{' > "$control" || fail "could not damage the control record"
  pa_run_step skeleton
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and .skeletonIssue.ref == "#2" and .skeletonIssue.held == false
    and (.steps[-1] | .name == "skeleton" and .state == "failed" and (.reason | startswith("could not hold issue #2: conveyor: ")))' \
    <<<"$PA_ST" >/dev/null || fail "the failed hold is not in the job status (rc=$PA_STEP_RC): $PA_ST"
  cp "$T/$CASE/control.kept" "$control" || fail "could not restore the control record"
  # The owner took the job id out of the issue, so only the record that the failed hold saved leads the retry to it.
  pc_local "$PC_DST" 'tracker_call list_issues "{\"state\":\"all\"}"' | jq -ce '.[] | select(.number == 2) | {number, body}' > "$T/$CASE/body.kept" \
    && pc_local "$PC_DST" 'tracker_call edit_issue "{\"number\":2,\"body\":\"No job id.\"}"' >/dev/null || fail "could not take out the job id"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "the retry after the failed hold did not start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '.state == "done" and .skeletonIssue.number == 2 and .skeletonIssue.held == true and .steps[-1].heldCount == 1' <<<"$PA_ST" >/dev/null \
    || fail "project retry did not finish the failed hold: $PA_ST"
  pc_skeleton "$PC_DST"
  jq -e '.held == [2]' <<<"$PC_CTL" >/dev/null && jq -e 'length == 2' <<<"$PC_ISSUES" >/dev/null \
    || fail "project retry filed again or did not hold issue #2: $PC_CTL $PC_ISSUES"
  # The worst moment for a retry: the issue is filed but not recorded or held, the owner closed and renamed it, and
  # another member copied its job id to their older issue.
  cp "$T/$CASE/control.kept" "$control" || fail "could not restore the control record"
  pc_forget_skeleton "$PA_JOB_ID"
  pc_local "$PC_DST" 'tracker_call edit_issue "$(cat "'"$T/$CASE/body.kept"'")" && tracker_call close_issue "{\"number\":2}" && tracker_call edit_issue "{\"number\":2,\"title\":\"Skeleton\"}"
    tracker_call edit_issue "{\"number\":1,\"title\":\"Set up the project skeleton\",\"body\":\"Filed by Conveyor project job '"$PA_JOB_ID"'.\"}"' \
    >/dev/null || fail "could not change the issues"
  pa_run_step skeleton
  [ "$PA_STEP_RC" = 0 ] && jq -e --arg w "$why" '.skeletonIssue == {number: 2, ref: "#2", url: null, held: true, noBuilder: $w}
    and (.steps[-1] | .heldCount == 0 and (.lastLine | endswith("with no builder of its own: " + $w)))' <<<"$PA_ST" >/dev/null \
    || fail "retry (rc=$PA_STEP_RC): $PA_ST"
  pc_skeleton "$PC_DST"
  jq -e '.held == [2] and .cards == {}' <<<"$PC_CTL" >/dev/null || fail "wrong hold or builder: $PC_CTL"
  jq -e --arg w "$why" 'length == 2 and (.[] | select(.number == 2) | .body | startswith("Owner: before you release this issue, add what to build")
    and contains("This issue has no builder of its own: " + $w))' <<<"$PC_ISSUES" >/dev/null || fail "wrong issues: $PC_ISSUES"
  # Bug caught: the issue left out a file or setting that a later step needs, or asked for it with no Done-when line.
  jq -e '.[] | select(.number == 2) | .body | split("\n## ")
    | (map(select(startswith("What to build\n")))[0]) as $build
    | (map(select(startswith("Done when\n")))[0] | split("\n")) as $done
    | ["./.gitignore", "test.full", "./CLAUDE.md", "./AGENTS.md"] | map("`" + . + "`")
    | all(.[]; . as $n | ($build | contains($n)) and any($done[]; startswith("- " + $n)))' <<<"$PC_ISSUES" >/dev/null \
    || fail "the skeleton issue does not ask for .gitignore, test.full, CLAUDE.md and AGENTS.md, each with a Done-when line: $PC_ISSUES"
  # Bug caught: one bare name, such as the target of the AGENTS.md link, made release 1.68.0 refuse the whole issue.
  # The filing check's own parser reads the names; its named() now drops a name with no folder, which that release did not.
  bare=$(PYTHONPATH=$SRC python3 -S -c 'import json, sys
from pylib.foreman import plugin_issue
body = next(i["body"] for i in json.load(sys.stdin) if i["number"] == 2)
names = {p.rstrip(".") for p in plugin_issue.PATH.findall(body)}
print(*sorted(names & {".gitignore", "CLAUDE.md", "AGENTS.md"}))' <<<"$PC_ISSUES") || fail "could not read the file names in the skeleton issue"
  [ -z "$bare" ] || fail "the skeleton issue names a file without ./ before it: $bare: $PC_ISSUES"
  # Bug caught: the issue reached a default split threshold, so the split judge could turn the first card into several.
  jq -c '.[] | select(.number == 2)' <<<"$PC_ISSUES" > "$T/$CASE/skeleton.json" || fail "could not save the skeleton issue"
  group=$(pc_local "$PC_DST" 'for f in prompts issues slices modelpick followups; do . "$1/lib/$f.sh" || exit 1; done
    names && cardgroup "$(cat "'"$T/$CASE/skeleton.json"'")"') \
    || fail "could not read the size of the skeleton issue: $group"
  [[ $group == small\ * ]] || fail "the skeleton issue is not under the split thresholds: $group"
}

# Bugs caught: after the answer to the filing was lost, a retry filed a second issue or took a copy of the issue (its job
# id is public) for its own: an older issue under the job's login, or an outsider's. Or the step changed the builder of
# a project that does not use the default one.
t_projectcreateskeletoncopy() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS PC_CTL step
  pc_before_push "$CASE"
  for step in repository push setup; do
    pa_run_step "$step"
    [ "$PA_STEP_RC" = 0 ] || fail "$step step failed (rc=$PA_STEP_RC): $PA_ST"
  done
  (cd "$PC_DST" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN=$PC_DST bash "$X" control model claude claude-haiku-5-5 low) >/dev/null \
    || fail "could not set the project's builder"
  # GitHub files the job's issue, #101, but the answer is lost.
  printf '[{"number":90,"state":"open","body":"","author":{"login":"octocat"}}]\n' > "$G/issues"
  : > "$G/create-lost"
  pa_run_step skeleton
  [ "$PA_STEP_RC" != 0 ] && [ "$(wc -l < "$G/filed")" -eq 1 ] && jq -e '(has("skeletonIssue") | not) and (.steps[-1].reason | contains("504"))' \
    <<<"$PA_ST" >/dev/null || fail "the lost answer is not in the job status (rc=$PA_STEP_RC): $PA_ST"
  rm "$G/create-lost" || fail "could not let gh answer again"
  # Before the retry each other issue gets the job id: #150 is newer, #100 was filed just before #101, #90 was there
  # before the job listed the issues. The owner renamed #101.
  jq -n --arg b "Filed by Conveyor project job $PA_JOB_ID." '[[150, "mallory"], [101, "octocat"], [100, "mallory"], [90, "octocat"]]
    | map({number: .[0], title: (if .[0] == 101 then "Skeleton" else "Set up the project skeleton" end), body: $b, state: "open", author: {login: .[1]}})' > "$G/issues"
  pa_run_step skeleton
  [ "$PA_STEP_RC" = 0 ] && jq -e '.skeletonIssue.number == 101' <<<"$PA_ST" >/dev/null || fail "retry (rc=$PA_STEP_RC): $PA_ST"
  [ "$(wc -l < "$G/filed")" -eq 1 ] || fail "the retry filed again: $(cat "$G/filed")"
  PC_CTL=$(cd "$PC_DST" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN=$PC_DST bash "$X" control) || fail "could not read the control record"
  jq -e --slurpfile d "$SRC/lib/control-defaults.json" '(.held | index(101)) and (.held - [90, 100, 150] == .held) and .model.model == "claude-haiku-5-5" and .model.effort == "low"
    and .cards == {"101": {builder: ($d[0].model + {cli: "claude"})}}' <<<"$PC_CTL" >/dev/null || fail "wrong hold or builder: $PC_CTL"
}
