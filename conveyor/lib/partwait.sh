# SPDX-License-Identifier: Apache-2.0
# A card with no GitHub issue (a split part, say) whose `Depends on:` line names a sibling card of the record of such
# cards (TACARDS, lib/testaction.sh) that ended shut or closed with no landed line (#1891). The pick (testpick()) waits
# on a dependency until it lands (TADONE), and a shut card never writes a landed line, so the wait had no end and no
# sign. Here the part is blocked once, for the owner, with the reason PARTSHUT names, and its blocked line names the
# sibling's card as waitsOn. A retry of the sibling (`retry <sibling>`, or Retry of the part, which retries the
# sibling: retry(), lib/issues.sh) gives the part back, so it waits on the sibling again; so does the sibling's landing
# by another road (partfree()). A sibling whose lines do not read is not known to be shut: the part waits, as before.
# The entry keeps each card blocked so in depBlocks: such a card never built, so it uses up none of the part's tries
# (testpick()'s first retry, TCRETRY).

# Under the record's lock (testpick()), with the card records read (testpick()'s have): each part not picked yet, not
# held, that waits on a sibling whose card's last line is a closed or shut one and that has no landed line, is given a
# card (its entry's id, else a new one, as testpick() picks, also kept in its depBlocks) with a picked line and one blocked line. Prints the cards
# json with those cards set; when a part cannot be blocked, the cards json as it is then, and the part waits.
partshut() { # <the record's cards json> <the card lines read, one a line>
  local rec=$1 w i k why c l
  w=$(printf '%s\n%s\n' "$1" "$2" | jq -Rrn --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" 'input | fromjson as $r | [inputs | fromjson? | objects] as $l
    | ($l | map(select('"$TADONE"') | .card) | INDEX(.)) as $landed | ($l | map(.card | strings) | INDEX(.)) as $have
    | ($l | map(select(.card | type == "string")) | group_by(.card) | map({key: .[0].card, value: last.step}) | from_entries) as $last
    | def sib($d): first($r[] | . as $e | select($d | IN($e.id, $e.card, ($e.was // [])[]))) // null;
    $r | to_entries[] | select((.value.held | not) and (.value.card == null or $have[.value.card] == null)) | .key as $i
    | first(.value.body // "" | splits("\r?\n") | select(test("^\\s*Depends on:")) | scan("c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]*-[0-9]+(?![A-Za-z0-9_])")
        | sib(.) | select(. != null and (.card | type) == "string" and $landed[.card] == null and ($last[.card] // "" | IN("closed", "shut")))) // empty
    | [$i, .card, "waits on \(.card) (\(.title // "no title")), which was shut without landing: retry the sibling, or shut this part"] | @tsv') \
    || { echo "conveyor: the cards that wait on a shut sibling could not be read; they wait" >&2; printf '%s' "$rec"; return 0; }
  while IFS=$'\t' read -r i k why; do
    [ -n "$i" ] || continue
    c=$(jq -r --argjson i "$i" '.[$i] | select(.card == null) | .id // empty' <<<"$rec")
    if [ -z "$c" ] || [ -n "$(stdb ask card "$c")" ] || stdb ask lines retried | grep -F "\"card\":\"$c\"" >/dev/null; then c=$(tcfree "$rec"); fi
    # The record names the card first: a blocked line with no entry naming it would leave the part to be blocked again.
    l='.[$i] |= ((if .card == null then . else .was = (.was // []) + [.card] end) | .card = $c | .depBlocks = (.depBlocks // []) + [$c])'
    jq -c --argjson i "$i" --arg c "$c" "{cards: (.cards | $l)}" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" \
      && rec=$(jq -c --argjson i "$i" --arg c "$c" "$l" <<<"$rec") \
      && l=$(line "$c" 0 picked ok "$(jq -c --argjson i "$i" '.[$i] | {title} + (if .file != null then {testFile: .file} else {noIssue: (.label // "Card")} end) + (if .id | type == "string" then {entry: .id} else {} end)' <<<"$rec")") \
      && append "$l" && l=$(line "$c" 0 blocked ok "$(jq -cn --arg r "$why" --arg k "$k" '{reason: $r, waitsOn: $k}')") && append "$l" \
      && echo "conveyor: card $c $why" >&2 \
      || { rm -f "$TACARDS.new"; echo "conveyor: card $c waits on $k, which was shut without landing, but could not be blocked" >&2; }
  done <<<"$w"
  printf '%s' "$rec"
}
# Under the record's lock (testpick()), before partshut(), with the card records read: each part blocked waiting on a
# sibling (partshut()) whose sibling has landed since, by its own card or by one its entry took after it (a branch
# landed by hand as the sibling: `land-branch`, slicetake(), lib/lane.sh), is given back (retry()), so this turn's pick
# can take it: no retry of the sibling comes to give it back. With [look] (testpick() asked to look only, outside the
# lock), none is given back, but each is read as given back, as the pick under the lock would read it. Prints the card
# lines read without the lines of the parts given back; when the records cannot be read, the lines as they are given.
partfree() { # <the record's cards json> <the card lines read, one a line> [look]
  local f c
  local -a b=()
  f=$(printf '%s\n%s\n' "$1" "$2" | jq -Rrn --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" 'input | fromjson as $r | [inputs | fromjson? | objects] as $l
    | ($l | map(select('"$TADONE"') | .card) | INDEX(.)) as $landed
    | ($l | map(select((.card | type) == "string" and (.step | IN("landed", "closed", "blocked", "pushed")))) | group_by(.card) | map({key: .[0].card, value: last}) | from_entries) as $end
    | $r[] | .card | strings | . as $c | $end[$c] | select(. != null and .step == "blocked" and (.waitsOn | type) == "string")
    | .waitsOn as $d | select($landed[(first($r[] | . as $e | select($d | IN($e.id, $e.card, ($e.was // [])[]))) | .card) // $d] != null) | $c') \
    || { echo "conveyor: the cards blocked on a shut sibling could not be read; they stay blocked" >&2; printf '%s' "$2"; return 0; }
  for c in $f; do
    if [ -n "${3:-}" ] || DEPBACK=1 retry "$c" > /dev/null; then b+=("$c"); [ -n "${3:-}" ] || echo "conveyor: card $c waited on a shut sibling, which has landed since: it is given back" >&2
    else echo "conveyor: card $c waits on a sibling that has landed, but could not be given back; retry it with \`conveyor.sh retry $c\`" >&2; fi
  done
  [ ${#b[@]} != 0 ] && f=$(jq -Rc --args 'fromjson? | objects | select(.card | IN($ARGS.positional[]) | not)' "${b[@]}" <<<"$2") || f=$2
  printf '%s' "$f"
}
# The sibling card a part's lines (retry()'s) say it is blocked on (its last end line is a blocked one with waitsOn), or
# nothing: Retry of the part retries that sibling. Nothing while partback() gives the part back.
partsib() { # <the card's lines>
  [ -z "${DEPBACK:-}" ] || return 0
  jq -rs '[.[] | objects | select(.step | IN("landed", "closed", "blocked", "pushed"))] | last | select(. != null and .step == "blocked") | .waitsOn | strings' <<<"$1"
}
# Under the lock, after retry() gave back <card>: each part blocked waiting on it (partshut()) is given back too, its
# blocked line closed by the retry's, so the part waits on the sibling again.
partback() { # <card>
  local c
  [ -z "${DEPBACK:-}" ] || return 0
  for c in $(stdb ask issue cards 0 | jq -rs --arg k "$1" '[.[] | objects | select(.card | type == "string")] | group_by(.card)[]
      | map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | last | select(. != null and .step == "blocked" and .waitsOn == $k) | .card'); do
    if DEPBACK=1 retry "$c" > /dev/null; then echo "conveyor: card $c, which waits on $1, waits on it again"
    else echo "conveyor: card $c waits on $1, but could not be given back; retry it with \`conveyor.sh retry $c\`" >&2; fi
  done
}
