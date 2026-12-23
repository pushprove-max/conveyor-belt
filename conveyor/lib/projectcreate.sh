# SPDX-License-Identifier: Apache-2.0
# Steps and CLI entry point for `conveyor.sh project create` (split from lib/projectadd.sh and sourced by it).

_pa_auto_pin_local() { # <spec_json>
  ownclone && jq -e '.kind == "create" and .home == "local" and (any(.setupArgs[]?; . == "--pin") | not)' <<<"$1" >/dev/null 2>&1
}

_pa_check_remote_refs() { # <url> <safe_url> <noun> <empty|nonempty>
  local url=$1 safe_url=$2 noun=$3 expect=$4 out='' err='' err_f='' rc=0
  err_f=$(mktemp "$PA_DIR/git-ls-remote.XXXXXX") || { echo "could not check $noun $safe_url"; return 1; }
  # Capture stderr separately so SSH warnings/banners do not look like advertised refs on stdout.
  out=$(_pa_git_remote 30 ls-remote -- "$url" 2>"$err_f") || rc=$?
  err=$(<"$err_f")
  rm -f "$err_f"
  if [ "$rc" != 0 ]; then
    err=${err//$'\n'/; }
    [ -n "$err" ] || err=${out//$'\n'/; }
    echo "could not inspect $noun $safe_url: $(_pa_redact_url_text "${err:-exit $rc}" "$url" "$safe_url")"
    return 1
  fi
  case $expect in
    empty)
      if [ -n "$out" ]; then
        echo "$noun $safe_url already has commits"
        return 1
      fi
      ;;
    nonempty)
      if [ -z "$out" ]; then
        echo "$noun repository $safe_url is empty"
        return 1
      fi
      ;;
    *)
      echo "invalid remote check '$expect'"
      return 1
      ;;
  esac
}

_pa_check_empty_remote() { # <url>
  _pa_check_remote_refs "$1" "$1" repository empty
}

_pa_redact_url_text() { # <text> <raw_url> <safe_url>
  local s=${1:-} raw=${2:-} safe=${3:-} prefix='' rest='' authority='' user=''
  if [ -n "$raw" ] && [ "$raw" != "$safe" ]; then
    s=${s//"$raw"/"$safe"}
    if [[ $raw == *"://"* ]]; then
      prefix=${raw%%://*}://
      rest=${raw#*://}
      authority=${rest%%/*}
      if [[ $authority == *"@"* ]]; then
        user=${authority%@*}
        s=${s//"${prefix}${user}@"/"$prefix"}
      fi
    fi
  fi
  _pa_redact "$s"
}

_pa_check_template_remote() { # <url> <safe_url>
  _pa_check_remote_refs "$1" "$2" template nonempty
}

_pa_step_mkdir() { # <spec_json>
  local dir
  dir=$(jq -r '.targetDir' <<<"$1")
  _pa_check_empty_dir "$dir" || return 1
  mkdir -p "$dir" || { echo "could not create folder $dir"; return 1; }
  echo "created $dir"
}

_pa_ensure_copy_parent() { # <root_dir> <rel_path>
  local root=$1 rel=$2 parent='' cur=$1 seg='' cur_rel=''
  local -a parts=()
  if [ -L "$root" ]; then
    echo "refusing to copy into symlink target folder $root; use a real folder or remove the symlink and run project retry"
    return 1
  fi
  [ -d "$root" ] || { echo "target folder $root is not a directory"; return 1; }
  [[ $rel == */* ]] || return 0
  parent=${rel%/*}
  IFS='/' read -r -a parts <<<"$parent"
  for seg in "${parts[@]}"; do
    [ -n "$seg" ] || continue
    cur=$cur/$seg
    cur_rel=${cur_rel:+$cur_rel/}$seg
    if [ -L "$cur" ]; then
      echo "refusing to follow symlink $cur_rel inside $root; remove it or empty $root and run project retry"
      return 1
    fi
    if [ -e "$cur" ]; then
      [ -d "$cur" ] || { echo "cannot create folder $cur_rel inside $root: a file already exists there"; return 1; }
    else
      mkdir -- "$cur" || { echo "could not create folder $cur_rel inside $root"; return 1; }
    fi
  done
}

_pa_copy_template_url() { # <target_dir> <starter_url> <safe_starter> <spec_json>
  local dir=$1 starter=$2 safe_starter=$3 spec=${4:-'{}'} tmp='' src_dir='' err='' entry='' meta='' rel='' mode='' f='' dst='' parent='' pass='' i=0 count=0
  local -a modes=() rels=()
  local -A symlinks=()
  tmp=$(mktemp -d "$PA_DIR/template.XXXXXX") || { echo "could not create temporary template folder"; return 1; }
  src_dir=$tmp/repo
  if ! err=$(_pa_git_remote 60 clone --depth 1 --single-branch -- "$starter" "$src_dir" 2>&1); then
    rm -rf -- "$tmp"
    echo "could not clone template $safe_starter: $(_pa_redact_url_text "${err//$'\n'/; }" "$starter" "$safe_starter")"
    return 1
  fi
  if ! err=$(_pa_verify_reviewed "$src_dir" "$spec"); then
    rm -rf -- "$tmp"
    printf '%s\n' "$err"
    return 1
  fi
  if ! git -C "$src_dir" ls-files -s -z >"$tmp/files"; then
    rm -rf -- "$tmp"
    echo "could not list files of template $safe_starter"
    return 1
  fi
  # Validate every entry before writing into $dir so a refused template leaves $dir clean.
  while IFS= read -r -d '' entry; do
    meta=${entry%%$'\t'*}
    rel=${entry#*$'\t'}
    mode=${meta%% *}
    case "/$rel/" in
      "//"|*/./*|*/../*|*//*|/.git/*)
        rm -rf -- "$tmp"
        echo "unsupported template entry $rel; remove it from the template and run project retry, or start a new project create with another --starter"
        return 1
        ;;
    esac
    case $mode in
      120000) symlinks[$rel]=1 ;;
      100644|100755) ;;
      *)
        rm -rf -- "$tmp"
        echo "unsupported template entry $rel (mode $mode); remove it from the template and run project retry, or start a new project create with another --starter"
        return 1
        ;;
    esac
    modes+=("$mode")
    rels+=("$rel")
  done <"$tmp/files"
  if [ "${#rels[@]}" -eq 0 ]; then
    rm -rf -- "$tmp"
    echo "template '$safe_starter' has no files"
    return 1
  fi
  # Reject any entry whose parent path is a symlink tracked in the same template.
  for rel in "${rels[@]}"; do
    parent=$rel
    while [[ $parent == */* ]]; do
      parent=${parent%/*}
      if [ -n "${symlinks[$parent]+x}" ]; then
        rm -rf -- "$tmp"
        echo "unsupported template entry $rel (parent $parent is a symlink); remove it from the template and run project retry, or start a new project create with another --starter"
        return 1
      fi
    done
  done
  # Copy regular files before symlinks so no symlink from this template can redirect a file write.
  for pass in file symlink; do
    for ((i = 0; i < ${#rels[@]}; i++)); do
      mode=${modes[i]}
      rel=${rels[i]}
      if [ "$pass" = file ]; then [ "$mode" != 120000 ] || continue
      else [ "$mode" = 120000 ] || continue; fi
      f=$src_dir/$rel
      dst=$dir/$rel
      _pa_ensure_copy_parent "$dir" "$rel" || { rm -rf -- "$tmp"; return 1; }
      if [ "$pass" = file ]; then
        if ! rm -f -- "$dst" || ! cp -- "$f" "$dst" || ! chmod u+w -- "$dst"; then
          rm -rf -- "$tmp"
          echo "could not copy template file $rel"
          return 1
        fi
      elif ! rm -f -- "$dst" || ! cp -P -- "$f" "$dst"; then
        rm -rf -- "$tmp"
        echo "could not copy template symlink $rel"
        return 1
      fi
      count=$((count + 1))
    done
  done
  rm -rf -- "$tmp"
  echo "copied $count starter file(s) into $dir"
}

_pa_step_copy() { # <spec_json>
  local dir starter starter_kind safe_starter src_dir f rel dst count=0
  IFS=$'\037' read -r dir starter starter_kind safe_starter < <(
    jq -r '[.targetDir, .starter, .starterKind // "", .safeStarter // ""] | join("\u001f")' <<<"$1"
  )
  case $starter_kind in
    builtin)
      src_dir=$HERE/starters/$starter
      [ -d "$src_dir" ] || { echo "starter '$starter' not found at $src_dir"; return 1; }
      while IFS= read -r -d '' f; do
        rel=${f#"$src_dir"/}
        dst=$dir/$rel
        _pa_ensure_copy_parent "$dir" "$rel" || return 1
        if ! rm -f -- "$dst" || ! cp -- "$f" "$dst" || ! chmod u+w -- "$dst"; then
          echo "could not copy starter file $rel"
          return 1
        fi
        count=$((count + 1))
      done < <(find "$src_dir" -type f ! -path '*/__pycache__/*' ! -name '*.py[cod]' -print0 | LC_ALL=C sort -z)
      [ "$count" -gt 0 ] || { echo "starter '$starter' has no files"; return 1; }
      echo "copied $count starter file(s) into $dir"
      ;;
    url)
      _pa_copy_template_url "$dir" "$starter" "$safe_starter" "$1"
      ;;
    *)
      echo "unsupported starterKind '$starter_kind'"
      return 1
      ;;
  esac
}

_pa_step_first_commit() { # <spec_json>
  local dir
  dir=$(jq -r '.targetDir' <<<"$1")
  if [ ! -e "$dir/.git" ]; then
    git -C "$dir" init -q -b main || { echo "could not initialize git repository in $dir"; return 1; }
  fi
  if git -C "$dir" rev-parse -q --verify HEAD >/dev/null 2>&1; then
    echo "first commit already exists"
    return 0
  fi
  # Force-add so tracked template files that match .gitignore or a global ignore file stay committed.
  git -C "$dir" add -f -A && git -C "$dir" commit -q -m "Initial commit" \
    || { echo "could not create first commit in $dir"; return 1; }
  echo "created first commit in $dir"
}

_pa_github_host() { # <spec_json>
  local thost=''
  thost=$(jq -r 'if .tracker.type == "github" then (.tracker.host // "") else "" end' <<<"$1") || thost=''
  if [ -n "$thost" ]; then
    printf '%s\n' "$thost"
  elif [ -n "${GH_HOST:-}" ]; then
    printf '%s\n' "$GH_HOST"
  else
    printf 'github.com\n'
  fi
}

_pa_gh() { # <host> <gh args...>
  local host=$1; shift
  # Match pylib/forge/github.py:gh_env() and disable interactive prompts for every gh call.
  if [ "$host" != github.com ] || [ -n "${GH_HOST:-}" ]; then
    GH_HOST="$host" GH_PROMPT_DISABLED=1 gh "$@" </dev/null
  else
    GH_PROMPT_DISABLED=1 gh "$@" </dev/null
  fi
}

_pa_gh_owner() { # <host>
  local host=$1 opts='' installed='' signed='' account='' err_f='' err='' rc=0
  if [ "$host" != github.com ] || [ -n "${GH_HOST:-}" ]; then
    opts=$(GH_HOST="$host" GH_PROMPT_DISABLED=1 pymod_run project pylib.project options --json 2>&1) || rc=$?
  else
    opts=$(GH_PROMPT_DISABLED=1 pymod_run project pylib.project options --json 2>&1) || rc=$?
  fi
  if [ "$rc" != 0 ]; then
    echo "could not check GitHub sign-in: $(_pa_redact "${opts//$'\n'/; }")"
    return 1
  fi
  IFS=$'\037' read -r installed signed account < <(
    jq -r '[(.github.installed // false | tostring), (.github.signedIn // false | tostring), (.github.account // "")] | join("\u001f")' <<<"$opts"
  ) || { echo "could not read GitHub sign-in options"; return 1; }
  if [ "$installed" != true ]; then
    echo "gh is not installed; install the GitHub CLI and run conveyor login gh"
    return 1
  fi
  if [ "$signed" != true ]; then
    echo "gh is not signed in; run conveyor login gh"
    return 1
  fi
  if [ -z "$account" ]; then
    err_f=$(mktemp "$PA_DIR/gh-err.XXXXXX") || { echo "could not check GitHub account"; return 1; }
    account=$(_pa_gh "$host" api user --jq .login 2>"$err_f") || rc=$?
    err=$(<"$err_f")
    rm -f "$err_f"
    account=${account//$'\r'/}
    if [ "$rc" != 0 ]; then
      err=${err//$'\n'/; }
      echo "could not determine GitHub account name (${err:-exit $rc}); run conveyor login gh"
      return 1
    fi
  fi
  [[ $account =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
    || { echo "could not determine GitHub account name; run conveyor login gh"; return 1; }
  printf '%s\n' "$account"
}

_pa_gh_git_protocol() { # <host>
  local host=$1 proto='' rc=0
  proto=$(_pa_gh "$host" config get git_protocol -h "$host" 2>/dev/null) || rc=$?
  proto=${proto//$'\r'/}
  proto=${proto,,}
  if [ "$rc" = 0 ] && [ "$proto" = ssh ]; then
    printf 'ssh\n'
  else
    printf 'https\n'
  fi
}

_pa_gh_origin_url() { # <host> <full_repo>
  local host=$1 full=$2 proto=''
  proto=$(_pa_gh_git_protocol "$host")
  if [ "$proto" = ssh ]; then
    printf 'git@%s:%s.git\n' "$host" "$full"
  else
    printf 'https://%s/%s.git\n' "$host" "$full"
  fi
}

# Returns 0 (prints repo JSON on stdout), 3 (not found), or 1 (error message on stdout).
_pa_gh_repo_view() { # <host> <full_repo>
  local host=$1 full=$2 out='' err='' err_f='' rc=0 low=''
  err_f=$(mktemp "$PA_DIR/gh-err.XXXXXX") || { echo "could not check repository $full on $host"; return 1; }
  out=$(_pa_gh "$host" repo view "$full" --json id,nameWithOwner,url,isEmpty,isPrivate 2>"$err_f") || rc=$?
  err=$(<"$err_f")
  rm -f "$err_f"
  if [ "$rc" != 0 ]; then
    low=${err,,}
    if [[ $low == *"could not resolve to a repository"* ]] \
      || [[ $low == *"http 404"* ]] \
      || [[ $low == *"repository not found"* ]]; then
      return 3
    fi
    err=${err//$'\n'/; }
    echo "could not inspect repository $full on $host: $(_pa_redact "${err:-exit $rc}")"
    return 1
  fi
  jq -e '
    type == "object"
    and (.id | type == "string" and length > 0)
    and (.nameWithOwner | type == "string" and length > 0)
    and (.isEmpty | type == "boolean")
    and (.isPrivate | type == "boolean")
  ' <<<"$out" >/dev/null 2>&1 \
    || { echo "could not read repository $full on $host: unexpected gh repo view output"; return 1; }
  printf '%s\n' "$out"
}

_pa_gh_repo_matches_first_commit() { # <host> <full_repo> <target_dir> [require]
  local host=$1 full=$2 dir=$3 mode=${4:-allow-empty} first_sha='' out='' err='' err_f='' rc=0 low=''
  first_sha=$(git -C "$dir" rev-list --max-parents=0 HEAD 2>/dev/null || :)
  [[ $first_sha =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] \
    || { echo "could not determine first commit in $dir"; return 1; }
  err_f=$(mktemp "$PA_DIR/gh-err.XXXXXX") || { echo "could not read refs of $full on $host"; return 1; }
  out=$(_pa_gh "$host" api "repos/$full/git/refs" 2>"$err_f") || rc=$?
  err=$(<"$err_f")
  rm -f "$err_f"
  if [ "$rc" != 0 ]; then
    low=${err,,}
    if [[ $low == *"git repository is empty"* ]]; then
      [ "$mode" = require ] && { echo "repository $full on $host is empty"; return 1; }
      return 0
    fi
    err=${err//$'\n'/; }
    echo "could not read refs of repository $full on $host: $(_pa_redact "${err:-exit $rc}")"
    return 1
  fi
  if ! jq -e 'type == "array"' <<<"$out" >/dev/null 2>&1; then
    echo "could not read refs of repository $full on $host: unexpected response"
    return 1
  fi
  if jq -e --arg s "$first_sha" --arg m "$mode" '
    ($m != "require" and length == 0)
    or (length == 1 and .[0].ref == "refs/heads/main" and .[0].object.sha == $s)
  ' <<<"$out" >/dev/null 2>&1; then
    return 0
  fi
  if [ "$mode" = require ] && jq -e 'length == 0' <<<"$out" >/dev/null 2>&1; then
    echo "repository $full on $host is empty"
    return 1
  fi
  echo "repository $full on $host already has other commits"
  return 1
}

_pa_state_read_github_repo() { # <job_id> -> prints repo, host, source, state, id joined by \037
  local id=$1 st=''
  if [ -z "$id" ]; then
    printf '\037\037\037\037\n'
    return 0
  fi
  st=$(_pa_state_path "$id")
  if [ ! -r "$st" ]; then
    printf '\037\037\037\037\n'
    return 0
  fi
  jq -r '
    if type != "object" then error("not object") else
      [.repository // "", .repositoryHost // "", .source // "", .repositoryState // "", .repositoryId // ""]
      | map(if type == "string" then . else error("non-string field") end)
      | join("\u001f")
    end
  ' "$st" 2>/dev/null || { echo "could not read recorded repository state from $st"; return 1; }
}

_pa_state_set_github_repo() { # <job_id> <full_repo> <host> <origin_url> [creating|created] [repo_id]
  local id=$1 full=$2 host=$3 url=$4 rstate=${5:-} rid=${6:-} dst cur now next
  [ -n "$id" ] || { echo "cannot record repository name: missing job id"; return 1; }
  case $rstate in
    ""|creating) ;;
    created) [ -n "$rid" ] || { echo "cannot record repository id: missing id"; return 1; } ;;
    *) echo "invalid repository state '$rstate'"; return 1 ;;
  esac
  dst=$(_pa_state_path "$id")
  cur=$(<"$dst") || { echo "cannot read job state $dst"; return 1; }
  now=$(_pa_now_utc)
  next=$(jq -c --arg r "$full" --arg h "$host" --arg u "$url" --arg rs "$rstate" --arg ri "$rid" --arg ua "$now" '
    .repository = $r | .repositoryHost = $h | .source = $u | .updatedAt = $ua
    | if $rs == "creating" then .repositoryState = "creating" | del(.repositoryId)
      elif $rs == "created" then .repositoryState = "created" | .repositoryId = $ri
      else . end
  ' <<<"$cur") || return 1
  _pa_state_write "$id" "$next"
}

_pa_check_github_identity() { # <host> <full_repo> <expected_id> <is_public:true|false> <view_json>
  local host=$1 full=$2 exp_id=$3 is_public=$4 view=$5 got_id='' got_priv='' want_priv=true actual_vis=''
  [ "$is_public" != true ] || want_priv=false
  IFS=$'\037' read -r got_id got_priv < <(
    jq -r '[.id, (.isPrivate | tostring)] | join("\u001f")' <<<"$view"
  ) || { echo "could not read repository $full on $host: unexpected gh repo view output"; return 1; }
  if [ "$got_id" != "$exp_id" ]; then
    echo "$full on $host is not the repository this job created"
    return 1
  fi
  if [ "$got_priv" != "$want_priv" ]; then
    actual_vis=private
    [ "$got_priv" != false ] || actual_vis=public
    echo "$full on $host is $actual_vis, not as you chose"
    return 1
  fi
}

_pa_gh_repo_create() { # <host> <full_repo> <is_public:true|false>
  local host=$1 full=$2 is_public=$3 vis=--private err=''
  [ "$is_public" != true ] || vis=--public
  if ! err=$(_pa_gh "$host" repo create "$full" "$vis" 2>&1); then
    echo "could not create repository $full on $host: $(_pa_redact "${err//$'\n'/; }")"
    return 1
  fi
}

_pa_gh_create_and_record() { # <host> <full_repo> <origin_url> <is_public:true|false>
  local host=$1 full=$2 url=$3 is_public=$4 view='' vrc=0 repo_id=''
  _pa_state_set_github_repo "${PA_W_ID:-}" "$full" "$host" "$url" creating || return 1
  _pa_gh_repo_create "$host" "$full" "$is_public" || return 1
  view=$(_pa_gh_repo_view "$host" "$full") || vrc=$?
  if [ "$vrc" = 3 ]; then
    echo "created repository $full on $host, but could not read its id"
    return 1
  elif [ "$vrc" != 0 ]; then
    echo "$view"
    return 1
  fi
  repo_id=$(jq -r '.id' <<<"$view") || { echo "could not read repository id for $full on $host"; return 1; }
  _pa_check_github_identity "$host" "$full" "$repo_id" "$is_public" "$view" || return 1
  _pa_state_set_github_repo "${PA_W_ID:-}" "$full" "$host" "$url" created "$repo_id" || return 1
}

_pa_check_github_home() { # <spec_json> <name> -> prints planned https://<host>/<owner>/<name>.git
  local spec=$1 name=$2 host='' owner='' full='' view='' vrc=0
  host=$(_pa_github_host "$spec")
  owner=$(_pa_gh_owner "$host") || { echo "$owner"; return 1; }
  full=$owner/$name
  view=$(_pa_gh_repo_view "$host" "$full") || vrc=$?
  if [ "$vrc" = 0 ]; then
    echo "repository $full already exists on $host; choose another --name or use --home https://$host/$full.git"
    return 1
  elif [ "$vrc" != 3 ]; then
    echo "$view"
    return 1
  fi
  printf 'https://%s/%s.git\n' "$host" "$full"
}

_pa_github_unfinished_msg() { # <full_repo> <host>
  echo "The create of $1 did not finish and a repository with that name exists. Delete it on $2 or choose another name, then retry."
}

_pa_adopt_legacy_github_repo() { # <host> <full_repo> <url> <dir> <is_public:true|false> <view_json>
  local host=$1 full=$2 url=$3 dir=$4 is_public=$5 view=$6 repo_id=''
  _pa_gh_repo_matches_first_commit "$host" "$full" "$dir" require || return 1
  repo_id=$(jq -r '.id' <<<"$view") || { echo "could not read repository id for $full on $host"; return 1; }
  _pa_check_github_identity "$host" "$full" "$repo_id" "$is_public" "$view" || return 1
  _pa_state_set_github_repo "${PA_W_ID:-}" "$full" "$host" "$url" created "$repo_id" || return 1
}

_pa_repo_github() { # <spec_json> <name> <dir> <is_public:true|false> -> prints origin_url
  local spec=$1 name=$2 dir=$3 is_public=$4 host='' owner='' full='' row=''
  local recorded='' rec_host='' rec_source='' rec_state='' rec_id='' view='' vrc=0 url=''
  row=$(_pa_state_read_github_repo "${PA_W_ID:-}") || { echo "$row"; return 1; }
  IFS=$'\037' read -r recorded rec_host rec_source rec_state rec_id <<<"$row"
  if [ -n "$recorded" ]; then
    full=$recorded
    host=${rec_host:-$(_pa_github_host "$spec")}
    url=$(_pa_gh_origin_url "$host" "$full")
    case $rec_state in
      created)
        [ -n "$rec_id" ] || { echo "recorded repository state for $full on $host is missing its repository id"; return 1; }
        view=$(_pa_gh_repo_view "$host" "$full") || vrc=$?
        if [ "$vrc" = 3 ]; then
          echo "$full on $host is not the repository this job created"
          return 1
        elif [ "$vrc" != 0 ]; then
          echo "$view"
          return 1
        fi
        _pa_check_github_identity "$host" "$full" "$rec_id" "$is_public" "$view" || return 1
        if [ "$(jq -r '.isEmpty' <<<"$view")" != true ]; then
          _pa_gh_repo_matches_first_commit "$host" "$full" "$dir" || return 1
        fi
        if [ "$url" != "$rec_source" ]; then
          _pa_state_set_github_repo "${PA_W_ID:-}" "$full" "$host" "$url" || return 1
        fi
        ;;
      creating|"")
        [ -z "$rec_id" ] || { echo "recorded repository state for $full on $host has an unexpected repository id"; return 1; }
        view=$(_pa_gh_repo_view "$host" "$full") || vrc=$?
        if [ "$vrc" = 3 ]; then
          _pa_gh_create_and_record "$host" "$full" "$url" "$is_public" || return 1
        elif [ "$vrc" != 0 ]; then
          echo "$view"
          return 1
        elif [ -z "$rec_state" ] && [ "$(jq -r '.isEmpty' <<<"$view")" != true ]; then
          _pa_adopt_legacy_github_repo "$host" "$full" "$url" "$dir" "$is_public" "$view" || return 1
        else
          _pa_github_unfinished_msg "$full" "$host"
          return 1
        fi
        ;;
      *)
        echo "unexpected repositoryState '$rec_state' for $full on $host"
        return 1
        ;;
    esac
  else
    host=$(_pa_github_host "$spec")
    owner=$(_pa_gh_owner "$host") || { echo "$owner"; return 1; }
    full=$owner/$name
    view=$(_pa_gh_repo_view "$host" "$full") || vrc=$?
    if [ "$vrc" = 0 ]; then
      echo "repository $full already exists on $host; choose another --name or use --home https://$host/$full.git"
      return 1
    elif [ "$vrc" != 3 ]; then
      echo "$view"
      return 1
    fi
    url=$(_pa_gh_origin_url "$host" "$full")
    _pa_gh_create_and_record "$host" "$full" "$url" "$is_public" || return 1
  fi
  printf '%s\n' "$url"
}

_pa_step_repository() { # <spec_json>
  local spec=$1 home dir source repo_dir name='' is_public=false refs='' head_sha='' cur_url='' origin_url=''
  IFS=$'\037' read -r home dir source repo_dir name is_public < <(
    jq -r '[.home // "", .targetDir, .source // "", .repoDir // "", .name // "", (.public // false | tostring)] | join("\u001f")' <<<"$spec"
  )
  if [ "$home" = url ]; then
    origin_url=$source
  elif [ "$home" = github ]; then
    origin_url=$(_pa_repo_github "$spec" "$name" "$dir" "$is_public") || { echo "$origin_url"; return 1; }
  elif [ "$home" = local ]; then
    origin_url=$repo_dir
    if [ -e "$repo_dir" ]; then
      [ "$(git -C "$repo_dir" rev-parse --is-bare-repository 2>/dev/null || :)" = true ] \
        || { echo "repository $repo_dir exists and is not a bare git repository"; return 1; }
      refs=$(git -C "$repo_dir" for-each-ref 2>/dev/null) || { echo "could not read refs of $repo_dir"; return 1; }
      if [ -n "$refs" ]; then
        head_sha=$(git -C "$dir" rev-parse --verify HEAD 2>/dev/null || :)
        [ -n "$head_sha" ] && [ "$(git -C "$repo_dir" rev-parse --verify refs/heads/main 2>/dev/null || :)" = "$head_sha" ] \
          || { echo "repository $repo_dir already has other commits"; return 1; }
      fi
    else
      mkdir -p "${repo_dir%/*}" && git init -q --bare -b main "$repo_dir" \
        || { echo "could not create bare repository $repo_dir"; return 1; }
    fi
  else
    echo "unsupported home '$home'"
    return 1
  fi
  if cur_url=$(git -C "$dir" remote get-url -- origin 2>/dev/null); then
    [ "$cur_url" = "$origin_url" ] || { echo "remote origin already points to $cur_url, expected $origin_url"; return 1; }
  else
    git -C "$dir" remote add -- origin "$origin_url" || { echo "could not add remote origin $origin_url"; return 1; }
  fi
  if [ "$home" = url ] || [ "$home" = github ]; then
    echo "connected origin $origin_url"
  else
    echo "ready bare repository $origin_url"
  fi
}

_pa_check_github_push_target() { # <spec_json> <dir> <origin_url> <is_public:true|false>
  local spec=$1 dir=$2 origin_url=$3 is_public=$4 row='' recorded='' rec_host='' rec_source='' rec_state='' rec_id='' host='' view='' vrc=0
  row=$(_pa_state_read_github_repo "${PA_W_ID:-}") || { echo "$row"; return 1; }
  IFS=$'\037' read -r recorded rec_host rec_source rec_state rec_id <<<"$row"
  if [ -z "$recorded" ]; then
    echo "cannot push to GitHub: recorded repository name is missing"
    return 1
  fi
  host=${rec_host:-$(_pa_github_host "$spec")}
  if [ "$origin_url" != "https://$host/$recorded.git" ] && [ "$origin_url" != "git@$host:$recorded.git" ]; then
    echo "remote origin $origin_url does not match recorded repository $recorded on $host"
    return 1
  fi
  case $rec_state in
    created)
      [ -n "$rec_id" ] || { echo "cannot push to $recorded on $host: repository id is not recorded"; return 1; }
      view=$(_pa_gh_repo_view "$host" "$recorded") || vrc=$?
      if [ "$vrc" = 3 ]; then
        echo "$recorded on $host is not the repository this job created"
        return 1
      elif [ "$vrc" != 0 ]; then
        echo "$view"
        return 1
      fi
      _pa_check_github_identity "$host" "$recorded" "$rec_id" "$is_public" "$view"
      ;;
    "")
      [ -z "$rec_id" ] || { echo "recorded repository state for $recorded on $host has an unexpected repository id"; return 1; }
      view=$(_pa_gh_repo_view "$host" "$recorded") || vrc=$?
      if [ "$vrc" = 3 ]; then
        echo "$recorded on $host does not exist; run project retry to create it"
        return 1
      elif [ "$vrc" != 0 ]; then
        echo "$view"
        return 1
      elif [ "$(jq -r '.isEmpty' <<<"$view")" != true ]; then
        _pa_adopt_legacy_github_repo "$host" "$recorded" "$origin_url" "$dir" "$is_public" "$view"
      else
        _pa_github_unfinished_msg "$recorded" "$host"
        return 1
      fi
      ;;
    creating)
      echo "cannot push to $recorded on $host: repository id is not recorded"
      return 1
      ;;
    *)
      echo "unexpected repositoryState '$rec_state' for $recorded on $host"
      return 1
      ;;
  esac
}

_pa_step_push() { # <spec_json>
  local spec=$1 home dir source repo_dir is_public=false host='' err='' rc=0
  local -a push_args=()
  IFS=$'\037' read -r home dir source repo_dir is_public < <(
    jq -r '[.home // "", .targetDir, .source // "", .repoDir // "", (.public // false | tostring)] | join("\u001f")' <<<"$spec"
  )
  if [ "$home" = url ] || [ "$home" = github ]; then
    if [ "$home" = github ]; then
      source=$(git -C "$dir" remote get-url -- origin 2>/dev/null || printf 'github')
      _pa_check_github_push_target "$spec" "$dir" "$source" "$is_public" || return 1
    fi
    push_args=(-C "$dir" push -q -u origin main)
    if [ "$home" = github ] && [[ $source == https://* ]]; then
      host=${source#https://}
      host=${host%%/*}
      push_args=(-c "credential.https://$host.helper=" -c "credential.https://$host.helper=!gh auth git-credential" "${push_args[@]}")
      if [ "$host" != github.com ] || [ -n "${GH_HOST:-}" ]; then
        err=$(GH_HOST="$host" GH_PROMPT_DISABLED=1 _pa_git_remote 60 "${push_args[@]}" 2>&1) || rc=$?
      else
        err=$(GH_PROMPT_DISABLED=1 _pa_git_remote 60 "${push_args[@]}" 2>&1) || rc=$?
      fi
    else
      err=$(_pa_git_remote 60 "${push_args[@]}" 2>&1) || rc=$?
    fi
    if [ "$rc" != 0 ]; then
      echo "push to $source failed: $(_pa_redact "${err//$'\n'/; }")"
      return 1
    fi
  else
    git -C "$dir" push -q -u origin main \
      || { echo "push to $repo_dir failed"; return 1; }
    source=$repo_dir
  fi
  git -C "$dir" remote set-head origin main \
    || { echo "could not set origin/HEAD to main"; return 1; }
  echo "pushed main to $source"
}

project_create() { # --name <name> --folder <path> --starter node|python|<url> --home github|<url>|local --answers <file> [--public] [--token-stdin]
  local tok_stdin=0 is_public=0 has_tok=0 spec='' rc=0
  local -a vargs=(_validate-create)
  while [ $# -gt 0 ]; do
    case $1 in
      --token-stdin)
        [ "$tok_stdin" = 0 ] || { echo "conveyor: project: --token-stdin may be given only once" >&2; project_usage; return 2; }
        tok_stdin=1; shift ;;
      --public)
        [ "$is_public" = 0 ] || { echo "conveyor: project: --public may be given only once" >&2; project_usage; return 2; }
        is_public=1; vargs+=(--public); shift ;;
      --name|--folder|--starter|--home|--answers)
        if [ $# -ge 2 ]; then vargs+=("$1" "$2"); shift 2
        else vargs+=("$1"); shift; fi ;;
      *)
        vargs+=("$1"); shift ;;
    esac
  done
  PA_TOKEN=''
  if [ "$tok_stdin" = 1 ]; then
    _pa_read_token_stdin
    has_tok=1
    vargs+=(--has-token)
    spec=$(printf '%s' "$PA_TOKEN" | pymod_run project pylib.project "${vargs[@]}") || { rc=$?; PA_TOKEN=''; return "$rc"; }
  else
    spec=$(pymod_run project pylib.project "${vargs[@]}") || return $?
  fi
  _pa_enqueue_job "$spec" "$has_tok"
}
