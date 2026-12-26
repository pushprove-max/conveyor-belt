#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# land step of a main-red fix card (cardland(), lib/cardland.sh), the docs-only rebuild's test pass (cardlanding(),
# lib/cardland.sh) and the owner's skip-tests fix (skiptests(), lib/skiptests.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a main-red fix card (c7) that went on because another open card (cother) held the case it fails on
# main (redelse(), from the real cardfailed()) landed though cother was shut after its waits (`reading fresh`, just
# before land()), main unchanged: no card was left to fix the case. cother is shut there by the real shut(), under
# the records' lock; the real land() must refuse c7 (REDGONE), main must not move, and c7 must lose only its pass and
# go round to run its tests again (go=again). The run's own steps around the verdicts are stubbed, as in
# t_mainredfailclaim (mainredhold.test.sh).
t_h2redshut() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq -cn "{reds: [{sha: \"s\", card: \"c7\", cases: [{case: \"b.test: own\"}]}, {sha: \"s\", card: \"cother\", cases: [{case: \"a.test: one\"}]}]}" > "$MAINRED"
    record cother 0 picked ok "{\"mainRed\": \"s\"}"; record cother 0 blocked fail "{\"reason\": \"its fix rounds were used\"}"
    git -C "$R" rev-parse HEAD > "$T/$CASE/before"
    c=c7 n=0 br="" wt=$FXWT rc=1 own="" sec=1 issue="" go=end last="" fileup="" dec="" left="" yesfrom="" ro="[]" cwaived="" tskip="" cmsg=$(jq -r .msg "$FXWT.ready") redt="" redout=""
    depsmissing() { :; }; voidrun() { return 1; }; testfails() { echo "{}"; }; failline() { echo "{}"; }; testrulespass() { :; }
    verdicts() { echo "{\"mainRun\":{\"sha\":\"s\"},\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"main\"}]}"; }
    cardfailed; [ -n "$redt" ] || echo "fixture: cardfailed() did not go on by redelse()"
    tested "$wt" || exit 1
    reading() { { locked shut cother "[]" && ! redopen cother; } > /dev/null 2>&1 || echo "fixture: cother could not be shut" > "$T/$CASE/shut"; }
    last=1 isfu="" merged="" earlier="" res=NO-GO
    printf "%s\n" "[P2] a.txt:7 wrong value" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
    cardland; echo "go=$go"
    echo "pending=$left$dec$fileup"'
  # A GO after the retry must not file the refused NO-GO's findings.
  grep -qx 'pending=' "$T/$CASE/run.out" || fail "REDGONE kept stale findings: $(cat "$T/$CASE/run.out")"
  ! grep -q '^fixture:' "$T/$CASE/run.out" || fail "the fixture did not set up a pass by redelse(): $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/shut" ] || fail "the fixture's shut of cother at reading fresh did not close it: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" rev-parse HEAD)" = "$(cat "$T/$CASE/before")" ] || fail "the fix card landed after the card that held its case was shut: $(cat "$T/$CASE/run.out")"
  grep -qx 'go=again' "$T/$CASE/run.out" && jq -e '.msg and .extra and (has("tested") | not)' "$FXWT.ready" >/dev/null \
    || fail "the fix card did not clear only its pass and go round to test again: $(cat "$T/$CASE/run.out")"
  # Bug it catches (self-heals h843e91e32c66): landrefused() had no case for REDGONE, so no land refused line was recorded.
  jq -se 'any(.card == "c7" and .step == "land" and .result == "refused" and .reason == "redgone" and (.sec | type == "number" and . >= 0))' "$ST/cards.jsonl" >/dev/null \
    || fail "the REDGONE landing refusal left no land refused line with reason redgone: $(st 'select(.card == "c7")')"
}

# Bug it catches: back from a docs-only landing rebuild (docpass), cardlanding() ran the push hook while the parse
# check of the merge (parsecheck) was still due, and the landing gate (cardtest(): mergeparse(), then pushgate()) ran it
# again. It must keep the test pass and leave the push checks to the landing gate, which runs the hook (pushgaterun())
# once, after the parse check (parses()); the log fails too if cardtest() stops calling pushgate(). settle() moves
# nothing (0); the lint and contract gates pass; a product check that fails ends the pass (block() logs it).
t_h2docspush() {
  setup '[]'
  fx_wt 'echo more >> doc.md; echo two >> a.txt' doc.md '# doc' a.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'pushgaterun() { echo push >> "$T/$CASE/push"; return 0; }; parses() { echo parse >> "$T/$CASE/push"; return 0; }
    redbrief() { :; }; settle() { return 0; }; lintgate() { return 0; }; contractgate() { return 0; }; began() { :; }
    checks() { return 1; }; block() { echo "block $4"; }; tmain=""
    echo "{\"issue\": 7}" > "$FXWT.ready"; parsecheck=1
    c=c7 n=7 br="" wt=$FXWT sprompt="" issue="" docs=$(cardpatch "$FXWT" ":(exclude)*.md") docpass=$(git -C "$FXWT" rev-parse HEAD)
    cardlanding'
  [ "$(tr '\n' , < "$T/$CASE/push" 2>/dev/null)" = "parse,push," ] \
    || fail "the push hook of a docs-only rebuild did not run once, after the parse check: $(cat "$T/$CASE/push" "$T/$CASE/run.out" 2>&1)"
  jq -e '.tested == true' "$FXWT.ready" > /dev/null 2>&1 || fail "cardlanding() did not keep the test pass of a docs-only rebuild: $(cat "$FXWT.ready" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: `skip-tests fix` said the card goes to a fix round, but a card that has had its TESTFIXES fix rounds
# (testroute(): block), or whose failures repeat a run's from before an earlier fix round (testroute(): repeat), is
# blocked. The command cannot read the card's own count or runs, so its line must name both outcomes.
# skiprun() and ownfailed() are stubbed: the run is a real process, as the command sends it TERM.
t_h2skipfix() {
  setup '[]'; mkdir -p "$T/$CASE/cards" || fail "the cards folder"
  local p; sleep 60 & p=$! # sleep: no wait, the stand-in test run that the command sends TERM to; killed below
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'skiprun() { echo "'"$p"'"; }; ownfailed() { return 0; }
    skiptests c7 fix'
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
  grep -q 'goes to a fix round' "$T/$CASE/run.out" && grep -q "blocked with them instead if it has had its [0-9]* fix rounds for failed tests" "$T/$CASE/run.out" \
    || fail "skip-tests fix did not say that a card past its last fix round is blocked: $(cat "$T/$CASE/run.out")"
  grep -q "or if they repeat those of a run before an earlier fix round on the same base commit, main commit and staged tree" "$T/$CASE/run.out" \
    || fail "skip-tests fix did not say that repeating failures block only on the same base commit, main commit and staged tree: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals hd783931a82c3): watch() read <live>.act only at the top of the loop before sleep LIVE.
# When judgeact() wrote the CLI action and Codex emitted item.started during that sleep, watch() wrote .last with the
# Git action (JUDGEGIT) still pinned. Each write of c7.live is captured as mv moves c7.live.tmp into place; every write
# with .last set must already carry CALLACT, never JUDGEGIT.
t_h2judgeact() {
  setup '[]'; mkdir -p "$T/$CASE/cards" && mkfifo "$T/$CASE/ready" "$T/$CASE/done" || fail "fixture setup"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'LIVE=0.2 STUCK=60 wt=$CARDS/c7; : > "$wt.judge.events"; : > "$T/$CASE/writes.jsonl"
    judgeact "$wt" "$JUDGEGIT"
    mv() {
      command mv "$@" || return
      if [ "${2:-}" = "$wt.live" ] || [ "${3:-}" = "$wt.live" ]; then
        cat "$wt.live" >> "$T/$CASE/writes.jsonl"
        if [ ! -e "$T/$CASE/sent" ]; then : > "$T/$CASE/sent"; echo go > "$T/$CASE/ready"
        elif [ ! -e "$T/$CASE/ended" ] && jq -e ".last != null" "$wt.live" >/dev/null 2>&1; then : > "$T/$CASE/ended"; echo go > "$T/$CASE/done"; fi
      fi
    }
    ( read -r -t 15 _ < "$T/$CASE/ready" || exit 1
      judgeact "$wt" "the judge reads the findings"
      printf "%s\n" "{\"type\":\"item.started\",\"item\":{\"type\":\"command_execution\",\"command\":\"git diff\"}}" >> "$wt.judge.events"
      read -r -t 15 _ < "$T/$CASE/done" || exit 0 ) &
    watch $! "$wt.judge.events" "$wt.live" review gpt-5 "" medium codex'
  [ "$RC" = 0 ] && [ -s "$T/$CASE/writes.jsonl" ] || fail "watch() did not run cleanly (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -se 'any(.[]; .last != null) and all(.[] | select(.last != null); .action == "the judge reads the findings")' "$T/$CASE/writes.jsonl" >/dev/null \
    || fail "watch() wrote a live record with .last set while the Git action was still pinned: $(cat "$T/$CASE/writes.jsonl")"
}

# Bug it catches (self-heals h001b7055387d): rednochange() called redpushrun() without opening a Test step (began test),
# so the snapshot dropped both the slot-wait and pre-push hook live records written by pushgatelive() after settle()'s
# fit failure line. Both snapshots taken while the slot is held and while the hook runs must expose .belt[0].live.action.
t_h2rednochangesnap() {
  setup '[]'
  local sha p=$T/$CASE/slots hp gp snap1 snap2
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$T/$CASE/cards" "$p" && : >> "$p/1" && mkfifo "$T/$CASE/go_hook" \
    && git -C "$R" worktree add -q --detach "$T/$CASE/cards/cfix" HEAD || fail "fixture setup failed"
  # Pre-push hook signals at_hook and blocks on the go_hook FIFO so the snapshot reads the live record with no polling.
  printf '%s\n' '#!/usr/bin/env bash' ": > \"$T/$CASE/at_hook\"; read -r -t 30 _ < \"$T/$CASE/go_hook\"; exit 0" \
    > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" || fail "pre-push hook"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && pushred "'"$sha"'" typecheck-web c1 1 && jq -c ".reds[0].card = \"cfix\"" "$MAINRED" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED"
    record cfix 0 picked ok "{\"mainRed\":\"'"$sha"'\",\"title\":\"Push blocked: typecheck-web fails on main\"}"
    record cfix 0 fit failed "{\"fitKind\":\"session\",\"sec\":1}"'
  [ "$RC" = 0 ] || fail "mainred record setup failed (rc $RC): $(cat "$T/$CASE/run.out")"
  ( exec 8>>"$p/1" && flock 8 && ev_wait slotfree 60 ) & hp=$!
  wait_until "! flock -n $(printf %q "$p/1") true" || { kill "$hp"; wait "$hp"; fail "the test slot was not held"; }
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ( fx_in 'cd "$R"; unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:'"$p"'
    rednochange cfix 0 "$CARDS/cfix" "fix: left no change" ""' ) > "$T/$CASE/nc.out" 2>&1 & gp=$!
  wait_until '[ "$(jq -r .action "$T/$CASE/cards/cfix.live" 2>/dev/null)" = "waiting for a test slot (1 of 1 in use)" ]' \
    || { ev_signal slotfree; echo go > "$T/$CASE/go_hook"; wait "$hp" "$gp"; fail "rednochange did not write slot-wait live record: $(cat "$T/$CASE/nc.out" "$T/$CASE/run.out" 2>&1)"; }
  snap1=$(loop snapshot --fresh | jq -r '.belt[] | select(.card == "cfix") | .live.action // "null"')
  ev_signal slotfree
  wait_until '[ -e "$T/$CASE/at_hook" ]' \
    || { echo go > "$T/$CASE/go_hook"; wait "$hp" "$gp"; fail "rednochange did not reach pre-push hook: $(cat "$T/$CASE/nc.out" "$T/$CASE/run.out" 2>&1)"; }
  snap2=$(loop snapshot --fresh | jq -r '.belt[] | select(.card == "cfix") | .live.action // "null"')
  echo go > "$T/$CASE/go_hook"; wait "$hp" "$gp"
  [ "$snap1" = "waiting for a test slot (1 of 1 in use)" ] \
    || fail "snapshot hid rednochange() slot-wait live record: got '$snap1'"
  [ "$snap2" = "running main's pre-push hook on main at ${sha:0:12}" ] \
    || fail "snapshot hid rednochange() push-check live record: got '$snap2'"
}

# Bug it catches (self-heals h4331d360dfd2): retry on a card closed as replaced (SWAPPED) always said main stays red
# until the replacement card lands, even after the replacement card already landed (live or archived) or its entry left
# mainred.json.
t_h2swappedretry() {
  setup '[]'
  local s old=c20260101T000001-main-0 rep=c20260101T000002-main-0 out1 out2 out3 out4
  s=$(git -C "$R" rev-parse HEAD)
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq -cn --arg s "'"$s"'" --arg r "'"$rep"'" "{reds: [{sha: \$s, cases: [{case: \"a.test: one\"}], push: {check: \"typecheck-web\", card: \"c1\", issue: 1}, card: \$r}]}" > "$MAINRED"
    record "'"$old"'" 0 picked ok "{\"mainRed\":\"'"$s"'\"}"
    record "'"$old"'" 0 closed ok "{\"reason\":\"${SWAPPED}typecheck-web on '"${s:0:12}"' gave its main-red entry a new fix card, which clears its cases too\"}"
    record "'"$rep"'" 0 picked ok "{\"mainRed\":\"'"$s"'\"}"'
  [ "$RC" = 0 ] || fail "setup failed (rc $RC): $(cat "$T/$CASE/run.out")"
  ! out1=$(loop retry "$old" 2>&1) || fail "retry $old succeeded while $rep was open: $out1"
  [[ $out1 == *"$old closed as replaced"*"$rep"*'main stays red until that card lands'* ]] \
    || fail "retry $old while $rep is open did not say main stays red until $rep lands: $out1"
  # Replacement card lands (live record).
  fx_in 'record "'"$rep"'" 0 landed ok "{\"sha\":\"'"$s"'\",\"product\":false}"'
  [ "$RC" = 0 ] || fail "landed record failed (rc $RC): $(cat "$T/$CASE/run.out")"
  ! out2=$(loop retry "$old" 2>&1) || fail "retry $old succeeded after $rep landed: $out2"
  [[ $out2 == *"$old closed as replaced"*"$rep"*'already landed'* ]] && [[ $out2 != *'main stays red'* ]] \
    || fail "retry $old after $rep landed still reported main stays red or omitted already landed: $out2"
  # Replacement card's lines archived to ended list ($ENDED).
  fx_in 'mkdir -p "${ENDED%/*}" && stdb ask card "'"$rep"'" > "$ENDED"
    stdb ask lines cards | jq -c --arg r "'"$rep"'" "select(.card != \$r)" > "$STATE.new" && mv -f "$STATE.new" "$STATE"'
  [ "$RC" = 0 ] || fail "archive failed (rc $RC): $(cat "$T/$CASE/run.out")"
  ! out3=$(loop retry "$old" 2>&1) || fail "retry $old succeeded after $rep archived: $out3"
  [[ $out3 == *"$old closed as replaced"*"$rep"*'already landed'* ]] && [[ $out3 != *'main stays red'* ]] \
    || fail "retry $old after $rep was archived did not read ended records or still reported main stays red: $out3"
  # Entry removed from mainred.json.
  echo '{"reds":[]}' > "$ST/mainred.json"
  ! out4=$(loop retry "$old" 2>&1) || fail "retry $old succeeded with entry gone: $out4"
  [[ $out4 == *"$old closed as replaced"* ]] && [[ $out4 != *'main stays red'* ]] \
    || fail "retry $old with missing mainred entry still reported main stays red: $out4"
}
