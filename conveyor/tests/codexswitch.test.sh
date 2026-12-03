#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a build whose builder seat moves off Codex (`control model`) in the wait between tries the model API
# refused (apitries() and session1() in lib/session.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh" # cxsetup()

# Bug it catches: a Codex try marked the session as Codex's (<worktree>.out.codex) until session() ended, so after
# the seat moved off Codex in the wait, the next try's 429 (a Claude or agy result event) was read as Codex's words,
# which hold no result: the refusal was not seen, the build failed at once and APIERR was not marked again. Each try's
# words are read as its own CLI's: the Claude try refused with a 429 runs again, and the third try ends the build well.
t_codexapiswitchback() {
  cxsetup; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in the codex stub
  echo 'echo x >> "$STUB/cx-tries"; echo "{\"type\":\"thread.started\",\"thread_id\":\"th-8\"}"; echo "{\"type\":\"turn.failed\",\"error\":{\"message\":\"exceeded retry limit, last status: 429 Too Many Requests\"}}"; exit 1' > "$STUB/cx-cmd"
  # shellcheck disable=SC2016 # expanded in the claude stub
  printf '%s\n' 'echo x >> "$STUB/cl-tries"; [ "$(wc -l < "$STUB/cl-tries")" -gt 1 ] || { echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"API Error: 429 Rate limited\",\"usage\":{\"input_tokens\":3,\"output_tokens\":1}}"; exit 1; }' \
    'echo two >> a.txt; echo "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"result\":\"done\",\"usage\":{\"input_tokens\":3,\"output_tokens\":1}}"' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  local moved='sleep() { [ "${FUNCNAME[1]}" != apitries ] || [ "$try" != 1 ] || { rm -f "$APIERR"; jq ".model.model = \"m\"" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL"; }; command sleep "$@"; }; ' # sleep: the engine's wait after the Codex try, which moves the seat as `control model` does, and drops the mark that try made, so the Claude refusal must make its own
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  fx_in "$moved"'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build the issue." > /dev/null; echo "rc=$?"; [ -e "$APIERR" ] && echo marked'
  [ "$(wc -l < "$STUB/cx-tries")" = 1 ] && [ "$(wc -l < "$STUB/cl-tries")" = 2 ] && grep -qx rc=0 "$T/$CASE/run.out" \
    || fail "a Codex build refused once, moved to Claude in the wait, refused once there, did not run that Claude try again and end well: $(wc -l < "$STUB/cx-tries") Codex and $(wc -l < "$STUB/cl-tries" 2>/dev/null) Claude tries, $(cat "$T/$CASE/run.out")"
  grep -qx marked "$T/$CASE/run.out" || fail "the Claude try's 429 after the Codex try marked no API error (APIERR): $(cat "$T/$CASE/run.out")"
}
