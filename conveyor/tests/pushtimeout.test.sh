#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (issue 3161) of a push whose pre-push hook killed its own checks at its time budget (an
# `over budget: killed at <n>s` line; hooktimedout(), lib/pushrun.sh): the push is a time-out (kind timeout, pushone(),
# lib/push.sh), not a failed check, so it names no check, makes no "Push blocked" fix card (pushred()) and is pushed
# again after the pack's pushRetry time (pushturn(): checkheld() holds only a failed check); and health counts the
# time-outs in a row on one commit (pushError.timeouts, health(), lib/views.sh), which the Foreman's wake reads. A hook
# that fails a check on its own is still a failed check. The fixtures are pushflaky.test.sh's (pfix, pnow), in
# helpers/pushflaky.sh, and pushtests.test.sh's (STUBPUSH), in helpers/pushtests.sh. And the engine's part of the
# Foreman's wakes for a slow push and for late landed work: what the push record and the kept snapshot give them.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushflaky.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh"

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

# Bug it catches: the reason the push worker records when the batch rule holds a push (PUSHBATCHWAIT) did not reach the
# snapshot (SNAPARGS, lib/snapshot.sh), so the Foreman was woken for landed work that waits for the batch by design.
# With the rule off, the same record gives pushLate. The watcher's part is test_watch_push_delay.py's.
t_pushlatebatch() {
  local s l1 base out
  pfix
  for s in 1 2; do
    fx_in "record c1 1 push fail '{\"sha\":\"$l1\",\"reason\":\"no remote\",\"sec\":1,\"kind\":\"transport\"}'"
    [ "$RC" = 0 ] || fail "failed push $s could not be recorded: $(cat "$T/$CASE/run.out")"
  done
  loop control rules push=on pushbatch=on pushbatchwhen=5 > /dev/null || fail "the batch rule could not be set"
  # shellcheck disable=SC2016 # run by pnow in the loop's shell; batchdue: an empty queue would make the batch due
  pnow eval "$STUBPUSH"'batchdue() { return 1; }; nopack="" new="" pusher=""; pushturn'
  [ ! -e "$STUB/pushcalls" ] && jq -e '.held | startswith("the rule Push after a combined test run")' "$ST/pushwait" > /dev/null \
    || fail "the worker did not hold the push for the batch: $(cat "$ST/pushwait" "$T/$CASE/push.out" 2>&1)"
  out=$(loop snapshot --fresh | jq -c .health.pushLate)
  [ "$out" = null ] || fail "a push the batch rule holds is reported late: $out"
  loop control rules pushbatch=off > /dev/null || fail "the batch rule could not be turned off"
  out=$(loop snapshot --fresh | jq -c '.health.pushLate | [.card, (.tries | length), .tries[0].why]')
  [ "$out" = '["c1",2,"no remote"]' ] || fail "landed work behind two failed pushes is not reported late: $out"
}

# Bug it catches: a kept snapshot's correction read a second before the limit was kept (snapupdate()) and read again
# after it, so the late landing gave no wake; and it was read again across a release hold, which changes no input of its
# key. Bug it catches too: with Push on landing turned off after the build, the kept rule still said on, so the Foreman
# was woken for a push the owner holds. No build runs here: each read corrects the one kept snapshot.
t_pushlatekept() {
  local base l1 m hold before
  pfix
  loop control rules push=on > /dev/null || fail "the push rule could not be turned on"
  loop snapshot --live --fresh > /dev/null || fail "no kept snapshot"
  for m in 10 30; do keptline c1 1 push "2026-11-18T10:$m:00Z" "{\"result\":\"fail\",\"kind\":\"transport\",\"sha\":\"$l1\",\"reason\":\"no remote\"}"; done
  before=$(cksum "$ST/snapshot.live.json")
  local -x CONVEYOR_SNAPWHY=kept
  lateat() { CONVEYOR_NOW=$(jq -rn --arg t "2026-11-18T$1Z" '$t | fromdate') loop snapshot --live | jq -c '.health.pushLate | if . == null then null else .minutes end'; }
  [ "$(lateat 10:59:59)" = null ] || fail "the landing is late a second before the limit"
  [ "$(lateat 11:00:00)" = 60 ] || fail "the read before the limit was given again after it"
  exec {hold}>>"$ST/release.hold" && flock "$hold" || fail "no release hold"
  [ "$(lateat 11:00:01)" = null ] || fail "the late landing was given again during a release hold"
  exec {hold}>&-
  [ "$(lateat 11:00:02)" = 60 ] || fail "the read during the release hold was given again after it"
  loop control rules push=off > /dev/null || fail "the push rule could not be turned off"
  [ "$(lateat 11:00:03)" = null ] || fail "a push the owner holds is late in the kept snapshot"
  [ "$(cksum "$ST/snapshot.live.json")" = "$before" ] || fail "a build ran, so no kept snapshot was read"
}

# Bug it catches: while a file the pre-push hook named ran again alone, the push record named no file and no failure, so
# the Foreman's wake for a slow push had neither, nor the files linked to it, whose later commits can be its fix.
t_pushslowhook() {
  local base l1
  pfix
  mkdir -p "$R/.conveyor" && echo '{"lib/a.sh":["lib/a.test.sh"]}' > "$R/.conveyor/test-links.json" \
    && git -C "$R" add -f .conveyor/test-links.json && git -C "$R" commit -qm links || fail "the link could not be committed"
  printf 'cp "%s" "$STUB/at"; bash "$1"\n' "$ST/pushing" > "$STUB/one"
  touch "$STUB/a-fails"
  pnow
  jq -e '.stage == "retry" and (.files | .now == "lib/a.test.sh" and .chosen == [.now] and .done == [] and
      (.links["lib/a.test.sh"] | index(":(top,literal)lib/a.sh") != null))' "$STUB/at" > /dev/null \
    || fail "the push record does not name the file that runs again alone: $(cat "$STUB/at" "$T/$CASE/push.out" 2>&1)"
}

# Bug it catches: the main-red entry of a check the pre-push hook named kept its first 100 characters alone, so while a
# later push ran that long path again, the snapshot gave its queued fix card to no file (or to each file of its folder).
t_pushslowlong() {
  local base l1 long out
  pfix
  printf -v long 'deep/%.0s' {1..24}
  echo "push-checks: FAILED ${long}first.test.sh" > "$STUB/hook-says"
  pnow
  jq -e --arg k "${long:0:100}" '.reds[0].push.check == $k' "$ST/mainred.json" > /dev/null \
    || fail "the failed push made no main-red entry of its check, cut: $(cat "$ST/mainred.json" "$T/$CASE/push.out" 2>&1)"
  jq -cn --argjson p $$ --arg s "$l1" --arg t "$(utcat $((EPOCHSECONDS - 1500)))" --arg d "$long" '[$d + ("first", "second") + ".test.sh"] as $f
    | {pid: $p, since: $t, started: $t, sha: $s, stage: "retry", base: [], files: {chosen: $f, done: [], failed: $f, now: $f[1]}}' > "$ST/pushing"
  out=$(loop snapshot --fresh | jq -c '[.health.pushSlow.failed[] | [(.file | split("/") | last), (.cards | map(.state))]]')
  [ "$out" = '[["first.test.sh",["queued"]],["second.test.sh",[]]]' ] || fail "the queued fix is not the first file's alone: $out"
}

# Bug it catches: the wake named one of the files that run side by side, as the push record did not say which ones do.
# Each file ends only once the record has named both, so with no such record both run past their wait and fail.
t_pushslowside() {
  local d=$T/$CASE f
  setup '[]'
  mkdir -p "$d/wt" "$d/wt.testlog" && touch "$d/wt/"{a,b}.test.sh && mkfifo "$d/wt/"{a,b}.test.sh.go || fail "cannot make the push worktree"
  printf '%s\n' 'read -r -t 30 <> "$1.go"' > "$d/wt/one"
  fx_in 'work=${STUB%/*}/wt; pproc=$BASHPID before=() how=side trace="" bad=()
    pushing "$(git -C "$R" rev-parse HEAD)" tests
    eval "orig_$(declare -f pushprog)"
    pushprog() {
      orig_pushprog "$@"
      [ ! -e "$STUB/both" ] && jq -e ".files.running == [\"a.test.sh\", \"b.test.sh\"]" "$PUSHING" > /dev/null || return 0
      cp "$PUSHING" "$STUB/both"; echo go > "$work/a.test.sh.go"; echo go > "$work/b.test.sh.go"
    }
    slot_pool && slot_first && slot_mine
    pushside "$work" "bash one" a.test.sh b.test.sh && [ ${#bad[@]} = 0 ] && cp "$PUSHING" "$STUB/end"'
  [ "$RC" = 0 ] && jq -e '.files | .running == ["a.test.sh", "b.test.sh"] and .done == []' "$STUB/both" > /dev/null \
    && jq -e '.files | .running == [] and .done == .chosen' "$STUB/end" > /dev/null \
    || fail "the push record does not name both files that run: $(cat "$STUB/both" "$STUB/end" "$d/run.out" "$d/wt.log" 2>&1)"
}

# Bug it catches: a file that runs alone was not named as running, and with the first chosen file named in its place, a
# run that still waited for its test slot named one too.
t_pushslowone() {
  local base l1 l2
  pushfix true
  printf '[ -e "$STUB/at" ] || cp "%s" "$STUB/at"; bash "$1"\n' "$ST/pushing" > "$STUB/one"
  # The first record with the chosen files is the one a run has while it waits for its slot.
  pushnow 'pushstages; push c2 2'
  jq -es 'map(select(.stage == "tests" and .files.chosen == ["lib/cart.test.js"]))[0].files.running == []' "$STUB/stages" > /dev/null \
    || fail "a run with no slot yet names a running file: $(cat "$STUB/stages" "$T/$CASE/push.out" 2>&1)"
  jq -e '.stage == "tests" and .files.running == ["lib/cart.test.js"]' "$STUB/at" > /dev/null \
    || fail "the file that runs alone is not named: $(cat "$STUB/at" "$T/$CASE/push.out" 2>&1)"
}
