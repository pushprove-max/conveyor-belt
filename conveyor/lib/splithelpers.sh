# SPDX-License-Identifier: Apache-2.0
# Shared split helpers for issue reads, costs, withdrawals and recovery of interrupted filings.
# The slice cards of a split, in jq: splitgrown($ids; $grown; f) is the entry ids $ids (a split line's cards) with the
# cards each one's grown change was cut into (a grown line's cards), and theirs in turn, in order. $grown
# is the grown lines as [{card, cards}]; f gives an entry id's card ids (itself among them). Bug: the umbrella of a
# split closed, and the Board's wait list ended, while a part's own slices were still held or queued.
# shellcheck disable=SC2034 # used in lib/slices.sh (umbrellas()) and lib/snapshot.sh
SPLITGROWN='def splitgrown($ids; $grown; f): ([$ids[] | f] | unique) as $k
  | (reduce ($grown[] | select(.card | IN($k[])) | .cards[]) as $x ($ids; if any(.[]; . == $x) then . else . + [$x] end)) as $n
  | if ($n | length) == ($ids | length) then $ids else splitgrown($n; $grown; f) end;'
# The card ids of a split's entry ids, in jq: sliceids($t; $pk) gives one entry id with its current and prior cards
# in $t (TACARDS) and its picked cards in $pk (pickedbyentry, PICKEDBYENTRY).
# shellcheck disable=SC2034 # used in lib/slices.sh (umbrellas()) and lib/fulltest.sh (RELFIXJQ)
SPLITIDS='def sliceids($t; $pk): . as $d | [$d, ($t[]? | select(.id == $d) | .card, (.was // [])[] | strings), ($pk[$d] // [])[]] | unique;'
# A jq def, given the SHUT (lib/issues.sh) and OWNSHUT (lib/paths.sh) reasons: a card record line that is the closed line of a plain
# `shut <card>` (no --done), of a blocked card (SHUT) or of an open one (OWNSHUT); not the engine's shut (ENGSHUT). A
# split's slice whose listed card ended so no longer holds its umbrella open (#2040).
# shellcheck disable=SC2034 # used in lib/slices.sh (umbrellas()) and lib/snapshot.sh (sliceCards)
PLAINSHUT='def plainshut($shut; $own): .step == "closed" and ((.reason // "") | IN($shut, $own));'
# Map each picked entry id to the list of card ids picked for it (from a list of card records): umbrellas() (lib/slices.sh)
# and splitparts() (lib/fulltest.sh) both resolve slice entries that land-branch picked under a new card id.
# shellcheck disable=SC2034 # used in lib/slices.sh (umbrellas()) and lib/fulltest.sh (RELFIXJQ)
PICKEDBYENTRY='def pickedbyentry: [.[] | select(.step == "picked" and (.entry | type) == "string" and (.card | type) == "string") | {e: .entry, c: .card}]
  | group_by(.e) | map({key: .[0].e, value: map(.c)}) | from_entries;'
# The lines of an issue (its input, as ownbodied() below gave it) that are its own text, each with its \r and trailing
# blanks cut: those of its ownbody not quoted (>). ownbody has no indented code: the fence reader leaves it out, as it
# knows list items and headings (a note indented after a blank line in a list item is the item's text; one indented
# right after a heading is code). splitmade() and growopen() find a slice's notes there, on any line: an owner may write
# above them, and an issue that quotes a slice is not that slice. Bug: an open issue that quoted a grown slice in a code
# block was taken for it, and closed; one that pasted a slice's note as indented code was held as that slice; a slice
# whose owner indented its note under a line of text, or in a list item, lost its split hold. Here, not in lib/slices.sh: testpick() (lib/testaction.sh,
# which sources this file) and the pick (snapshot/upnext/) read the notes too. An issue
# whose body has a slice note ("Follow-up of #") and no ownbody did not go through ownbodied(): an error, never a guess.
BODYLINES='def bodylines: if has("ownbody") then .ownbody elif (.body // "" | test("Follow-up of #"))
    then error("bodylines: issue #\(.number) has a slice note and was not read by ownbodied() (lib/splithelpers.sh)") else "" end
  | split("\n") | map(rtrimstr("\r") | sub("\\s+$"; "") | select(test("^\\s*>") | not));'
# ownbodied <issues json>: the issues, each whose body has a slice note ("Follow-up of #", the line each reader of
# BODYLINES finds) or the line HELDLINE writes (filedheld, OPENEDBY, lib/paths.sh: bug, that line in a fence opened
# and never closed held the issue) with ownbody, its text without its fenced code blocks and indented code as the one fence reader (unfenced(),
# lib/issueform.sh) reads them. Bug: a reader of its own took a fence it did not know (a ~~~ line in a ``` block, or a
# fence after a list marker) as text, and a slice note the owner quoted in that block as the issue's own. A body the
# reader refuses (HTML, a lone CR) is read by its loose read (code 2, pylib/fences.py), which reads an HTML block as
# GitHub shows it and still knows headings and list items; the refusal, which names the line, goes to stderr.
declare -F unfenced >/dev/null || . "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1 # unfenced(), the one fence reader
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
ownbodied() { # <issues json>
  local ts m
  ts=$(jq -c '.[] | .body | if type == "string" and test("Follow-up of #|Filed held: it names ") then . else null end' <<<"$1") || return 1
  [[ $ts == *'"'* ]] || { printf '%s\n' "$1"; return 0; } # no issue with a slice note: the list as it is
  m=$(ownunfenced <<<"$ts") || return 1
  jq -c --slurpfile m <(printf '%s\n' "$m") '[., $m] | transpose | map(.[0] + if .[1] == null then {} else {ownbody: .[1]} end)' <<<"$1"
}
# Each text of stdin, a JSON string a line (null stays null), as unfenced() keeps it (as its loose read keeps it when
# it refuses it, its refusal to stderr), a JSON string a line. Bug: a refused text was read by a reader of its own,
# which knew no headings and no list items, so a note pasted as code under a heading held the issue as a slice.
ownunfenced() {
  local t u
  while IFS= read -r t; do
    if [ "$t" != null ]; then
      t=$(jq -r . <<<"$t") || return 1
      if u=$(unfenced 0 "" "$t" 0 1); then t=$u
      elif [ $? = 2 ]; then printf 'conveyor: an issue with a slice note or a held line is read loose: %s\n' "$u" >&2
        t=$(unfenced 0 "" "$t" 0 2) || return 1
      else return 1; fi
      t=$(printf '%s' "$t" | jq -Rs .) || return 1
    fi
    printf '%s\n' "$t"
  done
}
# The one slice-note parser of GROWSLICE (sliceby()), SPLITUNREC (splitnote), growshut(), splitlost(), and splitmade()
# and growopen() (lib/slices.sh): {p: parent issue, i, k: slice position, c: filing card, rest: text after "<card> "};
# c and rest are null when the line ends before "<card> ", and i and k are null too when it has only
# "Follow-up of #<p>: slice ".
SLICENOTE='def slicenote: capture("^\\s*Follow-up of #(?<p>[0-9]+): slice (?:(?<i>[0-9]+) of (?<k>[0-9]+)(?:\\. Conveyor card (?<c>[^ ]+) (?<rest>.*))?)?");'
# Two jq defs on an issue body's own lines (bodylines, BODYLINES), including legacy slices of <issue> $n:
# sliceby($n), the card its "slice <i> of <k>" note names (null when none), and slicefiles, the "- " lines under its
# file heading (blank lines skipped; null with no heading). growopen() and growto() read a slice so.
# shellcheck disable=SC2034 # used in lib/slices.sh (growopen()) and lib/testaction.sh (testpick())
GROWSLICE=$SLICENOTE'def sliceby($n): first(.[] | slicenote? | select(.c != null and ($n == "[0-9]+" or .p == ($n | tostring))) | .c) // null;
  def slicefiles: index("## The files of that change this slice builds again") as $i | if $i == null then null else .[$i + 1:] | map(select(. != ""))
    | (first(range(length) as $j | select(.[$j] | startswith("- ") | not) | $j) // length) as $e | .[:$e] | map(.[2:] | sub("^\\s+"; "") | ltrimstr("`") | rtrimstr("`")) end;'
# A jq def on the slices of a start line of a filing (its slices): growplan, the plan
# when it is a list of objects whose files are lists of strings, else null. growgone(), growleft() and growopen() read
# a plan so.
# shellcheck disable=SC2034 # used in lib/slices.sh (growopen())
GROWPLAN='def growplan: if type == "array" and all(.[]; type == "object" and (.files | type) == "array" and all(.files[]; type == "string")) then . else null end;'
# The issues of the repository in <state> (open or all) with the fields <fields>, as one JSON list; more gh issue list
# arguments (a --label) narrow it. gh issue list stops at its --limit: a full page means there may be more, so it asks
# again for ten times as many until the answer is short. Bug: a slice older than the newest 1000 issues was not seen.
# Fails when they cannot be read. openissues() (lib/issues.sh) reads the open issues through it.
ghissues() { # <state> <fields> [gh issue list arguments]
  local l n lim=1000 s=$1 f=$2; shift 2
  while :; do
    l=$(gh_run issue list --state "$s" --limit "$lim" --json "$f" "$@") && n=$(jq -e 'arrays | length' <<<"$l" 2>/dev/null) && [[ $n =~ ^[0-9]+$ ]] || return 1
    [ "$n" -ge "$lim" ] || break; lim=$((lim * 10))
  done
  printf '%s\n' "$l"
}
# A jq def on a list of card lines (the live and the retried records): unrecorded, {<card>: true} for each card whose
# plan of a split (on the start line of its filing, splitcheck(), lib/slices.sh) no split line records, neither its own
# nor that of a card that finished it (split.resumed), as splitplan() reads them. The slices such a card filed or made
# wait until the parent's next card records the plan or ends it: splitwait (snapshot/upnext/) for issues, testpick()
# (lib/testaction.sh) for cards with no GitHub issue. Bug: a card given back after it made its slices (depsback(),
# lib/pick.sh) left its slice cards free to build while the parent waited on an open dependency. splitnote, on a line of
# a body: {p: the parent, c: the card its split note names, null for a grown slice's note}, nothing for another line.
# shellcheck disable=SC2034 # used in lib/testaction.sh (testpick())
SPLITUNREC=$SLICENOTE'def unrecorded: ([.[] | select(.step == "split") | .card, (.split.resumed? // empty) | strings] | map({key: ., value: true}) | from_entries) as $recorded
  | reduce (.[] | select(.step == "start" and .plan != null and (.card | type == "string")) | .card | select($recorded[.] | not)) as $c ({}; .[$c] = true);
  def splitnote: slicenote | {p, c: (if (.rest // "" | startswith("split #")) then .c else null end)};'
# A jq def, given BODYLINES, OPENEDBY (lib/paths.sh) and GROWSLICE: growto($al; $iss; $ow) is, for each handed item
# with no to (a start line an engine wrote before growresume() recorded to), the open slices of $iss (the open issues,
# with body and authorAssociation) that were filed in its place, each {p: the issue, w: the item's n, n: the slice,
# f: the item's files}, as testpick() reads a to. Such a slice is one you opened ($ow, the pack's owners list) whose note names
# (sliceby) a card whose start line of <issue> p names the item's n as replaced with one of its files, and whose file
# heading lists one of them, or lists none (its files unknown). Bug: a filing recovered before to was recorded named no
# slice, and growgone() takes its files as handed, so no later card records one: a Foreman order with `Depends on:`
# the replaced slice started once p landed, while the slice filed in its place was open.
# shellcheck disable=SC2034 # used in lib/testaction.sh (testpick())
GROWTO='def growto($al; $iss; $ow): [$al[] | objects | select(.step == "start") | .issue as $p | .handed // empty | arrays | .[] | objects
    | select(has("to") | not) | (.files // [] | arrays | map(strings)) as $hf | (.n | numbers) as $k
    | [$al[] | objects | select(.step == "start" and .issue == $p and any(.replaces // empty | arrays | .[] | objects;
        .n == $k and any(.files // [] | arrays | .[]; IN($hf[])))) | .card | strings] as $by
    | $iss[] | objects | select(openedby($ow).role == "you") | bodylines as $b | select($b | sliceby($p) | IN($by[]))
    | select($b | slicefiles // [] | . == [] or any(.[]; IN($hf[]))) | {p: $p, w: $k, n: (.number | numbers), f: $hf}];'
# The slices that cards of <issue> other than <card> closed to file their grown change's slices in their place, and
# stopped before they filed them: the start line of such a filing names them (replaces: [{n, files, open}]), and
# its card has no grown line, nor has the issue a grown line with filed slices after it: a JSON list of {n,
# files: those of each start line that names it from the last one that saw it open (open true; each line when none
# did, as a line written before that mark), cards: [{card, files, plan}], each card whose start line names it
# with the files that line names and the files of each slice it planned there (slices, else null)}, each with the
# files no later card handed what held it back for (growresume()), and none with no file left, and to: the slices
# such a card handed it to (handed), so they are not held again after a release (growresume()). Bugs: the next card filed the slices with nothing of what held the closed ones back (an owner's hold, a
# `Depends on:`); a card that handed one file of a slice took it as handed whole, and the slice filed later for another
# file missed its hold and waits; each card was paired with the files of the first start line, so a replacement filed
# for files the owner edited into the slice after that line missed its hold; the files of each line were joined, so a
# file the owner moved out of the slice before the card that closed it started still took its hold. Fails when the
# records cannot be read.
growgone() { # <issue> <card>
  local r
  r=$(stdb ask issue cards "$1" -- issue retried "$1" 2>/dev/null) && jq -sc --argjson n "$1" --arg me "$2" "$GROWPLAN"'[.[] | objects | select(.issue == $n)] | sort_by(.time) as $l
    | ([$l | to_entries[] | select(.value.step == "grown" and (.value.grown.filed | type) == "array") | .key] | last // -1) as $g
    | [$l[$g + 1:][] | select(.step == "grown") | .card] as $done | [$l[] | .handed // empty | .[]] as $h
    | [$l[$g + 1:][] | select(.step == "start" and (.replaces | type) == "array" and .card != $me and (.card | IN($done[]) | not)) | .card as $c
      | (.slices | growplan) as $p | .replaces[]
      | .n as $k | .files -= [$h[] | select(.n == $k) | .files[]] | {n, files, open, card: $c, plan: $p, to: [$h[] | select(.n == $k) | .to // [] | .[]]}] | group_by(.n)
    | map(([to_entries[] | select(.value.open == true) | .key] | last // 0) as $i
      | {n: .[0].n, files: ([.[$i:][].files[]] | unique), cards: map(select(.files != []) | {card, files, plan}), to: (map(.to[]) | unique)}) | map(select(.files != []))' <<<"$r"
}
# The closed slices of <issue> that a card of <gone> (growgone()) filed for the plan on its start line, when an open
# slice that you opened (own, <open>: growopen()) names that card (by): each closed issue whose note names that card
# (sliceby, GROWSLICE) and that you opened (relissue(), lib/relfix.sh; OPENEDBY), in shut: {<card>: [their numbers]};
# and in unsure, the same for each closed issue of <issue> with a slice line ("Follow-up of #<issue>: slice ") that you
# opened, whose note names no card, numbered after each slice that card replaces (a card closes those before it
# files): the owner may have cut the card's name from it, and may also have reworded its note and renamed its file
# heading (bug: such a slice was not counted). {"shut": {}, "unsure": {}} when none. growresume() counts shut in the
# places of that card's filing; an open slice numbered after an unsure one cannot know its place. Bug: a closed slice
# whose card name the owner cut was not counted, and the open slice after it took its place and files.
# Fails when the issues, or who opened one, cannot be read.
growshut() { # <issue> <open json> <gone json>
  local c l n b k r e o='{"shut":{},"unsure":{}}'
  c=$(jq -c --argjson o "$2" '[.[].cards[] | select(.plan != null) | .card] | unique | map(select(IN($o[] | select(.own) | .by)))' <<<"$3") || return 1
  [ "$c" != '[]' ] || { echo "$o"; return 0; }
  l=$(ghissues all number,body,state) && l=$(ownbodied "$l") || return 1
  l=$(jq -r --argjson n "$1" --argjson c "$c" --argjson g "$3" "$BODYLINES$GROWSLICE"'.[] | select(.state == "CLOSED") | bodylines as $l | ($l | sliceby($n)) as $b
    | if $b != null then select($b | IN($c[])) | "\(.number)\t\($b)\tshut"
      elif any($l[] | slicenote?; .p == ($n | tostring)) then
        .number as $k | $c[] | . as $x | select($k > ([$g[] | select(any(.cards[]; .card == $x)) | .n] | max // 0)) | "\($k)\t\($x)\tunsure"
      else empty end' <<<"$l") || return 1
  while IFS=$'\t' read -r n b k; do
    [ -n "$n" ] || continue
    r=$(relissue "$n"); e=$?
    [ "$e" != 2 ] || continue; [ "$e" = 0 ] || return 1
    r=$(jq -r --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'openedby($ow).role' <<<"$r") || return 1
    [ "$r" = you ] || continue
    o=$(jq -c --arg k "$k" --arg c "$b" --argjson n "$n" '.[$k][$c] += [$n]' <<<"$o") || return 1
  done <<<"$l"
  printf '%s\n' "$o"
}
# As card <card> of <issue> starts, under each rule (splitcheck()): slices an earlier card closed for its grown change
# before it stopped (growgone()) hand what held them back to the open grown slices that card filed for their files
# (growafter()). Prints the start line that records it ({of: file, handed: [{n, files: those an open slice takes, to:
# those open slices}]}, nothing when none): so a later card does not hold them again after a release, and hands the
# other files on; fails with why. to: a card with no GitHub issue that depends on n waits on them (testpick(), which
# reads the filed slices of a grown line the same way). Bugs: a stop after the filing and before growafter() left a
# slice queued with no hold or waits; with no grown line, such a card started while a slice in n's place was open.
growresume() { # <card> <issue>
  local g l o x
  g=$(growgone "$2" "$1") || { echo "the card records of #$2 could not be read, so the slices that earlier cards closed for it are not known"; return 1; }
  [ "$g" != '[]' ] || return 0
  # An open slice takes the hold of one it shares a file with only when the owner's account opened it (own) and its
  # note names (by, growopen()) a card that named that one as replaced with that file (cards, growgone()). Bugs: that
  # slice itself, an older one reopened or a sibling the owner edited to take the file took the hold as its
  # replacement, and the slice filed later in its place had none; so did an issue someone else opened with a slice's note.
  # Its files are those its card planned (plan, growgone()) for its place in that card's filing, as growafter() hands
  # them: splitfile() files the slices one by one in plan order and stops at the first it cannot file, so the slices,
  # open or closed, of the owner's account whose note names that card, by issue number, are its places 1, 2 and on.
  # The slices of that filing the owner closed since (growshut()) keep their places: bug: with an earlier one closed,
  # the open slice after it took that one's place, and its files, and the real replacement had no hold.
  # When there are more of them than the plan has slices (the owner copied a slice into another issue), a closed slice
  # whose note names no card and that comes before an open slice can be one of them (unsure, growshut(); bug: one
  # after it, which cannot move its place, held it too), or the card
  # recorded no plan (an engine before the plan was recorded), which one it filed in place of the closed slice cannot be
  # known (guess): each such open slice is held for you (`control hold`), whatever files it lists now, none takes
  # the closed slice's waits (growafter()), and the start line names them all in to. Bug: their file lists, which the
  # owner can edit, chose: a sibling edited to take the file took the hold beside the real replacement, or in place of
  # it when the owner renamed that one's file heading (files []). A slice that an earlier card handed the closed one to
  # (to, growgone()) is not held again: the owner saw that hold. Bug: a release did not last, as each retry held it
  # again for files of the closed slice still to be handed that it did not list. A file of the closed slice counts as handed only when
  # a slice now held lists it: a slice filed later for that file closes that held one and takes its hold.
  # Bug: each file the card named was handed, so the slice filed later for a file the stopped card never filed had no hold.
  # When no held slice lists one (the owner renamed its file heading), nothing is handed and no start line is printed.
  # Bug: an empty handed list was printed, the record of it was refused, and each next card of the issue was blocked.
  l=$(growopen "$2") && x=$(growshut "$2" "$l" "$g") && l=$(jq -c --argjson g "$g" --argjson c "$x" '[$g[].n] as $k | (map(select(.own and .by != null)) | group_by(.by) | map({key: .[0].by, value: (map(.n) + ($c.shut[.[0].by] // []) | unique)}) | from_entries) as $r
      | map(. as $o | (first($g[].cards[] | select(.card == $o.by) | .plan // empty) // null) as $p | ($r[$o.by // ""] // []) as $s
      | if .own and $p != null and ($s | length) <= ($p | length) and all($c.unsure[$o.by // ""][]?; . > $o.n) then .files = $p[$s | index($o.n)].files
        elif .own and any($g[]; any(.cards[]; .card == $o.by) and (.to as $t | $o.n | IN($t[]) | not)) then .guess = true else . end)
      | map(. as $o | select(.own and (.n | IN($k[]) | not) and (.guess or any($g[]; any(.cards[]; .card == $o.by and any(.files[]; IN($o.files[])))))))' <<<"$l") \
    || { echo "the follow-ups of #$2 could not be read, so the slices filed in place of $(jq -r 'map("#\(.n)") | join(", ")' <<<"$g") are not known"; return 1; }
  [ "$l" != '[]' ] || return 0
  o=$(jq -r 'map(select(.guess) | .n) | join(" ")' <<<"$l") || { echo "the slices filed in place of $(jq -r 'map("#\(.n)") | join(", ")' <<<"$g") could not be read"; return 1; }
  if [ -n "$o" ]; then
    # shellcheck disable=SC2086 # one issue number a word
    x=$(locked control hold $o 2>&1 >/dev/null) || { x=${x//$'\n'/; }; echo "the slices #${o// /, #}, one of which was filed in place of $(jq -r 'map("#\(.n)") | join(", ")' <<<"$g"), could not be held: ${x:0:300}"; return 1; }
    echo "conveyor: card $1: held #${o// /, #}: the records cannot show which of them a stopped card of #$2 filed in place of $(jq -r 'map("#\(.n)") | join(", ")' <<<"$g"); release the ones that may start" >&2
  fi
  while IFS= read -r o; do
    x=$(growafter "$2" "$(jq -c --argjson o "$o" 'map(select(any(.cards[]; .card == $o.by and any(.files[]; IN($o.files[])))))' <<<"$g")" "$(jq -c '[{files}]' <<<"$o")" "$(jq -c '[.n]' <<<"$o")") || { echo "${x:-the slices could not be read}"; return 1; }
  done < <(jq -c '.[] | select(.guess | not)' <<<"$l")
  jq -c --argjson l "$l" '{of: "file", handed: map(.cards as $c | [$l[] | select(.by as $b | any($c[]; .card == $b))] as $m | {n, files: [.files[] | . as $f | select(any($m[]; .by as $b | any(.files[]; . == $f) and any($c[]; .card == $b and any(.files[]; . == $f))))]}
    | .files as $h | . + {to: [$m[] | .by as $b | select(.guess or any(.files[]; . as $f | IN($h[]) and any($c[]; .card == $b and any(.files[]; . == $f)))) | .n]} | select(.files != []))} | select(.handed != [])' <<<"$g"
}
# The open slices (growopen()) that a card of <issue> other than <card> filed for its grown change, when that card
# stopped before its grown line named them as filed (it has a start line of the filing, replaces, and no grown line
# with filed slices): it dropped their files from its change only after that, so its kept patch can still hold them.
# A slice whose note names no card now (by null: the owner edited it) and that no grown line names as filed counts as
# one of them when such a card's start line records no plan of its slices (slices: null, a line written before the
# plan was recorded, or of a split part), or when it is slice i of k (at, growopen()) and such a card planned k slices
# on that start line (slices); its file list is not matched to the plan then, as the owner may have edited it. When its
# place cannot be read (at null: the owner reworded its first line), it counts when you opened it (own, growopen()) and
# it lists the files of a slice that such a card planned, in any order. Each counts only when you opened it (own,
# growopen()): an issue someone else opened with the note of such a card's slice blocked the card. Prints those
# that take a file of the change in <worktree>, and those whose files growopen() cannot read (files [], as a slice
# filed before its start line recorded a plan, its file heading renamed and no grown line), as a JSON list of {n,
# files}, [] when none (the change is read only when such a card is on record); fails when the records, the open
# follow-ups or the change cannot be read. Bugs: a slice with no files known let the retry build beside it; a card
# built the kept patch whole beside the open slices that build the same files, under Off, or under On when the judge
# kept the change; an edited note hid such a slice; an unrelated open issue that copied a slice's first line and file
# heading, its note naming no card, blocked it, as did one another author opened with a planned slice's file list; a
# start line with no plan, or a slice whose file list the owner changed, let the retry build beside a real slice; so
# did a slice whose first line the owner reworded, its place lost.
growleft() { # <issue> <card> <worktree>
  local r l f
  r=$(stdb ask issue cards "$1" -- issue retried "$1" 2>/dev/null) && r=$(jq -sc --argjson n "$1" --arg me "$2" "$GROWPLAN"'[.[] | objects | select(.issue == $n)] as $l
    | [$l[] | select(.step == "grown" and (.grown.filed | type) == "array")] as $g | ($g | map(.card)) as $done
    | [$l[] | select(.step == "start" and (.replaces | type) == "array" and .card != $me and (.card | IN($done[]) | not))] as $s
    | {cards: ($s | map(.card) | unique), filed: [$g[].grown.filed[]],
       plans: [$s[] | .slices | growplan]}' <<<"$r" 2>/dev/null) && [ -n "$r" ] || return 1
  [ "$(jq -c .cards <<<"$r")" != '[]' ] || { echo '[]'; return 0; }
  l=$(growopen "$1") && f=$(growfiles "$3") && jq -c --argjson r "$r" --argjson f "$f" \
    'map(. as $o | select(.own and ((.by | IN($r.cards[])) or (.by == null and (.n | IN($r.filed[]) | not)
      and any($r.plans[]; . == null or (if $o.at != null then length == $o.at[1] and $o.at[0] <= length
        else $o.files != [] and any(.[]; (.files | unique) == ($o.files | unique)) end))))
      and (.files == [] or any(.files[]; IN($f[])))) | {n, files: [.files[] | select(IN($f[]))]})' <<<"$l" 2>/dev/null
}
# Block the review when growleft() finds open slices of a stopped filing that take files of the change (no card closes them), or cannot read them; fails then.
growbeside() { # <card> <issue> <worktree>
  local x
  x=$(growleft "$2" "$1" "$3") && [ -n "$x" ] \
    || { block "$1" "$2" "$3" "grown: the records, the open follow-ups of #$2 or the files of the change could not be read, so the slices that an earlier card filed for its grown change are not known"; return 1; }
  [ "$x" = '[]' ] || { block "$1" "$2" "$3" "grown: an earlier card stopped as it filed slices of #$2 for its grown change, and this change builds their files too: $(jq -r 'map("#\(.n) (\(if .files == [] then "its files cannot be read" else .files | join(", ") end))") | join(", ")' <<<"$x"); no card closes them, so close them and retry the card"; return 1; }
}
# A filed slice shares its parent's budget for either kind of split (slicepart()).
USDSPLIT='select(.repo == $repo and .result == "split" and (.step == "split" or .step == "grown"))'
# The root issue of <issue>, following any split or grown filed chain in this repository (with cycle protection).
splitroot() { # <issue>
  { endedrecs && stdb ask lines cards -- lines retried; } | jq -rn --arg repo "$REPO" --argjson n "$1" '
    (reduce (inputs | '"$USDSPLIT"' | .issue as $p | .[.step].filed[]? | numbers | {k: tostring, p: $p}) as $e ({}; .[$e.k] = $e.p)) as $edges
    | def walk($cur; $seen): ($edges[$cur | tostring] // 0) as $p
      | if $p > 0 and (($seen | index($p)) | not) then walk($p; $seen + [$p]) else $cur end;
    walk($n; [$n])'
}
# The direct parent issue of a local card (issue 0): a split part's (growpart()), or a review follow-up's (tcparent(),
# else its picked line's parent when TACARDS no longer keeps the entry), without walking splitroot(). Prints 0 for a
# standalone card with no parent issue.
usdparent() { # <card>
  local c=$1 n=''
  n=$(growpart "$c") || return 1
  if [ -z "$n" ]; then
    declare -F tcparent >/dev/null || . "${BASH_SOURCE[0]%/*}/testaction.sh" || return 1
    n=$(tcparent "$c")
    if [[ ! ${n:-0} =~ ^[1-9][0-9]*$ ]]; then
      n=$(stdb ask card "$c" -- retriedcard "$c" | jq -rs --arg c "$c" 'first(.[] | objects | select(.card == $c and .step == "picked") | .parent | numbers | select(. > 0)) // 0') || return 1
    fi
  fi
  if [[ ${n:-0} =~ ^[1-9][0-9]*$ ]]; then echo "$n"; else echo 0; fi
}
# The root issue of a local card (issue 0): usdparent() walked through any split (splitroot()).
# Prints 0 for a standalone card with no parent issue.
usdroot() { # <card>
  local n
  n=$(usdparent "$1") || return 1
  if [[ ${n:-0} =~ ^[1-9][0-9]*$ ]]; then splitroot "$n" || return 1; else echo 0; fi
}
# The {parent, rootIssue} fields for the picked line of a local review follow-up entry in TACARDS (or {} otherwise).
fupickfields() { # <cards rec json> <index>
  local rp root
  rp=$(jq -r --argjson i "$2" '.[$i] | select((.label // "" | strings | startswith("Review follow-up of ")) and (.parent | type) == "number" and .parent > 0 and .parent == (.parent | floor)) | .parent' <<<"$1") || return 1
  [ -n "$rp" ] || { echo '{}'; return 0; }
  root=$(splitroot "$rp") || return 1
  jq -cn --argjson p "$rp" --argjson r "$root" '{parent: $p, rootIssue: $r}'
}
# The issue, its split parts (to a fixed point), and its descendant local review follow-up cards (from TACARDS and
# picked lines of issue 0 so entries trimmed from TACARDS still count), including previous attempts (.was[]).
usdparts() { # <issue>
  local cards='[]' issues="[$1]" more='' new='' live=''
  while :; do
    # The split line still names a part whose queue entry is gone (partrestore()).
    more=$(stdb ask usdsplits "$REPO" "$issues" | jq -cn --argjson cur "$issues" --argjson cards "$cards" '
      [inputs] | {cards: ($cards + [.[] | .cards[] | strings] | unique), issues: ($cur + [.[] | .filed[] | numbers] | unique)}') || return 1
    cards=$(jq -c .cards <<<"$more") || return 1
    new=$(jq -c .issues <<<"$more") || return 1
    [ "$new" != "$issues" ] || break
    issues=$new
  done
  if [ -e "${TACARDS:-}" ]; then
    cards=$(jq -ce --argjson iss "$issues" --argjson cards "$cards" '.cards | arrays | $cards + [.[]
      | select((.parent | numbers | IN($iss[])) and ((.label // "") == "Split part of #\(.parent)" or ((.label // "") | strings | startswith("Review follow-up of "))))
      | .id, .card, (.was // [])[] | strings] | unique' "$TACARDS") || return 1
  fi
  # Both reads under the lock that moveout() and archwrite() move lines under. Bug: a retry between them moved an
  # archived pick to the retried file, and neither read held it.
  {
    flock -s 5 && live=$(stdb ask issue0picked "$REPO" "$issues") || return 1
    # The pick index keeps no parent of an archived pick, so the ended list is read here, once. awk leaves jq few lines.
    cards=$(endedrecs | LC_ALL=C awk '/"issue"[ \t]*:[ \t]*0[ \t]*[,}]/ && /"step"[ \t]*:[ \t]*"picked"/' \
      | jq -cn --argjson iss "$issues" --argjson cards "$cards" --argjson live "$live" --arg repo "$REPO" '
      $cards + $live + [inputs | objects | select(.issue == 0 and .step == "picked" and .repo == $repo
        and (if (.rootIssue | type) == "number" then .rootIssue else .parent end | numbers | IN($iss[]))) | .card | strings] | unique') || return 1
  } 5>>"$STATE.checked.lock" || return 1
  jq -cn --argjson c "$cards" --argjson i "$issues" '{cards: $c, issues: $i}'
}
# For `retry <issue> --usd <dollars>` once <issue> (or its split slices) has landed: finds unlanded, un-shut local
# review follow-up cards of root <issue> (from TACARDS and live picked lines). Gives back any blocked at the dollar
# limit (USDSTOPAT), or sets USDONLY=1 when only active/queued/other-blocked follow-ups exist. Exit 0 handled, 1 none,
# 2 read or give-back failed, 3 partial give-back.
usdfulocal() { # <root issue>
  local n=$1 parts iss tac='[]' live rows ublocks=() oblocks=() active=0 rc=0 gave='' e c x
  parts=$(usdparts "$n") && iss=$(jq -c .issues <<<"$parts") || { echo "conveyor: the follow-ups of #$n could not be read; nothing changed" >&2; return 2; }
  if [ -e "${TACARDS:-/nonexistent}" ]; then
    tac=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || { echo "conveyor: the record of the cards with no GitHub issue ($TACARDS) could not be read; nothing changed" >&2; return 2; }
  fi
  live=$({ endedrecs && echo && stdb ask lines cards; } | jq -Rc 'fromjson? | objects') || { echo "conveyor: the card records of #$n could not be read; nothing changed" >&2; return 2; }
  rows=$(jq -rn --argjson iss "$iss" --slurpfile tac <(printf '%s' "$tac") --slurpfile live <(printf '%s\n' "$live") \
    --arg repo "$REPO" --arg stop "$USDSTOPAT" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" "$CARDEND"'
    ($tac[0] | map(select((.label // "" | strings | startswith("Review follow-up of ")) and (.parent | numbers | IN($iss[]))))) as $ft
    | ($ft | map(.id, .card, (.was // [])[] | strings) | unique) as $fc
    | ($live | map(select(.repo == $repo and .issue == 0 and .step == "picked" and ((.card | IN($fc[])) or ((.noIssue // "" | strings | startswith("Review follow-up of ")) and (((.rootIssue // .parent) | numbers) | IN($iss[]))))) | .card | strings) | unique) as $pc
    | [
        ($ft[] | ([.id, .card, (.was // [])[]] | map(strings) | unique) as $m
          | select(any($live[]; (.card | IN($m[])) and '"$TADONE"') | not)
          | select(all($live[]; (.card | IN($m[])) | not))
          | "active"),
        ($live | map(select(.card | IN($pc[]))) | group_by(.card)[]
          | select(any(.[]; '"$TADONE"') | not)
          | cardend as $end
          | if $end == null then "active"
            elif $end.step == "closed" then empty
            elif ($end.waitsOn | type) == "string" then empty
            elif ($end.reason // "" | tostring | startswith($own) or startswith($eng)) then empty
            elif $end.step == "blocked" and ($end.reason | strings | (index(": ") // -2) as $i | .[$i + 2:] | startswith($stop)) then "usdblock\t\(.[0].card)"
            elif $end.step == "blocked" then "blocked\t\(.[0].card)"
            else empty end)
      ] | unique | .[]') || { echo "conveyor: the follow-ups of #$n could not be read; nothing changed" >&2; return 2; }
  [ -n "$rows" ] || return 1
  while IFS=$'\t' read -r k c; do
    case $k in
      usdblock) ublocks+=("$c") ;;
      blocked) oblocks+=("$c") ;;
      active) active=1 ;;
    esac
  done <<<"$rows"
  if [ ${#ublocks[@]} -gt 0 ]; then
    e=$(mktemp) || { echo "conveyor: no temporary file for the follow-ups of #$n; nothing changed" >&2; return 2; }
    for c in "${ublocks[@]}"; do
      x=''
      if { [ -n "${NODECISION:-}" ] || ownerdecided "$c" 2>"$e"; } && x=$(HELDSTAYS='' retry "$c" 2>"$e"); then
        gave=1
        echo "conveyor: review follow-up card $c of issue #$n is given back"; [ -z "$x" ] || printf '%s\n' "$x"; cat "$e" >&2
      else
        x=$(cat "$e"; printf '%s' "$x")
        echo "conveyor: review follow-up card $c of issue #$n could not be given back: ${x//$'\n'/ }" >&2; rc=2
      fi
    done
    rm -f "$e"
    [ "$rc" = 0 ] || [ -z "$gave" ] || return 3
    return "$rc"
  fi
  # shellcheck disable=SC2034 # read by retryagain() in commands/retry.sh
  USDONLY=1
  if [ ${#oblocks[@]} -gt 0 ]; then
    # shellcheck disable=SC2034
    USDONLYMSG="A review follow-up of issue #$n is blocked (retry it by card id: ${oblocks[*]})"
  elif [ "$active" = 1 ]; then
    # shellcheck disable=SC2034
    USDONLYMSG="A review follow-up of issue #$n is in the queue or on the belt"
  fi
  return 0
}
usdlines() { # <parts json>
  local id
  local -a args=()
  while read -r id; do args+=(issue cards "$id" -- issue retried "$id" --); done < <(jq -r '.issues[]' <<<"$1")
  while read -r id; do args+=(card "$id" -- retriedcard "$id" --); done < <(jq -r '.cards[]' <<<"$1")
  stdb ask "${args[@]:0:${#args[@]}-1}"
}
# The parent issue of split part <card> (a card of issue 0 whose picked line has noIssue "Split part of #<n>":
# splitcards()); nothing for any other card of issue 0. Fail if its lines cannot be read.
growpart() { # <card>
  stdb ask card "$1" | jq -rs --arg c "$1" 'first(.[] | objects | select(.card == $c and .step == "picked") | .noIssue | strings
    | capture("^Split part of #(?<n>[1-9][0-9]*)$").n) // empty'
}
# The open issues that are slice <place> of <card>'s split, or of its grown change, of <issue> (splitfile(),
# lib/slices.sh): one line of their own text (BODYLINES) names that card and place, as splitfile() writes it. A create
# that failed (gh_write()'s timeout, say) may have been saved on GitHub all the same, with no URL given: splitfile()
# withdraws such a slice with the others. Prints their numbers, one a line; fails when the issues cannot be read. Bug:
# that slice stayed open and was built beside the whole parent.
splitlost() { # <card> <issue> <place>
  local l
  l=$(ghissues open number,body) && l=$(ownbodied "$l") || return 1
  jq -r --arg c "$1" --arg n "$2" --arg i "$3" "$BODYLINES$SLICENOTE"'.[] | select(any(bodylines[] | slicenote?;
      .p == $n and .i == $i and .c == $c and (.rest | test("^(?:split|moved this part out of its change for) #\($n)[ ,]")))) | .number' <<<"$l"
}
# The issues <slice> that a card took (a card of its own, in the card records or endedrecs(), not blocked): prints
# "a card took #N, #M already", nothing when none; fails when the records cannot be read.
splitbusy() { # <slice>...
  local x l b=()
  for x; do
    l=$({ endedrecs && stdb ask issue cards "$x"; } 2>/dev/null) && l=$(jq -Rn --argjson n "$x" '[inputs | fromjson? | objects | select(.issue == $n)] | group_by(.card) | any(all(.step != "blocked"))' <<<"$l") || return 1
    [ "$l" != true ] || b+=("#$x")
  done
  [ ${#b[@]} = 0 ] || { printf -v x '%s, ' "${b[@]}"; echo "a card took ${x%, } already"; }
}
# Under the pick's lock (locked()): when no card took one of the slices <slice> (splitbusy()), they are held and give
# <issue> back their place in the pick order (splitslot(), lib/slices.sh), before they close. A pick after it, also
# from an open list asked before the close (turnask(), lib/run.sh), takes no held issue; a Board refresh after the
# closes (adopt()) drops their pins, and the place with them. The slices it held that no one held before it are noted
# in SPLITHELD (lib/paths.sh), so a later card that keeps one queues it again, and leaves a hold of anyone else
# (splitplace(), lib/slices.sh). Prints the why's end (the place not given back, the note not written, or nothing);
# fails with why.
splitfence() { # <issue> <slice>...
  local n=$1 x f m; shift
  x=$(splitbusy "$@") && [ -z "$x" ] || { echo "${x:-the card records could not be read, so whether a card took one of its slices is not known}"; return 1; }
  f=$(jq -c '.held as $h | $ARGS.positional | map(tonumber | select(IN($h[]) | not))' --args "$@" <<<"$(ctl 2>/dev/null)") || f=''
  # Its own hold keeps the notes of an earlier withdrawal of them (control()). Bug: a slice two withdrawals held stayed held.
  x=$(CONVEYOR_HOLDBY=withdrawal control hold "$@" 2>&1 >/dev/null) || { echo "they could not be held back from the pick: ${x:0:300}"; return 1; }
  # A note that cannot be read is written again with these alone: a slice left out of it stays held, as the owner can release it.
  m=$(jq -ce 'objects' "$SPLITHELD" 2>/dev/null) || m='{}'
  [ "$f" = '[]' ] || { [ -n "$f" ] && m=$(jq -c --argjson f "$f" --arg t "$(clock)" '. + ($f | map({key: tostring, value: $t}) | from_entries)' <<<"$m") \
    && { printf '%s\n' "$m" > "$SPLITHELD.new" && mv -f "$SPLITHELD.new" "$SPLITHELD"; } 2>/dev/null; } \
    || echo ". $SPLITHELD could not be read or written, so a later card that keeps one of them leaves it held"
  splitslot "$n" "$@" || echo ". The control record could not be read or written, so #$n did not get back their place in the pick order"
}
# Under the lock: the kept slices <made> (splitmade(): numbers and nulls by place) among <slice> whose hold is still a
# withdrawal's: noted in SPLITHELD (splitfence()), with no drop of their hold in HOLDLOG at or after the note's time. A
# hold the owner set before the withdrawal, while it held them (`control hold` takes the note away: splitunnote(),
# lib/control.sh) or after a release is not one of them. Prints them as a JSON list; [] when
# the note or HOLDLOG cannot be read, or HOLDLOG holds a line that is not {at, issue} (the holds stay, and the owner can
# release them). Fails when <made> is not a list of numbers and nulls.
splitmine() { # <made json> <slice>...
  local k m l
  k=$(jq -cn '$ARGS.positional | map(tonumber)' --args "${@:2}") \
    && k=$(jq -c --argjson s "$k" 'if type == "array" and all(type == "number" or . == null) then [.[] | numbers | select(IN($s[]))] else error("made is not a list of numbers") end' <<<"$1") \
    && [ -n "$k" ] || return 1
  [ "$k" != '[]' ] && [ -e "$SPLITHELD" ] && m=$(jq -ce 'objects' "$SPLITHELD" 2>/dev/null) || { echo '[]'; return 0; }
  l=$(holddrops "$k") || { echo '[]'; return 0; }
  jq -cn --argjson k "$k" --argjson m "$m" --argjson l "$l" '[$k[] | . as $x | ($m[tostring] | strings) as $t | select(all($l[]; .issue != $x or .at < $t))]'
}
# Closes each <slice> as not planned. When the close of one or more fails, prints each of them (#N, #M) and fails: a
# failed close is not known to have closed the issue, so it may still be open.
splitwithdraw() { # <issue> <slice>...
  local n=$1 x f=(); shift
  for x; do gh_write issue close "$x" --reason "not planned" --comment "Conveyor: the split of #$n could not be filed whole, so this slice is withdrawn and is not built." >/dev/null 2>&1 || f+=("#$x"); done
  [ ${#f[@]} = 0 ] || { printf -v x '%s, ' "${f[@]}"; echo "${x%, }"; return 1; }
}
# The slices <slice> of <issue> that splitfile() (lib/slices.sh) filed or kept for a split it cannot file whole: held
# and given back their place first (splitfence(), as splitend() does), then withdrawn (splitwithdraw()). Prints the
# why's end: the place not given back, or nothing. When one may still be open (a card took one, and none is withdrawn;
# they could not be held; GitHub did not confirm a close), prints why, naming them as the slices <what>, and fails.
# Bug: a pick from an open list asked before the close (turnask(), lib/run.sh) took a withdrawn slice, as the split
# line ended the plan's hold, and the issue was built whole beside it.
splitback() { # <issue> <what: "filed", say> <slice>...
  local n=$1 s=$2 f x; shift 2
  [ $# != 0 ] || return 0
  f=$(locked splitfence "$n" "$@") || { f=${f:-the lock of the card records could not be taken, so whether a card took one of them is not known}; echo ". ${f^}, so none of the slices $s is withdrawn: they may still be open"; return 1; }
  x=$(splitwithdraw "$n" "$@") || { echo ". Conveyor could not confirm that GitHub closed the slices $s ($x): they may still be open"; return 1; }
  echo "$f"
}
# The parts of card <card>'s plan for <issue> that are gone from the queue, put in <made> (splitmade()'s list, lib/
# slices.sh) at their places: an engine before tcput() (lib/testaction.sh) kept split parts took a landed one out. Each
# is a picked line (live, retried or ended records) of a part of <issue> ("Split part of #<issue>"), picked at or after
# the plan's start line, whose entry is not in the queue and that no split or grown line names. Its place is the one
# slice of the plan with its title. A part landed by hand (`land-branch`, pickbranch(), lib/lane.sh) has a picked line
# with the branch, the part's entry id, no label, noIssue or slice title, and an entry only when land-branch was given
# the slice (slicetake()): while a slice of the plan is not made yet,
# a picked line of issue 0 at or after the plan's start, of a branch that is an entry id made at or after that start
# (tcfree()), not in the queue, not in the list, and no entry or card of a picked line that is not a land-branch one (a
# Tests page card's, a red main's, a label's: each names what it was), may be that slice, and the card is blocked with
# it named (bugs: such a part was made again; a landed Tests page card's branch blocked the card). Prints the list.
# When the records or the queue cannot be read, or a part's entry or place is not known, prints why and fails: built
# whole, or with its slice made again, its work would be built twice.
splitgone() { # <card> <issue> <made json>
  local l q='[]'
  [ ! -s "${TACARDS:-}" ] || q=$(jq -ce '[.cards | arrays | .[].id]' "$TACARDS") \
    || { echo "the queue of cards with no GitHub issue could not be read, so the parts of #$2 that card $1 made are not known"; return 1; }
  l=$({ recs && olds && endedrecs; } 2>/dev/null | grep -F -e '"step":"picked"' -e '"plan"' -e '"step":"split"' -e '"step":"grown"' \
    | jq -Rnc --arg c "$1" --argjson n "$2" --argjson m "$3" --argjson q "$q" --arg tag "${CTAG:-}" '[inputs | fromjson? | objects] as $l
      | ([$l[] | select(.card == $c and .issue == $n and .step == "start" and (.plan | type) == "object")] | last) as $p
      | if $p == null or ($p.time | type) != "string" or ($p.plan.split.slices | type) != "array" then {why: "the plan of card \($c) could not be read"}
        else ([$l[] | (select(.step == "split") | .split.cards), (select(.step == "grown") | .grown.cards) | arrays | .[] | strings] | INDEX(.)) as $named
        | ($p.plan.split.slices | map((.title | strings | .[0:200]) // null)) as $t
        | [$l[] | select(.step == "picked" and .issue == 0 and .noIssue == "Split part of #\($n)" and (.time | strings) >= $p.time)]
        | reduce .[] as $x ({made: $m};
            if .why != null then .
            elif ($x.entry | type) != "string" or ($x.title | type) != "string" then .why = "the picked line of card \($x.card), a part of #\($n), names no entry or title"
            elif ($x.entry | IN($q[])) or $named[$x.entry] != null then .
            else [$t | indices([$x.title])[]] as $i
              | if ($i | length) != 1 then .why = "part \($x.entry) of #\($n), picked as card \($x.card), is gone from the queue, and \(if $i == [] then "no slice" else "more than one slice" end) of the plan of card \($c) has its title, so its slice is not known"
                elif (.made[$i[0]] // $x.entry) != $x.entry then .why = "part \($x.entry) of #\($n), picked as card \($x.card), is gone from the queue, and slice \($i[0] + 1) of the plan of card \($c) is \(.made[$i[0]]) as well"
                else .made[$i[0]] = $x.entry end end)
        | if .why != null or ([range($t | length) as $i | .made[$i]] | all(. != null)) then .
          else ([$l[] | select(.step == "picked" and .branch == null) | .entry, .card | strings] | INDEX(.)) as $tied
            | (.made | map(strings) | INDEX(.)) as $placed
            | (first($l[] | select(.step == "picked" and .issue == 0 and .noIssue == null and (.time | strings) >= $p.time) as $x
                | $x.branch | strings | select(endswith("-\($tag)-0")) as $b
                | $b[0:-(($tag | length) + 3)] | capture("^c(?<d>[0-9]{8})T(?<h>[0-9]{6})$")
                | select("\(.d[0:4])-\(.d[4:6])-\(.d[6:8])T\(.h[0:2]):\(.h[2:4]):\(.h[4:6])Z" >= $p.time)
                | select(($b | IN($q[])) or $named[$b] != null or $placed[$b] != null or $tied[$b] != null | not) | $x) // null) as $x
            | if $x == null then . else .why = "card \($x.card) landed branch \($x.branch) with land-branch, and \($x.branch) is gone from the queue: if it was a part of #\($n), the plan of card \($c) does not show its slice, so that slice could be made again" end end end'
    # Kept inside the substitution: out of it, PIPESTATUS holds the assignment's status alone.
    s=("${PIPESTATUS[@]}"); [ "${s[0]}" = 0 ] && [ "${s[2]}" = 0 ]) && [ -n "$l" ] \
    || { echo "the records could not be read, so the parts of #$2 that card $1 made and that are gone from the queue are not known"; return 1; }
  jq -er '.why | strings' <<<"$l" && return 1
  jq -c .made <<<"$l"
}
