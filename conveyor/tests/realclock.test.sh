#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# noCache: true in .conveyor/project.json. These cases depend on elapsed time or real file timestamps.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh" # nocachecheck()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"

# Bug it catches: Order first released #5 in second T, and another tab held #5 and queued it again in that same
# second: the record showed #5 released at T again, so the Undo's hold --released T held #5 again and undid that Queue.
# The other tab's hold waits on the control lock, so it acts as soon as release --plain returns: the case checks that
# T has ended by then, and that the Undo then leaves #5 queued. On the real clock, as that wait on it is the fix.
t_controlplainsecond() {
  local out c t
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  c=$ST/control.json
  loop control hold 5 6 >/dev/null || fail "hold 5 6 was refused"
  out=$(loop control release --plain 5 6 2>&1) || fail "control release --plain 5 6 failed: $out"
  t=$(jq -r '.released["5"]' "$c")
  [ "$out" = "conveyor: control release --plain --at $t 5 6: saved" ] || fail "control release --plain 5 6, #5 dated $t, printed '$out'"
  [ "$(jq -r '$t | fromdate' --arg t "$t" <<<null)" -lt "$(date +%s)" ] \
    || fail "control release --plain 5 6 dated #5 $t and returned before that second ended: a hold and Queue in it date #5 $t again"
  # The other tab: a hold of #5, then a Queue of #5.
  loop control hold 5 >/dev/null || fail "hold 5 was refused"
  loop control release 5 >/dev/null || fail "release 5 was refused"
  out=$(loop control hold --released "$t" 5 6 2>&1) || fail "control hold --released $t 5 6 failed: $out"
  [ "$out" = "conveyor: control hold --released $t 6: saved" ] && [ "$(jq -c .held "$c")" = '[6]' ] \
    || fail "control hold --released $t 5 6, #5 held and queued again in another tab, printed '$out' and left held $(jq -c .held "$c")"
}

# Review of #2724, E2. Bug it catches: the rerun gave the hook's run for each push URL a pushTimeout of its own, where
# the push gives one to all its runs together (pushone()). With pushTimeout 2, each run takes 1.2 s (times the load
# factor, as the limit is): each is under the limit, the two together are past it, so the card is blocked as past its
# time limit, after the run for the second URL began. The sleep is the check's own time: a limit is real time.
t_pushrednochangelimit() {
  local out sha land track
  pushnochangeset; echo 1.2 > "$STUB/hook-sleep"; tune '.tunables.pushTimeout = 2'
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason' | sed -n 1p) == *"The push check typecheck-web ran past its time limit of "*"s on main at ${sha:0:12}"* ]] \
    && [ "$(grep -c '^origin ' "$STUB/hookat" 2>&1)" = 2 ] && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "nochange on cfix (pushTimeout 2; the hook takes 1.2 s for each of 2 push URLs) was not blocked as past its time limit after both runs began: $out: $(cat "$STUB/hookat" 2>&1) $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# Bug it catches: the count took the list's lock, as a filing does, so it waited for each filing and each earlier count
# to end (a traced run on the build machine spent 12.5 seconds in that wait). The test holds the lock as a filing does.
# 100 entries of 30 files, of 10 cards. Card c0-1 is in flight, and so is c9-2, the Tests page's new card for c0-2
# (its was): the 20 entries of the two wait (the entries' one pass looks both up). The other 80 pack into 9 cards: the
# number the count printed before the change, with no lock held (10 with c0-2's entries, 12 with c0-1's too).
t_healsbatchcount() {
  local out rc s e fd i ms ids=()
  setup '[]'
  for ((i = 0; i < 100; i++)); do
    ids+=("h-$i")
    jq -cn --arg i "h-$i" --argjson n $((i % 10 + 1)) --arg f "[P2] src/f$((i % 30)).sh:$((i % 7 + 1)) fault $i. Proof: p" \
      '{id: $i, card: "c0-\($n)", issue: $n, repo: "r", area: "area:engine", finding: $f, why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z"}'
  done > "$ST/selfheals.jsonl"
  { for ((i = 2; i <= 10; i++)); do landed "$i"; done; landed 1 | jq -c '.step = "picked"'; landed 2 | jq -c '.card = "c9-2" | .step = "picked"'; } >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{id: "abcabcabcabc", card: "c9-2", was: ["c0-2"], title: "t", body: "b", time: "2026-11-30T00:00:00Z"}]}' > "$ST/testactions/cards.json"
  exec {fd}>>"$ST/selfheals.jsonl.lock" && flock "$fd" || fail "the list's lock could not be taken"
  s=$EPOCHREALTIME
  out=$(timeout "$(loadlimit 10)" bash -c 'CONVEYOR_MAIN=$1 CONVEYOR_CARDS=$2 bash "$3/conveyor.sh" heals batch area:engine --count "${@:4}"' _ "$R" "$T/$CASE/cards" "$SRC" "${ids[@]}" 2>&1 {fd}>&-); rc=$?
  e=$EPOCHREALTIME
  exec {fd}>&-
  [ "$rc" = 0 ] && [ "$out" = 9 ] || fail "the count did not print 9 while a filing held the list's lock (rc $rc): $out"
  ms=$(loadlimit 2000 10000)
  (( (${e/./} - ${s/./}) / 1000 < ms )) || fail "the count of 100 entries took $(( (${e/./} - ${s/./}) / 1000 )) ms (limit $ms: 2000 times the load factor $CASE_LOAD)"
}

# Bug it catches: dayspent() chose the day's lines and wrote its reading to the turn's file (DAYSPENT) after it priced
# them, so pricing that ran past midnight gave yesterday's sum today's file time, and every other project's
# machinedaywhy() (and the snapshot's health) took it as today's spend: picks paused with nothing spent today. Here the
# lines are chosen at 23:59:59 UTC of 2026-11-01 (CONVEYOR_NOW), $9.10 spent that day, and the file is written on the
# real clock, a later day: the file must not keep that day's reading. A second call on the real clock, $2 spent today,
# must still write its reading, which the other projects read (a fix that never writes passes the first check alone).
# The real clock is read: the line of today is dated by it, so any day after 2026-11-01 gives the same result.
# Bug it catches: the second call read today in UTC, so a run across UTC midnight left c0-b (dated at setup) out of
# today and printed 0. It runs in the time zone where the line's time is noon, 11 hours or more from a midnight.
t_h25dayturn() {
  local now noon
  setup '[]'
  usdline c0-a 0 build 9.1 || fail "the priced line"
  now=$(date -u +%FT%TZ)
  usdline c0-b 0 build 2 "$T/$CASE/today" && jq -c --arg t "$now" '.time = $t' "$T/$CASE/today" >> "$ST/cards.jsonl" \
    || fail "the priced line of today"
  # A POSIX zone of UTC minus (the line's UTC hour - 12): the line's local time is 12:xx.
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  noon=XXX$((10#${now:11:2} - 12))
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export TZ=UTC; f=$STATE.day; : > "$f"; CONVEYOR_NOW=1793577599 DAYSPENT=$f dayspent | jq -c .usd; printf "late: %s\n" "$(cat "$f")"
    export TZ=$noon; g=$STATE.today; : > "$g"; DAYSPENT=$g dayspent | jq -c .usd; printf "today: %s\n" "$(jq -c .usd "$g")"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'9.1\nlate: \n2\ntoday: 2' ] \
    || fail "dayspent at 23:59:59 of 2026-11-01, written on a later day, did not print \$9.10 or left that day's reading in the turn's file, or the reading of today (\$2) was not written (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h44a309dedd29. Checks records.sh machinedaywhy() and state() through their real callers after
# sharing the all-projects daily limit calculation with pylib/snapshot/healthin.py: summing two projects' fresh day
# files, reading this project fresh into DAYSPENT when its day file is empty (keeping dayspent()'s midnight guard so
# pricing for an earlier day leaves DAYSPENT empty, and skipunknown() so checked unknown card lines in this project
# are not priced), keeping another project's lines with a newer engine's field when read fresh via otherspent(),
# noting an unreadable record under DAYNOTE, and refusing bad host records with the records-not-understood message.
t_h25machineday() {
  local o=$T/$CASE/other sd=$T/$CASE/otherstate now noon
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$o" "$sd" || fail "other project dirs"
  now=$(date -u +%FT%TZ)
  USDREPO=belt usdline c0-m 0 build 0.6 "$T/$CASE/today" && jq -c --arg t "$now" '.time = $t' "$T/$CASE/today" >> "$ST/cards.jsonl" \
    && jq -c --arg t "$now" '.card = "c0-u" | .time = $t | .futureField = 1 | .tokens.claude = 250000 | .usage.output = 250000' "$T/$CASE/today" >> "$ST/cards.jsonl" \
    && USDREPO=belt usdline c0-old 0 build 1.2 "$ST/cards.jsonl" \
    && USDREPO=other usdline c0-o 0 build 0.2 "$T/$CASE/otoday" && jq -c --arg t "$now" '.time = $t' "$T/$CASE/otoday" >> "$sd/cards.jsonl" \
    && jq -c --arg t "$now" '.card = "c0-ou" | .time = $t | .futureField = 1 | .tokens.claude = 250000 | .usage.output = 250000' "$T/$CASE/otoday" >> "$sd/cards.jsonl" \
    || fail "priced lines"
  # shellcheck disable=SC2034 # read by fx_in's commands
  noon=XXX$((10#${now:11:2} - 12))
  echo '{"usd":0.5}' > "$ST/cards.jsonl.day" && echo '{"usd":0.4}' > "$sd/cards.jsonl.day" \
    && jq -n --arg m "$R" --arg o "$o" --arg sd "$sd" \
      '{main: $o, stateDir: $sd, dayUsd: 1, records: [{repo: "belt", main: $m}, {repo: "other", main: $o}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "host file and day files"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'check >/dev/null 2>&1 || exit 1
    export TZ=$noon
    printf "state1: %s\n" "$(state "{}" 0 99999999)"
    printf "why1: %s\n" "$(machinedaywhy)"
    : > "$STATE.day"
    DAYSPENT=$T/$CASE/fresh.day why2=$(machinedaywhy); printf "why2: %s\n" "$why2"
    printf "day: %s\n" "$(jq -c .usd "$T/$CASE/fresh.day")"
    : > "$T/$CASE/late.day"
    why3=$(TZ=UTC CONVEYOR_NOW=1793577599 DAYSPENT=$T/$CASE/late.day machinedaywhy); printf "why3: %s\n" "$why3"
    printf "late: %s\n" "$(cat "$T/$CASE/late.day")"
    rm -f "'"$sd"'/cards.jsonl.day"
    machinedaywhy >"$T/$CASE/other.out" 2>"$T/$CASE/other.err"; printf "otherrc: %s\n" "$?"
    jq -n --arg m "$MAIN" "{dayUsd: 1, records: [{repo: \"belt\", main: \$m}, {repo: \"gone\", main: \"$T/$CASE/missing\"}]}" > "$HOST"
    DAYNOTE=1 machinedaywhy >"$T/$CASE/miss.out" 2>"$T/$CASE/miss.err"; printf "missrc: %s\n" "$?"
    echo "{\"dayUsd\":1,\"records\":\"bad\"}" > "$HOST"
    machinedaywhy >"$T/$CASE/bad.out" 2>"$T/$CASE/bad.err"; printf "badrc: %s\n" "$?"'
  [ "$RC" = 0 ] \
    && grep -qx 'state1: paused by all-projects daily limit' "$T/$CASE/run.out" \
    && grep -qx "why1: today's spend of every project, \$0.90, is 90% or more of the \$1 all-projects daily limit" "$T/$CASE/run.out" \
    && grep -qx "why2: today's spend of every project, \$1, is 90% or more of the \$1 all-projects daily limit" "$T/$CASE/run.out" \
    && grep -qx 'day: 0.6' "$T/$CASE/run.out" \
    && grep -qx "why3: today's spend of every project, \$1.20, is 90% or more of the \$1 all-projects daily limit" "$T/$CASE/run.out" \
    && grep -qx 'late: ' "$T/$CASE/run.out" \
    && grep -qx 'otherrc: 0' "$T/$CASE/run.out" \
    && grep -qx "today's spend of every project, \$5.80, is 90% or more of the \$1 all-projects daily limit" "$T/$CASE/other.out" \
    && grep -qx 'missrc: 1' "$T/$CASE/run.out" \
    && grep -q 'counts gone as \$0' "$T/$CASE/miss.err" \
    && grep -qx 'badrc: 1' "$T/$CASE/run.out" \
    && grep -q 'are not understood' "$T/$CASE/bad.err" \
    || fail "machinedaywhy/state mismatch (exit $RC): out=$(cat "$T/$CASE/run.out") other=$(cat "$T/$CASE/other.out" "$T/$CASE/other.err" 2>&1) miss=$(cat "$T/$CASE/miss.err" 2>&1) bad=$(cat "$T/$CASE/bad.err" 2>&1)"
}

# A kept pass skipped the clock checks, or those checks forced unrelated cases to run again.
t_realclockcache() {
  nocachecheck conveyor/tests/realclock.test.sh conveyor/tests/{pushblockfix,healsbatchcount,healsengine25}.test.sh
}
