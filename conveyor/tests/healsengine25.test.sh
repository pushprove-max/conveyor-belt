#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# turn's reading of today's spend (dayspent()), the dollar cap of a retry after the model API's refusal (apitries(),
# usdleft()), a build's end with no reply once that limit is spent (session1()) and the OUTSIDE rulings a no-issue card's judge is given (outsideruled()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdline(), usdcard(), usdsession()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh" # nocachecheck()

# History readers in subshells used to start a fresh database process for every read.
t_h25turnhistory() {
  setup '[]'
  qrec 6 > "$ST/cards.jsonl"
  fx_in 'CONVEYOR_STDB_DIRECT=1
    stdbkeeps || exit 1
    python3() { return 1; }
    turncards history'
  [ "$RC" = 0 ] && jq -es 'map(.issue) == [6]' "$T/$CASE/run.out" >/dev/null \
    || fail "turncards history could not reuse the parent reading: $(cat "$T/$CASE/run.out")"
}

# A failed question left the day file empty, so the next reader priced the same day again.
t_h25dayfailed() {
  setup '[]'
  fx_in 'DAYSPENT=$STATE.day
    recordask() { echo "$1" >> "$T/$CASE/questions"; return 2; }
    if dayspent || dayspent; then exit 1; fi
    [ "$(<"$DAYSPENT")" = - ] && [ "$(<"$T/$CASE/questions")" = dayspent ]'
  [ "$RC" = 0 ] || fail "dayspent did not keep a failed reading for the turn: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: dayspent() chose the day's lines and wrote its reading to the turn's file (DAYSPENT) after it priced
# them, so pricing that ran past midnight gave yesterday's sum today's file time, and every other project's
# machinedaywhy() (and the snapshot's health) took it as today's spend: picks paused with nothing spent today. Here the
# lines are chosen at 23:59:59 UTC of 2026-11-01 (CONVEYOR_NOW), $9.10 spent that day, and the file is written on the
# real clock, a later day: the file must not keep that day's reading. A second call on the real clock, $2 spent today,
# must still write its reading, which the other projects read (a fix that never writes passes the first check alone).
# The real clock is read: the line of today is dated by it, so any day after 2026-11-01 gives the same result.
# noCache: true (this file's test.files entry, .conveyor/project.json): dayspent() compares the file's real OS mtime
# against today, so t_h25dayturn() reads the real clock and a kept pass must not hide a clock-dependent failure.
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

# Bug it catches: this repository's pack did not mark this file noCache, so a card's run (cacheoff(), lib/testcache.sh)
# could reuse a kept pass without running t_h25dayturn() against the real clock.
t_h25nocache() { nocachecheck conveyor/tests/healsengine25.test.sh; }

# Bug it catches: usdleft() raised the cap of a retry to one cent when the tries before it had spent all of USDBASE,
# so a build the API refused after it spent the $2 left ran again (four more tries) past the dollar limit; and it
# rounded what was left, so $0.006 left gave a cap of one cent, over the limit. Here the one try spends $1.994 of
# USDBASE 2 (99,700 output tokens at $20 a million) and is refused (API Error 529): less than a cent is left, so no
# second try runs, and the reason names the limit.
t_h25usdretry() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'USDBASE=2; sleep() { :; }; apihold() { :; }; apimark() { :; }
    session1() { echo try >> "$T/$CASE/tries"; : > "$FXWT.err"
      echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"API Error: 529 overloaded\"}" > "$FXWT.out"
      echo "{\"step\":\"build\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input\":0,\"write\":0,\"write1h\":0,\"read\":0,\"output\":99700}}" > "$FXWT.spent"
      echo "session failed (exit 1)"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT"'
  [ "$RC" != 0 ] && [ "$(wc -l < "$T/$CASE/tries")" = 1 ] && grep -q 'dollar limit' "$T/$CASE/run.out" \
    || fail "a build refused after it spent \$1.994 of USDBASE 2 ran again, or its reason names no dollar limit (exit $RC, tries $(wc -l < "$T/$CASE/tries" 2>&1)): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals list): the pricer rounded step spend to 4 decimal places, so 99,502 output tokens of
# claude-opus-5-5 ($1.99004 at $20/M) rounded to $1.99 and usdleft() gave a $0.01 retry cap when only $0.00996 was left
# of USDBASE 2. Also checks that 99,500 tokens ($1.99 exact) still allows $0.01 and scientific-notation spend (1 token,
# 2e-05) lowers USDLEFT below $2 rather than being zeroed.
t_h25usdsubcent() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'USDBASE=2; sleep() { :; }; apihold() { :; }; apimark() { :; }
    session1() { echo try >> "$T/$CASE/tries"; : > "$FXWT.err"
      echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"API Error: 529 overloaded\"}" > "$FXWT.out"
      echo "{\"step\":\"build\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input\":0,\"write\":0,\"write1h\":0,\"read\":0,\"output\":99502}}" > "$FXWT.spent"
      echo "session failed (exit 1)"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT"; echo "api_rc=$?"
    d99500=$(jq -cn "[{step:\"build\",model:\"claude-opus-5-5\",usage:{input:0,write:0,write1h:0,read:0,output:99500}}]" | stepswork floor | jq -r ".usd // 0")
    usdleft "$d99500"; echo "exact_rc=$? exact_left=$USDLEFT"
    d1=$(jq -cn "[{step:\"build\",model:\"claude-opus-5-5\",usage:{input:0,write:0,write1h:0,read:0,output:1}}]" | stepswork floor | jq -r ".usd // 0")
    usdleft "$d1"; echo "tiny_rc=$? tiny_left=$USDLEFT"'
  [ "$(wc -l < "$T/$CASE/tries")" = 1 ] && grep -qx 'api_rc=1' "$T/$CASE/run.out" && grep -q 'dollar limit' "$T/$CASE/run.out" \
    || fail "a build refused after spending \$1.99004 (99,502 output tokens) of USDBASE 2 ran a retry (tries $(wc -l < "$T/$CASE/tries" 2>&1)): $(cat "$T/$CASE/run.out")"
  grep -qx 'exact_rc=0 exact_left=0.01' "$T/$CASE/run.out" \
    || fail "99,500 output tokens (\$1.99 exact) of USDBASE 2 did not leave USDLEFT=0.01: $(cat "$T/$CASE/run.out")"
  grep -qx 'tiny_rc=0 tiny_left=1.99' "$T/$CASE/run.out" \
    || fail "1 output token (\$0.00002, scientific notation) of USDBASE 2 did not lower USDLEFT to 1.99: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a build that ended with exit 0, no reply and no change after its tries spent all its dollar limit
# left was not resumed, but session1() took the success path, so the card blocked as a session that left no reply and
# its reason named no limit. Here the shared claude stub answers with an assistant event, no reply, no change and
# 100,000 output tokens of the builder seat's Claude Opus 5.5 ($2 at $20 a million) under USDBASE 0.01: one session
# runs, session1 fails, and its reason names the dollar limit.
t_h25emptyspent() {
  setup '[]'; fx_wt : b.txt one
  jq -cn '{type: "system", subtype: "init", session_id: "s-1"}, {type: "assistant", session_id: "s-1", message: {model: "claude-opus-5-5", content: []}},
    {type: "result", subtype: "success", is_error: false, result: "", session_id: "s-1",
     usage: {input_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100000}}' > "$STUB/claude-usage" \
    && : > "$STUB/build" || fail "the stub's stream, and its build that changes nothing"
  loop control model claude claude-opus-5-5 medium > /dev/null || fail "the builder seat on a priced model"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'echo "{}" > "$FXWT.settings"; USDBASE=0.01; session1 "$FXWT" "the brief" build builder; echo "rc $?"'
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && grep -qx 'rc 1' "$T/$CASE/run.out" && grep -q 'dollar limit' "$T/$CASE/run.out" \
    || fail "a build that ended with no reply after it spent all of USDBASE ran again, or did not fail naming the dollar limit (sessions $(wc -l < "$STUB/sessions" 2>&1)): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: stdbrpc() runs the caller's own command where no daemon listens on the socket named; a caller whose
# command it ran wrong (another module, or the folder given to pylib.views, which takes none) gave another answer than
# with no socket named. stdb() and pyview() are asked with CONVEYOR_STDB_SOCK naming a file no daemon listens on, then
# with CONVEYOR_STDB_DIRECT: the answers are the same and not empty.
t_h25rpcgone() {
  setup '[]'
  usdline c0-a 0 build 1 || fail "the priced line"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  # Where the loader installed no stdb_rpc builtin (macOS), a stand-in answers as it does with no daemon: 69, nothing sent.
  fx_in '[ "$(type -t stdb_rpc)" = builtin ] || stdb_rpc() { return 69; }
    : > "$T/$CASE/none.sock"; export CONVEYOR_STDB_SOCK=$T/$CASE/none.sock; unset CONVEYOR_STDB_DIRECT
    a=$(stdb ask card c0-a | pyview steps | jq -c "map(.step)"); echo "gone: $a"
    export CONVEYOR_STDB_DIRECT=1; b=$(stdb ask card c0-a | pyview steps | jq -c "map(.step)"); echo "direct: $b"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'gone: ["build"]\ndirect: ["build"]' ] \
    || fail "stdb and pyview where no daemon listens on the socket did not answer as with none named (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: outsideruled() of a card with no GitHub issue asked the state database for the retried lines of
# issue 0, every no-issue card's (split parts are such cards), and cut them down to the card only in jq: each review
# read a history that grows. Here c0-a's retried review holds an OUTSIDE ruling and c0-b's another: c0-a's judge gets
# its own alone, and no question of issue 0's retried lines is asked.
t_h25outsideone() {
  local l
  setup '[]'
  for l in a b; do
    jq -cn --arg c "c0-$l" --arg repo "${R##*/}" '{card: $c, issue: 0, step: "review", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: "", reason: "", repo: $repo, judge: {outside: [{finding: "finding of \($c)", reason: "elsewhere"}]}}' >> "$ST/retried.jsonl" \
      || fail "the retried review line of c0-$l"
  done
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { printf "%s\n" "$*" >> "$T/$CASE/asked"; real_stdb "$@"; }
    outsideruled c0-a 0'
  [ "$RC" = 0 ] && grep -q 'finding of c0-a' "$T/$CASE/run.out" && ! grep -q 'finding of c0-b' "$T/$CASE/run.out" \
    && ! grep -qx 'ask issue retried 0' "$T/$CASE/asked" \
    || fail "outsideruled c0-a 0 did not give c0-a's ruling alone, or asked for every no-issue card's retried lines (exit $RC): $(cat "$T/$CASE/run.out") asked: $(cat "$T/$CASE/asked" 2>&1)"
}

# Self-heals entry h172e14e816a7. Bug it catches: spent() dropped judge charges from the issue total (pyview issue),
# so a judge charge on an earlier card of an issue that put the issue over issueusd did not stop usdstop() from
# starting the next card's session. Card c1 (retried, issue #5) spent $3 in build, $1 in review and $7 in its review's
# judge ($11 total, $4 without the judge) under issueusd=10 and cardusd=off: card c2's session must be refused at the
# issue limit.
t_h25usdissue() {
  setup '[]'
  loop control rules issueusd=10 cardusd=off > /dev/null || fail "the issue dollar limit could not be set"
  usdline c1 5 build 3 "$ST/retried.jsonl" || fail "c1's build line"
  jq -cn --arg repo "${R##*/}" '{card:"c1",issue:5,step:"review",time:"2026-11-01T00:01:00Z",tokens:{claude:50000,codex:0},result:"NO-GO",sha:"",reason:"",repo:$repo,model:"claude-opus-5-5",usage:{input:0,write:0,write1h:0,read:0,output:50000},judge:{sec:2,model:"claude-opus-5-5",usage:{input:0,write:0,write1h:0,read:0,output:350000}}}' >> "$ST/retried.jsonl" \
    || fail "c1's review line with judge charge"
  usdcard 5 c2
  usdsession 5 c2 build
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "step: 1" ] && [ ! -e "$STUB/sessions" ] \
    && jq -es 'any(.[]; .card == "c2" and .step == "blocked" and (.reason | contains("stopped at the dollar limit of issue #5: its cards spent $11 of $10")))' "$ST/cards.jsonl" > /dev/null \
    || fail "usdstop() did not count c1's judge charge toward issue #5's \$10 limit (sessions $(wc -l < "$STUB/sessions" 2>/dev/null || echo 0)): $(cat "$T/$CASE/run.out") $(tail -n 3 "$ST/cards.jsonl")"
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
