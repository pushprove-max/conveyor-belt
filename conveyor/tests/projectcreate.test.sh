#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create` (issue #3961): Node and Python starters, `project options --json`, all three
# homes (local, url, github with private default and --public), idempotent GitHub retry, and failure safety.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectcreate.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/engine.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Copy <starter> into a fresh git repo, verify its exact file list, run its test command with no packages installed,
# and verify testcheck() in lib/setup.sh accepts its test file using the schema's default tests.patterns.
starter_check() { # <starter> <product> <test cmd> <output regex> <expected file>... -- <runner argv>...
  local name=$1 prod=$2 tcmd=$3 want_out=$4 want got out rc
  local src_dir=$SRC/starters/$name dst=$T/$CASE/$name files=()
  shift 4
  while [ $# -gt 0 ] && [ "$1" != -- ]; do files+=("$1"); shift; done
  [ "${1:-}" = -- ] && shift || fail "starter_check missing -- for $name"
  [ -d "$src_dir" ] || fail "missing starter directory: $src_dir"
  want=$(printf '%s\n' "${files[@]}" | LC_ALL=C sort)
  # Ignore Python bytecode created when the test runner runs starters/python/test_app.py in place.
  got=$(cd "$src_dir" && find . -type f ! -path '*/__pycache__/*' ! -name '*.py[cod]' | sed 's|^\./||' | LC_ALL=C sort)
  [ "$got" = "$want" ] || fail "$name starter files mismatch: got [$got], want [$want]"
  mkdir -p "$dst" || fail "could not create $dst"
  local f
  for f in "${files[@]}"; do
    mkdir -p "$dst/$(dirname "$f")" && cp -p "$src_dir/$f" "$dst/$f" || fail "could not copy $name starter file $f"
  done
  git -C "$dst" init -q -b main && git -C "$dst" add -A \
    && git -C "$dst" -c user.name=t -c user.email="t${AT}example.com" commit -q -m "Initial starter" \
    || fail "could not initialize fresh git copy for $name starter"
  rc=0; out=$(cd "$dst" && "$@" 2>&1) || rc=$?
  [ "$rc" = 0 ] && grep -qE -- "$want_out" <<<"$out" \
    || fail "$name starter test command ($*) failed or did not run 1 test (rc $rc): $out"
  mkdir -p "$dst/.conveyor" \
    && jq --arg p "$prod" --arg c "$tcmd" 'del(.tests) | .productPaths = [$p] | .test.command = $c' \
      "$SRC/lib/test-pack.json" > "$dst/.conveyor/project.json" \
    || fail "could not write default pack for $name starter"
  rc=0
  out=$(
    export CONVEYOR_MAIN=$dst CONVEYOR_CARDS=$T/$CASE/cards
    mkdir -p "$CONVEYOR_CARDS"
    # shellcheck disable=SC1091 # loaded from $SRC
    . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" \
      && . "$HERE/lib/setup.sh" \
      && names \
      && testcheck 2>&1
  ) || rc=$?
  [ "$rc" = 0 ] && [ "$out" = "ok: the pack's tests.patterns match 1 tracked file" ] \
    || fail "testcheck() rejected $name starter (rc $rc): $out"
}

# Bug caught: Node starter was missing a required file, pulled external packages, failed `node --test` in a fresh
# copy, or was rejected by testcheck() under the default tests.patterns.
t_starternode() {
  starter_check node src/ "node --test" '(^|[^0-9])pass 1([^0-9]|$)' \
    .gitignore README.md src/app.mjs test/app.test.mjs \
    -- node --test
}

# Bug caught: Python starter was missing a required file, pulled external packages, failed `python3 -m unittest`
# in a fresh copy with user site packages disabled, or was rejected by testcheck() under the default tests.patterns.
t_starterpython() {
  starter_check python app.py "python3 -m unittest" '^Ran 1 test ' \
    .gitignore README.md app.py test_app.py \
    -- env PYTHONNOUSERSITE=1 python3 -m unittest
}

# Bug caught: `project options --json` missed starters from conveyor/starters/, reported GitHub as signed in when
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
  jq -e '.starters == ["node", "python"] and .github == {installed: true, signedIn: false, account: null}' \
    <<<"$out" >/dev/null || fail "options signed-out JSON mismatch: $out"

  run_opts in --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options signed-in failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["node", "python"] and .github == {installed: true, signedIn: true, account: "octocat"}' \
    <<<"$out" >/dev/null || fail "options signed-in JSON mismatch: $out"

  run_opts status_fail --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options status_fail failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["node", "python"] and .github == {installed: true, signedIn: true, account: null}' \
    <<<"$out" >/dev/null || fail "options status_fail JSON mismatch: $out"

  run_opts api --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options api fallback failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["node", "python"] and .github == {installed: true, signedIn: true, account: "fallbackuser"}' \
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
  local ghlog dst bare first_sha ans id rc wt land_out bye_src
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
  jq -n '{
    setupArgs: [
      "--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no",
      "--spine", "no", "--survey", "no"
    ]
  }' > "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name my-local-app --folder "$dst" --starter node --home local --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create local failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "setup", "commit", "doctor"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "local create job did not finish cleanly: $PA_ST"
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
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"} and .defaultBranch == "main" and (.plugin.commit | test("^[0-9a-f]{40}$"))' \
    "$dst/.conveyor/project.json" >/dev/null \
    || fail "project.json missing local tracker with forge=none or pinned plugin.commit: $(cat "$dst/.conveyor/project.json")"
  jq -e --arg m "$dst" 'any(.records[]; .repo == "my-local-app" and .main == $m)' "$PA_HOST" >/dev/null \
    || fail "missing host record for local project: $(cat "$PA_HOST")"
  # Land a card branch straight on main through locked land() with the failing gh still first on PATH.
  wt=$T/$CASE/card-wt
  git -C "$dst" worktree add -q -b card-local "$wt" main || fail "could not create card worktree"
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

# Bug caught: `project create --home github` created a public repo when --public was omitted, ignored --public,
# skipped naming `conveyor login gh` when signed out, allowed interactive gh prompts, or failed to push main.
t_projectcreategithub() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local gh_st ans priv_dst pub_dst out_dst id rc first_sha bare reason
  pa_fresh_sample "$CASE"
  gh_st=$T/$CASE/gh-state
  ans=$T/$CASE/answers.json
  priv_dst=$T/$CASE/gh-priv-app
  pub_dst=$T/$CASE/gh-pub-app
  out_dst=$T/$CASE/gh-out-app
  pc_write_github_stub "$PA_BIN" "$gh_st"
  jq -n '{
    setupArgs: [
      "--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no",
      "--spine", "no", "--survey", "no", "--pin"
    ]
  }' > "$ans"

  id=$(STUB_GH_SIGNED_IN=0 PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name gh-out-app --folder "$out_dst" --starter node --home github --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "signed-out github create did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "check") | .state == "failed")
    and all(.steps[] | select(.name != "check"); .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "signed-out github create should fail in check: $PA_ST"
  reason=$(jq -r '.steps[] | select(.name == "check") | .reason // ""' <<<"$PA_ST")
  grep -qF "conveyor login gh" <<<"$reason" || fail "signed-out reason must name conveyor login gh: $reason"
  [ ! -e "$out_dst" ] && [ ! -e "$gh_st/repos/octocat__gh-out-app" ] \
    || fail "signed-out failure must not create folder or repository"
  ! grep -qF "auth login" "$gh_st/gh.log" || fail "project create prompted gh auth login"
  ! grep -q '^prompt_disabled= ' "$gh_st/gh.log" || fail "gh was called without GH_PROMPT_DISABLED=1: $(cat "$gh_st/gh.log")"

  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name gh-priv-app --folder "$priv_dst" --starter node --home github --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "private github create failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done" and .repository == "octocat/gh-priv-app" and .repositoryHost == "github.com"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "setup", "commit", "doctor"])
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

  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name gh-pub-app --folder "$pub_dst" --starter node --home github --public --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "public github create failed: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and .repository == "octocat/gh-pub-app"' <<<"$PA_ST" >/dev/null \
    || fail "public github create did not finish cleanly: $PA_ST"
  jq -e '.isPrivate == false' "$gh_st/repos/octocat__gh-pub-app/meta.json" >/dev/null \
    || fail "--public repository was not public: $(cat "$gh_st/repos/octocat__gh-pub-app/meta.json")"
  ! grep -q '^prompt_disabled= ' "$gh_st/gh.log" || fail "gh was called without GH_PROMPT_DISABLED=1: $(cat "$gh_st/gh.log")"

  # Bug caught: GitHub home ignored gh's SSH git_protocol and forced an https origin on create and retry.
  local ssh_dst=$T/$CASE/gh-ssh-app
  touch "$gh_st/fail-push-once"
  id=$(STUB_GH_PROTOCOL=ssh PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name gh-ssh-app --folder "$ssh_dst" --starter node --home github --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "ssh github create did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and .source == "git@github.com:octocat/gh-ssh-app.git" and .repositoryState == "created" and (.repositoryId | type == "string" and length > 0) and (.steps[] | select(.name == "push") | .state == "failed")' \
    <<<"$PA_ST" >/dev/null || fail "ssh create should record SSH source and repository id on push failure: $PA_ST"
  STUB_GH_PROTOCOL=ssh PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "ssh retry failed to start"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and .source == "git@github.com:octocat/gh-ssh-app.git"' <<<"$PA_ST" >/dev/null \
    || fail "ssh retry did not finish cleanly with SSH origin: $PA_ST"
  [ "$(git -C "$ssh_dst" remote get-url origin)" = "git@github.com:octocat/gh-ssh-app.git" ] \
    || fail "ssh origin URL mismatch: $(git -C "$ssh_dst" remote get-url origin)"
  grep -qF 'url=git@github.com:octocat/gh-ssh-app.git' "$gh_st/push.log" \
    || fail "ssh push did not target SSH origin: $(cat "$gh_st/push.log")"
  ! grep -q 'url=git@github.com:octocat/gh-ssh-app.git.*credential\.' "$gh_st/push.log" \
    || fail "ssh push should not attach HTTPS credential helper: $(cat "$gh_st/push.log")"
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
      "--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no",
      "--spine", "no", "--survey", "no", "--pin"
    ]
  }' > "$ans"

  # Create exited nonzero after creating the repo, so repositoryState stays "creating" with no repositoryId.
  touch "$gh_st/fail-after-create-once"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name retry-app --folder "$dst" --starter node --home github --answers "$ans"); rc=$?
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
    --name retry-ok-app --folder "$ok_dst" --starter node --home github --answers "$ans"); rc=$?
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

  # Direct call: retry also reuses a recorded repo that already holds this job's own first commit.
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

  # Pre-existing repo of the same name is refused in check without recording .repository in state.
  pc_seed_github_repo "$gh_st" "octocat/pre-app" true "$foreign_src"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name pre-app --folder "$pre_dst" --starter node --home github --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "pre-existing repo create did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and (.repository // null) == null and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("already exists")))' \
    <<<"$PA_ST" >/dev/null || fail "pre-existing GitHub repo should fail in check without recording name: $PA_ST"
  [ ! -e "$pre_dst" ] && [ -d "$gh_st/repos/octocat__pre-app/bare.git" ] \
    || fail "pre-existing repo check touched folder or deleted repo"

  # Non-404 error from gh repo view must stop without calling gh repo create.
  touch "$gh_st/view-fail"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name err-app --folder "$T/$CASE/err-app" --starter node --home github --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "view-fail create did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("HTTP 502")))' \
    <<<"$PA_ST" >/dev/null || fail "non-404 repo view error should fail loudly: $PA_ST"
  [ ! -e "$gh_st/repos/octocat__err-app" ] || fail "non-404 repo view error must not create a repository"
}

# Bug caught: a failure in mkdir, copy, first-commit, push, setup, commit, or doctor deleted the project folder or the created repository.
t_projectcreatefailsafe() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local gh_st ans ro_parent copy_dst fc_dst push_dst setup_dst commit_dst doc_dst id rc mkdir_ok=0
  pa_fresh_sample "$CASE"
  gh_st=$T/$CASE/gh-state
  ans=$T/$CASE/answers.json
  ro_parent=$T/$CASE/ro-parent
  copy_dst=$T/$CASE/fail-copy-app
  fc_dst=$T/$CASE/fail-fc-app
  push_dst=$T/$CASE/fail-push-app
  setup_dst=$T/$CASE/fail-setup-app
  commit_dst=$T/$CASE/fail-commit-app
  doc_dst=$T/$CASE/fail-doctor-app
  pc_write_github_stub "$PA_BIN" "$gh_st"
  jq -n '{
    setupArgs: [
      "--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no",
      "--spine", "no", "--survey", "no", "--pin"
    ]
  }' > "$ans"

  run_expect_fail() { # <step> <name> <dst> <starter>
    local step=$1 name=$2 dst=$3 starter=$4
    id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
      --name "$name" --folder "$dst" --starter "$starter" --home github --answers "$ans"); rc=$?
    [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "fail-$step create did not start: rc=$rc id=$id"
    pa_wait_terminal "$id"
    jq -e --arg s "$step" '.state == "failed" and (.steps[] | select(.name == $s) | .state == "failed")' <<<"$PA_ST" >/dev/null \
      || fail "expected $step failure: $PA_ST"
  }

  mkdir -p "$ro_parent" && chmod 555 "$ro_parent" || fail "could not create read-only parent"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name fail-mkdir-app --folder "$ro_parent/app" --starter node --home github --answers "$ans"); rc=$?
  if [ "$rc" = 0 ] && [[ $id == pa-* ]]; then
    pa_wait_terminal "$id"
    jq -e '.state == "failed" and (.steps[] | select(.name == "mkdir") | .state == "failed")' <<<"$PA_ST" >/dev/null \
      && [ -d "$ro_parent" ] && [ ! -e "$gh_st/repos/octocat__fail-mkdir-app" ] && mkdir_ok=1
  fi
  chmod 755 "$ro_parent"
  [ "$mkdir_ok" = 1 ] || fail "mkdir failure did not stop cleanly or altered folders/repos: rc=$rc state=$PA_ST"

  touch "$gh_st/fail-copy"
  run_expect_fail copy fail-copy-app "$copy_dst" "https://github.com/example/fail-tpl.git"
  rm -f "$gh_st/fail-copy"
  [ -d "$copy_dst" ] && [ ! -e "$gh_st/repos/octocat__fail-copy-app" ] \
    || fail "copy failure deleted target folder or created repository"

  touch "$gh_st/fail-first-commit"
  run_expect_fail first-commit fail-fc-app "$fc_dst" node
  [ -d "$fc_dst/.git" ] && [ -f "$fc_dst/src/app.mjs" ] && [ ! -e "$gh_st/repos/octocat__fail-fc-app" ] \
    || fail "first-commit failure deleted project folder or starter files"

  touch "$gh_st/fail-push-once"
  run_expect_fail push fail-push-app "$push_dst" node
  [ -d "$push_dst/.git" ] && [ -f "$push_dst/src/app.mjs" ] \
    && [ -d "$gh_st/repos/octocat__fail-push-app/bare.git" ] \
    || fail "push failure deleted project folder or created repository"

  touch "$gh_st/fail-pack-commit"
  run_expect_fail commit fail-commit-app "$commit_dst" node
  [ -d "$commit_dst/.git" ] && [ -f "$commit_dst/src/app.mjs" ] && [ -f "$commit_dst/.conveyor/project.json" ] \
    && [ -n "$(git -C "$gh_st/repos/octocat__fail-commit-app/bare.git" rev-list --max-parents=0 refs/heads/main 2>/dev/null || :)" ] \
    || fail "commit failure deleted project folder, pack, or pushed repository"

  touch "$gh_st/fail-doctor-after-commit"
  run_expect_fail doctor fail-doctor-app "$doc_dst" node
  rm -f "$gh_st/fail-auth-status"
  [ -d "$doc_dst/.git" ] && [ -f "$doc_dst/src/app.mjs" ] && [ -f "$doc_dst/.conveyor/project.json" ] \
    && [ -n "$(git -C "$gh_st/repos/octocat__fail-doctor-app/bare.git" rev-list --max-parents=0 refs/heads/main 2>/dev/null || :)" ] \
    || fail "doctor failure deleted project folder, pack, or pushed repository"

  # Fail in setup with an invalid setup flag so folder, commit, and pushed repo all exist when setup fails.
  jq -n '{setupArgs: ["--no-such-setup-flag"]}' > "$ans"
  run_expect_fail setup fail-setup-app "$setup_dst" node
  [ -d "$setup_dst/.git" ] && [ -f "$setup_dst/src/app.mjs" ] \
    && [ -n "$(git -C "$gh_st/repos/octocat__fail-setup-app/bare.git" rev-list --max-parents=0 refs/heads/main 2>/dev/null || :)" ] \
    || fail "setup failure deleted or emptied project folder or created GitHub repository"
}

# Bug caught: project_create() or _validate-create printed a Python traceback with exit 1 instead of a short message,
# usage, and exit 2 when invoked through conveyor.sh with invalid arguments.
t_projectcreateusage() {
  local ans=$T/$CASE/answers.json dst=$T/$CASE/app out err=$T/$CASE/err rc
  mkdir -p "$T/$CASE"
  printf '{}\n' > "$ans"
  for spec in \
    "--name demo --folder $dst --starter node --home local --public --answers $ans" \
    "--name demo --folder $dst --starter node --home github --public --public --answers $ans" \
    "--name demo --folder $dst --starter node --home file:///tmp/repo.git --answers $ans" \
    "--name demo --folder $dst --starter node --home https://user:pass${AT}github.com/example/repo.git --answers $ans" \
    "--name demo --name two --folder $dst --starter node --home local --answers $ans" \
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
      --name demo --folder "$dst" --starter node --home "$home" --answers "$ans" --token-stdin 2>"$err") || rc=$?
    [ "$rc" = 2 ] && [ -z "$out" ] \
      && grep -qF "conveyor: project:" "$err" \
      && grep -qF "usage: conveyor.sh project" "$err" \
      && ! grep -qF "Traceback" "$err" \
      || fail "project create $home --token-stdin bad refusal: rc=$rc out=$out err=$(cat "$err")"
  done
}
