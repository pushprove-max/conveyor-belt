# SPDX-License-Identifier: Apache-2.0
# The count of the cards that ended blocked in a row, and the pause of the loop's picks at the rule blockrun (issue
# 2076): a broken rule, prompt or tool that blocks every card would else block each card of the queue in turn, and burn
# the day's dollar limit while nobody watches. The count is kept in BLOCKRUNF (lib/paths.sh), a json list of
# {card, show: its issue, or its card id for a card of no issue}, oldest first. Each closing line append() writes to
# the card records (lib/records.sh) counts as it is written, whoever writes it (the loop, revive(), `shut`,
# `conveyor.sh land-branch`); a resume or the owner's release sets it back to none (blockclear()). Archiving lines, and
# moving a card's lines out (`retry`, a give-back), leave it as it is. The loop says its last read in loop.json as
# blockRun and blockPause (turnsay(), lib/run.sh); health reads the pause again (blocknow()), whether a loop runs or not.
# btold, this file's own: the reason the loop log said last.
btold=''

# The count, whole, on stdout (a json list of {card, show}; [] with no file). Fails, naming the file, when it holds
# anything else.
blockledger() {
  [ -e "$BLOCKRUNF" ] || { echo '[]'; return 0; }
  jq -cse 'select(length == 1) | .[0] | select(type == "array" and all(.[]; type == "object" and (.card | type) == "string" and (.show | type | IN("number", "string"))))' "$BLOCKRUNF" 2>/dev/null \
    || { echo "conveyor: $BLOCKRUNF holds no list of the cards blocked in a row; \`conveyor.sh control resume\` starts the count again" >&2; return 1; }
}

# The count after a closing line of <card> (append(), lib/records.sh: <step> is landed, closed or blocked), under the
# count's own lock, so two writers never lose one's card: a landed line sets it back to none; a closed line (a shut)
# takes the card out; a blocked line adds the card at the end, unless it waits for the owner's yes (to a visible
# change, YES, or to a lint policy change, LINTYES: health lists it as waiting) or the owner shut it (OWNSHUT, or
# while `shut` holds its mark, <card>.shut: shutopen(), lib/stuck.sh, writes it before it kills the card, so a block the
# loop writes for the killed card first does not count), or it is a split part that waits on a sibling shut without
# landing (waitsOn: partshut(), lib/partwait.sh, which partfree() gives back once the sibling is done), or its process
# was gone (GONE, lib/run.sh: revive() after a restart of the machine or the loop, and `retry` of a stuck card whose
# process is gone, stuckwhy() and unstick(), lib/stuck.sh; bug #3039: three cards a restart stopped paused the picks). GONE is read only where it is set: unset or empty, it matches no line. So no block that
# counts is written by a pick itself: pick() reads the count under the records' lock before it picks, and every other
# writer appends under that lock, so no card starts after the block that reaches the rule. A count that does not read
# starts again from this line. A count that cannot be written returns 1, its temp file removed, and append() says it;
# the line stays written. Each write first removes the temp files (blockrun.json.<pid>) left over 1 hour old, never
# the lock, in the state folder whether or not it is a symbolic link. Only a blocked line reads YES and LINTYES (names(),
# lib/prompts.sh) and OWNSHUT (lib/issues.sh): a landed or closed line is written in shells that never set them, set -u
# or not. Bug (#2567): `shut` of an open card set them only in its shutopen() subshell, and its own closed line then
# failed here, as YES was not set; bug (#2730): OWNSHUT was read bare, so under set -u with no lib/issues.sh a landed
# line failed too. A blocked line in a shell where they are not set fails, saying so: an empty form would let no
# blocked line count.
blockstep() { # <card> <issue> <step> <the line>
  local sh='' tmp="$BLOCKRUNF.$BASHPID" yes=${YES-} lintyes=${LINTYES-} own=${OWNSHUT-} gone=${GONE-}
  [ "$3" != blocked ] || { [ -n "$yes" ] && [ -n "$lintyes" ] && [ -n "$own" ]; } || { echo "conveyor: card $1: its blocked line has no YES, LINTYES or OWNSHUT to read (names() did not run, or lib/issues.sh was not sourced)" >&2; return 1; }
  [ ! -e "$CARDS/$1.shut" ] || sh=1
  ( flock 7 || exit 1
    find -H "${BLOCKRUNF%/*}" -maxdepth 1 -type f -name "${BLOCKRUNF##*/}.*" ! -name "${BLOCKRUNF##*/}.lock" -mmin +60 -exec rm -f {} + 2>/dev/null
    b=$(blockledger) || b='[]'
    jq -c --argjson b "$b" --arg c "$1" --argjson n "$2" --arg s "$3" --arg sh "$sh" --arg yes "$yes" --arg lintyes "$lintyes" --arg shut "$own" --arg gone "$gone" \
      '((.reason | strings) // "") as $r | ((.waitsOn | type) == "string") as $w
       | if $s == "landed" then [] else $b | map(select(.card != $c))
         + (if $s == "blocked" and $sh == "" and ($w | not) and ($r | startswith($yes) or startswith($lintyes) or startswith($shut) or ($gone != "" and startswith($gone)) | not)
            then [{card: $c, show: (if $n > 0 then $n else $c end)}] else [] end) end' <<<"$4" > "$tmp" \
      && mv -f "$tmp" "$BLOCKRUNF" ) 7>>"$BLOCKRUNF.lock" \
    || { rm -f "$tmp"; return 1; }
}

# A resume and the owner's release (control(), lib/control.sh; commands/control.sh for the release of a card of no
# issue): the count set back to none, under its lock, so a block written after it counts and none before it does.
blockclear() {
  ( flock 7 && printf '[]\n' > "$BLOCKRUNF.$BASHPID" && mv -f "$BLOCKRUNF.$BASHPID" "$BLOCKRUNF" ) 7>>"$BLOCKRUNF.lock"
}

# The pause's reason under <the control record> (its rule blockrun: 0, or no record, turns it off), on stdout, or
# nothing: "3 cards in a row blocked: #7, #8, #9" while the count is at the rule or over it. A count that does not
# read pauses the picks too, saying so: the guard holds until a resume starts the count again.
blocknow() { # <control record, or null>
  local k b
  k=$(jq -r '(objects | .rules.blockrun | numbers | select(. >= 0 and . == floor)) // 0' <<<"${1:-null}" 2>/dev/null) && [[ $k =~ ^[0-9]+$ ]] || k=0
  [ "$k" -gt 0 ] || return 0
  b=$(blockledger 2>/dev/null) || { echo "the count of the cards blocked in a row does not read ($BLOCKRUNF)"; return 0; }
  jq -r --argjson k "$k" 'select(length >= $k) | "\(length) cards in a row blocked: \(map(.show | if type == "number" then "#\(.)" else . end) | join(", "))"' <<<"$b"
}

# At each turn (turncount(), lib/run.sh), in run()'s own variables (ctl, blockrun, bhold): the count's issues and the
# pause's reason, as the count and the rule now give them. While a reason stands the turn picks no card, as under the
# machine hold, and pick() reads it again under the records' lock before it picks (lib/pick.sh), as append() writes
# the count under that lock; the cards in flight go on. The loop log says it once as it begins, and once as it ends.
blockhold() {
  blockrun=$(blockledger 2>/dev/null | jq -c 'map(.show)') && [ -n "$blockrun" ] || blockrun='[]'
  bhold=$(blocknow "${ctl:-null}") || bhold=''
  [ "$bhold" = "$btold" ] && return 0
  if [ -n "$bhold" ]; then echo "conveyor: picks paused: $bhold; \`conveyor.sh control resume\` clears the count" >&2
  else echo "conveyor: picks go on: the count of the cards blocked in a row is under the rule blockrun" >&2; fi
  btold=$bhold
}
