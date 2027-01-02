# SPDX-License-Identifier: Apache-2.0
# The hourly archive run beside the picks (run()): the lines of finished cards whose last line is
# over ARCHIVE_DAYS old leave the live records for the archive (ARCHIVE, archrecs(), lib/records.sh), at most
# ARCHIVE_BATCH cards a run, the oldest last line first. The cards are those of the card records: a card given back by
# `retry` has its lines in the retried file alone, where prior() (lib/issues.sh) finds its kept work for the next
# card of its issue, and they stay there. A finished card is one that landed and was pushed (and, with a GitHub issue,
# whose issue the push closed or checked: its issue line), so the push and its batch rule (pushone(), batchdue(),
# lib/push.sh) still find a landing not pushed yet; when it was pushed to a pull request (its pushed line names one:
# pr), also one whose landed commit origin's default branch holds (its pull request merged), whatever Land as is now,
# so Merge PR idle (idleone()) and the run before its merge (pushtests(), lib/pushrun.sh) still find the landings the
# pull request holds after Land as goes to main and back; or a split part shut as done on main (its landed line holds
# done "main" and no commit, so no push follows: partdone(), lib/partwait.sh); or one whose last end line (landed, closed,
# blocked) is a closed one: closed, shut, or blocked and then shut. Its lines in the card records go to
# cards-YYYY-MM.jsonl.gz and its lines in the retried file to retried-YYYY-MM.jsonl.gz (the month of its last line),
# each run one gzip member more; a landed card goes to the landed list (LANDEDTSV), and the end lines and test lines
# of a card of the card records to the ended list (ENDED), so the pick, the Tests page's pick and its history,
# umbrellas(), the main-red fix cards, the land-branch command and retry still know it ended.
# At startup the run is due when ARCHLAST is over ARCHEVERY seconds old (or missing), or the last run left cards to move: the
# file holds how many it left. A run with nothing to move changes no file's bytes (ARCHLAST's time alone).
ARCHLAST=$ARCHIVE/last
# The selection, of the card records' text (jq -n -R, each line an input; $off: the landed commits origin's default
# branch does not hold, one a line; read only for a card pushed to a pull request): {left, cards: {<card>: <month>}, landed: [the landed list's lines]}. A line that is no
# object with a card stays live. A card whose lines name a follow-up issue (followups) that has not ended stays live
# too: the readers of the live records alone (the dependency checks of onlyreport(), lib/issuereader.sh, and of the views)
# find a follow-up through its parent's lines (control's deps reads the ended list too, as the pick does), and its own
# follow-ups through its lines (ups(), DEPS in lib/prompts.sh). A follow-up has ended once a card of it landed or was pushed, in the records or in $gone (the
# issues of the landed list and of the ended list's landed and pushed lines, one a line), or GitHub says its issue is
# closed (archiverun() adds those to $gone), and none of its own follow-ups holds ($hold: the follow-ups not ended,
# and the issues whose lines name one held, through the chain). One with no such card that is still open (no card
# yet, building, blocked, a card shut) holds its parent live. ask: the follow-ups not ended that a card past the cut
# waits on ($reach: its follow-ups and theirs, through the chain), for archiverun() to ask GitHub about; never one only
# a recent card waits on, as it cannot free a card this run (bug: such ones were asked too). Bug: one closed on GitHub with no card, one withdrawn
# (unfile(), lib/followups.sh) or one closed as already done (closed()) held its parent live for ever.
# A card blocked as its filing of follow-ups failed (filingfail, read from jq/rows.jq) stays live, pushed or not,
# until a later landed or closed line of it: the Foreman's blocked list shows that failure (bug: it was moved out).
# shellcheck disable=SC2016 # jq's own variables
ARCHPICK=$(sed -n '/^def filingfail:/,/;$/p' "$CODE/jq/rows.jq")'
(now - $days * 86400 | todate) as $cut | ($off | split("\n") | map(select(. != "")) | INDEX(.)) as $off
  | [inputs | fromjson? | objects | select((.card | type) == "string" and (.time | type) == "string")]
  | ([.[] | select(.step | IN("landed", "pushed")) | .issue | numbers | tostring] + ($gone | split("\n")) | map(select(. != "")) | INDEX(.)) as $fin
  | [.[] | {i: (.issue | numbers | tostring), f: [.followups | arrays | .[] | numbers | tostring]} | select(.f != [])] as $fl
  | ([$fl[].f[] | select($fin[.] == null)] | unique) as $base
  | ($base | INDEX(.)
     | until(. as $h | [$fl[] | select($h[.i] == null and any(.f[]; $h[.] != null))] == [];
         . as $h | . + ([$fl[] | select($h[.i] == null and any(.f[]; $h[.] != null)) | .i] | INDEX(.)))) as $hold
  | ([group_by(.card)[] | select((map(.time) | max) < $cut) | .[] | .followups | arrays | .[] | numbers | tostring] | INDEX(.)
     | until(. as $r | [$fl[] | select($r[.i] != null) | .f[] | select($r[.] == null)] == [];
         . as $r | . + ([$fl[] | select($r[.i] != null) | .f[] | select($r[.] == null)] | INDEX(.)))) as $reach
  | group_by(.card)
  | map((map(.time) | max) as $t | select($t < $cut and all(.[] | .followups | arrays | .[] | numbers; $hold[tostring] == null)
      and (. as $l | any(range(length); . as $i | $l[$i] | filingfail and ($l[$i + 1:] | all(.step | IN("landed", "closed") | not))) | not)
      and (if any(.step == "landed" and .done == "main") then true
        elif any(.step == "landed") then any(.step == "pushed") and (.[0].issue == 0 or any(.step == "issue"))
          and ((any(.[]; .step == "pushed" and (.pr | numbers)) | not) or all(.[] | select(.step == "landed"); $off[.sha | tostring] == null))
        else ([.[] | select(.step | IN("landed", "closed", "blocked"))] | last | .step) == "closed" end))
      | {card: .[0].card, t: $t, l: (map(select(.step == "landed")) | last)}) | sort_by(.t)
  | {left: ([length - $batch, 0] | max), cards: (.[:$batch] | map({key: .card, value: .t[:7]}) | from_entries),
     landed: [.[:$batch][] | .l | objects | "\(.card)\t\(.issue)\t\(.sha)\t\(.time)"], ask: [$base[] | select($reach[.] != null)]}'
# The pick of the archive run in <folder> (archiverun()): ARCHPICK on its read, off and gone files, into <folder>/pick.
archpick() { # <folder>
  jq -cnR --argjson days "$ARCHIVE_DAYS" --argjson batch "$ARCHIVE_BATCH" --rawfile off "$1/off" --rawfile gone "$1/gone" "$ARCHPICK" < "$1/read" > "$1/pick"
}
# The lines of a moved card that the ended list keeps (ENDED, lib/records.sh): what its readers ask of an ended card,
# whole, a split part's amend lines on its split card among them (partamend(), lib/partwait.sh: partrestore() reads
# them); and its test, bugproof and review lines as the Tests page reads them (TESTLINE, lib/testfiles.sh), so its
# test runs stay in the page's history (testlines()).
ENDSEL='(.step | IN("picked", "landed", "relnotes", "pushed", "issue", "closed", "blocked", "split", "amend")) or .followups != null or .grown != null'
ENDTEST='select(.step | IN("test", "bugproof", "review"))'
# Each line of a records file as `<month>\t<line>` when its card moves ($m: the selection's cards), else `-\t<line>`.
# shellcheck disable=SC2016 # jq's own variables
ARCHTAG='. as $l | ((fromjson? | objects | .card | strings) as $c | $m[0][$c]) // "-" | "\(.)\t\($l)"'
# The tagged lines of <file> into <folder>/<tag>: one file a month moved, and `-` for those kept. <tag filter>: the
# jq filter that tags a line, $m its map (ARCHTAG when not given).
archsplit() { # <file> <map> <folder> [<tag filter>]
  # Subshell resets caught traps before the pipeline runs in bash 5.3 (see pushunpushed(), lib/push.sh).
  ( mkdir -p "$3" && : > "$3/-" && jq -rR --slurpfile m "$2" "${4:-$ARCHTAG}" "$1" | LC_ALL=C awk -F'\t' -v d="$3" '{ t = $1; sub(/^[^\t]*\t/, ""); print > (d "/" t) }' )
}
# Appends the output of <command> to <file>. When it fails (a full disk), <file> is cut back to its size before (dd
# with no input cuts it at its seek, and needs no free space), or removed when it was new, so no part of a gzip member
# or a line stays for the next run to append after. Fails when the command did; a file not cut back is said on stderr.
# Bug: a failed append left a truncated gzip member, and the next run's member went after it.
archappend() { # <file> <command> [args]
  local f=$1 n=-1
  shift
  [ ! -e "$f" ] || { n=$(wc -c < "$f") && n=$((n)); } || return 1
  "$@" >> "$f" && return 0
  if [ "$n" -lt 0 ]; then rm -f -- "$f"; else dd if=/dev/null of="$f" bs=1 seek="$n" 2>/dev/null; fi \
    || echo "conveyor: the archive run could not cut $f back to its size before a failed write" >&2
  return 1
}
# The whole lines of <file> (none when it is missing) into <to>.
archwhole() { # <file> <to>
  if [ -e "$1" ]; then head -n "$(wc -l < "$1")" "$1" > "$2"; else : > "$2"; fi
}
# The work of the archive run in <folder> that needs only its read and its pick, done before the records' lock: the
# map of the cards it moves (<folder>/map), the read split by month (<folder>/c, `-` the lines kept), the moved lines
# the ended list keeps (<folder>/ended), and each month's moved lines as one gzip member (<folder>/z/<month>), which
# archwrite() appends to the archive file of that month.
archprep() { # <folder>
  local f
  jq -c '.cards' "$1/pick" > "$1/map" && archsplit "$1/read" "$1/map" "$1/c" && mkdir -p "$1/z" && : > "$1/ended" || return 1
  for f in "$1"/c/[0-9]*; do
    [ -e "$f" ] || continue
    jq -cR "(fromjson? | objects | select($ENDSEL)) // ($TESTLINE | $ENDTEST)" "$f" >> "$1/ended" && gzip -c < "$f" > "$1/z/${f##*/}" || return 1
  done
}
# The archive worker and the log writers share only the final copy of new lines and the rename.
archline() { # <log> <line>
  { flock 7 && printf '%s\n' "$2" >> "$1"; } 7>>"$1.archive.lock"
}
# End of a phase. The pick runs in subshells, so keep the marks beside the loop's private socket.
pickmark() {
  [ -z "${picktrace:-}" ] || printf '%s %s\n' "$1" "${EPOCHREALTIME/[.,]/}" >> "$picktrace" ||
    echo "conveyor: could not record the time of $1 in $picktrace" >&2
}
# Epoch microseconds keep subsecond waits. The archive groups lines by UTC time.
dispatchlog() { # <action> <card> <kind> <event: microseconds or landing UTC> <choice>
  local row marks=/dev/null
  if [ "$1" = start ] && [ -n "${picktrace:-}" ]; then marks=$picktrace; fi
  row=$(jq -cn --arg action "$1" --arg card "$2" --arg kind "$3" --arg event "$4" \
    --rawfile marks "$marks" --argjson choice "$5" --argjson started "${EPOCHREALTIME/[.,]/}" '
    {action: $action, card: $card, kind: $kind,
     event: ($event | if $kind == "landed" then fromdate * 1000000 else tonumber end),
     choice: $choice, started: $started, time: ($started / 1000000 | floor | todate)}
    | if $marks == "" then . else
        .seconds = (reduce (($marks + "finish \($choice)\n") | splits("\n") | select(length > 0) | split(" ")) as [$name,$at]
          ({}; if .at then .parts[$name] += (($at | tonumber) - .at) / 1000000 else . end | .at = ($at | tonumber)) | .parts)
      end') &&
    archline "$DISPATCHLOG" "$row" || echo "conveyor: could not log $1 for $2 in $DISPATCHLOG" >&2
  if [ "$marks" != /dev/null ]; then printf 'start %s\n' "$5" > "$marks" || echo "conveyor: cannot reset $marks" >&2; fi
}
# Moves lines of <file> (DISPATCHLOG; OVLLOG, lib/paths.sh) whose time is over ARCHIVE_DAYS days old, at
# each archive run, to <prefix>-YYYY-MM.jsonl.gz (the month of the line), the rest kept live, in their order. A line with no time
# stays live; with none to move, no file changes. The archive is written first: a run stopped before the rewrite leaves
# lines in both, never in neither.
# shellcheck disable=SC2016 # jq's own variables
TURNTAG='. as $l | ((fromjson? | objects | .time | strings | select(. < $m[0]) | .[:7]) // "-") | "\(.)\t\($l)"'
archlog() { # <file> <archive prefix> <line label>
  [ -s "$1" ] || return 0
  local d f off moved=''
  d=$(mktemp -d) || return 0
  if ! { mkdir -p "$ARCHIVE" && archwhole "$1" "$d/read" && off=$(wc -c < "$d/read") &&
      jq -n --argjson d "$ARCHIVE_DAYS" 'now - $d * 86400 | todate' > "$d/cut" && archsplit "$d/read" "$d/cut" "$d/t" "$TURNTAG"; }; then
    echo "conveyor: the archive run could not read $1; no $3 line moved" >&2
  else
    for f in "$d"/t/[0-9]*; do
      [ -e "$f" ] || break
      archappend "$ARCHIVE/$2-${f##*/}.jsonl.gz" gzip -c < "$f" || { echo "conveyor: the archive run could not write $ARCHIVE/$2-${f##*/}.jsonl.gz; $1 is kept whole" >&2; rm -rf "$d"; return 0; }
      moved=1
    done
    if [ -n "$moved" ]; then
      cp "$d/t/-" "$1.new" && { flock 7 && tail -c +$((off + 1)) "$1" >> "$1.new" && mv -f "$1.new" "$1"; } 7>>"$1.archive.lock" \
        || echo "conveyor: the archive run could not rewrite $1" >&2
    fi
  fi
  rm -rf "$d"; return 0
}
archdispatch() { archlog "$DISPATCHLOG" dispatch dispatch; }
# These lists can be rewritten, unlike the append-only dispatch log. Hold their writers' lock through the move.
archfindings() { # <scratch> <declined | healsdropped>
  local d=$1/$2 name=$2 file=$HEALSDROPPED days=90 f moved='' time
  time='select(.from != "sort" and (.dropped.batch | not) and .batched == null and (.freed // [] | length) == 0) | .dropped.time'
  if [ "$name" = declined ]; then
    file=$DECLINED days=30
    time='select(.dismissed != null or .built != null) | .time'
  fi
  [ -s "$file" ] || return 0
  mkdir "$d" && jq -n --argjson days "$days" 'now - $days * 86400' > "$d/cut" || return 1
  if [ "$name" = declined ]; then stdb ask lines declined > "$d/read"; else cat "$file" > "$d/read"; fi || return 1
  archsplit "$d/read" "$d/cut" "$d/rows" '. as $line | fromjson |
    ((objects | '"$time"' | strings | fromdateiso8601? | select(. < $m[0]) | todate | .[:7]) // "-") + "\t" + $line' || return 1
  for f in "$d"/rows/[0-9]*; do
    [ -f "$f" ] || continue
    archappend "$ARCHIVE/$name-${f##*/}.jsonl.gz" gzip -c < "$f" || return 1
    moved=1
  done
  [ -n "$moved" ] || return 0
  if [ "$name" = declined ]; then stdb rewrite declined < "$d/rows/-"
  else cat "$d/rows/-" > "$file.new" && mv -f "$file.new" "$file"; fi
}
archiverun() {
  local d k size ino off sum left b='' ask shut
  archdispatch
  archlog "$OVLLOG" overlap "overlap outcome"
  mkdir -p "$ARCHIVE" && d=$(mktemp -d) || return 0
  ( flock 7 && archfindings "$d" healsdropped ) 7>>"$SELFHEALS.lock" || echo "conveyor: could not archive $HEALSDROPPED" >&2
  ( flock 7 && archfindings "$d" declined ) 7>>"$DECLINED.lock" || echo "conveyor: could not archive $DECLINED" >&2
  # The records' whole lines as they are now, read outside the lock: what the run moves is chosen from them. The landed
  # commits origin's default branch does not hold, as the last fetch of it (prfetch(), lib/push.sh) has it; every
  # landed commit when no fetch is kept. Subshells reset the loop's caught URG trap before these pipelines run (see pushunpushed(), lib/push.sh).
  k=$(p_filekey "$STATE") && read -r size _ _ ino _ <<<"$k" && head -c "$size" "$STATE" > "$d/part" \
    && head -n "$(wc -l < "$d/part")" "$d/part" > "$d/read" && off=$(($(wc -c < "$d/read"))) \
    && sum=$(tail -c 4096 "$d/read" | cksum) \
    && { b=$(git rev-parse -q --verify "refs/remotes/${REMOTE-}/${BRANCH-}^{commit}") || b=''; } \
    && ( jq -rR 'fromjson? | objects | select(.step == "landed") | .sha | strings' "$d/read" | if [ -n "$b" ]; then offmain "$b"; else cat; fi ) > "$d/off" \
    && ( landedall | cut -f2 && endedrecs | jq -r 'select(.step | IN("landed", "pushed")) | .issue | numbers' ) > "$d/gone" \
    && archpick "$d" \
    && { # The follow-ups the pick waits on that GitHub says are closed have ended: the pick runs again with them in gone.
      # A question that fails gives none, so they still hold (closedissues(), lib/partwait.sh).
      ask=$(jq -r '.ask[]' "$d/pick") && shut=$(closedissues "$ask" '') && [ -n "$shut" ] || ask=''
      [ -z "$ask" ] || { printf '%s\n' "$shut" >> "$d/gone" && archpick "$d"; }; } \
    && left=$(jq -r '.left' "$d/pick") || { echo "conveyor: the archive run could not read the card records; nothing moved" >&2; rm -rf "$d"; return 0; }
  if jq -e '.cards == {}' "$d/pick" > /dev/null; then
    if [ "$(cat "$ARCHLAST" 2>/dev/null)" = 0 ]; then touch "$ARCHLAST"; else echo 0 > "$ARCHLAST"; fi
  else
    archprep "$d" && lockedfor "the archive run" archwrite "$d" "$ino" "$off" "$sum"
    case $? in
      0) echo "$left" > "$ARCHLAST" ;;
      3) echo "conveyor: the card records were rewritten while the archive run read them; nothing moved. The loop tries again in an hour." >&2; echo 1 > "$ARCHLAST" ;;
      *) echo "conveyor: the archive run failed. The loop tries again in an hour." >&2; echo 1 > "$ARCHLAST" ;;
    esac
  fi
  locked sweepreviewed "$d" || echo "conveyor: the archive run could not remove old reviewed tree refs" >&2
  cc_sweep_branches || echo "conveyor: the archive run could not delete each old branch of a card's GitHub check" >&2 # lib/cardchecks.sh
  rm -rf "$d"; return 0
}
# Under the records' lock. 3 when the records were rewritten since the read: another inode, shorter than the part
# read, or the last 4 KB before its end changed. The lines appended since stay live, after the kept ones. The moved card
# lines are the gzip members archprep() made before the lock, appended as they are. The archive is written first: a run stopped before the rewrite leaves the lines in both, never in neither. The archive, the
# landed and ended lists and both files change under the lock a snapshot's copy takes (snapcopy(), lib/snapshot.sh),
# as moveout() changes them: the copy, and the archive files' sizes it notes, are of one time, before the move or
# after it, so the snapshot never counts a card in both or in neither.
archwrite() { # <scratch folder> <inode read> <bytes read> <cksum of the last 4 KB of them>
  local d=$1 k size ino from=1 n=$3 f
  k=$(p_filekey "$STATE") && read -r size _ _ ino _ <<<"$k" || return 1
  [ "$3" -le 4096 ] || { from=$(($3 - 4095)); n=4096; }
  [ "$ino" = "$2" ] && [ "$size" -ge "$3" ] && [ "$(tail -c +"$from" "$STATE" | head -c "$n" | cksum)" = "$4" ] || return 3
  tail -c +$(($3 + 1)) "$STATE" >> "$d/c/-" && archwhole "$RETRIED" "$d/old" && archsplit "$d/old" "$d/map" "$d/r" || return 1
  ( flock 5 || exit 1
    for f in "$d"/z/[0-9]*; do
      [ -e "$f" ] || continue
      archappend "$ARCHIVE/cards-${f##*/}.jsonl.gz" cat -- "$f" && stdb sync "$ARCHIVE/cards-${f##*/}.jsonl.gz" || exit 1
    done
    for f in "$d"/r/[0-9]*; do
      [ -e "$f" ] || continue
      archappend "$ARCHIVE/retried-${f##*/}.jsonl.gz" gzip -c < "$f" && stdb sync "$ARCHIVE/retried-${f##*/}.jsonl.gz" || exit 1
    done
    archappend "$LANDEDTSV" jq -r '.landed[]' "$d/pick" && { [ ! -s "$d/ended" ] || { archappend "$ENDED" cat -- "$d/ended" && { stdb pickindex ended append < "$d/ended" || echo "conveyor: the archive run could not update the ended pick index in state.db" >&2; }; }; } || exit 1
    stdb sync "$LANDEDTSV" && { [ ! -s "$d/ended" ] || stdb sync "$ENDED"; } || exit 1
    stdb rewrite retried archive < "$d/r/-" && stdb rewrite cards archive < "$d/c/-" || exit 1
    # Invalidate shell summaries. The vacuum step retires snapshot files under the reader locks.
    rm -f -- "$STATE".{priced,health,tests,driftlines,driftin,drift,judged} "$RETRIED".{health,tests,judged} "$STATE.rest"
  ) 5>>"$STATE.checked.lock" || return 1
  stdb vacuum || echo "conveyor: the archive run could not vacuum state.db" >&2
  echo "conveyor: the archive run moved $(jq '.cards | length' "$d/pick") finished cards' lines to $ARCHIVE"
}

# The lines of finished cards moved out of the live records: one gzip file a month, cards-YYYY-MM.jsonl.gz, each run
# a gzip member appended to it. archrecs prints them, oldest month first and each file's members in order; allrecs
# prints them and then the live records (recs). Only the all-time totals (the snapshot's cost, tokens, metrics and
# history: archrows(), lib/snapshot.sh) and the review lines of `conveyor.sh pitfalls` (pitfallgroups(),
# lib/pitfalls.sh) read allrecs, never a step under the card records' lock. cardarch() in lib/dwopen.sh reads the
# months a card needs with archsince(). willcheck() reads past findings with stdb findings, which indexes new
# archive members in state.db. Given a file of the archive files' keys
# (p_filekey) as the snapshot's copy took them, under the lock an archive run writes them under (snapcopy(),
# lib/snapshot.sh), it prints those files to those sizes only (a member appended since holds lines the copy holds),
# or whole one of another inode than its key's (written whole since, a set-aside record put back in it: qarchput()).
# shellcheck disable=SC2120 # archrows() in lib/snapshot.sh passes the keys
archrecs() { # [<the archive files' keys>]
  local f s i j
  if [ -n "${1:-}" ]; then
    while read -r s _ _ i f; do read -r _ _ _ j _ < <(p_filekey "$f") || j=''; if [ "$j" = "$i" ]; then head -c "$s" -- "$f" | gzip -dc; else gzip -dc -- "$f"; fi || return 1; done < "$1"; return
  fi
  for f in "$ARCHIVE"/cards-[0-9][0-9][0-9][0-9]-[0-9][0-9].jsonl.gz; do [ ! -e "$f" ] || gzip -dc -- "$f" || return 1; done
}
allrecs() { archrecs && recs; }
# The archive's lines of <kind> (cards: the card records', or retried) in its files of month <YYYY-MM> and later,
# oldest month first. A card's lines go to the month of its last line, so a line of that month or later is in one of
# them. The review index (pylib/reviewindex.py) uses the same month boundary.
archsince() { # <cards|retried> <YYYY-MM>
  local f m
  if [ ! -e "$ARCHIVE" ] && [ ! -L "$ARCHIVE" ]; then
    p_absent "$ARCHIVE" && return 0
    return 1
  fi
  [ -d "$ARCHIVE" ] && [ -r "$ARCHIVE" ] && [ -x "$ARCHIVE" ] || return 1
  for f in "$ARCHIVE/$1"-[0-9][0-9][0-9][0-9]-[0-9][0-9].jsonl.gz; do
    m=${f##*/"$1"-}; m=${m%.jsonl.gz}
    { [ ! -e "$f" ] && [ ! -L "$f" ]; } || [[ $m < $2 ]] || gzip -dc -- "$f" || return 1
  done
}
