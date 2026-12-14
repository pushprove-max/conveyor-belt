#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A builder's not met line used to reach review without a fix or a block.
t_dwunmet() {
  setup '[]'
  fx_wt 'echo new > page.md' page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lastreply() { cat "$1"; }
    began() { :; }
    ownerwait() { :; }
    record() { :; }
    block() { echo "$4"; }
    session() {
      [[ $3 == fix && $2 == *"D1 was reported not met: missing page"* ]] || return 1
      printf "## Done when\nD1 not met: missing link\n" > "$1.out"
      echo "{}"
    }
    printf "## Done when\nD1 not met: missing page\n" > "$FXWT.out"
    dwchecked c7 7 "$FXWT" "{\"body\":\"## Done when\\n- Link the page\"}" "Build it." build "{}"'
  [ "$RC" = 1 ] && grep -qF 'failed again after its one fix session: D1 was reported not met: missing link' "$T/$CASE/run.out" \
    || fail "expected a block for the still-unmet item after a fix (exit $RC): $(cat "$T/$CASE/run.out")"
}
