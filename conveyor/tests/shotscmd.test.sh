#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh shots <mockup> <page>` (commands/shots.sh), a card's one browser step. No case starts a
# browser (the owner's order of 2026-11-14): the host's browsers folder (SHOTS_BROWSERS) is an empty one, so a run
# that passes the command's checks ends 6, "no browser on this host", before any browser step.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: the installed Board (a page that loads app.js, its data.js beside it, as the Board publishes it in
# the state folder) was refused with no --data as a page that shows no data, though it reads that data.js from disk.
# With no data.js beside it, the page is still refused (exit 2).
t_shotscmdboarddata() {
  local out rc b=$T/$CASE/dashboard
  setup '[]'
  mkdir -p "$b" "$T/$CASE/none" && printf '<p>m</p>\n' > "$T/$CASE/m.html" \
    && printf '<script src="data.js"></script><script src="app.js"></script>\n' > "$b/index.html" \
    && echo 'window.DASH = {"panels": {}};' > "$b/data.js" || fail "the Board's folder"
  out=$(cd "$R" && SHOTS_BROWSERS=$T/$CASE/none loop shots "$T/$CASE/m.html" "$b/index.html?tab=rules" 2>&1); rc=$?
  [ "$rc" = 6 ] && [ "$out" = "shots: no browser on this host" ] \
    || fail "shots on the Board's page with its data.js beside it, no --data, was refused (exit $rc, not 6): $out"
  rm -f "$b/data.js"
  out=$(cd "$R" && SHOTS_BROWSERS=$T/$CASE/none loop shots "$T/$CASE/m.html" "$b/index.html?tab=rules" 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = "shots: $b/index.html is the Board's page, which shows no data with no --data <snapshot.json>; no pictures taken" ] \
    || fail "shots on the Board's page with no data.js and no --data was not refused (exit $rc, not 2): $out"
}
