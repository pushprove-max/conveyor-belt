#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `conveyor.sh retry` (commands/retry.sh) refusals that must change nothing: a dollar raise below what a
# stuck card's failed session spent, and a --fresh retry of a card an old engine gave back already.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh" # gonecard(), wtchange()

# With the loop stopped, retry refused a long-idle card until a second wait from its first check.
t_retryunobserved() {
  local c=c20260101T000000-t-7 p out rc
  setup "[$(issue 7 2026-01-01)]"
  sleep 600 & p=$! # sleep: the card process survives its missing build
  gonecard "$c" 7 "$p" "$(p_started "$p")"
  wtchange "$c"
  touch -d @1000000000 "$T/$CASE/cards/$c"
  out=$(CONVEYOR_AWAKE_CMD='echo 100000' loop retry 7 2>&1); rc=$?
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$rc" = 0 ] && jq -e --arg c "$c" 'select(.card == $c and .step == "blocked" and .kept == ("kept/" + $c))' "$ST/retried.jsonl" >/dev/null \
    || fail "first retry did not block and keep the unchecked card: $out"
}

# Bug it catches: the raise's check before unstick() read the card records alone, so the $6 a failed session of a card
# left in its <worktree>.spent (its process gone before it wrote the blocked line) was not counted: `retry 7 --usd 5`
# passed that check, unstick() blocked the card, and the check under the lock refused the raise and said nothing changed.
t_retryusdspentfile() {
  setup "[$(issue 7 2026-01-01)]"; local c=c20261101T000000-main-7 out rc
  { jq -cn --arg c "$c" '{card: $c, issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}'
    jq -cn --arg c "$c" '{card: $c, issue: 7, step: "worktree", time: "2026-11-01T00:00:10Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main",
      pid: 2147483646, started: "Sun Nov  1 00:00:05 2026"}'; } >> "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards" && jq -cn '{step: "build", tokens: {claude: 300000, codex: 0}, model: "claude-opus-5-5",
    usage: {input: 0, write: 0, write1h: 0, read: 0, output: 300000}}' > "$T/$CASE/cards/$c.spent" || fail "the .spent fixture could not be written"
  out=$(loop retry 7 --usd 5 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"spent \$6"*"nothing changed"* ]] \
    || fail "retry 7 --usd 5 (exit $rc) of a card whose .spent holds \$6 was not refused for what it spent: $out"
  [ -z "$(st 'select(.card == "'"$c"'" and .step == "blocked")')" ] \
    || fail "the refused raise still blocked the stuck card $c, whose \$6 was in its .spent file: $out $(st 'select(.step == "blocked")')"
}

# Bug it catches: a power cut left a partial JSON object in a stuck card's <worktree>.spent, and the raise's check
# dropped the parse error and counted that file as no spend: `retry 7 --usd 5` passed, unstick() blocked the card,
# block() dropped the file as null, and the locked check let the raise through on a spend nobody knew.
t_retryusdspentpartial() {
  setup "[$(issue 7 2026-01-01)]"; local c=c20261101T000000-main-7 out rc
  { jq -cn --arg c "$c" '{card: $c, issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}'
    jq -cn --arg c "$c" '{card: $c, issue: 7, step: "worktree", time: "2026-11-01T00:00:10Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main",
      pid: 2147483646, started: "Sun Nov  1 00:00:05 2026"}'; } >> "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards" && printf '{"step":"build","tokens":{"claude":300000,"codex":0},"model":"claude-op' > "$T/$CASE/cards/$c.spent" \
    || fail "the .spent fixture could not be written"
  out=$(loop retry 7 --usd 5 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"$c.spent"*"nothing changed"* ]] \
    || fail "retry 7 --usd 5 (exit $rc) of a card whose .spent holds a partial object was not refused naming that file: $out"
  [ -z "$(st 'select(.card == "'"$c"'" and .step == "blocked")')" ] \
    || fail "the refused raise still blocked the stuck card $c, whose .spent file holds a partial object: $out $(st 'select(.step == "blocked")')"
}

# Self-heals entry h649db35601ef. Bug it catches: the loop blocked card c7 (revive(), turnended()) before any retry,
# while a power cut had left a partial JSON object in its <worktree>.spent; block() dropped the file as null, so the
# blocked line held no spend and `retry 7 --usd 5` counted that session as free and kept the raise.
t_retryusdblockedpartial() {
  ckpt after_build
  printf '{"step":"build","tokens":{"claude":300000,"codex":0},"model":"claude-op' > "$FXWT.spent" || fail "the .spent fixture could not be written"
  fx_in 'block c7 7 "$FXWT" "conveyor: the loop stopped and this card was found running"'
  [ "$RC" = 0 ] && [ -n "$(st 'select(.card == "c7" and .step == "blocked") | .spent.unread | strings')" ] \
    || fail "block() of a card whose .spent holds a partial object (exit $RC) kept no unread spend on its blocked line: $(cat "$T/$CASE/run.out") $(st 'select(.step == "blocked")')"
  loop retry 7 --usd 5 > "$T/$CASE/retry.out" 2>&1 && fail "retry 7 --usd 5 kept a raise over a spend nobody knew: $(cat "$T/$CASE/retry.out")"
  grep -qF 'is not known' "$T/$CASE/retry.out" || fail "retry 7 --usd 5 was refused, but not for the spend not known: $(cat "$T/$CASE/retry.out")"
}

# Bug it catches: block() took away the card's partial <worktree>.spent before it wrote the blocked line, so a loop
# that stopped between the two (record() exits 3 here at the blocked line) lost the only record of that spend, and
# `retry 7 --usd 5` kept the raise. The file stays until the line is written.
t_retryusdblockstop() {
  ckpt after_build
  printf '{"step":"build","tokens":{"claude":300000,"codex":0},"model":"claude-op' > "$FXWT.spent" || fail "the .spent fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'eval "$(declare -f record | sed "1s/record/realrecord/")"; record() { [ "$3" != blocked ] || exit 3; realrecord "$@"; }
    block c7 7 "$FXWT" "conveyor: the loop stopped and this card was found running"'
  [ "$RC" = 3 ] && [ -s "$FXWT.spent" ] || fail "block() did not stop at its blocked line with its .spent kept (exit $RC; 3 is that stop): .spent $([ -e "$FXWT.spent" ] && echo kept || echo gone)$(cat "$T/$CASE/run.out")"
  loop retry 7 --usd 5 > "$T/$CASE/retry.out" 2>&1 && fail "retry 7 --usd 5 kept a raise over a spend nobody knew: $(cat "$T/$CASE/retry.out")"
  grep -qF 'is not known' "$T/$CASE/retry.out" || fail "retry 7 --usd 5 was refused, but not for the spend not known: $(cat "$T/$CASE/retry.out")"
}

# Bug it catches: a loop that stopped after block() wrote the blocked line, and before it took the .spent away, left
# the $6 the session spent in both; the raise's check counted it twice ($12), and refused `retry 7 --usd 10`.
t_retryusdspentonce() {
  ckpt after_build
  jq -cn '{step: "build", tokens: {claude: 300000, codex: 0}, model: "claude-opus-5-5", usage: {input: 0, write: 0, write1h: 0, read: 0, output: 300000}}' > "$FXWT.spent" \
    || fail "the .spent fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cp "$FXWT.spent" "$FXWT.kept" && block c7 7 "$FXWT" "conveyor: the loop stopped and this card was found running" && mv "$FXWT.kept" "$FXWT.spent"'
  [ "$RC" = 0 ] && [ -n "$(st 'select(.card == "c7" and .step == "blocked") | .spent | objects')" ] && [ -s "$FXWT.spent" ] \
    || fail "the fixture is not a blocked line with its spend and the .spent beside it (exit $RC): $(cat "$T/$CASE/run.out")"
  loop retry 7 --usd 10 > "$T/$CASE/retry.out" 2>&1 \
    || fail "retry 7 --usd 10 was refused, though the card spent \$6 once: $(cat "$T/$CASE/retry.out")"
}

# Bug it catches: on the Foreman's `retry 7 --fresh` of a card an engine before ASKHELD gave back already (the owner
# answered its question in a comment), saidback() wrote ownerSaid on the card's retried line, then retry() refused for
# no card to give back and said nothing changed. The fixture is that engine's state, as for t_retryoldsaid.
t_retryoldsaidfresh() {
  local c=c20261101T000000-main-7 out rc before
  setup "[$(issue 7 2026-01-01 | jq -c '.comments = [{author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:05:00Z", body: "Use b.txt"}]')]"
  out=$(loop control hold 7 2>&1) || fail "control hold 7 failed: $out"
  jq -cn --arg c "$c" '{card: $c, issue: 7, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "",
    reason: "build: the session changed nothing and asks the owner: Which file?", repo: "main", retriedAt: "2026-11-01T00:04:00Z", retriedBy: "foreman"}' > "$ST/retried.jsonl"
  jq -cn '{"7": {col: "held", at: "2026-11-01T00:03:00Z"}}' > "$ST/moved.json" && rm -f "$ST/ask-held.json" \
    || fail "the old engine's hold could not be written"
  before=$(cat "$ST/retried.jsonl")
  out=$(CONVEYOR_RETRYBY=foreman loop retry 7 --fresh 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"nothing changed"* ]] || fail "the Foreman's retry 7 --fresh (exit $rc) of a card given back already was not refused: $out"
  [ "$(cat "$ST/retried.jsonl")" = "$before" ] || fail "the refused retry 7 --fresh still changed the retried record: $out $(cat "$ST/retried.jsonl")"
}
