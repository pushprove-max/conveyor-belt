#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A machine hold lost the ready file. The next pass went unrecorded and a move of main ran the tests a third time.
t_landrecover() {
  ckpt ready_to_land
  local base
  base=$(git -C "$R" rev-parse HEAD)
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT br="" issue=$(jq -c ".[0]" "$STUB/issues.json") sprompt="" me=$BASHPID
    cmsg=$(jq -r .msg "$wt.ready") envelope=$(jq -c "{issue,msg,extra}" "$wt.ready")
    go=end last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() cland="" parsecheck="" fileup="" cwaived=""
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" tmain="" docpass="" mk="" runs=0
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }
    slowtests() { :; }; testrulespass() { :; }; zerobounce() { return 0; }
    tests() { runs=$((runs + 1)); [ "$runs" -le 2 ] || exit 10; }
    # The mutation step can fail after tested() has already published a pass.
    mutstep() { [ "$runs" != 1 ]; }
    voidrun() { return 1; }; testfails() { echo "{}"; }; failline() { echo "{}"; }; passrec() { echo "{}"; }
    verdicts() { echo "{\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"machine\"}]}"; }
    repairlane() { readysince "$wt" >/dev/null || exit 11; return 2; }
    holdwaited() {
      # Run the claim reader in another process while the card is held, before a retry can publish a pass.
      ( if readysince "$wt" || testedhere "$wt"; then exit 1; fi
        [ ! -e "$wt.whole" ] && [ "$(jq -c "{issue,msg,extra}" "$wt.ready")" = "$envelope" ]
      ) & wait "$!" || exit 12
      echo held
    }
    releasewait() {
      [ ! -e moved ] || return 0
      echo moved > moved && git add moved && git commit -qm moved || exit 13
    }
    cardlanding
    echo "$go $runs"'
  [ "$RC" = 0 ] && grep -qx held "$T/$CASE/run.out" && grep -qx "landed 2" "$T/$CASE/run.out" \
    && [ "$(git -C "$R" show main:moved)" = moved ] && [ "$(git -C "$R" show main:a.txt | tail -1)" = two ] \
    && [ "$(st 'select(.card == "c7" and .step == "landed") | .passedOn')" = "$base" ] \
    || fail "recovery exposed or lost the pass, or repeated the run after main moved (exit $RC): $(cat "$T/$CASE/run.out")"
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
