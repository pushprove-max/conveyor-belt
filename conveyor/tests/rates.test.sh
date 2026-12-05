#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the snapshot's figures by running hour (metrics.rates) and its projection (metrics.projection).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The fixture, its snapshot taken at 12:30 UTC of today ($d), so the current hour is 12:00 and the 24 hours start at
# 13:00 yesterday. Sessions on claude-sonnet-5-5 are $2 (1M input tokens), reviews on gpt-6.1-sol $1, the judge's 10M
# Haiku tokens $1.
#   c1: build 09:10 ($2), judge 09:19 ($1, 30 s), review 09:20 ($1), landed 09:30; weekly limit 10 to 12.
#   c2: picked 02:30, its build ends 04:30 ($2 over 2 h: $0.5 at 02, $1 at 03, $0.5 at 04), on the belt; the loop
#       is paused from 03:00 (its samples), and the hour still runs.
#   c3: picked 06:00, its build of 06:20 has no price (no token split): hour 06 runs, with no dollars, leftOut 1.
#   c4: picked 10:00, its build runs now: $2 so far (its live record), from 10:00 to 12:30.
#   c6: picked 11:00, its live record's start is no time: it adds nothing, and the snapshot is still made.
#   c10: picked 07:00, blocked 07:05 at its worktree: no step, no landing, so hour 07 stays idle with no block rate.
#   c11: picked 08:00, its test skipped 08:10 (the rule Skip the Test step, 0 seconds): no test ran.
#   c12: waits for room under the card cap from 07:30 (start line waitFor: cap, its live record); c13 waits for its
#       seat's CLI from 08:00 (its live record's cli): neither runs a step.
#   c14: starts its test at 08:00 and waits for a test slot since (testslot(): its live record's waitFor: slot).
#   c15: picked 07:30, its test of 09:05 took 3900 seconds, 3600 of them a wait for a test slot: it ran from 09:00.
#       Its line is a batch lead's that ran no case (norun()): no wait, the step's slotWait only.
#   07:00, 08:00 and every hour before 02:00 in the 24 hours are idle. The 24 hours before have nothing.
#   c5: landed 3 days ago at 10:30 ($2 build, $1 review): in the 7 days, not in the 24 hours; limit 20 to 25.
#   c9: landed 9 days ago at 10:30 ($2 build): in the 7 days before. c19: its review ($1) NO-GO 9 days ago at 10:20,
#       blocked at 10:40.
# So h24 runs 8 hours (02, 03, 04, 06, 09, 10, 11, 12), 1 landed, $8; d7 runs 9 hours, 2 landed, $11; d7's prev runs
# 1 hour, 1 landed, $3.
ratesfx() {
  export TZ=UTC; setup "$(jq -cn --argjson a "$(issue 7 2026-01-01)" --argjson b "$(issue 8 2026-01-01)" '[$a, $b]')"; S=$ST; mkdir -p "$S"
  d=$(date -u +%F); now=$(date -u -d "${d}T12:30:00Z" +%s)
  seatset model claude-sonnet-5-5; seatset reviewer gpt-6.1-sol
  w=$(date -u -d "$d 3 days ago" +%F); p=$(date -u -d "$d 9 days ago" +%F)
  B='{"tokens":{"claude":1000000,"codex":0},"usage":{"input":1000000,"write":0,"write1h":0,"read":0,"output":0},"model":"claude-sonnet-5-5"}'
  V='{"tokens":{"claude":0,"codex":500000},"usage":{"input":500000,"read":0,"output":0},"counts":{"P0":0,"P1":0,"P2":0,"P3":0},"model":"gpt-6.1-sol"}'
  J='{"of":"review","model":"claude-haiku-5-5","sec":30,"tokens":{"claude":10000000,"codex":0},"usage":{"input":10000000,"write":0,"write1h":0,"read":0,"output":0}}'
  jq -cn --arg d "$d" --arg w "$w" --arg p "$p" --argjson B "$B" --argjson V "$V" --argjson J "$J" '
    def at($day; $i; $hm; $s; $r; $x): {card: "c\($i)", issue: $i, step: $s, time: "\($day)T\($hm):00Z", tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: ""} * $x;
    def l($i; $hm; $s; $r; $x): at($d; $i; $hm; $s; $r; $x);
    l(1; "09:00"; "picked"; "ok"; {title: "T1"}), l(1; "09:00"; "worktree"; "ok"; {limit: 10}), l(1; "09:10"; "build"; "ok"; $B),
    l(1; "09:19"; "judge"; "ok"; $J), l(1; "09:20"; "review"; "GO"; $V), l(1; "09:30"; "landed"; "ok"; {sha: "s1", product: false, limit: 12}),
    l(2; "02:30"; "picked"; "ok"; {title: "T2"}), l(2; "04:30"; "build"; "ok"; $B),
    l(3; "06:00"; "picked"; "ok"; {title: "T3"}), l(3; "06:20"; "build"; "ok"; {tokens: {claude: 500000, codex: 0}}),
    l(4; "10:00"; "picked"; "ok"; {title: "T4"}), l(4; "10:00"; "start"; "ok"; {of: "build"}),
    l(6; "11:00"; "picked"; "ok"; {title: "T6"}), l(6; "11:00"; "start"; "ok"; {of: "build"}),
    l(10; "07:00"; "picked"; "ok"; {title: "T10"}), l(10; "07:05"; "blocked"; "fail"; {reason: "the worktree could not be made"}),
    l(11; "08:00"; "picked"; "ok"; {title: "T11"}),
    l(11; "08:10"; "test"; "skipped"; {reason: "the rule Skip the Test step is on", sec: 0, usage: {input: 0, write: 0, write1h: 0, read: 0, output: 0}}),
    l(12; "07:30"; "picked"; "ok"; {title: "T12"}), l(12; "07:30"; "start"; "ok"; {of: "build", waitFor: "cap"}),
    l(13; "08:00"; "picked"; "ok"; {title: "T13"}), l(13; "08:00"; "start"; "ok"; {of: "build"}),
    l(14; "08:00"; "picked"; "ok"; {title: "T14"}), l(14; "08:00"; "start"; "ok"; {of: "test"}),
    l(15; "07:30"; "picked"; "ok"; {title: "T15"}),
    l(15; "09:05"; "test"; "pass"; {sec: 3900, wait: null, run: null, slotWait: 3600, usage: {input: 0, write: 0, write1h: 0, read: 0, output: 0}}),
    at($w; 5; "10:00"; "picked"; "ok"; {title: "T5"}), at($w; 5; "10:00"; "worktree"; "ok"; {limit: 20}), at($w; 5; "10:10"; "build"; "ok"; $B),
    at($w; 5; "10:20"; "review"; "GO"; $V), at($w; 5; "10:30"; "landed"; "ok"; {sha: "s5", product: false, limit: 25}),
    at($p; 9; "10:00"; "picked"; "ok"; {title: "T9"}), at($p; 9; "10:20"; "build"; "ok"; $B), at($p; 9; "10:30"; "landed"; "ok"; {sha: "s9", product: false}),
    at($p; 19; "10:00"; "picked"; "ok"; {title: "T19"}), at($p; 19; "10:20"; "review"; "NO-GO"; $V),
    at($p; 19; "10:40"; "blocked"; "fail"; {reason: "the review found P1 findings"})' > "$S/cards.jsonl"
  recok "$S/cards.jsonl" "the rates fixture"
  mkdir -p "$T/$CASE/cards"
  echo "{\"step\":\"build\",\"at\":\"${d}T10:00:00Z\",\"model\":\"claude-sonnet-5-5\",\"usage\":{\"input\":1000000,\"write\":0,\"write1h\":0,\"read\":0,\"output\":0}}" > "$T/$CASE/cards/c4.live"
  echo '{"step":"build","at":"not a time"}' > "$T/$CASE/cards/c6.live"
  # The live records of three cards that only wait (caphold(), seatlive(), testslot()): no step runs.
  echo "{\"step\":\"test\",\"at\":\"${d}T08:00:00Z\",\"turns\":0,\"tests\":null,\"action\":\"waiting for a test slot (2 of 2 in use)\",\"waitFor\":\"slot\"}" > "$T/$CASE/cards/c14.live"
  echo "{\"step\":\"build\",\"at\":\"${d}T07:30:00Z\",\"turns\":0,\"action\":\"waiting for room under the card cap\"}" > "$T/$CASE/cards/c12.live"
  echo "{\"step\":\"build\",\"at\":\"${d}T08:00:00Z\",\"turns\":0,\"cli\":\"codex\",\"action\":\"waiting for codex\"}" > "$T/$CASE/cards/c13.live"
  printf '{"time":"%sT03:00:00Z","slots":1,"cap":4,"state":"paused","queued":2}\n{"time":"%sT05:00:00Z","slots":1,"cap":4,"state":"paused","queued":2}\n' "$d" "$d" > "$S/samples.jsonl"
  out=$(CONVEYOR_NOW=$now loop snapshot --fresh) || fail "snapshot of the rates fixture exited non-zero"
}
rq() { jq -c "$1" <<<"$out"; }

# Bugs: an hour in which the loop was paused while a card in work spent is not a running hour, or its dollars are left
# out; a step that ran over three clock hours puts all its dollars in one; a step with no price is not a running hour or
# not counted in leftOut; an idle hour is counted in a rate; the judge's dollars are under review or byStep does not add
# up to the window; the period before is not the fixture's; a step running now is left out.
t_ratesh24() {
  ratesfx
  # D1: cards and cost per running hour of the 24 hours.
  [ "$(rq '.metrics.rates.h24 | [.hours, .runningHours, .landed, .usd, .leftOut, .cardsPerHour, .usdPerHour, .perLandedUsd]')" = '[24,8,1,8,1,0.125,1,8]' ] \
    || fail "h24's figures, for the fixture's records: $(rq '.metrics.rates.h24 | del(.totals, .buckets, .prev)')"
  # The buckets, oldest first: 24, from 13:00 yesterday.
  [ "$(rq '.metrics.rates.h24.buckets | [length, .[0].start, .[-1].start]')" = "[24,\"$(date -u -d "$d 1 day ago" +%F)T13:00:00Z\",\"${d}T12:00:00Z\"]" ] \
    || fail "h24's buckets: $(rq '.metrics.rates.h24.buckets | map(.start)')"
  b() { rq ".metrics.rates.h24.buckets[] | select(.start == \"${d}T$1:00:00Z\") | $2"; }
  # D1: the paused hour 03 runs, with its dollar; D3: c2's build puts $0.5, $1 and $0.5 in 02, 03 and 04, summing to its $2.
  [ "$(for h in 02 03 04; do b "$h" '[.runningHours, .usd]'; done | tr '\n' ' ')" = '[1,0.5] [1,1] [1,0.5] ' ] \
    || fail "a step over three clock hours, the loop paused in one: $(rq '.metrics.rates.h24.buckets | map(select(.usd > 0 or .runningHours > 0))')"
  # D4: c3's build has no price: hour 06 runs, adds no dollars and counts in leftOut.
  [ "$(b 06 '[.runningHours, .usd, .leftOut, .usdPerHour]')" = '[1,0,1,0]' ] || fail "a step with no price, hour 06: $(b 06 .)"
  # D2: hours 07 and 08 are idle: in no rate, their rates null. Bugs: c10's block in 07 gives an idle hour a block
  # rate; c11's skipped test, c12's wait for the cap, c13's wait for its CLI, c14's wait for a test slot now or c15's
  # finished test's wait for one makes 07 or 08 a running hour.
  [ "$(for h in 07 08; do b "$h" '[.runningHours, .landed, .usd, .cardsPerHour, .usdPerHour, .perLandedUsd, .cycleSec, .firstReviewPass, .blockRate]'; done | tr '\n' ' ')" \
    = '[0,0,0,null,null,null,null,null,null] [0,0,0,null,null,null,null,null,null] ' ] || fail "idle hours 07 and 08: $(b 07 .) $(b 08 .)"
  # Hour 09: c1 landed, its build, judge and review; c4's live build is in 10, 11 and the current hour 12, as a whole one.
  [ "$(b 09 '[.landed, .usd, .cardsPerHour, .cycleSec, .firstReviewPass]')" = '[1,4,1,1800,1]' ] || fail "hour 09: $(b 09 .)"
  [ "$(for h in 10 11 12; do b "$h" '[.runningHours, .usd]'; done | tr '\n' ' ')" = '[1,0.8] [1,0.8] [1,0.4] ' ] \
    || fail "the step running now, from its start to now: $(rq '.metrics.rates.h24.buckets[-3:]')"
  # D5: byStep sums to the window's dollars; the judge's $1 is under judge, not under review.
  [ "$(rq '.metrics.rates.h24 | [.byStep.build.usd, .byStep.review.usd, .byStep.judge.usd, .byStep.fix.usd, ([.byStep[].usd] | add) == .usd, .byStep.judge.perLandedUsd]')" \
    = '[6,1,1,0,true,1]' ] || fail "h24's byStep: $(rq '.metrics.rates.h24 | {usd, byStep}')"
  # D6: the 24 hours before ran no hour: null rates, so no change to show; the cards of the window are in its totals.
  [ "$(rq '.metrics.rates.h24.prev | [.runningHours, .cardsPerHour, .usdPerHour, .perLandedUsd, (.buckets | length), .buckets[0]]')" \
    = "[0,null,null,null,24,{\"start\":\"$(date -u -d "$d 2 days ago" +%F)T13:00:00Z\",\"runningHours\":0,\"cardsPerHour\":null,\"usdPerHour\":null}]" ] \
    || fail "h24's period before: $(rq '.metrics.rates.h24.prev | del(.buckets)')"
  [ "$(rq '.metrics.rates.h24 | [.totals.cards, .totals.landed, .landedAfter, .stepSec.build, (.costly | map([.card, .usdKnown])), .cardUsdLimit]')" \
    = '[2,1,{"1":1,"2":0,"3":0,"more":0},{"p50":600,"p90":600},[["c1",4],["c2",2],["c11",0],["c15",0],["c3",0]],10]' ] \
    || fail "h24's totals, step times, costly cards and card limit: $(rq '.metrics.rates.h24 | {totals: (.totals | {cards, landed}), landedAfter, stepSec, costly, cardUsdLimit}')"
  # totals().perLanded.byModel names the step kinds each model ran.
  [ "$(rq '.metrics.rates.h24.totals.perLanded.byModel | map_values(.steps)')" = '{"claude-haiku-5-5":["judge"],"claude-sonnet-5-5":["build"],"gpt-6.1-sol":["review"]}' ] \
    || fail "byModel's steps: $(rq '.metrics.rates.h24.totals.perLanded.byModel')"
  # D6: the 7 days and the 7 before follow the fixture; d7.totals is metrics.week.
  [ "$(rq '. as $root | .metrics.rates.d7 | [.hours, .runningHours, .landed, .usd, .cardsPerHour, .usdPerHour, .perLandedUsd, (.buckets | length), .buckets[-1].usd, (.totals == $root.metrics.week)]')" \
    = '[168,9,2,11,0.222,1.2222,5.5,7,8,true]' ] || fail "d7's figures: $(rq '.metrics.rates.d7 | del(.totals, .buckets, .prev, .costly)')"
  # Each figure a tile compares with the period before: c9's cycle of 30 minutes, c19's NO-GO and its block.
  [ "$(rq '. as $root | .metrics.rates.d7.prev | [.runningHours, .landed, .usd, .cardsPerHour, .usdPerHour, .perLandedUsd, (.buckets | length), (.buckets | map(.runningHours) | add),
      (.totals | [.cards, .landed, .cycleSec.p50, .firstReviewPass, .blockRate]), (.totals == $root.metrics.prev)]')" \
    = '[1,1,3,1,3,3,7,1,[2,1,1800,0,0.5],true]' ] || fail "d7's period before: $(rq '.metrics.rates.d7.prev | del(.buckets)')"
  # The heat: 7 days by 24 hours; today's 09:00 landed, 07:00 idle, 13:00 not come yet.
  [ "$(rq ".metrics.rates.heat | [length, (.[] | select(.day == \"$d\" and (.hour | IN(7, 9, 13))) | [.hour, .landed, .running])]")" = '[168,[7,0,false],[9,1,true],[13,null,null]]' ] \
    || fail "the heat of the 7 days: $(rq ".metrics.rates.heat | map(select(.day == \"$d\"))")"
  # D7: the projection at h24's rates: 2 queued at 0.125 cards an hour is 16 hours; $6 spent today (c3's build has no
  # price, c4's live step is no step yet) plus $1 an hour for the 11.5 hours to midnight; c1's 2 points of the limit (c5's 5 are older).
  [ "$(rq '.metrics.projection | [.queued, .queueEmptyHours, .queueEmptyAt, .dayUsd, .dayUsdAtMidnight, .yesterdayUsd, .limitPts24h]')" \
    = "[2,16,\"$(date -u -d "@$((now + 16 * 3600))" +%FT%TZ)\",6,17.5,0,2]" ] || fail "the projection: $(rq '.metrics.projection')"
}

# Bug: a window with no running hour gives a rate of 0 (or divides by 0), and the projection a figure from it.
t_ratesnone() {
  export TZ=UTC; setup "$(jq -cn --argjson a "$(issue 7 2026-01-01)" '[$a]')"; S=$ST; mkdir -p "$S"; : > "$S/cards.jsonl"
  out=$(loop snapshot --fresh) || fail "snapshot of no records exited non-zero"
  [ "$(rq '.metrics.rates | [.h24.runningHours, .h24.cardsPerHour, .h24.usdPerHour, .d7.cardsPerHour, .d7.prev.usdPerHour, .h24.costly, .d7.totals.cards]')" = '[0,null,null,null,null,[],0]' ] \
    || fail "rates of a window with no running hour: $(rq '.metrics.rates | del(.heat, .h24.buckets, .d7.buckets, .h24.prev.buckets, .d7.prev.buckets)')"
  [ "$(rq '.metrics.projection | [.queued, .queueEmptyHours, .queueEmptyAt, .dayUsdAtMidnight]')" = '[1,null,null,null]' ] \
    || fail "the projection with null rates: $(rq '.metrics.projection')"
}

# Bugs: a test that runs is no running hour, or a line from before slotWait counts its last run's wait for a slot.
# c1: picked 03:00, its test of 05:10 took 4200 seconds, 3600 of them (its wait, no slotWait) a wait for a slot: it
# ran 05:00 to 05:10, so 04 is idle. c2: its live test holds its slot and runs from 11:00 (no waitFor). The fixture
# is its own: in t_ratesh24's, every hour a live step runs to now already runs.
t_ratestestran() {
  export TZ=UTC; setup "$(jq -cn --argjson a "$(issue 7 2026-01-01)" '[$a]')"; S=$ST; mkdir -p "$S"
  d=$(date -u +%F); now=$(date -u -d "${d}T12:30:00Z" +%s)
  jq -cn --arg d "$d" '
    def at($i; $hm; $s; $r; $x): {card: "c\($i)", issue: $i, step: $s, time: "\($d)T\($hm):00Z", tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: ""} * $x;
    at(1; "03:00"; "picked"; "ok"; {title: "T1"}),
    at(1; "05:10"; "test"; "pass"; {sec: 4200, wait: 3600, usage: {input: 0, write: 0, write1h: 0, read: 0, output: 0}}),
    at(2; "10:30"; "picked"; "ok"; {title: "T2"}), at(2; "11:00"; "start"; "ok"; {of: "test"})' > "$S/cards.jsonl"
  recok "$S/cards.jsonl" "the fixture of tests that ran"
  mkdir -p "$T/$CASE/cards"
  echo "{\"step\":\"test\",\"at\":\"${d}T11:00:00Z\",\"turns\":0,\"tests\":null,\"files\":{\"run\":1,\"of\":3},\"action\":\"running the tests\"}" > "$T/$CASE/cards/c2.live"
  out=$(CONVEYOR_NOW=$now loop snapshot --fresh) || fail "snapshot of the fixture of tests that ran exited non-zero"
  [ "$(rq '[.metrics.rates.h24.buckets[] | select(.runningHours > 0) | .start[11:13]]')" = '["05","11","12"]' ] \
    || fail "the running hours of a finished test and a live one: $(rq '.metrics.rates.h24.buckets | map(select(.runningHours > 0))')"
}

# Bug: a test step's wait for a slot was taken from its start, so a run, a wait and a run read as one run at its end.
# c1, a batch's lead: its own tests ran 08:50 to 09:00, it waited for a slot another project held to 10:00 (its
# slotWaitAt), and its batch ran to 10:05: 08 and 10 run, 09 is idle (the bug: 09:50 to 10:05, so 09 ran and 08 not).
# Bug: a test step's seconds were placed back from its line's time, not from when its runs ended. c2, a card a failed
# batch run judged (settle(), lib/claim.sh): the run waited 06:05 to 07:00 and failed at 07:02 (its runEnd), and
# cardfailed() wrote its line at 12:00 after its check on main: 07 runs, 06 and 11 are idle (the bug: 11:03 to 12:00).
t_rateswaitat() {
  export TZ=UTC; setup "$(jq -cn --argjson a "$(issue 7 2026-01-01)" --argjson b "$(issue 8 2026-01-01)" '[$a, $b]')"; S=$ST; mkdir -p "$S"
  d=$(date -u +%F); now=$(date -u -d "${d}T12:30:00Z" +%s)
  jq -cn --arg d "$d" --argjson w0 "$(date -u -d "${d}T09:00:00Z" +%s)" --argjson w1 "$(date -u -d "${d}T10:00:00Z" +%s)" \
    --argjson v0 "$(date -u -d "${d}T06:05:00Z" +%s)" --argjson v1 "$(date -u -d "${d}T07:00:00Z" +%s)" --argjson ve "$(date -u -d "${d}T07:02:00Z" +%s)" '
    def at($i; $hm; $s; $r; $x): {card: "c\($i)", issue: $i, step: $s, time: "\($d)T\($hm):00Z", tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: ""} * $x;
    at(1; "08:40"; "picked"; "ok"; {title: "T1"}),
    at(1; "10:05"; "test"; "pass"; {sec: 4500, slotWait: 3600, slotWaitAt: [[$w0, $w1]], usage: {input: 0, write: 0, write1h: 0, read: 0, output: 0}}),
    at(2; "05:30"; "picked"; "ok"; {title: "T2"}),
    at(2; "12:00"; "test"; "fail"; {sec: 3420, slotWait: 3300, slotWaitAt: [[$v0, $v1]], runEnd: $ve, usage: {input: 0, write: 0, write1h: 0, read: 0, output: 0}})' > "$S/cards.jsonl"
  recok "$S/cards.jsonl" "the fixture of test steps that waited between their runs"
  out=$(CONVEYOR_NOW=$now loop snapshot --fresh) || fail "snapshot of the fixture of test steps that waited between their runs exited non-zero"
  [ "$(rq '[.metrics.rates.h24.buckets[] | select(.runningHours > 0) | .start[11:13]]')" = '["07","08","10"]' ] \
    || fail "the running hours of c1's test step that ran 08:50 to 09:00 and 10:00 to 10:05, and c2's that ran 07:00 to 07:02 (runEnd) with its line at 12:00: $(rq '.metrics.rates.h24.buckets | map(select(.runningHours > 0))')"
}

# Bug: the judge's call of the rule Split large issues (a split line with sec, splitcall(), lib/slices.sh) is no step
# that ran, so its dollars are left out of the 24 hours' usd, byStep.judge and its hour, and the hour stays idle.
# c1: picked 09:00, its split line of 09:10 ($2: 20M Haiku tokens, 300 seconds) kept the issue whole.
t_ratessplit() {
  export TZ=UTC; setup "$(jq -cn --argjson a "$(issue 7 2026-01-01)" '[$a]')"; S=$ST; mkdir -p "$S"
  d=$(date -u +%F); now=$(date -u -d "${d}T12:30:00Z" +%s)
  jq -cn --arg d "$d" '
    def at($i; $hm; $s; $r; $x): {card: "c\($i)", issue: $i, step: $s, time: "\($d)T\($hm):00Z", tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: ""} * $x;
    at(1; "09:00"; "picked"; "ok"; {title: "T1"}),
    at(1; "09:10"; "split"; "kept"; {model: "claude-haiku-5-5", sec: 300, tokens: {claude: 20000000, codex: 0},
      usage: {input: 20000000, write: 0, write1h: 0, read: 0, output: 0},
      split: {hash: "h1", mode: "on", verdict: "keep", why: "one change", size: {areas: 1, chars: 100, doneWhen: 1, files: 1}}})' > "$S/cards.jsonl"
  recok "$S/cards.jsonl" "the split fixture"
  out=$(CONVEYOR_NOW=$now loop snapshot --fresh) || fail "snapshot of the split fixture exited non-zero"
  [ "$(rq '.metrics.rates.h24 | [.usd, .byStep.judge.usd, .runningHours, (.buckets | map(select(.runningHours > 0) | [.start[11:13], .usd]))]')" = '[2,2,1,[["09",2]]]' ] \
    || fail "the split judge's \$2 in the 24 hours: $(rq '.metrics.rates.h24 | {usd, byStep, runningHours, buckets: (.buckets | map(select(.runningHours > 0)))}')"
}

# Bug: each hour's part of a step, or each step kind's sum, is cut to 4 places on its own, so the parts add up to more
# than the step or the window. c1's $0.0002 build ran 09:00 to 12:00 today, a third an hour; c2's $0.0001 build and
# c3's $0.0001 review each ran from 12:40 yesterday to 13:30, 0.6 of it in the 24 hours (they start at 13:00 yesterday).
# Bug: the hours' parts were cut before they were added, so the window counted all of c2's and c3's $0.0001 and read
# $0.0004, not its $0.00032 cut to $0.0003. The parts are cut so that they add up to it, the largest remainders first:
# build's $0.00026 and review's $0.00006 lose as much, and build, first, gets the ten-thousandth; of the buckets, 13:00
# yesterday ($0.00012) and 09:00 and 10:00 today, two of c1's three hours of $0.0000667.
t_ratesround() {
  export TZ=UTC; setup "$(jq -cn --argjson a "$(issue 7 2026-01-01)" '[$a]')"; S=$ST; mkdir -p "$S"
  d=$(date -u +%F); y=$(date -u -d "$d 1 day ago" +%F); now=$(date -u -d "${d}T12:30:00Z" +%s)
  seatset model claude-sonnet-5-5; seatset reviewer gpt-6.1-sol
  jq -cn --arg d "$d" --arg y "$y" '
    def at($day; $i; $hm; $s; $r; $x): {card: "c\($i)", issue: $i, step: $s, time: "\($day)T\($hm):00Z", tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: ""} * $x;
    def u($n): {input: $n, write: 0, write1h: 0, read: 0, output: 0};
    at($d; 1; "09:00"; "picked"; "ok"; {title: "T1"}), at($d; 1; "12:00"; "build"; "ok"; {tokens: {claude: 100}, usage: u(100), model: "claude-sonnet-5-5"}),
    at($y; 2; "12:40"; "picked"; "ok"; {title: "T2"}), at($y; 2; "13:30"; "build"; "ok"; {tokens: {claude: 50}, usage: u(50), model: "claude-sonnet-5-5"}),
    at($y; 3; "12:40"; "picked"; "ok"; {title: "T3"}),
    at($y; 3; "13:30"; "review"; "GO"; {tokens: {codex: 50}, usage: {input: 50, read: 0, output: 0}, counts: {P0: 0, P1: 0, P2: 0, P3: 0}, model: "gpt-6.1-sol"})' > "$S/cards.jsonl"
  recok "$S/cards.jsonl" "the rounding fixture"
  out=$(CONVEYOR_NOW=$now loop snapshot --fresh) || fail "snapshot of the rounding fixture exited non-zero"
  # In ten-thousandths of a dollar: the window, build, review, the sum of byStep, the sum of the buckets, c1's three hours.
  [ "$(rq '.metrics.rates.h24 | def t: . * 10000 | round; [(.usd | t), (.byStep.build.usd | t), (.byStep.review.usd | t), ([.byStep[].usd] | add | t),
      ([.buckets[].usd] | add | t), (.buckets | map(select(.start | test("T(09|10|11):"))) | map(.usd) | add | t)]')" = '[3,3,0,3,3,2]' ] \
    || fail "the parts of tiny steps: $(rq '.metrics.rates.h24 | {usd, byStep, buckets: (.buckets | map(select(.usd > 0)))}')"
}

# Bugs: a card's origin is read from anything but the origin its picked line names (cardorigin(), as each picker
# writes it: cardorigin.test.sh); a card or its dollars counted under two origins or none, so the origins do not add up
# to the window's spend; landed or blocked counted for the wrong origin; a card of 3 days ago in the 24 hours; a card
# with lines but no step yet left out of the count; `conveyor.sh history` without the origins. Snapshot at 12:30 today,
# each build $2, the review $1: g1 (#1) landed 09:30; s1 (a split part) blocked 10:20; f1 (a review follow-up) its
# review 11:10; r1 (main-red) landed 08:30; x1 (#9, a release fix, its cardKind issue: the origin, not the kind,
# counts) its build 07:10; s2 (#12, a slice filed on GitHub) its build 11:20; w1 (#3) only picked and its worktree made
# at 12:00, no step yet: a card of the 24 hours with no dollars; o1 (no origin: picked before picked lines named it,
# so other) and g2 (#2, landed) 3 days ago.
t_ratesorigin() {
  export TZ=UTC; setup "$(jq -cn --argjson a "$(issue 1 2026-01-01)" '[$a]')"; S=$ST; mkdir -p "$S"
  d=$(date -u +%F); w=$(date -u -d "$d 3 days ago" +%F); now=$(date -u -d "${d}T12:30:00Z" +%s)
  seatset model claude-sonnet-5-5; seatset reviewer gpt-6.1-sol
  jq -cn --arg d "$d" --arg w "$w" '
    def at($day; $c; $i; $hm; $s; $r; $x): {card: $c, issue: $i, step: $s, time: "\($day)T\($hm):00Z", tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: ""} * $x;
    {tokens: {claude: 1000000, codex: 0}, usage: {input: 1000000, write: 0, write1h: 0, read: 0, output: 0}, model: "claude-sonnet-5-5"} as $B
    | {tokens: {claude: 0, codex: 500000}, usage: {input: 500000, read: 0, output: 0}, counts: {P0: 0, P1: 0, P2: 0, P3: 0}, model: "gpt-6.1-sol"} as $V
    | at($d; "g1"; 1; "09:00"; "picked"; "ok"; {title: "G1", origin: "github-issue"}), at($d; "g1"; 1; "09:10"; "build"; "ok"; $B), at($d; "g1"; 1; "09:30"; "landed"; "ok"; {sha: "a1", product: false}),
    at($d; "s1"; 0; "10:00"; "picked"; "ok"; {title: "S1", noIssue: "Split part of #5", origin: "split-slice"}), at($d; "s1"; 0; "10:10"; "build"; "ok"; $B),
    at($d; "s1"; 0; "10:20"; "blocked"; "fail"; {reason: "the review found P1 findings"}),
    at($d; "f1"; 0; "11:00"; "picked"; "ok"; {title: "F1", noIssue: "Review follow-up of #1", origin: "review-followup"}), at($d; "f1"; 0; "11:10"; "review"; "GO"; $V),
    at($d; "r1"; 0; "08:00"; "picked"; "ok"; {title: "R1", mainRed: "0123456789abcdef", origin: "main-red"}), at($d; "r1"; 0; "08:10"; "build"; "ok"; $B),
    at($d; "r1"; 0; "08:30"; "landed"; "ok"; {sha: "a2", product: false}),
    at($d; "x1"; 9; "07:00"; "picked"; "ok"; {title: "X1", cardKind: "issue", lane: 1, origin: "release-fix"}), at($d; "x1"; 9; "07:10"; "build"; "ok"; $B),
    at($d; "s2"; 12; "11:00"; "picked"; "ok"; {title: "S2", origin: "split-slice"}), at($d; "s2"; 12; "11:20"; "build"; "ok"; $B),
    at($d; "w1"; 3; "11:50"; "picked"; "ok"; {title: "W1", origin: "github-issue"}), at($d; "w1"; 3; "12:00"; "worktree"; "ok"; {}),
    at($w; "o1"; 0; "10:00"; "picked"; "ok"; {title: "O1", noIssue: "Suite plan"}), at($w; "o1"; 0; "10:10"; "build"; "ok"; $B),
    at($w; "g2"; 2; "11:00"; "picked"; "ok"; {title: "G2", origin: "github-issue"}), at($w; "g2"; 2; "11:10"; "build"; "ok"; $B), at($w; "g2"; 2; "11:30"; "landed"; "ok"; {sha: "a3", product: false})' > "$S/cards.jsonl"
  recok "$S/cards.jsonl" "the origins fixture"
  # The record check is an allowlist of the six origins: a picked line naming any other is refused, at its line.
  l=$(jq -c 'select(.card == "w1" and .step == "picked") | .origin = "elsewhere"' "$S/cards.jsonl")
  [ "$(checkrecs <<<"$l" | cut -f1-2)" = $'1\torigin' ] || fail "the record check took the origin elsewhere: $l"
  out=$(CONVEYOR_NOW=$now loop snapshot --fresh) || fail "snapshot of the origins fixture exited non-zero"
  o='def row: [.cards, .landed, .blocked, .usd]; .byOrigin | [.["github-issue"], .["split-slice"], .["review-followup"], .["main-red"], .["release-fix"], .other] | map(row)'
  [ "$(rq ".metrics.rates.h24 | $o")" = '[[2,1,0,2],[2,0,1,4],[1,0,0,1],[1,1,0,2],[1,0,0,2],[0,0,0,0]]' ] \
    || fail "h24's origins of the fixture's picked lines: $(rq '.metrics.rates.h24.byOrigin')"
  # The origins reconcile: their dollars add up to the 24 hours' spend ($11), their cards to the 7 cards of the 24 hours.
  [ "$(rq '.metrics.rates.h24 | [.usd, ([.byOrigin[].usd] | add), ([.byOrigin[].cards] | add)]')" = '[11,11,7]' ] \
    || fail "h24's origins against its spend: $(rq '.metrics.rates.h24 | {usd, byOrigin}')"
  [ "$(rq ".metrics.rates.d7 | $o")" = '[[3,2,0,4],[2,0,1,4],[1,0,0,1],[1,1,0,2],[1,0,0,2],[1,0,0,2]]' ] \
    || fail "d7's origins of the fixture's picked lines: $(rq '.metrics.rates.d7.byOrigin')"
  h=$(loop history) || fail "conveyor.sh history exited non-zero"
  [ "$(jq -c '.metrics.origins' <<<"$h")" = "$(rq '{h24: .metrics.rates.h24.byOrigin, d7: .metrics.rates.d7.byOrigin}')" ] \
    || fail "history's origins are not the snapshot's: $(jq -c '.metrics.origins' <<<"$h")"
}

# Bugs: a blocked card's spend leaves out the failed session its blocked line's spent names, or its review; a block is
# sorted by its words alone, so a session that asked the owner counts as no-change, or the stuck reason (its seconds
# set by the pack) as cli-crash, a review or judge stall as cli-crash, or a refused ask as cli-crash; a review that
# gave a NO-GO with no finding (no failed session) counts as cli-crash; a card the owner shut (its closed line, as
# shut() writes it), shut while blocked, or retried after a shut is left out; a card leaves out its fix, or counts the
# earlier blocked cards of its issue's run again; a retried card counts as still blocked; a card blocked 9 days ago,
# or one that landed, counts; splitOutcome leaves out the slice cards of a split, or the cards of the issues it filed
# (or counts a step with no price as $0, not in leftOut), leaves out the priced split call of the parent, or the retry
# of a kept issue (it has no split line), moves the spend of a kept card to split when a later forced check split its
# issue, leaves out a slice card retried as a new card once its entry is gone from the queue, mixes kept and split,
# or counts a split of 9 days ago; `conveyor.sh history`
# without the two.
# Snapshot at 12:30 today; a build $2, a review $1, b5's failed session (spent) $1:
#   b1 (#1) build and review, blocked 09:20 (a failed session), shut by the owner 09:30, then retried; b2 (#2) build,
#   its process gone 08:30, then retried; r2 (#2, b2's retry) a $1 build, shut by the owner 10:00 while it ran: its own
#   $1, not the $3 of its issue's run since the last landing;
#   b3 (#3) stuck 08:40 (no spend); b4 (#4) changed nothing and asked the owner; b13 (#13) asked more decisions than
#   ASKMAX, b14 (#14) asked from a session that cannot resume: both askfile; b5 (#5) its build session failed, spent
#   $1; b6 (#6) build, a $1 fix, then the API refused, spent $1: the fix counts; b7 (#7) timed out (exit 124), then
#   its issue closed by hand (SHUT): timeout; b11 (#11) its review stalled twice, b15 (#15) its judge: both timeout,
#   not cli-crash for their review prefix; b8 (#8) no change; b9 (#9) its worktree could not be made; b16 (#16) build,
#   review NO-GO with no finding: other; b10 (#10) build, blocked 9 days ago; l1 (#12) build, landed.
#   s1 (#20) a $1 split call 10:00 into e1 (build, landed) and e2 (a build with no price, on the belt); s2 (#24) a $1
#   split call 10:00 into the GitHub issue #25, whose card f1 built and landed; k1 (#21) kept, build, landed; k3 (#23)
#   kept, its worktree could not be made (other), retried: k4 (#23, no split line) build, landed: it stays under kept,
#   though k5 (#23, picked after k4 landed, on the belt) a forced check split 11:10 into h1 and h2, no line yet (bug: the issue's
#   latest verdict, not the last before k4 started, put k4 under split); k2 (#22) kept 9 days
#   ago, build. c1 (#26) kept 07:10, build, a failed session with no spent (other), retried; c2 (#26) a forced check
#   split it 09:10 into the entry ga: c1 stays under kept. g1 (ga) blocked, retried as g2 (ga, a new card id, its entry
#   gone from the queue) build, landed: both are children of c2.
t_ratesblockspend() {
  export TZ=UTC; setup "$(jq -cn --argjson a "$(issue 1 2026-01-01)" '[$a]')"; S=$ST; mkdir -p "$S"
  d=$(date -u +%F); p=$(date -u -d "$d 9 days ago" +%F); now=$(date -u -d "${d}T12:30:00Z" +%s)
  seatset model claude-sonnet-5-5; seatset reviewer gpt-6.1-sol
  jq -cn --arg d "$d" --arg p "$p" '
    def at($day; $c; $i; $hm; $s; $r; $x): {card: $c, issue: $i, step: $s, time: "\($day)T\($hm):00Z", tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: ""} * $x;
    def l($c; $i; $hm; $s; $r; $x): at($d; $c; $i; $hm; $s; $r; $x);
    def pk($c; $i): l($c; $i; "07:00"; "picked"; "ok"; {title: $c});
    def bl($c; $i; $hm; $why): l($c; $i; $hm; "blocked"; "fail"; {reason: $why});
    {tokens: {claude: 1000000, codex: 0}, usage: {input: 1000000, write: 0, write1h: 0, read: 0, output: 0}, model: "claude-sonnet-5-5"} as $B
    | {tokens: {claude: 0, codex: 500000}, usage: {input: 500000, read: 0, output: 0}, counts: {P0: 0, P1: 0, P2: 0, P3: 0}, model: "gpt-6.1-sol"} as $V
    | {step: "build", tokens: {claude: 500000, codex: 0}, usage: {input: 500000, write: 0, write1h: 0, read: 0, output: 0}, model: "claude-sonnet-5-5"} as $F
    | {mode: "on", hash: "h", why: "", filed: [], size: {areas: 1, chars: 100, doneWhen: 2, files: 2}} as $sp
    | {covers: [1], dependsOn: []} as $cv
    | pk("b1"; 1), l("b1"; 1; "08:00"; "build"; "ok"; $B), l("b1"; 1; "09:00"; "review"; "NO-GO"; $V), bl("b1"; 1; "09:20"; "review 2: session failed (exit 1)"),
    l("b1"; 1; "09:30"; "closed"; "ok"; {reason: "shut by the owner"}),
    pk("b2"; 2), l("b2"; 2; "08:00"; "build"; "ok"; $B), bl("b2"; 2; "08:30"; "its process was gone: the machine or the loop stopped"),
    l("r2"; 2; "09:00"; "picked"; "ok"; {title: "r2"}), l("r2"; 2; "09:30"; "build"; "ok"; ($F | del(.step))), l("r2"; 2; "10:00"; "closed"; "ok"; {reason: "shut by the owner"}),
    pk("b3"; 3), bl("b3"; 3; "08:40"; "build: no process of this step ran for 900s (the pack'"'"'s stuck and reviewPause), so the engine stopped the card"),
    pk("b4"; 4), bl("b4"; 4; "08:00"; "build: the session changed nothing and asks the owner: which file?"),
    pk("b5"; 5), (bl("b5"; 5; "08:00"; "build: session failed (exit 1)") + {spent: $F}),
    pk("b13"; 13), bl("b13"; 13; "08:00"; "build: asked more than 2 decisions"),
    pk("b14"; 14), bl("b14"; 14; "08:00"; "build: it asked the owner a decision, but only a Claude build session can ask, as the answer resumes it"),
    pk("b11"; 11), bl("b11"; 11; "08:00"; "review 1: stalled twice at review: no progress since 07:30"),
    pk("b15"; 15), bl("b15"; 15; "08:00"; "review 1: the judge stalled twice at review: no progress since 07:30"),
    pk("b6"; 6), l("b6"; 6; "08:00"; "build"; "ok"; $B), l("b6"; 6; "08:20"; "fix"; "ok"; ($F | del(.step))), (bl("b6"; 6; "08:30"; "review 1: the model API refused the request") + {spent: $F}),
    pk("b7"; 7), bl("b7"; 7; "08:00"; "build: session failed (exit 124 after 3600s)"),
    l("b7"; 7; "08:10"; "closed"; "ok"; {reason: "the issue was closed by hand while the card was blocked"}),
    pk("b8"; 8), bl("b8"; 8; "08:00"; "build: the session made no change"),
    pk("b9"; 9), bl("b9"; 9; "07:10"; "worktree: the worktree could not be made"),
    pk("b16"; 16), l("b16"; 16; "08:00"; "build"; "ok"; $B), l("b16"; 16; "09:00"; "review"; "NO-GO"; $V),
    bl("b16"; 16; "09:10"; "review 1 is NO-GO with no finding to fix: UNPROVEN: the change is not run"),
    at($p; "b10"; 10; "07:00"; "picked"; "ok"; {title: "b10"}), at($p; "b10"; 10; "08:00"; "build"; "ok"; $B), at($p; "b10"; 10; "08:30"; "blocked"; "fail"; {reason: "shut by the owner"}),
    pk("l1"; 12), l("l1"; 12; "08:00"; "build"; "ok"; $B), l("l1"; 12; "09:00"; "landed"; "ok"; {sha: "a1", product: false}),
    pk("s1"; 20), l("s1"; 20; "10:00"; "split"; "split"; ($F | del(.step)) + {sec: 30, split: ($sp + {verdict: "split", slices: [{title: "A", doneWhen: ["a"]} + $cv, {title: "B", doneWhen: ["b"]} + $cv], cards: ["e1", "e2"]})}),
    l("s1"; 20; "10:01"; "closed"; "ok"; {}),
    l("e1"; 0; "10:30"; "picked"; "ok"; {title: "A", noIssue: "Split part of #20", origin: "split-slice"}), l("e1"; 0; "11:00"; "build"; "ok"; $B),
    l("e1"; 0; "11:30"; "landed"; "ok"; {sha: "a2", product: false}),
    l("e2"; 0; "10:30"; "picked"; "ok"; {title: "B", noIssue: "Split part of #20", origin: "split-slice"}), l("e2"; 0; "11:00"; "build"; "ok"; {tokens: {claude: 500000, codex: 0}}),
    pk("s2"; 24), l("s2"; 24; "10:00"; "split"; "split"; ($F | del(.step)) + {sec: 30, split: ($sp + {verdict: "split", slices: [{title: "C", doneWhen: ["c"]} + $cv], filed: [25]})}),
    l("s2"; 24; "10:01"; "closed"; "ok"; {}),
    l("f1"; 25; "10:30"; "picked"; "ok"; {title: "C"}), l("f1"; 25; "11:00"; "build"; "ok"; $B), l("f1"; 25; "11:30"; "landed"; "ok"; {sha: "a4", product: false}),
    pk("k1"; 21), l("k1"; 21; "07:30"; "split"; "kept"; {split: ($sp + {verdict: "keep"})}), l("k1"; 21; "08:00"; "build"; "ok"; $B),
    l("k1"; 21; "09:00"; "landed"; "ok"; {sha: "a3", product: false}),
    pk("k3"; 23), l("k3"; 23; "07:30"; "split"; "kept"; {split: ($sp + {verdict: "keep"})}), bl("k3"; 23; "07:40"; "worktree: the worktree could not be made"),
    l("k4"; 23; "09:00"; "picked"; "ok"; {title: "k4"}), l("k4"; 23; "09:30"; "build"; "ok"; $B), l("k4"; 23; "10:30"; "landed"; "ok"; {sha: "a5", product: false}),
    l("k5"; 23; "11:00"; "picked"; "ok"; {title: "k5"}), l("k5"; 23; "11:10"; "split"; "split"; {split: ($sp + {verdict: "split", slices: [{title: "D", doneWhen: ["d"]} + $cv, {title: "E", doneWhen: ["e"]} + $cv], cards: ["h1", "h2"]})}),
    pk("c1"; 26), l("c1"; 26; "07:10"; "split"; "kept"; {split: ($sp + {verdict: "keep"})}), l("c1"; 26; "08:00"; "build"; "ok"; $B),
    bl("c1"; 26; "08:30"; "build: session failed (exit 1)"),
    l("c2"; 26; "09:00"; "picked"; "ok"; {title: "c2"}), l("c2"; 26; "09:10"; "split"; "split"; {split: ($sp + {verdict: "split", slices: [{title: "G", doneWhen: ["g"]} + $cv], cards: ["ga"]})}),
    l("c2"; 26; "09:11"; "closed"; "ok"; {}),
    l("g1"; 0; "09:20"; "picked"; "ok"; {title: "G", noIssue: "Split part of #26", origin: "split-slice", entry: "ga"}), bl("g1"; 0; "09:30"; "worktree: the worktree could not be made"),
    l("g2"; 0; "10:00"; "picked"; "ok"; {title: "G", noIssue: "Split part of #26", origin: "split-slice", entry: "ga"}), l("g2"; 0; "10:30"; "build"; "ok"; $B),
    l("g2"; 0; "11:00"; "landed"; "ok"; {sha: "a6", product: false}),
    at($p; "k2"; 22; "07:00"; "picked"; "ok"; {title: "k2"}), at($p; "k2"; 22; "07:30"; "split"; "kept"; {split: ($sp + {verdict: "keep"})}),
    at($p; "k2"; 22; "08:00"; "build"; "ok"; $B)' > "$STUB/all.jsonl"
  grep -Ev '"card":"(b1|b2|k3|c1|g1)"' "$STUB/all.jsonl" > "$S/cards.jsonl"; grep -E '"card":"(b1|b2|k3|c1|g1)"' "$STUB/all.jsonl" > "$S/retried.jsonl"
  recok "$S/cards.jsonl" "the blocked spend fixture"; recok "$S/retried.jsonl" "the blocked spend fixture's retried card"
  out=$(CONVEYOR_NOW=$now loop snapshot --fresh) || fail "snapshot of the blocked spend fixture exited non-zero"
  # Each category as [[blocked: cards, usd, leftOut], [retried: the same]], in the order of the Done-when list.
  o='.blockedSpend | [.["owner-shut"], .askfile, .["cli-crash"], .timeout, .["no-change"], .["process-gone"], .other] | map([.blocked, .retried] | map([.cards, .usd, .leftOut]))'
  [ "$(rq ".metrics | $o")" = '[[[1,1,0],[1,3,0]],[[3,0,0],[0,0,0]],[[2,5,0],[0,0,0]],[[3,0,0],[0,0,0]],[[1,0,0],[0,0,0]],[[1,0,0],[1,2,0]],[[2,3,0],[3,2,0]]]' ] \
    || fail "the blocked cards' spend by why and retry: $(rq '.metrics.blockedSpend')"
  [ "$(rq '.metrics.splitOutcome | [.split, .kept] | map([.cards, .children, .parentUsd, .childUsd, .usd, .leftOut])')" = '[[4,5,2,6,8,1],[4,0,6,0,6,0]]' ] \
    || fail "the split outcomes against their downstream spend: $(rq '.metrics.splitOutcome')"
  h=$(loop history) || fail "conveyor.sh history exited non-zero"
  [ "$(jq -c '.metrics | {blockedSpend, splitOutcome}' <<<"$h")" = "$(rq '.metrics | {blockedSpend, splitOutcome}')" ] \
    || fail "history's blockedSpend and splitOutcome are not the snapshot's: $(jq -c '.metrics | {blockedSpend, splitOutcome}' <<<"$h")"
}
