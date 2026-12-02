#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The plugin's SessionStart hook for a stale plugin copy (hooks/hooks.json). Claude Code's plugin cache keeps one
# folder for each installed version, side by side (<cache>/<marketplace>/conveyor-belt/<version>/), and a session keeps
# the copy it loaded until /reload-plugins. When a folder beside the loaded one holds a newer version, the hook prints
# one line, to the session's context and to the user: run /reload-plugins, then /clear. Otherwise it prints nothing.
# It runs from the loaded copy, not through shim.sh, as it is about that copy and not the engine install.
# The loaded version is .version of $CLAUDE_PLUGIN_ROOT/.claude-plugin/plugin.json; it counts only when the folder's
# name is that version, so a plugin run from a checkout (whose folder is not a version folder) prints nothing. A
# folder beside it counts only when its name is its own .version too. Versions are dotted numbers, compared by sort -V.
# It never fails: a file it cannot read, or a version that is not dotted numbers, gives no line; its exit is 0 and it
# writes nothing to stderr.
exec 2>/dev/null
root=${CLAUDE_PLUGIN_ROOT:-}
[ -n "$root" ] || exit 0
root=${root%/}
dotted='^[0-9]+(\.[0-9]+)*$'
# ver <folder>: the .version of its plugin.json, when it is dotted numbers and the folder's name; else nothing.
ver() {
  local v
  v=$(jq -r '.version // empty' "$1/.claude-plugin/plugin.json") || return 1
  [[ $v =~ $dotted ]] && [ "$v" = "${1##*/}" ] && printf '%s\n' "$v"
}
loaded=$(ver "$root") || exit 0
[ -n "$loaded" ] || exit 0
newest=$loaded
for d in "${root%/*}"/*/; do
  d=${d%/}
  [ "$d" != "$root" ] || continue
  v=$(ver "$d") || continue
  [ -n "$v" ] || continue
  newest=$(printf '%s\n%s\n' "$newest" "$v" | sort -V | tail -n 1)
done
[ "$newest" != "$loaded" ] || exit 0
jq -cn --arg m "Conveyor $newest is installed, but this session runs $loaded: run /reload-plugins, then /clear, to load /units and the pane of $newest." \
  '{systemMessage: $m, hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $m}}'
exit 0
