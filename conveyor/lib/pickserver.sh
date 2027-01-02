# SPDX-License-Identifier: Apache-2.0
# A card can itself run Conveyor in another checkout.
unset TURNOWN TURNOTHER TURNBUILDING TURNOFF
# Older Tests page entries have only a file. A recheck pairs their position with the file.
PICKENTRIES='to_entries | map(if (.value | has("id") | not) and (.value.file | type == "string") then .value.id = "@\(.key)" else . end | .value)'
pickcards() {
  jq -ce ".cards | arrays | $PICKENTRIES" "$TACARDS"
}
# Send large lists on stdin, never in argv.
pickrequest() { # <open issues> <mode> <control> [issue view]
  local c=$3 sh gd n lv='{}' reds='[]' pushed='' sha run=null saved=/dev/null defblk=0 ap=null
  local cover='{}' redheld
  if [ -e "$OVLWAITS" ]; then cover=$(<"$OVLWAITS") || return 1; fi
  packget test.surveyHour sh || return 1
  if declare -F areamap >/dev/null 2>&1; then ap=$(areamap) || return 1; fi
  local candidates=$1 entries=${pickentries:-[]}
  if [ -n "${issuesfirst:-}" ]; then
    # Running entries still reserve their files, even when only issues can start.
    if [ -n "${TURNOWN:-}${othercards:-}" ]; then
      entries=$(pickcards) || return 1
    fi
    candidates=$(jq -c --argjson ctl "$c" '[.[] | select(.number | IN($ctl.now[]?)) | {number}]' <<<"$1") || return 1
  fi
  if [ "${DEFGUARD:-0}" = 1 ] || acctseatblocked "$c"; then
    defblk=1
    gd=$(jq -r --argjson c "$c" '.[] | (.number | tostring) as $n | if ($c.cards // {} | has($n)) then "chk\t\($n)" else "blk\t\($n)" end' <<<"$candidates" \
      | while IFS=$'\t' read -r k n; do { [ "$k" != blk ] && ! cardheld "$c" "$n"; } || echo "$n"; done) || return 1
  else
    gd=$(jq -r --slurpfile i <(printf '%s' "$candidates") '.cards // {} | keys[] | select(tonumber? | IN($i[0][].number))' <<<"$c" \
      | while read -r n; do ! cardheld "$c" "$n" || echo "$n"; done) || return 1
  fi
  [ -z "$gd" ] && gd='[]' || gd=$(jq -cs . <<<"$gd") || return 1
  if [ "$#" = 3 ]; then
    [ -z "${issuequeue:-}" ] || saved=$ISSUES
    lv=$(live) || return 1
    if [ "$defblk" = 0 ] && [ -e "$MAINRED" ]; then
      # A commit whose failed file another fix card repairs now would be the first choice, and redpick() starts nothing for it.
      redheld=$(redprune) || return 1
      reds=$(jq -ce --argjson h "$redheld" '.reds | arrays | map(select(.sha | IN($h[]) | not))' "$MAINRED") || return 1
      while read -r sha; do
        [ -z "$sha" ] || ! atorigin "$sha" || pushed+="$sha"$'\n'
      done < <(jq -r '.[] | select(.push != null) | .sha' <<<"$reds")
    fi
    # pickpause only needs the run to lift a pause for release fixes.
    if [ -n "${RELONLY:-}" ] && jq -e '.mode == "pause"' <<<"$c" >/dev/null; then
      [ ! -e "$CARDS/release/run.json" ] || run=$(jq -ce objects "$CARDS/release/run.json") || return 1
    fi
  fi
  jq -c --arg mode "$2" --arg built "$BUILT" --argjson only "${ONLY:-null}" --argjson sh "$sh" \
    --argjson cover "$cover" --argjson ctl "$c" --argjson ow "${PACKOWNERS:-[]}" --arg fu "$FOLLOWUP" \
    --argjson prio "$PRIOS" --arg area "$AREA" --argjson areaPaths "$ap" --arg cards "${CARDS:-}" --argjson np "$NONPRODUCT" --argjson guarded "$gd" --argjson defblk "$defblk" --arg nobenefit "$NOBENEFIT" \
    --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --argjson release "${RELONLY:-null}" \
    --arg main "$MAIN" --arg branch "$BRANCH" --argjson now "${CONVEYOR_NOW:-$EPOCHSECONDS}" --arg readAt "$(issuesreadat)" \
    --argjson cap0 "$CAP0" --argjson lmax "$LANESMAX" --argjson nowMax "$NOWMAX" --argjson limit "${lim:-null}" \
    --argjson held "${LANESHELD:-[]}" --argjson back "${back:-[]}" \
    --arg mine "${TURNOWN:-}" --arg other "${othercards:-}" --arg past "${TURNOFF:-}" --arg sent "$pushed" \
    --slurpfile live <(printf '%s' "$lv") --slurpfile reds <(printf '%s' "$reds") --slurpfile run <(printf '%s' "$run") \
    --arg issuesfirst "${issuesfirst:-}" --slurpfile entries <(printf '%s' "$entries") --slurpfile far <(printf '%s' "${pickfarrows:-[]}") \
    --slurpfile open "$saved" --arg saved "$saved" \
    --arg view "${4+x}" --arg all "${4:-}" '
    def ids: [splits("\\s+") | select(length > 0)];
    $ARGS.named + {issues: ., shuts: [$shut,$own,$eng], own: ($mine|ids), others: ($other|ids),
      offCap: ($past|ids), pushed: ($sent|ids), live: $live[0], reds: $reds[0], releaseRun: $run[0],
      entries: $entries[0], far: ([$far[0][].far // {}] | add // {}),
      parents: ([$entries[0][] | select(has("pdeps") or has("punread")) | {key: (.parent|tostring), value: .pdeps}] | from_entries)}
    | if $defblk == 1 or $issuesfirst != "" then
        (.own + .others) as $active
        | .overlapEntries = [.entries[] | select(.card | IN($active[]))] | .entries = []
      else . end
    | del(.open, .saved, .defblk, .issuesfirst)
    | if $view == "" then del(.all) else . end
    | if $saved == "/dev/null" then .
      elif ($open | length) == 1 and ($open[0] | type) == "array" then
        INDEX($open[0][]; .number) as $current
        | [.issues[] | select($current[.number | tostring] != null)] as $openIssues
        | .eligible = [$openIssues[] | $current[.number | tostring] as $x | select($x.labels == .labels and $x.body == .body) | .number]
        | .queueChanged = (($openIssues | length) != (.eligible | length))
      else error("Conveyor cannot read the saved list of open issues.") end
    | if $limit != null then .ctl.cap = ([.ctl.cap // $cap0, $limit] | min) else . end' <<<"$1"
}

upnext() { # <issues> [mode] [all] [control] for issue views and dry picks
  local c=${4:-} request
  [ -n "$c" ] || c=$(ctl) || return 1
  request=$(pickrequest "$1" "${2:-}" "$c" "${3:-}") || return 1
  recordask upnext <<<"$request"
}

# Drop only generated waits on targets that ended without landing.
dropwait() { # <queued entry> <card id or issue number>
  local lock rec new
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || return 1
  rec=$(jq -ce '.cards | arrays' "$TACARDS") || { exec {lock}>&-; return 1; }
  new=$(jq -c --arg e "$1" --arg d "$2" '($d | if test("^[0-9]+$") then tonumber else . end) as $v | ("Depends on: " + if ($v | type) == "number" then "#\($v)" else $v end) as $l
    | {cards: map(if .id != $e then . else (.body // "" | split("\n")) as $b | (.ovlDeps // [] | arrays) as $w
      | if ($w | index([$v])) == null then .
        else .body = ($b | map(select(. != $l)) | join("\n")) | .ovlDeps = ($w - [$v]) | if .ovlDeps == [] then del(.ovlDeps) else . end end end)}' <<<"$rec") \
    || { exec {lock}>&-; return 1; }
  printf '%s\n' "$new" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; exec {lock}>&-; return 1; }
  exec {lock}>&-
}

endedwaits() { # <open issues json>
  local e x r
  [ -s "${TACARDS:-}" ] && jq -e 'any(.cards[]?; (.ovlDeps // []) != [])' "$TACARDS" >/dev/null 2>&1 || return 0
  r=$(recordask ovlended <<<"[$(<"$TACARDS"),$1]") || return 1
  while IFS=$'\t' read -r e x; do
    [ -z "$e" ] || dropwait "$e" "$x" || echo "conveyor: the generated Depends on: line for $x could not be taken out of card $e; it waits on it" >&2
  done <<<"$r"
}

# Keep legacy waits only while their covering cards are open, even when no lane is free.
pickwaits() {
  local active waits
  [ -e "$OVLWAITS" ] || return 0
  active=$(recordask turncards </dev/null) || return 1
  waits=$(jq -ce --slurpfile active <(printf '%s' "$active") '
    ($active | INDEX(.card)) as $open | with_entries(select(.value != null and $open[.value] != null))' "$OVLWAITS") ||
    { echo "conveyor: could not read covering waits in $OVLWAITS" >&2; return 1; }
  if [ "$waits" = '{}' ]; then
    rm -f "$OVLWAITS" || return 1
  elif [ "$waits" != "$(<"$OVLWAITS")" ]; then
    printf '%s\n' "$waits" > "$OVLWAITS.new" && mv -f "$OVLWAITS.new" "$OVLWAITS" || return 1
  fi
}

pickentries() { # Read parent and remote dependencies before taking the records lock.
  local have
  [ -z "${issuesfirst:-}" ] || return 0
  endedwaits "$1" || return 1
  [ -e "$TACARDS" ] || return 0
  pickentries=$(pickcards) && have=$(recordask queued <<<"$pickentries") &&
    pickentries=$(tcparents "$pickentries" "$1" "$have") || return 1
  tcparentskeep "$pickentries"
  pickfarrows=$(tcfar "$pickentries" "$have") || return 1
}
pickbacks() {
  local have free
  have=$(recordask queued <<<"$pickentries") || return 1
  free=$have retryids=''
  [ -n "$ONLY" ] || retryids=$(tcfirst "$pickentries" "$have" "$keep") || return 1
  [ -n "${PAUSEONLY:-}" ] || free=$(partfree "$pickentries" "$have" look) || return 1
  # By card, not line by line: with the ended list each side is over 40,000 lines, and a list minus a list took 100 s a pick.
  back=$(jq -cn --arg ids "$retryids" --slurpfile before <(printf '%s' "$have") --slurpfile after <(printf '%s' "$free") \
    '[$ids | splits("\n") | select(length > 0)] + (($after | map(.card | strings | {key: ., value: true}) | from_entries) as $kept
      | $before | map(.card | strings) | unique | map(select($kept[.] == null))) | unique') || return 1
}
tcfar() {
  local rec=$1 have=$2
  farstates "$(printf '%s\n%s\n' "$rec" "$have" | jq -Rcn --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" 'input | fromjson as $r
      | ([inputs | fromjson? | objects | select('"$TADONE"') | .card | strings] | INDEX(.)) as $landed
      | $r | map(if (.held | not) and $landed[.card // ""] == null then {body: ((.body // "") + "\n" + (.pdeps // ""))} else {} end)')"
}

pickholds() { adopt "$1" "${2:-}" && rehold "$1" "${3:-}"; } # <open issues json> [<the control record the loop read before them>] [put]
# The records a pick's choice is made from, as they are now. A running card logs a line every few seconds, and the reader
# writes the issue list anew each minute: with the file keys of both, a pick that took 20 s was given up nearly each
# time while cards ran. So only the card lines that can change the choice count (by a line's own step, not one nested
# in it), and the issue list by its content.
pickstamp() {
  local f
  for f in "$RETRIED" "$ENDED" "$TACARDS" "$MAINRED" "$CARDS/release/run.json"; do
    [ ! -e "$f" ] || p_filekey "$f" || return 1
  done
  [ ! -e "$STATE" ] || recordask pickstamp </dev/null || return 1
  # Each read gives every issue a new readAt (openissues(), lib/issues.sh), so it is left out, as pickinputs() does.
  [ ! -e "$ISSUES" ] || jq -c 'map(del(.readAt))' "$ISSUES" | cksum
}

pickquery() { # <issues> <mode> <control>
  local req start
  [ ! -e "$OVLWAITS" ] || picklocked pickwaits || return 1
  req=$(pickrequest "$@") || { echo "conveyor: could not read the record server's pick inputs" >&2; return 1; }
  pickmark request
  start=${EPOCHREALTIME/[.,]/}
  answer=$(recordask upnext <<<"$req") || { echo "conveyor: record server pick failed" >&2; return 1; }
  SERVER_US=$(( ${EPOCHREALTIME/[.,]/} - start ))
  pickmark server
  jq -se --argjson kinds "$LANEKINDS" 'length == 1 and (.[0] | (.ready | type == "array") and (.waiting | type == "array") and
    all(.ready[]; (.kind | IN($kinds[])) and (.again | type == "boolean") and
    (if has("now") then (.now | type == "boolean") else true end) and
    (.id | if type == "string" then length > 0 else type == "number" and . > 0 and floor == . end)))' <<<"$answer" >/dev/null ||
    { echo "conveyor: record server returned an invalid pick answer" >&2; return 1; }
}

# The caller may already hold the records lock (e.g. a single pick outside the loop).
picklocked() {
  if [ -n "${LOCKHELD:-}" ]; then "$@"; else lockedfor pick fresh "$@"; fi
}

pickdrop() { # <reason> [chosen id]
  local id=${2:-}
  if [ -z "$id" ] && [ -n "$answer" ]; then id=$(jq -r '.ready[0].id // empty' <<<"$answer") || return 1; fi
  [[ ! $id =~ ^[0-9]+$ ]] || id="#$id"
  echo "conveyor: Dropped ${id:-the pick} because $1." >&2
  if [[ -v picktries ]]; then echo "recheck$reasked"; else echo wait; fi
}

pickask() { # <mode> <guard percent> [recheck under lock]
  local s k notes=''
  answer=''
  PICKMODE=$(jq -r '.mode // "run"' <<<"$c") || return 1
  pickstate "${2:-}" "${1:-}"
  if [ "$s" = "paused by guard" ] && [ -z "${1:-}" ] && [ -n "$issues" ] && guardoverride "$c" \
    && [ "$(state "$(jq -c 'del(.guard,.guard5h,.codexGuard,.codexGuard5h)' <<<"$c")" "")" = running ]; then
    DEFGUARD=1 s=running
  fi
  if [ "$s" != running ]; then
    relpaused
    [ "$s" = paused ] && [ -z "${1:-}" ] && notes=$(pausenotes) && [ -n "$notes" ] || return 0
    c=$(jq -c 'del(.mode,.now)' <<<"$c") && [ "$(state "$c" "${2:-}")" = running ] || return 0
    RELONLY=$(jq -cn --arg k "$notes" '{issues: [], cards: [$k]}') || return 1
    MAINRED='' PAUSEONLY=1 issues='[]'
  else
    [ -n "$issues" ] || { echo wait; return 0; }
    RELONLY=$(rellimit "$issues") || return 1
  fi
  ! ghwait >/dev/null && [ -z "$(blocknow "$c")" ] || { [ -n "$PAUSEONLY" ] || echo wait; return 0; }
  if [ -z "${3:-}" ] && nowjoined "$c"; then
    if [ "$NOWSEEN" = '[]' ]; then echo recheck-now; return 0; fi
    # This query will already see the additional requests. Keep the earlier entries ahead of them.
    NOWSEEN=$(nowof "$c")
  fi
  [ -n "${3:-}" ] || stamp=$(pickstamp) || return 1
  pickmark guards
  back='[]' retryids=''
  # Only issue requests can win this pass. Keep all open issues for dependency checks.
  if [ -n "${issuesfirst:-}" ]; then
    if [[ $(nowof "$c") != *'"'* && -z $PAUSEONLY ]]; then
      pickquery "$issues" "$1" "$c" || return 1
      jq -e '.ready[0].now' <<<"$answer" >/dev/null && return 0
    fi
    answer=''
    echo full-queue
    return 0
  fi
  if [ -s "$TACARDS" ]; then
    # Parent and remote reads belong to the unlocked plan.
    [ -n "${3:-}$pickentries" ] || pickentries "$issues" || return 1
    [ -z "$PAUSEONLY" ] || keep=$(jq -ce '.cards | arrays' <<<"$RELONLY") || return 1
    pickentries=$(pickcards | jq -c --arg refresh "${3:-}" --slurpfile p <(printf '%s' "${pickentries:-[]}") '
      ($p[0] | INDEX(.id)) as $by | map(select($refresh != "" or $by[.id] != null) |
        del(.pdeps,.punread) + ($by[.id] | {pdeps,punread} | with_entries(select(.value != null))))') || return 1
    [ -n "${1:-}" ] || pickbacks || return 1
    pickmark retries
  else
    pickentries='[]'
  fi
  pickquery "$issues" "$1" "$c"
}

pick() { # [mode] [guard percent] [issues] [control at the guard reading]
  local issues=${3:-} c k answer stamp SERVER_US PICKMODE RELONLY PAUSEONLY='' DEFGUARD=0 MAINRED=${MAINRED:-}
  local pickentries=${pickentries:-} pickfarrows=${pickfarrows:-} keep=null
  local back='[]' retryids='' result='' reasked='' n=''
  : >> "$STATE" || return 1
  check && c=$(ctl) || return 1
  pickmark check
  if [ -n "$issues" ]; then
    [ -n "${issuequeue:-}" ] || relrevs "$issues" "$c" read
    k=$(picklocked pickholds "$issues" "${issueseen-${4:-}}" put) || return 1
    [ "$k" != stale ] || { echo stale; return 0; }
    c=$(ctl) || return 1
  fi
  local original=$c openissues=$issues redfile=$MAINRED
  pickmark holds
  pickask "${1:-}" "${2:-}" || return 1
  [ -n "$answer" ] || return 0
  : "$SERVER_US" "$PICKMODE" # Used by lockstamp and room under the lock.
  if ! jq -e '.ready[0]' <<<"$answer" >/dev/null; then
    if [ -n "${NOWSEEN:-}" ]; then
      c=$(ctl) || return 1
      if nowjoined "$c"; then echo recheck-now; return 0; fi
    fi
    [ -z "$RUNNING" ] || slotturn "$RUNNING"
    if jq -e .onlyWait <<<"$answer" >/dev/null; then echo wait
    elif [ -n "${PICKEMPTY:-}" ] && ! jq -e 'any(.waiting[]; .reason == "no free lane")' <<<"$answer" >/dev/null; then echo empty; fi
  else
    result=$(DAYSPENT='' picklocked pickstart "${2:-}" "${4:-}" "${1:-}") || return 1
    pickmark commit
    # The locked question can change which queued cards tcback may retry.
    if [[ $result == *$'\t'* ]]; then
      keep=${result%%$'\t'*}
      result=${result#*$'\t'}
    fi
    case $result in
      '' | stale | wait | recheck | recheck-now | recheck-locked | full-queue) echo "${result:-wait}"; return 0 ;;
    esac
    if [ "${TURNBUILDING:-0}" -ge "${cap:-$CAP0}" ] && jq -e '.ready[0].id | type == "number"' <<<"$answer" >/dev/null; then
      printf '%s\n' "$result"
      return 0
    fi
    # Tell the loop to finish queued retries after launching the claimed cards.
    if [[ -v issuesfirst && -s $TACARDS && $keep == null && -z ${1:-} ]] && jq -e '.ready[0].now' <<<"$answer" >/dev/null; then
      printf 'tcback\n%s\n' "$result"
      return 0
    fi
    printf '%s\n' "$result"
  fi
  [ -n "${1:-}" ] || [ ! -s "$TACARDS" ] || picklocked tcback "$keep" "$pickentries" >/dev/null || {
    echo "conveyor: could not update queued retries after the pick" >&2
    [ -n "$result" ]
  }
}

pickidentity() {
  jq -ce --slurpfile entries <(printf '%s' "$pickentries") '
    .ready[0] | {id,kind} | if (.id | type == "string" and startswith("@")) then
      .id as $id | .file = first($entries[0][] | select(.id == $id) | .file)
    else . end' <<<"$answer"
}

pickstart() { # <guard percent> <control at the guard reading> <mode>
  local current keys choice n lock queued=''
  local prior latest reason
  check && keys=$(pickstamp) || return 1
  if jq -e 'if .ready[0].now then any(.ready[]; .now and (.id | type == "string"))
    else .ready[0] | .kind != "red" and (.id | type == "string") end' <<<"$answer" >/dev/null; then
    # The pickstart command substitution closes this descriptor on every early return.
    { exec {lock}>>"$TACARDS.lock"; } && flock "$lock" || return 1
    queued=1
    keys=$(pickstamp) || return 1
  fi
  current=$(ctl) || return 1
  pickmark lock
  # A later request cannot displace an earlier ready one. Still check the new control under the lock below.
  if nowjoined "$current" && ! jq -e '.ready[0].now' <<<"$answer" >/dev/null; then
    pickdrop "an entry joined the now list"; return
  fi
  [ -z "$2" ] || [ "$current" = "$2" ] || [ "$(acctkey "$current")" = "$(acctkey "$2")" ] || { echo wait; return 0; }
  if [ "$keys" != "$stamp" ] || [ "$current" != "$original" ]; then
    if [ "${picktries:-0}" -ge 3 ]; then pickdrop "the records changed before the start"; return; fi
    prior=$(pickidentity) || return 1
    n=$(jq -r .id <<<"$prior") || return 1
    reasked=-locked
    c=$current issues=$openissues MAINRED=$redfile PAUSEONLY='' DEFGUARD=0 RELONLY='' keep=null
    pickask "$3" "$1" locked || return 1
    [ -n "$answer" ] || return 0
    latest=$(pickidentity) || return 1
    if [ "$latest" != "$prior" ]; then
      reason=$(jq -r --argjson old "$prior" '
        first(.waiting[] | select(.id == $old.id) | .reason) //
        if .ready[0] == null then "no card is ready"
        elif .ready[0].id == $old.id then "the queue entry changed"
        else "the first ready card changed" end' <<<"$answer") || return 1
      pickdrop "$reason" "$n"
      return
    fi
    printf '%s\t' "$keep"
  fi
  # The records lock covers the whole answer. Each reservation consumes a machine
  # slot immediately. A later refusal must still return every committed start.
  local choices row gs remaining=${left:--1} count=0 limit=${cap:-$CAP0}
  local RUNNING=${RUNNING:-} TURNBUILDING=${TURNBUILDING:-} TURNOWN=${TURNOWN:-}
  choices=$(jq -c --arg batch "$TURNBUILDING" 'if $batch != "" and .ready[0].now then
    .ready[] | select(.now) else .ready[0] end' <<<"$answer") || return 1
  if [[ $choices == *$'\n'* ]]; then
    limit=$(capnow "$current") || return 1
    [ -z "${lim:-}" ] || [ "$limit" -le "$lim" ] || limit=$lim
  fi
  while read -r choice; do
    if (( count )); then
      (( TURNBUILDING < limit && remaining != 0 )) || break
      current=$(ctl) || { echo "conveyor: cannot read control for the next start" >&2; break; }
      # A pause takes only the control lock. All other pick inputs are still locked.
      [ "$(jq -r '.mode // "run"' <<<"$current")" = "$PICKMODE" ] || break
      c=$current
    fi
    gs=$1
    if [ "${DEFGUARD:-0}" = 1 ] && jq -e '.id | type == "number"' <<<"$choice" >/dev/null; then
      gs=$(SEATCARD=$(jq -r .id <<<"$choice") guardread "$current")
    fi
    if [ "$(state "$c" "$gs")" != running ] || [ -n "$(blocknow "$c")" ]; then
      [ "$count" != 0 ] || echo wait
      break
    fi
    if ! row=$(pickone "$2"); then
      echo "conveyor: could not commit the pick of $choice" >&2
      [ "$count" != 0 ] || return 1
      break
    fi
    case $row in
      ''|wait|recheck*) [ "$count" != 0 ] || echo "$row"; break ;;
    esac
    echo "$row"
    count=$((count + 1))
    TURNBUILDING=$((TURNBUILDING + 1))
    TURNOWN+=$'\n'${row%% *}
    [ -z "$RUNNING" ] || RUNNING=$((RUNNING + 1))
    [[ $row == *' true' ]] || remaining=$((remaining - 1))
  done <<<"$choices"
}

pickone() { # <control at the guard reading>
  local n kind again card f l rec i old LANEOF='' BEYOND=''
  n=$(jq -r .id <<<"$choice") && kind=$(jq -r .kind <<<"$choice") && again=$(jq -r .again <<<"$choice") || return 1
  if [ -n "${TURNBUILDING:-}${LANESHELD:-}" ]; then
    LANEOF=$(jq -c '{(.kind): .lane}' <<<"$choice") || return 1
    if [ "${TURNBUILDING:-0}" -ge "${cap:-$CAP0}" ] && ! jq -e '.id | type == "number" and . > 0' <<<"$choice" >/dev/null; then BEYOND='main is red'; fi
    if [ "${TURNBUILDING:-0}" -ge "${cap:-$CAP0}" ] && jq -e '.now' <<<"$choice" >/dev/null; then BEYOND='control now'; fi
  fi
  : "$LANEOF" "$BEYOND" # Shared by the three card writers.
  pickcap "$current" "$1" || { [ "$?" = 3 ] || return 1; pickdrop "the cap leaves no free slot" "$n"; return; }
  if [ "$kind" = red ]; then REDONLY=$n redpick; return; fi
  if jq -e '.id | type == "string"' <<<"$choice" >/dev/null; then
    [ -n "$queued" ] || { echo wait; return 0; }
    rec=$(jq -ce '.cards | arrays' "$TACARDS") && i=$(jq -er --arg id "$n" "$PICKENTRIES | "'to_entries[] | select(.value.id == $id and (.value.held | not)) | .key' <<<"$rec") ||
      { exec {lock}>&-; echo wait; return 0; }
    if [ "$back" != '[]' ]; then
      old=$(jq -r --argjson i "$i" --argjson back "$back" '.[$i].card | strings | select(IN($back[]))' <<<"$rec") ||
        { exec {lock}>&-; return 1; }
      if [ -n "$old" ]; then
        # Give back the chosen card while its entry still names it. A branch retry can refresh the entry.
        if [[ $'\n'$retryids$'\n' == *$'\n'"$old"$'\n'* ]]; then tcretry "$old"
        else TACARDSHELD=1 DEPBACK=1 retry "$old" >/dev/null && partfreed "$old"; fi ||
          { exec {lock}>&-; echo "conveyor: could not give back card $old for the pick" >&2; return 1; }
        rec=$(jq -ce '.cards | arrays' "$TACARDS") || { exec {lock}>&-; return 1; }
      fi
    fi
    tctake "$rec" "$i" "$kind" "$lock"; return
  fi
  f=$(pickfields "$n" "$issues") || return 1
  roomwait "$n" || { echo wait; return 0; }
  while card="c$(date -u +%Y%m%dT%H%M%S)-$CTAG-$n"; [ "$(stdb ask hascard retried "$card")" = true ]; do sleep 1; done
  l=$(line "$card" "$n" picked ok "$f") && pickedput "$l" "$n" "$card" && echo "$card $n $again"
}
