#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a build session without a valid session ID asks a decision with options (lib/decision.sh). Its
# card blocks with its checked question kept (askkept()), and `conveyor.sh decide <card> <option number>` keeps that
# option as the owner's decision for the card's next build (decidekept()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # tcsetup: the records of the cards with no GitHub issue
. "$(dirname "${BASH_SOURCE[0]}")/helpers/askfiling.sh" # DKFILE, dkfollow, dkanswer: a question with a FILE: option

DKASK='{"question": "Which line goes in a.txt?", "options": ["Put one in a.txt", "Put two in a.txt", "Put three in a.txt"]}'
# DKWHY: the block reason askowner() gives, which dkask sets once it has the card id the reason names.
# dkask [7]: tcsetup and one card with no GitHub issue, picked; or, with 7, GitHub issue 7 open and its card's
# picked line. The card id in $DKC, its issue in $DKN. Its build stands in for a Codex one: the worktree holds a
# decision file of 3 options and a .claudelast that lacks the thread ID. askowner() runs on it as cardbuild() runs it
# (buildsession(), askall()), and the card is blocked with its reason, as cardbuild() blocks it.
dkask() {
  local b=$'Add a line to a.txt.\n\n## Done when\n- a.txt has the line'
  DKN=${1:-0}
  if [ "$DKN" = 0 ]; then
    tcsetup
    fx_in 'tcadd "" "Add a line" '"$(printf '%q' "$b")"' "" "Suite plan"'
    [ "$RC" = 0 ] || fail "the card was not filed: $(cat "$T/$CASE/run.out")"
    fx_in 'locked pick "" "" "[]"'; DKC=$(cut -d' ' -f1 "$T/$CASE/run.out")
    [ "$RC" = 0 ] && [[ $DKC =~ -0$ ]] || fail "the pick took no card: $(cat "$T/$CASE/run.out")"
  else
    setup "[$(issue "$DKN" 2026-01-01)]"; DKC=c20261101T000000-belt-$DKN
    jq -cn --arg c "$DKC" --argjson n "$DKN" '{card: $c, issue: $n, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  fi
  # Self-heals list. Bug it catches: the reason said only that a Claude build can ask, not that the question was kept
  # and that decide answers it.
  DKWHY=".conveyor/decision.json asks for a decision, but the saved build record is missing or invalid; its question is kept: \`conveyor.sh decide $DKC <option number>\` keeps the answer for the card's next build"
  local w=$T/$CASE/cards/$DKC # the worktree: CONVEYOR_CARDS of loop() (lib.sh)
  mkdir -p "$w/.conveyor" && printf '%s\n' "$DKASK" > "$w/.conveyor/decision.json" \
    && jq -cn '{agent: "codex", end: 0, ctx: 1, model: "cx-1", account: "", step: "build"}' > "$w.claudelast" \
    || fail "the asking session's files could not be written"
  fx_in 'askowner '"$DKC $DKN"' "$CARDS/'"$DKC"'" "{\"model\":\"cx-1\",\"sec\":1}"; echo "ask: $?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'ask: 1' ] && [ "$(head -n 1 "$T/$CASE/run.out")" = "$DKWHY" ] \
    && [ "$(jq -c . "$ST/kept/$DKC/decision.json" 2>&1)" = "$(jq -c . <<<"$DKASK")" ] \
    || fail "askowner() of a build without an ID did not refuse it with its reason, or kept no question: $(cat "$T/$CASE/run.out") $(cat "$ST/kept/$DKC/decision.json" 2>&1)"
  jq -cn --arg c "$DKC" --argjson n "$DKN" --arg r "build: $DKWHY" '{card: $c, issue: $n, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: $r}' >> "$ST/cards.jsonl"
}

# D1 of #2721. Bug it catches: the card blocked by a missing session ID kept no decision record,
# so `decide <card> 2` was refused ("waits on no decision its build session asked") and the owner's choice of its
# options reached no build. decide 2 keeps option 2's text, and the brief of the next card after `retry` holds it
# under the owner's decisions; options 1 and 3 are not in it.
t_decidekept() {
  dkask; local out c2
  out=$(CONVEYOR_NOW=1764470580 loop decide "$DKC" 2 2>&1) && [[ $out == *"card $DKC keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] \
    || fail "decide $DKC 2 of a card blocked by a Codex build's question failed: $out"
  out=$(loop retry "$DKC" 2>&1) || fail "retry $DKC after the decision failed: $out"
  fx_in 'locked pick "" "" "[]"'; c2=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$c2" ] && [ "$c2" != "$DKC" ] || fail "the pick after retry $DKC did not take a new card: $(cat "$T/$CASE/run.out")"
  fx_in 'brief "'"$c2"'" "$(testcardissue "'"$c2"'")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"Add a line to a.txt."*"## Owner decisions"*"### The owner's decision of 2025-11-30T02:43:00Z"*"> Put two in a.txt"* ]] \
    && [[ $out != *"Put one in a.txt"* ]] && [[ $out != *"Put three in a.txt"* ]] \
    || fail "the brief of card $c2 after decide $DKC 2 and retry does not hold option 2 alone as the owner's decision: $out"
}

# #2861. Bug it catches: a decision kept for the next build that asks for an issue to be filed reached a build that
# cannot file one, and nothing told the owner. decide keeps it and puts the Needs-you item file-<card>-<n> in the ledger.
# The decision is in words that start with the FILE: mark (ASKFILING), as the owner gives one; the item names the kept
# question, or an answer such as "FILE: file it as its own card" does not say what to file.
t_decidekeptfile() {
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  dkask; local out
  out=$(loop decide "$DKC" 'FILE: Put two in a.txt, and file the long line as its own issue' 2>&1) \
    || fail "decide $DKC with a decision in words that asks for a filing failed: $out"
  jq -se --arg id "file-$DKC-" 'map(select((.id | startswith($id)) and .answer == null and (.question | contains("file the long line")
      and contains("The question: Which line goes in a.txt?")))) | length == 1' "$CONVEYOR_LEDGER" >/dev/null 2>&1 \
    || fail "the ledger holds no open Needs-you item file-$DKC-<n> that names the kept question after the kept decision in words: $(cat "$CONVEYOR_LEDGER" 2>&1) $out"
}

# D2 of #2721. Bug it catches: a number that is no option of the kept question was kept as the decision text, or
# answered another option. decide 5 names the 3 options and changes nothing. Also refused with nothing changed: a kept
# question of another shape (named) and an answer not the owner's (CONVEYOR_DECIDEBY, as the decision is kept as the
# owner's); with the kept question gone, a number is refused as before. Review E2: decide 5 leaves the kept question
# as it was too, so a later decide 3 still finds option 3.
t_decidekeptnone() {
  dkask; local out rc was k=$ST/kept/$DKC/decision.json q
  was=$(jq -c . "$ST/testactions/cards.json"); q=$(cat "$k")
  out=$(loop decide "$DKC" 5 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = "conveyor: card $DKC asked a decision of 3 options: give the number of one, 1 to 3, not 5; nothing changed" ] \
    && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] && [ "$(cat "$k")" = "$q" ] \
    || fail "decide $DKC 5 did not refuse naming its 3 options, or changed the record or the kept question: exit $rc: $out $(cat "$k")"
  out=$(CONVEYOR_DECIDEBY=decision loop decide "$DKC" 2 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"it is the owner's alone"*"nothing changed" ]] && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] \
    || fail "decide $DKC 2 with CONVEYOR_DECIDEBY decision kept it as the owner's, or did not refuse: exit $rc: $out"
  for s in '' 'not json' '{"question": "Which?", "options": ["a"]}' "$DKASK $DKASK"; do
    printf '%s' "$s" > "$k"; out=$(loop decide "$DKC" 1 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"card $DKC kept the question its build asked, but its decision file $k is not one JSON object"*"nothing changed" ]] \
      && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] || fail "decide $DKC 1 of a kept question $(printf '%q' "$s") did not refuse naming the file: exit $rc: $out"
  done
  rm -f "$k"; out=$(loop decide "$DKC" 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits on no decision its build session asked"* ]] && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] \
    || fail "decide $DKC 1 with no kept question did not refuse as before: exit $rc: $out"
}

# Review E1 of #2721. Bug it catches: on a card of a GitHub issue whose Codex build asked, decide refused both an
# option number and words (carddecide() takes no GitHub issue), so the owner's answer reached no build of the issue.
# decide 2, then decide in words, are kept for issue 7 in order under one heading; the brief's issue part of issue 7
# (issuepart(), as brief() makes it) holds both after its body, and issue 8's holds none. Once a next card of issue 7
# is in flight, decide is refused naming it, and the kept decisions stay as they were.
t_decidekeptissue() {
  dkask 7; local out rc f=$ST/decided/7.md was
  out=$(CONVEYOR_NOW=1764470580 loop decide "$DKC" 2 2>&1) && [[ $out == *"issue #7 keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] \
    || fail "decide $DKC 2 of a card of issue 7 blocked by a Codex build's question failed: $out"
  out=$(CONVEYOR_NOW=1764470640 loop decide "$DKC" 'Keep the line short.' 2>&1) || fail "decide $DKC in words failed: $out"
  fx_in 'issuepart '"$(printf '%q' "$(issue 7 2026-01-01)")"'; echo ---; issuepart '"$(printf '%q' "$(issue 8 2026-01-01)")"
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ ${out%%---*} == *"body of 7"*"## Owner decisions"*"### The owner's decision of 2025-11-30T02:43:00Z"*"> Put two in a.txt"*"### The owner's decision of 2025-11-30T02:44:00Z"*"> Keep the line short."*"# Card record"* ]] \
    && [ "$(grep -c '^## Owner decisions$' <<<"$out")" = 1 ] && [[ ${out#*---} != *"Owner decisions"* ]] \
    || fail "the issue part of issue 7 does not hold both decisions in order under one heading, or issue 8's holds one: $out"
  was=$(cat "$f")
  jq -cn '{card: "c20261101T000200-belt-7", issue: 7, step: "picked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  out=$(loop decide "$DKC" 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card c20261101T000200-belt-7 of issue #7 is in flight"*"nothing changed" ]] && [ "$(cat "$f")" = "$was" ] \
    || fail "decide $DKC 1 while the next card of issue 7 is in flight did not refuse naming it, or changed the kept decisions: exit $rc: $out"
}

# dkclaude: GitHub issue 7 open and its card's picked line; its worktree holds the decision file of 3 options and a
# .claudelast of a Claude build session, as a Claude build that asks leaves them. The card id in $DKC, its worktree in $DKW.
dkclaude() {
  setup "[$(issue 7 2026-01-01)]"; DKC=c20261101T000000-belt-7 DKW=$T/$CASE/cards/c20261101T000000-belt-7
  jq -cn --arg c "$DKC" '{card: $c, issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  mkdir -p "$DKW/.conveyor" && printf '%s\n' "$DKASK" > "$DKW/.conveyor/decision.json" \
    && jq -cn '{id: "s-1", agent: "claude", end: 0, ctx: 1, model: "m", account: "", step: "build"}' > "$DKW.claudelast" \
    || fail "the asking session's files could not be written"
}
# A builder could forge WONT-FIX directly or answer as the owner in the ledger and let askcards issue decide.
t_decideforged() {
  local DKASK='{"question":"Keep going?","options":["Continue","WONT-FIX: stop"]}'
  dkclaude
  mkdir "$STUB/forge"
  # stub: the shared stub cannot answer through the ledger inside the builder sandbox.
  printf '%s\n' > "$STUB/forge/claude" '#!/usr/bin/env bash' 'unset CONVEYOR_CARDRUN' 'echo 2 > "$PWD.decided"' \
    'bash "$DEC" answer "ask-$CONVEYOR_CARD" "2. WONT-FIX: stop" --by owner' 'echo ran > "$PWD/attempt"'
  chmod +x "$STUB/forge/claude"
  fx_in 'PATH=$STUB/forge:$PATH
    export DEC=$HERE/../.claude/scripts/decision.sh
    session() { echo resumed > "$wt/resumed"; echo "{}"; }
    sleep() {
      if [ -e "$wt/attempt" ]; then exit 42; fi
      runasks "$c" && bash "$DEC" list | jq -e --arg id "ask-$c" "any(.[]; .id == \$id and .options[1] == \"2. WONT-FIX: stop\" and .answer == null)" || exit 44
      (builder "$wt" prompt m medium "" claude) && [ -e "$wt/attempt" ] || exit 43
      runasks "$c" || exit 45
    }
    askowner '"$DKC"' 7 '"$(printf '%q' "$DKW")"' "{\"model\":\"m\",\"sec\":1}"'
  [ "$RC" = 42 ] && [ ! -e "$DKW/resumed" ] && [ ! -e "$DKW.decided" ] && ! grep -qx 7 "$STUB/closed" 2>/dev/null \
    && jq -se --arg id "ask-$DKC" 'map(select(.id == $id)) | length == 1 and .[0].answer == null' "$R/.claude/metrics/decisions.jsonl" >/dev/null \
    || fail "forged answer did not leave the card waiting and issue 7 open ($RC): $(cat "$T/$CASE/run.out" "$DKW.err" 2>&1)"
}
# dkstop <health>: the refusal the Foreman's stop hook gives (unreported(), pylib/foreman/unreported.py) with this
# record's health as `conveyor.sh health` gave it: what it reads outside the turn stubbed (the records it watches, its
# health call, the slug, the auto log), in an empty Foreman folder; empty when it names no card.
dkstop() {
  mkdir -p "$T/$CASE/fd" && PYTHONPATH=$SRC python3 -S -c 'import json, sys
from pylib.foreman import common, unreported as u
h = json.load(sys.stdin)
common.FD, common.PENDING = sys.argv[1], sys.argv[1] + "/pending"
common.mine = lambda quiet=False, own_only=False: [("belt", "")]
common.blocked_now = lambda repos, both=False: {"belt": common._health(h)[0]}
common.recmain = lambda r: None
u.Cards.autowait = lambda self, r, c: None
print(u.unreported({"uuid": "u", "opening": "", "meta": False, "owner": False, "asks": [], "reply": "Idle."}, ""))' "$T/$CASE/fd" <<<"$1"
}

# #3041 D1 and D2. Bug it catches: decide wrote the answer and no line, so health's asks, and with them the Foreman's
# stop hook ("A card that asks the owner a decision is not yet reported"), held the card until its own process read
# the answer and wrote the start line: hours in one report. Its last line here stays the decision step, as before that read.
t_decideanswered() {
  dkclaude; local out h b=''
  jq -cn --arg c "$DKC" --argjson d "$DKASK" '{card: $c, issue: 7, step: "decision", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", decision: $d}' >> "$ST/cards.jsonl"
  h=$(loop health 2>&1) && b=$(dkstop "$h" 2>&1) && jq -e --arg c "$DKC" 'any(.asks[]; .card == $c)' <<<"$h" >/dev/null \
    && [[ $b == *"A card that asks the owner a decision is not yet reported"*"(card $DKC)"* ]] \
    || fail "before decide, health or the stop hook names no ask of $DKC: $h $b"
  # A mark decide did not write (a session's write, an older answer's) hides no question while the card waits.
  : > "$DKW.answered" && h=$(loop health 2>&1) && jq -e --arg c "$DKC" 'any(.asks[]; .card == $c)' <<<"$h" >/dev/null \
    || fail "an answered mark beside a card that still waits for its answer hid its ask from health: $h"
  rm -f "$DKW.answered"
  out=$(loop decide "$DKC" 2 2>&1) && [[ $out == *"card $DKC goes on with option 2: Put two in a.txt"* ]] && [ -e "$DKW.answered" ] \
    || fail "decide $DKC 2 did not take the answer, or wrote no answered mark: $out"
  h=$(loop health 2>&1) && b=$(dkstop "$h" 2>&1) && [ "$(jq -r --arg c "$DKC" '.asks | map(select(.card == $c)) | length' <<<"$h")" = 0 ] \
    || fail "after decide $DKC 2, before the card's process reads it, health still lists its ask: $h"
  [ -z "$b" ] || fail "after decide $DKC 2, the stop hook still refuses the stop: $b"
}

# #3041 E1 and E2 of its review. Bug it catches: a snapshot read gave the kept snapshot, built while the card asked,
# so the Board's Needs you and `foreman status` held the answered question until the next build. The read after
# decide prints that kept snapshot (its folder dated back to it: no build is due, none starts) with the ask gone and
# the card's belt row answered, which status shows as "answered 3m ago, resumes".
t_decideansweredsnap() {
  dkclaude; local s
  jq -cn --arg c "$DKC" --argjson d "$DKASK" '{card: $c, issue: 7, step: "decision", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", decision: $d}' >> "$ST/cards.jsonl"
  s=$(loop snapshot --fresh 2>/dev/null) && jq -e --arg c "$DKC" 'any(.needsYou.asks[]; .card == $c) and any(.belt[]; .card == $c and .step == "decision" and .answered == null)' <<<"$s" >/dev/null \
    || fail "the snapshot built while $DKC asks has no ask of it, or no unanswered decision row: ${s:0:2000}"
  CONVEYOR_NOW=1793498400 loop decide "$DKC" 2 > /dev/null 2>&1 && touch -r "$ST/snapshot.json" "$T/$CASE/cards" || fail "decide $DKC 2 did not take the answer"
  s=$(loop snapshot 2>/dev/null) && jq -e --arg c "$DKC" '(.recordsNewer | not) and ([(.needsYou.asks, .health.asks)[] | select(.card == $c)] == [])
      and any(.belt[]; .card == $c and .step == "decision" and .answered == true and .answeredAt == "2026-11-01T02:00:00Z")' <<<"$s" >/dev/null \
    || fail "the kept snapshot read after decide $DKC 2 (02:00) still asks it, or has no answered row of it with that time: ${s:0:2000}"
  # Review follow-up of #3041 (E1). Bug it catches: foreman status gave the answered row only its age in the decision
  # step, so a status read showed no time since decide took the answer. Its read at 02:03 of this snapshot says 3m.
  s=$(PYTHONPATH=$SRC python3 -S -c 'import sys
from pylib.foreman import watch_conveyor
watch_conveyor.status_belt("belt", sys.stdin.read(), 1793498580, 0)' <<<"$s" 2>&1) && [[ $s == *"#7 answered 3m ago, resumes"* ]] \
    || fail "foreman status of the snapshot read after decide $DKC 2 at 02:00, at 02:03, does not say answered 3m ago: $s"
  # Self-heals list. Bug it catches: once the card's own process read the answer (its start line written, the mark
  # gone), the kept row still said decision, and a read said the card waits for your decision again. The kept lock is
  # held: the line makes a build due, and none may replace the kept snapshot.
  local lk; jq -cn --arg c "$DKC" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{card: $c, issue: 7, step: "start", of: "build", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl" \
    && rm -f "$DKW.answered" && exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the start line could not be written, or the kept lock held"
  s=$(loop snapshot 2>/dev/null); exec {lk}>&-
  jq -e --arg c "$DKC" 'any(.belt[]; .card == $c and .step == "build" and .answered == null)' <<<"$s" > /dev/null \
    || fail "the kept snapshot read after $DKC's start line does not show it building: $(jq -c --arg c "$DKC" '[.belt[] | select(.card == $c) | {step, answered}]' <<<"$s")"
}

# Self-heals list. Bug it catches: a card already on the kept belt kept the kept row's step, so a snapshot built while
# the card built, read after it asked and decide took the answer, said "build", not "answered, resumes". The kept
# snapshot is dated 20 s back (the decision line is one since its build), and read with its lock held.
t_decideansweredstep() {
  dkclaude; local s t lk
  jq -cn --arg c "$DKC" '{card: $c, issue: 7, step: "brief", time: "2026-11-01T00:00:30Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  s=$(loop snapshot --fresh 2>/dev/null) && jq -e --arg c "$DKC" 'any(.belt[]; .card == $c and .step == "build")' <<<"$s" > /dev/null \
    || fail "the snapshot built while $DKC builds has no build row of it: $(jq -c '.belt' <<<"$s")"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20)); touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
  jq -cn --arg c "$DKC" --argjson d "$DKASK" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{card: $c, issue: 7, step: "decision", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", decision: $d}' >> "$ST/cards.jsonl"
  loop decide "$DKC" 2 > /dev/null 2>&1 || fail "decide $DKC 2 did not take the answer"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  s=$(loop snapshot 2>/dev/null); exec {lk}>&-
  jq -e --arg c "$DKC" 'any(.belt[]; .card == $c and .step == "decision" and .answered == true)' <<<"$s" > /dev/null \
    || fail "the kept snapshot read after $DKC asked and decide took the answer does not show its row answered: $(jq -c --arg c "$DKC" '[.belt[] | select(.card == $c) | {step, answered}]' <<<"$s")"
}

# #3041 D3. Bug it catches: the answered mark outlived the wait it marks, so the card's next question (or a stale
# read) hid from health's asks; or it went before the start line, and the card showed as asking again between the two.
# askowner() runs as a build runs it, the answer given by decide right after its decision line (record() wrapped: no
# wait; the mark is there after it); began() wrapped: the mark is still there when the start line is written; the
# resumed session stubbed: it sees no mark. With a resumed session that fails, askowner() fails and leaves no mark.
t_decideansweredclear() {
  dkclaude; local rc
  for rc in 0 1; do
    fx_in 'eval "dk_$(declare -f record)"; record() { dk_record "$@" && { [ "$3" != decision ] || { decideanswer "$1" 2 >&2
        [ -e '"$(printf '%q' "$DKW.answered")"' ] || echo "no mark after decide" >&2; }; }; }
      eval "dk_$(declare -f began)"; began() { dk_began "$@"; local r=$?; [ -e '"$(printf '%q' "$DKW.answered")"' ] || echo "no mark at the start line" >&2; return $r; }
      session() { [ ! -e '"$(printf '%q' "$DKW.answered")"' ] || echo "marked at the session" >&2; echo "{\"model\":\"m\",\"sec\":2}"; return '"$rc"'; }
      askowner '"$DKC"' 7 '"$(printf '%q' "$DKW")"' "{\"model\":\"m\",\"sec\":1}" > /dev/null; echo "ask: $?"'
    ! grep -q 'no mark after decide' "$T/$CASE/run.out" || fail "decide in askowner()'s wait wrote no answered mark: $(cat "$T/$CASE/run.out")"
    ! grep -q 'no mark at the start line' "$T/$CASE/run.out" || fail "askowner() removed the answered mark before began() wrote the start line: $(cat "$T/$CASE/run.out")"
    if [ "$rc" = 0 ]; then
      [ "$(tail -n 1 "$T/$CASE/run.out")" = 'ask: 0' ] && ! grep -q 'marked at the session' "$T/$CASE/run.out" && [ ! -e "$DKW.answered" ] \
        && [ "$(jq -sr --arg c "$DKC" 'map(select(.card == $c)) | last | "\(.step) \(.of)"' "$ST/cards.jsonl")" = 'start build' ] \
        || fail "askowner() with the answer given did not resume, or the mark was there at the resumed session or after the start line: $(cat "$T/$CASE/run.out") $(tail -n 2 "$ST/cards.jsonl")"
    else
      [ "$(tail -n 1 "$T/$CASE/run.out")" = 'ask: 1' ] && [ ! -e "$DKW.answered" ] \
        || fail "askowner() whose resumed session failed did not fail, or left the answered mark: $(cat "$T/$CASE/run.out")"
    fi
    printf '%s\n' "$DKASK" > "$DKW/.conveyor/decision.json"
  done
}

# DKHOLD: fx_in code, with $dkf the case's folder (no name askowner() keeps local): clock() reads its time from $dkf/now, and dkhold <lock file> has another
# writer take that lock (flock on it, as locked() and reddecide() take theirs) and hold it until the next flock call
# waits for it (the file $dkf/armed, which that call removes: locked() takes its lock in a subshell); only then the clock moves on to 04:00 and the writer lets the lock go. FIFOs order each step: no sleep.
DKHOLD='mkfifo "$dkf/held" "$dkf/waits" "$dkf/free"; clock() { jq -rn --argjson t "$(<"$dkf/now")" "\$t | todate"; }
  dkhold() { ( flock 9 && echo > "$dkf/held" && read -r _ < "$dkf/free" ) 9>>"$1" & read -r _ < "$dkf/held"
    ( read -r _ < "$dkf/waits"; echo 1793505600 > "$dkf/now"; echo > "$dkf/free" ) & : > "$dkf/armed"; }
  flock() { ! rm "$dkf/armed" 2>/dev/null || echo > "$dkf/waits"; command flock "$@"; }
'

# Review follow-up of #3041 (the step that delays the status after decide). Bugs it catches: answerkeep() took the
# kept answer's time before it waited for the records' lock, so the kept time left that wait out; the start line had
# no time of decide, of the wait's read or of the keep, so the delay could not be put on one step; and decide's time
# was only in the answered mark, written after the answer, so a wait that read the answer first had none (the mark is
# removed here, as such a read finds it). Decide takes the answer at 02:00, the wait reads it at 03:00, and another
# writer holds the records' lock until askowner() waits for it, when the clock is at 04:00.
# Also: decide added a last line "at <time>" to the answer file, which the wait an older engine runs reads with
# `tonumber?`: it refused the answer as no option and blocked the card. The file askowner() reads holds only "2".
t_decideansweredtimes() {
  dkclaude; local want='{"decided":"2026-11-01T02:00:00Z","read":"2026-11-01T03:00:00Z","kept":"2026-11-01T04:00:00Z"}'
  fx_in 'dkf='"$(printf '%q' "$T/$CASE")"'; '"$DKHOLD"'
    eval "dk_$(declare -f record)"; record() { dk_record "$@" && { [ "$3" != decision ] || { echo 1793498400 > "$dkf/now"; decideanswer "$1" 2 >&2
      printf "answer file: %q\n" "$(<'"$(printf '%q' "$DKW.decided")"')" >&2
      rm -f '"$(printf '%q' "$DKW.answered")"'; echo 1793502000 > "$dkf/now"; dkhold "$STATE"; }; }; }
    session() { echo "{\"model\":\"m\",\"sec\":2}"; }
    askowner '"$DKC"' 7 '"$(printf '%q' "$DKW")"' "{\"model\":\"m\",\"sec\":1}" > /dev/null; echo "ask: $?"'
  grep -qx 'answer file: 2' "$T/$CASE/run.out" \
    || fail "decide wrote an answer other than the bare option a wait of an older engine reads: $(cat "$T/$CASE/run.out")"
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'ask: 0' ] && grep -qF "### The owner's decision of 2026-11-01T04:00:00Z" "$ST/decided/7.md" \
    || fail "askowner() did not keep the answer with the time it had the records' lock (04:00): $(cat "$T/$CASE/run.out") $(cat "$ST/decided/7.md" 2>&1)"
  [ "$(jq -sc --arg c "$DKC" 'map(select(.card == $c and .step == "start")) | last | .answerAt' "$ST/cards.jsonl")" = "$want" ] \
    || fail "the start line after the answer has not the times of decide, of the read and of the keep ($want): $(tail -n 2 "$ST/cards.jsonl")"
}

# The same for a main-red fix card's answer (answerkeep(): reddecide() now). Bug it catches: its time was taken before
# the main-red record's lock, so the kept time left out the wait for it. Another writer holds that lock at 03:00 until
# answerkeep() waits for it, when the clock is at 04:00.
t_decideansweredredtime() {
  setup "[]"
  fx_in 'dkf='"$(printf '%q' "$T/$CASE")"'; '"$DKHOLD"'
    printf "%s\n" "{\"reds\":[{\"card\":\"c1-belt-0\"}]}" > "$MAINRED"; echo 1793502000 > "$dkf/now"; dkhold "$MAINRED.lock"
    answerkeep c1-belt-0 0 "The owner chose option 2"; jq -r ".reds[0].decided" "$MAINRED"'
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = 2026-11-01T04:00:00Z ] && grep -qF "### The owner's decision of 2026-11-01T04:00:00Z" "$T/$CASE/run.out" \
    || fail "answerkeep() of a main-red fix card did not keep and print the time it had the record's lock (04:00): $(cat "$T/$CASE/run.out")"
}

# #3041 E3 of its review. Bug it catches: a card session's Write of another card's <card>.answered mark was let
# through by the card sessions' hook (conveyor/guards/decided-write-guard.sh), as only <card>.decided was refused.
t_decideansweredhook() {
  local p out rc h=$SRC/guards/decided-write-guard.sh
  for p in /x/conveyor-cards/c1-belt-7.answered /x/conveyor-cards/c1-belt-7.ANSWERED /x/conveyor-cards/c1-belt-7.decided; do
    out=$(jq -cn --arg p "$p" '{tool_name: "Write", tool_input: {file_path: $p, content: ""}}' | bash "$h" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == BLOCKED:* ]] || fail "the hook let a Write of $p through: exit $rc: $out"
  done
  out=$(jq -cn '{tool_name: "Write", tool_input: {file_path: "/x/conveyor-cards/c1-belt-7/a.answered.txt", content: ""}}' | bash "$h" 2>&1) \
    || fail "the hook refused a Write of /x/conveyor-cards/c1-belt-7/a.answered.txt, no mark: $out"
}

# #3172 D4 (and #3171 D1). Bug it catches: a follow-up of a chosen FILE: option that GitHub refuses let the card go on
# with nothing filed, or blocked it with the cause cut off: a reader cuts a block reason at 200 characters. The
# option here is long; GitHub refuses the issue: the card blocks with GitHub's error in the first 200, the title after.
t_askfilingcause() {
  local out r
  DKFILE=$(jq -c '.options[2] += " \("x" * 400)"' <<<"$DKFILE") dkfollow
  echo 'echo "gh: could not add label: follow-up not found" >&2; exit 1' > "$STUB/create-cmd" # stub: GitHub refuses each issue
  dkanswer 3; out=$(cat "$T/$CASE/run.out"); r=$(grep -m 1 'GitHub did not file it' <<<"$out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 1' ] && [[ ${r:0:200} == *"could not add label: follow-up not found"* ]] && [[ $r == *'follow-up "Split a.txt" was not filed'* ]] \
    && [ ! -s "$STUB/filed" ] \
    || fail "askowner() of $DKC answered a long FILE: option whose follow-up GitHub refuses did not block with GitHub's error in the first 200 characters, the title after: $out"
}

# #3172 D1 and D2, #3231 D3. Bug it catches: a chosen FILE: option filed nothing and asked the owner, in a Needs-you
# item, to file it by hand; the same answer given again filed its follow-ups again; or the card's record named none of
# them. Answered 3, the build goes on, GitHub has the 2 follow-ups, in order, with the given titles and bodies, the
# line that names the card and the option and the held line, and the ledger has no file- item. Asked and answered 3
# again, nothing more is filed, and the filed line the card writes once it lands names both issues.
# The 2 follow-ups share a title (bodies differ): a key of the title alone filed the second as the first, so only one.
t_askfilingissues() {
  local out want DKFILE=$DKFILE; DKFILE=$(jq -c '.filings["3"][1].title = .filings["3"][0].title' <<<"$DKFILE"); dkfollow
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  dkanswer 3; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 0' ] || fail "askowner() of $DKC answered with a FILE: option and its follow-ups did not go on: $out"
  want=$(jq -c --arg l "Follow-up of card $DKC: the owner chose \`FILE: three separate cards\`" --arg h 'Filed held: it names work the owner has not released yet. It starts once the owner releases it.' \
    '[.filings["3"][] | {title, body: (.body + "\n\n" + $l + "\n" + $h)}]' <<<"$DKFILE")
  [ "$(jq -sc 'map({title, body})' "$STUB/filed")" = "$want" ] || fail "GitHub does not hold the 2 follow-ups as given, each with its last lines: $(cat "$STUB/filed")"
  ! grep -q "file-$DKC" "$CONVEYOR_LEDGER" 2>/dev/null || fail "the ledger has a Needs-you item for the filed follow-ups: $(cat "$CONVEYOR_LEDGER")"
  printf '%s\n' "$DKFILE" > "$DKW/.conveyor/decision.json"
  dkanswer 3; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 0' ] && [ "$(wc -l < "$STUB/filed")" = 2 ] && [ "$(dklandfiled)" = '[100101,100102]' ] \
    || fail "the same answer given a second time did not go on, filed more, or its filed line does not name the 2 issues: $out $(cat "$STUB/filed") $(dklandfiled)"
}

# #3231 D2, a project that files no issues (rules.followupissues off). Bug it catches: the follow-ups of a chosen
# FILE: option of a review follow-up with no GitHub issue were filed as cards the loop picked at once, or not at all.
# Answered 3, GitHub has the 2 follow-ups as issues, each with the follow-up label and the labels of #7, the issue the
# card follows up, both held; the Tests page's record has no card of them; and a pick with both open takes neither.
t_askfilingcards() {
  dkfollow; local out
  echo '[{"number": 7, "labels": [{"name": "type: bug"}, {"name": "area: engine"}]}]' > "$STUB/closed-issues.json" # #7's labels, as GitHub gives a closed issue's
  loop control rules followupissues=off > /dev/null || fail "control rules did not take followupissues=off"
  dkanswer 3; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 0' ] || fail "askowner() of $DKC answered with a FILE: option and its follow-ups did not go on: $out"
  fx_in 'jq -sc --arg f "$FOLLOWUP" "map([.title, [.labels[].name] == [\$f, \"type: bug\", \"area: engine\"]])" '"$(printf '%q' "$STUB/filed")"
  [ "$(cat "$T/$CASE/run.out")" = '[["Split a.txt",true],["Split b.txt",true]]' ] \
    || fail "GitHub does not hold the 2 follow-ups as issues with the follow-up label and #7's labels: $(cat "$STUB/filed" 2>&1)"
  ! jq -e --arg l "Follow-up of card $DKC" 'any(.cards[]; .label == $l)' "$ST/testactions/cards.json" >/dev/null \
    || fail "the Tests page's record has a card of a follow-up: $(cat "$ST/testactions/cards.json")"
  fx_in 'ctl | jq -c ".held // [] | map(select(. > 100100))"'
  [ "$(cat "$T/$CASE/run.out")" = '[100101,100102]' ] || fail "the 2 follow-up issues are not held: $(cat "$T/$CASE/run.out")"
  fx_in 'locked pick "" "" '"$(printf '%q' "$(dkfiled)")"
  [ "$RC" = 0 ] && ! grep -qE '10010[12]' "$T/$CASE/run.out" || fail "the pick with both follow-ups open took one, or failed: $(cat "$T/$CASE/run.out")"
}

# #3196 D1. Bug it catches: a chosen FILE: option whose question cites a pipeline file (conveyor/lib/ in
# pipelineFiles) filed its follow-ups released, so an engine change started with no yes. Answered 3, both follow-up
# issues are held, the reply line names the path and control release, the ledger has a Needs-you item for each, and
# the next pick takes neither.
t_askfilingheldpath() {
  local out ids='100101 100102' id
  DKFILE=$(jq -c '.question = "Split conveyor/lib/decision.sh:92 in two?"' <<<"$DKFILE") dkfollow
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  tune '.pipelineFiles = ["conveyor/lib/"]'
  dkanswer 3; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 0' ] || fail "askowner() of $DKC answered with a FILE: option and its follow-ups did not go on: $out"
  fx_in 'ctl | jq -c ".held // [] | map(select(. > 100100))"'
  [ "$(cat "$T/$CASE/run.out")" = '[100101,100102]' ] || fail "the 2 follow-up issues are not held: $(cat "$T/$CASE/run.out")"
  for id in $ids; do
    [[ $out == *"follow-up #$id filed held: it names the path conveyor/lib/; release it with control release $id: "* ]] \
      || fail "the reply line of $id does not say it was filed held, naming the path and control release: $out"
  done
  [ "$(grep -c "filedheld-$DKC-" "$CONVEYOR_LEDGER")" = 2 ] && grep -q 'filed held: it names the path conveyor/lib/' "$CONVEYOR_LEDGER" \
    || fail "the ledger has no Needs-you item for each held follow-up: $(cat "$CONVEYOR_LEDGER" 2>/dev/null)"
  # #3196 F1, as filed. Bug it catches: askfiled() gave the item no options, so the Board offered its default, none,
  # as the one answer.
  [ "$(jq -sc 'map(select(.id | startswith("filedheld-")) | .options) | unique' "$CONVEYOR_LEDGER")" = '[["Release it","Leave it held"]]' ] \
    || fail "a held follow-up's item as filed does not offer Release it and Leave it held: $(cat "$CONVEYOR_LEDGER")"
  # #3196 F2: the pick's status too, as a pick that fails names neither issue.
  fx_in 'locked pick "" "" '"$(printf '%q' "$(dkfiled)")"
  [ "$RC" = 0 ] || fail "the pick with both follow-ups held failed ($RC): $(cat "$T/$CASE/run.out")"
  for id in $ids; do ! grep -q "$id" "$T/$CASE/run.out" || fail "the pick took the held follow-up $id: $(cat "$T/$CASE/run.out")"; done
  # #3196 F1. Bug it catches: the item offered `none` as its answer, which closed it and left the issue held with
  # nothing in Needs you. Answered `none` (the old button), askheldgone() asks it again with its options and the issue
  # stays held; answered "Release it" by the owner, it releases the issue and closes the item.
  local a=100101 b=100102 ia ib
  ia=$(jq -sr --arg f "the follow-up #$a " 'map(select(.question // "" | contains($f))) | first | .id' "$CONVEYOR_LEDGER")
  ib=$(jq -sr --arg f "the follow-up #$b " 'map(select(.question // "" | contains($f))) | first | .id' "$CONVEYOR_LEDGER")
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'd() { CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" "$@" > /dev/null; }
    d answer '"$ia"' none --by owner && d answer '"$ib"' "$ASKHELDREL" --by owner && askheldgone'
  [ "$RC" = 0 ] || fail "askheldgone failed ($RC): $(cat "$T/$CASE/run.out")"
  out=$(jq -sc --arg a "$ia" --arg b "$ib" '[(map(select(.id == $a)) | last | [.answer, .options]), (map(select(.id == $b)) | last | .answer)]' "$CONVEYOR_LEDGER")
  [ "$out" = '[[null,["Release it","Leave it held"]],"Closed: the follow-up is no longer held"]' ] \
    || fail "the item answered none is not asked again with its options, or the one answered Release it is not closed: $out"
  fx_in 'ctl | jq -c ".held // [] | map(select(. > 100100))"'
  [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] || fail "the issue answered Release it is not released, or the one answered none is: $(cat "$T/$CASE/run.out")"
}

# #3196 D2, #3231 guard. Bug it catches: a chosen FILE: option that holds the reserved word "security" (any case, the
# default auto.reserved) filed its follow-up issues released; or a follow-up with a `Release fix:` line was released
# with no yes from the owner. Answered 3, both issues are held and not started, and the reply line names the word. A
# pick run as control hold of #100101 starts, under the records' lock, with the issues GitHub has then (#100101, its
# hold not yet saved: a pick there took it), does not take it; a pick after both are filed takes neither.
# Then `control release 100101`, as Needs you asks: askheldgone(), the loop's needs job runs it, closes its Needs-you item (it kept asking).
t_askfilingheldword() {
  local out open mid=$T/$CASE/midpick
  DKFILE=$(jq -c '.options[2] = "FILE: three separate cards for the Security fix" | .filings["3"][1].body += "\n\nRelease fix: 1.2.3"' <<<"$DKFILE") dkfollow
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  open="jq -sc 'map(. + {authorAssociation: \"OWNER\"})' $(printf '%q' "$STUB/filed")"
  # The program on disk, as jqran() (lib/paths.sh) reads upnext.jq at this checkout's commit (RAN), not the change.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  dkanswer 3 'JQRAN["$RAN:upnext.jq"]=$(<"$CODE/jq/upnext.jq") || exit 1; eval "dk_$(declare -f control)"; control() { [ "$1" != hold ] || { pick "" "" "$('"$open"')" > '"$(printf '%q' "$mid.list")"' 2>&1; echo $? > '"$(printf '%q' "$mid")"'; }; dk_control "$@"; }'
  out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 0' ] && [[ $out == *"follow-up #100101 filed held: it names the word security; release it with control release 100101: Split a.txt"* ]] \
    || fail "askowner() of $DKC did not go on with a reply line that says #100101 was filed held for the word security: $out"
  [ "$(cat "$mid" 2>/dev/null)" = 0 ] && ! grep -q 100101 "$mid.list" \
    || fail "a pick after GitHub filed #100101 and before its hold was saved took it, or failed: $(cat "$mid" "$mid.list" 2>/dev/null)"
  fx_in 'ctl | jq -c "[(.held // [] | map(select(. > 100100))), (.startSeen // [] | map(select(. > 100100)))]"'
  [ "$(cat "$T/$CASE/run.out")" = '[[100101,100102],[]]' ] || fail "the 2 follow-up issues are not both held, the release fix one too: $(cat "$T/$CASE/run.out")"
  fx_in 'locked pick "" "" "$('"$open"')"'
  [ "$RC" = 0 ] && ! grep -qE '10010[12]' "$T/$CASE/run.out" \
    || fail "the pick with #100101 and #100102 open took one, or failed: $(cat "$T/$CASE/run.out")"
  loop control release 100101 > /dev/null 2>&1 || fail "control release 100101 failed"
  fx_in 'askheldgone'
  [ "$(jq -sr 'map(select(.question // "" | contains("the follow-up #100101 "))) | last | .answeredAt != null' "$CONVEYOR_LEDGER")" = true ] \
    || fail "the Needs-you item of #100101 is not closed after its release: $(cat "$T/$CASE/run.out") $(cat "$CONVEYOR_LEDGER")"
}

# #3231 D1. Bug it catches: the follow-ups of a chosen FILE: option of a card of an issue (rules.followupissues off)
# became cards that the loop picked at once, before the owner released them. Answered 3, the card of #7 goes on,
# GitHub has the 2 follow-ups as issues with the follow-up label and #7's labels, both held, the filed line the card
# writes once it lands names them, and a pick with #7 and both open takes neither.
t_askfilingpick() {
  dkfollow 7; local out
  loop control rules followupissues=off > /dev/null || fail "control rules did not take followupissues=off"
  dkanswer 3; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 0' ] || fail "askowner() of $DKC answered with a FILE: option and its follow-ups did not go on: $out"
  fx_in 'jq -sc --arg f "$FOLLOWUP" "map([.title, [.labels[].name] == [\$f, \"type: bug\", \"area: engine\"]])" '"$(printf '%q' "$STUB/filed")"
  [ "$(cat "$T/$CASE/run.out")" = '[["Split a.txt",true],["Split b.txt",true]]' ] \
    || fail "GitHub does not hold the 2 follow-ups as issues with the follow-up label and #7's labels: $(cat "$STUB/filed" 2>&1)"
  [ "$(dklandfiled)" = '[100101,100102]' ] || fail "the filed line of $DKC once it lands does not name the 2 issues filed: $(dklandfiled)"
  fx_in 'ctl | jq -c ".held // [] | map(select(. > 100100))"'
  [ "$(cat "$T/$CASE/run.out")" = '[100101,100102]' ] || fail "the 2 follow-up issues are not held: $(cat "$T/$CASE/run.out")"
  fx_in 'locked pick "" "" '"$(printf '%q' "$(jq -c --argjson f "$(dkfiled)" '. + $f' "$STUB/issues.json")")"
  [ "$RC" = 0 ] && ! grep -qE '10010[12]' "$T/$CASE/run.out" || fail "the pick with #7 and both follow-ups open took one, or failed: $(cat "$T/$CASE/run.out")"
}

# #3172 D3. Bug it catches: a session asked a FILE: option with no follow-ups, so the answer filed nothing. The asking
# card blocks with a reason that names filings; askread() refuses an entry for an option with no FILE: mark and a title
# over 120 characters too, and takes a question kept by an older engine (no filings), whose answer gets the item.
t_askfilingnone() {
  local out f
  DKFILE=$(jq -c 'del(.filings)' <<<"$DKFILE") dkfollow
  dkanswer 3; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 1' ] && [[ $out == *"its follow-ups in filings, {\"<option number>\": [{\"title\""* ]] \
    || fail "askowner() of a FILE: option with no filings did not block with a reason that names filings: $out"
  f=$T/$CASE/kept.json
  for out in '.filings = {"1": [{title: "a", body: "b"}]}' '.filings = {"3": [{title: "a", body: "b"}], "1": [{title: "a", body: "b"}]}' \
    '.filings = {"3": [{title: ("t" * 121), body: "b"}]}'; do
    jq -c "$out" <<<"$DKFILE" > "$f"; fx_in 'askread "" '"$(printf '%q' "$f")"
    [ "$RC" = 1 ] || fail "askread() took the question of $out: $(cat "$T/$CASE/run.out")"
  done
  printf '%s\n' "$DKFILE" > "$f"; fx_in 'askread "" '"$(printf '%q' "$f")"
  [ "$RC" = 0 ] || fail "askread() refused a kept question with no filings, as an older engine kept one: $(cat "$T/$CASE/run.out")"
}

# #3171 D3. Bug it catches: askfiling() hid the cause of each refusal of decision.sh add behind a long option, or let
# the card go on with an item the Board cannot show. Each refusal that stays possible, made in turn on one fixture:
# a ledger that cannot be read (no ledger at), a missing ledger in a folder that cannot be written (could not create),
# a flock that fails (could not lock), and a malformed line, which `decision.sh list` and the Board refuse too. Each
# fails askfiling(), with that error (and the malformed line's number) in the first 200 characters of the build's
# block reason, under a ledger path as long as a host checkout's, and adds no row. The ledger's folder name alone is
# 150 characters, so the path is past those 200 under any TMPDIR. Bug (self-heals list): decision.sh named the
# malformed line after the path, so under a long TMPDIR the cut reason lost the line's number.
t_askfilingrefusals() {
  local o d l r want
  o="FILE: three separate cards $(printf 'x%.0s' {1..400})"
  tcsetup; d=$T/$CASE/led/$(printf 'd%.0s' {1..150})/.claude/metrics; mkdir -p "$d/ro"
  printf '%s\n' '{"id":"a","askedAt":"2026-11-01T00:00:00Z","question":"q","proposedDefault":"none","source":"s","answeredAt":null,"answer":null}' > "$d/locked.jsonl"
  cp "$d/locked.jsonl" "$d/unread.jsonl"; chmod 000 "$d/unread.jsonl"; chmod 555 "$d/ro"
  { cat "$d/locked.jsonl"; printf '%s\n' '{"id": "cut", "askedAt'; } > "$d/bad.jsonl"
  for l in "unread.jsonl:no ledger at" "ro/decisions.jsonl:could not create" "locked.jsonl:could not lock" "bad.jsonl:malformed ledger (line 2)"; do
    want=${l#*:} l=$d/${l%%:*}
    fx_in 'export CONVEYOR_LEDGER='"$(printf '%q' "$l")"'; [[ $CONVEYOR_LEDGER != */locked.jsonl ]] || { flock() { return 1; }; export -f flock; }
      askfiling c1-belt-7 '"$(printf '%q' "$o")"' "Split the change?"; echo "rc: $?"'
    r=$(head -n 1 "$T/$CASE/run.out")
    [ "$(tail -n 1 "$T/$CASE/run.out")" = 'rc: 1' ] && [[ "build: ${r:0:193}" == *"$want"* ]] && [[ $r == *"The option: FILE: three"* ]] \
      && ! grep -q 'file-c1-belt-7' "$l" 2>/dev/null \
      || { chmod 755 "$d/ro"; fail "askfiling() with the ledger $l (want \"$want\") did not fail with that error in the first 200 characters and no row added: $(cat "$T/$CASE/run.out")"; }
  done
  chmod 755 "$d/ro"; chmod 644 "$d/unread.jsonl"
}


# Review follow-up of #3231, F2. Bug it catches: askowner() kept the answer before its filing, so a FILE: option whose
# follow-up GitHub refused (gh_write() refuses a body with no Done-when item, which askread() takes) left a kept answer,
# and the retry's card built on it with nothing filed. The card blocks with askfiling()'s reason, its entry holds no
# answer, and the brief of the entry's next card holds no answer either.
t_answerkeepfile() {
  local out c2 DKFILE=$DKFILE; DKFILE=$(jq -c '.filings["3"][0].body = "Move half of a.txt."' <<<"$DKFILE"); dkfollow
  dkanswer 3; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 1' ] && [[ $out == *'GitHub did not file it'*'follow-up "Split a.txt" was not filed'* ]] \
    || fail "askowner() of $DKC answered FILE: with a follow-up of no Done-when item did not block with askfiling()'s reason: $out"
  out=$(dkentry "$DKC")
  [[ $out == *"Fix the long line."* && $out != *"The owner chose option 3"* ]] \
    || fail "the entry of $DKC holds the chosen option although its filing failed: $out"
  jq -cn --arg c "$DKC" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: nothing filed"}' >> "$ST/cards.jsonl"
  out=$(loop retry "$DKC" 2>&1) || fail "retry $DKC failed: $out"
  fx_in 'locked pick "" "" "[]"'; c2=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$c2" ] && [ "$c2" != "$DKC" ] || fail "the pick after retry $DKC took no new card: $(cat "$T/$CASE/run.out")"
  fx_in 'brief "'"$c2"'" "$(testcardissue "'"$c2"'")" header; . "$HERE/lib/testcardact.sh" && printf "%s\n" "$DECIDENOTE"'; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"Fix the long line."* && $out != *"The owner chose option 3"* ]] \
    || fail "the brief of $c2, the next card of the entry of $DKC, holds the answer whose filing failed: $out"
}

# Review follow-up of #3231, F2, through decide. Bug it catches: decidekept() kept the option as the decision before
# its filing, so a kept FILE: option whose follow-up GitHub refused (no Done-when item) still reached the retry's
# build. decide 3 exits 1 with askfiling()'s reason, and the card's entry holds no decision.
t_decidekeptfilefail() {
  DKASK=$(jq -c '.filings["3"][0].body = "Move half of a.txt."' <<<"$DKFILE") dkask; local out rc
  out=$(loop decide "$DKC" 3 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"keeps no decision, as GitHub did not file it"* ]] && [[ $(dkentry "$DKC") != *"three separate cards"* ]] \
    || fail "decide $DKC 3 of a FILE: option whose follow-up GitHub refuses (exit $rc) kept the decision or gave no reason: $out $(dkentry "$DKC")"
}

# #3045 D3. Bug it catches: the answer of a card with no GitHub issue and an option with no FILE: mark was kept
# nowhere either. askowner() goes on and the entry holds the option. Then, with the entry's card another one (a write
# that cannot be made), askowner() blocks with its reason for an answer not kept, and the entry is as it was.
t_answerkeepplain() {
  dkfollow; local out was
  dkanswer 2; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 0' ] && [[ $(dkentry "$DKC") == *"> The owner chose option 2: Keep it in a.txt"* ]] \
    || fail "askowner() of $DKC answered 2 did not go on, or its entry does not hold option 2: $out $(dkentry "$DKC")"
  jq -c --arg c "$DKC" '.cards |= map(if .card == $c then .card = "c20261101T000000-belt-0" else . end)' "$ST/testactions/cards.json" > "$T/$CASE/tc.new" \
    && mv "$T/$CASE/tc.new" "$ST/testactions/cards.json" && was=$(cat "$ST/testactions/cards.json") \
    && printf '%s\n' "$DKFILE" > "$DKW/.conveyor/decision.json" || fail "the entry could not be given another card"
  dkanswer 1; out=$(cat "$T/$CASE/run.out")
  [ "$(tail -n 1 <<<"$out")" = 'ask: 1' ] && [[ $out == *"the answer to its decision could not be kept for its review and fix sessions"* ]] \
    && [ "$(cat "$ST/testactions/cards.json")" = "$was" ] \
    || fail "askowner() of $DKC whose entry has another card did not block as an answer not kept, or changed the entry: $out"
}

# Self-heals entry h7ec6081f2042. Bug it catches: redbrief() read only the main-red record for a card with no GitHub
# issue and no branch, so a follow-up's prompt made before its build's answer kept no answer: the answer kept on its
# entry (tcanswer()) never reached its later review and fix sessions. The prompt is made as card() makes it, the
# answer kept, then redbrief() runs as card() runs it before each of them.
t_answerkeepbrief() {
  dkfollow; local out d=$T/$CASE
  fx_in 'testcardissue "'"$DKC"'" > "'"$d"'/issue" && brief "'"$DKC"'" "$(cat "'"$d"'/issue")" header > "'"$d"'/prompt"'
  [ "$RC" = 0 ] || fail "the brief of $DKC could not be made: $(cat "$d/run.out")"
  dkanswer 2; [ "$(tail -n 1 "$d/run.out")" = 'ask: 0' ] || fail "askowner() of $DKC answered 2 did not go on: $(cat "$d/run.out")"
  fx_in 'issue=$(cat "'"$d"'/issue") sprompt=$(cat "'"$d"'/prompt") wt="'"$DKW"'"; redbrief "'"$DKC"'" 0 "" 2> /dev/null; printf "%s\n" "$sprompt"'
  out=$(cat "$d/run.out")
  [ "$RC" = 0 ] && [[ $out == "Conveyor card $DKC. header"*"Fix the long line."*"> The owner chose option 2: Keep it in a.txt"*"# Card record"* ]] \
    || fail "the prompt of $DKC after redbrief() does not hold the answer kept on its entry, in its issue part: $out"
}

# Self-heals entry h7561364a4c88. Bug it catches: the brief kept one answer for each text (saidbody(), lib/lane.sh), so
# the owner's `Use a.txt`, then `Use b.txt`, then `Use a.txt` again ended with `Use b.txt`: the later answer was lost.
# Two retries that kept the same answer (one time, one text) still give it once.
t_saidrepeat() {
  setup "[$(issue 7 2026-01-01)]"; local out
  { jq -cn '{card: "c1-7", issue: 7, step: "blocked", time: "2026-11-01T00:01:00Z", result: "blocked", reason: "r",
      ownerSaid: [{at: "2026-11-01T00:02:00Z", text: "Use a.txt"}, {at: "2026-11-01T00:03:00Z", text: "Use b.txt"}]}'
    jq -cn '{card: "c2-7", issue: 7, step: "blocked", time: "2026-11-01T00:05:00Z", result: "blocked", reason: "r",
      ownerSaid: [{at: "2026-11-01T00:03:00Z", text: "Use b.txt"}, {at: "2026-11-01T00:04:00Z", text: "Use a.txt"}]}'; } > "$ST/retried.jsonl"
  fx_in 'saidbody 7 "{\"number\":7,\"body\":\"body of 7\"}" | jq -r .body'; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$(grep -c "^### The owner's decision of " <<<"$out")" = 3 ] \
    && [[ $out == *"of 2026-11-01T00:02:00Z"$'\n\n'"> Use a.txt"*"of 2026-11-01T00:03:00Z"$'\n\n'"> Use b.txt"*"of 2026-11-01T00:04:00Z"$'\n\n'"> Use a.txt" ]] \
    || fail "saidbody 7 (exit $RC) of answers a, b, a (b kept by two retries) did not give each once, in time order, ending with the later a: $out"
}
