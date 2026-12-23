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

_pa_copy_template_url() { # <target_dir> <starter_url> <safe_starter>
  local dir=$1 starter=$2 safe_starter=$3 tmp='' src_dir='' err='' entry='' meta='' rel='' mode='' f='' dst='' parent='' pass='' i=0 count=0
  local -a modes=() rels=()
  local -A symlinks=()
  tmp=$(mktemp -d "$PA_DIR/template.XXXXXX") || { echo "could not create temporary template folder"; return 1; }
  src_dir=$tmp/repo
  if ! err=$(_pa_git_remote 60 clone --depth 1 --single-branch -- "$starter" "$src_dir" 2>&1); then
    rm -rf -- "$tmp"
    echo "could not clone template $safe_starter: $(_pa_redact_url_text "${err//$'\n'/; }" "$starter" "$safe_starter")"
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
      _pa_copy_template_url "$dir" "$starter" "$safe_starter"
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

_pa_step_repository() { # <spec_json>
  local home dir source repo_dir refs='' head_sha='' cur_url='' origin_url=''
  IFS=$'\037' read -r home dir source repo_dir < <(
    jq -r '[.home // "", .targetDir, .source // "", .repoDir // ""] | join("\u001f")' <<<"$1"
  )
  if [ "$home" = url ]; then
    origin_url=$source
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
  if [ "$home" = url ]; then
    echo "connected origin $origin_url"
  else
    echo "ready bare repository $origin_url"
  fi
}

_pa_step_push() { # <spec_json>
  local home dir source repo_dir err=''
  IFS=$'\037' read -r home dir source repo_dir < <(
    jq -r '[.home // "", .targetDir, .source // "", .repoDir // ""] | join("\u001f")' <<<"$1"
  )
  if [ "$home" = url ]; then
    if ! err=$(_pa_git_remote 60 -C "$dir" push -q -u origin main 2>&1); then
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

project_create() { # --name <name> --folder <path> --starter node|python|<url> --home local|<url> --answers <file> [--token-stdin]
  local tok_stdin=0 has_tok=0 spec='' rc=0
  local -a vargs=(_validate-create)
  while [ $# -gt 0 ]; do
    case $1 in
      --token-stdin)
        [ "$tok_stdin" = 0 ] || { echo "conveyor: project: --token-stdin may be given only once" >&2; project_usage; return 2; }
        tok_stdin=1; shift ;;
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
