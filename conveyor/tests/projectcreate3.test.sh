#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create --home github`: the login that its tracker names, the checks that stop a push to a
# repository that this job did not create, and the skeleton issue on a failure and a retry.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectcreate.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs caught: the check step took a saved login that is scoped to another host, which sends that host's token to GitHub, or
# a login that is not there; or it refused a good login of a kind (cli, env, token), as the planned repository is not there yet.
t_projectcreategithubauthref() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC gh_st=$T/$CASE/gh-state ans=$T/$CASE/answers.json
  local ref want login tok=ghp_stub_tok_1234
  pa_fresh_sample "$CASE"
  pc_write_github_stub "$PA_BIN" "$gh_st"
  while IFS='|' read -r ref want login; do
    if [ -n "$login" ]; then
      # shellcheck disable=SC2086 # the row's login arguments are words with no space in them
      printf '%s\n' "$tok" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set "$ref" --type github $login >/dev/null \
        || fail "$ref: could not save the login"
    fi
    jq -n --arg r "$ref" '{setupArgs: ["--owner", "Dana"], tracker: {type: "github", authRef: $r}}' > "$ans"
    PC_GH_ENV_TOK=$tok pa_check_create --name "$ref-app" --folder "$T/$CASE/$ref-app" --starter empty --home github --answers "$ans"
    if [ -z "$want" ]; then
      [ "$PA_CHK_RC" = 0 ] || fail "$ref: a good login should pass check (rc=$PA_CHK_RC): $PA_CHK_OUT"
    else
      [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"$want"* ]] || fail "$ref: login should fail in check with '$want' (rc=$PA_CHK_RC): $PA_CHK_OUT"
    fi
    [[ $PA_CHK_OUT != *"$tok"* ]] || fail "$ref: check printed the token: $PA_CHK_OUT"
    [ ! -e "$T/$CASE/$ref-app" ] && [ ! -e "$gh_st/repos/octocat__$ref-app" ] || fail "$ref: check created folder or repo"
  done <<'EOF'
my-cli||--method cli
my-env||--method env --env-var PC_GH_ENV_TOK
my-token||--method token --token-stdin
other-host|scoped to|--method token --host github.example.com --token-stdin
missing|tracker could not be reached|
EOF
}

# Bugs caught: after a create whose answer was lost, or in a job record from before the repository ID was saved, a retry
# pushed to an empty repository of the same name that it cannot know is its own.
t_projectcreategithubinterrupted() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS step
  local unfinished="The create of octocat/pc-app did not finish and a repository with that name exists. Delete it on github.com or choose another name, then retry."
  pc_before_push "$CASE"
  touch "$PC_GH_ST/fail-view-after-create-once"
  pa_run_step repository
  [ "$PA_STEP_RC" != 0 ] && jq -e '.repository == "octocat/pc-app" and .repositoryState == "creating" and ((.repositoryId // null) == null)' \
    <<<"$PA_ST" >/dev/null || fail "expected creating state without id after interrupted view (rc=$PA_STEP_RC): $PA_ST"
  [ -d "$PC_GH_ST/repos/octocat__pc-app/bare.git" ] || fail "created repo should exist on stand-in GitHub"
  for step in repository legacy-repository legacy-push; do
    [ "$step" = repository ] || pa_edit_json "$PA_JOBS/$PA_JOB_ID.state.json" 'del(.repositoryState, .repositoryId)'
    # A job that stopped at push has its origin.
    [ "$step" != legacy-push ] || git -C "$PC_DST" remote add origin https://github.com/octocat/pc-app.git || fail "could not add origin"
    pa_run_step "${step#legacy-}"
    [ "$PA_STEP_RC" != 0 ] && jq -e --arg s "${step#legacy-}" --arg m "$unfinished" '.steps[] | select(.name == $s) | .state == "failed" and .reason == $m' \
      <<<"$PA_ST" >/dev/null || fail "$step: retry should refuse an empty repo with no saved id (rc=$PA_STEP_RC): $PA_ST"
  done
  [ ! -e "$PC_GH_ST/push.log" ] || fail "retry pushed after interrupted create: $(cat "$PC_GH_ST/push.log")"
  [ -d "$PC_GH_ST/repos/octocat__pc-app/bare.git" ] || fail "retry must never delete the repository"
}

# Bug caught: replacing the created repository with an empty one of the same name and another ID let retry push
# to a repository this job did not create.
t_projectcreategithubwrongid() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_repo_created
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS old_id='' new_id='' step
  pc_repo_created "$CASE"
  old_id=$(jq -r '.repositoryId // ""' "$PA_JOBS/$PA_JOB_ID.state.json")
  [ -n "$old_id" ] || fail "the saved job has no repositoryId"
  rm -rf "$PC_GH_ST/repos/octocat__pc-app"
  pc_seed_github_repo "$PC_GH_ST" "octocat/pc-app" true
  new_id=$(jq -r '.id' "$PC_GH_ST/repos/octocat__pc-app/meta.json")
  [ "$new_id" != "$old_id" ] || fail "replacement repo unexpectedly reused id $old_id"
  for step in push repository; do
    pa_run_step "$step"
    [ "$PA_STEP_RC" != 0 ] && jq -e --arg s "$step" '.steps[] | select(.name == $s) | .state == "failed"
      and .reason == "octocat/pc-app on github.com is not the repository this job created"' <<<"$PA_ST" >/dev/null \
      || fail "$step should refuse replacement repo with another id (rc=$PA_STEP_RC): $PA_ST"
  done
  [ ! -e "$PC_GH_ST/push.log" ] || fail "retry pushed to repository with wrong id: $(cat "$PC_GH_ST/push.log")"
}

# Bug caught: making a private choice's repository public before the push let the job push private files to a public repository.
t_projectcreategithubvischanged() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_repo_created
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS
  pc_repo_created "$CASE"
  pa_edit_json "$PC_GH_ST/repos/octocat__pc-app/meta.json" '.isPrivate = false'
  pa_run_step push
  [ "$PA_STEP_RC" != 0 ] && jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "push") | .state == "failed"
      and .reason == "octocat/pc-app on github.com is public, not as you chose")
  ' <<<"$PA_ST" >/dev/null || fail "push should refuse repository made public (rc=$PA_STEP_RC): $PA_ST"
  [ ! -e "$PC_GH_ST/push.log" ] || fail "pushed to public repository: $(cat "$PC_GH_ST/push.log")"
}

# Bug caught: the commit step pushed the settings to a repository that took the name of the created one after the first push.
t_projectcreategithubsettings() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_after_setup
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS repo before
  pc_after_setup "$CASE"
  repo=$PC_GH_ST/repos/octocat__pc-app
  before=$(git -C "$repo/bare.git" rev-parse main) || fail "the saved stage has no first push"
  cp "$repo/meta.json" "$repo/original" && pa_edit_json "$repo/meta.json" '.id = "replacement"'
  pa_run_step commit
  [ "$PA_STEP_RC" != 0 ] && jq -e '.steps[] | select(.name == "commit") | .state == "failed" and (.reason | contains("not the repository this job created"))' \
    <<<"$PA_ST" >/dev/null && [ "$(git -C "$repo/bare.git" rev-parse main)" = "$before" ] \
    || fail "settings pushed to a replacement repo (rc=$PA_STEP_RC): $PA_ST"
  mv "$repo/original" "$repo/meta.json" || fail "restore repository id"
  pa_run_step commit
  [ "$PA_STEP_RC" = 0 ] && [ "$(git -C "$repo/bare.git" rev-parse main)" = "$(git -C "$PC_DST" rev-parse HEAD)" ] \
    && git -C "$repo/bare.git" cat-file -e main:.conveyor/project.json \
    || fail "retry did not push the settings commit to the job's own repository (rc=$PA_STEP_RC): $PA_ST"
}

# Bug caught: `project retry` of a job from before the repository ID was saved, which stopped after its push and commit,
# ran the repository step again, and that step refused the repository because it already holds the pack commit.
t_projectcreategithublegacydone() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_after_setup
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS
  pc_after_setup "$CASE"
  pa_run_step commit
  [ "$PA_STEP_RC" = 0 ] && [ "$(git -C "$PC_GH_ST/repos/octocat__pc-app/bare.git" rev-list --count main)" -gt 1 ] \
    || fail "the remote does not hold the pack commit (rc=$PA_STEP_RC): $PA_ST"
  # Only the retry's choice of steps is under test. doctor does not run: it fails on a host whose temp folder has a path
  # too long for the conveyor-term socket.
  pa_steps_done doctor skeleton
  pa_edit_json "$PA_JOBS/$PA_JOB_ID.state.json" 'del(.repositoryState, .repositoryId)'
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "project retry after the finished push did not start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '.state == "done" and (has("repositoryState") or has("repositoryId") | not) and all(.steps[]; .state == "done" and .reason == null)' \
    <<<"$PA_ST" >/dev/null || fail "project retry with push done and no saved repository ID did not finish: $PA_ST"
  [ "$(grep -cx '=== repository ===' "$PA_JOBS/$PA_JOB_ID.log")" = 1 ] || fail "project retry ran the finished repository step again"
}

# Bugs caught: the step filed the issue on a tracker that the pack got after setup, a failure after the filing lost its
# reason, `project retry` lost the recorded issue and filed a second one or did not hold the first, a retry with no
# record filed a second issue when the owner had closed and renamed the first, a retry took an older issue with
# a copied job id on a tracker that does not name the job's login, or a missing CLI of the default builder left the issue
# on that builder, or on the project's with no word of it.
t_projectcreateskeleton() {
  # shellcheck disable=SC2034 # set by helpers/projectadd.sh and helpers/projectcreate.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS PC_CTL PC_ISSUES
  local PATH=$PATH control pack why='claude is not installed on this host (not on PATH)'
  pc_local_ready "$CASE"
  PATH=$(without claude) || fail "without claude gave no PATH"
  pack=$PC_DST/.conveyor/project.json
  cp "$pack" "$T/$CASE/pack.kept" && pa_edit_json "$pack" '.tracker = {type: "github"}'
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
}

# Bugs caught: after the answer to the filing was lost, a retry filed a second issue or took a copy of the issue (its job
# id is public) for its own: an older issue under the job's login, or an outsider's. Or the step changed the builder of
# a project that does not use the default one.
t_projectcreateskeletoncopy() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_after_setup
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS PC_CTL
  pc_after_setup "$CASE"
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
