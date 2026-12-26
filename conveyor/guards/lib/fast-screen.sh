#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared conservative fast-path screens for the stock PreToolUse guards. Sourced by conveyor/guard-dispatch.sh and by
# each stock guard itself so dispatcher and hook evaluate the one screen. Each helper returns 0 only when the dispatcher
# skips the guard; a non-zero return runs the guard.

# fast_git <command>: sets FAST_PLAIN to <command> with quotes and backslashes dropped; returns 0 when no git appears.
fast_git() {
  FAST_PLAIN=${1//[\'\"\\]/}
  [[ $FAST_PLAIN != *git* ]]
}

# fast_machine_service <command>: sets FAST_PLAIN to <command> with quotes, $, \ and newlines dropped when no $'...'
# escape pair can appear, and returns 0 when systemctl is absent; returns 1 when $'...' is possible (FAST_PLAIN is
# empty) or systemctl appears.
fast_machine_service() {
  FAST_PLAIN=''
  [[ $1 != *'$'* || $1 != *'\'* ]] || return 1
  FAST_PLAIN=${1//[\'\"\$\\$'\n']/}
  [[ $FAST_PLAIN != *systemctl* ]]
}

# fast_dep <tool> <command> <file_path>: returns 0 when the call is on the fast-path (Bash with no npm, yarn, bun, pip or uv
# after stripping quotes, escapes and newlines; or non-Bash whose path holds no package.json, requirements or
# pyproject). Otherwise returns 1 (Bash that may install, or a package.json basename), 2 (requirements*.txt or
# pyproject.toml basename), or 3 (non-Bash path naming a manifest word whose basename is not a manifest).
fast_dep() {
  local p
  if [ "$1" = Bash ]; then
    p=${2//[\'\"\\\$\`$'\n']/}
    [[ $p != *npm* && $p != *yarn* && $p != *bun* && $p != *pip* && $p != *uv* ]]
  else
    [[ $3 != *package.json* && $3 != *requirements* && $3 != *pyproject* ]] && return 0
    case "${3##*/}" in
      package.json) return 1 ;;
      requirements*.txt|pyproject.toml) return 2 ;;
      *) return 3 ;;
    esac
  fi
}

# fast_ruling_cite <guards dir> <file_path>: returns 0 when <file_path> is empty or is an absolute path with no .claude,
# no .. segment, and no symlink segment on the way (and edit-payload.sh is present beside the guard).
fast_ruling_cite() {
  local g=$1 f=$2 p
  [ -f "$g/lib/edit-payload.sh" ] || return 1
  [ -n "$f" ] || return 0
  [[ $f == /* && $f != *.claude* && /$f/ != */../* ]] || return 1
  p=${f%/}
  while [ -n "$p" ]; do [ ! -L "$p" ] || return 1; p=${p%/*}; done
}
