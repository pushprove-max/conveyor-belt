# SPDX-License-Identifier: Apache-2.0
# How a sighting of a finding finds its entry on the self-heals list (SELFHEALS, lib/paths.sh) or in the record of the
# entries that expired from it (HEALSDROPPED), and what it does there. Sourced by lib/followups.sh, which holds healsadd()
# (a listing) and calls these; healsseen() (a finding seen again that goes to no list) is called by judged() (lib/review.sh).

# jq: the finding of an entry without its Proof or its audit How, which move with the code and are worded again when the logs
# show the finding (exk: what two sightings of one finding at one place have in common), without its audit number (R1; two
# findings of an audit with different numbers are two findings, whatever their wording: rno), level, kind and id marks,
# which a later review gives it another way, without the backticks an audit puts round a place, without the line numbers of its file:line places, which move when a line is added
# above them, and without the stops that end it (key); the entries of <list> that a sighting $l ({card, issue, repo, finding,
# effect, why, from}; $id, the id its entry would have; $hb, the batch ids healsids() gives the sighting's card) names
# (same): its own id, or on the self-heals list one that the sighting's card does not itself hold (so a repeat review on
# another card never adds a second unbatched row beside a held one, while the batch card's own review appends an unbatched
# row that outlives healsbatchgone() when the batch card lands with the finding unfixed) with the same finding of this repository (a listing of a card matches a live entry that card holds by its exact finding
# alone: two findings of one card that differ in their line numbers only are two findings; an entry another card saw is that
# card's now; in the record of expired entries (same(true)) one card's finding may have moved, so its line numbers need not
# match), and for a sort of the same issue, an entry of a sort alone; and what a sighting at time $t does to such an entry
# (again): it is seen now (on the self-heals list, seen), one more time (sightings, which the Board's Self-heals page shows as "seen N×"), loses a
# check's fixed-unchanged mark (lib/healscheck.sh: the finding came back after that check, so `heals fixed` and `heals
# check keep` refuse the old mark; bug: they took it), and, as no batch card holds it, it is of the card that saw it (and, from a review, of its issue: heals
# batch waits for that card to end), takes the area $l gives when it has none (an entry listed before the pack had its
# path-to-area map, lib/areas.sh; one with an area keeps it), and, when $l gives them, takes its kind, reason, heal (none when $l gives none) and finding (the text the listing has now: a
# sort counts the findings its issue still holds against the entries' text; an entry of a sort that a review sees again keeps the
# finding the sort stored, as healsitems() (lib/heals.sh) reads that text). A sighting names the entries that are as close to its
# finding as any are (tier): with its own text (exk) first, then with its text but for the level marks, backticks and the colon
# after a place (its line numbers kept: lkey), then with its text but for the line numbers (key); the entries of a nearer tier hide those of a farther one.
# HEALSKEYS has the text forms (key and rno of an exk), and healskeys those of a finding (exk, key, rno), worked out once for each entry
# of a call (healsmany()) and kept beside it: HEALSSAME's same() and tier() take an entry so kept ({e: <the entry>, k:
# its healskeys}) and compare $lk, the healskeys of $l's finding. lkey alone is worked out when a tier needs it: on a long
# finding its regex takes far longer than the others.
HEALSKEYS="$HEALSONE"'def exk: one | sub("(?i)[.:;]* (- how|proof):.*$"; "");
  def rno: first(capture("^(?<r>R[0-9]+) ") | .r) // null;
  def lkey: exk | sub("^R[0-9]+ "; "") | sub("^(\\[[^\\]]*\\] ?)+"; "") | gsub("`"; "")
    | gsub("(?<p>[A-Za-z0-9_./-]+:[0-9]+(-[0-9]+)?):"; "\(.p)") | sub("[.:;]+$"; "");
  def key: sub("^R[0-9]+ "; "") | sub("^(\\[[^\\]]*\\] ?)+"; "") | gsub("`"; "")
    | gsub("(?<f>[A-Za-z0-9_./-]+):[0-9]+(-[0-9]+)?(?![0-9A-Za-z]):?"; "\(.f)") | sub("[.:;]+$"; "");
  def healskeys: exk | {exk: ., key: key, rno: rno};'
HEALSSAME='def heldby: .batched != null and ((.batched | tostring) as $x | ($x | IN(($hb // [])[] | tostring)) or (($l.issue | type) == "number" and $l.issue != 0 and ($l.issue | tostring) == $x) or (($l.card | type) == "string" and $l.card != "" and $l.card == $x));
  def same($d): .k as $k | .e | type == "object" and (.id == $id or ($l.effect != "docs drift" and (heldby | not) and ($l.effect == null or $d or .card != $l.card or $k.exk == $lk.exk) and $k.key == $lk.key
    and ($k.rno == null or $lk.rno == null or $k.rno == $lk.rno)
    and (.repo // $l.repo) == $l.repo and ($l.from != "sort" or (.from == "sort" and .issue == $l.issue))));
  def same: same(false);
  def tier($x): if $x == 2 then .k.exk == $lk.exk elif $x == 1 then (.e.finding | lkey) == ($l.finding | lkey) else true end;
  def again: (if $sd then .seen = $t else . end) | .sightings = (.sightings // 0) + 1 | (if .check.verdict? == "fixed-unchanged" then del(.check) else . end) | if .batched == null then .card = $l.card | (if .from == "review" then .issue = $l.issue else . end)
    | (if (.area // "") == "" and ($l.area // "") != "" then .area = $l.area else . end)
    | (if $l.effect then .effect = $l.effect | .why = $l.why | (if $l.heal then .heal = $l.heal else del(.heal) end) | (if .from == "sort" and $l.from != "sort" then . else .finding = $l.finding end) else . end) else . end;'
# jq: a row of HEALSDROPPED that a listing takes back to the self-heals list keeps its dropped mark as expired, with the
# fields again sets from the sighting as they were (was: only those it had); a row that goes back to the record as it
# expired (healsharm(), healsdrop(), lib/heals.sh; healsunput(), lib/review.sh) takes its dropped mark and those fields back,
# so the Board shows the source of the earlier move or drop, not the later sighting's issue and reason. A row with
# no was (taken back by healstake(), lib/followups.sh, which sets no field) keeps its fields. A row whose expired mark
# is a move up to harm (a review listed it again after that move) and whose dropped mark is not (Drop now, the expiry)
# keeps that expired mark, and its was, when it comes back (healsharmkept): the Board's harm tile still counts the move.
# Its dropped mark, with its was, waits in keptdrop then, and is the one it takes back when it goes back to the record,
# with its expired mark kept: the Board shows the later drop, not the move. healskeep(<was>) is healstake()'s, with {}.
HEALSBACK='def healswas: ["card", "issue", "area", "effect", "why", "heal", "finding"];
  def healsharmkept: .expired.why == "harm" and .dropped.why != "harm";
  def healskeep($was): (if healsharmkept then .keptdrop = .dropped + $was else .expired = .dropped + $was | del(.keptdrop) end) | del(.dropped);
  def healskeep: healskeep({was: with_entries(select(.key | IN(healswas[])))});
  def healsback: (.keptdrop != null) as $kd | (if $kd then .keptdrop else .expired end) as $m | ($m.was // null) as $w
    | .dropped = ($m | del(.was)) | (if $kd then del(.keptdrop) else del(.expired) end)
    | if $w == null then . else reduce healswas[] as $k (.; if $w | has($k) then .[$k] = $w[$k] else del(.[$k]) end) end;'
# jq, on {f: <list's entries>, d: <HEALSDROPPED's>, fw, dw, rids}: the sightings of $ls ([{id, l, b?}], each a sighting $l
# with the id $id its entry would have and optional batch ids $hb from healsids(), HEALSSAME) at time $t, in order, each on the entries as the ones before it left
# them (healsagain() says what one does; $all: no listing, $sd: the list is the self-heals list). A sighting names the
# first entry of the nearest tier that has one: 2, its finding text as the sighting has it (its Proof and How aside, its
# line numbers kept: exk), 1, the same but for the level marks, backticks and the colon after a place (lkey), 0, the
# same but for the line numbers too (key). fw and dw say which list changed; rids gets the id each sighting names, or "".
HEALSMANY="$HEALSKEYS$HEALSBACK"'def kept: {e: ., k: (if type == "object" then .finding | healskeys else null end)};
  .f |= map(kept) | .d |= map(kept)
  | reduce $ls[] as {id: $id, l: $l, b: $hb} (.; ($l.finding | healskeys) as $lk | '"$HEALSSAME"'
  .f as $fs | .d as $ds
  | (first(range(2; -1; -1) as $x | (first($fs[] | select(same(false) and tier($x)) | .e.id) // null) as $rid
      | (if $sd and ($all or $rid == null) then first($ds[] | select(same(true) and tier($x)) | .e.id) // null else null end) as $drid
      | select($rid != null or $drid != null) | {$x, $rid, $drid}) // {x: 0, rid: null, drid: null}) as {x: $x, rid: $rid, drid: $drid}
  | (if $rid == null then . else .fw = true | .f |= map(if (if $all then same and tier($x) else .e.id == $rid end) then .e | again | kept else . end) end)
  | (if $drid == null then . elif $all then .dw = true | .d |= map(if same(true) and tier($x) then .e |= (.seen = $t | .sightings = (.sightings // 0) + 1) else . end)
    else .fw = true | .dw = true | .f += [.d[] | .e | select(type == "object" and .id == $drid) | healskeep | again | kept] | .d |= map(select(.e | type != "object" or .id != $drid)) end)
  | if $add and $rid == null and $drid == null then
      .fw = true | .f += [({id: $id, time: $t} + $l) | kept] | .rids += [$id]
    else .rids += [$rid // $drid // ""] end)
  | .f |= map(.e) | .d |= map(.e)'
# The sightings <sightings> (JSON [{id, l}], HEALSMANY) at time <time> of findings of entries of <list>, with the caller
# holding the list's lock: one read of the list and of HEALSDROPPED for all of them, and one write of each that changed,
# so the time under the lock does not grow with the sightings times the list's size (issue 3234). A list that is missing
# has no entries. Prints the id each sighting names, one a line, an empty line for one that names none. Fails when a
# file cannot be read (a line that is no JSON too) or written.
healsmany() { # <list> <time> <restore: 1 | 0 | add (list new entries too)> <sightings: JSON>
  local f=$1 o=$1.many fl=/dev/null dl=/dev/null sd=false r w=()
  [ ! -e "$f" ] || fl=$f
  [ "$f" != "$SELFHEALS" ] || { sd=true; [ ! -e "$HEALSDROPPED" ] || dl=$HEALSDROPPED; }
  jq -cn --slurpfile f "$fl" --slurpfile d "$dl" --arg t "$2" --argjson all "$([ "$3" = 0 ] && echo true || echo false)" --argjson sd "$sd" \
    --argjson add "$([ "$3" = add ] && echo true || echo false)" 'input as $ls | {f: $f, d: $d, fw: false, dw: false, rids: []} | '"$HEALSMANY" <<<"$4" > "$o" && r=$(jq -r '.fw, .dw, .rids[], "."' "$o") && mapfile -t w <<<"$r" \
    && [ "${#w[@]}" -ge 3 ] && unset 'w[-1]' || { rm -f "$o"; return 1; } # the "." keeps the empty lines of the last rids
  if [ "${w[0]}" = true ]; then jq -c '.f[]' "$o" > "$f.new" || { rm -f "$o" "$f.new"; return 1; }; fi
  if [ "${w[1]}" = true ]; then jq -c '.d[]' "$o" > "$HEALSDROPPED.new" || { rm -f "$o" "$f.new" "$HEALSDROPPED.new"; return 1; }; fi
  rm -f "$o"
  { [ "${w[0]}" != true ] || mv -f "$f.new" "$f"; } && { [ "${w[1]}" != true ] || mv -f "$HEALSDROPPED.new" "$HEALSDROPPED"; } || { rm -f "$f.new" "$HEALSDROPPED.new"; return 1; }
  [ "${#w[@]}" = 2 ] || printf '%s\n' "${w[@]:2}"
}
# One lock and one list read for all the entries a review sends to this list.
healswrite() { # <list> <card> <issue> <entry>...
  local b ls t
  b=$(healsids "$2" "$3") && ls=$(printf '%s\n' "${@:4}" | jq -cs --argjson b "$b" 'map(.b = $b)') || return 1
  ( flock 9 && t=$(clock) && healsmany "$1" "$t" add "$ls" ) 9>>"$1.lock"
}
# A sighting at time <time> of the finding of an entry of <list>, with the caller holding the list's lock (healsmany()).
# It names the entries of the nearest tier (HEALSMANY) that has one, in the list and in HEALSDROPPED. A listing (<restore> 1) names
# one entry, the first of: one of the list of that tier, one of HEALSDROPPED of it (a finding that is listed live and in
# the record with only its line numbers apart is two findings; the entry it names starts its days to expire over, and no
# other entry changes). A sighting that is no listing (<restore> 0, the logs showed the finding) starts the days over of
# every entry of the list that it names in that tier, and so does not touch an entry of the same finding at another line
# while one at its own line is named. On the self-heals list, an entry of HEALSDROPPED that a listing names takes its line
# back to the list and leaves the record; it keeps when it expired and the fields the sighting sets (expired, HEALSBACK),
# so healsdrop() can put it back as it was. A sighting
# that is no listing leaves an expired entry in the record, with its seen set to the sighting (the record shows the
# finding came back), whether or not a live entry of the list is named too: its finding is filed another way. Prints the
# id of the entry. Returns 3 when no entry is named, and fails when a file cannot be written.
healsagain() { # <list> <id | ""> <the sighting: JSON> <time> <restore: 1 | 0> [<batch ids: JSON>]
  local s rid b=${6:-}
  [ -n "$b" ] || b=$(healsids "$(jq -r 'if (.card | type) == "string" then .card else "" end' <<<"$3")" "$(jq -r 'if (.issue | type) == "number" then .issue else 0 end' <<<"$3")") || return 1
  s=$(jq -cn --arg id "$2" --argjson l "$3" --argjson b "$b" '[{id: $id, l: $l, b: $b}]') && rid=$(healsmany "$1" "$4" "$5" "$s") || return 1
  [ -n "$rid" ] || return 3
  printf '%s\n' "$rid"
}
# A finding the judge ruled harm (one whose Proof says it was seen in real logs is harm: SEENRX) or accepted, that an
# entry of the self-heals list names too, was seen again on <card> of <issue>: that entry starts its days to expire over
# (healsagain(), healsexpire(), lib/heals.sh), as when healsadd() finds it again. An entry that expired stays expired, and its record notes the sighting:
# such a finding is filed as a follow-up or fixed in the card, so it is not listed a second time. judged() (lib/review.sh)
# and healsapply() (lib/heals.sh) call it, as such a finding goes to no list. Fails when the list cannot be written.
healsseen() { # <card> <issue> <finding>...
  local ls t b
  [[ $2 =~ ^[0-9]+$ && $1 == *[![:space:]]* ]] || return 2
  [ -s "$SELFHEALS" ] || [ -s "$HEALSDROPPED" ] || return 0
  [ $# -gt 2 ] || return 0
  t=$(clock) || return 1
  b=$(healsids "$1" "$2") || return 1
  ls=$(jq -cn --arg c "$1" --argjson n "$2" --arg repo "$REPO" --argjson b "$b" '[$ARGS.positional[] | {id: "", l: {card: $c, issue: $n, repo: $repo, finding: ., effect: null, from: null}, b: $b}]' --args "${@:3}") || return 1
  ( flock 9 || exit 1
    healsmany "$SELFHEALS" "$t" 0 "$ls" >/dev/null ) 9>>"$SELFHEALS.lock"
}
