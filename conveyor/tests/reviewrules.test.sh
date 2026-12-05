#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the review rules reviewsmax, reviewsmin and minorstop (`control rules`, reviewrules() in
# lib/control.sh), as loopstop() and afterreview() (lib/card.sh) read them.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

# A review of card c7 with one new P2 finding alone on <file>, at <line>.
p2review() { printf '%s\n' "[P2] $1:$2 the count is one short. Proof: line $2 reads it" 'USER-VISIBLE: no' 'VERDICT: NO-GO'; }
# The rules set as `control rules` sets them; the case fails on a refusal.
rulesset() { loop control rules "$@" > /dev/null 2>&1 || fail "control rules $* was refused: $(loop control rules "$@" 2>&1)"; }

# D1: with reviewsmin 3, a first review of new P2 findings alone does not end the reviews: the card gets a fix round
# and a second review, and that review's GO ends them though the card has had fewer than 3 reviews. Bugs: the P2s end
# the reviews at review 1 (new-p2, as with no rule), or the GO at review 2 is reviewed again to reach reviewsmin.
t_reviewsminloop() {
  setup "[$(issue 7 2026-01-01)]"; rulesset reviewsmin=3
  echo 'echo "fix$(wc -l < "$STUB/sessions")" >> a.txt' > "$STUB/build"
  p2review a.txt 1 > "$STUB/review.1"
  printf '%s\n' 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/review.2"
  # loop: only card()'s loop shows the fix round and the second review come after review 1, then the tests and the landing
  loop run --only 7 > /dev/null || fail "run of #7 exited non-zero"
  [ "$(st "select(.issue == 7 and $NOMARK) | \"\(.step) \(.result)\"" | tr '\n' ,)" = "picked ok,worktree ok,brief ok,build ok,review NO-GO,fix ok,review GO,test pass,landed ok," ] \
    && [ "$(st 'select(.issue == 7 and .step == "review") | .stop // "none"' | paste -sd ' ' -)" = "none go" ] \
    || fail "with reviewsmin 3, a P2-only review 1 did not get a fix round and a review 2 whose GO landed the card: $(st 'select(.issue == 7) | "\(.step) \(.result) \(.stop // "")"' | paste -sd , -)"
}

# D1: with reviewsmin 3, a first review that is a GO ends the reviews: the card lands with no second review. Bug: a
# clean card is reviewed again until it has had reviewsmin reviews.
t_reviewsmingo() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo fix1 >> a.txt' b.txt base; rulesset reviewsmin=3
  printf '%s\n' 'USER-VISIBLE: no' 'VERDICT: GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)"
  [ "$(jq -r '"\(.after) \(.stop)"' <<<"$AFTER")" = "go go" ] || fail "with reviewsmin 3, a GO at review 1 did not land the card with no other review: $AFTER"
}

# D2: with minorstop off, a review of new P2 findings alone never ends the reviews (a fix round follows, at review 1
# and at review 2, past reviewsmin 1); with reviewsmax 2 too, review 2 is the last and the card lands with its
# findings to file. Bugs: the P2s end the reviews (new-p2) though minorstop is off; reviewsmax 2 is not read, so a
# third review follows (MAX_REVIEWS, 3).
t_minorstopoff() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo fix1 >> a.txt' b.txt base; rulesset minorstop=off
  p2review a.txt 1 > "$FXWT.review"; p2review b.txt 1 > "$STUB/review.2"
  afterrun "$(issue 7 2026-01-01)"
  [ "$(jq -r '"\(.after) \(.stop)"' <<<"$AFTER")" = "fix " ] || fail "with minorstop off, a P2-only review 1 did not get a fix round: $AFTER"
  local two='told 1 "echo fix2 >> a.txt" && cp "$STUB/review.2" "$wt.review" && pass=2'
  afterrun "$(issue 7 2026-01-01)" "$two"
  [ "$(jq -r '"\(.after) \(.stop)"' <<<"$AFTER")" = "fix " ] || fail "with minorstop off, a review 2 of a new P2 alone did not get a fix round: $AFTER"
  rulesset reviewsmax=2
  afterrun "$(issue 7 2026-01-01)" "$two"
  [ "$(jq -r '"\(.after) \(.last) \(.stop)"' <<<"$AFTER")" = "last 1 max-reviews" ] || fail "with reviewsmax 2, review 2 did not end the reviews (max-reviews): $AFTER"
}

# D3: `control rules reviewsmin=4` is refused while reviewsmax is 3 (the default), with the record left as it was,
# and so is a reviewsmax under the reviewsmin set; each rule outside 1 to 50, and a minorstop not on or off, is refused
# too. The pack's review.maxReviews is the reviewsmax where the record sets none, and the record's wins over it. Bugs:
# the record takes a reviewsmin no card can reach; the refusal reads the default and not the pack.
t_reviewsrefused() {
  setup '[]'; local C=$ST/control.json out before x
  before=$(cat "$C")
  out=$(loop control rules reviewsmin=4 2>&1); [ $? = 2 ] && [ "$(cat "$C")" = "$before" ] \
    && [[ $out == *"control rules: reviewsmin 4 is more than reviewsmax 3"* ]] \
    || fail "control rules reviewsmin=4 with reviewsmax 3 was not refused with its reason, the record unchanged: $out $(cat "$C" 2>&1)"
  rulesset reviewsmax=5 reviewsmin=4; before=$(cat "$C")
  [ "$(jq -c '.rules | [.reviewsmax, .reviewsmin, .minorstop]' "$C")" = '[5,4,null]' ] || fail "reviewsmax=5 reviewsmin=4 was not kept as numbers: $(cat "$C")"
  out=$(loop control rules reviewsmax=3 2>&1); [ $? = 2 ] && [ "$(cat "$C")" = "$before" ] \
    && [[ $out == *"control rules: reviewsmin 4 is more than reviewsmax 3"* ]] \
    || fail "control rules reviewsmax=3 under reviewsmin 4 was not refused with the record unchanged: $out"
  for x in reviewsmax=0 reviewsmax=51 reviewsmin=0 reviewsmin=1.5 minorstop=yes; do
    out=$(loop control rules "$x" 2>&1); [ $? = 2 ] && [ "$(cat "$C")" = "$before" ] || fail "control rules $x was not refused with the record unchanged: $out"
  done
  # The pack's value under the record's: reviewsmax 2 from the pack refuses reviewsmin 3 once the record sets none.
  rm -f "$C"; tune '.review.maxReviews = 2'
  out=$(loop control rules reviewsmin=3 2>&1); [ $? = 2 ] && [[ $out == *"reviewsmin 3 is more than reviewsmax 2"* ]] \
    || fail "control rules reviewsmin=3 under the pack's review.maxReviews 2 was not refused: $out"
  rulesset reviewsmax=4 reviewsmin=3 minorstop=off
  fx_in reviewrules; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$out" = "4 3 off" ] || fail "reviewrules did not read the record's rules over the pack's: $out"
}

# The pack's review.maxReviews and review.minReviews hold to 1 to 50 and to min at most max, as `control rules` holds
# the record's. Bugs: the pack check takes a maxReviews of 51, a minReviews of 51, or a minReviews over the
# maxReviews in force (its default 3 when left out), so a review loop runs with a limit `control rules` refuses.
t_reviewspack() {
  setup '[]'; local p=$R/.conveyor/project.json out f
  local -A want=(['.review.maxReviews = 51']='.review.maxReviews: 51 is above 50'
    ['.review.minReviews = 51 | .review.maxReviews = 50']='.review.minReviews: 51 is above 50'
    ['.review.minReviews = 4']='.review.minReviews: 4 is more than review.maxReviews 3'
    ['.review.minReviews = 3 | .review.maxReviews = 2']='.review.minReviews: 3 is more than review.maxReviews 2')
  for f in "${!want[@]}"; do
    out=$(tuned "$f" bash "$SRC/lib/pack.sh" check "$p" 2>&1) && fail "the pack check took $f"
    [[ $out == *"${want[$f]}"* ]] || fail "the pack check of $f did not say '${want[$f]}': $out"
  done
  out=$(tuned '.review.minReviews = 50 | .review.maxReviews = 50' bash "$SRC/lib/pack.sh" check "$p" 2>&1) \
    || fail "the pack check refused review.minReviews and review.maxReviews of 50: $out"
}

# A record's reviewsmin 3 and minorstop off, set under the default reviewsmax, then the pack's review.maxReviews
# lowered to 2, written 2.0: the review reads "2 2 off", whole numbers with the record's minorstop kept, and a P2-only
# review 1 gets a fix round. Bugs: the pair over its limit fell back to "3 1 on", so the P2s ended the reviews (new-p2)
# with minorstop off; a pack's 2.0 failed bash's number test, and `control rules reviewsmin=2` refused it as unread.
# The Board's snapshot and the CLI's rows read the reviewsmax in force, not MAX_REVIEWS. Bug: with reviewsmax 2, a
# card's second review shows as "review 2 of 3", and a row whose review 2 is a NO-GO is at "fix" and not at its landing tests ("tests").
t_reviewsdrift() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo fix1 >> a.txt' b.txt base
  rulesset reviewsmin=3 minorstop=off; tune '.review.maxReviews = 2.0'
  fx_in 'reviewsnow c7 2> "$T/$CASE/err"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "2 2 off" ] && [ ! -s "$T/$CASE/err" ] \
    || fail "with the record's reviewsmin 3 and minorstop off over the pack's review.maxReviews 2.0, reviewsnow did not give 2 2 off: $(cat "$T/$CASE/run.out" "$T/$CASE/err" 2>&1)"
  p2review a.txt 1 > "$FXWT.review"; afterrun "$(issue 7 2026-01-01)"
  [ "$(jq -r '"\(.after) \(.stop)"' <<<"$AFTER")" = "fix " ] || fail "with minorstop off kept over a lowered review.maxReviews, a P2-only review 1 ended the reviews: $AFTER"
  rulesset reviewsmin=2
  tune 'del(.review.maxReviews)'; rulesset reviewsmax=2 reviewsmin=1
  local repo=${R##*/}
  jq -cn --arg repo "$repo" '{card:"c9-9",issue:9,step:"picked",time:"2026-11-01T05:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:$repo,title:"nine",lane:1},
    {card:"c9-9",issue:9,step:"worktree",time:"2026-11-01T05:01:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:$repo,pid:7,started:"x"},
    {card:"c9-9",issue:9,step:"review",time:"2026-11-01T05:30:00Z",tokens:{claude:0,codex:0},result:"NO-GO",sha:"",reason:"F1 x",tail:"[P1] x",repo:$repo},
    {card:"c9-9",issue:9,step:"fix",time:"2026-11-01T05:40:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:$repo},
    {card:"c9-9",issue:9,step:"review",time:"2026-11-01T05:50:00Z",tokens:{claude:0,codex:0},result:"NO-GO",sha:"",reason:"F1 x",tail:"[P1] x",repo:$repo}' >> "$ST/cards.jsonl"
  # The libraries as `conveyor.sh snapshot` loads them (its SNAPLIBS, as snapfresh() in helpers/snapboth.sh loads them).
  fx_in 'eval "$(grep "^SNAPLIBS=" "$SRC/commands/snapshot.sh")"; for l in $SNAPLIBS; do . "$SRC/lib/$l.sh"; done
    snapfacts && printf "%s\n" "${SNAPARGS[@]}" | grep "^maxreviews="
    rows | jq -r ".[] | select(.card == \"c9-9\") | .x.at"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' maxreviews=2 tests)" ] \
    || fail "with reviewsmax 2, the snapshot's facts or the rows did not read it: $(cat "$T/$CASE/run.out")"
}

# D3: with no rule set, reviewrules() gives the review rounds of before the rules (3 1 on), and afterreview() ends
# the reviews as before: a P2-only review 1 lands the card (new-p2), review 3 is the last (max-reviews), a P1
# review 2 gets a fix round. Bug: a default of the new rules changes how many reviews a card gets.
t_reviewsdefault() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo fix1 >> a.txt' b.txt base; local out
  fx_in reviewrules; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$out" = "3 1 on" ] || fail "with no rule set, reviewrules did not read reviewsmax 3, reviewsmin 1, minorstop on: $out"
  p2review a.txt 1 > "$FXWT.review"; afterrun "$(issue 7 2026-01-01)"
  [ "$(jq -r '"\(.after) \(.stop)"' <<<"$AFTER")" = "last new-p2" ] || fail "with no rule set, a P2-only review 1 did not end the reviews (new-p2): $AFTER"
  afterrun "$(issue 7 2026-01-01)" 'pass=3'
  [ "$(jq -r .stop <<<"$AFTER")" = "max-reviews" ] || fail "with no rule set, review 3 did not end the reviews (max-reviews): $AFTER"
  printf '%s\n' '[P1] a.txt:1 drops the count' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"; afterrun "$(issue 7 2026-01-01)" 'pass=2'
  [ "$(jq -r '"\(.after) \(.stop)"' <<<"$AFTER")" = "fix " ] || fail "with no rule set, a P1 review 2 did not get a fix round: $AFTER"
  # A control record that does not read: the review is read by those defaults, and stderr says so. Bug: an empty
  # line, so no review ended the reviews, or a card that never said why.
  printf '%s\n' '{"rules": {"reviewsmax": 0}}' > "$ST/control.json"
  fx_in 'reviewsnow c7 2> "$T/$CASE/err"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "3 1 on" ] && grep -q '^conveyor: card c7: the review rules could not be read' "$T/$CASE/err" \
    || fail "with a control record that does not read, reviewsnow did not give 3 1 on and say why: $(cat "$T/$CASE/run.out" "$T/$CASE/err" 2>&1)"
}
