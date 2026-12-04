#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the light judge (the control record's judgeLight, `control judge light`): the model that judges a
# review with no P0 finding of a change to no pipeline file, in place of the judge (judgelight(), lib/control.sh;
# lightok() and judged(), lib/review.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: the light judge judged a review with a P0 finding, or one of a change to a pipeline file (the cheaper model
# then rules on the riskiest findings), or never judged the rest (the setting did nothing). The stub reviewer is
# Codex's, so the judge is the first Claude model the pack allows the review (claude-opus-5-5, medium); the light judge
# is claude-sonnet-5-5 at low. Each review cites a.txt, the one file the stub build changes.
t_judgelightroute() {
  judging "[$(issue 7 2026-01-01),$(issue 8 2026-01-01),$(issue 9 2026-01-01)]"
  loop control judge light claude-sonnet-5-5 low >/dev/null || fail "control judge light claude-sonnet-5-5 low failed"
  printf '%s\n' 'F1 ACCEPT: harm: it breaks. Cost to every card: none' 'F2 ACCEPT: harm: it breaks. Cost to every card: none' > "$STUB/judge.1"
  cp "$STUB/judge.1" "$STUB/judge.2"; cp "$STUB/judge.1" "$STUB/judge.3"
  printf '%s\n' '[P1] a.txt:2 the count is off by one. Proof: x' '[P2] a.txt:2 the name is wrong. Proof: x' 'VERDICT: NO-GO' > "$STUB/review.low"
  printf '%s\n' '[P2] a.txt:2 the name is wrong. Proof: x' '[P0] a.txt:2 the rows are dropped. Proof: x' 'VERDICT: NO-GO' > "$STUB/review.p0"
  judgeone 7 "$STUB/review.low"
  [ "$(jf 7 '[.judge.model, .judge.effort] | join(" ")')" = "claude-sonnet-5-5 low" ] && [[ $(sed -n 1p "$STUB/judges") == *claude-sonnet-5-5* ]] \
    || fail "a review with P1 and P2 findings of a change to no pipeline file was not judged by the light judge: $(jf 7 .judge) args: $(sed -n 1p "$STUB/judges")"
  judgeone 8 "$STUB/review.p0"
  [ "$(jf 8 '[.judge.model, .judge.effort] | join(" ")')" = "claude-opus-5-5 medium" ] && [[ $(sed -n 2p "$STUB/judges") == *claude-opus-5-5* ]] \
    || fail "a review with a [P0] finding was not judged by the judge: $(jf 8 .judge) args: $(sed -n 2p "$STUB/judges")"
  tune '.pipelineFiles = ["a.txt"]'
  judgeone 9 "$STUB/review.low"
  [ "$(jf 9 '[.judge.model, .judge.effort] | join(" ")')" = "claude-opus-5-5 medium" ] && [[ $(sed -n 3p "$STUB/judges") == *claude-opus-5-5* ]] \
    || fail "a review of a change to a pipeline file (pipelineFiles [a.txt]) was not judged by the judge: $(jf 9 .judge) args: $(sed -n 3p "$STUB/judges")"
}

# Bugs: control judge light took a model the pack does not allow the review (the light judge could never run, and the
# owner was not told), or an effort its CLI does not take, or changed the record when it refused; default did not
# take it off. The record leaves it null at first, so no review runs on a light judge until the owner sets one.
t_judgelightset() {
  setup "[$(issue 7 2026-01-01)]"
  [ "$(loop control | jq -c .judgeLight)" = null ] || fail "a record that sets no light judge did not read judgeLight null"
  before=$(cksum < "$ST/control.json")
  out=$(loop control judge light m 2>&1); [ $? = 2 ] && [[ $out == *"m is not one of the models the pack's models.allowed"*"lets the judge run: it allows "* ]] \
    || fail "control judge light m (a builder model, not one allowed for the review) was not refused naming the allowed models: $out"
  out=$(loop control judge light claude-sonnet-5-5 nope 2>&1); [ $? = 2 ] && [[ $out == *"claude takes no effort nope"* ]] \
    || fail "control judge light claude-sonnet-5-5 nope (an effort Claude does not take) was not refused: $out"
  out=$(loop control judge light 2>&1); [ $? = 2 ] || fail "control judge light with no model was not refused: $out"
  [ "$(cksum < "$ST/control.json")" = "$before" ] || fail "a refused control judge light changed the record: $(cat "$ST/control.json")"
  [ "$(ctlrec judge light claude-sonnet-5-5 | jq -c .judgeLight)" = '{"model":"claude-sonnet-5-5"}' ] \
    || fail "control judge light claude-sonnet-5-5 was not stored: $(jq -c .judgeLight "$ST/control.json")"
  [ "$(ctlrec judge light default | jq -c .judgeLight)" = null ] || fail "control judge light default did not take the light judge off"
}

# Bug: the record's check (ctlcheck()) let a light judge of another shape than {model, effort} through (a CLI it
# never reads, no model, an effort that is no word), so judgelight() read a seat nobody set; a record that leaves it
# out reads null, so no review runs on a light judge.
t_judgelightcheck() {
  local CTL0 r v; CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/p; /^LANESMAX=/p; /^NOWMAX=/p; /^ctlcheck() {/,/^}/p' "$SRC/lib/control.sh")"
  [ "$(ctlcheck <<<'{}' | jq -c .judgeLight)" = null ] || fail "a record with no judgeLight does not read null: $(ctlcheck <<<'{}' | jq -c .judgeLight)"
  for v in '{"model":"j"}' '{"model":"j","effort":"low"}' '{"model":"j","effort":null}'; do
    r=$(jq -c --argjson v "$v" '.judgeLight = $v' <<<"$CTL0")
    [ "$(ctlcheck <<<"$r" | jq -c .judgeLight)" = "$v" ] || fail "ctlcheck refused or changed the light judge $v"
  done
  for v in '{"cli":"claude","model":"j"}' '{"effort":"low"}' '{"model":1}' '{"model":"j","effort":2}' '"j"' '[]'; do
    r=$(jq -c --argjson v "$v" '.judgeLight = $v' <<<"$CTL0")
    ! ctlcheck <<<"$r" >/dev/null 2>&1 || fail "ctlcheck accepted the light judge $v"
  done
}
