#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Focused tests for `conveyor.sh project inspect <folder | address> --json` (issue #3959 slice 2):
# verifies JSON output fields, tracker detection via _cmd_detect(), redaction of embedded credentials,
# immutability of inspected folders, temporary-copy cleanup on success and failure, address refusals,
# pre-init dispatch outside git, and cwd Python-module isolation.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

pj_setup_iso() {
  local real_git
  real_git=$(command -v git)
  PJ_NOGIT=$T/$CASE/nogit
  PJ_HOME=$T/$CASE/home
  PJ_DATA=$T/$CASE/data
  PJ_CFG=$T/$CASE/cfg
  PJ_TMP=$T/$CASE/tmp
  PJ_BIN=$T/$CASE/nocli
  PJ_CLAUDE_LOG=$T/$CASE/model.calls
  PJ_SSH_LOG=$T/$CASE/ssh.calls
  mkdir -p "$PJ_NOGIT" "$PJ_HOME" "$PJ_DATA" "$PJ_CFG" "$PJ_TMP" "$PJ_BIN"
  : > "$PJ_CLAUDE_LOG"
  : > "$PJ_SSH_LOG"
  # stub: records and fails any non-version claude call so project inspect makes no model calls.
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "2.1.337 (Claude Code)"; exit 0; }\nprintf "claude %%s\\n" "$*" >> %q\nexit 1\n' "$PJ_CLAUDE_LOG" > "$PJ_BIN/claude"
  # stub: records and fails any codex call so project inspect makes no model calls.
  printf '#!/bin/sh\nprintf "codex %%s\\n" "$*" >> %q\nexit 1\n' "$PJ_CLAUDE_LOG" > "$PJ_BIN/codex"
  # stub: records and fails any ssh call so tests never reach a remote host.
  printf '#!/bin/sh\nprintf "ssh %%s\\n" "$*" >> %q\nexit 94\n' "$PJ_SSH_LOG" > "$PJ_BIN/ssh"
  # stub: blocks git clone/ls-remote against non-local URLs so tests remain hermetic.
  cat > "$PJ_BIN/git" <<EOF
#!/usr/bin/env bash
REAL_GIT=$(printf %q "$real_git")
args=("\$@")
cmd=''
repo_dir=''
for ((i = 0; i < \${#args[@]}; i++)); do
  case "\${args[i]}" in
    -C) repo_dir="\${args[i+1]:-}"; i=\$((i + 1)) ;;
    -c) i=\$((i + 1)) ;;
    ls-remote|clone) cmd="\${args[i]}"; break ;;
    -*) ;;
    *) break ;;
  esac
done
if [ "\$cmd" = ls-remote ] || [ "\$cmd" = clone ]; then
  target="\${args[\${#args[@]}-2]}"
  url=\$target
  if [ "\$cmd" = ls-remote ] && [ -n "\$repo_dir" ]; then
    url=\$(\$REAL_GIT -C "\$repo_dir" remote get-url -- "\$target" 2>/dev/null || printf '%s' "\$target")
  fi
  case \$url in
    /*|file://*|./*|../*) ;;
    *) echo "stub git blocked network \$cmd to \$url" >&2; exit 95 ;;
  esac
fi
exec "\$REAL_GIT" "\$@"
EOF
  chmod +x "$PJ_BIN/claude" "$PJ_BIN/codex" "$PJ_BIN/ssh" "$PJ_BIN/git" || fail "could not chmod nocli stubs"
}

pj_set_remote_head() { # <dir> <remote> <branch>
  local dir=$1 remote=$2 branch=$3
  git -C "$dir" update-ref "refs/remotes/$remote/$branch" HEAD
  git -C "$dir" symbolic-ref "refs/remotes/$remote/HEAD" "refs/remotes/$remote/$branch"
}

pj_assert_no_model_calls() { # <label>
  [ ! -s "$PJ_CLAUDE_LOG" ] || fail "unexpected model CLI call during $1: $(cat "$PJ_CLAUDE_LOG")"
  [ ! -s "$PJ_SSH_LOG" ] || fail "unexpected ssh call during $1: $(cat "$PJ_SSH_LOG")"
}

pj_make_repo() { # <dir> <branch> [origin-url]
  local dir=$1 branch=$2 url=${3:-}
  mkdir -p "$dir"
  git init -q -b "$branch" "$dir"
  git -C "$dir" config user.name "Test User"
  git -C "$dir" config user.email "test@example.com"
  printf 'hello\n' > "$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" commit -q -m "init"
  if [ -n "$url" ]; then
    git -C "$dir" remote add origin "$url"
  fi
}

pj_snapshot() { # <repo-dir>
  local dir=$1
  {
    printf '===FILES===\n'
    (cd "$dir" && find . -maxdepth 3 -not -path './.git*' | sort) | while IFS= read -r rel; do
      if [ -f "$dir/$rel" ]; then
        printf '%s %s\n' "$rel" "$(cksum "$dir/$rel" | awk '{print $1":"$2}')"
      else
        printf '%s dir\n' "$rel"
      fi
    done
    printf '===CONFIG===\n'
    cat "$dir/.git/config"
    printf '===STATUS===\n'
    GIT_OPTIONAL_LOCKS=0 git -C "$dir" status --porcelain
  }
}

pj_run() { # <cwd> <args...> (sets PJ_OUT, PJ_ERR, PJ_RC)
  local cwd=$1 err=$T/$CASE/pj.err
  shift
  : > "$err"
  PJ_RC=0
  PJ_OUT=$(cd "$cwd" && env -u CONVEYOR_MAIN -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN \
    HOME="$PJ_HOME" XDG_DATA_HOME="$PJ_DATA" XDG_CONFIG_HOME="$PJ_CFG" TMPDIR="$PJ_TMP" \
    PATH="$PJ_BIN:$PATH" bash "$SRC/conveyor.sh" "$@" 2>"$err") || PJ_RC=$?
  PJ_ERR=$(cat "$err")
}

pj_assert_tmp_clean() { # <label>
  [ -z "$(ls -A "$PJ_TMP")" ] || fail "temporary copy left behind after $1: $(ls -A "$PJ_TMP")"
}

# Bug caught: project inspect required a git checkout/host.json, returned wrong tracker/branch/name/dirty/questions
# fields, leaked embedded HTTPS or SSH passwords from a folder's origin, modified the inspected folder's files, git
# config, or git status, left a temporary copy behind after success or failure, or imported planted modules from cwd.
t_projectinspectfolder() {
  local PJ_NOGIT PJ_HOME PJ_DATA PJ_CFG PJ_TMP PJ_BIN PJ_CLAUDE_LOG PJ_SSH_LOG PJ_OUT PJ_ERR PJ_RC
  local repo dirty_repo ssh_repo before after planted marker mjson secret ssh_secret
  pj_setup_iso
  secret='glpat-s3cr3t-9876'
  ssh_secret='ssh-s3cr3t-5432'
  repo=$T/$CASE/sample-repo
  pj_make_repo "$repo" main "https://oauth2:${secret}@gitlab.example.com:8443/grp/sub/app.git"
  pj_set_remote_head "$repo" origin main
  before=$(pj_snapshot "$repo")

  pj_run "$PJ_NOGIT" project inspect "$repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect clean folder failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  [[ $PJ_OUT != *"$secret"* ]] || fail "project inspect leaked HTTPS password in output: $PJ_OUT"
  jq -e '
    .kind == "folder"
    and .name == "app"
    and .defaultBranch == "main"
    and .hasUncommittedChanges == false
    and .remoteUrl == "https://gitlab.example.com:8443/grp/sub/app.git"
    and .tracker.provider == "gitlab"
    and .tracker.repo == "grp/sub/app"
    and .tracker.remoteUrl == "https://gitlab.example.com:8443/grp/sub/app.git"
    and (.questions | type == "array" and length > 0 and all(has("flag") and has("text") and has("kind")))
  ' <<<"$PJ_OUT" >/dev/null || fail "project inspect clean folder JSON mismatch: $PJ_OUT"
  after=$(pj_snapshot "$repo")
  [ "$before" = "$after" ] || fail "project inspect modified clean folder"
  pj_assert_tmp_clean "clean folder inspect"

  # Dirty folder with no origin reports hasUncommittedChanges=true, tracker=null, folder basename, and leaves folder intact.
  dirty_repo=$T/$CASE/dirty-project
  pj_make_repo "$dirty_repo" trunk
  printf 'changed\n' >> "$dirty_repo/README.md"
  printf 'untracked\n' > "$dirty_repo/notes.txt"
  before=$(pj_snapshot "$dirty_repo")
  pj_run "$PJ_NOGIT" project inspect "$dirty_repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect dirty folder failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  jq -e '
    .kind == "folder"
    and .name == "dirty-project"
    and .defaultBranch == "trunk"
    and .hasUncommittedChanges == true
    and .remoteUrl == null
    and .tracker == null
    and (.questions | type == "array" and length > 0)
  ' <<<"$PJ_OUT" >/dev/null || fail "project inspect dirty folder JSON mismatch: $PJ_OUT"
  after=$(pj_snapshot "$dirty_repo")
  [ "$before" = "$after" ] || fail "project inspect modified dirty folder"
  pj_assert_tmp_clean "dirty folder inspect"

  # Folder whose origin is an SSH URL with an embedded password never leaks the password.
  ssh_repo=$T/$CASE/ssh-repo
  pj_make_repo "$ssh_repo" main "ssh://deploy:${ssh_secret}@gitlab.example.com/grp/service.git"
  pj_set_remote_head "$ssh_repo" origin main
  pj_run "$PJ_NOGIT" project inspect "$ssh_repo" --json
  [ "$PJ_RC" = 0 ] || fail "project inspect ssh-origin folder failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  [[ $PJ_OUT != *"$ssh_secret"* ]] && [[ $PJ_ERR != *"$ssh_secret"* ]] \
    || fail "project inspect leaked SSH password from origin"
  jq -e '.remoteUrl == "ssh://deploy@gitlab.example.com/grp/service.git"' <<<"$PJ_OUT" >/dev/null \
    || fail "project inspect did not redact SSH origin password: $PJ_OUT"
  pj_assert_tmp_clean "ssh-origin folder inspect"

  # Failure during setup --questions --json (after temporary clone exists) still deletes the temp copy and leaves source intact.
  mkdir -p "$PJ_CFG/conveyor"
  printf '{not-json\n' > "$PJ_CFG/conveyor/host.json"
  before=$(pj_snapshot "$repo")
  pj_run "$PJ_NOGIT" project inspect "$repo" --json
  [ "$PJ_RC" = 1 ] && [ -n "$PJ_ERR" ] && [[ $PJ_ERR != *"$secret"* ]] \
    || fail "project inspect with invalid host.json should fail cleanly: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  after=$(pj_snapshot "$repo")
  [ "$before" = "$after" ] || fail "project inspect modified folder on failure"
  pj_assert_tmp_clean "failed inspect (bad host.json)"
  rm -f "$PJ_CFG/conveyor/host.json"

  # Planted modules in cwd must never execute (sys.path[0] stripped before importing pylib.project).
  # Use 3 args (`project inspect --help`) so conveyor.sh does not route 2-arg `project --help` to commands/help.sh.
  planted=$T/$CASE/planted; marker=$T/$CASE/pwned
  mjson=$(jq -Rn --arg m "$marker" '$m')
  mkdir -p "$planted/pylib"
  printf 'open(%s, "w").write("os")\nraise SystemExit(99)\n' "$mjson" > "$planted/os.py"
  printf 'open(%s, "w").write("pylib")\nraise SystemExit(99)\n' "$mjson" > "$planted/pylib/__init__.py"
  pj_run "$planted" project inspect --help
  [ "$PJ_RC" = 0 ] && [ ! -e "$marker" ] && [[ $PJ_OUT == *'usage: conveyor.sh project inspect'* ]] \
    || fail "project inspect --help failed or imported planted module: rc=$PJ_RC out=$PJ_OUT err=$PJ_ERR"
  pj_assert_no_model_calls "t_projectinspectfolder"
}

# Bug caught: reading setup questions only from the clone dropped ignored dependency folders and omitted --link.
t_projectinspectlink() {
  local PJ_NOGIT PJ_HOME PJ_DATA PJ_CFG PJ_TMP PJ_BIN PJ_CLAUDE_LOG PJ_SSH_LOG PJ_OUT PJ_ERR PJ_RC
  local link_repo before after
  pj_setup_iso
  link_repo=$T/$CASE/link-project
  pj_make_repo "$link_repo" main
  printf 'node_modules/\n' > "$link_repo/.gitignore"
  git -C "$link_repo" add .gitignore
  git -C "$link_repo" commit -q -m "ignore node_modules"
  mkdir -p "$link_repo/node_modules/pkg"
  printf 'module.exports = {}\n' > "$link_repo/node_modules/pkg/index.js"
  before=$(pj_snapshot "$link_repo")
  pj_run "$PJ_NOGIT" project inspect "$link_repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect link-project failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  jq -e 'any(.questions[]; .flag == "--link")' <<<"$PJ_OUT" >/dev/null \
    || fail "project inspect omitted --link question for folder with ignored node_modules: $PJ_OUT"
  after=$(pj_snapshot "$link_repo")
  [ "$before" = "$after" ] || fail "project inspect modified link-project"
  pj_assert_tmp_clean "link-project inspect"
  pj_assert_no_model_calls "t_projectinspectlink"
}

# Bug caught: project inspect returned the checked-out branch instead of the configured remote HEAD when
# refs/remotes/<remote>/HEAD was missing, failed on file:// local origins, ignored a pack's non-origin remote,
# disallowed http:// ls-remote on folders, or swallowed TrackerError into tracker=null.
t_projectinspectbranchremote() {
  local PJ_NOGIT PJ_HOME PJ_DATA PJ_CFG PJ_TMP PJ_BIN PJ_CLAUDE_LOG PJ_SSH_LOG PJ_OUT PJ_ERR PJ_RC
  local bare_origin branch_repo file_repo upstream_repo up_branch_repo bad_pack_repo before after
  pj_setup_iso

  # Folder with no refs/remotes/origin/HEAD checked out on feature/x still gets defaultBranch from origin HEAD (ls-remote).
  bare_origin=$T/$CASE/origin.git
  branch_repo=$T/$CASE/branch-repo
  pj_make_repo "$branch_repo" main
  git init -q --bare -b main "$bare_origin"
  git -C "$branch_repo" remote add origin "$bare_origin"
  git -C "$branch_repo" push -q origin main
  git -C "$branch_repo" checkout -q -b feature/x
  git -C "$branch_repo" update-ref -d refs/remotes/origin/HEAD 2>/dev/null || :
  before=$(pj_snapshot "$branch_repo")
  pj_run "$PJ_NOGIT" project inspect "$branch_repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect branch-repo failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  jq -e '.defaultBranch == "main"' <<<"$PJ_OUT" >/dev/null \
    || fail "project inspect returned checked-out branch instead of origin HEAD: $PJ_OUT"
  after=$(pj_snapshot "$branch_repo")
  [ "$before" = "$after" ] || fail "project inspect modified branch-repo"
  pj_assert_tmp_clean "branch-repo inspect"

  # Folder with a file:// local bare-repo origin exits 0 with tracker=null and questions (matching setup.sh).
  file_repo=$T/$CASE/file-repo
  pj_make_repo "$file_repo" main "file://$bare_origin"
  pj_run "$PJ_NOGIT" project inspect "$file_repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect file:// origin failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  jq -e '.defaultBranch == "main" and .tracker == null and (.questions | type == "array" and length > 0)' <<<"$PJ_OUT" >/dev/null \
    || fail "project inspect file:// origin JSON mismatch: $PJ_OUT"
  pj_assert_tmp_clean "file-repo inspect"

  # Folder with no origin, a pack setting "remote": "upstream", and feature/x checked out gets tracker and defaultBranch from upstream.
  upstream_repo=$T/$CASE/upstream-repo
  pj_make_repo "$upstream_repo" main
  git -C "$upstream_repo" remote add upstream "https://github.com/acme/app.git"
  pj_set_remote_head "$upstream_repo" upstream main
  mkdir -p "$upstream_repo/.conveyor"
  jq '.remote = "upstream" | .test.command = "true"' "$SRC/lib/test-pack.json" > "$upstream_repo/.conveyor/project.json"
  git -C "$upstream_repo" add .conveyor/project.json
  git -C "$upstream_repo" commit -q -m "set remote"
  git -C "$upstream_repo" checkout -q -b feature/x
  pj_run "$PJ_NOGIT" project inspect "$upstream_repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect upstream-repo failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  jq -e '
    .name == "app"
    and .defaultBranch == "main"
    and .remoteUrl == "https://github.com/acme/app.git"
    and .tracker.provider == "github"
    and .tracker.repo == "acme/app"
  ' <<<"$PJ_OUT" >/dev/null || fail "project inspect ignored pack remote upstream: $PJ_OUT"
  pj_assert_tmp_clean "upstream-repo inspect"

  # Folder with no origin, pack remote "upstream" (no refs/remotes/upstream/HEAD), and feature/x checked out queries ls-remote upstream.
  up_branch_repo=$T/$CASE/up-branch-repo
  pj_make_repo "$up_branch_repo" main
  git -C "$up_branch_repo" remote add upstream "$bare_origin"
  mkdir -p "$up_branch_repo/.conveyor"
  jq '.remote = "upstream" | .test.command = "true"' "$SRC/lib/test-pack.json" > "$up_branch_repo/.conveyor/project.json"
  git -C "$up_branch_repo" add .conveyor/project.json
  git -C "$up_branch_repo" commit -q -m "set remote"
  git -C "$up_branch_repo" checkout -q -b feature/x
  pj_run "$PJ_NOGIT" project inspect "$up_branch_repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect up-branch-repo failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  jq -e '.defaultBranch == "main" and .tracker == null' <<<"$PJ_OUT" >/dev/null \
    || fail "project inspect returned checked-out branch instead of upstream HEAD: $PJ_OUT"
  pj_assert_tmp_clean "up-branch-repo inspect"

  # Folder with an unparseable configured remote fails instead of turning TrackerError into tracker=null.
  bad_pack_repo=$T/$CASE/bad-pack-repo
  pj_make_repo "$bad_pack_repo" main "https://example.com/only-one.git"
  pj_set_remote_head "$bad_pack_repo" origin main
  pj_run "$PJ_NOGIT" project inspect "$bad_pack_repo" --json
  [ "$PJ_RC" = 1 ] && [[ $PJ_ERR == *'tracker detect failed'* ]] \
    || fail "project inspect should fail on unparseable remote: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  pj_assert_tmp_clean "bad-pack-repo inspect"
  pj_assert_no_model_calls "t_projectinspectbranchremote"
}

# Bug caught: http:// origins disallowed http in ls-remote, and failed ls-remote fell back to checked-out feature/x.
t_projectinspecthttp() {
  local PJ_NOGIT PJ_HOME PJ_DATA PJ_CFG PJ_TMP PJ_BIN PJ_CLAUDE_LOG PJ_SSH_LOG PJ_OUT PJ_ERR PJ_RC
  local http_repo real_git
  pj_setup_iso
  real_git=$(command -v git)
  http_repo=$T/$CASE/http-repo
  pj_make_repo "$http_repo" main "http://git.example.com/acme/app.git"
  git -C "$http_repo" checkout -q -b feature/x
  # stub: answers git ls-remote hermetically and asserts protocol.http.allow=always is passed for http:// origins.
  cat > "$PJ_BIN/git" <<EOF
#!/usr/bin/env bash
REAL_GIT=$(printf %q "$real_git")
joined=" \$* "
if [[ \$joined == *" ls-remote "* ]]; then
  if [[ \$joined != *"protocol.http.allow=always"* ]]; then
    echo "missing protocol.http.allow=always" >&2; exit 93
  fi
  if [ "\${PJ_FAIL_LS_REMOTE:-0}" = 1 ]; then exit 128; fi
  printf 'ref: refs/heads/main\tHEAD\n0000000000000000000000000000000000000000\tHEAD\n'
  exit 0
fi
exec "\$REAL_GIT" "\$@"
EOF
  chmod +x "$PJ_BIN/git" || fail "could not chmod http git stub"
  pj_run "$PJ_NOGIT" project inspect "$http_repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect http-repo failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  jq -e '.defaultBranch == "main"' <<<"$PJ_OUT" >/dev/null \
    || fail "project inspect did not read defaultBranch from http:// ls-remote: $PJ_OUT"
  PJ_FAIL_LS_REMOTE=1 pj_run "$PJ_NOGIT" project inspect "$http_repo" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect http-repo failed ls-remote: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  jq -e '.defaultBranch == null' <<<"$PJ_OUT" >/dev/null \
    || fail "project inspect fell back to checked-out branch when ls-remote failed: $PJ_OUT"
  pj_assert_tmp_clean "http-repo inspect"
  pj_assert_no_model_calls "t_projectinspecthttp"
}

# Bug caught: project inspect executed repo code (Gemfile via bundle exec) when inspecting a URL, failed to clone
# https/ssh addresses with safe flags, leaked token-only origin URLs from git stderr, or left temp copies behind.
t_projectinspecturl() {
  local PJ_NOGIT PJ_HOME PJ_DATA PJ_CFG PJ_TMP PJ_BIN PJ_CLAUDE_LOG PJ_SSH_LOG PJ_OUT PJ_ERR PJ_RC
  local seed bare tok_url fail_url real_git marker
  pj_setup_iso
  real_git=$(command -v git)
  seed=$T/$CASE/seed
  bare=$T/$CASE/remote.git
  marker=$T/$CASE/bundle-ran
  tok_url='https://glpat-user-tok@gitlab.example.com:8443/grp/sub/app.git'
  fail_url='https://ghp_tok_9876@github.example.com/acme/private.git'

  pj_make_repo "$seed" main
  printf 'source "https://rubygems.org"\n' > "$seed/Gemfile"
  git -C "$seed" add Gemfile
  git -C "$seed" commit -q -m "add Gemfile"
  git init -q --bare -b main "$bare"
  git -C "$seed" push -q "$bare" main

  # stub: fails the test if setup_q_eval_test_map runs `bundle exec` against an inspected repository's Gemfile.
  printf '#!/bin/sh\necho ran > %q\nexit 1\n' "$marker" > "$PJ_BIN/bundle"
  chmod +x "$PJ_BIN/bundle" || fail "could not chmod bundle stub"

  # stub: intercepts remote `git clone` URLs hermetically without network while asserting clone safety flags.
  cat > "$PJ_BIN/git" <<EOF
#!/usr/bin/env bash
REAL_GIT=$(printf %q "$real_git")
BARE=$(printf %q "$bare")
TOK_URL=$(printf %q "$tok_url")
FAIL_URL=$(printf %q "$fail_url")
args=("\$@")
is_clone=0
for a in "\${args[@]}"; do
  if [ "\$a" = clone ]; then is_clone=1; break; fi
done
if [ "\$is_clone" = 1 ]; then
  last="\${args[\${#args[@]}-1]}"
  prev="\${args[\${#args[@]}-2]}"
  if [ "\$prev" = "\$TOK_URL" ]; then
    [ "\${GIT_TERMINAL_PROMPT:-}" = 0 ] || { echo "missing GIT_TERMINAL_PROMPT=0" >&2; exit 97; }
    joined=" \${args[*]} "
    for need in "protocol.allow=never" "protocol.https.allow=always" "protocol.ssh.allow=always" "--depth 1" "--single-branch"; do
      [[ \$joined == *"\$need"* ]] || { echo "missing clone arg: \$need" >&2; exit 96; }
    done
    "\$REAL_GIT" clone -q --no-hardlinks -- "\$BARE" "\$last" || exit \$?
    "\$REAL_GIT" -C "\$last" remote set-url origin "\$TOK_URL" || exit \$?
    exit 0
  fi
  if [ "\$prev" = "\$FAIL_URL" ]; then
    echo "fatal: could not read Password for 'https://ghp_tok_9876@github.example.com': terminal prompts disabled" >&2
    exit 128
  fi
fi
exec "\$REAL_GIT" "\$@"
EOF
  chmod +x "$PJ_BIN/git" || fail "could not chmod git stub"

  pj_run "$PJ_NOGIT" project inspect "$tok_url" --json
  [ "$PJ_RC" = 0 ] && [ -z "$PJ_ERR" ] || fail "project inspect url failed: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  [ ! -e "$marker" ] || fail "project inspect executed bundle exec on untrusted Gemfile"
  [[ $PJ_OUT != *'glpat-user-tok'* ]] || fail "project inspect leaked token-in-username URL in output: $PJ_OUT"
  jq -e '
    .kind == "url"
    and .name == "app"
    and .defaultBranch == "main"
    and .hasUncommittedChanges == false
    and .remoteUrl == "https://gitlab.example.com:8443/grp/sub/app.git"
    and .tracker.provider == "gitlab"
    and .tracker.repo == "grp/sub/app"
    and (.questions | type == "array" and length > 0)
  ' <<<"$PJ_OUT" >/dev/null || fail "project inspect url JSON mismatch: $PJ_OUT"
  pj_assert_tmp_clean "url inspect"

  pj_run "$PJ_NOGIT" project inspect "$fail_url" --json
  [ "$PJ_RC" = 1 ] && [ -z "$PJ_OUT" ] && [ -n "$PJ_ERR" ] \
    || fail "project inspect failing url should exit 1: rc=$PJ_RC out=$PJ_OUT err=$PJ_ERR"
  [[ $PJ_ERR != *'ghp_tok_9876'* ]] || fail "project inspect leaked token-only origin URL: $PJ_ERR"
  [[ $PJ_ERR == *'https://github.example.com'* ]] || fail "project inspect did not keep redacted host in error: $PJ_ERR"
  pj_assert_tmp_clean "failing url inspect"
  pj_assert_no_model_calls "t_projectinspecturl"
}

# Bug caught: project inspect accepted an address with a password, a leading dash, or a scheme other than https/ssh,
# echoed the password in its refusal, raised a traceback on malformed IPv6 URLs, accepted calls without --json, or left a temp copy behind.
t_projectinspectrefusals() {
  local PJ_NOGIT PJ_HOME PJ_DATA PJ_CFG PJ_TMP PJ_BIN PJ_CLAUDE_LOG PJ_SSH_LOG PJ_OUT PJ_ERR PJ_RC bad
  pj_setup_iso

  for bad in \
    'https://user:s3cr3t-pass@github.example.com/acme/alpha.git' \
    'https://user:@github.com/acme/alpha.git' \
    'https://:s3cr3t-pass@github.example.com/acme/alpha.git' \
    'ssh://user:s3cr3t-pass@github.example.com/acme/alpha.git' \
    'user:s3cr3t-pass@github.example.com:acme/alpha.git' \
    '-u' \
    '--upload-pack=sh' \
    '-https://user:s3cr3t-pass@github.example.com/acme/alpha.git' \
    'http://github.com/acme/alpha.git' \
    'git://github.com/acme/alpha.git' \
    'file:///tmp/some-repo' \
    'ftp://example.com/repo.git' \
    'ext::sh -c echo' \
    'git+ssh://git@github.com/acme/alpha.git' \
    'https://[::1/acme/app.git' \
    'https://user:s3cr3t-pass@[::1/acme/app.git'; do
    pj_run "$PJ_NOGIT" project inspect "$bad" --json
    [ "$PJ_RC" = 2 ] && [ -z "$PJ_OUT" ] && [ -n "$PJ_ERR" ] \
      || fail "refusal failed for '$bad': rc=$PJ_RC out=$PJ_OUT err=$PJ_ERR"
    [[ $PJ_ERR != *'s3cr3t-pass'* ]] \
      || fail "refusal leaked password for '$bad': err=$PJ_ERR"
    [[ $PJ_ERR != *'Traceback'* ]] \
      || fail "refusal printed traceback for '$bad': err=$PJ_ERR"
    pj_assert_tmp_clean "refused target '$bad'"
  done

  # Extra argument containing credentials must not be echoed back.
  pj_run "$PJ_NOGIT" project inspect 'https://github.com/acme/alpha.git' 'https://user:s3cr3t-pass@github.example.com/acme/b.git' --json
  [ "$PJ_RC" = 2 ] && [ -z "$PJ_OUT" ] && [ -n "$PJ_ERR" ] && [[ $PJ_ERR != *'s3cr3t-pass'* ]] \
    || fail "extra arg refusal failed or leaked password: rc=$PJ_RC out=$PJ_OUT err=$PJ_ERR"
  pj_assert_tmp_clean "extra arg refusal"

  # Non-git directory and missing path fail cleanly without leaving temporary copies.
  pj_run "$PJ_NOGIT" project inspect "$PJ_NOGIT" --json
  [ "$PJ_RC" = 1 ] && [[ $PJ_ERR == *'not a git repository'* ]] \
    || fail "non-git directory should exit 1: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  pj_assert_tmp_clean "non-git directory"

  pj_run "$PJ_NOGIT" project inspect "$T/$CASE/does-not-exist" --json
  [ "$PJ_RC" = 2 ] || fail "missing path should exit 2: rc=$PJ_RC err=$PJ_ERR out=$PJ_OUT"
  pj_assert_tmp_clean "missing path"

  # --json is required (plain-text mode is not supported).
  pj_run "$PJ_NOGIT" project inspect "$PJ_NOGIT"
  [ "$PJ_RC" = 2 ] && [ -z "$PJ_OUT" ] && [[ $PJ_ERR == *'--json'* ]] \
    || fail "project inspect without --json should exit 2: rc=$PJ_RC out=$PJ_OUT err=$PJ_ERR"
  pj_assert_tmp_clean "missing --json"
  pj_assert_no_model_calls "t_projectinspectrefusals"
}

# Bug caught: project inspect omitted commit SHA or runnable pack commands, or executed a pack command while inspecting.
t_projectinspectcommands() {
  pj_setup_iso
  local repo=$T/$CASE/repo nopack=$T/$CASE/nopack marker=$T/$CASE/ran.marker sha1 sha2
  pj_make_repo "$nopack" main
  sha1=$(git -C "$nopack" rev-parse HEAD)
  pj_run "$PJ_NOGIT" project inspect "$nopack" --json
  [ "$PJ_RC" = 0 ] || fail "inspect without pack failed: rc=$PJ_RC err=$PJ_ERR"
  jq -e --arg s "$sha1" '.commit == $s and .commands == []' <<<"$PJ_OUT" >/dev/null \
    || fail "expected commit=$sha1 and empty commands without pack: $PJ_OUT"

  pj_make_repo "$repo" main
  mkdir -p "$repo/.conveyor"
  jq -n --arg cmd "touch $marker" '{
    owner: {name: "Dana"},
    labels: {built: "built", followup: "followup", type: "type", priorities: ["P1"], areaPrefix: "area:", nonProductAreas: []},
    productPaths: ["src/"],
    test: {command: "pytest"},
    linkFromMain: [],
    push: {env: {}},
    remote: "origin",
    defaultBranch: "main",
    models: {},
    worktree: {setup: "npm ci"},
    lint: {commands: [
      {files: ["*.md"], run: $cmd, fix: ($cmd + " {files}")},
      {files: ["*.md"], size: {file: 1000, exempt: "exempt.txt"}}
    ]}
  }' > "$repo/.conveyor/project.json"
  git -C "$repo" add .conveyor/project.json && git -C "$repo" commit -q -m "add pack"
  sha2=$(git -C "$repo" rev-parse HEAD)
  pj_run "$PJ_NOGIT" project inspect "$repo" --json
  [ "$PJ_RC" = 0 ] || fail "inspect with pack failed: rc=$PJ_RC err=$PJ_ERR"
  [ ! -e "$marker" ] || fail "project inspect executed a command from the pack"
  jq -e --arg s "$sha2" --arg cmd "touch $marker" '
    .commit == $s
    and (.commands | map([.field, .command]) == [
      ["test.command", "pytest"],
      ["worktree.setup", "npm ci"],
      ["lint.commands[0].run", $cmd],
      ["lint.commands[0].fix", ($cmd + " {files}")]
    ])
  ' <<<"$PJ_OUT" >/dev/null || fail "unexpected inspect commit/commands: $PJ_OUT"
  pj_assert_tmp_clean "t_projectinspectcommands"
  pj_assert_no_model_calls "t_projectinspectcommands"
}

# Bug caught (E2): pylib/project.py rejected authRef.user and lib/projectadd.sh dropped --user when saving or matching Jira credentials.
t_projectjiraauthuser() {
  pj_setup_iso
  local repo=$T/$CASE/jira-repo ans=$T/$CASE/answers.json xdg=$T/$CASE/xdg state=$T/$CASE/job.json spec out rc=0
  mkdir -p "$xdg"
  pj_make_repo "$repo" main
  jq -n '{
    name: "jira-demo",
    setupArgs: [],
    tracker: {type: "jira", host: "https://example.atlassian.net", project: "CHK", authRef: "jira-chk"},
    authRef: {ref: "jira-chk", type: "jira", method: "token", host: "https://example.atlassian.net", user: "dev@example.com"}
  }' > "$ans"
  out=$(printf 'jira-tok-test-1234\n' | XDG_CONFIG_HOME="$xdg" PYTHONPATH="$SRC" python3 -S -m pylib.project _validate-add "$repo" --answers "$ans" --has-token 2>&1) || rc=$?
  [ "$rc" = 0 ] && jq -e '.authRef.user == "dev@example.com"' <<<"$out" >/dev/null \
    || fail "project _validate-add dropped authRef.user (rc=$rc): $out"

  # Save token with user via real projectadd.sh helper, then verify saved-token matching checks user.
  spec=$out
  printf '{"savedAuthRef":""}\n' > "$state"
  out=$(XDG_CONFIG_HOME="$xdg" PA_TOKEN='jira-tok-test-1234' STATE="$state" bash -c '
    set -euo pipefail; HERE=$1; . "$HERE/lib/portable.sh"; p_path; p_tools; . "$HERE/lib/projectadd.sh"
    _pa_state_path() { printf "%s\n" "$STATE"; }
    _pa_state_write() { printf "%s\n" "$2" > "$STATE"; }
    _pa_step_credential j1 "$2"
    _pa_saved_token_matches "$2"
    bad=$(jq -c ".authRef.user = \"other@example.com\"" <<<"$2")
    if _pa_saved_token_matches "$bad"; then echo "WRONG_USER_MATCHED"; exit 1; fi
  ' _ "$SRC" "$spec" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "_pa_step_credential/_pa_saved_token_matches failed for Jira user (rc=$rc): $out"
  out=$(XDG_CONFIG_HOME="$xdg" bash "$SRC/conveyor.sh" tracker auth list --json) || fail "tracker auth list failed"
  jq -e 'any(.[]; .ref == "jira-chk" and .user == "dev@example.com")' <<<"$out" >/dev/null \
    || fail "saved Jira authRef missing user: $out"

  # _validate-add without --has-token rejects mismatched user against the saved ref.
  jq '.authRef.user = "other@example.com"' "$ans" > "$ans.bad"
  out=$(XDG_CONFIG_HOME="$xdg" PYTHONPATH="$SRC" python3 -S -m pylib.project _validate-add "$repo" --answers "$ans.bad" 2>&1) && rc=0 || rc=$?
  [ "$rc" = 2 ] && [[ $out == *'user'* ]] \
    || fail "expected exit 2 mentioning user mismatch, got rc=$rc: $out"
  pj_assert_no_model_calls "t_projectjiraauthuser"
}
