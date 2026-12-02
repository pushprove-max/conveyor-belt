# SPDX-License-Identifier: Apache-2.0
# The one-time pass that fills heal, the way of healing, on the self-heals list's entries written before the judge
# named it (healsput(), lib/followups.sh). Sourced by lib/heals.sh.
# The most entries one judge call is given.
HEALSREJUDGEMAX=40
# The pid of the pass the loop started (healsrejudgeturn()), or none.
HEALSREJUDGER=''
# Whether the pass is due: its mark (HEALSHEALED, lib/paths.sh) is not written, and no pass failed in the last hour
# (HEALSHEALTRY, a file whose time is that of the last failure: it is kept across a restart of the loop).
healsrejudgedue() { [ "$(cat "$HEALSHEALED" 2>/dev/null)" != 1 ] && { [ ! -e "$HEALSHEALTRY" ] || ! p_newer "$HEALSHEALTRY" 3600; }; }
# turnask()'s call (lib/run.sh): the pass, when it is due and none the loop started still runs, in the background, as
# healsonce() runs the sort: the judge's call takes minutes, and the loop's turn (and its signal traps) never waits in it.
healsrejudgeturn() {
  healsrejudgedue || return 0 # only to start no job at each turn once it is done: healsrejudge() reads it again under its lock
  [ -z "$HEALSREJUDGER" ] || ! jobs -rp | grep -x "$HEALSREJUDGER" > /dev/null || return 0
  ( healsrejudge ) 8>&- < /dev/null & HEALSREJUDGER=$!
}
# healsrejudge(): each open entry of the self-heals list (no batch card holds it) of effect self-heals (an entry with no
# effect is one) whose way of healing is null (healof, HEALOFJQ in lib/heals.sh) goes to the judge (judgeseat(),
# lib/control.sh, as healsjudge() calls it), at most HEALSREJUDGEMAX entries a call, in list order, outside the list's
# lock. Each answer that names one of the five ways (an entry it gave exactly one such line) is then written as heal
# under the list's lock (SELFHEALS.lock, as healsadd() takes it), only on an entry that is still there, still open and
# self-heals, and still has no way; the others stay as they are. It says on stderr how many it filled. The mark is
# written when every call answered, so the loop stops calling it; a pass with none to send writes it with no call and
# says nothing. A failed call (or a list that cannot be read or written) writes no mark, keeps the answers of the calls
# before it, and touches HEALSHEALTRY, so the pass does not run again for an hour. One pass at a time (its own lock): a
# pass started while another runs (as after a restart of the loop) does nothing.
healsrejudge() {
  local f=$SELFHEALS w n i rc=0 x fd ACCT RACCT
  # Whether the pass is due is read only under its lock: a pass that ended between a read before it and the lock
  # (as an old loop's, after a restart) may have written the mark or the retry time.
  { exec {fd}>>"$HEALSHEALED.lock"; } 2>/dev/null && flock -n "$fd" || return 0
  healsrejudgedue || { exec {fd}>&-; return 0; }
  w=$(mktemp -d) || { exec {fd}>&-; : > "$HEALSHEALTRY"; return 1; }
  # A jq filter of a list line: an entry the pass fills.
  local q="$HEALOFJQ"'def unhealed: type == "object" and .batched == null and (.effect // "self-heals") == "self-heals"
    and (.id | type) == "string" and healof == null;'
  # The entries go to jq as a file, never as one argument: a list of some hundred entries passes Linux's 128 KiB limit.
  if [ ! -e "$f" ]; then echo '[]' > "$w/all"
  elif ! jq -cs "$HEALSONE$q"'[.[] | select(unhealed) | {id, finding: (.finding | strings // "" | one), why: (.why | strings // "" | one)}]' "$f" > "$w/all" 2>/dev/null; then
    rm -r -f -- "$w"; exec {fd}>&-; : > "$HEALSHEALTRY"; echo "conveyor: the self-heals list could not be read, so no heal was filled" >&2; return 1
  fi
  n=$(jq length "$w/all")
  if [ "$n" = 0 ]; then rm -r -f -- "$w"; echo 1 > "$HEALSHEALED" || rc=1; exec {fd}>&-; return $rc; fi
  : > "$w/answers"
  mapfile -t x < <(SEATCARD='' cardaccts "$(ctl 2>/dev/null)")
  # shellcheck disable=SC2034 # ACCT and RACCT are read by judgecall() in lib/review.sh: the accounts a card started now would use
  ACCT=${x[0]-} RACCT=${x[1]-}
  git -C "$MAIN" worktree add -q --detach "$w/wt" >/dev/null 2>&1 || rc=1
  for ((i = 0; rc == 0 && i < n; i += HEALSREJUDGEMAX)); do
    rm -f "$w/wt.judge"
    jq -r --argjson i "$i" --argjson m "$HEALSREJUDGEMAX" '.[$i:$i + $m] | to_entries[] | "F\(.key + 1) \(.value.finding) (the judge'"'"'s reason: \(.value.why))"' "$w/all" > "$w/asked" || { rc=1; break; }
    CALLSTEP=sort CALLACT='the judge names how each self-heals finding heals' judgecall "$w/wt" "$(healsrejudgeprompt)" "# The findings"$'\n'"$(<"$w/asked")" >/dev/null || { rc=1; break; }
    # A line names one finding of this call (F1 to the call's count) and one of the five ways; a finding given two lines gets none.
    jq -cRn --slurpfile a "$w/all" --argjson i "$i" --argjson m "$HEALSREJUDGEMAX" "$HEALOFJQ"'$a[0][$i:$i + $m] as $b
      | [inputs | gsub("^([[:space:]`*-]|[0-9]+[.)])+|[[:space:]`*.]+$"; "")
      | capture("^F(?<n>[0-9]+):?[[:space:]]+(?<h>[A-Za-z]+)$") | {n: (.n | tonumber), heal: (.h | ascii_downcase)}
      | select(({heal} | healof) == .heal)] | group_by(.n) | map(select(length == 1) | .[0])[]
      | select(.n >= 1 and .n <= ($b | length)) | {id: $b[.n - 1].id, heal}' "$w/wt.judge" >> "$w/answers" 2>/dev/null || { rc=1; break; }
  done
  git -C "$MAIN" worktree remove --force "$w/wt" >/dev/null 2>&1
  ( flock -w 30 9 || exit 1
    q+='def fill($m): if unhealed and $m[.id] != null then .heal = $m[.id] else . end;'
    jq -cs 'map({(.id): .heal}) | add // {}' "$w/answers" > "$w/map" || exit 1
    k=0; [ ! -s "$f" ] || k=$(jq -n --slurpfile m "$w/map" "$q"'$m[0] as $m | [inputs | select(unhealed and $m[.id] != null)] | length' "$f") || exit 1
    [ "$k" = 0 ] || { jq -c --slurpfile m "$w/map" "$q"'fill($m[0])' "$f" > "$f.new" && mv -f "$f.new" "$f"; } || { rm -f "$f.new"; exit 1; }
    echo "conveyor: filled heal on $k entries of the self-heals list" >&2 ) 9>>"$f.lock" || rc=1
  rm -r -f -- "$w"
  [ $rc != 0 ] || { echo 1 > "$HEALSHEALED" && exec {fd}>&- && return 0; }
  : > "$HEALSHEALTRY"; exec {fd}>&-
  echo "conveyor: the judge could not name the way of healing of every self-heals entry, so the pass runs again in an hour" >&2; return 1
}
# What the judge is told in healsrejudge(): the findings follow it.
healsrejudgeprompt() {
  printf '%s\n' 'Each finding at the end of this message is on the self-heals list of this project: a review judge sorted it as
self-heals (its failure does no harm and heals by itself), with the reason that follows it, before judges named how it heals.
Read the code a finding names, as it stands in this worktree (main), when you need it. Do not run tests or builds, and change nothing.' \
    "Name how each finding's failure heals: $HEALWAYS." \
    'Answer with exactly one line for each finding, in order, and no other line:
`F<n>: <wait | again | text | extra | docs>`'
}
