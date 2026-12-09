#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# machine-service-guard.sh reads a word as a command when that word itself has a live $( ) or backtick (live[i], cut
# from live_mask's text). Bug it catches: the masked $'2' cut `$'2'>/dev/null` into two words where the real text has
# one, so live[i] was the word before word i: the guard checked the redirect's slot in place of the $( ) word after it,
# and let the restart in that $( ) through.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
HOOK=$SRC/.claude/hooks/machine-service-guard.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CONVEYOR_HOOK_FIRE_LOG=/dev/null CLAUDE_PLUGIN_ROOT=$SRC XDG_DATA_HOME=$T/data TMPDIR=$T/tmp
mkdir -p "$T/tmp"
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the command the hook was given
CMD="echo \$'2'>/dev/null \"\$(systemctl --user restart conveyor-machine)\""
jq -cn --arg c "$CMD" '{tool_name:"Bash", tool_input:{command:$c}}' | bash "$HOOK" > /dev/null 2>&1
rc=$?
if [ "$rc" = 2 ]; then echo "ok   a restart in a live \$( ) after a \$'2'> redirect is refused"
else echo "FAIL a restart in a live \$( ) after a \$'2'> redirect is refused (expected rc=2, got rc=$rc)$(said)"; exit 1; fi
