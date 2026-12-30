# SPDX-License-Identifier: Apache-2.0
# Done-when items withdrawn by the owner or Conveyor. Sourced by lib/donewhen.sh.
# Mutation targets are withdrawn unless the owner explicitly keeps them. Full-suite
# certification items (dwfullsuite, DWFULLSUITE in lib/issueform.sh) are listed by withdrawnpart() under
# "Conveyor-owned:", counted as met by DONEWHEN, and left out of active review items (reviewactive(), lib/review.sh).
# DWGONE holds the named arguments of DWITEMS. h (DECIDEHEAD, lib/lane.sh) marks the owner's decisions,
# which keep a mutation target in scope when they repeat its text. fullcmds holds the pack's
# normalized full-suite commands (fullsuitecmds(), lib/issueform.sh; fails when the pack cannot be read); and h, ap,
# own, dec for owner decisions when <issue json> is given.
dwdecidesec() { # <text>: the DECIDEHEAD section of <text>, outside code fences
  local b
  b=$(unfenced 0 "" "$1") || { echo "$b" >&2; return 1; }
  awk -v h="$DECIDEHEAD" '$0 == h {keep=1; next} /^##? / {keep=0} keep' <<<"$b"
}
# The live DECIDEHEAD section of an in-flight card with no GitHub issue (<card>), read from TACARDS or MAINRED so
# `decide --accept-unmet` holds from the card's next Done-when check. Fails when an existing file cannot be read.
dwlivebody() { # <card id>
  local raw=''
  [[ -n ${DECIDEHEAD:-} && $1 =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]] || return 0
  if [ -n "${TACARDS:-}" ] && [ -e "$TACARDS" ]; then
    raw=$(jq -r --arg c "$1" 'first(.cards[]? | select(.id == $c or .card == $c) | .body | strings) // empty' "$TACARDS" 2>&1) \
      || { echo "conveyor: the record of the cards with no GitHub issue could not be read: $raw" >&2; return 1; }
  fi
  if [ -z "$raw" ] && [ -n "${MAINRED:-}" ] && [ -e "$MAINRED" ]; then
    raw=$(jq -r --arg c "$1" 'first(.reds[]? | select(.card == $c) | .decided | strings) // empty' "$MAINRED" 2>&1) \
      || { echo "conveyor: the main-red record could not be read: $raw" >&2; return 1; }
  fi
  [[ -n $raw && $raw == *"$DECIDEHEAD"* ]] || return 0
  dwdecidesec "$raw"
}
dwgoneargs() { # [<issue json> [<card id>]], omitted for the mutation-only check before build
  local d='' b='' fc='' ld='' num=''
  fc=$(fullsuitecmds) || return 1
  if [ $# != 0 ]; then
    d=$(decidedpart "$1") || return 1
    if [[ -n ${DECIDEHEAD:-} && $1 == *"$DECIDEHEAD"* ]]; then
      b=$(jq -r '.body // ""' <<<"$1") || return 1
      b=$(dwdecidesec "$b") || return 1
    fi
    if [ -n "${2:-}" ]; then
      num=$(jq -r '.number // 0 | numbers' <<<"$1" 2>/dev/null) || num=0
      if [ "${num:-0}" = 0 ]; then
        ld=$(dwlivebody "$2") || return 1
        [ -z "$ld" ] || d+=${d:+$'\n'}$ld
      fi
    fi
  fi
  DWGONE=(--argjson fullcmds "$fc" --arg h "${DECIDEHEAD:-}" --arg ap "${DECIDEAT:-}" --arg own "$b" --arg dec "$d")
}
# issuepart() (lib/session.sh) lists withdrawn and Conveyor-owned items after the issue text in both the build
# and review briefs. It omits the list when there are no such items.
WITHDRAWN='Withdrawn: Mutation checks run only on request. Do not work on these and do not ask about them.'
CONVEYOROWNED='Conveyor-owned: verified by Conveyor'\''s Test and Push-check stages outside the sandbox. Do not run the full suite in the sandbox or block on these.'
withdrawnpart() { # <issue json> [<card id>]
  local -a DWGONE; dwgoneargs "$1" "${2:-${c:-}}" || return 1
  jq -r "${DWGONE[@]}" --arg w "$WITHDRAWN" --arg co "$CONVEYOROWNED" "$DWITEMS"'(.body // "") as $b | dwtexts as $t
    | ($t | dwaccepted($b)) as $a | ($t | dwfullsuite - $a) as $f
    | [[($t | dwgone($b) - $a - $f), $w], [$f, $co], [$a, "Withdrawn: accepted as not met by the owner."]]
    | map(. as [$ns, $why] | select($ns != []) | "\n\n\($why)\n" + ([$ns[] | "- " + $t[. - 1]] | join("\n"))) | join("")' <<<"$1"
}
# Keep the reason for older closed slices that gonein() reads. New cards block in cardbuild().
GONECLOSE='every Done-when item asks for a mutation result, and the rule Mutation checks is off'
# 0 when the issue <issue json> (a card's with no GitHub issue too: its text, as the brief reads it) has Done-when items
# and each one is a withdrawn mutation target: no session could do anything for it. 1 with no item, or with one item kept.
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
