#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a loop turn's plan (PICKTURN, pick(), lib/pickplan.sh) across the retried mode, and what its commit
# finds changed since the plan. t_pickturnleft calls pick() as turnpick() (lib/run.sh) calls it once `left` is 0, a
# pick and then `pick retried` on one turn's folder, as turnpick() would need a foreground `run <n>` to reach its last
# card to make the same calls; t_pickturnended runs the loop's pick turn (turnpick), the real caller.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppgh(), ppturn()

# Bug it catches: the turn's plan was kept by the retried mode too, so `run <n>` at its last card (left 0: turnpick()
# then asks `pick retried`) threw the plan away and planned again with no failed check and no wake. Here #9 was given
# back (retried): the pick takes #7, then `pick retried` on the same turn takes #9, never #8, and the turn holds one
# plan, the one made for "" (its mode file).
t_pickturnleft() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  jq -cn '{card: "c20261031T000000-main-9", issue: 9, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#9's retried lines were not written"
  fx_in 'PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json")
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"; echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"
    for p in "$PICKTURN"/plan.*; do echo "plan mode: [$(cat "$p/mode" 2>&1)]"; done; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 9 true' <<<"$out" || fail "the pick did not take #7, then the retried pick #9: $out"
  [ "$(grep -c '^plan mode: ' <<<"$out")" = 1 ] && grep -qx 'plan mode: \[\]' <<<"$out" \
    || fail "a pick and then a retried pick on one turn did not share the one plan made for \"\" (planned again): $out"
}

# Bug it catches: with the lanes on, the retried pick's commit on the plan made for "" read the lanes' kinds of that
# plan (lanequeue()), which planget() refused for the other mode, so `run <n>` at its last card planned again with no
# failed check and no wake. t_pickturnleft's queue with cap 3 and lanes issue, issue, test: the pick
# takes #7, the retried pick #9 with no word of a plan made again, and the turn holds the one plan made for "".
t_pickturnlanes() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  jq -cn '{card: "c20261031T000000-main-9", issue: 9, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#9's retried lines were not written"
  fx_in 'locked control cap 3 > /dev/null && locked control lanes '"'"'[["issue"],["issue"],["test"]]'"'"' > /dev/null || echo "control refused"
    PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json"); export LANESHELD="[]"
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"; echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"
    for p in "$PICKTURN"/plan.*; do echo "plan mode: [$(cat "$p/mode" 2>&1)]"; done; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  ! grep -q 'control refused' <<<"$out" || fail "control cap 3 or control lanes was refused: $out"
  grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 9 true' <<<"$out" || fail "with lanes, the pick did not take #7, then the retried pick #9: $out"
  ! grep -q 'plans again' <<<"$out" && [ "$(grep -c '^plan mode: ' <<<"$out")" = 1 ] && grep -qx 'plan mode: \[\]' <<<"$out" \
    || fail "with lanes, a pick and then a retried pick on one turn did not share the one plan made for \"\" (planned again): $out"
}

# Bug it catches: the commit compared a review follow-up's split parts' cards by their lines in the card records alone,
# and `retry` of a part whose lines the archive moved to the ended list moves them to the retried file: none in the
# card records before and after, so the part was ready again and the follow-up started beside it. Here part cP of #7
# (card $a, blocked, given back once before, its lines in the ended list) and follow-up cU of #7 are in the plan;
# `retry $a` runs during the plan's GitHub read: no card of cU is picked.
t_pickturnended() {
  local a=c20261101T000000-main-0 out
  setup '[]'
  printf 'Fix it.\n' > "$STUB/body.7" && mkdir -p "$ST/testactions" && jq -n --arg a "$a" '{cards: [
    {id: "cF", title: "f", body: "Depends on: other/repo#5", time: "2026-11-01T00:00:00Z", card: null, label: "Card"},
    {id: "cP", title: "p", body: "Do p.", time: "2026-11-01T00:00:01Z", card: $a, was: ["c20261031T000000-main-0"], label: "Split part of #7"},
    {id: "cU", title: "u", body: "Fix u.", time: "2026-11-01T00:00:02Z", card: null, label: "Review follow-up of #7", parent: 7}]}' > "$ST/testactions/cards.json" \
    && jq -cn --arg a "$a" '{card: $a, issue: 0, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
      | (. + {step: "picked", reason: "", title: "p", noIssue: "Split part of #7", entry: "cP"}), (. + {step: "blocked", reason: "the build failed"})' > "$T/$CASE.ended" \
    || fail "the record of the cards with no GitHub issue, #7's body or part cP's lines were not written"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'lockedfor "a retry" retry '"$a"' > /dev/null 2>&1; echo "retry: $?"' 'mkdir -p "${ENDED%/*}" && cp "$T/$CASE.ended" "$ENDED"'
  out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^retry: 0$' <<<"$out" && grep -qF "\"card\":\"$a\"" "$ST/retried.jsonl" && ! grep -qF "\"card\":\"$a\"" "$ST/cards.jsonl" \
    || fail "the retry of part cP's archived card during the plan failed: $out"
  [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cU")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cU, a review follow-up of #7, was picked though its archived split part cP was given back during the plan: started $(cat "$T/$CASE/started" 2>&1): $out"
}
