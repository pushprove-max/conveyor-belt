#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create` (issue #3961): one complete create with --home local, a GitHub retry that
# creates no second repository, and a failed step that deletes nothing.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectcreate.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug caught: machine-only `project create --home local` called gh, failed to push the starter's first commit to a
# bare repository in Conveyor's data folder, omitted forge=none, or could not land a card branch straight on main.
t_projectcreatelocal() {
  # shellcheck disable=SC2034 # PA_URL, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local ghlog dst bare first_sha ans id rc wt land_out bye_src options doctor PC_CTL PC_ISSUES PA_STEP_RC
  # Text that a shell, the fence of the body, the reader of dependencies or a retry would take for its own,
  # and two line breaks at its end that $() drops.
  local about=$'A "recipe" app in $(TypeScript)\n```\nDepends on: #1\n## Done when\n- \'x\'\nThis issue has no builder of its own: y\n\n'
  pa_fresh_sample "$CASE"
  ghlog=$T/$CASE/gh.log
  # stub: fail and log every gh call to prove machine-only project creation and landing never invoke gh.
  cat > "$PA_BIN/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> ${ghlog@Q}
echo "stub gh fails on every call" >&2
exit 1
EOF
  chmod +x "$PA_BIN/gh" || fail "could not chmod failing gh stub"
  dst=$T/$CASE/my-local-app
  bare=$XDG_DATA_HOME/conveyor/repos/my-local-app.git
  ans=$T/$CASE/answers.json
  options=$(PATH="$PA_BIN:$PATH" bash "$X" project options --json) || fail "could not read setup questions"
  rm -f "$ghlog"
  # Catch questions that need test settings or cannot create the advertised empty project.
  # A row with ifKey counts only when the user names an API key.
  jq -e '{setupArgs: [.questions[] | select(.ifKey == null) | .flag as $flag | $flag,
    (if $flag == "--owner" then "example"
     elif $flag == "--fast-lane" or $flag == "--research-lane" then "no"
     elif $flag == "--claude-key" or $flag == "--codex-key" then "none"
     else error("unexpected question: " + $flag) end)]}' <<<"$options" > "$ans" || fail "wrong questions: $options"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name my-local-app --folder "$dst" --starter empty --home local --answers "$ans" --about "$about"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create local failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "setup", "commit", "doctor", "skeleton"])
    and all(.steps[]; .state == "done" and .reason == null)
    and .skeletonIssue == {number: 1, ref: "#1", url: null, held: true, noBuilder: null}
    and ([.steps[-2:][].heldCount] == [0, 1])
  ' <<<"$PA_ST" >/dev/null || fail "local create job did not finish cleanly: $PA_ST"
  # A retry that finds the issue takes no line of the owner's text for the reason of a missing builder.
  pc_forget_skeleton "$id"
  pa_run_step skeleton "$id"
  [ "$PA_STEP_RC" = 0 ] && jq -e '.skeletonIssue | .number == 1 and .noBuilder == null' <<<"$PA_ST" >/dev/null \
    || fail "wrong issue on retry (rc=$PA_STEP_RC): $PA_ST"
  # The skeleton issue: held, on the default builder, waiting on no issue, each line of the owner's text kept.
  pc_skeleton "$dst"
  jq -e --slurpfile d "$SRC/lib/control-defaults.json" '.held == [1]
    and .cards == {"1": {builder: ($d[0].model + {cli: "claude"})}}' <<<"$PC_CTL" >/dev/null || fail "wrong hold or builder: $PC_CTL"
  jq -e --arg a "$about" 'length == 1 and .[0].title == "Set up the project skeleton" and .[0].waits == []
    and (.[0].body | endswith("\n````text\n> " + ($a | gsub("\n"; "\n> ")) + "\n````"))' <<<"$PC_ISSUES" >/dev/null || fail "wrong skeleton issue: $PC_ISSUES"
  [ ! -e "$ghlog" ] || fail "local project create invoked gh: $(cat "$ghlog")"
  [ "$(git -C "$bare" rev-parse --is-bare-repository 2>/dev/null)" = true ] \
    || fail "origin repository is missing or not bare: $bare"
  [ "$(git -C "$dst" remote get-url origin)" = "$bare" ] \
    || fail "origin does not point to $bare: $(git -C "$dst" remote get-url origin)"
  [ "$(git -C "$bare" symbolic-ref --short HEAD)" = main ] \
    || fail "bare origin default branch is not main: $(git -C "$bare" symbolic-ref --short HEAD)"
  first_sha=$(git -C "$dst" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$bare" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "first commit ($first_sha) is not on origin refs/heads/main"
  [ "$(git -C "$dst" ls-tree --name-only "$first_sha")" = README.md ] &&
    [ "$(git -C "$dst" show "$first_sha:README.md")" = "# my-local-app" ] || fail "wrong empty starter commit"
  jq -e '.test.command == "" and .productPaths == []' "$dst/.conveyor/project.json" >/dev/null || fail "expected no tests"
  doctor=$(cd "$dst" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN="$dst" bash "$X" doctor 2>&1) || fail "doctor: $doctor"
  [[ $doctor == *"no tests yet"* && $doctor != *"missing: test"* ]] || fail "doctor reported missing tests: $doctor"
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"} and .defaultBranch == "main" and (.plugin.commit | test("^[0-9a-f]{40}$"))' \
    "$dst/.conveyor/project.json" >/dev/null \
    || fail "project.json missing local tracker with forge=none or pinned plugin.commit: $(cat "$dst/.conveyor/project.json")"
  jq -e --arg m "$dst" 'any(.records[]; .repo == "my-local-app" and .main == $m)' "$PA_HOST" >/dev/null \
    || fail "missing host record for local project: $(cat "$PA_HOST")"
  # Land a card branch straight on main through locked land() with the failing gh still first on PATH.
  wt=$T/$CASE/card-wt
  git -C "$dst" worktree add -q -b card-local "$wt" main || fail "could not create card worktree"
  mkdir -p "$wt/src" || fail "could not create src"
  printf 'export function bye() { return "bye"; }\n' > "$wt/src/bye.mjs"
  git -C "$wt" add src/bye.mjs || fail "could not stage card change"
  rc=0
  land_out=$(
    cd "$dst" \
      && export PATH="$PA_BIN:$PATH" CONVEYOR_MAIN="$dst" CONVEYOR_CARDS="$T/$CASE/cards" \
      && mkdir -p "$CONVEYOR_CARDS" \
      && . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" \
      && names \
      && locked land c-local 0 "$wt" "Add bye helper" '{}' 2>&1
  ) || rc=$?
  [ "$rc" = 0 ] || fail "landing card branch on local main failed (rc $rc): $land_out"
  bye_src=$(git -C "$dst" show HEAD:src/bye.mjs)
  grep -qF 'export function bye()' <<<"$bye_src" \
    || fail "landed card change not present on local main: $bye_src"
  jq -e 'select(.card == "c-local" and .step == "landed" and .result == "ok")' \
    "$dst/conveyor/state/cards.jsonl" >/dev/null \
    || fail "cards.jsonl missing landed record for c-local"
  [ ! -e "$ghlog" ] || fail "landing on local project invoked gh: $(cat "$ghlog")"
  git -C "$dst" worktree remove --force "$wt" 2>/dev/null || :
}

# Bugs caught: a create with no --public made a public repository; a retry after a recorded create ran that step again, made
# a second repository or refused this job's own first commit, took a repository with other commits, or the check took a
# repository of the same name or made one after an error of GitHub.
t_projectcreategithubretry() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS PA_CHK_OUT PA_CHK_RC
  local foreign_src=$T/$CASE/foreign-src bare repo_id
  pc_before_push "$CASE"
  bare=$PC_GH_ST/repos/octocat__pc-app/bare.git
  touch "$PC_GH_ST/fail-push-once"
  pa_run_step repository
  [ "$PA_STEP_RC" = 0 ] || fail "repository step failed (rc=$PA_STEP_RC): $PA_ST"
  jq -e '.isPrivate == true' "${bare%/*}/meta.json" >/dev/null || fail "default GitHub repository was not private: $(cat "${bare%/*}/meta.json")"
  pa_run_step push
  [ "$PA_STEP_RC" != 0 ] && jq -e '.repositoryState == "created" and (.repositoryId | type == "string" and length > 0)' \
    <<<"$PA_ST" >/dev/null || fail "expected push failure with saved repository id (rc=$PA_STEP_RC): $PA_ST"
  repo_id=$(jq -r .repositoryId <<<"$PA_ST")
  # Only the retry's worker chooses which steps run again. The steps after push are not under test.
  pa_steps_done setup commit doctor skeleton
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "project retry after the failed push did not start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e --arg id "$repo_id" '.state == "done" and .repositoryState == "created" and .repositoryId == $id' <<<"$PA_ST" >/dev/null \
    || fail "project retry did not finish with the same repository: $PA_ST"
  [ "$(grep -cx '=== repository ===' "$PA_JOBS/$PA_JOB_ID.log")" = 1 ] || fail "project retry ran the finished repository step again"
  [ "$(git -C "$bare" rev-parse main)" = "$(git -C "$PC_DST" rev-parse HEAD)" ] || fail "the retry did not push the first commit"
  pa_run_step repository
  [ "$PA_STEP_RC" = 0 ] || fail "retry refused the job's own first commit (rc=$PA_STEP_RC): $PA_ST"
  [ "$(cat "$PC_GH_ST/create.count")" = 1 ] || fail "the retries made $(cat "$PC_GH_ST/create.count") repositories"

  mkdir -p "$foreign_src" && git -C "$foreign_src" init -q -b main \
    && printf 'foreign\n' > "$foreign_src/README.md" && git -C "$foreign_src" add -A \
    && git -C "$foreign_src" commit -q -m "Foreign commit" || fail "could not build foreign repo"
  git -C "$bare" fetch -q "$foreign_src" main:refs/heads/main --force \
    || fail "could not replace bare repo ref with foreign commit"
  pa_run_step repository
  [ "$PA_STEP_RC" != 0 ] && jq -e '.steps[] | select(.name == "repository") | .reason | contains("already has other commits")' <<<"$PA_ST" >/dev/null \
    || fail "retry should refuse foreign commits on recorded repo (rc=$PA_STEP_RC): $PA_ST"

  # Pre-existing repo of the same name is refused in check without touching folder or repo.
  pc_seed_github_repo "$PC_GH_ST" "octocat/pre-app" true "$foreign_src"
  pa_check_create --name pre-app --folder "$T/$CASE/pre-app" --starter empty --home github --answers "$PC_ANS"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"already exists"* ]] \
    || fail "pre-existing GitHub repo should fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$T/$CASE/pre-app" ] && [ -d "$PC_GH_ST/repos/octocat__pre-app/bare.git" ] \
    || fail "pre-existing repo check touched folder or deleted repo"

  # Non-404 error from gh repo view must stop without calling gh repo create.
  touch "$PC_GH_ST/view-fail"
  pa_check_create --name err-app --folder "$T/$CASE/err-app" --starter empty --home github --answers "$PC_ANS"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"HTTP 502"* ]] \
    || fail "non-404 repo view error should fail loudly (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$PC_GH_ST/repos/octocat__err-app" ] || fail "non-404 repo view error must not create a repository"
}

# Bug caught: a failure in mkdir, copy, first-commit, push, setup, commit, or doctor deleted the project folder or the
# created repository, or a failure in commit or doctor deleted the pack that setup wrote.
t_projectcreatefailsafe() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PC_GH_ST PC_DST PC_ANS
  local ro_parent=$T/$CASE/ro-parent copy_dst=$T/$CASE/fail-copy-app fc_dst=$T/$CASE/fail-fc-app bare pack first
  pc_repo_created "$CASE"
  bare=$PC_GH_ST/repos/octocat__pc-app/bare.git pack=$PC_DST/.conveyor/project.json

  run_step_expect_fail() { # <step> [text in the log]
    pa_run_step "$1"
    [ "$PA_STEP_RC" != 0 ] && jq -e --arg s "$1" '.state == "failed" and (.steps[] | select(.name == $s) | .state == "failed")' <<<"$PA_ST" >/dev/null \
      && { [ -z "${2-}" ] || grep -qF -- "$2" "$PA_JOBS/$PA_JOB_ID.log"; } \
      || fail "expected $1 failure ${2-} (rc=$PA_STEP_RC): $PA_ST $(tail -n 30 "$PA_JOBS/$PA_JOB_ID.log")"
  }
  pushed_kept() { # <step>
    [ -d "$PC_DST/.git" ] && [ -f "$PC_DST/README.md" ] && [ "$(git -C "$bare" rev-parse main)" = "$first" ] \
      || fail "$1 failure deleted or emptied project folder or created GitHub repository"
  }

  touch "$PC_GH_ST/fail-push-once"
  run_step_expect_fail push "stub push failure"
  [ -d "$PC_DST/.git" ] && [ -f "$PC_DST/README.md" ] && [ -d "$bare" ] \
    || fail "push failure deleted project folder or created repository"

  first=$(git -C "$PC_DST" rev-parse HEAD) && git -C "$bare" fetch -q "$PC_DST" main:refs/heads/main \
    && git -C "$PC_DST" update-ref refs/remotes/origin/main "$first" && git -C "$PC_DST" remote set-head origin main \
    || fail "could not prepare the pushed repository"
  pa_edit_json "$PA_JOBS/$PA_JOB_ID.job.json" '.setupArgs = ["--no-such-setup-flag"]'
  run_step_expect_fail setup "usage: conveyor.sh setup"
  pushed_kept setup

  mkdir -p "$PC_DST/.conveyor" && jq '.productPaths = [] | .test.command = ""' "$SRC/lib/test-pack.json" > "$pack" \
    && cp "$pack" "$T/$CASE/pack.kept" || fail "could not write the pack"
  touch "$PC_GH_ST/fail-pack-commit"
  run_step_expect_fail commit "stub pack commit failure"
  pushed_kept commit
  cmp -s "$T/$CASE/pack.kept" "$pack" || fail "commit failure deleted or changed the pack"

  git -C "$PC_DST" add .conveyor && git -C "$PC_DST" commit -q -m "Add the Conveyor pack" || fail "could not commit the pack"
  touch "$PC_GH_ST/fail-auth-status"
  run_step_expect_fail doctor "gh signed in"
  pushed_kept doctor
  cmp -s "$T/$CASE/pack.kept" "$pack" && git -C "$PC_DST" cat-file -e HEAD:.conveyor/project.json \
    || fail "doctor failure deleted or changed the pack"

  # A regular file as the parent fails mkdir -p even when tests run as root.
  printf 'block\n' > "$ro_parent" || fail "could not create blocking parent file"
  pc_validate_create --name fail-mkdir-app --folder "$ro_parent/app" --starter empty --home github --answers "$PC_ANS"
  pa_init_job "$PA_SPEC" fail-mkdir
  run_step_expect_fail mkdir
  [ "$(cat "$ro_parent")" = block ] && [ ! -e "$PC_GH_ST/repos/octocat__fail-mkdir-app" ] || fail "mkdir failure altered folders or repos"

  touch "$PC_GH_ST/fail-copy"
  mkdir "$copy_dst" "$fc_dst" || fail "could not create target folders"
  pc_validate_create --name fail-copy-app --folder "$copy_dst" --starter "https://github.com/example/fail-tpl.git" --home github --answers "$PC_ANS"
  pa_init_job "$PA_SPEC" fail-copy
  run_step_expect_fail copy
  [ -d "$copy_dst" ] && [ ! -e "$PC_GH_ST/repos/octocat__fail-copy-app" ] \
    || fail "copy failure deleted target folder or created repository"

  touch "$PC_GH_ST/fail-first-commit"
  printf '# starter\n' > "$fc_dst/README.md"
  pc_validate_create --name fail-fc-app --folder "$fc_dst" --starter empty --home github --answers "$PC_ANS"
  pa_init_job "$PA_SPEC" fail-fc
  run_step_expect_fail first-commit
  [ -d "$fc_dst/.git" ] && [ -f "$fc_dst/README.md" ] && [ ! -e "$PC_GH_ST/repos/octocat__fail-fc-app" ] \
    || fail "first-commit failure deleted project folder or starter files"
}
