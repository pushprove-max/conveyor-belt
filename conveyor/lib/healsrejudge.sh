# SPDX-License-Identifier: Apache-2.0
# The one-time pass that fills heal, the way of healing, on the self-heals list's entries written before the judge
# named it (healsput(), lib/followups.sh), and the pass after landings that closes the entries main now fixes
# (healsfixed()), and during upkeep the close of the entries a batch card that ended holds (healsbatchgone()), and the one-time mark
# of the entries dropped by hand that the check of 3 Dec 2026 found fixed (healscheck1203()). Sourced by lib/heals.sh.
# The most entries one judge call is given.
HEALSREJUDGEMAX=40
# The pid of the pass the loop started (healsrejudgeturn()), or none.
HEALSREJUDGER=''
# Whether the pass is due: its mark (HEALSHEALED, lib/paths.sh) is not written, and no pass failed in the last hour
# (HEALSHEALTRY, a file whose time is that of the last failure: it is kept across a restart of the loop).
healsrejudgedue() { [ "$(cat "$HEALSHEALED" 2>/dev/null)" != 1 ] && { [ ! -e "$HEALSHEALTRY" ] || ! p_newer "$HEALSHEALTRY" 3600; }; }
# The Self-heals upkeep job's call (turnupkeep(), lib/run.sh): the pass, when it is due and none the job started still runs, in the background, as
# healsonce() runs the sort: the judge's call takes minutes, and the loop (and its signal traps) never waits in it.
healsrejudgeturn() {
  healsrejudgedue || return 0 # skip a completed job: healsrejudge() reads it again under its lock
  [ -z "$HEALSREJUDGER" ] || ! p_jobruns "$HEALSREJUDGER" || return 0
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
  ACCT=${x[0]-}; if [ -n "${x[1]+x}" ]; then RACCT=${x[1]}; else unset RACCT; fi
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

# Of the batch cards and docs sweep cards known by <batched>... (each its issue number, or for a card with no GitHub
# issue its Tests page id, healsbatch()), each whose card ended them, as "<batched> TAB <card id>"; one held still
# prints nothing. Of the card records and the ended list (endedrecs(), lib/records.sh: an archived card's), the last end
# line (landed, pushed, closed or blocked) of the newest card of the issue, or of the newest card whose picked line names
# the Tests page entry (entry, tctake() in testaction.sh: the Tests page itself drops a landed card's entry, tcput()), else of the
# card the Tests page's entry of that id names (TACARDS: a card picked before picked lines named their entry; bug: its
# entries stayed held for good), ends them when it is pushed or work on main
# (TADONE, lib/paths.sh: landed, or closed for a reason that is no shut; shut() gives the entries back, healsfree(),
# lib/followups.sh). A blocked card, an open one, one given back (`retry` moves its lines to the retried file) and one
# not yet picked hold them still. One read of the records and the ended list for all of them, keyed by issue, card and
# entry in one jq pass (#3164: a read for each batch card took minutes in healsexpire). Fails when the
# records cannot be read.
healsbatchcards() { # <batched>...
  local r mapping=$TACARDS
  [ $# != 0 ] || return 0
  [ -e "$mapping" ] || mapping=/dev/null
  r=$(endedrecs && stdb ask lines cards) || return 1
  jq -Rrn --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" \
    --slurpfile mapping "$mapping" \
    'def done: .step == "pushed" or '"$TADONE"';
    ([$mapping[].cards | arrays | .[] | objects | select((.id | strings) and (.card | strings)) | {key: .id, value: .card}] | from_entries) as $ta
    | reduce (inputs | fromjson? | objects | select(.card | strings)) as $l ({i: {}, e: {}, c: {}, p: {}};
      (if $l.issue | type == "number" then ($l.issue | tostring) as $n | .i[$n] = $l.card
        | if $l.step | IN("landed", "pushed", "closed", "blocked") then .e[$n] = $l else . end else . end)
      | if $l.step | IN("landed", "pushed", "closed", "blocked") then .c[$l.card] = $l else . end
      | if $l.step == "picked" and ($l.entry | type == "string") then .p[$l.entry] = $l.card else . end) as $x
    | $ARGS.positional[] as $b
    | if $b | test("^[0-9]+$") then ($b | tonumber | tostring) as $n | $x.e[$n] | select(. != null and .card == $x.i[$n])
      else (($x.p[$b] | select(. != "")) // $ta[$b] // "") as $c | select($c != "") | $x.c[$c] | select(. != null) end
    | select(done) | "\($b)\t\(.card)"' --args "$@" <<<"$r"
}
# Keep the keys from before the read so a concurrent append always wakes the next scan.
healsscanfiles() {
  local path
  for path in "$STATE" "${READ_ENDED:-$ENDED}" "$TACARDS"; do
    [ ! -e "$path" ] || p_filekey "$path" || return 1
  done
}
# During upkeep (healsexpiry(), lib/heals.sh): the entries of <list> (the self-heals list or the docs list) that a batch
# card or docs sweep card holds (batched) leave it for the dropped record, with dropped {time, why: fixed, filed: that
# card's id, batch: its batched} (healsgone()), once that card has ended (healsbatchcards()): its change fixed them, and no other writer
# frees them. Under the list's lock, and for the docs list the self-heals list's too (the dropped record is written
# under it); a held lock leaves the list unchanged until the next check. Fails when the list or the records
# cannot be read, or the list cannot be written.
healsbatchgone() { # <list>
  local f=$1 key list
  [ -s "$f" ] || return 0
  ( flock -n 9 || exit 0
    [ "$f" = "$SELFHEALS" ] || { exec 7>>"$SELFHEALS.lock" && flock -n 7; } || exit 0
    key=$(healsscanfiles) && list=$(p_filekey "$f") || exit 1
    [ ! -f "$f.batchscan" ] || [ "$(<"$f.batchscan")" != "$key $list" ] || exit 0
    bs=$(jq -rs '[.[] | objects | .batched | select(. != null) | tostring | select(. != "")] | unique[]' "$f") || exit 1
    [ -n "$bs" ] || exit 0
    mapfile -t bs <<<"$bs"
    ends=$(healsbatchcards "${bs[@]}") || exit 1
    while IFS=$'\t' read -r b c; do
      [ -n "$b" ] && [ -n "$c" ] || continue
      ids=$(jq -cs --arg b "$b" '[.[] | objects | select(.batched != null and (.batched | tostring) == $b) | .id]' "$f") \
        && healsgone "$ids" fixed "$c" "$b" "$f" || exit 1
    done <<<"$ends"
    list=$(p_filekey "$f") && printf '%s %s\n' "$key" "$list" > "$f.batchscan" ) 9>>"$f.lock"
}

# The pass after landings that closes the open self-heals entries main now fixes (healsfixed()).
# The most judge calls one pass makes, each of at most HEALSREJUDGEMAX entries; the entries past them wait for the next pass.
HEALSFIXEDCALLS=3
# The pid of the pass the loop started (healsfixedturn()), or none.
HEALSFIXER=''
# Wait the pack's interval after a clean pass and one hour after a failure, across loop restarts.
healsfixeddue() {
  local interval=${HEALSFIXEDINTERVAL:-21600}
  { [ ! -e "$HEALSFIXEDTRY" ] || ! p_newer "$HEALSFIXEDTRY" 3600; } &&
    { [ "$interval" = 0 ] || [ ! -e "$HEALSFIXEDMARK.scan" ] || ! p_newer "$HEALSFIXEDMARK.scan" "$interval"; }
}
# The Self-heals upkeep job's call (turnupkeep(), lib/run.sh), beside healsrejudgeturn(): the pass, when it may run and none the job started still
# runs, in the background: the judge's call takes minutes, and the loop never waits in it.
healsfixedturn() {
  healsfixeddue || return 0
  [ -z "$HEALSFIXER" ] || ! p_jobruns "$HEALSFIXER" || return 0
  ( healsfixed ) 8>&- < /dev/null & HEALSFIXER=$!
}
# healsfixed(): the landed card records (step landed, result ok, a card id the judge's answer can name) after the mark
# (HEALSFIXEDMARK, lib/paths.sh: `<time> <card>...`, the cards of that second it finished; a mark of a time alone, as
# older code wrote it, names none) are read in (time, card) order: those of a later second, and those of the mark's
# second that it does not name, so a landing of that second appended after the pass, in any card order, is not skipped.
# Each is read with the files its commit changed (git diff-tree in main's checkout; a commit main cannot read changes
# none). A mark line of another shape fails the pass. With no mark it writes the newest landed time and its cards (or
# the start of 1970 for none) and checks nothing, so a first pass does not check the whole history. Then healsfixedpick() names the open entries to
# ask, and healsfixedask() asks the judge and closes the fixed ones. The mark then moves to the last landed line whose
# entries were all asked (with a `<card> <id>` line for each entry asked so far of a landed card not finished, when a
# pass asks only part of its entries). A failed step writes no mark, keeps the entries the calls before it closed, and touches
# HEALSFIXEDTRY, so the pass does not run again for an hour. One pass at a time (its own lock, HEALSFIXEDLOCK).
healsfixed() {
  local w fd rc=0
  { exec {fd}>>"$HEALSFIXEDLOCK"; } 2>/dev/null && flock -n "$fd" || return 0
  healsfixeddue || { exec {fd}>&-; return 0; }
  w=$(mktemp -d) || { exec {fd}>&-; : > "$HEALSFIXEDTRY"; return 1; }
  healsfixedrun "$w" || rc=1
  if [ -d "$w/wt" ]; then git -C "$MAIN" worktree remove --force "$w/wt" >/dev/null 2>&1; fi
  rm -r -f -- "$w"
  [ $rc != 0 ] || { exec {fd}>&-; return 0; }
  : > "$HEALSFIXEDTRY"; exec {fd}>&-
  echo "conveyor: the self-heals entries that landed cards fix could not all be checked, so the pass runs again in an hour" >&2; return 1
}
# The card ids healsfixed() reads (jq regex): the landed lines it reads, and the card a judge's FIXED line names.
HEALSCARDRE='[0-9A-Za-z_.-]{1,80}'
# The steps of healsfixed() in its folder <w>; fails when one fails.
healsfixedrun() { # <w>
  local w=$1 key cursor scan=$HEALSFIXEDMARK.scan list=''
  key=$(healsscanfiles) || return 1
  [ ! -e "$SELFHEALS" ] || list=$(p_filekey "$SELFHEALS") || return 1
  if [ -f "$scan" ] && [ -f "$HEALSFIXEDMARK" ]; then
    cursor=$(p_filekey "$HEALSFIXEDMARK") || return 1
    [ "$(<"$scan")" != "$key $list $cursor" ] || return 0
  fi
  healsfixedscan "$w" || return 1
  # A capped pass owes another page even if no files change. Only start its cooldown.
  if [ -f "$w/pick" ] && jq -e '.stop' "$w/pick" >/dev/null; then
    : > "$scan"
  else
    if [ -f "$w/listkey" ]; then list=$(<"$w/listkey"); fi
    cursor=$(p_filekey "$HEALSFIXEDMARK") && printf '%s %s %s\n' "$key" "$list" "$cursor" > "$scan"
  fi
}
healsfixedscan() { # <w>
  local w=$1 mark s fl sub l rev
  mark=$(head -n 1 "$HEALSFIXEDMARK" 2>/dev/null) || mark=''
  turncards history | jq -Rc --arg cre "$HEALSCARDRE" 'fromjson? | objects | select(.step == "landed" and .result == "ok" and (.card | strings | test("^" + $cre + "$"))
    and (.sha | strings | test("^[0-9a-f]{4,64}$")) and (.time | type) == "string") | {card, sha, time}' | jq -sc 'sort_by(.time, .card)' > "$w/landed" || return 1
  if [ -z "$mark" ]; then jq -r 'last.time as $t | if $t == null then "1970-01-01T00:00:00Z" else ([$t, (.[] | select(.time == $t) | .card)] | join(" ")) end' "$w/landed" > "$HEALSFIXEDMARK"; return; fi
  [[ $mark =~ ^[^[:space:]]+( [^[:space:]]+)*$ ]] || { echo "conveyor: line 1 of $HEALSFIXEDMARK is not <time> [<card>...]: $mark" >&2; return 1; }
  : > "$w/lands"
  while IFS= read -r l; do
    s=$(jq -r .sha <<<"$l") || return 1
    fl=$(git -C "$MAIN" diff-tree --no-commit-id --name-only -r "$s" 2>/dev/null) || { fl=''; echo "conveyor: main has no commit $s of landed card $(jq -r .card <<<"$l"), so no entry is checked for it" >&2; }
    sub=$(git -C "$MAIN" show -s --format=%s "$s" 2>/dev/null) || sub=''
    jq -c --arg f "$fl" --arg s "$sub" '. + {files: ($f | split("\n") | map(select(. != ""))), subject: $s}' <<<"$l" >> "$w/lands" || return 1
  done < <(jq -c --arg m "$mark" '($m | split(" ")) as [$t] | ($m | split(" ") | .[1:]) as $c | .[] | select(.time > $t or (.time == $t and (IN(.card; $c[]) | not)))' "$w/landed")
  [ -s "$w/lands" ] || return 0
  # The mark's lines after the first: `<card> <id>`, an entry an earlier pass asked of that landed card. A line of an
  # id alone (no card: the mark's shape before) is dropped, so that entry is asked again once; any other line fails.
  tail -n +2 "$HEALSFIXEDMARK" | jq -Rsc --arg f "$HEALSFIXEDMARK" 'split("\n") | to_entries | map(.value as $v | select($v != "")
    | if $v | test("^[^[:space:]]+ h[0-9A-Za-z-]{1,40}$") then $v | split(" ") | {card: .[0], id: .[1]} elif $v | test("^h[0-9A-Za-z-]{1,40}$") then empty
      else error("conveyor: line \(.key + 2) of \($f) is not <card> <id>: \($v)") end)' > "$w/done" || return 1
  rev=$(git -C "$MAIN" rev-parse HEAD) && healsfixedpick "$w" "$mark" "$rev" || return 1
  if [ "$(jq '.ask | length' "$w/pick")" != 0 ]; then healsfixedask "$w" "$rev" || return 1; fi
  jq -r --arg m "$mark" '(.last // $m), (.done[] | "\(.card) \(.id)")' "$w/pick" > "$w/mark" && mv -f "$w/mark" "$HEALSFIXEDMARK"
}
# jq, after HEALSONE (lib/paths.sh) and AREAJQ (lib/areas.sh), with $qre from pylib/healaudit.py (QUOTE_RE): of a
# finding's text (made one line), the code line its proof quotes, as proofline() (lib/excerpts.sh) reads it: the last
# `At <file>:<line>: `<text>``, its text up to the last backtick, as [{file, text}] ([] for none), and the files it
# names: the file it names first (fileof(), as a batch reads it, so `R1 [P2] `a.sh:1`:` names a.sh) and each file of an
# `At <file>:<line>:` part.
# An explicit proof can also name a root file with no extension, such as Makefile.
HEALSFIXEDJQ='def fixpath: if (ltrimstr("./") | test("^[^/]+$") and . != "." and . != "..") then ltrimstr("./")
    else repopath($cards) | select(startswith("/") | not) end;
  def fixquotes: [match($qre) | {file: (.captures[0].string | fixpath), text: (.captures[1].string | one)} | select(.text != "")];
  def fixfiles: [fileof(null; $cards), (scan("At ([A-Za-z0-9_./-]+):[0-9]{1,9}:") | .[0] | fixpath)] | map(strings) | unique;'
# The entries healsfixed() asks the judge about, in <w>/pick: {ask: [{id, finding, cards: [{card, subject, sha}]}], last:
# the `<time> <card>...` of the last landed line of <w>/lands whose entries are all in ask (each card of that second the
# mark <mark> or this pass finished), or null, part: null or the [{card, id}] this pass asked of the landed line after
# last (below), done: the [{card, id}] the mark keeps, those of <w>/done whose card this pass did not finish and part}. An entry is an open one of the self-heals list (no batch card holds it;
# effect other than harm) that names a file a landed card changed. It is not asked when the line its proof quotes is still in that
# file in main's checkout (a line that holds the text, white space made one space), when it quotes none, or when
# the judge already said OPEN for that entry and that version of the quoted file.
# It is asked with each card of <w>/lands (in time order, those past the limit too: main as the judge reads it holds
# each of them) that changed a file it names, and the judge names the one that fixed it: neither the card that removed
# the quoted line nor the last card that changed the file is sure to be that card, and when a change made outside
# them fixed it, none is. At most HEALSREJUDGEMAX
# times HEALSFIXEDCALLS entries: a landed line whose entries would pass that waits for the next pass. When the first
# landed line a pass does not finish has more, the first of them are asked and part names them with that line's card;
# the mark's file (<w>/done, [{card, id}]) names what earlier passes asked of each card, which a pass does not ask
# again of that card alone (a line of another card, one whose record came later, asks it again with that card), and
# the mark keeps its time, so the next pass asks the rest.
healsfixedpick() { # <w> <mark> <commit>
  local w=$1 m=$2 rev=$3 p qre blob
  if [ -e "$HEALSFIXEDMARK.open" ]; then
    cat "$HEALSFIXEDMARK.open" > "$w/open" || return 1
  else echo '{}' > "$w/open"; fi
  if [ -e "$SELFHEALS" ]; then
    qre=$(PYTHONPATH=$CODE python3 -S -m pylib.healaudit --quote-re) || return 1
    jq -c --arg qre "$qre" --arg cards "$CARDS" --slurpfile l "$w/lands" "$HEALSONE$AREAJQ$HEALSFIXEDJQ"'([$l[].files[]] | unique) as $all | select(type == "object" and .batched == null and .effect != "harm" and (.id | type) == "string")
      | ((.finding | strings) // "") as $t | {id, finding: ($t | one), quote: ($t | fixquotes[]), files: ($t | fixfiles)} | select(any(.files[]; IN($all[])))' "$SELFHEALS" > "$w/entries" || return 1
  else : > "$w/entries"; fi
  while IFS= read -r p; do
    blob=$(git -C "$MAIN" ls-tree "$rev" -- "$p" | awk '$2 == "blob" {print $3}') || return 1
    { [ -z "$blob" ] || git -C "$MAIN" cat-file blob "$blob"; } | jq -Rsc --arg p "$p" --arg blob "$blob" "$HEALSONE"'{($p): {blob: $blob, lines: (split("\n") | map(one))}}' || return 1
  done < <(jq -r '.quote.file' "$w/entries" | sort -u) | jq -sc 'add // {}' > "$w/texts" || return 1
  jq -cn --slurpfile open "$w/open" --slurpfile e "$w/entries" --slurpfile l "$w/lands" --slurpfile x "$w/texts" --slurpfile was "$w/done" --arg m "$m" --argjson cap $((HEALSREJUDGEMAX * HEALSFIXEDCALLS)) '$x[0] as $x | $was[0] as $was
    | [$e[] | .quote as $q | .blob = $x[$q.file].blob | select($open[0][.id] != .blob and (any($x[$q.file].lines[]; contains($q.text)) | not))] as $need
    | reduce $l[] as $d ({ask: [], last: null, part: null, stop: false, took: [], lt: ($m | split(" ") | .[0]), lc: ($m | split(" ") | .[1:])}; if .stop then . else (.ask | map(.id)) as $have
      | [$need[] | select(any(.files[]; IN($d.files[])) and (IN(.id; $have[]) | not) and (IN({card: $d.card, id}; $was[]) | not))] as $n
      | if (.ask | length) + ($n | length) <= $cap then .ask += $n | .took += [$d.card]
          | (if .lt == $d.time then .lc += [$d.card] else .lt = $d.time | .lc = [$d.card] end) | .last = ([.lt] + .lc | join(" "))
        elif (.ask | length) > 0 then .stop = true
        else .ask = $n[0:$cap] | .part = ($n[0:$cap] | map({card: $d.card, id})) | .stop = true end end)
    | .done = [(.took as $t | $was[] | select(IN(.card; $t[]) | not)), (.part // [])[]]
    | .ask |= map(. as $a | {id, finding, blob, cards: [$l[] | select(any(.files[]; IN($a.files[]))) | {card, subject, sha}]})
    | del(.took, .lt, .lc)' > "$w/pick" || return 1
  [ "$(jq '.part == null' "$w/pick")" = true ] || echo "conveyor: a landed card names more self-heals entries than a pass asks about; the next pass asks the rest" >&2
}
# The judge calls of healsfixed() (judgecall(), lib/review.sh, as healsrejudge() calls it, in a worktree of main at
# <w>/wt), at most HEALSREJUDGEMAX entries a call. Each card an entry is asked with is named with the file that holds
# its commit's change (git show), in the worktree's folder .conveyor-landed: a Claude or OpenCode judge has no shell, so it
# cannot read main's history, and only the changes tell which card fixed an entry. An entry the call's answer gives exactly one line `<id> FIXED <card>`,
# with <card> one of the cards it was asked with, leaves the list (healsgone() <ids> fixed <card>, under the list's
# lock, only when still open and not harm); OPEN, FIXED with no card or another card, no line, two lines or any other line
# leaves it open. A failed call stops the calls, closes those of the calls before it, and fails.
healsfixedask() { # <w> <commit>
  local w=$1 n i rc=0 x k s ACCT RACCT
  n=$(jq '.ask | length' "$w/pick") || return 1
  mapfile -t x < <(SEATCARD='' cardaccts "$(ctl 2>/dev/null)")
  # shellcheck disable=SC2034 # ACCT and RACCT are read by judgecall() in lib/review.sh: the accounts a card started now would use
  ACCT=${x[0]-}; if [ -n "${x[1]+x}" ]; then RACCT=${x[1]}; else unset RACCT; fi
  git -C "$MAIN" worktree add -q --detach "$w/wt" "$2" >/dev/null 2>&1 || return 1
  for ((i = 0; rc == 0 && i < n; i += HEALSREJUDGEMAX)); do
    rm -f "$w/wt.judge"
    # Written again for each call, in a folder that ignores itself: each try of judgecall() cleans the worktree (git
    # clean, judgetry()), which keeps ignored files, and a try after a stall runs the same prompt with no call here.
    rm -rf "$w/wt/.conveyor-landed" && mkdir "$w/wt/.conveyor-landed" && echo '*' > "$w/wt/.conveyor-landed/.gitignore" || { rc=1; break; }
    while IFS= read -r s; do
      git -C "$MAIN" show --format= --no-color --no-ext-diff --no-renames "$s" > "$w/wt/.conveyor-landed/$s.diff" || { rc=1; break; }
    done < <(jq -r --argjson i "$i" --argjson m "$HEALSREJUDGEMAX" '[.ask[$i:$i + $m][].cards[].sha] | unique[]' "$w/pick")
    [ $rc = 0 ] || break
    jq -r --argjson i "$i" --argjson m "$HEALSREJUDGEMAX" --arg d "$w/wt/.conveyor-landed" '.ask[$i:$i + $m][] | "\(.id): \(.finding)",
      (.cards[] | "  Landed card: \(.card): \(.subject); its change (git show) is the file \($d)/\(.sha).diff")' "$w/pick" > "$w/asked" || { rc=1; break; }
    CALLSTEP=sort CALLACT='the judge says which self-heals entries main now fixes' judgecall "$w/wt" "$(healsfixedprompt)" "# The entries"$'\n'"$(<"$w/asked")" >/dev/null || { rc=1; break; }
    jq -cRn --slurpfile a "$w/pick" --argjson i "$i" --argjson m "$HEALSREJUDGEMAX" --arg cre "$HEALSCARDRE" '$a[0].ask[$i:$i + $m] as $b
      | [inputs | gsub("^([[:space:]`*-]|[0-9]+[.)])+|[[:space:]`*.]+$"; "") | capture("^(?<id>h[0-9A-Za-z-]{1,40}):?[[:space:]]+(?:(?<v>FIXED)[[:space:]]+(?<c>" + $cre + ")|(?<o>OPEN))$")]
      | group_by(.id) | map(select(length == 1) | .[0]) as $f
      | $b[] | . as $e | ($f[] | select(.id == $e.id)) as $r
      | if $r.o == "OPEN" then {id, blob} else select(any(.cards[]; .card == $r.c)) | {id, card: $r.c} end' "$w/wt.judge" >> "$w/answers" || { rc=1; break; }
  done
  if [ -s "$w/answers" ]; then
    jq -c 'select(.card)' "$w/answers" > "$w/fixed" || return 1
    jq -sc --slurpfile old "$w/open" --slurpfile live "$SELFHEALS" '
      (reduce .[] as $a ($old[0]; .[$a.id] = $a.blob)) as $memo
      | reduce ($live[] | objects | .id | strings) as $id ({}; if $memo[$id] != null then .[$id] = $memo[$id] else . end)' "$w/answers" > "$HEALSFIXEDMARK.open.new" &&
      mv -f "$HEALSFIXEDMARK.open.new" "$HEALSFIXEDMARK.open" || rc=1
  fi
  [ -s "$w/fixed" ] || return $rc
  ( flock -w 30 9 || exit 1
    k=$(wc -l < "$SELFHEALS") || exit 1
    # Each process substitution closes the lock's fd 9 first: the shell does not wait for it to end, and one still
    # running held the lock past this block, so healsexpire() (flock -n) expired nothing.
    while IFS= read -r x; do
      ids=$(jq -c --arg c "$x" --slurpfile live "$SELFHEALS" '[.[] | select(.card == $c) | .id] - [$live[] | objects | select(.effect == "harm") | .id]' \
        <(exec 9>&-; jq -sc . "$w/fixed")) || exit 1
      healsgone "$ids" fixed "$x" || exit 1
    done < <(exec 9>&-; jq -rs 'map(.card) | unique[]' "$w/fixed")
    p_filekey "$SELFHEALS" > "$w/listkey" || exit 1
    echo "conveyor: closed $((k - $(wc -l < "$SELFHEALS"))) entries of the self-heals list that main now fixes" >&2 ) 9>>"$SELFHEALS.lock" || rc=1
  return $rc
}
# What the judge is told in healsfixed(): the entries follow it.
healsfixedprompt() {
  printf '%s\n' 'Each entry at the end of this message is an open finding on the self-heals list of this project, with a
`Landed card:` line for each card that just landed on main and changed a file the finding names: its id, its
commit'"'"'s subject and the file that holds its commit'"'"'s change (`git show`). Read the code each finding names, as it stands in this worktree (main), and each card'"'"'s change in its file, in parts if it is large.
Do not run tests or builds, and change nothing.' \
    'Say whether main still has the problem each finding describes: FIXED when the code no longer has it, with the id of
the card, of those the entry names, whose change fixed it; OPEN when main still has it, or you cannot tell, or none of
those cards'"'"' changes fixed it (a change made outside them did).' \
    'Answer with exactly one line for each entry, in order, and no other line:
`<id> FIXED <card>` or `<id> OPEN`'
}
# The Self-heals upkeep job's call (turnupkeep(), lib/run.sh), once: the entries the check of 3 Dec 2026 found fixed, which the owner dropped by hand
# (`heals drop`, with dropped.why dropped and no reason), become fixed by that check, as healscheckrun()
# (lib/healscheck.sh) records one. For each line {id, file, why} of HEALSCHECK1203 (lib/paths.sh), the dropped record
# (HEALSDROPPED) with that id and dropped.why dropped gets dropped.why fixed and check {run: check-20261203, time: its
# dropped time, why: the line's why}; no other record changes. Under the list's lock, then the mark HEALSCHECK1203DONE;
# while another process holds that lock, nothing changes and no mark is written, so a later job does it.
# No file: nothing changes and no mark is written. A line that is not such an object (a blank one too) changes nothing,
# writes no mark and fails, naming the line.
healscheck1203() {
  [ ! -e "$HEALSCHECK1203DONE" ] && [ -e "$HEALSCHECK1203" ] || return 0
  ( flock -n 9 || exit 0 # a writer holds the list (`heals batch` across its GitHub calls): the next upkeep job tries again, as healsexpire() does
    [ ! -e "$HEALSCHECK1203DONE" ] || exit 0
    m=$(jq -nRc '[inputs] | to_entries | map((.key + 1) as $n | (.value | try fromjson catch null) as $e
      | if ($e | type) == "object" and ($e | keys - ["id", "file", "why"] | length) == 0 and ($e.id | type) == "string"
          and ($e.id | test("^h[0-9A-Za-z-]{1,40}$")) and ($e.why | type) == "string" and ($e.why | length) > 0
          and ($e.file == null or ($e.file | type) == "string") then {key: $e.id, value: $e.why} else {bad: $n} end)
      | (map(.bad | numbers) | first) as $b | if $b then $b else from_entries end' < "$HEALSCHECK1203") \
      || { echo "conveyor: $HEALSCHECK1203 could not be read; no dropped entry marked fixed" >&2; exit 1; }
    [[ $m != [0-9]* ]] || { echo "conveyor: $HEALSCHECK1203 line $m is not {id, file, why}; no dropped entry marked fixed" >&2; exit 1; }
    if [ -s "$HEALSDROPPED" ]; then
      jq -c --argjson m "$m" 'if type == "object" and (.id | type) == "string" and $m[.id] != null and (.dropped | type) == "object" and .dropped.why == "dropped"
        then .dropped.why = "fixed" | .check = {run: "check-20261203", time: .dropped.time, why: $m[.id]} else . end' "$HEALSDROPPED" > "$HEALSDROPPED.new" \
        && mv -f "$HEALSDROPPED.new" "$HEALSDROPPED" || { rm -f "$HEALSDROPPED.new"; echo "conveyor: the dropped record could not be written; no dropped entry marked fixed" >&2; exit 1; }
    fi
    : > "$HEALSCHECK1203DONE" ) 9>>"$SELFHEALS.lock"
}
