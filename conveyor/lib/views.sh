# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# Every reader reads only whole records of a known step, exactly as line() writes them: nothing half-understood is
# trusted. A line that is not one is set aside before anything reads it (check(), quarantine()), so one bad line
# never stops the loop or the snapshot; one refused only for a name this engine does not know stays (check()). A push line (result fail) is not a
# step of its card: it is written under the card that landed last, names the commit that did not reach origin, and
# cards() leaves it out of the card's steps. The dashboard's rows need three
# fields a step may add: the issue title (picked), a session's or review's token split (usage), the kept folder (blocked).
# A card that landed on a NO-GO adds leftover (true) to its landed line; the issues it files after it lands are the
# followups of its later filed line (jq/rows.jq gives them to the landed row; older landed lines carry followups).
# A follow-up that landed on the yes it inherited adds yesFrom to its landed line: the issue whose yes it was.
# A blocked line whose card's change was kept adds paths: the files it changed, the first 200.
# A closed line ends a card that changed nothing because its issue was already fixed: it has no commit to name. A
# closed line whose reason is SHUT ends a blocked card whose issue was closed, for whatever reason, while it waited
# on the owner (shut()), and one whose reason is OWNSHUT a card the owner shut (ENGSHUT: the engine shut it): it fixed and landed nothing, and is counted with neither the landed cards nor the blocked ones.
# A test line (result pass or fail) adds sec, the seconds its run took, and a zero token split, so the dashboard
# prices the step at nothing instead of leaving the card unpriced.
# A review line of a card's change adds visible: the review's USER-VISIBLE answer ("no", or "yes: <what a customer or
# staff member would see>"), or "" when the review gave no single answer. A card blocked right after a review line
# whose visible starts "yes" is waiting on the owner's yes. A review line whose review named rollout actions (ROLLOUT
# lines, lib/prompts.sh) adds rollout: [{action, fails, place}], as does a GO of the whole change, [] when it named
# none (card()); a landed line adds the card's own (card()).
# The picked line of a card made by land-branch adds branch: the branch whose change the card lands.
# The picked line of a card of the loop adds created: when its issue was opened (the time it waited is the track's
# first step). A review line adds counts: its findings at each level (donewhen.sh counts()), and proofLines: its findings by whether the line their proof quotes is true (excerpts.sh proofline()). A start line adds of.
# A build, fix, rebase or review line adds model and effort: what that session or review ran on.
# Only the lines no check has passed yet are read: a pick and a snapshot each check, and the records only grow.
# $STATE.checked holds what checked whole: its bytes, its lines and the checksum of those bytes. A file whose first
# bytes no longer give that checksum (`retry` rewrote it, or a hand did) is read from its first line again. A check
# and a rewrite (moveout) never overlap: each holds the lock on $STATE.checked.lock, taken after the records' lock
# and never before it.
# A line the check refuses as bad (reccheck(), lib/records.sh, names the field it refused, and its kind) is set aside, not read: quarantine() moves it out
# of the card records to $QUARANTINE, under the records' lock (taken here, for LOCKLIMIT seconds at most, unless the
# caller holds it: LOCKHELD), and health names it until the owner deals with it or the check accepts it (putback(): here
# for the records themselves; a reader of a copy puts back before it takes the copy). A copy a reader holds (READ, not
# STATE: whole()) drops the same lines. The check reads the rest again and stops after three failed tries.
# A line refused only for a name this check does not know (the check's kind unknown: a key or a step a newer engine
# writes) is not set aside: it stays in the card records, as the newer engine that wrote it reads it. This reader
# drops it from its copy, and counts it in $STATE.checked (checkpart()), whose count health shows; such
# lines never stop the reader. Read from the card records themselves (READ is STATE: the loop's pick, recs() and
# turncards(), lib/records.sh), the lines that file names are left out (skipunknown()).
check() {
  local rc
  [ "$READ" != "$STATE" ] || [ ! -s "$QUARANTINE" ] || putback || return 1
  for _ in 1 2 3; do
    checkpart; rc=$?
    if [ $rc = 4 ]; then [ "$READ" = "$STATE" ] || dropbad "$READ" || return 1; return 0; fi
    [ $rc = 3 ] || return $rc
    if [ -n "${LOCKHELD:-}" ]; then quarantine; else lockedfor "the set-aside of a bad line" quarantine; fi || return 1
    [ "$READ" = "$STATE" ] || dropbad "$READ" bad || return 1
  done
  echo "conveyor: $READ still holds a line that is not a whole record of a known step after it was set aside; stopping" >&2
  return 1
}
# The lines of a copy of the card records that the check refuses, dropped from it; given bad, only those of that kind.
dropbad() { # <copy> [bad]
  local bad
  bad=$(reccheck < "$1") || return 1
  [ -z "$bad" ] || { awk -F'\t' -v k="${2:-}" 'NR == FNR { if (k == "" || $3 == k) b[$1]; next } !(FNR in b)' <(printf '%s\n' "$bad") "$1" > "$1.kept" && mv -f "$1.kept" "$1"; }
}
# Under the records' lock: every line of the card records the check refuses as bad (not one it refuses only for a
# name it does not know: check()) moves to $QUARANTINE as {line (its number
# in the records), field (the one the check refused), time, record (the line as it was)}, and the records are rewritten
# without it (as moveout() rewrites them, under the lock on $STATE.checked.lock). Each is named on stderr.
quarantine() {
  local bad
  stdb ask -o "$STATE.qall" lines cards && bad=$(reccheck < "$STATE.qall") && bad=$(awk -F'\t' '$3 == "bad" { print $1 "\t" $2 }' <<<"$bad") \
    || { rm -f "$STATE.qall"; echo "conveyor: cannot read the card records to set a bad line aside; nothing changed" >&2; return 1; }
  [ -n "$bad" ] || { rm -f "$STATE.qall"; return 0; }
  awk -F'\t' 'NR == FNR { b[$1] = $2; next } FNR in b { print FNR "\t" b[FNR] "\t" $0 }' <(printf '%s\n' "$bad") "$STATE.qall" \
    | jq -cR --arg at "$(date -u +%FT%TZ)" 'split("\t") | {line: (.[0] | tonumber), field: .[1], time: $at, record: (.[2:] | join("\t"))}' >> "$QUARANTINE" \
    && awk -F'\t' 'NR == FNR { b[$1]; next } !(FNR in b)' <(printf '%s\n' "$bad") "$STATE.qall" > "$STATE.qrest" \
    || { rm -f "$STATE.qall" "$STATE.qrest"; echo "conveyor: cannot write $QUARANTINE; the card records are unchanged" >&2; return 1; }
  ( flock 5 || exit 1; stdb rewrite cards < "$STATE.qrest" ) 5>>"$STATE.checked.lock" \
    || { echo "conveyor: the card records were not rewritten whole; what they held is in $STATE.qall" >&2; return 1; }
  rm -f "$STATE.qall" "$STATE.qrest"
  while IFS=$'\t' read -r l f; do echo "conveyor: $STATE line $l is not a whole record of a known step (the check refused $f); it is set aside in $QUARANTINE" >&2; done <<<"$bad"
}
# A set-aside record that the check accepts now (a writer and pylib/schema.py learn a new field in separate commits) goes
# back into the card records, before the first record whose time is later than its own (a record with no time keeps
# its place), and leaves $QUARANTINE; one still refused stays there, and health names it. One whose card's lines have
# left the card records (put back there alone, it would make that finished card look open) joins them: in the retried
# file (`retry`) or in the archive file that holds them (the archive run, whose ended list names the card), before its
# card's first later line there, with its form in the ended list (qarchput()); with no archive file that
# holds them, it stays (qsplit(), lib/qsplit.sh). They are tested first with
# no records' lock and no records written (qsay() writes only $QUARANTINE.said, under its own lock); then again under
# the records' lock (taken here, as for quarantine(), unless the caller holds it: LOCKHELD) and the lock on
# $STATE.checked.lock, in that order, as a quarantine() or a move while it waits can change what is set aside. A reader
# of a copy of the records (whole(), the snapshot) calls it before it takes the copy, so the copy and all the reader
# reads beside it (the pushes, the retried lines) hold the records put back. Each record put back, and each one kept
# for its card's move (once only: qsay()), is named on stderr.
putback() {
  local s
  s=$(qsplit) || { echo "conveyor: cannot read $QUARANTINE, the retried file or the ended list to test the set-aside records again; nothing put back" >&2; return 0; }
  if ! [[ $'\n'$s =~ $'\n'(back|retried|cards-) ]]; then qsay "$s"
  elif [ -n "${LOCKHELD:-}" ]; then qputback
  else lockedfor "the put-back of a set-aside record" qputback; fi
}
# The stderr lines of a split (qsplit()): each record put back, and once each one kept for its card's move (split again
# at each read): its line's cksum then goes in $QUARANTINE.said, under that file's lock; to /dev/null, not. To fd SNAPSAY (snapkeep) when set.
qsay() { # <split>
  local w e m k said f=/dev/null
  [[ $'\n'$1 != *$'\n'moved$'\t'* ]] || p_fdis "${SNAPSAY:-2}" /dev/null || ! { : >> "$QUARANTINE.said"; } 2> /dev/null || f=$QUARANTINE.said
  { [ "$f" = /dev/null ] || { flock 7 && said=$(cat -- "$f"); } || f=/dev/null
    while IFS=$'\t' read -r w e m; do
      [ "$w" != moved ] || [ "$f" = /dev/null ] || { k=$(printf '%s\n' "$e" | cksum) && [[ $'\n'$said$'\n' != *$'\n'$k$'\n'* ]] || continue; printf '%s\n' "$k" >&7; said+=$'\n'$k; }
      printf '%s\n' "$m" >&"${SNAPSAY:-2}"
    done < <(jq -Rr --arg s "$STATE" --arg q "$QUARANTINE" --arg r "$RETRIED" --arg a "$ARCHIVE" 'split("\t") | select(.[0] | IN("keep", null) | not)
      | (.[1] | fromjson | .record | fromjson | .card) as $c | "conveyor: a set-aside record of card \($c) passes the record check now" as $p
      | .[0] + "\t" + .[1] + "\t" + if .[0] == "back" then "\($p); it is back in \($s)" elif .[0] == "retried" then "\($p); it is back with the card'"'"'s lines in \($r)"
        elif .[0] == "moved" then "\($p), but the card'"'"'s lines have left \($s) and no file of \($a) holds them; it stays in \($q)" else "\($p); it is back with the card'"'"'s lines in \($a)/\(.[0]).jsonl.gz" end' <<<"$1"); } 7>> "$f"
}
# Under the records' lock: qsplit() again, on what is set aside and moved now, then the records rewritten with the
# records to put back at their time place, those of a moved card in the retried file before its card's first later
# line, or in its archive file the same way and in the ended list (qarchput(), under the lock a snapshot's copy
# takes), and $QUARANTINE with those
# that stay (removed when none does, with $QUARANTINE.said; else that file keeps only the lines of the entries that stay). Its files are in a folder of its own
# beside the records ($STATE.qput.<random>), so no other check can change or remove them. With $QUARANTINE gone (a
# check that took the lock first put every record back), nothing is set aside: nothing to do.
qputback() {
  local s t f rc=1 rf='' label='' old='' oldt='' d dt
  [ -e "$QUARANTINE" ] || return 0
  s=$(qsplit) || { echo "conveyor: cannot read $QUARANTINE, the retried file or the ended list to test the set-aside records again; nothing put back" >&2; return 1; }
  [[ $'\n'$s =~ $'\n'(back|retried|cards-) ]] || { qsay "$s"; return 0; }
  t=$(mktemp -d "$STATE.qput.XXXXXX") || { echo "conveyor: cannot make a folder beside $STATE to put the set-aside records back; nothing put back" >&2; return 1; }
  if awk -F'\t' -v t="$t" '$1 ~ /^(back|retried|cards-[0-9]+-[0-9]+)$/ { print $2 > (t "/" $1); next } { print $2 > (t "/keep") }' <<<"$s"; then
    ( flock 5 || exit 1
      [ ! -e "$t/back" ] || { stdb ask -o "$t/all" lines cards && timeplace "$t/back" < "$t/all" > "$t/rest" || exit 1; stdb rewrite cards < "$t/rest" || { rm -f -- "$t/rest"; : > "$t/rewrite-failed-all" || echo "conveyor: cannot mark $t as a failed rewrite" >&2; exit 2; }; }
      [ ! -e "$t/retried" ] || { stdb ask -o "$t/rall" lines retried && timeplace "$t/retried" card < "$t/rall" > "$t/rrest" || exit 1; stdb rewrite retried < "$t/rrest" || { rm -f -- "$t/rrest"; : > "$t/rewrite-failed-rall" || echo "conveyor: cannot mark $t as a failed rewrite" >&2; exit 3; }; }
      for f in "$t"/cards-*; do [ ! -e "$f" ] || qarchput "$f" || exit 1; done
      if [ ! -s "$t/keep" ]; then rm -f "$QUARANTINE" "$QUARANTINE.said"
      elif [ -s "$QUARANTINE.said" ]; then
        { flock 7 && while IFS= read -r e; do printf '%s\n' "$e" | cksum; done < "$t/keep" | { grep -xFf - "$QUARANTINE.said" || [ $? = 1 ]; } > "$t/said" \
          && cat -- "$t/said" > "$QUARANTINE.said"; } 7>> "$QUARANTINE.said" && mv -f "$t/keep" "$QUARANTINE" || exit 1
      else mv -f "$t/keep" "$QUARANTINE"; fi
    ) 5>>"$STATE.checked.lock"
    rc=$?
  fi
  if [ "$rc" != 0 ]; then
    case $rc in
      2) rf=all; label='the card records' ;;
      3) rf=rall; label='the retried file' ;;
    esac
    if [ -n "$rf" ] && [ -f "$t/$rf" ]; then
      # Keep the oldest recovery folder for this file: a later copy may come from a partly written file.
      # Zero-byte per-target markers avoid content writes that a full disk can truncate.
      for d in "$STATE".qput.*; do
        [ "$d" != "$t" ] && [ -d "$d" ] && [ -f "$d/$rf" ] && [ -f "$d/rewrite-failed-$rf" ] || continue
        dt=$(p_mtimens "$d/rewrite-failed-$rf")
        [ -n "$dt" ] || continue
        if [ -z "$old" ] || [ "$dt" -lt "$oldt" ] || { [ "$dt" -eq "$oldt" ] && [[ $d < $old ]]; }; then
          old=$d; oldt=$dt
        fi
      done
      if [ -n "$old" ]; then
        rm -rf -- "$t"
        t=$old
      fi
      echo "conveyor: the set-aside records could not be put back; what $label held is in $t/$rf" >&2
    else
      rm -rf -- "$t"
      echo "conveyor: the set-aside records could not be put back" >&2
    fi
    return 1
  fi
  qsay "$s"; rm -rf -- "$t"
}
# 3: a whole line the check refuses as bad; 4: none, but what it passed holds lines refused only for a name the check
# does not know (check()).
# The checked file's second line is {"check": the sum of the check's rules (checkver(), lib/records.sh), "unknown":
# {count, newest, lines}}: how many of the lines it passed this check refused only for a name it does not know, the
# newest time of them (null with none), and their line numbers in the file (skipunknown()).
# A file whose second line is not that, or is of other rules (an engine copy of another age checked last), is read
# from its first line again, so each engine copy counts, and its readers drop, the lines its own check does not know.
# A file read again from its first line is written even when no whole line is new (the records were emptied), so its
# count is never one of the records before.
checkpart() (
  flock 5 || exit 1
  n=0; l=0; sum=''; u=0; un=null; ul=''; lines=0; r=''; cf=$STATE.checked
  size=$(($(wc -c < "$READ"))) || exit 1
  { read -r n l sum < "$cf"; } 2>/dev/null
  ck=$(checkver) || exit 1
  m=$(checkedunknown "$cf" "$ck")
  [[ "$n,$l" =~ ^[0-9]+,[0-9]+$ ]] && [ -n "$m" ] && [ "$n" -le "$size" ] \
    && [ "$(head -c "$n" "$READ" | cksum)" = "$sum" ] || { n=0; l=0; m=''; r=1; }
  [ -z "$m" ] || read -r u un ul <<<"$m"
  save() {
    { printf '%s %s %s\n{"check":"%s","unknown":{"count":%s,"newest":%s,"lines":[%s]}}\n' "$size" "$((l + lines))" "$(head -c "$size" "$READ" | cksum)" "$ck" "$u" "$un" "$ul" > "$cf.new" \
      && mv -f "$cf.new" "$cf"; } 2>/dev/null
  }
  [ "$size" -gt "$n" ] || { [ -z "$r" ] || save; exit $((u ? 4 : 0)); }
  new() { tail -c +$((n + 1)) "$READ" | head -c $((size - n)); }
  # A last line with no newline is not read, so neither passed nor failed: the check does not hold the records' lock,
  # and a long line can reach the file in more than one write. The next check reads it once it is whole.
  # Its whole lines: as many as it has new lines, counted once (#532).
  lines=$(new | wc -l)
  size=$((n + $(new | head -n "$lines" | wc -c)))
  [ "$size" -gt "$n" ] || { [ -z "$r" ] || save; exit $((u ? 4 : 0)); }
  bad=$(new | reccheck) || exit 1
  awk -F'\t' 'NF && $3 != "unknown" { exit 1 }' <<<"$bad" || exit 3
  if [ -n "$bad" ]; then
    u=$((u + $(grep -c . <<<"$bad")))
    ul=$(cut -f1 <<<"$bad" | awk -v l="$l" -v ul="$ul" '{ ul = ul (ul == "" ? "" : ",") ($1 + l) } END { print ul }')
    t=$(new | awk 'NR == FNR { b[$1]; next } FNR in b' <(cut -f1 <<<"$bad") - | jq -r .time | sort | tail -n 1) || exit 1
    [ "$un" != null ] && [[ "\"$t\"" < "$un" ]] || un="\"$t\""
  fi
  save
  exit $((u ? 4 : 0))
) 5>>"$STATE.checked.lock"
# Health's unknownRecords from the last check, null when it counted none.
unknownrecs() {
  local m ck
  ck=$(checkver) && m=$(checkedunknown "$STATE.checked" "$ck") && [ "${m%% *}" -gt 0 ] || { echo null; return 0; }
  m=${m% *}
  jq -cn --argjson n "${m% *}" --argjson t "${m#* }" '{count: $n, newest: $t,
    line: "\($n) card records have fields or steps this engine does not know (newest \($t)): a newer engine wrote them; this engine skips them"}'
}

# A reader that holds no records' lock reads only their whole lines, from a copy (READ, READ_OLD, removed when the
# script exits) the state database gives in one call: a last line with no newline may still be being written, as
# check() says. A set-aside record the check accepts now is put back first (putback()), so the copy holds it. The
# main-red record's push entries are read with it (redheld(): REDPUSH, which health reads).
# shellcheck disable=SC2064 # d is local: the trap must hold its value now, as it runs after this function returns
whole() {
  local d; { [ ! -s "$QUARANTINE" ] || putback; } && d=$(mktemp -d) && trap "rm -rf '$d'" EXIT \
    && redheld "$d/redpush" stdb ask -o "$d/records" lines cards -- -o "$d/old" lines retried \
    && READ=$d/records && READ_OLD=$d/old && REDPUSH=$d/redpush
}

# The dashboard's one question, asked over ssh from the machine it runs on (dashboard.sh, conveyor): the cards by
# end (a card that closed its issue as already fixed is counted with the landed ones; its row's step is "closed"; so
# is that of a card whose issue was closed while it was blocked, x.blockedAt, and of a split umbrella, each counted
# with neither: landed, jq/metrics.jq),
# and one row for each open card and each card closed in the last day.
# A running row takes its step and stepAt from the latest start through its result. With no matching start,
# it infers the next step from the last finished one. stage is its place in the band: 0 picked, 1 build, 2 review 1, 3 fix,
# 4 a later review, 5 landing (after a GO, or after the last review's NO-GO while its follow-ups are filed); a
# closed card keeps the stage it ended in. A card rebuilt after a landing conflict has a `rebase` line, written
# when that session ends: the session itself runs under "landing", the review after it is a later review, and that
# review is the last one, so its NO-GO is followed by the landing, not by a fix. The changed tests run under
# "landing": a `test` line that passed is followed by the landing, one that failed by a fix, and the review after that
# fix is a last one too. A card made by land-branch has no build: its brief line is followed by review 1.
# A card landing from a kept patch (its worktree line says so) has no build and no review: its brief line is
# followed by the changed tests; one whose kept patch is held against the condition of the owner's yes has no build: its
# brief line is followed by review 1. Each finished session, review or test run is in steps with its seconds, fresh tokens and token split.
# The answer also names what only this checkout knows: the models in force for the two seats (its control record's;
# the dashboard labels this record's cards with them, and prices a step with them when its line names no
# model of its own; not with its own machine's), and its GitHub
# address (an issue link opens this repo's issue). An open card whose picked line holds no title (picked before
# titles were recorded) gets it from one gh read; a read that fails leaves the title empty until the next cycle.
# rows() is every card as such a row, whenever it ended; cards() and snapshot() both read it, so they cannot name a
# card's step differently. A row's x holds what only the snapshot shows: at (the step in progress as the snapshot
# names it), review (the number of the review in progress, else null), the card's fresh tokens so far, when it ended
# (endAt, null while open), the sibling a split part is blocked on (waitsOn), the follow-ups and rollout actions its landed line names, its last review's USER-VISIBLE answer and the
# branch a land-branch card lands (null for a card of the loop), and log: every line of the card in order, marks
# included, cut to what the reviews list and the track are built from (step, of, result, time, counts, created, n: how
# many follow-ups a filed line names, reason: why an issue line failed, stop: on a blocked line, what its reason says of where the card stopped (worktree,
# deps, brief: the steps with no start line; yes: it waits for the owner's yes and failed nothing), took: the seconds since
# the card's line before it, which for a step with a start line is the time the step ran).
# A second argument names a file of card states (rows.jq: what a card's row needs of the lines it read; snaprows(),
# lib/snapshot.sh, keeps them): the first file then holds the lines past the ones each state read, and the answer is
# [row, state] of each card that file names. The rows are the view rows of pylib.views (pyview(), lib/records.sh), which
# makes them as rows.jq does; the states file is named by its absolute path, as the daemon has not this folder.
rows() { # [records file: the retried file's lines are card records too] [file of card states]
  local states=${2:-} rv; rv=$(reviewrules 2>/dev/null) || rv=$MAX_REVIEWS # the reviewsmax in force, as a review reads it (reviewsnow(), lib/control.sh)
  [ -z "$states" ] || [[ $states == /* ]] || states=$PWD/$states
  pyview rows "${rv%% *}" "$NODEPS" "$YES" "$LINTYES" "$SHUT" "$OWNSHUT" "$ENGSHUT" ${states:+"$states"} < "${1:-$READ}"
}
. "${BASH_SOURCE[0]%/*}/ghremote.sh" || return 1 # ghparse(): cards()' repoUrl
cards() {
  local out models url n t titles='{}' mj
  # metrics.jq at this engine's commit (jqran(), lib/paths.sh), not the checkout's, which a landing moves on.
  jqran mj metrics.jq && check && out=$(rows | jq -c "$mj"$'\n''{landed: (map(select(landed)) | length), blocked: (map(select(.step == "blocked")) | length),
       open: (map(select(.result == "")) | length), cards: map(select(.result == "" or (.stepAt | fromdate) > now - 86400) | del(.x))}') || return 1
  models=$(inforce)
  url=$(git -C "$MAIN" remote get-url "$REMOTE" 2>/dev/null) && ghparse "$url" '' url && url="https://${url%%$'\t'*}/${url#*$'\t'}" || url=''
  for n in $(jq -r '.cards[] | select(.result == "" and .title == "") | .issue' <<<"$out"); do
    t=$(gh_run --timeout 5 issue view "$n" --json title 2>/dev/null | jq -r '.title // "" | .[0:200]' 2>/dev/null) && [ -n "$t" ] || continue
    titles=$(jq -c --arg n "$n" --arg t "$t" '.[$n] = $t' <<<"$titles")
  done
  jq -c --argjson m "$models" --arg u "$url" --argjson t "$titles" --argjson red "$(redtitles)" '. + {models: $m.models, repoUrl: (if $u == "" then null else $u end)}
    | .cards |= map(.title = ($red[.card] // (if .title == "" then $t[.issue | tostring] // "" else .title end)))' <<<"$out"
}

# The health record (the cards are watched for when they are stuck). One JSON object, asked
# for over ssh once a minute by the Foreman's watcher, which wakes the Foreman
# on a new problem. It holds: time (now, so the reader needs no clock of its own; CONVEYOR_NOW, epoch seconds, stands
# for now when set: the tests' clock); loop (a `run` or `serve` holds this
# checkout's loop lock; asking takes that lock for an instant); commit (the Conveyor commit that loop started on, as
# its loop.json names it; null with no loop, or one that names none); newest (the time of the last line in the records);
# blocked (card, issue, reason, since; reviewRetried: true on a card that came after review-retry gave its issue back, or
# a review block of its part with no issue was given back; false on another card with no issue whose earlier cards can be found: retrykeys(), below) and, apart from those, waiting: the cards blocked for the owner's yes to a visible
# change or a lint policy change; asks (card, issue, question, since: when it asked): every open card whose last line is
# the decision step its build session asked the owner (askowner(), lib/decision.sh) and that has no answer yet (answeredmarks(), lib/paths.sh), as the snapshot's needsYou.asks; stuck (card, issue, step: the last one recorded or begun, since): every open card with neither a new line
# nor, from the step it is running, any output (its live record's `last`, which a card waiting at its claim brings up
# to date each poll, and a session its `progress`: a file or commit of its worktree, watch(); a test run's, its start and
# its cases beginning or ending; in its test step, its .test file and the run again of its failed tests on main
# (testouts()); between two steps, its bug-card check's run on main's code, proofs()) for STUCK seconds, but never one
# that waits in its test step for main to change (its live record's action says so: mainwait(), redholdwait()), or for the owner's answer to the decision its build session asked (its last line a decision step: askowner(), lib/decision.sh), which has no time limit;
# every open card running a step again after the engine ended the step before it for no progress (since: when its
# progress stopped; did: "ended and retried", on any stuck entry of such a card); and at once every open
# card whose process (the pid and start its worktree line names) is gone, as nothing is left to write its line (but for
# a card in its land step while the loop runs: the loop lands it, and STUCK holds), or whose process or engine is
# stopped by a stop signal (state T), as nothing of it moves (stopped: {pid, of: "engine" or "card", since: when health
# first read it stopped, own: {pid, since, pids} when of is "engine" and the card's own process is stopped too, pids
# when of is "card": that process and each stopped one under it, which a SIGCONT must each reach}, on every
# stuck entry of such a card; alive: {pid, shut} on every stuck entry of a card whose own process, as its worktree line names it (pid and start, p_alive()), is alive, shut true when `conveyor.sh shut <card>` ends it, then `retry` takes it, false when shut leaves it (aliveshut())) (step
# waiting and waitsOn for a card waiting on a same-file card, never the landing it waits to begin; late: true on one
# whose process is gone or that is past its limit, so stuck whatever a stop says), and
# every open card that has waited STUCK seconds on a same-file card that is not alive (not on the belt, or its process
# gone: the wait never ends), or more than WAIT_LIMIT minutes in all on other cards, the one it waits on now not alive (step waiting, since: when
# the wait began, waitsOn: that card's {card, issue, state}, as the belt's; waitedMin and waitedOn as longWait's on one
# that waited that long), every open card whose session (build,
# fix, rebase) has had no output and no CPU use for SESSION_STUCK seconds (each listed session, this or its process
# gone, has outputAt: the newest session line its live record of the step read, null when none was recorded (an edit
# in its worktree is not output), and process: "gone" (the card's process), "idle" with cpuAt: its session runs (the
# live record names its pid) and when the engine's watch of the step last read it using CPU (the live record's cpuAt,
# watch()), null when it read none, "busy" with cpuAt: no session runs now, but a process under the card's own process used CPU at cpuAt, within the limit (the live record's treeCpuAt, watch()): only on a card listed as stopped, as such a card is not late,
# or "none": no session runs now and nothing under the card used CPU within the limit, as in the pause before a step runs again; a card whose treeCpuAt is within its limit is not late), and every open card whose test step has a case
# running for CASE_STUCK seconds (step test, cases: their names, since: when the first of them started; testcases());
# longWait: every open card not in stuck that has waited on other cards for more than WAIT_LIMIT minutes in all, the
# one it waits on now alive (card,
# issue, step waiting, since and waitsOn as stuck's, waitedMin: the whole minutes of all its waits, waitedOn: each card
# it waited on, in order, as waitsOn, alive as stuck's): a wait, not a stuck card (issue 3152); engineStopped ({pid, since, pids: it and each stopped process under it}: the
# loop's own process, as loop.json names it, while a stop signal holds it, with or without cards; else null);
# spinningForks ({pid, ageSec, cpuSec}: each fork of the loop with no child process and over SPINCPU seconds of
# processor time, loopspins(); else []); waitingOnCard (card, issue, since: when the
# wait began, waitsOn as stuck's): every open card waiting at its claim (the live record of the step it is running names
# the card it waits on and was brought up to date within STUCK seconds); unpushed (card, issue, sha, since): the landed commits in main that neither the last push that worked nor
# origin's main as last seen here holds; pushError (time, sha, reason, kind: check, transport or timeout (a push line
# with timedOut: its pre-push hook ended at its own time budget), with timeouts, the failed pushes of that commit in a
# row at the end that timed out, failedChecks: all failures when recorded, check: the first check that
# failed, card and issue, and log, the push's log, and excerpt, the failed test files' part of a failed check's output (hookexcerpt(), lib/pushrun.sh), when its push line names them: the landing it was pushed for; and, of a
# failed check, fix: its fix card, {card, issue, state} as a card waited on is named (state queued, card null, when the loop
# has not picked it yet), the card of the last push entry of that check in the main-red record (redfix.sh pushred()),
# else null, and needsYou: whether the owner must act (no loop runs to pick it or push it; or it is blocked, closed or
# gone, or not picked yet while the loop is not running by its control record (state: paused, stopped; pick() picks
# none), or it landed while the rule Push when a card lands is off, so no loop pushes it: owed(), lib/push.sh); the last failed push since the oldest of those landed, else null), pushFailingSince (the first such failure, else null) and pushFails (how many such failures); pushFlaky (time, card,
# issue, files, issues, held: those of the issues the control record holds now, none when it cannot be read; the last pushed line with files that
# passed alone after failing before the push or in its hook, pushone(), lib/push.sh, in the last 24 hours; else null); pushing (the push in progress,
# {pid, job, since, started, sha, stage: as pushing() in lib/push.sh writes it, log, sec: the seconds since its stage
# began, line: the newest line of its log or its last "N/M passed", tail: the last 20 lines of its log that are not
# blank, each cut at 300 characters, stale: its process is gone and it did not end, cards: the cards it carries, each {card, issue},
# ahead: the commits main has now that the remote lacks, landings since the last push included},
# whoever started it, else null; a landing during it waits for the next push); pushLast (the last push that ended, as
# pushlast() in lib/push.sh writes it, its ahead counted now; {unknown: why} when its result could not be written; else null); pushWaits ({card, issue, sha: the newest
# unpushed landing, since: the oldest's landing time, lastTurn: the loop's last push check (PUSHWAIT, pushheld() in
# lib/push.sh), held: why no push starts, turns: the checks in a row that held it, null for a loop whose check has not
# ended}: while the loop runs with the push rule on, no push runs and none of the newest landing's commit failed (its
# failure is pushError; a failed push of an older commit, even one that ended after that landing, does not count: no
# push of the newest has been made), either three checks in a row held the push, or
# the oldest landing and the loop's last push check are both older than three intervals, an interval being
# the longer of the poll and idle tunables; else null); gh (signed in); diskFreeKb (free space
# on the cards folder, null when df gives none); refused (card, issue, reason: "refused full run: <why>", since: the
# line's time): each test line of the last 24 hours whose run refused a full run (tests()), for the Foreman's watcher;
# untimed (UNTIMED, below): how many of the last card test runs recorded no test times, 0 when one did; split (SPLITM,
# below): the cards the rule Split large issues checked, kept and would split, with their first reviews; unchecked:
# how many landed cards' last lint line (lintline(), lib/lint.sh) has a command skipped for a missing tool; report: the
# pack's test.report ({runner, format, path, env, args, option}: the runner setup found and how its times are read), null with
# none; routes: each
# Claude route, subscription and proxy, with its state (routesnow()); quarantined (line, field, time): each line of the
# card records the check set aside ($QUARANTINE, check()), until the owner removes it from that file or the check accepts it again (putback()); unknownRecords
# ({count, newest, line}, unknownrecs()): the card records the last check refused only for a field or step it does not
# know, which stay in the records and this engine skips, null with none; serviceOld
# (commit: the commit the machine's Conveyor runs, refused: the pack fields its schema does not name, or its check's
# lines, project: the project's commit, or null): the machine's Conveyor on another commit refuses this pack, so it
# does not serve the project (machinerefuses(), lib/install.sh); null when it reads it; machineHold ({since, card, sha,
# controls, cases}): the machine hold while it stands (machinehold(), lib/mainred.sh: the loop picks no card), else
# null, for the Foreman's watcher; blockPause: the reason the loop's picks are paused after cards blocked
# in a row ("3 cards in a row blocked: #7, #8, #9": blocknow(), lib/blockrun.sh; a loop
# started again refuses to pick for it too, so it is given whether a loop runs or not), else null, for the Foreman's watcher; landingPr ({number, url, merge, cards, carried}): the open pull request of Land as pr as
# GitHub last showed it ($LANDPR, prstate() and prsync(), lib/push.sh), with how many cards its pushed lines name or it carried from one closed unmerged (carried: the ids of those it carried), and its last merge (a merge
# GitHub refused gives the reason), for the Board's Merge and the Foreman; null with none open; landingMerged ({number,
# merged, issues, cards}): the last landing pull request merged, by Conveyor or on GitHub ($LANDPR's merged, until a new one is opened), with
# the issues whose pushed lines name it or an earlier one (each went to LANDING before it, so is merged with it) or
# whose cards it carried (a newer one closed unmerged, then it reopened: $LANDPR's carried), and those lines' card ids
# (cards: a Tests page fix card has no issue), for the Foreman's watcher, else null. Every object of it that names a main-red fix card
# (card) also has name, "Main is red (<commit>)", as rows.jq names it, and so does a Tests page card ("Tests page:
# <file>") and a land-branch card of a branch that names no issue ("Branch: <branch>"): the card has no issue (issue 0) to be shown by.
# A bad line is set aside first (check()); records that still do not check give no record: the reason and exit 1.
# It also says what the control record makes of the loop: state (running, paused, stopped, "paused by guard":
# a usage reading is at or over the guard, "paused: free disk <n> GB under the <floor> GB floor": the card
# folder's free space is under tunables.minFreeDiskGb (state(), lib/control.sh), "paused by quiet hours (until <HH:MM> UTC)":
# the UTC clock is inside rules.quiet, "paused by daily limit": today's spend
# is 90% or more of the rule dayusd (daywhy(), lib/records.sh), "paused by all-projects daily limit": the spend of every record of the host file is 90%
# or more of its dayUsd (machinedaywhy()), or "control record unreadable"; a loop that is not running picks nothing, whatever `loop` says of there being one; the running loop's own "control record unreadable" stands over
# this code's reading) and reason (why the record is unreadable, or, paused by a sign-in failure, that failure and what
# to run: the record's signin; paused by either daily limit, what was spent of it; null otherwise), guard: at (the guard's percent, null for none), reading and
# readAt (the reading it is held against, null when no guard is set or there is no reading), fiveHourAvailable
# (an account reports five-hour usage) and missing (true when a
# guard is set and there is no reading: the guard then pauses nothing), said (while the state is "paused by guard",
# the line that says the guard holds back the picks: guardhold(), lib/control.sh; null otherwise), start (where new issues start: queue or held;
# null when the record does not read), builderCap (the cap in force), building (the running loop's cards counted against that
# cap at its last count: every card on the belt but one that lands, run()) and waitingCount (its cards left
# out of the machine's count as they only wait; null for both when no loop runs), models and
# efforts (the ones in force, {claude, codex}: the next session's and the next review's), and homes (plan section 6).
# homes: each setting the loop reads, by its name in the pack (tunables.poll, rulings.log, checks)
# or the control record (control.cap, control.model, control.reviewer), as {value: the one in force, home: "pack",
# "schema default", "control record", "seed" (the control record leaves it to the seed, CTL0), or "none" for a pack
# field left out that has no default}.
homes() { # <control record>
  local a; modelcatalog a || a=null
  jq -c --slurpfile p "$PACK" --slurpfile s "$CODE/schema/pack.schema.json" --argjson c "$1" --argjson e "$EFFORTS" \
      --argjson d "$CAP0" "$SETTINGS"'
    (first(seatnow("builder"; $c)) // null) as $b | (first(seatnow("reviewer"; $c)) // null) as $r | settings($c; $e; {}) as $m
    | $p[0] as $p | $s[0].properties as $sp
    | def seat($k; $v): {value: $v, home: (if $m[$k].modelFrom == "control" then "control record" else "seed" end)};
      def f($k; $v; $d): {($k): (if $v != null then {value: $v, home: "pack"} elif $d != null then {value: $d, home: "schema default"} else {value: null, home: "none"} end)};
    [($sp.tunables.properties | to_entries[] | f("tunables.\(.key)"; $p.tunables[.key]; .value.default)),
     f("rulings.log"; $p.rulings.log; null), f("checks"; $p.checks; $sp.checks.default),
     {"control.cap": (if $c.cap != null then {value: $c.cap, home: "control record"} else {value: $d, home: "seed"} end),
      "control.model": seat("builder"; $b), "control.reviewer": seat("reviewer"; $r)}] | add' <<<"$a"
}
# With no file to read, each is {} with no jq started.
live() { # every live record there is, as one object by card
  local f c o=''
  for f in "$CARDS"/*.live; do c=${f##*/}; [ ! -e "$f" ] || o+=$(jq -c --arg c "${c%.live}" '{($c): .}' "$f" 2>/dev/null)$'\n'; done
  if [ -n "$o" ]; then jq -cs 'add // {}' <<<"$o"; else echo '{}'; fi
}
# The live record of each bug-card check that runs now (bugproof.sh bugproof(): its run on main's code without the fix,
# or a main-red fix card's run of main's failing cases, redproof(), in $CARDS/mainrun/<card>.unfixed), as one object by
# card; the Board shows it as the card's proof, and health counts it as the card's output. That run is no step of the card's records: between its build
# line and its review's start line, the card's own live record is gone.
proofs() {
  local f c o=''
  for f in "$CARDS"/mainrun/*.unfixed.live; do c=${f##*/}; [ ! -e "$f" ] || o+=$(jq -c --arg c "${c%.unfixed.live}" '{($c): .}' "$f" 2>/dev/null)$'\n'; done
  if [ -n "$o" ]; then jq -cs 'add // {}' <<<"$o"; else echo '{}'; fi
}
# The output of each card's test run, of the run again of its failed tests on main (mainred.sh verdicts(), in
# $CARDS/mainrun/<card>, whose live record is mainrun/<card>.live) and any legacy .mut files, as one object per card.
# Health reads the latest file time and the live record's last and progress. During the run on main the card writes no line and
# its own live record is gone or still. One jq reads the live records (each one line) and the file times; with no file, it is {} with no program started.
testouts() {
  local f c t o='' m=() s=(); for f in "$CARDS"/*.test "$CARDS"/*.mut "$CARDS"/*.mut.*; do [ ! -e "$f" ] || s+=("$f"); done
  for f in "$CARDS"/mainrun/*.live; do c=${f##*/}; c=${c%.live}; [[ $c == *.* ]] || [ ! -e "$f" ] || m+=("$f"); done
  if [ ${#s[@]} -gt 0 ]; then
    while read -r t f; do c=${f##*/}; case $c in *.mut | *.mut.*) c=${c%%.mut*} ;; *) c=${c%.test} ;; esac; [[ $c == *.* ]] || o+=$c$'\t'$t$'\n'; done < <(p_mtimes "${s[@]}")
  fi
  [ -n "$o" ] || [ ${#m[@]} -gt 0 ] || { echo '{}'; return 0; }
  # A live record that is gone, half written or holds no time gives no entry, and takes no other card's with it.
  o=$(jq -cRn --arg t "$o" '[(inputs | input_filename as $f | try ({key: ($f | sub(".*/"; "") | rtrimstr(".live")),
        value: (fromjson | [.last, .progress] | map(strings | fromdate) | max)}) catch empty),
      ($t | splits("\n") | split("\t") | select(length == 2 and (.[1] | test("^[0-9]+$"))) | {key: .[0], value: (.[1] | tonumber)})]
    | map(select(.value | type == "number")) | group_by(.key) | map({key: .[0].key, value: (map(.value) | max | todate)}) | from_entries' \
    "${m[@]}" < /dev/null 2>/dev/null)
  echo "${o:-{\}}"
}
# cycles: every set of open issues that depend on each other, lowest number first in each; those issues are
# never picked, nor is any issue that waits on one of them. null when gh did not list the open issues.
# before: the open issues waiting for the owner's yes before their build (SEE's before; none while the control
# record's rule "visible changes need the owner's yes" is off) with no card, and that
# nothing else keeps off the belt (awaiting-deploy, a hold of the
# control record, an area label never built): issue, title, section (the whole text of the section, never cut: the owner
# approves all of it, and the build is held to all of it; it goes to jq as a file, never as an argument, so no
# length of it passes the kernel's limit on one argument), since (when the issue was opened), lowest number first.
# null when gh did not list the open issues.
# untimed (on records slurped): the project's last card test runs that recorded no test times, so its test command
# prints no `TESTRUN sec` lines and no report of its runner was read (README.md, Test file times): of the
# last 5 card test runs that ran tests (pass or fail; no batch's reused line, no refused full run, none that selected
# no file), how many, when none of them recorded a file's times (times, an object even when each file was timed by
# the clock only); 0 when one did, or there is none. health and doctor say so.
UNTIMED='def untimed: [.[] | select(.step == "test" and (.result | IN("pass", "fail")) and .reused != true and (.refused | type) != "string"
    and .ended != "nothing selected" and (.selected.files // 1) > 0)] | .[-5:]
  | if length > 0 and all(.[]; .times | type != "object") then length else 0 end;'
# split (on the records and the retried lines): the cards the rule Split large issues checked (a split line, while it
# was shadow or on), for the Health view: kept (result kept) and wouldSplit (result split, built whole: in shadow, or
# slices that could not be filed), each {cards, reviewed (with a first review that said GO or NO-GO), go (that first
# review said GO, or NO-GO with none of its findings accepted by the judge: ownverdict() of jq/metrics.jq, loaded here,
# on a review line's accepted, HEALTHLINE), fixes (the fix lines of the reviewed ones)}, and split: the issues split into slices and not built
# (On). null when no card was checked.
SPLITM=$(<"$CODE/jq/metrics.jq")$'\n''def splitm($all): [$all | group_by(.card)[]
    | (map(select(.step == "split")) | last | .result) as $r | select($r | IN("kept", "split"))
    | {r: $r, built: any(.step == "worktree"),
       first: (map(select(.step == "review" and (.result | IN("GO", "NO-GO")))) | first
         | .accepted as $a | .result | ownverdict($a)), fixes: (map(select(.step == "fix")) | length)}]
  | def m: {cards: length, reviewed: (map(select(.first != null)) | length), go: (map(select(.first == "GO")) | length), fixes: (map(select(.first != null) | .fixes) | add // 0)};
    if . == [] then null else {kept: (map(select(.r == "kept")) | m), wouldSplit: (map(select(.r == "split" and .built)) | m),
      split: (map(select(.r == "split" and (.built | not))) | length)} end;'
# What health reads of each line of the records (linesum(), lib/records.sh): every field it reads below, the cycles
# (DEPS) and the issues before their build (SEE) take of a line, and none other: a line's tail, review and token counts
# were most of the bytes it read. A test line's times only as whether they are an object (untimed). The pick order
# (snapshot/upnext/) reads whether a start line holds a plan of a split, and a split line's time, resumed, filed, whether its
# slices are cards and the slices' dependsOn: without them the Board listed a slice of a plan not recorded as ready, which the pick does not take.
# It reads a picked line's entry too: without it the Board's order did not tie a card picked again for an entry (retry
# --fresh, then land-branch) to that entry, so an issue whose Depends on: line names the entry waited there for good. A landed line's filing too (landed(), DEPS).
# linesum() runs it as the view health of pylib.views (the form health of pylib/snapshot/linesum.py), which makes the
# same lines; this jq names that form to linesum().
HEALTHLINE='select(. != "") | fromjson | select(.step != "ask") | select(.step != "seats" or .card != "seats-\(.issue)") | {card, issue, step, of, time, result, followups} + if .step == "worktree" then {pid, started}
    elif .step == "blocked" then {reason, retriedAt, retriedBy, filing} elif .step == "landed" then {sha, filing} elif .step == "push" then {sha, reason, kind, timedOut, check, failedChecks, log, excerpt, started} elif .step == "pushed" then {pr, flaky, head}
    elif .step == "picked" then {mainRed, testFile, noIssue, entry, branch, title} elif .step == "decision" then {decision: (.decision | if type == "object" then {question} else null end)} elif .step == "review" then {accepted: (.judge.accepted | if type == "array" then length else null end)} elif .step == "start" and .replaces then {replaces} elif .step == "start" and .plan != null then {plan: true} elif .step == "split" then {split: (.split | objects | {resumed, filed, cards: (.cards != null), slices: [.slices[]? | {dependsOn}]})} elif .step == "lint" then {skipped: any(.lint.commands[]?; .result | strings | startswith("skipped"))} elif .step == "test" then {refused, reused, ended, selected, times: (if (.times | type) == "object" then {} else null end)}
    else {} end'
# Who gave a blocked card back is kept as its line's retriedBy (retry(), lib/issues.sh): `conveyor.sh retry` sets it
# (commands/retry.sh), review-retry for the standing review-retry's (needsretry(), lib/needsask.sh, and the Foreman's
# watcher, reviewretry(), foreman/watch-conveyor.sh, set CONVEYOR_REVIEWRETRY), yes for the owner's answer to a card
# waiting for their yes (CONVEYOR_RETRYYES: the Board's Approve and Decline), owner for the owner's own.
# REVIEWBLOCK: the block reason review-retry takes, a card blocked by its review ("the fix for [P1] ... did not hold
# after <n> rounds", card.sh, with any notes block() adds after it in brackets, lib/push.sh), as a jq regex.
# reviewblock() (pylib/rowsview.py) reads it from its line here.
# REVIEWAGAIN, a jq def: reviewretried($n; $lines) is the blocked line review-retry last gave back of issue $n, among
# $lines (its card records and its retried lines), or null. Only the last landed or pushed line resets the count.
# A card of the issue blocked now with such a line came after
# that retry, so the second block goes to the owner even with auto on (health's reviewRetried, needsask()).
# retryagain() in commands/retry.sh refuses another review-retry under the lock.
# For older records, reviewlanded($n; $lines) checks for a review-land retry after review-retry.
# landable($r; $rb) matches the reason the legacy review-land path accepts in commands/retry.sh: a review block
# ($rb, REVIEWBLOCK) that names no P0 (card.sh names a new P0 first, and a follow-up would land it on main), with no
# word or item of $r, the pack's auto.reserved and the owner's profile (heldlist(), lib/standing.sh), in any case and on
# word boundaries (HELDIN, lib/standing.sh, sourced here for it).
# reviewretried(), retrylines($old), and the count of a card with no GitHub issue, by its part (retrykeys($old; $tc),
# retrykey($ks), partlines($old; $ks)), are in jq/reviewretried.jq, which the snapshot reads too.
# cardnames($old): the name each card with no GitHub issue is shown by, of its picked line, as rows.jq names it.
# shellcheck disable=SC2034 # REVIEWBLOCK is read by needsretry() and needsask() in lib/needsask.sh
REVIEWBLOCK='\Athe fix for \[P[0-3]\][\s\S]* did not hold after [0-9]+ rounds?( \[[\s\S]*\])?\z'
. "$HERE/lib/standing.sh" && . "$HERE/lib/aliveshut.sh" && . "$HERE/lib/qsplit.sh" || return 1 # aliveshut(): health()'s alive.shut; qsplit(): putback()'s
# ROWDEFS: replaced, filingfail, notstage, wholeend and tobeshut, read from jq/rows.jq (as ARCHPICK, lib/archive.sh, reads filingfail), so
# health's closing line and stage of a card are the rows' own; needsask() (lib/needsask.sh) reads tobeshut from it.
ROWDEFS=$(sed -n '/^def replaced:/,/;$/p; /^def filingfail:/,/;$/p; /^def notstage:/p; /^def wholeend:/p; /^def tobeshut(/p' "$CODE/jq/rows.jq")$'\n'
REVIEWAGAIN="$HELDIN def reviewblock: \"${REVIEWBLOCK//\\/\\\\}\";"$'\n'$(<"$CODE/jq/reviewretried.jq")$'\n''  def cardnames($old): [.[], $old[] | select(.step == "picked") | {key: .card, value: (if (.mainRed | type) == "string" then "Main is red (\(.mainRed[0:12]))"
      elif (.testFile | type) == "string" then "Tests page: \(.testFile)" elif (.noIssue | type) == "string" then .noIssue
      elif .issue == 0 and (.branch | type) == "string" then "Branch: \(.branch)" else empty end)}] | from_entries;
  def reviewlanded($n; $l): reviewretried($n; $l) as $g | $g != null
  and any($l[]; .issue == $n and .step == "blocked" and .retriedBy == "review-land" and (.retriedAt | type) == "string" and .retriedAt > $g.retriedAt);
  def landable($r; $rb): (.reason | strings | test($rb)) and (.reason | startswith("the fix for [P0]") | not)
  and (.reason | heldin($r) | not);'
# Whether card <card>'s last end line (landed, pushed, closed or blocked) is still its block for the owner's yes (its
# reason starts with YES or LINTYES, yesforms(), lib/records.sh): status 1 when not, 2 when its records cannot be read
# or the two forms are not set (an empty form starts every reason).
# Asked under the records' lock by yesgate() (lib/needsask.sh), before the approval line is written, and by retry's
# retryagain() (commands/retry.sh) before the approval's retry (CONVEYOR_RETRYYES), as the line's write lets the lock go
# when gh ends and a `shut` can take it before the retry does.
yeswaits() { # <card>
  local l
  [ -n "${YES:-}" ] && [ -n "${LINTYES:-}" ] && l=$(stdb ask card "$1") || return 2
  jq -se --arg y "$YES" --arg ly "$LINTYES" 'map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | last
    | .step == "blocked" and (.reason | strings | startswith($y) or startswith($ly))' <<<"$l" >/dev/null || return 1
}
# When health first read each stopped process of the "<pid> TAB <started> TAB <card>" lines on stdin stopped, as ps
# gives no time a process stopped: <now> for one not read so before. $STATE.stopped keeps "<pid> TAB <started> TAB
# <epoch>" for those still stopped, so a stop is dated from the first reading of it, not from the card's last output.
# Prints "<pid> TAB <card> TAB <epoch>" a line; when the file cannot be written, each reads as stopped since <now>.
# With none stopped (no line), it empties the file and starts no program: health runs on every snapshot.
stopsince() { # <now>
  local f=$STATE.stopped w=$STATE.stopped.$$ l=''
  IFS= read -r -d '' l || :
  [ -n "$l" ] || { { : > "$f"; } 2>/dev/null; return 0; }
  { [ -f "$f" ] || : > "$f"; } 2>/dev/null || { printf '%s' "$l" | awk -F'\t' -v OFS='\t' -v now="$1" '{ print $1, $3, now }'; return; }
  printf '%s' "$l" | awk -F'\t' -v OFS='\t' -v now="$1" -v f="$f" -v w="$w" 'FILENAME == f { t[$1 FS $2] = $3; next }
    { k = $1 FS $2; if (!(k in t)) t[k] = now; if (!(k in kept)) { kept[k] = 1; print k, t[k] > w } print $1, $3, t[k] }' "$f" - \
    && if [ -f "$w" ]; then mv -f "$w" "$f"; else : > "$f"; fi
}

# <command> run under the main-red record's lock, shared, with the record's push entries ({check, card} each, as one
# JSON array; [] when none can be read) written to <file> first: each push entry's check (pushred(), lib/redfix.sh),
# each post check as "batch <check>" and each case file cut to 100 characters for a failed
# run before the push (pushtests(), lib/pushrun.sh, files those through mainred()). Bug: a fix card of that run's
# failure was not named (pushError.fix null). The snapshot's redpush() (pylib/snapshot/records.py) reads them alike.
# What must stay true: the push entries health reads
# and the card records it reads are of one time. redpick() (lib/mainred.sh) names a fix card in the record and appends
# its picked line under that lock, held alone, so a reader that copies the card records in <command> sees both or
# neither: read apart, a fix card picked between the two reads was named with no line of it (read as gone while it
# was in its build step, issue 2061), or had its line with no name (on the belt, while the push block read its card as
# not picked). A lock not had in LOCKLIMIT seconds (a pick stopped while it held it) reads the record as it is.
redheld() { # <file> <command> [<arg>...]
  local lock='' rc f=$1; shift
  { exec {lock}>>"$MAINRED.lock"; } 2>/dev/null && flock -s -w "$LOCKLIMIT" "$lock" 2>/dev/null
  { [ -s "$MAINRED" ] && jq -c '[.reds[]? | objects | .card as $c |
    (select(.push != null) | {check: .push.check, card: $c}),
    (.post.checks[]? | {check: ("batch " + .), card: $c}),
    (.cases[]? | objects | select(.file | type == "string") | {check: .file[0:100], card: $c})]' "$MAINRED" 2>/dev/null; } > "$f" || echo '[]' > "$f"
  "$@"; rc=$?
  [ -z "$lock" ] || exec {lock}>&-
  return "$rc"
}

# The snapshot build's pause points, for the test cases: with CONVEYOR_SNAP_HOOK set, the program it names is run with
# the point's name as its one argument, and waited for: copied (just after the copy of the card records is read), rows
# (just before the rows), health (just before health reads the free disk), cardruns (just before the card runs are
# read) and tests (just after the tests part is made, before it is kept; not when the kept part is taken)
# (snapshot(), lib/snapshot.sh, and health() below). Its output is not the snapshot's, and its exit is not read.
# With it not set, nothing runs. The Python build calls the same points (snaphook(), pylib/snapshot/procs.py), with
# CONVEYOR_SNAP_HOOK given as its fact snaphook (snapfacts(), lib/snapshot.sh): the daemon's build has not this
# environment.
snaphook() { [ -z "${CONVEYOR_SNAP_HOOK:-}" ] || "$CONVEYOR_SNAP_HOOK" "$1" > /dev/null || :; } # <point>

# Each fork of the project's live loop (loop.json, saysloop(), lib/paths.sh) that has no child process and has used
# more than SPINCPU seconds of processor time (p_spinforks, lib/portable.sh): "<pid> TAB <age, s> TAB <processor
# time, s>", one a line; nothing with no live loop. health's spinningForks and doctor's warning (spindoctor()) name
# each. saysloop's match of loop.json leaves the loop's pid in BASH_REMATCH (p_alive does no =~ match).
SPINCPU=300
loopspins() { saysloop && p_spinforks "${BASH_REMATCH[1]}" "$SPINCPU"; }
# doctor's warning line for each such fork, with its pid, its age and its processor time.
spindoctor() {
  local p a c
  while IFS=$'\t' read -r p a c; do
    [ -z "$p" ] || echo "warning: the loop's fork $p has no child process and has used $((c / 60)) min $((c % 60)) s of processor time since it started $((a / 60)) min $((a % 60)) s ago; fix: stop it with kill $p (SIGTERM)"
  done < <(loopspins)
}

# READCHECKED, when set, says READ is a copy that check() has already passed and nothing appends to (the snapshot's):
# health does not check it again. REDPUSH, when set, is the file of the main-red record's push entries that
# redheld() wrote with that copy (whole(), snapcopy()); with none, health reads the record as it is now.
health() {
  local tc=/dev/null mr=/dev/null
  [ ! -e "$MAINRED" ] || mr=$MAINRED
  [ ! -e "$TESTACTS/cards.json" ] || tc=$TESTACTS/cards.json
  local wt stopped en e t n loop=true gh=false ghr=null ghwhy='' free a not=() lv c r=null cap bw bp cyc=null pu=null pl=null pm pn bf=null st why='' said gs gone cm ol rm mc tr sp so co hd rc ps carry rp sf
  { [ -n "${READCHECKED:-}" ] || check; } && lv=${LIVEJSON:-$(live)} || return 1
  # The records and the retried lines, as health reads them (HEALTHLINE).
  hd=$(mktemp -d) || return 1
  rp=${REDPUSH:-$hd/redpush}; [ -n "${REDPUSH:-}" ] || redheld "$rp" :
  linesum "$READ" "$STATE.health" "$hd/rec" "$HEALTHLINE" && linesum "$READ_OLD" "$RETRIED.health" "$hd/old" "$HEALTHLINE" || { rm -rf "$hd"; return 1; }
  # Each open card's process, as its last worktree line names it: "<card> TAB <pid> TAB <started>"; then each card whose process is gone (["<card>"]), and each whose process is alive with its pid ({"<card>": pid}: own).
  wt=$(jq -rs '[group_by(.card)[] | select(all(.step | IN("landed", "closed", "blocked") | not))
      | map(select(.step == "worktree" and (.pid | type) == "number")) | last | select(.) | "\(.card)\t\(.pid)\t\(.started // "")"] | .[]' "$hd/rec") || { rm -rf "$hd"; return 1; }
  { IFS= read -r gone && IFS= read -r own; } < <(while IFS=$'\t' read -r k p t; do [ -z "$k" ] || { p_alive "$p" "$t" && printf '%s\t%s\n' "$k" "$p"; } || printf '%s\n' "$k"; done <<<"$wt" | jq -Rcs 'split("\n") | map(select(. != "") | split("\t")) | (map(select(length == 1) | .[0]), (map(select(length == 2) | {key: .[0], value: (.[1] | tonumber)}) | from_entries))') || { rm -rf "$hd"; return 1; }
  # The reason names the live control record (LIVECTL, which snapshot() keeps of CONTROL, paths.sh), never the
  # snapshot's copy of it, which is gone once it ends.
  c=$(ctl 2>/dev/null) || { c=null; why=$(CONTROL=${LIVECTL:-$CONTROL} notwhole); }
  if a=${ISSUESJSON:-$(openissues number,title,body,labels,createdAt 2>/dev/null)} && [ "$a" != null ]; then
    cyc=$(jq -c --slurpfile cards "$hd/rec" "$DEPS"' cycles($cards)' <<<"$a" 2>/dev/null) && [ -n "$cyc" ] || cyc=null
    bf=$(jq -c --slurpfile cards "$hd/rec" --argjson c "$c" --arg built "$BUILT" \
        --arg area "$AREA" --argjson np "$NONPRODUCT" "$SEE"'
      ($cards | map({key: (.issue | tostring), value: true}) | from_entries) as $takenk | ($c // {}) as $c
      | [.[] | (.labels // [] | map(.name)) as $l
         | select($c.rules.visible != false and before($area; $np) and ($takenk[.number | tostring] | not) and ($l | index($built) | not)
             and (.number | IN(($c.held // [])[]) | not) and ($l | any(IN(($c.rules.never // [])[])) | not))
         | {issue: .number, title: ((.title // "")[0:200]), section: section, since: (.createdAt // null)}] | sort_by(.issue)' <<<"$a" 2>/dev/null) \
      && [ -n "$bf" ] || bf=null
  fi
  cap=$(capnow "$c") || cap=null
  # The guard's reading is that of the accounts the next card will use.
  ! anyguardon "$c" || r=$(guardread "$c" health); [ -n "$r" ] || r=null
  # The loop runs while its run lock is held and loop.json names no gone loop (saysloop(), lib/paths.sh: issue 2710).
  { ( flock -n 9 ) 9>>"$STATE.run" || { saysloop; [ $? = 1 ]; }; } && loop=false
  # The engine (the loop's own process, as loop.json names it, idle or running cards) while the loop runs, and each
  # open card's process, when a stop signal holds it (state T, p_stopped): nothing of theirs moves until it is given
  # SIGCONT, and the loop's own stall watcher stops with it. {engine: {pid, since, pids} or null, cards: {"<card>": {pid,
  # of: "engine" or "card", since, own, pids (of "card")}}}: each live card of a stopped engine names the engine, as its
  # own process resumed under it still moves nothing, and own ({pid, since, pids}) when its own process is stopped too,
  # as resuming the engine leaves that one stopped. since: when health first read it stopped (stopsince()).
  en=''
  [ "$loop" = true ] && IFS=$'\t' read -r e t < <(jq -r '[.pid, .started] | @tsv' "$SAYS" 2>/dev/null) && [[ $e =~ ^[0-9]+$ ]] \
    && p_alive "$e" "$t" && p_stopped "$e" && en=$e$'\t'$t
  [[ ${CONVEYOR_NOW:-} =~ ^[0-9]+$ ]] && n=$CONVEYOR_NOW || printf -v n '%(%s)T' -1
  # With none stopped, the record is the one jq makes of no line, and no jq starts.
  stopped=$({ [ -z "$en" ] || printf '%s\t\n' "$en"
      while IFS=$'\t' read -r k p t; do
        [ -n "$k" ] && p_alive "$p" "$t" || continue
        [ -z "$en" ] || printf '%s\t%s\n' "$en" "$k"
        ! p_stopped "$p" || printf '%s\t%s\t%s\n' "$p" "$t" "$k"
      done <<<"$wt"; } | stopsince "$n") || { rm -rf "$hd"; return 1; }
  if [ -z "$stopped" ]; then stopped='{"engine":null,"cards":{}}'
  else
  stopped=$(jq -Rcs --arg e "${en%%$'\t'*}" 'split("\n") | map(select(. != "") | split("\t") | {pid: (.[0] | tonumber), card: .[1], since: (.[2] | tonumber | todate)})
      | {engine: (map(select(.card == "") | {pid, since}) | first // null),
         cards: (map(select(.card != "")) | group_by(.card) | map((map(select((.pid | tostring) == $e)) | first) as $g
           | (map(select((.pid | tostring) != $e) | {pid, since}) | first) as $o
           | {key: .[0].card, value: (if $g then {pid: $g.pid, of: "engine", since: $g.since} + (if $o then {own: $o} else {} end) else {pid: $o.pid, of: "card", since: $o.since} end)}) | from_entries)}' <<<"$stopped") || { rm -rf "$hd"; return 1; }
  # Each stopped process named (the engine, a card's own) with pids: it and every process under it that is stopped
  # (p_stoppedtree), it first, so the command that resumes it reaches the builder and its timeout wrapper too.
  sp=$(for p in $(jq -r '[.engine.pid?, (.cards[] | .pid, .own.pid?)] | map(numbers) | unique | .[]' <<<"$stopped"); do
      p_stoppedtree "$p" | jq -Rcs --arg p "$p" '{($p): split("\n") | map(select(. != "") | tonumber)}'; done | jq -cs 'add // {}') \
    && stopped=$(jq -c --argjson sp "$sp" 'def tree: . + {pids: ([.pid] + (($sp[.pid | tostring] // []) - [.pid]))};
      (.engine |= if . then tree else . end) | .cards |= map_values(if .of == "card" then tree else . end | if .own then .own |= tree else . end)' <<<"$stopped") \
    || { rm -rf "$hd"; return 1; }
  fi
  # The loop's childless forks over SPINCPU processor seconds (loopspins()); with none, no jq starts.
  sf=''; [ "$loop" != true ] || sf=$(loopspins)
  if [ -z "$sf" ]; then sf='[]'
  else sf=$(jq -Rcs 'split("\n") | map(select(. != "") | split("\t") | map(tonumber) | {pid: .[0], ageSec: .[1], cpuSec: .[2]})' <<<"$sf") || { rm -rf "$hd"; return 1; }; fi
  # One free space reading for the state and the Disk row (diskFreeKb), so the two never differ. The snapshot's pause
  # point health comes just before it (snaphook(), lib/snapshot.sh).
  snaphook health; free=$(diskfree) || free=''
  st=$(state "$c" "$r" "$free")
  [ -n "$free" ] || free=null
  # A loop a sign-in failure paused (signinpause()) says why, and what to run.
  [ "$st" != paused ] || why=$(jq -r '.signin // ""' <<<"$c")
  # A loop either daily dollar limit paused says what was spent of it (daywhy(), machinedaywhy(), lib/records.sh).
  case $st in "paused by daily limit") why=$(daywhy "$c") || why='' ;; "paused by all-projects daily limit") why=$(machinedaywhy) || why='' ;; esac
  # A running loop whose pick waits for GitHub's limit to reset (ghwait(), lib/ghlimit.sh) says so, and until when.
  [ "$st" != running ] || why=$(ghwait 2>/dev/null) || why=''
  if [ "$loop" = true ] && [ "$st" = running ] && [ -z "$why" ]; then
    why=$(jq -r 'select(.state == "running") | .reason // ""' "$SAYS")
  fi
  if [ "$loop" = true ] && said=$(jq -ce 'select(.state == "control record unreadable" and (.pid | type == "number")) | {pid, reason}' "$SAYS" 2>/dev/null) \
    && kill -0 "$(jq -r .pid <<<"$said")" 2>/dev/null; then st='control record unreadable'; why=$(jq -r '.reason // ""' <<<"$said"); fi
  gs=$(guardhold "$st" "$r")
  [ "$loop" = true ] && cm=$(jq -ce '.commit | strings' "$SAYS" 2>/dev/null) || cm=null
  # The running loop is limited by --only (turnsay()'s only): it picks no fix card.
  [ "$loop" = true ] && ol=$(jq -e '.only | arrays | length > 0' "$SAYS" 2>/dev/null) || ol=false
  # The running loop's last count: {building: the cards counted against the cap, waiting: those left out of the machine's count}.
  [ "$loop" = true ] && bw=$(jq -ce 'select((.building | type) == "number" and (.waiting | type) == "number") | {building, waiting}' "$SAYS" 2>/dev/null) || bw='{"building":null,"waiting":null}'
  # The pause of the loop's picks after cards blocked in a row, or "" (blockPause below: blocknow(), lib/blockrun.sh).
  bp=$(blocknow "$c")
  # The push in progress, whoever started it (the loop, Push now, Push landed): stale when its process is gone and it
  # did not end (push() clears the record at its end); line, the newest line of its log, or its last "N/M passed";
  # tail, the last 20 lines of its log that are not blank, so the Board shows each line the hook wrote; files, the run before the push's chosen, done and failed test files (pushprog(), lib/pushrun.sh), else null.
  # started: when the push began (a record with none: its stage's since).
  if pu=$(jq -ce 'select((.pid | type == "number") and (.since | type == "string")) | {pid, job, since, started: ((.started | strings) // .since), sha, stage: (.stage // null), log: (.log // null), base: ([.base | arrays | .[] | strings]), files: (.files | objects // null)}' "$PUSHING" 2>/dev/null); then
    kill -0 "$(jq -r .pid <<<"$pu")" 2>/dev/null && a=false || a=true
    pu=$(jq -c --argjson stale "$a" --rawfile out <(f=$(jq -r '.log // empty' <<<"$pu"); [ -z "$f" ] || tail -c 65536 "$f" 2>/dev/null) '
      (($ENV.CONVEYOR_NOW // "" | tonumber?) // now) as $now
      | ($out | gsub("\u001b\\[[0-9;?]*[A-Za-z]"; "") | gsub("\r"; "\n") | split("\n") | map(select(test("\\S")))) as $l
      | . + {stale: $stale, sec: ([$now - (.since | fromdate), 0] | max | floor),
             line: (([$l[] | select(test("\\b[0-9]+/[0-9]+ passed\\b"))] | last) // $l[-1] // null | if . then .[0:300] else . end), tail: ($l[-20:] | map(.[0:300]))}' <<<"$pu") || pu=null
  else pu=null; fi
  if [ -e "$PUSHLAST" ] && [ ! -s "$PUSHLAST" ]; then pl='{"unknown":"The result of the last push could not be written"}'
  else pl=$(jq -ce 'objects | select(.time | type == "string")' "$PUSHLAST" 2>/dev/null) || pl=null; fi
  # Signed in (ghok, read without the network); only then whether GitHub answers (ghreach): null when signed out.
  # Not signed in: why (ghok's GHWHY, health ghWhy), so a wake can say it (#490). ghRead names the GitHub read both
  # answers are from (ghok's GHREAD).
  local tracker=null
  if [ "$(_tracker_type)" = github ]; then
    if ghok; then gh=true; ghreach && ghr=true || ghr=false; else ghwhy=$GHWHY; fi
  else
    tracker=$(PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.snapshot.healthin trackerhealth "${STATE%/*}" "$MAIN" "$REPO") \
      || { rm -rf "$hd"; return 1; }
  fi
  # The card the machine holds back (room()), while the loop runs: {issue, reason, since}.
  rm=null; [ "$loop" != true ] || rm=$(jq -ce 'select((.issue | type == "number") and (.reason | type == "string"))' "$ROOMF" 2>/dev/null) || rm=null
  mc=$(mhost); mc=${mc:-null}
  # The cores kept for the user (the host file's reserveCores, lib/slots.sh slot_reserved) and the test-slot pool's
  # size on the cores left (null when the pool cannot be read), or why this machine cannot keep cores, for the Rules tab.
  # The pool as the caller read it when SLOTSREAD is set (the snapshot's), else read here; slot_pool (slot_cpuset) also
  # read the cores kept (SLOT_KEPT), so no program starts for them again.
  co=$( { [ -n "${SLOTSREAD:-}" ] || slot_pool; } >/dev/null 2>&1 && n=$SLOT_N || n=null
    jq -cn --argjson n "$n" --arg r "$(printf '%s\n' "${SLOT_KEPT[@]+"${SLOT_KEPT[@]}"}")" --arg why "$(slot_reserve_why)" \
      '{reserved: ($r | split("\n") | map(select(. != "") | tonumber)), slots: $n, unavailable: (if $why == "" then null else $why end)}') || co=null
  # How the test times are read from the runner's report (the pack's test.report, written by setup), for untimed.
  # The pack's values as packget keeps them: no program of its own.
  packget test.report tr 2>/dev/null && [ -n "$tr" ] || tr=null
  # The machine's Conveyor on another commit whose own check refuses this pack (machinerefuses, lib/install.sh).
  so=$(machinerefuses | jq -Rc 'split("\t") | select(length == 3) | {commit: .[0], refused: .[1], project: (.[2] | if . == "" then null else . end)}') \
    && [ -n "$so" ] || so=null
  for a in "$(pushed)" "refs/remotes/$REMOTE/$BRANCH"; do
    [ -z "$a" ] || ! git rev-parse -q --verify "$a^{commit}" >/dev/null 2>&1 || not+=("$a")
  done
  local hasbase=false
  if [ "${#not[@]}" != 0 ] && [ -n "$REMOTE" ] && git remote get-url -- "$REMOTE" >/dev/null 2>&1; then
    hasbase=true
  fi
  # The last push's ahead, counted now: the commits main had at its end that the remote still lacks (a push by hand
  # since then moves the remote; a landing since then is not counted).
  if [ "$pl" != null ] && pm=$(jq -re '.main | strings' <<<"$pl" 2>/dev/null); then
    if [ "$hasbase" = false ]; then pl=$(jq -c '.ahead = null' <<<"$pl")
    elif pn=$(git rev-list --count "$pm" --not "${not[@]}" 2>/dev/null); then pl=$(jq -c --argjson n "$pn" '.ahead = $n' <<<"$pl"); fi
  fi
  # The commits the push in progress carries (its cards, below): those of its commit past what the remote held when it
  # began (its record's base). Not past the remote now: the push moves $PUSHED as git push ends, before it writes its
  # cards' pushed lines. A record with no base: past the remote now.
  carry=''; ps=$(jq -r '.sha | strings' <<<"$pu" 2>/dev/null) && [ -n "$ps" ] && mapfile -t a < <(jq -r '.base[]' <<<"$pu") \
    && { [ ${#a[@]} != 0 ] || a=("${not[@]}"); } && carry=$(git rev-list "$ps" --not "${a[@]}" 2>/dev/null) || carry=''
  # The landing pull request as GitHub has it (prsync(), lib/push.sh); under `watch`, its slower timer asks (github()); in a
  # snapshot with no feed, snapask() asks (commands/snapshot.sh).
  [ -n "$GITHUB" ] || prsync
  # The records read beside it (pw, mh, rd, lp, lm, qt): one that is missing or empty starts no jq.
  jq -cs --argjson loop "$loop" --argjson hasbase "$hasbase" --argjson gh "$gh" --argjson ghr "$ghr" --arg ghwhy "$ghwhy" --arg ghread "$GHREAD" --argjson free "$free" --argjson stuck "$STUCK" --argjson sstuck "$SESSION_STUCK" --argjson casestuck "$CASE_STUCK" --argjson waitlimit "$WAIT_LIMIT" --argjson gone "$gone" --argjson own "$own" --argjson stopped "$stopped" --argjson spinning "$sf" --slurpfile livef <(printf '%s' "${lv:-{\}}") --argjson proof "$(proofs)" --argjson testout "$(testouts)" \
    --arg state "$st" --arg why "$why" --arg gsaid "$gs" --argjson commit "$cm" --argjson only "$ol" --argjson ctl "$c" --argjson r "$r" --arg yes "$YES" --arg lintyes "$LINTYES" --arg priv "$PRIVSHUT" --arg ownshut "$OWNSHUT" --arg engshut "$ENGSHUT" \
    --slurpfile tc "$tc" --slurpfile mr "$mr" --argjson tracker "$tracker" \
    --slurpfile pw <([ ! -s "$PUSHWAIT" ] || jq -c 'objects | select(.at | strings | fromdate?)' "$PUSHWAIT" 2>/dev/null) --argjson turn "$((POLL > IDLE ? POLL : IDLE))" \
    --argjson cap "$cap" --argjson bw "$bw" --arg bpause "$bp" --arg repo "$REPO" --argjson room "$rm" --argjson machine "$mc" --argjson cores "$co" --argjson force "$(inforce "$c")" --argjson cycles "$cyc" --slurpfile before <(printf '%s\n' "$bf") --argjson pushing "$pu" --argjson pushlast "$pl" --argjson homes "$(homes "$c")" --argjson routes "$(routesnow)" --argjson report "$tr" --argjson serviceold "$so" \
    --slurpfile old "$hd/old" --slurpfile mh <([ ! -s "$MACHINEHOLD" ] || jq -c 'objects | {since, card, sha, controls, cases}' "$MACHINEHOLD" 2>/dev/null) --slurpfile rd "$rp" --slurpfile lp <([ ! -s "$LANDPR" ] || jq -c 'objects | select(.merged == null and .closed == null and (.number | type) == "number") | {number, url, merge, carried: (.carried // [] | arrays)}' "$LANDPR" 2>/dev/null) --slurpfile lm <([ ! -s "$LANDPR" ] || jq -c 'objects | select(.merged != null and (.number | type) == "number") | {number, merged, carried: (.carried // [] | arrays)}' "$LANDPR" 2>/dev/null) --slurpfile qt <([ ! -s "$QUARANTINE" ] || jq -c 'objects | {line, field, time}' "$QUARANTINE" 2>/dev/null) --argjson unk "$(unknownrecs)" --rawfile ans <(answeredmarks) --rawfile ahead <(git rev-list "refs/heads/$BRANCH" --not "${not[@]}" 2>/dev/null) --rawfile carry <(printf '%s\n' "$carry") "$UNTIMED$SPLITM$REVIEWAGAIN$ROWDEFS"'
    $livef[0] as $live | (($ENV.CONVEYOR_NOW // "" | tonumber?) // now) as $now
    | ($ahead | split("\n") | map(select(. != "")) | INDEX(.)) as $ahead
    | cardnames($old) as $names
    | [.[] | select(.step == "landed" and $ahead[.sha]) | {card, issue, sha, since: .time}] as $un
    # The cards the push in progress carries: each whose landed commit is one it carries.
    | ($carry | split("\n") | map(select(. != "")) | INDEX(.)) as $carry
    | (if $pushing == null then null else [.[] | select(.step == "landed" and $carry[.sha]) | {card, issue}] | unique_by(.card) end) as $carried
    | [.[] | select(.step == "push" and .result == "fail" and $un[0] and .time >= $un[0].since)] as $fail
    # The card lines grouped by card once, for each part below that reads them by card. A card whose lines are all push
    # lines has no group here (as when the push lines were taken out before the grouping).
    | group_by(.card) as $bycard
    | [$bycard[] | map(select(.step != "push")) | select(length > 0)
        # Its closing line as rows.jq names it: a blocked line a later landed, pushed or closed line of the record follows does not count; a pushed line does not follow one of a failed filing (landfile(), lib/cardland.sh; rows.jq filingfail).
        # Its stage: its last line that sets a stage (one that notstage, in rows.jq, does not name), else its last line.
        | {card: .[0].card, issue: .[0].issue, last: last, stage: ((map(select(notstage | not)) | last) // last), end: (first as $w | (map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | . as $e
             | [range(length) as $i | $e[$i] | select(.step != "pushed" and (.step != "blocked" or (filingfail as $f | $e[$i + 1:] | all(.step == "blocked" or ($f and .step == "pushed")))))] | last)
             # With none, its first line when that is the whole line of an ended whole-feature review (wholeend, rows.jq: whole-<parent>).
             // (if $w | wholeend then $w else null end)),
           # Its output: the live record of the step it began, or, between two steps (its last line no start), that of
           # the run of its bug-card check on main code (proofs(): the run of main failing cases of a main-red fix card too);
           # in a step it began, the output of its test run and of the run again of its failed tests on main (testouts()).
           out: (last as $l | [($live[.[0].card] | select(. != null and $l.step == "start" and $l.of == .step)), ($proof[.[0].card] | select(. != null and $l.step != "start")),
             ($testout[.[0].card] | select(. != null and $l.step == "start") | {last: .})
             | [.last, .progress] | map(strings) | max | strings] | max)}] as $c
    # reviewRetried: the card came after a review block of its issue or part was given back (reviewretried(), above),
    # so review-retry gives it back no more (pylib/foreman/common_wake.py retryable()).
    | retrykeys($old; $tc[0]) as $ks | partlines($old; $ks) as $all
    | ($tc[0] + $mr[0] | replaced) as $replaced
    | ($c | map(select(.end.step == "blocked" and $replaced[.card] == null) | {card, issue, reason: .end.reason, since: .end.time}
        + (if (.issue | numbers) > 0 and reviewretried(.issue; $all) != null then {reviewRetried: true}
           elif .issue == 0 and $ks[.card] != null then {reviewRetried: (reviewretried($ks[.card]; $all) != null)} else {} end))) as $b
    | [$priv, $ownshut, $engshut] as $shuts
    # The card a card waits on, its issue and where it is: its step on the belt (of its stage: a fit line, say, is not
    # one), blocked, landed, closed (tobeshut too), queued (`retry` gave its issue back) or gone (in no record).
    | def holder($h): ([$c[] | select(.card == $h)] | first) as $r | ([$old[] | select(.card == $h)] | first) as $o
        | {card: $h, issue: ($r.issue // $o.issue // ($h | capture("-(?<n>[0-9]+)$").n | tonumber? ) // null),
           state: (if $r != null then (if $r.end then (if $r.end.step == "blocked" and ($r.end | tobeshut($shuts)) then "closed" else $r.end.step end) else $r.stage | if .step == "start" then .of else .step end end) elif $o then "queued" else "gone" end)};
    [$c[] | select(.end == null) | .card] as $open
    # A card in its land step (its landed line closes it, so its push is
    # never here), while the loop runs, is not gone for its session process having ended: the loop does that work.
    # It is held to STUCK from its last line, as any step.
    | [$c[] | select((.card | IN($gone[])) and ($loop and .last.step == "start" and .last.of == "land" | not)) | .card] as $gone
    # A card waiting at its claim: the live record of the step it is running names the card it waits on and was brought
    # up to date within STUCK.
    | def atclaim: $live[.card] as $v | .last.step == "start" and .last.of == $v.step
        and ($v.waits.on | type) == "string" and ($v.last | type) == "string" and $now - ($v.last | fromdate) < $stuck;
      # A card waiting in its test step for main to change (mainred.sh mainwait(), redholdwait()): the live record of
      # the step it began says so in its action. Its record is not brought up to date while a run on main runs (its own,
      # or that of another card on the same file, which it waits for), so the wait is never silence: only its process gone, or
      # stopped, makes it stuck (issue 1802). A live record of another step, or with no such action, is no wait.
      def mainwaits: $live[.card] as $v | .last.step == "start" and .last.of == "test" and ($v | type) == "object"
        and $v.step == "test" and ($v.action | type) == "string" and ($v.action | startswith("waiting for main to change: "));
      # A holder that is alive: on the belt, its process there.
      def alive($h): ($h | IN($open[])) and ($h | IN($gone[]) | not);
      # A stuck list with more entries: one for a card the list holds already adds what it says to the entry of that card.
      def also($more): reduce $more[] as $m (.; (map(.card) | index($m.card)) as $i | if $i == null then . + [$m] else .[$i] += $m end);
      # A card that has waited on other cards for more than WAIT_LIMIT minutes in all: its waits that ended
      # (waited.before of the live record, seconds) and the one it is in, its holder alive ($a true) or not. One whose
      # holder is not alive is stuck, however short its wait on that holder; longWait keeps those on a live holder not
      # in stuck (no progress, a stop): a wait on live cards is a wait, not a stuck card (issue 3152).
      def longwaits($a): [$c[] | select(.end == null) | $live[.card] as $v | ($v.waits.on // null) as $h
          | select($h != null and alive($h) == $a and .last.step == "start" and .last.of == $v.step and ($v.at | type) == "string")
          | ((($v.waited.before | numbers) // 0) + $now - ($v.at | fromdate)) as $w | select($w > $waitlimit * 60)
          | {card, issue, step: "waiting", since: $v.at, waitsOn: holder($h), waitedMin: ($w / 60 | floor),
             waitedOn: [(($v.waited.behind | arrays) // [$h])[] | strings | holder(.)]}];
    {time: ($now | todate), repo: $repo, loop: $loop, room: $room, machine: $machine, cores: $cores, commit: $commit, state: $state, reason: (if $why == "" then null else $why end),
       guard: {at: ($r.threshold // $ctl.guard // $ctl.guard5h // $ctl.codexGuard // $ctl.codexGuard5h), reading: $r.pct, readAt: $r.time,
         window: $r.window, account: $r.account, cli: $r.cli, resetsAt: $r.resetsAt,
         fiveHourAt: $ctl.guard5h, fiveHourReading: $r.fiveHourReading, fiveHourResetsAt: $r.fiveHourResetsAt,
         codexAt: $ctl.codexGuard, codexFiveHourAt: $ctl.codexGuard5h,
         fiveHourAvailable: ($r.fiveHourAvailable // false),
         state: (if $r.stale == false then "fresh" elif $r.stale and $r.pct >= $r.threshold then "stale-held" else $r.state end),
         missing: ($r.state != "no-subscription" and ($ctl.guard // $ctl.guard5h // $ctl.codexGuard // $ctl.codexGuard5h) != null and $r.pct == null), said: (if $gsaid == "" then null else $gsaid end)}, start: $ctl.start, newest: (last.time // null),
       # Not a card about to be closed as shut (tobeshut): it is stopped, not blocked, and nothing waits for the owner
       # there, so the Foreman has nothing to wake for (needsask() too).
       blocked: ($b | map(select((.reason | startswith($yes) or startswith($lintyes)) or tobeshut($shuts) | not))),
       waiting: ($b | map(select(.reason | startswith($yes) or startswith($lintyes)))),
       asks: (($ans | split("\n") | map(select(. != ""))) as $ans | [$c[] | select(.end == null and .last.step == "decision" and (.last.decision | type) == "object" and (.card | IN($ans[]) | not)) | {card, issue, question: .last.decision.question, since: .last.time}]),
       stuck: ($c | map(select(.end == null) | . + {since: ([.last.time, .out // ""] | max)}
           # A session (build, fix, rebase) that says nothing is listed after SESSION_STUCK, when that is sooner, and only
           # while it uses no CPU either: its live record of the step ($sl) has cpuAt, its last CPU use the watch of the
           # step read (watch()), so a session that works with no line for that long is not stuck. One so listed says what it
           # lacks: outputAt, the newest line that record read from the session (.last; null: no live output was recorded;
           # an edit in its worktree, .progress, is not output), and process: "gone" (the card process), "idle" (a session runs,
           # its record naming its pid, its last CPU use at cpuAt, null when none was read), or "none": no session runs now
           # (the pause before a step runs again, after a stall or a refusal of the model API, or the wait for its CLI). Any card, whatever its step, is not late while a process under its own process used CPU within its limit ($tb; $tc: treeCpuAt of its live record, watch(); only a time of the form 2026-01-02T03:04:05Z is read), so a session that names no session pid is "busy" (cpuAt: $tc) only when it is listed for a stopped process; else it is "none".
           | (.last.step == "start" and (.last.of | IN("build", "fix", "rebase"))) as $ses | (.card | IN($gone[])) as $g
           | (.last.of as $o | $live[.card] | if $ses and . != null and .step == $o then . else {} end) as $sl | (first($live[.card] | objects | .treeCpuAt | strings | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))) // null) as $tc | (if $ses then [$stuck, $sstuck] | min else $stuck end) as $lim | ($tc != null and $now - ($tc | fromdate) < $lim) as $tb
           | ($g or (mainwaits or .last.step == "decision" | not) and $now - ([.since, ($sl.cpuAt | strings) // "", $tc // ""] | max | fromdate) >= $lim) as $late
           | select($late or $stopped.cards[.card])
         | ($live[.card].waits.on // null) as $h
         | {card, issue, step: (if $h then "waiting" else .last | if .step == "start" then .of else .step end end), since} + (if $h then {waitsOn: holder($h)} else {} end)
           + (if $late then {late: true} else {} end)
           + (if $ses and ($late or $tb and ($sl.pid | type) != "number") then {outputAt: (($sl.last | strings) // null)} + (if $g then {process: "gone"} elif ($sl.pid | type) == "number" then {process: "idle", cpuAt: (($sl.cpuAt | strings) // null)} elif $tb then {process: "busy", cpuAt: $tc} else {process: "none"} end) else {} end))
         # A step the engine ended for making no progress, run once more (watch()): stuck since its progress stopped,
         # for as long as the run after it goes on.
         | . + [$c[] | select(.end == null and (.card | IN($gone[]) | not)) | $live[.card] as $v
             | select(($v.stalled | type) == "string" and .last.step == "start" and .last.of == $v.step) | {card, issue, step: $v.step, since: $v.stalled}]
         | group_by(.card) | map(last + (if ($live[.[0].card].stalled | type) == "string" and (.[0].card | IN($gone[]) | not) then {did: "ended and retried"} else {} end))
         | . as $s
         | . + [$c[] | select(.end == null and (.card | IN($s[].card) | not)) | $live[.card] as $v | ($v.waits.on // null) as $h
             | select($h != null and (alive($h) | not) and ($v.at | type) == "string" and $now - ($v.at | fromdate) >= $stuck)
             | {card, issue, step: "waiting", since: $v.at, waitsOn: holder($h)}]
         # A long wait whose holder is not alive is stuck, said to have waited that long.
         | also(longwaits(false))
         # A test step with a case that has run for CASE_STUCK, whatever the other cases print, and when none prints.
         | also([$c[] | select(.end == null and .last.step == "start" and .last.of == "test") | $live[.card] as $v
             | [select($v.step == "test") | $v.cases | arrays | .[] | objects | select((.name | type) == "string" and (.since | type) == "string" and $now - (.since | fromdate) >= $casestuck)] as $k
             | select($k != []) | {card, issue, step: "test", since: ($k | map(.since) | min), cases: ($k | map(.name))}])
         # A card whose process or engine is stopped says which, on each of its entries; one whose own process is alive names it (alive).
         | map(. + ($stopped.cards[.card] // null | if . then {stopped: .} else {} end) + ($own[.card] // null | if . then {alive: {pid: .}} else {} end))), engineStopped: $stopped.engine, spinningForks: $spinning,
       waitingOnCard: [$c[] | select(.end == null and atclaim) | $live[.card] as $v | {card, issue, since: $v.at, waitsOn: holder($v.waits.on)}],
       unpushed: $un, pushError: ($fail | last | if . then {time, sha, reason, kind: (if .timedOut == true then "timeout" else .kind // null end), check: (.check // null), card, issue} + (if .log then {log} else {} end) + (if .excerpt then {excerpt} else {} end)
         + (if .timedOut == true then .sha as $s | {timeouts: ($fail | reverse | map(.timedOut == true and .sha == $s) | index(false) // length)} else {} end)
         + (if .started then {started} else {} end)
         + (if .kind == "check" and .failedChecks then {failedChecks} else {} end)
         + (if .kind == "check" then .check as $k | {fix: ([$rd[0][]? | select(.check == $k)] | last | if . == null then null elif .card == null then {card: null, state: "queued"} else holder(.card) end
           # A queued one under a loop limited by --only (only: true) is never picked by it either.
           | if . == null then null else . + {needsYou: ($loop != true or (.state | IN("blocked", "closed", "gone") or (. == "queued" and ($state != "running" or $only)) or (. == "landed" and $ctl.rules.push == false)))}
             + (if $loop == true and $only and .state == "queued" then {only: true} else {} end) end)} else {} end) else null end), pushFailingSince: ($fail[0].time // null), pushFails: ($fail | length), ahead: (if $hasbase then ($ahead | length) else null end), pushing: (if $pushing == null then null else $pushing + {cards: $carried, ahead: (if $hasbase then ($ahead | length) else null end)} | del(.base) end), pushLast: $pushlast,
       pushWaits: (($pw[0] // null) as $w | ($un | last) as $u
         | if $u == null or $loop != true or $ctl.rules.push == false or ($pushing != null and ($pushing.stale | not)) or any($fail[]; .sha == $u.sha) then null
           elif $w != null and $w.sha == $u.sha and ($w.turns | numbers) >= 3 and ($w.held | type) == "string" then {held: $w.held, turns: $w.turns}
           elif $w != null and $now - ($un[0].since | fromdate) >= 3 * $turn and $now - ($w.at | fromdate) >= 3 * $turn
             then {held: "the last recorded push check was at \($w.at)", turns: null}
           else null end
         | if . == null then null else {card: $u.card, issue: $u.issue, sha: $u.sha, since: $un[0].since, lastTurn: ($w.at // null)} + . end),
       pushFlaky: ([.[] | select(.step == "pushed" and (.flaky | type) == "object" and $now - (.time | fromdate) < 86400)] | last | if . then {time, card, issue, files: .flaky.files, issues: .flaky.issues, held: [.flaky.issues | arrays | .[] | select(IN($ctl | objects | .held | arrays | .[]))]} else null end),
       diskFreeKb: $free, builderCap: $cap, building: $bw.building, waitingCount: $bw.waiting, models: $force.models, efforts: $force.efforts, cycles: $cycles, before: $before[0], homes: $homes,
       refused: [.[] | select(.step == "test" and (.refused | type) == "string" and $now - (.time | fromdate) < 86400) | {card, issue, reason: .refused, since: .time}],
       untimed: untimed, split: splitm([.[], $old[]]),
       unchecked: ([$bycard[] | select(any(.step == "landed")) | map(select(.step == "lint")) | last | select(.skipped == true)] | length), report: $report, routes: $routes, quarantined: $qt, unknownRecords: $unk, serviceOld: $serviceold, machineHold: ($mh[0] // null), blockPause: (if $bpause == "" then null else $bpause end),
       landingPr: ([.[] | select(.step == "pushed" and (.pr | type) == "number") | {pr, card}] as $pp
         | $lp[0] // null | if . == null then null else . + {cards: ([($pp[] | select(.pr == $lp[0].number) | .card), $lp[0].carried[]] | unique | length)} end),
       landingMerged: ([.[] | select(.step == "pushed" and (.pr | type) == "number" and (.pr <= $lm[0].number or (.card | IN($lm[0].carried[]?))))] as $mp
         | $lm[0] // null | if . == null then null else del(.carried) + {issues: ([$mp[] | .issue | numbers] | unique), cards: ([$mp[] | .card | strings] | unique)} end)}
    + (if $tracker then {gh: $tracker.ok, ghReached: $tracker.reached, ghWhy: (if $tracker.ok then null else $tracker.why end), ghRead: $tracker.readAt}
       else {gh: $gh, ghReached: $ghr, ghWhy: (if $gh then null else $ghwhy end), ghRead: $ghread} end)
    | [.stuck[].card] as $sk | .longWait = [longwaits(true)[] | select(.card | IN($sk[]) | not) | . + ($own[.card] // null | if . then {alive: {pid: .}} else {} end)]
    | walk(if type == "object" and (.card | type) == "string" and $names[.card] then .name = $names[.card] else . end)' "$hd/rec" > "$hd/out" && aliveshut "$hd/out"
  rc=$?; rm -rf "$hd"; return $rc
}
