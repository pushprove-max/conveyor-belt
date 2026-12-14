#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the rule "Push when a card lands" (the control record's rules.push) and the Board's full test suite
# (the pack's test.full): Run full test suite, Push landed behind it, Push anyway, and how a red run is judged; and Push
# now, which pushes what landed with no run.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/flaky.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# Bugs this guards: a new install (a record that names no push rule) pushed every landing with nobody asked; with
# land only, the loop still pushed, so the owner could not hold main back from the remote; Push landed then did not
# take the landed commit to the remote.
t_landonly() {
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"
  # The record names no push rule, as a new install's: the default is land only.
  jq -c 'del(.rules.push)' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  loop run 1 > "$STUB/run.out" 2>&1 || fail "a run with land only ended in failure (a push it may not make counted as owed): $(cat "$STUB/run.out")"
  [ -n "$(st 'select(.issue == 7 and .step == "landed")')" ] || fail "the card did not land: $(cat "$STUB/run.out")"
  [ "$(ftorigin)" != "$(ftmain)" ] && [ -z "$(st 'select(.issue == 7 and (.step == "pushed" or .step == "push"))')" ] \
    || fail "with the push rule off by default, the landing was pushed: $(st 'select(.issue == 7)')"
  # The Board's count and cards of what landed and is not pushed come from the snapshot.
  [ "$(loop snapshot --fresh | jq -c '[.health.unpushed[] | .issue]')" = '[7]' ] || fail "the snapshot does not name the unpushed card: $(loop snapshot --fresh | jq -c .health.unpushed)"
  # Push landed (the Board's `full-test push`): its green run pushes the landed commit to the remote. The fixture's
  # pack is not setup's, so it is given the test.full setup writes into a new pack (t_setup checks that it does).
  tune '.test.full = "true"'; loop full-test push > /dev/null || fail "push landed did not start"; ftended 1
  [ "$(ftorigin)" = "$(ftmain)" ] && [ -n "$(st 'select(.issue == 7 and .step == "pushed")')" ] \
    || fail "Push landed did not take the landed commit to the remote: origin $(ftorigin), main $(ftmain), $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log" 2>&1)"
}

# Bugs this guards: Push landed pushed a commit its run did not test (main moved on during the run); a second press
# started a second run beside the first; a project with no full test suite was offered one.
t_fullpush() {
  setup "[$(issue 7 2026-01-01)]"
  local A B out s
  # No test.full: both are refused with the reason, and the snapshot says it.
  out=$(loop full-test 2>&1); [ $? = 2 ] && grep -q 'names no full test suite' <<<"$out" || fail "a full test with no test.full was not refused: $out"
  out=$(loop full-test push 2>&1); [ $? = 2 ] || fail "a push landed with no test.full was not refused: $out"
  [ "$(loop snapshot --fresh | jq -c '.fullTest | [.command, .why, .running, .last]')" = '[false,"the pack names no full test suite (test.full)",null,null]' ] \
    || fail "the snapshot does not say why there is no full test: $(loop snapshot --fresh | jq -c .fullTest)"
  out=$(loop full-test now 2>&1); [ $? = 2 ] && grep -q usage <<<"$out" || fail "a bad full-test argument was not refused: $out"
  tune '.test.full = ". \"$STUB/full-cmd\""'
  echo "$(wait_fn)"'; git rev-parse HEAD >> "$STUB/full-at"; wait_poll [ -e "$STUB/go" ]' > "$STUB/full-cmd"
  # A card lands, land only: one landed commit is unpushed.
  ftland; A=$(ftmain)
  # Run full test suite: it runs on main, and a second press while it runs is refused, starting nothing.
  out=$(loop full-test 2>&1) || fail "full-test did not start: $out"
  wait_until '[ -s "$STUB/full-at" ]' || fail "the full test suite did not start"
  out=$(loop full-test push 2>&1); [ $? = 2 ] && grep -q 'already running' <<<"$out" || fail "a second press during a run was not refused: $out"
  s=$(loop snapshot --fresh)
  [ "$(jq -c '.fullTest.running | [.how, .sha]' <<<"$s")" = "[\"run\",\"$A\"]" ] || fail "the snapshot does not show the run: $(jq -c .fullTest <<<"$s")"
  # Bug: the run is not shown as a release's suite is (/units, the Release panel), so the two kinds look different.
  [ "$(jq -c '[.suites[] | select(.kind == "full test") | [.state, .sha, .ended]]' <<<"$s")" = "[[\"running\",\"$A\",null]]" ] || fail "the snapshot's suites do not show the run: $(jq -c .suites <<<"$s")"
  : > "$STUB/go"; ftended 1
  [ "$(ftl '[.kind, .push, .state, .sha, .pushed]')" = "[\"run\",false,\"passed\",\"$A\",null]" ] && [ "$(ftorigin)" != "$A" ] && [ "$(wc -l < "$STUB/full-at")" = 1 ] \
    || fail "Run full test suite did not pass on main alone, or pushed: $(cat "$ST/fulltest.jsonl")"
  # Push landed: main moves on during the run; green, the push sends exactly the commit the run tested.
  rm "$STUB/go"; loop full-test push > /dev/null || fail "push landed did not start"
  wait_until '[ "$(wc -l < "$STUB/full-at")" = 2 ]' || fail "the push's full test did not start"
  echo later > "$R/c.txt"; git -C "$R" add c.txt; git -C "$R" commit -qm later; B=$(ftmain)
  : > "$STUB/go"; ftended 2
  [ "$(sed -n 2p "$STUB/full-at")" = "$A" ] && [ "$(ftorigin)" = "$A" ] && [ "$(ftl 'select(.push) | [.state, .sha, .pushed.ok]')" = "[\"passed\",\"$A\",true]" ] \
    || fail "Push landed did not push the commit its run tested, and only it: origin $(ftorigin), main $B, $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log")"
  [ -n "$(st 'select(.issue == 7 and .step == "pushed")')" ] || fail "the pushed card has no pushed line"
  # Nothing landed is unpushed now (main's later commit is no card's): a push is refused and runs nothing.
  out=$(loop full-test push 2>&1); [ $? = 2 ] && grep -q 'no landed commit' <<<"$out" && [ "$(ftlines)" = 2 ] || fail "a push with nothing landed to push was not refused: $out"
}

# The suite of t_fullred, a runner of five files that honours CONVEYOR_TEST_RERUN as conveyor.sh's own runner does
# (a file listed as passed is not run): code.test fails once a.txt holds the card's line (a landed commit breaks it),
# old.test always fails (it failed before any landing), flaky.test fails only in the whole run, net.test fails with a
# refused connection (the network), ok.test passes. With $STUB/full-slow, the whole run takes a second more than its
# files, so its wall time can be told from 0 and from its files' seconds summed.
ftsuite() {
  cat > "$STUB/full-cmd" <<'EOF'
rr=${CONVEYOR_TEST_RERUN:-}; log=$CONVEYOR_TEST_LOG/run.log; rc=0; echo "$(git rev-parse HEAD) ${rr:+alone}" >> "$STUB/fulls"
[ -n "$rr" ] || [ ! -e "$STUB/full-slow" ] || sleep 1 # sleep: time the whole run spends in no file
one() { # <file> <case> <1: it fails> <its failure>
  [ -z "$rr" ] || ! grep -qxF "pass"$'\t'"$1" "$rr" || return 0
  echo "== $1"; echo "== $1" >> "$log"
  if [ "$3" = 1 ]; then echo "FAIL [$2]: $4"; echo "-- FAIL $1" >> "$log"; rc=1; else echo "ok $2"; echo "-- ok $1" >> "$log"; fi
}
one ok.test fine 0 -
one code.test breaks "$(grep -qx two a.txt && echo 1 || echo 0)" "a.txt holds two"
one old.test old 1 "expected 1, got 2"
one flaky.test flips "$([ -z "$rr" ] && echo 1 || echo 0)" "at random"
one net.test fetch 1 "connect ECONNREFUSED 192.0.2.1:443"
exit $rc
EOF
}
# Bugs this guards: a red suite pushed anyway; a failed case was filed without being run alone, so a flaky or a
# machine's failure became a fix card; the cause named no commit. (A second fix card: t_fullredagain; Push anyway:
# t_fullanyway.)
t_fullred() {
  setup "[$(issue 7 2026-01-01)]"
  local A O0 c s
  tune '.test.full = ". \"$STUB/full-cmd\""'; ftsuite; : > "$STUB/full-slow"
  ftland; A=$(ftmain); O0=$(ftorigin)
  loop full-test push > /dev/null || fail "push landed did not start"; ftended 1
  # The full test suite is a full run the owner allows (issue 461): its run is given no list, so it runs whole.
  [ "$(head -n 1 "$STUB/fulls")" = "$A " ] || fail "the full test suite's run was not of the whole suite: $(cat "$STUB/fulls")"
  # Red: nothing is pushed, and each failed case is judged from its runs alone.
  [ "$(ftl '[.state, .exit, .pushed]')" = '["failed",1,null]' ] && [ "$(ftorigin)" = "$O0" ] || fail "a red run pushed, or is not recorded red: $(cat "$ST/fulltest.jsonl")"
  # Its files' results reach the Tests page (testlist.sh suiterec()): one line for the whole run, none for the runs of a
  # case alone. Bug caught: a whole-suite run's results were dropped with its worktree, so the page never showed them.
  # Its wall is the run's own seconds, not its files' summed: the Suite speed box's full-suite wall time. Bug caught: a
  # writer that kept 0, or the files' seconds summed (none here), for a run that took a second more (full-slow).
  [ "$(jq -sc --arg a "$A" 'map([.how, .sha == $a, (.wall | numbers >= 1), (.files | map_values(.result))])' "$ST/suiteruns.jsonl" 2>&1)" \
    = '[["full",true,true,{"ok.test":"ok","code.test":"fail","old.test":"fail","flaky.test":"fail","net.test":"fail"}]]' ] \
    || fail "the whole run's files are not kept once for the Tests page: $(cat "$ST/suiteruns.jsonl" 2>&1)"
  [ "$(ftl '[.cases[] | [.case, .verdict, (.runs | join(","))]]')" = '[["code.test: breaks","fix","failed"],["flaky.test: flips","flaky","passed"],["net.test: fetch","declined","failed"],["old.test: old","unconfirmed","failed"]]' ] \
    || fail "the failed cases are not judged from one rerun each: $(fl .cases)"
  # The runs: the whole suite once, one rerun alone for each of the four cases, and one alone at origin's commit for
  # each case in the code (is it the landed commit's?).
  [ "$(grep -c " alone$" "$STUB/fulls")" = 6 ] && [ "$(grep -c "^$O0 alone$" "$STUB/fulls")" = 2 ] || fail "the cases were not run alone as asked: $(cat "$STUB/fulls")"
  # A fix card only for the case a landed commit plausibly broke, at P1, with the failure, the runs alone and the cause.
  # Bug (#2524): old.test, which fails alone at origin's commit too, also got a fix card, though no landing caused it.
  # The pack has no test map and no area map, so the case's area is other (fullarea()).
  [ "$(jq -cs 'map([.number, .title, (.labels | map(.name))])' "$STUB/filed")" = "[[100101,\"Full test suite fails: 1 cases in other at ${A:0:12}\",[\"bug\",\"P1\"]]]" ] \
    || fail "an issue was filed for a case no landed commit plausibly caused, or none for the one a landing broke: $(cat "$STUB/filed" 2>&1)"
  c=$(git -C "$R" log -1 --format=%h "$A")
  jq -se --arg c "$c" '.[0].body | contains("Failure: FAIL [breaks]: a.txt holds two") and contains("Runs alone at") and contains(": failed\nCause:")
      and contains("a landed commit plausibly caused it") and contains("\($c) ") and contains("#7")' "$STUB/filed" > /dev/null \
    || fail "the fix card of the case a landing broke does not name its failure, runs and the commit: $(jq -sr '.[0].body' "$STUB/filed")"
  # The cases filed under no issue are on the run's line under unconfirmed, each with why: the old failure with
  # fullcause()'s text, the network's with its matched text; the run's log ends saying how many.
  [ "$(ftl '[.unconfirmed[] | [.case, .line, (.why | test("ECONNREFUSED")), (.why | test("^it was already failing before the landed commits"))]]')" \
    = '[["net.test: fetch","FAIL [fetch]: connect ECONNREFUSED 192.0.2.1:443",true,false],["old.test: old","FAIL [old]: expected 1, got 2",false,true]]' ] \
    || fail "the unconfirmed cases are not on the run's line with their why: $(ftl .unconfirmed)"
  [ "$(tail -n 1 "$ST/fulltest.jsonl.log")" = 'conveyor: full-test: 2 failures not confirmed as code bugs: no issue filed' ] \
    || fail "the run's end line does not count the failures not confirmed: $(tail -n 3 "$ST/fulltest.jsonl.log")"
  # The flaky case is on the flaky-test record; the network's failure is declined with its reason.
  [ "$(jq -c '[.entries[] | [.case, .source]]' "$ST/flaky.json")" = "[[\"flaky.test: flips\",\"full test ${A:0:12}\"]]" ] || fail "the flaky case is not on the flaky record: $(cat "$ST/flaky.json" 2>&1)"
  jq -se 'length == 1 and (.[0] | (.finding | startswith("net.test: fetch")) and (.why | contains("ECONNREFUSED")) and .by == "code")' "$ST/declined.jsonl" > /dev/null \
    || fail "the network's failure is not declined with its reason: $(cat "$ST/declined.jsonl" 2>&1)"
  s=$(loop snapshot --fresh)
  [ "$(jq -c '.fullTest.last | [.state, (.cases | map(.verdict))]' <<<"$s")" = '["failed",["fix","flaky","declined","unconfirmed"]]' ] || fail "the snapshot does not carry the red run: $(jq -c .fullTest <<<"$s")"
  # Bug: the red run's result is not shown as a release's suite is, with its failed cases by name.
  [ "$(jq -c '[.suites[] | select(.kind == "full test") | [.state, .sha, .failed, .cases, (.ended != null)]]' <<<"$s")" \
    = "[[\"failed\",\"$A\",4,[\"code.test: breaks\",\"flaky.test: flips\",\"net.test: fetch\",\"old.test: old\"],true]]" ] || fail "the snapshot's suites do not show the red run: $(jq -c .suites <<<"$s")"
}
# Bug this guards (#1435, #1079 item 1): Push landed whose red run failed only a case that passes alone each time pushed
# nothing, though the code passed. The suite's flaky.test fails in the whole run and passes alone (t_fullred's).
t_fullflakypush() {
  setup "[$(issue 7 2026-01-01)]"
  local A
  tune '.test.full = ". \"$STUB/full-cmd\""'
  cat > "$STUB/full-cmd" <<'EOF'
rr=${CONVEYOR_TEST_RERUN:-}; log=$CONVEYOR_TEST_LOG/run.log
[ -n "$rr" ] || { echo "== ok.test" | tee -a "$log"; echo "ok fine"; echo "-- ok ok.test" >> "$log"; }
echo "== flaky.test" | tee -a "$log"
if [ -n "$rr" ]; then echo "ok flips"; echo "-- ok flaky.test" >> "$log"; exit 0; fi
echo "FAIL [flips]: at random"; echo "-- FAIL flaky.test" >> "$log"; exit 1
EOF
  ftland; A=$(ftmain)
  # ftended polls: `loop full-test push` returns once it has started the run in the background (lib/fulltest.sh); the
  # judge and the push after it run there, and only the run's line and its removed .running file show their end.
  loop full-test push > /dev/null || fail "push landed did not start"; ftended 1
  [ "$(ftl '[.state, .pushed.ok, [.cases[] | [.case, .verdict]]]')" = '["flaky",true,[["flaky.test: flips","flaky"]]]' ] && [ "$(ftorigin)" = "$A" ] \
    || fail "a red Push landed whose only failed case passed alone did not push main, or is not recorded flaky: origin $(ftorigin), main $A, $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log" 2>&1)"
  [ "$(jq -c '[.entries[] | .case]' "$ST/flaky.json")" = '["flaky.test: flips"]' ] || fail "the case is not on the flaky-test record: $(cat "$ST/flaky.json" 2>&1)"
}
# <id> <commit>: a red run's line at <commit> (its id given), with t_fullred's cases, its fix cases filed as 100101 and
# 100102. Unlike t_fullred, old.test is a fix case here (a card filed for it before), with no area, as a line written
# before fix issues were batched by area: t_fullredagain checks that such a case's open card gets no comment. code.test's
# card is of the area other. Each case's why is null, so it is not the line t_fullred writes: there fulljudge() gives the
# flaky and the declined case a why. t_fullredagain and t_fullanyway check no why.
ftredline() {
  jq -cn --arg i "$1" --arg s "$2" '{time: "2026-11-01T00:00:00Z", id: $i, kind: "run", push: true, sha: $s, state: "failed", exit: 1, pushed: null, reused: null,
    cases: [["code.test: breaks", "fix", 100101, "failed", "other"], ["flaky.test: flips", "flaky", null, "passed"], ["net.test: fetch", "declined", null, "failed"], ["old.test: old", "fix", 100102, "failed", "old"]]
      | map({case: .[0], line: null, runs: [.[3], .[3], .[3]], verdict: .[1], why: null, issue: .[2], reused: false} + (if .[4] then {area: .[4]} else {} end))}' >> "$ST/fulltest.jsonl"
}

# Bug this guards: a case that failed again got a second fix card. The run before is a red run with t_fullred's cases (ftredline).
t_fullredagain() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.test.full = ". \"$STUB/full-cmd\""'; ftsuite
  ftland; ftredline 0123456789ab "$(ftmain)"
  # Red again: the open fix card of code.test's area (other) is reused with a comment. old.test fails at origin's
  # commit too, so it is not confirmed as a code bug: its card (100102, of the area old) gets no comment.
  echo OPEN > "$STUB/state.100101"; echo OPEN > "$STUB/state.100102"
  # ftended polls: `loop full-test` returns once it has started the run in the background (lib/fulltest.sh), and only
  # the run's own line and its removed .running file show that it has ended; no call returns at its end.
  loop full-test > /dev/null || fail "the second run did not start"; ftended 2
  [ ! -e "$STUB/filed" ] && [ "$(grep -c '^100101 --body It fails again' "$STUB/comments")" = 1 ] && [ "$(grep -c '^100102 ' "$STUB/comments")" = 0 ] \
    && [ "$(jq -sc '.[1] | [.cases[] | select(.verdict == "fix") | [.issue, .reused]]' "$ST/fulltest.jsonl")" = '[[100101,true]]' ] \
    || fail "an open fix card was not reused, or an unconfirmed case's card was commented: $(cat "$STUB/filed" "$STUB/comments" 2>&1) $(jq -sc '.[1].cases' "$ST/fulltest.jsonl")"
  # One whose state GitHub does not give is not filed again either.
  : > "$STUB/state.100101"
  fx_in 'jq -cn '\''{case: "code.test: breaks", line: "x", runs: ["failed"], cause: "c"}'\'' > "$STUB/fix" && fullfix 0123456789abcdef "$STUB/fix"'
  [ ! -e "$STUB/filed" ] && [ "$(jq -c '[.[] | [.issue, .reused]]' "$T/$CASE/run.out")" = '[[100101,true]]' ] \
    || fail "fullfix of code.test: breaks, whose area's card 100101 GitHub said nothing of, filed a second one: $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
}

# Bug this guards (#2524): a machine with no node made 30 test files fail alone with "node: command not found", and
# the full test filed an issue for each, as if each were a bug in the code.
t_fullnoprog() {
  setup "[$(issue 7 2026-01-01)]"
  local got
  tune '.test.full = ". \"$STUB/full-cmd\""'
  # 30 stand-in test files, each failing with no node on the machine, whole and alone (CONVEYOR_TEST_RERUN as ftsuite's).
  cat > "$STUB/full-cmd" <<'EOF'
rr=${CONVEYOR_TEST_RERUN:-}; log=$CONVEYOR_TEST_LOG/run.log; echo "$(git rev-parse HEAD) ${rr:+alone}" >> "$STUB/fulls"
for i in $(seq -w 1 30); do
  f=n$i.test
  [ -z "$rr" ] || ! grep -qxF "pass"$'\t'"$f" "$rr" || continue
  echo "== $f"; echo "== $f" >> "$log"; echo "./$f: line 3: node: command not found"; echo "-- FAIL $f" >> "$log"
done
exit 1
EOF
  # ftended polls: `loop full-test` returns once it has started the run in the background (lib/fulltest.sh), and only
  # the run's own line and its removed .running file show that it has ended; no call returns at its end.
  loop full-test > /dev/null || fail "the full test did not start"; ftended 1
  [ "$(grep -c " alone$" "$STUB/fulls")" = 30 ] || fail "the 30 failed files were not each run alone one time: $(grep -c " alone$" "$STUB/fulls")"
  [ ! -e "$STUB/filed" ] || fail "30 files that failed alone with node: command not found filed an issue: $(cat "$STUB/filed")"
  got=$(ftl '[.unconfirmed | length, (map(.case) == [range(1; 31) | "n\(if . < 10 then "0" else "" end)\(.).test"]), all(.[]; .why | test("command not found"))]')
  [ "$got" = '[30,true,true]' ] || fail "the 30 files are not all under unconfirmed with the matched text: $(ftl .unconfirmed)"
  [ "$(tail -n 1 "$ST/fulltest.jsonl.log")" = 'conveyor: full-test: 30 failures not confirmed as code bugs: no issue filed' ] \
    || fail "the run's end line does not count the 30 failures not confirmed: $(tail -n 3 "$ST/fulltest.jsonl.log")"
  # A missing program in any of its shapes is outside the code; "No such file or directory" only on the line where a
  # shell or env starts a program, not from a file the test itself could not open. Bug: a Board test file run alone
  # with no node printed only "exec: node: not found" (share_run() in .conveyor/test-share.sh), which no shape matched.
  fx_in 'for l in "./a.test: line 3: node: command not found" "bash: line 1: exec: node: not found" "sh: 1: node: not found" \
      "Error: pnpm is not on PATH" "Error: spawn node ENOENT" "FAIL: key not found" \
      "bash: ./run-tests.sh: No such file or directory" "/usr/bin/env: node: No such file or directory" \
      "cat: out.txt: No such file or directory" "Error: ENOENT: no such file or directory, open a.json"; do
    grep -Eio "$FULL_OUTSIDE" <<<"$l" || echo none; done'
  [ "$(paste -sd'|' "$T/$CASE/run.out")" = 'command not found|exec: node: not found|sh: 1: node: not found|is not on PATH|spawn node ENOENT|none|bash: ./run-tests.sh: No such file or directory|/usr/bin/env: node: No such file or directory|none|none' ] \
    || fail "FULL_OUTSIDE did not match each missing program's line, and only those: $(cat "$T/$CASE/run.out")"
}

# Bug this guards: Push anyway pushed over whichever red run was last, not the one its confirm showed. The red runs are
# lines with t_fullred's cases (ftredline): Push anyway runs no suite, so no run is needed to make them.
t_fullanyway() {
  setup "[$(issue 7 2026-01-01)]"
  local A O0 out
  tune '.test.full = ". \"$STUB/full-cmd\""'; ftsuite
  ftland; A=$(ftmain); O0=$(ftorigin)
  ftredline 0123456789ab "$A"; ftredline 0123456789ac "$A"
  # One that is no longer the last run (a later red run ended since, its cases not shown) pushes nothing.
  out=$(loop full-test anyway 0123456789ab 2>&1); [ $? = 2 ] && grep -q 'not the last full test run' <<<"$out" \
    && [ "$(ftorigin)" = "$O0" ] && [ "$(ftlines)" = 2 ] || fail "push anyway over a red run that is not the last was not refused: $out"
  out=$(loop full-test anyway 2>&1); [ $? = 2 ] && grep -q usage <<<"$out" || fail "push anyway naming no red run was not refused: $out"
  # Push anyway: the commit of the red run, with no run, logged as the owner's push over a red suite. ftended polls, as
  # the push runs in the background after `loop full-test anyway` returns (lib/fulltest.sh): its end shows as its line
  # in the record and its .running file gone, which the background run removes after it writes that line.
  loop full-test anyway 0123456789ac --by "Board user t" > /dev/null || fail "push anyway did not start"; ftended 3
  [ "$(ftorigin)" = "$A" ] && [ ! -e "$STUB/fulls" ] \
    && [ "$(ftl 'select(.kind == "anyway") | [.sha, .state, .by, .pushed.ok, (.cases | length)]')" = "[\"$A\",\"failed\",\"Board user t\",true,4]" ] \
    || fail "push anyway did not push the red run's commit alone, or is not logged: $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log" "$STUB/fulls" 2>&1)"
  # It is offered beside a red result only: with the last line not a red run, it is refused.
  out=$(loop full-test anyway 0123456789ac 2>&1); [ $? = 2 ] && grep -q 'not a red one' <<<"$out" || fail "push anyway with no red run to push over was not refused: $out"
}

# Bug this guards: while a red run's failed case ran alone, the snapshot counted that run's new log folder, so the
# suite's counts (done 3, failed 1, its case) dropped to nothing until the run ended. The failed case's mark names its
# file, a.txt (tracked by setup): the judge runs a failed case again only under its known file (fullown()).
t_fullredprog() {
  setup '[]'
  local s
  tune '.test.full = ". \"$STUB/full-cmd\""'
  wait_fn > "$STUB/full-cmd"; cat >> "$STUB/full-cmd" <<'EOF'
C=$CONVEYOR_TEST_LOG/cases; mkdir -p "$C/ok" "$C/failed" "$CONVEYOR_TEST_LOG/results"
if [ -n "${CONVEYOR_TEST_RERUN:-}" ]; then : > "$STUB/alone"; wait_poll [ -e "$STUB/go" ]; exit 1; fi
echo '{"file": "a.txt", "case": "three", "result": "fail"}' > "$CONVEYOR_TEST_LOG/results/three"
: > "$C/ok/one"; : > "$C/ok/two"; : > "$C/failed/three"; echo "FAIL [three]: no"; exit 1
EOF
  loop full-test > /dev/null || fail "the full test did not start"
  wait_until '[ -e "$STUB/alone" ]' 'cat "$ST/fulltest.jsonl.log"' || fail "the failed case was not run alone"
  s=$(loop snapshot --fresh)
  : > "$STUB/go"; ftended 1
  [ "$(jq -c '[.suites[] | select(.kind == "full test") | [.state, .done, .failed, .cases]]' <<<"$s")" = '[["running",3,1,["three"]]]' ] \
    || fail "while a failed case ran alone, the suite's counts were lost: $(jq -c .suites <<<"$s")"
}

# Bug this guards: Push landed, refused by a remote whose main holds a commit made there by hand, merged it into the
# tested commit and pushed the merge, a commit the run did not test. Also: with the push rule set off, the loop still
# pushed a landing. A whole card run proves that one (t_landonly's has no push rule at all); it runs beside the file's
# slower cases, so it adds nothing to the file's time.
t_fullpushdiverged() {
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"
  local A H=$T/$CASE/hand hand
  tune '.test.full = "true"'
  loop control rules push=off > /dev/null; loop run 1 > "$STUB/run.out" 2>&1 || fail "the run failed: $(cat "$STUB/run.out")"
  A=$(ftmain); [ "$(ftorigin)" != "$A" ] || fail "the landing was pushed with land only"
  git clone -q "$T/$CASE/origin" "$H"; echo hand > "$H/c.txt"; git -C "$H" add c.txt; git -C "$H" commit -qm 'by hand'; git -C "$H" push -q origin main; hand=$(ftorigin)
  loop full-test push > /dev/null || fail "push landed did not start"; ftended 1
  [ "$(ftorigin)" = "$hand" ] && [ "$(ftmain)" = "$A" ] && [ "$(ftl '[.state, .sha, .pushed.ok]')" = "[\"passed\",\"$A\",false]" ] \
    && grep -q 'the full test run did not test' <<<"$(ftl '.pushed.reason')" \
    || fail "a diverged remote got a merge the run did not test, or the push does not say why it failed: origin $(ftorigin), main $(ftmain), $(cat "$ST/fulltest.jsonl")"
}

ftpushes() { st 'select(.step == "push" or .step == "pushed") | [.step, .result, .kind] | join(" ")' | wc -l | tr -d ' '; }

# Bugs this guards: with the push rule off, landed work could reach the remote only behind a whole suite run (Push
# landed); Push now must push it as the loop's own push does: through the pre-push hook, a failed hook recorded as a
# check push error under the landed card (Needs you reads it), and never run test.full.
t_pushnow() {
  ftnow; local A O0 out s l
  A=$(ftmain); O0=$(ftorigin)
  # The hook fails: nothing reaches the remote, and the card has a push line of kind check naming the check.
  : > "$STUB/push-fail"
  loop push-now > /dev/null || fail "push-now did not start"
  wait_until '[ "$(ftpushes)" = 1 ] && [ ! -e "$ST/pushing" ]' 'cat "$ST/pushnow.log" "$ST/cards.jsonl"'
  [ "$(ftorigin)" = "$O0" ] && [ "$(st 'select(.step == "push") | [.issue, .result, .kind, .check, .sha] | join(" ")')" = "7 fail check fast-checks $A" ] \
    || fail "a push whose pre-push hook failed reached the remote, or is not recorded as a check push error: origin $(ftorigin), $(st 'select(.step == "push")')"
  # Issue 1078: the failed push names its failed test and its log on the card (Needs you, with push off), not only in
  # its push line; its result says main is still ahead of the remote; pushnow.log names the log, not left empty.
  s=$(loop snapshot --fresh); l=$(jq -r '.health.pushLast.log' <<<"$s")
  [[ $l == "$ST"/pushlogs/*.log ]] && grep -q 'FAILED fast-checks' "$l" && grep -qF "$l" "$ST/pushnow.log" \
    || fail "the failed push's log is not kept beside the push record with the hook's output, or pushnow.log does not name it: $l, $(cat "$ST/pushnow.log")"
  [ "$(jq -c --arg l "$l" '[(.needsYou.blocked[] | select(.issue == 7) | [(.reason | test("fast-checks failed")), (.tail | startswith("Log: \($l). "))]),
      (.health.pushLast | [.by, .started, .ok, .ahead, .check, .sha])]' <<<"$s")" = "[[true,true],[\"now\",true,false,1,\"fast-checks\",\"$A\"]]" ] \
    || fail "the card does not name the failed test and the log, or the push's result does not say main is still ahead: $(jq -c '[.needsYou.blocked, .health.pushLast]' <<<"$s")"
  # The hook passes: main reaches the remote through it, the card is marked pushed.
  rm "$STUB/push-fail"
  loop push-now > /dev/null || fail "push-now did not start after the check failed"
  wait_until '[ -n "$(st "select(.issue == 7 and .step == \"pushed\")")" ] && [ ! -e "$ST/pushing" ]' 'cat "$ST/pushnow.log" "$ST/cards.jsonl"'
  [ "$(ftorigin)" = "$A" ] && [ "$(tail -n 1 "$STUB/hookruns")" = "$A" ] || fail "push-now did not push main through the pre-push hook: origin $(ftorigin), main $A, hook $(cat "$STUB/hookruns")"
  [ ! -e "$STUB/full-ran" ] && [ ! -s "$ST/fulltest.jsonl" ] || fail "push-now ran the full test suite"
  # Nothing is unpushed now: refused with the reason, and nothing is pushed or recorded on the card (the refusal as the
  # last push: serve.test.sh t_pushnowrefused).
  out=$(loop push-now 2>&1); [ $? = 2 ] && grep -q 'no landed commit' <<<"$out" || fail "push-now with nothing unpushed was not refused: $out"
  [ "$(ftpushes)" = 2 ] && [ $(($(wc -l < "$STUB/hookruns"))) = 2 ] || fail "push-now with nothing unpushed changed something: $(cat "$STUB/hookruns")"
}

# A deferred push of an older Refs commit must ask GitHub to close the issue as well as post the reminder.
t_pushlegacyclose() {
  setup "[$(issue 7 2026-01-01)]"
  git -C "$R" commit --allow-empty -qm 'Refs #7' || fail "could not commit the legacy card"
  landed 7 | jq -c --arg s "$(ftmain)" '.sha = $s | .open = ["D2: check after landing"]' >> "$ST/cards.jsonl"
  fx_in 'push c0-7 7'
  [ "$RC" = 0 ] && grep -qx 7 "$STUB/closed" && grep -qxF -- '- D2: check after landing' "$STUB/comments" \
    || fail "push did not close #7 and report D2: $(cat "$STUB/closed" "$STUB/comments" "$T/$CASE/run.out" 2>&1)"
}

# Bugs this guards (issue 1078): while the pre-push hook ran (a whole suite, minutes), the snapshot said only that the
# cards were pushing: no output and no elapsed time, so a slow push could not be told from a stuck one. The hook prints
# a line and waits, then a runner's count and one more line and waits: the case reads health and the snapshot while the
# real background push runs, as only a push still running shows what it says before it ends.
t_pushlive() {
  ftnow; local A s l
  A=$(ftmain)
  printf '%s\n' '#!/usr/bin/env bash' "$(wait_fn)" 'echo "running the suite"; wait_poll [ -e "$STUB/next" ]' \
    'echo "1/3 passed"; echo "  a.test ok"; wait_poll [ -e "$STUB/go" ]' > "$R/.git/hooks/pre-push"
  tune '.tunables.closeWait = 100' # the fixture's 0 would not wait for GitHub to close the issue, below
  loop push-now > /dev/null || fail "push-now did not start"
  wait_until '[ "$(loop health | jq -r .pushing.line)" = "running the suite" ]' 'cat "$ST/pushnow.log" "$ST/pushing"' || fail "the hook's newest line is not shown while it runs"
  : > "$STUB/next"
  # The runner's N/M passed line is shown over a newer line.
  wait_until '[ "$(loop health | jq -r .pushing.line)" = "1/3 passed" ]' 'loop health | jq -c .pushing' || fail "the runner's count is not shown while the hook runs"
  s=$(loop snapshot --fresh); l=$(jq -r '.health.pushing.log' <<<"$s")
  [ "$(jq -c '.health.pushing | [.sha, .stage, .line, .stale, (.pid | type), (.sec | type), (.since | type)]' <<<"$s")" = "[\"$A\",\"hook\",\"1/3 passed\",false,\"number\",\"number\",\"string\"]" ] \
    && grep -qF "$l" "$ST/pushnow.log" || fail "the snapshot does not show the running push's commit, stage, process, elapsed time and newest line, or pushnow.log does not name its log: $(jq -c .health.pushing <<<"$s"), $(cat "$ST/pushnow.log")"
  # A first push (no pushLast) still says main is ahead of the remote: the push's own count, from main now, in both the
  # snapshot's health and loop health. Bug it catches: the Board's running view read pushLast.ahead, absent here.
  [ "$(jq -c '[.health.pushLast, .health.pushing.ahead]' <<<"$s")" = "[null,1]" ] && [ "$(loop health | jq .pushing.ahead)" = 1 ] \
    || fail "a first push in progress does not count main's commit ahead of the remote: $(jq -c '[.health.pushLast, .health.pushing]' <<<"$s"), $(loop health | jq -c .pushing)"
  # Review of issue 1078: once the remote holds the commit, the push that waits for GitHub to close the issue is no
  # longer the hook's (GitHub shows issue 7 open, then closed: the push waits for it, closeWait set above).
  echo OPEN > "$STUB/state.7"; : > "$STUB/go"
  wait_until '[ "$(loop health | jq -r .pushing.stage)" = pushed ]' 'loop health | jq -c .pushing; cat "$ST/pushnow.log"' || fail "a push the remote took still shows its hook running"
  echo CLOSED > "$STUB/state.7"
  wait_until '[ ! -e "$ST/pushing" ]' 'cat "$ST/pushnow.log"' || fail "the push did not end"
  [ "$(loop snapshot --fresh | jq -c '[.health.pushing, (.health.pushLast | [.by, .started, .ok, .ahead, .sha])]')" = "[null,[\"now\",true,true,0,\"$A\"]]" ] \
    || fail "the ended push is not shown as passed with main at the remote: $(loop snapshot --fresh | jq -c '[.health.pushing, .health.pushLast]')"
}

# Bug this guards (issue 1078, review): after a Push now failed with main 1 commit ahead, the owner pushed main by hand,
# yet health and the snapshot kept the count the push saved and said main was still ahead of the remote. The failed
# push is a real Push now (its hook fails, as in t_pushnow), polled to its end, so the record is the one pushlast()
# writes: one that keeps no main commit to count from again keeps the old count.
t_pushahead() {
  ftnow; local A
  A=$(ftmain); : > "$STUB/push-fail"
  loop push-now > /dev/null || fail "push-now did not start"
  wait_until '[ "$(ftpushes)" = 1 ] && [ ! -e "$ST/pushing" ]' 'cat "$ST/pushnow.log" "$ST/cards.jsonl"' || fail "the failed push did not end"
  [ "$(loop health | jq -c '.pushLast | [.ok, .main, .ahead]')" = "[false,\"$A\",1]" ] || fail "a failed push that left main ahead does not say so: $(loop health | jq -c .pushLast)"
  git -C "$R" push -q --no-verify origin "$A:refs/heads/main" && git -C "$R" fetch -q origin || fail "main could not be pushed by hand"
  [ "$(loop snapshot --fresh | jq .health.pushLast.ahead)" = 0 ] || fail "main pushed by hand still shows as ahead: $(loop snapshot --fresh | jq -c .health.pushLast)"
}

# Bug this guards (issue 1078): a push whose process was gone showed as pushing for ever, with nothing to say it would
# not end or where its output was. The case kills the real background push while its hook waits, as only a push that
# was running can be left behind so.
t_pushstale() {
  ftnow; local pid l
  printf '%s\n' '#!/usr/bin/env bash' "$(wait_fn)" 'echo started; wait_poll [ -e "$STUB/go" ]; : > "$STUB/hookdone"; exit 1' > "$R/.git/hooks/pre-push"
  loop push-now > /dev/null || fail "push-now did not start"
  wait_until 'grep -q started "$(jq -r .log "$ST/pushing" 2>/dev/null)"' 'cat "$ST/pushnow.log" "$ST/pushing"' || fail "the hook did not start"
  pid=$(jq .pid "$ST/pushing"); l=$(jq -r .log "$ST/pushing"); kill -9 "$pid"
  wait_until '! kill -0 '"$pid"' 2>/dev/null' || fail "the push's process did not end"
  [ "$(loop snapshot --fresh | jq -c '.health.pushing | [.stale, .pid, .log]')" = "[true,$pid,\"$l\"]" ] \
    || fail "a push whose process is gone is not shown as stale with its log: $(loop snapshot --fresh | jq -c .health.pushing)"
  : > "$STUB/go"; wait_until '[ -e "$STUB/hookdone" ]' || fail "the orphaned hook did not end"
}

# Bug this guards (issue 240): a run whose process was killed left its running marker, nothing recorded it, and the
# Foreman heard nothing: the owner thought the suite had run. Its end is now shown at once (the snapshot's suites, which
# wakes the Foreman's watcher), and the next ask records it as an error with the reason and starts its own run.
t_fulldead() {
  setup '[]'
  local pid s A
  tune '.test.full = ". \"$STUB/full-cmd\""'
  echo "$(wait_fn)"'; echo x >> "$STUB/full-at"; wait_poll [ -e "$STUB/go" ]' > "$STUB/full-cmd"
  loop full-test > /dev/null || fail "the full test did not start"
  wait_until '[ -s "$STUB/full-at" ] && jq -e .pid "$ST/fulltest.jsonl.running" > /dev/null' 'cat "$ST/fulltest.jsonl.log" "$ST/fulltest.jsonl.running"' \
    || fail "the run did not start, or its marker names no process"
  pid=$(jq .pid "$ST/fulltest.jsonl.running"); A=$(jq -r .sha "$ST/fulltest.jsonl.running")
  kill -9 "$pid"; : > "$STUB/go"
  wait_until '( flock -n 9 ) 9>>"$ST/fulltest.jsonl.lock"' 'ps -ef' || fail "the killed run's lock was not let go"
  s=$(loop snapshot --fresh)
  [ "$(jq -c '[.suites[] | select(.kind == "full test") | [.state, .sha, (.ended != null), (.reasons[0] | test("ended without a result: its process \\('"$pid"'\\) is gone"))]]' <<<"$s")" = "[[\"error\",\"$A\",true,true]]" ] \
    || fail "the killed run is not shown as ended with no result: $(jq -c .suites <<<"$s")"
  echo 'exit 0' > "$STUB/full-cmd"
  loop full-test > /dev/null 2>&1 || fail "the next full test did not start after the killed run"
  ftended 2
  [ "$(ftl '[.kind, .state, .sha, (.reason // "" | test("ended without a result"))]' | paste -sd' ' -)" = "[\"run\",\"error\",\"$A\",true] [\"run\",\"passed\",\"$A\",false]" ] \
    || fail "the killed run was not recorded as an error before the next run: $(cat "$ST/fulltest.jsonl")"
  [ "$(jq -c '[.suites[] | select(.kind == "full test") | .state]' <<<"$(loop snapshot --fresh)")" = '["passed"]' ] || fail "the snapshot still shows the killed run"
}

# Bug this guards (issue 1276): a marker left by a run that died (no pid in it) stayed until someone asked for the next full
# test, so with no ask the status and the Board named that dead run as the run under way or ended. The loop's own turn
# records the run as an error (the Foreman's wake for that end is kept, keyed by the marker's time) and removes the marker.
# The markers are made by hand: only a marker from an older engine, a machine that stopped, or an ask killed after it
# wrote the marker and before its run added its pid (fulltest() writes the pid in a second step), has no pid, no live
# process and no lock held; an ask killed as it wrote the marker (its `>` empties the file first), or a full disk, leaves
# an empty one (t_fullreapempty).
fullmark() { # <hours old>
  printf '%s\n' '{"since":"2026-11-15T21:33:43Z","sha":"06bf84a5880dc5e8c9ae9cb38f1565ce7b8f1da6","how":"push"}' > "$ST/fulltest.jsonl.running"
  touch -d "$1 hours ago" "$ST/fulltest.jsonl.running"
}
t_fullreap() {
  ftnow; fullmark 1
  local was; was=$(date -u -r "$ST/fulltest.jsonl.running" +%Y-%m-%dT%H:%M:%SZ)
  # loop: the marker is cleared by the loop's own turn (turnopen(), lib/run.sh); only a turn shows it runs with no ask
  loop run 1 > "$STUB/run.out" 2>&1 || fail "a run with no card to pick failed: $(cat "$STUB/run.out")"
  [ ! -e "$ST/fulltest.jsonl.running" ] || fail "the loop left the dead run's marker: $(cat "$ST/fulltest.jsonl.running") $(cat "$STUB/run.out")"
  [ "$(ftl '[.kind, .state, .time, (.reason | test("ended without a result"))]' | paste -sd' ' -)" = "[\"run\",\"error\",\"$was\",true]" ] \
    || fail "the dead run, an hour old, was not recorded as an error with the marker's time (the Foreman's wake needs it): $(cat "$ST/fulltest.jsonl")"
  local snap; snap=$(loop snapshot --fresh)
  [ "$(jq -c '[[.suites[] | select(.kind == "full test") | [.state, .ended]], .fullTest.running, .fullTest.last.state]' <<<"$snap")" = "[[[\"error\",\"$was\"]],null,\"error\"]" ] \
    || fail "the snapshot does not show the recent dead run as the one ended run: $(jq -c '[.suites, .fullTest]' <<<"$snap")"
}
# Bug this guards (R127): after an outage of two days the loop's first turn removed the old marker with no line, so the
# snapshot (suites()) had neither the marker nor a line and the Foreman's watcher never saw that run end. The turn
# records it, with the marker's own time, and the snapshot shows it as the ended full test.
t_fullreapold() {
  ftnow; fullmark 48
  local was; was=$(date -u -r "$ST/fulltest.jsonl.running" +%Y-%m-%dT%H:%M:%SZ)
  # loop: the marker is cleared by the loop's own turn (turnopen(), lib/run.sh); only a turn shows it runs with no ask
  loop run 1 > "$STUB/run.out" 2>&1 || fail "a run with no card to pick failed: $(cat "$STUB/run.out")"
  [ ! -e "$ST/fulltest.jsonl.running" ] || fail "the loop left the old dead run's marker: $(cat "$ST/fulltest.jsonl.running") $(cat "$STUB/run.out")"
  local snap; snap=$(loop snapshot --fresh)
  [ "$(jq -c '[.suites[] | select(.kind == "full test") | [.state, .ended]]' <<<"$snap")" = "[[\"error\",\"$was\"]]" ] \
    || fail "the snapshot after the turn has no ended full test entry for the run dead two days: $(jq -c '[.suites, .fullTest]' <<<"$snap") $(cat "$ST/fulltest.jsonl" 2>&1)"
}

# Bug this guards (issue 1276): the loop's clearing of a marker must not touch the marker of a run that is alive. A run holds
# the full test's lock while it runs; clearing on the marker's age alone would record a live run as an error and hide its
# marker, so the status and the Board would show no run under way while it still runs (the lock still refuses a second start).
t_fullreapheld() {
  ftnow
  printf '%s\n' '{"since":"2026-11-15T21:33:43Z","sha":"06bf84a5880dc5e8c9ae9cb38f1565ce7b8f1da6","how":"push"}' > "$ST/fulltest.jsonl.running"
  # the group holds the lock on its own descriptor, as a running full test does; no process is needed to hold it
  # loop: the marker is cleared by the loop's own turn (turnopen(), lib/run.sh); only a turn shows it keeps a live run's marker
  { flock -n 9 || fail "the case could not take the lock"; loop run 1 9>&- > "$STUB/run.out" 2>&1; } 9>>"$ST/fulltest.jsonl.lock"; local rc=$?
  [ "$rc" = 0 ] || fail "a run with no card to pick failed: $(cat "$STUB/run.out")"
  [ -e "$ST/fulltest.jsonl.running" ] || fail "the loop removed the marker of a run that holds the lock: $(cat "$STUB/run.out")"
  [ ! -s "$ST/fulltest.jsonl" ] || fail "the loop recorded a live run as ended: $(cat "$ST/fulltest.jsonl")"
}
# R257. Bug it catches: fulldead() read the marker with `jq -e objects`, which fails on an empty file, so an empty marker
# (an ask killed as it wrote it, or a full disk) with the lock free was never recorded or removed by the loop's clearing, fullreap(),
# called here as the loop's turn calls it: it stayed for good. It is recorded as an error, and removed.
t_fullreapempty() {
  setup '[]'; : > "$ST/fulltest.jsonl.running"
  fx_in fullreap
  [ "$RC" = 0 ] && [ ! -e "$ST/fulltest.jsonl.running" ] || fail "fullreap ($RC) left an empty marker with the lock free: $(cat "$T/$CASE/run.out")"
  [ "$(ftl '[.kind, .state, .push, .sha, (.reason | test("left an empty running marker"))]')" = '["run","error",false,null,true]' ] \
    || fail "fullreap did not record the empty marker as an ended run: $(cat "$ST/fulltest.jsonl" 2>&1)"
}
# R256. Bug it catches: fullreap() holds the full test's lock while it records a dead run, and the snapshot takes a
# marker under a held lock for a live run, so a snapshot then showed the dead run as under way. A snapshot taken while
# the dead run's line is written (fullline() wrapped), with the lock taken and the marker in place, shows it as ended.
t_fullreapsnap() {
  setup '[]'; fullmark 1
  fx_in 'eval "$(declare -f fullline | sed "1s/^fullline/ftline/")"
    fullline() { loop snapshot --fresh > "$T/$CASE/snap"; ftline "$@"; }; fullreap'
  [ "$RC" = 0 ] && [ -s "$T/$CASE/snap" ] || fail "fullreap ($RC) wrote no line, or the snapshot failed: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '[.fullTest.running, [.suites[] | select(.kind == "full test") | .state]]' "$T/$CASE/snap")" = '[null,["error"]]' ] \
    || fail "a snapshot taken while fullreap recorded the dead run did not show it as ended: $(jq -c '[.fullTest, .suites]' "$T/$CASE/snap")"
  [ ! -e "$ST/fulltest.jsonl.running" ] && [ "$(ftl .state)" = '"error"' ] || fail "fullreap did not record and remove the dead run's marker: $(cat "$ST/fulltest.jsonl" 2>&1)"
}
# Bug it catches: fullreap() moved the dead run's marker aside before it wrote the run's line, and the loop and the next
# ask look only for the marker, so a machine that stopped in between left the run recorded nowhere, for good. The stop
# is a fullline() that ends the shell before it writes; the next turn's fullreap() then records the run and removes the marker.
t_fullreapstop() {
  setup '[]'; fullmark 1
  fx_in 'fullline() { exit 7; }; fullreap'
  [ "$RC" = 7 ] && [ ! -s "$ST/fulltest.jsonl" ] || fail "the stopped fullreap ($RC) did not stop before the line: $(cat "$T/$CASE/run.out")"
  fx_in fullreap
  [ "$RC" = 0 ] && [ ! -e "$ST/fulltest.jsonl.running" ] && [ "$(ftl .state)" = '"error"' ] \
    || fail "a fullreap stopped before it wrote the dead run's line left the run recorded nowhere ($RC): $(cat "$ST/fulltest.jsonl" 2>&1) $(ls "$ST")"
}

# Bug this guards: Push now pushed while a full test run was under way (its push would race the run's own).
t_pushnowbusy() {
  ftnow; local O0 out
  O0=$(ftorigin)
  echo "$(wait_fn)"'; git rev-parse HEAD >> "$STUB/full-at"; wait_poll [ -e "$STUB/go" ]' > "$STUB/full-cmd"
  loop full-test > /dev/null || fail "full-test did not start"
  wait_until '[ -s "$STUB/full-at" ]' 'cat "$ST/fulltest.jsonl.log"'
  out=$(loop push-now 2>&1); [ $? = 2 ] && grep -q 'a full test run is under way' <<<"$out" || fail "push-now during a full test run was not refused: $out"
  # Bug (#1435): the refusal wrote no result, so the push status kept the push before it.
  loop health | jq -e '.pushLast | .by == "now" and .started == false and (.why | startswith("a full test run is under way (run, since "))' > /dev/null \
    || fail "a push-now refused during a full test run does not show as the last push, with its reason: $(loop health | jq -c .pushLast)"
  : > "$STUB/go"; ftended 1
  [ "$(ftorigin)" = "$O0" ] && [ "$(ftpushes)" = 0 ] && [ ! -e "$STUB/hookruns" ] || fail "push-now during a full test run pushed: origin $(ftorigin), $(cat "$STUB/hookruns" 2>&1)"
}

# Bug this guards: a failed file that named no case (it failed, or ran out of time, naming none) was run "alone" with a
# list naming every other file as passed and no `fail` line, so a command that runs only the list's failed cases (the
# whole test on main's, .conveyor/test-full.sh) ran nothing, passed, and the file was judged flaky.
t_fullalonefile() {
  local w=$T/$CASE/wt got
  # fullalone() puts the worktree back to its commit first: a git checkout.
  mkdir -p "$T/$CASE" && git init -q "$w" || fail "the fixture could not be made"
  got=$( . "$SRC/lib/gitkeep.sh" && eval "$(sed -n '/^fullalone() {/,/^}/p' "$SRC/lib/fulltest.sh")"
    tests() { cp "$1.rerun" "$1.seen"; echo "$2" >> "$1.seen"; return 1; }
    fullalone "$w" '{"files":[{"file":"a.test"},{"file":"b.test"}],"passed":["c.test"]}' '{"file":"a.test","case":null}' test.main
    cat "$w.seen" )
  [ "$got" = $'failed\npass\tb.test\npass\tc.test\nfail\ta.test\ntest.main' ] || fail "the file with no case was not named alone as a failed file: $got"
}

# Bug caught (#344): fullrun() gave the judged cases to jq as one argument, which Linux refuses over 128 KiB ("Argument
# list too long"), so a red run with many failed cases wrote no line to the full test's record. The suite fails and
# its judge (stubbed, as are the run and its worktree's setup) gives 1000 cases of long names, about 250 KB. The run's
# failures name a file, a.test: the judge runs only for a failed case of a known file (fullown(), lib/fulllimit.sh).
t_fullbigcases() {
  setup '[]'; mkdir -p "$T/$CASE"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    deps() { :; }; slot_pool() { :; }; suitereuse() { return 1; }; tests() { return 1; }; suiterec() { :; }; suitekeep() { return 1; }
    testfails() { echo '{"files":[{"file":"a.test","cases":[]}]}'; }
    fulljudge() { jq -cn '[range(1000) | {case: ("a.test: case-\(.)-" + ("x" * 200)), verdict: "fix", runs: ["failed"]}]'; }
    fullrun run "$(git rev-parse HEAD)" 'bash full' '' ) > "$T/$CASE/run.out" 2>&1
  [ "$(ftl '[.state, (.cases | length)]')" = '["failed",1000]' ] \
    || fail "the red run with many cases left no line with them: $(ftl '[.state, (.cases | length)]') $(tail -c 300 "$T/$CASE/run.out")"
}

# Bug caught (#2529): the full run's line did not say how long its suite gave way to the cards' test runs, so a slow
# full run that waited for cards read as a slow suite. fullrun() names the file its suite adds its waits to
# (CONVEYOR_TEST_YIELD: two waits here, by the suite stubbed as tests()), and its line carries the sum. The Tests page
# did not show it either: the suite's record line (suiterec(), the Tests page's source) has the same sum. A release's
# line (no such argument) has no yieldSec, and a value that is no whole number is null there.
t_fullyieldsec() {
  setup '[]'; mkdir -p "$T/$CASE"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    deps() { :; }; slot_pool() { :; }; suitereuse() { return 1; }; suitekeep() { return 1; }
    tests() { printf '2\n3\n' >> "$CONVEYOR_TEST_YIELD"; echo '-- ok a.test.sh' > "$1.test"; }
    fullrun run "$(git rev-parse HEAD)" 'bash full' '' || exit 1
    echo '-- ok a.test.sh' > "$T/$CASE/x.test"; suiterec "$T/$CASE/x" release abc 3 && suiterec "$T/$CASE/x" full abc 3 null \
      && jq -c '[.how, (if has("yieldSec") then .yieldSec else "none" end)]' "$SUITERUNS" > "$T/$CASE/rec" ) > "$T/$CASE/run.out" 2>&1
  [ "$(ftl '[.state, .yieldSec]')" = '["passed",5]' ] || fail "the run's line does not carry yieldSec 5: $(ftl .) $(tail -c 300 "$T/$CASE/run.out")"
  [ "$(paste -sd' ' "$T/$CASE/rec" 2>&1)" = '["full",5] ["release","none"] ["full",null]' ] \
    || fail "the suite record lines (the full run's, a release's, one given null) are not yieldSec 5, none and null: $(cat "$T/$CASE/rec" 2>&1) $(tail -c 300 "$T/$CASE/run.out")"
}

# fullyield() reads only lines of whole seconds: no file (a run that reused a green run, or a test.full that does not
# give way) is 0 and an empty one 0; any other line makes yieldSec null and is named by its line, never summed as 0.
t_fullyield() {
  local d=$T/$CASE out
  mkdir -p "$d" && . "$SRC/lib/fullyield.sh" || fail "the fixture could not be made"
  [ "$(fullyield "$d/none")" = 0 ] || fail "no yield file did not read as 0: $(fullyield "$d/none")"
  : > "$d/empty"; [ "$(fullyield "$d/empty")" = 0 ] || fail "an empty yield file did not read as 0: $(fullyield "$d/empty")"
  printf '0\n7\n12\n' > "$d/three"; [ "$(fullyield "$d/three")" = 19 ] || fail "the lines 0, 7 and 12 did not sum to 19: $(fullyield "$d/three")"
  for v in '-3' '2.5' 'x' '' '07' '1 2'; do
    printf '4\n%s\n' "$v" > "$d/bad"; out=$(fullyield "$d/bad" 2>"$d/err")
    [ "$out" = null ] && grep -qF "$d/bad, line 2, is \"$v\"" "$d/err" || fail "the line '$v' did not make yieldSec null, named by its line: $out $(cat "$d/err")"
  done
}

# Bug it catches: the area fullfix() files a case under (fullarea()) must be the area of the first line of the test map
# that names its file, by its name alone or by its path (mapread()'s areas, lib/testmap.sh, which finds each test line's
# file once); an areas list that kept a later line's area, or did not find the name alone as the tracked file, gives
# area:two. The map is committed, as fullarea() reads it at the run's commit.
t_fullareamap() {
  setup '[]'
  mkdir -p "$R/t" && echo : > "$R/t/x.test.sh" && printf '%s\n' '{"area": "area:one", "test": "x.test.sh"}' '{"area": "area:two", "test": "t/x.test.sh"}' \
    '{"area": "area:two", "file": "a.txt"}' > "$R/areas.jsonl" && git -C "$R" add -A && git -C "$R" commit -qm map || fail "the test map could not be committed"
  tune '.test.map = "areas.jsonl"'
  fx_in 'cd "$R" && fullarea HEAD t/x.test.sh'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = area:one ] || fail "the case of t/x.test.sh is not filed under the area of the first map line that names it (rc $RC): $(cat "$T/$CASE/run.out")"
}
