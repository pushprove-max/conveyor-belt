#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine (42), each by a direct call of the function that had the fault,
# or by the command that runs it: the retry of a split part whose entry is gone (partrestore(), lib/partwait.sh;
# commands/retry.sh), the parent lines of no review follow-up (parentlines()), the give-back of a part whose sibling
# landed off main (partfree()) and a NO-GO of an ALREADY-DONE line with no finding (nochange(), lib/followups.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry hd3b83c4903e4. Bug it catches: the retry of a split part whose entry is gone, whose split line keeps
# no labels and whose umbrella #5 is closed (not in the open issues), asked GitHub for #5's labels while it held the
# records' lock, which every card record write waits on. The stub's label read notes whether that lock is free; the
# entry still comes back with #5's area label.
t_heals42labelslock() {
  local c=c20261128T000100-r-0 e=c20261128T000000-r-0
  setup '[]'; tune '.labels.areaPrefix = "area:"'
  echo '[{"number": 5, "labels": [{"name": "area:engine"}]}]' > "$STUB/closed-issues.json"
  # shellcheck disable=SC2016 # expanded in the stub's shell
  printf '%s\n' 'if flock -n "$ST/cards.jsonl" true; then echo free; else echo held; fi >> "$STUB/labels-lock"' > "$STUB/labels-cmd"
  jq -cn --arg e "$e" '{card: "c5-5", issue: 5, step: "split", time: "2026-11-28T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "",
    split: {hash: "h", mode: "on", size: {areas: 1, chars: 1, doneWhen: 1, files: 1}, verdict: "split", why: "big", cards: [$e],
      slices: [{title: "s1", doneWhen: ["d1"], covers: [1], dependsOn: []}]}}' >> "$ST/cards.jsonl"
  jq -cn --arg c "$c" --arg e "$e" '{card: $c, issue: 0, time: "2026-11-28T00:01:00Z", tokens: {claude: 0, codex: 0}, sha: "", repo: "r"} as $b
    | ($b + {step: "picked", result: "ok", reason: "", title: "s1", noIssue: "Split part of #5", entry: $e}), ($b + {step: "blocked", result: "fail", reason: "build: it failed"})' > "$ST/retried.jsonl"
  loop retry "$c" > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$(cat "$STUB/labels-lock" 2>&1)" = free ] \
    || fail "retry $c asked GitHub for the labels of closed #5 with the records' lock held (lock: $(cat "$STUB/labels-lock" 2>&1); exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && jq -e --arg c "$c" 'any(.cards[]; .card == $c and (.labels | index("area:engine")))' "$ST/testactions/cards.json" > /dev/null \
    || fail "retry $c did not put the part's entry back with #5's label area:engine (exit $RC): $(cat "$T/$CASE/run.out" "$ST/testactions/cards.json" 2>&1)"
}

# Self-heals entry hc0a31501b04e. Bug it catches: with no review follow-up in the record, parentlines() still started
# jq over the open issues to find the parents not among them, and once more for the answer: work on every pick.
t_heals42parentsnone() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq() { [[ "$*" != *"\$ps"* ]] || echo "jq over ps" >> "$STUB/jqps"; command jq "$@"; }
    parentlines "[{\"id\": \"e1\", \"label\": \"Tests page: a.test.sh\"}]" "$(cat "$STUB/issues.json")" ""'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '{}' ] && [ ! -e "$STUB/jqps" ] \
    || fail "parentlines with no review follow-up started jq over the parents ($(cat "$STUB/jqps" 2>&1)), or did not print {} (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hb1041b7b543f. Bug it catches: partfree() gave back split part B, blocked waiting on its sibling A,
# once A had a landed line, though main does not hold A's commit (push off, defaultBranch from before the landing), so
# the pick then kept B waiting on A anyway. B stays blocked and is not read as given back.
t_heals42offmain() {
  local a=c20261128T000100-r-0 b=c20261128T000200-r-0
  setup '[]'
  jq -cn --arg a "$a" --arg b "$b" '[{id: $a, card: $a, label: "Split part of #5"}, {id: $b, card: $b, label: "Split part of #5"}]' > "$STUB/rec"
  # A's commit is one main does not hold (offlanded(), lib/lane.sh).
  jq -cn --arg a "$a" --arg b "$b" '{issue: 0, time: "2026-11-28T00:03:00Z", tokens: {claude: 0, codex: 0}, result: "ok", reason: ""} as $x
    | ($x + {card: $a, step: "landed", sha: "0123456789abcdef0123456789abcdef01234567"}), ($x + {card: $b, step: "blocked", sha: "", waitsOn: $a})' > "$STUB/lines"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && partfree "$(cat "$STUB/rec")" "$(cat "$STUB/lines")" look | jq -r "select(.step == \"blocked\") | .card"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "$b" ] \
    || fail "partfree read B ($b) as given back once its sibling A landed at a commit main does not hold (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h17b1a2933153. Bug it catches: the review of an ALREADY-DONE line said only `VERDICT: NO-GO`, with
# no finding, and nochange() still started the rebuild (alreadyfix(), cardbuild()) with nothing to fix, as the normal
# review blocks such a NO-GO (lib/card.sh). The card is blocked, and no build starts.
t_heals42nofinding() {
  local wt
  setup "[$(issue 7 2026-01-01)]"
  wt=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$wt" HEAD && echo '{"type":"result","result":"ALREADY-DONE: main does it"}' > "$wt.out" \
    || fail "card c7's worktree could not be made"
  jq -cn '{card: "c7", issue: 7, step: "picked", time: "2026-11-28T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'reviewed() { echo "VERDICT: NO-GO" > "$1.review"; echo "{}"; }; cardbuild() { echo built > "$STUB/built"; }
    nochange c7 7 "$CONVEYOR_CARDS/c7" brief'
  [ ! -e "$STUB/built" ] && [ "$(st 'select(.card == "c7" and .step == "blocked") | .card')" = c7 ] \
    || fail "nochange with a NO-GO of no finding started a rebuild ($(cat "$STUB/built" 2>&1)) or did not block c7 (exit $RC): $(cat "$T/$CASE/run.out"): $(st 'select(.card == "c7") | .step' | tr '\n' ' ')"
}
