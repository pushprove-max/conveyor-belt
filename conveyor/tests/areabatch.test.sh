#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the grouping of failed cases by the area of their test file (lib/areabatch.sh), through the full test's
# fix issues (fullfix(), lib/fullfix.sh) and the flaky test issues (flakyfile(), lib/flaky.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh" # utcat()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pick.sh" # pickfn()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltestcases.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/loopstdb.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/packrunners.sh" # packcopy()

# Bug: a failed rerun without readable output was treated as proof of a code failure.
t_fullfixunknown() {
  setup '[]'
  fx_in 'fullalone() { echo failed; }
    CONVEYOR_SUITE_MODE=serial fulljudge "$STUB/isolated" HEAD suite '\''{"files":[{"file":"a.test","cases":[]}]}'\'''
  [ ! -e "$STUB/filed" ] && jq -e 'length == 1 and .[0].verdict == "unconfirmed" and (.[0].why | contains("could not read"))' "$T/$CASE/run.out" >/dev/null \
    || fail "a missing rerun log was judged as a code failure: $(cat "$T/$CASE/run.out")"
}

# Bug: filtering out an old case must still send a new case to the area's open issue.
t_fullfixcomment() {
  setup '[]'
  echo OPEN > "$STUB/state.7"
  echo '{"cases":[{"case":"a.test","area":"other","issue":7}]}' > "$ST/fulltest.jsonl"
  fx_in 'jq -cn '\''["a.test", "b.test"][] | {case: ., line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" &&
    fullfix HEAD "$STUB/fix"'
  [ ! -e "$STUB/filed" ] && grep -q "^7 --body" "$STUB/comments" && [ "$(grep "^Case: " "$STUB/comments")" = "Case: b.test" ] \
    || fail "the comment on issue 7 did not contain just the new case: $(cat "$T/$CASE/run.out")"
}

# Bug: an open issue or a Tests page card can already cover a case before the first full run.
t_fullfixcovered() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Fix a.test: one"')]"
  fx_in 'testcard b.test "Fix b.test" "Fix b.test: two" >/dev/null &&
    jq -cn '\''["a.test: one", "b.test: two", "a.test: ones"][] | {case: ., line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" &&
    fullfix HEAD "$STUB/fix"'
  jq -e 'map(select(.issue == 7 or .card != null) | .case) == ["a.test: one","b.test: two"]' "$T/$CASE/run.out" >/dev/null \
    && jq -se 'length == 1 and (.[0].body | [scan("(?m)^Case: (.*)$") | .[0]]) == ["a.test: ones"]' "$STUB/filed" >/dev/null \
    || fail "the judge duplicated an open fix or mistook a longer name for a covered case: $(cat "$T/$CASE/run.out")"
}

# Bug: after a push, no landing could be named, so six repeat failures got no issues.
t_fullpushedfix() {
  setup '[]'
  ftfailfiles 6 "expected 1, got 2"
  tune '.labels.areaPaths = {paths: {"n1.test":"area:a","n2.test":"area:a","n3.test":"area:a"}, other:"area:b"}'
  [ "$(ftmain)" = "$(ftorigin)" ] || fail "the test commit is ahead of origin"
  # Only successive full runs exercise the handoff from the first run record to the next judge.
  loopstdb full-test >/dev/null || fail "the first run did not start"
  ftended 1
  jq -se 'length == 2 and (map([.body | scan("(?m)^Case: (.*)$") | .[0]]) | sort) ==
    [["n1.test","n2.test","n3.test"],["n4.test","n5.test","n6.test"]]
    and all(.[]; .body | contains("It fails on the commit that is on GitHub. No landed card can be named as the cause."))' "$STUB/filed" >/dev/null \
    || fail "the six failures did not get one issue per area: $(ftl .cases)"
  echo OPEN > "$STUB/state"
  loopstdb full-test >/dev/null || fail "the second run did not start"
  ftended 2
  jq -se 'length == 2 and all(.[]; (.cases | length) == 6 and all(.cases[]; .verdict == "fix" and .runs == ["failed"]))
    and (.[0].cases | map(.issue)) == [100101,100101,100101,100102,100102,100102]
    and (.[1].cases | map(.issue)) == (.[0].cases | map(.issue)) and all(.[1].cases[]; .reused)' "$ST/fulltest.jsonl" >/dev/null \
    && [ "$(wc -l < "$STUB/filed")" -eq 2 ] && [ ! -s "$STUB/comments" ] || fail "the second run duplicated cases or lost their links: $(ftl .cases)"
}

# Bug: a single widespread failure can open more than five issues and hide the unfiled batches.
t_fullfixlimit() {
  setup '[]'
  ftfailfiles 60 "expected 1, got 2"
  # The full command writes the final log line and persists the judge's omitted cases.
  loopstdb full-test >/dev/null || fail "the run did not start"
  ftended 1
  [ "$(wc -l < "$STUB/filed")" -eq 5 ] && [ "$(grep -c ' alone$' "$STUB/fulls")" = 60 ] \
    && jq -e '([.cases[] | select(.issue != null)] | length) == 50 and
      ([.cases[] | select(.issue == null and .leftOutBatch == 1) | .case] | sort) == [range(51;61) | "n\(.).test"]' "$ST/fulltest.jsonl" >/dev/null \
    && [[ $(tail -n 1 "$ST/fulltest.jsonl.log") == *"1 batch left out"* ]] \
    || fail "the run did not file five batches and report the sixth: $(tail -n 2 "$ST/fulltest.jsonl.log")"
}

# Bug: an isolated rerun that hits a case timeout or never starts (exits 1) was judged as a code failure and filed.
t_fullfixnotrun() {
  setup '[]'
  fx_in 'fullalone() {
      mkdir -p "$1.testlog"
      case $3 in
        *slow*) printf "FAIL [slow]: timed out after 5 s (its file'\''s # timeout: line); the case and its process group were stopped\n" > "$1.test" ;;
        *) printf "== b.test\n-- notrun b.test\n" > "$1.testlog/test-full.log"; printf "test-full: b.test did not start: no room\n" > "$1.test" ;;
      esac
      echo failed
    }
    CONVEYOR_SUITE_MODE=serial fulljudge "$STUB/isolated" HEAD suite '\''{"files":[{"file":"a.test","cases":[{"name":"slow","line":"x"}]},{"file":"b.test","cases":[]}]}'\'''
  [ ! -e "$STUB/filed" ] \
    && jq -e 'length == 2
      and (map(select(.case == "a.test: slow"))[0] | .verdict == "declined" and .runs == ["timeout"])
      and (map(select(.case == "b.test"))[0] | .verdict == "unconfirmed" and (.why | contains("did not start")))' "$T/$CASE/run.out" >/dev/null \
    || fail "timed-out or unstarted isolated reruns were judged as code failures: $(cat "$T/$CASE/run.out")"
}

# Bug: the judge missed open fixes filed with File this fix on the Tests page ("Fix <case> in <file>").
t_fullfixdebug() {
  setup "[$(issue 7 2026-01-01 | jq -c '.title = "Fix one in a.test" | .body = "A debug run of the case \"one\" of a.test (claude · opus · high) found this.\n\n## Done when\n- The case one fails no more."')]"
  fx_in 'testcard b.test "Fix two in b.test" "A debug run of the case \"two\" of b.test (claude · opus · high) found this." >/dev/null &&
    jq -cn '\''["a.test: one", "b.test: two", "a.test: ones"][] | {case: ., line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" &&
    fullfix HEAD "$STUB/fix"'
  jq -e 'map(select(.issue == 7 or .card != null) | .case) == ["a.test: one","b.test: two"]' "$T/$CASE/run.out" >/dev/null \
    && jq -se 'length == 1 and (.[0].body | [scan("(?m)^Case: (.*)$") | .[0]]) == ["a.test: ones"]' "$STUB/filed" >/dev/null \
    || fail "the judge duplicated a File this fix issue/card or matched a longer case name: $(cat "$T/$CASE/run.out")"
}

# Shared setup for isolated rerun cases that invoke the real .conveyor/test-full.sh and .conveyor/test-share.sh.
fx_fullrun_setup() { # <test file> <body of test file>
  setup '[]'
  packcopy .conveyor/test-full.sh .conveyor/test-share.sh conveyor/lib/portable.sh
  printf '%s\n' "$2" > "$R/$1" && git -C "$R" add -f "$1" && git -C "$R" commit -qm "add $1" || fail "could not commit $1"
  tune '.test.full = "bash .conveyor/test-full.sh"'
}

# Bug (F1): if share_take() fails on a shares lock timeout, share_run() exited 1 with no notrun marker, so
# fulljudge() treated the unstarted rerun as a code failure and filed an issue.
t_fullfixlockfail() {
  local d=$T/$CASE rf holdfd
  rf=$(type -P flock) || fail "flock is not available"
  fx_fullrun_setup a.test.sh 'exit 0'
  mkdir -p "$d/slots/shares" "$d/bin" "$XDG_CONFIG_HOME/conveyor" \
    && : > "$d/slots/shares/lock" \
    && printf '{"testSlots":1,"testSlotsDir":"%s/slots","testTmpMB":1,"testTmpWaitSec":0}\n' "$d" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/flock.args"\nargs=()\nwhile [ $# -gt 0 ]; do\n  if [ "$1" = -w ] && [ "${2:-}" = 60 ]; then args+=(-w 1); shift 2; else args+=("$1"); shift; fi\ndone\nexec "%s" "${args[@]}"\n' "$d" "$rf" > "$d/bin/flock" \
    && chmod +x "$d/bin/flock" \
    || fail "could not prepare the held shares lock"
  exec {holdfd}>> "$d/slots/shares/lock" && flock -xn "$holdfd" || { exec {holdfd}>&-; fail "could not hold shares lock"; }
  fx_in 'PATH="$T/$CASE/bin:$PATH" CONVEYOR_SUITE_MODE=serial fulljudge "$R" HEAD suite '\''{"files":[{"file":"a.test.sh","cases":[]}]}'\'''
  exec {holdfd}>&-
  [ ! -e "$STUB/filed" ] && grep -q '^-w 60 ' "$d/flock.args" \
    && grep -q 'the lock of the shares folder' "$R.test" \
    && jq -e 'length == 1 and .[0].verdict == "unconfirmed" and (.[0].why | contains("did not start"))' "$T/$CASE/run.out" >/dev/null \
    || fail "a rerun whose temp-share lock timed out was judged as a code failure: $(cat "$d/flock.args" "$T/$CASE/run.out" "$R.test" 2>&1)"
}

# Bug (F1): when the OS kills an isolated rerun process (exit > 128), test-full.sh turned that exit into 1, so
# fulljudge() treated the killed rerun as a code failure and filed an issue.
t_fullfixkilled() {
  fx_fullrun_setup kill.test.sh 'kill -9 $$'
  fx_in 'CONVEYOR_SUITE_MODE=serial fulljudge "$R" HEAD suite '\''{"files":[{"file":"kill.test.sh","cases":[]}]}'\'''
  [ ! -e "$STUB/filed" ] && jq -e 'length == 1 and .[0].runs == ["killed"] and .[0].verdict == "declined"' "$T/$CASE/run.out" >/dev/null \
    || fail "a killed isolated rerun was judged as a code failure: $(cat "$T/$CASE/run.out" "$R.test" 2>&1)"
}

# Bug (E1): node --test reports a SIGKILL'd test-file child in TAP YAML and exits 1 (not > 128), so fulljudge()
# treated the killed Board test rerun as a code failure and filed an issue. A normal process.exit(1) still files a fix.
t_fullfixkillednode() {
  fx_fullrun_setup kill.test.mjs 'import test from "node:test"; test("k", () => { process.kill(process.pid, "SIGKILL"); });'
  printf '%s\n' 'import test from "node:test"; test("f", () => { process.exit(1); });' > "$R/fail.test.mjs" \
    && git -C "$R" add -f fail.test.mjs && git -C "$R" commit -qm 'add fail.test.mjs' || fail "could not commit fail.test.mjs"
  fx_in 'CONVEYOR_SUITE_MODE=serial fulljudge "$R" HEAD suite '\''{"files":[{"file":"kill.test.mjs","cases":[]},{"file":"fail.test.mjs","cases":[]}]}'\'''
  jq -e 'length == 2
    and (map(select(.case == "kill.test.mjs"))[0] | .runs == ["killed"] and .verdict == "declined" and .issue == null)
    and (map(select(.case == "fail.test.mjs"))[0] | .runs == ["failed"] and .verdict == "fix" and .issue == 100101)' "$T/$CASE/run.out" >/dev/null \
    && jq -se 'length == 1 and (.[0].body | [scan("(?m)^Case: (.*)$") | .[0]]) == ["fail.test.mjs"]' "$STUB/filed" >/dev/null \
    || fail "a killed Node rerun was judged as a code failure, or process.exit(1) was treated as killed: $(cat "$T/$CASE/run.out" "$STUB/filed" "$R.test" 2>&1)"
}

# Bug (h02e8b8e37f13): if a Node rerun reports a failed subtest before its child is killed by a signal, Node's
# FileTest suppresses the file-level TAP record carrying the signal, so TAP parsing missed the kill and fulljudge()
# could file a fix. A subtest named after its file that throws a spoofed signal error must still file a fix.
# Also catches URL-fragment breakage when TMPDIR contains '#'.
t_fullfixkillednodeafterfail() {
  local td
  fx_fullrun_setup zfailkill.test.mjs $'import test from "node:test";\nimport assert from "node:assert/strict";\ntest("fails first", () => { assert.fail("boom"); });\ntest("killed later", async () => { await new Promise((r) => setTimeout(r, 200)); process.kill(process.pid, "SIGKILL"); });'
  printf '%s\n' 'import test from "node:test";' 'import { fileURLToPath } from "node:url";' \
    'test(fileURLToPath(import.meta.url), () => { throw Object.assign(new Error("fake"), { code: "ERR_TEST_FAILURE", exitCode: null, signal: "SIGKILL" }); });' > "$R/afake.test.mjs" \
    && git -C "$R" add -f afake.test.mjs && git -C "$R" commit -qm 'add afake.test.mjs' || fail "could not commit afake.test.mjs"
  td=$(mktemp -d /tmp/conveyor#sig.XXXXXX) || fail "could not create temp dir containing #"
  fx_in "TMPDIR='$td' CONVEYOR_SUITE_MODE=serial fulljudge \"\$R\" HEAD suite '{\"files\":[{\"file\":\"afake.test.mjs\",\"cases\":[]},{\"file\":\"zfailkill.test.mjs\",\"cases\":[]}]}'"
  rm -rf "$td"
  grep -q 'fails first' "$R.test" \
    && jq -e 'length == 2
      and (map(select(.case == "zfailkill.test.mjs"))[0] | .runs == ["killed"] and .verdict == "declined" and .issue == null)
      and (map(select(.case == "afake.test.mjs"))[0] | .runs == ["failed"] and .verdict == "fix" and .issue == 100101)' "$T/$CASE/run.out" >/dev/null \
    && jq -se 'length == 1 and (.[0].body | [scan("(?m)^Case: (.*)$") | .[0]]) == ["afake.test.mjs"]' "$STUB/filed" >/dev/null \
    || fail "a Node rerun killed after a failed subtest filed a fix, or a spoofed subtest error was treated as killed: $(cat "$T/$CASE/run.out" "$STUB/filed" "$R.test" 2>&1)"
}

# Bug (F2): with control start held, an issue filed by File this fix (testissue()) is held in control.json (not handHeld)
# and dropped by fullopen(), so fullfix() duplicated it. An explicit control hold (handHeld) or a held Optimize issue
# filed by testissue() must still be dropped.
t_fullfixdebugheld() {
  setup '[]'
  touch "$R/a.test" "$R/b.test" && git -C "$R" add a.test b.test && git -C "$R" commit -qm 'add a.test and b.test' || fail "could not commit a.test and b.test"
  : > "$STUB/list-filed"
  loop control start held >/dev/null || fail "could not set start held"
  fx_in 'testissue a.test "Fix one in a.test" $'\''A debug run of the case "one" of a.test (claude · opus · high) found this.\n\n## Done when\n- The case one fails no more.'\'' >/dev/null 2>"$STUB/ta.err" || exit 1
    testissue b.test "Optimize the test file b.test" $'\''Optimize this slow test file.\n\n## Done when\n- The file runs faster.'\'' >/dev/null 2>>"$STUB/ta.err" || exit 1
    jq -cn '\''["a.test: one", "b.test"][] | {case: ., line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" &&
    fullfix HEAD "$STUB/fix"'
  grep -q 'is held, as new issues start held' "$STUB/ta.err" && [ "$(wc -l < "$STUB/filed")" -eq 3 ] \
    && jq -e '(map(select(.case == "a.test: one"))[0] | .issue == 100101 and .covered == true)
      and (map(select(.case == "b.test"))[0] | .issue == 100103 and .reused == false)' "$T/$CASE/run.out" >/dev/null \
    && jq -se '.[2].body | [scan("(?m)^Case: (.*)$") | .[0]] == ["b.test"]' "$STUB/filed" >/dev/null \
    || fail "a held File this fix was duplicated or a held Optimize issue suppressed a failing file: $(cat "$STUB/ta.err" "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
  loop control hold 100101 >/dev/null || fail "could not manually hold #100101"
  fx_in 'jq -cn '\''{case: "a.test: one", line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" && fullfix HEAD "$STUB/fix"'
  [ "$(wc -l < "$STUB/filed")" -eq 4 ] && jq -e 'length == 1 and .[0].issue == 100104 and .[0].reused == false' "$T/$CASE/run.out" >/dev/null \
    || fail "an explicitly handHeld testissue() fix still suppressed a new issue: $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
  # Bug caught (P1): a held debug fix filed by a COLLABORATOR (not in startSeen, default startCollaborator) was
  # dropped by heldnew() in fullopen() and duplicated by fullfix().
  touch "$R/c.test" && git -C "$R" add c.test && git -C "$R" commit -qm 'add c.test' || fail "could not commit c.test"
  fx_in 'testissue c.test "Fix three in c.test" $'\''A debug run of the case "three" of c.test (claude · opus · high) found this.\n\n## Done when\n- The case three fails no more.'\'' >/dev/null 2>"$STUB/ta.err" || exit 1'
  local collab_n
  collab_n=$(tail -n 1 "$STUB/filed" | jq -r .number)
  jq -c --argjson n "$collab_n" 'if .number == $n then .authorAssociation = "COLLABORATOR" else . end' "$STUB/filed" > "$STUB/filed.new" \
    && mv "$STUB/filed.new" "$STUB/filed" || fail "could not mark #$collab_n as collaborator"
  fx_in 'jq -cn '\''{case: "c.test: three", line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" && fullfix HEAD "$STUB/fix"'
  jq -e --argjson n "$collab_n" 'length == 1 and .[0].issue == $n and .[0].covered == true' "$T/$CASE/run.out" >/dev/null \
    || fail "a held collaborator debug fix was duplicated by fullfix(): $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
  loop control hold "$collab_n" >/dev/null || fail "could not manually hold #$collab_n"
  fx_in 'jq -cn '\''{case: "c.test: three", line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" && fullfix HEAD "$STUB/fix"'
  jq -e --argjson n "$collab_n" 'length == 1 and .[0].issue != $n and .[0].reused == false' "$T/$CASE/run.out" >/dev/null \
    || fail "an explicitly handHeld collaborator debug fix still suppressed a new issue: $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
}

# Bug (F3): hascase() used hasname(), treating a space as a name boundary, so an open fix for a longer case name
# ("... 50 tasks going") falsely matched the shorter prefix case ("... 50 tasks") and skipped filing it.
t_fullfixprefix() {
  local short='dashboard-view.ct2-bench-4.test.mjs: No extras on any page, 7 arms on 50 tasks'
  local long='dashboard-view.ct2-bench-4.test.mjs: No extras on any page, 7 arms on 50 tasks going'
  setup "[$(issue 7 2026-01-01 | jq -c --arg l "$long" '.title = "Full test suite fails: 1 cases in other at 0123456789ab" | .body = "Case: \($l)\nFailure: x"')]"
  fx_in 'jq -cn --arg s "'"$short"'" --arg l "'"$long"'" '\''[$s, $l][] | {case: ., line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" &&
    fullfix HEAD "$STUB/fix"'
  jq -e --arg s "$short" --arg l "$long" '
      (map(select(.case == $l))[0] | .issue == 7 and .covered == true)
      and (map(select(.case == $s))[0] | .issue == 100101 and .reused == false)' "$T/$CASE/run.out" >/dev/null \
    && jq -se --arg s "$short" 'length == 1 and (.[0].body | [scan("(?m)^Case: (.*)$") | .[0]]) == [$s]' "$STUB/filed" >/dev/null \
    || fail "a longer open fix case name falsely covered a shorter prefix case: $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
}

# Bug: an outside contributor's issue (even in startSeen) or a held issue could suppress a fix and appear as its card.
t_fullfixoutsider() {
  setup "$(jq -cn '[{number: 7, title: "Held", body: "Fix b.test: two", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "OWNER"},
    {number: 8, title: "Support", body: "Seen a.test: one fail on my laptop", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"}]')"
  loop control hold 7 >/dev/null && jq -c '.startSeen += [8]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control fixture failed"
  fx_in 'jq -cn '\''["a.test: one", "b.test: two"][] | {case: ., line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" &&
    fullfix HEAD "$STUB/fix"'
  jq -se 'length == 1 and (.[0].body | [scan("(?m)^Case: (.*)$") | .[0]]) == ["a.test: one","b.test: two"]' "$STUB/filed" >/dev/null \
    || fail "a held or outsider issue suppressed a fix: $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
}

# Bug: fullopen() trusted live edited titles/bodies, ignored changed flags, kept released issues with no saved title, or dropped released issues held by askhold() (F1, E1, E3, E10, E11).
t_fullfixreleasededit() {
  setup "$(jq -cn '[
    {number: 8, title: "Support 8", body: "Fix a.test: one", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"},
    {number: 9, title: "Support 9", body: "Fix b.test: two", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"},
    {number: 10, title: "Support 10", body: "Fix c.test: three", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"},
    {number: 11, title: "Support 11", body: "Fix d.test: four", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"},
    {number: 12, title: "Support 12", body: "Fix e.test: five", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"},
    {number: 13, title: "Fix f.test: six", body: "Original support body", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"},
    {number: 14, title: "Support 14", body: "Fix g.test: seven", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"}]')"
  fx_in 'mkdir -p "$RELBODIES"
    printf "Original support body" > "$RELBODIES/8.md" && printf "Support 8" > "$RELBODIES/8.title"
    printf "Fix b.test: two" > "$RELBODIES/9.md" && printf "Support 9" > "$RELBODIES/9.title"
    printf "Fix c.test: three" > "$RELBODIES/10.md" && printf "Support 10" > "$RELBODIES/10.title"
    printf "Fix e.test: five" > "$RELBODIES/12.md" && printf "Support 12" > "$RELBODIES/12.title"
    printf "Original support body" > "$RELBODIES/13.md" && printf "Support 13" > "$RELBODIES/13.title"
    printf "Fix g.test: seven" > "$RELBODIES/14.md"
    s8=$(p_sha256 < "$RELBODIES/8.md"); s9=$(p_sha256 < "$RELBODIES/9.md")
    s10=$(p_sha256 < "$RELBODIES/10.md"); s12=$(p_sha256 < "$RELBODIES/12.md")
    s13=$(p_sha256 < "$RELBODIES/13.md"); s14=$(p_sha256 < "$RELBODIES/14.md")
    jq -c --arg s8 "$s8" --arg s9 "$s9" --arg s10 "$s10" --arg s12 "$s12" --arg s13 "$s13" --arg s14 "$s14" \
      '\''.released = {
        "8": {at: "2026-01-02T00:00:00Z", sum: $s8},
        "9": {at: "2026-01-02T00:00:00Z", sum: $s9, changed: "outsider"},
        "10": {at: "2026-01-02T00:00:00Z", sum: $s10},
        "11": "2026-01-02T00:00:00Z",
        "12": {at: "2026-01-02T00:00:00Z", sum: $s12},
        "13": {at: "2026-01-02T00:00:00Z", sum: $s13},
        "14": {at: "2026-01-02T00:00:00Z", sum: $s14}}'\'' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
    locked askhold c-ask 10 >/dev/null || exit 1
    jq -cn '\''["a.test: one","b.test: two","c.test: three","d.test: four","e.test: five","f.test: six","g.test: seven"][] | {case: ., line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix"
    fullfix HEAD "$STUB/fix" 2>"$STUB/err"'
  jq -se 'length == 1 and (.[0].body | [scan("(?m)^Case: (.*)$") | .[0]]) == ["a.test: one","b.test: two","d.test: four","f.test: six","g.test: seven"]' "$STUB/filed" >/dev/null \
    && jq -e '(map(select(.issue == 10) | .case) == ["c.test: three"]) and (map(select(.issue == 12) | .case) == ["e.test: five"])' "$T/$CASE/run.out" >/dev/null \
    && grep -q '#14' "$STUB/err" \
    || fail "an edited, changed, unverified, or titleless released issue suppressed a fix, #14 had no warning, or an unedited or question-held released issue (#10, #12) did not: $(cat "$T/$CASE/run.out" "$STUB/err" "$STUB/filed" 2>&1)"
}

# Bug: fullopen() read control.json twice, so `control hold` between eligibility and relfixtexts() let an edited released issue suppress a fix (E2, E7).
t_fullfixholdrace() {
  local pid rc=0 evp
  setup "$(jq -cn '[
    {number: 15, title: "Support 15", body: "Fix h.test: eight", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"}]')"
  fx_in 'mkdir -p "$RELBODIES"
    printf "Original support body" > "$RELBODIES/15.md" && printf "Support 15" > "$RELBODIES/15.title"
    s15=$(p_sha256 < "$RELBODIES/15.md")
    jq -c --arg s15 "$s15" '\''.released = {"15": {at: "2026-01-02T00:00:00Z", sum: $s15}}'\'' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"'
  [ "$RC" = 0 ] || fail "fixture setup failed: $(cat "$T/$CASE/run.out")"
  ev_open at && ev_open go || fail "race barrier setup failed"
  # Pause fullfix() after its first control read so the test runs the real `control hold 15` command from outside
  # before resuming; a second control read inside relfixtexts() would then see #15 unreleased and trust its live body.
  ( fx_in 'EV_FD=()
      eval "$(declare -f ctl | sed '\''1s/^ctl/_orig_ctl/'\'')"
      ctl() {
        local out; out=$(_orig_ctl "$@") || return $?
        if [ ! -e "$STUB/paused" ]; then
          : > "$STUB/paused"
          ev_signal at
          ev_wait go || return 1
        fi
        printf "%s\n" "$out"
      }
      jq -cn '\''{case: "h.test: eight", line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix"
      fullfix HEAD "$STUB/fix"'; exit "$RC" ) & pid=$!
  ev_wait at "$(loadlimit 10)" \
    || { kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fail "fullfix() did not pause after its control read: $(cat "$T/$CASE/run.out" 2>&1)"; }
  loop control hold 15 >/dev/null || { ev_signal go || :; wait "$pid" || :; fail "control hold 15 failed"; }
  ev_signal go || :
  wait "$pid" || rc=$?
  [ "$rc" = 0 ] && jq -e '.held | index(15) != null' "$ST/control.json" >/dev/null \
    && jq -se 'length == 1 and (.[0].body | [scan("(?m)^Case: (.*)$") | .[0]]) == ["h.test: eight"]' "$STUB/filed" >/dev/null \
    || fail "control hold after fullopen()'s control read let the edited body suppress a fix (rc=$rc): $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
}

# Bug: reltitle() read the saved title twice and returned 0 even when the second cat failed, so rehold() removing the
# saved title between reads let fullopen() and relbody() accept an empty title. Invariant: reltitle() reads
# $RELBODIES/<n>.title once and never returns 0 with an empty title when the real control hold + rehold() runs after
# that read.
t_reltitleonce() {
  local mode pid rc evp out
  setup "$(jq -cn '[
    {number: 16, title: "Live 16", body: "Fix i.test: nine", createdAt: "2026-01-01T00:00:00Z", labels: [], authorAssociation: "NONE"}]')"
  for mode in fullopen relbody; do
    rc=0
    rm -f "$STUB/paused" "$STUB/$mode.out" "$STUB/$mode.err"
    ( fx_load 'mkdir -p "$RELBODIES"
      printf "Fix i.test: nine" > "$RELBODIES/16.md" && printf "Support 16" > "$RELBODIES/16.title"
      s16=$(p_sha256 < "$RELBODIES/16.md")
      jq -c --arg s16 "$s16" '\''.held = [] | .released = {"16": {at: "2026-01-02T00:00:00Z", sum: $s16}}'\'' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"' ) > "$STUB/setup.out" 2>&1 \
      || fail "fixture setup failed for $mode: $(cat "$STUB/setup.out")"
    ev_open "at_$mode" && ev_open "go_$mode" || fail "race barrier setup failed for $mode"
    # Pause reltitle() right after its first read of 16.title so the parent runs the real `control hold 16` and
    # `rehold "[]"` before resuming.
    ( fx_load 'EV_FD=()
        cat() {
          local a out rc=0
          out=$(command cat "$@") || rc=$?
          if [ ! -e "$STUB/paused" ]; then
            for a in "$@"; do
              case $a in "$RELBODIES/16.title")
                : > "$STUB/paused"
                ev_signal "at_'"$mode"'"
                ev_wait "go_'"$mode"'" || return 1 ;;
              esac
            done
          fi
          printf "%s" "$out"
          return "$rc"
        }
        if [ "'"$mode"'" = fullopen ]; then fullopen >"$STUB/fullopen.out" 2>"$STUB/fullopen.err"
        else relbody 16 "$(ghissue 16)" >"$STUB/relbody.out" 2>"$STUB/relbody.err"; fi'; exit $? ) & pid=$!
    ev_wait "at_$mode" "$(loadlimit 10)" \
      || { kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fail "$mode did not pause after reading 16.title: $(cat "$STUB/$mode.err" 2>&1)"; }
    loop control hold 16 >/dev/null && ( fx_load 'rehold "[]"' ) >"$STUB/rehold.out" 2>&1 \
      || { ev_signal "go_$mode" || :; wait "$pid" || :; fail "control hold 16 or rehold failed for $mode: $(cat "$STUB/rehold.out" 2>&1)"; }
    [ ! -e "$ST/released-bodies/16.title" ] && [ ! -e "$ST/released-bodies/16.md" ] \
      || { ev_signal "go_$mode" || :; wait "$pid" || :; fail "rehold did not remove saved files of #16 for $mode: $(cat "$STUB/rehold.out" 2>&1)"; }
    ev_signal "go_$mode" || :
    wait "$pid" || rc=$?
    out=$(<"$STUB/$mode.out")
    if [ "$mode" = fullopen ]; then
      [ "$rc" = 0 ] && jq -e 'map(select(.number == 16) | .title) == ["Support 16"]' <<<"$out" >/dev/null \
        || fail "fullopen() accepted an empty or wrong title after rehold() removed 16.title (rc=$rc): $out $(cat "$STUB/fullopen.err" 2>&1)"
    else
      [ "$rc" = 0 ] && jq -e '.title == "Support 16"' <<<"$out" >/dev/null \
        || fail "relbody() accepted an empty or wrong title after rehold() removed 16.title (rc=$rc): $out $(cat "$STUB/relbody.err" 2>&1)"
    fi
  done
}

# Bug: release-prep reruns reclassified an engine case's own timeout (exit 1) as timeout with an outside-code reason (F2).
t_fullreleasetimeout() {
  setup '[]'
  fx_in 'relrec() { :; }; deps() { :; }
    fullalone() {
      mkdir -p "$1.testlog"
      printf "FAIL [slow]: timed out after 5 s (its file'\''s # timeout: line); the case and its process group were stopped\n" > "$1.test"
      echo failed
    }
    s=$(CONVEYOR_SUITE_MODE=serial fulljudge "$STUB/isolated" HEAD suite '\''{"files":[{"file":"a.test","cases":[{"name":"slow","line":"x"}]}]}'\'' "release 1.0.0") || exit 1
    p=$(SH_KIND=local CONVEYOR_SUITE_MODE=parallel CONVEYOR_SUITE_AT_ONCE=1 fulljudge "$STUB/isolated" HEAD suite '\''{"files":[{"file":"a.test","cases":[{"name":"slow","line":"x"}]}]}'\'' "release 1.0.0") || exit 1
    jq -cn --argjson s "$s" --argjson p "$p" '\''{serial: $s, parallel: $p}'\'''
  jq -e 'all(.serial, .parallel; length == 1 and .[0].verdict == "failed" and .[0].runs == ["failed"] and (.[0].why | contains("outside the code") | not) and (.[0].why | contains("timed out alone") | not))' "$T/$CASE/run.out" >/dev/null \
    || fail "release-prep rerun altered own-limit timeout result: $(cat "$T/$CASE/run.out")"
}

# Bug: an unpushed local commit with no landed card falsely claimed the failure happened on GitHub.
t_fullcauseunpushed() {
  setup '[]'
  echo local >> "$R/a.txt"; git -C "$R" commit -qam 'Local unpushed commit' || fail "commit failed"
  fx_in 'fullcause HEAD '\''{"files":[{"file":"a.test","cases":[]}]}'\'' '\''{"file":"a.test","case":null,"name":"a.test"}'\'''
  grep -qF 'unpushed commit with no landed card' "$T/$CASE/run.out" && ! grep -qF 'on the commit that is on GitHub' "$T/$CASE/run.out" \
    || fail "unpushed commit without a landed card was blamed on GitHub: $(cat "$T/$CASE/run.out")"
}

# Bug: reusing an older issue for a repeat failure made the judge send new cases to it instead of the newest filed issue.
t_fullfixnewest() {
  setup '[]'
  echo OPEN > "$STUB/state.100101"; echo OPEN > "$STUB/state.100102"
  jq -cn '{cases: (([range(1;11) | {case: "c\(.).test", area: "other", issue: 100101, reused: false}])
    + [{case: "c11.test", area: "other", issue: 100102, reused: false}])}' > "$ST/fulltest.jsonl"
  jq -cn '{cases: [{case: "c1.test", area: "other", issue: 100101, reused: true}]}' >> "$ST/fulltest.jsonl"
  fx_in 'jq -cn '\''{case: "c12.test", line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" &&
    fullfix HEAD "$STUB/fix"'
  [ ! -e "$STUB/filed" ] && grep -q '^100102 --body' "$STUB/comments" && ! grep -q '^100101 --body' "$STUB/comments" \
    || fail "new case was sent to the older reused issue instead of the newest filed issue: $(cat "$STUB/comments" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a bundle of one area must hold at most 10 cases, in the order fullfix() is given them. A grouping
# that put all 11 cases of the area other in one issue, lost the eleventh, or did not keep that order files other
# issues than fullfix() filed before the grouping moved to lib/areabatch.sh.
t_fullfixbatch() {
  setup '[]'
  fx_in 'for i in $(seq -w 1 11); do jq -cn --arg c "c$i.test: breaks" '\''{case: $c, line: "x", runs: ["failed"], cause: "c"}'\''; done > "$STUB/fix" && fullfix 0123456789abcdef "$STUB/fix"'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["Full test suite fails: 10 cases in other at 0123456789ab","Full test suite fails: 1 cases in other at 0123456789ab"]' ] \
    && [ "$(jq -sc 'map([.body | scan("(?m)^Case: (c[0-9]+)") | .[0]] | join(","))' "$STUB/filed")" = '["c01,c02,c03,c04,c05,c06,c07,c08,c09,c10","c11"]' ] \
    && [ "$(jq -c 'map(.issue) | unique' "$T/$CASE/run.out")" = '[100101,100102]' ] \
    || fail "11 failed cases of the area other did not go to 2 issues of 10 and 1 in their order (rc $RC): $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
}

# Bug it catches: flakyfile() (lib/flaky.sh) filed one issue for each flaky case, so a second flaky case of an area
# whose flaky issue (#9) is open got an issue of its own. It must go on #9: a comment with its entries, a Done-when
# line for it in #9's body, and its filed item on #9 with its area, so card test steps keep it off; no issue filed.
# The line goes at the end of the Done when section, before the heading after it (#9's Notes): appended to the body,
# it landed under Notes, out of the section the Done-when readers take (dwsect, lib/slices.sh).
t_flakybundle() {
  setup '[]'
  local c='b.test.sh: two' e
  e=$(utcat "$((EPOCHSECONDS - 60))")
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.\n\n## Done when\n- The case fails no more.\n\n## Notes\nSee the logs.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/filed")" = 1 ] || fail "the second flaky case of the area other got an issue of its own: $(cat "$STUB/filed")"
  grep -qF "9 --body The test case \`$c\` of the area other" "$STUB/comments" 2>/dev/null && grep -qxF -- "- $e s1" "$STUB/comments" && grep -qE -- '^- [0-9TZ:-]+ s3: failed, then passed$' "$STUB/comments" \
    || fail "#9 got no comment with the case and its entries: $(cat "$STUB/comments" 2>&1)"
  [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n## Done when\n- The case fails no more.\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.\n\n## Notes\nSee the logs.' ] \
    || fail "#9's body did not get the case's Done-when line: $(jq -r .body "$STUB/filed")"
  [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[{"case":"b.test.sh: two","issue":9,"area":"other"}]' ] \
    || fail "the record does not keep the case on #9 with its area: $(cat "$ST/flaky.json")"
}

# Bug it catches: flakyfile() (lib/flaky.sh) looked only at the area's newest filed issue, and only at items that keep
# an area. #9, open with room, was filed before items kept an area (no area); #12, newer and of the same area, is
# closed. The new case must go on #9, and #9's item gets its area; no issue filed.
# Bug it catches too: a push's item (#7, the pre-push issue, open and newest; it has a time and no area) was given an
# area, so the case went on the pre-push issue. It stays as it was, and #7 gets no comment.
t_flakybundleold() {
  setup '[]'
  local c='b.test.sh: two' e
  e=$(utcat "$((EPOCHSECONDS - 60))")
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9}, {case: "d.test.sh: four", issue: 12, area: "other"}, {case: "c.test.sh", issue: 7, time: $t}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" && echo CLOSED > "$STUB/state.12" && echo OPEN > "$STUB/state.7" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/filed")" = 1 ] && grep -qF "9 --body The test case \`$c\` of the area other" "$STUB/comments" 2>/dev/null \
    || fail "the case did not go on #9, the open older issue of the area other (comments: $(cat "$STUB/comments" 2>&1)): $(cat "$STUB/filed")"
  [ "$(jq -c '[.filed[] | select(.issue == 9)] | sort_by(.case)' "$ST/flaky.json")" = '[{"case":"a.test.sh: one","issue":9,"area":"other"},{"case":"b.test.sh: two","issue":9,"area":"other"}]' ] \
    || fail "the record does not keep both cases on #9 with their area: $(cat "$ST/flaky.json")"
  [ "$(jq -c '[.filed[] | select(.issue == 7) | keys]' "$ST/flaky.json")" = '[["case","issue","time"]]' ] && ! grep -q '^7 ' "$STUB/comments" \
    || fail "the pre-push issue #7 was taken as a bundle of the area other (comments: $(cat "$STUB/comments")): $(cat "$ST/flaky.json")"
}

# Bug it catches: flakybundle() (lib/flaky.sh) kept the case on #9 before #9's body got its Done-when line, so a body
# edit that GitHub's write path refused (gh_write) left the case on #9 with no Done-when line for good: later entries
# saw it filed on an open issue and did nothing. A refused edit keeps nothing and posts no comment; the next entry,
# once the edit goes through, adds the line, the comment and the item.
t_flakybundleedit() {
  setup '[]'
  local c='b.test.sh: two' e
  e=$(utcat "$((EPOCHSECONDS - 60))")
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.\n\n## Done when\n- The case fails no more.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  echo 'echo "refused: a private address" >&2; exit 1' > "$STUB/edit-cmd" # stub: a body edit the write path refuses
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" != 0 ] && [ ! -s "$STUB/comments" ] && [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[]' ] \
    || fail "a refused body edit of #9 still kept the case or posted a comment (rc $RC; comments: $(cat "$STUB/comments" 2>&1)): $(cat "$ST/flaky.json")"
  rm -f "$STUB/edit-cmd"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s4 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ "$RC" = 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n## Done when\n- The case fails no more.\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.' ] \
    && [ "$(grep -c "^9 --body The test case \`$c\`" "$STUB/comments")" = 1 ] \
    && [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[{"case":"b.test.sh: two","issue":9,"area":"other"}]' ] \
    || fail "the next entry did not add the case to #9 with its line, one comment and its item (rc $RC; comments: $(cat "$STUB/comments" 2>&1)): $(jq -r .body "$STUB/filed"; cat "$ST/flaky.json")"
}

# Bug it catches: flakyprune() (lib/flaky.sh) closed the open issue last filed for a case gone from main, so a bundle
# (#9) that still holds another case (a.test.sh, a whole file, never pruned) was closed and that case no longer kept
# off. #9 gets a comment that names the dropped case and stays open; the dropped case leaves the record.
t_flakyprunebundle() {
  setup '[]'
  jq -cn '{entries: [], filed: [{case: "a.test.sh", issue: 9, area: "other"}, {case: "gone.test.sh: x", issue: 9, area: "other"}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" || fail "the fixture could not be written"
  fx_in 'flakyprune'
  [ "$RC" = 0 ] || fail "flakyprune() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/closed" ] && grep -qF "9 --body Conveyor: the flaky-test record dropped the case \`gone.test.sh: x\`" "$STUB/comments" 2>/dev/null \
    || fail "#9, which still holds a.test.sh, was closed or got no comment (closed: $(cat "$STUB/closed" 2>&1); comments: $(cat "$STUB/comments" 2>&1)): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '.filed' "$ST/flaky.json")" = '[{"case":"a.test.sh","issue":9,"area":"other"}]' ] || fail "the record did not drop only the gone case: $(cat "$ST/flaky.json")"
}

# Self-heals entry h22eef41395c4. Bug it catches: flakyprune() dropped a case added to the bundle #9 (it holds
# a.test.sh too) but left the case's Done-when line in #9's body, so the builder was still asked to make the removed
# case reliable. The line goes; the other lines stay.
# Pruning must leave an identical line above the Done-when section alone.
t_flakyprunebundleline() {
  setup '[]'
  jq -cn '{entries: [], filed: [{case: "a.test.sh", issue: 9, area: "other"}, {case: "gone.test.sh: x", issue: 9, area: "other"}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh fails at random", body: "Fix it.\n- `gone.test.sh: x` fails no more for the cause found, and a case forces that cause.\n\n## Done when\n- The case fails no more.\n- `gone.test.sh: x` fails no more for the cause found, and a case forces that cause.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  fx_in 'flakyprune'
  [ "$RC" = 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n- `gone.test.sh: x` fails no more for the cause found, and a case forces that cause.\n\n## Done when\n- The case fails no more.' ] \
    || fail "#9 kept the Done-when line of the dropped case (rc $RC): $(jq -r .body "$STUB/filed"; cat "$T/$CASE/run.out")"
}

# Self-heals entry h53cbe434e58e. Bug it catches: flakybundle() found only a "## Done when" heading, though the card
# reads a "# Done when" one too (DWSECT, lib/issueform.sh): #9's section was missed, and a second section was added
# at the end, which the card does not read. The line goes at the end of #9's "# Done when" section.
# A duplicate in Notes must not suppress insertion, and an example heading must not trap it in code.
t_flakybundlehash() {
  setup '[]'
  local c='b.test.sh: two' e
  e=$(utcat "$((EPOCHSECONDS - 60))")
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.\n\n# Done when\n- The case fails no more.\n~~~\n## Example\n~~~\n\n## Notes\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ "$RC" = 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n# Done when\n- The case fails no more.\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.\n~~~\n## Example\n~~~\n\n## Notes\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.' ] \
    || fail "#9's \"# Done when\" section did not get the case's line (rc $RC): $(jq -r .body "$STUB/filed"; cat "$T/$CASE/run.out")"
}

# Self-heals entry h7d94d660679a. Bug it catches: flakybundle() wrote the case's Done-when line into #9's body, then
# the write path refused the comment (a note the privacy check refuses is in it at each ask), so the line stayed on #9
# with no filed item. The body is put back as it was, and the case is not on #9.
t_flakybundlecomment() {
  setup '[]'
  local c='b.test.sh: two' e
  e=$(utcat "$((EPOCHSECONDS - 60))")
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.\n\n## Done when\n- The case fails no more.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  echo 'echo "refused: a private address" >&2; exit 1' > "$STUB/comment-cmd" # stub: a comment the write path refuses
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ "$RC" != 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n## Done when\n- The case fails no more.' ] \
    && [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[]' ] \
    || fail "a refused comment left the case's line on #9, or the case on it (rc $RC): $(jq -r .body "$STUB/filed"; cat "$ST/flaky.json" "$T/$CASE/run.out")"
}

# Bug it catches: an area's flaky issue (#9) that holds 10 cases still took an eleventh. The eleventh gets a new issue
# titled "Flaky tests: <area>", and #9 gets no comment.
t_flakybundlefull() {
  setup '[]'
  local c='k.test.sh: eleven' e
  e=$(utcat "$((EPOCHSECONDS - 60))")
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [range(1; 11) | {case: "f\(.).test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -sc 'map(.title)' "$STUB/filed" 2>/dev/null)" = '["Flaky tests: other"]' ] && [ ! -s "$STUB/comments" ] \
    || fail "the eleventh flaky case of the area other did not get one new issue \"Flaky tests: other\" (comments: $(cat "$STUB/comments" 2>&1)): $(cat "$STUB/filed" 2>&1)"
  [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[{"case":"k.test.sh: eleven","issue":100101,"area":"other"}]' ] \
    || fail "the record does not keep the eleventh case on its new issue: $(cat "$ST/flaky.json")"
}

# Bug it catches: the lanes (cardkind(), lib/cardlanes.sh) knew only the title "Flaky test: ", so an issue "Flaky tests:
# <area>" was a plain issue to the loop's pick. With Card 1 held and Card 2 for test fixes only, the pick starts #6, the
# flaky issue of an area, on Card 2 as a test card; the older plain #5 waits.
t_flakybundlelane() {
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01 | jq -c '.title = "Flaky tests: area:engine/tests"'))"; : > "$ST/cards.jsonl"
  jq -c '.cap = 2 | .lanes = [[], ["test"]]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"
  LANESHELD='[1]' pickfn pick '' '' "$(cat "$STUB/issues.json")" > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  [ "$(st 'select(.step == "picked")' | jq -sc 'last | {issue, lane, cardKind}')" = '{"issue":6,"lane":2,"cardKind":"test"}' ] \
    || fail "Card 2 (test fixes) did not start #6 \"Flaky tests: area:engine/tests\" as a test card: $(st 'select(.step == "picked")') $(cat "$T/$CASE/err")"
}
