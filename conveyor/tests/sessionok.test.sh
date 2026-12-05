#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases (#2893): a Claude session is a clean end (SESSIONREAD's ok, jq/sessionread.jq) only when its last result
# says so in every way it can: is_error false, a subtype of success or none, no answer of a model after it, and no
# answer cut off at max_tokens. The subtype it read is named in the session's failure reason, and no step record a
# Claude step writes keeps it, as the record check (pylib/schema.py) refuses a field it does not know.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The events, one JSON value a line on stdin, read as a session's are (SESSIONREAD): its line's ok and subtype.
srok() { jq -cRn --arg m m --arg e "" --argjson s 0 -f "$SRC/jq/sessionread.jq" | tail -n 1 | jq -c '[.ok, .subtype]'; }
SRU='{input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}'

# Bug it catches: a session Claude ended at --max-budget-usd says is_error false with subtype error_max_budget_usd,
# and was read as a clean end, so its half-made change went on to review as done.
t_sessionokbudget() {
  local o
  o=$(jq -cn "{type: \"result\", is_error: false, subtype: \"error_max_budget_usd\", num_turns: 3, usage: $SRU}" | srok)
  [ "$o" = '[false,"error_max_budget_usd"]' ] || fail "a result with is_error false and subtype error_max_budget_usd was not read as ok false with its subtype: $o"
}
# Bug it catches: an answer of a model after the last result (a turn cut off after it) was left out of ok, with or
# without its usage. A <synthetic> answer (Claude Code's own note, no model's) after the result is no cut-off turn.
t_sessionoktrail() {
  local r a o got='' want
  r="{type: \"result\", is_error: false, subtype: \"success\", num_turns: 1, usage: $SRU}"
  for a in "{type: \"assistant\", message: {id: \"m2\", model: \"m\", usage: $SRU}}" \
    '{type: "assistant", message: {id: "m2", model: "m"}}' '{type: "assistant", message: {id: "m2", model: "<synthetic>"}}'; do
    o=$(jq -cn "$r, $a" | srok); got+="$o "
  done
  want='[false,"success"] [false,"success"] [true,"success"] '
  [ "$got" = "$want" ] || fail "a result then an answer (with usage, with none, <synthetic>) was not read as ok $want: $got"
}
# Bug it catches: a session whose last answer stopped at max_tokens (its reply cut off) was read as a clean end,
# whether the result or the last answer of a model says so; an answer of <synthetic> after it does not hide it.
t_sessionokmaxtokens() {
  local o got=''
  o=$(jq -cn "{type: \"result\", is_error: false, subtype: \"success\", stop_reason: \"max_tokens\", usage: $SRU}" | srok); got+="$o "
  o=$(jq -cn "{type: \"assistant\", message: {id: \"m1\", model: \"m\", stop_reason: \"max_tokens\", usage: $SRU}},
    {type: \"assistant\", message: {id: \"m3\", model: \"<synthetic>\", stop_reason: \"end_turn\"}},
    {type: \"result\", is_error: false, subtype: \"success\", stop_reason: \"end_turn\", usage: $SRU}" | srok); got+="$o"
  [ "$got" = '[false,"success"] [false,"success"]' ] || fail "a result, then a last answer, that stopped at max_tokens was not read as ok false: $got"
}
# Bug it catches: the allowlist refuses a clean end, as a stub that gives no subtype (the shared claude stub's own) or
# an older Claude Code gives one; one with subtype success and an answer that ended its turn is clean too.
t_sessionokclean() {
  local o got=''
  o=$(jq -cn "{type: \"result\", is_error: false, num_turns: 1, usage: $SRU}" | srok); got+="$o "
  o=$(jq -cn "{type: \"assistant\", message: {id: \"m1\", model: \"m\", stop_reason: \"end_turn\", usage: $SRU}},
    {type: \"result\", is_error: false, subtype: \"success\", stop_reason: \"end_turn\", usage: $SRU}" | srok); got+="$o"
  [ "$got" = '[true,null] [true,"success"]' ] || fail "a clean result (no subtype; subtype success) was not read as ok true: $got"
}

# Bug it catches: a build Claude ended at its budget went on as done; its failure reason said no subtype, so the
# owner could not tell a budget stop from an error; and its spent line (block() records it) kept the subtype, which
# the record check refuses.
t_sessionokbuildcut() {
  setup "[$(issue 7 2026-01-01)]"
  jq -cn "{type: \"result\", is_error: false, subtype: \"error_max_budget_usd\", num_turns: 3, usage: $SRU}" > "$STUB/claude-usage"
  fx_in 'w=$CONVEYOR_CARDS/c7 && mkdir -p "$CONVEYOR_CARDS" && git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    if session1 "$w" brief build; then echo "SESSION: ok"; else echo "SESSION: failed"; fi
    record c7 7 build failed "$(jq -c "del(.step)" "$w.spent")"'
  grep -qx 'SESSION: failed' "$T/$CASE/run.out" || fail "session1 on a result of subtype error_max_budget_usd (is_error false) did not fail: $(cat "$T/$CASE/run.out")"
  grep -q 'error_max_budget_usd' "$T/$CASE/run.out" || fail "the failure reason of a budget-cut build does not name its subtype error_max_budget_usd: $(cat "$T/$CASE/run.out")"
  ! jq -e 'has("subtype") or has("ok")' "$T/$CASE/cards/c7.spent" > /dev/null || fail "the spent line kept ok or subtype: $(cat "$T/$CASE/cards/c7.spent")"
  recok "$ST/cards.jsonl" "session1() on a budget-cut build"
}
# Bug it catches: a clean build's line (result subtype success, as Claude Code gives) kept the subtype, so the record
# check refused the build's step line and it left the card's records.
t_sessionokbuildclean() {
  setup "[$(issue 7 2026-01-01)]"
  jq -cn "{type: \"result\", is_error: false, subtype: \"success\", num_turns: 1, usage: $SRU}" > "$STUB/claude-usage"
  fx_in 'w=$CONVEYOR_CARDS/c7 && mkdir -p "$CONVEYOR_CARDS" && git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    f=$(session1 "$w" brief build) || exit 4; record c7 7 build ok "$f"'
  [ "$RC" = 0 ] || fail "session1 on a clean result of subtype success exited $RC: $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "session1() on a clean build"
}
# Bug it catches: a Claude review's line kept the subtype of its clean result, so the record check refused it.
t_sessionokreview() {
  setup "[$(issue 7 2026-01-01)]"
  jq -cn "{type: \"result\", is_error: false, subtype: \"success\", result: \"Looks right.\nGO\", num_turns: 1, usage: $SRU}" > "$STUB/claude-usage"
  fx_in 'w=$CONVEYOR_CARDS/c7 && mkdir -p "$CONVEYOR_CARDS" && git -C "$R" worktree add -q --detach "$w" || exit 3
    f=$(claudereview "$w" brief instructions m low) || exit 4; record c7 7 review ok "$f"'
  [ "$RC" = 0 ] || fail "claudereview on a clean result of subtype success exited $RC: $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "claudereview() on a clean review"
}
