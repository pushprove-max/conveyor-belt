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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# The hollow check lost the judge's usage on success and failure, so neither reached the card limit.
t_hollowspend() {
  setup '[]'
  fx_wt 'echo changed > a.test.sh' a.test.sh old
  fx_in 'judgecall() {
      echo "$HOLLOWDONE" > "$1.judge"
      jq -cn --argjson n "$n" "{model: \"gpt-a\", sec: 1, usage: {output: \$n}} + (if \$n == 2 then {failed: \"timeout\"} else {} end)"
      [ "$n" = 1 ]
    }
    n=1
    fixproof c7 "$FXWT" "{\"number\":7}" a.test.sh "$HOLLOWFIX" || exit 8
    n=2
    fixproof c7 "$FXWT" "{\"number\":7}" a.test.sh "$HOLLOWFIX" && exit 9
    cardsteps c7 && jq -cs "$SPENTSTEPS" "$ST/cards.jsonl"'
  [ "$RC" = 0 ] && [[ $WHY == *timeout* ]] && jq -se 'length == 2 and all(.[];
    map([.step,.of,.issue,.result,.usage.output]) == [["judge","hollow",7,"ok",1],["judge","hollow",7,"failed",2]])' "$T/$CASE/run.out" >/dev/null \
    || fail "hollow check spend (exit $RC, $WHY): $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "hollow check judge"
}

# Fixture for optproof()/speedproof() cases: main holds tests/slow.test.sh (recorded median 10 CPU s), tests/other.test.sh
# and tests/helpers/old.sh. mainrun-cmd logs each file it is asked to run, fails on any non-*.test.sh file (such as a
# sourced helper), and reports 10 CPU s on slow.test.sh when it contains "slow", 4 when "fast", and 2 on any other test.
sp_setup() {
  setup '[]'
  mkdir -p "$R/tests/helpers" \
    && echo 'slow' > "$R/tests/slow.test.sh" \
    && echo 'other' > "$R/tests/other.test.sh" \
    && echo 'helper() { :; }' > "$R/tests/helpers/old.sh" \
    && echo 'mod() { :; }' > "$R/tests/helpers/mod.sh" \
    && git -C "$R" add tests && git -C "$R" commit -qm 'initial tests and helper' || fail "main's test files"
  tctimes tests/slow.test.sh 9 10 11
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

# Old CPU readings and summed case seconds must never stand in for current file CPU.
t_pairtimes() {
  setup '[]'
  fx_in '
    w=$STUB/sample
    mkdir -p "$w.testlog/results"
    printf "TESTRUN sec\ta\t8\t7\nTESTRUN sec\tb\t4\t3\n" > "$w.reported"
    printf "TESTRUN sec\tc\t99\t90\n" > "$w.oldtimes"
    echo "{\"file\":\"a\",\"case\":\"one\",\"sec\":5}" > "$w.testlog/results/a"
    echo "{\"file\":\"b\",\"case\":\"two\",\"sec\":1}" > "$w.testlog/results/b"
    if pairtime "$w" a c; then exit 1; fi
    base=$(pairtime "$w" a b) || exit 1
    # A 25% saving below one CPU second is still a small gain.
    change=$(jq -c ".cpu = 1.5" <<<"$base")
    two=$(jq -c ".cpu = 2" <<<"$base")
    printf "%s\n" "$two" "$change" "$two" "$change" "$two" "$change" |
      pairscore | jq -e ".outcome == \"small gain\"" >/dev/null || exit 1
    change=$(jq -c ".cpu = 8.5" <<<"$base")
    printf "%s\n" "$base" "$change" "$base" "$change" "$base" "$change" | pairscore'
  [ "$RC" = 0 ] && tail -1 "$T/$CASE/run.out" | jq -e '
    .outcome == "small gain" and .wins == 3 and .medians.base == {cpu:10,wallSec:12,caseSec:6}
      and .after == 8.5 and [.pairs[].delta] == [1.5,1.5,1.5]' >/dev/null ||
    fail "stale CPU, mixed timings or misclassified small saving: $(cat "$T/$CASE/run.out")"
}

# A waiting file can save many wall seconds without saving a whole CPU second.
t_pairwall() {
  setup '[]'
  fx_in '
    score() {
      local b="{\"cpu\":1.46,\"wallSec\":36.974}" a="{\"cpu\":$1,\"wallSec\":6.449}"
      printf "%s\n" "$b" "$a" "$b" "$a" "$b" "$a" | pairscore
    }
    score 0.846 && score 1.46 && score 1.461 || exit 1
    # Two CPU increases must not mask three wall wins when median CPU falls.
    jq -nc "[[1.46,1.47],[1.50,1.40],[1.42,1.43]][] |
      {cpu:.[0],wallSec:36.974},{cpu:.[1],wallSec:6.449}" | pairscore'
  [ "$RC" = 0 ] && jq -se 'map(.outcome) == ["ok","ok","fail","ok"] and .[3].wins == 3' "$T/$CASE/run.out" >/dev/null ||
    fail "wall gain rejected below the CPU bar or accepted with rising CPU: $(cat "$T/$CASE/run.out")"
}

# Neither a measured profile nor an unreadable one should start a test run for the brief.
t_pairbrief() {
  sp_setup
  fx_in '
    cd "$CONVEYOR_MAIN" || exit 1
    tests() { cat "$1.rerun" >> "$STUB/runs"; }
    printf "t_one() { :; }\nt_two() { :; }\n" > tests/slow.test.sh
    git add tests/slow.test.sh && git commit -qm "two cases" || exit 1
    echo "t_uncommitted() { :; }" >> tests/slow.test.sh
    brief() {
      local issue
      issue=$(jq -cn --argjson p "$1" '"'"'{sha:"abc",profile:$p,rootCause:"a:1",levers:["reuse"],
        permittedHelpers:["a"],invariants:["keep"],challengerNotes:{disposition:"APPROVE",objections:["wait"]}}
        | {title:"Optimize the test file tests/slow.test.sh",body:("Optimize tests/slow.test.sh using this measured plan.\n\n" + tojson)}'"'"')
      speedbrief c7 "$CONVEYOR_MAIN" tests/slow.test.sh "$issue"
    }
    brief "{\"file\":\"tests/slow.test.sh\",\"sha\":\"abc\",\"caseCount\":1,\"cases\":[{\"case\":\"hot\",\"sec\":7}]}" > "$STUB/measured" &&
      [ ! -e "$STUB/runs" ] && brief "\"bad\""'
  [ "$RC" = 0 ] && grep -q '"case":"hot".*"a:1".*"reuse".*"a".*"keep".*"wait"' "$STUB/measured" &&
    grep -q 'median wall time' "$STUB/measured" && grep -q 'small gain' "$STUB/measured" &&
    [ ! -e "$STUB/runs" ] && grep -q '2 case starts' "$T/$CASE/run.out" ||
    fail "brief lost the profile or proof rule, ran HEAD or missed case starts: $(cat "$STUB/measured" "$T/$CASE/run.out")"
}

sp_plan() {
  local wt=$1
  sp_setup
  if [ -n "${2:-}" ]; then
    echo dynamic > "$R/tests/indirect.test.sh" && git -C "$R" add tests/indirect.test.sh || fail "indirect reader"
  fi
  echo 'source tests/helpers/mod.sh' >> "$R/tests/other.test.sh"
  git -C "$R" commit -qam reader && git -C "$R" worktree add -q --detach "$wt" || fail "reader fixture"
  echo changed >> "$wt/tests/helpers/mod.sh"
  git -C "$wt" add -A || fail "stage planned helper"
  jq -cn --arg sha "$(git -C "$R" rev-parse HEAD)" '
    {sha:$sha,profile:{sha:$sha,file:"tests/slow.test.sh",caseCount:1,cases:[{case:"hot",sec:7,cpu:4,result:"ok"}]},
     rootCause:"mod.sh:1",levers:["share setup"],permittedHelpers:["tests/helpers/mod.sh"],
     invariants:["real caller"],challengerNotes:{disposition:"REVISE",objections:["check isolation"]}} as $p
    | {number:7,title:"Optimize the test file tests/slow.test.sh",
       body:("Optimize tests/slow.test.sh using this measured plan.\n\n" + ($p|tojson) + "\n\nVERDICT: speed up")}' > "$STUB/issue"
}

sp_plannedproof() {
  fx_in 'cd "$CONVEYOR_MAIN" && optproof c7 "'"$1"'" "$(<"$STUB/issue")" tests/slow.test.sh'
}

# A permitted helper does not grant access to a second, unlisted helper.
t_pairunlisted() {
  local wt=$T/$CASE/cards/c7
  sp_plan "$wt"
  echo changed >> "$wt/tests/helpers/old.sh"
  git -C "$wt" add -A || fail "stage unlisted helper"
  sp_plannedproof "$wt"
  [ "$RC" != 0 ] && grep -qF 'does not permit the change to tests/helpers/old.sh' "$wt.unfixed" ||
    fail "accepted an unlisted helper: $(cat "$wt.unfixed")"
}

# Deleting the target cannot claim a speedup from the remaining helper readers.
t_pairdeleted() {
  local wt=$T/$CASE/cards/c7
  sp_plan "$wt"
  git -C "$wt" rm -q tests/slow.test.sh || fail "remove target"
  sp_plannedproof "$wt"
  [ "$RC" != 0 ] && grep -qF 'removes tests/slow.test.sh without a split' "$wt.unfixed" ||
    fail "accepted an empty split: $(cat "$wt.unfixed")"
}

# Equal times are a failed saving, not noise. Only the slot runner can
# show that both readers actually run each time and no previous pass is reused.
t_pairhelper() {
  local wt=$T/$CASE/cards/c7 rec
  # A dynamic reader has no source line naming the helper, so grep cannot find it.
  sp_plan "$wt" indirect
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'k=$(tc_key tests/indirect.test.sh) && mkdir -p "$ST/testcache/v1" &&
    printf "F tests/helpers/mod.sh\n" > "$ST/testcache/v1/$k-$(git -C "$R" rev-parse HEAD)-$(printf "1%.0s" {1..64})"'
  [ "$RC" = 0 ] || fail "reader manifest"
  sp_plannedproof "$wt"
  rec=$(st 'select(.step == "bugproof") | tojson' | tail -n 1)
  [ "$RC" != 0 ] && grep -q 'proof: fail' "$wt.unfixed" &&
    [ "$(grep -cx tests/other.test.sh "$STUB/sp-ran")" = 6 ] &&
    [ "$(grep -cx tests/indirect.test.sh "$STUB/sp-ran")" = 6 ] &&
    git -C "$wt" diff --cached --name-only | grep -xF tests/helpers/mod.sh >/dev/null &&
    jq -e '.result == "fail" and .speed.outcome == "fail" and .speed.into == [] and .speed.before == 14 and .speed.after == 14
      and .speed.wins == 0 and [.speed.pairs[].delta] == [0,0,0]' <<<"$rec" >/dev/null ||
    fail "helper-only tie lost a reader, proof or patch: $rec $(cat "$wt.unfixed" "$T/$CASE/run.out")"
}

# A quiet benchmark must remain visible to the watchdog on both sides of a pair.
t_pairlive() {
  local wt=$T/$CASE/cards/c7
  sp_plan "$wt"
  . "$SRC/tests/helpers/revive.sh"
  gonecard c7 7 $$ "$(p_started $$)"
  fx_in '
    cd "$CONVEYOR_MAIN" || exit 1
    mkdir -p "$CARDS/mainrun/c7.speed.base"
    touch "$CARDS/mainrun/c7.speed.base/stale"
    tests() {
      local last=$EPOCHSECONDS
      unset EPOCHSECONDS
      EPOCHSECONDS=$((last + 3600))
      STUCK=10 REVIEW_PAUSE=2
      export awake_clock=100 CONVEYOR_AWAKE_CMD="printenv awake_clock"
      echo "$last 1" > "$CARDS/c7.awake"
      [ ! -e "$1/stale" ] || return 1
      touch "$1.live" || return 1
      if stuckcard c7; then return 1; fi
      rm -f "$1.live"
      awake_clock=120
      stuckcard c7 | grep -xF "'"$$"' build stuck" >/dev/null || return 1
      printf "%s\n" "$1" >> "$STUB/live"
      awk "{print \"TESTRUN sec\\t\" \$2 \"\\t1\\t1\"}" "$1.rerun" > "$1.reported"
    }
    optproof c7 "$CARDS/c7" "$(<"$STUB/issue")" tests/slow.test.sh'
  [ "$(wc -l < "$STUB/live")" -eq 6 ] && [ ! -e "$wt/../mainrun/c7.speed.base" ] ||
    fail "watchdog missed live proof: $(cat "$wt.unfixed" "$T/$CASE/run.out")"
}

# Reusing version 12 leaves cards blocked even when their wall savings now pass.
t_pairretry() {
  setup '[]'
  fx_in '
    turncards() { echo "{\"card\":\"c7\",\"issue\":7,\"step\":\"blocked\",\"speedcheck\":12}"; }
    locked() { echo "$*" >> "$STUB/retries"; }
    speedretry
    speedretry'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/retries")" = "retry 7 fresh" ] ||
    fail "expected one retry for the previous proof: $(cat "$T/$CASE/run.out")"
}

# A split can replace the target. Run the files through the slot runner to catch
# premature scratch cleanup by its children and attempts to run the deleted file.
t_pairreplace() {
  local wt=$T/$CASE/cards/c7 rec
  sp_plan "$wt"
  git -C "$wt" rm -q tests/slow.test.sh || fail "remove split target"
  echo first > "$wt/tests/first.test.sh"
  echo second > "$wt/tests/second.test.sh"
  git -C "$wt" add -A || fail "stage replacement tests"
  sp_plannedproof "$wt"
  rec=$(st 'select(.step == "bugproof") | tojson' | tail -n 1)
  [ "$RC" = 0 ] && jq -e '.speed | .before == 12 and .after == 6 and .wins == 3
    and .into == ["tests/first.test.sh","tests/second.test.sh"]' <<<"$rec" >/dev/null ||
    fail "replacement split did not run on both trees: $rec $(cat "$wt.unfixed" "$T/$CASE/run.out")"
}

# A planned split must count the helper's other reader on both sides. Use fixed CPU
# samples so the decision and the order of the two worktrees do not depend on load.
sp_pairs() {
  local wt=$T/$CASE/cards/c7 expected=$1 order=$2 samples=$3 basewall=${4:-5} rec
  local count=$((${#order} / 2))
  [ "$basewall" != cached ] || basewall=5
  sp_plan "$wt"
  echo fast > "$wt/tests/slow.test.sh"
  echo split > "$wt/tests/new.test.sh"
  git -C "$wt" add -A || fail "stage planned split"
  echo "$samples" > "$STUB/samples"
  if [ "${4-}" = cached ]; then
    touch "$STUB/cache"
    count=1
  fi
  fx_in '
    cd "$CONVEYOR_MAIN" || exit 1
    wt="'"$wt"'"
    issue=$(<"$STUB/issue")
    tests() {
      local side=B cpu=4 wall='"$((basewall - 3))"' f
      if [ -f "$1/tests/new.test.sh" ]; then
        side=C
        wall=2
        cpu=$(cut -d" " -f"$((1 + $(tr -cd C < "$STUB/order" | wc -c)))" "$STUB/samples")
      fi
      printf %s "$side" >> "$STUB/order"
      if [ -f "$STUB/cache" ] && [ -s "$1.reported" ]; then
        while read -r _ f; do
          printf "TESTRUN sec\t%s\t0.01\t0.01\n" "$f"
        done < "$1.rerun" > "$1.reported"
        return
      fi
      : > "$1.reported"
      while read -r _ f; do
        case $f in
          tests/other.test.sh) printf "TESTRUN sec\t%s\t3\t1\n" "$f" ;;
          tests/new.test.sh) printf "TESTRUN sec\t%s\t1\t1\n" "$f" ;;
          tests/slow.test.sh) printf "TESTRUN sec\t%s\t%s\t%s\n" "$f" "$wall" "$cpu" ;;
          *) return 1 ;;
        esac
      done < "$1.rerun" > "$1.reported"
    }
    : > "$STUB/order"
    speedbrief c7 "$wt" tests/slow.test.sh "$issue" > "$STUB/brief" || exit 1
    optproof c7 "$wt" "$issue" tests/slow.test.sh'
  rec=$(st 'select(.step == "bugproof") | tojson' | tail -n 1)
  grep -q '"case":"hot".*"mod.sh:1".*"share setup".*"tests/helpers/mod.sh".*"real caller".*"check isolation"' "$STUB/brief" &&
    [ "$(cat "$STUB/order")" = "$order" ] &&
    jq -e --arg want "$expected" --arg label "${5:-$expected}" --argjson wall "$basewall" --argjson n "$count" '
      .result == $want and (.speed | .winRule == "cpu-or-wall" and .outcome == $label and .before == 5 and .into == ["tests/new.test.sh"]
      and (.pairs|length) == $n and .pairs[0].delta == (5 - .pairs[0].change.cpu)
      and .medians.change.wallSec == 6 and .medians.base.wallSec == $wall)' <<<"$rec" >/dev/null &&
    git -C "$wt" diff --cached --name-only | grep -xF tests/new.test.sh >/dev/null &&
    grep -qF "proof: ${5:-$expected}." "$wt.unfixed" &&
    { if [ "$expected" = ok ]; then [ "$RC" = 0 ]; else [ "$RC" != 0 ]; fi; } ||
    fail "expected $expected in $order, got $RC $(cat "$STUB/order" "$wt.unfixed" "$T/$CASE/run.out") $rec"
}

# With two real pairs, the higher middle value alone would reject a 25% saving.
t_paireven() {
  setup '[]'
  fx_in '
    pairscore <<EOF
{"cpu":5,"wallSec":5}
{"cpu":3,"wallSec":3}
{"cpu":0,"wallSec":0}
{"cpu":0,"wallSec":0}
{"cpu":7,"wallSec":7}
{"cpu":6,"wallSec":6}
EOF'
  [ "$RC" = 0 ] && tail -1 "$T/$CASE/run.out" | jq -e '
    .outcome == "ok" and .before == 6 and .after == 4.5' >/dev/null ||
    fail "expected the median of two real pairs: $(cat "$T/$CASE/run.out")"
}

# A saved pass on just one side drops its pair. Two lost deciders must not request another tiebreak.
t_paircacheddeciders() {
  setup '[]'
  fx_in '
    pairscore <<EOF
{"cpu":5,"wallSec":10}
{"cpu":3,"wallSec":20}
{"cpu":5,"wallSec":1}
{"cpu":6,"wallSec":2}
{"cpu":5,"wallSec":10}
{"cpu":3,"wallSec":20}
{"cpu":5,"wallSec":10}
{"cpu":0,"wallSec":1.9}
{"cpu":0,"wallSec":0.9}
{"cpu":3,"wallSec":20}
EOF'
  [ "$RC" = 0 ] && tail -1 "$T/$CASE/run.out" | jq -e '
    .outcome == "inconclusive" and .reused == ["change 4","base 5"]
    and [.pairs[].delta] == [2,-1,2]' >/dev/null ||
    fail "expected three real pairs after the deciders: $(cat "$T/$CASE/run.out")"
}

# Saved passes after the first pair must not block a faster split.
t_paircached() {
  sp_pairs ok BCCBBC '2' cached
  st 'select(.step == "bugproof") | .reason' |
    grep -q 'base 2, change 2, base 3, change 3.*seems to reuse a saved result' ||
    fail "missing saved runs in the proof line"
  # Bug it catches (#4535): paired speedproof() omitted integer sec on its bugproof record.
  jq -e 'select(.step == "bugproof") | .sec | (type == "number" and . == floor and . >= 0)' "$ST/cards.jsonl" >/dev/null \
    || fail "paired speedproof bugproof line has no integer sec: $(st 'select(.step == "bugproof")')"
}

# Exact 20% and 1 s must pass even with a wall time increase.
t_pairboundary() { sp_pairs ok BCCBBC '2 2 2'; }
# A half-second CPU saving with a small wall gain must continue without a block.
t_pairsmall() { sp_pairs ok BCCBBC '2.5 2.5 2.5' 7 'small gain'; }
# A small CPU saving cannot excuse a wall regression.
t_pairwallrise() { sp_pairs fail BCCBBC '2.5 2.5 2.5'; }
# A majority of slower runs is a regression, not a noisy tie.
t_pairslower() { sp_pairs fail BCCBBC '4 2 4'; }
# One loss needs two more wins. A second loss leaves the patch inconclusive.
t_pairdecider() { sp_pairs ok BCCBBCCBBC '2 4 2 2 2'; }
t_pairnoise() { sp_pairs inconclusive BCCBBCCBBC '2 4 2 4 2'; }
