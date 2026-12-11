#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a FILE answer files its held follow-ups (askfiled(), lib/decision.sh) once alone for the work, and
# decide files none for a card whose answer the keeper would refuse (decidefresh()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # tcsetup: the records of the cards with no GitHub issue
. "$(dirname "${BASH_SOURCE[0]}")/helpers/askfiling.sh" # DKFILE, dkfollow: a question with a FILE: option

# dfblock: $DKC (dkfollow) blocked, with DKFILE kept as the question its build asked (askkept()), as askowner() keeps
# the question of a build on another CLI, so that decide answers it.
dfblock() {
  mkdir -p "$ST/kept/$DKC" && printf '%s\n' "$DKFILE" > "$ST/kept/$DKC/decision.json" || fail "the kept question of $DKC could not be written"
  jq -cn --arg c "$DKC" --argjson n "$DKN" '{card: $c, issue: $n, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: it asked"}' >> "$ST/cards.jsonl"
}

# Review E2 of the follow-up of #3231. Bug it catches: the key of a filed follow-up held the card id, so a retry's card
# filed again a follow-up that the first card's filing, which failed part way, had filed. The card of #7 files 2
# follow-ups; GitHub refuses the second (no Done-when item) after it filed #100101. Its next card, given the same
# follow-ups, fails at the second again, and GitHub still holds one issue.
t_decidefilerefile() {
  local c=c20261101T000000-belt-7 c2=c20261101T000200-belt-7 f
  setup "[$(issue 7 2026-01-01 'type: bug' 'area: engine')]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  f='[{"title": "Split a.txt", "body": "## Done when\n- a.txt is split"}, {"title": "Split b.txt", "body": "Move half of b.txt."}]'
  jq -cn --arg c "$c" --arg d "$c2" '{issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", reason: "", sha: ""}
    | (. + {card: $c, step: "picked"}), (. + {card: $c, step: "blocked", result: "blocked"}), (. + {card: $d, step: "picked"})' >> "$ST/cards.jsonl"
  fx_in 'for c in '"$c $c2"'; do askfiled "$c" "FILE: split it" "Split?" '"$(printf '%q' "$f")"'; echo "rc: $?"; done'
  [ "$(grep -c '^rc: 1$' "$T/$CASE/run.out")" = 2 ] && [ "$(grep -c 'follow-up "Split b.txt" was not filed' "$T/$CASE/run.out")" = 2 ] \
    && [ "$(wc -l < "$STUB/filed")" = 1 ] \
    || fail "askfiled() of $c2, after $c filed #100101 and failed at the second follow-up, filed it again or did not fail at the second: $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>/dev/null)"
}

# Review E1 of the follow-up of #3231. Bug it catches: decide filed the held issues of a FILE: option on a card that
# was given back, then decideissue() refused the answer, as the issue's next card is in flight. decide 3 refuses
# naming that card, and GitHub has no follow-up.
t_decidefilestale() {
  dkfollow 7; dfblock; local out rc
  jq -cn '{card: "c20261101T000200-belt-7", issue: 7, step: "picked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  out=$(loop decide "$DKC" 3 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card c20261101T000200-belt-7 of issue #7 is in flight"* ]] && [ ! -s "$STUB/filed" ] \
    || fail "decide $DKC 3 of a FILE: option, the next card of issue 7 in flight, did not refuse before filing (exit $rc): $out $(cat "$STUB/filed" 2>/dev/null)"
}

# Review E1 of the follow-up of #3231, a card with no GitHub issue. Bug it catches: decide filed the held issues of a
# FILE: option on a card that its retry replaced, then carddecideon() refused it, as its entry's new card is in
# flight. decide 3 on the old card refuses naming the new one, and GitHub has no follow-up.
t_decidefilestale0() {
  dkfollow; dfblock; local out rc c2
  out=$(loop retry "$DKC" 2>&1) || fail "retry $DKC failed: $out"
  fx_in 'locked pick "" "" "[]"'; c2=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$c2" ] && [ "$c2" != "$DKC" ] || fail "the pick after retry $DKC took no new card: $(cat "$T/$CASE/run.out")"
  out=$(loop decide "$DKC" 3 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"is in flight"*"conveyor.sh shut $c2"* ]] && [ ! -s "$STUB/filed" ] \
    || fail "decide $DKC 3 of a FILE: option, its entry's card now $c2, did not refuse before filing (exit $rc): $out $(cat "$STUB/filed" 2>/dev/null)"
}
