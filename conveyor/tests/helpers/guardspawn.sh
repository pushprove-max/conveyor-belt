# SPDX-License-Identifier: Apache-2.0
# Case helpers of the guard fast-path cases (t_codexfastpath in codex.test.sh, t_opencodefastread in opencode.test.sh):
# a hook that refuses each call and a `bash` that counts each start of guard.sh.

# gsprep <dir>: <dir>/deny.sh, a hook that refuses each call it is given ("hooked"); <dir>/bin/bash, a bash that counts
# each run of guard.sh in <dir>/spawns (empty now), then runs the real one, for the case to put first on PATH.
gsprep() {
  mkdir -p "$1/bin" || return 1
  printf '%s\n' '#!/usr/bin/env bash' 'echo "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"hooked\"}}"' > "$1/deny.sh"
  printf '#!/bin/sh\ncase "$1" in */guard.sh) echo x >> %q;; esac\nexec %q "$@"\n' "$1/spawns" "$(command -v bash)" > "$1/bin/bash"
  chmod +x "$1/deny.sh" "$1/bin/bash" && : > "$1/spawns"
}
# gshook <dir> <matcher>: a PreToolUse entry of the card's settings that runs <dir>/deny.sh on the tools <matcher> names.
gshook() { jq -n --arg m "$2" --arg c "$1/deny.sh" '{matcher: $m, hooks: [{type: "command", command: $c}]}'; }
