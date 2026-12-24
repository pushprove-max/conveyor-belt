#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the release notes of a committed card.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

notesland() {
  ckpt ready_to_land
  NOTES_MODE=$1 fx_in '
    releasewait() { :; }
    privmode() { echo public; }
    askmodel() {
      echo call >> "$STUB/ncalls"
      [ "$NOTES_MODE" != rewrite ] || { [ ! -d "$CARDS/c7.code" ] && [ -f "$AGY_GUARD" ]; } || return 3
      [[ $5 == *"body of 7"* && $5 == *"+two"* && $5 == *"numstat"* && $5 == *"$RELRULES"* && -n $6 ]] || return 3
      echo haiku > "$1/model"
      echo "{\"result\":\"ok\",\"modelUsage\":{\"claude-haiku-fixture\":{}},\"usage\":{\"input_tokens\":10,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":5}}" > "$1/raw"
      [ "$NOTES_MODE" != slow ] || return 124
      local text="The first line stays."
      if [ "$NOTES_MODE" = style ] || [[ $5 != *"card release notes:"* ]]; then text="See a.txt"; fi
      echo "{\"built\":[\"Adds a second line.\"],\"decisions\":[{\"kind\":\"Default\",\"text\":\"$text\"}]}" > "$1/answer"
    }
    claim c7 "$FXWT" "$BASHPID" > /dev/null || exit 3
    c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") last="" br="" sprompt="" go="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" parsecheck="" fileup="" cwaived=""
    cmsg=$(jq -r .msg "$wt.ready")
    # Landing deletes the copy. Both the guard and the style check must still work.
    if [ "$NOTES_MODE" = rewrite ]; then
      mkdir "$CARDS/c7.code" && ln -s "$HERE" "$CARDS/c7.code/conveyor" || exit 3
      CODE=$CARDS/c7.code/conveyor
      AGY_GUARD=$CODE/agy/guard.mjs
    fi
    if [ "$NOTES_MODE" = privacy ]; then privmask() { return 1; }; fi
    cardland
    [ "$go" = landed ]'
  [ "$RC" = 0 ] && jq -es --arg sha "$(git -C "$R" rev-parse HEAD)" '
    map(select(.step | IN("landed","relnotes","blocked"))) |
    map(.step) == ["landed","relnotes"] and all(.[]; .sha == $sha)' "$ST/cards.jsonl" >/dev/null \
    || fail "notes changed the landing or missed its commit: $(cat "$T/$CASE/run.out") $(st .step)"
}

# A file name in a decision must cause one rewrite. Both calls cost tokens and the snapshot must use the corrected draft.
t_relnotesrewrite() {
  notesland rewrite
  [ "$(wc -l < "$STUB/ncalls")" -eq 2 ] && jq -es '
    map(select(.step == "relnotes"))[0] | .result == "ok" and .tokens.claude == 30 and .usage.input == 20
    and .releaseNotes == {built:["Adds a second line."],decisions:[{kind:"Default",text:"The first line stays."}]}
  ' "$ST/cards.jsonl" >/dev/null || fail "rewrite lost the notes or usage: $(st 'select(.step=="relnotes")')"
  loop snapshot --fresh > "$STUB/notes-snap" && jq -e --slurpfile lines "$ST/cards.jsonl" '
    [.landed[] | select(.card == "c7") | .releaseNotes] ==
    [$lines[] | select(.step == "relnotes") | .releaseNotes + {status:"ok"}]' "$STUB/notes-snap" >/dev/null \
    || fail "the landed snapshot row lost the corrected release notes"
  # A good snapshot can still lose the bullets or decisions between the history panel and the landed row.
  (cd "$SRC/.." && PYTHONPATH=conveyor python3 -c '
import json, sys
from pylib.snapshot.panels_hist import build_history_panels
snap = json.load(sys.stdin)
record = {"repo": "sample", "snap": snap}
json.dump(build_history_panels({"records": [record]}, {}, snap["landed"][0]["time"])["landed"], sys.stdout)
' < "$STUB/notes-snap" | node --input-type=module -e '
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { full } from "./.claude/scripts/__tests__/dashboard-view.helpers.mjs";
import { live, shown } from "./.claude/scripts/__tests__/dashboard-view.ct2-helpers.mjs";
const data = full();
data.panels.landed = JSON.parse(readFileSync(0, "utf8"));
const w = live({ query: "?tab=overview&view=landed", open: ["landed"] }, data);
const row = shown(w, "landed").querySelector("[data-key=\"sample/c7\"]");
assert.equal(row.querySelector(".landed-built li").textContent, "Adds a second line.");
assert.equal(row.querySelector(".landed-decisions li").textContent, "Default: The first line stays.");
w.close();
') || fail "Landed today lost the release notes from snapshot"
}

notesfailed() {
  notesland "$1"
  [ "$(wc -l < "$STUB/ncalls")" -eq "$2" ] && jq -es --arg why "$3" '
    map(select(.step == "relnotes"))[0] | .result == "failed" and (.reason | contains($why)) and (has("releaseNotes") | not)
  ' "$ST/cards.jsonl" >/dev/null || fail "$1 retried too often, exposed notes or lost the reason: $(st 'select(.step=="relnotes")')"
}
t_relnotesstyle() { notesfailed style 2 "style check"; }
t_relnotestimeout() { notesfailed slow 1 "timed out"; }
t_relnotesprivacy() { notesfailed privacy 2 "privacy"; }

# A missing landed record must never send the current tip to the model.
t_relnotesnosha() {
  setup '[]'
  fx_in 'askmodel() { touch "$STUB/asked"; return 1; }
    cardrelnotes c7 7 "{\"title\":\"Change\",\"body\":\"Text\"}"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/asked" ] && jq -es '
    length == 1 and (.[0] | .step == "relnotes" and .result == "failed" and .reason == "the landed commit could not be read")
  ' "$ST/cards.jsonl" >/dev/null || fail "missing commit used HEAD or lost the reason: $(cat "$T/$CASE/run.out")"
}

# A failed sync normally exits record() and blocks the card. A notes error must let the caller finish landing.
t_relnotessync() {
  setup '[]'
  fx_in 'recappend() { RECERR="sync failed"; return 3; }
    record c7 7 relnotes failed "{\"reason\":\"No notes\"}" || echo "continued"'
  [ "$RC" = 0 ] && grep -q "cannot record c7 relnotes" "$T/$CASE/run.out" && grep -q continued "$T/$CASE/run.out" \
    || fail "notes sync error stopped the caller or went unreported: $(cat "$T/$CASE/run.out")"
}
