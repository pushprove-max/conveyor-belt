#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the loop's push turn (pushturn(), lib/push.sh) when another writer or the network acts on the push
# between turns: a Push now refused after the loop's push job ended does not hide why that job did not start
# (pushended(), $PUSHLOOP); a transport failure of the immediate push of a failed run's fix card does not put that
# landing back on the batch schedule (pushfixowed()); a push block filed again on the same commit (Push now) keeps its
# blocked fix card, with the new push's log (redfix.sh pushred(); one that takes a blocked main-red fix card's entry
# closes that card: t_pushblockblockedred, pushblockfix.test.sh). The
# fixtures are pushtests.test.sh's (pushfix, pushnow, PUSHTURN, STUBPUSH), in helpers/pushtests.sh, and
# pushflaky.test.sh's (pfix), in helpers/pushflaky.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushflaky.sh"

# A pick during the second landing search used to give the fix session only the first file.
t_pushredtogether() {
  pushfix true
  tune '.test.wholeCommands = []'
  loop control rules push=on pushbatch=on pushbatchtests=all >/dev/null || fail "batch rules"
  printf '%s\n' '{"reds":[]}' > "$ST/mainred.json"
  # Both files fail twice at the tip and pass on its parent. Stop inside the second parent run.
  printf '%s\n' 'grep -qx good lib/cart.js' > "$STUB/one"
  pushnow '
    eval "orig_$(declare -f pushfile)"
    first=""
    pushfile() {
      if [ "${3:-}" = 1 ]; then
        if [ -n "$first" ] && [ "$first" != "$2" ]; then
          jq -e ".reds == []" "$MAINRED" > /dev/null || exit 72
          exit 73
        fi
        first=$2
      fi
      orig_pushfile "$@"
    }
    cd "$R" && pushtests c2 2 "$l2" "$base"
  '
  [ "$?" = 73 ] && jq -e '.reds == []' "$ST/mainred.json" >/dev/null ||
    fail "interrupted search exposed a partial fix or missed the second file: $(cat "$ST/mainred.json" "$T/$CASE/push.out")"
  pushnow
  fx_in "redissue $l2"
  jq -e '.body | contains("lib/cart.test.js") and contains("lib/cart-all.test.js")' "$T/$CASE/run.out" >/dev/null ||
    fail "retry lost a failed file in the fix brief: $(cat "$T/$CASE/run.out" "$T/$CASE/push.out")"
}

# Refusing a shared helper used to drop the real test failure from the same push.
t_pushredhelper() {
  pushfix true
  tune '.tests.patterns = ["tests/"]'
  mkdir -p "$R/tests/helpers" &&
    echo 'grep -qx good lib/cart.js' > "$R/tests/helpers/cart.js" &&
    echo 'bash tests/helpers/cart.js' > "$R/tests/cart.test.js" &&
    git -C "$R" add tests && git -C "$R" commit -qm tests || fail "shared helper fixture"
  loop control rules push=on pushbatch=on pushbatchtests=all >/dev/null || fail "batch rules"
  pushnow
  grep -qF 'tests/helpers/cart.js is a shared test helper' "$T/$CASE/push.out" &&
    jq -e '[.reds[].cases[].file] | index("tests/cart.test.js") != null and index("tests/helpers/cart.js") == null' "$ST/mainred.json" >/dev/null ||
    fail "helper refusal lost or misfiled a push failure: $(cat "$T/$CASE/push.out" "$ST/mainred.json")"
}

# A lost answer after the fetch left the worker busy, preventing the loop from sending another turn.
t_pushbusyretry() {
  setup '[]'
  fx_in 'recorddir=$STUB worker=1 nopack="" new="" IDLE=600
    check() { :; }
    packturn() { :; }
    restartdue() { :; }
    pushbatch() { return 1; }
    checkheld() { return 0; }
    # A held push sets no busy mark of its own, so the stand-in leaves the mark that the worker must clear.
    pushfillturn() { [ -n "$owed" ] || return 1; : > "$PUSHSTATE.busy"; pushbusy || exit 3; fetched=1; }
    readowed() {
      if [ -z "${fetched:-}" ]; then owed="c7 7 abc"
      elif [ -z "${lost:-}" ]; then lost=1; return 69
      else pushbusy && exit 4; owed=""; fi
    }
    pushworker <<< "turn 1
stop" && [ -n "${lost:-}" ] && [ -s "$PUSHSTATE" ] && ! pushbusy'
  [ "$RC" = 0 ] || fail "worker stayed busy or missed the next turn after losing owed (rc $RC): $(tail "$T/$CASE/run.out")"
}

# Bug it catches: the loop read why its push job did not start from $PUSHLAST, which a Push now refused (a full test
# run holds its lock) writes too. Refused between the job's end and the loop's next turn, it hid the loop's why (the
# rule Push when a card lands turned off as the job started), so once the rule was on again the same landing waited
# for the pack's pushRetry time though no push had gone. The rule is turned off in a stand-in of holdtake(), which
# push() calls first; the refusal is made through the real push-now, with the full test's lock held, before pushended().
t_pushloopwhynow() {
  pushfix true
  loop control rules push=on > /dev/null || fail "control rules push=on failed"
  # shellcheck disable=SC2016 # run by pushnow in the loop's shell
  pushnow 'nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600
    eval "orig_$(declare -f holdtake)"
    holdtake() { bash "$SRC/conveyor.sh" control rules push=off > /dev/null; orig_holdtake; }
    pushturn > /dev/null 2>&1; [ -z "$pusher" ] || wait "$pusher"
    mkdir -p "$CARDS/fulltest"; exec {fl}>>"$FULLTEST.lock"; flock "$fl"; bash "$SRC/conveyor.sh" push-now > /dev/null 2>&1; exec {fl}>&-
    echo "last: $(jq -r .by "$PUSHLAST")"
    pushended
    bash "$SRC/conveyor.sh" control rules push=on > /dev/null
    '"$STUBPUSH"'pushturn; [ -z "$pusher" ] || wait "$pusher"; jq -r .held "$PUSHWAIT"' # wait: the stub push runs in the background and writes pushcalls, read below
  [ "$(head -n 1 "$T/$CASE/push.out")" = "last: now" ] \
    || fail "the refused Push now did not write the last push before the loop's turn: $(cat "$T/$CASE/push.out")"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "c2 2" ] && [ "$(tail -n 1 "$T/$CASE/push.out")" = null ] \
    || fail "after a Push now refused between the loop's turns, the turn with the rule on again did not start the push: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Bug it catches: the fix card of a failed run before the push landed (5 landings due, 3 landed), its immediate push
# met no remote (kind transport), and that push line, as the last one, hid the failed check the fix card's case names,
# so the next turn held the landing for the rule Push after a combined test run instead of trying it again. The
# transport line is the one push() records (record(), lib/records.sh).
t_pushfixtransport() {
  local l3 c
  pushfix true
  loop control rules push=on pushbatch=on pushbatchwhen=5 > /dev/null || fail "control rules push=on pushbatch=on pushbatchwhen=5 failed"
  pushnow
  [ "$(st 'select(.step == "push") | "\(.kind) \(.check)"')" = "check lib/cart.test.js" ] \
    || fail "the run before the push did not fail lib/cart.test.js: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  fx_in 'cd "$R" && locked redpick'; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] || fail "the main-fix card of the failed run was not picked: $(cat "$T/$CASE/run.out")"
  echo good > "$R/lib/cart.js" && git -C "$R" commit -qam fix && l3=$(git -C "$R" rev-parse HEAD) || fail "the fix could not be committed"
  fx_in "append \"\$(line $c 0 landed ok '{\"sha\":\"$l3\",\"product\":true}')\""; [ "$RC" = 0 ] || fail "the fix card's landed line could not be written: $(cat "$T/$CASE/run.out")"
  fx_in "record $c 0 push fail '{\"sha\":\"$l3\",\"reason\":\"the remote could not be reached\",\"sec\":1,\"kind\":\"transport\"}'"
  [ "$RC" = 0 ] || fail "the transport failure could not be recorded: $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "$c 0" ] && [ "$(cat "$T/$CASE/push.out")" = null ] \
    || fail "after a transport failure, the landed fix card $c was held for the batch rule: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Main-red fix card <card>'s picked line, then its blocked line, in the card records.
blockedfix() { # <card>
  jq -cn --arg c "$1" '{card: $c, issue: 0, step: "picked", time: "2026-11-18T10:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", mainRed: "x"},
    {card: $c, issue: 0, step: "blocked", time: "2026-11-18T10:02:00Z", tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "tests failed"}' >> "$ST/cards.jsonl"
}

# Bug it catches: Push now (pushnow(), lib/fulltest.sh) pushes a commit the loop holds again, and its check fails the
# same way. pushred() skipped the entry's blocked fix card cf and set its card to null, so redpick() started a second
# fix card for the same failure and left cf with no entry. The block filed again keeps cf, and the pick starts none.
# Bug it catches too: the kept entry kept the first push's log, which push() prunes, so cf's retry read a gone log
# (redissue()): the entry takes the new push's log and reason.
t_pushnowsameblock() {
  local l1
  pfix
  jq -cn --arg s "$l1" '{reds: [{sha: $s, cases: [], card: "cf", push: {check: "typecheck-web", card: "c1", issue: 1, log: "old.log", reason: "old"}}]}' > "$ST/mainred.json"
  blockedfix cf
  fx_in "cd \"\$R\" && pushred $l1 typecheck-web c1 1 new.log again && locked redpick"
  [ "$RC" = 0 ] && [ "$(jq -c '[.reds[] | .card, .push.log, .push.reason]' "$ST/mainred.json")" = '["cf","new.log","again"]' ] && [ "$(st 'select(.step == "picked") | .card')" = cf ] \
    || fail "pushred $l1 typecheck-web c1 1 new.log again, its fix card cf blocked, then redpick: the entry did not keep cf with the new log and reason, or a second fix card was picked:$(cat "$T/$CASE/run.out" "$ST/mainred.json")"
}
