#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#2942): the judge call of a grown change (growcheck(), lib/slices.sh) puts its usage on the card's
# grown line, kept or split, and spent() (lib/records.sh) prices it, so the card's dollar limit (cardusd) counts it.
# The fast resolver's call on the fit line is fitrecord.test.sh's (t_fitrecusage) and merge.test.sh's (t_fastfituse).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# splitcall()'s use of a call that ran, as askuse() (lib/control.sh) prints it: claude-opus-5-5, 50000 output tokens
# ($1 at list price), 4 seconds.
JUUSE='{"model":"claude-opus-5-5","effort":"high","sec":4,"tokens":{"claude":50000,"codex":0},"usage":{"input":0,"write":0,"write1h":0,"read":0,"output":50000}}'

# A grown change in Shadow (FIVE: 5 files over split.growFiles 3): growcheck() runs as card() calls it, its judge call a
# stand-in that sets ans, model and use as splitcall() does, and exits <exit>; then spent() of the card.
jugrown() { # <exit>
  grown shadow; fx_wt "$FIVE" src/s1.sh 'main s1'
  fx_in 'splitcall() { model=claude-opus-5-5 use='"'$JUUSE'"'; [ '"$1"' = 0 ] && ans=$(cat "$STUB/answer") || { ans="the judge call failed (exit 1)"; return 1; }; }
    growcheck c7 7 "$FXWT" "$(big 7)" brief; echo "growcheck: $?"; spent c7 7'
}

# Bug it catches: growcheck() wrote the grown line with the judge's model alone, so its paid call was on no record and
# spent() left it out. The judge splits (GROWN): the grown split line holds the call's effort, sec, tokens and usage,
# passes the record check, and spent() of the card is that call's $1.
t_judgeusegrown() {
  jugrown 0
  [ "$(st 'select(.step == "grown") | [.result, .model, .effort, .sec, .tokens.claude, .usage.output] | @json')" = '["split","claude-opus-5-5","high",4,50000,50000]' ] \
    || fail "the grown split line does not hold its judge call's usage: $(st 'select(.step == "grown")') $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "a grown line with its judge call's usage"
  grep -qx '{"card":1,"issue":1}' "$T/$CASE/run.out" || fail "spent() of c7 is not its grown judge call's \$1: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a judge call that ran and failed is paid for too, and its grown kept line (verdict failed) held no
# usage. It holds the call's usage, and spent() of the card is that call's $1.
t_judgeusegrownfailed() {
  jugrown 1
  [ "$(st 'select(.step == "grown") | [.result, .grown.verdict, .sec, .usage.output] | @json')" = '["kept","failed",4,50000]' ] \
    || fail "the grown kept line of a judge call that failed does not hold its usage: $(st 'select(.step == "grown")') $(cat "$T/$CASE/run.out")"
  grep -qx '{"card":1,"issue":1}' "$T/$CASE/run.out" || fail "spent() of c7 is not its failed grown judge call's \$1: $(cat "$T/$CASE/run.out")"
}
