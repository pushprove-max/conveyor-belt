#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

landrecoverrun() { # <failure and recovery steps>
  ckpt ready_to_land
  local base expected=true
  [ -z "${2:-}" ] || expected+=$'\ntrue'
  base=$(git -C "$R" rev-parse HEAD)
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT br="" issue=$(jq -c ".[0]" "$STUB/issues.json") sprompt="" me=$BASHPID
    cmsg=$(jq -r .msg "$wt.ready") envelope=$(jq -c "{issue,msg,extra}" "$wt.ready")
    go=end last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() cland="" parsecheck="" fileup="" cwaived=""
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" tmain="" docpass="" mk="" runs=0
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }
    slowtests() { :; }; testrulespass() { :; }; zerobounce() { return 0; }
    voidrun() { return 1; }; testfails() { echo "{}"; }; failline() { echo "{}"; }; passrec() { echo "{}"; }
    '"$1"'
    releasewait() {
      testedhere "$wt" || exit 14
      [ "$runs" = 2 ] || return 0
      [ ! -e .conveyor/moved ] || return 0
      # A ready card passes us after Test. Its pack change forces another check of the same pass.
      echo moved > .conveyor/moved && git add -f .conveyor/moved && git commit -qm moved || exit 13
      echo "{\"pid\":$me,\"paths\":[\"a.txt\"],\"passed\":true,\"fit\":true}" > "$wt.claim"
    }
    cardlanding
    if [ "$go" = next ] && [ -n "$docpass" ]; then cardlanding; fi
    echo "$go $runs"'
  [ "$RC" = 0 ] && grep -qx "landed 2" "$T/$CASE/run.out" \
    && [ "$(st 'select(.card == "c7" and .step == "test" and .reused) | .reused')" = "$expected" ] \
    && [ "$(git -C "$R" show main:.conveyor/moved)" = moved ] && [ "$(git -C "$R" show main:a.txt | tail -1)" = two ] \
    && [ "$(st 'select(.card == "c7" and .step == "landed") | .passedOn')" = "$base" ] \
    || fail "recovery exposed or lost the pass, or repeated the run after main moved (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A machine hold lost the ready file. The next pass went unrecorded and a move of main ran the tests a third time.
t_landrecover() {
  # shellcheck disable=SC2016 # expanded in fx_in
  landrecoverrun '
    # Simulate a failed run with a pass already published, before the machine hold clears it.
    tests() {
      runs=$((runs + 1))
      [ "$runs" -le 2 ] || exit 10
      if [ "$runs" = 1 ]; then
        marktested "$c" "$n" "$wt" || exit 17
        return 1
      fi
    }
    mutstep() { exit 18; }
    verdicts() { echo "{\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"machine\"}]}"; }
    repairlane() {
      readysince "$wt" >/dev/null || exit 11
      # A machine hold at the give-way limit used to sleep with the claim held.
      jq ".gave = 3" "$wt.claim" > "$wt.new" && mv "$wt.new" "$wt.claim" || exit 15
      return 2
    }
    holdwaited() {
      jq -e ".held == false and .red and .gave == 3" "$wt.claim" >/dev/null || exit 16
      # Run the claim reader in another process while the card is held, before a retry can publish a pass.
      ( if readysince "$wt" || testedhere "$wt"; then exit 1; fi
        [ ! -e "$wt.whole" ] && [ "$(jq -c "{issue,msg,extra}" "$wt.ready")" = "$envelope" ]
      ) & wait "$!" || exit 12
      echo held
    }'
  grep -qx held "$T/$CASE/run.out" || fail "the card never waited for the repair lane"
}

# A contract retry erased the review. Neither repairlane nor mainfailure marked its recovered pass.
t_landrecovermain() {
  # shellcheck disable=SC2016 # expanded in fx_in
  landrecoverrun '
    tests() {
      runs=$((runs + 1))
      [ "$runs" -le 2 ] && ! testedhere "$wt" && [ "$(jq -c "{issue,msg,extra}" "$wt.ready")" = "$envelope" ] || exit 10
      return 1
    }
    verdicts() {
      local verdict=machine
      [ "$runs" = 1 ] || verdict=main
      echo "{\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"$verdict\"}]}"
    }
    repairlane() { REPAIRED="passed controls"; }
    res=GO
    # A Markdown conflict reuses the pass in a new landing call, which lost the main failure.
    original=$(declare -f cardland)
    eval "${original/#cardland/original_land}"
    cardland() {
      if [ "$runs" != 2 ] || [ -n "${clashed:-}" ]; then original_land; return; fi
      clashed=1
      docpass=$(passedcommit "$wt") && docs=$(cardpatch "$wt" ":(exclude)*.md") || exit 16
      go=next
    }
    contractrange() { CONTRACT_OUT="BLOCKED: retry"; [ "$runs" = 2 ]; }' docpass
  grep -q "fails on main too" <<<"$(st 'select(.step == "test") | .reason')" || fail "mainfailure did not accept the second run"
  grep -Fq "a.test: one (fails on main too)" <<<"$(st 'select(.step == "landed") | .reason')" || fail "reusing the recovered pass lost the landed reason"
}

# Losing the review record must not report a saved pass.
t_landmissingready() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'readyrm "$FXWT" && ! tested "$FXWT"'
  [ "$RC" = 0 ] || fail "tested accepted a missing ready file"
}

# A moved-main retry needs its ready file until a failed product check sends it back for a fix and a new review.
t_landrecoverfix() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT br="" issue=$(jq -c ".[0]" "$STUB/issues.json") sprompt="" me=$BASHPID
    go=end docpass="" tmain="" tfix="" fixed=0 voids=0 repaired="" sec=0 mainsec=0 waitsec=0
    cardtest() {
      if [ -z "$tmain" ]; then
        git commit -qm moved --allow-empty || exit 10
        rc=1 own="" go=""
      else
        trc=1 go=again
      fi
    }
    voidrun() { return 1; }; testfails() { echo "{}"; }; failline() { echo "{}"; }; testrulespass() { :; }
    verdicts() {
      if [ -n "$tmain" ] && [ -f "$wt.ready" ]; then echo retained > "$STUB/retry"; fi
      echo "{\"verdicts\":[]}"
    }
    session() { echo "{}"; }; mutsession() { echo "{}"; }; checked() { return 0; }
    cardlanding
    echo "$go $tfix"'
  [ "$RC" = 0 ] && [ -s "$STUB/retry" ] && grep -qx "next 1" "$T/$CASE/run.out" && [ ! -e "$FXWT.ready" ] \
    || fail "ready file lost on retry or kept across review restart (exit $RC): $(cat "$T/$CASE/run.out")"
}

landmovedfailure() { # <second verdict or empty for a failed read> <expected steps> [clash]
  ckpt ready_to_land
  [ -z "${3:-}" ] || touch "$STUB/clash"
  printf '%s\n' "$1" > "$STUB/verdict"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT br="" issue=$(jq -c ".[0]" "$STUB/issues.json") sprompt="" me=$BASHPID
    go=end docpass="" tmain="" tfix="" fixed=0 voids=0 repaired="" mainsec=0 waitsec=0 parsecheck=""
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; treecheck() { :; }
    voidrun() { return 1; }; failline() { echo "{}"; }; testrulespass() { :; }
    onmain() {
      [ "$(git -C "$wt" rev-parse HEAD)" = "$(git rev-parse main)" ] &&
        grep -qx two "$wt/a.txt" && echo "$1" >> "$STUB/steps"
    }
    tests() {
      if [ -e "$STUB/clash" ]; then
        echo moved >> a.txt && git commit -qam moved || exit 10
      elif [ -e moved ]; then onmain retry; exit $?
      else echo moved > moved && git add moved && git commit -qm moved || exit 10
      fi
      echo "original output" > "$wt.test"
      return 1
    }
    testfails() { echo "{\"files\":[{\"file\":\"a.test\",\"cases\":[{\"line\":\"one\"},{\"line\":\"two\"}]}],\"notRun\":[\"b.test\"]}"; }
    verdicts() {
      local v; v=$(cat "$STUB/verdict")
      [ -n "$v" ] || return 1
      echo "{\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"main\"},{\"case\":\"a.test: two\",\"verdict\":\"$v\"}]}"
    }
    session() {
      if [ -e "$STUB/clash" ]; then
        echo "${4:-$3}" >> "$STUB/steps"
        if [ "$3" = fix ]; then git -C "$wt" show HEAD:a.txt > "$wt/a.txt" && echo two >> "$wt/a.txt"; fi
      else onmain "$4" || return 1
      fi
      echo "$2" > "$STUB/prompt" && echo "{}"
    }
    mutsession() { echo "{}"; }; checked() { return 0; }
    cardlanding
    if [ -e "$STUB/clash" ]; then
      [ "$go" = next ] && [ "$tmain" = 1 ] || exit 11
      cardlanding
    fi'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/steps" 2>&1)" = "$2" ] \
    || fail "expected $2 on the fitted change after verdict '$1' (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A single card failure must reach the fix on new main without a retry or loss of the original evidence.
t_landmovedcard() {
  landmovedfailure card testFix
  [ "$(jq -r .base "$FXWT.testsigs")" = "$(git -C "$R" rev-parse main^)" ] \
    || fail "the repeat check attributed the original failure to the new main"
  grep -q 'changed tests fail (exit 1)' "$STUB/prompt" && grep -qx 'original output' "$STUB/prompt" &&
    grep -qx -- '- a.test: one: main' "$STUB/prompt" && grep -qx -- '- a.test: two: card' "$STUB/prompt" \
    || fail "the fix lost the failed run or its verdicts: $(cat "$STUB/prompt")"
}

# An incomplete run with only main and slow failures must retry before a fix.
t_landmovedslow() { landmovedfailure slow retry; }

# An unreadable verdict must not count as proof that the card broke a case.
t_landmovedunknown() { landmovedfailure "" retry; }

# A conflict must not let a busy main send the card through another fit instead of its test fix.
t_landmovedclash() { landmovedfailure card $'fix\ntestFix' clash; }

# Bug it catches (#4535): cardfailed() logged sec, wait, slotWait and run on the test fail line, then mainfailure()
# cleared rc=0 and cardlanding() called recordtestpass() reusing the exact same durations, double-counting them across
# the two lines. Both failure evidence and pass outcome must be kept while summed sec, slotWait, wait and run equal 1x.
t_landmainrednosecdbl() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT br="" issue=$(jq -c ".[0]" "$STUB/issues.json") sprompt="" me=$BASHPID
    go=end docpass="" tmain="" tfix="" fixed=0 voids=0 repaired="" sec=0 mainsec=0 waitsec=0 res=GO mk="" away=""
    cardtest() {
      carriedsec="" sec=42 TEST_WAIT=15 TEST_RUN=27 TEST_STEPWAIT=15 TEST_STEPWAITAT="1000:1015 " TEST_STEPEND=1042
      ran=1 own=1 tskip="" repaired="" rc=1 go=""
    }
    voidrun() { return 1; }; testfails() { echo "{\"of\":1,\"timeout\":null,\"files\":[{\"file\":\"a.test\",\"cases\":[{\"name\":\"one\",\"line\":\"boom\"}]}]}"; }
    verdicts() { echo "{\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"main\"}]}"; }
    redcomplete() { return 0; }; testrulespass() { :; }; hiddentest() { return 0; }
    cardland() { go=""; }
    cardlanding'
  [ "$RC" = 0 ] || fail "main-red fallthrough failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -se '
    [.[] | select(.card == "c7" and .step == "test")] as $ts
    | ($ts | map(.result) == ["fail", "pass"])
    and ($ts[0] | .sec == 42 and .slotWait == 15 and .wait == 15 and .run == 27 and .slotWaitAt == [[1000, 1015]] and .runEnd == 1042
      and any(.waits[]?; .name == "slot" and .sec == 15))
    and ($ts[1] | .carriedSec == true and .sec == 0 and .slotWait == 0 and .wait == 0 and .run == 0
      and (has("slotWaitAt") | not) and (has("runEnd") | not)
      and ([.waits[]? | select(.name == "slot")] | length == 0)
      and (.reason | contains("fails on main too")))
    and (($ts | map(.sec) | add) == 42)
    and (($ts | map(.slotWait) | add) == 15)
    and (($ts | map(.wait) | add) == 15)
    and (($ts | map(.run) | add) == 27)' "$ST/cards.jsonl" >/dev/null \
    || fail "main-red pass-through double-counted sec/slotWait/run or dropped evidence: $(st 'select(.card == "c7" and .step == "test")')"
  recok "$ST/cards.jsonl" "main-red fallthrough"
}
