#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the loop's push turn (pushturn(), lib/push.sh) when another writer or the network acts on the push
# between turns: a Push now refused after the loop's push job ended does not hide why that job did not start
# (pushended(), $PUSHLOOP); a transport failure of the immediate push of a failed run's fix card does not put that
# landing back on the batch schedule (pushfixowed()). The fixtures are pushtests.test.sh's (pushfix, pushnow, PUSHTURN,
# STUBPUSH), in helpers/pushtests.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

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
    '"$STUBPUSH"'pushturn; jq -r .held "$PUSHWAIT"'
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
