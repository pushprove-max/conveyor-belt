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

reviewblock() { # <step>
  block "$c" "$n" "$wt" "$1: the change needs another review after $reviewcount reviews. Raise reviewsmax with conveyor.sh control rules reviewsmax=<n> and retry"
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
