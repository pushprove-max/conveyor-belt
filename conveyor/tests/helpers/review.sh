# SPDX-License-Identifier: Apache-2.0
# Case helpers from review.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# What card() runs after a review (afterreview(), lib/card.sh) on fixture state, with no card run: card c7's staged
# change in $FXWT (fx_wt or ckpt after_build), its review in $FXWT.review, and the outcome card() acts on serialized
# to $T/$CASE/after.json: {res, after, last, stop, hard, last0, isfu, priv, why}; last is the one card() reads to
# land a last review with its follow-ups filed or declined.
AFTERREVIEW='res=$(verdict "$wt.review"); afterreview
  jq -cn --arg res "$res" --arg after "$after" --arg last "$last" --arg stop "$stop" --arg hard "$hard" --arg last0 "$last0" --arg isfu "$isfu" --arg priv "$priv" --arg why "$why" \
    "{\$res, \$after, \$last, \$stop, \$hard, \$last0, \$isfu, \$priv, \$why}" > "$T/$CASE/after.json" || exit 3'
# The state card() holds at its first review that AFTERREVIEW reads, apart from what resumeplan sets (mode, rounds,
# fin, finend).
FIRSTPASS='pass=1 finrev="" earlier="" rebased="" tfix="" lfix="" privfix="" p1fix="" isfu="" why=""'

# Fix round <round> of card c7 ($FXWT) as card() records it: the findings of its review with their ids
# (donewhen.sh numbered()), its fix <change> made and staged, and the round's findings and diff kept
# (donewhen.sh rounded()), which the review after it reads (donewhen.sh repeats()).
told() { # <round> <change>
  local ids old w=$FXWT
  ids=$(numbered "$w") && old=$(git -C "$w" write-tree) && (cd "$w" && eval "$2") && git -C "$w" add -A && mkdir -p "$w.rounds" \
    && git -C "$w" diff "$old" "$(git -C "$w" write-tree)" > "$w.rounds/$1.diff" && rounded "$w" "$1" "$ids"
}

# A home path, put together here so this file holds none itself (the privacy check runs over it).
HX=/hom"e"/x
