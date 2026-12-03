#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#2731): `retry` of an issue whose card ended at its pick (pickgone(), commands/retry.sh), and of an
# issue held by an empty `Depends on:` line, which retry and the snapshot's held list both name.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

RPC=c20260101T000000-t-7
RPGONE='pick: its process was gone after its pick, before its first step, and no line said why'
# rppicked [<picked line's time>] [<branch>]: #7 open, and its card's one line, the picked line (by default of
# 2026-01-01, a land-branch card's with a branch): a card that stopped at its pick.
rppicked() {
  setup "[$(issue 7 2026-01-01)]"
  jq -cn --arg c "$RPC" --arg t "${1:-2026-01-01T00:00:00Z}" --arg b "${2:-}" '{card: $c, issue: 7, step: "picked", time: $t,
    tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + (if $b == "" then {} else {branch: $b} end)' >> "$ST/cards.jsonl"
}
# rpsays <loop.json>: the loop's word of itself (SAYS), written now, and the run lock held by this shell while retry
# runs, as a loop that runs holds it; out and rc are the retry's.
rpsays() {
  local fd
  printf '%s\n' "$1" > "$ST/loop.json" && exec {fd}>>"$ST/cards.jsonl.run" && flock -n "$fd" || fail "the run lock could not be held"
  out=$(loop retry 7 2>&1); rc=$?
  exec {fd}>&-
}
# rpgiven: the card was blocked as one that ended at its pick, and given back.
rpgiven() {
  grep -qF "card $RPC ended at its pick" <<<"$out" && grep -qF 'issue #7 can be picked again' <<<"$out" \
    && [ "$(jq -r --arg c "$RPC" 'select(.card == $c and .step == "blocked") | .reason' "$ST/retried.jsonl")" = "$RPGONE" ] \
    && [ -z "$(st "select(.card == \"$RPC\")")" ] || fail "$1: the card was not given back as ended at its pick (rc $rc): $out $(cat "$ST/retried.jsonl" 2>&1)"
}
# rpleft: the card was refused as running, its lines left open.
rpleft() {
  [ "$rc" != 0 ] && grep -qF 'still open' <<<"$out" && [ "$(st "select(.card == \"$RPC\") | .step")" = picked ] \
    || fail "$1: the card was given back or blocked (rc $rc): $out $(st "select(.card == \"$RPC\")")"
}

t_retrypickgone() {
  # D1. Bug it catches: a card whose last line is its picked line names no pid, so retry called it running for good
  # ("still open, its process running") though no loop ran and no process of it did.
  local out rc
  rppicked
  out=$(loop retry 7 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "retry of #7, its card ended at its pick with no loop running, exited $rc: $out"
  rpgiven "no loop"
  ! grep -qF 'waits on' <<<"$out" || fail "retry named a Depends on line #7 has not: $out"
}
t_retrypickunlisted() {
  # Bug it catches: with a loop running, a card at its pick that the loop's list of its cards, written after the pick,
  # leaves out stayed open for good, as in the host's case: the loop ran its other cards.
  local out rc
  rppicked
  rpsays '{"pid": 1, "started": "x", "cards": ["c20260101T000000-t-9"]}'
  rpgiven "a loop whose list leaves it out"
}
t_retrypicklisted() {
  # Bug it catches: a card the running loop lists as its own is alive (its split check runs before its worktree line);
  # ending it would block a card that runs.
  local out rc
  rppicked
  rpsays "{\"pid\": 1, \"started\": \"x\", \"cards\": [\"$RPC\"]}"
  rpleft "a loop that lists it"
}
t_retrypicknolist() {
  # Bug it catches: a loop's word with no list of cards (a restarted loop before its first turn, sayself()) read as an
  # empty list would end every card it runs at its pick.
  local out rc
  rppicked
  rpsays '{"pid": 1, "started": "x"}'
  rpleft "a loop with no list of cards"
}
t_retrypickstale() {
  # Bug it catches: a list written before the pick (the loop's turn writes it after its picks) has no word of the card;
  # read as current, it would end a card the loop has just started.
  local out rc
  rppicked 2099-01-01T00:00:00Z
  rpsays '{"pid": 1, "started": "x", "cards": []}'
  rpleft "a loop's list older than the pick"
}
t_retrypickbranch() {
  # Bug it catches: a land-branch card runs in its own command, not under the loop's run lock; with no loop, it would
  # be read as gone at its pick and ended while it runs.
  local out rc
  rppicked "" feature
  out=$(loop retry 7 2>&1); rc=$?
  rpleft "a land-branch card"
}
t_retrydepsempty() {
  # D2. Bug it catches: an issue held only by an empty `Depends on:` line, with no card, was told it had no card to
  # retry and nothing of the line; the snapshot's held list and retry must both name that line as its hold.
  local out rc r w='the line "Depends on:", not a list of issues in the form #N'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "body\nDepends on:"')]"
  out=$(loop snapshot --fresh) || fail "the snapshot failed: $out"
  r=$(jq -r '.open.held // [] | .[] | select(.issue == 7) | .reasons[] | select(.kind == "rule") | .rule' <<<"$out")
  [ "$r" = "$w" ] || fail "the snapshot's held list does not hold #7 on its empty Depends on: line: $r"
  out=$(loop retry 7 2>&1 >/dev/null); rc=$?
  [ "$rc" != 0 ] && [ "$(head -n 1 <<<"$out")" = "conveyor: issue #7 waits on $w; the pick does not take it while that line stands" ] \
    || fail "retry of #7 did not first name its empty Depends on: line (rc $rc): $out"
  # Bug it catches: the notice came last on stderr, so the Board, which shows a refusal's last stderr line, showed the
  # notice in place of the reason retry refused.
  [ "$(tail -n 1 <<<"$out")" != "$(head -n 1 <<<"$out")" ] && ! grep -qF 'waits on' <<<"$(tail -n 1 <<<"$out")" \
    || fail "retry's refusal of #7 is not its last stderr line: $out"
}
