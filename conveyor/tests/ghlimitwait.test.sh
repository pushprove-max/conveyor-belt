#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the wait GitHub's secondary limit names in its Retry-After header, as a card whose brief read GitHub
# refused keeps it (ghback(), ghreset(), lib/ghlimit.sh) for the pick to wait on.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: GitHub's secondary limit refused the reset query too, with Retry-After: 120, while the hourly limit
# had 4000 calls left; ghreset() kept a one-minute wait, so the pick asked GitHub again a minute before GitHub allowed.
t_ghlimitretryafter() {
  local b=$T/$CASE/bin u
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$b" || fail "the stub folder could not be made"
  # stub: GitHub's refusal of the reset query by the secondary limit, with its Retry-After (the shared stub has no such reply)
  printf '%s\n' '#!/bin/sh' "printf 'HTTP/2.0 403 Forbidden\\r\\nRetry-After: 120\\r\\nX-Ratelimit-Remaining: 4000\\r\\nX-Ratelimit-Reset: $((EPOCHSECONDS + 1800))\\r\\n\\r\\n{\"message\":\"You have exceeded a secondary rate limit.\"}\\n'; exit 1" > "$b/gh" \
    && chmod +x "$b/gh" || fail "the gh stub was not made"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'PATH='"$b"':$PATH; ghback c1-7 7 "$T/$CASE/nowt" >/dev/null 2>&1; jq -r .until "$GHLIMIT"'
  u=$(jq -nr --arg u "$(<"$T/$CASE/run.out")" '$u | fromdateiso8601 - now | floor' 2>/dev/null) \
    || fail "ghback() kept no reset time in GHLIMIT: $(cat "$T/$CASE/run.out")"
  [ "$u" -ge 100 ] && [ "$u" -le 120 ] \
    || fail "after Retry-After: 120 from the secondary limit, the pick waits $u seconds, not 120: $(cat "$T/$CASE/run.out")"
}
