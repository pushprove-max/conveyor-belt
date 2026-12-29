#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases for Pick settings (lib/modelpick.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Pick for me lost both the usage in the reply and the spend of accepted and refused answers.
t_pickpressspend() {
  local out
  setup "[$(issue 7 2026-01-01 P2)]"
  loop control judge codex gpt-a medium >/dev/null || fail "could not set the judge"
  jq -cn '{builder, reviewer, judge} | map_values({model:"claude-opus-5-6", effort:"high", why:"fits"})' > "$STUB/codex-answer"
  out=$(loop control card 7 pick) && jq -e '.issue == 7 and .builder.why == "fits" and .usage.output == 7' <<<"$out" >/dev/null \
    || fail "Pick for me gave no choice with usage: $out"
  echo '{"builder":{"model":"bad model","why":"fits"}}' > "$STUB/codex-answer"
  out=$(loop control card 7 pick 2>&1) && fail "accepted a bad model: $out"
  [[ $out == *refused* ]] || fail "expected a refused seat: $out"
  recok "$ST/cards.jsonl" "Pick for me"
  fx_in 'pyview issue "$REPO" < "$ST/cards.jsonl"'
  [ "$RC" = 0 ] && jq -e 'map(.result) == ["ok","failed"] and all(.[]; .card == "seats-7" and .issue == 7 and .step == "seats" and .usage.output == 7)' "$T/$CASE/run.out" >/dev/null \
    || fail "missing seat spend: $(cat "$T/$CASE/run.out")"
  # A seat charge used to claim the issue forever and look like an open card on retry.
  out=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST")
  [ "$out" = 7 ] || fail "Pick for me took issue 7 out of the queue: $out"
  # A newer seat charge hid the sign-in block from Resume.
  fx_in 'record c7 7 picked ok "{\"time\":\"2025-01-01T00:00:00Z\"}" &&
    record c7 7 blocked blocked "{\"spent\":{\"step\":\"build\",\"start\":{\"signin\":true}}}"'
  [ "$RC" = 0 ] || fail "could not record the blocked card: $(cat "$T/$CASE/run.out")"
  out=$(loop control resume 2>&1) || fail "resume failed: $out"
  jq -se 'any(.card == "c7" and .step == "blocked")' "$ST/retried.jsonl" >/dev/null \
    || fail "resume did not retry the blocked card after Pick for me: $out"
}

# A retired Shadow pick used to pay for a judge call even though the card kept its seats.
t_pickshadow() {
  setup '[]'
  local out
  out=$(loop control rules pick=shadow 2>&1) && fail "control rules pick=shadow succeeded: $out"
  [[ $out == *pick=off*pick=on* ]] || fail "control rules pick=shadow did not name both choices: $out"
  echo '{"held":[7],"rules":{"pick":"shadow","split":"shadow"}}' > "$ST/control.json"
  fx_in 'c=$(ctl) && ctlput "$c" "$(jq -c ".held = []" <<<"$c")" release'
  [ "$RC" = 0 ] && jq -e '.rules.pick == "off" and .rules.split == "shadow"' "$ST/control.json" >/dev/null \
    && jq -e '.issue == 7' "$ST/holds-dropped.jsonl" >/dev/null \
    || fail "ctlput did not retire only the Shadow pick and log the dropped hold: $(cat "$T/$CASE/run.out")"
}

# A fifth small issue used to build on a challenger even when the judge picked another builder.
t_pickfifth() {
  setup "[$(issue 15 2026-01-01 | jq -c '.body = "Change src/a.js."')]"
  loop control rules pick=on >/dev/null || fail "control rules pick=on was refused"
  echo '{"clis":{"claude":["claude-opus-5-6","claude-haiku-5-5"]}}' > "$ST/clis.json" || fail "could not seed the builder models"
  ANSWER='{"builder":{"model":"claude-haiku-5-5","effort":"high"}}' fx_in 'pickcall() { PICKANS=$ANSWER; }
    SEATCARD=15 PICK="" PICKSEAT="" PICKSEATS=""
    modelpick c1-15 15
    echo "$PICK"
    seat builder'
  jq -es '.[0].group == "small code" and .[0].judged and (.[0] | has("trial") | not)
    and .[0].choice.model == "claude-haiku-5-5" and .[1].model == .[0].choice.model' "$T/$CASE/run.out" >/dev/null \
    || fail "issue 15 did not build on the judge's pick: $(cat "$T/$CASE/run.out")"
}

# Promotion must leave even an old record untouched. Only the next successful write retires its decisions.
t_pickretired() {
  setup '[]'
  local old='{"picks":{"small code":{"at":"t","decision":"promote"}},"pickBack":{"at":"t","reason":"cost"},"held":[7]}' out rc
  echo "$old" > "$ST/control.json"
  out=$(loop control pick "small code" promote 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "conveyor: the trials of Pick settings were removed; nothing changed" ] && [ "$(cat "$ST/control.json")" = "$old" ] \
    || fail "control pick small code promote returned $rc: $out, record: $(cat "$ST/control.json")"
  loop control pause >/dev/null && jq -e '.mode == "pause" and .held == [7] and (has("picks") or has("pickBack") | not)' "$ST/control.json" >/dev/null \
    || fail "control pause did not retire the decisions cleanly: $(cat "$ST/control.json")"
}

# A stale claim must disappear even when the engine starts with no cards to pick.
t_pickoldclaim() {
  setup '[]'
  echo c1-15 > "$ST/trial.card"
  # loop: only run takes the startup lock. Stop at its first status write, before any turn.
  fx_in 'sayself() { exit 0; }; run'
  [ "$RC" = 0 ] && [ ! -e "$ST/trial.card" ] || fail "startup left the trial claim (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught (#3917 E3): a card builder saved before this change with no cli field read .model from the catalogue
# instead of the builder object in jq, so modelpick recorded by: "auto" instead of "owner".
t_pickownerlegacy() {
  setup "[$(issue 15 2026-01-01 | jq -c '.body = "Change src/a.js."')]"
  loop control rules pick=on >/dev/null || fail "control rules pick=on was refused"
  jq '.cards["15"].builder = {"model":"claude-opus-5-5"}' "$ST/control.json" > "$ST/control.tmp" \
    && mv "$ST/control.tmp" "$ST/control.json"
  fx_in 'pickcall() { PICKANS="{\"builder\":{\"model\":\"claude-haiku-5-5\",\"effort\":\"low\"}}"; }
    SEATCARD=15 PICK="" PICKSEAT="" PICKSEATS=""
    modelpick c1-15 15
    echo "$PICK"'
  [ "$RC" = 0 ] && jq -e '.by == "owner"' "$T/$CASE/run.out" >/dev/null \
    || fail "legacy card builder without cli did not count as owner: $(cat "$T/$CASE/run.out")"
}
