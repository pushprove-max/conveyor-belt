#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PostToolUse hook: open a newly saved local HTML mockup in the Virtual Browser dock.
# Exits 0 silently with no Python start when no .html file changed.
set -uo pipefail
[ -z "${CONVEYOR_CARD:-}" ] || exit 0
[ -n "${CB_BROWSER_URL:-}" ] || [ -n "${TMUX_PANE:-}" ] || exit 0

rt=${CB_BROWSER_STATE_DIR:-${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/conveyor-browser}}
rt=${rt:-/tmp/cb-$UID}
[ -n "${CB_BROWSER_URL:-}" ] || [ -S "$rt/browserd.sock" ] || exit 0

input=$(cat 2>/dev/null) || exit 0
[ -n "$input" ] || exit 0

# Extract tool_name quickly in bash when present; fall through to Python if unreadable.
tool=''
if [[ $input =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
  tool=${BASH_REMATCH[1]}
fi

case $tool in
  Read | Grep | Glob | LS | TodoWrite | TodoRead | AskUserQuestion | WebFetch | WebSearch | \
  read | grep | glob | list | webfetch | websearch | ask_question | Task | Agent | \
  view_file | list_dir | find_by_name | grep_search)
    exit 0
    ;;
  Write | Edit | MultiEdit | NotebookEdit)
    shopt -s nocasematch
    [[ $input =~ (^|[^\\])\"(file_path|notebook_path|path)\"[[:space:]]*:[[:space:]]*\"[^\"]*\.html\" ]] || { shopt -u nocasematch; exit 0; }
    shopt -u nocasematch
    ;;
  patch | apply_patch)
    shopt -s nocasematch
    [[ $input =~ \*\*\*[[:space:]]+((Add|Update)[[:space:]]+File|Move[[:space:]]+to):[[:space:]]*[^\"\\]*\.html([[:space:]]|\\n|\\r|\") ]] || { shopt -u nocasematch; exit 0; }
    shopt -u nocasematch
    ;;
  Bash | shell | run_command)
    # Build the same session key as auto_watch.py to check the stamp before starting Python.
    if [ -n "${CB_BROWSER_URL:-}" ]; then
      key=${CB_BROWSER_URL//[^A-Za-z0-9._-]/_}
    else
      sock=${CONVEYOR_TERM_SOCKET:-${TMUX%%,*}}
      pane=${TMUX_PANE#%}
      key="pane_${pane//[^A-Za-z0-9._-]/_}_${sock//[^A-Za-z0-9._-]/_}"
    fi
    key=${key:0:180}
    aw_dir=$rt/autowatch
    stamp=$aw_dir/$key.stamp

    # Collect project/lane reports directories without spawning git.
    cwd=$PWD
    if [[ $input =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"\\]+)\" ]]; then
      cwd=${BASH_REMATCH[1]}
    fi
    rdirs=()
    add_rdir() {
      local d=$1 existing
      [ -d "$d" ] || return 0
      for existing in "${rdirs[@]+"${rdirs[@]}"}"; do
        [ "$existing" = "$d" ] && return 0
      done
      rdirs+=("$d")
    }
    if [ -n "${CONVEYOR_RESEARCH_REPORTS:-}" ]; then
      add_rdir "$CONVEYOR_RESEARCH_REPORTS"
      [ "${CONVEYOR_RESEARCH_REPORTS##*/}" = research ] && [ "${CONVEYOR_RESEARCH_REPORTS%/*}" != "$CONVEYOR_RESEARCH_REPORTS" ] &&
        add_rdir "${CONVEYOR_RESEARCH_REPORTS%/*}"
    fi
    cur=$cwd
    while :; do
      add_rdir "$cur/reports"
      [ -e "$cur/.git" ] && break
      parent=${cur%/*}
      [ -n "$parent" ] || parent=/
      [ "$parent" = "$cur" ] && break
      cur=$parent
    done
    [ -z "${CONVEYOR_MAIN:-}" ] || add_rdir "$CONVEYOR_MAIN/reports"
    [ "${#rdirs[@]}" -gt 0 ] || exit 0

    hit=''
    if [ -f "$stamp" ]; then
      hit=$(find "${rdirs[@]}" -maxdepth 4 \( -name .git -o -name node_modules \) -prune -o -type f -iname '*.html' \( -newer "$stamp" -o -cnewer "$stamp" \) -print -quit 2>/dev/null || true)
    else
      hit=$(find "${rdirs[@]}" -maxdepth 4 \( -name .git -o -name node_modules \) -prune -o -type f -iname '*.html' \( -mmin -2 -o -cmin -2 \) -print -quit 2>/dev/null || true)
      if [ -z "$hit" ] && [ -d "$rt" ]; then
        (umask 077 && mkdir -p "$aw_dir" && : > "$stamp") 2>/dev/null || true
      fi
    fi
    [ -n "$hit" ] || exit 0
    ;;
  *)
    [ -z "$tool" ] || exit 0
    shopt -s nocasematch
    [[ $input == *.html* ]] || { shopt -u nocasematch; exit 0; }
    shopt -u nocasematch
    ;;
esac

here=${BASH_SOURCE[0]%/*}
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
for py in python3 python; do
  command -v "$py" >/dev/null 2>&1 || continue
  "$py" -B "$here/auto_watch.py" <<<"$input" >/dev/null 2>&1 || true
  break
done
exit 0
