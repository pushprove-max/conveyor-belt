# SPDX-License-Identifier: Apache-2.0
# Whether a review block of an issue, or of a part with no GitHub issue, was given back before: the one text of these
# rules, read by the shell (REVIEWAGAIN, lib/views.sh: health, `retry` and needsretry()) and by the snapshot
# (partretried(), pylib/snapshot/health.py). Each puts `def reviewblock: <REVIEWBLOCK>;` (lib/views.sh) before it.
#
# retrykeys($old; $tc): of each card of issue 0 whose picked line names one, the key its earlier and later cards share:
# its main-red commit, else the id of its entry in $tc, the record of the cards with no GitHub issue (TACARDS: an
# entry's card and its was), else the entry its picked line names. A land-branch card's picked line names no entry, and
# `retry` makes one with that card in it (branchjoin(), lib/lane.sh); before that it has no earlier card, so its key is
# its own id. Never the branch's name, which a later, unrelated branch can have.
def retrykeys($old; $tc): ([$tc | .cards? | arrays | .[] | objects | .id as $e | (.card, (.was | arrays | .[])) | strings | {key: ., value: $e}] | from_entries) as $in
  | [.[], $old[] | select(.step == "picked" and .issue == 0) | .card as $c
  | {key: $c, value: ((.mainRed | strings) // $in[$c] // (.entry | strings) // (.branch | strings | $c))}] | from_entries;
# retrykey($ks): the key of a line, the card id itself for a card with none: review-retry takes no such card, as it
# could not count it.
def retrykey($ks): if .issue == 0 then $ks[.card] // .card else .issue end;
# retrylines($old): the lines of the records (.) and of the retried file ($old) that reviewretried() reads, and no other,
# as it reads them again for each blocked card.
def retrylines($old): [.[], $old[] | select(.step | IN("blocked", "landed", "pushed"))];
# partlines($old; $ks): the same lines, one of a card with no GitHub issue (issue 0) with its retrykey in place of its
# issue, so $n of reviewretried() is that key for such a card: each retry gives a part a new card id.
def partlines($old; $ks): retrylines($old) | map(.issue = retrykey($ks));
# reviewretried($n; $lines): the blocked line review-retry last gave back of issue $n, or null (REVIEWAGAIN,
# lib/views.sh, says what resets it). Of a part ($n is its key, a string), any earlier block by its review that was given
# back counts, whoever gave it back but the owner: the pick gives a part's first block back too (tcretry(),
# lib/partwait.sh). Bug: only the lines marked review-retry counted, so the second review block of a part the pick had
# given back was retried again.
def reviewretried($n; $l): ([$l[] | select(.issue == $n and (.step | IN("landed", "pushed"))) | .time] | max // "") as $land
  | [$l[] | select(.issue == $n and .step == "blocked" and (.retriedAt | type) == "string" and .retriedAt > $land)] as $r
  | ([$r[] | select(.retriedBy == "owner") | .retriedAt] | max // "") as $own
  | [$r[] | select(.retriedAt > $own and (.retriedBy == "review-retry"
      or ($n | type) == "string" and (.reason | strings | test(reviewblock))))] | max_by(.retriedAt);
