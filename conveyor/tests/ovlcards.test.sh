#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the same-file check (overlap(), lib/pick.sh) sees the cards with no GitHub issue on the belt and judges
# the ready cards with no GitHub issue before they start (#3113). Each case runs the loop's pick turn (turnpick(),
# lib/run.sh), the real caller, with the check's answer given by CONVEYOR_OVERLAP_CMD.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # cardrecline(), qrec()

OVB=c20261101T000000-p-0 # the card with no GitHub issue on the belt (a split part), of entry eB
# No issue queued; card OVB on the belt, picked from entry eB (blocked before as c20261031T000000-p-0, so a block now
# is not tried again by itself); entry cQ ready, which changes the same function. The check's answer is <answer>,
# after it keeps its prompt in asked.
ovlcsetup() { # <answer>
  setup '[]'
  jq -cn --arg c "$OVB" '{card: $c, issue: 0, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Split part B", noIssue: "Card", entry: "eB"}' > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg c "$OVB" '{cards: [
    {id: "eB", card: $c, was: ["c20261031T000000-p-0"], title: "Split part B", body: "Change ovlpick() in conveyor/lib/pick.sh.", time: "2026-11-01T00:00:00Z", label: "Card"},
    {id: "cQ", card: null, title: "Split part Q", body: "Change ovlpick() in conveyor/lib/pick.sh too.", time: "2026-11-01T00:00:01Z", label: "Card"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue was not written"
  printf '%s\n' 'cat > "$STUB/asked"' "$1" > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
}
# Two turns of the loop's pick (turnpick(), as run() calls it, cap 4 and <building> cards building, 1 when not given:
# 3 leaves one free slot; cardrun() stubbed, as the card's run is not under test), with <between> run between them in
# the turn's shell.
ovlcturns() { # <between> [<building>]
  fx_in 'cd "$R" && declare -A mine=() ranon=(); cardrun() { echo "started $1"; }
    asking=1 urgent= red= building='"${2:-1}"' cap=4 left=-1 pct= running=0 serve=1 pusher= started=0
    ctl=$(ctl) issues=$(asked) waits= picked=; turnpick; echo "turn 1: $?"; '"$1"'
    ctl=$(ctl) issues=$(asked) waits= picked=; turnpick; echo "turn 2: $?"; wait'
}
# The count of entry <id>'s picked lines in the card records, cQ when not given (each turn echoes it as q1 after the
# first turn).
ovlcq() { jq -s --arg e "${1:-cQ}" '[.[] | select(.step == "picked" and .entry == $e)] | length' "$ST/cards.jsonl"; }
# One more ready entry <id>, <title>, of <time>, in the record of the cards with no GitHub issue; <fields> (a jq
# object) merged into it.
ovlcadd() { # <id> <title> <time> [<fields>]
  jq -c --arg e "$1" --arg t "$2" --arg at "$3" --argjson f "${4:-null}" '.cards += [{id: $e, card: null, title: $t, body: "Change ovlpick() in conveyor/lib/pick.sh as well.", time: $at, label: "Card"} + ($f // {})]' \
    "$ST/testactions/cards.json" > "$ST/testactions/cards.new" && mv "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "entry $1 was not added"
}
# cQ's entry, as the check left it.
ovlcentry() { jq -c '.cards[] | select(.id == "cQ") | {body, ovlDeps}' "$ST/testactions/cards.json"; }

# Run the full turn's issue read, join its check, then let the real pick take one opening.
ovlpreview() {
  ovlcsetup "echo asked >> \"\$STUB/calls\"; echo '${2:-NONE}'"
  fx_in 'cd "$R" || exit 8
    declare -A shuts=() took=() mine=() ranon=()
    cardrun() { echo "started $1"; }
    building=1 cap=1 left=-1 pct= now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= serve=1 pusher= started=0 waits= ctl=$(ctl) ktried=$SECONDS
    ovlfile=$STUB/early
    echo "[]" > "$ISSUES"
    '"${3:-:}"'
    turnask; wait
    echo "ahead $(wc -l < "$STUB/calls")"
    ovlcentry
    '"$1"'
    building=0 asking=1 issues=$(asked) ctl=$(ctl)
    turnpick; wait'
  grep -qx 'ahead 1' "$T/$CASE/run.out" && [ "$RC" = 0 ] || fail "full turn did not ask once: $(cat "$T/$CASE/run.out")"
}
ovlpreviewland() {
  ovlpreview 'cardrecline "$OVB" 0 landed 2026-11-01T00:05:00Z "{\"sha\":\"$(git rev-list --max-parents=0 HEAD)\",\"product\":false}"' NONE "${1:-:}"
}
# An unrelated landing used to put the model on the path to a free slot.
t_ovlaheadland() {
  ovlpreviewland
  [ "$(wc -l < "$STUB/calls")" = 1 ] && jq -es 'any(.entry == "cQ" and .overlapAhead == "used")' "$ST/cards.jsonl" >/dev/null ||
    fail "the pick did not use the early answer: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl")"
}
# The fixture commit adds a.txt. A check against the running card cannot clear that file after it lands.
t_ovlaheadfile() {
  ovlpreviewland 'jq ".cards[1].body += \" Change a.txt\"" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS"'
  [ "$(wc -l < "$STUB/calls")" = 2 ] && grep -qx '# Recently finished work' "$STUB/asked" &&
    jq -es 'any(.entry == "cQ" and .overlapAhead == "landing touched a named file")' "$ST/cards.jsonl" >/dev/null ||
    fail "the pick ignored a change to a.txt: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl")"
}

# An edit must invalidate the answer even when the entry id stays the same.
t_ovlaheadedit() {
  ovlpreview 'jq ".cards[1].body += \" edited\"" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS"'
  [ "$(wc -l < "$STUB/calls")" = 2 ] && grep -q edited "$STUB/asked" && [ "$(ovlcq)" = 1 ] ||
    fail "the edited entry started without a fresh comparison: $(cat "$T/$CASE/run.out")"
}
# Another start after the question has never been compared with cQ.
t_ovlaheadnew() {
  ovlpreview 'cardrecline c20261101T000003-p-0 0 picked 2026-11-01T00:00:03Z "{\"title\":\"Another card\"}"'
  [ "$(wc -l < "$STUB/calls")" = 2 ] && grep -q 'Another card' "$STUB/asked" &&
    jq -es 'any(.entry == "cQ" and .overlapAhead == "running cards changed")' "$ST/cards.jsonl" >/dev/null ||
    fail "the pick missed the new running card: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl")"
}
# A forecast must not put a wait in the queue until the pick confirms it.
t_ovlaheadwait() {
  ovlpreview ':' "cQ DEPENDS $OVB: conveyor/lib/pick.sh"
  grep -q '"ovlDeps":null' "$T/$CASE/run.out" && [ "$(wc -l < "$STUB/calls")" = 1 ] &&
    [ "$(ovlcq)" = 0 ] && grep -Fq "Depends on: $OVB" <<<"$(ovlcentry)" ||
    fail "the wait was early, missing or judged twice: $(cat "$T/$CASE/run.out"; ovlcentry)"
}

# A failed comparison of inputs must not let the pick skip the foreground check.
t_ovlaheadread() {
  ovlpreview 'ovlinputs() { return 1; }'
  [ "$(wc -l < "$STUB/calls")" = 2 ] && jq -es 'any(.entry == "cQ" and .overlapAhead == "cannot read early check inputs")' "$ST/cards.jsonl" >/dev/null ||
    fail "no fresh check after the read failed: $(cat "$T/$CASE/run.out")"
}
# A second full turn must return while the first question is still in flight.
t_ovlaheadbusy() {
  ovlpreview 'recordowner=$BASHPID recorddir=${ovlfile%/*}
    recordend; [ ! -d "$STUB/records" ] || exit 4' NONE '
    mkdir "$STUB/records" || exit 2
    ovlfile=$STUB/records/overlap
    eval "real_$(declare -f overlapcall)"
    overlapcall() {
      if [ ! -e "$STUB/first" ]; then touch "$STUB/first"; ev_signal asked; ev_wait finish || return 1; fi
      real_overlapcall "$@"
    }
    turnask
    ev_wait asked || exit 3
    turnask; wait "$!"
    ev_signal finish; wait'
  [ "$(wc -l < "$STUB/calls")" = 2 ] && jq -es 'any(.entry == "cQ" and .overlapAhead == "no early answer")' "$ST/cards.jsonl" >/dev/null ||
    fail "the pick skipped the check after the loop discarded its answer: $(cat "$T/$CASE/run.out")"
}

# With all free lanes open, overlap preloaded the queue and pickentries parsed it again for the judge.
t_ovlcardsreadonce() {
  ovlcsetup 'echo NONE'
  ovlcadd cF 'Review follow-up of #4' 2026-10-31T00:00:00Z '{"label":"Review follow-up of #4","labels":["conveyor-followup"]}'
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 1
    jq() {
      if [ "${FUNCNAME[1]}" = pickentries ] && [ "${!#}" = "$TACARDS" ]; then echo read >> "$STUB/reads"; fi
      command jq "$@"
    }
    LANESHELD="[1]" overlap "$is" "" "$c" 2'
  [ "$RC" = 0 ] && grep -qx 'cF Review follow-up of #4' "$STUB/asked" || fail "the judge missed cF: $(grep '^c' "$STUB/asked") $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/reads")" = read ] || fail "pickentries read the queue $(wc -l < "$STUB/reads") times with open lanes"
}

# Bug it catches: the check read only GitHub issues, so cQ started beside OVB, which changes the same function, and the
# clash showed only at landing. The check now names both in its prompt, cQ gets Depends on: OVB and waits while OVB is
# in flight, and starts in the turn after OVB lands.
t_ovlcardswait() {
  ovlcsetup "echo 'cQ DEPENDS $OVB: conveyor/lib/pick.sh'"
  ovlcturns 'echo "q1 $(ovlcq)"; cp "$ST/testactions/cards.json" "$STUB/after1"
    mv "$STUB/asked" "$STUB/first"
    jq -cn --arg c "'"$OVB"'" --arg s "$(git -C "$R" rev-parse HEAD)" "{card: \$c, issue: 0, step: \"landed\", time: \"2026-11-01T00:05:00Z\", tokens: {claude: 0, codex: 0}, result: \"ok\", sha: \$s, reason: \"\", product: false}" >> "$ST/cards.jsonl"'
  grep -qx 'q1 0' "$T/$CASE/run.out" || fail "cQ started in the first turn, while $OVB, which the check paired it with, was in flight: $(cat "$T/$CASE/run.out")"
  jq -e --arg c "$OVB" '.cards[] | select(.id == "cQ") | .body == "Change ovlpick() in conveyor/lib/pick.sh too.\nDepends on: \($c)" and .ovlDeps == [$c]' "$STUB/after1" >/dev/null \
    || fail "after the first turn cQ's entry does not hold Depends on: $OVB and its ovlDeps: $(cat "$STUB/after1")"
  local qpart bpart
  qpart=$(sed -n '/^# The queued cards with no GitHub issue$/,/^# The cards on the belt$/p' "$STUB/first"); bpart=$(sed -n '/^# The cards on the belt$/,$p' "$STUB/first")
  grep -qx 'cQ Split part Q' <<<"$qpart" || fail "the check's prompt does not name the queued card cQ: $(cat "$STUB/first")"
  grep -qx "$OVB Split part B" <<<"$bpart" \
    || fail "the check's prompt does not name the belt card $OVB: $(cat "$STUB/first")"
  [ "$RC" = 0 ] && [ "$(ovlcq)" = 1 ] || fail "cQ did not start in the turn after $OVB landed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the line named a card that never lands, so cQ waited with no end. OVB ends blocked after the first
# turn: the next turn's check takes out the line and its ovlDeps item, and cQ starts.
t_ovlcardsblocked() {
  ovlcsetup "echo 'cQ DEPENDS $OVB: conveyor/lib/pick.sh'"
  ovlcturns 'echo "q1 $(ovlcq)"
    jq -cn --arg c "'"$OVB"'" "{card: \$c, issue: 0, step: \"blocked\", time: \"2026-11-01T00:05:00Z\", tokens: {claude: 0, codex: 0}, result: \"blocked\", sha: \"\", reason: \"tests: failed\"}" >> "$ST/cards.jsonl"'
  grep -qx 'q1 0' "$T/$CASE/run.out" || fail "cQ started in the first turn, while $OVB was in flight: $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && [ "$(ovlcq)" = 1 ] && [ "$(ovlcentry)" = '{"body":"Change ovlpick() in conveyor/lib/pick.sh too.","ovlDeps":null}' ] \
    || fail "after $OVB ended blocked, the next turn did not take out the check's line and start cQ (exit $RC): entry $(ovlcentry), picked $(ovlcq); $(cat "$T/$CASE/run.out")"
}
# Card c5's issue #5 (open: a split's umbrella, held until its parts land) on the belt beside OVB; cQ is a split part of
# #5 (parent 5) and cR has no parent. <fields> (a JSON object) merged into cQ's entry. The check's answer is <answer>.
ovlcparent() { # <answer> [<fields>]
  ovlcsetup "$1"
  printf '[%s]\n' "$(issue 5 2000-01-01T00:00:00Z P1)" > "$STUB/issues.json"
  echo '{"card":"c5","issue":5,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' >> "$ST/cards.jsonl"
  jq -c --argjson f "${2:-null}" '.cards |= map(if .id == "cQ" then . + {parent: 5, label: "Split part of #5"} + ($f // {}) else . end)' \
    "$ST/testactions/cards.json" > "$ST/testactions/cards.new" && mv "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "cQ's parent was not set"
  ovlcadd cR "Card R" 2026-11-01T00:00:02Z
}
# Bug it catches (#3166): the check paired split part cQ with its own parent #5, an umbrella that waits for its parts,
# so cQ got Depends on: #5 and neither was built. cQ now gets no line and starts; cR, paired with #5 too, still waits.
t_ovlcardsparent() {
  ovlcparent "printf '%s\n' 'cQ DEPENDS #5: conveyor/lib/pick.sh' 'cR DEPENDS #5: conveyor/lib/pick.sh'"
  ovlcturns 'echo "q1 $(ovlcq)"; cp "$ST/testactions/cards.json" "$STUB/after1"'
  grep -qx 'q1 1' "$T/$CASE/run.out" || fail "split part cQ did not start in the first turn: $(cat "$T/$CASE/run.out")"
  jq -e '.cards[] | select(.id == "cQ") | .body == "Change ovlpick() in conveyor/lib/pick.sh too." and .ovlDeps == null' "$STUB/after1" >/dev/null \
    || fail "the check gave split part cQ a Depends on line on its own parent #5: $(cat "$STUB/after1")"
  jq -e '.cards[] | select(.id == "cR") | (.body | endswith("\nDepends on: #5")) and .ovlDeps == [5]' "$STUB/after1" >/dev/null \
    || fail "cR, whose parent #5 is not, did not get Depends on: #5: $(cat "$STUB/after1")"
  [ "$RC" = 0 ] && [ "$(ovlcq)" = 1 ] && [ "$(ovlcq cR)" = 0 ] || fail "cQ did not start or cR did (exit $RC): cQ $(ovlcq), cR $(ovlcq cR); $(cat "$T/$CASE/run.out")"
}
# Bug it catches (#3166): a part that holds the line on its own parent from before waited with no end, as ovlended()
# took the line out only once #5 ended. The next turn takes the line and its item out, and cQ starts.
t_ovlcardsparentheal() {
  ovlcparent 'echo NONE' '{"body": "Change ovlpick() in conveyor/lib/pick.sh too.\nDepends on: #5", "ovlDeps": [5]}'
  ovlcturns 'echo "q1 $(ovlcq)"'
  [ "$RC" = 0 ] && grep -qx 'q1 1' "$T/$CASE/run.out" && [ "$(ovlcentry)" = '{"body":"Change ovlpick() in conveyor/lib/pick.sh too.","ovlDeps":null}' ] \
    || fail "the turn did not take out cQ's line on its own parent #5 and start cQ (exit $RC): entry $(ovlcentry); $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a NONE answer must leave cQ to be picked as before: it starts in the first turn with no line added.
t_ovlcardsnone() {
  ovlcsetup 'echo NONE'
  ovlcturns 'echo "q1 $(ovlcq)"'
  [ -s "$STUB/asked" ] || fail "the check was not asked about cQ beside $OVB: $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && grep -qx 'q1 1' "$T/$CASE/run.out" && [ "$(ovlcentry)" = '{"body":"Change ovlpick() in conveyor/lib/pick.sh too.","ovlDeps":null}' ] \
    || fail "with the answer NONE cQ did not start in the first turn as it does without the check (exit $RC): entry $(ovlcentry); $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the check judged the first ready cards of the queue, not those the pick starts. With every lane for
# issues only and one free slot, the older test card tT (no lane takes its kind) was sent, cQ was not, and the pick
# then started cQ beside OVB unjudged. The check now judges cQ, which waits; tT is not in the prompt.
t_ovlcardslane() {
  ovlcsetup "echo 'cQ DEPENDS $OVB: conveyor/lib/pick.sh'"
  ovlcadd tT 'Split a.test.sh' 2026-10-31T00:00:00Z '{"file": "a.test.sh"}'
  jq -c '.cap = 4 | .lanes = [["issue"], ["issue"], ["issue"], ["issue"]]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the lanes were not set"
  ovlcturns 'echo "q1 $(ovlcq)"' 3
  grep -qx 'q1 0' "$T/$CASE/run.out" || fail "cQ started in the first turn beside $OVB, which the check would pair it with: $(cat "$T/$CASE/run.out")"
  grep -qx 'cQ Split part Q' "$STUB/asked" && ! grep -q '^tT ' "$STUB/asked" \
    || fail "the check did not send cQ, the card the free lane starts, alone: $(cat "$STUB/asked" 2>/dev/null)"
}
# Bug it catches: with one free slot the check judged only cQ; its wait freed the slot, and the same turn started cR,
# never judged, beside OVB. Now the first turn starts neither, and the next judges cR before it starts.
t_ovlcardsnext() {
  ovlcsetup "echo 'cQ DEPENDS $OVB: conveyor/lib/pick.sh'"
  ovlcadd cR 'Split part R' 2026-11-01T00:00:02Z
  ovlcturns 'echo "r1 $(ovlcq cR)"' 3
  grep -qx 'r1 0' "$T/$CASE/run.out" || fail "cR started unjudged in the turn its slot was freed by cQ's wait: $(cat "$T/$CASE/run.out")"
  grep -qx 'cR Split part R' "$STUB/asked" || fail "the next turn did not judge cR: $(cat "$STUB/asked" 2>/dev/null)"
}
# Bug it catches: a retry (`conveyor.sh retry`) moves blocked OVB's lines to the retried records, which the check did
# not read, so cQ kept its line and waited on OVB with no end. The next turn now takes out the line and its ovlDeps item.
t_ovlcardsretried() {
  ovlcsetup "echo 'cQ DEPENDS $OVB: conveyor/lib/pick.sh'"
  ovlcturns 'jq -cn --arg c "'"$OVB"'" "{card: \$c, issue: 0, step: \"blocked\", time: \"2026-11-01T00:05:00Z\", tokens: {claude: 0, codex: 0}, result: \"blocked\", sha: \"\", reason: \"tests: failed\"}" >> "$ST/cards.jsonl"
    grep -F "\"card\":\"'"$OVB"'\"" "$ST/cards.jsonl" > "$ST/retried.jsonl"; grep -vF "\"card\":\"'"$OVB"'\"" "$ST/cards.jsonl" > "$ST/cards.rest"; mv "$ST/cards.rest" "$ST/cards.jsonl"'
  [ "$RC" = 0 ] && [ "$(ovlcentry)" = '{"body":"Change ovlpick() in conveyor/lib/pick.sh too.","ovlDeps":null}' ] \
    || fail "after $OVB was blocked and retried, the next turn did not take out the check's line (exit $RC): entry $(ovlcentry); $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a new ready card made the check send cQ again, judged NONE against the same belt, so a second answer
# could make it wait. The second check sends cR alone.
t_ovlcardsseen() {
  ovlcsetup 'echo NONE'
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && overlap "$is" "" "$c" 2 && mv "$STUB/asked" "$STUB/asked1" \
    && jq -c ".cards += [{id: \"cR\", card: null, title: \"Split part R\", body: \"Change ovlpick().\", time: \"2026-11-01T00:00:02Z\", label: \"Card\"}]" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS" \
    && overlap "$is" "" "$c" 2'
  grep -qx 'cQ Split part Q' "$STUB/asked1" || fail "the first check did not judge cQ (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qx 'cR Split part R' "$STUB/asked" && ! grep -q '^cQ ' "$STUB/asked" \
    || fail "the second check against the same belt did not send cR alone (exit $RC): $(cat "$STUB/asked" 2>/dev/null)"
}
# A timeout used to mark both the issue pair and cQ judged while the machine kept them queued.
t_ovlretrytimeout() {
  ovlcsetup '[ -e "$STUB/first" ] || exit 124; echo NONE'
  printf '[%s,%s]\n' "$(issue 2 2026-01-01 P1)" "$(issue 4 2026-01-02 P1)" > "$STUB/issues.json"
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && overlap "$is" "" "$c" 3 && mv "$STUB/asked" "$STUB/first" \
    && overlap "$is" "" "$c" 3'
  unset CONVEYOR_OVERLAP_CMD
  [ "$RC" = 0 ] && grep -q '^#2 ' "$STUB/asked" && grep -q '^#4 ' "$STUB/asked" && grep -q '^cQ ' "$STUB/asked" \
    || fail "the next check after timeout missed #2, #4 or cQ (exit $RC): $(cat "$T/$CASE/run.out")"
}
# A lone issue skipped the check when its covering card had no issue. A block must free it even on an empty belt.
t_ovlissuecover() {
  ovlcsetup "printf '%s\n' NONE '#5 OUTCOME complete BY $OVB: same fix'"
  jq -c '.cards |= map(select(.id != "cQ"))' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" && mv "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "cQ was not taken out"
  printf '[%s]\n' "$(issue 5 2000-01-01T00:00:00Z P1)" > "$STUB/issues.json"
  ovlcturns 'echo "q1 $started"; upnext "$(asked)" | jq -r "length"
    cardrecline "$OVB" 0 blocked 2026-11-01T00:05:00Z "{\"result\":\"blocked\",\"reason\":\"tests: failed\"}"'
  grep -qx 'q1 0' "$T/$CASE/run.out" && grep -qx 0 "$T/$CASE/run.out" &&
    jq -es 'any(.[]; .issue == 5 and .step == "picked")' "$ST/cards.jsonl" >/dev/null \
    || fail "#5 did not wait just until $OVB blocked: $(cat "$T/$CASE/run.out")"
}
# The last covering card landed and the empty belt shortcut let cQ start without a second judgement.
t_ovlcoverland() {
  ovlcsetup "printf '%s\n' NONE 'cQ OUTCOME complete BY $OVB: same fix'"
  ovlcturns 'echo "q1 $(ovlcq)"; ovlcentry
    cardrecline "$OVB" 0 landed 2026-11-01T00:05:00Z "{\"sha\":\"$(git rev-parse HEAD)\",\"product\":false}"'
  grep -qx 'q1 0' "$T/$CASE/run.out" && [ "$(ovlcq)" = 0 ] &&
    grep -Fq "Depends on: $OVB" "$T/$CASE/run.out" &&
    jq -es --arg c "$OVB" 'map(.verdicts[0].did) == ["waits","held"] and .[1].history == [$c]' "$ST/overlap.jsonl" >/dev/null \
    || fail "cQ did not wait and get judged again after landing: $(cat "$T/$CASE/run.out" "$ST/overlap.jsonl")"
}
# A matching DEPENDS line must not pin #6 to an open issue after its covering build blocks.
t_ovlcoverboth() {
  setup "[$(issue 4 2000-01-01T00:00:00Z P1),$(issue 6 2000-01-02T00:00:00Z P1)]"
  qrec 4 > "$ST/cards.jsonl"
  export CONVEYOR_OVERLAP_CMD="printf '%s\n' '#6 DEPENDS #4: pick.sh' '#6 OUTCOME complete BY #4: same fix'"
  ovlcturns 'echo "q1 $started"
    cardrecline c0-4 4 blocked 2026-11-01T05:00:00Z "{\"result\":\"blocked\",\"reason\":\"tests: failed\"}"'
  grep -qx 'q1 0' "$T/$CASE/run.out" && jq -es 'any(.[]; .issue == 6 and .step == "picked")' "$ST/cards.jsonl" >/dev/null &&
    jq -e '.verdicts[0].did == "waits"' "$ST/overlap.jsonl" >/dev/null \
    || fail "#6 did not wait only for the build of #4: $(cat "$T/$CASE/run.out")"
}
# A ready card on control now must start before the judge can add a wait.
t_ovlcovernow() {
  local id=c20261101T000001-p-0
  ovlcsetup "printf '%s\n' NONE '$id OUTCOME complete BY $OVB: same fix'"
  jq --arg id "$id" '.cards[1].id = $id' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" &&
    mv "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "could not set the card id"
  loop control now "$id" >/dev/null || fail "control now $id was refused"
  ovlcturns 'echo "q1 $started"'
  grep -qx 'q1 1' "$T/$CASE/run.out" && [ "$(ovlcq "$id")" = 1 ] && [ ! -e "$STUB/asked" ] \
    || fail "control now $id did not skip the check: $(cat "$T/$CASE/run.out")"
}
# Judging #6 before its now pick could make it wait for #4. It must start without a check, then the next check judges #7 alone.
t_ovlnow() {
  setup "[$(issue 6 2000-01-01T00:00:00Z P1),$(issue 7 2000-01-02T00:00:00Z P1)]"
  loop control now 6 > /dev/null || fail "control now 6 was refused"
  echo '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded by the check's command
  printf '%s\n' 'cat > "$STUB/asked"' 'echo NONE' > "$STUB/judge"; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  ovlcturns '[ "$started" = 1 ] && [ "$n" = 6 ] && [ ! -e "$STUB/asked" ] || exit 1'
  unset CONVEYOR_OVERLAP_CMD
  local q; q=$(sed -n '/^# The queued issues$/,/^# The /p' "$STUB/asked" 2>/dev/null)
  [ "$RC" = 0 ] && grep -q '#7' <<<"$q" && ! grep -q '#6' <<<"$q" \
    || fail "the same-file check did not judge #7 alone, leaving #6 of the now list out (exit $RC): $(cat "$STUB/asked" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: semantic OUTCOME verdicts (none|marginal|large|complete) and covering refs were dropped or broke NONE
# admission; overlap() must log all valid verdicts, latency, and history ids to overlap.jsonl.
t_ovloutcomes() {
  ovlcsetup "printf '%s\n' 'NONE' '#7 OUTCOME complete BY c20261101T000500-p-12: already implements lock check' '#8 OUTCOME large BY #4: overlaps pick logic' '#9 OUTCOME none: distinct task' 'cQ OUTCOME marginal BY $OVB: touches related helper'"
  printf '[%s,%s,%s,%s]\n' "$(issue 4 2000-01-01T00:00:00Z P1)" "$(issue 7 2000-01-02T00:00:00Z P1)" "$(issue 8 2000-01-03T00:00:00Z P1)" "$(issue 9 2000-01-04T00:00:00Z P1)" > "$STUB/issues.json"
  printf '%s\n' \
    '{"card":"c4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","title":"Belt 4"}' \
    '{"card":"c20261101T000500-p-12","issue":12,"step":"picked","time":"2026-11-01T00:04:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","title":"Done 12"}' \
    '{"card":"c20261101T000500-p-12","issue":12,"step":"landed","time":"2026-11-01T00:05:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"abc1234567890","reason":""}' \
    '{"card":"c20261101T000300-p-13","issue":13,"step":"picked","time":"2026-11-01T00:02:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","title":"Already done 13"}' \
    '{"card":"c20261101T000300-p-13","issue":13,"step":"closed","time":"2026-11-01T00:03:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"ALREADY-DONE: fixed in lib/x.sh"}' >> "$ST/cards.jsonl"
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && overlap "$is" "" "$c" 4'
  unset CONVEYOR_OVERLAP_CMD
  [ "$RC" = 0 ] && [ -s "$ST/overlap.jsonl" ] || fail "overlap.jsonl missing or overlap failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -q '^# Recently finished work$' "$STUB/asked" && grep -q 'c20261101T000500-p-12 #12 (landed' "$STUB/asked" && grep -q 'c20261101T000300-p-13 #13 (already-done' "$STUB/asked" \
    || fail "prompt missing recently finished work section: $(cat "$STUB/asked")"
  jq -e --arg ovb "$OVB" '
    (has("mode") | not) and .admission == "NONE" and .rc == 0 and .error == null and .cli == "stub"
    and (.latencyMs | type == "number" and . >= 0) and (.sec | type == "number" and . >= 0)
    and (.history == ["c20261101T000500-p-12", "c20261101T000300-p-13"])
    and (.refused == [])
    and ([.verdicts[].did] == ["held","told","started","told"]) and (.verdicts | map(del(.did)) == [
      {target: "#7", targetKind: "issue", verdict: "complete", ref: "c20261101T000500-p-12", evidence: "already implements lock check"},
      {target: "#8", targetKind: "issue", verdict: "large", ref: "#4", evidence: "overlaps pick logic"},
      {target: "#9", targetKind: "issue", verdict: "none", ref: null, evidence: "distinct task"},
      {target: "cQ", targetKind: "card", verdict: "marginal", ref: $ovb, evidence: "touches related helper"}
    ])' "$ST/overlap.jsonl" >/dev/null || fail "unexpected overlap.jsonl record: $(cat "$ST/overlap.jsonl")"
}

# Partial matches started without telling the builder which work to avoid repeating.
t_ovlbrief() {
  ovlcsetup "printf '%s\n' NONE 'cQ OUTCOME marginal BY $OVB: shared helper' '#7 OUTCOME large BY $OVB: shared parser'"
  printf '[%s]\n' "$(issue 7 2000-01-01T00:00:00Z P1)" > "$STUB/issues.json"
  ovlcturns ':'
  [ "$RC" = 0 ] && [ "$(ovlcq)" = 1 ] && grep -q '^started .*7$' "$T/$CASE/run.out" ||
    fail "turnpick did not start both partial matches: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl" "$ST/overlap.jsonl")"
  fx_in 'cd "$R" && q=$(testcardissue cQ) && brief cQ "$q" build > "$STUB/q" &&
    c=$(jq -r "select(.issue == 7 and .step == \"picked\") | .card" "$ST/cards.jsonl") &&
    brief "$c" "$(jq -c ".[0]" "$STUB/issues.json")" build > "$STUB/seven"'
  [ "$RC" = 0 ] && grep -q "$OVB.*marginal.*shared helper" "$STUB/q" &&
    grep -q "$OVB.*large.*shared parser" "$STUB/seven" ||
    fail "missing covering work in the picked cards' briefs: $(cat "$T/$CASE/run.out" "$STUB/q" "$STUB/seven")"
  jq -es '[.[].verdicts[] | select(.did == "told") | .target] | unique == ["#7","cQ"]' "$ST/overlap.jsonl" >/dev/null ||
    fail "missing told actions: $(cat "$ST/overlap.jsonl")"
}

# Bug it catches: malformed OUTCOME lines (bad verdict, missing/spurious BY, unknown/self ref, unknown/duplicate target)
# were either silently accepted or broke valid DEPENDS admission control.
t_ovloutcomebad() {
  setup "[$(issue 4 2000-01-01T00:00:00Z P1),$(issue 7 2000-01-02T00:00:00Z P1),$(issue 8 2000-01-03T00:00:00Z P1)]"
  echo '{"card":"c4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' "printf '%s\n' '#7 DEPENDS #4: conveyor/lib/pick.sh' '#7 OUTCOME partial BY #4: bad' '#7 OUTCOME complete: no ref' '#7 OUTCOME none BY #4: extra' '#7 OUTCOME large BY #999: unknown' '#7 OUTCOME large BY #7: self' '#999 OUTCOME none: unknown target' '#8 OUTCOME none: first' '#8 OUTCOME marginal BY #4: second'" > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && overlap "$is" "" "$c" 2 && echo "ovln=${OVLN:-}"'
  unset CONVEYOR_OVERLAP_CMD
  [ "$RC" = 0 ] && grep -qx 'ovln=1' "$T/$CASE/run.out" || fail "valid DEPENDS admission broke on bad OUTCOME lines (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.admission == "DEPENDS" and (.verdicts == []) and (.refused | length == 8)
    and (.depends == [{q: 7, n: 4, file: "conveyor/lib/pick.sh"}])
    and ([.refused[].reason] | any(test("duplicate target #8")) and any(test("invalid covering ref #999")) and any(test("invalid covering ref #7")) and any(test("unknown target #999")) and any(test("malformed OUTCOME line")))' "$ST/overlap.jsonl" >/dev/null \
    || fail "refused OUTCOME lines not recorded cleanly: $(cat "$ST/overlap.jsonl")"
  grep -q 'conveyor: overlap outcome line .* refused' "$T/$CASE/run.out" || fail "refused OUTCOME lines were not reported on stderr: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: finished-work history treated every closed card as landed, included retries of active/queued work,
# dropped landed.tsv-only archived rows (first(empty)), failed to deduplicate by [time, card], or lacked a bound.
t_ovlhistory() {
  ovlcsetup 'echo NONE'
  printf '[%s,%s]\n' "$(issue 4 2000-01-01T00:00:00Z P1)" "$(issue 7 2000-01-02T00:00:00Z P1)" > "$STUB/issues.json"
  mkdir -p "$ST/archive"
  # Active belt #4, queued #7, queued entry cQ, belt entry eB; plus one card of each closure type.
  printf '%s\n' \
    '{"card":"c4-cur","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' \
    '{"card":"c4-old","issue":4,"step":"landed","time":"2026-11-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"aaa","reason":""}' \
    '{"card":"c7-old","issue":7,"step":"landed","time":"2026-11-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"bbb","reason":""}' \
    '{"card":"cQ-old","issue":0,"step":"picked","time":"2026-11-01T00:00:30Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","entry":"cQ","title":"Old cQ"}' \
    '{"card":"cQ-old","issue":0,"step":"landed","time":"2026-11-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"ccc","reason":""}' \
    '{"card":"eB-old","issue":0,"step":"picked","time":"2026-11-01T00:00:30Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","entry":"eB","title":"Old eB"}' \
    '{"card":"eB-old","issue":0,"step":"landed","time":"2026-11-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"ddd","reason":""}' \
    '{"card":"c-shut","issue":30,"step":"closed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"the issue was closed by hand while the card was blocked"}' \
    '{"card":"c-own","issue":31,"step":"closed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"shut by the owner"}' \
    '{"card":"c-eng","issue":32,"step":"closed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"shut by the engine"}' \
    '{"card":"c-mv","issue":0,"step":"closed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"moved out of its issue by the owner: not built"}' \
    '{"card":"c-wf","issue":33,"step":"closed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"Won'\''t fix: owner chose to end"}' \
    '{"card":"c-rep","issue":34,"step":"closed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"Replaced: the push block of x"}' \
    '{"card":"c-unk","issue":35,"step":"closed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"custom unknown closure"}' \
    '{"card":"c-blk","issue":36,"step":"blocked","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"blocked","sha":"","reason":"tests failed"}' \
    '{"card":"c-umb","issue":37,"step":"split","time":"2026-11-01T00:08:00Z","tokens":{"claude":0,"codex":0},"result":"split","sha":"","reason":""}' \
    '{"card":"c-umb","issue":37,"step":"closed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"split into #38, #39"}' \
    '{"card":"c20-a","issue":20,"step":"landed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"s1","reason":""}' \
    '{"card":"c20-z","issue":20,"step":"landed","time":"2026-11-01T00:09:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"s2","reason":""}' \
    '{"card":"c-ad","issue":40,"step":"closed","time":"2026-11-01T00:09:01Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"ALREADY-DONE: fixed earlier"}' \
    '{"card":"c-green","issue":0,"step":"closed","time":"2026-11-01T00:09:02Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"Main is no longer red for t_foo"}' \
    '{"card":"c-nn","issue":0,"step":"closed","time":"2026-11-01T00:09:03Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"Not needed: cases pass on main"}' \
    '{"card":"c-dm","issue":0,"step":"landed","time":"2026-11-01T00:09:04Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","done":"main"}' >> "$ST/cards.jsonl"
  printf '%s\n' \
    '{"card":"c-arch-ad","issue":41,"step":"picked","time":"2026-11-01T00:08:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","title":"Archived already done"}' \
    '{"card":"c-arch-ad","issue":41,"step":"closed","time":"2026-11-01T00:09:05Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"ALREADY-DONE: on main"}' > "$ST/archive/ended.jsonl"
  printf 'c-tsv-only\t42\tdeadbeef1234\t2026-11-01T00:09:06Z\n' > "$ST/landed.tsv"
  # Add 20 older landed cards to verify OVERLAP_HISTORY=20 bound drops the oldest ones.
  for i in $(seq 100 119); do
    printf '{"card":"c-old-%s","issue":%s,"step":"landed","time":"2026-11-01T00:02:%02dZ","tokens":{"claude":0,"codex":0},"result":"ok","sha":"s%s","reason":""}\n' "$i" "$i" "$((i - 100))" "$i" >> "$ST/cards.jsonl"
  done
  # The picker skips landed work. Give the judge the batch whose duplicates history must exclude.
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && qc="[\"cQ\"]" && bc=$(jq -cs "[.[0]]" "$ST/cards.jsonl") &&
    h=$(ovlhistory "$(turncards history)" "[7]" "[4]" "$qc" "$bc" "$is") &&
    overlapcall "[7]" "[4]" "$is" "$c" "$qc" "$bc" "$h"'
  unset CONVEYOR_OVERLAP_CMD
  [ "$RC" = 0 ] && [ -s "$ST/overlap.jsonl" ] || fail "overlap failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '
    .history as $h
    | ($h | length == 20)
    and ($h[0:6] == ["c-tsv-only", "c-arch-ad", "c-dm", "c-nn", "c-green", "c-ad"])
    and ($h | index("c20-z") != null and index("c20-a") == null)
    and (all(["c4-old","c7-old","cQ-old","eB-old","c-shut","c-own","c-eng","c-mv","c-wf","c-rep","c-unk","c-blk","c-umb","c-old-100","c-old-101","c-old-102","c-old-103","c-old-104","c-old-105","c-old-106"][]; . as $bad | $h | index($bad) == null))
  ' "$ST/overlap.jsonl" >/dev/null || fail "history filtering/dedup/bound wrong: $(jq -c .history "$ST/overlap.jsonl")"
}

# A duplicate must give its slot to the next ready issue, then start on the owner's release.
t_ovlheldissue() {
  ovlcsetup 'echo NONE
    for n in 5 6; do
      if grep -q "^#$n " "$STUB/asked"; then echo "#$n OUTCOME complete BY #12: same fix"; fi
    done'
  jq '.cards |= map(select(.id != "cQ"))' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" &&
    mv "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "cQ was not taken out"
  landed 12 >> "$ST/cards.jsonl"
  printf '[%s,%s,%s]\n' "$(issue 5 2000-01-01T00:00:00Z P1)" "$(issue 6 2000-01-02T00:00:00Z P1)" "$(issue 7 2000-01-03T00:00:00Z P1)" > "$STUB/issues.json"
  ovlcturns 'ctl | jq -e ".held == [5,6] and .covered[\"5\"].reason == \"Already done by #12: same fix\"" || exit 1
    locked control release 5 || exit 1' 3
  [ "$RC" = 0 ] && jq -es '[.[] | select(.step=="picked" and .issue>0) | .issue] == [7,5]' "$ST/cards.jsonl" >/dev/null &&
    jq -es '[.[].verdicts[].did] == ["held","held","started"]' "$ST/overlap.jsonl" >/dev/null ||
    fail "the landed duplicate took the slot or its release did not stick: $(cat "$T/$CASE/run.out" "$ST/overlap.jsonl")"
}

# Close as done must name the displayed commit and leave a done record for dependent parts.
t_ovlclose() {
  local id=c20261101T000100-p-0
  ovlcsetup "printf '%s\n' NONE '$id OUTCOME complete BY #12: same fix' '#5 OUTCOME complete BY #12: same fix'"
  landed 12 >> "$ST/cards.jsonl"
  jq --arg id "$id" '(.cards[] | select(.id=="cQ")).id = $id' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" &&
    mv "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "could not name the queued card"
  printf '[%s]\n' "$(issue 5 2000-01-01T00:00:00Z P1)" > "$STUB/issues.json"
  fx_in 'cd "$R" && is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" 3'
  [ "$RC" = 0 ] || fail "could not hold both targets: $(cat "$T/$CASE/run.out")"
  loop shut 5 --covered bad && fail "a stale commit closed #5"
  loop shut 5 --covered abc && grep -qx 5 "$STUB/closed" &&
    grep -qx -- '--comment Already done on main in abc.' "$STUB/close-comments" || fail "missing commit on issue close"
  loop shut "$id" --covered abc &&
    jq -es --arg id "$id" 'any(.[]; .card==$id and .step=="landed" and .done=="main" and (.reason | contains("abc")))' "$ST/cards.jsonl" >/dev/null &&
    jq -e --arg id "$id" 'any(.cards[]; .id==$id and .card==$id and (.held | not))' "$ST/testactions/cards.json" >/dev/null ||
    fail "the queued card was not shut as done on main in abc"
}

# Editing a released card on an unchanged belt must invalidate the override.
t_ovlheldedit() {
  ovlcsetup "printf '%s\n' NONE 'cQ OUTCOME complete BY #12: same fix'"
  landed 12 >> "$ST/cards.jsonl"
  fx_in 'cd "$R" && . "$CODE/lib/testcardact.sh" && is=$(asked) && c=$(ctl) &&
    overlap "$is" "" "$c" && testcardact release cQ &&
    overlap "$is" "" "$c" &&
    jq "(.cards[] | select(.id==\"cQ\")).body += \" More work.\"" "$TACARDS" > "$TACARDS.new" &&
    mv "$TACARDS.new" "$TACARDS" && overlap "$is" "" "$c"'
  [ "$RC" = 0 ] && jq -es 'map(.verdicts[0].did) == ["held","started","held"]' "$ST/overlap.jsonl" >/dev/null &&
    jq -e '.cards[] | select(.id=="cQ" and .held)' "$ST/testactions/cards.json" >/dev/null ||
    fail "the override failed to follow the released text: $(cat "$T/$CASE/run.out" "$ST/overlap.jsonl")"
}

# A landed duplicate used to start instead of leaving the queue held.
t_ovloutcomesched() {
  ovlcsetup "printf '%s\n' 'NONE' 'cQ OUTCOME complete BY c20261101T000500-p-12: exact duplicate outcome'"
  echo '{"card":"c20261101T000500-p-12","issue":12,"step":"landed","time":"2026-11-01T00:05:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"abc123","reason":""}' >> "$ST/cards.jsonl"
  ovlcturns 'echo "q1 $(ovlcq)"'
  unset CONVEYOR_OVERLAP_CMD
  [ "$RC" = 0 ] && grep -qx 'q1 0' "$T/$CASE/run.out" && [ "$(ovlcq)" = 0 ] \
    && jq -e '.cards[] | select(.id=="cQ" and .held and .covered.sha=="abc123")' "$ST/testactions/cards.json" >/dev/null \
    && [ "$(ovlcentry)" = '{"body":"Change ovlpick() in conveyor/lib/pick.sh too.","ovlDeps":null}' ] \
    || fail "cQ was not held for a landed card (exit $RC): entry $(ovlcentry); $(cat "$T/$CASE/run.out")"
  jq -e '.admission == "NONE" and .verdicts == [{target: "cQ", targetKind: "card", verdict: "complete", ref: "c20261101T000500-p-12", evidence: "exact duplicate outcome", did:"held"}]' "$ST/overlap.jsonl" >/dev/null \
    || fail "turnpick() did not record OUTCOME complete in overlap.jsonl: $(cat "$ST/overlap.jsonl")"
}

# A parent on the belt was credited with its own part's work.
t_ovloutcomeparent() {
  ovlcparent "printf '%s\n' 'NONE' 'cQ OUTCOME complete BY #5: parent'"
  ovlcturns 'echo "q1 $(ovlcq)"; mv "$STUB/asked" "$STUB/first"'
  unset CONVEYOR_OVERLAP_CMD
  grep -qx 'q1 1' "$T/$CASE/run.out" || fail "cQ did not start beside its parent"
  jq -es 'any(.[]; .verdicts == [] and .refused[0].text == "cQ OUTCOME complete BY #5: parent"
    and .refused[0].reason == "invalid covering ref #5")' "$ST/overlap.jsonl" >/dev/null \
    || fail "parent verdict not refused: $(cat "$ST/overlap.jsonl")"
  grep -Fq 'cQ (part of #5)' "$STUB/first" && grep -Fq 'Queued work never counts' "$STUB/first" \
    || fail "prompt omitted the parent of cQ or allowed queued work"
}

# A landed part can cover its sibling but cannot cover the parent by its card or entry id.
t_ovloutcomesibling() {
  ovlcsetup "printf '%s\n' 'NONE' '#7 OUTCOME complete BY cDone: own part' '#7 OUTCOME large BY eDone: same part' '#7 OUTCOME marginal BY $OVB: active part' 'cQ OUTCOME complete BY eDone: sibling' 'cQ OUTCOME large BY cEmpty: no commit' 'cQ OUTCOME marginal BY #9: closed'"
  printf '[%s]\n' "$(issue 7 2000-01-02T00:00:00Z P1)" > "$STUB/issues.json"
  printf '%s\n' \
    '{"card":"cSplit","issue":7,"step":"split","result":"split","split":{"cards":["eDone","eB","cQ"]}}' \
    '{"card":"cDone","issue":0,"step":"picked","entry":"eDone"}' \
    '{"card":"cDone","issue":0,"step":"landed","result":"ok","sha":"deadbeef"}' \
    '{"card":"cEmpty","issue":0,"step":"landed","result":"ok","sha":""}' \
    '{"card":"cClosed","issue":9,"step":"closed","result":"ok","reason":"ALREADY-DONE: on main"}' >> "$ST/cards.jsonl"
  # The picker holds a split parent, so give the judge a batch that includes it.
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) &&
    qc="[\"cQ\"]" && bc=$(jq -cs "[.[0]]" "$ST/cards.jsonl") &&
    h=$(ovlhistory "$(turncards history)" "[7]" "[]" "$qc" "$bc" "$is") &&
    overlapcall "[7]" "[]" "$is" "$c" "$qc" "$bc" "$h"'
  unset CONVEYOR_OVERLAP_CMD
  jq -e '.queued == [7] and [.verdicts[].ref] == ["eDone"] and [.refused[].reason] ==
    ["invalid covering ref cDone","invalid covering ref eDone","invalid covering ref '"$OVB"'","invalid covering ref cEmpty","invalid covering ref #9"]' \
    "$ST/overlap.jsonl" >/dev/null || fail "wrong split verdicts: $(cat "$ST/overlap.jsonl")"
  grep -Fq 'cDone (part of #7)' "$STUB/asked" && grep -Fq "$OVB (part of #7)" "$STUB/asked" \
    || fail "prompt lost a finished or active part"
}

# An unreadable answer used to disappear behind a generic admission error.
t_ovloutcomeunreadable() {
  ovlcsetup 'echo "unreadable verdict"'
  ovlcturns 'echo "q1 $(ovlcq)"'
  unset CONVEYOR_OVERLAP_CMD
  grep -qx 'q1 1' "$T/$CASE/run.out" && jq -es '.[0].refused[0].text == "unreadable verdict"' "$ST/overlap.jsonl" >/dev/null \
    || fail "unreadable answer stopped cQ or lost the refusal: $(cat "$T/$CASE/run.out")"
}

# A queued card or issue used to cover later work before it even started.
t_ovloutcomequeued() {
  ovlcsetup "printf '%s\n' 'NONE' 'cF OUTCOME complete BY cQ: same fix' 'cQ OUTCOME large BY #7: matches queued issue' 'cQ OUTCOME marginal BY cF: later card' '#7 OUTCOME marginal BY cQ: later card'"
  ovlcadd cF 'Split part F' 2026-11-01T00:00:02Z
  printf '[%s,%s]\n' "$(issue 4 2000-01-01T00:00:00Z P1)" "$(issue 7 2000-01-02T00:00:00Z P1)" > "$STUB/issues.json"
  echo '{"card":"c4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' >> "$ST/cards.jsonl"
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && overlap "$is" "" "$c" 3'
  unset CONVEYOR_OVERLAP_CMD
  [ "$RC" = 0 ] && [ -s "$ST/overlap.jsonl" ] || fail "overlap failed (exit $RC): $(cat "$T/$CASE/run.out")"
  ! grep -q 'exactly one line:' "$STUB/asked" && ! grep -q 'and nothing else:' "$STUB/asked" \
    || fail "prompt still contains contradictory NONE/DEPENDS wording: $(head -n 25 "$STUB/asked")"
  jq -e '
    .queuedCards == ["cQ", "cF"]
    and .verdicts == []
    and ([.refused[].reason] == ["invalid covering ref cQ", "invalid covering ref #7", "invalid covering ref cF", "invalid covering ref cQ"])
  ' "$ST/overlap.jsonl" >/dev/null || fail "queued-card outcome refs wrong: $(cat "$ST/overlap.jsonl")"
}

# A pinned Haiku goes stale, and logging the alias instead of the answer's ID loses the price.
t_ovlmodel() {
  ovlcsetup 'echo NONE'
  unset CONVEYOR_OVERLAP_CMD
  echo NONE > "$STUB/claude-answer"
  loop control model claude claude-sonnet-4-5 medium >/dev/null || fail "control model not set"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && overlap "$is" "" "$c" 2'
  [ "$RC" = 0 ] && [ -s "$ST/overlap.jsonl" ] || fail "overlapcall with claude stub failed (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -q -- '--model haiku ' "$STUB/ask-args" || fail "askmodel() did not request haiku: $(cat "$STUB/ask-args" 2>&1)"
  jq -e '.model == "claude-haiku-fixture" and .cli == "claude"' "$ST/overlap.jsonl" >/dev/null \
    || fail "overlap.jsonl did not record Claude's resolved ID: $(cat "$ST/overlap.jsonl")"
}

# Bug it catches (#3916): with an Antigravity builder listed low..xhigh, askmodel() took the last entry (-xhigh) and
# agyexec() dropped --effort low, so overlapcall() ran at xhigh and logged effort "low". It must use -low when listed
# and keep the builder's model when -low is not listed.
t_ovlmodelagy() {
  ovlcsetup 'echo NONE'; agystub
  unset CONVEYOR_OVERLAP_CMD
  printf '%s\n' 'echo '\''{"event":"result","result":{"status":"SUCCESS","response":"NONE","num_turns":1,"usage":{"input_tokens":10,"output_tokens":2}}}'\''' > "$STUB/agy-cmd"
  jq -cn '{at: (now | floor), clis: {antigravity: ["gemini-4-neon-low", "gemini-4-neon-medium", "gemini-4-neon-high", "gemini-4-neon-xhigh"]}, px: false}' > "$ST/clis.json" || fail "clis report not written"
  jq -c '.model = {cli: "antigravity", model: "gemini-4-neon-xhigh"}' "$ST/control.json" > "$ST/control.new" \
    && mv "$ST/control.new" "$ST/control.json" || fail "control model not updated"
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && overlapcall "[]" "[]" "$is" "$c" '\''["cQ"]'\'' '\''[{"card":"'"$OVB"'","title":"Split part B","entry":"eB"}]'\'''
  [ "$RC" = 0 ] && [ -s "$ST/overlap.jsonl" ] || fail "overlapcall with agy stub (-low listed) failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(awk '$0 == "--model" { getline; print }' "$STUB/agy-args")" = gemini-4-neon-low ] \
    || fail "agy stub did not get gemini-4-neon-low: $(cat "$STUB/agy-args" 2>&1)"
  jq -e '.model == "gemini-4-neon-low" and .cli == "antigravity" and .rc == 0' "$ST/overlap.jsonl" >/dev/null \
    || fail "overlap.jsonl did not record gemini-4-neon-low: $(cat "$ST/overlap.jsonl")"
  rm -f "$ST/overlap.jsonl" "$STUB/agy-args"
  # An empty report used to substitute a built-in list that offered -low.
  jq -cn '{at: (now | floor), clis: {antigravity: []}, px: false}' > "$ST/clis.json" || fail "clis report not written"
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) && overlapcall "[]" "[]" "$is" "$c" '\''["cQ"]'\'' '\''[{"card":"'"$OVB"'","title":"Split part B","entry":"eB"}]'\'''
  [ "$RC" = 0 ] && [ -s "$ST/overlap.jsonl" ] || fail "overlapcall with agy stub (no -low) failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(awk '$0 == "--model" { getline; print }' "$STUB/agy-args")" = gemini-4-neon-xhigh ] \
    || fail "agy stub did not keep builder model gemini-4-neon-xhigh when -low is not listed: $(cat "$STUB/agy-args" 2>&1)"
  jq -e '.model == "gemini-4-neon-xhigh" and .cli == "antigravity" and .rc == 0' "$ST/overlap.jsonl" >/dev/null \
    || fail "overlap.jsonl did not record gemini-4-neon-xhigh: $(cat "$ST/overlap.jsonl")"
}
