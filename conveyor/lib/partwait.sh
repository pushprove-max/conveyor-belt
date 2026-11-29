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
# Under the lock (retry()): split part <card>, given back (its lines in the retried file) and with no entry in TACARDS
# (a shut of the part once given back takes its entry off: testcardact(), lib/testcardact.sh), gets its entry back
# (#1914). The entry is made from its slice of the last split line, of the ended list, the card records or the retried
# file, whose cards name the part's entry id (the entry its picked line names, else <card>): its title, Done-when items
# and a `Depends on:` line for each earlier slice it depends on, as splitcards() (lib/slices.sh) makes it, with card
# <card>, was the other cards of the entry given back, oldest first, and depBlocks those of them and <card> blocked on a
# sibling (partshut()), which used up no try. retry() then gives it back as a card given back already, and the loop
# picks it again. A slice never picked whose entry is gone (a shut of it before its pick) is put back the same way, as
# its own card. Exit 1 and no line when <card> is no split part given back or has an entry still; 2 and a line when a
# card of the part landed or closed not shut (in the ended list or the card records), when the split line is not of the
# shape splitcards() writes (the line names it), or when the record cannot be read or written. Takes TACARDS.lock
# itself, but not with TACARDSHELD set (testpick() holds it).
partrestore() { # <card>
  local l e k s d n lock='' rec labels rc=0
  [ -n "${TACARDS:-}" ] || return 1
  l=$(stdb ask lines retried | jq -Rc 'fromjson? | objects | select(.card | type == "string")') || return 1
  # A slice never picked (no picked line) is its own entry id: the split line below must name it.
  e=$(jq -rs --arg c "$1" '(first(.[] | select(.card == $c and .step == "picked" and .issue == 0 and (.noIssue | strings | test("^Split part of #[1-9][0-9]*$")))) | .entry // $c) // $c | strings' <<<"$l") || return 1
  [ -n "$e" ] || return 1
  # The lines not given back: the ended list's (the archive run moves a closed umbrella's lines there) and the live ones.
  k=$({ endedrecs && echo && stdb ask lines cards; } | jq -Rc 'fromjson? | objects') || return 1
  s=$(printf '%s\n%s\n' "$k" "$l" | jq -Rcn --arg e "$e" '[inputs | fromjson? | objects | select(.step == "split" and any(.split.cards[]?; . == $e))] | sort_by(.time) | last // empty') || return 1
  [ -n "$s" ] || return 1
  # A card of the part (<card>, its entry id, a card picked for that entry, or a land-branch card of a branch named as
  # one of those or of a card so linked, as a land-branch card can take over another: pickbranch() names no entry, and
  # the trim drops the entry that linked it) that landed, or closed not shut: the part
  # is done, and its entry (trimmed by tcput()) is not put back.
  d=$({ jq -sc . <<<"$l" && printf '%s\n' "$k"; } | jq -Rrn --arg e "$e" --arg c "$1" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" 'input | fromjson as $old | [inputs | fromjson? | objects] as $live
    | ([$e, $c] + [($old + $live)[] | select(.step == "picked" and (.entry // .card) == $e) | .card | strings] | unique) as $m0
    | (def linked($r): . as $s | ($s + [$r[] | select(.step == "picked" and (.branch | strings | IN($s[]))) | .card | strings] | unique) as $n
        | if $n == $s then $s else $n | linked($r) end; $m0 | linked($old + $live)) as $m
    | first($live[] | select((.card | IN($m[])) and '"$TADONE"') | .card) // empty') || return 1
  [ -z "$d" ] || { echo "conveyor: card $1 has no entry to give back: its part was done already, as card $d; nothing to retry" >&2; return 2; }
  jq -e --arg e "$e" '(.issue | type) == "number" and .issue > 0 and (.card | type) == "string" and (.split.cards as $c | ($c | type) == "array" and all($c[]; type == "string")
      and (.split.slices | type) == "array" and (.split.slices | length) == ($c | length)
      and (.split.slices[$c | index($e)] | (.title | type) == "string" and (.doneWhen | type) == "array" and .doneWhen != [] and all(.doneWhen[]; type == "string")
        and ((.dependsOn // []) | type) == "array" and all((.dependsOn // [])[]; type == "number" and . >= 1 and . <= ($c | length))))' <<<"$s" >/dev/null 2>&1 \
    || { echo "conveyor: card $1 has no entry to give back, and the split line that names it is not of the shape a split part's entry is made from: ${s:0:300}; nothing changed" >&2; return 2; }
  n=$(jq -r .issue <<<"$s")
  names 2>/dev/null || :
  labels=$(jq -c --argjson n "$n" --arg a "${AREA:-}" --arg t "${TYPE:-}" --arg f "${FOLLOWUP:-}" --argjson p "${PRIOS:-[]}" '(first(.[]? | select(.number == $n)) // {})
    | (.labels // [] | map(.name) | map(select(($a != "" and startswith($a)) or . == $t or IN($p[]))) | unique) + [$f | select(. != "")]' "$ISSUES" 2>/dev/null) \
    || labels=$(jq -cn --arg f "${FOLLOWUP:-}" '[$f | select(. != "")]') || return 2
  if [ -z "${TACARDSHELD:-}" ]; then
    mkdir -p "$TESTACTS" 2>/dev/null
    { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the cards with no GitHub issue could not be locked; card $1 has no entry, and nothing changed" >&2; return 2; }
  fi
  if [ ! -e "$TACARDS" ]; then rec='[]'; else rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || { [ -z "$lock" ] || exec {lock}>&-; echo "conveyor: the record of the cards with no GitHub issue ($TACARDS) could not be read; nothing changed" >&2; return 2; }; fi
  if jq -e --arg e "$e" --arg c "$1" 'any(.[]; . as $x | $e, $c | IN($x.id, $x.card, ($x.was // [])[]))' <<<"$rec" >/dev/null; then rc=1
  else
    # The record and the lines go to jq on its input: Linux refuses an argument over 128 KiB.
    printf '%s\n%s\n%s\n' "$rec" "$s" "$l" | jq -Rcn --arg e "$e" --arg c "$1" --argjson labels "$labels" --arg at "$(clock)" 'input | fromjson as $r | input | fromjson as $sp
      | [inputs | fromjson? | objects] as $x | [$x[] | select(.step == "picked" and (.entry // .card) == $e and .card != $c)] | sort_by(.time) | map(.card) | unique as $was
      | [$x[] | select(.step == "blocked" and (.waitsOn | type) == "string" and (.card | IN($was[], $c))) | .card] | unique as $dep
      | $sp.split.cards as $ids | ($ids | index($e)) as $i | $sp.split.slices[$i] as $s | $sp.issue as $n
      | {cards: ($r + [{file: null, title: ($s.title | .[0:200]), body: ("Follow-up of #\($n): slice \($i + 1) of \($ids | length). Conveyor card \($sp.card) split #\($n) under the rule Split large issues. #\($n) stays open and held until each of its slices lands or is already done on main."
          + ([$s.covers // [] | .[]? | numbers | "- D\(.)"] | if . == [] then "" else "\n\n## The Done-when items of #\($n) this slice covers\n" + join("\n") end)
          + (($s.dependsOn // []) | if . == [] then "" else "\n\n" + (map("Depends on: \($ids[. - 1])") | join("\n")) end)
          + "\n\n## Done when\n" + ($s.doneWhen | map("- " + .) | join("\n"))),
        time: $at, id: $e, card: $c, label: "Split part of #\($n)", labels: $labels, parent: $n} + (if $was == [] then {} else {was: $was} end) + (if $dep == [] then {} else {depBlocks: $dep} end)])}' > "$TACARDS.new" \
      && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; echo "conveyor: the record of the cards with no GitHub issue could not be written; card $1 has no entry, and nothing changed" >&2; rc=2; }
  fi
  [ -z "$lock" ] || exec {lock}>&-
  [ "$rc" = 0 ] && echo "conveyor: card $1 had no entry in the record of the cards with no GitHub issue: it is put back from the split line of #$n (card $(jq -r .card <<<"$s"))"
  return "$rc"
}

# `conveyor.sh shut <card id> --done` (#1909), under the lock: split part <card>, ended blocked or shut with no landed
# line, whose work main already has (its session made no change and said so, say). It ends with a landed line that
# holds done "main" and no commit (sha ""), so TADONE reads it as landed: each part whose `Depends on:` names it is
# picked, and one blocked on it (partshut()) is given back at the next turn (partfree()). A plain `shut` writes no
# landed line, so those parts stay blocked. The part is its entry in the record of the cards with no GitHub issue
# (TACARDS), the one whose id, card or one of whose was is <card>, labelled "Split part of #<n>": the pick reads a part
# done by the entry's card alone (partshut(), partfree()), so <card> must be that card. A card that land-branch made
# the part's card (slicetake(), lib/lane.sh) is one; the card it took over is not. The record's lock (TACARDS.lock,
# taken after the lock, as pickbranch() does) is held from the read of the entry to the landed line, so the pick
# gives the part no new card in between. The card's lines are those of the ended list too (cardall(),
# lib/records.sh): a part shut long ago has its picked and closed lines there once the archive run moved them.
# Refused, with why and exit 2, for a card of an issue (`shut <issue> --closed` is that), a card of no such entry, an
# entry that is no split part, a card the part no longer has, a part with no card lines, an open card, a card that
# landed already and one closed as already done (closed(), lib/followups.sh: TADONE reads it as landed); exit 1 when the record or the card's lines do not read (one line that is no json is enough), or
# the line is not written.
partdone() { # <card id>
  local why l lock rc=0
  check || return 1
  [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]] || { echo "conveyor: $1 is no card of a split part: a card of an issue is closed with \`conveyor.sh shut <issue> --closed\` once the issue is closed; nothing changed" >&2; return 2; }
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be locked; nothing changed" >&2; return 1; }
  if [ -e "$TACARDS" ] && ! why=$(jq -er --arg c "$1" '.cards | arrays | first(.[] | select(. as $e | $c | IN($e.id, $e.card, ($e.was // [])[]))) // null
      | if . == null then "is in no entry of the record of the cards with no GitHub issue"
        elif (.label | strings | test("^Split part of #[1-9][0-9]*$")) | not then "is no split part: its entry is not labelled \"Split part of #<issue>\""
        elif (.card | type) == "string" and .card != $c then "is no longer the part'"'"'s card: its card is \(.card); shut that card with `--done`"
        elif .card == null then "has no card lines (a part not picked yet is taken off the record with `conveyor.sh shut \($c)`)"
        else "" end' "$TACARDS" 2>/dev/null); then
    echo "conveyor: the record of the cards with no GitHub issue could not be read; nothing changed" >&2; rc=1
  elif [ ! -e "$TACARDS" ]; then why="is in no entry of the record of the cards with no GitHub issue"; fi
  [ "$rc" = 0 ] && [ -z "$why" ] && { why=$(cardall "$1" | jq -rs --arg c "$1" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" 'map(select(.card == $c)) as $l
    | if $l == [] then "has no card lines (a part not picked yet is taken off the record with `conveyor.sh shut \($c)`)"
      elif $l | any(.[]; .step | IN("landed", "pushed")) then "landed already"
      elif $l | any(.[]; .step == "closed" and (.reason // "" | IN($shut, $own, $eng) | not)) then "was closed as already done on main, and each part that depends on it can be picked already"
      elif $l | any(.[]; .step | IN("closed", "blocked")) | not then "has not ended: stop it with `conveyor.sh shut \($c)` first"
      else "" end') || { echo "conveyor: the lines of card $1 could not be read; nothing changed" >&2; rc=1; }; }
  if [ "$rc" = 0 ] && [ -n "$why" ]; then echo "conveyor: card $1 $why; nothing changed" >&2; rc=2
  elif [ "$rc" = 0 ]; then
    l=$(line "$1" 0 landed ok '{"done":"main"}') && append "$l" || { echo "conveyor: the landed line of card $1 could not be written" >&2; rc=1; }
  fi
  exec {lock}>&-
  [ "$rc" = 0 ] && echo "conveyor: card $1 was shut as done on main: it is landed with no commit, and each part that depends on it can be picked"
  return $rc
}
# Under the lock (again(), commands/retry.sh): `retry <issue>` of the umbrella of a split into cards with no GitHub
# issue (the newest split line of <issue> names its cards, and no card of <issue> was picked after it) gives back each
# slice that did not land: one whose card is blocked or was shut (a closed line with a shut reason), and one with no
# card and no entry in TACARDS (lost: retry() puts its entry back from the split line, partrestore()). Each is given
# back by `retry <its card>`, so it keeps its entry id and a sibling's `Depends on:` still names it; with fresh, its
# kept work is dropped. A slice is done (TADONE: landed, ALREADY-DONE, shut --done) when a card of its entry (its id,
# the entry's card and was, a card picked for it, a land-branch card of a branch named as one of those or of a card so linked) has such a line in the card records or the ended list; done, in
# flight, waiting in the queue, or blocked waiting on a sibling (partshut(): partback() gives it back with that
# sibling), it is left as it is. Prints one line a slice given back, then the lines its retry prints (where its next
# card starts, and each sibling given back with it). Exit 1 and no line when
# <issue> is no such umbrella; 2 and a line when its split line is not of the shape read here (the line names it),
# when the records cannot be read, when no slice is to be given back, or when one could not be (the others are).
umbrellaback() { # <issue> [fresh]
  local n=$1 l s r tac o i c how x e rc=0 f=()
  [ -z "${2:-}" ] || f=(fresh)
  l=$({ endedrecs && echo && stdb ask lines cards; } | jq -Rc 'fromjson? | objects') || { echo "conveyor: the card records of #$n could not be read; nothing changed" >&2; return 2; }
  s=$(jq -sc --argjson n "$n" '[.[] | select(.issue == $n)] as $i | [$i[] | select(.step == "split" and (.split.cards // []) != [])] | sort_by(.time) | last
    | select(. != null) as $s | select(all($i[]; .step != "picked" or .time <= $s.time)) | $s' <<<"$l") || { echo "conveyor: the card records of #$n could not be read; nothing changed" >&2; return 2; }
  [ -n "$s" ] || return 1
  r=$(stdb ask lines retried | jq -Rc 'fromjson? | objects') || { echo "conveyor: the retried file of the card records could not be read; nothing changed" >&2; return 2; }
  jq -e '(.split.cards | type) == "array" and all(.split.cards[]; type == "string" and test("^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$"))' <<<"$s" >/dev/null 2>&1 \
    || { echo "conveyor: #$n is the umbrella of a split, but its split line is not of the shape its slices are read from: ${s:0:300}; nothing changed" >&2; return 2; }
  if [ ! -e "${TACARDS:-/nonexistent}" ]; then tac='[]'; else tac=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    || { echo "conveyor: the record of the cards with no GitHub issue ($TACARDS) could not be read; nothing changed" >&2; return 2; }; fi
  o=$(jq -rn --slurpfile sp <(printf '%s' "$s") --slurpfile tac <(printf '%s' "$tac") --slurpfile live <(printf '%s\n' "$l") --slurpfile ret <(printf '%s\n' "$r") \
    --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" '$sp[0].split.cards as $ids | $tac[0] as $tac | ($live | map(select(.card | type == "string"))) as $live
    | range($ids | length) as $i | $ids[$i] as $e
    | ([$e] + [$tac[] | select(.id == $e) | .card, (.was // [])[]] + [($live + $ret)[] | select(.step == "picked" and (.entry // .card) == $e) | .card] | map(strings) | unique) as $m0
    | (def linked($r): . as $s | ($s + [$r[] | select(.step == "picked" and (.branch | strings | IN($s[]))) | .card | strings] | unique) as $n
        | if $n == $s then $s else $n | linked($r) end; $m0 | linked($live + $ret)) as $m
    | select(any($live[]; (.card | IN($m[])) and '"$TADONE"') | not)
    | [$live[] | select(.card | IN($m[]))] as $mine
    | (if $mine != [] then
        ($mine | group_by(.card) | map({card: .[0].card, t: (map(.time) | max), end: (map(select(.step | IN("landed", "closed", "blocked"))) | . as $x
          | [range(length) as $j | $x[$j] | select(.step != "blocked" or ($x[$j + 1:] | all(.step == "blocked")))] | last)}) | sort_by(.t) | last)
        | select(.end != null and (.end.waitsOn | type) != "string") | [.card, (if .end.step == "closed" then "shut" else "blocked" end)]
      elif any($tac[]; .id == $e or (.card | IN($m[]))) then empty
      else [([$ret[] | select(.step == "picked" and (.entry // .card) == $e)] | sort_by(.time) | last | .card // $e), "lost"] end)
    | "\($i + 1)\t\(.[0])\t\(.[1])"') || { echo "conveyor: the slices of #$n could not be read; nothing changed" >&2; return 2; }
  [ -n "$o" ] || { echo "conveyor: #$n is the umbrella of a split, and none of its slices is blocked, shut or gone from the queue: each landed, is done on main, waits in the queue or is on the belt; nothing changed" >&2; return 2; }
  e=$(mktemp) || { echo "conveyor: no temporary file for the slices of #$n; nothing changed" >&2; return 2; }
  while IFS=$'\t' read -r i c how; do
    case $how in
      shut) how="it was shut without landing" ;; blocked) how="it was blocked" ;; *) how="it had no entry in the queue, which is put back from the split line" ;;
    esac
    # retry's own lines follow, as `retry <card>` prints them: where the next card starts (kept work, nothing, or the
    # tip of a land-branch card's branch) and each sibling partback() gives back with it.
    if x=$(retry "$c" "${f[@]}" 2>"$e"); then echo "conveyor: slice $i of #$n, card $c, is given back: $how"; [ -z "$x" ] || printf '%s\n' "$x"; cat "$e" >&2
    else x=$(cat "$e"; printf '%s' "$x"); echo "conveyor: slice $i of #$n, card $c, could not be given back: ${x//$'\n'/ }" >&2; rc=2; fi
  done <<<"$o"
  rm -f "$e"
  return "$rc"
}
