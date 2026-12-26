#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Dropping zero waits shifts both ranks. With 101 waits the nearest ranks are 96 and 100.
t_perfwaits() {
  setup '[]'
  jq -cn 'range(102; 0; -1) as $i | {card: "c\($i)", step: "test", time: (now - 60 | floor | todate)}
    + (if $i == 102 then {slotWait: "999"} elif $i == 101 then {wait: 900.26}
       elif $i == 100 then {step: "lint", slotWait: 100.16}
       else {slotWait: (if $i <= 60 then 0 else $i + 0.16 end), wait: 1} end)' >> "$ST/cards.jsonl"
  fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/tuning.sh" && . "$HERE/lib/perf.sh" || exit 9
    perf_pipe "" null null null < /dev/null || exit 1
    perf_json() { echo "{}"; }
    CONVEYOR_HOOK_FIRE_LOG="$CARDS/hooks.jsonl" perf_rangejson 24h "$ST/perf.jsonl"'
  [ "$RC" = 0 ] && jq -es '.[0] == {wallSec: {aiWait:0, hooksTools:0, tests:0, gitWorktree:0, slotLockWait:0}}
    and (.[1].pipeline | .slotWaitCount == 101 and .slotWaitPosCount == 41 and .slotWaitSec == 0
      and .slotWaitP95Sec == 96.2 and .slotWaitP99Sec == 100.2 and .slotWaitMaxSec == 900.3)' "$T/$CASE/run.out" >/dev/null \
    || fail "empty or mixed slot waits: $(head -c 800 "$T/$CASE/run.out")"
}

# A remote release used to keep only the checkout total, hiding the cost of worktree.setup.
t_checkoutphases() {
  setup '[]'
  tune '.test.full = "true" | .worktree.setup = "touch installed"'
  fx_in '. "$HERE/lib/suitehost.sh" && . "$HERE/lib/relrun.sh" || exit 9
    eval "$(sed -n -e "/^relrec() {/p" -e "/^relsuite() {/,/^}/p" "$HERE/commands/release-prep.sh")"
    RELMODE=serial
    relrec -n "{}" || exit 1
    relminver() { :; }
    hostrule() { SH_KIND=ssh SH_D="D=$(hostq "$CARDS/box")"; }
    hostneeds() { :; }
    hostsetup() { hoststep setup; }
    hostssh() { bash -c "$1"; }
    deps() { :; }
    suitereuse() { return 1; }
    hosttests() { hoststep run; exit 0; }
    relsuite release-prep "$(git rev-parse HEAD)"'
  [ "$RC" = 0 ] && [ -f "$T/$CASE/cards/box/wt/installed" ] &&
    jq -e '.machine | (.secs.checkout | numbers) >= 0 and (.checkoutPhases |
      keys == ["git","install","transfer"] and all(.[]; type == "number" and . >= 0))' "$T/$CASE/cards/release/run.json" >/dev/null \
    || fail "remote checkout lost setup or timings: $(cat "$T/$CASE/run.out")"
}
