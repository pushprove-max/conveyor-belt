#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create` (issue #3961): Node and Python starters hold the four expected files with
# no external packages, their test commands pass in a fresh git copy, testcheck() accepts both, and a machine-only
# local project finishes with failing gh, bare origin on main, and a card branch landing straight on main.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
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
      "--owner", "Dana",
      "--product", "src/",
      "--test", "node --test",
      "--file-command", "yes",
      "--fast-lane", "no",
      "--research-lane", "no",
      "--spine", "no",
      "--survey", "no"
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

# Bug caught: _pa_step_copy used `cp -p`, copying mode 0444 from a read-only installed Conveyor and failing with
# Permission denied when retrying over a partial 0444 file.
t_projectcreatecopyro() {
  local fake_here=$T/$CASE/ro-install dst=$T/$CASE/dst spec out rc
  trap 'chmod -R u+w "$T/$CASE" 2>/dev/null || :' EXIT
  mkdir -p "$fake_here/starters/node/src" "$dst" || fail "could not create read-only starter fixture"
  printf '# New README\n' > "$fake_here/starters/node/README.md"
  printf 'export const ok = true;\n' > "$fake_here/starters/node/src/app.mjs"
  chmod -R a-w "$fake_here" || fail "could not make starter read-only"
  printf '# Old partial README\n' > "$dst/README.md"
  chmod 444 "$dst/README.md" || fail "could not make prior destination file read-only"
  spec=$(jq -cn --arg d "$dst" '{targetDir: $d, starter: "node"}')
  rc=0
  out=$(
    HERE=$fake_here
    # shellcheck disable=SC1091 # loaded from $SRC
    . "$SRC/lib/projectadd.sh"
    _pa_step_copy "$spec" 2>&1
  ) || rc=$?
  [ "$rc" = 0 ] || fail "_pa_step_copy failed on read-only starter or 0444 retry target (rc $rc): $out"
  [ "$(cat "$dst/README.md")" = "# New README" ] || fail "_pa_step_copy did not replace prior 0444 README.md"
  [ -z "$(find "$dst" -type f ! -perm -200 -print)" ] \
    || fail "_pa_step_copy left non-owner-writable files in $dst: $(find "$dst" -type f ! -perm -200 -ls)"
  chmod -R u+w "$fake_here" || :
}

# Bug caught: non-clone marketplace copy could not create a machine-only local project with failing gh because
# headof() did not fall back to _su_release_git() when gh was unavailable or unauthenticated.
t_projectcreatenoclone() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local encl copy plugin_src plugin_bare dst bare ans id rc first_sha ghlog
  pa_fresh_sample "$CASE"
  encl=$T/$CASE/encl
  copy=$encl/cache/plugin
  plugin_src=$T/$CASE/plugin-src
  plugin_bare=$T/$CASE/plugin-origin.git
  ghlog=$T/$CASE/gh.log
  mkdir -p "$copy/.claude-plugin" "$copy/.claude/scripts" "$plugin_src/.claude-plugin" "$plugin_src/.claude/scripts" \
    || fail "could not create marketplace copy dirs"
  copy_engine "$copy/conveyor" || fail "copy_engine failed"
  copy_engine "$plugin_src/conveyor" || fail "copy_engine plugin_src failed"
  cp "$SRC/../.claude/scripts/requirements.txt" "$copy/.claude/scripts/requirements.txt" \
    && cp "$SRC/../.claude/scripts/requirements.txt" "$plugin_src/.claude/scripts/requirements.txt" \
    || fail "could not copy Board requirements.txt"
  jq -n '{name: "conveyor-belt", repository: "https://github.com/example/conveyor-belt"}' \
    > "$copy/.claude-plugin/plugin.json" || fail "could not write plugin manifest"
  cp "$copy/.claude-plugin/plugin.json" "$plugin_src/.claude-plugin/plugin.json" || fail "could not copy manifest"
  git -C "$plugin_src" init -q -b main && git -C "$plugin_src" add -A \
    && git -C "$plugin_src" commit -q -m "Release v1.0.0" \
    && git -C "$plugin_src" tag -a v1.0.0 -m "v1.0.0" \
    && git init -q --bare -b main "$plugin_bare" \
    && git -C "$plugin_src" push -q "$plugin_bare" main v1.0.0 \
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
      "--product", "src/",
      "--test", "node --test",
      "--file-command", "yes",
      "--fast-lane", "no",
      "--research-lane", "no",
      "--spine", "no",
      "--survey", "no"
    ]
  }' > "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$copy/conveyor/conveyor.sh" project create \
    --name noclone-app --folder "$dst" --starter node --home local --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create from non-clone copy did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and ([.steps[].name] == ["check", "mkdir", "copy", "first-commit", "repository", "push", "setup", "commit", "doctor"])
    and all(.steps[]; .state == "done" and .reason == null)
  ' <<<"$PA_ST" >/dev/null || fail "non-clone create should finish with failing gh via git tag fallback: $PA_ST"
  ! jq -e 'any(.setupArgs[]?; . == "--pin")' "$PA_JOBS/$id.job.json" >/dev/null \
    || fail "saved job unexpectedly injected --pin: $(cat "$PA_JOBS/$id.job.json")"
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"} and .defaultBranch == "main" and .plugin == {"follow":"releases"}' \
    "$dst/.conveyor/project.json" >/dev/null \
    || fail "non-clone project.json mismatch: $(cat "$dst/.conveyor/project.json")"
  first_sha=$(git -C "$dst" rev-list --max-parents=0 HEAD)
  [ -n "$first_sha" ] && git -C "$bare" merge-base --is-ancestor "$first_sha" refs/heads/main \
    || fail "first commit ($first_sha) is not on origin refs/heads/main"
}

# Bug caught: retry after a failed mkdir skipped check and let copy/first-commit overwrite user files and push an
# existing repository instead of stopping because the target folder is no longer empty.
t_projectcreateretrydir() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS are set by pa_fresh_sample for helpers/projectadd.sh
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local parent dst bare ans id rc reason
  pa_fresh_sample "$CASE"
  parent=$T/$CASE/parent
  dst=$parent/user-app
  bare=$XDG_DATA_HOME/conveyor/repos/user-app.git
  # A regular file at the parent path fails mkdir -p even when tests run as root, while check sees dst absent.
  printf 'block\n' > "$parent" || fail "could not create blocking parent file"
  ans=$T/$CASE/answers.json
  jq -n '{setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "node --test"]}' > "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name user-app --folder "$dst" --starter node --home local --answers "$ans"); rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "project create did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and (.steps[] | select(.name == "check") | .state == "done")
    and (.steps[] | select(.name == "mkdir") | .state == "failed")
  ' <<<"$PA_ST" >/dev/null || fail "expected check done and mkdir failed: $PA_ST"
  rm -f "$parent" && mkdir -p "$dst" \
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

# Bug caught: project_create() or _validate-create printed a Python traceback with exit 1 instead of a short message,
# usage, and exit 2 when invoked through conveyor.sh with invalid arguments.
t_projectcreateusage() {
  local ans=$T/$CASE/answers.json dst=$T/$CASE/app out err=$T/$CASE/err rc
  mkdir -p "$T/$CASE"
  printf '{}\n' > "$ans"
  for spec in \
    "--name demo --folder $dst --starter node --home github --answers $ans" \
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
  rc=0; out=$(printf 'tok\n' | bash "$SRC/conveyor.sh" project create \
    --name demo --folder "$dst" --starter node --home local --answers "$ans" --token-stdin 2>"$err") || rc=$?
  [ "$rc" = 2 ] && [ -z "$out" ] \
    && grep -qF "conveyor: project:" "$err" \
    && grep -qF "usage: conveyor.sh project" "$err" \
    && ! grep -qF "Traceback" "$err" \
    || fail "project create local --token-stdin bad refusal: rc=$rc out=$out err=$(cat "$err")"
}
