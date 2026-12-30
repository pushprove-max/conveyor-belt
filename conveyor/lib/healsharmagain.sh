#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
declare -F usdparent >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/splithelpers.sh" || return 1 # usdparent()
# The card of one entry moved up to harm (healsharmone(), for healsharm(), lib/heals.sh), and `heals harm --again`
# (healsharmagain()): a dropped harm entry whose card did not land gets its card back in the queue, or a new one.
# Sourced by lib/heals.sh.

# The card of one entry of healsharm()'s loop, in its subshell (which holds the locks of healslocks()): entry <e> (a
# JSON line of the list, or of the dropped record for healsharmagain()) with id <id>, filed as healsharm() says, the
# card's issue number or id left in num (an issue made held is added to hold). <pipe>: the pack's pipelineFiles. Uses
# pm, noissue and harmcap as healsharm() sets them. Exits the subshell on a failure, saying which entry is not filed.
# shellcheck disable=SC2154 # noissue: healslocks()'s (lib/heals.sh), in the caller's subshell
healsharmone() { # <pipe>
      f=$(jq -r .finding <<<"$e") && f=${harmcap:-$f} && g=$f || { echo "conveyor: entry $id could not be read; it is not filed" >&2; exit 1; }
      [ "$pm" != public ] || g=$(privmask "$f") || { echo "conveyor: the privacy check could not be made; entry $id is not filed" >&2; exit 1; }
      mark=''; where=''; [[ ! $f =~ \[P([0-3])\] ]] || mark=${BASH_REMATCH[1]}; [[ ! $g =~ [^[:space:]]+:[0-9]+ ]] || where=${BASH_REMATCH[0]}
      mark=$(jq -r --argjson i "${mark:-1}" 'if $i == 3 and length < 4 then "" else .[[$i, length - 1] | min] end' <<<"$PRIOS")
      t=$TYPE; [ "$(jq -r .effect <<<"$e")" != cleanup ] || t=''
      n=$(jq -r .issue <<<"$e")
      if [ "$n" != 0 ]; then
        par=$(gh_run --timeout 20 issue view "$n" --json labels 2>/dev/null) || { echo "conveyor: the labels of #$n, the issue of entry $id, could not be read; it is not filed" >&2; exit 1; }
      else # a card with no GitHub issue: a main-red fix card (healsred()), else one of the record, under the id it has now or had before it was given back (was)
        c=$(jq -r .card <<<"$e")
        par=$(healsred "$c") || par=$(jq -c --arg c "$c" 'first(.cards[]? | select(.card == $c or any(.was[]?; . == $c))) | {labels: [.labels[]? | {name: .}]}' "$TACARDS" 2>/dev/null) || par=''
      fi
      pa=$(jq -r --arg p "$AREA" 'first(.labels[]?.name | select(startswith($p)))' <<<"$par") || pa=''
      a=$(filearea "$pa" "$f") || a=$pa
      [ -n "$a" ] || a=$(jq -r '.area // empty' <<<"$e")
      cost=$(onpipeline "$f" <<<"$1") || { echo "conveyor: whether entry $id names a pipeline file could not be told; it is not filed" >&2; exit 1; }
      body=$(jq -r --arg w "${where:-the finding names no file:line}" --arg cap "${harmcap:-}" 'if $cap == "" then "Conveyor'"'"'s self-heals list held the finding below. The owner moved it up to harm on the Board: it shows up in real logs or records, so it is fixed in a card of its own.\n\nFinding: \(.finding)\nWhere: \($w)\nKind: harm (moved up from the self-heals list, where the judge had sorted it as \(.effect // "self-heals"): \(.why))\nFrom: card \(.card), issue #\(.issue) (list entry \(.id))"
        else "The review of a card at the follow-up depth cap found the P0 or P1 harm finding below. That card files no deeper follow-up, so the finding is fixed in a card of its own.\n\nFinding: \($cap)\nWhere: \($w)\nKind: harm (\(.why))\nFrom: card \(.card), issue #\(.issue)" end' <<<"$e") \
        || { echo "conveyor: entry $id could not be read; it is not filed" >&2; exit 1; }
      [ "$pm" != public ] || body=$(privmask "$body") || { echo "conveyor: the privacy check could not be made; entry $id is not filed" >&2; exit 1; }
      [ -z "$cost" ] || body+=$'\nCost to every card: not assessed'
      # Its Done-when item (gh_write files no issue without one): a cleanup entry (no type label, above) has no fault to test.
      if [ -n "$t" ]; then body+=$'\n\n## Done when\n- The fault this self-heal mended cannot come back, and a test shows it.'
      else body+=$'\n\n## Done when\n- The finding no longer holds, and the code does what it did before.'; fi
      # FUPEND: the pending line of its card or issue, on disk before either is made (fupend(), lib/fufile.sh); a card's
      # is marked so, as recovery then asks no GitHub for it.
      [ -z "${FUPEND:-}" ] || fupend "$FUPEND" "$(futitle "$g")" "$f" "$([ "$noissue" != 1 ] || echo card)" || { echo "conveyor: entry $id was not filed: its pending line could not be written" >&2; exit 1; }
      if [ "$noissue" = 1 ]; then
        # Its label: a finding of a review at the follow-up depth cap (harmcap) was never on the list, so it is labelled
        # as fufile() labels a review follow-up of the same parent (revparent() and revlabel(), lib/followups.sh).
        lb="Self-heals moved up to harm"
        local pi=''
        if [ -n "${harmcap:-}" ]; then
          c=$(jq -r .card <<<"$e") && pi=$n && { [ "$pi" != 0 ] || pi=$(usdparent "$c"); } && pn=$(revparent "$c" "$pi") && lb=$(revlabel "$pn") \
            || { echo "conveyor: the parent of entry $id could not be read; it is not filed" >&2; exit 1; }
          [[ ${pi:-0} =~ ^[1-9][0-9]*$ ]] || pi=''
        fi
        num=$(tcput "" "$(futitle "$g")" "$body" "${cost:+held}" "$lb" "$(jq -cn '$ARGS.positional' --args "$FOLLOWUP" ${t:+"$t"} ${mark:+"$mark"} ${a:+"$a"})" ${pi:+"$pi"}) || exit 1
      else
        out=$(gh_write issue create --title "$(futitle "$g")" --label "$FOLLOWUP" ${t:+--label "$t"} ${mark:+--label "$mark"} ${a:+--label "$a"} ${cost:+--label "$BUILT"} --body "$body" 2>&1) \
          && num=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1) && num=${num##*/} && [ -n "$num" ] || { echo "conveyor: entry $id was not filed: ${out:0:400}" >&2; exit 1; }
        if [ -n "$cost" ]; then hold+=("$num"); else waketouch; fi
      fi
}

# The state of the card <filed> (a dropped harm mark's filed: an issue number, or the id of a card with no GitHub
# issue), one word: landed, closed, in flight, queued, blocked or no record. Its card lines are those of the issue,
# else of the card, of the card its entry of the Tests page's record (TACARDS) names, and of the cards picked from
# that entry, in the card records and the ended list. Each card's end line is the one retry() reads (cardend,
# lib/issues.sh): a pushed or landed line is landed, a close by the owner's or the engine's shut is blocked, a close
# because the issue was closed by hand (SHUT) is closed, no landed, closed or blocked line is in flight. An issue
# closed on GitHub, its card blocked or with no line (given back, its lines in the retried file), is closed; open
# there, one with no line is queued. With no line, a card id whose TACARDS entry is there is queued (not picked yet,
# or given back), else no record. An empty <filed> is no record. Fails when the records or GitHub cannot be read.
healsharmstate() { # <filed>
  local f=$1 l e='' s
  [ -n "$f" ] || { echo 'no record'; return 0; }
  if [[ $f =~ ^[0-9]+$ ]]; then
    l=$(stdb ask issue cards "$f" && endedrecs | jq -c --argjson n "$f" 'select(.issue == $n)') || return 1
  else
    [ ! -e "$TACARDS" ] || e=$(jq -c --arg c "$f" 'first(.cards[]? | select(.id == $c or .card == $c)) // empty' "$TACARDS") || return 1
    l=$({ stdb ask lines cards && endedrecs; } | jq -cs --arg c "$f" --arg k "$(jq -r '.card // empty' <<<"$e")" \
      'map(objects) | ([$c, $k] + map(select(.step == "picked" and .entry == $c) | .card | strings)) as $cs | .[] | select(.card | IN($cs[]))') || return 1
  fi
  s=$(jq -rs --arg own "$OWNSHUT" --arg eng "$ENGSHUT" "$CARDEND"' map(objects) | group_by(.card)
    | map(if any(.step == "pushed" or .step == "landed") then "landed" else cardend
        | if . == null then "in flight" elif .step == "closed" and (.reason | IN($own, $eng)) then "blocked" else .step end end)
    | if length == 0 then "none" elif index("in flight") then "in flight" elif index("landed") then "landed" elif index("closed") then "closed" else "blocked" end' <<<"$l") || return 1
  case $s in none|blocked) ;; *) echo "$s"; return 0 ;; esac
  if [[ $f =~ ^[0-9]+$ ]]; then
    local g; g=$(gh_run --timeout 20 issue view "$f" --json state 2>/dev/null | jq -r .state) || return 1
    case $g in OPEN) if [ "$s" = blocked ]; then echo blocked; else echo queued; fi ;; CLOSED) echo closed ;; *) return 1 ;; esac
  elif [ "$s" = blocked ]; then echo blocked
  elif [ -n "$e" ]; then echo queued
  else echo 'no record'; fi
}

# `conveyor.sh heals harm --again <id>` (the Board's Self-heals page, Queue again on a row of Moved up to harm): entry
# <id> of the dropped record whose mark is a move up to harm (dropped.why harm; its last such line) whose card did not
# land. A blocked card (healsharmstate()) is given back as `conveyor.sh retry <card>` gives it (that command is run,
# after the locks are let go: retry takes the records' lock before the list's); a card with no record gets a new
# card, filed from the finding the dropped line keeps as healsharm() files one (healsharmone()), and the line's
# dropped.filed names it. A card in flight, queued, landed or closed files nothing: it says why (exit 2), so a second
# ask right after a first files no second card. No such dropped entry: exit 2. Under the locks of healslocks(), as
# healsharm() is, so two asks at once file one card.
healsharmagain() { # <id>
  [ $# = 1 ] && healsidsok h "$1" || { echo "usage: conveyor.sh heals harm --again <id>" >&2; return 2; }
  ( hold=(); trap 'healsholdnow "${hold[@]}"' EXIT
    healslocks || exit 1
    id=$1
    e=$({ cat "$HEALSDROPPED" 2>/dev/null || :; } | jq -cn --arg id "$id" '[inputs | objects | select(.id == $id and .dropped.why == "harm")] | last // empty') \
      || { echo "conveyor: the dropped record could not be read; nothing filed" >&2; exit 1; }
    [ -n "$e" ] || { echo "conveyor: the dropped record has no entry $id moved up to harm; nothing filed" >&2; exit 2; }
    fl=$(jq -r '.dropped.filed // empty | tostring' <<<"$e")
    st=$(healsharmstate "$fl") || { echo "conveyor: the state of card ${fl:-of entry $id} could not be read; nothing filed" >&2; exit 1; }
    case $st in
      blocked)
        flock -u 9; [ -z "$tl" ] || flock -u "$tl"
        bash "$HERE/conveyor.sh" retry "$fl" < /dev/null || exit
        echo "conveyor: entry $id: its card $fl was blocked; it is given back (conveyor.sh retry $fl)"; exit 0 ;;
      'no record') ;;
      *) echo "conveyor: entry $id: its card $fl is $st; nothing filed" >&2; exit 2 ;;
    esac
    pm=''; [ "$noissue" = 1 ] || pm=$(privmode)
    pipe=''; packget pipelineFiles pipe || { echo "conveyor: the pack's pipeline files could not be read; nothing filed" >&2; exit 1; }
    healsharmone "$pipe"
    jq -cs --arg id "$id" --arg n "$num" '(map(type == "object" and .id == $id and .dropped.why == "harm") | rindex(true)) as $i
      | .[$i].dropped.filed = ($n | tonumber? // $n) | .[]' "$HEALSDROPPED" > "$HEALSDROPPED.new" && mv -f "$HEALSDROPPED.new" "$HEALSDROPPED" \
      || { rm -f "$HEALSDROPPED.new"; echo "conveyor: entry $id is filed as $num, but the dropped record could not name it" >&2; exit 1; }
    echo "conveyor: entry $id moved up to harm again: filed $num" ) 9>>"$SELFHEALS.lock"
}
