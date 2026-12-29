#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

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
