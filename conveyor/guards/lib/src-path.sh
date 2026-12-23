#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Tracked-folder and worktree source-path helpers for bash-guardrails.sh.
# Sourced, never run; relies on guard_git and p_realpath from the caller.
# roots: the checkout's own tracked top-level folders, so no host project's folder names are written here. Read at
# most once a hook call, and only when a check needs them, into this shell: ROOTS_DIRS keeps them one a line and
# ROOTS_TOP the checkout top. Outside a git checkout both stay empty.
ROOTS_READ=0 ROOTS_DIRS="" ROOTS_TOP="" WTS_READ=0 ROOTS_WTS=()
roots() {
  [ "$ROOTS_READ" = 1 ] && return 0
  ROOTS_READ=1
  ROOTS_TOP=$(guard_git rev-parse --show-toplevel) || { ROOTS_TOP=""; return 0; }
  ROOTS_DIRS=$(guard_git -C "$ROOTS_TOP" -c core.quotePath=false ls-files | awk -F/ 'NF>1{print $1}' | sort -u)
}
worktrees() { # populate ROOTS_WTS with the real path of each non-bare worktree of this repository
  [ "$WTS_READ" = 1 ] && return 0
  WTS_READ=1
  roots; [ -n "$ROOTS_TOP" ] || return 0
  local line wt="" bare=0
  while IFS= read -r line; do
    case "$line" in
      'worktree '*)
        [ -z "$wt" ] || [ "$bare" = 1 ] || ROOTS_WTS+=("$(p_realpath "$wt")")
        wt=${line#'worktree '} bare=0 ;;
      bare) bare=1 ;;
    esac
  done < <(guard_git -C "$ROOTS_TOP" worktree list --porcelain)
  [ -z "$wt" ] || [ "$bare" = 1 ] || ROOTS_WTS+=("$(p_realpath "$wt")")
}
is_root() { roots; [ -n "$1" ] && [[ $'\n'$ROOTS_DIRS$'\n' == *$'\n'"$1"$'\n'* ]]; } # $1 = a first path part
# A write through a symlink changes its target, and an mv or cp onto the link replaces the link itself: the path is
# code when either the target or the link is.
src_path() { src_form "$1" p_realpath || src_form "$1" link_path; } # $1 = a path word, quotes allowed
# link_path: the path with its folder resolved and its last part kept, so a symlink there stays the link.
link_path() {
  local p=${1%/} b d
  b=${p##*/}
  case "$b" in '' | . | ..) p_realpath "$1"; return ;; esac
  d=${p%/*}; [ "$b" = "$p" ] && d=.
  d=$(p_realpath "${d:-/}")
  printf '%s/%s\n' "${d%/}" "$b"
}
src_form() { # $1 = a path word, quotes allowed; $2 = how to resolve it (p_realpath or link_path)
  local P=${1//[\'\"]/} V R D WT BASE REL=0
  case "$P" in \~/*) P=$HOME/${P#\~/} ;; esac
  case "$P" in /*|\$*) ;; *) REL=1 ;; esac
  if [ "$REL" = 1 ]; then
    BASE=${ENV_DIR:-${CD_CUR-}}
    case "${ENV_DIR-}" in ''|/*|\~/*|\$*) ;; *) [ -n "${CD_CUR-}" ] && BASE=$CD_CUR/$ENV_DIR ;; esac
    case "$BASE" in \~/*) BASE=$HOME/${BASE#\~/} ;; esac
    if [[ $BASE =~ ^@(0|[1-9][0-9]*)(/.*)?$ ]]; then
      local offset=${BASH_REMATCH[1]} suffix=${BASH_REMATCH[2]}
      if [[ -v CD_DIRS[offset+1] ]]; then
        ENV_DIR=${CD_DIRS[offset]}$suffix CD_CUR='' src_form "$@" ||
          ENV_DIR=${CD_DIRS[offset+1]}$suffix CD_CUR='' src_form "$@"
        return
      fi
    fi
    [ -n "$BASE" ] && P=$BASE/$P
  fi
  case "$P" in /*) P=$("$2" "$P") ;; *) [[ /$P/ == */../* ]] && P=$("$2" "$P") ;; esac
  if [[ $P =~ ^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?/ ]]; then
    V="(^|[^A-Za-z0-9_])${BASH_REMATCH[1]}="
    [ "$(grep -oE "$V" <<<"$CMD" | wc -l)" -eq 1 ] && grep -qE "$V\"?\\\$\(mktemp[[:space:])]" <<<"$CMD" && return 1
  fi
  # A markdown file is prose (G3): the Edit-time hooks that a shell write skips matter for code, not for a plan or a doc.
  case "$P" in *.md) return 1 ;; esac
  # Keep explicit /tmp scratch writes allowed even when the checkout itself lives under /tmp; skip for relative paths
  # so relative writes inside a /tmp test repo are still judged against that repo.
  if [ "$REL" = 0 ]; then
    case "$P" in /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*) return 1 ;; esac
  fi
  case "$P" in "$HOME"/.claude/*|*/.claude/briefs/*|.claude/briefs/*|*/.claude/routing-log|.claude/routing-log|*/.claude/approvals/*|.claude/approvals/*) return 1 ;; esac
  # Code is a path under a tracked top-level folder of a worktree of this repository that git does not ignore.
  roots; [ -n "$ROOTS_TOP" ] || return 1
  case "$P" in \$*/*) R=${P#*/} ;; /*) R=$P ;; *) R=$("$2" "$P") ;; esac
  # A folder given with its trailing slash (find's roots) is code when the folder is a root, as before.
  case "$1" in */|*/[\'\"]) R=${R%/}/ ;; esac
  # Pick the deepest matching worktree of this repository so nested worktrees are never judged via an enclosing one.
  WT=$ROOTS_TOP
  case "$R" in
    /*) WT=""; worktrees
        for D in "${ROOTS_WTS[@]}"; do
          case "$R" in "$D"/*) [ "${#D}" -gt "${#WT}" ] && WT=$D ;; esac
        done
        [ -n "$WT" ] || return 1
        R=${R#"$WT"/} ;;
  esac
  is_root "${R%%/*}" && [ "$R" != "${R%%/*}" ] && ! guard_git -C "$WT" check-ignore -q -- "$R"
}
