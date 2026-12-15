#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PreToolUse hook on Edit|Write|MultiEdit of a card session: refuses a write to a <card>.decided file, the owner's
# answer to a card's decision (decideanswer(), conveyor/lib/decision.sh), which only `conveyor.sh decide` writes. Bug
# it stops: a build session wrote a won't-fix option's number into another waiting card's answer file, and that card
# closed its issue on an answer no one gave. It refuses a <card>.answered mark too, which decide writes beside it: health
# and the snapshot leave a card with that mark out of the questions to the owner (answeredmarks(), conveyor/lib/paths.sh).
# The name is matched with no regard to case (a macOS disk), on the path as
# given: a link to such a file, or a shell write, needs the shell, which this hook does not read. A call that is not one
# JSON object with a file_path string is refused.
set -uo pipefail

INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
P=$(jq -er '.tool_input.file_path | strings' <<<"$INPUT" 2>/dev/null) || {
  echo "BLOCKED: ${BASH_SOURCE[0]##*/} read no tool_input.file_path string in this call, so it cannot tell whether the call writes a card's answer file." >&2
  exit 2
}
shopt -s nocasematch
[[ $P != *.decided && $P != *.answered ]] && exit 0
printf '%s\n' "BLOCKED: $P is a card's answer to its decision (<card>.decided), or its answered mark (<card>.answered). Only the owner's answer, through conveyor.sh decide, writes it." \
  "Do not answer a card's decision: go on with your own card." >&2
exit 2
