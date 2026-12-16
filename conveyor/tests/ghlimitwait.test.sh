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

# Self-heals entry hb07cf3073635. Bug it catches: gh issue view for a card's brief was refused by GitHub's secondary
# limit with Retry-After: 120, and the separate reset query succeeded with 4,000 hourly calls left and no Retry-After;
# ghreset() ignored the brief request's Retry-After and stored only GHLIMIT_SECONDARY (60 s) instead of 120 s.
t_ghlimitbriefretryafter() {
  local b=$T/$CASE/bin u
  setup '[]'
  mkdir -p "$b" || fail "the stub folder could not be made"
  # stub: gh issue view fails with secondary limit + Retry-After: 120, while gh api -i graphql succeeds with 4000 calls left (the shared stub has no such split reply)
  cat > "$b/gh" <<EOF
#!/bin/sh
if [ "\$1" = issue ] && [ "\$2" = view ]; then
  printf '* Request at 2026-12-15T00:00:00Z\\n< HTTP/2.0 403 Forbidden\\r\\n< Retry-After: 120\\r\\n* Request took 10ms\\nHTTP 403: You have exceeded a secondary rate limit.\\n' >&2
  exit 1
fi
printf 'HTTP/2.0 200 OK\\r\\nX-Ratelimit-Remaining: 4000\\r\\nX-Ratelimit-Reset: $((EPOCHSECONDS + 1800))\\r\\n\\r\\n{"data":{"rateLimit":{"remaining":4000,"resetAt":"$(jq -nr --argjson t $((EPOCHSECONDS + 1800)) '$t | todate')"}}}\\n'
EOF
  chmod +x "$b/gh" || fail "the gh stub was not made"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'PATH='"$b"':$PATH
    c=c1-7 n=7 wt=$T/$CASE/nowt br="" tip="" vrule=on rv="" sf="" ib="" inh="" mline=""
    block() { echo "block: $4"; }; cardopen >/dev/null 2>&1; echo "rc=$? until=$(jq -r .until "$GHLIMIT" 2>/dev/null)"'
  grep -q '^rc=0 until=' "$T/$CASE/run.out" && ! grep -q '^block: ' "$T/$CASE/run.out" \
    || fail "cardopen() did not give the card back when gh issue view hit the secondary limit: $(cat "$T/$CASE/run.out")"
  u=$(jq -nr --arg u "$(sed -n 's/^rc=0 until=//p' "$T/$CASE/run.out")" '$u | fromdateiso8601 - now | floor' 2>/dev/null) \
    || fail "cardopen() kept no reset time in GHLIMIT: $(cat "$T/$CASE/run.out")"
  [ "$u" -ge 100 ] && [ "$u" -le 120 ] \
    || fail "after Retry-After: 120 on refused gh issue view and 4000 calls left on reset query, the pick waits $u seconds, not 120: $(cat "$T/$CASE/run.out")"
}
