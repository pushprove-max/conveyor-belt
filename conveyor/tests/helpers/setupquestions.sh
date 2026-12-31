# SPDX-License-Identifier: Apache-2.0
# Case helpers of the setup questions (setupquestions.test.sh, setupdetect.test.sh).

# Build failing claude/codex stubs so every setup --questions --json run proves zero model or route calls.
sq_nocli() { # <bin-dir> <log-file>
  mkdir -p "$1"; : > "$2"
  # stub: records and fails any non-version claude call so tests prove setup makes no model calls.
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "2.1.337 (Claude Code)"; exit 0; }\necho "claude $*" >> "%s"\nexit 1\n' "$2" > "$1/claude"
  # stub: records and fails any codex call so tests prove setup makes no model calls.
  printf '#!/bin/sh\necho "codex $*" >> "%s"\nexit 1\n' "$2" > "$1/codex"
  chmod +x "$1/claude" "$1/codex" || fail "could not chmod nocli stubs"
}

# Run setup in $S with optional env vars, saving stdout in OUT, stderr in ERR, and exit code in RC.
sq_run() {
  local o=$T/$CASE/sq.out e=$T/$CASE/sq.err
  RC=0
  (cd "$S" && "$@") >"$o" 2>"$e" || RC=$?
  OUT=$(cat "$o"); ERR=$(cat "$e")
}
