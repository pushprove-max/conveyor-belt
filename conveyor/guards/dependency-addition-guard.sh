#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PreToolUse hook (Bash + Edit|Write): block adding a new project dependency
# without the owner's explicit approval. Rule 2: prefer the
# stdlib, an existing helper (shared/, src/utils/), or a few lines of code
# over a new package. A new dependency is the highest-signal mechanical
# proxy for over-engineering -- and a supply-chain surface.
#
# Approval flow: hooks NEVER see inline env prefixes (they are separate
# harness-spawned processes), so approval rides IN the command text, and it
# must be the DOCUMENTED PREFIX form -- anchored at the start so a compound
# command, commit message, or echo that merely mentions the token cannot
# leak approval to anything else in the same command:
#   CONVEYOR_DEP_APPROVED=1 npm install <pkg>
# A package.json edit has no command string to carry that prefix, and in a
# linked worktree node_modules is a symlink to the main checkout's copy, so the
# install form is not always available. There the approval is an EXACT name in
# the environment, the same shape flag-addition-guard uses:
#   CONVEYOR_DEP_APPROVED=<pkg>[,<pkg>]   (.claude/settings.local.json env)
# No prefixes, no wildcards, so approving one package cannot approve its
# neighbour, and an unapproved name in the same edit still blocks.
# Both forms are the owner's: a card session (CONVEYOR_CARD set) gets neither, and its refusals do not name them.
#
# Deliberately allowed: bare `npm install` / `npm ci` with private node_modules,
# version bumps of EXISTING deps in package.json.
# Reads executed programs and arguments through lib/cmd-reader.sh: quoted
# arguments and non-shell here-documents with quoted end words are data, while
# input to shells, eval, ssh, and interpreters is still read as commands.
#
# THREAT MODEL (charter): this is a TRIPWIRE against sloppiness -- forgetting
# to ask before reaching for a package -- not a security boundary against a
# deliberately evasive operator (who could trivially bypass any text-matching
# hook). Evasion-class review findings are out of scope by design. The `i`
# alias stays out of the loose tier (there it made ordinary compounds
# false-block); `npm --prefix <dir> i <pkg>` is caught by dropping npm's valued
# flags before the tight tier reads the command.

INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"

TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty')

card_dependency_help() {
  [ -n "${CONVEYOR_CARD:-}" ] || return 0
  echo "Please continue without installing it and name the package in your reply." >&2
  exit 2
}

block() {
  echo "BLOCKED: adding a new dependency ($1) requires the owner's explicit approval first." >&2
  echo "Rule 2: check the stdlib, an already-installed package, or an existing helper in shared/ or src/utils/ before reaching for a new package." >&2
  card_dependency_help
  echo "If the owner has approved this exact package, install it with the token as the COMMAND PREFIX: CONVEYOR_DEP_APPROVED=1 npm install <pkg> (one command per approval; package.json direct edits stay blocked -- the install writes it)." >&2
  echo "Or: the owner answers Yes today to a picker headed exactly \"Dep <pkg>\" in the main checkout, for each package it adds." >&2
  echo "If you need this package, record it as a main-only deferred item (one line under ## Main-only (deferred) in the evidence file) and go on without it; do not ask main." >&2
  exit 2
}

# owner_approved <pkg>: the owner's latest answer today to a picker headed exactly "Dep <pkg>" is Yes, read from the
# decision log by approval.sh. The name is compared whole, so "Dep @types/node" approves no other package.
owner_approved() {
  bash "${BASH_SOURCE[0]%/*}/../../.claude/scripts/approval.sh" "Dep $1" 2>/dev/null
}

# cmd_approved <command text>: every word after a package manager's install, i or add in it, flags aside, is a
# package the owner approved by picker today. The manager may be any word before the install, so a wrapper (env npm
# install, sudo pip install) still names its packages, while a command with no manager word (git add package.json)
# names none. Git's own options and their folders are not manager words (git -C pnpm add x, git -C./pnpm add x,
# git --git-dir=pnpm/.git add x, env git -C pnpm add x name none), but the rest of a git command is read, so an alias that runs an install (git -c alias.d='!npm install x' d) still names its packages. A manager word
# that is only another command's argument is read as an install: a false block, never a missed one.
# False when it names none, so a form it cannot read still blocks. In an npm command a
# valued flag's value is not a package (pnpm's -w is a switch). A version is not part of the name: lodash@4,
# @types/node@20 and requests>=2 are lodash, @types/node and requests. The cut list starts with ] and ends with [, as
# a "[=" in it opens an equivalence class that gawk refuses.
# Its limit, accepted: it recognises plain install commands of the package managers. An unusual argument shape (for
# example a directory argument named like a package manager) may be read wrongly, and is out of scope.
cmd_approved() {
  local pkgs p
  pkgs=$(printf '%s\n' "$1" | sed -E 's/(&&|\|\||[;|&()])/\n/g' \
    | awk '{ f = 0; npm = 0; mgr = 0; skip = 0; git = 0
        for (i = 1; i <= NF; i++) {
          if (skip) { skip = 0; continue }
          if (git && !mgr && $i ~ /^-/) { skip = ($i ~ /^(-C|--git-dir|--work-tree|--namespace)$/); continue }
          if (npm && $i ~ /^(--prefix|--workspace|-w|-C|--registry|--loglevel|--cache|--userconfig)$/) { skip = 1; continue }
          if (f) { if ($i !~ /^-/) { n = substr($i, 2); sub(/@.*/, "", n); n = substr($i, 1, 1) n
                     sub(/[]=<>!~;[].*/, "", n); print n } }
          else if ($i ~ /(^|\/)git$/) git = 1
          else if ($i ~ /(^|[\/!])npm$/) npm = mgr = 1
          else if ($i ~ /(^|[\/!])(yarn|pnpm|bun|pip3?|uv)$/) mgr = 1
          else if (mgr && ($i == "install" || $i == "i" || $i == "add")) f = 1 } }')
  [ -n "$pkgs" ] || return 1
  for p in $pkgs; do owner_approved "$p" || return 1; done
}

# The whole line as code: a quote mark is a word break, so `bash -c 'npm ci'`
# reads as npm ci. A quoted folder with a space becomes $QUOTED, which blocks
# as a folder the guard cannot read, instead of its first word.
whole() {
  printf '%s' "$1" | sed -z 's/\\\n/ /g' | sed -E "s/(cd|pushd|--prefix|-C)([[:space:]=]+)\\\\?(\"[^\"']*[[:space:]][^\"']*\"|'[^\"']*[[:space:]][^\"']*')/\1\2\$QUOTED /g" \
    | tr "\"'\`" '   ' | sed 's/<<</ /g'
}

strip_pkg_ver() {
  local s=$1 head=${1:0:1} tail=${1:1} version='^[[:alnum:]_.~^+*<>=| -]+$'
  # A direct reference or alias is a different install, even with a declared name.
  if [[ $tail == *@* && ( $2 == pip || $2 == uv || ! ${tail#*@} =~ $version ) ]]; then
    printf '%s' "$s"
    return
  fi
  tail=${tail%%@*}
  s=$head$tail
  printf '%s' "${s%%[]=<>!~;[ ]*}"
}

folders() { # <dir as written> -- every folder it could name, one per line; fails when it cannot be read
  local d=$1 b
  d=${d#[\"\']}; d=${d%[\"\']}
  case "$d" in "~"|\~/*) d=$HOME${d#\~} ;; esac
  case "$d" in
    # Not a folder name it can look up: a variable, a substitution, another user's home, a
    # pattern, an option, or `-`/`+N`, which go where an earlier command left the shell.
    ""|*'$'*|*'`'*|"~"*|-*|+*|*[*?[\{]*) return 1 ;;
    /*) printf '%s\n' "$d" ;;
    *) for b in "${NPM_DIRS[@]}"; do printf '%s\n' "$b/$d"; done ;;
  esac
}

check_npm_dirs() { # <dirs> <action> <prefix>
  local ci_dir
  while IFS= read -r ci_dir; do
    # Without an explicit prefix, npm walks up to the nearest project.
    if [ -z "$3" ] && [ -d "$ci_dir" ]; then
      ci_dir=$(CDPATH='' cd -P -- "$ci_dir" && pwd -P) || exit 2
      while [ "$ci_dir" != / ] && [ ! -f "$ci_dir/package.json" ] && [ ! -d "$ci_dir/node_modules" ] && [ ! -L "$ci_dir/node_modules" ]; do
        ci_dir=${ci_dir%/*}
        ci_dir=${ci_dir:-/}
      done
    fi
    [ -L "$ci_dir/node_modules" ] || continue
    if [ "$2" = install ]; then
      echo "BLOCKED: npm install in $ci_dir would change the shared node_modules at $(readlink "$ci_dir/node_modules")." >&2
      echo "Run npm --prefix <folder> install in a project with its own node_modules." >&2
      exit 2
    fi
    echo "BLOCKED: npm ci in $ci_dir would replace node_modules, a symlink to the shared copy at $(readlink "$ci_dir/node_modules"); every worktree using it would lose its modules." >&2
    echo "A worker never reinstalls the shared copy. If package-lock.json changed, main installs in the main checkout; local-checks reuses a link whose lockhash matches." >&2
    [ "$ci_dir" = "$NPM_CWD" ] || [ "${#NPM_DIRS[@]}" = 1 ] \
      || echo "This line could run it in more than one folder ($(printf '%s, ' "${NPM_DIRS[@]}" | sed 's/, $//')), and the guard does not follow which move took effect." >&2
    echo "For an install meant for another folder: $WAY_OUT" >&2
    exit 2
  done <<<"$1"
}

# Never skip a guarded subcommand as the possible value of an unknown flag.
has_option_value() {
  case "$1" in
    --fetch-timeout|--fetch-retries|--maxsockets|--proxy|--https-proxy|--cafile|--otp|--depth|--allow-insecure-host) return 0 ;;
    *=*|--no-*|--silent|--verbose|--global|-g|-s|-q|-v) return 1 ;;
  esac
  case "$2" in
    ''|-*|install|i|add|ci|pkg|pip|run) return 1 ;;
    *) return 0 ;;
  esac
}

check_npm_cmd() { # <ci_only> <argv...>
  local ci_only=$1 prog=${2##*/} i d ed dm to ci_dirs prefix='' sub='' global=0
  local dest_dirs=() dest_metas=() has_dest=0 META_OFF=0
  shift 2
  case "$prog" in
    cd|pushd)
      [ "$IS_RESEARCH" = 1 ] && [ "${cmd_chain:-}" = r ] && return 0
      for ((i = 1; i <= $#; i++)); do
        case "${!i}" in --|-L|-P|-e|-n) continue ;; *) d=${!i}; dm=${CMD_META[$i]-}; break ;; esac
      done
      if [ -z "${d+x}" ]; then
        INSTALL_DIR=""
        cd_active=0
        if [ "$prog" = cd ]; then
          if [ "$IS_RESEARCH" = 1 ] && { research_home_tainted || [ -z "${HOME:-}" ] || [ ! -d "$HOME" ]; }; then
            UNREAD='~'
          else
            NPM_DIRS+=("$HOME")
          fi
        elif [ "$IS_RESEARCH" = 1 ]; then
          UNREAD=pushd
        fi
      elif [ "$IS_RESEARCH" = 1 ]; then
        research_cd_cmd "$prog" "$d" "$dm"
      else
        if to=$(folders "$d"); then
          # Only the successful cd reaches the install in a plain && chain.
          # Keep every possible destination for the independent npm ci check.
          if [ "$prog" = cd ] && [ -n "$INSTALL_DIR" ] && cd_resolve "$INSTALL_DIR" "$d" 1 "$HOME"; then
            INSTALL_DIR=$CD_RESOLVED
          else
            INSTALL_DIR=""
          fi
          while IFS= read -r d; do [ ! -d "$d" ] || NPM_DIRS+=("$d"); done <<<"$to"
        else
          UNREAD=$d
        fi
      fi
      return 0 ;;
    popd)
      [ "$IS_RESEARCH" = 1 ] && [ "${cmd_chain:-}" = r ] && return 0
      UNREAD=popd
      INSTALL_DIR=""
      cd_active=0
      return 0 ;;
    npm) ;;
    *) return 0 ;;
  esac
  for ((i = 1; i <= $#; i++)); do
    local a=${!i}
    case "$a" in
      -g|--global|--global=true|--location=global) global=1; continue ;;
      --location) i=$((i + 1)); [ "${!i-}" != global ] || global=1; continue ;;
      --no-global|--global=false) global=0; continue ;;
      --prefix|-C) i=$((i + 1)); [ "$IS_RESEARCH" = 1 ] && research_record_flag npm "$a" "" "${!i-}" "${CMD_META[$i]-}" || prefix=${!i-}; continue ;;
      --prefix=*|-C=*) [ "$IS_RESEARCH" = 1 ] && research_record_flag npm "$a" "${CMD_META[$i]-}" "" "" || prefix=${a#*=}; continue ;;
      -C?*) [ "$IS_RESEARCH" = 1 ] && research_record_flag npm "$a" "${CMD_META[$i]-}" "" "" || prefix=${a#-C}; continue ;;
      --workspace|-w|--registry|--loglevel|--cache|--userconfig|--omit|--include|--tag|--install-strategy|--access|--globalconfig|--script-shell|--before|--os|--cpu|--libc)
        i=$((i + 1)); continue ;;
      --) i=$((i + 1)); [ $i -le $# ] && sub=${!i}; break ;;
      -*) local next=$((i + 1))
          if has_option_value "$a" "${!next-}"; then i=$next; fi
          continue ;;
      *) sub=$a; break ;;
    esac
  done
  case "$sub" in
    install|i|add)
      META_OFF=$i
      collect_pkg_args npm "$global" "${@:$((i + 1))}"
      return 0 ;;
  esac
  if [ "$ci_only" = 0 ]; then
    case "$sub" in
      pkg)
        i=$((i + 1))
        [ "$i" -le $# ] && [ "${!i}" = set ] || return 0
        for ((i = i + 1; i <= $#; i++)); do
          [[ ${!i} == *[Dd]ependencies* ]] && block "via package-manager command"
        done ;;
    esac
  fi
  [ "$sub" = ci ] || return 0
  [ -z "$UNREAD" ] || { echo "BLOCKED: npm ci after a move to $UNREAD, a folder this guard cannot read, so it cannot tell whether node_modules there is the shared copy. $WAY_OUT" >&2; exit 2; }
  ci_dirs=$(printf '%s\n' "${NPM_DIRS[@]}")
  if [ -n "$prefix" ]; then
    ci_dirs=$(folders "$prefix") \
      || { echo "BLOCKED: npm ci into $prefix, a folder this guard cannot read, so it cannot tell whether node_modules there is the shared copy. Name the folder in full." >&2; exit 2; }
  fi
  check_npm_dirs "$ci_dirs" ci "$prefix"
}

# Install commands and edits must agree on which names the manifest declares.
MANIFEST_NAMES='
def js_names(m):
    keys = set()
    for k in ("dependencies", "devDependencies", "optionalDependencies", "peerDependencies"):
        v = m.get(k) if isinstance(m, dict) else None
        if isinstance(v, dict):
            keys.update(v)
    return keys

def normalized(name):
    return re.sub(r"[-_.]+", "-", name).lower()

def names(path, text):
    if path.endswith(".toml"):
        import tomllib
        doc = tomllib.loads(text)
        project = doc.get("project", {})
        specs = list(project.get("dependencies", [])) + list(doc.get("build-system", {}).get("requires", []))
        for group in (project.get("optional-dependencies", {}), doc.get("dependency-groups", {})):
            for v in group.values():
                specs += [s for s in v if isinstance(s, str)]
    else:
        specs = [l for l in text.splitlines() if not l.lstrip().startswith("#")]
    out = {}
    for s in specs:
        # A bare URL names its package only in the URL, so it counts whole, as
        # an option line does: read as a name, every one of them was `https`.
        if s.lstrip().startswith("-") or re.match(r"\s*[A-Za-z][A-Za-z0-9+.-]*://", s):
            out.setdefault(s.strip(), set()).add(s.strip())
            continue
        m = re.match(r"\s*([A-Za-z0-9][A-Za-z0-9._-]*)", s)
        if m:
            out.setdefault(normalized(m.group(1)), set()).add(m.group(1))
    return out
'

project_package() { # <kind> <operand> <name>
  local dirs=("${NPM_DIRS[@]}")
  [ -z "$INSTALL_DIR" ] || dirs=("$INSTALL_DIR")
  python3 -I -c "$MANIFEST_NAMES"'
import json, os, re, sys
kind, arg, name, root, *dirs = sys.argv[1:]
python = kind in ("pip", "uv")
root = os.path.realpath(root)
if python:
    arg = re.sub(r"\[[\w., -]+\]$", "", arg)
elif arg.startswith("file:") and arg[5:]:
    arg = arg[5:] if arg.startswith("file:/") else "./" + arg[5:]
pip_path = python and not re.search(r"^~|[:@;]", arg) and ("/" in arg or arg.endswith((".whl", ".tar.gz", ".zip")))
if pip_path or arg in (".", "..") or arg.startswith(("./", "../", "/")):
    for base in dirs:
        if any(c in arg for c in "$`*?{}[]"):
            sys.exit(1)
        dest = os.path.realpath(os.path.join(base, arg))
        if os.path.commonpath([root, dest]) != root:
            sys.exit(1)
    sys.exit(0)

def declared(base):
    base = os.path.realpath(base)
    if os.path.commonpath([root, base]) != root:
        return False
    if kind == "npm" and os.path.islink(os.path.join(base, "node_modules")):
        return False
    fd = os.open(base, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        files = ["package.json"]
        if python:
            files = ["pyproject.toml"] + [p for p in os.listdir(fd)
                                          if p.startswith("requirements") and p.endswith(".txt")]
        found = False
        for path in files:
            try:
                f = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
            except FileNotFoundError:
                continue
            found = True
            with os.fdopen(f) as stream:
                if python:
                    if normalized(name) in names(path, stream.read()):
                        return True
                elif name in js_names(json.load(stream)):
                    return True
    finally:
        os.close(fd)
    return not found and base != root and declared(os.path.dirname(base))

try:
    sys.exit(0 if all(declared(d) for d in dirs) else 1)
except (OSError, ValueError, ImportError) as error:
    sys.exit(f"Cannot read project dependencies for {arg}: {error}")
' "$1" "$2" "$3" "$PROJECT_ROOT" "${dirs[@]}"
}

# After install, guessing that a flag takes a value could hide a package.
install_value_flag() {
  case "$1:$2" in
    pip:-c|pip:--constraint|pip:-i|pip:--index-url|pip:--extra-index-url|pip:-t|pip:--target) return 0 ;;
    npm:--prefix|npm:--workspace|npm:-w|npm:-C|npm:--loglevel|npm:--cache|npm:--userconfig|npm:--omit|npm:--include|\
    pnpm:-C|pnpm:--dir|pnpm:-F|pnpm:--filter|pnpm:--filter-prod|pnpm:--reporter|pnpm:--loglevel|\
    pnpm:--store-dir|pnpm:--virtual-store-dir|pnpm:--modules-dir|pnpm:--network-concurrency|\
    pnpm:--child-concurrency|pnpm:--package-import-method|\
    yarn:--cwd|yarn:--network-timeout|yarn:--network-concurrency|yarn:--mode|yarn:--cache-folder|yarn:--modules-folder|\
    yarn:--mutex|bun:--omit|bun:--network-concurrency|\
    bun:--cwd|bun:--filter|bun:--backend|bun:--linker|bun:--cache-dir|bun:--concurrent-scripts|\
    uv:--directory|uv:--project|\
    npm:--registry|pnpm:--registry|yarn:--registry|bun:--registry) return 0 ;;
  esac
  return 1
}

collect_pkg_args() { # <manager> <global> <args...>
  local kind=$1 global=$2 i=3 a m nm name eof=0 upgrade=0 pkgs=()
  local dest_dirs=(${dest_dirs[@]+"${dest_dirs[@]}"}) dest_metas=(${dest_metas[@]+"${dest_metas[@]}"})
  local uv_dirs=(${uv_dirs[@]+"${uv_dirs[@]}"}) uv_metas=(${uv_metas[@]+"${uv_metas[@]}"}) uv_proj_dirs=(${uv_proj_dirs[@]+"${uv_proj_dirs[@]}"}) uv_proj_metas=(${uv_proj_metas[@]+"${uv_proj_metas[@]}"})
  local has_dest=${has_dest:-0} has_uv_dir=${has_uv_dir:-0} has_uv_proj=${has_uv_proj:-0} pip_bad_dest=${pip_bad_dest:-0} is_uv_pip=${is_uv_pip:-0}
  while [ "$i" -le $# ]; do
    a=${!i}
    if [ "$eof" = 0 ]; then
      case "$a" in
        --) eof=1; i=$((i + 1)); continue ;;
        --location=global) [ "$kind" != npm ] || global=1; i=$((i + 1)); continue ;;
        --location)
          i=$((i + 1))
          if [ "$kind" = npm ]; then
            [ "${!i-}" != global ] || global=1
            i=$((i + 1))
          fi
          continue ;;
        -g|--global|--global=true)
          case "$kind" in npm|pnpm|yarn|bun) global=1 ;; esac
          i=$((i + 1)); continue ;;
        --no-global|--global=false) global=0; i=$((i + 1)); continue ;;
        -U|--upgrade) upgrade=1; i=$((i + 1)); continue ;;
        --editable=*|-e?*)
          if [ "$kind" = pip ]; then a=${a#--editable=}; a=${a#-e}; fi ;;
        -r|--requirement)
          i=$((i + 1))
          if [ "$kind" = pip ]; then i=$((i + 1)); fi
          continue ;;
        -r=*|--requirement=*|-r?*)
          i=$((i + 1)); continue ;;
        -*)
          m=${CMD_META[$((META_OFF + i - 2))]-}
          nm=${CMD_META[$((META_OFF + i - 1))]-}
          i=$((i + 1))
          if [ "$IS_RESEARCH" = 1 ]; then
            if [ "$is_uv_pip" = 1 ] && [[ $a == --directory || $a == --directory=* || $a == --project || $a == --project=* ]]; then
              research_record_flag uv "$a" "$m" "${!i-}" "$nm" || true
            else
              research_record_flag "$kind" "$a" "$m" "${!i-}" "$nm" || true
            fi
          else
            case "$kind:$a" in
              npm:--prefix|npm:-C) prefix=${!i-} ;;
              npm:--prefix=*|npm:-C=*) prefix=${a#*=} ;;
              npm:-C?*) prefix=${a#-C} ;;
            esac
          fi
          if install_value_flag "$kind" "$a" || { [ "$is_uv_pip" = 1 ] && [[ $a == --directory || $a == --project ]]; }; then i=$((i + 1)); fi
          continue ;;
      esac
    fi
    pkgs+=("$a"); i=$((i + 1))
  done
  if [ "$global" != 0 ]; then
    if [ "$IS_RESEARCH" = 1 ]; then
      echo "BLOCKED: global install is not allowed in a Research session." >&2
      echo "Install into CONVEYOR_RESEARCH_REPORTS or TMPDIR instead (for example: npm --prefix \"\$CONVEYOR_RESEARCH_REPORTS/<folder>\" install <pkg>)." >&2
      exit 2
    fi
    return 0
  fi
  if [ "$IS_RESEARCH" = 1 ]; then
    research_check_install "$kind"
    return 0
  fi
  if [ "$kind" = npm ]; then
    local NPM_DIRS=("${NPM_DIRS[@]}") dirs UNREAD=$UNREAD
    [ -z "$INSTALL_DIR" ] || NPM_DIRS=("$INSTALL_DIR")
    [[ $prefix != /* ]] || UNREAD=""
    if [ -n "$UNREAD" ] || { [ -n "$prefix" ] && ! dirs=$(folders "$prefix"); }; then
      echo "BLOCKED: npm install cannot check for shared node_modules in ${UNREAD:-$prefix}. Run it from the folder itself or use npm --prefix <absolute folder> install." >&2
      exit 2
    fi
    if [ -n "$prefix" ]; then
      mapfile -t NPM_DIRS <<<"$dirs"
      local INSTALL_DIR=""
    fi
    check_npm_dirs "$(printf '%s\n' "${NPM_DIRS[@]}")" install "$prefix"
    [ "$ci_only" = 0 ] || return 0
  fi
  for a in "${pkgs[@]}"; do
    name=$(strip_pkg_ver "$a" "$kind")
    if [ "$kind" = pip ] && [ "$upgrade" = 1 ] && [[ ${a,,} =~ ^pip([=!~\<\>]+[0-9][a-z0-9.*+-]*)?$ ]]; then
      continue
    fi
    if [ -z "$UNREAD" ] && project_package "$kind" "$a" "$name"; then continue; fi
    owner_approved "$name" || block "$a"
  done
}

check_install_cmd() { # <argv...>
  local prog=${1##*/} i=1 a global=0 direct=1 META_OFF=0
  local dest_dirs=() dest_metas=() uv_dirs=() uv_metas=() uv_proj_dirs=() uv_proj_metas=() has_dest=0 has_uv_dir=0 has_uv_proj=0 pip_bad_dest=0 is_uv_pip=0
  shift
  case "$prog" in
    yarn|pnpm|bun)
      while [ "$i" -le $# ]; do
        a=${!i}
        case "$a" in
          --) return 0 ;;
          -g|--global|--global=true) global=1 ;;
          --no-global|--global=false) global=0 ;;
          global) if [ "$prog" = yarn ] && [ "$direct" = 1 ]; then global=1; fi ;;
          workspace) i=$((i + 1)) ;;
          add|install|i)
            [ "$direct" = 1 ] || [ "$a" = add ] || return 0
            META_OFF=$i
            collect_pkg_args "$prog" "$global" "${@:$((i + 1))}"
            return 0 ;;
          -*)
            local next=$((i + 1))
            if [ "$IS_RESEARCH" = 1 ] && research_record_flag "$prog" "$a" "${CMD_META[$i]-}" "${!next-}" "${CMD_META[$next]-}"; then
              if install_value_flag "$prog" "$a"; then i=$next; fi
            else
              case "$prog:$a" in
                pnpm:-w|pnpm:--workspace-root|pnpm:-r|pnpm:--recursive|pnpm:--parallel|pnpm:--stream|pnpm:--aggregate-output|\
                pnpm:--ignore-workspace|pnpm:--if-present|pnpm:--ignore-scripts|pnpm:--offline|pnpm:--prefer-offline|pnpm:--frozen-lockfile|\
                yarn:--offline|yarn:--prefer-offline|yarn:--non-interactive|yarn:--ignore-scripts|yarn:--ignore-engines|\
                yarn:--frozen-lockfile|yarn:--pure-lockfile|yarn:--ignore-optional|yarn:--json|\
                bun:--bun|bun:-b|bun:--watch|bun:--hot|bun:--smol|bun:--if-present|bun:--prefer-offline|bun:--prefer-latest) ;;
                *) if install_value_flag "$prog" "$a" || has_option_value "$a" "${!next-}"; then i=$next; fi ;;
              esac
            fi ;;
          *) direct=0 ;;
        esac
        i=$((i + 1))
      done ;;
    pip|pip3)
      while [ "$i" -le $# ]; do
        a=${!i}
        [ "$a" = -- ] && return 0
        [ "$a" = install ] && { META_OFF=$i; collect_pkg_args pip 0 "${@:$((i + 1))}"; return 0; }
        i=$((i + 1))
      done ;;
    uv)
      while [ "$i" -le $# ]; do
        a=${!i}
        case "$a" in
          --) return 0 ;;
          --directory|--project|--config-file|--cache-dir|--python|-p|--color|--index|--default-index|--index-url|--extra-index-url)
            local next=$((i + 1))
            [ "$IS_RESEARCH" != 1 ] || research_record_flag uv "$a" "${CMD_META[$i]-}" "${!next-}" "${CMD_META[$next]-}" || true
            i=$((i + 2)) ;;
          --directory=*|--project=*)
            [ "$IS_RESEARCH" != 1 ] || research_record_flag uv "$a" "${CMD_META[$i]-}" "" "" || true
            i=$((i + 1)) ;;
          -*) i=$((i + 1))
              if has_option_value "$a" "${!i-}"; then i=$((i + 1)); fi ;;
          add)
            [ "$is_uv_pip" = 0 ] || return 0
            META_OFF=$i; collect_pkg_args uv 0 "${@:$((i + 1))}"; return 0 ;;
          pip)
            [ "$is_uv_pip" = 0 ] || return 0
            is_uv_pip=1; i=$((i + 1)) ;;
          install)
            [ "$is_uv_pip" = 1 ] || return 0
            META_OFF=$i; collect_pkg_args pip 0 "${@:$((i + 1))}"; return 0 ;;
          *) return 0 ;;
        esac
      done ;;
  esac
}

# Fallback conservative regex check for unparseable input or non-shell interpreter code.
check_raw_text() {
  local raw cmd npm_cmd py_cmd seg to d ci_dirs prefix
  local word="\"[^\"]*\"|'[^']*'|[^[:space:]]+"
  local trail='([[:space:]]+-{1,2}\S*)*'
  local tight_flags='([[:space:]]+-{1,2}[^-[:space:]]\S*)*'
  local pkg='[[:space:]]+[^-;&|)[:space:]]'
  local npm_ci='(^|[;&|([:space:]])(\S*/)?npm([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+ci([[:space:];&|)]|$)'
  local npm_tight='(\S*/)?npm'"$tight_flags"'[[:space:]]+(install|i|add)'"$trail$pkg"
  local npm_loose='(\S*/)?npm([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+(install|add)'"$trail$pkg"
  local js_loose='(\S*/)?(yarn|pnpm|bun)([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+add'"$trail$pkg"
  local npmpkg='(\S*/)?npm[[:space:]]+pkg[[:space:]]+set[[:space:]]+\S*[Dd]ependencies'
  local py_add='(\S*/)?(pip3?([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+install|uv([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+add)'"$trail"'[[:space:]]+[^-;&|[:space:]]'
  raw=$(whole "$1")
  if grep -qE "$npm_ci" <<<"$raw"; then
    while IFS= read -r seg || [ -n "$seg" ]; do
      if [[ $seg =~ (^|[[:space:]])(cd|pushd)[[:space:]]+($word) ]]; then
        if to=$(folders "${BASH_REMATCH[3]}"); then
          while IFS= read -r d; do [ ! -d "$d" ] || NPM_DIRS+=("$d"); done <<<"$to"
        else
          UNREAD=${BASH_REMATCH[3]}
        fi
      elif [[ $seg =~ (^|[[:space:]])cd[[:space:]]*$ ]]; then
        NPM_DIRS+=("$HOME")
      elif [[ $seg =~ (^|[[:space:]])popd([[:space:]]|$) ]]; then
        UNREAD=popd
      fi
      grep -qE "$npm_ci" <<<"$seg" || continue
      [ -z "$UNREAD" ] || { echo "BLOCKED: npm ci after a move to $UNREAD, a folder this guard cannot read, so it cannot tell whether node_modules there is the shared copy. $WAY_OUT" >&2; exit 2; }
      ci_dirs=$(printf '%s\n' "${NPM_DIRS[@]}")
      prefix=""
      if [[ $seg =~ (--prefix|-C)[=[:space:]]+($word) ]]; then
        prefix=${BASH_REMATCH[2]}
        ci_dirs=$(folders "$prefix") \
          || { echo "BLOCKED: npm ci into ${BASH_REMATCH[2]}, a folder this guard cannot read, so it cannot tell whether node_modules there is the shared copy. Name the folder in full." >&2; exit 2; }
      fi
      check_npm_dirs "$ci_dirs" ci "$prefix"
    done < <(printf '%s' "$raw" | tr '\n' ';' | sed -E 's/[0-9]*[<>]&[0-9-]*//g; s/&>/>/g; s/(&&|\|\||[;|&()])/\n\1\n/g')
  fi
  [ "${2:-0}" = 1 ] && return 0
  cmd=$(sed -E 's/[[:space:]]*[0-9]*(>>?|<)&?[[:space:]]*[^;&|<>[:space:]]+//g' <<<"$raw")
  npm_cmd=$(sed -E 's/[[:space:]](--prefix|--workspace|-w|-C|--registry|--loglevel|--cache|--userconfig)([[:space:]]+|=)[^;&|[:space:]]+//g' <<<"$cmd")
  if grep -qE "(^|[;&|([:space:]])($npm_tight|$npm_loose)" <<<"$npm_cmd" \
    || grep -qE "(^|[;&|([:space:]])$js_loose" <<<"$cmd"; then
    cmd_approved "$cmd" || block "via package-manager command"
  fi
  if grep -qE "(^|[;&|([:space:]])$npmpkg" <<<"$cmd"; then
    block "via package-manager command"
  fi
  py_cmd=$(sed -E 's/[[:space:]](-r|--requirement)([[:space:]]+|=)[^;&|[:space:]]+//g' <<<"$cmd")
  if grep -qE "(^|[;&|[:space:]])$py_add" <<<"$py_cmd"; then
    cmd_approved "$py_cmd" || block "via package-manager command"
  fi
}

scan_cmd_records() { # <cmd_text> <ci_only:0|1>
  local ci_only=${2:-0} kind argc ri word INSTALL_DIR="" CD_RESOLVED RESEARCH_STATE=""
  local cmd_chain=x cd_active=0 read_mode=""
  local -a RESEARCH_TAINTS=() RESEARCH_VARS=() CMD_META=()
  if [ "$IS_RESEARCH" = 1 ]; then
    INSTALL_DIR=$NPM_CWD
    read_mode=research
  else
    # Resolve only a literal path assigned immediately before the first cd.
    local move='^[[:space:]]*([a-zA-Z_][a-zA-Z_0-9]*)=([a-zA-Z0-9_./-]+)[[:space:]]*(;|&&)[[:space:]]*cd[[:space:]]+"\$([a-zA-Z_][a-zA-Z_0-9]*)"[[:space:]]*&&'
    if [[ $1 =~ $move && ${BASH_REMATCH[1]} = "${BASH_REMATCH[4]}" ]]; then
      set -- "cd ${BASH_REMATCH[2]} &&${1:${#BASH_REMATCH[0]}}"
    fi
    if [[ $1 =~ ^[[:space:]]*cd[[:space:]] && ${1//&&/} != *[';&|()'$'\n']* ]]; then
      INSTALL_DIR=$NPM_CWD
    fi
  fi
  local -a argv
  if ! declare -F cmd_read >/dev/null; then
    check_raw_text "$1" "$ci_only"
    return 0
  fi
  while IFS= read -r -d '' kind && IFS= read -r -d '' argc; do
    argv=()
    for ((ri = 0; ri < argc; ri++)); do
      IFS= read -r -d '' word || break
      argv+=("$word")
    done
    case "$kind" in
      taint)
        [ ${#argv[@]} -gt 0 ] && RESEARCH_TAINTS+=("${argv[0]}") ;;
      var)
        [ ${#argv[@]} -gt 0 ] && { RESEARCH_VARS+=("${argv[0]}"); RESEARCH_STATE=""; } ;;
      brk)
        [ "$IS_RESEARCH" = 1 ] && { INSTALL_DIR=""; cd_active=0; [ "${argv[0]-}" != cwd ] || UNREAD=${UNREAD:-"unknown cwd"}; } ;;
      meta)
        cmd_chain=${argv[0]:-x}
        CMD_META=("${argv[@]:1}") ;;
      cmd)
        if [ "$IS_RESEARCH" = 1 ] && [ -z "$RESEARCH_STATE" ]; then
          research_load_state
        fi
        if [ ${#argv[@]} -gt 0 ]; then
          check_npm_cmd "$ci_only" "${argv[@]}"
          [ "$ci_only" = 1 ] || check_install_cmd "${argv[@]}"
        fi
        cmd_chain=x
        CMD_META=() ;;
      code)
        cmd_chain=x
        CMD_META=()
        local CMD_INVOKE_RE line code
        cmd_invoke_re "${argv[0]}"
        # Python logical lines keep multiline strings and adjacent literals in
        # the call, but leave a later print of install instructions separate.
        if [[ ${argv[0]} == python* ]]; then
          code=$(python3 -I -c '
import sys, tokenize
previous = None
parts = []
for kind, text, start, end, _ in tokenize.generate_tokens(sys.stdin.readline):
    if kind == tokenize.NEWLINE:
        print("".join(parts))
        parts.clear()
        previous = None
    elif kind not in (tokenize.NL, tokenize.COMMENT):
        # A keyword argument such as shell=True is not another package.
        if kind == tokenize.OP and text == "=" and len(parts) >= 2 and parts[-2].strip() == ",":
            parts[-2] = ";"
        # Python 3.12+ tokenizes parts of an f-string separately.
        gap = " " if previous and previous != start else ""
        parts.append(gap + text.replace("\\\n", "").replace("\n", ";"))
        previous = end
' <<<"${argv[1]}") || exit 2
        else
          # Keep shell command breaks inside strings distinct from source line breaks.
          code=$(INTERP=${argv[0]} perl -0777 -pe '
            s/\\\n//g;
            my $depth = 0;
            my $node = $ENV{INTERP} =~ /^node(?:js)?$/;
            my @blocks;
            # Keep the whole argument list together, including expressions with variables.
            s{(?:\#|//)[^\n]*|(["\x27`])(?:\\.|(?!\1)[^\\])*\1|[][(){}]|\n}{
              my $part = $&;
              if (defined $1) {
                $part =~ tr/\n/;/;
              } elsif ($part =~ m{^(?:\#|//)}) {
                # Inside a call, a comment must neither split the command nor consume the joined arguments.
                if ($depth) { $part =~ tr/#;&|()/ /; }
                else { $part .= ";"; }
              } elsif ($part eq "{") {
                push @blocks, $depth;
                # Only a callback body starts fresh statements inside the outer call.
                $depth = 0 if $node && $` =~ /(?:=>|\))\s*$/;
              } elsif ($part eq "}") {
                $depth = pop @blocks if @blocks;
              } elsif ($part eq "\n") {
                $part = " " if $depth;
              } elsif ($part =~ /^[(\[]/) {
                ++$depth;
              } else {
                --$depth if $depth;
              }
              $part
            }gse;
            s/["\x27`]\s*[+.]\s*["\x27`]//g;
            s/([,+.])(?:\h*(?:#[^\n]*)?\n)+/$1 /g;
            s/\n\h*([,+.])/$1/g
          ' <<<"${argv[1]}") || exit 2
        fi
        while IFS= read -r line; do
          [[ $line =~ $CMD_INVOKE_RE ]] || continue
          # A subprocess argv list separates command words with commas.
          check_raw_text "${line//,/ }" "$ci_only"
        done <<<"$code" ;;
      raw)
        cmd_chain=x
        CMD_META=()
        [ ${#argv[@]} -ge 2 ] && check_raw_text "${argv[1]}" "$ci_only" ;;
    esac
  done < <(cmd_read "$1" "$read_mode")
}

. "${BASH_SOURCE[0]%/*}/lib/fast-screen.sh" 2>/dev/null
. "${BASH_SOURCE[0]%/*}/lib/cmd-reader.sh" 2>/dev/null || true
if [ "$TOOL" = "Bash" ]; then
  . "${BASH_SOURCE[0]%/*}/lib/cd-dir.sh" || exit 2
  CMD=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
  [ -z "$CMD" ] && exit 0
  if type fast_dep >/dev/null 2>&1; then fast_dep Bash "$CMD" "" && exit 0; fi
  NPM_CWD=$(echo "$INPUT" | jq -r '.cwd // empty')
  NPM_CWD=${NPM_CWD:-${CONVEYOR_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}}
  PROJECT_ROOT=$(git -C "$NPM_CWD" rev-parse --show-toplevel 2>/dev/null) || PROJECT_ROOT=${CONVEYOR_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-$NPM_CWD}}
  WAY_OUT="Run it from the folder itself, or name the folder: npm --prefix <folder> ci"
  NPM_DIRS=("$NPM_CWD"); UNREAD=""
  IS_RESEARCH=0
  if [ -z "${CONVEYOR_CARD:-}" ] && {
    [ "${CONVEYOR_LANE:-}" = research ] || [ -n "${CONVEYOR_RESEARCH_REPORTS:-}" ]
  }; then
    . "${BASH_SOURCE[0]%/*}/lib/research-install.sh" || { echo "BLOCKED: could not load conveyor/guards/lib/research-install.sh." >&2; exit 2; }
    if [ "${CONVEYOR_LANE:-}" = research ] || research_is_reports_in_root "${PROJECT_ROOT:-}" "${CONVEYOR_RESEARCH_REPORTS:-}"; then
      IS_RESEARCH=1
    fi
  fi
  # Anchored: approval must be the documented prefix of THE command, exactly
  # =1 -- `=10`, a token quoted mid-command, or a second command chained after
  # an approved one must NOT inherit approval. Approval covers ONE simple
  # command: with separators present, the approved first segment is stripped
  # and the REMAINDER re-enters matching, so `APPROVED=1 npm install ok &&
  # npm install sneaky` still blocks on sneaky. A card session (CONVEYOR_CARD) gets no prefix approval: the prefix is
  # the owner's, and a card that wrote it would approve its own package. A line end is a separator too, and the lines
  # are kept as they are, so a here-document after the approved command still has its end line for cmd_read.
  # npm ci is checked before the approval shortcut: no approval covers it.
  CMD_NORM=$(printf '%s' "$CMD" | sed -z 's/\\\n/ /g')
  if [ -z "${CONVEYOR_CARD:-}" ] && echo "$CMD_NORM" | grep -qE '^[[:space:]]*CONVEYOR_DEP_APPROVED=1[[:space:]]'; then
    scan_cmd_records "$CMD" 1
    case "$CMD_NORM" in
      *';'*|*'&'*|*'|'*|*$'\n'*)
        CMD=$(printf '%s' "$CMD" | sed -E '1s/^[[:space:]]*CONVEYOR_DEP_APPROVED=1[[:space:]][^;&|]*//')
        NPM_DIRS=("$NPM_CWD"); UNREAD=""
        ;;
      *) exit 0 ;;
    esac
  fi
  scan_cmd_records "$CMD" 0
  exit 0
fi

# MultiEdit carries an edits[] array, and an edit may name its own file_path
# that differs from tool_input.file_path. One strict path reader and one text
# reader across every content-screening hook: lib/edit-payload.sh.
#
# SOURCED HERE, BELOW THE BASH BRANCH, deliberately. This hook is registered on
# Bash as well as on the file tools. A load failure must block the write it
# cannot screen -- but blocking every Bash command too would leave no way to run
# the `git checkout` that restores the helper. The Bash branch has already
# returned by this point, so it never depends on the helper.
source "$(dirname "${BASH_SOURCE[0]}")/lib/edit-payload.sh" 2>/dev/null
hook_payload_loaded 2>/dev/null || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/guards/lib/edit-payload.sh, so it cannot screen this write. Restore it (git checkout conveyor/guards/lib/edit-payload.sh) and retry." >&2; exit 2; }
type fast_dep >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/guards/lib/fast-screen.sh, so it cannot screen this write. Restore it (git checkout conveyor/guards/lib/fast-screen.sh) and retry." >&2; exit 2; }

PATHS64=$(hook_edit_paths "$INPUT") || {
  echo "BLOCKED: ${BASH_SOURCE[0]##*/} read no JSON object with a tool_input.file_path string (and an edits[] of objects, each with no file_path or a non-empty string one) in this call, so it cannot tell whether the call writes a dependency manifest." >&2
  exit 2
}

MANIFEST_PATHS=()
MANIFEST_PY=()
declare -A SEEN_PATHS=()
while IFS= read -r P64; do
  [ -n "$P64" ] || continue
  # The `x` keeps a path's own trailing newlines, which $() would strip.
  P=$(printf '%s' "$P64" | base64 -d 2>/dev/null && printf x) || {
    echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not decode a path of this call." >&2
    exit 2
  }
  P=${P%x}
  [ -z "${SEEN_PATHS[$P]+x}" ] || continue
  SEEN_PATHS[$P]=1
  fast_dep "$TOOL" "" "$P"; RC=$?
  case "$RC" in
    1) MANIFEST_PATHS+=("$P"); MANIFEST_PY+=(0) ;;
    2) MANIFEST_PATHS+=("$P"); MANIFEST_PY+=(1) ;;
  esac
done <<<"$PATHS64"
[ ${#MANIFEST_PATHS[@]} -gt 0 ] || exit 0

path_new_text() { # <target path> -- newline-joined new text targeting that path, from hook_edit_pairs
  local target=$1 pairs p64 c64 p c out=''
  pairs=$(hook_edit_pairs "$INPUT")
  while IFS=$'\t' read -r p64 c64; do
    [ -n "$p64" ] || continue
    p=$(printf '%s' "$p64" | base64 -d 2>/dev/null && printf x) || continue
    p=${p%x}
    [ "$p" = "$target" ] || continue
    c=$(printf '%s' "$c64" | base64 -d 2>/dev/null && printf x) || continue
    c=${c%x}
    [ -z "$out" ] && out=$c || out+=$'\n'$c
  done <<<"$pairs"
  printf '%s' "$out"
}

block_manifest() {
  owner_approved "$1" && return 0
  echo "BLOCKED: adding a new dependency ('$1' in $FILE_PATH) requires the owner's explicit approval first." >&2
  echo "Rule 2: check the stdlib, an already-installed package, or an existing helper in shared/ or src/utils/ before reaching for a new package." >&2
  card_dependency_help
  echo "Once the owner has approved THIS package: CONVEYOR_DEP_APPROVED=$1 (exact, comma-separated for several) in .claude/settings.local.json env, or install it with CONVEYOR_DEP_APPROVED=1 npm install <pkg> as the command prefix." >&2
  echo "Or: the owner answers Yes today to a picker headed exactly \"Dep $1\" in the main checkout." >&2
  echo "If you need this package, record it as a main-only deferred item (one line under ## Main-only (deferred) in the evidence file) and go on without it; do not ask main." >&2
  exit 2
}

unreadable_manifest() {
  echo "BLOCKED: $1" >&2
  exit 2
}

# A card session (CONVEYOR_CARD) reads no approval from the environment: only the owner's picker approves its package.
APPROVED=,
[ -n "${CONVEYOR_CARD:-}" ] || APPROVED=",${CONVEYOR_DEP_APPROVED:-},"
# Both readers below place an edit at the first match of its old text. A Codex
# hunk lands where its `@@` anchor says, which this hook never sees, so old text
# that is in the file more than once is refused (readers exit 3), not guessed.
ambiguous() {
  echo "BLOCKED: this edit's old text is in $FILE_PATH more than once, so where it lands cannot be told and it cannot be screened for a new dependency. Give the edit enough of its surrounding lines to match once." >&2
  exit 2
}

for ((MI = 0; MI < ${#MANIFEST_PATHS[@]}; MI++)); do
FILE_PATH=${MANIFEST_PATHS[MI]}
PY_MANIFEST=${MANIFEST_PY[MI]}

# Python manifests: the edit is applied to the file on disk and the
# names the result declares are compared with the names it declares now; a
# name only the result has is new. Names are PEP 503-normalised, so a case or
# separator change is not new. A new name is approved in its normalised form or
# as any line of the result spells it, so a Yes to "Dep My_Pkg" lets in
# My_Pkg==1.0 even with my.pkg written above it. An
# option line (`-e`, `--index-url`) counts whole, so a new one blocks too. A
# manifest this cannot read blocks.
if [ "$PY_MANIFEST" = 1 ]; then
  NEW=$(printf '%s' "$INPUT" | python3 -I -c '
import json, os, re, sys
payload = json.load(sys.stdin)
ti = payload.get("tool_input") or {}
path = sys.argv[1]
top = ti.get("file_path")
is_write = payload.get("tool_name") == "Write" and top == path
edits = []
if not is_write and top == path and (ti.get("old_string") is not None or ti.get("new_string") is not None):
    edits.append(ti)
edits.extend(e for e in (ti.get("edits") or []) if (e.get("file_path") if "file_path" in e else top) == path)
if (not is_write and not edits) or (is_write and not (ti.get("content") or "") and not edits):
    raise SystemExit(6)
before = open(path).read() if os.path.exists(path) else ""
after = (ti.get("content") or "") if is_write else before
for e in edits:
    old, new = e.get("old_string"), e.get("new_string")
    if old is None or new is None:
        continue
    if old and old not in after:
        raise SystemExit(1)
    if old and not e.get("replace_all") and after.count(old) > 1:
        raise SystemExit(3)
    after = after.replace(old, new, -1 if e.get("replace_all") else 1) if old else after + new
'"$MANIFEST_NAMES"'
# One JSON array per new name, so an option line with a tab or newline in it
# stays one spelling. A NUL would split it again where the shell reads it.
if "\0" in after:
    raise SystemExit(1)
spelt = names(path, after)
for n in sorted(spelt.keys() - names(path, before).keys()):
    print(json.dumps([n] + sorted(spelt[n])))
' "$FILE_PATH" 2>/dev/null) || {
    RC=$?
    [ "$RC" != 6 ] || continue
    [ "$RC" != 3 ] || ambiguous
    echo "BLOCKED: could not read the dependencies $FILE_PATH would declare after this edit, so it cannot be screened for a new one." >&2
    exit 2
  }
  while IFS= read -r RECORD; do
    [ -n "$RECORD" ] || continue
    mapfile -d '' -t SPELLINGS < <(jq -j '.[] | ., "\u0000"' <<<"$RECORD")
    for SPELT in "${SPELLINGS[@]}"; do
      case "$APPROVED" in *",$SPELT,"*) continue 2 ;; esac
      owner_approved "$SPELT" && continue 2
    done
    block_manifest "${SPELLINGS[1]}"
  done <<<"$NEW"
  continue
fi

# What the manifest will SAY once this edit lands is the question, so the edit
# is applied to the file on disk and the result's dependency maps are read.
# Guessing at a fragment's line shapes answered a different one: a "version"-
# shaped metadata key, a script name, or a URL in an unrelated section all read
# as packages, and a real addition written in a shape the regex did not know
# read as nothing.
PY_OK=1
CANDIDATES=$(printf '%s' "$INPUT" | python3 -I -c '
import json, os, sys
payload = json.load(sys.stdin)
ti = payload.get("tool_input") or {}
path = sys.argv[1]
top = ti.get("file_path")
is_write = payload.get("tool_name") == "Write" and top == path
edits = []
if not is_write and top == path and (ti.get("old_string") is not None or ti.get("new_string") is not None):
    edits.append(ti)
edits.extend(e for e in (ti.get("edits") or []) if (e.get("file_path") if "file_path" in e else top) == path)
if (not is_write and not edits) or (is_write and not (ti.get("content") or "") and not edits):
    raise SystemExit(6)
# Exit 4: the file on disk is not JSON; exit 5: the result would not be. Either
# way the dependency maps cannot be read, and guessing from line shapes named
# the wrong package.
if os.path.exists(path):
    try:
        json.loads(open(path).read())
    except ValueError:
        raise SystemExit(4)
text = (ti.get("content") or "") if is_write else (open(path).read() if os.path.exists(path) else "")
for e in edits:
    old, new = e.get("old_string"), e.get("new_string")
    if old is None or new is None:
        continue
    if old and old not in text:
        raise SystemExit(1)
    if old and not e.get("replace_all") and text.count(old) > 1:
        raise SystemExit(3)
    text = text.replace(old, new, -1 if e.get("replace_all") else 1) if old else text + new
try:
    m = json.loads(text)
except ValueError:
    raise SystemExit(5)
'"$MANIFEST_NAMES"'
keys = js_names(m)
print("\n".join(sorted(keys)))
' "$FILE_PATH" 2>/dev/null) || {
  RC=$?
  [ "$RC" != 6 ] || continue
  [ "$RC" != 3 ] || ambiguous
  [ "$RC" != 4 ] || unreadable_manifest "$FILE_PATH is not valid JSON as it stands, so an edit to it cannot be screened for a new dependency. Restore the last committed copy with a Bash command (git show HEAD:<repo-relative path> > $FILE_PATH), then redo the edit."
  [ "$RC" != 5 ] || unreadable_manifest "this edit would leave $FILE_PATH as invalid JSON, so it cannot be screened for a new dependency. Redo the edit so the result is valid JSON."
  PY_OK=0
}

if [ "$PY_OK" = 0 ]; then
  # The edit could not be applied to the file on disk (its old_string is gone,
  # or the result is not JSON), so fall back to line-shape matching rather than
  # letting an unreadable manifest change through.
  # Spec shapes: semver/ranges (incl. >= <=), dist-tags as a single word,
  # *, and workspace/file/npm/link/github/git/URL forms. "version" is the
  # only same-shaped top-level key -- excluded by name. A false block on a
  # metadata fragment is fail-closed and loud; rewriting the full file via
  # Write takes the structural path above.
  CANDIDATES=$(path_new_text "$FILE_PATH" \
    | grep -oE '"[@a-zA-Z0-9][@a-zA-Z0-9._/-]*"[[:space:]]*:[[:space:]]*"(workspace:|file:|npm:|link:|github:|git\+|https?:|\*|(>=|<=|[~^><])?[0-9]|[A-Za-z][A-Za-z0-9._-]*")[^"]*"?' \
    | sed -E 's/^"([^"]+)".*/\1/' \
    | grep -vxE 'version')
fi

# A brand-new package.json is a new dependency surface in itself: every
# candidate counts as new.
if [ ! -f "$FILE_PATH" ]; then
  for NAME in $CANDIDATES; do
    case "$APPROVED" in *",$NAME,"*) continue ;; esac
    owner_approved "$NAME" && continue
    block "'$NAME' in NEW file $FILE_PATH"
  done
  continue
fi

# "Existing" means present in a DEPENDENCY MAP of the on-disk manifest --
# a whole-file grep counted a script or metadata key with the same name
# (e.g. "build") as an existing dependency.
for NAME in $CANDIDATES; do
  case "$APPROVED" in *",$NAME,"*) continue ;; esac
  if ! jq -e --arg n "$NAME" '
       ((.dependencies // {}) + (.devDependencies // {}) +
        (.optionalDependencies // {}) + (.peerDependencies // {})) | has($n)' \
       "$FILE_PATH" >/dev/null 2>&1; then
    block_manifest "$NAME"
  fi
done
done

exit 0
