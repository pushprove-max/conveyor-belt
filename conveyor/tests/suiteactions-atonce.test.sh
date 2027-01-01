#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=suiteactionsatonce \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteactions.sh"

t_suiteactionsatonce() {
  sa_setup
  local setting expected printed out
  # A private one-slot pool exposes a local lookup even on a two-slot runner.
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$ST/release" &&
    jq -cn --arg d "$STUB/slots" '{testSlots: 1, testSlotsDir: $d}' > "$XDG_CONFIG_HOME/conveyor/host.json" &&
    printf '# 1.0.0\n\n- Fix.\n' > "$ST/release/1.0.0.md" || fail "prepare release"
  sa_ready_actions 3
  # Stop after the stub records the request. No workflow needs to run.
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB/sa/on_dispatch" &&
    chmod +x "$STUB/sa/on_dispatch" || fail "prepare dispatch stub"
  for setting in 16 1; do
    expected=2
    [ "$setting" != 1 ] || expected=1
    loop control atonce "$setting" >/dev/null || fail "set suiteAtOnce $setting"
    printed=$(loop release-run atonce) || fail "read Actions limit"
    : > "$STUB/sa/dispatches.jsonl"
    if out=$(loop release-prep 1.0.0 --parallel 2>&1); then
      fail "release passed after refused dispatch"
    fi
    jq -se --arg n "$expected" 'map(.inputs | select(.probe == false)) |
      length == 1 and .[0].mode == "parallel" and .[0].at_once == $n' "$STUB/sa/dispatches.jsonl" >/dev/null ||
      fail "suiteAtOnce $setting expected dispatch limit $expected: $(cat "$STUB/sa/dispatches.jsonl") $out"
    [ "$printed" = "$expected" ] || fail "suiteAtOnce $setting printed $printed instead of $expected for Actions"
  done
}
