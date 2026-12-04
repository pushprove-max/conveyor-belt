#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: an owner's chosen option that promises to file an issue or a card (askfiling(), lib/decision.sh) puts a
# Needs-you item in the owner's decision ledger, as a card cannot file one.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdcard: a card's worktree and its picked line
. "$(dirname "${BASH_SOURCE[0]}")/helpers/decision.sh" # askcard, askdirect: askowner() run as cardbuild() runs it

DFC=c20260101T000000-belt-7
DFOPT='FILE: Land the test fix only, and file it as its own card for the owner to scope'
DFQ='What should happen to session isolation?'
# dfask [ledger path]: card DFC of issue 7 asks DFQ, whose option 1 is DFOPT, and `decide <card> 1` answers it
# (askdirect()). The ledger is $T/$CASE/decisions.jsonl, or the path given.
dfask() {
  export CONVEYOR_LEDGER=${1:-$T/$CASE/decisions.jsonl}
  setup "[$(issue 7 2026-01-01)]"; echo 'echo two >> a.txt' > "$STUB/build"; usdcard 7 "$DFC"
  # shellcheck disable=SC2034 # ASKJSON: read by askstart(), through askdirect()
  ASKJSON=$(jq -cn --arg q "$DFQ" --arg o "$DFOPT" '{question: $q, options: [$o, "Fix both in this card"]}')
  askdirect "$DFC"
}

# D2 of #2861. Bug it catches: the owner chose an option marked as one that files a card ("FILE: ... file it as its
# own card"), the card landed with no issue filed, and nothing told the owner. After the answer, the ledger holds one
# open decision file-<card>-<n>, default none (auto decide leaves it to the owner), that names the card, the option and
# the question (the option says "it": only the question names session isolation); the card goes on.
t_decisionfile() {
  dfask; local rows
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "the card did not go on after the answer that asks for a filing: $(cat "$T/$CASE/run.out")"
  rows=$(jq -cs --arg id "file-$DFC-" 'map(select(.id | startswith($id)))' "$CONVEYOR_LEDGER" 2>&1)
  jq -e --arg c "$DFC" --arg o "$DFOPT" --arg q "$DFQ" 'length == 1 and (.[0] | .answer == null and .proposedDefault == "none"
      and (.question | contains("Card " + $c) and contains("File it by hand") and contains("The question: " + $q) and contains($o))
      and .options == ["I filed it", "It is not needed"])' <<<"$rows" >/dev/null \
    || fail "the ledger holds no one open Needs-you item file-$DFC-<n> that names the card, the question and the option: $rows"
}

# Bug it catches: a ledger that does not take the item left the owner untold while the card went on, or the block
# reason named the ledger's error but not the issue still to file. With a ledger path under a plain file, the answer
# blocks the card, its reason naming the option, so the owner knows what to file by hand.
t_decisionfileledger() {
  : > "$T/$CASE.file"
  dfask "$T/$CASE.file/decisions.jsonl"
  grep -q '^ask: 1$' "$T/$CASE/run.out" || fail "the card went on though the Needs-you item was not added: $(cat "$T/$CASE/run.out")"
  [[ $(st 'select(.card == "'"$DFC"'" and .step == "blocked") | .reason') == "build: nothing filed the issue or card that the chosen option asks for, so the owner must file it by hand. The option: $DFOPT. The decision ledger did not take"* ]] \
    || fail "the blocked line does not name the option whose filing was not done: $(st 'select(.step == "blocked") | .reason')"
}

# Odd data of askfiling(), called as askowner() and decidekept() call it: the mark (ASKFILING) alone says an option
# files, never its words. Bug it catches: an item for an option with no mark (empty, "do not file a follow-up issue",
# the mark in lower case, after a space or later in the option), or none for a marked one whose words use another
# verb ("open a separate GitHub issue"), a WONT-FIX one, or one that holds a line break (the ledger refused it); or a
# second promise of the same card took the first one's id, so the ledger's list (what Needs you shows: one row an id)
# hid the first while it was open.
t_decisionfileodd() {
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  setup '[]'
  fx_in 'for o in "" "Land the fix and do not file a follow-up issue" "file: the bug as an issue" " FILE: the bug" \
      "Land it, then FILE: the bug"; do askfiling c1-0 "$o" "Q" || exit 1; done
    askfiling c2-0 "FILE: Land the fix and open a separate GitHub issue for session isolation" "" \
      && askfiling c2-0 "$(printf "WONT-FIX: FILE: the bug\ntwo")" "Which bug?" \
      && askfiling c2-0 "FILE: File it as its own card" "What should happen to session isolation?" \
      && askfiling c2-0 "FILE: File it as its own card" "What should happen to retry logging?" \
      && CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" list > "$T/$CASE/list.json"'
  [ "$RC" = 0 ] || fail "askfiling() or the ledger's list failed: $(cat "$T/$CASE/run.out")"
  jq -e 'map(select(.answer == null)) | length == 4 and all(.[]; .id | startswith("file-c2-0-"))
      and (map(.question | sub(".*File it by hand\\. "; "")) | sort
        == ["The option: FILE: Land the fix and open a separate GitHub issue for session isolation",
            "The question: What should happen to retry logging? The option: FILE: File it as its own card",
            "The question: What should happen to session isolation? The option: FILE: File it as its own card",
            "The question: Which bug? The option: WONT-FIX: FILE: the bug two"])' \
    "$T/$CASE/list.json" >/dev/null \
    || fail "the ledger's list does not show all four marked options of c2-0 (the line break made a space; one option to two questions is two items) and nothing for c1-0: $(cat "$T/$CASE/list.json" 2>&1)"
}

# Bug it catches: the item's id was a 32-bit cksum of the question and the option, and these two questions with one
# option have the same cksum (783232907), so the second add took the first one's id (--reask) and the ledger's list
# hid the first promise while it was open.
t_decisionfilecollide() {
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  setup '[]'
  fx_in 'askfiling c3-0 "FILE: File it as its own card" "Should we review card labels after this lands?" \
      && askfiling c3-0 "FILE: File it as its own card" "Should the owner tighten the decision panel in another card?" \
      && CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" list > "$T/$CASE/list.json"'
  [ "$RC" = 0 ] || fail "askfiling() or the ledger's list failed: $(cat "$T/$CASE/run.out")"
  jq -e 'map(select(.answer == null and (.id | startswith("file-c3-0-"))) | .question)
      | (map(select(contains("Should we review card labels after this lands?"))) | length) == 1
        and (map(select(contains("Should the owner tighten the decision panel in another card?"))) | length) == 1' \
    "$T/$CASE/list.json" >/dev/null \
    || fail "the ledger's list does not show both filing promises of c3-0 (two questions whose cksum is the same): $(cat "$T/$CASE/list.json" 2>&1)"
}
