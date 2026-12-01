#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the rule Push when a card lands (rules.push) as the loop's push reads it (lib/push.sh pushturn, owed,
# pushone). Its cases call la_prstub(), la_land() and la_eng(), from helpers/landas.sh, which this file
# sources. .conveyor/test-links.json links landas.test.sh to this file, so a change to those helpers runs these cases too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

# One loop turn, pushturn(), in the loop's shell, that the Board's saves span: its pushbatch() read waits until push
# off, Land as main and Push after a combined test run off are saved, in that order, as the Board's setup saves them.
# owed() has read push on by then. The turn then waits for the push job it started.
# shellcheck disable=SC2034 # nopack, new, pusher, tried, triedat and PUSH_RETRY are read by pushturn(), lib/push.sh
pr_spanturn() {
  nopack='' new='' pusher='' tried='' triedat=0 PUSH_RETRY=600
  eval "pr_batch() $(declare -f pushbatch | tail -n +2)"
  pushbatch() { loop control rules push=off > /dev/null && loop control land-as main > /dev/null && loop control rules pushbatch=off > /dev/null && pr_batch; }
  pushturn; [ -z "$pusher" ] || wait "$pusher"
}
# One loop turn whose push the Board's saves (push off, then Land as main) reach just after pushone() first reads the
# control record: the turn reads the record again (owed(), pushbatch()) before then, so the saves land between the
# push's read of Push when a card lands and any later read of Land as.
# shellcheck disable=SC2034 # nopack, new, pusher, tried, triedat and PUSH_RETRY are read by pushturn(), lib/push.sh
pr_readturn() {
  nopack='' new='' pusher='' tried='' triedat=0 PUSH_RETRY=600
  eval "pr_ctl() $(declare -f ctl | tail -n +2)"
  ctl() {
    pr_ctl || return 1
    [ -n "${pr_saved:-}" ] || [[ " ${FUNCNAME[*]} " != *" pushone "* ]] \
      || { pr_saved=1; loop control rules push=off > /dev/null && loop control land-as main > /dev/null; }
  }
  pushturn; [ -z "$pusher" ] || wait "$pusher"
}
# Bug it catches: pushone() read Push when a card lands and Land as from two reads of the control record, so a push
# that read push on before the Board's saves read Land as main after them and sent a pull-request landing to origin's
# default branch. One read gives one rule set: here the one from before the saves, so the push goes to conveyor/landing.
t_pushruleread() {
  local o out
  setup '[]'; la_prstub; tune '.push.landAs = "pr"'
  la_land 1
  o=$(git -C "$T/$CASE/origin" rev-parse main)
  out=$(la_eng pr_readturn 2>&1)
  [ "$(loop snapshot --fresh | jq -c '[.control.rules.push, .control.landAs]')" = '[false,"main"]' ] \
    || fail "the saves inside the push did not both hold: $(loop snapshot --fresh | jq -c '.control | [.rules.push, .landAs]')"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$o" ] || fail "a push that read push on with Land as pr pushed to origin's default branch after Land as main was saved: $out"
  git -C "$T/$CASE/origin" rev-parse -q --verify refs/heads/conveyor/landing > /dev/null || fail "the push did not go to conveyor/landing, the Land as it read with push on: $out"
}
# Bug it catches: owed() read the rule Push when a card lands once, at the start of the turn, and nothing read it again,
# so a turn that read push on and then pushbatch off after the Board saved both pushed the waiting landing, and
# pushone() read the new Land as main: the landing went to origin's default branch, not to the pull request, with push off.
t_pushruleturn() {
  local o out
  setup '[]'; la_prstub; tune '.push.landAs = "pr"'
  loop control rules pushbatch=on > /dev/null || fail "control rules pushbatch=on was refused"
  la_land 1
  o=$(git -C "$T/$CASE/origin" rev-parse main)
  out=$(la_eng pr_spanturn 2>&1)
  [ "$(loop snapshot --fresh | jq -c '[.control.rules.push, .control.landAs, .control.rules.pushbatch]')" = '[false,"main",false]' ] \
    || fail "the saves inside the turn did not all hold: $(loop snapshot --fresh | jq -c '.control | [.rules.push, .landAs, .rules.pushbatch]')"
  [ "$(jq -c '[.by, .card, .started, .why]' "$ST/pushlast" 2>/dev/null)" = '["loop","c1",false,"the rule Push when a card lands was turned off after this turn read it"]' ] \
    || fail "the turn's push was not started and refused for the push rule: $(cat "$ST/pushlast" 2>/dev/null); turn: $out"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$o" ] || fail "a turn that read push on pushed to origin's default branch after push was saved off: $out"
  ! git -C "$T/$CASE/origin" rev-parse -q --verify refs/heads/conveyor/landing > /dev/null || fail "the turn pushed to conveyor/landing after push was saved off: $out"
}
