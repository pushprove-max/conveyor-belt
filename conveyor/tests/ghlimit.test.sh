#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the time GitHub's limit resets, as a card whose brief read GitHub refused keeps it (ghback(),
# ghreset(), lib/ghlimit.sh) for the pick to wait on.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry h9d809b69e035. Bug it catches: GitHub's secondary limit refused card c1-7's brief read, while the
# hourly limit still had calls left and reset in 30 minutes; ghreset() kept that hourly reset, so the pick waited 30
# minutes, not the minute GitHub asks for after a secondary limit.
t_ghlimitsecondary() {
  local b=$T/$CASE/bin u s
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$b" || fail "the stub folder could not be made"
  s="printf 'HTTP/2.0 200 OK\\r\\nX-Ratelimit-Remaining: 4000\\r\\nX-Ratelimit-Reset: $((EPOCHSECONDS + 1800))\\r\\n\\r\\n{\"data\":{\"rateLimit\":{\"remaining\":4000,\"resetAt\":\"$(jq -nr --argjson t $((EPOCHSECONDS + 1800)) '$t | todate')\"}}}\\n'"
  # stub: the GitHub reply to the reset query, with calls left in the hourly limit (the shared stub has no such reply)
  printf '%s\n' '#!/bin/sh' "$s" > "$b/gh" && chmod +x "$b/gh" || fail "the gh stub was not made"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'PATH='"$b"':$PATH; ghback c1-7 7 "$T/$CASE/nowt" >/dev/null 2>&1; jq -r .until "$GHLIMIT"'
  u=$(jq -nr --arg u "$(<"$T/$CASE/run.out")" '$u | fromdateiso8601 - now | floor' 2>/dev/null) \
    || fail "ghback() kept no reset time in GHLIMIT: $(cat "$T/$CASE/run.out")"
  [ "$u" -ge 30 ] && [ "$u" -le 120 ] \
    || fail "after a secondary limit, with hourly calls left, the pick waits $u seconds, not about one minute: $(cat "$T/$CASE/run.out")"
}
