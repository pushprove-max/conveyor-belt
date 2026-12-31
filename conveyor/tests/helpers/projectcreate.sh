#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared stand-in git and GitHub helpers for projectcreate.test.sh, projectcreate2.test.sh and projectcreate3.test.sh.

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
      # The commit step asks for a branch on origin after its push.
      if [ -n "\$dir" ] && [ "\${args[i+3]:-}" = origin ]; then
        exec "\$REAL_GIT" ls-remote --exit-code -- "\$BARE" "\${args[i+4]}"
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

# Pre-seed a repository on the stateful stand-in GitHub created by pc_write_github_stub.
pc_seed_github_repo() { # <gh_state_dir> <owner/name> <is_private:true|false> [bare_source]
  local st_dir=$1 full=$2 priv=$3 src=${4:-} key rdir id_n=0
  key=${full//\//__}
  rdir=$st_dir/repos/$key
  mkdir -p "$rdir" || fail "could not create seeded gh repo dir $rdir"
  if [ -n "$src" ]; then
    git clone -q --bare "$src" "$rdir/bare.git" || fail "could not clone seeded repo from $src"
  else
    git init -q --bare -b main "$rdir/bare.git" || fail "could not init seeded bare repo"
  fi
  [ ! -f "$st_dir/id.seq" ] || read -r id_n < "$st_dir/id.seq"
  id_n=$((id_n + 1)); printf '%s\n' "$id_n" > "$st_dir/id.seq"
  jq -cn --arg i "R_stub_$id_n" --arg n "$full" --arg u "https://github.com/$full" --argjson p "$priv" \
    '{id: $i, nameWithOwner: $n, url: $u, isPrivate: $p}' > "$rdir/meta.json" || fail "could not write seeded repo meta"
}

# stub: wrap real git so ls-remote/push for github.com (HTTPS or SSH) hit <gh_state_dir>/repos bare repos and selected steps can fail cleanly.
pc_write_github_git_stub() { # <bin_dir> <gh_state_dir> <real_git>
  local bin_dir=$1 st_dir=$2 real_git=$3
  cat > "$bin_dir/git" <<EOF
#!/usr/bin/env bash
ST_DIR=${st_dir@Q}
REAL_GIT=${real_git@Q}
require_gh_auth() {
  [[ \$url == https://github.com/* ]] || return 0
  [[ \$GH_PROMPT_DISABLED == 1 && \${GH_HOST:-github.com} == github.com &&
     " \$* " == *" -c credential.https://github.com.helper= -c credential.https://github.com.helper=!gh auth git-credential "* ]] ||
    { echo "missing gh sign-in for \$*" >&2; exit 128; }
}
args=("\$@")
dir=''
for ((i = 0; i < \${#args[@]}; i++)); do
  case "\${args[i]}" in
    -c) ((i++)) ;;
    -C) dir=\${args[i+1]}; ((i++)) ;;
    ls-remote)
      url=\${args[\${#args[@]}-1]}
      # Settings verification asks for a branch on origin after the push.
      if [ -n "\$dir" ] && [ "\${args[i+3]:-}" = origin ]; then
        url=\$("\$REAL_GIT" -C "\$dir" remote get-url origin) || exit \$?
        require_gh_auth "\$@"
      fi
      if [ "\$url" = "https://github.com/example/fail-tpl.git" ]; then
        printf '0123456789abcdef0123456789abcdef01234567\trefs/heads/main\n'
        exit 0
      fi
      if [[ \$url == https://github.com/*.git ]] || [[ \$url == git@github.com:*.git ]]; then
        if [[ \$url == https://github.com/*.git ]]; then full=\${url#https://github.com/}; else full=\${url#git@github.com:}; fi
        full=\${full%.git}
        key=\${full//\//__}
        bare=\$ST_DIR/repos/\$key/bare.git
        [ -d "\$bare" ] && exec "\$REAL_GIT" -c "url.\$bare.insteadOf=\$url" "\$@"
      fi
      break ;;
    clone)
      if [ -f "\$ST_DIR/fail-copy" ] && [ "\${args[\${#args[@]}-2]}" = "https://github.com/example/fail-tpl.git" ]; then
        echo "fatal: stub template clone failure" >&2; exit 128
      fi
      break ;;
    commit)
      if [ -f "\$ST_DIR/fail-first-commit" ] && [[ " \$* " == *" Initial commit "* ]]; then
        rm -f "\$ST_DIR/fail-first-commit"
        echo "fatal: stub first commit failure" >&2; exit 128
      fi
      if [ -f "\$ST_DIR/fail-pack-commit" ] && [[ " \$* " == *" Add the Conveyor pack "* ]]; then
        rm -f "\$ST_DIR/fail-pack-commit"
        echo "fatal: stub pack commit failure" >&2; exit 128
      fi
      if [ -f "\$ST_DIR/fail-doctor-after-commit" ] && [[ " \$* " == *" Add the Conveyor pack "* ]]; then
        rm -f "\$ST_DIR/fail-doctor-after-commit"
        touch "\$ST_DIR/fail-auth-status"
      fi
      break ;;
    push)
      if [ -n "\$dir" ]; then
        url=\$("\$REAL_GIT" -C "\$dir" remote get-url origin 2>/dev/null || :)
        if [[ \$url == https://github.com/*.git ]] || [[ \$url == git@github.com:*.git ]]; then
          require_gh_auth "\$@"
          if [[ " \$* " == *" -- "* ]] && [ -f "\$ST_DIR/reject-settings" ]; then
            echo "settings rejected" >&2; exit 128
          fi
          if [ -f "\$ST_DIR/fail-push-once" ]; then
            rm -f "\$ST_DIR/fail-push-once"
            echo "fatal: stub push failure" >&2; exit 128
          fi
          if [[ \$url == https://github.com/*.git ]]; then full=\${url#https://github.com/}; else full=\${url#git@github.com:}; fi
          full=\${full%.git}
          key=\${full//\//__}
          bare=\$ST_DIR/repos/\$key/bare.git
          [ -d "\$bare" ] || { echo "fatal: repository '\$url' not found" >&2; exit 128; }
          printf 'prompt_disabled=%s url=%s args=%s\n' "\${GH_PROMPT_DISABLED:-}" "\$url" "\$*" >> "\$ST_DIR/push.log"
          "\$REAL_GIT" -C "\$dir" push -q "\$bare" main:refs/heads/main || exit \$?
          "\$REAL_GIT" -C "\$dir" update-ref refs/remotes/origin/main main || exit \$?
          "\$REAL_GIT" -C "\$dir" config branch.main.remote origin || exit \$?
          "\$REAL_GIT" -C "\$dir" config branch.main.merge refs/heads/main || exit \$?
          exit 0
        fi
      fi
      break ;;
  esac
done
exec "\$REAL_GIT" "\$@"
EOF
  chmod +x "$bin_dir/git" || fail "could not chmod github git stub"
}

# Append repo view/create/refs and label handlers for pc_write_github_stub's stand-in gh script.
pc_append_gh_repo_cases() { # <gh_script_path>
  cat >> "$1" <<'EOF'
  "repo view")
    full=${3:-}
    if [ -z "$full" ] || [[ $full == -* ]]; then
      url=$("$REAL_GIT" remote get-url origin 2>/dev/null || :)
      if [[ $url == https://github.com/*.git ]]; then
        full=${url#https://github.com/}; full=${full%.git}
      elif [[ $url == git@github.com:*.git ]]; then
        full=${url#git@github.com:}; full=${full%.git}
      fi
    fi
    if [ -f "$ST_DIR/view-fail" ]; then
      echo "HTTP 502: Bad Gateway" >&2; exit 1
    fi
    if [ -f "$ST_DIR/view-fail-once" ]; then
      rm -f "$ST_DIR/view-fail-once"
      echo "HTTP 502: Bad Gateway" >&2; exit 1
    fi
    key=${full//\//__}
    rdir=$ST_DIR/repos/$key
    if [ ! -f "$rdir/meta.json" ]; then
      echo "GraphQL: Could not resolve to a Repository with the name '$full'. (repository)" >&2
      exit 1
    fi
    refs=$("$REAL_GIT" -C "$rdir/bare.git" for-each-ref 2>/dev/null || :)
    empty=true; [ -z "$refs" ] || empty=false
    jq -c --argjson e "$empty" '. + {isEmpty: $e, visibility: (if .isPrivate then "PRIVATE" else "PUBLIC" end)}' "$rdir/meta.json"
    exit 0 ;;
  "repo create")
    full=${3:-}
    vis=${4:-}
    case "$vis" in
      --private) priv=true ;;
      --public) priv=false ;;
      *) echo "stub gh repo create requires --private or --public, got: $*" >&2; exit 2 ;;
    esac
    key=${full//\//__}
    rdir=$ST_DIR/repos/$key
    if [ -f "$rdir/meta.json" ]; then
      echo "GraphQL: Name already exists on this account" >&2; exit 1
    fi
    mkdir -p "$rdir" && "$REAL_GIT" init -q --bare -b main "$rdir/bare.git" || exit 1
    id_n=0; [ ! -f "$ST_DIR/id.seq" ] || read -r id_n < "$ST_DIR/id.seq"
    id_n=$((id_n + 1)); printf '%s\n' "$id_n" > "$ST_DIR/id.seq"
    jq -cn --arg i "R_stub_$id_n" --arg n "$full" --arg u "https://github.com/$full" --argjson p "$priv" \
      '{id: $i, nameWithOwner: $n, url: $u, isPrivate: $p}' > "$rdir/meta.json" || exit 1
    c=0; [ ! -f "$ST_DIR/create.count" ] || read -r c < "$ST_DIR/create.count"
    printf '%s\n' "$((c + 1))" > "$ST_DIR/create.count"
    if [ -f "$ST_DIR/fail-after-create-once" ]; then
      rm -f "$ST_DIR/fail-after-create-once"
      echo "connection reset by peer" >&2
      exit 1
    fi
    if [ -f "$ST_DIR/fail-view-after-create-once" ]; then
      rm -f "$ST_DIR/fail-view-after-create-once"
      touch "$ST_DIR/view-fail-once"
    fi
    echo "https://github.com/$full"
    exit 0 ;;
  "api repos/"*)
    path=${2:-}
    rest=${path#repos/}
    full=${rest%/git/refs}
    key=${full//\//__}
    rdir=$ST_DIR/repos/$key
    if [ ! -d "$rdir/bare.git" ]; then
      echo "HTTP 404: Not Found" >&2; exit 1
    fi
    refs=$("$REAL_GIT" -C "$rdir/bare.git" for-each-ref --format='%(refname) %(objectname)' 2>/dev/null || :)
    if [ -z "$refs" ]; then
      echo "HTTP 409: Git Repository is empty." >&2; exit 1
    fi
    jq -Rsc 'split("\n") | map(select(length > 0) | split(" ") | {ref: .[0], object: {sha: .[1]}})' <<<"$refs"
    exit 0 ;;
  "label list")
    case " $* " in *" --limit 1 "*) echo '[]'; exit 0 ;; esac
    if [ -f "${PA_FAIL_LABEL_ONCE:-}" ]; then
      rm -f "$PA_FAIL_LABEL_ONCE"
      echo "stub gh label list failed once" >&2
      exit 1
    fi
    ;;
esac
exec "$REAL_GH" "$@"
EOF
}

# stub: stateful stand-in gh + git backed by <gh_state_dir>/repos so repo create/view/refs and git push share real bare repos.
pc_write_github_stub() { # <bin_dir> <gh_state_dir>
  local bin_dir=$1 st_dir=$2 real_git
  real_git=$(command -v git)
  mkdir -p "$st_dir/repos" || fail "could not create gh stub state dir"
  # stub: stateful stand-in gh backed by real bare repos for repo create/view/refs, private/--public, and fail-after-create.
  cat > "$bin_dir/gh" <<EOF
#!/usr/bin/env bash
ST_DIR=${st_dir@Q}
REAL_GIT=${real_git@Q}
REAL_GH=${G@Q}/gh
printf 'prompt_disabled=%s args=%s\n' "\${GH_PROMPT_DISABLED:-}" "\$*" >> "\$ST_DIR/gh.log"
signed=\${STUB_GH_SIGNED_IN:-1}
owner=\${STUB_GH_OWNER:-octocat}
case "\${1:-} \${2:-}" in
  "auth token")
    [ "\$signed" = 1 ] || { echo "no oauth token found for github.com" >&2; exit 1; }
    echo "stub-gh-tok"; exit 0 ;;
  "auth status")
    [ "\$signed" = 1 ] || { echo "You are not logged into any GitHub hosts." >&2; exit 1; }
    [ ! -f "\$ST_DIR/fail-auth-status" ] || { echo "stub gh auth status failed" >&2; exit 1; }
    printf 'github.com\n  ✓ Logged in to github.com account %s (keyring)\n  - Active account: true\n' "\$owner"
    exit 0 ;;
  "config get")
    [ "\${3:-}" = git_protocol ] || { echo "unexpected gh config get: \$*" >&2; exit 1; }
    printf '%s\n' "\${STUB_GH_PROTOCOL:-https}"
    exit 0 ;;
  "api user")
    [ "\$signed" = 1 ] || { echo "HTTP 401: Bad credentials" >&2; exit 1; }
    printf '%s\n' "\$owner"; exit 0 ;;
EOF
  pc_append_gh_repo_cases "$bin_dir/gh"
  chmod +x "$bin_dir/gh" || fail "could not chmod github stub"
  pc_write_github_git_stub "$bin_dir" "$st_dir" "$real_git"
}

# Run _pa_step_repository directly for <job_id> against <pa_bin> and <pa_jobs>.
pc_step_repo_direct() { # <pa_bin> <pa_jobs> <job_id>
  PATH="$1:$PATH" PA_W_ID="$3" bash -c '
    HERE=$1; PA_DIR=$2; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"
    _pa_step_repository "$3"
  ' _ "$SRC" "$2" "$(cat "$2/$3.job.json")" 2>&1
}

# Run _pa_step_push directly for <job_id> against <pa_bin> and <pa_jobs>.
pc_step_push_direct() { # <pa_bin> <pa_jobs> <job_id>
  PATH="$1:$PATH" PA_W_ID="$3" bash -c '
    HERE=$1; PA_DIR=$2; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"
    _pa_step_push "$3"
  ' _ "$SRC" "$2" "$(cat "$2/$3.job.json")" 2>&1
}

# Validate a `project create` call and set PA_SPEC to its spec JSON.
pc_validate_create() { # <project create args...> -> sets PA_SPEC
  pa_load_check_libs
  PA_SPEC=$(HERE=$SRC PATH="$PA_BIN:$PATH" pymod_run project pylib.project _validate-create "$@" 2>&1) \
    || fail "could not validate project create ($*): $PA_SPEC"
}

# Read the control record and every issue of the new project <dir>, whose tracker is local. waits is what the pick
# reads in an issue's body as its dependencies (DEPS, lib/prompts.sh).
pc_skeleton() { # <dir> -> sets PC_CTL, PC_ISSUES
  PC_CTL=$(cd "$1" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN=$1 bash "$X" control) || fail "could not read the control record of $1"
  PC_ISSUES=$(pc_local "$1" '. "$1/lib/prompts.sh" && tracker_call list_issues "{\"state\":\"all\"}" | jq -c "$DEPS"'\''map(. + {waits: (needs + farneeds + baddeps)})'\') \
    || fail "could not read the issues of $1"
}

# Run <code> with the engine loaded for the new project <dir>; $1 there is the engine's folder.
pc_local() { # <dir> <code>
  (cd "$1" && CONVEYOR_MAIN=$1 bash -c '. "$1/conveyor.sh" state-dir >/dev/null && . "$1/lib/tracker.sh" && '"$2" _ "$SRC")
}

# Forget the issue in the job's state, as when the tracker filed it but the job stopped before it recorded it.
pc_forget_skeleton() { # <job_id>
  local st=$PA_JOBS/$1.state.json
  jq 'del(.skeletonIssue)' "$st" > "$st.new" && mv "$st.new" "$st" || fail "could not drop the issue from $st"
}

# Run the real steps of an empty `--home local` create up to the pack, with no --about.
pc_local_ready() { # -> sets PC_DST, PA_JOB_ID, PA_ST and what pa_fresh_sample sets
  local step
  pa_fresh_sample "$CASE"
  PC_DST=$T/$CASE/app
  jq -n '{setupArgs: ["--owner", "Dana", "--fast-lane", "no", "--research-lane", "no", "--survey", "no", "--pin"]}' \
    > "$T/$CASE/answers.json" || fail "could not write answers"
  pc_validate_create --name app --folder "$PC_DST" --starter empty --home local --answers "$T/$CASE/answers.json"
  pa_init_job "$PA_SPEC" pc-local
  for step in mkdir copy first-commit repository push setup; do
    pa_run_step "$step"
    [ "$PA_STEP_RC" = 0 ] || fail "local create $step step failed (rc=$PA_STEP_RC): $PA_ST"
  done
}

# PATH without the folders that hold <cli>. A folder of links to the other programs of $G stands in for $G.
pc_path_without() { # <cli>
  local d f out=$T/$CASE/without-$1
  mkdir -p "$out" || fail "could not create $out"
  for f in "$G"/*; do
    [ ! -x "$f" ] || [ "${f##*/}" = "$1" ] || ln -s "$f" "$out/" || fail "could not link $f"
  done
  while IFS= read -r -d : d; do
    [ -x "$d/$1" ] || out+=:$d
  done <<<"$PATH:"
  printf '%s\n' "$out"
}

# Build the saved pre-push GitHub `project create` stage once per runner into <folder>.
pc_before_push_make() ( # <folder>
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC gh_st ans dst
  pa_fresh_sample "${1#"$T/"}"
  trap - EXIT # keep the pinned version folder read-only for template copies
  gh_st=$T/$CASE/gh-state
  ans=$T/$CASE/answers.json
  dst=$T/$CASE/pc-app
  pc_write_github_stub "$PA_BIN" "$gh_st"
  jq -n '{
    setupArgs: [
      "--owner", "Dana",
      "--fast-lane", "no", "--research-lane", "no",
      "--survey", "no", "--pin"
    ]
  }' > "$ans" || fail "could not write pre-push template answers"
  pc_validate_create --name pc-app --folder "$dst" --starter empty --home github --answers "$ans"
  pa_init_job "$PA_SPEC" pc-before-push
  for step in check mkdir copy first-commit; do
    pa_run_step "$step"
    [ "$PA_STEP_RC" = 0 ] || fail "pre-push template $step step failed (rc=$PA_STEP_RC): $PA_ST"
  done
  rm -f "$gh_st/gh.log" "$CONVEYOR_TERM_SOCKET"
)

# Shared immutable pre-push create template, made once per run; sets PC_BEFORE_PUSH_TPL.
pc_before_push_tpl() {
  template pc_before_push pc_before_push_make || fail "the pre-push project create stage was not made"
  PC_BEFORE_PUSH_TPL=$T/$(readlink "$FIXTURE.pc_before_push")
}

# Copy the saved pre-push GitHub create stage into $T/<name> with its own paths.
# Sets PA_URL, PA_HOST, PA_MACH, PA_JOBS, PA_BIN, PA_JOB_ID, PA_ST, PC_GH_ST, PC_DST, PC_ANS, S, G, D, X, and XDG/CLAUDE env vars.
pc_before_push() { # <name>
  export CASE=$1
  doctortpl
  pc_before_push_tpl
  sampleenv
  export XDG_DATA_HOME=$T/$CASE/data
  doctor_copy_tpl "$PC_BEFORE_PUSH_TPL" "$T/$CASE"
  termsock || fail "the conveyor-term socket fixture was not made"
  doctorpath "$DOCTORTPL/code"
  PA_URL=https://github.com/example/sample.git
  # shellcheck disable=SC2034 # read by callers sourcing helpers/projectadd.sh
  PA_HOST=${XDG_CONFIG_HOME}/conveyor/host.json
  PA_MACH=${XDG_CONFIG_HOME}/conveyor/machine
  PA_JOBS=$PA_MACH/project-jobs
  PA_BIN=$T/$CASE/pabin
  PA_JOB_ID=pc-before-push
  PC_GH_ST=$T/$CASE/gh-state
  PC_DST=$T/$CASE/pc-app
  PC_ANS=$T/$CASE/answers.json
  PA_ST=$(<"$PA_JOBS/$PA_JOB_ID.state.json") || fail "could not read saved create job state"
}
