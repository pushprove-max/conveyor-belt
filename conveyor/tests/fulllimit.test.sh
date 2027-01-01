#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the first pass of the Board's full run (lib/fulllimit.sh): its time limit (fulllimit()) and what a
# pass stopped at that limit records (fullcut()), each called alone in the engine's shell.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a pass cut while a case file ran saved the record of that file's failed case (results/, as
# .conveyor/test-full.sh copies it as the limit stops its worker) but printed none of the file's output, and fullcut()
# listed only the failures of that output, so the cut named no failed case. The run's output names no file; a record
# names a.test.sh's case sums as failed: the cut lists it, under its file.
t_fullcutrecs() {
  setup '[]'; fx_wt ':' a.test.sh 'exit 0'
  mkdir -p "$FXWT.testlog/results" && echo '{"file":"a.test.sh","case":"sums","result":"fail","sec":1}' > "$FXWT.testlog/results/w1.sums" \
    || fail "the case record"
  fx_in "fullcut '$FXWT' 'bash test-full.sh' '{\"files\":[]}' 600"
  [ "$(jq -c '[.cases[] | [.case, .verdict]]' "$T/$CASE/run.out" 2>/dev/null)" = '[["a.test.sh: sums","cut"]]' ] \
    || fail "the cut pass does not list the failed case its record names (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a full run's failed cases had no file of their own, so Push anyway (parts/push-anyway.js) could not
# tell the file "push checks.test.mjs" from a case's words, and listed its two cases as two failed files. A cut pass, a
# judged one and the files Push anyway skipped each give it, and null for a case of the suite's command (no file).
t_fullcasefile() {
  local own='["push checks.test.mjs","push checks.test.mjs: first"],["push checks.test.mjs","push checks.test.mjs: second"]' none='[null,"a.js: odd"]'
  setup '[]'; fx_wt ':' a.test.sh 'exit 0'
  fx_in "fullalone() { echo failed; }
    f='{\"files\":[{\"file\":\"push checks.test.mjs\",\"cases\":[{\"name\":\"first\"},{\"name\":\"second\"}]},{\"file\":\"suite\",\"cases\":[{\"name\":\"a.js: odd\"}]}]}'
    fullcut '$FXWT' suite \"\$f\" 600 | jq -c .cases
    CONVEYOR_SUITE_MODE=serial fullown '$FXWT' HEAD suite \"\$f\"
    FULLHELD='push checks.test.mjs' fullheld '$FXWT' suite \"\$f\""
  [ "$(jq -c 'map([.file, .case]) | sort_by(.[0] == null)' "$T/$CASE/run.out" 2>/dev/null)" = "[$own,$none]"$'\n'"[$own,$none]"$'\n'"[$own]" ] \
    || fail "a failed case does not give its file (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a full run stopped at its limit before #2719 left a suite runs line with a wall, which fulllimit()
# still took as the last whole run, so every next pass got twice that part's time and was cut again. The full test
# record says that run ended 124: the limit comes from the whole run before it, 2 x 5000 s, not 2 x 3600 s.
t_fulllimitcut() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in 'mkdir -p "${SUITERUNS%/*}" && printf "%s\n" "{\"time\":\"2026-12-01T10:00:00Z\",\"how\":\"full\",\"sha\":\"aaa\",\"wall\":5000}" \
      "{\"time\":\"2026-12-03T10:00:00Z\",\"how\":\"full\",\"sha\":\"bbb\",\"wall\":3600}" > "$SUITERUNS" \
    && printf "%s\n" "{\"time\":\"2026-12-01T10:00:02Z\",\"id\":\"1\",\"kind\":\"run\",\"sha\":\"aaa\",\"state\":\"passed\",\"exit\":0}" \
      "{\"time\":\"2026-12-03T10:00:01Z\",\"id\":\"2\",\"kind\":\"run\",\"sha\":\"bbb\",\"state\":\"failed\",\"exit\":124}" > "$FULLTEST" && fulllimit'
  [ "$(cat "$T/$CASE/run.out")" = 10000 ] || fail "the limit is not twice the last whole run's 5000 s (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Issue 3984. Bug it catches: a suite cut at its time limit after running on 1 core of a multi-core machine gave no
# hint of that in its reason line. When <worktree>.cores records "1 16", fullcut() appends "; ran on 1 of 16 cores";
# when it records "4 16" (multi-core) or is absent (per-file suite), it appends nothing.
t_fullcutonecore() {
  setup '[]'; fx_wt ':' a.test.sh 'exit 0'
  echo '1 16' > "$FXWT.cores"
  fx_in "fullcut '$FXWT' 'bash test-full.sh' '{\"files\":[]}' 600"
  jq -e '.reason | endswith("; ran on 1 of 16 cores")' "$T/$CASE/run.out" > /dev/null \
    || fail "cut on 1 of 16 cores did not name the core count (exit $RC): $(cat "$T/$CASE/run.out")"
  echo '4 16' > "$FXWT.cores"
  fx_in "fullcut '$FXWT' 'bash test-full.sh' '{\"files\":[]}' 600"
  jq -e '.reason | contains("ran on 1 of") | not' "$T/$CASE/run.out" > /dev/null \
    || fail "cut on 4 of 16 cores wrongly claimed 1 core (exit $RC): $(cat "$T/$CASE/run.out")"
  rm -f "$FXWT.cores"
  fx_in "fullcut '$FXWT' 'bash test-full.sh' '{\"files\":[]}' 600"
  jq -e '.reason | contains("ran on 1 of") | not' "$T/$CASE/run.out" > /dev/null \
    || fail "cut with no cores file wrongly claimed 1 core (exit $RC): $(cat "$T/$CASE/run.out")"
}
