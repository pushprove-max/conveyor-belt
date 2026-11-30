# SPDX-License-Identifier: Apache-2.0
# The growth check's helpers (growcheck(), lib/slices.sh, which sources this file): the earlier slices of an issue's
# grown change (growprior(), growgone()) and a split part's side of the check (growpart(), growparts(), SPLITGROWN;
# lib/snapshot.sh sources this file for SPLITGROWN too); splitlost(), the slice a failed create may have filed; and the
# withdrawal of a split's slices (splitbusy(), splitfence(), splitwithdraw(), splitback()).
# The slice cards of a split, in jq: splitgrown($ids; $grown; f) is the entry ids $ids (a split line's cards) with the
# cards each one's grown change was cut into (growparts(): a grown line's cards), and theirs in turn, in order. $grown
# is the grown lines as [{card, cards}]; f gives an entry id's card ids (itself among them). Bug: the umbrella of a
# split closed, and the Board's wait list ended, while a part's own slices were still held or queued.
# shellcheck disable=SC2034 # used in lib/slices.sh (umbrellas()) and lib/snapshot.sh
SPLITGROWN='def splitgrown($ids; $grown; f): ([$ids[] | f] | unique) as $k
  | (reduce ($grown[] | select(.card | IN($k[])) | .cards[]) as $x ($ids; if any(.[]; . == $x) then . else . + [$x] end)) as $n
  | if ($n | length) == ($ids | length) then $ids else splitgrown($n; $grown; f) end;'
# Before card <card> files <slices> (the slices of its grown change, whose files are <files>), the slices that earlier
# cards of <issue> filed for their grown changes and that are still open (growopen()), each with the files its body
# lists now (the owner may have edited them). Each one that takes
# a file of <slices> is printed ({n, files, open: true}), for growclose() to close before <slices> are filed: they build
# its part again, whole, with their own Done-when items and order. Bug (#1684): each card of an issue whose change
# grew again (a retry, a run after a block) filed the same part again: six open copies of one part in the queue. When
# the follow-ups cannot be read, or such a slice also takes a file that is not in <files> (closed, that part would be
# lost; left open, the files it shares would be built twice), prints why and fails: the card then files nothing.
# Those that an earlier card closed for its own slices and stopped before it filed them (growgone()) are printed too,
# with open false: what held them back holds <slices> (growafter()).
growprior() { # <issue> <slices json> <files json> <card>
  local l x g
  l=$(growopen "$1") && l=$(jq -c --argjson new "$2" '($new | map(.files[])) as $t | map(select(any(.files[]; IN($t[]))))' <<<"$l" 2>/dev/null) && [ -n "$l" ] \
    || { echo "the open follow-ups of #$1 could not be read, so the slices that earlier cards filed for it are not known"; return 1; }
  x=$(jq -r --argjson n "$1" --argjson all "$3" 'map(select(.files - $all != []))[0] // empty
    | "#\(.n), a slice that an earlier card filed for #\($n), also takes \(.files - $all | join(", ")), which this change does not have"' <<<"$l")
  [ -z "$x" ] || { echo "$x"; return 1; }
  g=$(growgone "$1" "$4") && [ -n "$g" ] || { echo "the card records of #$1 could not be read, so the slices that earlier cards closed for it are not known"; return 1; }
  jq -c --argjson g "$g" 'map(. + {open: true}) as $o | $o + [$g[] | select(.n | IN($o[].n) | not) | . + {open: false}]' <<<"$l"
}
# The slices that cards of <issue> other than <card> closed to file their grown change's slices in their place, and
# stopped before they filed them: the start line of such a filing names them (replaces: [{n, files}], growcheck()), and
# its card has no grown line, nor has the issue a grown line with filed slices after it: a JSON list of {n,
# files: those of each start line that names it, cards: [{card, files}], each card whose start line names it with the
# files that line names}, each with the files no later card handed what held it back for (growresume()), and none with
# no file left. Bugs: the next card filed the slices with nothing of what held the closed ones back (an owner's hold, a
# `Depends on:`); a card that handed one file of a slice took it as handed whole, and the slice filed later for another
# file missed its hold and waits; each card was paired with the files of the first start line, so a replacement filed
# for files the owner edited into the slice after that line missed its hold. Fails when the records cannot be read.
growgone() { # <issue> <card>
  local r
  r=$(stdb ask issue cards "$1" -- issue retried "$1" 2>/dev/null) && jq -sc --argjson n "$1" --arg me "$2" '[.[] | objects | select(.issue == $n)] | sort_by(.time) as $l
    | ([$l | to_entries[] | select(.value.step == "grown" and (.value.grown.filed | type) == "array") | .key] | last // -1) as $g
    | [$l[$g + 1:][] | select(.step == "grown") | .card] as $done | [$l[] | .handed // empty | .[]] as $h
    | [$l[$g + 1:][] | select(.step == "start" and (.replaces | type) == "array" and .card != $me and (.card | IN($done[]) | not)) | .card as $c | .replaces[]
      | .n as $k | .files -= [$h[] | select(.n == $k) | .files[]] | select(.files != []) | {n, files, card: $c}] | group_by(.n) | map({n: .[0].n, files: (map(.files[]) | unique), cards: map({card, files})})' <<<"$r"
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
  l=$(growopen "$2") && l=$(jq -c --argjson g "$g" '[$g[].n] as $k | map(. as $o | select(.own and (.n | IN($k[]) | not) and any($g[]; any(.cards[]; .card == $o.by and any(.files[]; IN($o.files[]))))))' <<<"$l") \
    || { echo "the open follow-ups of #$2 could not be read, so the slices filed in place of $(jq -r 'map("#\(.n)") | join(", ")' <<<"$g") are not known"; return 1; }
  [ "$l" != '[]' ] || return 0
  while IFS= read -r o; do
    x=$(growafter "$2" "$(jq -c --argjson o "$o" 'map(select(any(.cards[]; .card == $o.by and any(.files[]; IN($o.files[])))))' <<<"$g")" "$(jq -c '[{files}]' <<<"$o")" "$(jq -c '[.n]' <<<"$o")") || { echo "${x:-the slices could not be read}"; return 1; }
  done < <(jq -c '.[]' <<<"$l")
  jq -c --argjson l "$l" '{of: "file", handed: map(.cards as $c | [$l[] | select(.by as $b | any($c[]; .card == $b))] as $m | {n, files: [.files[] | . as $f | select(any($m[]; .by as $b | any(.files[]; . == $f) and any($c[]; .card == $b and any(.files[]; . == $f))))]}
    | .files as $h | . + {to: [$m[] | .by as $b | select(any(.files[]; . as $f | IN($h[]) and any($c[]; .card == $b and any(.files[]; . == $f)))) | .n]} | select(.files != []))}' <<<"$g"
}
# The open slices (growopen()) that a card of <issue> other than <card> filed for its grown change, when that card
# stopped before its grown line named them as filed (it has a start line of the filing, replaces, and no grown line
# with filed slices): it dropped their files from its change only after that, so its kept patch can still hold them.
# A slice whose note names no card now (by null: the owner edited it) and that no grown line names as filed counts as
# one of them when such a card's start line records no plan of its slices (slices: null, a line written before the
# plan was recorded, or of a split part), or when it is slice i of k (at, growopen()) and such a card planned k slices
# on that start line (slices); its file list is not matched to the plan, as the owner may have edited it. Prints those
# that take a file of the change in <worktree>, and those whose files growopen() cannot read (files [], as a slice
# filed before its start line recorded a plan, its file heading renamed and no grown line), as a JSON list of {n,
# files}, [] when none (the change is read only when such a card is on record); fails when the records, the open
# follow-ups or the change cannot be read. Bugs: a slice with no files known let the retry build beside it; a card
# built the kept patch whole beside the open slices that build the same files, under Off, or under On when the judge
# kept the change; an edited note hid such a slice; an unrelated open issue that copied a slice's first line and file
# heading, its note naming no card, blocked it; a start line with no plan, or a slice whose file list the owner
# changed, let the retry build beside a real slice.
growleft() { # <issue> <card> <worktree>
  local r l f
  r=$(stdb ask issue cards "$1" -- issue retried "$1" 2>/dev/null) && r=$(jq -sc --argjson n "$1" --arg me "$2" '[.[] | objects | select(.issue == $n)] as $l
    | [$l[] | select(.step == "grown" and (.grown.filed | type) == "array")] as $g | ($g | map(.card)) as $done
    | [$l[] | select(.step == "start" and (.replaces | type) == "array" and .card != $me and (.card | IN($done[]) | not))] as $s
    | {cards: ($s | map(.card) | unique), filed: [$g[].grown.filed[]],
       plans: [$s[] | .slices | if type == "array" and all(.[]; type == "object" and (.files | type) == "array" and all(.files[]; type == "string")) then . else null end]}' <<<"$r" 2>/dev/null) && [ -n "$r" ] || return 1
  [ "$(jq -c .cards <<<"$r")" != '[]' ] || { echo '[]'; return 0; }
  l=$(growopen "$1") && f=$(growfiles "$3") && jq -c --argjson r "$r" --argjson f "$f" \
    'map(. as $o | select(((.by | IN($r.cards[])) or (.by == null and (.n | IN($r.filed[]) | not)
      and any($r.plans[]; . == null or ($o.at != null and length == $o.at[1] and $o.at[0] <= length))))
      and (.files == [] or any(.files[]; IN($f[])))) | {n, files: [.files[] | select(IN($f[]))]})' <<<"$l" 2>/dev/null
}
# For card <card> of <issue>, whose change in <worktree> goes on with no slice filed: blocks it when growleft() finds
# open slices of a stopped filing that take files of the change (no card closes them), or cannot read them; fails then.
growbeside() { # <card> <issue> <worktree>
  local x
  x=$(growleft "$2" "$1" "$3") && [ -n "$x" ] \
    || { block "$1" "$2" "$3" "grown: the records, the open follow-ups of #$2 or the files of the change could not be read, so the slices that an earlier card filed for its grown change are not known"; return 1; }
  [ "$x" = '[]' ] || { block "$1" "$2" "$3" "grown: an earlier card stopped as it filed slices of #$2 for its grown change, and this change builds their files too: $(jq -r 'map("#\(.n) (\(if .files == [] then "its files cannot be read" else .files | join(", ") end))") | join(", ")' <<<"$x"); no card closes them, so close them and retry the card"; return 1; }
}
# The parent issue of split part <card> (a card of issue 0 whose picked line has noIssue "Split part of #<n>":
# splitcards(), growparts()); nothing for any other card of issue 0, or when its lines cannot be read.
growpart() { # <card>
  stdb ask card "$1" 2>/dev/null | jq -rn --arg c "$1" 'first(inputs | objects | select(.card == $c and .step == "picked") | .noIssue | strings
    | capture("^Split part of #(?<n>[1-9][0-9]*)$").n) // empty' 2>/dev/null
}
# The slices of split part <card>'s grown change (growcheck()), as cards with no GitHub issue made as a split's parts
# are (tcadd(), as splitcards() does): each named "Split part of #<parent>", with the part's area, type and priority
# labels and the follow-up label, held when the part's entry is held, and with a `Depends on:` line for the part's card
# and one for each earlier slice it depends on. Prints {filed: [], cards: their ids}; when one cannot be made, prints
# why and fails, the ones made before it taken out again (splitdrop(): when one stays, the exit is 2).
growparts() { # <card> <parent issue> <part issue json> <slices json>
  local k i body held labels ids=() id x
  k=$(jq length <<<"$4") || { echo "the slices could not be read"; return 1; }
  held=$(jq -r --arg c "$1" 'first(.cards[]? | select(.card == $c)) | if .held == true then "held" else "" end' "$TACARDS" 2>/dev/null) || held=''
  labels=$(jq -c --arg a "$AREA" --arg t "$TYPE" --arg f "$FOLLOWUP" --argjson p "$PRIOS" '(.labels // [] | map(.name) | map(select(($a != "" and startswith($a)) or . == $t or IN($p[]))) | unique) + [$f]' <<<"$3") \
    || { echo "the labels of split part $1 could not be read"; return 1; }
  for ((i = 0; i < k; i++)); do
    body=$(jq -rn --argjson i "$i" --argjson k "$k" --arg c "$1" --argjson n "$2" --argjson sl "$4" --argjson ids "$(jq -cn '$ARGS.positional' --args "${ids[@]}")" \
      '$sl[$i] as $s | "Follow-up of #\($n): slice \($i + 1) of \($k). Conveyor card \($c), a split part of #\($n), moved this part out of its change, which grew past the pack'"'"'s split.partFiles files, under the rule Split large issues: card \($c) lands without it.\n\n"
        + "## The files of that change this slice builds again\n" + ($s.files | map("- " + .) | join("\n"))
        + "\n\nDepends on: \($c)" + ($s.dependsOn | map("\nDepends on: \($ids[. - 1])") | join(""))
        + "\n\n## Done when\n" + ($s.doneWhen | map("- " + .) | join("\n"))') \
      && id=$(tcadd "" "$(jq -r --argjson i "$i" '.[$i].title' <<<"$4")" "$body" "$held" "Split part of #$2" "$labels" "$2") \
      || { x=$(splitdrop "${ids[@]}") || { echo "slice $((i + 1)) was not made a card, and of the cards made before it, $x"; return 2; }
           echo "slice $((i + 1)) was not made a card"; return 1; }
    ids+=("$id")
  done
  jq -cn '{filed: [], cards: $ARGS.positional}' --args "${ids[@]}"
}
# The open issues that are slice <place> of <card>'s split, or of its grown change, of <issue> (splitfile(),
# lib/slices.sh): one line of their own text (BODYLINES) names that card and place, as splitfile() writes it. A create
# that failed (gh_write()'s timeout, say) may have been saved on GitHub all the same, with no URL given: splitfile()
# withdraws such a slice with the others. Prints their numbers, one a line; fails when the issues cannot be read. Bug:
# that slice stayed open and was built beside the whole parent.
splitlost() { # <card> <issue> <place>
  local re="^\\s*Follow-up of #$2: slice $3 of [0-9]+\\. Conveyor card (?<c>[^ ]+) (split|moved this part out of its change for) #$2[ ,]" l lim=1000
  while :; do # a full page means there may be more: ask again for ten times as many until the answer is short
    l=$(gh issue list --state open --limit "$lim" --json number,body) && jq -e 'arrays' <<<"$l" >/dev/null || return 1
    [ "$(jq length <<<"$l")" -ge "$lim" ] || break; lim=$((lim * 10))
  done
  jq -r --arg re "$re" --arg c "$1" "$BODYLINES"'.[] | select(any(.body | bodylines[] | capture($re)?; .c == $c)) | .number' <<<"$l"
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
    || echo "; $SPLITHELD could not be read or written, so a later card that keeps one of them leaves it held"
  splitslot "$n" "$@" || echo "; the control record could not be read or written, so #$n did not get back their place in the pick order"
}
# Under the lock: the kept slices <made> (splitmade(): numbers and nulls by place) among <slice> whose hold is still a
# withdrawal's: noted in SPLITHELD (splitfence()), with no drop of their hold in HOLDLOG at or after the note's time. A
# hold the owner set before the withdrawal, while it held them (`control hold` takes the note away: splitunnote(),
# lib/control.sh) or after a release is not one of them. Prints them as a JSON list; [] when
# the note or HOLDLOG cannot be read, or HOLDLOG holds a line that is not {at, issue} (the holds stay, and the owner can
# release them). Fails when <made> is not a list of numbers and nulls.
splitmine() { # <made json> <slice>...
  local k m l='[]'
  k=$(jq -cn '$ARGS.positional | map(tonumber)' --args "${@:2}") \
    && k=$(jq -c --argjson s "$k" 'if type == "array" and all(type == "number" or . == null) then [.[] | numbers | select(IN($s[]))] else error("made is not a list of numbers") end' <<<"$1") \
    && [ -n "$k" ] || return 1
  [ "$k" != '[]' ] && [ -e "$SPLITHELD" ] && m=$(jq -ce 'objects' "$SPLITHELD" 2>/dev/null) || { echo '[]'; return 0; }
  [ ! -e "$HOLDLOG" ] || l=$(jq -cn --argjson k "$k" '[inputs | if type == "object" and (.issue | type) == "number" and (.at | type) == "string"
    then select(.issue | IN($k[])) else error("a line is not {at, issue}") end]' "$HOLDLOG" 2>/dev/null) || { echo '[]'; return 0; }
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
  f=$(locked splitfence "$n" "$@") || { echo "; ${f:-the lock of the card records could not be taken, so whether a card took one of them is not known}, so none of the slices $s is withdrawn: they may still be open"; return 1; }
  x=$(splitwithdraw "$n" "$@") || { echo "; Conveyor could not confirm that GitHub closed the slices $s ($x): they may still be open"; return 1; }
  echo "$f"
}
