#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: release note privacy.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Release notes go to the snapshot. A nested decision or a failed mask must never leave private text there.
t_privrelnotes() {
  setup '[]'
  local extra='{"sha":"abc","usage":{"output":8},"releaseNotes":{"built":["Use buildbox"],"decisions":[{"kind":"Default","text":"BuildBox"}]}}'
  printf 'buildbox\n' > "$STUB/terms"
  jq -n --arg t "$STUB/terms" '{terms:$t}' > "$STUB/host.json"
  PRIVX=$extra fx_in '
    HOST=$STUB/host.json
    record c1 1 relnotes ok "$PRIVX"
    termmask() { return 1; }
    record c2 2 relnotes ok "$PRIVX"'
  [ "$RC" = 0 ] && jq -es '
    (map(select(.card == "c1"))[0].releaseNotes == {built:["Use [private]"], decisions:[{kind:"Default",text:"[private]"}]}) and
    (map(select(.card == "c2"))[0] | .result == "failed" and (.reason | contains("privacy")) and .usage.output == 8 and (has("releaseNotes") | not))
  ' "$ST/cards.jsonl" >/dev/null || fail "release notes exposed a private term or lost the failed call"
}
