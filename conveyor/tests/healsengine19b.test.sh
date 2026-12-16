#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the review's findings on one self-heals batch of area:engine, each by a direct call of the function
# that had the fault: the pin of an issue whose card still files its follow-ups (adopt()), the turn's read of the open
# issues when the minute's sample is due (nowclosed()) and a failed pick's return to now (pickedput()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: between #20's landed line with filing and its filed line, no entry of TACARDS names its review
# follow-up yet, so an adopt then (a turn, or a Board refresh) saved the control record without the pin of #20, and the
# follow-up, once filed, started behind an older unpinned card. The pin stays while the card files, and goes after the
# filed line when no entry follows #20 up.
t_h19bpinfiling() {
  setup "$(jq -cs . <(issue 21 2026-01-01 P2))"
  landed 20 | jq -c '.filing = true' >> "$ST/cards.jsonl"
  jq -c '.order = [20]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'i=$(cat "$STUB/issues.json"); lockedfor "the test adopt" adopt "$i" || exit 9; jq -c "{filing: .order}" "$CONTROL"
    append "{\"card\":\"c0-20\",\"issue\":20,\"step\":\"filed\",\"followups\":[]}" || exit 9
    lockedfor "the test adopt" adopt "$i" || exit 9; jq -c "{filed: .order}" "$CONTROL"'
  [ "$(cat "$T/$CASE/run.out")" = $'{"filing":[20]}\n{"filed":[]}' ] \
    || fail "adopt with #20 landed and closed did not keep its pin while its card filed its follow-ups, or kept it after the filed line (want [20] then []): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: on a turn that picks nothing with the minute's sample due (share), nowclosed() read the open issues
# with no far states and kept them nowhere, so the sample read the list again and asked for other/repo#3. Here #7
# leaves now, and the list in ISSUES, which the sample reads while it is fresh, has #6 with the far state of its
# dependency, asked once.
t_h19bnowshare() {
  setup "$(jq -cs '.[0].body = "Depends on: other/repo#3" | .' <(issue 6 2026-01-01 P2))"
  jq -c '.now = [7]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'nowclosed "$(ctl)" share || exit 9; jq -c "[.[] | {number, far}]" "$ISSUES"'
  [ "$RC" = 0 ] && [ "$(jq -c .now "$ST/control.json")" = '[]' ] || fail "nowclosed did not drop the closed #7 from now (exit $RC): $(cat "$ST/control.json" "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/run.out")" = '[{"number":6,"far":{"other/repo#3":{"open":false}}}]' ] \
    || fail "nowclosed with the sample due did not keep its read, with far states, in ISSUES for the sample: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/far-viewed")" = 1 ] || fail "other/repo#3 was not asked for once: $(cat "$STUB/far-viewed" 2>&1)"
}

# Bug it catches: pickedput() took #5 out of now and nowAt, and when its picked line could not be appended put #5 back
# in now with no nowAt, so adopted() took the request as older than every read and a list read before it dropped it.
# Here the records cannot be written: #5 is back in now with its nowAt 1, and #6 keeps its own.
t_h19bpickrestore() {
  setup '[]'
  jq -c '.now = [5, 6] | .nowAsked = 2 | .nowAt = {"5": 1, "6": 2}' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" \
    || fail "the control record could not be written"
  touch "$ST/cards.jsonl" && chmod a-w "$ST/cards.jsonl" || fail "the card records could not be made read-only"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'pickedput "{\"card\":\"c5-5\",\"issue\":5,\"step\":\"picked\"}" 5 c5-5; echo "rc=$?"'
  chmod u+w "$ST/cards.jsonl"
  grep -qx 'rc=1' "$T/$CASE/run.out" && [ "$(jq -c '[(.now | sort), .nowAt]' "$ST/control.json")" = '[[5,6],{"6":2,"5":1}]' ] \
    || fail "pickedput of #5 with the records not writable did not put #5 back in now with its nowAt 1 (want [[5,6],{\"6\":2,\"5\":1}]): $(cat "$ST/control.json" "$T/$CASE/run.out")"
}

# Bug it catches: filingissues() combined lines across all cards of an issue instead of using landstate() on the newest
# card, so a late blocked line of an older card cleared a newer filing card's pin, and a newer picked card kept an older
# card's filing pin.
t_h19bpinfilingcards() {
  setup "$(jq -cs . <(issue 21 2026-01-01 P2))"
  printf '%s\n' \
    '{"card":"c1-20","issue":20,"step":"picked","time":"2026-11-01T00:00:00Z","result":"ok"}' \
    '{"card":"c2-20","issue":20,"step":"picked","time":"2026-11-01T00:01:00Z","result":"ok"}' \
    '{"card":"c2-20","issue":20,"step":"landed","time":"2026-11-01T00:02:00Z","result":"ok","filing":true}' \
    '{"card":"c1-20","issue":20,"step":"blocked","time":"2026-11-01T00:03:00Z","result":"blocked"}' \
    '{"card":"c1-22","issue":22,"step":"landed","time":"2026-11-01T00:00:00Z","result":"ok","filing":true}' \
    '{"card":"c2-22","issue":22,"step":"picked","time":"2026-11-01T00:01:00Z","result":"ok"}' >> "$ST/cards.jsonl"
  jq -c '.order = [20, 22]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'i=$(cat "$STUB/issues.json"); lockedfor "the test adopt" adopt "$i" || exit 9; jq -c .order "$CONTROL"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[20]' ] \
    || fail "adopt did not keep #20's pin (newest card c2-20 filing) and drop #22's (newest card c2-22 picked) (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: sourcing lib/fileeach.sh without lib/slots.sh (as commands/tests-reset.sh does) left closefds
# undefined, so fe_clock() and fileeach()'s waiter closed no inherited descriptors.
t_fileeachclosefds() {
  local d=$T/$CASE rc
  mkdir -p "$d" && mkfifo "$d/p" && printf 'exit 0\n' > "$d/one.sh" || fail "setup"
  # shellcheck disable=SC2016 # expanded in the inner bash
  bash -c '
    . "$1/lib/fileeach.sh" || exit 9
    ( exec 9>"$2/p"; fe_clock $$ 30 "$2/w" 30 "$2/g" ) </dev/null >/dev/null 2>&1 & c=$!
    timeout "$3" cat "$2/p" >/dev/null; rc=$?
    kill "$c" 2>/dev/null; wait "$c" 2>/dev/null
    [ "$rc" = 0 ] || exit "$rc"
    fileeach one bash "BEGIN { print 30; exit }" "BEGIN { print n }" "$2/log" "$2/one.sh" >/dev/null
  ' _ "$SRC" "$d" "$(loadlimit 5)"
  rc=$?
  [ "$rc" = 0 ] && grep -qxF -- "-- ok $d/one.sh" "$d/log" \
    || fail "fileeach.sh sourced alone did not close inherited fd 9 in fe_clock or failed fileeach one (rc $rc): $(cat "$d/log" 2>&1)"
}
