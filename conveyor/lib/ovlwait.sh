# SPDX-License-Identifier: Apache-2.0
# Waits set by overlap() in lib/pick.sh. Loaded by lib/ovlcards.sh.
# Tracker dependencies survive a blocked build. Pin each wait to the actual card across loop restarts.
ovlsave() { # <new waits> (the pick is the only writer)
  [ "$1" != "$OVL_COVER" ] || return 0
  printf '%s\n' "$1" > "$OVLWAITS.new" && mv -f "$OVLWAITS.new" "$OVLWAITS" || {
    echo "conveyor: could not save covering cards in $OVLWAITS" >&2
    return 1
  }
  OVL_COVER=$1
}
ovlrefresh() { # <card records> <active cards>
  OVL_COVER=$(ovlread) || return 1
  [ "$OVL_COVER" != '{}' ] || return 0
  local next
  next=$(jq -cs --argjson waits "$OVL_COVER" --argjson active "$2" '
    [ .[] | select(.step == "landed") | .card ] as $landed
    | $waits | with_entries(
        if .value == null or (.value | IN($landed[])) then .value = null
        elif .value | IN($active[].card) then .
        else empty end)' <<<"$1") || return 1
  ovlsave "$next"
}

# Apply the check to the queues read by overlap() before the loop can take another item.
# shellcheck disable=SC2034 # waits is run()'s (lib/run.sh)
ovlapply() { # <answer> <belt issues> <read cards> <ready cards> <active cards>
  local ans=$1 belt=$2 rd=$3 qa=$4 active=$5 n d f r c w b m l=() covered ref next TCOVLWAIT
  local -A covers=()
  # One "<issue> TAB <#N> TAB <file>" line for each issue that waits, in queue order. Read from a list, not stdin:
  # depends() and gh_write ask GitHub.
  mapfile -t l <<<"$ans"
  for r in "${l[@]}"; do
    IFS=$'\t' read -r n d f <<<"$r"
    if [ "$n" = cover ]; then
      ref=$f
      if [[ $f == \#* ]]; then
        ref=$(jq -er --argjson i "${f#\#}" 'last(.[] | select(.issue == $i)).card' <<<"$active") || return 1
      fi
      if [[ $d == \#* ]]; then
        c=$(ctl) || return 1
        jq -e --argjson n "${d#\#}" '.now | index($n) == null' <<<"$c" >/dev/null || continue
      elif ! tcovl add "$d" "${f#\#}"; then
        echo "conveyor: could not add the wait on $f to $d" >&2
        continue
      elif [ -z "$TCOVLWAIT" ]; then continue
      fi
      next=$(jq -c --arg t "$d" --arg ref "$ref" '.[$t] = $ref' <<<"$OVL_COVER") && ovlsave "$next" || return 1
      covers[$d]=$f
      waited+=("$d")
      if [[ $d == \#* ]]; then
        # ovlrel may already have stopped this pick after a release.
        [ "$OVLN" = 0 ] || OVLN=$((OVLN - 1))
        gh_write issue comment "${d#\#}" --body "Conveyor: this issue waits for $f, which covers the whole change. Conveyor checks again after it lands." >/dev/null \
          || echo "conveyor: could not comment on $d about its wait for $f" >&2
      fi
      [ -z "$rd" ] || OVLCARDS=$qa
      continue
    fi
    # A permanent tracker dependency on the covering issue would outlive a blocked card.
    [[ $n == c:* ]] && ref=${n#c:} || ref="#$n"
    [[ " ${held:-} " != *" $ref "* ]] || continue
    covered=${covers[#$n]-}
    [ "$covered" != "#$d" ] || continue
    # A queued card with no GitHub issue: the line goes in its entry (no issue to comment on), and ovlDeps lists it, so
    # ovlended() can remove it if the card or issue ends without landing. tcovl() adds no line on a split part's own
    # parent. ovlended() removes any such line even while the parent is open. The loop then starts only the cards this
    # check read (OVLCARDS, tcready(), lib/testaction.sh): the card that now waits frees a slot, which the next ready
    # card, never judged, would take; the next pick judges it.
    if [[ $n == c:* ]]; then w=$d; [[ $d != [0-9]* ]] || w=#$d
      if tcovl add "${n#c:}" "$d"; then
        if [ -n "$TCOVLWAIT" ]; then OVLCARDS=$qa; waited+=("${n#c:}"); fi
      else echo "conveyor: card ${n#c:} changes $f as $w does, and the dependency could not be added; it is picked without it" >&2; fi
      continue; fi
    [ -z "${OVL_SEEN[$n]+1}" ] || continue # the owner's × on the Board is not undone
    c=$(ctl) || return 0 # the owner can put an issue on now while the check runs
    jq -e --argjson n "$n" '.now | index($n) == null' <<<"$c" >/dev/null || continue
    b=$(mktemp) || b=''
    ans=$(DEPSBODY=$b depends "$n" add "$d" 2>&1) || { rm -f "$b" "$b.title"; echo "conveyor: #$n changes $f as #$d does, and the dependency could not be added ($ans); it is picked without it" >&2; continue; }
    # The pick's first ready issue may now be one after it, and a card placed before that one in the order, which
    # this check never read, would start: the loop starts only the cards it read (bug: self-heals entry h465cf3059e6b).
    OVL_SEEN[$n]=1
    waited+=("#$n")
    [ -n "$covered" ] || [ "$OVLN" = 0 ] || OVLN=$((OVLN - 1))
    [ -z "$rd" ] || OVLCARDS=$qa
    w='is being built'; jq -e --argjson d "$d" 'index($d) != null' <<<"$belt" >/dev/null || w='is queued before it'
    gh_write issue comment "$n" --body "Conveyor: this issue now waits on #$d, which $w and changes the same part of $f. If that is wrong, remove it with the Board's Depends on… ×." >/dev/null 2>&1 \
      || echo "conveyor: #$n now waits on #$d; no comment could be added to it" >&2
    # The body written (depends(): DEPSBODY; the body read when the line was there already), which the pick reads: a
    # released issue's kept sum follows it (relkeep()), else the pick holds it again for this edit and takes the next one
    # unjudged. The pick reads it only when depends() read the body the check judged: an edit made while the check ran is
    # not read by this pick (nor with no file): the line is added to the issue the pick reads. Unless the owner released
    # that edit meanwhile: relkeep() moved its sum to the body written, so the pick reads it, and waits (ovlrel(), lib/relfix.sh).
    if [ -n "$b" ] && [ -s "$b" ]; then
      if [ -n "${LOCKHELD:-}" ]; then relkeep "$n" "$b"; else relkeepout "$n" "$b"; fi \
        || echo "conveyor: #$n now waits on #$d; the sum of its released text could not follow the change, so the pick holds it again" >&2
      if [ -s "$b.title" ]; then
        if [ -n "${LOCKHELD:-}" ]; then ovlkeep "$n" "$b" "$b.title"; else locked ovlkeep "$n" "$b" "$b.title"; fi \
          || echo "conveyor: #$n now waits on #$d; the sum of its Build it anyway override could not follow the change" >&2
      fi
      m=''; jq -e --argjson n "$n" --slurpfile b "$b" 'any(.[]; .number == $n and (.body // "") != $b[0].was)' <<<"$OVL" >/dev/null && m=$(jq -j .now "$b" | p_sha256) && [ -n "$m" ] && ctl 2>/dev/null | relkeeps "$n" "$m" && OVLN=0 waits=1 || m=''
      OVL=$(jq -c --argjson n "$n" --slurpfile b "$b" --arg l "Depends on: #$d" --arg m "$m" \
        'map(if .number == $n then .body = (if (.body // "") == $b[0].was or $m != "" then $b[0].now else (.body // "") + "\n" + $l end) else . end)' <<<"$OVL")
    else OVL=$(jq -c --argjson n "$n" --arg l "Depends on: #$d" 'map(if .number == $n then .body = ((.body // "") + "\n" + $l) else . end)' <<<"$OVL")
    fi; r=$?; rm -f "$b" "$b.title"; [ "$r" = 0 ] || return 0
  done
}
