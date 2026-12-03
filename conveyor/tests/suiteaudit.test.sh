#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: the suite profiler (tools/suiteaudit.py) asks the engine for the state folder (`conveyor.sh state-dir`)
# and for the project's test files and control record (`conveyor.sh snapshot`). Its facts are tested in its own
# Python test (tools/suiteaudit.test.py), which replaces these calls; this case runs them on the fixture's engine.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs caught: a state folder of the profiler's own guess, not the engine's (no timing read); a suite of the files the
# records timed, not the project's test files (an untimed file left out, so the suite fits); the runner the pack's
# test.wholeCommands names counted beside the files it runs; a helper function the runner does not select as a case
# (t_keep_one, its name not of a-z and 0-9 only) counted as a case, by a case scan of the profiler's own, not the
# engine's (CASESCAN, lib/testfiles.sh), so a file of one case is no floor. Main has a timed file with one case and
# such a helper, an untimed one and a timed runner.
t_suiteaudit() {
  local st f=$T/$CASE/facts.json
  setup '[]'; tune '.test.wholeCommands = ["run.test.sh"]'
  printf 't_a() {\n  t_keep_one\n}\nt_keep_one() {\n  true\n}\n' > "$R/a.test.sh"; : > "$R/b.test.sh"; : > "$R/run.test.sh"
  git -C "$R" add -A && git -C "$R" commit -qm tests || fail "main's test files"
  # The host file's stateDir, not the checkout's conveyor/state: a profiler that guesses that path reads no timing.
  local h=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "${h%/*}" "$T/$CASE/elsewhere" && { [ -s "$h" ] || echo '{}' > "$h"; } \
    && jq --arg d "$T/$CASE/elsewhere" '.stateDir = $d' "$h" > "$h.new" && mv "$h.new" "$h" || fail "the host file's stateDir"
  st=$(loop state-dir) && [ "$st" = "$T/$CASE/elsewhere" ] || fail "the state folder is not the host file's stateDir: $st"
  printf '%s\n' '{"time": "2026-01-01T00:00:00Z", "files": {"a.test.sh": {"sec": 1, "cpu": 0.5}, "run.test.sh": {"sec": 9, "cpu": 900}}}' \
    > "$st/suiteruns.jsonl"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards python3 "$SRC/tools/suiteaudit.py" --repo "$R" --out "$f" > "$T/$CASE/out" 2>&1 \
    || fail "suiteaudit.py --repo $R failed: $(cat "$T/$CASE/out")"
  jq -e --arg st "$st" '.sources.state == $st and .sources.suiteRuns == 1 and .sources.notSuite == 1
    and (.target.untimed | index("b.test.sh") != null and index("a.test.sh") == null and index("run.test.sh") == null)
    and .target.fits == null and ([.slowest[] | select(.file == "a.test.sh") | .cases] == [1])
    and .accelerators.suiteAtOnce.mode == "serial"' "$f" > /dev/null \
    || fail "suiteaudit.py --repo $R: not the engine's state folder $st, suite and control record: $(jq -c '{sources, target, slowest, suiteAtOnce: .accelerators.suiteAtOnce}' "$f")"
}
