#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Standalone POSIX bootstrap installer for Conveyor.
# Downloads the canonical repository into a private mktemp -d directory (cleaned up on exit/signal), bootstraps git
# and bash (noting macOS flock and GNU tool dependencies), runs Bash-3.2-safe conveyor/lib/requires.sh install, peels
# annotated tags identically to conveyor/lib/install.sh releaseof(), invokes conveyor/conveyor.sh install <sha> from the
# temporary canonical checkout so installed() passes without writing directly into $VERSIONS/<sha>, and installs the
# thin conveyor launcher into ~/.local/bin/conveyor.
# Usage: install.sh [--repo <url>] [--ref <tag|branch|sha>] [--no-launcher]
set -eu

_ins_tmp=''
_ins_tty_echo=''

_ins_cleanup() {
  _ins_rc=$?
  if [ -n "$_ins_tty_echo" ]; then
    stty echo < /dev/tty 2>/dev/null || :
    _ins_tty_echo=''
  fi
  if [ -n "$_ins_tmp" ] && [ -d "$_ins_tmp" ]; then
    rm -rf "$_ins_tmp"
  fi
  exit "$_ins_rc"
}

_ins_die() {
  printf 'conveyor-install: %s\n' "$*" >&2
  exit 1
}

_ins_usage() {
  printf 'usage: install.sh [--repo <url>] [--ref <tag|branch|sha>] [--no-launcher]\n' >&2
  exit 2
}

_ins_is_sha40() {
  case $1 in
    *[!0-9a-f]* | '') return 1 ;;
    *) [ "${#1}" -eq 40 ] ;;
  esac
}

_ins_brew_prefix() {
  for _ins_b in "$(command -v gtimeout 2>/dev/null || :)" "$(command -v brew 2>/dev/null || :)" /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -n "$_ins_b" ] && [ -x "$_ins_b" ]; then
      dirname "$(dirname "$_ins_b")"
      return 0
    fi
  done
  printf '%s\n' /opt/homebrew
}

_ins_darwin_path() {
  if [ "$(uname -s)" != Darwin ]; then
    return 0
  fi
  _ins_pre=$(_ins_brew_prefix)
  _ins_dirs=''
  for _ins_d in coreutils findutils gnu-sed grep; do
    if [ -d "$_ins_pre/opt/$_ins_d/libexec/gnubin" ]; then
      _ins_dirs="${_ins_dirs}:$_ins_pre/opt/$_ins_d/libexec/gnubin"
    fi
  done
  if [ -d "$_ins_pre/opt/openssl@3/bin" ]; then
    _ins_dirs="${_ins_dirs}:$_ins_pre/opt/openssl@3/bin"
  fi
  _ins_dirs="${_ins_dirs#:}${_ins_dirs:+:}$_ins_pre/bin"
  case :${PATH:-}: in
    *:"$_ins_dirs":*) ;;
    *) PATH="$_ins_dirs${PATH:+:$PATH}"; export PATH ;;
  esac
}

_ins_bash_ok() {
  _ins_bin=$1
  _ins_want=$2
  _ins_ver=$("$_ins_bin" -c 'printf "%s.%s\n" "${BASH_VERSINFO[0]}" "${BASH_VERSINFO[1]}"' < /dev/null 2>/dev/null) || return 1
  _ins_bmaj=${_ins_ver%%.*}
  _ins_bmin=${_ins_ver#*.}
  _ins_wmaj=${_ins_want%%.*}
  _ins_wmin=${_ins_want#*.}
  case $_ins_bmaj:$_ins_bmin in
    *[!0-9:]* | :* | *:) return 1 ;;
  esac
  [ "$_ins_bmaj" -gt "$_ins_wmaj" ] || { [ "$_ins_bmaj" -eq "$_ins_wmaj" ] && [ "$_ins_bmin" -ge "$_ins_wmin" ]; }
}

_ins_sys_install() {
  _ins_pkg=$1
  if [ "$(uname -s)" = Darwin ]; then
    _ins_brew=$(command -v brew 2>/dev/null || :)
    if [ -z "$_ins_brew" ]; then
      _ins_pre=$(_ins_brew_prefix)
      if [ -x "$_ins_pre/bin/brew" ]; then
        _ins_brew="$_ins_pre/bin/brew"
      fi
    fi
    [ -n "$_ins_brew" ] || return 1
    "$_ins_brew" install "$_ins_pkg" < /dev/null
    return $?
  fi
  if command -v apt-get >/dev/null 2>&1; then
    if [ "$(id -u)" -eq 0 ]; then
      DEBIAN_FRONTEND=noninteractive apt-get update -q < /dev/null \
        && DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$_ins_pkg" < /dev/null
    elif command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1 < /dev/null; then
      sudo -n env DEBIAN_FRONTEND=noninteractive apt-get update -q < /dev/null \
        && sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$_ins_pkg" < /dev/null
    else
      return 1
    fi
    return $?
  fi
  if command -v dnf >/dev/null 2>&1; then
    if [ "$(id -u)" -eq 0 ]; then
      dnf install -y "$_ins_pkg" < /dev/null
    elif command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1 < /dev/null; then
      sudo -n dnf install -y "$_ins_pkg" < /dev/null
    else
      return 1
    fi
    return $?
  fi
  return 1
}

_ins_bootstrap_tools() {
  if [ "$(uname -s)" = Darwin ]; then
    _ins_miss=''
    command -v flock >/dev/null 2>&1 || _ins_miss="${_ins_miss} flock"
    _ins_pre=$(_ins_brew_prefix)
    for _ins_pair in coreutils:timeout findutils:find gnu-sed:sed grep:grep; do
      _ins_p=${_ins_pair%%:*}
      _ins_t=${_ins_pair#*:}
      [ -x "$_ins_pre/opt/$_ins_p/libexec/gnubin/$_ins_t" ] || _ins_miss="${_ins_miss} $_ins_p"
    done
    if [ -n "$_ins_miss" ]; then
      printf 'conveyor-install: macOS needs flock and GNU tools (%s); requires.sh will install them with Homebrew\n' "${_ins_miss# }"
    fi
  fi
  if ! command -v git >/dev/null 2>&1; then
    printf 'conveyor-install: git is missing; attempting bootstrap install\n'
    if ! _ins_sys_install git; then
      if [ "$(uname -s)" = Darwin ]; then
        _ins_die "git is missing; install Command Line Tools (xcode-select --install) or Homebrew (brew install git), then re-run install.sh"
      else
        _ins_die "git is missing; install it (sudo apt-get install -y git or sudo dnf install -y git), then re-run install.sh"
      fi
    fi
    command -v git >/dev/null 2>&1 || _ins_die "git is still missing after bootstrap install"
  fi
  if ! command -v bash >/dev/null 2>&1; then
    printf 'conveyor-install: bash is missing; attempting bootstrap install\n'
    if ! _ins_sys_install bash; then
      if [ "$(uname -s)" = Darwin ]; then
        _ins_die "bash is missing; install it with Homebrew (brew install bash), then re-run install.sh"
      else
        _ins_die "bash is missing; install it (sudo apt-get install -y bash or sudo dnf install -y bash), then re-run install.sh"
      fi
    fi
    command -v bash >/dev/null 2>&1 || _ins_die "bash is still missing after bootstrap install"
  fi
  _ins_req_bash=$(command -v bash)
  if ! _ins_bash_ok "$_ins_req_bash" 3.2; then
    _ins_die "found bash older than 3.2 at $_ins_req_bash; install bash 5.1 or newer, then re-run install.sh"
  fi
  if ! _ins_bash_ok "$_ins_req_bash" 5.1; then
    if [ "$(uname -s)" = Darwin ]; then
      printf 'conveyor-install: using Bash 3.2+ at %s to run requires.sh and install bash 5.1+, flock, and GNU tools\n' "$_ins_req_bash"
    else
      printf 'conveyor-install: using bash at %s to run requires.sh and install bash 5.1+\n' "$_ins_req_bash"
    fi
  fi
}

# Peels an annotated tag identically to conveyor/lib/install.sh releaseof().
_ins_peel_tag() {
  _ins_repo=$1
  _ins_tag=$2
  git ls-remote -- "$_ins_repo" "refs/tags/$_ins_tag" "refs/tags/$_ins_tag^{}" < /dev/null 2>/dev/null \
    | awk -v t="refs/tags/$_ins_tag" '$2 == t && !h {h = $1} $2 == t "^{}" {p = $1} END {print (p != "" ? p : h)}'
}

_ins_resolve_ref() {
  _ins_repo=$1
  _ins_ref=$2
  if [ -n "$_ins_ref" ]; then
    if _ins_is_sha40 "$_ins_ref"; then
      printf '%s\n' "$_ins_ref"
      return 0
    fi
    _ins_sha=$(_ins_peel_tag "$_ins_repo" "$_ins_ref") || _ins_sha=''
    if _ins_is_sha40 "$_ins_sha"; then
      printf '%s\n' "$_ins_sha"
      return 0
    fi
    _ins_sha=$(git ls-remote -- "$_ins_repo" "refs/heads/$_ins_ref" < /dev/null 2>/dev/null \
      | awk -v h="refs/heads/$_ins_ref" '$2 == h {print $1; exit}') || _ins_sha=''
    if _ins_is_sha40 "$_ins_sha"; then
      printf '%s\n' "$_ins_sha"
      return 0
    fi
    _ins_die "cannot resolve ref '$_ins_ref' in $_ins_repo"
  fi
  _ins_tag=''
  if command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    _ins_tag=$(gh release list -R "$_ins_repo" --limit 100 --json tagName,isDraft,isPrerelease < /dev/null 2>/dev/null \
      | jq -r '[.[] | select((.isDraft or .isPrerelease) | not) | .tagName | strings | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))]
          | max_by(ltrimstr("v") | split(".") | map(tonumber)) // empty' 2>/dev/null) || _ins_tag=''
  fi
  if [ -z "$_ins_tag" ]; then
    _ins_tag=$(git ls-remote --tags -- "$_ins_repo" 'refs/tags/v*' < /dev/null 2>/dev/null \
      | awk '$2 ~ /^refs\/tags\/v[0-9]+\.[0-9]+\.[0-9]+$/ {
          t = substr($2, 11); v = substr(t, 2); split(v, a, ".")
          k = sprintf("%010d.%010d.%010d", a[1], a[2], a[3])
          if (best == "" || k > best) { best = k; tag = t }
        } END { if (tag != "") print tag }') || _ins_tag=''
  fi
  [ -n "$_ins_tag" ] || _ins_die "no vX.Y.Z release tag found in $_ins_repo; pass --ref <tag|branch|sha>"
  _ins_sha=$(_ins_peel_tag "$_ins_repo" "$_ins_tag") || _ins_sha=''
  _ins_is_sha40 "$_ins_sha" || _ins_die "cannot peel release tag '$_ins_tag' in $_ins_repo"
  printf '%s\n' "$_ins_sha"
}

_ins_run_requires() {
  _ins_req_bash=$1
  _ins_req_script=$2
  _ins_rc=0
  "$_ins_req_bash" "$_ins_req_script" install < /dev/null || _ins_rc=$?
  if [ "$_ins_rc" -eq 0 ]; then
    return 0
  fi
  if [ "$_ins_rc" -eq 3 ] && [ -r /dev/tty ] && [ -w /dev/tty ]; then
    _ins_pwfile=$(mktemp "$_ins_tmp/pw.XXXXXX") || _ins_die "cannot create password temp file"
    chmod 600 "$_ins_pwfile" || _ins_die "cannot secure password temp file"
    printf 'sudo password for Conveyor requirements: ' > /dev/tty
    _ins_tty_echo=1
    stty -echo < /dev/tty 2>/dev/null || _ins_tty_echo=''
    IFS= read -r _ins_pw < /dev/tty || _ins_pw=''
    if [ -n "$_ins_tty_echo" ]; then
      stty echo < /dev/tty 2>/dev/null || :
      _ins_tty_echo=''
    fi
    printf '\n' > /dev/tty
    if [ -z "$_ins_pw" ]; then
      rm -f "$_ins_pwfile"
      _ins_die "empty sudo password; install the missing requirements and re-run install.sh"
    fi
    printf '%s\n' "$_ins_pw" > "$_ins_pwfile"
    unset _ins_pw
    _ins_rc=0
    "$_ins_req_bash" "$_ins_req_script" install --password-file "$_ins_pwfile" < /dev/null || _ins_rc=$?
    rm -f "$_ins_pwfile"
    [ "$_ins_rc" -eq 0 ] && return 0
    if [ "$_ins_rc" -eq 3 ]; then
      _ins_die "sudo refused the password given; install the missing requirements and re-run install.sh"
    fi
    _ins_die "requires.sh install failed (exit $_ins_rc)"
  fi
  if [ "$_ins_rc" -eq 3 ]; then
    _ins_die "installing requirements needs sudo password and no terminal is available; install them and re-run install.sh"
  fi
  _ins_die "requires.sh install failed (exit $_ins_rc)"
}

_ins_install_launcher() {
  _ins_src=$1
  _ins_bindir=$HOME/.local/bin
  mkdir -p "$_ins_bindir" || _ins_die "cannot create $_ins_bindir"
  _ins_ltmp=$(mktemp "$_ins_bindir/.conveyor.XXXXXX") || _ins_die "cannot create launcher temp file in $_ins_bindir"
  if ! cp "$_ins_src" "$_ins_ltmp" || ! chmod 755 "$_ins_ltmp" || ! mv -f "$_ins_ltmp" "$_ins_bindir/conveyor"; then
    rm -f "$_ins_ltmp"
    _ins_die "cannot install launcher to $_ins_bindir/conveyor"
  fi
  printf 'conveyor-install: installed launcher at %s/conveyor\n' "$_ins_bindir"
  case :${PATH:-}: in
    *:"$_ins_bindir":*) ;;
    *)
      printf 'conveyor-install: %s is not on PATH; add it to your shell profile:\n' "$_ins_bindir"
      printf '  export PATH="$HOME/.local/bin:$PATH"\n'
      ;;
  esac
}

_ins_main() {
  _ins_repo=https://github.com/pushprove-max/conveyor-belt
  _ins_ref=''
  _ins_launcher=1
  while [ $# -gt 0 ]; do
    case $1 in
      --repo)
        [ $# -ge 2 ] && [ -n "$2" ] || _ins_usage
        _ins_repo=$2; shift 2 ;;
      --ref)
        [ $# -ge 2 ] && [ -n "$2" ] || _ins_usage
        _ins_ref=$2; shift 2 ;;
      --no-launcher)
        _ins_launcher=0; shift ;;
      -h | --help)
        _ins_usage ;;
      *)
        _ins_usage ;;
    esac
  done
  case $_ins_repo in
    https://* | http://* | ssh://* | git@* | file://* | /*) ;;
    *) _ins_die "invalid repository URL or path '$_ins_repo' (expected URL or absolute path)" ;;
  esac
  if [ -n "$_ins_ref" ]; then
    case $_ins_ref in
      -*) _ins_die "invalid ref '$_ins_ref' (must not start with '-')" ;;
    esac
  fi
  [ -n "${HOME:-}" ] || _ins_die "HOME is not set"

  trap _ins_cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  _ins_tmp=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-install.XXXXXX") || _ins_die "cannot create temp directory"
  chmod 700 "$_ins_tmp" || _ins_die "cannot restrict temp directory permissions"

  _ins_darwin_path
  _ins_bootstrap_tools
  _ins_req_bash=$(command -v bash)

  _ins_sha=$(_ins_resolve_ref "$_ins_repo" "$_ins_ref")
  printf 'conveyor-install: installing commit %s from %s\n' "$_ins_sha" "$_ins_repo"

  _ins_co="$_ins_tmp/checkout"
  git clone -q --no-checkout -- "$_ins_repo" "$_ins_co" < /dev/null \
    || _ins_die "cannot clone $_ins_repo"
  git -C "$_ins_co" -c advice.detachedHead=false checkout -q --detach "$_ins_sha" < /dev/null \
    || _ins_die "cannot check out commit $_ins_sha"
  _ins_got=$(git -C "$_ins_co" rev-parse HEAD < /dev/null 2>/dev/null) || _ins_got=''
  [ "$_ins_got" = "$_ins_sha" ] || _ins_die "checked out commit '$_ins_got' does not match expected '$_ins_sha'"

  for _ins_need in .claude-plugin/plugin.json hooks commands conveyor/conveyor.sh conveyor/lib/requires.sh bin/conveyor; do
    [ -e "$_ins_co/$_ins_need" ] || _ins_die "canonical checkout is missing $_ins_need"
  done

  _ins_run_requires "$_ins_req_bash" "$_ins_co/conveyor/lib/requires.sh"
  _ins_darwin_path
  _ins_eng_bash=$(command -v bash) || _ins_die "bash is not on PATH after requires.sh install"
  _ins_bash_ok "$_ins_eng_bash" 5.1 \
    || _ins_die "bash 5.1 or newer is required after requires.sh install (found $_ins_eng_bash)"

  _ins_cfg="$_ins_tmp/config"
  mkdir -p "$_ins_cfg" || _ins_die "cannot create temp config directory"
  (
    cd "$_ins_co" || exit 1
    XDG_CONFIG_HOME="$_ins_cfg" CONVEYOR_MAIN="$_ins_co" "$_ins_eng_bash" "$_ins_co/conveyor/conveyor.sh" install "$_ins_sha" < /dev/null
  ) || _ins_die "conveyor.sh install failed for $_ins_sha"

  if [ "$_ins_launcher" -eq 1 ]; then
    _ins_install_launcher "$_ins_co/bin/conveyor"
  fi
  printf 'conveyor-install: done (commit %s)\n' "$_ins_sha"
}

_ins_main "$@"
