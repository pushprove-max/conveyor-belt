#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card files its follow-ups after it lands (landfile(), lib/cardland.sh), not before land().
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
# shellcheck disable=SC2154 # p is set by drypicks() in helpers/deps.sh
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"

# The line numbers of card #7's <step> lines in the record, one a line.
fuat() { jq -r 'select(.issue == 7) | .step' "$ST/cards.jsonl" | grep -nx "$1" | cut -d: -f1; }

# #2745 D1: another card lands while the card files its follow-up. Bug it catches: the card filed before land(), so
# that landing refused it as STALE; it withdrew the follow-up, was fitted again and filed it again. Card #7's first
# review is a NO-GO of one new P3, its last review (loopstop(): new-p2), so it lands with that one finding to file; the
# judge is off. The gh stub's issue create commits to main, as a second card's landing moves it, at the point the old
# order filed.
t_fulandmoved() {
  judging "[$(issue 7 2026-01-01 P1)]" off
  printf '%s\n' '[P3] a.txt:1 the name says count but holds a sum. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'echo two >> a.txt' > "$STUB/build"
  echo 'rm -f "$STUB/create-cmd"; echo other > "$R/other.txt" && git -C "$R" add other.txt && git -C "$R" commit -qm "card 8 lands (#8)"' > "$STUB/create-cmd"
  # The order of the landing and the filing is card()'s own (cardland(), then landfile()), which no function makes alone.
  rulecard 7
  [ "$(jq -r 'select(.issue == 7) | .step' "$ST/cards.jsonl" | grep -cx landed)" = 1 ] && [ "$(fuat filed | wc -l)" -eq 1 ] \
    && [ "$(wc -l < "$STUB/filed")" -eq 1 ] && [ ! -e "$STUB/closed" ] && [ "$(st 'select(.step == "filed") | .followups | tojson')" = '[100101]' ] \
    && [ "$(fuat filed)" -gt "$(fuat landed)" ] && [ "$(st 'select(.step == "landed") | has("followups")')" = false ] \
    && [ "$(st 'select(.step == "landed") | .leftover')" = true ] && git -C "$R" show main:a.txt | grep -qx two && git -C "$R" show main:other.txt | grep -qx other \
    || fail "card #7 (one P3 to file) with a commit to main at its issue create was not landed once, then filed once with its one follow-up never closed: steps $(st 'select(.issue == 7) | .step' | tr '\n' ' '); filed $(cat "$STUB/filed" 2>&1); closed $(cat "$STUB/closed" 2>&1)"
}

# Picks #7 and runs its card (rulecard), with $STUB/move-cmd run once at its first landing, in landextra(), the
# last call before land() (after cardland() read the passed mark), as another card lands then: main moves after the
# card's checks and tests, so that land() refuses it. The refusal, the fit onto main and the landing after it are
# card()'s own order (cardland(), then the fit, then cardland() again, then landfile()), which no function makes alone.
# With $STUB/turnmove-cmd, that runs once too, as the checks of the card's landing turn start (turnchecks(), landturn():
# issue 2747): main moves again, so the turn ends stale, not landed.
rulemoved() {
  rulecard 7 'eval "$(declare -f landextra | sed "1s/^landextra/landextra0/")"
    landextra() { [ -e "$STUB/moved" ] || { : > "$STUB/moved"; (cd "$R" && . "$STUB/move-cmd") >&2; }; landextra0 "$@"; }
    eval "$(declare -f turnchecks | sed "1s/^turnchecks/turnchecks0/")"
    turnchecks() { [ ! -e "$STUB/turnmove-cmd" ] || [ -e "$STUB/turnmoved" ] || { : > "$STUB/turnmoved"; (cd "$R" && . "$STUB/turnmove-cmd") >&2; }; turnchecks0 "$@"; }'
  [ -e "$STUB/moved" ] || fail "main was not moved before #7's land(): $(tail -n 20 "$T/$CASE/run.out")"
}
# Card #7's review, land (a refusal: a landing is "landed"), landed and filed steps, in the record's order, each with a space after it.
fuorder() { st 'select(.issue == 7 and (.step | IN("review", "land", "landed", "filed"))) | .step' | tr '\n' ' '; }

# #2746 D1: land() refuses the card once as STALE, then it lands. Bug it catches: the land loop withdrew (unfile()) the
# follow-up its card had filed on each refusal and filed it again at the next landing, so one finding's issue was
# opened, closed and opened again. Card #7's one review is a NO-GO of one new P3, which it lands with; main gets
# other.txt before its first land(), and again.txt in the landing turn that follows, which would land it with no refusal.
t_fulandstale() {
  judging "[$(issue 7 2026-01-01 P1)]" off
  printf '%s\n' '[P3] a.txt:1 the name says count but holds a sum. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'echo two >> a.txt' > "$STUB/build"
  echo 'echo other > other.txt && git add other.txt && git commit -qm "card 8 lands (#8)"' > "$STUB/move-cmd"
  echo 'echo again > again.txt && git add again.txt && git commit -qm "card 9 lands (#9)"' > "$STUB/turnmove-cmd"
  rulemoved
  [ "$(st 'select(.issue == 7 and .step == "land" and .result == "refused") | .reason')" = stale ] && [ "$(fuorder)" = 'review land landed filed ' ] \
    && [ "$(wc -l < "$STUB/filed")" -eq 1 ] && [ ! -e "$STUB/closed" ] && [ "$(st 'select(.step == "filed") | .followups | tojson')" = '[100101]' ] \
    && git -C "$R" show main:a.txt | grep -qx two && git -C "$R" show main:other.txt | grep -qx other \
    || fail "card #7 (one P3 to file), refused once as STALE, was not landed once, then filed once with its one follow-up never closed: steps $(st 'select(.issue == 7) | [.step, .result] | join(":")' | tr '\n' ' '); filed $(cat "$STUB/filed" 2>&1); closed $(cat "$STUB/closed" 2>&1)"
}

# #2746 D2: an ordered card goes past the card and lands before its first land(), which refuses it, so it is reviewed
# again on main as it is now, and that review is a NO-GO of another finding. Bug it catches: the follow-up of the first
# review stayed filed (it was withdrawn only on a refusal), or was filed and then withdrawn; only the last review's
# finding is filed, after the landing, and no issue is closed. The move marks the claim passed as an ordered card's
# claim marks it (claim, pylib/claim/state.py: passed, no fit) and commits other.txt to main.
t_fulandreview() {
  judging "[$(issue 7 2026-01-01 P1)]" off
  printf '%s\n' '[P3] a.txt:1 the name says count but holds a sum. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  printf '%s\n' '[P3] a.txt:2 the total skips the last row. Proof: a.txt:2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.2"
  echo 'echo two >> a.txt' > "$STUB/build"
  echo 'jq -c ". + {passed: true} | del(.fit)" "$wt.claim" > "$wt.claim.new" && mv -f "$wt.claim.new" "$wt.claim"
    echo other > other.txt && git add other.txt && git commit -qm "card 8 lands (#8)"' > "$STUB/move-cmd"
  rulemoved
  [ "$(fuorder)" = 'review land review landed filed ' ] && [ "$(st 'select(.issue == 7 and .step == "land") | .result')" = refused ] && [ "$(wc -l < "$STUB/reviews")" -eq 2 ] \
    && [ "$(wc -l < "$STUB/filed")" -eq 1 ] && grep -q 'the total skips the last row' "$STUB/filed" && ! grep -q 'holds a sum' "$STUB/filed" && [ ! -e "$STUB/closed" ] \
    || fail "card #7, refused once and reviewed again with a NO-GO of another finding, did not file that finding alone, once, after it landed, with no issue closed: steps $(st 'select(.issue == 7) | [.step, .result] | join(":")' | tr '\n' ' '); reviews $(wc -l < "$STUB/reviews" 2>&1); filed $(cat "$STUB/filed" 2>&1); closed $(cat "$STUB/closed" 2>&1)"
}

# #8 and a card with no GitHub issue say `Depends on: #7`. A pick and the Board's queue read while card #7 files its
# follow-up (the gh stub's issue create), after its landed line and before its filed line, with #7 closed by then (a
# push's `Closes #7` closes it while the filing runs). Bug it catches: the landed line made #7 done, or its close let
# them go, though no card line named its follow-up yet, so that pick took #8, and the Board's queue showed both ready,
# before #7's follow-ups (filingnow(), DEPS in lib/prompts.sh, and pylib/snapshot/cards.py).
# After the filed line, a list of open issues whose read began in that line's second can lack the follow-up (the gh
# stub lists none of them): bug it catches: a pick on that list took #8 before #7's follow-up. A list read a second
# later lets both go.
t_fulandwaits() {
  judging "[$(issue 7 2026-01-01 P1), $(dep "$(issue 8 2026-01-02 P2)" 'Depends on: #7')]" off
  printf '%s\n' '[P3] a.txt:1 the name says count but holds a sum. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'echo two >> a.txt' > "$STUB/build"
  local e ft fu tc=c20261102T000001-sample-0; e="env CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' timeout $(loadlimit 60) bash '$SRC/conveyor.sh'"
  # The card with no GitHub issue joins at the filing: before, the pick of card #7 would take it first.
  printf '%s\n' 'rm -f "$STUB/create-cmd"' "jq -c 'map(select(.number != 7))' '$STUB/issues.json' > '$STUB/i.new' && mv '$STUB/i.new' '$STUB/issues.json'" \
    "mkdir -p '$ST/testactions' && jq -cn '{cards: [{id: \"$tc\", card: null, title: \"T\", time: \"2026-11-02T00:00:01Z\", body: \"Depends on: #7\", label: \"Foreman order\"}]}' > '$ST/testactions/cards.json'" \
    "$e pick --dry --issues '$STUB/issues.json' --state '$ST' > '$STUB/midpick' 2>&1" \
    "$e snapshot --fresh 2> '$STUB/midsnap.err' | jq -c '[(.queue.waiting | map([.issue, .waitsFor])), .queue.cards[0].waitsFor]' > '$STUB/midsnap' 2>&1" > "$STUB/create-cmd"
  # The order of the landing and the filing is card()'s own (cardland(), then landfile()), which no function makes alone.
  rulecard 7
  [ "$(st 'select(.step == "landed") | .filing')" = true ] && [ "$(fuat filed)" -gt "$(fuat landed)" ] && [ -s "$STUB/midsnap" ] \
    || fail "card #7 did not land with filing, then file its follow-up: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  [ -z "$(cat "$STUB/midpick")" ] && [ "$(cat "$STUB/midsnap")" = '[[[8,[7]]],[7]]' ] \
    || fail "#8 or card $tc (Depends on: #7) was picked, or not shown waiting on #7, while #7, closed, filed its follow-up after its landing: pick '$(cat "$STUB/midpick")', waiting $(cat "$STUB/midsnap") $(cat "$STUB/midsnap.err")"
  ft=$(st 'select(.step == "filed") | .time'); fu=$(st 'select(.step == "filed") | .followups[0]')
  jq -c --arg t "$ft" 'map(.readAt = $t)' "$STUB/issues.json" > "$STUB/stale.json"
  jq -c --arg t "$ft" 'map(.readAt = ($t | fromdate + 1 | todate))' "$STUB/issues.json" > "$STUB/fresh.json"
  [ -z "$(loop pick --dry --issues "$STUB/stale.json" --state "$ST")" ] \
    || fail "#8 was picked on a list of open issues read in the second of #7's filed line, which can lack its follow-up"
  # Bug it catches: the wait on #7 ended at the filed line, and none on its follow-up took its place: #8 was ready on a
  # list read after that line with the follow-up open in it.
  jq -c --argjson f "$(issue "$fu" 2026-01-03)" '.[0].readAt as $t | . + [$f | .readAt = $t]' "$STUB/fresh.json" > "$STUB/fuopen.json"
  fx_in 'upnext "$(cat "$STUB/fuopen.json")" "" all | jq -c "map(select(.number == 8) | .waits)"'
  [ -n "$fu" ] && [ "$(cat "$T/$CASE/run.out")" = "[[$fu]]" ] \
    || fail "#8 does not wait on #7's follow-up #$fu alone, open in a list read after #7's filed line (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(loop pick --dry --issues "$STUB/fresh.json" --state "$ST")" = 8 ] || fail "#8 was not picked on a list read after #7's filed line, its follow-up closed"
}

# The pick of the cards with no GitHub issue (testpick(), the real one, under the lock; a dry pick does not run it)
# reads the same rule: a card whose `Depends on: #7` names card c0-7's issue waits while that card files (its landed
# line with filing, no filed line yet) and #7 is closed, then on a list read in its filed line's second, and is picked
# on one read a second later. Bug it catches: testpick() read #7 as done, or as closed, so it took the card first.
# After the filed line it also waits on an empty list (a push closed #7, the last open issue), which has no readAt and
# can be older than follow-up #100101, and on a list read later with #100101 open in it. Bugs it catches: the empty
# list ended the wait on #7; the filed line ended it and no wait on #100101 took its place.
t_fulandtcwait() {
  setup '[]'; mkdir -p "$ST/testactions"
  local tc=c20261102T000001-sample-0 t=2026-11-01T00:00:00Z
  { fuline 7 picked '{"title": "seven"}'; fuline 7 landed '{"sha": "abc", "product": false, "leftover": true, "filing": true}'; } > "$ST/cards.jsonl"
  jq -cn --arg c "$tc" '{cards: [{id: $c, card: null, title: "T", time: "2026-11-02T00:00:01Z", body: "Depends on: #7", label: "Foreman order"}]}' > "$ST/testactions/cards.json"
  # testpick() given a list of open issues, #7 not in it, whose read began at <time>: #8, and each <number> given.
  at() { local t=$1; shift; jq -cs --arg t "$t" 'map(.readAt = $t)' <(issue 8 2026-01-02; for i in "$@"; do issue "$i" 2026-01-03; done) > "$STUB/at.json" \
    && fx_in 'locked testpick "$(cat "$STUB/at.json")"'; }
  at "$t"
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] || fail "card $tc was picked while card c0-7 of #7, closed, filed its follow-ups (exit $RC): $(cat "$T/$CASE/run.out")"
  fuline 7 filed '{"followups": [100101]}' >> "$ST/cards.jsonl"
  at "$t"
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] || fail "card $tc was picked on a list read in the second of #7's filed line (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'locked testpick "[]"'
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] || fail "card $tc was picked on an empty list of open issues, which has no readAt, with #7's follow-up #100101 not landed (exit $RC): $(cat "$T/$CASE/run.out")"
  at 2026-11-01T00:00:01Z 100101
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] || fail "card $tc was picked on a list read after #7's filed line with its follow-up #100101 open in it (exit $RC): $(cat "$T/$CASE/run.out")"
  at 2026-11-01T00:00:01Z
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$tc 0 false" ] || fail "card $tc was not picked on a list read after #7's filed line (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A card that landed, then failed to file its follow-ups (a blocked line with filing), then pushed stays blocked in
# health's blocked list, which the Foreman reads (health(), lib/views.sh, and pylib/snapshot/health.py); a blocked line
# with no filing before a push (a loop restart blocked a card that had landed) does not. Bug it catches: the pushed line
# hid the filing failure, so health read the card as landed. Bug it catches too: c0-4, a filing failure recorded before
# blocked lines had filing (no filing, the filing failure's reason), was hidden by its pushed line.
t_fulandhealth() {
  setup '[]'; mkdir -p "$ST"
  local i old='the card landed, but the engine could not file its follow-ups. The findings are in the kept review: x'
  for i in 4 5 6; do fuline "$i" picked '{"title": "t"}'; fuline "$i" landed '{"sha": "abc", "product": false, "leftover": true, "filing": true}'
    fuline "$i" blocked "$(jq -cn --arg r "$([ "$i" = 4 ] && echo "$old" || echo "r$i")" --arg k "kept/c0-$i" --argjson f "$([ "$i" = 5 ] && echo true || echo null)" \
      '{result: "blocked", reason: $r, kept: $k} + (if $f then {filing: true} else {} end)')"; fuline "$i" pushed '{"sha": "abc"}'; done > "$ST/cards.jsonl"
  [ "$(loop health | jq -c '[.blocked[] | [.card, .reason]]')" = "$(jq -cn --arg o "$old" '[["c0-4", $o], ["c0-5", "r5"]]')" ] \
    || fail "health's blocked list of c0-4 (landed, blocked with a filing failure's reason and no filing, pushed), c0-5 (blocked with filing) and c0-6 (no filing, another reason) is not c0-4 and c0-5: $(loop health | jq -c .blocked)"
}

# A power cut stops card c0-7 after its landed line with filing, before its filed line; c0-6, the same, still runs.
# The next loop's revive() gives c0-7 the blocked line with filing (revivefiling(), lib/gonewt.sh), its lines kept and
# #7 not given back, and leaves c0-6 as it is. Bug it catches: revive() skipped a landed card, so #8 (`Depends on: #7`)
# waited for good on #7's filing, which never ended, also once #7 was closed.
t_fulandgone() {
  local alive ended s i
  setup "[$(dep "$(issue 8 2026-01-02 P2)" 'Depends on: #7')]"; mkdir -p "$ST"
  sleep 600 & alive=$!; sleep 0 & ended=$!; wait $ended # sleep: stand-ins for two cards' processes, one alive and one ended
  s=$(p_started $alive)
  for i in 6 7; do fuline "$i" picked '{"title": "t"}'; fuline "$i" worktree "{\"pid\": $([ "$i" = 6 ] && echo "$alive" || echo "$ended"), \"started\": \"$s\"}"
    fuline "$i" landed '{"sha": "abc", "product": false, "leftover": true, "filing": true}'; done > "$ST/cards.jsonl"
  fx_in 'revive ""; printf "%s" "$FILINGGONE" > "$STUB/why"'
  kill $alive; wait $alive 2>/dev/null
  [ -s "$STUB/why" ] && [ "$(st 'select(.step == "blocked") | [.card, .filing, .reason] | tojson')" = "$(jq -cn --rawfile w "$STUB/why" '["c0-7", true, $w]')" ] \
    && [ "$(st 'select(.issue == 7) | .step' | tr '\n' ' ')" = 'picked worktree landed blocked ' ] && [ "$(st 'select(.issue == 6) | .step' | tr '\n' ' ')" = 'picked worktree landed ' ] \
    || fail "revive() did not block c0-7 alone, gone while it filed, with filing (exit $RC): $(st '[.card, .step] | join(":")' | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  [ "$(loop pick --dry --issues "$STUB/issues.json" --state "$ST")" = 8 ] || fail "#8 still waits on #7, closed, whose filing revive() ended"
}

# The card line <step> of card c0-<issue>, with <more json> added.
fuline() { # <issue> <step> [more json]
  jq -cn --argjson n "$1" --arg s "$2" --argjson m "${3:-"{}"}" '{card: "c0-\($n)", issue: $n, step: $s, time: "2026-11-01T00:00:00Z",
    tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $m'
}

# A last NO-GO below the depth cap with only an UNPROVEN line has nothing to file, so it blocks before land() (fileable(),
# lib/followups.sh). Bug it catches: the filing moved after the landing, so that card reached main before followups()
# refused its review.
t_fulandnofile() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo two >> a.txt' b.txt base
  printf '%s\n' 'UNPROVEN: b.txt may be read before it is written' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'releasewait() { :; }; landwait() { :; }
    c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") last=1 isfu="" res=NO-GO merged="" earlier="" br="" mates=(); cardland'
  [ "$(st 'select(.issue == 7 and .step == "blocked") | .reason')" = 'the last review said NO-GO and named no finding to file: UNPROVEN: b.txt may be read before it is written' ] \
    && [ -z "$(st 'select(.issue == 7 and .step == "landed")')" ] && ! git -C "$R" show main:a.txt | grep -qx two && [ ! -e "$STUB/filed" ] \
    || fail "a last NO-GO below the depth cap with only an UNPROVEN line was not blocked before it landed (exit $RC): $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
}

# With followupissues off, the follow-ups of a landed card of #7 are cards with no GitHub issue, whose Depends on:
# line names the parent that has landed: followups() starts each held and releases them once all are filed. The pick
# (testpick(), the real one, under the lock) runs while the second of two cards is filed (FUMAX 1), and that filing
# fails. Bug it catches: the first card was unheld, so that pick took it, and the failure's withdrawal (tcdrop()) left
# the picked card on the belt. A second filing that does not fail leaves both cards released, and the pick takes one.
t_fulandheld() {
  setup "[$(issue 7 2026-01-01)]"; loop control rules followupissues=off > /dev/null || fail "control rules followupissues=off was refused"
  # The parent's card id has the form a Depends on: line takes (the pick reads c0-7 as no card id), and its landed line
  # names main's commit: one main does not hold is no landing to a pick (offmain(), lib/lane.sh).
  local pc=c20261101T000000-main-7
  mkdir -p "$ST"; { fuline 7 picked '{"title": "seven"}'; fuline 7 landed "{\"sha\": \"$(git -C "$R" rev-parse HEAD)\", \"product\": false, \"leftover\": true}"; } \
    | jq -c --arg c "$pc" '.card = $c' > "$ST/cards.jsonl"
  printf '%s\n' '[P1] a.txt:1 the sum skips the last row. Proof: a.txt:1' '[P1] a.txt:2 the count is off by one. Proof: a.txt:2' 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'eval "$(declare -f tcadd | sed "1s/^tcadd/tcadd0/")"
    tcadd() { [ ! -e "$STUB/one" ] || { locked testpick "[]" > "$STUB/midpick" 2>&1; return 1; }; touch "$STUB/one"; tcadd0 "$@" | tee "$STUB/first"; }
    FUMAX=1; followups '"$pc"' "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" != 0 ] && [ -s "$STUB/first" ] && [ -e "$STUB/midpick" ] && [ ! -s "$STUB/midpick" ] && [ "$(jq -c '.cards' "$ST/testactions/cards.json")" = '[]' ] \
    && [ -z "$(st 'select(.step == "picked" and .issue != 7)')" ] \
    || fail "a pick while the second follow-up card of $pc was filed took the first ($(cat "$STUB/first" 2>&1)), or the failed filing left a card (exit $RC): $(cat "$T/$CASE/run.out") pick: $(cat "$STUB/midpick" 2>&1) cards: $(cat "$ST/testactions/cards.json" 2>&1)"
  fx_in 'FUMAX=1; followups '"$pc"' "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" > /dev/null && locked testpick "[]"'
  [ "$RC" = 0 ] && [ "$(jq -c '.cards | map(.held)' "$ST/testactions/cards.json")" = '[null,null]' ] \
    && [ "$(cat "$T/$CASE/run.out")" = "$(jq -r '.cards[0].id' "$ST/testactions/cards.json") 0 false" ] \
    || fail "the follow-up cards of $pc, all filed, were not released, or the pick did not take one (exit $RC): $(cat "$T/$CASE/run.out") cards: $(cat "$ST/testactions/cards.json" 2>&1)"
}

# #2745 D3: the Board's rows (rows(): pylib/rowsview.py, as jq/rows.jq) give a landed card the follow-ups of its filed
# line after its landed line, and a landed line written before that order keeps its own. Card c0-5's filed line is
# read in a second call, on the state the first kept, as the snapshot reads new lines. Bug it catches: the row of a
# card that filed after it landed had no follow-ups, so the Board's landed card showed none.
t_fulandrows() {
  setup '[]'; mkdir -p "$ST"
  { fuline 5 picked '{"title": "five"}'; fuline 5 landed '{"sha": "abc", "product": false, "leftover": true}'
    fuline 6 picked '{"title": "six"}'; fuline 6 filed '{"followups": [8]}'; fuline 6 landed '{"sha": "def", "product": false, "leftover": true, "followups": [9]}'; } > "$ST/cards.jsonl"
  fuline 5 filed '{"followups": [100101]}' > "$T/$CASE/rest"
  fx_in 'rows "$READ" /dev/null | jq -c ".[][1]" > "$T/$CASE/states" && rows "$T/$CASE/rest" "$T/$CASE/states" | jq -c ".[][0] | [.card, .x.followups]"
    cat "$T/$CASE/rest" >> "$ST/cards.jsonl"; rows | jq -c "map([.card, .x.followups])"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["c0-5",[100101]]
[["c0-5",[100101]],["c0-6",[9]]]' ] \
    || fail "the rows of card c0-5 (landed, then filed [100101]) and c0-6 (filed [8], then landed with [9]) do not give each the follow-ups that stand (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The commits the persisted-contract check reads as reviewed (contractlanded(), lib/contract.sh, as the push's
# conveyor_reviewed() reads them): a landing with no leftover (c0-1), one whose landed line names its follow-ups (c0-2,
# written before they were filed after the landing), and one whose filed line after it names them (c0-3); not one
# whose only filed line came before it (c0-4: withdrawn when that landing did not land), whose filed line names none
# (c0-5), or whose filed line is another card's (c0-6). Bug it catches: a NO-GO landing filed after it landed read as
# unreviewed, so the check ran on it again with each later card.
t_fulandcontract() {
  setup '[]'; mkdir -p "$ST"
  { fuline 1 landed '{"sha": "s1", "product": false}'; fuline 2 landed '{"sha": "s2", "product": false, "leftover": true, "followups": [9]}'
    fuline 3 landed '{"sha": "s3", "product": false, "leftover": true}'; fuline 3 filed '{"followups": [10]}'
    fuline 4 filed '{"followups": [11]}'; fuline 4 landed '{"sha": "s4", "product": false, "leftover": true}'
    fuline 5 landed '{"sha": "s5", "product": false, "leftover": true}'; fuline 5 filed '{"followups": []}'
    fuline 6 landed '{"sha": "s6", "product": false, "leftover": true}'; fuline 7 filed '{"followups": [12]}'; } > "$ST/cards.jsonl"
  fx_in 'contractlanded "$ST/cards.jsonl" | tr "\n" " "'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 's1 s2 s3 ' ] \
    || fail "contractlanded of landings c0-1 to c0-6 did not name s1, s2 and s3 alone (exit $RC): $(cat "$T/$CASE/run.out")"
}

# #2745 D3: a follow-up issue is picked once its parent card has landed, read from the parent's filed line after its
# landed line (jq/upnext.jq for the pick, pylib/snapshot/upnext.py for the Board's queue). #100100 is on a filed line
# before that landed line: an older engine filed it before land(), and withdrew it when that landing was refused; the
# open issues read can be older than its close. Bugs it catches: only a landed line's own followups made a follow-up
# ready, so one filed after the landing was never picked; any filed line of a landed card did, so the withdrawn
# #100100 was picked.
t_fulandready() {
  fu() { issue "$1" 2026-01-01 conveyor-followup P1 | jq -c '.body = "Follow-up to #50 (Conveyor card c0-50): a finding\nFollow-up depth: 1"'; }
  setup "[$(fu 100100), $(fu 100101)]"
  mkdir -p "$ST"; { fuline 50 picked '{"title": "fifty"}'; fuline 50 filed '{"followups": [100100]}'; fuline 50 landed '{"sha": "abc", "product": false, "leftover": true}'; } > "$ST/cards.jsonl"
  [ -z "$(loop pick --dry --issues "$STUB/issues.json" --state "$ST")" ] || fail "#100100, filed before card c0-50's landing, or #100101, not filed yet, was picked"
  fuline 50 filed '{"followups": [100101]}' >> "$ST/cards.jsonl"
  [ "$(loop snapshot --fresh | jq -c '.queue.order | map(.issue)')" = '[100101]' ] \
    || fail "the Board's queue does not have #100101 alone once card c0-50 landed, then filed it: $(loop snapshot --fresh | jq -c .queue)"
  drypicks; [ "$p" = '100101 ' ] || fail "#100101 alone was not picked once card c0-50 landed, then filed it: $p"
}

# Card #7 lands from its last NO-GO with one P3 to file, its issue's attempts record holding one fix round. In one shell
# of the engine: cardland() lands it (landone(), lib/claim.sh), then files that finding (landfile()); its waits, the
# reading and the room under the cap are stand-ins, as in landturn.test.sh. [commands]: run first in that shell.
fuatt() { # [commands]
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo two >> a.txt' b.txt base
  printf '%s\n' '[P3] a.txt:1 the name says count but holds a sum. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    releasewait() { :; }; landwait() { :; }; redbrief() { :; }; began() { :; }; caphold() { :; }; reading() { :; }
    attempt 7 "{\"card\": \"c6\", \"kind\": \"fix\", \"round\": 1, \"approach\": \"APPROACH-ONE moved the sum\"}" || exit 3
    echo "{\"pid\":$BASHPID,\"paths\":[\"a.txt\"]}" > "$FXWT.claim" && echo "{\"issue\": 7, \"msg\": \"title 7 (#7)\", \"extra\": {}}" > "$FXWT.ready" \
      && tested "$FXWT" || exit 3
    '"${1:-}"'
    c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") cmsg=$'"'"'title 7 (#7)\n\nCloses #7'"'"' last=1 isfu="" res=NO-GO merged="" earlier="" br="" mates=() me=$BASHPID
    go="" sprompt="" ups="" left="" dec="" yesfrom="" ro="[]" tskip="" cland="" parsecheck="" fileup="" cwaived="" ended="" earlyend=""; cardland; echo "go $go"'
}

# #2899 D1, D3. Bug it catches: landone() deleted the attempts record of a card that files follow-ups before landfile()
# filed them, so fuattempts() found nothing and the follow-up's body lost its parent's fix rounds. The record goes once
# the filing is done (D2).
t_fulandattempts() {
  fuatt
  [ "$(st 'select(.issue == 7 and .step == "landed") | .filing')" = true ] && [ -n "$(st 'select(.issue == 7 and .step == "filed")')" ] \
    || fail "card #7 (one P3 to file) did not land, then file its follow-up (exit $RC): $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(tail -n 20 "$T/$CASE/run.out")"
  jq -r .body "$STUB/filed" | grep -qF 'Earlier attempts: 1 fix rounds on' && jq -r .body "$STUB/filed" | grep -qF 'APPROACH-ONE moved the sum' \
    || fail "the follow-up of card #7, whose issue's attempts record held one fix round (APPROACH-ONE), does not name it (fuattempts()): $(cat "$STUB/filed")"
  [ ! -e "$ST/attempts/7.jsonl" ] || fail "card #7 landed and filed its follow-up, but its attempts record was kept: $(cat "$ST/attempts/7.jsonl")"
}

# #2899 D2. Bug it catches: the attempts record went with the landing, so when the filing failed (the card blocks and
# files again later) the follow-ups filed then lost it. followups() fails here, as when gh refuses the issue.
t_fulandattemptsfail() {
  fuatt 'followups() { echo "gh refused"; return 1; }'
  [ -n "$(st 'select(.issue == 7 and .step == "landed")')" ] && [ -z "$(st 'select(.issue == 7 and .step == "filed")')" ] \
    || fail "card #7 did not land with its filing refused (exit $RC): $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(tail -n 20 "$T/$CASE/run.out")"
  grep -qF 'APPROACH-ONE' "$ST/attempts/7.jsonl" 2>/dev/null || fail "card #7 landed, but its follow-up filing failed and its attempts record lost its fix round: $(cat "$ST/attempts/7.jsonl" 2>&1)"
}
