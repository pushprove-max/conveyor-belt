# SPDX-License-Identifier: Apache-2.0
# Review state carried across passes of card() in lib/card.sh.

# Count sessions across ports. A later change always gets its review. Keep findings
# before a full review replaces them, unless a port is carrying them in finrev.
reviewroom() {
  : "${reviewcount:=$((pass - 1 + ${rounds:-0}))}"
  if [ "$fin" = NO-GO ]; then
    # A kept patch may carry deferred findings as well as the review of its last fix.
    [ -z "$earlier" ] || earlier=$(distinctearlier) || return 1
    finrev=$(filingreview "$wt.review" "$fin" "$earlier") || return 1
    earlier=$finrev
  elif [ -z "$fin" ] && [ -n "${last:-}" ]; then
    if [ -n "${merged:-}" ]; then keeplast; else keeplast "$earlier"; fi || return 1
    last=''
  fi
  savedeferred
}

# A block keeps the rounds even when the new review reads only the fix.
savedeferred() {
  if [ -n "${earlier:-}" ]; then
    mkdir -p "$wt.rounds" && printf '%s\n' "$earlier" > "$wt.rounds/deferred.new" &&
      mv -f "$wt.rounds/deferred.new" "$wt.rounds/deferred"
  elif [ -e "$wt.rounds/deferred" ]; then
    rm -f "$wt.rounds/deferred"
  fi
}

resumedeferred() {
  local dir=$fromk/$from.rounds
  [ ! -d "$CARDS/$from.rounds" ] || dir=$CARDS/$from.rounds
  [ -e "$dir/deferred" ] || return 0
  earlier=$(cat "$dir/deferred") || return 1
  # A lint repair can replace the kept NO-GO before afterreview sees it.
  if [ -n "${rlrev:-}" ]; then
    earlier=$(distinctearlier) && earlier=$(filingreview "$wt.review" NO-GO "$earlier") || return 1
  fi
  savedeferred
}

distinctearlier() {
  local current old
  current=$(findings "$wt.review") && old=$(findings <(printf '%s\n' "$earlier")) || return 1
  jq -nr --slurpfile k <(printf '%s\n' "$current") --slurpfile e <(printf '%s\n' "$old") '
    [$e[] | select(.key | IN($k[].key) | not) | .line] | select(length > 0) | .[], "VERDICT: NO-GO"'
}

# At the limit only serious findings go into the fix prompt and its round history.
fixroom() {
  [ -n "$atmax" ] && [ -n "$p1" ] || return 0
  deferred=$(jq -r 'select(.level == "P2" or .level == "P3") | .line' <<<"$ids") || return 1
  [ -n "$deferred" ] || return 0
  # A later GO leaves this review as the kept review for retry.
  earlier=$deferred$'\n'${earlier:-VERDICT: NO-GO}
  savedeferred || return 1
  earlyend=$(jq -cn --argjson p "$pass" --argjson r "$rounds" '{stop:"max-reviews", pass:$p, rounds:$r}') || return 1
  ids=$(jq -c 'select(.level == "P0" or .level == "P1")' <<<"$ids") || return 1
  rep=$(jq -c 'select(.level == "P0" or .level == "P1")' <<<"$rep")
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
