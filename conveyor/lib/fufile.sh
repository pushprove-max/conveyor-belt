# SPDX-License-Identifier: Apache-2.0
# How followups() (lib/followups.sh, which sources this file) files one review follow-up: a card with no GitHub issue,
# or an issue, for a group of findings of a card's last review. Also the follow-up depth of an issue and the filing at
# the depth cap.

# <issue json>: prints its follow-up depth: its body's "Follow-up depth: N" line; at least 1 with the pack's follow-up
# label; else 0. A primary slice of a split (splitfile(), lib/slices.sh) has the label and no depth line, and its body
# starts with the engine's slice header: it is at depth 0, so its P2 harm findings get follow-ups that hold its later
# slices, not the self-heals list (FULOW). Only a header at the body's first byte counts, so a body that quotes one
# later is no slice. Bug: each slice was at depth 1.
fudepth() {
  jq -r --arg fu "$FOLLOWUP" '(.body // "") as $b | [([$b | match("(?:^|\n)Follow-up depth: ([0-9]{1,3})[ \t\r]*(?=\n|$)") | .captures[0].string | tonumber][0] // 0),
    (if ((.labels // []) | any(.name == $fu)) and (($b | test("\\AFollow-up of #[0-9]+: slice [0-9]+ of [0-9]+\\. Conveyor card c[A-Za-z0-9-]+ ")
      and ($b | test("(?:^|\n)Follow-up depth:") | not)) | not) then 1 else 0 end)] | max' <<<"$1"
}
# <findings on stdin, one a line>: whether capheals() files one of them as its own card (capown(), lib/heals.sh).
capfiles() { local f; while IFS= read -r f; do [ -z "$f" ] || ! capown "$f" || return 0; done; return 1; }
# The harm findings on stdin, one a line, of a card at the follow-up depth cap, under the first area label of <issue json>: a P2 or P3
# on the self-heals list with FUCAP as its reason and effect harm, a P0 or P1 its own card (healscap(), lib/heals.sh). Issue 1670: they went to the declined list, where nothing builds them.
# The GitHub issues it filed (#<N> from healscap(); a card id, which is no number, is left out) go on a filed line of
# <card>, as followups() files them, so an issue that depends on <issue number> waits until they land (DEPS). Bug:
# the numbers were dropped, and nothing waited on them. The filed line is written only when all are filed (with no
# number too, with a finding of its own card: capown(), cardland() then gave the landed line filing, or one only
# about the commit), as it ends that filing; one that fails writes none, as landfail() (lib/cardland.sh) withdraws
# each it filed. A filed line that cannot be written ends the shell (record(), lib/records.sh). <asked> (askedfiled(),
# lib/decision.sh: the held issues the owner's FILE answers filed) goes on that line as asked, and gives it one too.
capheals() { # <card> <issue number> <issue json> [<asked json>]
  local f a o rc=0 own='' nums=() cm=(); a=$(jq -r --arg p "$AREA" '.labels // [] | map(.name | select(startswith($p))) | .[0] // empty' <<<"$3" 2>/dev/null) || a=''
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    ! commitonly "$f" || { cm+=("$f"); continue; } # only about the landed commit's message: logged on the filed line (commitonly), never filed
    ! capown "$f" || own=1
    o=$(healscap "$1" "$2" "$a" "$f") || rc=1
    # Each card filed, #<issue> or a card id, is noted in <card>.fucards at once, as followups() notes its own, so a stop
    # before the filed line leaves revivefiling() (lib/gonewt.sh) one to withdraw. Bug: it was in memory alone, and was lost.
    [ -z "$o" ] || printf '%s\t%s\n' "$o" "$f" >> "$CARDS/$1.fucards" || rc=1
    [[ ! $o =~ ^#([0-9]+)$ ]] || nums+=("${BASH_REMATCH[1]}")
    [ "$rc" = 0 ] || break
  done
  if [ "$rc" = 0 ] && { [ ${#nums[@]} != 0 ] || [ -n "$own" ] || [ ${#cm[@]} != 0 ] || [ "${4:-[]}" != '[]' ]; }; then
    record "$1" "$2" filed ok "$(jq -cn --argjson cm "$(jq -cn '$ARGS.positional' --args "${cm[@]}")" --argjson a "${4:-[]}" \
      '{followups: ($ARGS.positional | map(tonumber))} + (if $cm == [] then {} else {commitonly: $cm} end) + (if $a == [] then {} else {asked: $a} end)' --args "${nums[@]}")"
  fi
  [ "$rc" = 0 ] || { echo "conveyor: card $1: its findings at the follow-up depth cap could not be written to $SELFHEALS, or a P0 or P1 of them filed as its own card" >&2; return 1; }
}

# Before GitHub files a follow-up issue (fufile(); healsharmone(), lib/healsharmagain.sh, when healscap() sets FUPEND),
# or healsharmone() queues its card with no GitHub issue (tcput(), with card), a pending line `?<title>\t<finding>`
# (`~<title>\t<finding>` for a card) goes to <card>.fucards, synced to disk with its folder, so a stop or a power cut
# after the create and before its number or id is noted leaves unfile() (lib/followups.sh, fulost()) one to find and
# withdraw. Bugs: the number was noted only after the create returned, and a stop in between left the issue open and
# named nowhere; a card queued with rules.followupissues off had no pending line, and its noted line was not synced, so
# a power cut could keep the card queued and lose its line.
fupend() { local m='?'; [ -z "${4:-}" ] || m='~'; printf '%s%s\t%s\n' "$m" "${2//$'\t'/ }" "$3" >> "$1" && stdb sync "$1"; } # <fucards> <title> <finding> [card]
# A pending line of <review>.fucards, for unfile() (lib/followups.sh). A card's (with card): each card of the Tests
# page's record (TACARDS) that no card picked yet, of its <title> and a body that names the card (<card>.review), and
# that no line of the file names, is taken out of the record (tcdrop()); GitHub is not asked, as none of its issues was
# made. An issue's: each open follow-up issue GitHub made from it, by the same title and body, is closed (fushut()); one
# that a #<issue> line of the file names is that line's. Either way its <finding> goes to <review>.withdrawn. No such
# card nor issue: none was made. A
# <finding> that a card or #<issue> line of the file has was noted once made: that line is its, and nothing is looked
# up. Bugs: two follow-ups of one group (FUMAX each) have one title, so each pending line of the first matched the
# second issue, and all their findings went to .withdrawn under it; a card's pending line asked GitHub, so a GitHub
# that could not be read kept the filing open with no follow-up made. Fails when the record or the open issues cannot
# be read (asked once a call, kept in open), or one is not withdrawn.
# shellcheck disable=SC2154 # r and open are unfile()'s
fulost() { # <title> <finding> [card]
  local c=${r##*/} ks='' k rc=0
  F=$2 awk -F'\t' '!index("?~", substr($0, 1, 1)) && substr($0, length($1) + 2) == ENVIRON["F"] { f = 1 } END { exit !f }' "${r%.review}.fucards" && return 0
  if [ -n "${3:-}" ]; then
    [ ! -e "$TACARDS" ] || ks=$(jq -r --arg t "$1" --arg c "${c%.review}" 'def tr: gsub("\t"; " ") | gsub("^\\s+|\\s+$"; "");
      .cards[]? | select(.card == null and ((.title // "") | tr) == ($t | tr) and (.body // "" | test("card " + $c + "([^A-Za-z0-9-]|$)"))) | .id' "$TACARDS") || return 1
    for k in $ks; do
      grep -q "^$k"$'\t' "${r%.review}.fucards" || { tcdrop "$k" && printf '%s %s\n' "$k" "$2" >> "${r%.review}.withdrawn"; } || rc=1
    done
    # bug: with no card left to drop, an earlier tcdrop() whose sync failed was never retried, so a power cut could
    # bring the card back once the parent's blocked line was synced
    [ -n "$ks" ] || [ ! -e "$TACARDS" ] || stdb sync "$TACARDS" || rc=1
    return $rc
  fi
  { [ -n "$open" ] || open=$(timeout 60 gh issue list --state open --limit 500 --label "$FOLLOWUP" --json number,title,body 2>/dev/null); } && jq -e 'arrays' <<<"$open" >/dev/null 2>&1 \
    && ks=$(jq -r --arg t "$1" --arg c "${c%.review}" 'def tr: gsub("\t"; " ") | gsub("^\\s+|\\s+$"; "");
      .[] | select((.title | tr) == ($t | tr) and (.body // "" | test("card " + $c + "([^A-Za-z0-9-]|$)"))) | .number' <<<"$open") || { open=''; return 1; }
  for k in $ks; do
    grep -q "^#$k"$'\t' "${r%.review}.fucards" || { fushut "$k" && printf '#%s %s\n' "$k" "$2" >> "${r%.review}.withdrawn"; } || rc=1
  done
  return $rc
}

# One follow-up of followups() (it reads that function's locals): the card or issue for the findings at <index>... of
# its lists (ff, fx and the others), all of group <group>: held (filed held), rl (released) or plain. One finding has its
# own title; more have "Review follow-ups of <parent>: <N> findings". The type label when one of them is no cleanup, the
# Cleanup: line when each is; the level label of the highest. One "## Done when" section with an item for each finding
# (F<n>: before it when there are more), as the Done-when check reads only the first section (DONEWHEN, lib/donewhen.sh). Each finding has a line in .fucards (the card, or
# #<issue>) and, with a why, in .outfiled, so unfile() withdraws each card and issue filed so far, once, when a later one fails.
# <from> is the line that names the parent's author (fromtext(), lib/paths.sh), or empty. It adds the issue's number
# to nums, or the card's id to cids, which followups() prints for the filed line.
# shellcheck disable=SC2154 # ff, fx, ft, fz, fl, fb, fw, fr, fm, pn, pm, n, depth, nocard, more, fc, ofc, tcrel and cids are followups()'s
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
    # With FUNODEP set (a parent's whole-feature review: wrfile(), lib/whole.sh) it has no Depends on: line: the parts it
    # follows have landed, and its card, the parent's, is not done while the parent waits for this follow-up.
    local dep=$'\n'"Depends on: $c"; [ -z "${FUNODEP:-}" ] || dep=''
    num=$(tcadd "" "$title" "$body$dep" held "$(revlabel "$pn")" "$(jq -cn '$ARGS.positional' --args "$FOLLOWUP" ${kind:+"$kind"} ${mark:+"$mark"} ${fa:+"$fa"})" "$n") \
      || { unfile "$n" "$r"; echo "follow-up not filed (finding: ${ff[$1]:0:200}): its card could not be started"; return 1; }
    cids+=("$num") id=$num ia=--arg
  else
    for k; do fupend "$fc" "$title" "${ff[k]}" || { unfile "$n" "$r"; echo "follow-up not filed (finding: ${ff[$1]:0:200}): its pending line could not be written"; return 1; }; done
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
# The end of followups(): what it filed, as a JSON list for the filed line (landfile(), lib/cardland.sh): each of the
# <count> issue numbers (nums), then each follow-up card's id (cids: rules.followupissues off), as is. Bug: a
# follow-up card was left out, so the filed line said followups: [] though one was filed.
fulist() { # <count> <issue>... <card id>...
  local k=$1; shift
  jq -cn --argjson k "$k" '$ARGS.positional | (.[:$k] | map(tonumber)) + .[$k:]' --args "$@"
}
