#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PreToolUse hook on Edit|Write|MultiEdit of a card session: refuses a write to a <card>.decided file, the owner's
# answer to a card's decision (decideanswer(), conveyor/lib/decision.sh), which only `conveyor.sh decide` writes. Bug
# it stops: a build session wrote a won't-fix option's number into another waiting card's answer file, and that card
# closed its issue on an answer no one gave. It refuses a <card>.answered mark too, which decide writes beside it: health
# and the snapshot leave a card with that mark out of the questions to the owner (answeredmarks(), conveyor/lib/paths.sh).
# The name is matched with no regard to case (a macOS disk), on the path as
# given: a link to such a file, or a shell write, needs the shell, which this hook does not read. Every path of the call
# (tool_input.file_path and any per-edit edits[].file_path) is read via hook_edit_paths (lib/edit-payload.sh); a call it
# does not read is refused.
set -uo pipefail

INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
. "${BASH_SOURCE[0]%/*}/lib/edit-payload.sh" 2>/dev/null
hook_payload_loaded 2>/dev/null || {
  echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/guards/lib/edit-payload.sh, so it cannot screen this write. Restore it (git checkout conveyor/guards/lib/edit-payload.sh) and retry." >&2
  exit 2
}
P64=$(hook_edit_paths "$INPUT") || {
  echo "BLOCKED: ${BASH_SOURCE[0]##*/} read no JSON object with a tool_input.file_path string (and an edits[] of objects, each with no file_path or a non-empty string one) in this call, so it cannot tell whether the call writes a card's answer file." >&2
  exit 2
}
shopt -s nocasematch
while IFS= read -r p64; do
  [ -n "$p64" ] || continue
  # The `x` keeps a path's own trailing newlines, which $() would strip.
  P=$(printf '%s' "$p64" | base64 -d 2>/dev/null && printf x) || {
    echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not decode a path of this call." >&2
    exit 2
  }
  P=${P%x}
  [[ $P != *.decided && $P != *.answered ]] && continue
  printf '%s\n' "BLOCKED: $P is a card's answer to its decision (<card>.decided), or its answered mark (<card>.answered). Only the owner's answer, through conveyor.sh decide, writes it." \
    "Do not answer a card's decision: go on with your own card." >&2
  exit 2
done <<<"$P64"
exit 0
