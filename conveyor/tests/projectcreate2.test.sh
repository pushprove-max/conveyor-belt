#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create` (issue #3961), part 2: non-empty URL refusal, default GitHub tracker
# checks, template starters, read-only retry targets, non-clone release lookup, and mkdir retry safety.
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

# Bug caught: project create --home <url> with no tracker skipped tracker check when signed out, and failed
# `gh repo view` in $PA_DIR with no repo name when signed in.
t_projectcreateurlnotracker() {
  # shellcheck disable=SC2034 # PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PA_CHK_OUT PA_CHK_RC PA_JOB_ID PA_STEP_RC PA_SPEC
  local bare dst ans push_log first_sha step
  pa_fresh_sample "$CASE"
  bare=$T/$CASE/empty-origin.git
  push_log=$T/$CASE/push.log
  dst=$T/$CASE/my-notracker-app
  ans=$T/$CASE/answers.json
  git init -q --bare -b main "$bare" || fail "could not init empty bare repository"
  pc_write_url_git_stub "$PA_BIN" "$bare" "$PA_URL" "$push_log"
  # stub: fail when signed out; when signed in, refuse repo view without a repo name and label list --limit 1 without --repo.
  cat > "$PA_BIN/gh" <<EOF
#!/usr/bin/env bash
if [ "\${STUB_GH_SIGNED_IN:-0}" != 1 ]; then
  echo "no oauth token found for github.com" >&2
  exit 1
fi
case "\${1:-} \${2:-}" in
  "auth token") echo "stub-gh-tok"; exit 0 ;;
  "repo view")
    [ "\${3:-}" = "example/sample" ] && { echo '{"nameWithOwner":"example/sample","visibility":"PRIVATE","isPrivate":true}'; exit 0; }
    echo "repo view requires repository name, got: \$*" >&2; exit 1 ;;
  "label list")
    case " \$* " in
      *" --limit 1 "*)
        case " \$* " in *" --repo example/sample "*) echo '[]'; exit 0 ;; esac
        echo "label list --limit 1 requires --repo example/sample, got: \$*" >&2; exit 1 ;;
    esac ;;
esac
exec ${G@Q}/gh "\$@"
EOF
  chmod +x "$PA_BIN/gh" || fail "could not chmod gh stub"
  jq -n '{
    setupArgs: [
      "--owner", "Dana",
      "--fast-lane", "no", "--research-lane", "no",
      "--survey", "no", "--pin"
    ]
  }' > "$ans"
  pa_check_create --name my-notracker-app --folder "$dst" --starter empty --home "$PA_URL" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"tracker could not be reached"* ]] \
    || fail "expected check to refuse unreachable default GitHub tracker before push (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$dst" ] || fail "target folder $dst should not be created when tracker check fails"
  [ ! -e "$push_log" ] || fail "nothing should be pushed when tracker check fails: $(cat "$push_log")"
  pc_validate_create --name my-notracker-app --folder "$dst" --starter empty --home "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" notracker-ok
  for step in check mkdir copy first-commit repository push; do
    STUB_GH_SIGNED_IN=1 pa_run_step "$step"
    [ "$PA_STEP_RC" = 0 ] || fail "signed-in url create without tracker failed at $step (rc=$PA_STEP_RC): $PA_ST"
  done
  first_sha=$(git -C "$dst" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$bare" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "first commit ($first_sha) is not on origin refs/heads/main"
}

# A retry must replace a partial read-only README and leave it writable.
t_projectcreatecopyro() {
  local dst=$T/$CASE/dst spec out rc
  trap 'chmod -R u+w "$T/$CASE" 2>/dev/null || :' EXIT
  mkdir -p "$dst" || fail "could not create retry fixture"
  printf '# Old partial README\n' > "$dst/README.md"
  chmod 444 "$dst/README.md" || fail "could not make prior destination file read-only"
  spec=$(jq -cn --arg d "$dst" '{targetDir: $d, starterKind: "builtin", starter: "empty", name: "demo"}')
  rc=0
  out=$(
    # shellcheck disable=SC1091 # loaded from $SRC
    . "$SRC/lib/projectadd.sh"
    _pa_step_copy "$spec" 2>&1
  ) || rc=$?
  [ "$rc" = 0 ] || fail "_pa_step_copy failed on 0444 retry target (rc $rc): $out"
  [ "$(cat "$dst/README.md")" = "# demo" ] || fail "_pa_step_copy did not replace prior 0444 README.md"
  [ -z "$(find "$dst" -type f ! -perm -200 -print)" ] \
    || fail "_pa_step_copy left non-owner-writable files in $dst: $(find "$dst" -type f ! -perm -200 -ls)"
}

# Bug caught: non-clone marketplace copy could not create a machine-only local project with failing gh because
# headof() did not fall back to _su_release_git() when gh was unavailable or unauthenticated; or its skeleton step
# failed as the release that the project follows has no lib/automations.sh and no heldopen(), after it filed and held the
# issue and before it said that the issue has no builder, as claude is not installed.
t_projectcreatenoclone() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC_CTL PC_ISSUES PATH=$PATH
  local encl copy plugin_src plugin_bare dst bare ans id rc first_sha ghlog why='claude is not installed on this host (not on PATH)'
  pa_fresh_sample "$CASE"
  PATH=$(without claude) || fail "without claude gave no PATH"
  encl=$T/$CASE/encl
  copy=$encl/cache/plugin
  plugin_src=$T/$CASE/plugin-src
  plugin_bare=$T/$CASE/plugin-origin.git
  ghlog=$T/$CASE/gh.log
  mkdir -p "$copy/.claude-plugin" "$copy/.claude/scripts" "$plugin_src" || fail "could not create marketplace copy dirs"
  copy_engine "$copy/conveyor" || fail "copy_engine failed"
  cp "$SRC/../.claude/scripts/requirements.txt" "$copy/.claude/scripts/requirements.txt" \
    || fail "could not copy Board requirements.txt"
  # The real release, with neither lib/automations.sh nor heldopen().
  git -C "$SRC/.." archive -o "$T/$CASE/release.tar" v1.68.0 -- . ':(exclude)conveyor/tests' \
    && tar -xf "$T/$CASE/release.tar" -C "$plugin_src" \
    || fail "could not read release v1.68.0 from this checkout: it needs the tag (git fetch origin tag v1.68.0)"
  jq -n '{name: "conveyor-belt", repository: "https://github.com/example/conveyor-belt"}' \
    > "$copy/.claude-plugin/plugin.json" || fail "could not write plugin manifest"
  cp "$copy/.claude-plugin/plugin.json" "$plugin_src/.claude-plugin/plugin.json" || fail "could not copy manifest"
  git -C "$plugin_src" init -q -b main && git -C "$plugin_src" add -A -f \
    && git -C "$plugin_src" commit -q -m "Release v1.68.0" \
    && git -C "$plugin_src" tag -a v1.68.0 -m "v1.68.0" \
    && git init -q --bare -b main "$plugin_bare" \
    && git -C "$plugin_src" push -q "$plugin_bare" main v1.68.0 \
    || fail "could not build tagged plugin bare repository"
  git config --global "url.file://$plugin_bare.insteadOf" "https://github.com/example/conveyor-belt" \
    || fail "could not configure git insteadOf for plugin repository"
  git -C "$encl" init -q -b main && git -C "$encl" add -A \
    && git -C "$encl" commit -q -m "Enclosing repo" || fail "could not init enclosing repo"
  # stub: fail every gh call so release lookup must fall back to git ls-remote tags via _su_release_git().
  cat > "$PA_BIN/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> ${ghlog@Q}
echo "stub gh fails on every call" >&2
exit 1
EOF
  chmod +x "$PA_BIN/gh" || fail "could not chmod failing gh stub"
  dst=$T/$CASE/noclone-app
  bare=$XDG_DATA_HOME/conveyor/repos/noclone-app.git
  ans=$T/$CASE/answers.json
  jq -n '{
    setupArgs: [
      "--owner", "Dana",
      "--fast-lane", "no", "--research-lane", "no",
      "--survey", "no"
    ]
  }' > "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$copy/conveyor/conveyor.sh" project create \
    --name noclone-app --folder "$dst" --starter empty --home local --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create from non-clone copy did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  # The default builder runs on claude, so doctor stops the job until the owner sets a builder that is installed.
  jq -e '.state == "failed" and (.steps[-2:] | map(.state) == ["failed", "waiting"])' <<<"$PA_ST" >/dev/null \
    || fail "create without claude should stop at doctor: $PA_ST"
  (cd "$dst" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN=$dst bash "$X" control model codex gpt-6.1-sol medium) >/dev/null \
    || fail "could not set the project's builder"
  PATH="$PA_BIN:$PATH" bash "$copy/conveyor/conveyor.sh" project retry "$id" >/dev/null || fail "project retry from the non-clone copy did not start"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "setup", "commit", "doctor", "skeleton"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "non-clone create should finish with failing gh via git tag fallback: $PA_ST"
  jq -e --arg w "$why" '.skeletonIssue.number == 1 and .skeletonIssue.held == true and .skeletonIssue.noBuilder == $w
    and (.steps[-1] | .heldCount == 1 and (.lastLine | endswith("with no builder of its own: " + $w)))' <<<"$PA_ST" >/dev/null \
    || fail "the skeleton step did not say what it filed: $PA_ST"
  pc_skeleton "$dst"
  jq -e '.held == [1] and .cards == {}' <<<"$PC_CTL" >/dev/null || fail "wrong hold or builder: $PC_CTL"
  jq -e --arg w "$why" 'length == 1 and (.[0].body | contains("This issue has no builder of its own: " + $w))' <<<"$PC_ISSUES" >/dev/null \
    || fail "wrong issues: $PC_ISSUES"
  grep -Fq "release v1.68.0, the newest release" "$PA_JOBS/$id.log" || fail "doctor missed the release found from tags"
  ! jq -e 'any(.setupArgs[]?; . == "--pin")' "$PA_JOBS/$id.job.json" >/dev/null \
    || fail "saved job unexpectedly injected --pin: $(cat "$PA_JOBS/$id.job.json")"
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"} and .defaultBranch == "main" and .plugin == {"follow":"releases"}' \
    "$dst/.conveyor/project.json" >/dev/null \
    || fail "non-clone project.json mismatch: $(cat "$dst/.conveyor/project.json")"
  first_sha=$(git -C "$dst" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$bare" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "first commit ($first_sha) is not on origin refs/heads/main"
}

pc_failed_mkdir() { # sets id and dst for retry
  local parent ans PA_SPEC PA_JOB_ID PA_STEP_RC
  pa_fresh_sample "$CASE"
  parent=$T/$CASE/parent
  dst=$parent/user-app
  # A regular file at the parent path fails mkdir -p even when tests run as root, while check sees dst absent.
  printf 'block\n' > "$parent" || fail "could not create blocking parent file"
  ans=$T/$CASE/answers.json
  jq -n '{setupArgs: ["--owner", "Dana"]}' > "$ans"
  pc_validate_create --name user-app --folder "$dst" --starter empty --home local --answers "$ans"
  pa_init_job "$PA_SPEC" failed-mkdir
  id=$PA_JOB_ID
  pa_run_step check && [ "$PA_STEP_RC" = 0 ] || fail "expected check done: $PA_ST"
  pa_run_step mkdir
  [ "$PA_STEP_RC" != 0 ] && jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "check") | .state == "done")
    and (.steps[] | select(.name == "mkdir") | .state == "failed")
  ' <<<"$PA_ST" >/dev/null || fail "expected check done and mkdir failed: $PA_ST"
  rm -f "$parent" || fail "could not unblock parent"
}

# Retry must not replace a retired starter with a README after an older worker passed check.
t_projectcreateretryretired() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST id dst job
  pc_failed_mkdir
  job=$PA_JOBS/$id.job.json
  jq '.starter = "node" | .safeStarter = "node" | .setupArgs = ["--product", "src/", "--test", "node --test"]' \
    "$job" > "$job.tmp" && mv "$job.tmp" "$job" || fail "could not restore old starter job"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "project retry failed to start"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and any(.steps[];
    .name == "copy" and .state == "failed" and (.reason | test("unsupported starter.*node.*empty.*address")))
  ' <<<"$PA_ST" >/dev/null || fail "retry did not refuse the retired starter: $PA_ST"
  [ ! -e "$dst/README.md" ] || fail "retry substituted the empty starter"
}

# Bug caught: retry after a failed mkdir skipped check and let copy/first-commit overwrite user files and push an
# existing repository instead of stopping because the target folder is no longer empty.
t_projectcreateretrydir() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local dst bare id reason
  pc_failed_mkdir
  bare=$XDG_DATA_HOME/conveyor/repos/user-app.git
  mkdir -p "$dst" \
    && printf '# User work\n' > "$dst/README.md" \
    && git -C "$dst" init -q -b main && git -C "$dst" add README.md \
    && git -C "$dst" commit -q -m "User commit" \
    || fail "could not seed user files in target folder"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "project retry failed to start"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "check") | .state == "done")
    and (.steps[] | select(.name == "mkdir") | .state == "failed")
    and all(.steps[] | select(.name == "copy" or .name == "first-commit" or .name == "repository" or .name == "push"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "retry should stop in mkdir on non-empty target folder: $PA_ST"
  reason=$(jq -r '.steps[] | select(.name == "mkdir") | .reason // ""' <<<"$PA_ST")
  grep -qF "is not empty" <<<"$reason" || fail "unexpected mkdir refusal reason: $reason"
  [ "$(cat "$dst/README.md")" = "# User work" ] || fail "retry overwrote user README.md"
  [ ! -e "$bare" ] || fail "retry created bare repository $bare despite non-empty target folder"
}

# stub: redirect template HTTPS ls-remote and clone calls to local bare repos while keeping real git behavior.
pc_write_tpl_git_stub() { # <bin_dir> <tpl_url> <tpl_bare> [empty_tpl_url] [empty_tpl_bare]
  local bin_dir=$1 tpl_url=$2 tpl_bare=$3 empty_url=${4:-} empty_bare=${5:-} real_git
  real_git=$(command -v git)
  cat > "$bin_dir/git" <<EOF
#!/usr/bin/env bash
REAL_GIT=${real_git@Q}
TPL_URL=${tpl_url@Q}
TPL_BARE=${tpl_bare@Q}
EMPTY_URL=${empty_url@Q}
EMPTY_BARE=${empty_bare@Q}
args=("\$@")
for ((i = 0; i < \${#args[@]}; i++)); do
  case "\${args[i]}" in
    ls-remote)
      last=\${args[\${#args[@]}-1]}
      if [ "\$last" = "\$TPL_URL" ]; then
        exec "\$REAL_GIT" ls-remote -- "\$TPL_BARE"
      elif [ -n "\$EMPTY_URL" ] && [ "\$last" = "\$EMPTY_URL" ]; then
        exec "\$REAL_GIT" ls-remote -- "\$EMPTY_BARE"
      fi
      break ;;
    clone)
      if [ "\${args[\${#args[@]}-2]}" = "\$TPL_URL" ]; then
        dst=\${args[\${#args[@]}-1]}
        exec "\$REAL_GIT" -c protocol.file.allow=always clone --depth 1 --single-branch -- "file://\$TPL_BARE" "\$dst"
      fi
      break ;;
  esac
done
exec "\$REAL_GIT" "\$@"
EOF
  chmod +x "$bin_dir/git" || fail "could not chmod template git stub"
}

# Build a 3-commit bare template repo (with a deleted file, executable script, symlink, and ignored tracked files),
# an empty bare template repo, and a git stub redirecting template HTTPS ls-remote/clone calls to them.
pc_setup_template_repos() { # <bin_dir> <tpl_src> <tpl_bare> <empty_tpl_bare> <tpl_url> <empty_tpl_url>
  local bin_dir=$1 tpl_src=$2 tpl_bare=$3 empty_tpl_bare=$4 tpl_url=$5 empty_tpl_url=$6
  mkdir -p "$tpl_src/src" "$tpl_src/test" "$tpl_src/scripts" "$tpl_src/dist" "$tpl_src/.vscode" || fail "could not create template source dirs"
  git -C "$tpl_src" init -q -b master || fail "could not init template source repo"
  printf '# Old README\n' > "$tpl_src/README.md"
  printf 'deleted in commit 2\n' > "$tpl_src/old-only.txt"
  git -C "$tpl_src" add -A && git -C "$tpl_src" commit -q -m "Template commit 1" || fail "template commit 1 failed"
  rm -f "$tpl_src/old-only.txt"
  printf '# Template App\n' > "$tpl_src/README.md"
  git -C "$tpl_src" add -A && git -C "$tpl_src" commit -q -m "Template commit 2" || fail "template commit 2 failed"
  printf 'node_modules/\ndist/\n' > "$tpl_src/.gitignore"
  printf 'export function greet() { return "hi"; }\n' > "$tpl_src/src/app.mjs"
  printf 'import assert from "node:assert/strict";\nimport { test } from "node:test";\nimport { greet } from "../src/app.mjs";\ntest("greet", () => assert.equal(greet(), "hi"));\n' > "$tpl_src/test/app.test.mjs"
  printf '#!/usr/bin/env bash\necho ok\n' > "$tpl_src/scripts/run.sh"
  chmod +x "$tpl_src/scripts/run.sh" || fail "could not chmod template script"
  ln -s README.md "$tpl_src/AGENTS.md" || fail "could not create template symlink"
  printf 'export const built = true;\n' > "$tpl_src/dist/app.js"
  printf '{}\n' > "$tpl_src/.vscode/settings.json"
  git -C "$tpl_src" add -A && git -C "$tpl_src" add -f dist/app.js .vscode/settings.json \
    && git -C "$tpl_src" commit -q -m "Template commit 3" || fail "template commit 3 failed"
  git init -q --bare -b master "$tpl_bare" && git -C "$tpl_src" push -q "$tpl_bare" master \
    && git -C "$tpl_bare" symbolic-ref HEAD refs/heads/master || fail "could not build template bare repo"
  git init -q --bare -b main "$empty_tpl_bare" || fail "could not build empty template bare repo"
  pc_write_tpl_git_stub "$bin_dir" "$tpl_url" "$tpl_bare" "$empty_tpl_url" "$empty_tpl_bare"
}

# Bug caught: project create rejected a template address starter, dropped tracked symlinks or ignored files,
# copied .git history or deleted files, left a temporary clone behind, accepted an empty template repository, or
# failed to reject invalid starter URLs.
t_projectcreatetemplate() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PA_CHK_OUT PA_CHK_RC
  local tpl_src tpl_bare empty_tpl_bare tpl_url empty_tpl_url tpl_shas dst empty_dst bare ans id rc err sha tree
  mkdir -p "$T/$CASE" && cp "$T/gitconfig" "$T/$CASE/gitconfig" || fail "could not copy gitconfig"
  export GIT_CONFIG_GLOBAL=$T/$CASE/gitconfig
  pa_fresh_sample "$CASE"
  printf '.vscode/\n' > "$T/$CASE/gitignore_global" || fail "could not write global gitignore"
  git config --global core.excludesFile "$T/$CASE/gitignore_global" || fail "could not set core.excludesFile"
  tpl_src=$T/$CASE/tpl-src
  tpl_bare=$T/$CASE/tpl.git
  empty_tpl_bare=$T/$CASE/empty-tpl.git
  tpl_url=https://github.com/example/template.git
  empty_tpl_url=https://github.com/example/empty-template.git
  dst=$T/$CASE/my-tpl-app
  empty_dst=$T/$CASE/my-empty-tpl-app
  bare=$XDG_DATA_HOME/conveyor/repos/my-tpl-app.git
  ans=$T/$CASE/answers.json
  err=$T/$CASE/usage.err
  pc_setup_template_repos "$PA_BIN" "$tpl_src" "$tpl_bare" "$empty_tpl_bare" "$tpl_url" "$empty_tpl_url"
  tpl_shas=$(git -C "$tpl_src" rev-list --all)
  [ "$(wc -l <<<"$tpl_shas" | tr -d ' ')" = 3 ] || fail "expected 3 template commits, got: $tpl_shas"
  # commitPack is false so HEAD keeps the single root commit created from the template.
  jq -n '{
    commitPack: false,
    setupArgs: [
      "--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no",
      "--spine", "no", "--survey", "no", "--pin"
    ]
  }' > "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name my-tpl-app --folder "$dst" --starter "$tpl_url" --home local --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create template failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "setup", "commit", "doctor"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "template create job did not finish cleanly: $PA_ST"
  for rel in .gitignore README.md src/app.mjs test/app.test.mjs scripts/run.sh dist/app.js .vscode/settings.json; do
    cmp -s "$tpl_src/$rel" "$dst/$rel" || fail "template file $rel missing or modified in $dst"
  done
  [ -L "$dst/AGENTS.md" ] && [ "$(readlink "$dst/AGENTS.md")" = README.md ] \
    || fail "template symlink AGENTS.md was not preserved in $dst"
  [[ "$(git -C "$dst" ls-tree HEAD AGENTS.md)" == 120000* ]] \
    || fail "AGENTS.md not committed as symlink in $dst: $(git -C "$dst" ls-tree HEAD AGENTS.md)"
  tree=$(git -C "$dst" ls-tree -r --name-only HEAD)
  for rel in dist/app.js .vscode/settings.json; do
    grep -qxF "$rel" <<<"$tree" \
      || fail "tracked ignored template file $rel missing from first commit in $dst"
  done
  [ -x "$dst/scripts/run.sh" ] || fail "scripts/run.sh lost executable bit"
  [ ! -e "$dst/old-only.txt" ] || fail "deleted file old-only.txt from template history appeared in $dst"
  [ "$(git -C "$dst" rev-list --count HEAD)" = 1 ] \
    || fail "expected exactly 1 commit in $dst, got $(git -C "$dst" rev-list --count HEAD)"
  [ "$(git -C "$bare" rev-list --count refs/heads/main)" = 1 ] \
    || fail "expected exactly 1 commit on origin refs/heads/main"
  [ "$(git -C "$dst" log --format=%s)" = "Initial commit" ] \
    || fail "unexpected commit subject in $dst: $(git -C "$dst" log --format=%s)"
  for sha in $tpl_shas; do
    ! git -C "$dst" cat-file -e "$sha" 2>/dev/null \
      || fail "template commit $sha was copied into $dst"
  done
  [ "$(git -C "$dst" remote get-url origin)" = "$bare" ] \
    || fail "origin should be $bare, got $(git -C "$dst" remote get-url origin)"
  [ -z "$(find "$PA_JOBS" -maxdepth 1 -name 'template.*' -print)" ] \
    || fail "temporary template clone leaked in $PA_JOBS"
  pa_check_create --name my-empty-tpl-app --folder "$empty_dst" --starter "$empty_tpl_url" --home local --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"is empty"* ]] \
    || fail "empty template should fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$empty_dst" ] || fail "empty template should not create $empty_dst"
  for bad_starter in "file:///tmp/tpl.git" "http://example.com/org/tpl.git" "https://user:pass${AT}github.com/example/tpl.git" "-bad" "$tpl_src"; do
    rc=0; bash "$SRC/conveyor.sh" project create \
      --name bad-tpl --folder "$T/$CASE/bad" --starter "$bad_starter" --home local --answers "$ans" >/dev/null 2>"$err" || rc=$?
    [ "$rc" = 2 ] && grep -qF "conveyor: project:" "$err" && ! grep -qF "Traceback" "$err" \
      || fail "invalid starter ($bad_starter) bad refusal: rc=$rc err=$(cat "$err")"
  done
}

# Build a template repo with a GitHub tracker in .conveyor/project.json and set PC_PACK_SPEC to its create spec.
pc_setup_template_pack() { # <name> <home> <dst> <bare> [source_url] -> sets PC_PACK_SPEC
  local name=$1 home=$2 dst=$3 bare=$4 source_url=${5:-}
  mkdir -p "$dst/.conveyor" "$dst/src" "$dst/test" "$PA_JOBS" || fail "could not create template pack fixture"
  printf 'export const ok = true;\n' > "$dst/src/app.mjs"
  printf 'import { test } from "node:test"; test("ok", () => {});\n' > "$dst/test/app.test.mjs"
  jq '.productPaths = ["src/"] | .test.command = "node --test" | .tracker = {"type":"github","repo":"example/template"}' \
    "$SRC/lib/test-pack.json" > "$dst/.conveyor/project.json" || fail "could not write template pack"
  git init -q --bare -b main "$bare" && git -C "$dst" init -q -b main && git -C "$dst" add -A \
    && git -C "$dst" commit -q -m "Initial commit" && git -C "$dst" remote add origin "$bare" \
    && git -C "$dst" push -q -u origin main && git -C "$dst" remote set-head origin main \
    || fail "could not init template pack repo"
  # shellcheck disable=SC2034 # read by caller after pc_setup_template_pack
  PC_PACK_SPEC=$(jq -cn --arg n "$name" --arg h "$home" --arg d "$dst" --arg r "$bare" --arg u "$source_url" '
    {
      kind: "create", home: $h, name: $n, targetDir: $d, tracker: null,
      setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "node --test",
        "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no", "--spine", "no", "--survey", "no", "--pin"]
    } + (if $u != "" then {source: $u} else {repoDir: $r} end)
  ') || fail "could not build template pack spec"
}

# Bug caught: _pa_step_setup omitted the local forge=none tracker file when answers.tracker was absent, so a
# template containing .conveyor/project.json kept its GitHub tracker (or defaulted to GitHub) on --home local.
t_projectcreatetemplatepack() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local dst bare PC_PACK_SPEC out rc
  mkdir -p "$T/$CASE" && cp "$T/gitconfig" "$T/$CASE/gitconfig" || fail "could not copy gitconfig"
  export GIT_CONFIG_GLOBAL=$T/$CASE/gitconfig
  pa_fresh_sample "$CASE"
  dst=$T/$CASE/tpl-pack-app
  bare=$T/$CASE/tpl-pack-app.git
  pc_setup_template_pack tpl-pack-app local "$dst" "$bare"
  # Saving the refused tracker under this job ID used to block retry after its removal.
  local -x PA_W_ID=template-pack
  PC_PACK_SPEC=$(jq --arg sha "$(git -C "$dst" rev-parse HEAD)" \
    '.starterKind = "template" | .reviewed = {commit: $sha, commands: true}' <<<"$PC_PACK_SPEC") || fail "could not mark template reviewed"
  printf '%s\n' "$PC_PACK_SPEC" > "$PA_JOBS/$PA_W_ID.job.json" || fail "could not save template job"
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_setup "$2"' _ "$D/conveyor" "$PC_PACK_SPEC" 2>&1) || rc=$?
  [ "$rc" != 0 ] && grep -qF "already has a tracker block that differs" <<<"$out" \
    && grep -qF "remove tracker from" <<<"$out" && grep -qF "project retry" <<<"$out" \
    && ! grep -qF "tracker-setup." <<<"$out" \
    || fail "expected _pa_step_setup to refuse template GitHub tracker on --home local with actionable text (rc=$rc): $out"
  jq -e '.tracker == {"type":"github","repo":"example/template"}' "$dst/.conveyor/project.json" >/dev/null \
    || fail "failed setup mutated template tracker"
  jq 'del(.tracker)' "$dst/.conveyor/project.json" > "$dst/.conveyor/project.json.new" \
    && mv "$dst/.conveyor/project.json.new" "$dst/.conveyor/project.json" || fail "could not drop template tracker"
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_setup "$2"' _ "$D/conveyor" "$PC_PACK_SPEC" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "expected _pa_step_setup to set local tracker when template pack omits tracker (rc=$rc): $out"
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"}' "$dst/.conveyor/project.json" >/dev/null \
    || fail "template pack without tracker did not get local forge=none: $(cat "$dst/.conveyor/project.json")"
}

# Bug caught: a template tracking a submodule (mode 160000) wrote partial files into the target folder and failed
# without naming a working step; retrying after updating the template must not write outside the target folder.
t_projectcreatetemplatesubmodule() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC
  local tpl_src tpl_bare sub_sha tpl_url outside dst ans reason
  pa_fresh_sample "$CASE"
  tpl_src=$T/$CASE/tpl-src
  tpl_bare=$T/$CASE/tpl.git
  tpl_url=https://github.com/example/tpl-sub.git
  outside=$T/$CASE/outside
  dst=$T/$CASE/app
  ans=$T/$CASE/answers.json
  mkdir -p "$tpl_src" "$outside" || fail "could not create submodule template fixture"
  printf 'keep\n' > "$outside/authorized_keys" || fail "could not seed outside sentinel"
  git -C "$tpl_src" init -q -b main || fail "could not init template source repo"
  printf '# Template\n' > "$tpl_src/README.md"
  ln -s "$outside" "$tpl_src/a" || fail "could not create template symlink"
  git -C "$tpl_src" add README.md a && git -C "$tpl_src" commit -q -m "Base" || fail "base commit failed"
  sub_sha=$(git -C "$tpl_src" rev-parse HEAD)
  git -C "$tpl_src" update-index --add --cacheinfo "160000,${sub_sha},vendor/lib" || fail "could not add gitlink"
  git -C "$tpl_src" commit -q -m "Add submodule" || fail "submodule commit failed"
  git init -q --bare -b main "$tpl_bare" && git -C "$tpl_src" push -q "$tpl_bare" main || fail "could not push template bare repo"
  pc_write_tpl_git_stub "$PA_BIN" "$tpl_url" "$tpl_bare"
  jq -n '{
    commitPack: false,
    setupArgs: [
      "--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no",
      "--spine", "no", "--survey", "no", "--pin"
    ]
  }' > "$ans"
  pc_validate_create --name sub-app --folder "$dst" --starter "$tpl_url" --home local --answers "$ans"
  pa_init_job "$PA_SPEC" sub-tpl
  pa_run_step check && [ "$PA_STEP_RC" = 0 ] && pa_run_step mkdir && [ "$PA_STEP_RC" = 0 ] || fail "submodule prep failed: $PA_ST"
  pa_run_step copy
  [ "$PA_STEP_RC" != 0 ] && jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "copy") | .state == "failed")
    and all(.steps[] | select(.name == "first-commit" or .name == "repository" or .name == "push"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "submodule template should fail in copy (rc=$PA_STEP_RC): $PA_ST"
  reason=$(jq -r '.steps[] | select(.name == "copy") | .reason // ""' <<<"$PA_ST")
  grep -qF "unsupported template entry vendor/lib (mode 160000)" <<<"$reason" \
    && grep -qF "project retry" <<<"$reason" \
    && grep -qF -- "--starter" <<<"$reason" \
    || fail "unexpected submodule refusal reason: $reason"
  [ -z "$(ls -A "$dst")" ] || fail "refused submodule template left files in $dst: $(ls -A "$dst")"
  [ "$(cat "$outside/authorized_keys")" = "keep" ] || fail "outside sentinel changed on refused submodule template"
  git -C "$tpl_src" rm -q --cached vendor/lib && git -C "$tpl_src" rm -q a \
    && mkdir -p "$tpl_src/a" "$tpl_src/src" "$tpl_src/test" \
    && printf 'evil\n' > "$tpl_src/a/authorized_keys" \
    && printf 'export const ok = true;\n' > "$tpl_src/src/app.mjs" \
    && printf 'import { test } from "node:test"; test("ok", () => {});\n' > "$tpl_src/test/app.test.mjs" \
    && git -C "$tpl_src" add -A && git -C "$tpl_src" commit -q -m "Remove submodule" \
    && git -C "$tpl_src" push -q "$tpl_bare" main || fail "could not update template repo"
  pa_run_step copy
  [ "$PA_STEP_RC" = 0 ] && jq -e '.steps[] | select(.name == "copy") | .state == "done" and .reason == null' <<<"$PA_ST" >/dev/null \
    || fail "retry after removing submodule did not finish cleanly (rc=$PA_STEP_RC): $PA_ST"
  [ "$(cat "$dst/a/authorized_keys")" = "evil" ] || fail "retried template file missing in $dst/a/authorized_keys"
  [ "$(cat "$outside/authorized_keys")" = "keep" ] || fail "outside sentinel was modified on retry"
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
  pc_write_tpl_git_stub "$PA_BIN" "$tpl_url" "$tpl_bare"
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

# Bug caught: _pa_step_setup only refused a template's tracker for --home local, letting --home <repository address>
# with no answers.tracker keep the template's GitHub tracker.
t_projectcreatetemplateurlpack() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local dst bare PC_PACK_SPEC out rc
  pa_fresh_sample "$CASE"
  dst=$T/$CASE/tpl-url-pack-app
  bare=$T/$CASE/tpl-url-pack-app.git
  pc_setup_template_pack tpl-url-pack-app url "$dst" "$bare" "https://github.com/example/new.git"
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_setup "$2"' _ "$D/conveyor" "$PC_PACK_SPEC" 2>&1) || rc=$?
  [ "$rc" != 0 ] && grep -qF "already has a tracker block" <<<"$out" \
    && grep -qF "remove tracker from" <<<"$out" && grep -qF "project retry" <<<"$out" \
    && ! grep -qF "tracker-setup." <<<"$out" \
    || fail "expected _pa_step_setup to refuse template tracker on --home <url> (rc=$rc): $out"
  jq -e '.tracker == {"type":"github","repo":"example/template"}' "$dst/.conveyor/project.json" >/dev/null \
    || fail "failed setup mutated template tracker"
  jq 'del(.tracker)' "$dst/.conveyor/project.json" > "$dst/.conveyor/project.json.new" \
    && mv "$dst/.conveyor/project.json.new" "$dst/.conveyor/project.json" || fail "could not drop template tracker"
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_setup "$2"' _ "$D/conveyor" "$PC_PACK_SPEC" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "expected _pa_step_setup to succeed after removing template tracker (rc=$rc): $out"
}
