#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create` (issue #3961), part 2: what a create must not write to: a repository with
# commits, a folder with the user's files, a template's own tracker, and a folder outside the project.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectcreate.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug caught: project create accepted a repository URL that already had commits or pushed to it before refusing.
t_projectcreateurlnonempty() {
  # shellcheck disable=SC2034 # PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC
  local bare dst ans push_log before_refs
  pa_fresh_sample "$CASE"
  bare=$T/$CASE/origin.git
  push_log=$T/$CASE/push.log
  dst=$T/$CASE/my-nonempty-app
  ans=$T/$CASE/answers.json
  before_refs=$(git -C "$bare" for-each-ref)
  [ -n "$before_refs" ] || fail "fixture origin.git unexpectedly empty"
  pc_write_url_git_stub "$PA_BIN" "$bare" "$PA_URL" "$push_log"
  jq -n '{
    setupArgs: ["--owner", "Dana"],
    tracker: {type: "local", storage: "state", forge: "none"}
  }' > "$ans"
  pa_check_create --name my-nonempty-app --folder "$dst" --starter empty --home "$PA_URL" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"already has commits"* ]] \
    || fail "nonempty repo should fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$dst" ] || fail "target folder $dst should not be created when remote has commits"
  [ ! -e "$push_log" ] || fail "nothing should be pushed to nonempty remote: $(cat "$push_log")"
  [ "$(git -C "$bare" for-each-ref)" = "$before_refs" ] || fail "nonempty remote refs changed"
}

# Bug caught: the check step does not run again on a retry, so a retry from mkdir took a target folder that the user had
# filled since, and the next steps could overwrite the user's files and push the user's repository.
t_projectcreateretrydir() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC dst=$T/$CASE/user-app ans=$T/$CASE/answers.json
  pa_fresh_sample "$CASE"
  jq -n '{setupArgs: ["--owner", "Dana"]}' > "$ans"
  pc_validate_create --name user-app --folder "$dst" --starter empty --home local --answers "$ans"
  pa_init_job "$PA_SPEC" pa-failed-mkdir
  pa_steps_done check
  mkdir -p "$dst" \
    && printf '# User work\n' > "$dst/README.md" \
    && git -C "$dst" init -q -b main && git -C "$dst" add README.md \
    && git -C "$dst" commit -q -m "User commit" \
    || fail "could not seed user files in target folder"
  # Only the retry's worker shows that no step after mkdir runs.
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "project retry failed to start"
  pa_wait_terminal "$PA_JOB_ID"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "mkdir") | .state == "failed" and (.reason | contains("is not empty")))
    and all(.steps[] | select(.name == "copy" or .name == "first-commit" or .name == "repository" or .name == "push"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "retry should stop in mkdir on non-empty target folder: $PA_ST"
  [ "$(cat "$dst/README.md")" = "# User work" ] || fail "retry overwrote user README.md"
  [ ! -e "$XDG_DATA_HOME/conveyor/repos/user-app.git" ] || fail "retry created a bare repository despite non-empty target folder"
}

# Bug caught: a new project from a template with a pack kept the template's GitHub tracker when the answers named none, for
# --home local or --home <repository address>, so Conveyor worked on the issues of the template's own repository.
t_projectcreatetemplatepack() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC home dst=$T/$CASE/app bare=$T/$CASE/app.git spec
  pa_fresh_sample "$CASE"
  mkdir -p "$dst/.conveyor" "$dst/src" || fail "could not create template pack fixture"
  printf 'export const ok = true;\n' > "$dst/src/app.mjs"
  jq '.productPaths = ["src/"] | .test.command = "node --test" | .tracker = {"type":"github","repo":"example/template"}' \
    "$SRC/lib/test-pack.json" > "$dst/.conveyor/project.json" || fail "could not write template pack"
  git init -q --bare -b main "$bare" && git -C "$dst" init -q -b main && git -C "$dst" add -A \
    && git -C "$dst" commit -q -m "Initial commit" && git -C "$dst" remote add origin "$bare" \
    && git -C "$dst" push -q -u origin main && git -C "$dst" remote set-head origin main \
    || fail "could not init template pack repo"
  for home in local url; do
    spec=$(jq -cn --arg h "$home" --arg d "$dst" --arg r "$bare" '{
      kind: "create", home: $h, name: "app", targetDir: $d, tracker: null, starterKind: "url",
      setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "node --test",
        "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no", "--spine", "no", "--survey", "no", "--pin"]
    } + (if $h == "url" then {source: "https://github.com/example/new.git"} else {repoDir: $r} end)') || fail "could not build spec"
    pa_init_job "$spec" "pa-template-$home"
    pa_run_step setup
    [ "$PA_STEP_RC" != 0 ] && jq -e '.steps[] | select(.name == "setup") | .reason | contains("already has a tracker block")' <<<"$PA_ST" >/dev/null \
      || fail "$home: setup took the template's tracker (rc=$PA_STEP_RC): $PA_ST"
    [ -z "$(git -C "$dst" status --porcelain -- .conveyor/project.json)" ] || fail "$home: failed setup changed the template's pack"
  done
}

# Bug caught: _pa_step_copy followed a symlink left in the target folder on retry and overwrote files outside the
# project folder instead of refusing.
t_projectcreatetemplatesymlinkretry() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local tpl_src tpl_bare tpl_url outside dst spec out rc
  pa_fresh_sample "$CASE"
  tpl_src=$T/$CASE/tpl-src
  tpl_bare=$T/$CASE/tpl.git
  tpl_url=https://github.com/example/tpl-link.git
  outside=$T/$CASE/outside
  dst=$T/$CASE/app
  mkdir -p "$tpl_src/a" "$outside" "$dst" "$PA_JOBS" || fail "could not create symlink retry fixture"
  printf 'keep\n' > "$outside/authorized_keys" || fail "could not seed outside sentinel"
  ln -s "$outside" "$dst/a" || fail "could not seed symlink in target folder"
  git -C "$tpl_src" init -q -b main || fail "could not init template source repo"
  printf 'evil\n' > "$tpl_src/a/authorized_keys"
  git -C "$tpl_src" add -A && git -C "$tpl_src" commit -q -m "Write under a" || fail "template commit failed"
  git init -q --bare -b main "$tpl_bare" && git -C "$tpl_src" push -q "$tpl_bare" main || fail "could not push template bare repo"
  pa_write_git_stub "$PA_BIN" "$tpl_bare" "$tpl_url" "$T/$CASE/tpl-clone.count"
  spec=$(jq -cn --arg d "$dst" --arg u "$tpl_url" '{targetDir: $d, starterKind: "url", starter: $u, safeStarter: $u}')
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; PA_DIR=$2; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_copy "$3"' _ "$SRC" "$PA_JOBS" "$spec" 2>&1) || rc=$?
  [ "$rc" != 0 ] && grep -qF "refusing to follow symlink a" <<<"$out" && grep -qF "project retry" <<<"$out" \
    || fail "expected _pa_step_copy to refuse symlink parent (rc=$rc): $out"
  [ "$(cat "$outside/authorized_keys")" = "keep" ] || fail "_pa_step_copy overwrote file outside target folder through symlink"
  # The chosen root may itself be a link. Only links below it can redirect a template entry.
  unlink "$dst/a" && ln -s "$dst" "$dst-link" || fail "could not prepare linked root"
  spec=$(jq -c --arg d "$dst-link" '.targetDir = $d' <<<"$spec")
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; PA_DIR=$2; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_copy "$3"' _ "$SRC" "$PA_JOBS" "$spec" 2>&1) \
    && [ -f "$dst/a/authorized_keys" ] || fail "copy rejected linked root: $out"
}
