#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the loop's push turn (pushturn(), lib/push.sh) after a push that did not go: a failed run of every
# test file (pushbatchtests all) no longer holds main's commit once the owner picks the linked files (checkheld()); the
# fix card of a failed run before the push is named by health and pushed at once past the batch rule (pushfixowed(),
# redheld()); a push the rule Push when a card lands refused as it started is tried again at once once the rule is on
# (pushended()). The fixtures are pushtests.test.sh's (pushfix, pushnow, PUSHTURN, STUBPUSH), in helpers/pushtests.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# Bug it catches: a failed run before the push of every test file (pushbatchtests all) held main's commit after the
# owner set pushbatchtests=linked, so the run the owner picked never started until main moved. A third commit (no
# landing) makes lib/cart.js good again, so the linked lib/cart.test.js passes, and adds lib/other.test.js, linked to no
# landing, which fails. With all, the commit is held (the run would fail the same way); with linked, the next turn
# (pushturn(), the batch due at 2 landings) starts the push.
t_pushranallheld() {
  pushfix true
  echo good > "$R/lib/cart.js" && echo 'exit 1' > "$R/lib/other.test.js" && git -C "$R" add -A && git -C "$R" commit -qm other \
    || fail "the third commit could not be made"
  loop control rules push=on pushbatch=on pushbatchwhen=2 pushbatchtests=all > /dev/null || fail "control rules push=on pushbatch=on pushbatchwhen=2 pushbatchtests=all failed"
  pushnow
  [ -e "$T/$CASE/held" ] && [ "$(st 'select(.step == "push") | "\(.kind) \(.check)"')" = "check lib/other.test.js" ] \
    || fail "the failed run of every test file did not record lib/other.test.js and hold main's commit: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  loop control rules pushbatchtests=linked > /dev/null || fail "control rules pushbatchtests=linked failed"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "c2 2" ] && [ "$(cat "$T/$CASE/push.out")" = null ] \
    || fail "with pushbatchtests=linked, the failed run of every file still held the push: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Bug it catches: the fix card of a failed run before the push (pushtests() files it through mainred(), with no push
# entry) waited for the rule Push after a combined test run (5 landings, 3 landed), and health's pushError.fix and the
# snapshot's were null, so status asked for help without naming it. Picked, health and the snapshot name it; landed,
# the next turn pushes it.
t_pushranfixowed() {
  local l3 c
  pushfix true
  loop control rules push=on pushbatch=on pushbatchwhen=5 > /dev/null || fail "control rules push=on pushbatch=on pushbatchwhen=5 failed"
  pushnow
  [ "$(st 'select(.step == "push") | "\(.kind) \(.check)"')" = "check lib/cart.test.js" ] \
    || fail "the run before the push did not fail lib/cart.test.js: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  fx_in 'cd "$R" && locked redpick'; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] || fail "the main-fix card of the failed run was not picked: $(cat "$T/$CASE/run.out")"
  [ "$(loop health | jq -r '.pushError.fix.card')" = "$c" ] || fail "health does not name the fix card $c of the failed run: $(loop health | jq -c .pushError)"
  [ "$(loop snapshot --fresh 2>/dev/null | jq -r '.health.pushError.fix.card')" = "$c" ] || fail "the snapshot does not name the fix card $c of the failed run"
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && [ "$(cat "$T/$CASE/push.out")" = 'the rule Push after a combined test run holds the push until its run is due (pushbatchwhen)' ] \
    || fail "before the fix card landed, the turn did not hold the push for the rule: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
  echo good > "$R/lib/cart.js" && git -C "$R" commit -qam fix && l3=$(git -C "$R" rev-parse HEAD) || fail "the fix could not be committed"
  fx_in "append \"\$(line $c 0 landed ok '{\"sha\":\"$l3\",\"product\":true}')\""; [ "$RC" = 0 ] || fail "the fix card's landed line could not be written: $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "$c 0" ] && [ "$(cat "$T/$CASE/push.out")" = null ] \
    || fail "the landed fix card $c of the failed run before the push was not pushed at the next turn: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Bug it catches: a push the rule Push when a card lands refused as it started (turned off after the turn read it:
# pushrules()) was taken as a failed try, so once the rule was on again the same landing waited for the pack's
# pushRetry time, though no push had gone. The Board's save is made where it can come between the turn's read of the
# rule (owed()) and the push's own: in a stand-in of holdtake(), which push() calls first, as no other point holds a
# started push there. The next turn, with the rule on again, starts the push.
t_pushruleoffretry() {
  pushfix true
  loop control rules push=on > /dev/null || fail "control rules push=on failed"
  # shellcheck disable=SC2016 # run by pushnow in the loop's shell
  pushnow 'nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600
    eval "orig_$(declare -f holdtake)"
    holdtake() { bash "$SRC/conveyor.sh" control rules push=off > /dev/null; orig_holdtake; }
    pushturn > /dev/null 2>&1; [ -z "$pusher" ] || wait "$pusher"; pushended
    echo "why: $(jq -r .why "$PUSHLAST")"
    bash "$SRC/conveyor.sh" control rules push=on > /dev/null
    '"$STUBPUSH"'pushturn; jq -r .held "$PUSHWAIT"'
  [ "$(head -n 1 "$T/$CASE/push.out")" = "why: the rule Push when a card lands was turned off after this turn read it" ] \
    || fail "the push did not stop for the rule turned off as it started: $(cat "$T/$CASE/push.out")"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "c2 2" ] && [ "$(tail -n 1 "$T/$CASE/push.out")" = null ] \
    || fail "with the rule on again, the turn did not start the push at once: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}
