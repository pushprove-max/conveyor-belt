#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the digest of the mockup a plan's batch names, as `conveyor.sh plan list` gives it to the Board's
# Mockup control map (planbatch(), lib/planrun.sh): the stored mockup's for a draft batch, the frozen copy's for a
# filed one.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The case helpers: pf_setup and pf_bodies.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

# Bug it catches: a filing froze `ui` with Start on M3, then `ui` was saved again with Cancel on M3; plan list gave the
# batch's mockup by name alone, so the Board put the filed issue's chip on Cancel. plan list must give the frozen
# copy's digest, which the newly saved `ui` does not have, and the stored mockup's digest for a draft batch.
t_planbatchsha() {
  local d x s
  pf_setup
  d=$ST/plans/$PFID s=$(p_sha256 < "$T/$CASE/ui.html")
  x=$(loop plan list | jq -c --arg s "$s" '.[0] | [(.mockups | map(.sha256 == $s)), ([.batch[] | .batchMockupSha] | unique == [$s])]')
  [ "$x" = '[[true],true]' ] || fail "plan list did not give the draft batch the digest of its stored mockup: $x"
  # A filing froze the batch and ui as it was (commands/plan-file.sh pffreeze()), written here, as plan list reads only them.
  mkdir -p "$d/filing" && cp "$T/$CASE/ui.html" "$d/filing/mockup.html" \
    && jq -c --arg s "$s" '{plan: {name: .plan, sha256: "0123456789abcdef"}, mockup: {name: .mockup, sha256: $s}, issues: [.issues | to_entries[] | {at: (.key + 1), title: .value.title, body: .value.body}]}' \
      "$T/$CASE/batch.json" > "$d/filing/batch.json" || fail "the frozen batch could not be written"
  printf '%s\n' '<html>' '<body>' '<button>Cancel</button>' '<p>a plan</p>' '</body></html>' > "$T/$CASE/ui2.html"
  loop plan artifact "$PFID" mockup ui "$T/$CASE/ui2.html" > /dev/null || fail "ui could not be saved again"
  x=$(loop plan list | jq -c --arg s "$s" '.[0] | [(.mockups | map(.name, .sha256 == $s)), ([.batch[] | .batchMockup, .batchMockupSha == $s] | unique)]')
  [ "$x" = '[["ui",false],[true,"ui"]]' ] || fail "plan list did not give the filed batch the frozen copy's digest apart from the newly saved ui: $x"
}
