# SPDX-License-Identifier: Apache-2.0
# Case helpers for a card with no GitHub issue held for the owner's yes, shared by cardyes.test.sh and
# needsyes.test.sh: each file that uses one sources this file.
# shellcheck disable=SC2034 # CYCARD is read by the case files that source this file

# A Foreman order (a card with no GitHub issue: rules.foremanissues off), released, whose build changes the product
# file web/pay.ts and whose review says guests see it: with the rule "visible changes need the owner's yes" on (setup's
# control record), it stops for Dana's yes. Made once per run (template, under a lock: the cases start side
# by side) and copied into each case's folder. CYCARD is the card that waits for the yes.
# Why the real loop: the hold is a card's whole turn (its build, review, the stop and its kept patch and body); the
# cases then prove that the next card, a real turn too, lands from that kept patch on the line cardyes wrote, or that
# none comes. No one engine function holds that path.
cyblockmake() { # <folder>
  ( CASE=${1#"$T/"}; setup '[]'
    loop control rules foremanissues=off > /dev/null || fail "control rules foremanissues=off was refused"
    loop card 'Add a Pay button' 'Add it.' > /dev/null 2>&1 || fail "the Foreman order could not be queued"
    loop control release "$(jq -r '.cards[0].id' "$ST/testactions/cards.json")" > /dev/null || fail "the Foreman order could not be released"
    # A feature, not a bug card, so its change is not held to the bug-card check (the new tests fail without the fix).
    jq -c '.cards[0].labels = ["feature", "P2"]' "$ST/testactions/cards.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "the order's labels"
    echo 'echo two >> a.txt; mkdir -p web; echo pay >> web/pay.ts' > "$STUB/build"
    printf '%s\n' 'USER-VISIBLE: yes: guests see a new Pay button' 'VERDICT: GO' > "$STUB/review.1"
    # loop: the block the cases start from is the loop's own stop for the yes, with what it keeps for the next card
    loop run > /dev/null 2>&1 || fail "run of the Foreman order exited non-zero" )
}
cyblocked() {
  { flock 9 && template cyblock cyblockmake; } 9> "$FIXTURE.cyblock.lock" || fail "the held card with no issue could not be made"
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST=$T/$CASE/main/conveyor/state; mkdir -p "$T/$CASE" && cp -a "$FIXTURE.cyblock/." "$T/$CASE/" \
    && git -C "$R" remote set-url origin "$T/$CASE/origin" && tune --arg l "$STUB/rulings" '.rulings.log = $l' || fail "the held card with no issue could not be copied"
  PATH=$STUB:$PATH
  CYCARD=$(loop health | jq -r '[.waiting[] | select(.issue == 0) | .card] | if length == 1 then .[0] else empty end')
  [ -n "$CYCARD" ] || fail "the Foreman order did not stop for the owner's yes as one waiting card of issue 0: $(loop health | jq -c '{waiting, blocked}')"
}
