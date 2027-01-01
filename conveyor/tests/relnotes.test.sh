#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the release notes of a committed card.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

notesland() {
  ckpt ready_to_land
  case $1 in
    off) loop control rules relnotes=off >/dev/null || fail "could not turn notes off" ;;
    rewrite) loop control relnotes claude claude-sonnet-5-6 high >/dev/null || fail "could not set notes seat" ;;
  esac
  NOTES_MODE=$1 fx_in '
    releasewait() { :; }
    if [ "$NOTES_MODE" = heavy ]; then modelcatalog() { printf -v "$1" "%s" "{\"codex\":[\"gpt-heavy\"]}"; }; fi
    privmode() { echo public; }
    askmodel() {
      echo "$ASKSEAT $3" >> "$STUB/ncalls"
      [ "$ASKSEAT" = relnotes ] || return 3
      if [ "$NOTES_MODE" = rewrite ]; then
        [ ! -d "$CARDS/c7.code" ] && [ -f "$AGY_GUARD" ] || return 3
        # After landing removed the settings, askmodel kept the expensive one-hour cache on both calls.
        local CLAUDE_CODE_PROMPT_CACHE_TTL=1h
        cacheenv && [ "$CLAUDE_CODE_PROMPT_CACHE_TTL" = 5m ] || return 3
      fi
      [[ $5 == *"body of 7"* && $5 == *"+two"* && $5 == *"numstat"* && $5 == *"$RELRULES"* && -n $6 ]] || return 3
      jq -er .model <<<"$(seat "$ASKSEAT" "$4")" > "$1/model" || return 3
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
      # The state writer loads the Board price table beside the engine when it records the landing.
      ln -s "$HERE/../.claude" "$CARDS/c7.code/.claude" || exit 3
      CODE=$CARDS/c7.code/conveyor
      AGY_GUARD=$CODE/agy/guard.mjs
      CARD_SETTINGS=$CODE/card-settings.json
    fi
    if [ "$NOTES_MODE" = privacy ]; then privmask() { return 1; }; fi
    if [ "$NOTES_MODE" = interrupted ]; then cardrelnotes() { exit 42; }; fi
    if [ "$NOTES_MODE" = filing ]; then landfile() { return 1; }; fi
    cardland
    if [ "$NOTES_MODE" = filing ]; then [ "$go" != landed ]; else [ "$go" = landed ]; fi'
  if [ "$1" = interrupted ]; then
    [ "$RC" = 42 ] || fail "did not stop after landing"
    return
  fi
  if [ "$1" = off ]; then
    [ "$RC" = 0 ] && [ ! -e "$STUB/ncalls" ] && jq -es '
      any(.step == "landed" and (has("notesMissing") | not)) and all(.step != "relnotes")' "$ST/cards.jsonl" >/dev/null ||
      fail "disabled notes called the model, wrote a line or stopped landing"
    return
  fi
  [ "$RC" = 0 ] && jq -es --arg sha "$(git -C "$R" rev-parse HEAD)" '
    map(select(.step | IN("landed","relnotes","blocked"))) |
    map(.step) == ["landed","relnotes"] and all(.[]; .sha == $sha)' "$ST/cards.jsonl" >/dev/null \
    || fail "notes changed the landing or missed its commit: $(cat "$T/$CASE/run.out") $(st .step)"
}

# A failed filing used to return before recording any release notes.
t_relnotesfiling() { notesland filing; }

# A process exit before the notes line left Landed today blank forever.
t_relnotesinterrupted() {
  notesland interrupted
  loop snapshot --fresh | jq -e '.landed[] | select(.card == "c7") | .releaseNotes |
    .status == "failed" and (.reason | contains("not recorded"))' >/dev/null ||
    fail "the interrupted landing has no release notes notice"
}

# A file name in a decision must cause one rewrite. Both calls cost tokens and the snapshot must use the corrected draft.
t_relnotesrewrite() {
  notesland rewrite
  [ "$(cat "$STUB/ncalls")" = $'relnotes high\nrelnotes high' ] && jq -es '
    map(select(.step == "relnotes"))[0] | .result == "ok" and .tokens.claude == 30 and .usage.input == 20
    and .model == "claude-sonnet-5-6" and .effort == "high"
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
assert.equal(row.querySelector(".landed-decisions li").textContent, "Default The first line stays.");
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
t_relnotestimeout() {
  notesfailed slow 1 "timed out"
  jq -es 'any(.step == "relnotes" and .model == "claude-haiku-5-5" and .effort == "low")' "$ST/cards.jsonl" >/dev/null ||
    fail "default notes ran on the builder instead of the light seat"
}
t_relnotesprivacy() { notesfailed privacy 2 "privacy"; }

# A missing landed record must never send the current tip to the model.
t_relnotesnosha() {
  setup '[]'
  fx_in 'askmodel() { touch "$STUB/asked"; return 1; }
    cardrelnotes c7 7 "{\"title\":\"Change\",\"body\":\"Text\"}" "$(ctl)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/asked" ] && jq -es '
    length == 1 and (.[0] | .step == "relnotes" and .result == "failed" and .reason == "the landed commit could not be read")
  ' "$ST/cards.jsonl" >/dev/null || fail "missing commit used HEAD or lost the reason: $(cat "$T/$CASE/run.out")"
}

t_relnotesoff() { notesland off; }

# The timeline lost the reason and the command for a missing light model.
t_relnotesnoseat() {
  notesland heavy
  jq -es 'any(.step == "relnotes" and .result == "failed" and
    (.reason | contains("No light model found") and contains("control relnotes")))' "$ST/cards.jsonl" >/dev/null ||
    fail "lost the seat error: $(st 'select(.step=="relnotes")')"
}

# A single-CLI project must not ask an absent Claude or reuse the heavy builder.
t_relnoteslight() {
  setup '[]'
  fx_in 'control=$(ctl) || exit 3
    modelcatalog() { printf -v "$1" "%s" "$catalog"; }
    catalog="{\"codex\":[]}"
    seat relnotes "$control" || exit 3
    catalog="{\"codex\":[\"gpt-heavy\",\"gpt-mini\"]}"
    seat relnotes "$control" || exit 4
    catalog="{\"opencode\":[\"opencode:small/large\",\"opencode:vendor/flash\"]}"
    seat relnotes "$control" || exit 5
    catalog="{\"codex\":[\"gpt-heavy\"]}"
    if seat relnotes "$control" 2>"$STUB/error"; then exit 6; fi
    grep -q "control relnotes" "$STUB/error"'
  [ "$RC" = 0 ] && jq -es '
    . == [{agent:"codex",model:"gpt-6-luna",effort:"low"},
          {agent:"codex",model:"gpt-mini",effort:"low"},
          {agent:"opencode",model:"opencode:vendor/flash",effort:"low"}]' "$T/$CASE/run.out" >/dev/null ||
    fail "notes did not select an installed light model: $(cat "$T/$CASE/run.out")"
}

# A notes-only model needs the same guard and price checks as other seats.
t_relnoteschecks() {
  . "$SRC/tests/helpers/agy.sh"
  agysetup '[]'
  loop control relnotes antigravity gem-1 >/dev/null || fail "could not set notes seat"
  fx_in '. "$CODE/lib/requires.sh" || exit 3
    req_need_node || exit 4
    # A notes-only CLI must stay out of loop startup.
    seats=$(seatseffective "$(ctl)" | cut -f1) || exit 8
    if grep -qx relnotes <<<"$seats"; then exit 8; fi
    (unset -f seat; req_need_node) || exit 5
    # A model only chosen for a seat or offered by a CLI asks for no price: it has run nothing.
    NOPRICE_CMD="jq .models > \"$STUB/priced\" && echo []"
    noprice || exit 6
    jq -e ". == []" "$STUB/priced"'
  [ "$RC" = 0 ] || fail "missing node, or a price asked for a model that never ran ($RC): $(cat "$T/$CASE/run.out")"
}

# Invalid settings must leave the project seat alone. Reset must not change the rule.
t_relnotescontrol() {
  setup '[]'
  local args argv
  loop control rules relnotes=on >/dev/null && loop control relnotes claude sample >/dev/null ||
    fail "notes rule or seat without effort refused"
  for args in 'rules relnotes=maybe' 'relnotes bogus sample' 'relnotes claude' 'relnotes claude -bad' 'relnotes claude sample bogus' 'relnotes default extra'; do
    read -ra argv <<<"$args"
    if loop control "${argv[@]}" >/dev/null 2>&1; then fail "accepted control $args"; fi
  done
  jq -e '.relnotes == {cli:"claude",model:"sample",effort:null}' "$ST/control.json" >/dev/null &&
    loop control relnotes default >/dev/null && jq -e '.relnotes == null and .rules.relnotes' "$ST/control.json" >/dev/null ||
    fail "invalid input changed the seat or reset lost the rule"
}

# Picked origins survive label changes. Older cards can have only the label or depth.
t_relnotesskip() {
  setup '[]'
  fx_in 'askmodel() { touch "$STUB/asked"; return 1; }
    checkskip() {
      extra="{}"
      cardnotesplan "$1" "$2" && [ "$extra" = "{}" ] && [ -z "$notesctl" ]
    }
    # Bug: a split issue lands only as its parts, so with no notes for a part its work had none at all.
    extra="{}"
    record cslice 0 picked ok "{\"origin\":\"split-slice\"}" &&
      cardnotesplan cslice "{\"title\":\"Part\",\"body\":\"\"}" && [ -n "$notesctl" ] && [ "$extra" != "{}" ] || exit 4
    record cfollowup 0 picked ok "{\"origin\":\"review-followup\"}" &&
      checkskip cfollowup "{\"title\":\"Part\",\"body\":\"\"}" || exit 3
    record c7 7 landed ok "{\"sha\":\"$(git -C "$MAIN" rev-parse HEAD)\"}" &&
      checkskip c7 "{\"title\":\"Fix\",\"body\":\"\",\"labels\":[{\"name\":\"$FOLLOWUP\"}]}" &&
      checkskip c7 "{\"title\":\"Fix\",\"body\":\"Follow-up depth: 2\"}"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/asked" ] && jq -es 'all(.step != "relnotes")' "$ST/cards.jsonl" >/dev/null ||
    fail "a split part has no notes, or a follow-up has them (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A failed sync normally exits record() and blocks the card. A notes error must let the caller finish landing.
t_relnotessync() {
  setup '[]'
  fx_in 'recappend() { RECERR="sync failed"; return 3; }
    record c7 7 relnotes failed "{\"reason\":\"No notes\"}" || echo "continued"'
  [ "$RC" = 0 ] && grep -q "cannot record c7 relnotes" "$T/$CASE/run.out" && grep -q continued "$T/$CASE/run.out" \
    || fail "notes sync error stopped the caller or went unreported: $(cat "$T/$CASE/run.out")"
}
