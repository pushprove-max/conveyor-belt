#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Research-lane install helpers for dependency-addition-guard.sh (sourced, never run).
# Allowed install roots come strictly from the process environment (CONVEYOR_RESEARCH_REPORTS, TMPDIR), never from
# command text. Variable assignments and taint records come from cmd-reader.sh (`cmd_read <cmd> research`); quoting
# metadata prevents expanding literal $, escaped \$, or quoted/flag-embedded ~. All comparisons follow symlinks.

_RESEARCH_PY='
import json, os, re, sys

ENV_KEYS = ("CONVEYOR_RESEARCH_REPORTS", "TMPDIR")
VAR_REF_RE = re.compile(r"\$(?:([A-Za-z_][A-Za-z0-9_]*)|\{([A-Za-z_][A-Za-z0-9_]*)\})")
BAD_HOME_CHARS = re.compile(r"[\x00-\x1f\x7f$`*?\[{}~]")
BAD_RESULT_CHARS = re.compile(r"[\x00-\x1f\x7f$`*?\[{]")

def in_roots(path, roots):
    return any(os.path.commonpath([r, path]) == r for r in roots)

def expand_tilde(word, meta, home_tainted):
    if word == "~" or word.startswith("~/"):
        if "t" in meta or home_tainted:
            return None
        h = os.environ.get("HOME", "")
        if not h or not os.path.isabs(h) or BAD_HOME_CHARS.search(h):
            return None
        return h + word[1:]
    if word.startswith("~"):
        return None
    return word

def expand_vars(word, meta, vars_map):
    if "$" not in word:
        return word
    if "v" in meta:
        return None
    out = []
    i, n = 0, len(word)
    while i < n:
        c = word[i]
        if c == "$":
            m = VAR_REF_RE.match(word, i)
            if not m:
                return None
            name = m.group(1) or m.group(2)
            if name not in vars_map:
                return None
            out.append(vars_map[name])
            i = m.end()
        else:
            out.append(c)
            i += 1
    res = "".join(out)
    return None if "$" in res else res

def expand_word(word, meta, vars_map, home_tainted, allow_leading_dash=False):
    if not word:
        return None
    # Bash expands leading tilde before parameter expansion, never after.
    word = expand_tilde(word, meta, home_tainted)
    if word is None:
        return None
    res = expand_vars(word, meta, vars_map)
    if res is None or not res or BAD_RESULT_CHARS.search(res):
        return None
    if not allow_leading_dash and res[0] in ("-", "+"):
        return None
    return res

def cmd_load(raw_json):
    data = json.loads(raw_json)
    roots = []
    taints = set(data.get("taints") or ())
    all_tainted = "*" in taints
    home_tainted = all_tainted or "HOME" in taints
    pwd_tainted = all_tainted or "PWD" in taints
    vars_map = {}
    for k in ENV_KEYS:
        v = os.environ.get(k, "")
        if v and os.path.isabs(v):
            roots.append(os.path.realpath(v))
            if not all_tainted and k not in taints:
                vars_map[k] = v
    for entry in data.get("vars") or ():
        if "=" not in entry:
            continue
        name, rest = entry.split("=", 1)
        if name in ENV_KEYS:
            vars_map.pop(name, None)
            continue
        if not name or all_tainted or name in taints:
            continue
        if len(rest) < 2 or rest[1] != ":" or rest[0] not in ("u", "q"):
            continue
        tag, raw = rest[0], rest[2:]
        if tag == "q":
            # Keep literal paths only when they cannot trigger a later $ or ~ re-expansion.
            if not raw or raw.startswith("~") or BAD_RESULT_CHARS.search(raw):
                continue
            val = raw
        else:
            val = expand_word(raw, "", vars_map, home_tainted, allow_leading_dash=True)
            if val is None:
                continue
        if not os.path.isabs(val) and pwd_tainted:
            continue
        vars_map[name] = val
    print(json.dumps({
        "roots": roots,
        "vars": vars_map,
        "home_tainted": home_tainted,
        "pwd_tainted": pwd_tainted,
    }))

def cmd_expand(state_json, word, meta):
    st = json.loads(state_json)
    res = expand_word(word, meta, st["vars"], st["home_tainted"])
    if res is None:
        sys.exit(1)
    print(res)

def check_links(cur, names, roots):
    for m in names:
        p = os.path.join(cur, m)
        if os.path.islink(p) and not in_roots(os.path.realpath(p), roots):
            return False
    return True

def check_walk(dest, mode, roots):
    if mode == "here_npm":
        return check_links(dest, ("package.json", "package-lock.json", "npm-shrinkwrap.json", "node_modules"), roots)
    if mode == "walk_npm":
        stop = ("package.json", "node_modules")
        check = ("package.json", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "bun.lock", "bun.lockb", "node_modules")
    elif mode == "walk_pnpm":
        stop = ("package.json", "pnpm-workspace.yaml", "node_modules")
        check = ("package.json", "package-lock.json", "npm-shrinkwrap.json", "pnpm-workspace.yaml", "pnpm-lock.yaml", "node_modules")
    elif mode == "walk_py":
        stop = ("pyproject.toml",)
        check = ("pyproject.toml", "uv.lock", ".venv")
    else:
        return False
    cur = dest
    while True:
        if not check_links(cur, check, roots):
            return False
        found = False
        for m in stop:
            p = os.path.join(cur, m)
            exists = (os.path.isdir(p) or os.path.islink(p)) if m == "node_modules" else (os.path.isfile(p) or os.path.islink(p))
            if exists:
                found = True
                break
        if found:
            return in_roots(cur, roots)
        parent = os.path.dirname(cur)
        if parent == cur:
            return False
        cur = parent

def cmd_check(state_json, mode, dirs):
    st = json.loads(state_json)
    roots = st["roots"]
    if not roots or not dirs:
        sys.exit(1)
    for d in dirs:
        if not d:
            sys.exit(1)
        dest = os.path.realpath(d)
        if not in_roots(dest, roots):
            sys.exit(1)
        if mode != "exact" and not check_walk(dest, mode, roots):
            sys.exit(1)

mode = sys.argv[1]
if mode == "load":
    cmd_load(sys.stdin.read())
elif mode == "expand":
    cmd_expand(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else "")
elif mode == "check":
    cmd_check(sys.argv[2], sys.argv[3], sys.argv[4:])
else:
    sys.exit(2)
'

research_load_state() {
  local taints_json payload
  taints_json=$(printf '%s\0' ${RESEARCH_TAINTS[@]+"${RESEARCH_TAINTS[@]}"} | jq -Rsc 'split("\u0000")[:-1]') || {
    echo "BLOCKED: could not read Research session variable assignments." >&2
    exit 2
  }
  payload=$(jq -cn \
    --argjson taints "$taints_json" \
    '{taints: $taints, vars: $ARGS.positional}' \
    --args ${RESEARCH_VARS[@]+"${RESEARCH_VARS[@]}"}) || {
    echo "BLOCKED: could not read Research session variable assignments." >&2
    exit 2
  }
  RESEARCH_STATE=$(printf '%s' "$payload" | python3 -I -c "$_RESEARCH_PY" load) || {
    echo "BLOCKED: could not read Research session variable assignments." >&2
    exit 2
  }
}

research_is_reports_in_root() { # <project_root> <reports_dir>
  [ -n "${1-}" ] && [ -n "${2-}" ] && python3 -I -c '
import os, sys
root, rep = sys.argv[1], sys.argv[2]
if not os.path.isabs(rep):
    sys.exit(1)
r, p = os.path.realpath(root), os.path.realpath(rep)
sys.exit(0 if os.path.commonpath([r, p]) == r and p != r else 1)
' "$1" "$2"
}

research_home_tainted() {
  jq -e '.home_tainted == true' <<<"$RESEARCH_STATE" >/dev/null 2>&1
}

research_expand() {
  python3 -I -c "$_RESEARCH_PY" expand "$RESEARCH_STATE" "$1" "${2-}"
}

research_dirs_ok() { # <exact|walk_npm|walk_pnpm|walk_py> <dir...>
  python3 -I -c "$_RESEARCH_PY" check "$RESEARCH_STATE" "$@"
}

# research_resolve_one <word> <meta> <unread_flag> <base_dirs...>: prints resolved absolute paths (one per line).
research_resolve_one() {
  local word=$1 meta=$2 unread=$3 ed b
  shift 3
  ed=$(research_expand "$word" "$meta") || return 1
  if [[ $ed == /* ]]; then
    printf '%s\n' "$ed"
    return 0
  fi
  [ -z "$unread" ] || return 1
  [ "$#" -gt 0 ] || return 1
  for b in "$@"; do
    [ -n "$b" ] || return 1
    printf '%s\n' "$b/$ed"
  done
}

research_resolve_list() { # <out_arr_name> <unread_flag> <base_dirs...> -- <word> <meta> ...
  local _out_name=$1 _unread=$2
  shift 2
  local -a _bases=() _pairs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do _bases+=("$1"); shift; done
  [ "$#" -gt 0 ] && shift
  _pairs=("$@")
  local -n _out_ref=$_out_name
  _out_ref=()
  local _k _lines _l
  for ((_k = 0; _k < ${#_pairs[@]}; _k += 2)); do
    _lines=$(research_resolve_one "${_pairs[_k]}" "${_pairs[_k + 1]}" "$_unread" "${_bases[@]}") || return 1
    while IFS= read -r _l; do
      [ -n "$_l" ] && _out_ref+=("$_l")
    done <<<"$_lines"
  done
  [ "${#_out_ref[@]}" -gt 0 ]
}

research_block_dest() { # <kind> <detail>
  local hint="Use npm --prefix <folder inside CONVEYOR_RESEARCH_REPORTS or TMPDIR> install <pkg>."
  case "$1" in
    pip) hint="Use pip install --target <folder inside CONVEYOR_RESEARCH_REPORTS or TMPDIR> <pkg>." ;;
    pnpm) hint="Use pnpm --dir <folder inside CONVEYOR_RESEARCH_REPORTS or TMPDIR> add <pkg>." ;;
    yarn|bun) hint="Use $1 --cwd <folder inside CONVEYOR_RESEARCH_REPORTS or TMPDIR> add <pkg>." ;;
    uv) hint="Use uv --project <folder inside CONVEYOR_RESEARCH_REPORTS or TMPDIR> add <pkg>." ;;
  esac
  echo "BLOCKED: install outside CONVEYOR_RESEARCH_REPORTS or TMPDIR is not allowed in a Research session ($2)." >&2
  echo "$hint" >&2
  exit 2
}

research_cd_cmd() { # <prog> <dir_word> <dir_meta>
  # Invariant: every resolved target must exist on disk, otherwise the cwd becomes UNREAD (never dropped).
  local prog=$1 d=$2 dm=$3 ed to p eff_unread=$UNREAD
  local -a bases=("${NPM_DIRS[@]}") dirs=()
  if [ -n "$INSTALL_DIR" ]; then
    bases=("$INSTALL_DIR")
    [ "$cd_active" = 1 ] && eff_unread=""
  fi
  if ed=$(research_expand "$d" "$dm") && to=$(research_resolve_one "$d" "$dm" "$eff_unread" "${bases[@]}"); then
    while IFS= read -r p; do
      [ -n "$p" ] && [ -d "$p" ] || { UNREAD=${d:-"unknown cwd"}; INSTALL_DIR=""; cd_active=0; return 0; }
      dirs+=("$p")
    done <<<"$to"
    if [ "${#dirs[@]}" -eq 0 ]; then
      UNREAD=${d:-"unknown cwd"}; INSTALL_DIR=""; cd_active=0; return 0
    fi
    if [ "$prog" = cd ] && [ "$cmd_chain" = a ] && cd_resolve "$INSTALL_DIR" "$ed" 1 ""; then
      INSTALL_DIR=$CD_RESOLVED
      cd_active=1
    else
      INSTALL_DIR=""
      cd_active=0
    fi
    NPM_DIRS+=("${dirs[@]}")
  else
    UNREAD=${d:-"unknown cwd"}
    INSTALL_DIR=""
    cd_active=0
  fi
}

research_record_flag() { # <kind> <flag> <flag_meta> <next_val> <next_meta>
  local kind=$1 a=$2 m=$3 nv=$4 nm=$5
  case "$kind:$a" in
    npm:--prefix|npm:-C) prefix=$nv; dest_dirs+=("$nv"); dest_metas+=("$nm"); has_dest=1; return 0 ;;
    npm:--prefix=*|npm:-C=*) prefix=${a#*=}; dest_dirs+=("${a#*=}"); dest_metas+=("$m"); has_dest=1; return 0 ;;
    npm:-C?*) prefix=${a#-C}; dest_dirs+=("${a#-C}"); dest_metas+=("$m"); has_dest=1; return 0 ;;
    pip:-t|pip:--target) dest_dirs+=("$nv"); dest_metas+=("$nm"); has_dest=1; return 0 ;;
    pip:--target=*) dest_dirs+=("${a#*=}"); dest_metas+=("$m"); has_dest=1; return 0 ;;
    pip:-t?*) dest_dirs+=("${a#-t}"); dest_metas+=("$m"); has_dest=1; return 0 ;;
    pip:--prefix|pip:--prefix=*|pip:--root|pip:--root=*|pip:--user) pip_bad_dest=1; return 0 ;;
    pnpm:-C|pnpm:--dir|yarn:--cwd|bun:--cwd) dest_dirs+=("$nv"); dest_metas+=("$nm"); has_dest=1; return 0 ;;
    pnpm:--dir=*|pnpm:-C=*|yarn:--cwd=*|bun:--cwd=*) dest_dirs+=("${a#*=}"); dest_metas+=("$m"); has_dest=1; return 0 ;;
    pnpm:-C?*) dest_dirs+=("${a#-C}"); dest_metas+=("$m"); has_dest=1; return 0 ;;
    uv:--directory) uv_dirs+=("$nv"); uv_metas+=("$nm"); has_uv_dir=1; return 0 ;;
    uv:--directory=*) uv_dirs+=("${a#*=}"); uv_metas+=("$m"); has_uv_dir=1; return 0 ;;
    uv:--project) uv_proj_dirs+=("$nv"); uv_proj_metas+=("$nm"); has_uv_proj=1; return 0 ;;
    uv:--project=*) uv_proj_dirs+=("${a#*=}"); uv_proj_metas+=("$m"); has_uv_proj=1; return 0 ;;
  esac
  return 1
}

research_check_install() { # <kind>
  local kind=$1 k walk_mode=exact eff_unread=$UNREAD
  local -a base_dirs=("${NPM_DIRS[@]}") pairs=() rdirs=() uv_rdirs=() uv_proj_rdirs=()
  if [ "${cmd_chain:-x}" = r ]; then
    research_block_dest "$kind" "remote command"
  elif [ "${cmd_chain:-x}" = x ]; then
    base_dirs=()
    eff_unread=${eff_unread:-"non-top-level command"}
  elif [ -n "$INSTALL_DIR" ]; then
    base_dirs=("$INSTALL_DIR")
    [ "$cd_active" = 1 ] && eff_unread=""
  fi
  case "$kind" in
    npm)
      if [ "$has_dest" = 1 ]; then
        for ((k = 0; k < ${#dest_dirs[@]}; k++)); do pairs+=("${dest_dirs[k]}" "${dest_metas[k]}"); done
        research_resolve_list rdirs "$eff_unread" "${base_dirs[@]}" -- "${pairs[@]}" \
          || research_block_dest npm "${dest_dirs[*]}"
        walk_mode=here_npm
      else
        [ -z "$eff_unread" ] || research_block_dest npm "$eff_unread"
        rdirs=("${base_dirs[@]}")
        walk_mode=walk_npm
      fi
      check_npm_dirs "$(printf '%s\n' "${rdirs[@]}")" install "$([ "$has_dest" = 1 ] && echo explicit || true)"
      [ "$ci_only" = 0 ] || return 0
      research_dirs_ok "$walk_mode" "${rdirs[@]}" || research_block_dest npm "${rdirs[*]}"
      return 0 ;;
    pip)
      [ "$pip_bad_dest" = 0 ] || research_block_dest pip "pip --prefix/--root/--user"
      [ "$has_dest" = 1 ] || research_block_dest pip "pip requires --target"
      if [ "$has_uv_dir" = 1 ]; then
        for ((k = 0; k < ${#uv_dirs[@]}; k++)); do pairs+=("${uv_dirs[k]}" "${uv_metas[k]}"); done
        research_resolve_list uv_rdirs "$eff_unread" "${base_dirs[@]}" -- "${pairs[@]}" \
          || research_block_dest pip "${uv_dirs[*]}"
        research_dirs_ok exact "${uv_rdirs[@]}" || research_block_dest pip "${uv_rdirs[*]}"
        base_dirs=("${uv_rdirs[@]}")
        eff_unread=""
        pairs=()
      fi
      for ((k = 0; k < ${#dest_dirs[@]}; k++)); do pairs+=("${dest_dirs[k]}" "${dest_metas[k]}"); done
      research_resolve_list rdirs "$eff_unread" "${base_dirs[@]}" -- "${pairs[@]}" \
        || research_block_dest pip "${dest_dirs[*]}"
      research_dirs_ok exact "${rdirs[@]}" || research_block_dest pip "${rdirs[*]}"
      return 0 ;;
    pnpm|yarn|bun)
      walk_mode=$([ "$kind" = pnpm ] && echo walk_pnpm || echo walk_npm)
      if [ "$has_dest" = 1 ]; then
        for ((k = 0; k < ${#dest_dirs[@]}; k++)); do pairs+=("${dest_dirs[k]}" "${dest_metas[k]}"); done
        research_resolve_list rdirs "$eff_unread" "${base_dirs[@]}" -- "${pairs[@]}" \
          || research_block_dest "$kind" "${dest_dirs[*]}"
      else
        [ -z "$eff_unread" ] || research_block_dest "$kind" "$eff_unread"
        rdirs=("${base_dirs[@]}")
      fi
      research_dirs_ok "$walk_mode" "${rdirs[@]}" || research_block_dest "$kind" "${rdirs[*]}"
      return 0 ;;
    uv)
      if [ "$has_uv_dir" = 1 ]; then
        for ((k = 0; k < ${#uv_dirs[@]}; k++)); do pairs+=("${uv_dirs[k]}" "${uv_metas[k]}"); done
        research_resolve_list uv_rdirs "$eff_unread" "${base_dirs[@]}" -- "${pairs[@]}" \
          || research_block_dest uv "${uv_dirs[*]}"
        research_dirs_ok "$([ "$has_uv_proj" = 1 ] && echo exact || echo walk_py)" "${uv_rdirs[@]}" \
          || research_block_dest uv "${uv_rdirs[*]}"
        base_dirs=("${uv_rdirs[@]}")
        eff_unread=""
        pairs=()
      fi
      if [ "$has_uv_proj" = 1 ]; then
        for ((k = 0; k < ${#uv_proj_dirs[@]}; k++)); do pairs+=("${uv_proj_dirs[k]}" "${uv_proj_metas[k]}"); done
        research_resolve_list uv_proj_rdirs "$eff_unread" "${base_dirs[@]}" -- "${pairs[@]}" \
          || research_block_dest uv "${uv_proj_dirs[*]}"
        research_dirs_ok walk_py "${uv_proj_rdirs[@]}" || research_block_dest uv "${uv_proj_rdirs[*]}"
      elif [ "$has_uv_dir" = 0 ]; then
        [ -z "$eff_unread" ] || research_block_dest uv "$eff_unread"
        research_dirs_ok walk_py "${base_dirs[@]}" || research_block_dest uv "${base_dirs[*]}"
      fi
      return 0 ;;
  esac
  research_block_dest "$kind" "${NPM_DIRS[*]}"
}
