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
