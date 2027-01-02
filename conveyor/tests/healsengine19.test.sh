#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# pin a review follow-up takes from its parent issue (adopted()), the turn's drop of closed issues from now
# (nowclosed()) and the count of now's card ids by `control now <issue>` (nowrefuse()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh" # ctlset()

# Bug it catches: adopted() dropped the pin of #20 (`control order 20`) once #20's card landed, while the review
# follow-up of #20 (an entry with parent 20, not picked yet) still waited for its place in the order from that pin, so
# an older unpinned card started first. The pin stays while the entry waits, and goes once a card picked it.
t_h19pinfollowup() {
  setup "$(jq -cs . <(issue 21 2026-01-01 P2))"
  landed 20 >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [{id: "c20261201T000001-t-0", card: null, parent: 20, title: "follow-up", body: "Depends on: c0-20", time: "2026-12-01T00:00:01Z", labels: []}]}' \
    > "$ST/testactions/cards.json"
  ctlset '.order = [20]'
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'i=$(cat "$STUB/issues.json"); adopted "$(ctl)" "$i" | jq -c "{wait: .order}"
    jq -c ".cards[0].card = \"c20261201T000009-t-0\"" "$TACARDS" > "$TACARDS.n" && mv "$TACARDS.n" "$TACARDS" && adopted "$(ctl)" "$i" | jq -c "{picked: .order}"'
  [ "$(cat "$T/$CASE/run.out")" = $'{"wait":[20]}\n{"picked":[]}' ] \
    || fail "with #20 landed and closed, its pin did not stay while its follow-up waited, or did not go once the follow-up was picked (want [20] then []): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: nowclosed(), on a turn that picks nothing, read the open issues with asked(), which asks GitHub for
# the state of each issue of another repository an open issue depends on (farstates(): gh issue view, up to 30 s
# each), though adopted() reads none of it. Here #11 depends on other/repo#3 and closed #7 leaves now.
# A stale list ending at #11 also used to drop newly filed #12 when the turn already saw both requests.
t_h19nowclosedfar() {
  setup "$(jq -cs '.[0].body = "Depends on: other/repo#3" | .' <(issue 11 2026-01-01 P2))"
  ctlset '.now = [7,12] | .nowAsked = 2 | .nowAt = {"7":1,"12":2}'
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'c=$(ctl); nowclosed "$c" "$(<"$STUB/issues.json")" "$c"; echo "rc=$?"'
  [ "$RC" = 0 ] && jq -e '.now == [12] and .nowAt == {"12":2}' "$ST/control.json" >/dev/null \
    || fail "nowclosed should keep #12 and drop closed #7 (exit $RC): $(cat "$ST/control.json" "$T/$CASE/run.out")"
  [ ! -e "$STUB/far-viewed" ] || fail "nowclosed asked GitHub for another repository's issue: $(cat "$STUB/far-viewed")"
}

# Bug it catches: `control now 5` (an issue) ran with TACARDS unset, as commands/control.sh loaded lib/testaction.sh
# only for `now <card id>`, so every card id of now counted toward NOWMAX, a shut card's (no entry names it) too, and
# the ask was refused. Here now is full (10): two card ids, a shut card id and
# seven issues. #5 joins now and the shut id leaves it.
t_h19nowshut() {
  setup "$(jq -cs . <(for n in 5 11 12 13 14 15 16 17; do issue "$n" 2026-01-01 P2; done))"
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [{id: "c20261201T000001-t-0", card: null, held: true, title: "a", body: "", time: "2026-12-01T00:00:01Z", labels: []},
    {id: "c20261201T000002-t-0", card: null, held: true, title: "b", body: "", time: "2026-12-01T00:00:02Z", labels: []}]}' > "$ST/testactions/cards.json"
  ctlset '.now = ["c20261201T000001-t-0", "c20261201T000002-t-0", "c20261201T000003-t-0", 11, 12, 13, 14, 15, 16, 17]'
  local out; out=$(loop control now 5 2>&1) || fail "control now 5, with now full and one of its card ids shut, was refused: $out"
  [ "$(jq -c '.now | map(tostring) | sort' "$ST/control.json")" = '["11","12","13","14","15","16","17","5","c20261201T000001-t-0","c20261201T000002-t-0"]' ] \
    || fail "control now 5 did not put #5 in now in place of the shut card id: $(cat "$ST/control.json")"
}

# A stale Queue selection must not repeat a pick, start a dependency or lose
# the later local card when an earlier issue has disappeared.
t_nowbatch() {
  local id=c20261201T000001-t-0 out n
  setup "$(jq -cs . <(for n in 4 5 7 8 10 11 12 13 14 15 16 17 18; do issue "$n" 2026-01-01 P2; done
    issue 6 2026-01-01 P2 | jq '.body="Depends on: #5"'))"
  mkdir -p "$ST/testactions"
  jq -cn --arg id "$id" '{cards: [{$id, card: null, held: true, title: "batch", body: "", time: "2026-12-01T00:00:01Z", labels: []}]}' > "$ST/testactions/cards.json"
  landed 7 | jq -c '.step="picked"' >> "$ST/cards.jsonl"
  # A split since selection makes #4 ineligible. A failed receipt would offer Retry.
  landed 4 | jq -c '.step="split" | .result="split" | .split={
    mode:"on",hash:"h",size:{areas:1,chars:100,doneWhen:1,files:1},verdict:"split",why:"split into issues",filed:[18]
  }' >> "$ST/cards.jsonl"
  # Two places left. The last write must see both preceding writes and refuse #17.
  ctlset '.held = [4] | .now = [8,10,11,12,13,14,15,16]'
  out=$(loop control now --batch 8 6 7 9 4 5 "$id" 17) || fail "control now --batch failed: $out"
  jq -e --arg id "$id" --slurpfile saved "$ST/control.json" '
    (.results | map(.state)) == ["pending","skipped","picked","skipped","skipped","accepted","accepted","failed"]
    and (.results[4].reason | contains("#4 is the umbrella")) and $saved[0].held == [4]
    and (.results[-1].reason | contains("in now already"))
    and .record.now == [8,10,11,12,13,14,15,16,5,$id] and .record.now == $saved[0].now' \
    <<<"$out" >/dev/null || fail "wrong Start now receipts or queue: $out"
}

# Bug it catches: pickedput() took the picked issue out of now and left its key in nowAt, so `control` still showed
# nowAt["5"] with no #5 in now. Here #5 is picked: it leaves now and nowAt, and #6 keeps both.
t_h19pickednowat() {
  setup '[]'
  ctlset '.now = [5, 6] | .nowAsked = 2 | .nowAt = {"5": 1, "6": 2}'
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'pickedput "{\"card\":\"c5-5\",\"issue\":5,\"step\":\"picked\"}" 5 c5-5; echo "rc=$?"'
  [ "$RC" = 0 ] && [ "$(jq -c '[.now, .nowAt]' "$ST/control.json")" = '[[6],{"6":2}]' ] \
    || fail "pickedput of #5 left it in now or nowAt (want [[6],{\"6\":2}]): $(cat "$ST/control.json" "$T/$CASE/run.out")"
}

# The check of state()'s floor, now given to jq as a number ([cleanup]: the pack's schema leaves its old fallback no
# use): with the test pack's tunables.minFreeDiskGb and 1 GB free, the loop is paused, naming both.
t_h19statefloor() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'packget tunables.minFreeDiskGb fl; echo "floor=$fl"; state "$(ctl)" "" 1048576'
  local fl; fl=$(sed -n 's/^floor=//p' "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "paused: free disk 1 GB under the ${fl:-3} GB floor" ] \
    || fail "state() with 1 GB free and a ${fl:-3} GB floor did not pause naming both: $(cat "$T/$CASE/run.out")"
}
