#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # cardrecline()

# reusedrec() (lib/testcache.sh) writes the extra fields of a test pass that reuses an earlier pass (cardlanding(),
# lib/cardland.sh). Bugs it catches: the emitted record fails the record check (recok / pylib/schema.py), drops zero
# token usage, loses kept-file provenance from <worktree>.ready's .kept in why, copies .ready's head or units into why,
# writes why: {} when .kept is empty or .ready is missing, drops slotWait/slotWaitAt/runEnd, or invents run fields
# (run, wait, tests, ran, ended, selected, slotsFree) though no test ran.
t_reusedrec() {
  setup '[]'
  local w=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE/cards" || fail "the cards folder could not be made"
  cat > "$w.ready" <<'EOF'
{"tested":true,"head":"1111111111111111111111111111111111111111","units":["a.test.sh","extra.test.sh"],"kept":{"a.test.sh":["kept from the run at deadbeef"],"b.test.sh":["kept from the run at cafebabe"]}}
EOF
  # shellcheck disable=SC2016 # $wt and $TEST_STEP* are expanded inside fx_in's engine shell
  fx_in "wt=$(printf %q "$w")"'
    TEST_STEPWAIT=3 TEST_STEPWAITAT="100:103 " TEST_STEPEND=110
    record c7 7 test pass "$(reusedrec "$wt" 4)" || exit 1
    printf "%s\n" "{\"tested\":true,\"head\":\"1111111111111111111111111111111111111111\",\"units\":[\"extra.test.sh\"],\"kept\":{}}" > "$wt.ready"
    TEST_STEPWAIT="" TEST_STEPWAITAT="" TEST_STEPEND=""
    record c7 7 test pass "$(reusedrec "$wt" 0)" || exit 1
    rm -f "$wt.ready"
    record c7 7 test pass "$(reusedrec "$wt" 2)" || exit 1'
  [ "$RC" = 0 ] || fail "reusedrec() could not be recorded: $(cat "$T/$CASE/run.out" 2>&1)"
  recok "$ST/cards.jsonl" "reusedrec()"
  jq -se '
    def norunfields: . as $r | ["run","wait","tests","ran","ended","selected","slotsFree"] | all(. as $k | $r | has($k) | not);
    def zerotokens: .tokens == {claude:0,codex:0} and .usage == {input:0,write:0,write1h:0,read:0,output:0};
    length == 3
    and (.[0] | .step == "test" and .result == "pass" and .reused == true and .sec == 4 and zerotokens and norunfields
      and .why == {"a.test.sh":["kept from the run at deadbeef"],"b.test.sh":["kept from the run at cafebabe"]}
      and .slotWait == 3 and .slotWaitAt == [[100,103]] and .runEnd == 110)
    and (.[1] | .step == "test" and .result == "pass" and .reused == true and .sec == 0 and zerotokens and norunfields
      and .slotWait == null and (has("why") | not) and (has("slotWaitAt") | not) and (has("runEnd") | not))
    and (.[2] | .step == "test" and .result == "pass" and .reused == true and .sec == 2 and zerotokens and norunfields
      and .slotWait == null and (has("why") | not) and (has("slotWaitAt") | not) and (has("runEnd") | not))' \
    "$ST/cards.jsonl" > /dev/null \
    || fail "reusedrec() did not emit the expected reused test records: $(cat "$ST/cards.jsonl" 2>&1)"
}

# norun() and voidrun() (lib/testrun.sh). Bugs it catches: norun() leaves stale coverage (<worktree>.uncovered), prior
# run files (.testlog, .first, .testlist, .noresult, .zerocase), or timing globals (TEST_WAIT, TEST_RUN, TEST_FREE) so
# stale coverage or timings leak into testrec(); voidrun() reverses precedence when both .zerocase and .noresult are
# non-empty (treating a zero-case changed test as void instead of a real failure), fails to report .noresult once
# .zerocase is empty or absent, lets .zerocase override a signal kill (exit > 128), or treats exit 0 as void.
t_norunvoid() {
  setup '[]'
  local w=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE/cards" || fail "the cards folder could not be made"
  # shellcheck disable=SC2016 # $wt, $out and $TEST_* are expanded inside fx_in's engine shell
  fx_in "wt=$(printf %q "$w") d=$(printf %q "$T/$CASE")"'
    printf "a.test.sh ran no case\n" > "$wt.zerocase"
    printf "filter matched no case\n" > "$wt.noresult"
    out=$(voidrun "$wt" 1); printf "%s\t%s\n" "$?" "$out" > "$d/both"
    out=$(voidrun "$wt" 137); printf "%s\t%s\n" "$?" "$out" > "$d/sig"
    : > "$wt.zerocase"
    out=$(voidrun "$wt" 1); printf "%s\t%s\n" "$?" "$out" > "$d/emptyz"
    rm -f "$wt.zerocase"
    out=$(voidrun "$wt" 1); printf "%s\t%s\n" "$?" "$out" > "$d/onlynr"
    out=$(voidrun "$wt" 0); printf "%s\t%s\n" "$?" "$out" > "$d/zero"
    mkdir -p "$wt.testlog" && printf "== a.test.sh\n" > "$wt.testlog/1.log"
    printf "first\n" > "$wt.first"
    printf "%s\n" "{\"mode\":\"changed\",\"files\":1,\"by\":\"map\"}" > "$wt.testlist"
    printf "a.test.sh ran no case\n" > "$wt.zerocase"
    printf "%s\n" "{\"checked\":1,\"count\":1,\"uncovered\":[{\"file\":\"a.sh\",\"lines\":\"1\"}]}" > "$wt.uncovered"
    TEST_WAIT=5 TEST_RUN=12 TEST_FREE=3
    norun "$wt" "checks failed; no test file ran."
    printf "%s|%s|%s\n" "$TEST_WAIT" "$TEST_RUN" "$TEST_FREE" > "$d/vars"
    testrec "$wt" 1 0 > "$d/norun.rec"'
  [ "$RC" = 0 ] || fail "norun()/voidrun() harness failed: $(cat "$T/$CASE/run.out" 2>&1)"
  [ "$(cat "$T/$CASE/both")" = $'1\t' ] \
    || fail "voidrun() with both .zerocase and .noresult did not let .zerocase take precedence: $(cat "$T/$CASE/both" 2>&1)"
  [ "$(cat "$T/$CASE/sig")" = $'0\texit 137: the run was killed by a signal' ] \
    || fail "voidrun() did not treat signal kill 137 as void over .zerocase: $(cat "$T/$CASE/sig" 2>&1)"
  [ "$(cat "$T/$CASE/emptyz")" = $'0\tfilter matched no case' ] \
    || fail "voidrun() with empty .zerocase did not report .noresult: $(cat "$T/$CASE/emptyz" 2>&1)"
  [ "$(cat "$T/$CASE/onlynr")" = $'0\tfilter matched no case' ] \
    || fail "voidrun() with only .noresult did not report it as void: $(cat "$T/$CASE/onlynr" 2>&1)"
  [ "$(cat "$T/$CASE/zero")" = $'1\t' ] \
    || fail "voidrun() treated exit 0 with .noresult as void: $(cat "$T/$CASE/zero" 2>&1)"
  local ext
  for ext in uncovered testlog first testlist noresult zerocase; do
    [ ! -e "$w.$ext" ] || fail "norun() did not remove stale $w.$ext"
  done
  [ "$(cat "$T/$CASE/vars")" = '||' ] \
    || fail "norun() did not clear TEST_WAIT, TEST_RUN, and TEST_FREE: $(cat "$T/$CASE/vars" 2>&1)"
  [ "$(cat "$w.test" 2>&1)" = "checks failed; no test file ran." ] \
    || fail "norun() did not write its text to $w.test: $(cat "$w.test" 2>&1)"
  jq -e '(has("coverage") | not) and (has("list") | not) and .wait == null and .run == null and .slotsFree == null' \
    "$T/$CASE/norun.rec" > /dev/null \
    || fail "testrec() after norun() still carried stale coverage, list, or timing fields: $(cat "$T/$CASE/norun.rec" 2>&1)"
}

# testcap() (lib/testrun.sh) reads stdb ask failedtests in place of { olds; recs; }. Bugs it catches: testcap() still
# calls olds()/recs(), drops retried or pass-with-rerun.failures rows from failure ranking, ranks passes without dict
# rerun.failures or timeout-only rerun passes (emitted by failedtests because rerun.failures is an object, then cleared
# by failedrun), breaks CAPFIRST ordering or read-error fallback, or stdb() serves a stale cached failedtests answer
# after retried.jsonl changes while cards.jsonl stays unchanged.
t_testcap() {
  setup '[]'
  cat > "$ST/retried.jsonl" <<'EOF'
not json
{"card":"r0","issue":1,"step":"build","time":"2026-11-05T00:00:00Z","result":"fail","failures":{"files":[{"file":"a.test.sh","cases":[]}]}}
{"card":"r1","issue":1,"step":"test","time":"2026-11-01T00:00:00Z","result":"fail","failures":{"files":[{"file":"d.test.sh","cases":[]}]}}
{"card":"r2","issue":1,"step":"test","time":"2026-11-03T00:00:00Z","result":"pass","rerun":{"failures":{"files":[{"file":"c.test.sh","cases":[]}]}}}
{"card":"r3","issue":1,"step":"test","time":"2026-11-09T00:00:00Z","result":"pass","rerun":{"failures":[]}}
EOF
  cat > "$ST/cards.jsonl" <<'EOF'
{"card":"c0","issue":2,"step":"test","time":"2026-11-10T00:00:00Z","result":"pass"}
{"card":"c1","issue":2,"step":"test","time":"2026-11-11T00:00:00Z","result":"pass","rerun":{"failures":{"timeout":{"file":"a.test.sh"}}}}
{"card":"c2","issue":2,"step":"test","time":"2026-11-02T00:00:00Z","result":"fail","failures":{"files":[{"file":"b.test.sh","cases":[]}]}}
{"card":"c3","issue":2,"step":"test","time":"2026-11-04T00:00:00Z","result":"pass","rerun":{"failures":{"files":[{"file":"e.test.sh","cases":[]}]}}}
EOF
  # shellcheck disable=SC2016 # $d and $RETRIED are expanded inside fx_in's engine shell
  fx_in "d=$(printf %q "$T/$CASE")"'
    olds() { return 99; }
    recs() { return 99; }
    CAPMAX=3 CAPFIRST=0 testcap a.test.sh b.test.sh c.test.sh d.test.sh e.test.sh || exit 1
    printf "%s|%s\n" "${CAPFILES[*]}" "$CAPLEFT" > "$d/rank0"
    CAPMAX=3 CAPFIRST=1 testcap a.test.sh b.test.sh c.test.sh d.test.sh e.test.sh || exit 1
    printf "%s|%s\n" "${CAPFILES[*]}" "$CAPLEFT" > "$d/rank1"
    stdb ask failedtests > "$d/before" || exit 1
    printf "%s\n" "{\"card\":\"r4\",\"issue\":3,\"step\":\"test\",\"time\":\"2026-11-08T00:00:00Z\",\"result\":\"fail\",\"failures\":{\"files\":[{\"file\":\"d.test.sh\",\"cases\":[]}]}}" >> "$RETRIED"
    stdb ask failedtests > "$d/after" || exit 1
    CAPMAX=3 CAPFIRST=0 testcap a.test.sh b.test.sh c.test.sh d.test.sh e.test.sh || exit 1
    printf "%s|%s\n" "${CAPFILES[*]}" "$CAPLEFT" > "$d/rank2"
    stdb() { return 1; }
    CAPMAX=3 CAPFIRST=0 testcap a.test.sh b.test.sh c.test.sh d.test.sh e.test.sh || exit 1
    printf "%s|%s\n" "${CAPFILES[*]}" "$CAPLEFT" > "$d/fallback"'
  [ "$RC" = 0 ] || fail "testcap() harness failed: $(cat "$T/$CASE/run.out" 2>&1)"
  [ "$(cat "$T/$CASE/rank0")" = 'e.test.sh c.test.sh b.test.sh|2' ] \
    || fail "testcap() CAPFIRST=0 did not rank retried+cards fail and pass-with-rerun failures first: $(cat "$T/$CASE/rank0")"
  [ "$(cat "$T/$CASE/rank1")" = 'a.test.sh e.test.sh c.test.sh|2' ] \
    || fail "testcap() CAPFIRST=1 did not preserve the first file before failure ranking: $(cat "$T/$CASE/rank1")"
  [ "$(jq -rs '[.[].card] | join(",")' "$T/$CASE/before")" = 'r1,r2,c1,c2,c3' ] \
    || fail "stdb ask failedtests before retried append returned unexpected cards: $(cat "$T/$CASE/before")"
  [ "$(jq -rs '[.[].card] | join(",")' "$T/$CASE/after")" = 'r1,r2,r4,c1,c2,c3' ] \
    || fail "stdb ask failedtests returned stale cache after retried.jsonl changed: $(cat "$T/$CASE/after")"
  [ "$(cat "$T/$CASE/rank2")" = 'd.test.sh e.test.sh c.test.sh|2' ] \
    || fail "testcap() did not re-rank after retried.jsonl appended a newer failure: $(cat "$T/$CASE/rank2")"
  [ "$(cat "$T/$CASE/fallback")" = 'a.test.sh b.test.sh c.test.sh|2' ] \
    || fail "testcap() did not fall back to input order when stdb ask failedtests failed: $(cat "$T/$CASE/fallback")"
}

# Bug: testcap() ranked the failure of a line the record check marked unknown (a newer engine wrote it), which recs()
# leaves out, so that file took the last place under the cap from a file with a failure this engine knows. The check
# changes the marks alone, not cards.jsonl, so a kept answer of stdb() from before it must not be used either: bug, a
# cache key without --unknown. testcap() asks in a subshell, which keeps nothing for the next call, so the case first
# asks in the engine's shell itself, and the subshell of each testcap() inherits that answer.
t_testcapunknown() {
  setup '[]'
  cardrecline c1 1 test 2026-11-01T00:00:00Z '{"result":"fail","failures":{"of":3,"timeout":null,"files":[{"file":"b.test.sh","cases":[]}]}}'
  cardrecline c2 2 test 2026-11-02T00:00:00Z '{"result":"fail","failures":{"of":3,"timeout":null,"files":[{"file":"c.test.sh","cases":[]}]},"zzzNew":1}'
  # shellcheck disable=SC2016 # expanded inside fx_in's engine shell
  fx_in 'stdb ask failedtests > /dev/null || exit 1
    CAPMAX=1 CAPFIRST=0 testcap a.test.sh b.test.sh c.test.sh || exit 1
    echo "before ${CAPFILES[*]}"
    check || exit 1
    CAPMAX=1 CAPFIRST=0 testcap a.test.sh b.test.sh c.test.sh || exit 1
    echo "after ${CAPFILES[*]}"'
  [ "$RC" = 0 ] && [ "$(grep -E '^(before|after) ' "$T/$CASE/run.out")" = $'before c.test.sh\nafter b.test.sh' ] \
    || fail "testcap() with c2's newest failure (c.test.sh) marked unknown by the check did not give b.test.sh of c1: $(cat "$T/$CASE/run.out")"
}
