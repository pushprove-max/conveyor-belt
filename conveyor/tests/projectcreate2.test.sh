#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create --home <url>` (issue #3961), part 2: empty repository address home,
# refusing non-empty repository addresses before push, and default GitHub tracker checks when no tracker is set.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"

# stub: wrap real git so ls-remote and push for <remote_url> hit <bare_repo> without mutating origin.
pc_write_url_git_stub() { # <bin_dir> <bare_repo> <remote_url> <push_log>
  local bin_dir=$1 bare=$2 remote_url=$3 push_log=$4 real_git
  real_git=$(command -v git)
  cat > "$bin_dir/git" <<EOF
#!/usr/bin/env bash
REAL_GIT=${real_git@Q}
BARE=${bare@Q}
REMOTE_URL=${remote_url@Q}
PUSH_LOG=${push_log@Q}
args=("\$@")
dir=''
for ((i = 0; i < \${#args[@]}; i++)); do
  case "\${args[i]}" in
    -c) ((i++)) ;;
    -C) dir=\${args[i+1]}; ((i++)) ;;
    ls-remote)
      if [ "\${args[\${#args[@]}-1]}" = "\$REMOTE_URL" ]; then
        if [ "\${PC_LS_WARN:-0}" = 1 ]; then
          echo "Warning: Permanently added 'github.com' (ED25519) to the list of known hosts." >&2
        fi
        exec "\$REAL_GIT" ls-remote -- "\$BARE"
      fi
      break ;;
    push)
      if [ -n "\$dir" ] && [ "\$(\$REAL_GIT -C "\$dir" remote get-url origin 2>/dev/null || :)" = "\$REMOTE_URL" ]; then
        printf '%s\n' "\$*" >> "\$PUSH_LOG"
        "\$REAL_GIT" -C "\$dir" push -q "\$BARE" main:refs/heads/main || exit \$?
        "\$REAL_GIT" -C "\$dir" update-ref refs/remotes/origin/main main || exit \$?
        "\$REAL_GIT" -C "\$dir" config branch.main.remote origin || exit \$?
        "\$REAL_GIT" -C "\$dir" config branch.main.merge refs/heads/main || exit \$?
        exit 0
      fi
      break ;;
  esac
done
exec "\$REAL_GIT" "\$@"
EOF
  chmod +x "$bin_dir/git" || fail "could not chmod url git stub"
}

# Bug caught: project create rejected an empty repository URL (or treated ls-remote stderr warnings as commits),
# failed to connect origin and push main, skipped credential saving for --token-stdin, or leaked the token.
t_projectcreateurl() {
  # shellcheck disable=SC2034 # PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local bare dst ans push_log tok='ghp_create_url_secret_777' id rc first_sha
  pa_fresh_sample "$CASE"
  bare=$T/$CASE/empty-origin.git
  push_log=$T/$CASE/push.log
  dst=$T/$CASE/my-url-app
  ans=$T/$CASE/answers.json
  git init -q --bare -b main "$bare" || fail "could not init empty bare repository"
  pc_write_url_git_stub "$PA_BIN" "$bare" "$PA_URL" "$push_log"
  jq -n '{
    setupArgs: [
      "--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no",
      "--spine", "no", "--survey", "no", "--pin"
    ],
    tracker: {type: "github", authRef: "gh-create"},
    authRef: {ref: "gh-create", type: "github", method: "token"}
  }' > "$ans"
  id=$(printf '%s\n' "$tok" | PC_LS_WARN=1 PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name my-url-app --folder "$dst" --starter node --home "$PA_URL" --answers "$ans" --token-stdin); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create url failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "credential", "setup", "commit", "doctor"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "url create job did not finish cleanly: $PA_ST"
  [ "$(git -C "$dst" remote get-url origin)" = "$PA_URL" ] \
    || fail "origin does not point to $PA_URL: $(git -C "$dst" remote get-url origin)"
  [ -s "$push_log" ] || fail "push did not target $PA_URL"
  first_sha=$(git -C "$dst" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$bare" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "first commit ($first_sha) is not on origin refs/heads/main"
  jq -e '.defaultBranch == "main" and .tracker.type == "github" and .tracker.authRef == "gh-create"' \
    "$dst/.conveyor/project.json" >/dev/null \
    || fail "project.json missing expected branch or tracker: $(cat "$dst/.conveyor/project.json")"
  PATH="$PA_BIN:$PATH" bash "$X" tracker auth list --json \
    | jq -e 'any(.[]; .ref == "gh-create" and .type == "github" and .method == "token")' >/dev/null \
    || fail "credential gh-create was not saved"
  pa_assert_no_token_leak "$tok"
}

# Bug caught: project create accepted a repository URL that already had commits or pushed to it before refusing.
t_projectcreateurlnonempty() {
  # shellcheck disable=SC2034 # PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local bare dst ans push_log before_refs id rc
  pa_fresh_sample "$CASE"
  bare=$T/$CASE/origin.git
  push_log=$T/$CASE/push.log
  dst=$T/$CASE/my-nonempty-app
  ans=$T/$CASE/answers.json
  before_refs=$(git -C "$bare" for-each-ref)
  [ -n "$before_refs" ] || fail "fixture origin.git unexpectedly empty"
  pc_write_url_git_stub "$PA_BIN" "$bare" "$PA_URL" "$push_log"
  jq -n '{
    setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "node --test"],
    tracker: {type: "local", storage: "state", forge: "none"}
  }' > "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name my-nonempty-app --folder "$dst" --starter node --home "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create nonempty did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("already has commits")))
    and all(.steps[] | select(.name != "check"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "nonempty repo should fail in check with later steps waiting: $PA_ST"
  [ ! -e "$dst" ] || fail "target folder $dst should not be created when remote has commits"
  [ ! -e "$push_log" ] || fail "nothing should be pushed to nonempty remote: $(cat "$push_log")"
  [ "$(git -C "$bare" for-each-ref)" = "$before_refs" ] || fail "nonempty remote refs changed"
}

# Bug caught: E2/E4 project create --home <url> with no tracker skipped tracker check when signed out, and failed
# `gh repo view` in $PA_DIR with no repo name when signed in.
t_projectcreateurlnotracker() {
  # shellcheck disable=SC2034 # PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local bare dst ans push_log id rc first_sha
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
      "--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no",
      "--spine", "no", "--survey", "no", "--pin"
    ]
  }' > "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name my-notracker-app --folder "$dst" --starter node --home "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create url without tracker did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("tracker could not be reached")))
    and all(.steps[] | select(.name != "check"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "E2: expected check to refuse unreachable default GitHub tracker before push: $PA_ST"
  [ ! -e "$dst" ] || fail "E2: target folder $dst should not be created when tracker check fails"
  [ ! -e "$push_log" ] || fail "E2: nothing should be pushed when tracker check fails: $(cat "$push_log")"
  id=$(STUB_GH_SIGNED_IN=1 PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name my-notracker-app --folder "$dst" --starter node --home "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "E4: signed-in project create url without tracker did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "E4: signed-in url create without tracker should finish cleanly: $PA_ST"
  first_sha=$(git -C "$dst" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$bare" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "E4: first commit ($first_sha) is not on origin refs/heads/main"
}

# stub: redirect template HTTPS ls-remote and clone calls to a single local bare repo while keeping real git behavior.
pc_write_tpl_git_stub() { # <bin_dir> <tpl_url> <tpl_bare>
  local bin_dir=$1 tpl_url=$2 tpl_bare=$3 real_git
  real_git=$(command -v git)
  cat > "$bin_dir/git" <<EOF
#!/usr/bin/env bash
REAL_GIT=${real_git@Q}
TPL_URL=${tpl_url@Q}
TPL_BARE=${tpl_bare@Q}
args=("\$@")
for ((i = 0; i < \${#args[@]}; i++)); do
  case "\${args[i]}" in
    ls-remote)
      if [ "\${args[\${#args[@]}-1]}" = "\$TPL_URL" ]; then
        exec "\$REAL_GIT" ls-remote -- "\$TPL_BARE"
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

# Bug caught: a template tracking a submodule (mode 160000) wrote partial files into the target folder and failed
# without naming a working step; retrying after updating the template must not write outside the target folder.
t_projectcreatetemplatesubmodule() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local tpl_src tpl_bare sub_sha tpl_url outside dst ans id rc reason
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
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name sub-app --folder "$dst" --starter "$tpl_url" --home local --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create submodule did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "copy") | .state == "failed")
    and all(.steps[] | select(.name == "first-commit" or .name == "repository" or .name == "push"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "submodule template should fail in copy: $PA_ST"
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
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "project retry failed to start"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "retry after removing submodule did not finish cleanly: $PA_ST"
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
}

# Bug caught: _pa_step_setup only refused a template's tracker for --home local, letting --home <repository address>
# with no answers.tracker keep the template's GitHub tracker.
t_projectcreatetemplateurlpack() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local dst bare spec out rc
  pa_fresh_sample "$CASE"
  dst=$T/$CASE/tpl-url-pack-app
  bare=$T/$CASE/tpl-url-pack-app.git
  mkdir -p "$dst/.conveyor" "$dst/src" "$dst/test" "$PA_JOBS" || fail "could not create url template pack fixture"
  printf 'export const ok = true;\n' > "$dst/src/app.mjs"
  printf 'import { test } from "node:test"; test("ok", () => {});\n' > "$dst/test/app.test.mjs"
  jq '.productPaths = ["src/"] | .test.command = "node --test" | .tracker = {"type":"github","repo":"example/template"}' \
    "$SRC/lib/test-pack.json" > "$dst/.conveyor/project.json" || fail "could not write template pack"
  git init -q --bare -b main "$bare" && git -C "$dst" init -q -b main && git -C "$dst" add -A \
    && git -C "$dst" commit -q -m "Initial commit" && git -C "$dst" remote add origin "$bare" \
    && git -C "$dst" push -q -u origin main && git -C "$dst" remote set-head origin main \
    || fail "could not init url template pack repo"
  spec=$(jq -cn --arg d "$dst" --arg u "https://github.com/example/new.git" '{
    kind: "create", home: "url", name: "tpl-url-pack-app", targetDir: $d, source: $u, tracker: null,
    setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no", "--spine", "no", "--survey", "no", "--pin"]
  }')
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_setup "$2"' _ "$SRC" "$spec" 2>&1) || rc=$?
  [ "$rc" != 0 ] && grep -qF "already has a tracker block" <<<"$out" \
    && grep -qF "remove tracker from" <<<"$out" && grep -qF "project retry" <<<"$out" \
    && ! grep -qF "tracker-setup." <<<"$out" \
    || fail "expected _pa_step_setup to refuse template tracker on --home <url> (rc=$rc): $out"
  jq -e '.tracker == {"type":"github","repo":"example/template"}' "$dst/.conveyor/project.json" >/dev/null \
    || fail "failed setup mutated template tracker"
  jq 'del(.tracker)' "$dst/.conveyor/project.json" > "$dst/.conveyor/project.json.new" \
    && mv "$dst/.conveyor/project.json.new" "$dst/.conveyor/project.json" || fail "could not drop template tracker"
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_setup "$2"' _ "$SRC" "$spec" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "expected _pa_step_setup to succeed after removing template tracker (rc=$rc): $out"
}
