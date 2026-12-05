#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases (#2614): each engine writer of cardKind and cacheFirst writes a card-record line the record check
# (pylib/schema.py) accepts, on each step it writes it on. The other writers the issue names are checked where they run:
# pick.sh's test and release kinds in cardlanes.test.sh t_lanespick, card.sh's proofLines in reviewprompt.test.sh
# t_prooflines, and pretest()'s before (cardland.sh) in reuse.test.sh t_pretestpass.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches (#2614): a picked line whose cardKind the record check refuses is set aside, so the card's pick, its
# kind and its lane leave the card records, the Board and history. Each of the three writers of cardKind writes its
# picked line here through the loop's own pick(), on an open lane: pick.sh (a plain issue, a flaky-test issue and a
# release fix), testaction.sh (a Tests page card) and mainred.sh (main's red fix card).
t_recfieldkinds() {
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01 | jq -c '.title = "Flaky test: a.test.sh fails at random"') \
    <(issue 7 2026-03-01 | jq -c '.body = "Fix it.\n\nRelease fix: 1.2.0"'))"
  : > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{file: "f.test.sh", title: "Split the test file f.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", card: null}]}' > "$ST/testactions/cards.json" \
    && jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "x.test.sh: t_x", file: "x.test.sh"}]}]}' > "$ST/mainred.json" \
    && jq -c '.cap = 2 | .lanes = [["heal"], []]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" \
    || fail "the Tests page card, the main-red record or the lanes could not be written"
  # Card 1 held: each pick starts the next card on Card 2, the open lane, so its picked line names its kind and lane.
  fx_in 'for i in 1 2 3 4 5; do LANESHELD="[1]" pick "" "" "$(cat "$STUB/issues.json")" || exit 1; done'
  [ "$RC" = 0 ] || fail "a pick on the open lane failed: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "picked") | "\(.cardKind)/\(.lane)"' | sort | paste -sd ' ' -)" = 'issue/2 red/2 release/2 test/2 test/2' ] \
    || fail "the five picks did not write the kinds issue, red, release and test twice on lane 2: $(st 'select(.step == "picked") | [.issue, .cardKind, .lane] | tojson' | paste -sd ' ' -)"
  recok "$ST/cards.jsonl" "the picked lines of pick.sh, testaction.sh and mainred.sh with cardKind"
}

# Bug it catches (#2614): a step line whose cacheFirst the record check refuses is set aside, so the step's cost and
# time leave the card records. cacheFirst comes from three writers: SESSIONREAD (sessionread.jq) read on a session's
# output, transcribed() (session.sh) from Claude Code's transcript when the output holds no usage, and keepfirst()
# (tryfold.jq) carrying an earlier try's onto the step's line, through APIFOLD (a build, fix or rebase session's try the
# API refused) and BOTHTRIES (a review's first attempt). Each line goes on each step its writer feeds: build, fix,
# rebase and review lines, and a stopped line of each.
t_recfieldcache() {
  setup '[]'; : > "$ST/cards.jsonl"
  local a='{"type":"assistant","message":{"id":"a1","model":"m","usage":{"input_tokens":1,"output_tokens":2,"cache_read_input_tokens":20000,"cache_creation_input_tokens":5000}}}'
  printf '%s\n' "$a" '{"type":"result","is_error":false,"num_turns":1,"usage":{"input_tokens":1,"cache_creation_input_tokens":5000,"cache_read_input_tokens":20000,"output_tokens":2}}' > "$T/$CASE/out"
  # The output of a session whose result holds no usage: transcribed() reads the transcript of the session it names.
  printf '%s\n' '{"type":"system","subtype":"init","session_id":"0b7c2a4e-1f3d-4c5b-9a8e-6d2f1e3c4b5a"}' '{"type":"result","is_error":false,"num_turns":1}' > "$T/$CASE/bare"
  printf '%s\n' "$a" > "$T/$CASE/transcript"
  fx_in 'mkdir -p "$T/$CASE/wt" && d=$(claudeprojdir "$T/$CASE/wt" "$T/$CASE/acct") && mkdir -p "$d" && cp "$T/$CASE/transcript" "$d/0b7c2a4e-1f3d-4c5b-9a8e-6d2f1e3c4b5a.jsonl" || exit 1
    s=$(jq -cRn --arg m m --arg e low --argjson s 1 "$SESSIONREAD" "$T/$CASE/out" | tail -n 1 | jq -c "del(.ok, .subtype) | del(.effort)")
    b=$(jq -cRn --arg m m --arg e low --argjson s 1 "$SESSIONREAD" "$T/$CASE/bare" | tail -n 1 | jq -c "del(.ok, .subtype) | del(.effort)")
    t=$(transcribed "$b" "$T/$CASE/bare" "$T/$CASE/wt" "$T/$CASE/acct"); printf "%s\n" "$t" > "$T/$CASE/t"
    k=$(jq -c --argjson p "$s" "$APIFOLD" <<<"$b")
    r=$(jq -c --argjson f "{\"spent\":$s}" "$BOTHTRIES" <<<"$b")
    for x in "$s" "$t" "$k" "$r"; do jq -c .cacheFirst <<<"$x"; done
    for st in build fix rebase review; do for x in "$s" "$t" "$k"; do record c7 7 "$st" ok "$x"; record c7 7 "$st" stopped "$x"; done; done
    record c7 7 review ok "$r"; record c7 7 review stopped "$r"'
  [ "$RC" = 0 ] || fail "the session fields could not be read or recorded: $(cat "$T/$CASE/run.out")"
  [ "$(paste -sd ' ' "$T/$CASE/run.out")" = "$(printf '{"read":20000,"write":5000} %.0s' 1 2 3 4 | sed 's/ $//')" ] \
    || fail "SESSIONREAD, transcribed(), APIFOLD or BOTHTRIES did not give the first answer's cacheFirst: $(cat "$T/$CASE/run.out")"
  # Bug: transcribed() kept only the models, the split and cacheHit of the transcript's stats, so a step whose usage it
  # read lost the transcript's requests and readBands.
  [ "$(jq -c '.stats | [.requests, .readBands.lt50k]' "$T/$CASE/t")" = '[1,{"n":1,"read":20000}]' ] \
    || fail "transcribed() did not keep the transcript's requests and readBands: $(cat "$T/$CASE/t")"
  [ "$(st 'select(.cacheFirst != null) | .step' | sort | uniq -c | awk '{print $1 $2}' | paste -sd ' ' -)" = '6build 6fix 6rebase 8review' ] \
    || fail "the build, fix, rebase and review lines with cacheFirst were not all written: $(st '[.step, .result, .cacheFirst] | tojson' | paste -sd ' ' -)"
  recok "$ST/cards.jsonl" "the build, fix, rebase and review lines with the cacheFirst of SESSIONREAD, transcribed(), APIFOLD and BOTHTRIES"
}
