# SPDX-License-Identifier: Apache-2.0
# Steps and CLI entry point for `conveyor.sh project create` (split from lib/projectadd.sh and sourced by it).

_pa_auto_pin_local() { # <spec_json>
  ownclone && jq -e '.kind == "create" and .home == "local" and (any(.setupArgs[]?; . == "--pin") | not)' <<<"$1" >/dev/null 2>&1
}

_pa_check_empty_remote() { # <url>
  local url=$1 out='' err='' err_f='' rc=0
  err_f=$(mktemp "$PA_DIR/git-ls-remote.XXXXXX") || { echo "could not check repository $url"; return 1; }
  # Capture stderr separately so SSH warnings/banners do not look like advertised refs on stdout.
  out=$(_pa_git_remote 30 ls-remote -- "$url" 2>"$err_f") || rc=$?
  err=$(<"$err_f")
  rm -f "$err_f"
  if [ "$rc" != 0 ]; then
    err=${err//$'\n'/; }
    [ -n "$err" ] || err=${out//$'\n'/; }
    echo "could not inspect repository $url: $(_pa_redact "${err:-exit $rc}")"
    return 1
  fi
  if [ -n "$out" ]; then
    echo "repository $url already has commits"
    return 1
  fi
}

_pa_step_mkdir() { # <spec_json>
  local dir
  dir=$(jq -r '.targetDir' <<<"$1")
  _pa_check_empty_dir "$dir" || return 1
  mkdir -p "$dir" || { echo "could not create folder $dir"; return 1; }
  echo "created $dir"
}

_pa_step_copy() { # <spec_json>
  local dir starter src_dir f rel dst count=0
  IFS=$'\037' read -r dir starter < <(jq -r '[.targetDir, .starter] | join("\u001f")' <<<"$1")
  src_dir=$HERE/starters/$starter
  [ -d "$src_dir" ] || { echo "starter '$starter' not found at $src_dir"; return 1; }
  while IFS= read -r -d '' f; do
    rel=${f#"$src_dir"/}
    dst=$dir/$rel
    mkdir -p "$(dirname "$dst")" && rm -f "$dst" && cp -- "$f" "$dst" && chmod u+w "$dst" \
      || { echo "could not copy starter file $rel"; return 1; }
    count=$((count + 1))
  done < <(find "$src_dir" -type f ! -path '*/__pycache__/*' ! -name '*.py[cod]' -print0 | LC_ALL=C sort -z)
  [ "$count" -gt 0 ] || { echo "starter '$starter' has no files"; return 1; }
  echo "copied $count starter file(s) into $dir"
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
  git -C "$dir" add -A && git -C "$dir" commit -q -m "Initial commit" \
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

project_create() { # --name <name> --folder <path> --starter node|python --home local|<url> --answers <file> [--token-stdin]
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
