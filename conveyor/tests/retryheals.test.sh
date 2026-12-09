#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `conveyor.sh retry` (commands/retry.sh) of the self-heals batch of engine/commands: what an approval's
# retry records, a refused dollar raise, the archive file a raise cannot read, the Depends notice the Board shows, and
# the owner's answer kept when an old engine's give-back is released.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A blocked line of <card> of issue 7 at <time>, with <reason>, as JSON, and the fields of <extra> (a jq object) added.
rhblocked() { # <card> <time> <reason> [<extra>]
  jq -cn --arg c "$1" --arg t "$2" --arg r "$3" "{card: \$c, issue: 7, step: \"blocked\", time: \$t, tokens: {claude: 0, codex: 0},
    result: \"blocked\", sha: \"\", reason: \$r, repo: \"main\"} + ${4:-{\}}"
}

# Self-heals entries hace9997fce65 and hccdfa6769594. Bug it catches: the Board's Approve of a card waiting for the
# owner's yes ran `retry` as the owner's own (retriedBy owner), which resets the review-retry count, so review-retry gave
# the issue back a second time. Here review-retry gave #7 back once; the approval's retry (CONVEYOR_RETRYYES, as the
# Board's Approve and Decline and the decision's "Approve and retry" run it) gives back the card waiting for the yes;
# a later card blocked by its review is then refused to review-retry, as no owner's retry came after.
t_retryyesnoreset() {
  setup "[$(issue 7 2026-01-01)]"; local out o rv='the fix for [P1] a.txt did not hold after 3 rounds'
  fx_in 'packget owner.name o && printf %s "$o"'; o=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$o" ] || fail "the pack's owner.name could not be read: $o"
  rhblocked c20261101T000000-main-7 2026-11-01T00:01:00Z "$rv" '{retriedAt: "2026-11-01T00:02:00Z", retriedBy: "review-retry"}' > "$ST/retried.jsonl"
  rhblocked c20261101T000300-main-7 2026-11-01T00:04:00Z "visible to customers or staff: needs $o's yes: a.txt changes" >> "$ST/cards.jsonl"
  out=$(CONVEYOR_RETRYYES=c20261101T000300-main-7 loop retry 7 2>&1) \
    || fail "the approval's retry of card c20261101T000300-main-7 failed: $out"
  rhblocked c20261101T000500-main-7 2026-11-01T00:06:00Z "$rv" >> "$ST/cards.jsonl"
  out=$(CONVEYOR_REVIEWRETRY=c20261101T000500-main-7 loop retry 7 2>&1); local rc=$?
  [ "$rc" = 1 ] && [[ $out == *"review-retry already gave issue #7 back once"* ]] \
    || fail "review-retry (exit $rc) gave #7 back a second time after the approval's retry, which reset its count: $out $(cat "$ST/retried.jsonl")"
}

# Self-heals entries heff4bffdcc2f and ha9ba576c731e. Bug it catches: `retry <issue> --usd` ended a card stuck in flight
# (unstick(): here its process is gone) and blocked it before it checked the raise, then refused the raise and said
# nothing changed. Card c20261101T000000-main-7 spent $6 (a build of 300000 output tokens of claude-opus-5-5), so a
# raise to $5 is refused, and the card is not blocked.
t_retryusdnounstick() {
  setup "[$(issue 7 2026-01-01)]"; local c=c20261101T000000-main-7 out rc
  { jq -cn --arg c "$c" '{card: $c, issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}'
    jq -cn --arg c "$c" '{card: $c, issue: 7, step: "worktree", time: "2026-11-01T00:00:10Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main",
      pid: 2147483646, started: "Sun Nov  1 00:00:05 2026"}'
    jq -cn --arg c "$c" '{card: $c, issue: 7, step: "build", time: "2026-11-01T00:01:00Z", tokens: {claude: 300000, codex: 0}, result: "ok", sha: "", reason: "", repo: "main",
      model: "claude-opus-5-5", usage: {input: 0, write: 0, write1h: 0, read: 0, output: 300000}}'; } >> "$ST/cards.jsonl"
  out=$(loop retry 7 --usd 5 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"spent \$6"*"nothing changed"* ]] || fail "retry 7 --usd 5 (exit $rc) of a card that spent \$6 was not refused for what it spent: $out"
  [ -z "$(st 'select(.card == "'"$c"'" and .step == "blocked")')" ] \
    || fail "the refused raise still blocked the stuck card $c: $out $(st 'select(.step == "blocked")')"
}

# Self-heals entry heaec5edf404b. Bug it catches: the raise's check hid the archive readers' errors, so a monthly
# archive file that gzip cannot read refused `retry 7 --usd 50` without naming the file to mend.
t_retryusdarchive() {
  setup "[$(issue 7 2026-01-01)]"; local f=$ST/archive/retried-2026-10.jsonl.gz out rc
  mkdir -p "$ST/archive" && echo 'not gzip' > "$f" || fail "the archive fixture could not be written"
  out=$(loop retry 7 --usd 50 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"$f"* ]] && [[ $out == *"cannot be checked; nothing changed"* ]] \
    || fail "retry 7 --usd 50 (exit $rc) with an unreadable $f was not refused naming that file: $out"
}

# Self-heals entry h864bb22ddde2. Bug it catches: the notice of the `Depends on:` line that holds the issue went to
# stderr alone, and on a retry that succeeds the Board shows the last stdout line, so it said the issue can be picked
# again and never named the line. Issue #7 has an empty `Depends on:` line; its blocked card is given back.
t_retrydepsout() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "body of 7\n\nDepends on:\n"')]"; local out
  rhblocked c20261101T000000-main-7 2026-11-01T00:01:00Z 'build: stopped' >> "$ST/cards.jsonl"
  out=$(loop retry 7 2>/dev/null) || fail "retry 7 of a blocked card failed: $out"
  [[ $(tail -n 1 <<<"$out") == "conveyor: issue #7 waits on "*"the pick does not take it while that line stands" ]] \
    || fail "the last stdout line of a retry of #7, held by its empty Depends on: line, does not name that line: $out"
}

# Self-heals entry hc1baaaab9d36. Bug it catches: an engine before ASKHELD held #7 for its card's question and, on a
# Foreman's retry after the owner answered in a comment, gave the card back with no ownerSaid. The recovery retry now
# releases that hold (askheld(): old, back), but kept no answer, so the next card's brief (saidbody()) had none and
# asked the same again. The fixture is that engine's state: the card's blocked line given back to the retried file,
# the hold in moved.json two minutes after the block and no note in ask-held.json, and the owner's comment after it.
t_retryoldsaid() {
  local c=c20261101T000000-main-7 out
  setup "[$(issue 7 2026-01-01 | jq -c '.comments = [{author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:05:00Z", body: "Use b.txt"}]')]"
  out=$(loop control hold 7 2>&1) || fail "control hold 7 failed: $out"
  rhblocked "$c" 2026-11-01T00:01:00Z 'build: the session changed nothing and asks the owner: Which file?' \
    '{retriedAt: "2026-11-01T00:04:00Z", retriedBy: "foreman"}' > "$ST/retried.jsonl"
  jq -cn '{"7": {col: "held", at: "2026-11-01T00:03:00Z"}}' > "$ST/moved.json" && rm -f "$ST/ask-held.json" \
    || fail "the old engine's hold could not be written"
  out=$(CONVEYOR_RETRYBY=foreman loop retry 7 2>&1) && [[ $out == *"is released"* ]] \
    || fail "the Foreman's retry of #7, given back by an old engine after the owner's answer, did not release its hold: $out"
  [ "$(jq -c --arg c "$c" 'select(.card == $c and .step == "blocked") | .ownerSaid' "$ST/retried.jsonl")" = '[{"at":"2026-11-01T00:05:00Z","text":"Use b.txt"}]' ] \
    || fail "the release kept no answer of the owner on card $c's blocked line: $out $(cat "$ST/retried.jsonl")"
  fx_in 'saidbody 7 "{\"number\":7,\"body\":\"body of 7\"}" | jq -r .body'
  [ "$RC" = 0 ] && grep -qx '> Use b.txt' "$T/$CASE/run.out" \
    || fail "the brief's issue part of #7 (saidbody, exit $RC) does not hold the owner's answer: $(cat "$T/$CASE/run.out")"
}
