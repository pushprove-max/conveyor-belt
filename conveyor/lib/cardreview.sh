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

# What card() does after a review, decided from its verdict (res) and the loop's state, with nothing done: after is priv (a last
# NO-GO still holds a privacy hit of its own with no round left: the card is shut, its work kept, the hit on the self-heals list),
# go (land), last (land with follow-ups), repeat (block a failed fix), nofinding (a NO-GO with no
# finding to fix: block) or fix (a fix round). It reads card()'s wt, issue, res, fin, finrev, finend, pass, rounds (the rounds a retried card carries), rebased, tfix, lfix, lintfixed, mode, privfix and p1fix, and sets card()'s after, last, earlier, earlyend, fin, rep, hard, priv, p1, p2warm (p2warmed: cardfix() has run the card's one warm P2 round), stop, last0, ended, isfu, postmaxsc and why (bash's dynamic scope).
# Docs drift, on the card's own lines too, is a kind kept off the belt (harmonly(), lib/followups.sh): it never blocks the card, and the docs list takes it (issue 2010).
afterreview() {
  local d limits mx count=${reviewcount:-$((pass + rounds))}
  limits=$(reviewsnow "${wt##*/}") || return 1
  mx=${limits%% *}
  atmax=''
  (( count < mx )) || atmax=1
  # The review of a port carries the earlier loop's last NO-GO: its findings are filed again as the card lands, whatever later reviews say. A NO-GO on
  # it is fixed and goes round the loop as any card's. Bug: only a GO on it carried them, so a GO after a fix of the port's own finding filed none.
  last=''; [ "$fin" != NO-GO ] || { earlier=$finrev; earlyend=$finend; }; fin=''
  [ -z "${rlrev:-}" ] || [ "$mode" = land ] || [ -n "$earlier" ] || earlier=$rlrev # A retry by review-land files its kept review's findings (rlrev, resumeplan()) whatever a later review says: each review after that one (mode no longer land) carries it as the earlier loop's last NO-GO. Bug: a GO after a test fix, or after the fix of a port's own finding, dropped the finding that blocked the card. An earlier already set is kept: after the port of a last NO-GO it is that review (finrev), which cardland() made of rlrev's findings and the review's own. Bug: rlrev replaced it, and a P2 that review added was filed nowhere.
  # A repeated serious harm finding at the limit goes to the automatic review retry.
  rep=''; [ "$res" != NO-GO ] || rep=$(repeats "$wt") || return 1
  hard=$(harmonly "$wt" <<<"$rep" | jq -rs '
    first(.[] | select(.level == "P0" or .level == "P1")) | select(.) |
    "[\(.level)]" as $mark | "\(.rounds) " + (.line | if startswith($mark) then . else $mark + " " + . end)[:300]') || return 1
  read -r hardrounds hard <<<"$hard"
  # A last NO-GO with a finding that is a privacy hit in the card's own change (privown(), lib/followups.sh) gets
  # another fix round, up to PRIVFIXES of them (privfix counts them), and lands only once a last review finds no such hit: a
  # follow-up would land the hit on main. A hit still there after them shuts the card (after priv, cardfix()). Bugs: it was filed as a follow-up the privacy check refused; after its round, a new hit landed. Only in a public repository (privmode()): a private one's main is not published, so there such a hit lands as any finding.
  # stop: why this review ends the loop (loopstop()), empty when a fix round follows.
  # Below the limit, a last review can still get its one P0 or P1 fix.
  priv=''; stop=''; last0=''; p1=''; p2warm='' # p2warm: the fix round is the card's one warm P2 round (p2warmed), for the warm session only (cardfix())
  if [ -n "$hard" ]; then stop=repeat
  else
    stop=$(loopstop "$res" "$count" "$rebased" "$([ "${tfix:-0}" -le "${pretfix:-0}" ] || echo "$tfix")" "$lfix" "$mode" "$rep" "$wt.review" "$limits") # a test fix before the first review (pretest(), lib/cardland.sh: pretfix) makes no review a last one
    [ "$stop" != new-p2 ] || { d=$(fudepth "$issue") && [ "$d" -lt "$MAX_DEPTH" ]; } || stop=''; [ "$stop" != new-p2 ] || [ -n "${p2warmed:-}" ] || [ "$(findings "$wt.review" | harmonly "$wt" | jq -s 'any(.level == "P2")')" != true ] || ! fixcanresume "$wt" || { stop=''; p2warm=1; } # a card at the follow-up depth cap files none: it gets the fix round (bug: its P2s landed, declined); a review (any pass) with a P2 harm finding, while the build session is warm (fixcanresume(), lib/claudelast.sh), gets one fix round in it, once a card (p2warmed): a second such review, P3s alone, or a cold session stop (bug: known P2s landed while that session could fix them; issue 2934: review 2 on got none)
  fi
  if [ -n "$stop" ] && [ "$res" != GO ] && [ "$(privmode)" = public ]; then
    priv=$(privown "$wt")
  fi
  [ -z "$stop" ] || [ "$res" = GO ] || last0=$(findings "$wt.review" | harmonly "$wt" | jq -rs 'map(select(.level == "P0")) | first // empty | .line[:300]')
  if [ -n "$stop" ] && [ "$res" != GO ] && [ -z "$hard$priv" ] &&
    { [ "$mode" != land ] || [ -z "${rland:-}${tland:-}" ]; } &&
    { [ -n "$atmax" ] || [ -z "${lintfixed:-}" ]; }; then
    p1=${last0:-$(findings "$wt.review" | harmonly "$wt" | jq -rs 'map(select(.level == "P1")) | first // empty | .line[:300]')}
  fi
  # Break non-convergent P0/P1 loops past reviewsmax after 2 consecutive sameClass non-progress rounds on touched files.
  if [ -n "$atmax" ] && [ -n "$p1" ] && [ "$count" -gt "$mx" ]; then
    local cur_sc=${sc:-}
    [ "$cur_sc" = true ] || [ "$cur_sc" = false ] || cur_sc=$(sameclass "$wt" "${scr:-}") || cur_sc=false
    if [ "$cur_sc" = true ] && [ "$(sameclassp1 "$wt" "${scr:-}")" = true ]; then
      postmaxsc=$((${postmaxsc:-0} + 1))
      if [ "$postmaxsc" -ge 2 ]; then
        hard=$p1
        [[ $hard =~ ^\[P[0-3]\] ]] || hard="[P1] $hard"
        hardrounds=${scr:-$((count - 1))}
        stop=repeat
        p1=''
      fi
    else
      postmaxsc=0
    fi
  elif [ -z "$atmax" ] || [ -z "$p1" ]; then
    postmaxsc=0
  fi
  if { [ -n "$priv" ] && [ "${privfix:-0}" -lt "$PRIVFIXES" ]; } ||
    { [ -n "$p1" ] && { [ -n "$atmax" ] || [ -z "$p1fix" ]; }; }; then
    stop=''; last0=''
  fi
  ended=$(jq -cn --arg s "$stop" --argjson p "$pass" --argjson r "$rounds" 'if $s == "" then {} else {stop: $s, pass: $p, rounds: $r} end') # the review line, and the filed line after it, say why the loop ended: stop, with pass and rounds as they are here
  # A fresh finding replaces the same key in the carried review, even when only its proof changed.
  if [ "$res" = NO-GO ] && [ -n "$earlier" ]; then
    earlier=$(distinctearlier) || return 1
  fi
  if [ -n "$stop" ] && [ -n "$priv" ]; then after=priv
  elif [ "$stop" = repeat ] && [ -n "$hard" ] && [ -n "$atmax" ]; then after=repeat
  elif [ "$res" = GO ] && [ -z "$earlier" ]; then after=go
  elif [ -n "$stop" ]; then
    # A card whose issue is a follow-up at the depth cap (fudepth(), lib/fufile.sh) files none: as it lands, its P2 and P3 findings go on the self-heals list and each P0 or P1 gets its own card (capheals(), lib/fufile.sh). A depth that cannot be read counts as the cap.
    after=last; last=1; isfu=1; d=$(fudepth "$issue") && [ "$d" -lt "$MAX_DEPTH" ] && isfu=''
  # A NO-GO with no finding (an UNPROVEN line alone, say) has nothing for a fix session to fix, or to number: the card blocks with the reviewer's own line (its first UNPROVEN line, else its VERDICT line), cut at 200 characters.
  elif ! grep -Evq "$NOTFINDING" "$wt.review"; then after=nofinding; why=$(grep -m1 '^UNPROVEN:' "$wt.review" || grep -m1 '^VERDICT:' "$wt.review")
  else after=fix
  fi
  return 0
}
