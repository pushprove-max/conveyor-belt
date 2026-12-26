# SPDX-License-Identifier: Apache-2.0
# Review state carried across passes of card() in lib/card.sh.

# A port resets pass and rounds. Keep the total across ports and count only passes that reached review.
reviewroom() { # <card>
  local limits mx
  : "${reviewcount:=$((pass - 1 + ${rounds:-0}))}"
  limits=$(reviewsnow "$1")
  mx=${limits%% *}
  (( reviewcount < mx + ${finalreview:-0} ))
}

# Before the first review there is no count yet and pass may not be set.
fixroom() {
  [ -z "${reviewcount:-}" ] || reviewroom "$c"
}

reviewblock() { # <step or landing conflict>
  # block stores only the first line as the reason. Retry needs the conflict prefix and the reviewed body.
  local first=${1%%$'\n'*}
  [[ $first != "rebase onto main conflicts: "* ]] || keepbody "$wt" "$issue"
  block "$c" "$n" "$wt" "$first: the change needs another review after $reviewcount reviews. Raise reviewsmax with conveyor.sh control rules reviewsmax=<n> and retry${1#"$first"}"
}

filingreview() { # <review file> <verdict> <earlier review>
  if [ -z "$3" ]; then
    cat "$1"
  elif [ "$2" = GO ]; then
    printf '%s\n' "$3"
  else
    grep -Ev "$NOTFINDING" <<<"$3" || [ $? = 1 ] || return 1
    cat "$1"
  fi
}

# A port reads the same outstanding findings as filing, even if it starts before cardland.
mergeearlier() {
  [ -n "$last" ] && [ -z "$merged" ] && [ -n "$earlier" ] || return 0
  filingreview "$wt.review" "$res" "$earlier" > "$wt.review.new" &&
    mv -f "$wt.review.new" "$wt.review" || {
      block "$c" "$n" "$wt" "the engine could not put back the last review of the earlier loop, so it could not file the findings of that review"
      return 1
    }
  merged=1
}
