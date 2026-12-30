#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: the record of whole-suite runs, suite-runs.jsonl in the cards folder (wholerun(), lib/fulltest.sh):
# a release's suite (relsuite(), commands/release-prep.sh) and a run of Run full test suite (fullrun()) each add one
# line as they end, a release cut with no suite adds none, the file keeps its last 50 lines, and the snapshot's
# fullTest.runs shows them newest first (#3062).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteruns.sh" # srlines(), srcases()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# Padded result lines made phantom files and left the real files without runs.
t_suiterunspaths() {
  setup '[]'
  local w=$T/$CASE/suite
  (cd "$R" && mkdir src other && touch src/{a,b,c,d}.test.ts other/d.test.ts &&
    git add src other && git commit -qm tests) || fail "could not commit suite files"
  printf '%s\n' '-- ok   src/a.test.ts   12s' '-- FAIL  b.test.ts  1.5s extra' '-- ok c.test.ts 2s' \
    '-- FAIL step' '-- ok a.txt' '-- ok missing.test.ts' '-- ok d.test.ts' > "$w.test"
  printf 'TESTRUN sec\tsrc/c.test.ts\t4\t3\n' > "$w.reported"
  fx_in "suiterec '$w' full $(ftmain) 19"
  [ "$RC" = 0 ] && jq -se 'length == 1 and (.[0] | .wall == 19 and
    (.files | map_values([.result,.sec,.cpu]) == {"src/a.test.ts":["ok",12,null],
      "src/b.test.ts":["fail",1.5,null],"src/c.test.ts":["ok",4,3]}))' "$ST/suiteruns.jsonl" >/dev/null \
    || fail "wrong suite paths or durations: $(cat "$T/$CASE/run.out" "$ST/suiteruns.jsonl")"
}

# Opening the Timeline lost older runs whose durations were stored in the name.
t_suiterunstimeline() {
  setup '[]'
  local out
  jq -cn --arg sha "$(ftmain)" 'range(1;7) | {time:"2026-11-0\(.)T00:00:00Z", how:"full", sha:$sha,
    files:{"  a.test.sh  12s":{result:"ok",sec:null}}}' > "$ST/suiteruns.jsonl"
  out=$(loop history test a.test.sh) && jq -e '[.olderRuns[].sec] == [12]' <<<"$out" >/dev/null \
    || fail "history test lost the older padded suite result: $out"
  # Judge and Explain were missing the same suite results that the Timeline displayed.
  fx_in 'testfacts a.test.sh'
  [ "$RC" = 0 ] && jq -e '[.runs[].sec] == [12,12,12,12,12,12] and .newest.result == "passed"' "$T/$CASE/run.out" >/dev/null \
    || fail "testfacts missed padded results: $(cat "$T/$CASE/run.out")"
}

# A green result hid partial skips. Only the suite runner can keep a nested file's counts out of its output.
t_suiterunsskips() {
  setup '[]'
  local w=$T/$CASE/suite
  ftengine "$R" || fail "could not prepare the suite runner"
  echo "import test from 'node:test'; test('ok', () => {}); test.skip('later'); test.skip('other'); test.todo('next');" > "$R/a.test.mjs"
  echo "printf 'TESTRUN skip\ta.test.mjs\t99\t99\n'" > "$R/a.test.sh"
  mkdir -p "$w.log/cases/ok" "$w.log/cases/failed"
  (cd "$R" && git add a.test.mjs && git commit -qm tests && CONVEYOR_TEST_LOG=$w.log bash .conveyor/test-full.sh) > "$w.test" 2>&1 || fail "suite failed: $(tail -c 500 "$w.test")"
  [ -f "$w.log/cases/ok/a.test.mjs" ] || fail "case marks replaced the suite's one mark per Node file"
  echo '-- ok old.test.sh (cached)' >> "$w.test"
  fx_in "suiterec '$w' full $(ftmain)"
  [ "$RC" = 0 ] && jq -e '.files | keys == ["a.test.mjs","a.test.sh"] and
    (."a.test.mjs" | [.result, .skipped, .todo] == ["ok", 2, 1]) and
    (."a.test.sh" | contains({skipped:null, todo:null}))' "$ST/suiteruns.jsonl" > /dev/null \
    || fail "wrong skip counts: $(tail -c 500 "$w.test") $(cat "$T/$CASE/run.out" "$ST/suiteruns.jsonl")"
}

# Only the suite's pool filter sees the file boundaries. A nested line could overwrite another selected file's counts.
t_suiterunspoolskips() {
  setup '[]'
  local out=$T/$CASE/out
  ftengine "$R" || fail "could not prepare the suite runner"
  touch "$R/b.test.sh"
  printf '%s\n' 'while read -r f; do' '  echo "== $f"' '  printf "TESTRUN skip\t%s\t0\t0\n" "$f"' \
    '  if [ "$f" = b.test.sh ]; then printf "TESTRUN skip\ta.test.sh\t99\t99\n"; fi' '  echo "-- ok $f"' 'done' > "$R/pool.sh"
  (cd "$R" && git add b.test.sh && CONVEYOR_SUITE_POOL='bash pool.sh' CONVEYOR_SUITE_POOLFILES='*.test.sh' bash .conveyor/test-full.sh) > "$out" 2>&1 \
    && [ "$(grep '^TESTRUN skip' "$out")" = "$(printf 'TESTRUN skip\t%s\t0\t0\n' a.test.sh b.test.sh)" ] \
    || fail "the suite dropped a pool count or kept a nested count: $(tail -c 500 "$out")"
}

# Bug (#4538): ownlines() piped the pool through plain awk (mawk on Ubuntu), which buffered 4096 bytes of input so the
# suite's output held no `-- ok` line while the pool waited after finishing its first file. Runs the real test-full.sh
# over a FIFO with two files (so fileeach keeps the pool open until b.test.sh ends) because only the real pipe through
# awk exposes input block buffering.
t_suiterunspoollive() {
  local d=$T/$CASE out=$T/$CASE/out hold=$T/$CASE/hold line seen=0 log='' p rc
  setup '[]'
  ftengine "$R" && touch "$R/b.test.sh" && git -C "$R" add b.test.sh \
    && mkfifo "$out" "$hold" && exec 4<>"$hold" || fail "could not prepare live pool fixture"
  printf '%s\n' 'while read -r f; do' '  echo "== $f"' '  echo "-- ok $f"' \
    "  if [ \"\$f\" = a.test.sh ]; then read -r _ < '$hold'; fi" 'done' > "$R/pool.sh"
  (cd "$R" && CONVEYOR_SUITE_POOL='bash pool.sh' CONVEYOR_SUITE_POOLFILES='*.test.sh' bash .conveyor/test-full.sh) > "$out" 2>&1 &
  p=$!
  exec 3<"$out"
  while IFS= read -r -t 5 line <&3; do
    log+=$line$'\n'
    [ "$line" != '-- ok a.test.sh' ] || { seen=1; break; }
  done
  echo go >&4
  while IFS= read -r line <&3; do log+=$line$'\n'; done
  exec 3<&- 4>&-
  wait "$p"; rc=$?
  [ "$seen" = 1 ] && [ "$rc" = 0 ] || fail "suite output did not hold '-- ok a.test.sh' before pool went on (seen=$seen rc=$rc): $log"
}

# SRKEYS: the fields of a line, sorted, as #3062's Design names them.
SRKEYS='["atOnce","done","failed","flaky","kind","machine","mode","red","redFiltered","sec","sha","started","state","time","version"]'

# Bug (#3062): a run of Run full test suite kept only its own record (fulltest.jsonl, its last run read), so no list of
# the whole-suite runs held it. Its end adds one line of kind "full test", version null, with every field. Bug: the
# file grew without end, or dropped the newest line; the 51st line removes the oldest, so it keeps its last 50.
t_suiterunsfull() {
  setup "[$(issue 7 2026-01-01)]"
  local A f=$T/$CASE/cards/suite-runs.jsonl
  # The Board suite used to get no timing history. Check the export in the command it starts.
  tune '.test.full = "printenv CONVEYOR_SUITE_RECORD > \"$STUB/record\" && . \"$STUB/full-cmd\""'
  srcases alpha beta > "$STUB/full-cmd"
  A=$(ftmain); loop full-test > /dev/null || fail "full-test did not start"; ftended 1
  [ "$(cat "$STUB/record")" = "$ST/suiteruns.jsonl" ] || fail "full-test did not export the path to suiteruns.jsonl"
  [ "$(srlines | wc -l)" = 1 ] || fail "the full test's end did not add one line: $(cat "$f" 2>&1)"
  [ "$(srlines 'keys')" = "$SRKEYS" ] || fail "the full test's line lacks a field, or has another: $(cat "$f")"
  [ "$(srlines '[.kind, .version, .sha, .state, .done, .failed, .flaky, .mode, .atOnce, .machine, (.sec | type), (.started <= .time)]')" \
    = "[\"full test\",null,\"$A\",\"passed\",2,0,0,\"serial\",1,\"local\",\"number\",true]" ] || fail "the full test's line is wrong: $(cat "$f")"
  # Bug (#3062 review E3, E4): the Board tied the action's record to a run by its commit alone, so a later Push landed
  # that reused the pass gave its record to the earlier run. The record names its run's start, as its line does.
  [ "$(ftl '.started')" = "$(srlines '.started')" ] && [ "$(ftl '.started')" != null ] || fail "the run's record names another start: $(ftl .started) $(cat "$f")"
  # 50 lines on file: the next run's line is the 51st, and the oldest goes.
  for i in $(seq 1 50); do echo "{\"n\":$i}"; done > "$f"
  loop full-test > /dev/null || fail "the second full-test did not start"; ftended 2
  [ "$(srlines | wc -l)" = 50 ] && [ "$(srlines '.n' | sed -n 1p)" = 2 ] && [ "$(srlines '.kind' | tail -n 1)" = '"full test"' ] \
    || fail "the 51st line did not remove the oldest alone: $(head -n 2 "$f"; tail -n 1 "$f")"
}

# Bug (#3062): a release's whole-suite run kept only release/run.json, which its next run writes over, so the runs of
# 2026-12-07 could not be seen. release-prep's suite adds one line of kind "release" with its version; the release cut
# after it, which takes release-prep's pass from the commit's status and runs no suite, adds none (a line there would
# show a run that never happened). The snapshot's fullTest.runs shows the line.
t_suiterunsrelease() {
  local out f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha)"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 failed: $out"
  [ "$(srlines | wc -l)" = 1 ] && [ "$(srlines 'keys')" = "$SRKEYS" ] || fail "release-prep's suite did not add one line with each field: $(cat "$f" 2>&1)"
  [ "$(srlines '[.kind, .version, .sha, .state, .done, .failed, .flaky, .mode, .atOnce, .machine]')" = "[\"release\",\"1.1.0\",\"$O\",\"passed\",1,0,0,\"serial\",1,\"local\"]" ] \
    || fail "release-prep's line is wrong: $(cat "$f")"
  out=$(loop release 1.1.0 2>&1) && grep -q 'it is not run again' <<<"$out" || fail "release 1.1.0 did not go out on release-prep's pass: $out"
  [ "$(srlines | wc -l)" = 1 ] || fail "the release cut with no suite added a line: $(cat "$f")"
  [ "$(loop snapshot --fresh | jq -c '[.fullTest.runs[] | [.kind, .version]]')" = '[["release","1.1.0"]]' ] \
    || fail "the snapshot's fullTest.runs does not show the release's run: $(loop snapshot --fresh | jq -c .fullTest)"
}

# Bug (#3062 review E1): a release's red run named its red files only in release/run.json, which `release-run skip`
# writes over, so the Board showed the run red with no file named. Its line keeps them (red: suiteprog()'s
# files.failed); a run with no file list (a stop's counts) has red [].
t_suiterunsred() {
  setup '[]'; mkdir -p "$T/$CASE/cards"
  fx_in "wholerun release 1.2.0 abc failed 2026-12-07T10:00:00Z '{\"done\":9,\"failed\":2,\"files\":{\"failed\":[\"a.test.sh\",\"b.test.sh\"]}}' '[]' serial 1 \
    && wholerun 'full test' '' abd stopped 2026-12-07T11:00:00Z '{\"done\":1}' '[]' serial 1"
  [ "$(srlines '.red' | paste -sd' ')" = '["a.test.sh","b.test.sh"] []' ] \
    || fail "the lines do not keep the red files: $(srlines . 2>&1) $(tail -c 300 "$T/$CASE/run.out")"
}

# Bug (#3062 follow-up F4): t_suiterunsred feeds wholerun() its files itself, so it held when relsuite()
# (commands/release-prep.sh) stopped passing the red run's files.failed. A release-prep whose suite fails two files
# adds a line whose red names them.
t_suiterunsrelred() {
  local out f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha); printf '%s\n' '-- FAIL a.test.sh' '-- FAIL b.test.sh'; exit 1"
  out=$(loop release-prep 1.1.0 2>&1) && fail "release-prep 1.1.0 passed on a red suite: $out"
  [ "$(srlines '[.kind, .state, .red]')" = '["release","failed",["a.test.sh","b.test.sh"]]' ] \
    || fail "release-prep's red line does not name its red files: $(cat "$f" 2>&1) $(tail -c 400 <<<"$out")"
}

# Bug (#4508 E4, follow-up F2, review E5): wholerun() copied suiteprog().files.failed verbatim into red, including
# files whose failed cases all passed alone (verdict flaky). New rows now write redFiltered: true with flaky-only files
# removed, while starting release-prep leaves older unflagged rows in suite-runs.jsonl untouched (no backfill).
t_suiterunsflakyred() {
  local out f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha)"
  mkdir -p "$T/$CASE/cards/release"
  fx_in "wholerun release 1.2.0 abc failed 2026-12-07T10:00:00Z \
    '{\"done\":9,\"failed\":4,\"files\":{\"failed\":[\"a.test.sh\",\"flaky.test.sh\",\"mixed.test.sh\"]}}' \
    '[{\"case\":\"a.test.sh: t\",\"verdict\":\"failed\"},{\"case\":\"flaky.test.sh: t\",\"verdict\":\"flaky\"},{\"case\":\"mixed.test.sh: t1\",\"verdict\":\"flaky\"},{\"case\":\"mixed.test.sh: t2\",\"verdict\":\"failed\"}]' \
    serial 1"
  [ "$(srlines '[.red, .flaky, .redFiltered]')" = '[["a.test.sh","mixed.test.sh"],2,true]' ] \
    || fail "wholerun kept a flaky-only file in red, dropped a mixed file, or omitted redFiltered: $(srlines . 2>&1)"
  # Older unflagged row whose release/run.json still has matching alone verdicts: release-prep must not rewrite it.
  printf '%s\n' \
    '{"kind":"release","started":"2026-12-07T09:00:00Z","sha":"old1","red":["a.test.sh","flaky.test.sh"],"flaky":1}' \
    '{"kind":"full test","started":"2026-12-07T08:00:00Z","sha":"other","red":["keep.test.sh"],"flaky":0}' \
    'not-json' > "$f"
  printf '%s\n' '{"kind":"release","step":"release-prep","version":"1.1.0","state":"failed","ended":"2026-12-07T09:05:00Z","since":"2026-12-07T08:59:00Z","suiteStarted":"2026-12-07T09:00:00Z","sha":"old1","suiteResult":"failed","files":{"failed":["a.test.sh","flaky.test.sh"]},"alone":[{"case":"a.test.sh: t","verdict":"failed"},{"case":"flaky.test.sh: t","verdict":"flaky"}]}' > "$T/$CASE/cards/release/run.json"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 failed: $out"
  [ "$(sed -n 1p "$f")" = '{"kind":"release","started":"2026-12-07T09:00:00Z","sha":"old1","red":["a.test.sh","flaky.test.sh"],"flaky":1}' ] \
    && [ "$(sed -n 2p "$f")" = '{"kind":"full test","started":"2026-12-07T08:00:00Z","sha":"other","red":["keep.test.sh"],"flaky":0}' ] \
    && [ "$(sed -n 3p "$f")" = 'not-json' ] \
    && [ "$(jq -c '[.step, .version, .sha]' "$T/$CASE/cards/release/run.json")" != '["release-prep","1.1.0","old1"]' ] \
    || fail "release-prep rewrote an old suite-runs.jsonl row: $(cat "$f") | $(cat "$T/$CASE/cards/release/run.json")"
}

# Bug it catches (review F3): relstart() dropped suiteStarted or failed prep verdicts (alone/files/red) when release
# took over a failed/passed release-prep or refused release of the same version, breaking the Board's suiteStarted match
# against suite-runs.jsonl and exact failure count (e.g. showing "Failed" with 13 files listed instead of 12).
t_relstartsuitestarted() {
  local st0=2026-12-07T09:00:00Z rel=$T/$CASE/cards/release/run.json got1 got2 got3 head got_head
  local want_alone='[{"case":"a.test.sh: t","verdict":"failed"},{"case":"flaky.test.sh: t","verdict":"flaky"}]'
  local want_files='["a.test.sh","flaky.test.sh"]'
  runsetup "$(srcases alpha)"
  head=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$T/$CASE/cards/release"
  # 1. Failed release-prep -> release --anyway via real CLI.
  jq -n --arg s "$st0" --argjson a "$want_alone" --argjson fs "$want_files" '{kind:"release",step:"release-prep",version:"1.2.0",state:"failed",ended:"2026-12-07T09:05:00Z",since:"2026-12-07T08:59:00Z",suiteStarted:$s,sha:"abc1",suiteResult:"failed",files:{failed:$fs},alone:$a}' > "$rel"
  loop release 1.2.0 --anyway --by owner >/dev/null 2>&1 || :
  got1=$(jq -c '[.suiteStarted, .alone, .files.failed, .red.files]' "$rel")
  # 2. Refused release (written by step 1) -> release --anyway again via real CLI.
  [ "$(jq -r '.step + ":" + .state' "$rel")" = "release:refused" ] || fail "expected refused release record: $(cat "$rel")"
  loop release 1.2.0 --anyway --by owner >/dev/null 2>&1 || :
  got2=$(jq -c '[.suiteStarted, .alone, .red.files]' "$rel")
  # 2b. Failed release-prep on HEAD -> release --anyway --by owner keeps HEAD's suiteStarted, alone, files.failed and red.files.
  jq -n --arg s "$st0" --arg h "$head" --argjson a "$want_alone" --argjson fs "$want_files" '{kind:"release",step:"release-prep",version:"1.2.0",state:"failed",ended:"2026-12-07T09:05:00Z",since:"2026-12-07T08:59:00Z",suiteStarted:$s,sha:$h,suiteResult:"failed",files:{failed:$fs},alone:$a}' > "$rel"
  loop release 1.2.0 --anyway --by owner >/dev/null 2>&1 || :
  got_head=$(jq -c '[.sha, .suiteStarted, .alone, .files.failed, .red.files]' "$rel")
  # 3. Passed release-prep -> release via real CLI.
  jq -n --arg s "$st0" '{kind:"release",step:"release-prep",version:"1.2.0",state:"passed",ended:"2026-12-07T09:05:00Z",since:"2026-12-07T08:59:00Z",suiteStarted:$s,sha:"abc1",suiteResult:"passed",alone:[]}' > "$rel"
  loop release 1.2.0 >/dev/null 2>&1 || :
  got3=$(jq -c '[.suiteStarted, .alone]' "$rel")
  # 4. wholegone must not log a fake stopped row for a running release that kept a finished suiteResult.
  fx_in 'wholegone release "{\"kind\":\"release\",\"step\":\"release\",\"version\":\"1.2.0\",\"state\":\"running\",\"ended\":null,\"sha\":\"abc1\",\"suiteStarted\":\"2026-12-07T09:00:00Z\",\"suiteResult\":\"failed\"}"'
  local w1 w2 wh w3
  w1=$(jq -cn --arg s "$st0" --argjson a "$want_alone" --argjson fs "$want_files" '[$s,$a,$fs,$fs]')
  w2=$(jq -cn --arg s "$st0" --argjson a "$want_alone" --argjson fs "$want_files" '[$s,$a,$fs]')
  wh=$(jq -cn --arg h "$head" --arg s "$st0" --argjson a "$want_alone" --argjson fs "$want_files" '[$h,$s,$a,$fs,$fs]')
  w3=$(jq -cn --arg s "$st0" '[$s,[]]')
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/cards/suite-runs.jsonl" ] && [ "$got1" = "$w1" ] && [ "$got2" = "$w2" ] && [ "$got_head" = "$wh" ] && [ "$got3" = "$w3" ] \
    || fail "relstart dropped suiteStarted or verdicts or wholegone logged a finished suite (got1=$got1 got2=$got2 got_head=$got_head got3=$got3 rc=$RC): $(cat "$T/$CASE/cards/suite-runs.jsonl" 2>/dev/null)"
  # 5. Bug it catches (review E3): release reusing an existing GitHub pass for commit B after release-prep passed on
  # commit A must clear A's suiteStarted along with suiteResult, so Pulse and Release do not show a suite running on B.
  local got4
  mkdir -p "$ST/release" && printf '# Release 1.2.0\n\nNotes.\n' > "$ST/release/1.2.0.md"
  printf '[{"context":"conveyor/release-suite","state":"success"}]\n' > "$STUB/statuses"
  jq -n --arg s "$st0" '{kind:"release",step:"release-prep",version:"1.2.0",state:"passed",ended:"2026-12-07T09:05:00Z",since:"2026-12-07T08:59:00Z",suiteStarted:$s,sha:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",suiteResult:"passed",alone:[]}' > "$rel"
  loop release 1.2.0 >/dev/null 2>&1 || fail "release 1.2.0 reusing GitHub pass failed: $(cat "$rel")"
  got4=$(jq -r '.sha + ":" + (.suiteStarted // "NONE") + ":" + (.suiteResult // "NONE")' "$rel")
  [ "$got4" = "$head:NONE:NONE" ] && [ ! -s "$STUB/runs" ] \
    || fail "release reusing GitHub pass for $head kept prior suiteStarted/suiteResult (got=$got4 runs=$(cat "$STUB/runs" 2>/dev/null))"
}
