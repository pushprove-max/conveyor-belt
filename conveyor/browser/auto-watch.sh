#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PostToolUse hook: open a newly saved local HTML mockup in the Virtual Browser dock.
# Exits 0 silently with no Python start when no .html file changed.
set -uo pipefail
mode=posttool
if [ "${1:-}" = --after-pretool ]; then
  mode=pretool
  shift
elif [ "${1:-}" = --check-pending ]; then
  mode=pending
  shift
fi
[ -z "${CONVEYOR_CARD:-}" ] || exit 0
[ -n "${CB_BROWSER_URL:-}" ] || [ -n "${TMUX_PANE:-}" ] || exit 0

rt=${CB_BROWSER_STATE_DIR:-${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/conveyor-browser}}
rt=${rt:-/tmp/cb-$UID}
[ "$mode" = pending ] || [ -n "${CB_BROWSER_URL:-}" ] || [ -S "$rt/browserd.sock" ] || exit 0

input=$(cat 2>/dev/null) || exit 0
[ -n "$input" ] || exit 0

# Build the same session key as auto_watch.py.
session_key() {
  local key sock pane
  if [ -n "${CB_BROWSER_URL:-}" ]; then
    key=${CB_BROWSER_URL//[^A-Za-z0-9._-]/_}
  else
    sock=${CONVEYOR_TERM_SOCKET:-${TMUX:+${TMUX%%,*}}}
    pane=${TMUX_PANE#%}
    key="pane_${pane//[^A-Za-z0-9._-]/_}_${sock//[^A-Za-z0-9._-]/_}"
  fi
  printf '%s' "${key:0:180}"
}

if [ "$mode" = pending ]; then
  key=$(session_key)
  shopt -s nullglob
  pending_files=("$rt/autowatch/pending/$key"/*.json)
  shopt -u nullglob
  [ "${#pending_files[@]}" -gt 0 ] || exit 0
  here=${BASH_SOURCE[0]%/*}
  [ "$here" != "${BASH_SOURCE[0]}" ] || here=.
  for py in python3 python; do
    command -v "$py" >/dev/null 2>&1 || continue
    "$py" -B "$here/auto_watch.py" --check-pending <<<"$input" >/dev/null 2>&1 || true
    break
  done
  exit 0
fi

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
    file_re='(^|[^\\])"(file_path|notebook_path|path)"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*\.html"'
    [[ $input =~ $file_re ]] || { shopt -u nocasematch; exit 0; }
    shopt -u nocasematch
    ;;
  patch | apply_patch)
    if command -v jq >/dev/null 2>&1 &&
        patch_txt=$(jq -r '(.tool_input // {}) | (.patchText // .input // .patch // .command // "") | strings' <<<"$input" 2>/dev/null); then
      shopt -s nocasematch
      patch_re=$'(^|[\r\n])\\*\\*\\*[[:blank:]]+((Add|Update)[[:blank:]]+File|Move[[:blank:]]+to):[[:blank:]]*[^\r\n]*\\.html[[:blank:]]*([\r\n]|$)'
      [[ $patch_txt =~ $patch_re ]] || { shopt -u nocasematch; exit 0; }
      shopt -u nocasematch
    fi
    ;;
  Bash | shell | run_command)
    [ "$mode" != pretool ] || exit 0
    if command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
      st=''
      if [ -n "${CB_BROWSER_URL:-}" ]; then
        st=$(curl -sf --max-time 1 -H 'X-Conveyor-Browser: 1' "${CB_BROWSER_URL%/}/cb/v1/status" 2>/dev/null || true)
      elif [ -n "${TMUX_PANE:-}" ] && [ -S "$rt/browserd.sock" ]; then
        # Match cli.py:resolve_endpoint(): try tmux sessionId first (Board reserves without pane), then pane.
        tmux_sock=${CONVEYOR_TERM_SOCKET:-${TMUX:+${TMUX%%,*}}}
        sid=''
        if command -v tmux >/dev/null 2>&1; then
          if [ -n "$tmux_sock" ]; then
            sid=$(tmux -N -S "$tmux_sock" display-message -p -t "$TMUX_PANE" '#{session_name}' 2>/dev/null || true)
          else
            sid=$(tmux display-message -p -t "$TMUX_PANE" '#{session_name}' 2>/dev/null || true)
          fi
          sid=${sid%%$'\n'*}
        fi
        if [ -n "$sid" ]; then
          st=$(curl -sf --max-time 1 --unix-socket "$rt/browserd.sock" -H 'X-Conveyor-Browser: 1' \
            --get --data-urlencode "sessionId=${sid}" "http://localhost/resolve" 2>/dev/null || true)
        fi
        if [ -z "$st" ]; then
          st=$(curl -sf --max-time 1 --unix-socket "$rt/browserd.sock" -H 'X-Conveyor-Browser: 1' \
            --get --data-urlencode "pane=${TMUX_PANE}" "http://localhost/resolve" 2>/dev/null || true)
        fi
      fi
      if [ -n "$st" ] && jq -e 'type == "object" and .hasBrowser == false and ((.browserError // "") == "")' <<<"$st" >/dev/null 2>&1; then
        exit 0
      fi
    fi
    # Check the stamp before starting Python.
    key=$(session_key)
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
    [ "$mode" != pretool ] || exit 0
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
  if [ "$mode" = pretool ]; then
    snap=$("$py" -B "$here/auto_watch.py" --pretool-snapshot <<<"$input" 2>/dev/null || true)
    if [ -n "$snap" ]; then
      # Detach stdout/stderr so callers (for example Node execFile) exit immediately.
      "$py" -B "$here/auto_watch.py" --wait-snapshot <<<"$snap" >/dev/null 2>&1 &
    fi
  else
    "$py" -B "$here/auto_watch.py" <<<"$input" >/dev/null 2>&1 || true
  fi
  break
done
exit 0
