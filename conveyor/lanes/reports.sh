# SPDX-License-Identifier: Apache-2.0
read -r REPORT_DIR < "${BASH_SOURCE[0]%/*}/reports.txt" || exit 1
OLD_REPORTS=${REPORT_DIR%/*}

# A printed launch command can still carry the old settings.
if [[ ${CONVEYOR_RESEARCH_REPORTS:-} == */"$OLD_REPORTS" ]]; then
  CONVEYOR_RESEARCH_REPORTS=${CONVEYOR_RESEARCH_REPORTS%/*}/$REPORT_DIR
fi

# The shell and the Edit guard must never grant the shared temp root.
research_folders() {
  local sid=${CLAUDE_CODE_SESSION_ID:-} root session scratch
  folders=("${CONVEYOR_RESEARCH_REPORTS:-}" "${CONVEYOR_RESEARCH_DIR:-}")
  # Direct starts skip exec's private TMPDIR. Claude creates the session directory before its hooks run.
  if [ -n "$sid" ] && [ -n "${CLAUDE_CODE_SHELL:-}" ] && [ -z "${CONVEYOR_RESEARCH_SCRATCH:-}" ]; then
    [[ $sid =~ ^[a-zA-Z0-9_-]+$ ]] || return 1
    root=${CLAUDE_CODE_TMPDIR:-/tmp}/claude-$UID
    [ -O "$root" ] && [ ! -L "$root" ] || return 1
    local matches=("$root"/*/"$sid")
    [ "${#matches[@]}" = 1 ] || return 1
    session=${matches[0]}
    [ -d "$session" ] && [ ! -L "${session%/*}" ] && [ ! -L "$session" ] || return 1
    scratch=$session/scratchpad
    [ ! -L "$scratch" ] && (umask 077 && mkdir -p "$scratch") || return 1
    export TMPDIR=$scratch
  fi
  if [ -n "${TMPDIR:-}" ] && ! [ "$TMPDIR" -ef /tmp ]; then
    folders+=("$TMPDIR")
  fi
}

check_reports() { # <worktree> [commit to follow]
  local files
  if [ -n "${2:-}" ]; then
    files=$(git -C "$1" ls-tree -r --name-only "$2" -- "$REPORT_DIR") || return 1
  else
    files=$(git -C "$1" ls-files -- "$REPORT_DIR") || return 1
  fi
  if [ -n "$files" ]; then
    echo "git tracks ${files%%$'\n'*}. Move all tracked files out of $REPORT_DIR/ on the default branch and commit the move. Run conveyor.sh lane research create --new-folder. For first setup, include the same --cli, --model and --effort values. Use the new launch command." >&2
    return 1
  fi
  [ ! -L "$1/$OLD_REPORTS" ] && [ ! -L "$1/$REPORT_DIR" ] && [ ! -L "$1/$REPORT_DIR/.gitignore" ] ||
    { echo "Cannot use $1/$REPORT_DIR or its .gitignore through a symbolic link." >&2; return 1; }
}
