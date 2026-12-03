#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a `Depends on:` line an issue gets after its card's pick (depsback(), lib/pick.sh). The picked line keeps
# what the issue's lines named at the pick (dependsOn); before the build, cardopen() asks GitHub for the issue again, and
# a dependency the pick did not read gives the card back.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a card picked a moment before its issue got `Depends on: #6, #7` (the same-file check's depends(),
# between its running-card read and its write) was built, as the card read the issue once, before its deps line, and
# not again before the build session. The gh stub's #5 gains that line and a near-form `Depends on #8` (which holds an
# issue at the pick too) while cardopen() makes the brief (its header() call, after the deps line): the card is given
# back before its build line (its lines in the retried file, no build or blocked line), its worktree goes, and its log
# names each new dependency.
t_depsafterback() {
  setup "[$(issue 5 2026-11-01T00:00:00Z P2), $(issue 6 2026-11-02T00:00:00Z P2), $(issue 7 2026-11-03T00:00:00Z P2)]"
  local c
  fx_in 'i=$(cat "$STUB/issues.json"); read -r c _ < <(locked pick "" "" "$i") && echo "$c" > "$STUB/card" || exit 1
    eval "realheader() $(declare -f header | tail -n +2)"
    header() { jq -c "map(if .number == 5 then .body += \"\nDepends on: #6, #7\nDepends on #8\" else . end)" <<<"$i" > "$STUB/issues.json" && realheader "$@"; }
    card "$c" 5'
  c=$(cat "$STUB/card" 2>/dev/null)
  [ "$RC" = 0 ] && [[ $c == *-5 ]] || fail "card of #5 that got Depends on: #6, #7 after its pick did not end cleanly (exit $RC, card '$c'): $(cat "$T/$CASE/run.out")"
  [ "$(jq -cs --arg c "$c" 'map(select(.card == $c and .step == "picked") | .dependsOn)' "$ST/retried.jsonl")" = '[[]]' ] \
    || fail "card $c: its picked line does not keep the empty dependsOn of the body the pick read: $(cat "$ST/retried.jsonl" 2>&1)"
  [ -z "$(st "select(.card == \"$c\") | .step")" ] && [ "$(jq -rs --arg c "$c" 'map(select(.card == $c) | .step) | join(" ")' "$ST/retried.jsonl")" = 'picked worktree deps brief' ] \
    || fail "card $c of #5 that got Depends on: #6, #7 while its brief was made was not given back before its build line: cards $(st "select(.card == \"$c\") | .step" | tr '\n' ' '); retried $(cat "$ST/retried.jsonl" 2>&1); run $(cat "$T/$CASE/run.out")"
  ! grep -qs '"step":"blocked"' "$ST"/*.jsonl || fail "card $c of #5 that got Depends on: #6, #7 after its pick was blocked: $(grep -h '"step":"blocked"' "$ST"/*.jsonl)"
  [ ! -d "$T/$CASE/cards/$c" ] || fail "card $c given back for Depends on: #6, #7 kept its worktree"
  grep -qF "conveyor: card $c: #5 got a Depends on line for #6, #7, Depends on #8 after the pick; the card is given back" "$T/$CASE/run.out" \
    || fail "card $c given back for Depends on: #6, #7 and Depends on #8: its log does not name them: $(cat "$T/$CASE/run.out")"
}

# Bugs it catches: a dependency the pick read and judged (#6 and #8 closed, so #5 does not wait) gave the card back at
# its build, and every next pick took it again, for ever; and a depsback() that let a card go on whenever its pick had
# read any dependency missed a new one beside them. With the same body on GitHub, depsback() lets the card go on; once
# the body gains `Depends on: #7` too, it gives the card back, and its log names #7 alone.
t_depsafterseen() {
  setup "[$(issue 5 2026-11-01T00:00:00Z P2 | jq -c '.body += "\nDepends on: #6, #8"')]"
  fx_in 'i=$(cat "$STUB/issues.json"); read -r c _ < <(locked pick "" "" "$i") && echo "$c" > "$STUB/card" && depsback "$c" 5 "$CARDS/$c" || exit 9
    cp "$ST/cards.jsonl" "$STUB/seen" || exit 9
    jq -c "map(if .number == 5 then .body += \"\nDepends on: #7\" else . end)" <<<"$i" > "$STUB/issues.json" && depsback "$c" 5 "$CARDS/$c"'
  local c; c=$(cat "$STUB/card" 2>/dev/null)
  [ "$RC" != 9 ] && [ -s "$STUB/seen" ] && [[ $c == *-5 ]] || fail "depsback() of card '$c' of #5, whose Depends on: #6, #8 the pick read, did not let it go on (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -cs --arg c "$c" 'map(select(.card == $c and .step == "picked") | .dependsOn)' "$STUB/seen")" = '[[6,8]]' ] \
    || fail "card $c of #5 with Depends on: #6, #8 at its pick was not left on the belt with picked dependsOn [6,8]: $(cat "$STUB/seen")"
  [ "$RC" = 1 ] && [ "$(jq -rs --arg c "$c" 'map(select(.card == $c) | .step) | join(" ")' "$ST/retried.jsonl")" = 'picked' ] \
    || fail "card $c of #5 that got Depends on: #7 beside the #6, #8 its pick read was not given back (exit $RC): retried $(cat "$ST/retried.jsonl" 2>&1); run $(cat "$T/$CASE/run.out")"
  grep -qF "conveyor: card $c: #5 got a Depends on line for #7 after the pick;" "$T/$CASE/run.out" \
    || fail "card $c given back for Depends on: #7 beside #6, #8: its log does not name #7 alone: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a picked line whose dependsOn is not a list (a hand edit of the records: the record check refuses
# one at the append, so the card's lines are read through a stub of stdb here) read as no dependency, so a dependency
# added after the pick went unchecked. depsback() blocks the card and its reason names the field.
t_depsafterodd() {
  setup "[$(issue 5 2026-11-01T00:00:00Z P2)]"
  fx_in 'eval "realstdb() $(declare -f stdb | tail -n +2)"
    stdb() { if [ "$* " = "ask card c1-5 " ]; then echo "{\"card\":\"c1-5\",\"issue\":5,\"step\":\"picked\",\"dependsOn\":\"#6\"}"; else realstdb "$@"; fi; }
    depsback c1-5 5 "$CARDS/c1-5"'
  [ "$RC" = 1 ] || fail "depsback() of card c1-5 whose picked line has dependsOn \"#6\" (exit $RC, not 1): $(cat "$T/$CASE/run.out")"
  st 'select(.card == "c1-5" and .step == "blocked") | .reason' | grep -qF 'the picked line of card c1-5 has dependsOn "#6", not a list' \
    || fail "card c1-5 whose picked line has dependsOn \"#6\" was not blocked with a reason naming it: $(st 'select(.card == "c1-5") | .step + " " + .reason'); run $(cat "$T/$CASE/run.out")"
}
