#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: the answer file `conveyor.sh decide` writes for a Claude build that waits on its decision
# (decideanswer(), lib/decision.sh) keeps the form a wait of an older engine reads, so a card that asked before an
# upgrade still resumes when it is answered after it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: decide added a last line "at <time>" to the answer, which the wait an older engine runs reads with
# `tonumber?`: it refused the answer as no option, removed it and blocked the card. A card of issue 7 asks in its
# Claude build; decide answers option 2 as askowner() records the question, and the answer file must hold only "2".
# askowner() then reads it, so the case also shows the answer still resumes the card.
t_decideanswerform() {
  local w=$T/$CASE/cards/c20261101T000000-belt-7
  setup "[$(issue 7 2026-01-01)]"
  jq -cn '{card: "c20261101T000000-belt-7", issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  mkdir -p "$w/.conveyor" \
    && jq -cn '{question: "Which line goes in a.txt?", options: ["Put one in a.txt", "Put two in a.txt"]}' > "$w/.conveyor/decision.json" \
    && jq -cn '{id: "s-1", agent: "claude", end: 0, ctx: 1, model: "m", account: "", step: "build"}' > "$w.claudelast" \
    || fail "the asking session's files could not be written"
  # dfw: askowner() keeps a local w of its own.
  fx_in 'dfw='"$(printf '%q' "$w")"'
    eval "df_$(declare -f record)"; record() { df_record "$@" && { [ "$3" != decision ] || { decideanswer "$1" 2 >&2
      printf "answer file: %q\n" "$(<"$dfw.decided")" >&2; }; }; }
    session() { echo "{\"model\":\"m\",\"sec\":2}"; }
    askowner c20261101T000000-belt-7 7 "$dfw" "{\"model\":\"m\",\"sec\":1}" > /dev/null; echo "ask: $?"'
  grep -qx 'answer file: 2' "$T/$CASE/run.out" && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'ask: 0' ] \
    || fail "decide wrote an answer other than the bare option a wait of an older engine reads, or it did not resume the card: $(cat "$T/$CASE/run.out")"
}
