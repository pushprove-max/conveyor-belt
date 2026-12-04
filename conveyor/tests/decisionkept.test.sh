#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a build session on another CLI than Claude Code asks a decision with options (lib/decision.sh). Its
# card blocks with its checked question kept (askkept()), and `conveyor.sh decide <card> <option number>` keeps that
# option as the owner's decision for the card's next build (decidekept()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # tcsetup: the records of the cards with no GitHub issue

DKASK='{"question": "Which line goes in a.txt?", "options": ["Put one in a.txt", "Put two in a.txt", "Put three in a.txt"]}'
DKWHY='it asked the owner a decision, but only a Claude build session can ask, as the answer resumes it'
# dkask [7]: tcsetup and one card with no GitHub issue, picked; or, with 7, GitHub issue 7 open and its card's
# picked line. The card id in $DKC, its issue in $DKN. Its build stands in for a Codex one: the worktree holds a
# decision file of 3 options and a .claudelast that names a Codex thread. askowner() runs on it as cardbuild() runs it
# (buildsession(), askall()), and the card is blocked with its reason, as cardbuild() blocks it.
dkask() {
  local b=$'Add a line to a.txt.\n\n## Done when\n- a.txt has the line'
  DKN=${1:-0}
  if [ "$DKN" = 0 ]; then
    tcsetup
    fx_in 'tcadd "" "Add a line" '"$(printf '%q' "$b")"' "" "Suite plan"'
    [ "$RC" = 0 ] || fail "the card was not filed: $(cat "$T/$CASE/run.out")"
    fx_in 'locked pick "" "" "[]"'; DKC=$(cut -d' ' -f1 "$T/$CASE/run.out")
    [ "$RC" = 0 ] && [[ $DKC =~ -0$ ]] || fail "the pick took no card: $(cat "$T/$CASE/run.out")"
  else
    setup "[$(issue "$DKN" 2026-01-01)]"; DKC=c20261101T000000-belt-$DKN
    jq -cn --arg c "$DKC" --argjson n "$DKN" '{card: $c, issue: $n, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  fi
  local w=$T/$CASE/cards/$DKC # the worktree: CONVEYOR_CARDS of loop() (lib.sh)
  mkdir -p "$w/.conveyor" && printf '%s\n' "$DKASK" > "$w/.conveyor/decision.json" \
    && jq -cn '{id: "th-1", agent: "codex", end: 0, ctx: 1, model: "cx-1", account: "", step: "build"}' > "$w.claudelast" \
    || fail "the asking session's files could not be written"
  fx_in 'askowner '"$DKC $DKN"' "$CARDS/'"$DKC"'" "{\"model\":\"cx-1\",\"sec\":1}"; echo "ask: $?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'ask: 1' ] && [ "$(head -n 1 "$T/$CASE/run.out")" = "$DKWHY" ] \
    && [ "$(jq -c . "$ST/kept/$DKC/decision.json" 2>&1)" = "$(jq -c . <<<"$DKASK")" ] \
    || fail "askowner() of a Codex build did not refuse it with its reason, or kept no question: $(cat "$T/$CASE/run.out") $(cat "$ST/kept/$DKC/decision.json" 2>&1)"
  jq -cn --arg c "$DKC" --argjson n "$DKN" --arg r "build: $DKWHY" '{card: $c, issue: $n, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: $r}' >> "$ST/cards.jsonl"
}

# D1 of #2721. Bug it catches: the card a Codex, OpenCode or other non-Claude build blocked kept no decision record,
# so `decide <card> 2` was refused ("waits on no decision its build session asked") and the owner's choice of its
# options reached no build. decide 2 keeps option 2's text, and the brief of the next card after `retry` holds it
# under the owner's decisions; options 1 and 3 are not in it.
t_decidekept() {
  dkask; local out c2
  out=$(CONVEYOR_NOW=1764470580 loop decide "$DKC" 2 2>&1) && [[ $out == *"card $DKC keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] \
    || fail "decide $DKC 2 of a card blocked by a Codex build's question failed: $out"
  out=$(loop retry "$DKC" 2>&1) || fail "retry $DKC after the decision failed: $out"
  fx_in 'locked pick "" "" "[]"'; c2=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$c2" ] && [ "$c2" != "$DKC" ] || fail "the pick after retry $DKC did not take a new card: $(cat "$T/$CASE/run.out")"
  fx_in 'brief "'"$c2"'" "$(testcardissue "'"$c2"'")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"Add a line to a.txt."*"## Owner decisions"*"### The owner's decision of 2025-11-30T02:43:00Z"*"> Put two in a.txt"* ]] \
    && [[ $out != *"Put one in a.txt"* ]] && [[ $out != *"Put three in a.txt"* ]] \
    || fail "the brief of card $c2 after decide $DKC 2 and retry does not hold option 2 alone as the owner's decision: $out"
}

# #2861. Bug it catches: a decision kept for the next build that asks for an issue to be filed reached a build that
# cannot file one, and nothing told the owner. decide keeps it and puts the Needs-you item file-<card>-<n> in the ledger.
# The decision is in words that start with the FILE: mark (ASKFILING), as the owner gives one; the item names the kept
# question, or an answer such as "FILE: file it as its own card" does not say what to file.
t_decidekeptfile() {
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  dkask; local out
  out=$(loop decide "$DKC" 'FILE: Put two in a.txt, and file the long line as its own issue' 2>&1) \
    || fail "decide $DKC with a decision in words that asks for a filing failed: $out"
  jq -se --arg id "file-$DKC-" 'map(select((.id | startswith($id)) and .answer == null and (.question | contains("file the long line")
      and contains("The question: Which line goes in a.txt?")))) | length == 1' "$CONVEYOR_LEDGER" >/dev/null 2>&1 \
    || fail "the ledger holds no open Needs-you item file-$DKC-<n> that names the kept question after the kept decision in words: $(cat "$CONVEYOR_LEDGER" 2>&1) $out"
}

# D2 of #2721. Bug it catches: a number that is no option of the kept question was kept as the decision text, or
# answered another option. decide 5 names the 3 options and changes nothing. Also refused with nothing changed: a kept
# question of another shape (named) and an answer not the owner's (CONVEYOR_DECIDEBY, as the decision is kept as the
# owner's); with the kept question gone, a number is refused as before. Review E2: decide 5 leaves the kept question
# as it was too, so a later decide 3 still finds option 3.
t_decidekeptnone() {
  dkask; local out rc was k=$ST/kept/$DKC/decision.json q
  was=$(jq -c . "$ST/testactions/cards.json"); q=$(cat "$k")
  out=$(loop decide "$DKC" 5 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = "conveyor: card $DKC asked a decision of 3 options: give the number of one, 1 to 3, not 5; nothing changed" ] \
    && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] && [ "$(cat "$k")" = "$q" ] \
    || fail "decide $DKC 5 did not refuse naming its 3 options, or changed the record or the kept question: exit $rc: $out $(cat "$k")"
  out=$(CONVEYOR_DECIDEBY=decision loop decide "$DKC" 2 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"it is the owner's alone"*"nothing changed" ]] && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] \
    || fail "decide $DKC 2 with CONVEYOR_DECIDEBY decision kept it as the owner's, or did not refuse: exit $rc: $out"
  for s in '' 'not json' '{"question": "Which?", "options": ["a"]}' "$DKASK $DKASK"; do
    printf '%s' "$s" > "$k"; out=$(loop decide "$DKC" 1 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"card $DKC kept the question its build asked, but its decision file $k is not one JSON object"*"nothing changed" ]] \
      && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] || fail "decide $DKC 1 of a kept question $(printf '%q' "$s") did not refuse naming the file: exit $rc: $out"
  done
  rm -f "$k"; out=$(loop decide "$DKC" 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits on no decision its build session asked"* ]] && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] \
    || fail "decide $DKC 1 with no kept question did not refuse as before: exit $rc: $out"
}

# Review E1 of #2721. Bug it catches: on a card of a GitHub issue whose Codex build asked, decide refused both an
# option number and words (carddecide() takes no GitHub issue), so the owner's answer reached no build of the issue.
# decide 2, then decide in words, are kept for issue 7 in order under one heading; the brief's issue part of issue 7
# (issuepart(), as brief() makes it) holds both after its body, and issue 8's holds none. Once a next card of issue 7
# is in flight, decide is refused naming it, and the kept decisions stay as they were.
t_decidekeptissue() {
  dkask 7; local out rc f=$ST/decided/7.md was
  out=$(CONVEYOR_NOW=1764470580 loop decide "$DKC" 2 2>&1) && [[ $out == *"issue #7 keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] \
    || fail "decide $DKC 2 of a card of issue 7 blocked by a Codex build's question failed: $out"
  out=$(CONVEYOR_NOW=1764470640 loop decide "$DKC" 'Keep the line short.' 2>&1) || fail "decide $DKC in words failed: $out"
  fx_in 'issuepart '"$(printf '%q' "$(issue 7 2026-01-01)")"'; echo ---; issuepart '"$(printf '%q' "$(issue 8 2026-01-01)")"
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ ${out%%---*} == *"body of 7"*"## Owner decisions"*"### The owner's decision of 2025-11-30T02:43:00Z"*"> Put two in a.txt"*"### The owner's decision of 2025-11-30T02:44:00Z"*"> Keep the line short."*"# Card record"* ]] \
    && [ "$(grep -c '^## Owner decisions$' <<<"$out")" = 1 ] && [[ ${out#*---} != *"Owner decisions"* ]] \
    || fail "the issue part of issue 7 does not hold both decisions in order under one heading, or issue 8's holds one: $out"
  was=$(cat "$f")
  jq -cn '{card: "c20261101T000200-belt-7", issue: 7, step: "picked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  out=$(loop decide "$DKC" 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card c20261101T000200-belt-7 of issue #7 is in flight"*"nothing changed" ]] && [ "$(cat "$f")" = "$was" ] \
    || fail "decide $DKC 1 while the next card of issue 7 is in flight did not refuse naming it, or changed the kept decisions: exit $rc: $out"
}
