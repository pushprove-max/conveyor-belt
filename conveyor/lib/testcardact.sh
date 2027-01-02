# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# What the owner does to a card with no GitHub issue before the loop picks it: `control hold <card id>...`, `control
# release <card id>...` and `shut <card id>`. The card is an entry of $TACARDS (testcard(), lib/testaction.sh), and the
# pick (testpick()) reads that record under the lock of it: a card held here is passed over by the pick that comes
# after, and a card shut here is not there for it to take. Also the Board's answer to a card with no GitHub issue that
# waits for the owner's yes (cardyes()), and the owner's decision on a card with no GitHub issue (carddecide()). Sourced by commands/control.sh, commands/shut.sh and commands/testaction.sh,
# after lib/testaction.sh; on use by fufile() (lib/fufile.sh) and answerkeep() (lib/decision.sh: tcanswer()).
# One lock, one write, all or nothing: with any card id of the list not fit for the action, nothing changes. A card id
# names an entry by its id or by its card. hold: an entry that waits to be picked; release: an entry that is held; shut:
# an entry that waits to be picked, which is taken off the record, and its list entries given back to their list
# (healsfree(), lib/followups.sh). An entry waits to be picked when it has no card yet (card null), or when its card was
# given back (`retry <card id>`, or the loop's own retry of a card blocked the first time, testpick()): its card has no
# line in the card records or the ended list, its lines being in the retried file, and the pick takes the entry again
# (bug #1863: such a card could be neither held nor shut). Exit 2 and a line
# that names the card id, or exit 3 and no line (shut: the card is of another kind, which shut() reads), when one is not
# fit; 2 too for a shut of a part of a split issue (slices.sh) that is open, which still waits for it, or whose state
# GitHub did not give (a part of a closed issue is shut); 1 when the record could
# not be locked or written, or the card records not read. The line also says how a blocked main-red fix card is stopped, as control() did for any card id of issue 0.
tcrefuse() { # <hold | release | shut> <card id>
  echo "conveyor: $2 is not $([ "$1" = hold ] && echo "a card with no GitHub issue that is waiting to be picked" || echo "a held card with no GitHub issue") (a blocked main-red fix card is given back with \`conveyor.sh retry <card id>\` or closed with \`conveyor.sh shut <card id>\`); nothing changed" >&2
}
# Present [title, body] sha256 (ovlsum()) for each named covered entry being released.
tcovlsums() { # <ids json> <cards json>
  local item cid csum out='{}'
  while IFS= read -r item; do
    [ -n "$item" ] || continue
    cid=$(jq -r .id <<<"$item") && csum=$(ovlsum <<<"$item") \
      && out=$(jq -c --arg k "$cid" --arg s "$csum" '.[$k] = $s' <<<"$out") \
      || { echo "conveyor: the current text of card ${cid:-?} could not be hashed; nothing changed" >&2; return 1; }
  done < <(jq -c --argjson ids "$1" '.[] | select(((.id | IN($ids[])) or (.card | IN($ids[]))) and .covered != null)' <<<"$2")
  printf '%s\n' "$out"
}
testcardact() { # <hold | filedhold | release | shut> <card id>...
  local act=$1 lock rec ids bad x n st eid given='[]' again='[]' ov='{}'; shift
  ids=$(jq -cn '$ARGS.positional' --args "$@")
  if [ ! -s "$TACARDS" ]; then
    [ "$act" != shut ] || return 3
    tcrefuse "$act" "$1"; return 2
  fi
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the Tests page's cards could not be locked; nothing changed" >&2; return 1; }
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || rec='[]'
  # The entries' cards given back: no line of the card in the card records or the ended list, as testpick() reads them.
  # Read under this lock, which a pick holds too: no card of an entry starts meanwhile.
  if [ "$act" != release ]; then
    { x=$(stdb ask issue cards 0 && echo && endedrecs) && given=$(printf '%s\n%s\n' "$rec" "$x" | jq -Rcn 'input | fromjson as $r
      | ([inputs | fromjson? | objects | .card | strings] | INDEX(.)) as $h | [$r[] | .card | strings | select($h[.] == null)]'); } \
      || { exec {lock}>&-; echo "conveyor: the card records could not be read; nothing changed" >&2; return 1; }
  fi
  bad=$(jq -r --arg a "$act" --argjson ids "$ids" --argjson g "$given" '. as $r | first($ids[] | select(. as $c | any($r[]; (.id == $c or .card == $c)
    and (if $a == "release" then .held == true else .card == null or (.card | IN($g[])) end)) | not)) // empty' <<<"$rec")
  if [ -n "$bad" ]; then
    exec {lock}>&-
    [ "$act" != shut ] || return 3
    tcrefuse "$act" "$bad"; return 2
  fi
  # Each card id's entry id, {"<card id>": "<entry id>"}: the split line, the entry's parent and the list entries a
  # card holds (healsids(), read after the entry is gone) name the entry by its id, not by the card a later pick gave it.
  eid=$(jq -c --argjson ids "$ids" '. as $r | [$ids[] as $c | {($c): (first($r[] | select(.id == $c or .card == $c)) | .id)}] | add // {}' <<<"$rec") \
    || { exec {lock}>&-; echo "conveyor: the record of the Tests page's cards could not be read; nothing changed" >&2; return 1; }
  if [ "$act" = shut ]; then
    # Each card id's split issue, "<card id> <issue>" a line: the last split line that names its entry id, else, for a
    # part that splitcards() (lib/slices.sh) saved before splitcheck() wrote the split line, the entry's own parent.
    # The record is read from a file: as one argument, a big record is over the system's argument limit (#1809).
    bad=$(stdb ask lines cards | jq -rs --argjson ids "$ids" --argjson eid "$eid" --slurpfile rec <(printf '%s' "$rec") 'map(select(.step == "split")) as $s | $ids[] as $c | $eid[$c] as $e
      | ([$s[] | select(any((.split.cards // [])[]; . == $e)) | .issue] | last)
        // first($rec[0][] | select(.id == $e and ((.label // "") | startswith("Split part of #"))) | .parent) // empty | "\($c) \(.)"') \
      || { exec {lock}>&-; echo "conveyor: the card records could not be read; nothing changed" >&2; return 1; }
    # A part of a split whose issue is closed (an orphaned part: its issue closed by another route, as a split again
    # into new issues) has no issue that waits for it, so it is shut. A part of an open issue, or of one whose state
    # GitHub did not give, is refused.
    while read -r x n; do
      [ -n "$n" ] || continue
      st=$(gh_run --timeout 20 issue view "$n" --json state 2>/dev/null </dev/null | jq -r '.state // ""' 2>/dev/null) || st=''
      [ "$st" != CLOSED ] || continue
      exec {lock}>&-
      if [ "$st" = OPEN ]; then echo "conveyor: $x is a part of the split of issue #$n, which waits for it; hold it with \`control hold $x\`, or close #$n by hand first; nothing changed" >&2
      else echo "conveyor: $x is a part of the split of issue #$n, and whether #$n is still open could not be read from GitHub; try again, or hold it with \`control hold $x\`; nothing changed" >&2; fi
      return 2
    done <<<"$bad"
  fi
  again=$(jq -c --argjson ids "$ids" --argjson g "$given" '[$ids[] as $c | select(any(.[]; (.id == $c or .card == $c) and (.card | IN($g[])))) | $c]' <<<"$rec") || again='[]'
  # An entry an engine before the foreman mark (tcput()) wrote has no foreman key: it gets one here, before held goes,
  # only when it is held and carries a repair title (TAREDTITLE, lib/testaction.sh), so an owner's Optimize card held
  # before the upgrade is never marked as a Foreman repair, while a Foreman's repair of main queued before the upgrade
  # and released after it still is (redfix.sh redtacard(), pick.sh redtests()).
  # An entry hold holds anew gets reheld, which a release takes away with held: askheldgone() (lib/needsask.sh) reads
  # it, so a Needs-you item's old Release it does not release a hold set after the card was filed held (a card's
  # release has no HOLDLOG line). It is a mark, not a time: a clock set back would date a new hold before the item.
  # One held already keeps its reheld, or none. A release takes away filedheld too (tcput(), lib/testaction.sh): the
  # hold the card was filed with is gone. Each hold, of a card held already too, stamps heldat (clock()): the time of the
  # owner's last hold of the card, which the Foreman's released-but-held check (pylib/foreman/relheld.py) takes as its
  # own hold, not its issue's, when it is at or after the issue's release; a release takes it away with held.
  [ "$act" != release ] || ov=$(tcovlsums "$ids" "$rec") || { exec {lock}>&-; return 1; }
  x=''; [ "$act" != hold ] || x=$(clock) || { exec {lock}>&-; echo "conveyor: the clock could not be read; nothing changed" >&2; return 1; }
  jq -c --argjson ids "$ids" --arg a "$act" --argjson g "$given" --arg t "$x" --argjson ov "$ov" "$TAREDTITLE"' def named: (.id | IN($ids[])) or (.card | IN($ids[]));
    def mark: if has("foreman") then . else .foreman = (.held == true and redtitle) end;
    {cards: (if $a == "shut" then map(select((named and (.card == null or (.card | IN($g[])))) | not))
      else map(if named then mark | (if $a == "filedhold" then
          (if .held then . else .held = true | .filedheld = true end)
        elif $a != "hold" then
          (if .covered then .ovlBuild = $ov[.id] | del(.covered) else . end) | del(.held, .reheld, .filedheld, .heldat)
        elif .held == true then .heldat = $t
        else .held = true | .reheld = true | .heldat = $t end)
        else . end) end)}' <<<"$rec" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" \
    || { rm -f "$TACARDS.new"; exec {lock}>&-; echo "conveyor: the record of the Tests page's cards could not be written; nothing changed" >&2; return 1; }
  exec {lock}>&-
  for x; do
    # A card shut before it lands gives the list entries it holds back to their list (healsfree(), lib/followups.sh), as shut() does.
    [ "$act" != shut ] || healsfree "$(jq -r --arg x "$x" '.[$x]' <<<"$eid")" 0 || echo "conveyor: card $x was shut, but the list entries it holds could not be given back to their list" >&2
    case $act in
      hold) echo "conveyor: card $x is held: it is not picked until \`control release $x\`" ;;
      release) echo "conveyor: card $x is released: it is picked in its turn" ;;
      shut) if jq -e --arg x "$x" 'any(.[]; . == $x)' <<<"$again" > /dev/null; then echo "conveyor: card $x was shut while it waited to be picked again; it is taken off the record and never picked"
        else echo "conveyor: card $x was shut before it was picked; it is taken off the record and never picked"; fi ;;
    esac
  done
}
# The owner's `control release <issue>` of the umbrella of a split into cards with no GitHub issue, once control()
# (lib/control.sh) saved the release on the issue, which stays held as the umbrella: each part of the split (an entry
# labelled "Split part of #<issue>" with that parent, as splitcards() makes them) held by the hold it
# was made with (filedheld: the issue was held then) loses that hold (testcardact()), so it is picked in its turn. One
# line a part on stderr: each part released, and each part that stays held for another reason: a wait on the cards
# its `Depends on:` lines name that are not done (by testpick()'s reading: TALANDED, TADEPLANDED, lib/paths.sh), a
# hold of its own (`control hold <card id>`), its card's block for your yes to a visible change, or its card's block on
# a sibling shut without landing (waitsOn, partshut(), lib/partwait.sh: bug, such a part had no line); that line gives
# no id to shut, as the part's entry id can name an older card of it. A part held by the
# issue's hold that also waits loses that hold, as the pick takes it once the cards it waits on are done. With no such
# part, one line says so. The record and the lines go to jq on its input and in files: Linux refuses an argument of
# 128 KiB or more. Bug: the parts kept the issue's hold, and the release of the issue stopped at the umbrella, so the
# loop went idle.
umbrellaparts() { # <issue>...
  local rec ls off x t id n w ids=() out=()
  rec=$(p_read_tacards "$TACARDS") \
    || { echo "conveyor: the record of the Tests page's cards could not be read, so the held parts of #$* were not released; run the release again" >&2; return 1; }
  # names: the owner's yes stop (YES, yesforms(), lib/records.sh), which a `control release` from the shell has not read yet.
  names && [ -n "${YES:-}" ] && ls=$(stdb ask issue cards 0 && echo && endedrecs) \
    || { echo "conveyor: the pack or the card records could not be read, so the held parts of #$* were not released; run the release again" >&2; return 1; }
  off=$(offlanded <<<"$ls") || off='' # the landings off main, as testpick() reads them: main unread, each landed line is done
  # Fields split by a unit separator, not a tab: read joins tabs in a row, so an empty field would shift the next.
  x=$(printf '%s\n%s\n' "$rec" "$ls" | jq -Rrn --rawfile off <(printf '%s' "$off") --arg yes "$YES" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" \
    "$DEPS$TALANDED$TADEPLANDED"'input | fromjson as $r | [inputs | fromjson? | objects] as $l
    | talanded($l; $off) as $landed | taentlanded($l; $landed) as $entrylanded
    | def ended($k): [$l[] | select(.card == $k and (.step | IN("landed", "closed", "blocked")))] | last;
    $ARGS.positional[] | tonumber as $n | [$r[] | select(.parent == $n and .label == "Split part of #\($n)")
      | ([.body = (.body // "") + "\n" + (.pdeps // "") | carddeps[] | select(tadeplanded($r; $landed; $entrylanded) | not)] | join(", ")) as $w
      | (if (.card | type) == "string" then ended(.card) else null end) as $end
      | if .held == true and .filedheld == true then "\(if $w == "" then "rel" else "relwait" end)\u001f\(.id)\u001f\($n)\u001f\($w)"
        elif .held == true then "own\u001f\(.id)\u001f\($n)\u001f"
        elif $end != null and $end.step == "blocked" and (($end.reason | strings) // "" | startswith($yes))
        then "yes\u001f\(.id)\u001f\($n)\u001f\(.card)"
        elif $end != null and $w != "" and $end.step == "blocked" and ($end.waitsOn | type) == "string" and ($end.waitsOn | tadeplanded($r; $landed; $entrylanded) | not)
        then "shut\u001f\(.id)\u001f\($n)\u001f\($end.waitsOn)"
        elif (.card == null or ($end != null and $end.step == "blocked" and ($end.waitsOn | type) == "string")) and $w != "" then "wait\u001f\(.id)\u001f\($n)\u001f\($w)" else empty end] as $p
      | if $p == [] then "none\u001f\u001f\($n)\u001f" else $p[] end' --args "$@") \
    || { echo "conveyor: the parts of #$* could not be read, so none was released; run the release again" >&2; return 1; }
  while IFS=$'\x1f' read -r t id n w; do
    case $t in
      rel) ids+=("$id"); out+=("conveyor: card $id, a part of #$n, is released: it is picked in its turn") ;;
      relwait) ids+=("$id"); out+=("conveyor: card $id, a part of #$n, is released from the hold of #$n but stays held: it waits on card $w, which has not landed; it is picked in its turn once that card lands") ;;
      wait) out+=("conveyor: card $id, a part of #$n, stays held: it waits on card $w, which has not landed; it is picked in its turn once that card lands") ;;
      own) out+=("conveyor: card $id, a part of #$n, stays held: it has a hold of its own; release it with \`conveyor.sh control release $id\`") ;;
      shut) out+=("conveyor: card $id, a part of #$n, stays blocked: it waits on card $w, which was shut without landing; retry that card with \`conveyor.sh retry $w\`, or shut this part") ;;
      yes) out+=("conveyor: card $id, a part of #$n, stays held: its card $w waits for your yes to a visible change; answer it in Needs you on the Board") ;;
      none) out+=("conveyor: #$n is the umbrella of a split: none of its parts is held by its hold, so no part was released") ;;
    esac
  done <<<"$x"
  [ ${#ids[@]} = 0 ] || testcardact release "${ids[@]}" >/dev/null || return 1
  printf '%s\n' "${out[@]}" >&2
}
# `conveyor.sh cardyes <card id> <line>`: the Board's Approve or Decline of a card with no GitHub issue that waits for
# the owner's yes to a visible change (YES) or to a lint policy change (LINTYES, cardready(), lib/cardland.sh; its yes
# is the same approval line, lintyes(), lib/lint.sh) (control_script(), dashboard_server_control.py). The line, `Visible change
# approved: ...` or `Visible change declined: ...`, goes on the record that stands in for the card's issue
# (cardissueof(), lib/card.sh), as the Board adds it to an issue, so the card's next card reads it there: at the end of
# the body of the entry of TACARDS whose card it is (testcardissue(), lib/testaction.sh), after a blank line; for a
# main-red fix card, on its entry of MAINRED (yes, which redissue(), lib/redfix.sh, adds to its body); for a land-branch
# card not given back yet, which has no entry, on the entry it joins now (branchjoin(), lib/lane.sh), which `retry`
# then picks it again by (branchback()). Under the records' lock, which retry() and shut() give back or close a card
# under: the card's last closing line must still be its block for the owner's yes, so a card given back, shut or landed
# since the Board read it changes nothing. Each record's own lock is taken after it, as pick() and retry() take them.
# One line alone. Exit 2 when the card does not wait for the yes, or the line is not of that form; 1 when a record
# could not be read, locked or written. Nothing changes then.
cardyes() { # <card id> <line>
  [ $# = 2 ] && [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]] && [[ $2 =~ ^Visible\ change\ (approved|declined):\ [^[:cntrl:]]+$ ]] \
    || { echo "usage: conveyor.sh cardyes <card id> <Visible change approved: ... | Visible change declined: ...>" >&2; return 2; }
  locked cardyeson "$1" "$2"
}
cardyeson() { # <card id> <line>, under the records' lock (cardyes())
  local l br tip k kt kp moved='' lock='' rec BACKID=''
  l=$(stdb ask card "$1") || { echo "conveyor: the card records could not be read; nothing changed" >&2; return 1; }
  jq -se --arg y "$YES" --arg ly "$LINTYES" '(map(select(.step == "picked")) | first | .issue == 0)
    and (map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | last | .step == "blocked" and (.reason | strings | startswith($y) or startswith($ly)))' <<<"$l" >/dev/null \
    || { echo "conveyor: card $1 is no card with no GitHub issue that waits for your yes to a visible change or a lint policy change; nothing changed" >&2; return 2; }
  if jq -e --arg c "$1" 'any(.reds[]?; .card == $c)' "$MAINRED" >/dev/null 2>&1; then
    { exec {lock}>>"$MAINRED.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the main-is-red record could not be locked; nothing changed" >&2; return 1; }
    rec=$(jq -ce '.reds | arrays' "$MAINRED" 2>/dev/null) \
      && jq -c --arg c "$1" --arg l "$2" '{reds: map(if .card == $c then .yes = ((.yes // []) + [$l]) else . end)}' <<<"$rec" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED" \
      || { rm -f "$MAINRED.new"; exec {lock}>&-; echo "conveyor: the main-is-red record could not be written; nothing changed" >&2; return 1; }
    exec {lock}>&-
  else
    if ! jq -e --arg c "$1" 'any(.cards[]?; .card == $c)' "$TACARDS" >/dev/null 2>&1; then
      cardjoin "$1" "$l" "$([[ $2 != "Visible change declined: "* ]] || echo declined)" || return
    elif [[ $2 != "Visible change declined: "* ]]; then
      # An entry "Branch: <branch>" (an older engine's Approve made it) whose kept patch stays: `retry` gives it the
      # body of the tip that patch was made from (branchback()), so Approve refuses a tip that cannot be read, as with
      # no entry; else the yes would stay on the entry through a `retry --fresh` of another tip. A decline is saved.
      br=$(pickedbranch "$l"); k=$(keptof "$l")
      if [ -n "$br" ] && keptpatch "$1" "$k" && branchentry "$1" "$br"; then
        tip=$(branchtip "$br") || tip=''
        branchkepttip "$1" "$l" "$tip" >/dev/null || return 1
      fi
    fi
    { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" && rec=$(jq -ce '.cards | arrays' "$TACARDS") \
      && jq -c --arg c "$1" --arg l "$2" '{cards: map(if .card == $c then .body = ((.body // "" | sub("\n+\\z"; "")) + "\n\n" + $l + "\n") else . end)}' <<<"$rec" > "$TACARDS.new" \
      && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; [ -z "$lock" ] || exec {lock}>&-; [ -z "$BACKID" ] || branchdrop "$BACKID"
        [ -z "$moved" ] || mv "$moved" "$ST/$k/"
        echo "conveyor: the record of the cards with no GitHub issue could not be written; nothing changed" >&2; return 1; }
    exec {lock}>&-
  fi
  echo "conveyor: card $1: ${2%%:*} is on its card"
}
# The entry of TACARDS that land-branch card <card> of issue 0, not given back yet, joins (branchjoin(), lib/lane.sh), so
# the owner's line on it (cardyes()'s yes, carddecide()'s decision) has a body to go on, and `retry` picks the card
# again by that entry (branchback()). The patch its block kept, which `retry` gives the next card, gives the entry's
# area, and the tip it was picked at its body (branchkepttip()); with none, `retry` keeps the branch's tip as the patch.
# A decline of a card whose kept tip cannot be read (branchkepttip() refuses: Approve does too) is not
# refused, as the Board shuts the card after it: the kept patch moves to a dated folder under kept-dropped, and the
# entry takes the branch's tip now, so if the card is given back after all, `retry` makes its patch from the same tip
# as its body. A decision on such a card (carddecide()) is not refused either: the entry takes the branch's tip now and
# the kept patch stays, so a plain `retry` still refuses the card (branchback()), and `retry --fresh` lands that tip with
# the decision kept; with the branch gone, it says to put the branch back first, as branchback() refuses --fresh till then. Bug: decide refused a blocked card picked by an older engine, which `retry --fresh` still takes.
# Sets its caller's k, moved (the patch moved, or '') and BACKID (branchjoin()). Exit 2 and a line for a
# card with no branch; 1 when the entry could not be made, the patch moved back.
cardjoin() { # <card id> <its lines> <"declined", "decided" or "" (Approve)>
  local br tip kt kp
  br=$(pickedbranch "$2")
  [ -n "$br" ] || { echo "conveyor: card $1 has no record that stands in for its issue; nothing changed" >&2; return 2; }
  k=$(keptof "$2")
  tip=$(branchtip "$br") || tip=''
  if keptpatch "$1" "$k"; then
    if [ -z "$3" ]; then tip=$(branchkepttip "$1" "$2" "$tip") || return 1
    elif kt=$(branchkepttip "$1" "$2" "$tip" 2>/dev/null); then tip=$kt
    elif [ "$3" = decided ]; then
      # With the branch gone, branchback() refuses `retry --fresh` too, until the branch is back.
      echo "conveyor: the tip the kept patch of card $1 was made from cannot be read, so its entry takes the tip of branch $br now$([ -n "$tip" ] || echo ' (none: the branch is gone)') and keeps the patch: a plain \`retry $1\` refuses it$([ -n "$tip" ] && echo ", and \`retry $1 --fresh\` lands the branch's tip" || echo "; put the branch back, then \`retry $1 --fresh\` lands its tip") with the decision" >&2
    else
      moved=$ST/kept-dropped/$(date -u +%Y%m%dT%H%M%SZ)-$1
      mkdir -p "$moved" && mv "$ST/$k/$1.patch" "$moved/" \
        || { echo "conveyor: the kept patch of card $1 could not be moved to $moved; nothing changed" >&2; return 1; }
      moved=$moved/$1.patch; echo "conveyor: the tip the kept patch of card $1 was made from cannot be read, so its kept patch is moved to $moved" >&2
    fi
  fi
  kp=${k:+$ST/$k/$1.patch}; [ -z "$moved" ] || kp=''
  branchjoin "$1" "$2" "$br" "$tip" "$kp" || { [ -z "$moved" ] || mv "$moved" "$ST/$k/"; return 1; }
}
# `conveyor.sh decide <card id> <decision>` (#1969): the owner's decision on what a review follow-up (an entry of
# TACARDS of the kind followup, cardkind() of lib/cardlanes.sh: the follow-up label of fufile(), lib/fufile.sh, and no
# split part) blocked on, which the Foreman records for it. It goes at the
# end of the entry's body, the card's stand-in issue (testcardissue(), lib/testaction.sh), under a heading that names
# its time, the first one after DECIDENOTE, so its next card (`retry <card id> [--fresh]`, or its first pick) is built
# and reviewed with it. Each line of the decision is quoted (`> `), so no reader of the body takes the owner's text for
# a marker or a heading of its own (cardkind()'s `Release fix:`, DEPS's `Depends on:`, a `## Done when` or DECIDEHEAD
# line), and the card keeps its kind and scope after a decision. Bug: the Foreman could write the decision only into the parent issue, which a follow-up never
# reads, and the card built from its finding alone. Runs on a follow-up not picked yet, given back, blocked or shut by
# the owner; refused, naming its state (tcfixed(), lib/partwait.sh), for one in flight, landed or closed as already done,
# its entry trimmed from TACARDS after it landed (tcput(), lib/testaction.sh) among them.
# Also on a split part with no GitHub issue (#2108: kind issue, labelled "Split part of #<n>", with a parent, as
# splitcards() files it), whose first decision follows DECIDEPART, as it has no Findings section: bug, a
# part blocked on the owner's question could only be given back with no answer. Also on a release notes card (#2146: kind
# issue, labelled "Release notes", no parent, as release-prep of an older engine filed it), whose first decision
# follows DECIDENOTES: bug, a notes card blocked on the owner's question was retried with no answer, and blocked again.
# Also on any other card with no GitHub issue, of any kind (a Tests page or suite plan card among them), whose first
# decision follows DECIDECARD: bug, decide refused such a card by its kind, so a card blocked on the owner's question
# could only be given back with no answer. A main-red fix card keeps it on its entry of MAINRED (carddecidered()); a
# land-branch card not given back yet, which has no entry, on the entry it joins now (cardjoin()), whose body `retry`
# makes again with the decisions kept (branchrebody(), lib/lane.sh). A card of a GitHub issue keeps it in that issue's
# body (carddecideissue()). An id that names no card is refused as no card id.
# A card with no GitHub issue: under the records' lock (carddecideno()), as partamend() is, and TACARDS.lock from the
# read of the entry to its write, so no card picks it in between. Exit 2 and a line when refused; 1 when a record does not read or is not written. Nothing changes then.
DECIDENOTE='Scope: the Findings section above is the review finding, as it was filed. Each decision below is the owner'"'"'s, recorded after it at the time its heading names; where a decision and a finding differ, do what the decision says.'
DECIDEPART='Scope: the text above is the split part, as it was made. Each decision below is the owner'"'"'s, recorded after it at the time its heading names; where a decision and that text differ, do what the decision says.'
DECIDENOTES='Scope: the text above is the release notes card, as release-prep made it. Each decision below is the owner'"'"'s, recorded after it at the time its heading names; where a decision and that text differ, do what the decision says.'
DECIDEONLY='a decision is kept only for a card that is blocked, shut or not picked yet'
# DECIDECARD and DECIDEJQ are in lib/lane.sh, as the brief of a GitHub issue's card reads them too (saidbody()).
carddecide() { # <card id> <decision>
  [ $# = 2 ] && [[ -n ${2//[[:space:]]/} ]] || { echo "usage: conveyor.sh decide <card id> <decision>" >&2; return 2; }
  [[ $1 =~ $CARDIDRE ]] || { echo "conveyor: $(printf '%q' "$1") is no card id; nothing changed" >&2; return 2; }
  carddecidekeep "$1" "$2"
}
# The write of carddecide(), and of foremandecide() (lib/foremanfirst.sh), which gives the decision's <time>: the same
# decision of the same time written again adds no second copy (decidedonce(), lib/lane.sh) and does what an earlier
# write did not get to, as the released text of an issue. With no <time>, it is the clock's.
carddecidekeep() { # <card id> <decision> [<time>]
  if [[ $1 =~ -0$ ]]; then locked carddecideno "$@"; else carddecideissue "$@"; fi
}
carddecideno() { # <card id of a card with no GitHub issue> <decision> [<time>], under the records' lock (carddecidekeep())
  local lock rc=0 rec l why k='' moved='' BACKID=''
  # A main-red fix card: its entry of MAINRED stands in for its issue (redissue(), lib/redfix.sh).
  if jq -e --arg c "$1" 'any(.reds[]?; .card == $c)' "$MAINRED" >/dev/null 2>&1; then carddecidered "$@"; return; fi
  mkdir -p "$TESTACTS" 2>/dev/null
  if [ ! -e "$TACARDS" ]; then rec='[]'; else rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be read; nothing changed" >&2; return 1; }; fi
  # A land-branch card not given back yet has no entry: it joins one (cardjoin()), which is taken off again
  # (branchdrop(), lib/lane.sh) when the decision is not kept. Its lines are those of the ended list too (cardall()), as
  # retry() reads them: bug, a shut card whose lines the archive moved there had no branch, and decide refused it.
  if [ "$(tcentry "$1" "$rec")" = null ]; then
    l=$(cardall "$1") || { echo "conveyor: the card records could not be read; nothing changed" >&2; return 1; }
    if jq -se 'map(select(.step == "picked")) | first | .issue == 0 and (.branch | type) == "string" and .branch != ""' <<<"$l" >/dev/null 2>&1; then
      why=$(tcfixed "$1" "$l") || { echo "conveyor: the lines of card $1 could not be read; nothing changed" >&2; return 1; }
      [ -z "$why" ] || { echo "conveyor: card $1 $why; $DECIDEONLY; nothing changed" >&2; return 2; }
      cardjoin "$1" "$l" decided || return
    fi
  fi
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" \
    || { [ -z "$BACKID" ] || branchdrop "$BACKID"; echo "conveyor: the record of the cards with no GitHub issue could not be locked; nothing changed" >&2; return 1; }
  carddecideon "$@" || rc=$?
  exec {lock}>&-
  [ "$rc" = 0 ] || [ -z "$BACKID" ] || branchdrop "$BACKID"
  return $rc
}
# The decision on a main-red fix card, on its entry of MAINRED (decided, which redissue() ends the body with), under
# that record's lock, as cardyes() puts a yes there. Refused, naming its state (tcfixed()), for a card in flight, landed
# or closed as already done.
carddecidered() { # <card id> <decision> [<time>], under the records' lock (carddecide())
  local why at
  why=$(tcfixed "$1") || { echo "conveyor: the lines of card $1 could not be read; nothing changed" >&2; return 1; }
  [ -z "$why" ] || { echo "conveyor: card $1 $why; $DECIDEONLY; nothing changed" >&2; return 2; }
  at=${3:-$(clock)}
  reddecide "$1" "$at" "$2" || return 1
  decidesaid "$1" "$at"
}
decideinflight() { # <card>: 0 when ACCEPT_UNMET=1 and the card is currently in flight
  [ -n "${ACCEPT_UNMET:-}" ] && [[ $(ACCEPT_UNMET='' tcfixed "$1" 2>/dev/null) == 'is in flight'* ]]
}
decidesaid() { # <card> <time>
  if decideinflight "$1"; then echo "conveyor: card $1 keeps the owner's decision of $2: it holds from the next Done-when check"
  elif [ -n "${ACCEPT_UNMET:-}" ]; then echo "conveyor: card $1 keeps the owner's decision of $2: give a blocked card back with \`conveyor.sh retry $1\`"
  else echo "conveyor: card $1 keeps the owner's decision of $2: its next card is built and reviewed with it (give a blocked card back with \`conveyor.sh retry $1 --fresh\`)"; fi
}
# The decision on a card of GitHub issue <n> (#2720), at the end of that issue's body, as DECIDEJQ writes it for a card
# with no issue (heading DECIDEHEAD, scope line DECIDECARD): the next card's brief reads the body, and `retry <n>` takes
# the edit as the owner's decision (ownerdecided(), commands/retry.sh). The card's issue is read from its lines, those
# of a card given back too. Refused, naming its state (tcfixed()), for a card in flight, landed or closed as already
# done, and for an old id of the issue whose newest card is so (bug: an old id edited the issue while its next card was
# in flight); an id with no card lines is no card id (decideissueok()). The read and the write of GitHub run outside
# the records' lock (bug: a slow GitHub held every card's record writes for up to two minutes): the check runs under
# it before them, and again after them (decideissuekept()), which says so when a card of the issue was picked between.
# An issue not the owner's that the owner released keeps the body with the decision as its released text (relkeep(),
# lib/pick.sh; bug: the next build read the text kept at the release, with no decision); when its author changed the
# body after the release, the kept text gets the decision at its end. Bug: decide printed only its
# usage line for such a card, and kept no decision. The issue is the project's tracker's (_tracker_type()). Bug: with
# its issues on another tracker, the decision went to the GitHub issue of the same number.
carddecideissue() { # <card id> <decision> [<time>]
  local ok n b at d k rc=0 tt
  ok=$(locked decideissueok "$1") || return; n=${ok%% *}; tt=$(_tracker_type)
  if [ "$tt" = github ]; then b=$(cd "$MAIN" && gh_run --timeout 60 issue view "$n" --json body < /dev/null)
  else b=$(cd "$MAIN" && TRACKER_TIMEOUT=60 relissue "$n" < /dev/null); fi && b=$(jq -ce '.body | strings' <<<"$b") \
    || { echo "conveyor: the body of issue #$n could not be read; nothing changed" >&2; return 1; }
  at=${3:-$(clock)}
  d=$(mktemp -d) || { echo "conveyor: no temporary folder for the decision on issue #$n; nothing changed" >&2; return 1; }
  # A released issue whose body its author changed after the release, and that is not held again for it (edited() holds
  # none once a card of it was picked after the release): the next build reads the text kept at the release (relbody()),
  # so the decision goes at the end of that text too, and the text's place in the history stays the release's, with the
  # text at that place (revtext: relrevput(), lib/relfix.sh), as the kept text with the decision is no version of the
  # issue (bug: relyes() then counted none of the owner's yes lines). Bug: relkeep() kept only a body still the release's, so the
  # next build read the kept text with no decision while decide said it was kept.
  k=$(ctl | jq -r --arg k "$n" '.released[$k] | objects | select(.changed == null) | .sum | strings' 2>/dev/null) || k=''
  if [ -n "$k" ] && [ "$(jq -j . <<<"$b" | p_sha256)" != "$k" ] && [ "$(p_sha256 < "$RELBODIES/$n.md" 2>/dev/null)" = "$k" ]; then k=$RELBODIES/$n.md; else k=''; fi
  { jq -j --arg at "$at" --arg d "$2" --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg n "$DECIDECARD" "$DECIDESEC$DECIDEJQ"'decidedonce($h; $n; $at; $d)' <<<"$b" > "$d/now" \
    && if [ -z "$k" ]; then jq -n --argjson was "$b" --rawfile now "$d/now" '{was: $was, now: $now}' > "$d/bodies"
      else jq -Rsj --arg at "$at" --arg d "$2" --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg n "$DECIDECARD" "$DECIDESEC$DECIDEJQ"'decidedonce($h; $n; $at; $d)' < "$k" > "$d/kept" \
        && jq -n --rawfile was "$k" --rawfile now "$d/kept" '{was: $was, now: $now}' > "$d/bodies" && { [ ! -e "$RELBODIES/$n.rev" ] || cp -- "$RELBODIES/$n.rev" "$d/rev"; } \
        && if [ -e "$RELBODIES/$n.revtext" ]; then cp -- "$RELBODIES/$n.revtext" "$d/revtext"; else cp -- "$k" "$d/revtext"; fi; fi; } \
    || { rm -rf "$d"; echo "conveyor: the decision could not be added to the body of issue #$n; nothing changed" >&2; return 1; }
  # A write that fails may have reached the issue all the same (the time limit came after GitHub saved it): said so.
  if jq -j . <<<"$b" | cmp -s - "$d/now"; then : # an earlier write of this very decision reached the issue
  elif [ "$tt" = github ]; then (cd "$MAIN" && gh_write issue edit "$n" --body-file -) < "$d/now" >/dev/null
  else jq -Rsc --argjson n "$n" '{number: $n, body: .}' "$d/now" | (cd "$MAIN" && TRACKER_TIMEOUT=60 tracker_write edit_issue -) >/dev/null; fi \
    || { rm -rf "$d"; echo "conveyor: the body of issue #$n could not be written, or its write was not confirmed" >&2; return 1; }
  # The place of the new text in the issue's history, read of GitHub here, outside the lock; none when it does not read,
  # or when another tracker has the issue (relhist() reads GitHub's history alone).
  [ -n "$k" ] || [ "$tt" != github ] || ! ctl | jq -e --arg k "$n" '.released[$k] | objects | .sum | strings' >/dev/null 2>&1 || relrevnew "$n" "$d/now" "" "$d/rev" || rm -f "$d/rev"
  locked decideissuekept "$1" "$ok" "$at" "$d" "$2" || rc=$?
  rm -rf "$d"; return $rc
}
# Prints <issue> <its newest card> of card <id> (the newest card none when the issue has no card live or in the ended list), or refuses.
decideissueok() { # <card id>, under the records' lock (carddecideissue())
  local n c why
  n=$( { cardall "$1" && stdb ask issue retried "${1##*-}"; } | jq -rs --arg c "$1" \
    'first(.[] | objects | select(.card == $c and (.issue | type) == "number" and .issue >= 1 and (.issue | . == floor)) | .issue) // empty') \
    || { echo "conveyor: the lines of card $1 could not be read; nothing changed" >&2; return 1; }
  [ -n "$n" ] || { echo "conveyor: $1 is no card id; nothing changed" >&2; return 2; }
  c=$(decideissuecard "$n") || { echo "conveyor: the cards of issue #$n could not be read; nothing changed" >&2; return 1; }
  why=$(tcfixed "${c:-$1}") || { echo "conveyor: the lines of card ${c:-$1} could not be read; nothing changed" >&2; return 1; }
  [ -z "$why" ] || [ "${c:-$1}" != "$1" ] || { echo "conveyor: card $1 $why; $DECIDEONLY; nothing changed" >&2; return 2; }
  [ -z "$why" ] || { echo "conveyor: card $1 was given back, and card $c, the newest card of issue #$n, $why; $DECIDEONLY; nothing changed" >&2; return 2; }
  echo "$n ${c:-}"
}
# <issue>: its newest card, or nothing: of the ended list (endedrecs(): a card that ended and that the archive run took
# out of the card records, as one that landed) and then the card records, so a newer live card comes last.
decideissuecard() { { endedrecs && stdb ask issue cards "$1"; } | jq -rs --argjson n "$1" 'last(.[] | objects | select(.issue == $n and .step == "picked") | .card) // empty'; }
# After the write: the released text kept with the decision, then the check again. A card of the issue picked between
# the first check and now read the body before the decision: said, exit 1.
decideissuekept() { # <card id> <"<issue> <newest card>" the first check printed> <time> <folder: now, bodies, rev, revtext> [<decision>], under the records' lock
  local n=${2%% *} c t=''
  [ ! -e "$4/revtext" ] || t=$4/revtext
  relkeep "$n" "$4/bodies" "$4/rev" ${t:+"$t"} \
    || { echo "conveyor: the decision of $3 is in the body of issue #$n, but its released text could not be kept with it, so the next pick holds the issue: release it again with \`conveyor.sh control release $n\`" >&2; return 1; }
  c=$(decideissuecard "$n") \
    || { echo "conveyor: the decision of $3 is in the body of issue #$n, but the cards of issue #$n could not be read to tell whether one was picked while it was written" >&2; return 1; }
  [ -z "$c" ] || [ "$n $c" = "$2" ] \
    || { echo "conveyor: the decision of $3 is in the body of issue #$n, but card $c was picked while it was written, so it may be built without it: stop it with \`conveyor.sh shut $c\` and give it back with \`conveyor.sh retry $n\`" >&2; return 1; }
  if decideinflight "${c:-$1}"; then
    issuedecide "$n" "$3" "${5:-}" || return 1
    echo "conveyor: card $1 keeps the owner's decision of $3 in the body of issue #$n: it holds from the next Done-when check"
    return 0
  fi
  echo "conveyor: card $1 keeps the owner's decision of $3 in the body of issue #$n: its next card is built and reviewed with it (give a blocked card back with \`conveyor.sh retry $n\`)"
}

carddecideon() { # <card id> <decision> [<time>], under TACARDS.lock (carddecide())
  local rec ent why at lines
  if [ ! -e "$TACARDS" ]; then rec='[]'; else rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be read; nothing changed" >&2; return 1; }; fi
  ent=$(tcentry "$1" "$rec") || return 1
  # An entry the engine trimmed (tcput(), lib/testaction.sh) after its card landed: its card lines name the state. An id
  # with no entry and no card lines, live, ended (cardall()) or given back (retried), is no card id, as for a card of a
  # GitHub issue (decideissueok()). Bug: such an id was said to be in no entry of the record. The live and ended lines
  # are carddecideno()'s l when it read them (set: it found no entry either), under the records' lock it still holds,
  # and are passed to tcfixed() so cardall() is not read twice.
  if [ "$ent" = null ]; then
    if [ -n "${l+x}" ]; then lines=$l; else lines=$(cardall "$1") || { echo "conveyor: the card records could not be read; nothing changed" >&2; return 1; }; fi
    why=$(stdb ask retriedcard "$1") || { echo "conveyor: the card records could not be read; nothing changed" >&2; return 1; }
    [ -n "$lines" ] || [ -n "$why" ] || { echo "conveyor: $1 is no card id; nothing changed" >&2; return 2; }
    why=$(tcfixed "$1" "$lines") || { echo "conveyor: the lines of card $1 could not be read; nothing changed" >&2; return 1; }
    [ -z "$why" ] || { echo "conveyor: card $1 $why; $DECIDEONLY; nothing changed" >&2; return 2; }
  fi
  carddecideentry "$1" "$ent" || return
  at=${3:-$(clock)}
  tcdecidewrite "$1" "$rec" "$ent" "$2" "$at" || return 1
  decidesaid "$1" "$at"
}
# Refuses a decision on <card> by its entry <entry> of TACARDS (null for none): exit 2 and a line on stderr when the
# card has no entry, is no longer its entry's card (a retry gave the entry a new one), or the entry's card is in flight,
# landed or closed (tcfixed()); 1 when a record does not read. Read only: carddecideon() under the lock, and
# decidefresh() (lib/decision.sh) before a FILE answer's filing, so a stale card files nothing.
carddecideentry() { # <card id> <entry>
  local why cur
  why=$(jq -r --arg c "$1" 'if . == null then "is in no entry of the record of the cards with no GitHub issue"
    elif $c != .id and $c != .card then "is no longer the card of its entry: its card is \(.card); decide on that card"
    elif (.id | type) != "string" or (.body | type) != "string" then "has an entry with no id or no body"
    else "" end' <<<"$2") || return 1
  [ -z "$why" ] || { echo "conveyor: card $1 $why; nothing changed" >&2; return 2; }
  cur=$(jq -r '.card // "" | strings' <<<"$2")
  if [ -n "$cur" ]; then
    why=$(tcfixed "$cur") || { echo "conveyor: the lines of card $cur could not be read; nothing changed" >&2; return 1; }
    [ -z "$why" ] || { echo "conveyor: card $1 $why; $DECIDEONLY; nothing changed" >&2; return 2; }
  fi
}
# The answer to the question a build session of <card>, a card with no GitHub issue and no main-red fix card, asked
# (askowner(), answerkeep(), lib/decision.sh), as <decision> at <time>, at the end of the body of its entry, as decide
# writes one (tcdecidewrite()), so the entry's next card is built with it. Under the records' lock, then TACARDS.lock, as
# carddecideno() takes them; the card is in flight, which decide refuses. Bug: the answer was kept nowhere, so the card
# blocked by askfiling() was given back (TCRETRY) and its next card asked the same question again. A card with no entry
# (a land-branch card not given back yet) keeps none. Fails, with why on stderr, when the record does not read or is not
# written, or the entry that names the card has another card now.
tcanswer() { # <card> <time | now> <decision>
  local lock rc=0 rec ent
  [ -e "$TACARDS" ] || return 0
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be locked" >&2; return 1; }
  # A <time> of now is the clock's once the lock is held, printed when kept (answerkeep(), as reddecide() does).
  [ "$2" != now ] || set -- "$1" "$(clock)" "$3" now
  if ! rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null); then echo "conveyor: the record of the cards with no GitHub issue could not be read" >&2; rc=1
  elif ! ent=$(tcentry "$1" "$rec"); then rc=1
  elif [ "$ent" = null ]; then :
  elif ! jq -e --arg c "$1" '.card == $c and (.id | type) == "string" and (.body | type) == "string"' <<<"$ent" >/dev/null; then
    echo "conveyor: card $1 is no longer the card of its entry, or the entry has no id or no body" >&2; rc=1
  else tcdecidewrite "$1" "$rec" "$ent" "$3" "$2" || rc=1
    [ "$rc" != 0 ] || [ "${4:-}" != now ] || printf '%s\n' "$2"; fi
  exec {lock}>&-
  return $rc
}
# The write of carddecideon() and tcanswer(), under TACARDS.lock: <decision> at <time> at the end of the body of <entry>
# of <the record's cards json>, after the scope line of the entry's kind. Fails, with why on stderr, when not written.
tcdecidewrite() { # <card> <the record's cards json> <entry> <decision> <time>
  local note
  # The scope line of the card's kind: a follow-up's, a split part's or a release notes card's (as filed), else DECIDECARD.
  case $(jq -r --arg fu "$FOLLOWUP" "$CARDKIND"'cardkind($fu) as $k | if $k == "followup" then "followup"
      elif $k == "issue" and (.label // "" | tostring | test("^Split part of #[1-9][0-9]*$")) and (.parent | type) == "number" then "part"
      elif $k == "issue" and .label == "Release notes" and .parent == null then "notes" else "card" end' <<<"$3") in
    followup) note=$DECIDENOTE ;;
    part) note=$DECIDEPART ;;
    notes) note=$DECIDENOTES ;;
    card) note=$DECIDECARD ;;
    *) echo "conveyor: the kind of card $1 could not be read; nothing changed" >&2; return 1 ;;
  esac
  jq -c --arg e "$(jq -r .id <<<"$3")" --arg at "$5" --arg d "$4" --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg n "$note" "$DECIDESEC$DECIDEJQ"'{cards: map(if .id == $e
      then .body = (.body | decidedonce($h; $n; $at; $d)) else . end)}' <<<"$2" > "$TACARDS.new" \
    && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; echo "conveyor: the record of the cards with no GitHub issue could not be written; nothing changed" >&2; return 1; }
}
