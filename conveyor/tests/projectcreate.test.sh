#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create` (issue #3961): empty starter, `project options --json`, all three
# homes (local, url, github with private default and --public), idempotent GitHub retry, and failure safety.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectcreate.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug caught: `project options --json` missed the empty starter, reported GitHub as signed in when
# stand-in gh had no token, reported signed out when auth status failed while gh held a token, failed to report the
# signed-in account name (from auth status or api user), or accepted calls without --json.
t_projectoptions() {
  local nogit=$T/$CASE/nogit bin=$T/$CASE/bin err=$T/$CASE/opts.err home=$T/$CASE/home cfg=$T/$CASE/cfg data=$T/$CASE/data
  local out rc
  mkdir -p "$nogit" "$bin" "$home" "$cfg" "$data"
  # stub: simulates auth token plus signed-out, signed-in, failed auth status, and api user fallback modes.
  cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  "auth token")
    case "${STUB_GH_MODE:-out}" in
      out) echo "no oauth token found for github.com" >&2; exit 1 ;;
      in|api|status_fail) echo "stub-token"; exit 0 ;;
      *) echo "unknown STUB_GH_MODE=$STUB_GH_MODE" >&2; exit 2 ;;
    esac ;;
  "auth status")
    case "${STUB_GH_MODE:-out}" in
      out) echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2; exit 1 ;;
      in)
        printf 'github.com\n'
        printf '  ✓ Logged in to github.com account octocat (keyring)\n'
        printf '  - Active account: true\n'
        exit 0 ;;
      api) exit 0 ;;
      status_fail) echo "dial tcp: lookup api.github.com: no such host" >&2; exit 1 ;;
      *) echo "unknown STUB_GH_MODE=$STUB_GH_MODE" >&2; exit 2 ;;
    esac ;;
  "api user")
    [ "${STUB_GH_MODE:-}" = api ] && { echo "fallbackuser"; exit 0; }
    exit 1 ;;
esac
echo "unexpected stub gh call: $*" >&2
exit 2
EOF
  chmod +x "$bin/gh" || fail "could not chmod gh stub"

  run_opts() {
    local mode=$1
    shift
    : > "$err"
    rc=0
    out=$(cd "$nogit" && env -u CONVEYOR_MAIN -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN -u GH_HOST \
      HOME="$home" XDG_CONFIG_HOME="$cfg" XDG_DATA_HOME="$data" \
      STUB_GH_MODE="$mode" PATH="$bin:$PATH" bash "$SRC/conveyor.sh" project options "$@" 2>"$err") || rc=$?
  }

  run_opts out --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options signed-out failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["empty"] and .github == {installed: true, signedIn: false, account: null}' \
    <<<"$out" >/dev/null || fail "options signed-out JSON mismatch: $out"

  run_opts in --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options signed-in failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["empty"] and .github == {installed: true, signedIn: true, account: "octocat"}' \
    <<<"$out" >/dev/null || fail "options signed-in JSON mismatch: $out"

  run_opts status_fail --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options status_fail failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["empty"] and .github == {installed: true, signedIn: true, account: null}' \
    <<<"$out" >/dev/null || fail "options status_fail JSON mismatch: $out"

  run_opts api --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options api fallback failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["empty"] and .github == {installed: true, signedIn: true, account: "fallbackuser"}' \
    <<<"$out" >/dev/null || fail "options api fallback JSON mismatch: $out"

  run_opts out
  [ "$rc" = 2 ] && [ -z "$out" ] && grep -q -- '--json' "$err" \
    || fail "options without --json should exit 2: rc=$rc out=$out err=$(cat "$err")"
}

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

# Bug caught: project create rejected an empty repository URL (or treated ls-remote stderr warnings as commits),
# failed to connect origin and push main, skipped credential saving for --token-stdin, or leaked the token.
t_projectcreateurl() {
  # shellcheck disable=SC2034 # PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local bare dst ans push_log tok='ghp_create_url_secret_777' id rc first_sha
  pa_fresh_sample "$CASE"
  pc_write_github_stub "$PA_BIN" "$T/$CASE/gh-state"
  pc_seed_github_repo "$T/$CASE/gh-state" example/sample true
  bare=$T/$CASE/gh-state/repos/example__sample/bare.git
  push_log=$T/$CASE/push.log
  dst=$T/$CASE/my-url-app
  ans=$T/$CASE/answers.json
  pc_write_url_git_stub "$PA_BIN" "$bare" "$PA_URL" "$push_log"
  jq -n '{
    setupArgs: [
      "--owner", "Dana",
      "--fast-lane", "no", "--research-lane", "no",
      "--survey", "no", "--pin"
    ],
    tracker: {type: "github", authRef: "gh-create"},
    authRef: {ref: "gh-create", type: "github", method: "token"}
  }' > "$ans"
  id=$(printf '%s\n' "$tok" | PC_LS_WARN=1 PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name my-url-app --folder "$dst" --starter empty --home "$PA_URL" --answers "$ans" --token-stdin); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create url failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "credential", "setup", "commit", "doctor", "skeleton"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "url create job did not finish cleanly: $PA_ST"
  [ "$(git -C "$dst" remote get-url origin)" = "$PA_URL" ] \
    || fail "origin does not point to $PA_URL: $(git -C "$dst" remote get-url origin)"
  [ -s "$push_log" ] || fail "push did not target $PA_URL"
  first_sha=$(git -C "$dst" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$bare" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "first commit ($first_sha) is not on origin refs/heads/main"
  # Bug caught: with the push rule off, the job finished but a clone of the new project had no pack.
  jq -e '.rules.push == false' "$dst/conveyor/state/control.json" >/dev/null || fail "the new project's push rule is not off"
  [ "$(git -C "$bare" rev-parse main:.conveyor/project.json)" = "$(git -C "$dst" rev-parse HEAD:.conveyor/project.json)" ] \
    || fail "the remote's main does not have the pack: $PA_ST"
  jq -e '.defaultBranch == "main" and .tracker.type == "github" and .tracker.authRef == "gh-create"' \
    "$dst/.conveyor/project.json" >/dev/null \
    || fail "project.json missing expected branch or tracker: $(cat "$dst/.conveyor/project.json")"
  PATH="$PA_BIN:$PATH" bash "$X" tracker auth list --json \
    | jq -e 'any(.[]; .ref == "gh-create" and .type == "github" and .method == "token")' >/dev/null \
    || fail "credential gh-create was not saved"
  pa_assert_no_token_leak "$tok"
}

pc_setup_github() {
  pa_fresh_sample "$CASE"
  gh_st=$T/$CASE/gh-state
  ans=$T/$CASE/answers.json
  pc_write_github_stub "$PA_BIN" "$gh_st"
  jq -n '{
    setupArgs: [
      "--owner", "Dana",
      "--fast-lane", "no", "--research-lane", "no",
      "--survey", "no", "--pin"
    ]
  }' > "$ans"
}

# Saved pre-push create copies must not share a repository or job record.
t_projectcreatestageiso() {
  local base=$CASE PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PC_GH_ST PC_DST PC_ANS
  local dst_a gh_a jobs_a host_a id_a dst_b gh_b jobs_b host_b id_b jb sb hb
  pc_before_push "$base/a"
  dst_a=$PC_DST gh_a=$PC_GH_ST jobs_a=$PA_JOBS host_a=$PA_HOST id_a=$PA_JOB_ID
  pc_before_push "$base/b"
  dst_b=$PC_DST gh_b=$PC_GH_ST jobs_b=$PA_JOBS host_b=$PA_HOST id_b=$PA_JOB_ID
  export CASE=$base
  [ "$dst_a" != "$dst_b" ] && [ "$gh_a" != "$gh_b" ] && [ "$jobs_a" != "$jobs_b" ] && [ "$host_a" != "$host_b" ] \
    || fail "copies shared path(s)"
  jq -e --arg m "$dst_a" '.targetDir == $m' "$jobs_a/$id_a.job.json" >/dev/null \
    && jq -e --arg m "$dst_b" '.targetDir == $m' "$jobs_b/$id_b.job.json" >/dev/null \
    && jq -e --arg m "$dst_a" '.targetDir == $m and any(.steps[]; .name == "first-commit" and .state == "done") and any(.steps[]; .name == "repository" and .state == "waiting")' "$jobs_a/$id_a.state.json" >/dev/null \
    && jq -e --arg m "$dst_b" '.targetDir == $m and any(.steps[]; .name == "first-commit" and .state == "done") and any(.steps[]; .name == "repository" and .state == "waiting")' "$jobs_b/$id_b.state.json" >/dev/null \
    || fail "job records do not point to their own copy"
  jb=$T/$base/jb sb=$T/$base/sb hb=$T/$base/hb
  cp -- "$jobs_b/$id_b.job.json" "$jb" && cp -- "$jobs_b/$id_b.state.json" "$sb" && cp -- "$dst_b/README.md" "$hb" \
    || fail "snapshot copy B"
  printf 'mutated\n' >> "$dst_a/README.md" && : > "$gh_a/repos/only-in-a"
  jq '.state = "failed"' "$jobs_a/$id_a.state.json" > "$jobs_a/$id_a.state.json.tmp" && mv "$jobs_a/$id_a.state.json.tmp" "$jobs_a/$id_a.state.json"
  cmp -s -- "$jb" "$jobs_b/$id_b.job.json" && cmp -s -- "$sb" "$jobs_b/$id_b.state.json" \
    && cmp -s -- "$hb" "$dst_b/README.md" && [ ! -e "$gh_b/repos/only-in-a" ] \
    || fail "mutating copy A changed copy B"
}

# Bug caught: signed-out creation prompted for login or omitted the login command.
t_projectcreategithubsignedout() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC gh_st ans out_dst=$T/$CASE/gh-out-app
  pc_setup_github
  STUB_GH_SIGNED_IN=0 pa_check_create \
    --name gh-out-app --folder "$out_dst" --starter empty --home github --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && grep -qF "conveyor login gh" <<<"$PA_CHK_OUT" \
    || fail "signed-out reason must name conveyor login gh (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$out_dst" ] && [ ! -e "$gh_st/repos/octocat__gh-out-app" ] \
    || fail "signed-out failure must not create folder or repository"
  ! grep -qF "auth login" "$gh_st/gh.log" || fail "project create prompted gh auth login"
  ! grep -q '^prompt_disabled= ' "$gh_st/gh.log" || fail "gh was called without GH_PROMPT_DISABLED=1: $(cat "$gh_st/gh.log")"
}

# Bug caught: creation made a public repo by default or failed to push main.
t_projectcreategithub() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST gh_st ans id rc first_sha bare priv_dst=$T/$CASE/gh-priv-app
  pc_setup_github
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name gh-priv-app --folder "$priv_dst" --starter empty --home github --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "private github create failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done" and .repository == "octocat/gh-priv-app" and .repositoryHost == "github.com"
    and .skeletonIssue.ref == "#101" and .skeletonIssue.url == "https://github.com/octocat/gh-priv-app/issues/101"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "setup", "commit", "doctor", "skeleton"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "private github create did not finish cleanly: $PA_ST"
  jq -e '.isPrivate == true and .nameWithOwner == "octocat/gh-priv-app"' "$gh_st/repos/octocat__gh-priv-app/meta.json" >/dev/null \
    || fail "default GitHub repository was not private: $(cat "$gh_st/repos/octocat__gh-priv-app/meta.json")"
  bare=$gh_st/repos/octocat__gh-priv-app/bare.git
  [ "$(git -C "$priv_dst" remote get-url origin)" = "https://github.com/octocat/gh-priv-app.git" ] \
    || fail "origin URL mismatch: $(git -C "$priv_dst" remote get-url origin)"
  grep -qF 'prompt_disabled=1 url=https://github.com/octocat/gh-priv-app.git' "$gh_st/push.log" \
    && grep -qF 'credential.https://github.com.helper=!gh auth git-credential' "$gh_st/push.log" \
    && grep -qF 'credential.https://github.com.helper= ' "$gh_st/push.log" \
    || fail "HTTPS GitHub push did not pass gh credential helper and GH_PROMPT_DISABLED=1: $(cat "$gh_st/push.log")"
  first_sha=$(git -C "$priv_dst" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$bare" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "first commit ($first_sha) is not on GitHub origin refs/heads/main"
  jq -e '.defaultBranch == "main" and ((.tracker.type // "github") == "github")' "$priv_dst/.conveyor/project.json" >/dev/null \
    || fail "project.json missing expected branch/tracker: $(cat "$priv_dst/.conveyor/project.json")"
  ! grep -q '^prompt_disabled= ' "$gh_st/gh.log" || fail "gh was called without GH_PROMPT_DISABLED=1: $(cat "$gh_st/gh.log")"
}

# Bug caught: creation ignored --public.
t_projectcreategithubpublic() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PC_GH_ST PC_DST PC_ANS
  pc_before_push "$CASE"
  pc_validate_create --name pc-app --folder "$PC_DST" --starter empty --home github --public --answers "$PC_ANS"
  printf '%s\n' "$PA_SPEC" > "$PA_JOBS/$PA_JOB_ID.job.json" || fail "could not save public job spec"
  pa_run_step repository
  [ "$PA_STEP_RC" = 0 ] && jq -e '.repository == "octocat/pc-app" and (.steps[] | select(.name == "repository") | .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "public github repository step failed (rc=$PA_STEP_RC): $PA_ST"
  jq -e '.isPrivate == false' "$PC_GH_ST/repos/octocat__pc-app/meta.json" >/dev/null \
    || fail "--public repository was not public: $(cat "$PC_GH_ST/repos/octocat__pc-app/meta.json")"
  ! grep -q '^prompt_disabled= ' "$PC_GH_ST/gh.log" || fail "gh was called without GH_PROMPT_DISABLED=1: $(cat "$PC_GH_ST/gh.log")"
}

# Bug caught: GitHub home ignored gh's SSH git_protocol and forced an https origin on create and retry.
t_projectcreategithubssh() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pc_before_push
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PC_GH_ST PC_DST PC_ANS
  pc_before_push "$CASE"
  touch "$PC_GH_ST/fail-push-once"
  STUB_GH_PROTOCOL=ssh pa_run_step repository
  [ "$PA_STEP_RC" = 0 ] || fail "ssh repository step failed (rc=$PA_STEP_RC): $PA_ST"
  STUB_GH_PROTOCOL=ssh pa_run_step push
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and .source == "git@github.com:octocat/pc-app.git" and .repositoryState == "created" and (.repositoryId | type == "string" and length > 0) and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "ssh create should record SSH source and repository id on push failure (rc=$PA_STEP_RC): $PA_ST"
  STUB_GH_PROTOCOL=ssh pa_run_step repository && [ "$PA_STEP_RC" = 0 ] \
    && STUB_GH_PROTOCOL=ssh pa_run_step push && [ "$PA_STEP_RC" = 0 ] \
    || fail "ssh retry steps failed (rc=$PA_STEP_RC): $PA_ST"
  jq -e '.source == "git@github.com:octocat/pc-app.git" and (.steps[] | select(.name == "push") | .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "ssh retry did not finish cleanly with SSH origin: $PA_ST"
  [ "$(git -C "$PC_DST" remote get-url origin)" = "git@github.com:octocat/pc-app.git" ] \
    || fail "ssh origin URL mismatch: $(git -C "$PC_DST" remote get-url origin)"
  grep -qF 'url=git@github.com:octocat/pc-app.git' "$PC_GH_ST/push.log" \
    || fail "ssh push did not target SSH origin: $(cat "$PC_GH_ST/push.log")"
  ! grep -q 'url=git@github.com:octocat/pc-app.git.*credential\.' "$PC_GH_ST/push.log" \
    || fail "ssh push should not attach HTTPS credential helper: $(cat "$PC_GH_ST/push.log")"
}

# Bug caught: retry after an unfinished GitHub repo create reused an empty repo of the same name, retry after
# a recorded create created a second repo or refused its own first commit, or a non-404 view error created a repo.
t_projectcreategithubretry() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local gh_st ans dst ok_dst pre_dst foreign_src id ok_id rc out repo_cnt
  pa_fresh_sample "$CASE"
  gh_st=$T/$CASE/gh-state
  ans=$T/$CASE/answers.json
  dst=$T/$CASE/retry-app
  ok_dst=$T/$CASE/retry-ok-app
  pre_dst=$T/$CASE/pre-app
  foreign_src=$T/$CASE/foreign-src
  pc_write_github_stub "$PA_BIN" "$gh_st"
  jq -n '{
    setupArgs: [
      "--owner", "Dana",
      "--fast-lane", "no", "--research-lane", "no",
      "--survey", "no", "--pin"
    ]
  }' > "$ans"

  # Create exited nonzero after creating the repo, so repositoryState stays "creating" with no repositoryId.
  touch "$gh_st/fail-after-create-once"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name retry-app --folder "$dst" --starter empty --home github --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "github retry create did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed" and .repository == "octocat/retry-app" and .repositoryHost == "github.com"
    and .repositoryState == "creating" and ((.repositoryId // null) == null)
    and (.steps[] | select(.name == "repository") | .state == "failed")
    and all(.steps[] | select(.name == "push" or .name == "setup" or .name == "commit" or .name == "doctor"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "expected repository step failed with creating state and no id: $PA_ST"
  [ -d "$gh_st/repos/octocat__retry-app/bare.git" ] || fail "stand-in GitHub repo was not kept after failure"

  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "project retry failed to start"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "repository") | .state == "failed"
      and .reason == "The create of octocat/retry-app did not finish and a repository with that name exists. Delete it on github.com or choose another name, then retry.")
    and all(.steps[] | select(.name == "push"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "retry must refuse empty repo after unfinished create: $PA_ST"
  [ ! -e "$gh_st/push.log" ] || fail "retry after unfinished create must not push: $(cat "$gh_st/push.log")"
  [ -d "$gh_st/repos/octocat__retry-app/bare.git" ] || fail "retry must not delete existing repository"

  # Saved repositoryId after create lets retry reuse the repo without creating a second one.
  touch "$gh_st/fail-push-once"
  ok_id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name retry-ok-app --folder "$ok_dst" --starter empty --home github --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $ok_id == pa-* ]] || fail "github retry-ok create did not start: rc=$rc id=$ok_id"
  pa_wait_terminal "$ok_id"
  jq -e '.state == "failed" and .repositoryState == "created" and (.repositoryId | type == "string" and length > 0) and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "expected push failure with saved repository id: $PA_ST"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$ok_id" >/dev/null || fail "retry-ok retry failed to start"
  pa_wait_terminal "$ok_id"
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "project retry after push failure did not finish cleanly: $PA_ST"
  repo_cnt=$(find "$gh_st/repos" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
  [ "$repo_cnt" = 2 ] && [ "$(cat "$gh_st/create.count")" = 2 ] \
    || fail "expected 2 repos and 2 create calls total, got repos=$repo_cnt creates=$(cat "$gh_st/create.count")"

  # Direct call: retry also reuses a recorded repo that already holds this job's own first commit. The finished job has
  # pushed the pack too, so put the remote back to the first commit: a retry runs this step only before that push.
  git -C "$gh_st/repos/octocat__retry-ok-app/bare.git" update-ref refs/heads/main \
    "$(git -C "$ok_dst" rev-list --max-parents=0 HEAD)" || fail "could not put the remote back to the first commit"
  rc=0
  out=$(pc_step_repo_direct "$PA_BIN" "$PA_JOBS" "$ok_id") || rc=$?
  [ "$rc" = 0 ] && grep -qF "connected origin https://github.com/octocat/retry-ok-app.git" <<<"$out" \
    || fail "retry did not reuse repo holding the job's own first commit (rc=$rc): $out"

  # Direct call: retry refuses a recorded repo holding different commits.
  mkdir -p "$foreign_src" && git -C "$foreign_src" init -q -b main \
    && printf 'foreign\n' > "$foreign_src/README.md" && git -C "$foreign_src" add -A \
    && git -C "$foreign_src" commit -q -m "Foreign commit" || fail "could not build foreign repo"
  git -C "$gh_st/repos/octocat__retry-ok-app/bare.git" fetch -q "$foreign_src" main:refs/heads/main --force \
    || fail "could not replace bare repo ref with foreign commit"
  rc=0
  out=$(pc_step_repo_direct "$PA_BIN" "$PA_JOBS" "$ok_id") || rc=$?
  [ "$rc" != 0 ] && grep -qF "already has other commits" <<<"$out" \
    || fail "retry should refuse foreign commits on recorded repo (rc=$rc): $out"

  # Pre-existing repo of the same name is refused in check without touching folder or repo.
  local PA_CHK_OUT PA_CHK_RC
  pc_seed_github_repo "$gh_st" "octocat/pre-app" true "$foreign_src"
  pa_check_create --name pre-app --folder "$pre_dst" --starter empty --home github --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"already exists"* ]] \
    || fail "pre-existing GitHub repo should fail in check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$pre_dst" ] && [ -d "$gh_st/repos/octocat__pre-app/bare.git" ] \
    || fail "pre-existing repo check touched folder or deleted repo"

  # Non-404 error from gh repo view must stop without calling gh repo create.
  touch "$gh_st/view-fail"
  pa_check_create --name err-app --folder "$T/$CASE/err-app" --starter empty --home github --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"HTTP 502"* ]] \
    || fail "non-404 repo view error should fail loudly (rc=$PA_CHK_RC): $PA_CHK_OUT"
  [ ! -e "$gh_st/repos/octocat__err-app" ] || fail "non-404 repo view error must not create a repository"
}

# Bug caught: a failure in mkdir, copy, first-commit, push, setup, commit, or doctor deleted the project folder or the created repository.
t_projectcreatefailsafe() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PC_GH_ST PC_DST PC_ANS
  local base=$CASE ro_parent copy_dst fc_dst gh_st ans mkdir_ok=0
  pa_fresh_sample "$base"
  gh_st=$T/$base/gh-state
  ans=$T/$base/answers.json
  ro_parent=$T/$base/ro-parent
  copy_dst=$T/$base/fail-copy-app
  fc_dst=$T/$base/fail-fc-app
  pc_write_github_stub "$PA_BIN" "$gh_st"
  jq -n '{setupArgs: ["--owner", "Dana", "--fast-lane", "no", "--research-lane", "no", "--survey", "no", "--pin"]}' > "$ans"

  run_step_expect_fail() { # <step>
    pa_run_step "$1"
    [ "$PA_STEP_RC" != 0 ] && jq -e --arg s "$1" '.state == "failed" and (.steps[] | select(.name == $s) | .state == "failed")' <<<"$PA_ST" >/dev/null \
      || fail "expected $1 failure (rc=$PA_STEP_RC): $PA_ST"
  }

  mkdir -p "$ro_parent" && chmod 555 "$ro_parent" || fail "could not create read-only parent"
  pc_validate_create --name fail-mkdir-app --folder "$ro_parent/app" --starter empty --home github --answers "$ans"
  pa_init_job "$PA_SPEC" fail-mkdir
  pa_run_step mkdir
  [ "$PA_STEP_RC" != 0 ] && jq -e '.state == "failed" and (.steps[] | select(.name == "mkdir") | .state == "failed")' <<<"$PA_ST" >/dev/null \
    && [ -d "$ro_parent" ] && [ ! -e "$gh_st/repos/octocat__fail-mkdir-app" ] && mkdir_ok=1
  chmod 755 "$ro_parent"
  [ "$mkdir_ok" = 1 ] || fail "mkdir failure did not stop cleanly or altered folders/repos: rc=$PA_STEP_RC state=$PA_ST"

  touch "$gh_st/fail-copy"
  pc_validate_create --name fail-copy-app --folder "$copy_dst" --starter "https://github.com/example/fail-tpl.git" --home github --answers "$ans"
  pa_init_job "$PA_SPEC" fail-copy
  pa_run_step mkdir && [ "$PA_STEP_RC" = 0 ] || fail "fail-copy mkdir failed: $PA_ST"
  run_step_expect_fail copy
  rm -f "$gh_st/fail-copy"
  [ -d "$copy_dst" ] && [ ! -e "$gh_st/repos/octocat__fail-copy-app" ] \
    || fail "copy failure deleted target folder or created repository"

  touch "$gh_st/fail-first-commit"
  pc_validate_create --name fail-fc-app --folder "$fc_dst" --starter empty --home github --answers "$ans"
  pa_init_job "$PA_SPEC" fail-fc
  pa_run_step mkdir && [ "$PA_STEP_RC" = 0 ] && pa_run_step copy && [ "$PA_STEP_RC" = 0 ] || fail "fail-fc prep failed: $PA_ST"
  run_step_expect_fail first-commit
  [ -d "$fc_dst/.git" ] && [ -f "$fc_dst/README.md" ] && [ ! -e "$gh_st/repos/octocat__fail-fc-app" ] \
    || fail "first-commit failure deleted project folder or starter files"

  pc_before_push "$base/push"
  pa_run_step repository && [ "$PA_STEP_RC" = 0 ] || fail "fail-push repo failed: $PA_ST"
  touch "$PC_GH_ST/fail-push-once"
  run_step_expect_fail push
  [ -d "$PC_DST/.git" ] && [ -f "$PC_DST/README.md" ] && [ -d "$PC_GH_ST/repos/octocat__pc-app/bare.git" ] \
    || fail "push failure deleted project folder or created repository"

  pc_before_push "$base/commit"
  pa_run_step repository && [ "$PA_STEP_RC" = 0 ] && pa_run_step push && [ "$PA_STEP_RC" = 0 ] \
    && pa_run_step setup && [ "$PA_STEP_RC" = 0 ] || fail "fail-commit prep failed: $PA_ST"
  touch "$PC_GH_ST/fail-pack-commit"
  run_step_expect_fail commit
  [ -d "$PC_DST/.git" ] && [ -f "$PC_DST/README.md" ] && [ -f "$PC_DST/.conveyor/project.json" ] \
    && [ -n "$(git -C "$PC_GH_ST/repos/octocat__pc-app/bare.git" rev-list --max-parents=0 refs/heads/main 2>/dev/null || :)" ] \
    || fail "commit failure deleted project folder, pack, or pushed repository"

  pc_before_push "$base/doctor"
  pa_run_step repository && [ "$PA_STEP_RC" = 0 ] && pa_run_step push && [ "$PA_STEP_RC" = 0 ] \
    && pa_run_step setup && [ "$PA_STEP_RC" = 0 ] || fail "fail-doctor prep failed: $PA_ST"
  touch "$PC_GH_ST/fail-doctor-after-commit"
  pa_run_step commit && [ "$PA_STEP_RC" = 0 ] || fail "fail-doctor commit failed: $PA_ST"
  run_step_expect_fail doctor
  rm -f "$PC_GH_ST/fail-auth-status"
  [ -d "$PC_DST/.git" ] && [ -f "$PC_DST/README.md" ] && [ -f "$PC_DST/.conveyor/project.json" ] \
    && [ -n "$(git -C "$PC_GH_ST/repos/octocat__pc-app/bare.git" rev-list --max-parents=0 refs/heads/main 2>/dev/null || :)" ] \
    || fail "doctor failure deleted project folder, pack, or pushed repository"

  # Fail in setup with an invalid setup flag so folder, commit, and pushed repo all exist when setup fails.
  pc_before_push "$base/setup"
  pa_run_step repository && [ "$PA_STEP_RC" = 0 ] && pa_run_step push && [ "$PA_STEP_RC" = 0 ] \
    || fail "fail-setup prep failed: $PA_ST"
  jq '.setupArgs = ["--no-such-setup-flag"]' "$PA_JOBS/$PA_JOB_ID.job.json" > "$PA_JOBS/$PA_JOB_ID.job.json.tmp" \
    && mv "$PA_JOBS/$PA_JOB_ID.job.json.tmp" "$PA_JOBS/$PA_JOB_ID.job.json" || fail "could not mutate setupArgs"
  run_step_expect_fail setup
  export CASE=$base
  [ -d "$PC_DST/.git" ] && [ -f "$PC_DST/README.md" ] \
    && [ -n "$(git -C "$PC_GH_ST/repos/octocat__pc-app/bare.git" rev-list --max-parents=0 refs/heads/main 2>/dev/null || :)" ] \
    || fail "setup failure deleted or emptied project folder or created GitHub repository"
}

# Bug caught: project_create() or _validate-create printed a Python traceback with exit 1 instead of a short message,
# usage, and exit 2 when invoked through conveyor.sh with invalid arguments.
t_projectcreateusage() {
  local ans=$T/$CASE/answers.json dst=$T/$CASE/app out err=$T/$CASE/err rc starter
  mkdir -p "$T/$CASE"
  printf '{}\n' > "$ans"
  # Retired starters must point users to both supported choices.
  for starter in node python; do
    rc=0
    out=$(bash "$SRC/conveyor.sh" project create --name demo --folder "$dst" --starter "$starter" \
      --home local --answers "$ans" 2>"$err") || rc=$?
    [ "$rc" = 2 ] && grep -q 'unsupported starter.*empty.*address' "$err" || fail "$starter: $(cat "$err") $out"
  done
  for spec in \
    "--name demo --folder $dst --starter empty --home local --public --answers $ans" \
    "--name demo --folder $dst --starter empty --home github --public --public --answers $ans" \
    "--name demo --folder $dst --starter empty --home file:///tmp/repo.git --answers $ans" \
    "--name demo --folder $dst --starter empty --home https://user:pass${AT}github.com/example/repo.git --answers $ans" \
    "--name demo --name two --folder $dst --starter empty --home local --answers $ans" \
    "--name demo --bogus" \
    "--name" \
    "extra"
  do
    # shellcheck disable=SC2086 # intentionally word-splitting fixed test argv specs
    rc=0; out=$(bash "$SRC/conveyor.sh" project create $spec 2>"$err") || rc=$?
    [ "$rc" = 2 ] && [ -z "$out" ] \
      && grep -qF "conveyor: project:" "$err" \
      && grep -qF "usage: conveyor.sh project" "$err" \
      && ! grep -qF "Traceback" "$err" \
      || fail "project create ($spec) bad refusal: rc=$rc out=$out err=$(cat "$err")"
  done
  for home in local github; do
    rc=0; out=$(printf 'tok\n' | bash "$SRC/conveyor.sh" project create \
      --name demo --folder "$dst" --starter empty --home "$home" --answers "$ans" --token-stdin 2>"$err") || rc=$?
    [ "$rc" = 2 ] && [ -z "$out" ] \
      && grep -qF "conveyor: project:" "$err" \
      && grep -qF "usage: conveyor.sh project" "$err" \
      && ! grep -qF "Traceback" "$err" \
      || fail "project create $home --token-stdin bad refusal: rc=$rc out=$out err=$(cat "$err")"
  done
}
