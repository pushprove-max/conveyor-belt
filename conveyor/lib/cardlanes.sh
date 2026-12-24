# SPDX-License-Identifier: Apache-2.0
# The lanes of the cap (`control lanes`, the Rules tab's Capacity set; docs/configuration.md): each card at once is a
# lane, a place on the belt, and a lane names the kinds of card it may start, in priority order (the first starts
# first); a lane that names none is open and starts every kind. The control record holds them as lanes (one array a
# lane, Card 1 first, of kind ids; [] is open; no key: every lane open, as before lanes) and laneLend (true: a lane none
# of whose kinds is queued starts the next card of any kind; false or none: it stays free for them). The one reader is
# the loop's pick (pick(), lib/pick.sh), and only at 2 or more cards at once: at 1 the one lane is open. Lanes past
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
# laneplan($lanes; $lend; $cap; $held; $queued): what the free lanes (1 to the cap, less the lanes $held) start now.
# An open lane starts any kind; a lane with kinds starts the first of its kinds that is queued ($queued: the kinds of
# the cards queued now), and with $lend, when none of its kinds is queued, any kind. {narrow: a free lane has kinds,
# take: the kinds some free lane starts, of: {kind: the lane it starts on}}: a lane that names the kind first, then an
# open lane, then one that lends, the lowest number first. With $queued null (not read yet) a lane with kinds starts
# nothing: the caller reads the queue when narrow, and asks again. With no lane free and a lane with kinds, narrow too:
# nothing starts (a card that lands keeps its lane, below the cap: lanestaken()).
# $all is LANEKINDS and $max LANESMAX, given to jq.
LANEPLAN='def laneplan($lanes; $lend; $cap; $held; $queued):
  (if $cap >= 2 then $lanes // [] else [] end) as $ls
  | [range(1; $cap + 1) | select(IN($held[]) | not) | . as $n | (if $n <= $max then $ls[$n - 1] // [] else [] end) as $k
      | if $k == [] then {n: $n, rank: 1, takes: $all}
        else ([$k[] | select(IN(($queued // [])[]))] | .[0]) as $top
          | if $top != null then {n: $n, rank: 0, takes: [$top]} elif $lend and $queued != null then {n: $n, rank: 2, takes: $all} else {n: $n, rank: 0, takes: []} end end] as $free
  | {narrow: (any($free[]; .rank != 1) or ($free == [] and any($ls[:([$cap, $max] | min)][]; . != []))),
     of: ([$all[] as $x | [$free[] | select(any(.takes[]; . == $x))] | min_by([.rank, .n]) | select(. != null) | {key: $x, value: .n}] | from_entries)}
  | .take = (.of | keys_unsorted);'
# The lanes the loop's cards hold (each card's picked line names its lane), as a json list. A card keeps its lane to its
# end: one that lands too, though offcap() (lib/run.sh) leaves it out of the count, as a landing that fails sends it
# back to work (caphold(), lib/cardland.sh) with that lane. A card with no lane holds none: one picked past the cap, or before lanes. Fails when the card records cannot be read.
lanestaken() { # <the loop's own cards in progress, "<pid> <card>" one a line>
  local p c r on=()
  while read -r p c; do
    [ -n "$c" ] && kill -0 "$p" 2>/dev/null || continue
    on+=("$c")
  done <<<"$1"
  [ ${#on[@]} != 0 ] || { echo '[]'; return 0; }
  r=$(turncards) || return 1
  jq -sc --args '[.[] | objects | select(.step == "picked" and (.card | IN($ARGS.positional[]))) | .lane | numbers] | unique' "${on[@]}" <<<"$r"
}
# Under the lock (pick()), in two passes. lanejq <control record> <held> null: the plan with the queue not read yet:
# while every free lane is open, its of is the lane of each kind (the first free lane), and narrow is false; with a free
# lane that has kinds, what that lane starts hangs on the queue, which pick() reads (its release limit first) with
# lanequeue. <held>: the lanes the loop's cards hold (lanestaken()). With <rest> (lanequeue()), the plan keeps it as
# its rest, for lanefirst(); nocards keeps the kinds left when both issues and cards are simulated.
lanejq() { # <control record> <held> <the kinds queued, a json list, or null> [<rest, a json list>] [<nocards, a json list>]
  jq -c --argjson d "$CAP0" --argjson h "$2" --argjson q "$3" --argjson r "${4:-null}" --argjson n "${5:-null}" --argjson all "$LANEKINDS" --argjson max "$LANESMAX" \
    "$LANEPLAN"'laneplan(.lanes; .laneLend == true; .cap // $d; $h; $q) | if $r == null then . else .rest = $r end | if $n == null then . else .nocards = $n end' <<<"$1"
}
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
# lanequeue <control record> <held> <open issues json> <retried or "">: the plan from the kinds of the cards queued
# now, on its first line, then the issues of upnext() in order as "<issue> <kind>" lines, which pick() reads again for
# its issues. The kinds queued are the main-red fix card's (redpick() asked to look only, REDPROBE), the ready cards'
# with no GitHub issue (testpick(), TCPROBE) and those issues', each read as pick() reads it: under ONLY (a run's
# --only) only what it names, and no main-red fix card. An urgent pick (turnpick(), lib/run.sh) takes only the issues
# it names (ONLY), but the kinds queued are those of the queue the loop's pick below the cap reads (LANEMODE, set only
# by that pick: its retried or ""; LANEONLY: the run's --only, "" for none): a lane lends itself to an urgent issue
# only while none of its own kinds is queued there. The pick's plan keeps the kinds queued, each by its candidate, and
# those lines (kinds, upkinds: planput(), lib/pickplan.sh), and its commit takes them, reading no queue again, less the
# kinds of the candidates the turn took on that plan (plankinds()); only the plan comes from the control record it is
# given. The plan's rest is the kinds queued of the candidates that are not the issues it prints (lanefirst()); its
# nocards excludes both those issues and the cards with no GitHub issue (ovlqa(), lib/pick.sh).
lanequeue() { # <control record> <held> <open issues json> <retried or "">
  local k u up m=$4 o=${ONLY:-} kf x r kn='' po=''
  if [ "${PICKPASS:-}" = commit ] && [ -n "$m" ] && [ -z "${LANEMODE+x}" ]; then up=$(planupretried) || return 1; k=$up$'\n' # (lib/pickplan.sh)
  elif [ "${PICKPASS:-}" = commit ] && [ -e "$GHPLAN/only" ]; then
    po=$(cat "$GHPLAN/only" 2>/dev/null)
    if [ "$m" = retried ]; then
      up=$(planupretried "$([ "$po" = "$o" ] || printf '%s' "$o")") || return 1
      if [ "${LANEMODE:-}" = retried ]; then k=$(planupretried "${LANEONLY:-}")$'\n' || return 1; else k=$(planget kinds) || return 1; fi
    elif [ "$po" != "$o" ]; then k=$(planget kinds) && up=$(planget upkinds) || return 1
      [ -z "$o" ] || up=$(jq -Rrn --argjson only "$o" 'inputs | select(. != "") | split(" ") | select((.[0] | tonumber) | IN($only[])) | join(" ")' <<<"$up") || return 1
    else k=$(planget kinds) && up=$(planget upkinds) || return 1; fi
  elif [ "${PICKPASS:-}" = commit ]; then k=$(planget kinds) && up=$(planget upkinds) || return 1; else
  kf='INDEX(.number) as $i | $u[] | "\(.) \($i[tostring] | cardkind($fu))"'
  u=$(upnext "$3" "$4" | jq -c 'map(.number)') || return 1
  up=$(jq -r --arg fu "$FOLLOWUP" --argjson u "$u" "$CARDKIND$kf" <<<"$3") || return 1
  k=$up$'\n' # "<candidate> <kind>" lines (plankinds(), lib/pickplan.sh)
  if [ -n "${LANEMODE+x}" ]; then
    m=$LANEMODE o=${LANEONLY:-}
    u=$(ONLY=$o upnext "$3" "$m" | jq -c 'map(.number)') && u=$(jq -r --arg fu "$FOLLOWUP" --argjson u "$u" "$CARDKIND$kf" <<<"$3") || return 1
    k+=$u$'\n'
  fi
  # A look that fails adds nothing, as a failed redpick() or testpick() leaves the queue to go on (pick()).
  if [ -z "$m" ] && [ -z "$o" ] && [ -s "${MAINRED:-}" ] && u=$(REDPROBE=1 redpick); then while read -r x; do [ -z "$x" ] || k+="- $x"$'\n'; done <<<"$u"; fi
  kn=${k#"$up"} # only candidates outside ovlqa's combined queue
  if [ -z "$m" ] && [ -s "${TACARDS:-}" ] && u=$(ONLY=$o TCPROBE=id testpick "$3"); then k+=$u$'\n'; fi
  planput kinds "$k" && planput upkinds "$up" || return 1; fi
  if [ -e "${GHPLAN:-}/only" ] && { [ "$po" != "$o" ] || [ "$m" = retried ]; } && [ -n "$up" ]; then r=$(plankinds "$(grep -vxF -f <(printf '%s\n' "$up") <<<"$k" || :)")
  else r=$(plankinds "${k#"$up"}"); fi # k's lines begin with the issues printed below (up)
  k=$(plankinds "$k")
  [ -z "$kn" ] || kn=$(plankinds "$kn")
  lanejq "$1" "$2" "$(jq -Rsc '[splits("\n") | select(. != "")] | unique' <<<"$k")" "$(jq -Rsc '[splits("\n") | select(. != "")] | unique' <<<"$r")" \
    "$(jq -Rsc '[splits("\n") | select(. != "")] | unique' <<<"$kn")" || return 1
  [ -z "$up" ] || printf '%s\n' "$up"
}
# unserved($c; $cap0; $max; $queued): the kinds of the cards queued ($queued: [{id, kind}]) that no lane of the control
# record $c takes, as [{kind, count, cards: their ids}], by kind: the lanes 1 to the cap ($cap0 when the record names
# none) as laneplan() reads them, with laneLend off. [] with laneLend on, an open lane among them, a cap under 2, or a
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
# The issues the picks take, of lanequeue()'s lines on the input (its plan, then "<issue> <kind>" lines): the first
# <count> (1 when empty), each as the turn's next pick() takes it on the plan the pick before it left: the first issue
# of the queue, not taken yet, whose kind a free lane starts (the plan's take). It holds that lane (the plan's of), and
# the next issue is read from the queue's start again on the plan made again (laneplan()) under <the control record>,
# with that lane held besides <held> and the kinds queued less that issue's: the plan's rest (the cards queued that
# are not these issues) with the kinds of the issues not taken. The same-file check (overlap(), lib/pick.sh) judges
# those. Bugs: each issue whose kind the first plan's take named was counted, so with one issue lane and one test lane
# free two plain issues filled a count of 2, and the turn's second pick started the `Flaky test:` issue after them on
# the test lane, unjudged; and the queue was read on past each issue taken, never from its start, so a `Flaky test:`
# issue ahead of a plain one, passed over while the free lanes took only issue, was not judged when the plain one's
# pick turned a lane to test, though the next pick started it.
lanefirst() { # <count> <control record> <held>
  local p
  read -r p || return 1
  jq -Rnr --argjson p "$p" --argjson c "${1:-1}" --argjson ctl "$2" --argjson h "$3" --argjson d "$CAP0" --argjson all "$LANEKINDS" --argjson max "$LANESMAX" \
    "$LANEPLAN"'[inputs | capture("^(?<n>[^ ]+) (?<k>[^ ]+)$")?] as $q
    | def next: . as $s | if ($s.took | length) >= $c then $s else
        (first(range($q | length) | select((IN($s.took[]) | not) and ($q[.].k | IN($s.plan.take[])))) // null) as $i
        | if $i == null then $s else
            ($s.took + [$i]) as $t | ($s.held + [$s.plan.of[$q[$i].k]]) as $hh
            | ((($p.rest // []) + [range($q | length) as $j | select($j | IN($t[]) | not) | $q[$j].k]) | unique) as $qk
            | {took: $t, held: $hh, plan: laneplan($ctl.lanes; $ctl.laneLend == true; $ctl.cap // $d; $hh; $qk)} | next end end;
      {plan: $p, held: $h, took: []} | next | .took[] | $q[.].n'
}
# The issues the same-file check judges with the lanes narrow (overlap(), lib/pick.sh): lanefirst() <count> of
# lanequeue()'s lines, from the live queue (upnext()) as the pick reads it, read once: lanequeue() gets that list
# (UPKEPT, UPKEY). Before them, on the first line, the plan (lanejq(): its take, the kinds a free lane starts), by
# which the check gives the cards with no GitHub issue their lanes. Keep the issue lines for that second pass.
# Nothing when the queue or the plan cannot be read.
# shellcheck disable=SC2034 # UPKEY is upnext()'s (lib/pick.sh)
laneovl() { # <control record> <held> <open issues json> <retried or ""> <count>
  local UPKEPT UPKEY p up
  UPKEPT=$(upnext "$3" "$4") || return 0
  upkey UPKEY "$3" "$4"
  lanequeue "$1" "$2" "$3" "$4" | {
    read -r p && jq -e '.take | arrays' <<<"$p" > /dev/null || exit 0
    up=$(cat) || exit 1
    jq -Rsc --argjson p "$p" '$p + {issues: .}' <<<"$up" || exit 1
    printf '%s\n' "$p" "$up" | lanefirst "$5" "$1" "$2"
  }
}
# The main-red fix cards the pick would start ahead of the queue (redpick(), lib/mainred.sh), for the Board's view of
# the lanes (the snapshot's queue.red): each entry of the main-red record with a case or a push block whose card is not
# picked yet, or was given back (no line of it in the card records or the ended list), as {title, sha: main's commit}, oldest first. []
# when the record or the records cannot be read. An entry with only a push block whose commit origin holds now
# (atorigin(), lib/push.sh: pushed by hand) is left out: redpick() drops it and starts no card.
redqueued() {
  local r e s at=()
  [ -s "${MAINRED:-}" ] && r=$(jq -c --slurpfile s <(turncards) "$REDTITLE"'[$s[].card] as $on
    | [.reds[]? | select((.cases // []) != [] or .push != null or .post != null) | select(.card == null or (.card | IN($on[]) | not))
      | {title: redtitle, sha, card, pushonly: ((.cases // []) == [] and .post == null)}]' "$MAINRED" 2>/dev/null) \
    || { echo '[]'; return 0; }
  while read -r s; do [ -z "$s" ] || ! atorigin "$s" || at+=("$s"); done < <(jq -r '.[] | select(.pushonly) | .sha' <<<"$r")
  e=$(endedrecs | grep -oE '^\{"card":"[^"]+",' | sort -u) || e=''
  jq -c --arg e "$e" --args 'map(select(.card == null or (.card as $c | $e | contains("{\"card\":\"\($c)\",") | not))
    | select(.pushonly and (.sha | IN($ARGS.positional[])) | not) | {title, sha})' "${at[@]}" <<<"$r" || echo '[]'
}
