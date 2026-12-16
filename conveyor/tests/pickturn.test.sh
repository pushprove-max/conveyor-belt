#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the picks of one loop turn and the plan they share (PICKTURN, pick(), lib/pickplan.sh): what a turn
# plans again, what its commits pass over, and what the commit finds changed since the plan. pickplan.test.sh holds
# the plan's own cases. t_pickturnurgent and t_pickturnnow call pick() as turnpick() (lib/run.sh) calls it, a pick
# after another on one turn's folder, as turnpick() would need a card on the belt that waits on a retried issue, or
# the now list read again after a wake, to make the same calls; the other cases run the loop's pick turn
# (turnpick), the real caller.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppcards(), ppgh(), ppturn(), ppcount()

# In the turn's shell: each plan adds a line to plans (planstamp(), which every plan calls first).
PTPLANS='eval "$(declare -f planstamp | sed "1s/^planstamp /ptplanstamp /")"; planstamp() { [ "${PICKPASS:-}" != plan ] || echo plan >> "$T/$CASE/plans"; ptplanstamp "$@"; }'

# Bug it catches: a turn kept one plan, keyed on ONLY and the retried mode, so the urgent pick (ONLY of the card on the
# belt's issue, retried) and the pick below the cap threw each other's plan away and planned again at each pick. Here
# the two picks alternate twice on one turn's folder: 2 plans in all, one for each, and the picks below the cap take
# #7 and #8.
t_pickturnurgent() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  fx_in "$PTPLANS"'
    PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json")
    for p in 1 2; do echo "urgent: $(ONLY="[9]" pick retried "" "$i")"; echo "below: $(pick "" "" "$i" | cut -d " " -f 2)"; done; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(sed -n 's/^below: //p' <<<"$out" | tr '\n' ' ')" = '7 8 ' ] || fail "the picks below the cap did not take #7 and #8: $out"
  [ "$(wc -l < "$T/$CASE/plans")" = 2 ] || fail "an urgent pick and a pick below the cap, twice each on one turn, planned $(wc -l < "$T/$CASE/plans") times, not once each: $out"
}

# Bug it catches: a card a pick of the now list (NOWONLY, its own plan) took was not one the turn took on the shared
# plan, so that plan's commit counted it a failed candidate; after 3 it planned again, or after a wake (PLANONLY) it
# ended the turn's picks with a card still ready. Here the shared plan takes #7; then `control now` of #8, #9, #10 and three
# now picks take #8, #9 and #10; the next pick on the shared plan after a wake starts #11.
t_pickturnnow() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03), $(issue 10 2026-01-04), $(issue 11 2026-01-05)]"
  fx_in 'PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json")
    pick "" "" "$i" | cut -d " " -f 2
    for n in 8 9 10; do locked control now "$n" > /dev/null || echo "control now $n refused"; done
    for p in 1 2 3; do NOWONLY=1 pick "" "" "$i" | cut -d " " -f 2; done
    PLANONLY=1 pick "" "" "$i" | cut -d " " -f 2; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(grep -x '[0-9][0-9]*' <<<"$out" | tr '\n' ' ')" = '7 8 9 10 11 ' ] \
    || fail "after the now picks took #8, #9 and #10, the turn's shared plan did not start #11: $out"
}

# Bug it catches: the commit on a kept plan took its queue in the plan's order, so a `control order` given during the
# turn was not seen and the turn started the issue the owner put second. Here `control order 8 7` runs during the
# plan's GitHub read: #7 is not started, and the pick plans again (a second read).
t_pickturnorder() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control order 8 7 > /dev/null; echo "order: $?"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^order: 0$' <<<"$out" || fail "control order 8 7 during the plan failed: $out"
  [ "$(ppcount 7)" = 0 ] && [ "$(cat "$STUB/ghreads")" = 2 ] \
    || fail "the commit started #7 in the order the plan read, after control order 8 7, or did not plan again (GitHub read $(cat "$STUB/ghreads") times): started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches: the empty-queue look in the commit (pickempty(), TCPROBE) counted a card with no GitHub issue that
# the commit's check refused (held since the plan) as ready, so the turn ended `none`, not `empty`. Here no issue is
# open, cF waits on other/repo#5 and cA is ready at the plan; `control hold cA` runs during the plan's GitHub read:
# nothing is started and the turn says empty.
t_pickturnprobe() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn '. "$SRC/lib/testcardact.sh" && testcardact hold cA > /dev/null 2>&1; echo "hold: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^hold: 0$' <<<"$out" || fail "the hold of cA during the plan failed: $out"
  [ ! -e "$T/$CASE/started" ] && grep -qx 'why: empty' <<<"$out" \
    || fail "with cA held during the plan and nothing else ready, the turn did not end empty: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches: the commit's check refuses every candidate once a rule changed since the plan (planctl()), and the
# empty-queue look counted each one so refused as not ready, so a turn whose card was still ready ended `empty`, not
# `none`. t_pickturnprobe's cards, with `control rules P2=off` (no label of cA's) during the plan's GitHub read: the
# turn does not end empty.
t_pickturnrules() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control rules P2=off > /dev/null; echo "rules: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^rules: 0$' <<<"$out" || fail "control rules P2=off during the plan failed: $out"
  grep -q '^why: ' <<<"$out" && ! grep -qx 'why: empty' <<<"$out" \
    || fail "with cA still ready after control rules P2=off during the plan, the turn ended empty (or gave no why): $out"
}

# Self-heals entry he8fafa0ea610. Bug it catches: pickempty() returned false on any rule change since the plan before
# checking whether the plan had a ready candidate to reject, so a genuinely empty queue (no open issues, only waiting
# cF) reported `none` instead of `empty` after `control rules P2=off`.
t_pickturnrulesempty() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control rules P2=off > /dev/null; echo "rules: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^rules: 0$' <<<"$out" || fail "control rules P2=off during the plan failed: $out"
  grep -qx 'why: empty' <<<"$out" \
    || fail "with no ready candidate in the plan and control rules P2=off during the plan, the turn did not end empty: $out"
}

# Bug it catches (#3119): the commit compared a review follow-up's split parts by their entries alone, and `retry` of
# a part blocked twice moves its card's lines out and leaves its entry as it was, so the part was ready again and the
# follow-up started beside it. Here part cP of #7 (card $a, blocked, given back once before) and follow-up cU of #7 are
# in the plan; `retry $a` runs during the plan's GitHub read: no card of cU is picked.
t_pickturnpart() {
  local a=c20261101T000000-main-0 out
  setup '[]'
  printf '%s\n' '[{"number": 7, "body": "Fix it.\n"}]' > "$STUB/closed-issues.json" && mkdir -p "$ST/testactions" && jq -n --arg a "$a" '{cards: [
    {id: "cF", title: "f", body: "Depends on: other/repo#5", time: "2026-11-01T00:00:00Z", card: null, label: "Card"},
    {id: "cP", title: "p", body: "Do p.", time: "2026-11-01T00:00:01Z", card: $a, was: ["c20261031T000000-main-0"], label: "Split part of #7"},
    {id: "cU", title: "u", body: "Fix u.", time: "2026-11-01T00:00:02Z", card: null, label: "Review follow-up of #7", parent: 7}]}' > "$ST/testactions/cards.json" \
    && jq -cn --arg a "$a" '{card: $a, issue: 0, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
      | (. + {step: "picked", reason: "", title: "p", noIssue: "Split part of #7", entry: "cP"}), (. + {step: "blocked", reason: "the build failed"})' >> "$ST/cards.jsonl" \
    || fail "the record of the cards with no GitHub issue, #7's body or part cP's lines were not written"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'lockedfor "a retry" retry '"$a"' > /dev/null 2>&1; echo "retry: $?"'
  out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^retry: 0$' <<<"$out" && grep -qF "\"card\":\"$a\"" "$ST/retried.jsonl" || fail "the retry of part cP's card during the plan failed: $out"
  [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cU")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cU, a review follow-up of #7, was picked though its split part cP was given back during the plan: started $(cat "$T/$CASE/started" 2>&1): $out"
}
