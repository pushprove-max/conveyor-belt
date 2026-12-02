#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The plugin's SessionStart hook for a stale plugin copy, hooks/stale.sh, run as the command hooks/hooks.json registers,
# with CLAUDE_PLUGIN_ROOT at a version folder of a fixture plugin cache.
# Bugs: a session that loaded an older copy than one installed beside it hears nothing (so /units and the pane are
# missing with no reason), or the line names the wrong versions (a text compare puts 1.3.0 above 1.21.0); a session
# on the newest copy, or a plugin run from a checkout, gets the line; or an unreadable plugin.json or a version that
# is not dotted numbers makes the hook fail or print, which Claude Code shows the user at each session start.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d) || exit 1
trap 'chmod -R u+rwX "$T"; rm -rf "$T"' EXIT
fails=0
ok() { echo "ok [stale hook]: $1"; }
bad() { echo "FAIL [stale hook]: $1" >&2; fails=$((fails + 1)); }

# copy <folder> <version>: a plugin copy in <folder> whose plugin.json has this version.
copy() { mkdir -p "$1/.claude-plugin" && jq -n --arg v "$2" '{name: "conveyor-belt", version: $v}' > "$1/.claude-plugin/plugin.json" || exit 1; }
C=$T/cache/example-market/conveyor-belt
copy "$C/1.3.0" 1.3.0; copy "$C/1.20.0" 1.20.0; copy "$C/1.21.0" 1.21.0
# Not dotted numbers, and a folder whose plugin.json is not JSON and cannot be read: both are passed over.
copy "$C/1.22.0-beta" 1.22.0-beta
mkdir -p "$C/1.23.0/.claude-plugin" && echo 'not json' > "$C/1.23.0/.claude-plugin/plugin.json" \
  && chmod 000 "$C/1.23.0/.claude-plugin/plugin.json" || exit 1
# A cache whose loaded copy's plugin.json cannot be read, beside a newer one.
B=$T/broken/example-market/conveyor-belt
copy "$B/1.21.0" 1.21.0
mkdir -p "$B/1.20.0/.claude-plugin" && echo 'not json' > "$B/1.20.0/.claude-plugin/plugin.json" \
  && chmod 000 "$B/1.20.0/.claude-plugin/plugin.json" || exit 1
# A plugin run from a checkout: its folder is not a version folder, though a version folder is beside it.
K=$T/checkouts
copy "$K/conveyor-belt" 1.20.0; copy "$K/1.21.0" 1.21.0

CMD=$(jq -r '.hooks.SessionStart[].hooks[].command | select(contains("hooks/stale.sh"))' "$ROOT/hooks/hooks.json")
[ -n "$CMD" ] || bad "hooks/hooks.json registers no hooks/stale.sh hook at SessionStart"
# hook <plugin root>: the registered command, run as Claude Code runs it, with this copy loaded. The script is the one
# in this checkout, as the fixture copies hold only plugin.json.
hook() {
  local c=${CMD//\$\{CLAUDE_PLUGIN_ROOT\}/$ROOT}
  (cd "$T" && CLAUDE_PLUGIN_ROOT=$1 bash -c "$c" 2> "$T/err" <<<'{"hook_event_name":"SessionStart","source":"startup"}')
}

out=$(hook "$C/1.20.0"); rc=$?
want="Conveyor 1.21.0 is installed, but this session runs 1.20.0: run /reload-plugins, then /clear, to load /units and the pane of 1.21.0."
got=$(jq -r 'select(.systemMessage == .hookSpecificOutput.additionalContext and .hookSpecificOutput.hookEventName == "SessionStart") | .systemMessage' <<<"$out" 2>/dev/null)
if [ "$rc" = 0 ] && [ "$got" = "$want" ] && [ ! -s "$T/err" ]; then ok "a session on 1.20.0 with 1.21.0 installed is told to reload, to the user and to the context"
else bad "hook with CLAUDE_PLUGIN_ROOT=$C/1.20.0 (cache 1.3.0 1.20.0 1.21.0 1.22.0-beta, 1.23.0 unreadable): exit $rc, said [$out], stderr [$(cat "$T/err")], want [$want] as systemMessage and additionalContext"; fi

for case in "$C/1.21.0|a session on the newest copy" "$B/1.20.0|a loaded copy with an unreadable plugin.json" \
  "$K/conveyor-belt|a plugin run from a checkout" "$T/nowhere/1.0.0|a plugin root that does not exist"; do
  at=${case%%|*}; what=${case#*|}
  out=$(hook "$at"); rc=$?
  if [ "$rc" = 0 ] && [ -z "$out" ] && [ ! -s "$T/err" ]; then ok "$what gets no line"
  else bad "hook with CLAUDE_PLUGIN_ROOT=$at ($what): exit $rc, said [$out], stderr [$(cat "$T/err")], want nothing and exit 0"; fi
done

[ "$fails" -eq 0 ]
