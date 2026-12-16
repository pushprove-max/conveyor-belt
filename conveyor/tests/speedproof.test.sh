#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#3592): optproof() and speedproof() (lib/speedproof.sh) filter added, modified and deleted paths
# through the shared runnable-test filter (testrunnable(), lib/issues.sh) instead of raw testpaths(), so helpers
# under tests/helpers/ are not treated as runnable test files or run as split files.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Fixture for optproof()/speedproof() cases: main holds tests/slow.test.sh (recorded median 10 CPU s), tests/other.test.sh
# and tests/helpers/old.sh. mainrun-cmd logs each file it is asked to run, fails on any non-*.test.sh file (such as a
# sourced helper), and reports 10 CPU s on slow.test.sh when it contains "slow", 4 when "fast", and 2 on any other test.
sp_setup() {
  local c
  setup '[]'
  for c in 9 10 11; do
    jq -cn --argjson c "$c" '{time: "2026-11-01T00:00:00Z", how: "full", sha: "abc", files: {"tests/slow.test.sh": {result: "ok", sec: $c, cpu: $c}}}' >> "$ST/suiteruns.jsonl"
  done
  mkdir -p "$R/tests/helpers" \
    && echo 'slow' > "$R/tests/slow.test.sh" \
    && echo 'other' > "$R/tests/other.test.sh" \
    && echo 'helper() { :; }' > "$R/tests/helpers/old.sh" \
    && echo 'mod() { :; }' > "$R/tests/helpers/mod.sh" \
    && git -C "$R" add tests && git -C "$R" commit -qm 'initial tests and helper' || fail "main's test files"
  cat > "$STUB/mainrun-cmd" <<'EOF'
f=${CONVEYOR_TEST_FILE:-}; [ -n "$f" ] || exit 0
echo "$f" >> "$STUB/sp-ran"
case $f in *.test.sh) ;; *) echo "helper executed directly: $f" >&2; exit 1 ;; esac
! awk -F '\t' -v f="$f" '$1 == "fail" && $2 == f && $3 != "" { e = 1 } END { exit !e }' "${CONVEYOR_TEST_RERUN:-/dev/null}" || exit 0
cpu=2; [ "$f" != tests/slow.test.sh ] || { grep -q fast "$f" && cpu=4 || cpu=10; }
printf '== %s\nok one\n' "$f"
printf '== %s\n-- ok %s\nTESTRUN sec\t%s\t1\t%s\n' "$f" "$f" "$f" "$cpu" >> "$CONVEYOR_TEST_LOG/r"
EOF
}

# Bug it catches (#3592): optproof() filtered git diff with raw testpaths(), which matches default tests/ globs, so
# extracting a helper under tests/helpers/ was refused under Verdict: speed up as adding a test file and misclassified
# on an un-verdicted Optimize card as a split that ran the helper directly; genuinely adding a *.test.sh must still
# be detected as a split (and refused under Verdict: speed up).
t_optproofhelper() {
  local wt=$T/$CASE/cards/c7 rec
  sp_setup
  git -C "$R" worktree add -q --detach "$wt" \
    && echo 'fast' > "$wt/tests/slow.test.sh" \
    && echo 'extracted() { :; }' > "$wt/tests/helpers/extracted.sh" \
    && echo 'helper() { true; }' > "$wt/tests/helpers/old.sh" \
    && git -C "$wt" add -A || fail "the helper extraction change could not be staged"

  # 1. Verdict: speed up with an extracted helper passes as sped up and never runs the helper.
  rm -f "$STUB/sp-ran"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && optproof c7 "'"$wt"'" "{\"number\":7,\"body\":\"Verdict: speed up\"}" tests/slow.test.sh'
  rec=$(st 'select(.step == "bugproof") | tojson' | tail -n 1)
  [ "$RC" = 0 ] && ! grep -q 'tests/helpers/' "$STUB/sp-ran" 2>/dev/null \
    && jq -e '.result == "ok" and .speed.fix == "sped up" and .speed.into == []' <<<"$rec" > /dev/null \
    || fail "speed up with extracted helper failed or ran the helper (exit $RC): rec=$rec ran=$(cat "$STUB/sp-ran" 2>&1) unfixed=$(cat "$wt.unfixed" 2>&1)"

  # 2. Un-verdicted Optimize card with an extracted helper also passes as sped up without running the helper as a split.
  rm -f "$STUB/sp-ran"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && optproof c7 "'"$wt"'" "{\"number\":7,\"body\":\"\"}" tests/slow.test.sh'
  rec=$(st 'select(.step == "bugproof") | tojson' | tail -n 1)
  [ "$RC" = 0 ] && ! grep -q 'tests/helpers/' "$STUB/sp-ran" 2>/dev/null \
    && jq -e '.result == "ok" and .speed.fix == "sped up" and .speed.into == []' <<<"$rec" > /dev/null \
    || fail "un-verdicted Optimize with extracted helper was misclassified as a split (exit $RC): rec=$rec ran=$(cat "$STUB/sp-ran" 2>&1) unfixed=$(cat "$wt.unfixed" 2>&1)"

  # 3. Genuinely adding a *.test.sh file is still detected as a split (and refused under Verdict: speed up).
  echo 'split' > "$wt/tests/split.test.sh" && git -C "$wt" add -A || fail "the split file could not be staged"
  rm -f "$STUB/sp-ran"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && optproof c7 "'"$wt"'" "{\"number\":7,\"body\":\"\"}" tests/slow.test.sh'
  rec=$(st 'select(.step == "bugproof") | tojson' | tail -n 1)
  [ "$RC" = 0 ] && grep -qxF tests/split.test.sh "$STUB/sp-ran" 2>/dev/null \
    && ! grep -q 'tests/helpers/' "$STUB/sp-ran" 2>/dev/null \
    && jq -e '.result == "ok" and .speed.fix == "split" and .speed.into == ["tests/split.test.sh"]' <<<"$rec" > /dev/null \
    || fail "genuinely adding tests/split.test.sh was not detected as a split (exit $RC): rec=$rec ran=$(cat "$STUB/sp-ran" 2>&1) unfixed=$(cat "$wt.unfixed" 2>&1)"

  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && optproof c7 "'"$wt"'" "{\"number\":7,\"body\":\"Verdict: speed up\"}" tests/slow.test.sh'
  [ "$RC" != 0 ] && grep -qF 'tests/split.test.sh' "$wt.unfixed" \
    || fail "Verdict: speed up did not refuse genuinely added tests/split.test.sh (exit $RC): $(cat "$wt.unfixed" 2>&1)"
}

# Bug it catches (#3592): optproof() and speedproof() also treated added, modified or deleted helpers under
# tests/helpers/ as runnable test files under Verdict: merge (running deleted/modified helpers in speedproof()'s
# mergecpu() or refusing an added helper) and Verdict: delete (refusing a modified helper as a merge).
t_optproofhelpermerge() {
  local wt=$T/$CASE/cards/c8 rec
  sp_setup
  git -C "$R" worktree add -q --detach "$wt" \
    && echo 'fast' > "$wt/tests/slow.test.sh" \
    && git -C "$wt" rm -q tests/other.test.sh tests/helpers/old.sh \
    && echo 'mod() { true; }' > "$wt/tests/helpers/mod.sh" \
    && echo 'new_helper() { :; }' > "$wt/tests/helpers/new.sh" \
    && git -C "$wt" add -A || fail "the merge change could not be staged"

  # 1. Verdict: merge keeping slow.test.sh, merging other.test.sh, deleting old.sh and adding new.sh: runs only the two
  # runnable test files, never either helper.
  rm -f "$STUB/sp-ran"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && optproof c8 "'"$wt"'" "{\"number\":8,\"body\":\"Verdict: merge\"}" tests/slow.test.sh'
  rec=$(st 'select(.step == "bugproof") | tojson' | tail -n 1)
  [ "$RC" = 0 ] && ! grep -q 'tests/helpers/' "$STUB/sp-ran" 2>/dev/null \
    && grep -qxF tests/other.test.sh "$STUB/sp-ran" 2>/dev/null \
    && jq -e '.result == "ok" and .speed.fix == "sped up"' <<<"$rec" > /dev/null \
    || fail "merge with helper add/delete failed or ran a helper (exit $RC): rec=$rec ran=$(cat "$STUB/sp-ran" 2>&1) unfixed=$(cat "$wt.unfixed" 2>&1)"

  # 2. Verdict: delete removing slow.test.sh while modifying tests/helpers/old.sh passes as deleted (not refused as merge).
  git -C "$wt" reset -q --hard HEAD && git -C "$wt" clean -qfd \
    && git -C "$wt" rm -q tests/slow.test.sh \
    && echo 'helper() { true; }' > "$wt/tests/helpers/old.sh" \
    && git -C "$wt" add -A || fail "the delete change could not be staged"
  rm -f "$STUB/sp-ran"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && optproof c8 "'"$wt"'" "{\"number\":8,\"body\":\"Verdict: delete\"}" tests/slow.test.sh'
  rec=$(st 'select(.step == "bugproof") | tojson' | tail -n 1)
  [ "$RC" = 0 ] && ! grep -q 'tests/helpers/' "$STUB/sp-ran" 2>/dev/null \
    && jq -e '.result == "ok" and .speed.fix == "deleted" and .speed.into == []' <<<"$rec" > /dev/null \
    || fail "delete with modified helper failed (exit $RC): rec=$rec ran=$(cat "$STUB/sp-ran" 2>&1) unfixed=$(cat "$wt.unfixed" 2>&1)"
}

# Bug it catches (#3592): the shared runnable-test filter (testrunnable()) must handle empty input, default patterns
# (keeping *.test.* and runnable test_*.py while excluding helpers/, fixtures/, stubs/, support/ and SUITERUNNERS),
# and custom tests.patterns (haspatterns() true) identically to testtracked().
t_testrunnable() {
  local got
  setup '[]'
  # Empty input yields empty output and exit 0.
  fx_in 'printf "" | testrunnable'
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] || fail "testrunnable on empty input failed (exit $RC): $(cat "$T/$CASE/run.out")"

  # Default patterns (haspatterns false): filters helpers, fixtures, stubs, support and SUITERUNNERS Python runners.
  mkdir -p "$R/tests" && : > "$R/tests/test_runner.py" && git -C "$R" add tests/test_runner.py \
    && git -C "$R" commit -qm 'runner' || fail "runner fixture"
  tune '.test.wholeCommands = ["tests/test_runner.py"]'
  fx_in 'printf "%s\n" \
    tests/a.test.sh \
    tests/helpers/repeats.sh \
    tests/helpers/test_util.py \
    tests/fixtures/data.json \
    tests/stubs/claude \
    tests/support/env.sh \
    tests/test_unit.py \
    tests/test_runner.py \
    | testrunnable'
  got=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$got" = $'tests/a.test.sh\ntests/test_unit.py' ] \
    || fail "testrunnable with default patterns gave wrong list (exit $RC): $got"

  # Custom tests.patterns (haspatterns true): keeps *.test.* and files matching the pack's own patterns, drops helpers.
  tune '.tests.patterns = ["tests/spec_*.sh"]'
  fx_in 'printf "%s\n" tests/a.test.sh tests/spec_one.sh tests/helpers/repeats.sh | testrunnable'
  got=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$got" = $'tests/a.test.sh\ntests/spec_one.sh' ] \
    || fail "testrunnable with custom tests.patterns gave wrong list (exit $RC): $got"
}
