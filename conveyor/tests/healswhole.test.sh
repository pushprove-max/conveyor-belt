#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the entries of the self-heals list a GO review of the whole change with no finding takes off
# (healsnone(), lib/review.sh, with fixedheals(), lib/donewhen.sh), as judged() runs it after cardreview() (lib/card.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug (review of card 0): a GO of the whole change with no finding took every entry its card's reviews listed off the
# list, so drift in b.txt, a file the change never touched and the GO never read, left the list while it still stood.
# Card c7 lists two entries (healstree() notes the tree each review read): one cites a.txt:1 alone, one b.txt:1 alone.
# Its fix then adds the missing line after a.txt:1 and leaves b.txt as it was; the GO (REVIEWWHOLE=yes) must take off
# the a.txt entry (its file changed, though its line stays) and keep the b.txt one.
t_healswholego() {
  setup '[]'
  fx_wt : a.txt one b.txt guide
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'in="[P3] a.txt:1 the step lacks its why. Proof: a.txt:1" out="[P3] b.txt:1 the guide omits the docs list. Proof: b.txt:1"
    for f in "$in" "$out"; do jq -cn --arg f "$f" "{card: \"c7\", from: \"review\", finding: \$f}" >> "$SELFHEALS" && healstree "$FXWT" "$f" || exit 3; done
    echo "the missing why" >> "$FXWT/a.txt" && git -C "$FXWT" add a.txt || exit 3
    printf "%s\n" "USER-VISIBLE: no" "VERDICT: GO" > "$FXWT.review"
    REVIEWWHOLE=yes healsnone c7 "$FXWT" || exit 4
    jq -r .finding "$SELFHEALS"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[P3] b.txt:1 the guide omits the docs list. Proof: b.txt:1' ] \
    || fail "after a GO of the whole change (exit $RC) whose fix added a line after a.txt:1 and left b.txt, the list does not hold only the b.txt:1 entry: $(cat "$T/$CASE/run.out")"
}
# Bug (review E1): fixedheals() took the first file:line of a LIMIT CONFLICT entry as its own, but that is the quoted
# declined finding's b.txt:1, so a fix of its own a.txt:1 (after the quote) left the entry on the list.
t_healswholelimit() {
  setup '[]'
  fx_wt : a.txt one b.txt guide
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'f="[P2] LIMIT CONFLICT: [P3] b.txt:1 the guide omits the docs list. Proof: b.txt:1 | a.txt:1 the step lacks its why -> the docs list keeps a fixed entry"
    jq -cn --arg f "$f" "{card: \"c7\", from: \"review\", finding: \$f}" >> "$SELFHEALS" && healstree "$FXWT" "$f" || exit 3
    echo "the missing why" >> "$FXWT/a.txt" && git -C "$FXWT" add a.txt || exit 3
    printf "%s\n" "USER-VISIBLE: no" "VERDICT: GO" > "$FXWT.review"
    REVIEWWHOLE=yes healsnone c7 "$FXWT" || exit 4
    jq -r .finding "$SELFHEALS"'
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] \
    || fail "after a GO of the whole change (exit $RC) whose fix changed only a.txt, the LIMIT CONFLICT entry citing a.txt:1 after its quoted b.txt:1 stayed: $(cat "$T/$CASE/run.out")"
}
