#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create --home github` tracker checks (Linear pairing and non-target GitHub trackers).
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
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  pc3_run_github "$PC3_ANS" same-app '{"type":"github","repo":"OctoCat/same-app"}'
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "github tracker matching planned repo should succeed: $PA_ST"
}

# Bug caught: --home github passed no planned remoteUrl for a Linear tracker, failing forge pairing outside a git checkout.
t_projectcreategithublinear() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID='' base=$CASE
  # shellcheck disable=SC2034 # LIN_PORT, LIN_PORT_FILE, LIN_LOG are set by lin_mock_start
  local LIN_PID='' LIN_PORT='' LIN_URL='' LIN_PORT_FILE='' LIN_LOG='' tok='lin_api_secret_gh_home'
  trap 'pa_stop_pid "${LIN_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pc3_setup_github
  LIN_EXPECT_AUTH="$tok" lin_mock_start "$T/$CASE/lin" "$T/$CASE/lin.log"
  printf '%s\n' "$tok" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set lin-gh \
    --type linear --method token --host "$LIN_URL" --token-stdin >/dev/null || fail "could not save linear authRef"
  pc3_run_github "$PC3_ANS" lin-gh-app "$(jq -cn --arg h "$LIN_URL" '{type:"linear",host:$h,team:"ENG",authRef:"lin-gh"}')"
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "linear tracker with --home github should pass forge pairing check: $PA_ST log=$(cat "$PA_JOBS/$PC3_ID.log" 2>/dev/null || :)"
}

# Bug caught: --home github rejected a valid cli GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthref() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-cli \
    --type github --method cli >/dev/null || fail "could not save cli github authRef"
  pc3_run_github "$PC3_ANS" cli-ref-app '{"type":"github","authRef":"my-gh-cli"}'
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "valid cli github authRef should pass check and succeed: $PA_ST log=$(cat "$PA_JOBS/$PC3_ID.log" 2>/dev/null || :)"
}

# Bug caught: --home github rejected a valid env GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthrefenv() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-env \
    --type github --method env --env-var PC_GH_ENV_TOK >/dev/null || fail "could not save env github authRef"
  pc3_run_github "$PC3_ANS" env-ref-app '{"type":"github","authRef":"my-gh-env"}' PC_GH_ENV_TOK=ghp_stub_env_tok_1234
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "valid env github authRef should pass check and succeed: $PA_ST log=$(cat "$PA_JOBS/$PC3_ID.log" 2>/dev/null || :)"
}

# Bug caught: --home github rejected a valid token GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthreftoken() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  printf '%s\n' "ghp_stub_saved_tok_5678" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-tok \
    --type github --method token --token-stdin >/dev/null || fail "could not save token github authRef"
  pc3_run_github "$PC3_ANS" tok-ref-app '{"type":"github","authRef":"my-gh-tok"}'
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "valid token github authRef should pass check and succeed: $PA_ST log=$(cat "$PA_JOBS/$PC3_ID.log" 2>/dev/null || :)"
}

# Bug caught: --home github accepted a GitHub authRef scoped to another host instead of failing in check.
t_projectcreategithubauthrefhost() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  local PA_HOST_F PA_HOST_EXISTED PA_HOST_SNAP
  pc3_setup_github
  printf '%s\n' "ghp_stub_other_host_9012" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set corp-gh-tok \
    --type github --method token --host github.example.com --token-stdin >/dev/null || fail "could not save scoped github authRef"
  pa_snap_host
  pc3_run_github "$PC3_ANS" wrong-host-ref-app '{"type":"github","authRef":"corp-gh-tok"}'
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("scoped to")))' \
    <<<"$PA_ST" >/dev/null || fail "github authRef scoped to another host should fail in check: $PA_ST"
  pa_assert_host_unchanged "wrong-host authRef failed check"
  [ ! -e "$T/$CASE/wrong-host-ref-app" ] && [ ! -e "$PC3_GH_ST/repos/octocat__wrong-host-ref-app" ] \
    || fail "refused wrong-host authRef tracker created folder or repo"
}

# Bug caught: interrupting after gh repo create succeeds and before the repository ID is saved let retry push to an
# unverified empty repository of the same name instead of stopping with the unfinished-create reason.
t_projectcreategithubinterrupted() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  touch "$PC3_GH_ST/fail-view-after-create-once"
  pc3_run_github "$PC3_ANS" interrupt-app ""
  jq -e '
    .state == "failed" and .repository == "octocat/interrupt-app" and .repositoryHost == "github.com"
    and .repositoryState == "creating" and ((.repositoryId // null) == null)
    and (.steps[] | select(.name == "repository") | .state == "failed")
    and (.steps[] | select(.name == "push") | .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "expected creating state without id after interrupted view: $PA_ST"
  [ -d "$PC3_GH_ST/repos/octocat__interrupt-app/bare.git" ] || fail "created repo should exist on stand-in GitHub"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "repository") | .state == "failed"
      and .reason == "The create of octocat/interrupt-app did not finish and a repository with that name exists. Delete it on github.com or choose another name, then retry.")
    and (.steps[] | select(.name == "push") | .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "retry should refuse existing empty repo when id was not saved: $PA_ST"
  [ ! -e "$PC3_GH_ST/push.log" ] || fail "retry pushed after interrupted create: $(cat "$PC3_GH_ST/push.log")"
  [ -d "$PC3_GH_ST/repos/octocat__interrupt-app/bare.git" ] || fail "retry must never delete the repository"

  # After the user deletes the unfinished repository on GitHub, retry creates a fresh one and finishes.
  rm -rf "$PC3_GH_ST/repos/octocat__interrupt-app"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "retry after delete failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e '.state == "done" and .repositoryState == "created" and (.repositoryId | type == "string" and length > 0)' \
    <<<"$PA_ST" >/dev/null || fail "retry after deleting unfinished repo should succeed: $PA_ST"
}

# Bug caught: replacing the created repository with an empty one of the same name and another ID let retry push
# to a repository this job did not create.
t_projectcreategithubwrongid() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID='' old_id='' new_id='' out='' rc=0
  pc3_setup_github
  touch "$PC3_GH_ST/fail-push-once"
  pc3_run_github "$PC3_ANS" wrong-id-app ""
  old_id=$(jq -r '.repositoryId // ""' <<<"$PA_ST")
  [ -n "$old_id" ] || fail "expected saved repositoryId after create: $PA_ST"
  jq -e '.state == "failed" and .repositoryState == "created" and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "expected failed push with created state: $PA_ST"

  rm -rf "$PC3_GH_ST/repos/octocat__wrong-id-app"
  pc_seed_github_repo "$PC3_GH_ST" "octocat/wrong-id-app" true
  new_id=$(jq -r '.id' "$PC3_GH_ST/repos/octocat__wrong-id-app/meta.json")
  [ "$new_id" != "$old_id" ] || fail "replacement repo unexpectedly reused id $old_id"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "push") | .state == "failed"
      and .reason == "octocat/wrong-id-app on github.com is not the repository this job created")
  ' <<<"$PA_ST" >/dev/null || fail "retry push should refuse replacement repo with another id: $PA_ST"
  [ ! -e "$PC3_GH_ST/push.log" ] || fail "retry pushed to repository with wrong id: $(cat "$PC3_GH_ST/push.log")"

  # Direct call: _pa_step_repository also refuses the replacement repository with the same message.
  out=$(pc_step_repo_direct "$PA_BIN" "$PA_JOBS" "$PC3_ID") || rc=$?
  [ "$rc" != 0 ] && [ "$out" = "octocat/wrong-id-app on github.com is not the repository this job created" ] \
    || fail "_pa_step_repository should refuse wrong id (rc=$rc): $out"
}

# Bug caught: making a private choice's repository public before the push let the job push private files to a
# public repository.
t_projectcreategithubvischanged() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  touch "$PC3_GH_ST/fail-push-once"
  pc3_run_github "$PC3_ANS" vis-app ""
  jq -e '.state == "failed" and .repositoryState == "created" and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "expected failed push on private repo: $PA_ST"

  jq -c '.isPrivate = false' "$PC3_GH_ST/repos/octocat__vis-app/meta.json" > "$PC3_GH_ST/repos/octocat__vis-app/meta.json.new" \
    && mv "$PC3_GH_ST/repos/octocat__vis-app/meta.json.new" "$PC3_GH_ST/repos/octocat__vis-app/meta.json" \
    || fail "could not flip stand-in repo to public"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "push") | .state == "failed"
      and .reason == "octocat/vis-app on github.com is public, not as you chose")
  ' <<<"$PA_ST" >/dev/null || fail "retry push should refuse repository made public: $PA_ST"
  [ ! -e "$PC3_GH_ST/push.log" ] || fail "retry pushed to public repository: $(cat "$PC3_GH_ST/push.log")"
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
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID='' st_file='' repo_id=''
  pc3_setup_github
  touch "$PC3_GH_ST/fail-view-after-create-once"
  pc3_run_github "$PC3_ANS" legacy-app ""
  st_file=$PA_JOBS/$PC3_ID.state.json
  # Simulate a state record written before repositoryState and repositoryId existed.
  jq -c 'del(.repositoryState, .repositoryId)' "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" \
    || fail "could not strip repositoryState from legacy state fixture"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "legacy empty retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "repository") | .state == "failed"
      and .reason == "The create of octocat/legacy-app did not finish and a repository with that name exists. Delete it on github.com or choose another name, then retry.")
  ' <<<"$PA_ST" >/dev/null || fail "legacy record without repositoryState should refuse empty repo: $PA_ST"
  [ ! -e "$PC3_GH_ST/push.log" ] || fail "legacy empty retry must not push: $(cat "$PC3_GH_ST/push.log")"

  # When the remote already holds this job's exact first commit with matching visibility, retry continues and saves the id.
  git -C "$PC3_GH_ST/repos/octocat__legacy-app/bare.git" fetch -q "$T/$CASE/legacy-app" main:refs/heads/main \
    || fail "could not seed job's first commit onto stand-in bare repo"
  repo_id=$(jq -r '.id' "$PC3_GH_ST/repos/octocat__legacy-app/meta.json")
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "legacy matching retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e --arg id "$repo_id" '
    .state == "done" and .repositoryState == "created" and .repositoryId == $id
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "legacy record matching first commit should succeed and save repositoryId: $PA_ST"
}

# Bug caught: a legacy state record with repository=done, push=failed, and no repositoryState was refused at push
# with "repository id is not recorded" even when the remote held this job's first commit, and deleting the empty repo
# could not unblock retry.
t_projectcreategithublegacypush() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID='' st_file='' repo_id='' new_id='' out='' rc=0
  local unfinished_msg="The create of octocat/legacy-push-app did not finish and a repository with that name exists. Delete it on github.com or choose another name, then retry."
  pc3_setup_github
  touch "$PC3_GH_ST/fail-push-once"
  pc3_run_github "$PC3_ANS" legacy-push-app ""
  st_file=$PA_JOBS/$PC3_ID.state.json
  jq -e '.state == "failed" and (.steps[] | select(.name == "repository") | .state == "done") and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "expected repository done and push failed: $PA_ST"

  # Strip repositoryState and repositoryId to simulate a pre-change job that failed at push.
  jq -c 'del(.repositoryState, .repositoryId)' "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" \
    || fail "could not strip repositoryState from legacy push fixture"

  # Direct push step refuses an empty legacy repo with the unfinished-create reason.
  out=$(pc_step_push_direct "$PA_BIN" "$PA_JOBS" "$PC3_ID") || rc=$?
  [ "$rc" != 0 ] && [ "$out" = "$unfinished_msg" ] \
    || fail "direct _pa_step_push should refuse empty legacy repo (rc=$rc): $out"
  [ ! -e "$PC3_GH_ST/push.log" ] || fail "direct legacy push must not push to empty repo: $(cat "$PC3_GH_ST/push.log")"

  # project retry also refuses the empty legacy repo with the same reason and pushes nothing.
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "legacy push empty retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e --arg msg "$unfinished_msg" '
    .state == "failed"
    and (.steps[] | select(.name == "repository") | .state == "failed" and .reason == $msg)
  ' <<<"$PA_ST" >/dev/null || fail "retry on empty legacy push record should give unfinished-create reason: $PA_ST"
  [ ! -e "$PC3_GH_ST/push.log" ] || fail "retry on empty legacy push record must not push: $(cat "$PC3_GH_ST/push.log")"

  # Restore repository=done, push=failed with no repositoryState/repositoryId, seed the job's first commit,
  # and confirm direct _pa_step_push adopts the repo and records its id.
  git -C "$PC3_GH_ST/repos/octocat__legacy-push-app/bare.git" fetch -q "$T/$CASE/legacy-push-app" main:refs/heads/main \
    || fail "could not seed job's first commit onto stand-in bare repo"
  repo_id=$(jq -r '.id' "$PC3_GH_ST/repos/octocat__legacy-push-app/meta.json")
  jq -c 'del(.repositoryState, .repositoryId) | .steps |= map(if .name == "repository" then .state = "done" | .reason = null elif .name == "push" then .state = "failed" | .reason = "old" else . end)' \
    "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" || fail "could not restore legacy push fixture"
  rc=0
  out=$(pc_step_push_direct "$PA_BIN" "$PA_JOBS" "$PC3_ID") || rc=$?
  [ "$rc" = 0 ] || fail "direct _pa_step_push should adopt legacy repo holding first commit (rc=$rc): $out"
  jq -e --arg id "$repo_id" '.repositoryState == "created" and .repositoryId == $id' "$st_file" >/dev/null \
    || fail "direct _pa_step_push should save repositoryState and repositoryId: $(cat "$st_file")"

  # Confirm project retry also succeeds from repository=done, push=failed with no repositoryState when first commit matches.
  jq -c 'del(.repositoryState, .repositoryId)' "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" \
    || fail "could not strip repositoryState before retry"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "legacy push matching retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e --arg id "$repo_id" '
    .state == "done" and .repositoryState == "created" and .repositoryId == $id
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "legacy push retry matching first commit should succeed: $PA_ST"

  # Confirm deleting the empty repo after a legacy push failure lets project retry recreate it and succeed.
  rm -rf "$PC3_GH_ST/repos/octocat__legacy-push-app"
  jq -c 'del(.repositoryState, .repositoryId) | .state = "failed" | .steps |= map(if .name == "push" then .state = "failed" | .reason = "old" else . end)' \
    "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" || fail "could not prepare deleted-repo legacy fixture"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "legacy push deleted-repo retry failed to start"
  pa_wait_terminal "$PC3_ID"
  new_id=$(jq -r '.repositoryId // ""' <<<"$PA_ST")
  jq -e --arg old "$repo_id" '
    .state == "done" and .repositoryState == "created" and (.repositoryId | type == "string" and length > 0 and . != $old)
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "legacy push retry after deleting repo should recreate and succeed (new_id=$new_id): $PA_ST"

  # Bug caught: retrying a legacy GitHub job after push and commit were already done re-ran repository and failed
  # because refs/heads/main already held a commit after the first commit.
  # Use setup's pack commit so HEAD still matches the state doctor must verify.
  git -C "$T/$CASE/legacy-push-app" rev-parse --verify HEAD^ >/dev/null \
    && git -C "$PC3_GH_ST/repos/octocat__legacy-push-app/bare.git" fetch -q "$T/$CASE/legacy-push-app" main:refs/heads/main \
    || fail "could not seed second commit onto stand-in bare repo"
  jq -c 'del(.repositoryState, .repositoryId) | .state = "failed" | .steps |= map(if .name == "doctor" then .state = "failed" | .reason = "old doctor fail" else .state = "done" | .reason = null end)' \
    "$st_file" > "$st_file.new" && mv "$st_file.new" "$st_file" || fail "could not prepare post-push legacy fixture"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PC3_ID" >/dev/null || fail "legacy post-push retry failed to start"
  pa_wait_terminal "$PC3_ID"
  jq -e '
    .state == "done" and has("repositoryState") == false and has("repositoryId") == false
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "legacy retry after push is done must skip repository and finish: $PA_ST"
}
