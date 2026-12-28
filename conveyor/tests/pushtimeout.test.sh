#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (issue 3161) of a push whose pre-push hook killed its own checks at its time budget (an
# `over budget: killed at <n>s` line; hooktimedout(), lib/pushrun.sh): the push is a time-out (kind timeout, pushone(),
# lib/push.sh), not a failed check, so it names no check, makes no "Push blocked" fix card (pushred()) and is pushed
# again after the pack's pushRetry time (pushturn(): checkheld() holds only a failed check); and health counts the
# time-outs in a row on one commit (pushError.timeouts, health(), lib/views.sh), which the Foreman's wake reads. A hook
# that fails a check on its own is still a failed check. The fixtures are pushflaky.test.sh's (pfix, pnow), in
# helpers/pushflaky.sh, and pushtests.test.sh's (STUBPUSH), in helpers/pushtests.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushflaky.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# The push sampled an idle machine before launching its files. Their own waits expired under load.
t_pushfileload() {
  local d=$T/$CASE
  setup '[]'
  mkdir -p "$d/wt" "$d/wt.testlog" && touch "$d/wt/"{a,b,c}.test.sh || fail "cannot make the push worktree"
  # The batch starts idle. Once fileeach opens the run log, both file commands need the busy budget.
  printf '%s\n' 'echo "$CONVEYOR_LOAD_FACTOR" > "$1.factor"' > "$d/wt/budget" || fail "cannot write the test command"
  fx_in 'unset CONVEYOR_LOAD_FACTOR
    work=${STUB%/*}/wt
    nproc() { echo 2; }
    p_load() { if [ -s "$work.testlog/files" ]; then echo 6; else echo 2; fi; }
    pushprog() { :; }
    how=side trace="" bad=()
    pushside "$work" "bash budget" a.test.sh b.test.sh &&
      CONVEYOR_LOAD_FACTOR=1.5 pushside "$work" "bash budget" c.test.sh && [ ${#bad[@]} = 0 ]'
  [ "$RC" = 0 ] && [ "$(<"$d/wt/a.test.sh.factor")" = 3 ] && [ "$(<"$d/wt/b.test.sh.factor")" = 3 ] &&
    [ "$(<"$d/wt/c.test.sh.factor")" = 1.5 ] ||
    fail "push files missed the busy or inherited budget: $(cat "$d/wt/"*.factor "$d/run.out" "$d/wt.log" 2>&1)"
}

# The end of a pre-push hook's output when its budget ended while its check secret-scan ran: the killed check is
# printed FAILED and RED, then the over-budget line with the host's load, then the hook's own summary.
KILLED='push-checks: FAILED secret-scan
push-checks: RED secret-scan
push-checks: over budget: killed at 600s -- prune, do not raise (host {"host":"host1","load1":53.02,"swapUsedMb":25158,"at":"2026-12-09T15:44:15Z"})
pre-push: BLOCKED -- push-checks: RED secret-scan'

# Done when 1. Bug it catches: the hook's RED line of the check its budget killed was read as a check that fails on
# main: the push was recorded kind check, check secret-scan, a "Push blocked" fix card's entry went in the main-red
# record, health's pushError named the check, and checkheld() held main until it moved, so no push was tried again.
t_pushtimeoutkill() {
  local l1
  pfix; printf '%s\n' "$KILLED" > "$STUB/hook-says"; pnow
  [ "$(st 'select(.step == "push") | "\(.result) \(.kind) \(.timedOut) \(.check) \(.sha)"')" = "fail transport true null $l1" ] \
    || fail "the budget kill was not recorded as a time-out with no check on c1's commit: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  [ "$(jq -c '[.reds[]?]' "$ST/mainred.json" 2>/dev/null || echo '[]')" = '[]' ] \
    || fail "the budget kill made a main-red entry, so a fix card: $(cat "$ST/mainred.json")"
  # A failed push lost its start time when the live push record was cleared.
  [ "$(loop health | jq -c '.pushError | [.kind, .check, .timeouts, has("fix"), (.started | fromdate <= now)]')" = '["timeout",null,1,false,true]' ] \
    || fail "health's pushError is not a time-out with no check and no fix: $(loop health | jq -c .pushError)"
  # The loop's next turn once the pack's pushRetry time has passed since its last try (tried, triedat) pushes again.
  # shellcheck disable=SC2016 # run by pnow in the loop's shell
  pnow eval "$STUBPUSH"'nopack="" new="" pusher="" PUSH_RETRY=600
    readowed && [ -n "$owed" ] || exit 1
    tried=$owed triedat=$((SECONDS - 600))
    pushturn; [ -z "$pusher" ] || wait "$pusher"; jq -r .held "$PUSHWAIT"'
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "c1 1" ] \
    || fail "after the time-out and the pushRetry time, the loop's turn did not push c1 again: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Done when 2. Bug it catches: a check that fails on its own read as a time-out, so its fix card was never made. The
# hook prints RED with no over-budget line: the push is a failed check, secret-scan, with its main-red entry. A check
# that FAILED before the budget killed another is a failed check too (hooktimedout() refuses it).
t_pushtimeoutred() {
  pfix; printf '%s\n' 'push-checks: FAILED secret-scan' 'push-checks: RED secret-scan' 'pre-push: BLOCKED -- push-checks: RED secret-scan' > "$STUB/hook-says"; pnow
  [ "$(st 'select(.step == "push") | "\(.kind) \(.check)"')" = "check secret-scan" ] \
    || fail "a hook's RED check with no over-budget line was not recorded as a failed check: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  [ "$(jq -c '[.reds[] | .push.check]' "$ST/mainred.json" 2>&1)" = '["secret-scan"]' ] \
    || fail "the failed check made no main-red entry, so no fix card: $(cat "$ST/mainred.json" 2>&1)"
  ! pnow hooktimedout /dev/null "push-checks: FAILED lint"$'\n'"$KILLED" \
    || fail "hooktimedout read a hook whose check lint failed before the budget killed secret-scan as a time-out: $(cat "$T/$CASE/push.out")"
}

# Bug it catches: when typecheck-web failed on its own and the budget then killed secret-scan, the hook printed FAILED
# for each, and the push named the last one, secret-scan, so the fix card was for the check that did not fail. The push
# is a failed check, typecheck-web, and its main-red entry names typecheck-web.
t_pushtimeoutmixed() {
  pfix; printf '%s\n' 'push-checks: FAILED typecheck-web' "$KILLED" > "$STUB/hook-says"; pnow
  [ "$(st 'select(.step == "push") | "\(.kind) \(.check)"')" = "check typecheck-web" ] \
    || fail "a hook whose typecheck-web failed before the budget killed secret-scan did not name typecheck-web: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  [ "$(jq -c '[.reds[] | .push.check]' "$ST/mainred.json" 2>&1)" = '["typecheck-web"]' ] \
    || fail "the fix card's main-red entry is not for typecheck-web: $(cat "$ST/mainred.json" 2>&1)"
}

# Done when 3 (its health part; the wake is test_watch_pushtimeout.py's). Bug it catches: health did not count the
# time-outs in a row on one commit, so the Foreman's wake could not say the machine is too busy for the push checks.
# A time-out on another commit before them is not counted.
t_pushtimeoutthree() {
  local s l1 base
  pfix
  for s in 0 1 2 3; do
    fx_in "record c1 1 push fail '{\"sha\":\"$([ $s = 0 ] && echo "$base" || echo "$l1")\",\"reason\":\"over budget: killed at 600s\",\"sec\":600,\"kind\":\"transport\",\"timedOut\":true}'"
    [ "$RC" = 0 ] || fail "time-out $s could not be recorded: $(cat "$T/$CASE/run.out")"
  done
  [ "$(loop health | jq -c '.pushError | [.kind, .timeouts]')" = '["timeout",3]' ] \
    || fail "three time-outs in a row on c1's commit are not counted 3: $(loop health | jq -c .pushError)"
}
