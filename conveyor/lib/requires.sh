#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# What Conveyor needs on this machine (docs/setup.md, Requirements), each at its minimum version, checked and installed.
#   requires.sh check: one `ok:` or `missing:` line for each requirement; exit 1 when one is missing.
#   requires.sh install [--password-file <file>]: installs each core or enabled requirement that is missing or too old,
#     with Homebrew on macOS and apt-get or dnf on Linux, then checks it again. AI CLIs are optional and not installed.
#     Exit 0 when every one is there; 1, naming the requirement and the reason, when an install fails or leaves it
#     missing; 3 when a Linux install needs sudo and sudo asks for a password: setup asks the user for it and runs this
#     again with it in <file>, which is read and deleted before anything else is done.
#   requires.sh run <command> [args]: runs <command> on the PATH the checks read (Homebrew's folders first on macOS), so
#     a CLI the install put there (gh) is found though the caller's PATH does not have it.
# Each check reads the program the engine and the Board run: the first on PATH once p_path (lib/portable.sh) has put
# Homebrew's folders first on macOS, as conveyor.sh does. A newer copy further on PATH, or off it, does not count.
# Setup runs this before conveyor.sh, which needs bash 5.1, so it must run in macOS's bash 3.2: no associative arrays,
# no mapfile, no empty arrays under set -u. Its functions are named req_*; doctor (lib/setup.sh) sources this file for
# req_report, req_guards and req_pulse, and guarded Claude session launches call req_guards --require.
REQ_HERE=.; [[ ${BASH_SOURCE[0]} != */* ]] || REQ_HERE=${BASH_SOURCE[0]%/*}
. "$REQ_HERE/portable.sh" || exit 1

# Fix hint command: /conveyor-belt:setup only inside plugin invocations (CLAUDE_PLUGIN_ROOT set), else `conveyor setup`.
req_fixcmd() {
  if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ]; then echo /conveyor-belt:setup
  else echo 'conveyor setup'; fi
}
# True unless dashboard-term.json sets terminal mode to off (reuses termpolicy/termmode from lib/doctor.sh).
# Invalid policy or missing jq keeps tmux required so an unreadable policy never hides a missing dependency.
req_need_tmux() {
  local f mode rc=0
  declare -F termmode >/dev/null || . "$REQ_HERE/doctor.sh" || return 0
  f=$(termpolicy 2>/dev/null) || return 0
  mode=$(termmode "$f" 2>/dev/null) || rc=$?
  [ "$rc" = 0 ] && [ "$mode" = off ] && return 1
  return 0
}
# State folder for <main>, matching ST resolution in lib/paths.sh via hostlocal.sh (bash 3.2-safe, remote-SSH-safe).
req_state_dir() { # <main>
  local main=$1 host=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json st=''
  if ! p_absent "$host" && type -P python3 >/dev/null && [ -r "$REQ_HERE/hostlocal.sh" ]; then
    declare -F host_state_dir >/dev/null || . "$REQ_HERE/hostlocal.sh" || { printf '%s/conveyor/state\n' "$main"; return 0; }
    st=$(host_state_dir "$main" "$host" 2>/dev/null) || st=''
  fi
  printf '%s\n' "${st:-$main/conveyor/state}"
}
# True when Codex or Antigravity guards are enabled: Codex builder/fix/testFix/research, or any Antigravity seat/research.
# Uses seat()/ctl() inside doctor() and reads control.json/project.json with jq when run standalone.
req_need_node() {
  local t c p cf main
  type -P jq >/dev/null || return 1
  if declare -F seat >/dev/null && declare -F ctl >/dev/null; then
    for t in builder fix testFix; do
      c=$(seat "$t" 2>/dev/null) || continue
      case $(jq -r '.agent // empty' <<<"$c" 2>/dev/null) in codex|antigravity) return 0 ;; esac
    done
    for t in reviewer judge relnotes; do
      c=$(seat "$t" 2>/dev/null) || continue
      [ "$(jq -r '.agent // empty' <<<"$c" 2>/dev/null)" = antigravity ] && return 0
    done
    c=$(ctl 2>/dev/null) && [ "$(jq -r '.tests.cli? // empty' <<<"$c" 2>/dev/null)" = antigravity ] && return 0
    p=${PACK:-}
  else
    main=${CONVEYOR_MAIN:-$PWD}
    p=${PACK:-$main/.conveyor/project.json}
    cf=${CONTROL:-$(req_state_dir "$main")/control.json}
    [ -r "$cf" ] && jq -e '
      (.model.cli? == "codex" or .model.cli? == "antigravity"
        or .fix.cli? == "codex" or .fix.cli? == "antigravity"
        or .testFix.cli? == "codex" or .testFix.cli? == "antigravity"
        or .reviewer.cli? == "antigravity" or .judge.cli? == "antigravity" or .tests.cli? == "antigravity"
        or (.rules.relnotes != false and .relnotes.cli? == "antigravity"))
    ' "$cf" >/dev/null 2>&1 && return 0
  fi
  [ -n "$p" ] && [ -r "$p" ] && jq -e '(.lanes.research.cli? == "codex" or .lanes.research.cli? == "antigravity")' "$p" >/dev/null 2>&1 && return 0
  return 1
}
# True when the active project (or CONVEYOR_TRACKER_FILE before a pack has a tracker block) uses GitHub as its tracker
# or forge, or when no project pack or tracker file is known yet. Must stay bash 3.2-safe and fail safe to requiring gh.
req_need_gh() {
  local main p tf tt fg rem url prov root has_pk=0
  main=${MAIN:-${CONVEYOR_MAIN:-}}
  p=${PACK:-}
  [ -n "$p" ] || [ -z "$main" ] || p=$main/.conveyor/project.json
  if [ -z "$p" ]; then
    main=$PWD
    p=$main/.conveyor/project.json
  fi
  tf=${CONVEYOR_TRACKER_FILE:-}
  if [ -n "$p" ] && [ -r "$p" ]; then
    has_pk=1
  elif [ -z "$tf" ]; then
    return 0
  fi
  type -P jq >/dev/null || return 0
  if [ "$has_pk" = 1 ]; then
    jq -e 'type == "object"' "$p" >/dev/null 2>&1 || return 0
  fi
  # Read CONVEYOR_TRACKER_FILE when no pack exists yet or the pack has no tracker block (first setup or switch).
  if [ "$has_pk" = 1 ] && jq -e 'has("tracker")' "$p" >/dev/null 2>&1; then
    tt=$(jq -r '.tracker.type? // "github"' "$p" 2>/dev/null) || return 0
    fg=$(jq -r '.tracker.forge? // ""' "$p" 2>/dev/null) || return 0
  elif [ -n "$tf" ]; then
    [ -r "$tf" ] && [ ! -d "$tf" ] || return 0
    tt=$(jq -r 'if type == "object" then (.type? // "github") else error("not object") end' "$tf" 2>/dev/null) || return 0
    fg=$(jq -r 'if type == "object" then (.forge? // "") else error("not object") end' "$tf" 2>/dev/null) || return 0
  else
    tt=$(jq -r '.tracker.type? // "github"' "$p" 2>/dev/null) || return 0
    fg=$(jq -r '.tracker.forge? // ""' "$p" 2>/dev/null) || return 0
  fi
  case $tt in
    ''|github) return 0 ;;
    local|gitlab|azure-devops|linear) ;;
    *) return 0 ;;
  esac
  [ "$fg" != none ] || return 1
  # A non-GitHub tracker can still use GitHub for code.
  if [ "$has_pk" = 1 ]; then
    rem=$(jq -r '.remote? // "origin"' "$p" 2>/dev/null) || rem=origin
  else
    rem=origin
  fi
  [ -n "$rem" ] || rem=origin
  [ -n "$main" ] || main=${p%/.conveyor/project.json}
  [ -n "$main" ] && [ -d "$main" ] || return 0
  type -P git >/dev/null && type -P python3 >/dev/null || return 0
  url=$(git -C "$main" remote get-url -- "$rem" 2>/dev/null) || {
    url=$(git -C "$main" remote 2>/dev/null) || return 0
    [ -n "$url" ]
    return
  }
  [ -n "$url" ] || return 0
  root=$(cd "$REQ_HERE/.." 2>/dev/null && pwd -P) || return 0
  prov=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from pylib.forge.slug import parse_remote; s = parse_remote(sys.argv[2]); print(s.provider if s is not None else "none")' "$root" "$url" 2>/dev/null) || return 0
  [ "$prov" = github ]
}
# True when setup should check `gh auth status` and run `gh auth login`: req_need_gh holds, and if the active GitHub
# tracker block (or CONVEYOR_TRACKER_FILE before the pack has one) sets authRef, that profile uses method "cli".
# Returns 1 for token, env, or missing/invalid authRef so setup checks the profile instead of starting gh auth login.
# Must stay bash 3.2-safe.
req_need_gh_login() {
  local main p tf tt has_ref=0 ref='' root has_pk=0 m
  req_need_gh || return 1
  main=${MAIN:-${CONVEYOR_MAIN:-}}
  p=${PACK:-}
  [ -n "$p" ] || [ -z "$main" ] || p=$main/.conveyor/project.json
  if [ -z "$p" ]; then
    main=$PWD
    p=$main/.conveyor/project.json
  fi
  tf=${CONVEYOR_TRACKER_FILE:-}
  [ -n "$p" ] && [ -r "$p" ] && has_pk=1
  type -P jq >/dev/null || return 0
  if [ "$has_pk" = 1 ]; then
    jq -e 'type == "object"' "$p" >/dev/null 2>&1 || return 0
  fi
  if [ "$has_pk" = 1 ] && jq -e 'has("tracker")' "$p" >/dev/null 2>&1; then
    tt=$(jq -r '.tracker.type? // "github"' "$p" 2>/dev/null) || return 0
    if jq -e '(.tracker | objects | has("authRef")) and .tracker.authRef != null' "$p" >/dev/null 2>&1; then
      has_ref=1
      ref=$(jq -r '(.tracker.authRef // "") | tostring' "$p" 2>/dev/null) || ref=''
    fi
  elif [ -n "$tf" ] && [ -r "$tf" ] && [ ! -d "$tf" ]; then
    tt=$(jq -r 'if type == "object" then (.type? // "github") else error("not object") end' "$tf" 2>/dev/null) || return 0
    if jq -e 'has("authRef") and .authRef != null' "$tf" >/dev/null 2>&1; then
      has_ref=1
      ref=$(jq -r '(.authRef // "") | tostring' "$tf" 2>/dev/null) || ref=''
    fi
  else
    return 0
  fi
  case $tt in ''|github) ;; *) return 0 ;; esac
  [ "$has_ref" = 1 ] || return 0
  [ -n "$ref" ] || return 1
  type -P python3 >/dev/null || return 1
  root=$(cd "$REQ_HERE/.." 2>/dev/null && pwd -P) || return 1
  m=$(python3 -I -c 'import sys
sys.path.insert(0, sys.argv[1])
from pylib.tracker.auth import AuthError, get_ref
try:
    e = get_ref(sys.argv[2])
    print(e.get("method", "") if e.get("type") == "github" else "")
except (AuthError, OSError, ValueError):
    print("")' "$root" "$ref" 2>/dev/null) || m=''
  [ "$m" = cli ]
}
# The requirements, in the order they are installed. AI CLIs are optional globally; gh, tmux and node are conditional;
# the GNU tools are macOS's only.
req_names() {
  if req_need_gh; then echo bash jq git flock python3 gh openssl
  else echo bash jq git flock python3 openssl; fi
  ! req_need_tmux || echo tmux
  ! req_need_node || echo node
  [ "$(uname -s)" != Darwin ] || echo coreutils findutils gnu-sed grep
}
# What a requirement is, as its lines name it.
req_desc() {
  case $1 in
    bash) echo "bash $(req_min bash) or newer" ;; jq) echo "jq $(req_min jq) or newer" ;; python3) echo "Python 3 with venv" ;;
    gh) echo "gh, the GitHub CLI" ;; openssl) echo "openssl, with -addext" ;;
    tmux) echo "tmux $(req_min tmux) or newer, for standalone terminals" ;;
    node) echo "Node.js (node), for the Codex or Antigravity guard hooks" ;;
    coreutils|findutils|gnu-sed|grep) echo "Homebrew's $1" ;; *) echo "$1" ;;
  esac
}
req_min() { case $1 in bash) echo 5.1 ;; jq) echo 1.8 ;; claude) echo 2.1.337 ;; tmux) echo 3.2 ;; esac; }
# 0 when the dotted version <a> is <b> or newer.
req_vge() { # <a> <b>
  local IFS=. a b i=0
  read -ra a <<<"$1"; read -ra b <<<"$2"
  while [ $i -lt ${#b[@]} ]; do
    [ "${a[$i]:-0}" -gt "${b[$i]}" ] && return 0
    [ "${a[$i]:-0}" -lt "${b[$i]}" ] && return 1
    i=$((i + 1))
  done
}
# A requirement's state: REQ_AT (the file found, or none), REQ_VER (its version, when it says one) and REQ_WHY (empty
# when it is there at its minimum; else why not).
req_state() { # <name>
  local m p
  REQ_AT=''; REQ_VER=''; REQ_WHY=''
  case $1 in
    coreutils|findutils|gnu-sed|grep)
      case $1 in coreutils) p='timeout' ;; findutils) p='find' ;; *) p=${1#gnu-} ;; esac
      p=$(p_brewprefix)/opt/$1/libexec/gnubin/$p
      if [ -x "$p" ]; then REQ_AT=$p; else REQ_WHY="none at $p"; fi
      return 0 ;;
  esac
  # type -P: the file, never the engine's own function of that name (git).
  p=$(type -P "$1") || { REQ_WHY="none on PATH"; return 0; }
  REQ_AT=$p
  if [ "$1" = openssl ]; then REQ_VER=$("$p" version 2>/dev/null) || REQ_VER=''
  elif [ "$1" = tmux ]; then REQ_VER=$("$p" -V 2>/dev/null) || REQ_VER=''
  else REQ_VER=$("$p" --version 2>/dev/null) || REQ_VER=''; fi
  REQ_VER=$(printf '%s\n' "$REQ_VER" | sed -n '1s/^[^0-9]*\([0-9][0-9]*\(\.[0-9][0-9]*\)*\).*/\1/p')
  m=$(req_min "$1")
  if [ -n "$m" ] && { [ -z "$REQ_VER" ] || ! req_vge "$REQ_VER" "$m"; }; then REQ_WHY="found ${REQ_VER:-no version} at $p"
  elif [ "$1" = python3 ] && ! "$p" -c 'import venv, ensurepip' >/dev/null 2>&1; then REQ_WHY="found ${REQ_VER:-no version} at $p, with no venv"
  elif [ "$1" = openssl ]; then case $("$p" req -help 2>&1) in *-addext*) ;; *) REQ_WHY="found ${REQ_VER:-no version} at $p, whose req takes no -addext" ;; esac
  fi
}
# What req_state found, as `<program> <version>, at <file>`.
req_found() { # <name>
  echo "$(case $1 in coreutils|findutils|gnu-sed|grep) req_desc "$1" ;; *) echo "$1" ;; esac)${REQ_VER:+ $REQ_VER}, at $REQ_AT"
}
# One line for each requirement, `ok: <program> <version>, at <file>` or `missing: <what> (<why>); fix: ...`. 1 when
# one is missing.
req_report() {
  local n bad=0 fix
  fix=$(req_fixcmd)
  for n in $(req_names); do
    req_state "$n"
    if [ -z "$REQ_WHY" ]; then echo "ok: $(req_found "$n")"
    else echo "missing: $(req_desc "$n") ($REQ_WHY); fix: run $fix, which installs it"; bad=1; fi
  done
  return $bad
}
# A card's guard hooks (card-settings.json) carry "onFailure": "block", so a guard that fails to run blocks the call;
# Claude Code before 2.1.329 ignores the field and lets the call through. One missing: line when the claude found is
# unreadable or older (with --require, also when claude is absent); 1 then.
REQ_GUARDS_MIN=2.1.329
req_guards() { # [--require]
  local req=0
  [ "${1:-}" != --require ] || req=1
  req_state claude
  if [ -z "$REQ_AT" ]; then
    [ "$req" = 1 ] || return 0
    echo "missing: Claude Code $REQ_GUARDS_MIN or later for the card guards (none on PATH): card guards need $REQ_GUARDS_MIN or later, as an older one lets a tool call through when a guard fails to run; fix: install it (npm install -g @anthropic-ai/claude-code)"
    return 1
  fi
  [ -n "$REQ_VER" ] && req_vge "$REQ_VER" "$REQ_GUARDS_MIN" && return 0
  echo "missing: Claude Code $REQ_GUARDS_MIN or later for the card guards (found ${REQ_VER:-no version} at $REQ_AT): card guards need $REQ_GUARDS_MIN or later, as an older one lets a tool call through when a guard fails to run; fix: run $REQ_AT update"
  return 1
}
# The optional /pulse plugin pane needs Claude Code 2.1.337 or newer. Warns only when claude is present, readable, and older.
req_pulse() {
  req_state claude
  [ -n "$REQ_AT" ] && [ -n "$REQ_VER" ] && ! req_vge "$REQ_VER" "$(req_min claude)" || return 0
  echo "warning: the optional /pulse plugin pane needs Claude Code $(req_min claude) or newer (found $REQ_VER at $REQ_AT); fix: run $REQ_AT update"
  return 1
}

# The system's package for a requirement: Homebrew's formula, or apt-get's or dnf's packages.
req_pkg() { # brew|apt-get|dnf <name>
  case $2 in
    flock) [ "$1" = brew ] && echo flock || echo util-linux ;;
    python3) case $1 in brew) echo python ;; apt-get) echo python3 python3-venv ;; *) echo python3 ;; esac ;;
    openssl) [ "$1" = brew ] && echo openssl@3 || echo openssl ;;
    node) [ "$1" = brew ] && echo node || echo nodejs ;;
    *) echo "$2" ;;
  esac
}
# The installer: brew on macOS, else apt-get or dnf; empty when there is none.
req_pm() {
  if [ "$(uname -s)" = Darwin ]; then type -P brew || { [ ! -x "$(p_brewprefix)/bin/brew" ] || echo "$(p_brewprefix)/bin/brew"; }
  else type -P apt-get || type -P dnf; fi
}
# Runs <command> as root on Linux: as it is for root, else through sudo, with the password given when sudo asks for one.
req_root() { # <command>...
  if [ "$(id -u)" = 0 ]; then "$@"
  # -k: sudo reads the password every time, so it never reaches the command's input.
  elif [ -n "${REQ_PW:-}" ]; then printf '%s\n' "$REQ_PW" | sudo -k -S -p '' "$@"
  else sudo -n "$@"; fi
}
# 0 when installing <name> needs root: a Linux system package.
req_needsroot() { # <name>
  [ "$(uname -s)" != Darwin ]
}
# Runs one install command, saying so; on failure says which requirement failed, and why, on stderr.
req_run() { # <name> <command>...
  local n=$1 rc c; shift
  c=$*; c=${c#req_root }
  echo "conveyor: installing $(req_desc "$n"): $c"
  "$@"; rc=$?
  [ $rc = 0 ] && return 0
  echo "conveyor: the install of $(req_desc "$n") failed: $c exited $rc" >&2
  return 1
}
# Installs one requirement with the machine's installer.
req_install() { # <name>
  local n=$1 pm
  pm=$(req_pm)
  [ -n "$pm" ] || { echo "conveyor: $(req_desc "$n") could not be installed: no $([ "$(uname -s)" = Darwin ] && echo "Homebrew (brew)" || echo "apt-get or dnf") on this machine" >&2; return 1; }
  req_syspkg "$n"
}
# Installs the system package of <name>.
REQ_UPDATED=''
req_syspkg() { # <name>
  local pm pkgs
  pm=$(req_pm)
  pkgs=$(req_pkg "${pm##*/}" "$1")
  case ${pm##*/} in
    brew) req_run "$1" "$pm" install $pkgs ;;
    apt-get)
      [ -n "$REQ_UPDATED" ] || { req_run "$1" req_root env DEBIAN_FRONTEND=noninteractive "$pm" update -q || return 1; REQ_UPDATED=1; }
      req_run "$1" req_root env DEBIAN_FRONTEND=noninteractive "$pm" install -y -q $pkgs ;;
    *) req_run "$1" req_root "$pm" install -y $pkgs ;;
  esac
}

req_main() {
  local n todo='' root='' f
  REQ_PW=''
  case ${1-} in
    check) [ $# = 1 ] || set -- x ;;
    run) [ $# -ge 2 ] || set -- x ;;
    install) [ $# = 1 ] || { [ $# = 3 ] && [ "$2" = --password-file ] && [ -n "$3" ]; } || set -- x ;;
    *) set -- x ;;
  esac
  [ "$1" != x ] || { echo "usage: requires.sh check | install [--password-file <file>] | run <command> [args]" >&2; return 2; }
  [ "$1" != run ] || { shift; p_path; exec "$@"; }
  # The password is read and its file deleted first, whatever happens next.
  if [ $# = 3 ]; then f=$3; IFS= read -r REQ_PW < "$f"; rm -f "$f"; fi
  p_path
  [ "$1" = install ] || { req_report; return; }
  for n in $(req_names); do
    req_state "$n"
    [ -n "$REQ_WHY" ] || continue
    echo "conveyor: missing: $(req_desc "$n") ($REQ_WHY)"
    todo="$todo $n"; ! req_needsroot "$n" || root=1
  done
  [ -n "$todo" ] || { echo "conveyor: every requirement is installed"; return 0; }
  # sudo that asks for a password, and none given: setup asks the user for it (exit 3) before anything is installed.
  if [ -n "$root" ] && [ "$(id -u)" != 0 ]; then
    type -P sudo >/dev/null || { echo "conveyor: installing$todo needs root, and this machine has no sudo" >&2; return 1; }
    if [ -n "$REQ_PW" ]; then
      printf '%s\n' "$REQ_PW" | sudo -k -S -p '' true >/dev/null 2>&1 \
        || { echo "conveyor: sudo refused the password given; installing$todo needs this user's sudo password" >&2; return 3; }
    elif ! sudo -n true >/dev/null 2>&1; then
      echo "conveyor: installing$todo needs this user's sudo password" >&2; return 3
    fi
  fi
  for n in $todo; do
    req_state "$n"; req_install "$n" || return 1
    # PATH again: a folder the install made (Homebrew's keg-only openssl@3) goes first, as the engine puts it.
    p_path; hash -r; req_state "$n"
    [ -z "$REQ_WHY" ] || { echo "conveyor: $(req_desc "$n") is still missing after its install: $REQ_WHY" >&2; return 1; }
    echo "conveyor: installed $(req_found "$n")"
  done
}
[ "${BASH_SOURCE[0]}" != "$0" ] || { req_main "$@"; exit $?; }
