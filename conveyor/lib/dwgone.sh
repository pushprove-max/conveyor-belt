# SPDX-License-Identifier: Apache-2.0
# The Done-when items the rule Mutation checks withdraws. Sourced by lib/donewhen.sh. The rule off (rules.mutwhen,
# mutwhen(), lib/mutate.sh) withdraws each item that asks for a mutation target (mutitem(), lib/donewhen.sh) from the
# briefs (withdrawnpart()) and from the Done-when check (DONEWHEN), which counts it as met with the reason "withdrawn:
# the rule Mutation checks is off": no check runs to reach the target.
# The jq def dwgone($b) (part of DWITEMS, lib/donewhen.sh) gives the numbers of the withdrawn items of the item texts
# (its input) of the issue body <b>, from the named arguments off (true when the rule is off; with none, nothing is
# withdrawn) and h (DECIDEHEAD, lib/lane.sh): an item whose text the body holds from its owner's decisions heading on
# is never withdrawn, as the owner decided on it.
# The named arguments of dwgone in DWGONE, which the caller makes local: off true when the rule Mutation checks
# (mutwhen(), lib/mutate.sh) is off; false when the rule cannot be read, so nothing is withdrawn.
dwgoneargs() { local o=false; [ "$(mutwhen 2>/dev/null)" != off ] || o=true; DWGONE=(--argjson off "$o" --arg h "${DECIDEHEAD:-}"); }
# The part of a brief that lists the withdrawn items, after the issue's text (issuepart(), lib/session.sh: the build's
# brief, and the review's, which is the same brief): nothing with none.
WITHDRAWN='Withdrawn: the rule Mutation checks is off. Do not work on these and do not ask about them.'
withdrawnpart() { # <issue json>
  local -a DWGONE; dwgoneargs
  jq -r "${DWGONE[@]}" --arg w "$WITHDRAWN" "$DWITEMS"'(.body // "") as $b | dwtexts as $t | [$t | dwgone($b)[] | $t[. - 1]]
    | select(. != []) | "\n\n\($w)\n" + (map("- " + .) | join("\n"))' <<<"$1"
}
# The reason of a card closed before its build step (cardbuild(), lib/card.sh) when the rule withdraws each of its items.
GONECLOSE='every Done-when item asks for a mutation result, and the rule Mutation checks is off'
# 0 when the issue <issue json> (a card's with no GitHub issue too: its text, as the brief reads it) has Done-when items
# and the rule withdraws each one: no session could do anything for it. 1 with no item, or with one item kept.
dwallgone() { # <issue json>
  local -a DWGONE; dwgoneargs
  jq -e "${DWGONE[@]}" "$DWITEMS"'(.body // "") as $b | dwtexts as $t | $t != [] and ($t | dwgone($b) | length) == ($t | length)' <<<"$1" > /dev/null 2>&1
}
# The slices of <list> (a card id or #<issue> each, ", " between them) that a closed line of <records> (JSON lines)
# closed with the reason GONECLOSE: done for their umbrella, but not built. Its close comment (umbrellas(),
# lib/slices.sh) names them. Bug: it said each Done-when item of the umbrella was built. A retried slice is named in
# <list> by its entry, the first card's id, and its new card's picked line holds that entry: a closed card's entry
# counts too. Bug: a retried slice closed so was not named. With <reason>, the slices closed with that reason in place
# of GONECLOSE (MOVEDOUT, lib/paths.sh: a part the owner dropped as moved out of its issue).
gonein() { # <list> <records> [<reason>]
  jq -Rrn --arg s "$1" --arg r "${3:-$GONECLOSE}" '[inputs | fromjson? | objects] as $l
    | [$l[] | select(.step == "closed" and .reason == $r) | .card, "#\(.issue)"] as $g
    | ($g + [$l[] | select(.step == "picked" and (.card | IN($g[]))) | .entry | strings]) as $c
    | [$s | split(", ")[] | select(IN($c[]))] | join(", ")' <<<"$2"
}
# Under the lock: closes card <card> of issue <number> with the reason GONECLOSE, as closed() (lib/followups.sh) closes a
# card already done on main: its GitHub issue (none for issue 0) is closed with the reason as its comment, then the
# closed line is written, which counts a split part as done for its parent (TADONE, lib/paths.sh). Prints the
# reason when it fails.
goneclose() { # <card> <issue number>
  local l err
  l=$(line "$1" "$2" closed ok "$(jq -cn --arg r "$GONECLOSE" --argjson e "$(ending)" --argjson w "$(waited)" '{reason: $r} + $e + $w')") \
    || { echo "the engine cannot make the closed line, so it did not close the issue"; return 1; }
  [ "$2" = 0 ] || err=$(gh_write issue close "$2" --comment "Conveyor card $1 closed this issue before its build step: $GONECLOSE." 2>&1 >/dev/null) \
    || { echo "$GONECLOSE, so the card closes. The engine could not close the issue: ${err:0:400}"; return 1; }
  append "$l" || { echo "the engine closed the issue, but it could not write the closed line"; return 1; }
}
