#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Applying the Add limit to removal strands longer keywords already in the pack.
t_reservedremove() {
  setup '[]'
  local term
  printf -v term '%080d' 1
  tune --arg term "$term" '.auto.reserved = [$term, ($term + "!")]' || fail "seed stored keywords"
  loop auto reserved remove "$term!" || fail "could not remove stored 81-character keyword"
  jq -e --arg term "$term" '.auto.reserved == [$term]' "$R/.conveyor/project.json" >/dev/null \
    || fail "expected only the 80-character keyword to remain"
}
