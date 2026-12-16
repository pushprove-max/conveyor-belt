# SPDX-License-Identifier: Apache-2.0
# The Done-when items that the owner, Mutation checks, or Conveyor ownership withdraws. Sourced by lib/donewhen.sh.
# The rule off (rules.mutwhen, mutwhen(), lib/mutate.sh) withdraws each item that asks for a mutation target
# (mutitem(), lib/donewhen.sh) from the briefs (withdrawnpart()) and from the Done-when check (DONEWHEN), which counts
# it as met with the reason "withdrawn: the rule Mutation checks is off": no check runs to reach the target. Full-suite
# certification items (dwfullsuite, DWFULLSUITE in lib/issueform.sh) are listed by withdrawnpart() under
# "Conveyor-owned:", counted as met by DONEWHEN, and left out of active review items (reviewactive(), lib/review.sh).
# The jq def dwgone($b) (part of DWITEMS, lib/donewhen.sh) gives the numbers of the mutation-withdrawn items of the
# item texts (its input) of the issue body <b>, from the named arguments off (true when the rule is off; with none,
# nothing is withdrawn) and h (DECIDEHEAD, lib/lane.sh): an item whose text the body holds from its owner's decisions
# heading on is never withdrawn, as the owner decided on it.
# The named arguments of DWITEMS in DWGONE, which the caller makes local: off true when the rule Mutation checks
# (mutwhen(), lib/mutate.sh) is off (false when the rule cannot be read, so nothing is withdrawn); fullcmds, the pack's
# normalized full-suite commands (fullsuitecmds(), lib/issueform.sh; fails when the pack cannot be read); and h, ap,
# own, dec for owner decisions when <issue json> is given.
dwgoneargs() { # [<issue json>], omitted for the mutation-only check before build
  local o=false d='' b='' fc=''
  [ "$(mutwhen 2>/dev/null)" != off ] || o=true
  fc=$(fullsuitecmds) || return 1
  if [ $# != 0 ]; then
    d=$(decidedpart "$1") || return 1
    if [[ -n ${DECIDEHEAD:-} && $1 == *"$DECIDEHEAD"* ]]; then
      b=$(jq -r '.body // ""' <<<"$1") || return 1
      b=$(unfenced 0 "" "$b") || { echo "$b" >&2; return 1; }
      b=$(awk -v h="$DECIDEHEAD" '$0 == h {keep=1; next} /^##? / {keep=0} keep' <<<"$b") || return 1
    fi
  fi
  DWGONE=(--argjson off "$o" --argjson fullcmds "$fc" --arg h "${DECIDEHEAD:-}" --arg ap "${DECIDEAT:-}" --arg own "$b" --arg dec "$d")
}
# The part of a brief that lists the withdrawn and Conveyor-owned items, after the issue's text (issuepart(), lib/session.sh:
# the build's brief, and the review's, which is the same brief): nothing with none.
WITHDRAWN='Withdrawn: the rule Mutation checks is off. Do not work on these and do not ask about them.'
CONVEYOROWNED='Conveyor-owned: verified by Conveyor'\''s Test and Push-check stages outside the sandbox. Do not run the full suite in the sandbox or block on these.'
withdrawnpart() { # <issue json>
  local -a DWGONE; dwgoneargs "$1" || return 1
  jq -r "${DWGONE[@]}" --arg w "$WITHDRAWN" --arg co "$CONVEYOROWNED" "$DWITEMS"'(.body // "") as $b | dwtexts as $t
    | ($t | dwaccepted($b)) as $a | ($t | dwfullsuite - $a) as $f
    | [[($t | dwgone($b) - $a - $f), $w], [$f, $co], [$a, "Withdrawn: accepted as not met by the owner."]]
    | map(. as [$ns, $why] | select($ns != []) | "\n\n\($why)\n" + ([$ns[] | "- " + $t[. - 1]] | join("\n"))) | join("")' <<<"$1"
}
# Keep the reason for older closed slices that gonein() reads. New cards block in cardbuild().
GONECLOSE='every Done-when item asks for a mutation result, and the rule Mutation checks is off'
# 0 when the issue <issue json> (a card's with no GitHub issue too: its text, as the brief reads it) has Done-when items
# and the rule withdraws each one: no session could do anything for it. 1 with no item, or with one item kept.
dwallgone() { # <issue json>
  local -a DWGONE; dwgoneargs || return 1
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
