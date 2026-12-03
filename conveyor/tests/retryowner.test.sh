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

# rocom <login> <hh:mm:ss> [<body>]: a MEMBER comment by <login> on 2026-11-01 at that time, as GitHub gives a member's
# comment in an organization's repository.
rocom() { jq -cn --arg l "$1" --arg t "$2" --arg b "${3:-Use a.txt.}" '{author: {login: $l}, authorAssociation: "MEMBER", createdAt: "2026-11-01T\($t)Z", body: $b}'; }
# roblocked <comments json> [<edits json>]: #31 held, with those comments and body edits (the gh stub's edits: the
# first the text as opened, by o), its card blocked on the build's question at 2026-11-01T00:01:00Z.
roblocked() {
  setup "$(issue 31 2026-01-01 | jq -cs --argjson c "$1" --argjson e "${2:-[]}" 'map(.comments = $c | if $e == [] then . else .edits = $e end)')"
  jq -c '.held = [31]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record"
  jq -cn '{card: "c1-31", issue: 31, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "",
    reason: "build: the session changed nothing and asks the owner: Should the word go in a.txt or b.txt?"}' >> "$ST/cards.jsonl"
}

# D1 of #2700. Bug it catches: ownersaid() counted only the repository owner's login (the organization) and an OWNER
# comment, so the answer of the account gh is signed in as (a MEMBER) never counted and retry refused for ever.
t_roviewer() {
  local out
  roblocked "[$(rocom m 00:02:00)]"
  out=$(loop retry 31 2>&1) || fail "retry 31 after the viewer's (m) MEMBER comment on #31 since its block refused: $out"
  [ "$(jq -c '.held' "$ST/control.json")" = '[]' ] && [ -z "$(st 'select(.issue == 31 and .step == "blocked")')" ] \
    || fail "retry 31 after the viewer's comment left #31 held or blocked: held $(jq -c '.held' "$ST/control.json"), $(st 'select(.issue == 31) | .step' | tr '\n' ' ')"
}

# D2 of #2700. Bug it catches: a fix that counts any comment (every MEMBER, or every login) as the owner's answer, so
# another member's comment would give back a card that waits for the owner's decision.
t_romember() {
  local out rc
  roblocked "[$(rocom x 00:02:00)]"
  out=$(loop retry 31 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits for the owner's decision"* ]] && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
    || fail "retry 31 after a MEMBER comment on #31 by x (neither the viewer m nor in owners) did not refuse with exit 2, or freed #31: exit $rc: $out"
}

# Bug it catches: ownersaid() drops the viewer's edits of the issue's body, so the viewer's answer given as a body edit
# (after the block, with only another member's comment beside it) never counts and retry refuses.
t_roviewedit() {
  local out
  roblocked "[$(rocom x 00:02:00 'Use b.txt.')]" \
    '[{"by": "o", "at": "2026-01-01T00:00:00Z", "text": "body of 31"}, {"by": "m", "at": "2026-11-01T00:02:30Z", "text": "body of 31: use a.txt"}]'
  out=$(loop retry 31 2>&1) || fail "retry 31 after the viewer's (m) edit of #31's body at 00:02:30, since its block at 00:01:00, refused: $out"
  [ "$(jq -c '.held' "$ST/control.json")" = '[]' ] && [ -z "$(st 'select(.issue == 31 and .step == "blocked")')" ] \
    || fail "retry 31 after the viewer's body edit left #31 held or blocked: held $(jq -c '.held' "$ST/control.json"), $(st 'select(.issue == 31) | .step' | tr '\n' ' ')"
}

# Bug it catches: retry counts a viewer's word that is no answer to the block: a viewer comment and body edit from
# before the block (stale), or the viewer's own "**Blocked: " notice after it, as the engine posts it with the viewer's
# account; another member's later comment is no answer either. Each one alone would free #31. The notice is the one
# blockcomment() (lib/push.sh) posts for this block, made by it here: its headline, the reason, its Next line and its
# card footer; a retry that read the notice another way (its bold markers taken off first, or a notice with a footer)
# would count it as an answer.
t_roviewstale() {
  local out rc
  roblocked "[$(rocom m 00:00:30), $(rocom m 00:02:00 'the notice'), $(rocom x 00:03:00 'Use b.txt.')]" \
    '[{"by": "o", "at": "2026-01-01T00:00:00Z", "text": "body of 31"}, {"by": "m", "at": "2026-11-01T00:00:40Z", "text": "body of 31: use a.txt"}]'
  fx_in 'reason=$(jq -r "select(.card == \"c1-31\") | .reason" "$ST/cards.jsonl"); shown=; patch=; pfiles=0; pnote=; blockcomment c1-31 31 "$T/$CASE/wt" "$reason"'
  [ "$RC" = 0 ] && grep -q '^\*\*Blocked: ' "$T/$CASE/run.out" && grep -qF '**Next:**' "$T/$CASE/run.out" \
    || fail "blockcomment c1-31 31 for #31's block gave no notice with its **Blocked: headline and **Next:** line (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -c --rawfile n "$T/$CASE/run.out" 'map(.comments[1].body = $n)' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json" \
    || fail "the notice could not be put in #31's comments"
  out=$(loop retry 31 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits for the owner's decision"* ]] && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
    || fail "retry 31 with only a stale viewer comment (00:00:30) and edit (00:00:40), the viewer's **Blocked: notice (00:02:00) and x's comment (00:03:00) after the block at 00:01:00 did not refuse with exit 2, or freed #31: exit $rc: $out"
}
