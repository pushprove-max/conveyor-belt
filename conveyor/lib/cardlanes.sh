# SPDX-License-Identifier: Apache-2.0
# The lanes of the cap (`control lanes`, the Rules tab's Capacity set; docs/configuration.md): each card at once is a
# lane, a place on the belt, and a lane names the kinds of card it may start, in priority order (the first starts
# first); a lane that names none is open and starts every kind. The control record holds them as lanes (one array a
# lane, Card 1 first, of kind ids; [] is open; no key: every lane open, as before lanes) and laneLend (true: a lane none
# of whose kinds is queued starts the next card of any kind; false or none: it stays free for them). The record server
# assigns lanes for the loop in snapshot/upnext.py. At 1 the one lane is open. Lanes past
# LANESMAX, and past the record's list, are open; entries past the cap are kept and not used. A card keeps its lane to
# its end; a change of lanes applies to the next card a lane starts. The Board works out the same rule in the page
# (parts/rules-lanes.js laneFlow()), from the snapshot's queue. The kinds (LANEKINDS) and LANESMAX are lib/control.sh's,
# which checks the record.
# The kind of a card, by what its issue (title, body, labels), its entry of the cards with no GitHub issue (TACARDS:
# title, body, labels, file, label) or its picked line says, the first of these that holds: heal (a self-heals batch:
# its entry's label, or the text healsbatch() writes, lib/heals.sh), hand (a land-branch card: its branch, or the entry
# branchback() gives it back as, lib/lane.sh), release (a `Release fix: <version>` line), red (a main-red fix card:
# mainRed), test (a Tests page card: its file; a flaky-test issue: its title, lib/flaky.sh), followup (a review
# follow-up with no GitHub issue: an entry, which has no number, with the follow-up label $fu, but a split part, whose
# label is "Split part of #<n>", lib/slices.sh), else issue: a GitHub issue with that label is one too.
# cardorigin() below reads a slice's header with sliceby() (GROWSLICE, lib/grow.sh), which CARDKIND carries.
[ -n "${GROWSLICE:-}" ] || . "${BASH_SOURCE[0]%/*}/grow.sh" || return 1
CARDKIND=$GROWSLICE'def cardkind($fu): ((.labels // []) | map(if type == "object" then .name else . end)) as $l
  | (.label // "" | tostring) as $k | (.body // "" | tostring) as $b
  | if ($k | startswith("Self-heals batch")) or ($b | startswith("Conveyor'"'"'s self-heals list holds the findings")) then "heal"
    elif (.branch | type) == "string" or ($k | startswith("Branch: ")) then "hand"
    elif $b | test("(^|\\n)[ \\t]*Release fix:[ \\t]*\\S") then "release"
    elif (.mainRed | type) == "string" then "red"
    elif (.file | type) == "string" or (.testFile | type) == "string" or (.title // "" | tostring | startswith("Flaky test: ") or startswith("Flaky tests: ")) then "test"
    elif .number == null and ($l | index($fu)) != null and ($k | startswith("Split part of") | not) then "followup" else "issue" end;
# The origin of a card, from the same issue, entry or picked line fields as its kind, which every picked line names
# (origin, whether the lanes are on or off; the snapshot counts the cards and dollars of each: jq/metrics.jq): main-red
# (kind red), release-fix (kind release), other (kind heal or hand: a self-heals batch or a land-branch card), split-slice
# (a split part: an entry labelled "Split part of #<n>", or a GitHub issue with the follow-up label $fu whose body has
# as its first line the slice header splitfile() writes, "Follow-up of #<n>: slice <i> of <k>. Conveyor card <card> ", read
# by sliceby(), lib/grow.sh), review-followup (an entry or a GitHub issue with the follow-up label $fu, as followups()
# files it), github-issue (any other GitHub issue), else other (a Tests page or suite plan card). Bug: a GitHub issue
# whose author wrote such a first line, with no follow-up label and no filing card, was counted a split slice.
# cardorigin($fu; $filed): the same, with $filed the issues the split lines of the card records name as filed
# (split.filed; pickslices(), lib/pick.sh): such an issue with the note on any line is a split slice without the label too,
# as splitmade() (lib/slices.sh) still finds it. Bug: an owner who took the label off a slice made it a github-issue.
def cardorigin($fu; $filed): cardkind($fu) as $c
  | (((.labels // []) | map(if type == "object" then .name else . end) | index($fu)) != null) as $f
  | if $c == "red" then "main-red" elif $c == "release" then "release-fix" elif $c == "heal" or $c == "hand" then "other"
    elif (.label // "" | tostring | startswith("Split part of #"))
      or ((.number | type) == "number" and (($f and (.body // "" | tostring | split("\n")[0:1] | sliceby("[0-9]+")) != null)
        or ((.number | IN($filed[])) and (.ownbody // .body // "" | tostring | split("\n") | sliceby("[0-9]+")) != null)))
    then "split-slice"
    elif $c == "followup" or $f then "review-followup"
    elif (.number | type) == "number" and .number > 0 then "github-issue" else "other" end;
def cardorigin($fu): cardorigin($fu; []);'
: "$CARDKIND" # Used by picked-line writers and the snapshot.
# What of a control record the lanes' plan reads, as one line: null while every lane is open (the pick is then
# today's, at any cap). The loop's turn gives the pick that of the record the same-file check judged under (LANESEEN,
# turnpick(), lib/run.sh; overlap(), lib/pick.sh), and the pick compares its own (pick(), lanesame()): a change between the two (the Rules tab's order turned round while the model judged) can
# start an issue the check never judged, so nothing is picked and the next turn checks again.
lanekey() { # <control record>
  jq -c 'if any((.lanes // [])[]; . != []) then {lanes, lend: (.laneLend == true), cap} else null end' <<<"$1"
}
# Whether the pick may start a card under the lanes of <the control record>, which the same-file check judged under
# <seen> (lanekey() of its record): the same key, or the same lanes up to
# a lower cap (`control cap` drops those past it) and the same laneLend. A lower cap only takes free lanes away from
# the end, and each lane left starts what it started in the check's plan, so the first card it starts is one the check
# judged (the cap check, pickcap(), lib/pick.sh, holds the pick when no slot is free). Under a cap of 1 the one lane is
# open, and it starts a card only with the belt empty (pickcap()): a card with no GitHub issue has nothing there to
# change the same file as, and an issue the check did not judge is refused (pickjudged(), lib/pick.sh). Bugs: a cap
# lowered from 2 to 1 during the check, Card 1 still free, held the pick for a turn (self-heals entry h16b88619d610),
# also when no free lane of the check's plan was open, or when dropping the lanes past the new cap left every kept lane
# open so lanekey() returned null (self-heals entry hb27951f5e6a5).
lanesame() { # <seen> <control record>
  local k
  k=$(lanekey "$2") || return 1
  [ "$1" = "$k" ] && return 0
  jq -en --argjson a "$1" --argjson b "$2" --argjson d "$CAP0" '($a.cap // $d) as $ca | ($b.cap // $d) as $cb
    | def used($x): [range($cb) as $i | ($x.lanes // [])[$i] // []];
    $a != null and ($b | type) == "object" and ($ca | type) == "number" and ($cb | type) == "number"
      and $cb >= 1 and $cb < $ca and $a.lend == ($b.laneLend == true) and used($a) == used($b)' > /dev/null 2>&1
}
# unserved($c; $cap0; $max; $queued): the kinds of the cards queued ($queued: [{id, kind}]) that no lane of the control
# record $c takes, as [{kind, count, cards: their ids}], by kind: the lanes 1 to the cap ($cap0 when the record names
# none) as the server reads them, with laneLend off. [] with laneLend on, an open lane among them, a cap under 2, or a
# record that is not an object (not read). The snapshot's queue.unserved; lanesunserved() prints it.
LANEUNSERVED='def unserved($c; $cap0; $max; $queued):
  if ($c | type) != "object" or $c.laneLend == true then [] else
    ($c.cap // $cap0) as $cap | (if $cap >= 2 then $c.lanes // [] else [] end) as $ls
    | [range(1; $cap + 1) | if . <= $max then $ls[. - 1] // [] else [] end] as $k
    | if $k == [] or any($k[]; . == []) then [] else
        ($k | add | unique) as $take
        | [$queued[] | select(.kind | IN($take[]) | not)] | group_by(.kind) | map({kind: .[0].kind, count: length, cards: map(.id)}) end end;'
# lanesunserved <control record> <the cards queued, a json list of {id, kind}>: each kind of them no lane takes
# (unserved(), above), one a line, as "<kind> TAB <count>". A record that does not read is said once on stderr, and
# no kind is named: the lanes' own fallback is the pick's.
lanesunserved() {
  local r
  r=$(jq -r --argjson q "$2" --argjson d "$CAP0" --argjson max "$LANESMAX" "$LANEUNSERVED"'unserved(.; $d; $max; $q)[] | "\(.kind)\t\(.count)"' <<<"$1" 2>/dev/null) \
    || { echo "lanesunserved: the control record does not read: no kind is named unserved" >&2; return 0; }
  [ -z "$r" ] || printf '%s\n' "$r"
}
# The main-red fix cards the pick would start ahead of the queue (redpick(), lib/mainred.sh), for the Board's view of
# the lanes (the snapshot's queue.red): each entry of the main-red record with a case or a push block whose card is not
# picked yet, or was given back (no line of it in the card records or the ended list), as {title, sha: main's commit}, oldest first. []
# when the record or the records cannot be read. An entry with only a push block whose commit origin holds now
# (atorigin(), lib/push.sh: pushed by hand) is left out: redpick() drops it and starts no card.
redqueued() {
  local r e s at=()
  [ -s "${MAINRED:-}" ] && r=$(jq -c --slurpfile s <(turncards history) "$REDTITLE"'[$s[].card] as $on
    | [.reds[]? | select((.cases // []) != [] or .push != null or .post != null) | select(.card == null or (.card | IN($on[]) | not))
      | {title: redtitle, sha, card, pushonly: ((.cases // []) == [] and .post == null)}]' "$MAINRED" 2>/dev/null) \
    || { echo '[]'; return 0; }
  while read -r s; do [ -z "$s" ] || ! atorigin "$s" || at+=("$s"); done < <(jq -r '.[] | select(.pushonly) | .sha' <<<"$r")
  e=$(endedrecs | grep -oE '^\{"card":"[^"]+",' | sort -u) || e=''
  jq -c --arg e "$e" --args 'map(select(.card == null or (.card as $c | $e | contains("{\"card\":\"\($c)\",") | not))
    | select(.pushonly and (.sha | IN($ARGS.positional[])) | not) | {title, sha})' "${at[@]}" <<<"$r" || echo '[]'
}
