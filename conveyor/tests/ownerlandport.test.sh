#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the owner orders a kept patch to land (`retry <issue> --land`) and the patch no longer applies to main.
# Its reviews judge the merge alone: a finding about the kept patch goes to a follow-up, and only one about the merge
# gets a fix round or blocks (ownerfindings(), lib/cardreview.sh). The order stays through a restart (prior(),
# lib/retrynotes.sh).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/nobypasseslimit.sh" # LIMITSTATE
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ownerland.sh" # ownerlandblock()

# Both start with the same six words, the length of a finding's key: only the whole text tells them apart.
ACCEPTED='[P1] a.txt:2 the last line of the file drops the total'
DROPPED='[P1] a.txt:3 the last line of the file is lost in the merge'

# #7 is ordered to land with an accepted P1. Main changed the same place, so a session ports its patch. Sessions after
# the one numbered <good> leave the whole patch on main; those before leave only a part of it.
# FIRSTBLOCK, when set, is why #7 had blocked.
orderport() { # [first session that ports the whole patch]
  ownerlandblock
  if [ -n "${FIRSTBLOCK:-}" ]; then
    jq -c --arg r "$FIRSTBLOCK" 'if .step == "blocked" then .reason = $r else . end' "$ST/cards.jsonl" > "$T/$CASE/lines" \
      && cat "$T/$CASE/lines" > "$ST/cards.jsonl" || fail "could not set the reason of the first block"
  fi
  G=$STUB sandboxstubs
  printf '%s\n' "$ACCEPTED" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$ST/kept/c7/c7.review"
  echo main >> "$R/a.txt" && git -C "$R" commit -qam "main moves" || fail "main could not move"
  # shellcheck disable=SC2016 # the session stub expands it
  echo 'echo run >> "$STUB/runs"; k=$(wc -l < "$STUB/runs"); git show HEAD:a.txt > a.txt
    if [ "$k" -ge '"${1:-1}"' ]; then echo two >> a.txt; else echo "part $k" >> a.txt; fi' > "$STUB/build"
  loop retry 7 --land || fail "retry refused the kept patch"
}
nogo() { # <n> <finding>...
  printf '%s\n' "${@:2}" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.$1"
}
# The review, fix, landed and blocked steps of the cards after the ordered one.
portsteps() { jq -rs 'map(select(.issue == 7 and (.step | IN("review", "fix", "landed", "blocked"))) | .step) | join(" ")' "$ST/cards.jsonl"; }
said() { echo "$(portsteps): $(st '[.step,.result,.reason]') $(tail -n 20 "$T/$CASE/run.out")"; }

# Bug: each repeat of a finding the owner had accepted started a fix round, and the card blocked again on it.
t_ownerportrepeat() {
  orderport
  nogo 1 '[P1] ./a.txt:3 the last line of the file drops the total' '[P1] [A1] a.txt:3 loses the sum of the lines' '[P0] [kept] a.txt:3 has no unit'
  # shellcheck disable=SC2016 # keep what the reviewer is told: the reviewer's stub drops it
  rulecard 7 'eval "real_$(declare -f reviewed)"
    reviewed() { printf "%s\n" "$3" > "$STUB/told"; real_reviewed "$@"; }'
  [ "$(portsteps)" = "review landed" ] || fail "an accepted finding did not land after one review: $(said)"
  [ "$(git -C "$R" show main:a.txt)" = $'one\nmain\ntwo' ] || fail "main lacks the ported patch: $(git -C "$R" show main:a.txt)"
  jq -se 'length == 2 and any(.title | contains("drops the total")) and any(.title | contains("has no unit"))' "$STUB/filed" >/dev/null \
    || fail "expected one follow-up for the accepted finding and one for the new one: $(jq -r .title "$STUB/filed")"
  grep -qxF "A1 $ACCEPTED" "$STUB/told" && grep -qF 'kept/c7/c7.patch' "$STUB/told" || fail "the review was not given the accepted finding and the kept patch"
}

# Main moves again while the card's tests run, so its landing conflicts: at each of its first <times> Test steps.
movesagain() { # [times]
  # shellcheck disable=SC2016 # the test stub expands it
  echo 'm=$(cat "$STUB/moved" 2>/dev/null || echo 0)
    [ "$m" -ge '"${1:-1}"' ] || { echo $((m + 1)) > "$STUB/moved"; echo third >> "$R/a.txt"; git -C "$R" commit -qam "main moves again"; }' > "$STUB/test-cmd"
}

# Bug: a second move of main after the review sent the card back into fix rounds on the kept patch. Bug: a card that
# had first blocked on a landing conflict got no second port, so it blocked again.
t_ownerporttwice() {
  FIRSTBLOCK='rebase onto main conflicts: a.txt' orderport
  movesagain
  nogo 1 "$ACCEPTED"
  nogo 2 '[P1] [A1] a.txt:4 still loses the sum'
  rulecard 7
  [ "$(portsteps)" = "review review landed" ] || fail "the second fit did not land with no fix round: $(said)"
  [ "$(git -C "$R" show main:a.txt)" = $'one\nmain\nthird\ntwo' ] || fail "main lacks the ported patch: $(git -C "$R" show main:a.txt)"
  jq -se 'length == 1 and (.[0].title | contains("drops the total"))' "$STUB/filed" >/dev/null || fail "expected one follow-up: $(jq -r .title "$STUB/filed")"
}

# Bug: an ordered card got one port after its landing conflicts, so it blocked when main moved during the tests of that port.
t_ownerportthrice() {
  orderport
  movesagain 3
  local k
  nogo 1 '[P1] [kept] a.txt:3 has no unit'
  for k in 2 3 4; do echo "$GO" > "$STUB/review.$k"; done
  rulecard 7
  [ "$(portsteps)" = "review review review review landed" ] || fail "a later move of main stopped the ordered landing: $(said)"
  [ "$(git -C "$R" show main:a.txt)" = $'one\nmain\nthird\nthird\nthird\ntwo' ] || fail "main lacks the ported patch: $(git -C "$R" show main:a.txt)"
  jq -se 'length == 2 and any(.title | contains("drops the total")) and any(.title | contains("has no unit"))' "$STUB/filed" >/dev/null \
    || fail "a later port lost a finding: $(jq -r .title "$STUB/filed")"
}

# A port that lost a part of the patch must not land as it is. Bug: the review after the fix read the whole change, so
# an accepted finding there started the next fix round.
# Bug: at the review limit a P2 about the merge landed as a follow-up with no fix round, alone or beside a P1.
t_ownerportdrop() {
  orderport 3
  nogo 1 "$DROPPED" '[P2] a.txt:1 the merge drops the heading' "$ACCEPTED"
  nogo 2 'EARLIER: E1 holds' 'EARLIER: E2 holds' '[P2] a.txt:2 the merge drops the blank line' "$ACCEPTED"
  nogo 3 'EARLIER: E3 holds' "$ACCEPTED"
  rulecard 7
  [ "$(portsteps)" = "review fix review fix review landed" ] || fail "each dropped part did not get its fix round: $(said)"
  [ "$(git -C "$R" show main:a.txt)" = $'one\nmain\ntwo' ] || fail "the fix did not land: $(git -C "$R" show main:a.txt)"
  jq -se 'map(select(.step == "review") | .portDiff) == [true, true, true]' "$ST/cards.jsonl" >/dev/null || fail "a review read more than the port: $(st 'select(.step == "review")')"
  jq -se 'length == 1 and (.[0].title | contains("drops the total"))' "$STUB/filed" >/dev/null || fail "expected one follow-up: $(jq -r .title "$STUB/filed")"
}

# A port finding that comes back blocks, a P2 and below the review limit too, where a repeat lands as a follow-up on
# other cards. The block names the merge. A later Hold by the owner ends the order.
t_ownerportblock() {
  orderport 9
  loop control rules reviewsmax=9 >/dev/null || fail "could not raise the review limit"
  nogo 1 "${DROPPED/P1/P2}" "$ACCEPTED"
  nogo 2 "${DROPPED/\[P1\]/[P2] [E1]}"
  rulecard 7
  [ "$(portsteps)" = "review fix review blocked" ] || fail "the port that stayed broken did not block: $(said)"
  local kept
  kept=$(st 'select(.step == "blocked") | select(.reason | test("did not hold after 1 round \\[the merge onto main is the reason")) | .kept')
  [ -n "$kept" ] || fail "the block does not name the merge: $(st 'select(.step == "blocked") | .reason')"
  grep -qxF "$ACCEPTED" "$ST/$kept"/*.rounds/deferred || fail "the block lost the accepted finding"
  loop unblock 7 --hold >/dev/null || fail "could not hold the blocked card"
  fx_in 'prior 7'
  jq -e '.by == "owner" and .card != "c7"' "$T/$CASE/run.out" >/dev/null || fail "the order outlived the owner's Hold: $(cat "$T/$CASE/run.out")"
}

# Bug: a restart gave the card back with no order, so its half-made port was built on and reviewed as a new card. That
# port was never reviewed, so the next card must port the ordered patch again.
t_ownerportrestart() {
  orderport 2
  rulecard 7 'freshreview() { exit 0; }' # the process ends in its review, its port wrong
  fx_in 'cd "$R" && revive ""'
  jq -se 'map(select(.step == "blocked")) | length == 2 and (last | (.card != "c7") and .retriedBy == null and .retriedAt != null)' "$ST/retried.jsonl" >/dev/null \
    || fail "the restart did not give the card back: $(cat "$T/$CASE/run.out")"
  nogo 1 "$ACCEPTED"
  rulecard 7
  [[ $(st 'select(.step == "worktree") | .reason') == *'kept patch of card c7 finished'* ]] || fail "the next card did not take the ordered patch: $(said)"
  [ "$(portsteps)" = "review landed" ] || fail "the order did not outlive the restart: $(said)"
  [ "$(git -C "$R" show main:a.txt)" = $'one\nmain\ntwo' ] || fail "the wrong port landed: $(git -C "$R" show main:a.txt)"
}

# The first review defers a finding about the kept patch, and the process of the card ends in its second port, at the
# point that <hook> sets. The next card must land and file that finding too.
deferredrestart() { # <hook>
  orderport
  movesagain
  nogo 1 "$ACCEPTED" '[P1] [kept] a.txt:3 has no unit'
  rulecard 7 "$1"
  [ "$(portsteps)" = review ] || fail "the card did not end in its second port: $(said)"
  fx_in 'cd "$R" && revive ""'
  echo "$GO" > "$STUB/review.2"
  rulecard 7
  [[ $(portsteps) == *"review landed" ]] || fail "the order did not outlive the restart: $(said)"
  jq -se 'length == 2 and any(.title | contains("drops the total")) and any(.title | contains("has no unit"))' "$STUB/filed" >/dev/null \
    || fail "expected a follow-up for the accepted finding and one for the deferred one: $(jq -r .title "$STUB/filed")"
}

# Bug: a restart after the first review lost the findings about the kept patch that it had deferred, so the next card
# landed and never filed them. The restart comes when the second port has just begun.
t_ownerportdeferred() {
  # shellcheck disable=SC2016 # expanded in the card's process
  deferredrestart 'eval "real_$(declare -f caphold)"; caphold() { [ "$4" != rebase ] || exit 0; real_caphold "$@"; }'
}

# Bug: the port removed the rounds folder before it saved the deferred findings again, so a restart between the two
# lost them. The process ends where the port saves them.
t_ownerportdeferredgap() {
  # shellcheck disable=SC2016 # expanded in the card's process
  deferredrestart 'eval "real_$(declare -f savedeferred)"; savedeferred() { [ "${FUNCNAME[1]}" != landconflict ] || exit 0; real_savedeferred; }'
}

# An accepted finding that is a privacy hit must not move to a follow-up, as the hit would then land on a public main.
# Bug: with one such hit, the fix was told the other accepted findings too.
t_ownerportprivacy() {
  ckpt after_nogo
  export HX
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in "$LIMITSTATE"'
    echo "$HX/bench" >> "$wt/a.txt" && git -C "$wt" add a.txt || exit 3
    hit="[P0] a.txt:3 flags $HX/bench"; hit2="[P1] [kept] a.txt:3 names $HX/bench"
    accepted=$(printf "%s\n" "$hit" "[P1] a.txt:2 drops the total")
    printf "%s\n" "$accepted" "$hit2" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
    pass=9 rland=owner-land; privmode() { echo public; }
    afterreview && [ "$after" = fix ] && [ "$(numbered "$wt" | jq -r .line)" = "$hit"$'\''\n'\''"$hit2" ]'
  [ "$RC" = 0 ] || fail "the fix is not told the privacy hits alone (exit $RC): $(cat "$T/$CASE/run.out" "$FXWT.review")"
}
