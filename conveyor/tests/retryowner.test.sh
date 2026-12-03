#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: whose answer in a GitHub issue lets `retry` give back a card blocked on the owner's question
# (ownersaid(), commands/retry.sh), in a repository an organization owns: the gh stub's repository owner is o (the
# organization, which never comments), its viewer (the account gh is signed in as) m, and the pack has no owners.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# roblocked <login>: #31 held, its card blocked on the build's question at 2026-11-01T00:01:00Z, then a MEMBER comment
# by <login> a minute later, as GitHub gives a member's comment in an organization's repository.
roblocked() {
  setup "$(issue 31 2026-01-01 | jq -cs --arg l "$1" 'map(.comments = [{author: {login: $l}, authorAssociation: "MEMBER", createdAt: "2026-11-01T00:02:00Z", body: "Use a.txt."}])')"
  jq -c '.held = [31]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record"
  jq -cn '{card: "c1-31", issue: 31, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "",
    reason: "build: the session changed nothing and asks the owner: Should the word go in a.txt or b.txt?"}' >> "$ST/cards.jsonl"
}

# D1 of #2700. Bug it catches: ownersaid() counted only the repository owner's login (the organization) and an OWNER
# comment, so the answer of the account gh is signed in as (a MEMBER) never counted and retry refused for ever.
t_roviewer() {
  local out
  roblocked m
  out=$(loop retry 31 2>&1) || fail "retry 31 after the viewer's (m) MEMBER comment on #31 since its block refused: $out"
  [ "$(jq -c '.held' "$ST/control.json")" = '[]' ] && [ -z "$(st 'select(.issue == 31 and .step == "blocked")')" ] \
    || fail "retry 31 after the viewer's comment left #31 held or blocked: held $(jq -c '.held' "$ST/control.json"), $(st 'select(.issue == 31) | .step' | tr '\n' ' ')"
}

# D2 of #2700. Bug it catches: a fix that counts any comment (every MEMBER, or every login) as the owner's answer, so
# another member's comment would give back a card that waits for the owner's decision.
t_romember() {
  local out rc
  roblocked x
  out=$(loop retry 31 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits for the owner's decision"* ]] && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
    || fail "retry 31 after a MEMBER comment on #31 by x (neither the viewer m nor in owners) did not refuse with exit 2, or freed #31: exit $rc: $out"
}
