# SPDX-License-Identifier: Apache-2.0
# Case helpers from needsask.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# nainit <issue>...: the ledger in the case's folder, and the blocked card c0-<issue> of each, its patch kept in
# kept/c0-<issue>/ (a.txt gets the line two), as the engine blocks a card whose work it keeps.
nainit() {
  local n; export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl; mkdir -p "$ST"
  for n; do
    mkdir -p "$ST/kept/c0-$n" && echo two >> "$R/a.txt" && git -C "$R" diff > "$ST/kept/c0-$n/c0-$n.patch" && git -C "$R" reset -q --hard || fail "the kept patch of c0-$n"
    landed "$n" | jq -c --arg k "kept/c0-$n" '(.step = "picked"), (.step = "blocked" | .result = "blocked" | .reason = "build: it failed" | .kept = $k)' >> "$ST/cards.jsonl"
  done
}
# nask: one pass of needsask(); its output is in run.out.
nask() { fx_in needsask; [ "$RC" = 0 ] || fail "needsask exited $RC: $(cat "$T/$CASE/run.out")"; }
# nadec <card>: the ledger's latest snapshot of the card's decision, as one JSON line.
nadec() { jq -cs --arg id "blocked-$1" 'map(select(.id == $id)) | last // empty' "$CONVEYOR_LEDGER" 2>/dev/null; }

# mmain <issue>...: the nightly whole test's record naming each issue as filed for a failing case ("case <issue>"), the
# control record holding each one with issue 8 first in `order` (the owner's earlier pick), every issue open on GitHub, and the
# ledger in the case's folder.
mmain() {
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl; mkdir -p "$ST"
  jq -cn --args '{sha: "abc", filed: [$ARGS.positional[] | {issue: tonumber, cases: ["x.test.sh: case \(.)"]}]}' "$@" > "$ST/maintest.json" || fail "the whole test's record could not be made"
  echo OPEN > "$STUB/state" # GitHub's state of every issue (the gh stub); a case closes one with state.<issue>
  loop control hold "$@" > /dev/null && loop control order 8 > /dev/null || fail "the held issues or the order could not be set"
}
# nmain: one pass of needsmain(); its output is in run.out.
nmain() { fx_in needsmain; [ "$RC" = 0 ] || fail "needsmain exited $RC: $(cat "$T/$CASE/run.out")"; }
# mdec <issue>: the ledger's latest snapshot of the issue's decision, as one JSON line.
mdec() { jq -cs --arg id "mainred-$1" 'map(select(.id == $id)) | last // empty' "$CONVEYOR_LEDGER" 2>/dev/null; }
# manswer <issue> <answer> [--by owner]: an answer that names no one, as `auto decide` records it; with --by owner, as
# the Board records the owner's.
manswer() { bash "$SRC/../.claude/scripts/decision.sh" answer "mainred-$1" "$2" "${@:3}" > /dev/null || fail "the answer $2 to mainred-$1 was not recorded"; }

# naauto <on|narrow>: auto turned on in the case's state folder, with an empty ruling log of the case's unless one is
# written; AUTOLOG is its log. najob: one run of the loop's job beside the cards (needsjob()), as the serving loop runs it.
naauto() {
  export CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl; touch "$CONVEYOR_RULING_LOG"
  loop auto "$1" > "$T/$CASE/auto.out" 2>&1 && AUTOLOG=$(jq -r .log "$ST/auto/mode.json") || fail "auto $1 failed: $(cat "$T/$CASE/auto.out")"
}
najob() { fx_in needsjob; [ "$RC" = 0 ] || fail "needsjob exited $RC: $(cat "$T/$CASE/run.out")"; }
# naretried <card>: 0 when the card was given back, as `retry` does.
naretried() { [ "$(jq -r --arg c "$1" 'select(.card == $c and .step == "blocked") | .retriedAt != null' "$ST/retried.jsonl" 2>/dev/null)" = true ]; }

# nareview: the case's blocked card (nainit) blocked by its review instead, as card.sh words that block; auto on, with
# the standing kind review-retry on in the pack.
nareview() {
  jq -c 'if .step == "blocked" then .reason = "the fix for [P1] a.txt:1 drops the line did not hold after 3 rounds" else . end' "$ST/cards.jsonl" > "$T/$CASE/cards.new" \
    && mv "$T/$CASE/cards.new" "$ST/cards.jsonl" || fail "the card's reason"
  tune '.auto.standing = ["review-retry"]'; naauto on
}

# naback <id>: the ledger's rows of the decision get an asking time long before the case: decision.sh's times are whole
# seconds, and a decision asked again in the second of its first asking keeps that time, so a case could not tell them apart.
naback() { jq -c --arg id "$1" 'if .id == $id then .askedAt = "2026-01-01T00:00:00Z" else . end' "$CONVEYOR_LEDGER" > "$T/$CASE/led.new" \
  && mv "$T/$CASE/led.new" "$CONVEYOR_LEDGER" || fail "the asking time of $1 was not set back"; }

# narecard <card> <issue> <finding> [<reason>]: the card the last retry of <issue> started, blocked by its review on
# <finding> (the fix did not hold after one round), or for <reason> when given, its work kept as the first card's.
narecard() {
  mkdir -p "$ST/kept/$1" && cp "$ST/kept/c0-$2/c0-$2.patch" "$ST/kept/$1/$1.patch" || fail "the kept patch of $1"
  landed "$2" | jq -c --arg c "$1" --arg f "$3" --arg r "${4:-}" '.card = $c | (.step = "picked"), (.step = "blocked" | .result = "blocked"
    | .reason = (if $r == "" then "the fix for \($f) did not hold after 1 round" else $r end) | .kept = "kept/\($c)")' >> "$ST/cards.jsonl"
}
