#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the cards that `machine-restart --now` stops (restartnowput(), lib/machine.sh) are given back with
# their work kept by the next loop's look (revive(), lib/run.sh), not blocked as for a crash. (A card whose process is
# gone for another cause: revive.test.sh.)
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh"

# A card with no GitHub issue (a split slice, issue 0), in flight in its build with a change in its worktree, its
# process ended. The project's loop.json is the one turnrestart() writes while it hands the card on to new code: its
# pid the runner's own (a loop that lives), and no cards field.
# RN is the list of the cards --now stopped.
RSTNOWC=c20260101T000000-t-0
rstnowsetup() {
  local ended
  setup "[]"
  RN=$XDG_CONFIG_HOME/conveyor/machine/restart-now.json
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  jq -cn --arg c "$RSTNOWC" --argjson p "$ended" --arg s "$(date)" '{card:$c,issue:0,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""}
    | (. + {step:"picked",noIssue:"Split part of #7"}), (. + {step:"worktree",pid:$p,started:$s}), (. + {step:"start",of:"build"})' >> "$ST/cards.jsonl"
  wtchange $RSTNOWC
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" --arg c "$RSTNOWC" '{pid: $p, started: $t, running: 1}' > "$ST/loop.json"
}
# rstnowkept <what ran>: the card's change is kept as its patch.
rstnowkept() {
  [ "$(git apply --numstat "$ST/kept/$RSTNOWC/$RSTNOWC.patch" 2>/dev/null | cut -f3)" = a.txt ] \
    || fail "$1: the card's change was not kept as its patch: $(ls -R "$ST/kept" 2>&1) $(cat "$T/$CASE/run.out")"
}

# D1. Bug it catches: the cards that machine-restart --now stopped were blocked by the next loop as for a crash, and
# stayed blocked until someone ran `retry` on each. Here --now runs with the card in flight (its process alive, the
# service manager a stub), then the new loop's look (revive()) finds its process gone: the card is blocked with its
# change kept and given back at once (its lines moved to the retried file, as `retry <card>` moves them), and its entry
# leaves the list. Another project's entry, left by an earlier --now, stays. loop.json names no cards (rstnowsetup):
# --now that read the cards from it missed this card, and the look left it blocked.
t_restartnowback() {
  rstnowsetup
  mkdir -p "${RN%/*}" && echo '[{"repo":"other","card":"c-x"}]' > "$RN" || fail "the other project's entry"
  local k now
  sleep 60 & k=$! # sleep: no wait; a stand-in for the card's process, alive while --now runs, then killed and reaped before the look
  jq -cn --arg c "$RSTNOWC" --argjson p "$k" --arg s "$(p_started "$k")" '{card:$c,issue:0,time:"2026-01-01T00:00:01Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",step:"worktree",pid:$p,started:$s}' >> "$ST/cards.jsonl"
  fx_in 'systemctl() { echo "systemctl $*" >> "$STUB/kicks"; }; launchctl() { echo "launchctl $*" >> "$STUB/kicks"; }
    machinerestart --now || exit 3
    cp "$RESTARTNOW" "$STUB/listed"'
  now="exit $RC: $(cat "$T/$CASE/run.out")"
  kill "$k"; wait "$k"
  fx_in 'revive ""'
  [[ $now == "exit 0:"* ]] && [ "$RC" = 0 ] && [ -s "$STUB/kicks" ] || fail "machine-restart --now ($now), then the loop's look (exit $RC), failed or restarted nothing: $(cat "$STUB/kicks" "$T/$CASE/run.out" 2>&1)"
  [ "$(jq -cS 'sort_by(.card)' "$STUB/listed")" = "[{\"card\":\"c-x\",\"repo\":\"other\"},{\"card\":\"$RSTNOWC\",\"repo\":\"main\"}]" ] \
    || fail "--now did not add the card in flight to the list beside the other project's entry: $(cat "$STUB/listed" 2>&1)"
  [ "$(jq -r "select(.card == \"$RSTNOWC\" and .step == \"blocked\") | .reason" "$ST/retried.jsonl" 2>/dev/null)" = "its process was gone: the machine or the loop stopped" ] \
    && [ -z "$(st "select(.card == \"$RSTNOWC\")")" ] \
    || fail "the card --now stopped was not blocked and given back: $(st "select(.card == \"$RSTNOWC\") | .step" | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  grep -qF "card $RSTNOWC had an open record and its process was gone: machine-restart --now stopped it; it is blocked, its work kept, and it is given back" "$T/$CASE/run.out" \
    || fail "the look did not say the card was given back: $(cat "$T/$CASE/run.out")"
  rstnowkept "--now, then the look"
  [ "$(jq -c . "$RN" 2>&1)" = '[{"repo":"other","card":"c-x"}]' ] || fail "the list after the look is not the other project's entry alone: $(cat "$RN" 2>&1)"
}

# D2. Bug it catches: a card stopped by a crash (no machine-restart --now) given back as one --now stopped. With no
# list, the look blocks the card with its change kept, as before, and does not give it back.
t_restartnowcrash() {
  rstnowsetup
  fx_in 'revive ""'
  [ "$RC" = 0 ] || fail "the loop's look failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$RSTNOWC\") | .step" | tr '\n' ' ')" = "picked worktree start blocked " ] && [ ! -s "$ST/retried.jsonl" ] \
    || fail "the card a crash stopped was not left blocked: $(st "select(.card == \"$RSTNOWC\") | .step" | tr '\n' ' ') $(cat "$ST/retried.jsonl" "$T/$CASE/run.out" 2>&1)"
  rstnowkept "a crash, then the look"
}

# Bug it catches: a list that does not read (an object, not a list) read as one, so the cards it seems to name were
# given back. The look names the file and blocks the card as for a crash; the file is left as it is.
t_restartnowunread() {
  rstnowsetup
  mkdir -p "${RN%/*}" && jq -cn --arg c "$RSTNOWC" '{repo: "main", card: $c}' > "$RN" || fail "the list"
  fx_in 'revive ""'
  [ "$(st "select(.card == \"$RSTNOWC\") | .step" | tr '\n' ' ')" = "picked worktree start blocked " ] && [ ! -s "$ST/retried.jsonl" ] \
    || fail "the card named by a list that does not read was given back: $(st "select(.card == \"$RSTNOWC\") | .step" | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  grep -qF "$RN does not read as a list of {repo, card}" "$T/$CASE/run.out" || fail "the list that does not read was not named: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c . "$RN")" = "{\"repo\":\"main\",\"card\":\"$RSTNOWC\"}" ] || fail "the list that does not read was changed: $(cat "$RN")"
}
