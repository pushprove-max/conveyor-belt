# SPDX-License-Identifier: Apache-2.0
# How followups() (lib/followups.sh, which sources this file) files one review follow-up: a card with no GitHub issue,
# or an issue, for a group of findings of a card's last review.

# One follow-up of followups() (it reads that function's locals): the card or issue for the findings at <index>... of
# its lists (ff, fx and the others), all of group <group>: held (filed held), rl (released) or plain. One finding has its
# own title; more have "Review follow-ups of <parent>: <N> findings". The type label when one of them is no cleanup, the
# Cleanup: line when each is; the level label of the highest. One "## Done when" section with an item for each finding
# (F<n>: before it when there are more), as the Done-when check reads only the first section (DONEWHEN, lib/donewhen.sh). Each finding has a line in .fucards (the card, or
# #<issue>) and, with a why, in .outfiled, so unfile() withdraws each card and issue filed so far, once, when a later one fails.
# <from> is the line that names the parent's author (fromtext(), lib/paths.sh), or empty.
# shellcheck disable=SC2154 # ff, fx, ft, fz, fl, fb, fw, fr, fm, pn, pm, n, depth, nocard, more, fc, ofc and tcrel are followups()'s
fufile() { # <card> <issue json> <review file> <group> <from> <index>...
  local c=$1 j=$2 r=$3 grp=$4 from=$5 k i=0 lv=3 bug='' msk='' wy='' fre=0 frf='' hold='' kind mark fa title body out num id lines='' ia=--argjson; shift 5
  local sec='' w=findings them=them dw='' d
  for k; do
    i=$((i + 1)); sec+=$'\n\n'"### F$i"$'\n'"${fx[k]}"; [ "${fl[k]}" -ge "$lv" ] || lv=${fl[k]}; bug+=${fb[k]}; msk+=${fm[k]}; wy+=${fw[k]}
    # Its Done-when item (gh_write files no issue without one): a bug's asks for a test, a cleanup one's (no type label) for none.
    d="The finding's proof input no longer shows the problem, and a test runs that input."; [ -n "${fb[k]}" ] || d='The finding no longer holds, and the code does what it did before.'
    dw+=$'\n- '"$([ $# = 1 ] || echo "F$i: ")$d"
    [ -z "${fr[k]}" ] || { fre=$((fre + 1)); frf+="${frf:+; }F$i: ${ff[k]:0:200}"; } # each freed finding, as its ### F<i> of the body
  done
  [ $# != 1 ] || w=finding them=it; title="Review follow-ups of $pn: $# findings"; [ $# != 1 ] || title=$(futitle "${ft[$1]}")
  kind=${bug:+$TYPE} fa=${fz[$1]} mark=$(jq -r --argjson i "$lv" 'if $i == 3 and length < 4 then "" else .[[$i, length - 1] | min] end' <<<"$PRIOS")
  local ng=" The last review of that card said NO-GO." cl=''; [ -z "$wy" ] || ng='' # a follow-up of outside findings alone may follow a GO
  [ -n "$bug" ] || cl=$'\n\n'"Cleanup: the $w change$([ $# != 1 ] || echo s) no behaviour, so no test has to fail on main for $them. The change must keep what the code does: the review judges that it does."
  body="Follow-up to $pn (Conveyor card $c).$ng The card landed without a fix for the $w below. Fix $them in this issue.${wy:+" A finding with a Why line is one the judge of that card's review found real, but not caused by that card's change."}

## Findings$sec$cl${msk:+$'\n\n'"Conveyor masked the parts of the $w that the privacy check flags."}

## Done when$dw

Follow-up depth: $((depth + 1))$(fuattempts "$c" "$j" "$pn" "$pm")${from:+$'\n'$from}"
  [ "$grp" != held ] || hold=1
  # The standing yes of review-followup: the count of the findings it let through, and each of them (frf). Logged as
  # the engine's (standinglog engine): a finding's text can name a blocked card, and the Foreman's stop check reads no
  # engine row as an act on one.
  local sl="its finding names"; [ $# = 1 ] || sl="its $# findings name"; [ "$fre" = $# ] || sl="$fre of its $# findings name"
  sl="was not held: $sl only files of that card's change: $frf"
  if [ -n "$nocard" ]; then
    # It is filed once its parent's card has landed (landfile(), lib/cardland.sh); it names that card's id, as an issue waits on its parent's landed line (jq/upnext.jq).
    # It has the area label the follow-up issue has (fa), so an area set to Never build holds it too.
    # It starts held, each one: its parent has landed, so its Depends on: line no longer stops a pick, and followups()
    # releases it (tcrel) only once every follow-up is filed. Bug: a pick took it while a later one was filed, and that
    # filing's failure withdrew the others but left the picked one on the belt.
    num=$(tcadd "" "$title" "$body"$'\n'"Depends on: $c" held "Review follow-up of $pn" "$(jq -cn '$ARGS.positional' --args "$FOLLOWUP" ${kind:+"$kind"} ${mark:+"$mark"} ${fa:+"$fa"})" "$n") \
      || { unfile "$n" "$r"; echo "follow-up not filed (finding: ${ff[$1]:0:200}): its card could not be started"; return 1; }
    id=$num ia=--arg
  else
    out=$(gh_write issue create --title "$title" --label "$FOLLOWUP" ${kind:+--label "$kind"} ${mark:+--label "$mark"} ${fa:+--label "$fa"} "${more[@]}" --body "$body" 2>&1) && num=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1) && num=${num##*/} && [ -n "$num" ] \
      || { unfile "$n" "$r"; echo "follow-up not filed (finding: ${ff[$1]:0:200}): ${out:0:400}"; return 1; }
    nums+=("$num") id="#$num"
  fi
  # Its findings' lines, written at once: a write that fails leaves none, so the card or issue is withdrawn here.
  for k; do lines+="$id"$'\t'"${ff[k]}"$'\n'; done
  # shellcheck disable=SC2046 # the issue's number, one word, or none for a card
  printf '%s' "$lines" >> "$fc" || { [ -z "$nocard" ] || tcdrop "$num"; unfile "$n" "$r" $([ -n "$nocard" ] || echo "$num"); echo "follow-up $id filed, but the engine could not note its findings (finding: ${ff[$1]:0:200})"; return 1; }
  for k; do
    [ -z "${fw[k]}" ] || jq -cn --arg f "${ff[k]}" "$ia" i "$num" '{finding: $f, issue: $i}' >> "$ofc" \
      || { unfile "$n" "$r"; echo "follow-up $id filed, but the engine could not note it as an outside finding's (finding: ${ff[k]:0:200})"; return 1; }
  done
  if [ -n "$nocard" ]; then
    # The standing yes is logged once the card exists, so the line names its id. One that cannot be logged stays held,
    # as an issue is held below; a card of the held group stays held too. Each other one is released at the end.
    [ "$fre" = 0 ] || standinglog review-followup "card $id, a follow-up of $pn (card $c), $sl" engine >/dev/null 2>&1 || hold=1
    [ -n "$hold" ] || tcrel+=("$num")
    return 0
  fi
  [ "$fre" = 0 ] || standinglog review-followup "#$num, a follow-up of $pn (card $c), $sl" engine >/dev/null 2>&1 || hold=1
  [ -z "$hold" ] || out=$(locked control hold "$num" 2>&1 >/dev/null) \
    || { unfile "$n" "$r"; echo "a follow-up that changes a pipeline file could not be held (finding: ${ff[$1]:0:200}): ${out:0:400}"; return 1; }
  [ "$grp" != rl ] || out=$(CONVEYOR_RELEASEBY=follow-up locked control release "$num" 2>&1 >/dev/null) \
    || { unfile "$n" "$r"; echo "the follow-up of the finding that blocked the card could not be released (finding: ${ff[$1]:0:200}): ${out:0:400}"; return 1; }
}
# The end of followups() (it reads that function's n and nums): releases <card id>..., the follow-up cards with no
# GitHub issue that fufile() started held (tcrel) while the others were filed, at once (one lock, all or none:
# testcardact(), lib/testcardact.sh); the parent card's end wakes the loop. One that fails withdraws every follow-up filed.
furelease() { # <review file> [<card id>...]
  local r=$1 out=''; shift
  [ $# = 0 ] || { . "$HERE/lib/testcardact.sh" && out=$(testcardact release "$@" 2>&1 >/dev/null); } \
    || { unfile "$n" "$r" "${nums[@]}"; echo "follow-up cards filed, but they could not be released: ${out:0:400}"; return 1; }
}
