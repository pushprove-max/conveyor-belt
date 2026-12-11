#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: what the line of a step that `control stop` ends says of its session (stopped(), lib/session.sh): the
# CLI and model of the session whose output it reads, and a usage that is not known when a step did not finish.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry h3f531c5e3f46. Bug it catches: an OpenCode review stopped after one priced step_finish and the next
# step_start had its first step's cost on its line as the whole review's, and no unread: the second step's usage was
# lost with no word of it. OCREVIEWREAD, which opencodereview() and the judge read too, now leaves the usage out.
t_stoppedocopenstep() {
  setup '[]'; fx_wt : b.txt one
  echo '{"model":"opencode:p/m","seatCli":"opencode"}' > "$FXWT.live"
  { echo '{"type":"step_start","part":{"type":"step-start"}}'
    echo '{"type":"step_finish","part":{"cost":0.01,"tokens":{"input":10,"output":2,"reasoning":0,"cache":{"read":0,"write":0}}}}'
    echo '{"type":"step_start","part":{"type":"step-start"}}'; } > "$FXWT.events"
  fx_in 'record c7 7 start ok "{\"of\":\"review\"}" && stopped c7 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "review" and .result == "stopped") | [(.unread | type), (.usage.cost // null)] | @json')" = '["string",null]' ] \
    || fail "a stopped OpenCode review with a step that did not finish recorded a known usage (exit $RC): $(st 'select(.step == "review")') $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h4de3a8cb1b32. Bug it catches: a card stopped while the judge (on OpenCode) read a Claude review got
# the judge's live record's model and seatCli on its stopped review line, and its Claude events were read as OpenCode's.
# While judgecall() runs, <worktree>.live.judge marks the live record as the judge's; the line takes the review's own
# fields (<worktree>.reviewed), which card() writes before the judge. The stop comes through the real judgecall(): its
# call, judgecall1(), is a stand-in that runs stopped() as `control stop` would while the judge runs, so a judgecall()
# that writes no .live.judge fails this case; and the mark is gone once the judge ends.
t_stoppedjudgecli() {
  setup '[]'; fx_wt : b.txt one
  echo '{"model":"opencode:j/m","seatCli":"opencode"}' > "$FXWT.live"
  echo '{"model":"claude-sonnet-5-5","cli":"claude","tokens":{"claude":5}}' > "$FXWT.reviewed"
  echo '{"type":"system","subtype":"init","session_id":"s","model":"claude-sonnet-5-5"}' > "$FXWT.events"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'record c7 7 start ok "{\"of\":\"review\"}" || exit 8; judgecall1() { stopped c7 7; }; judgecall "$FXWT" i b'
  [ "$RC" = 0 ] && [ ! -e "$FXWT.live.judge" ] && [ "$(st 'select(.step == "review" and .result == "stopped") | [.cli, .model] | @json')" = '["claude","claude-sonnet-5-5"]' ] \
    || fail "a review stopped while its judge ran did not keep the reviewer's CLI and model, or the judge's mark stayed (exit $RC): $(st 'select(.step == "review")') $(ls "$FXWT".live*) $(cat "$T/$CASE/run.out")"
}

# Review finding F2. Bug it catches: a Claude review stopped after its judge returned, while judged() wrote the
# decisions and before the review line: the judge's watch had removed .live and judgecall() its .live.judge mark, so
# the stopped line had no model and no cli. The real judgecall() runs; its call, judgecall1(), removes .live as the
# judge's watch does, and the stop comes once judgecall() has returned.
t_stoppedafterjudge() {
  setup '[]'; fx_wt : b.txt one
  echo '{"model":"opencode:j/m","seatCli":"opencode"}' > "$FXWT.live"
  echo '{"model":"claude-sonnet-5-5","cli":"claude","tokens":{"claude":5}}' > "$FXWT.reviewed"
  echo '{"type":"system","subtype":"init","session_id":"s","model":"claude-sonnet-5-5"}' > "$FXWT.events"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'record c7 7 start ok "{\"of\":\"review\"}" || exit 8; judgecall1() { rm -f "$FXWT.live"; }; judgecall "$FXWT" i b; stopped c7 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "review" and .result == "stopped") | [.cli, .model] | @json')" = '["claude","claude-sonnet-5-5"]' ] \
    || fail "a review stopped after its judge returned did not keep the reviewer's CLI and model (exit $RC): $(st 'select(.step == "review")') $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h4de3a8cb1b32. Bug it catches: while an OpenCode build waited to try again after the API refused it,
# apitries() wrote a live record with its model but no seatCli, so a stop in the wait wrote a build line with no cli.
# The refused try is a stand-in session1() (no output, <worktree>.out.noout); sleep, the wait itself, is where
# `control stop` comes: it runs stopped() on the live record the wait wrote and ends the shell, so nothing waits.
t_stoppedwaitcli() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'session1() { echo "{\"step\":\"build\",\"model\":\"opencode:p/m\",\"cli\":\"opencode\"}" > "$FXWT.spent"
      echo "{\"type\":\"error\",\"error\":{\"type\":\"provider.rate-limit\",\"message\":\"Too Many Requests\",\"status\":429}}" > "$FXWT.out"; : > "$FXWT.err"; return 1; }
    sleep() { stopped c7 7; exit 0; }
    record c7 7 start ok "{\"of\":\"build\"}" || exit 8
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT"'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "build" and .result == "stopped") | [.cli, .model] | @json')" = '["opencode","opencode:p/m"]' ] \
    || fail "a build stopped in its wait after a refused OpenCode try has no cli on its stopped line (exit $RC): $(st 'select(.step == "build")') $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h2064bd77f59c. Bug it catches: a keep-warm ping that ended before Review 1, its line still in
# <worktree>.warm (warmon() leaves it there), was on no line once `control stop` ended the review: the stop wrote the
# review's line and clean() removed <worktree>.warm, so the ping's tokens and price were lost. stopped() must write the
# review's stopped line first (the review's start is then still the last line it reads), then the ping's warm line.
t_stoppedwarmping() {
  setup '[]'; fx_wt : b.txt one
  echo '{"model":"claude-sonnet-5-5","seatCli":"claude"}' > "$FXWT.live"
  echo '{"type":"system","subtype":"init","session_id":"s","model":"claude-sonnet-5-5"}' > "$FXWT.events"
  echo '{"ok":true,"pingedAt":"2026-12-01T00:00:00Z","cli":"claude","model":"claude-sonnet-5-5","tokens":{"claude":5},"usage":{"input_tokens":5}}' > "$FXWT.warm"
  fx_in 'record c7 7 start ok "{\"of\":\"review\"}" && stopped c7 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "review" or .step == "warm") | "\(.step) \(.result) \(.tokens.claude // 0)"' | paste -sd ,)" = 'review stopped 0,warm ok 5' ] \
    || fail "a review stopped with a finished ping in its .warm did not write the review's line and then the ping's (exit $RC): $(st 'select(.step == "review" or .step == "warm")') $(cat "$T/$CASE/run.out")"
}
