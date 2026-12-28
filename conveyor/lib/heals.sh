# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The self-heals list (SELFHEALS, lib/paths.sh) and the docs list (DOCSDRIFT), fixed in batches, and the sort of the work filed before the
# lists existed. The judge sorts each finding by what its failure does, never by how likely it is (HARMRULE, lib/review.sh): a harm finding
# is built at once, as a follow-up; a self-heals, cleanup or already guarded one goes to the self-heals list, and a docs drift one to the docs
# list (healsadd(), lib/followups.sh). Each list is fixed one area at a time: healsbatch() files cards with an area's entries as their scope
# (both the self-heals list's and the docs list's at most the rule Batch card size, healsbatchmax(), a card).
. "${BASH_SOURCE[0]%/*}/healspos.sh" && . "${BASH_SOURCE[0]%/*}/healsharmagain.sh" || return 1 # healsmap(), HEALSPOSJQ: where an entry points (healsgroups()); healsharmone(): healsharm()'s card of one entry; healsharmagain(): `heals harm --again`
. "${BASH_SOURCE[0]%/*}/healsharmbatch.sh" && . "${BASH_SOURCE[0]%/*}/healsrejudge.sh" || return 1 # healsharmbatch(): the loop's harm batch cards; healsrejudge(): the one-time fill of heal; healsfixed(): the close of entries main fixes; healsbatchgone(): the close of an ended batch card's entries
. "${BASH_SOURCE[0]%/*}/healsselfbatch.sh" || return 1 # healsselfbatch(): the loop's Self-heals batch cards
declare -F gitpathset > /dev/null || . "${BASH_SOURCE[0]%/*}/suiterecord.sh" || return 1 # gitpathset(): main's root files, as healsbatchone() reads them
# shellcheck disable=SC2034 # jq: healof, an entry's way of healing (the Board's kind of a self-heals entry, read by healssnap(), lib/snapshot.sh): its heal when that is one of the five ways, else the first way whose words its why (a string) holds, else null.
HEALOFJQ='def healof: if .heal | IN("wait", "again", "text", "extra", "docs") then .heal else ((.why | strings) // "") as $w | first(["wait", "\\b(waits?|waited|waiting|longer|later|delay(?:ed|s)?|slow(?:er)?|time ?outs?|time limit)\\b"],
  ["again", "\\b(again|retr(?:y|ies|ied)|re-?runs?|next (?:turn|run|pass|tick|pick|round))\\b"], ["text", "\\b(text|label|message|wording|says|shown|display(?:s|ed)?|polls?)\\b"], ["extra", "\\b(extra|wasted?|costs?|redundant|more work)\\b"], ["docs", "\\b(docs?|comments?|readme|guide)\\b"] | select(.[1] as $re | $w | test($re; "i")) | .[0]) // null end;'
# The locks a card is filed under from a list (healsbatch(), healsharm()), in the subshell that holds the list's lock
# file open as fd 9. A card with no GitHub issue is added to the Tests page's record (tcput()): that lock is taken before
# the list's, the order testpick() and its retry take them in. Taken the other way round, each waits for the other with
# no end, until the pick's time limit (lockedfor(), lib/records.sh) or the Board's call limit stops one.
# The rule is read again under the list's lock, as the owner can turn it off while this ask waits for that lock: an
# issue filed on the old rule cannot be taken back. Turned off while the cards lock is not held, the list's lock is
# let go, the cards lock taken first, and the rule read again. Sets noissue (1: file a card with no GitHub issue) and
# tl (the cards lock's fd, else empty); fails, saying so, when the cards lock cannot be taken.
healslocks() {
  noissue=0 tl=''
  while :; do
    if [ -z "$tl" ] && [ "$(ctl 2>/dev/null | jq -r '.rules.followupissues' 2>/dev/null)" = false ]; then
      mkdir -p "$TESTACTS" 2>/dev/null
      { exec {tl}>>"$TACARDS.lock"; } 2>/dev/null && flock "$tl" || { echo "conveyor: the record of the Tests page's cards could not be locked; nothing filed" >&2; return 1; }
    fi
    flock 9 || return 1
    [ "$(ctl 2>/dev/null | jq -r '.rules.followupissues' 2>/dev/null)" = false ] || break
    [ -z "$tl" ] || { noissue=1; break; }
    flock -u 9
  done
}
# The cards, issues and retried issues that have not ended (no landed, closed, or completed whole-feature review line:
# in flight or blocked), as {cards, issues, retries}, using scratch folder <hd> (which also receives <hd>/tac for
# healsbatch()'s pass). An entry of such a card waits, as does one a review wrote (from: review) on an issue with such
# a card (a retry's new card): the code its finding names is only in that card's change, so a batch card built on main
# now finds nothing to fix. It goes to the next batch card of its area once that card ends. A card with no GitHub issue
# given back by `retry` is known by its new card too (TACARDS was): the entry waits while the card of its own id or its
# new card is busy. An issue given back by `retry` has no line in the card records until its next card is picked (its
# lines are in the retried file). It waits while the issue is open or GitHub cannot be read. A retried card with no
# GitHub issue (a main-red fix card or a Tests page card) is busy while the card of its record (TACARDS, MAINRED) has
# not ended in the live records or the ended list (endedrecs()). That card is the given-back one until the pick, and its
# next card from the pick on: a Tests page entry names the given-back card in its was, a main-red one by its commit,
# which the given-back card's picked line (in the retried file) names. The retried file, the card records and the ended
# list grow, so each goes to jq as a file, not an argument (Linux refuses one over 128 KiB). A record file that is not
# there holds no card. The card records and the retried file are read in one ask of the database first, then endedrecs()
# (archive/ended.jsonl) into <hd>/ended: archiverun() appends to ENDED before it rewrites cards.jsonl, so a concurrent
# archive leaves a finished card in one of them at least. `retry` (moveout(), lib/issues.sh) writes a card's lines to
# the retried file before it takes them out of the card records, so a retry around the ask leaves the card in one of
# them at least. testpick() sets the new card in TACARDS before its picked line is written, so an entry whose card was
# given back waits while either the given-back card or its new one is busy.
healsbusy() { # <scratch folder>
  local hd=$1 rt busy
  stdb ask -o "$hd/cards" lines cards -- -o "$hd/retried" lines retried \
    && ( set -o pipefail; endedrecs | jq -cn "$HEALSENDSTEPJQ"'[inputs | objects | select((.card | type) == "string" and healsendstep) | .card] | unique' ) > "$hd/ended" \
    && rt=$(jq -c 'objects | {card, issue, red: (.mainRed | if type == "string" then . else null end)}' "$hd/retried" | sort -u) \
    && { jq -c '.cards // []' "$TACARDS" 2>/dev/null || echo '[]'; } > "$hd/tac" \
    || { echo "conveyor: the card records could not be read; nothing filed" >&2; return 1; }
  busy=$(jq -cs --slurpfile r <(printf '%s\n' "$rt") --slurpfile ta "$hd/tac" \
    --slurpfile re <(jq -c '.reds // []' "$MAINRED" 2>/dev/null || echo '[]') \
    --slurpfile en "$hd/ended" \
    "$HEALSENDSTEPJQ"'def idx: map({key: ., value: true}) | from_entries; def done: any(healsendstep);
    ($en[0] | idx) as $aec | def cdone: done or ((.[0].card | type) == "string" and $aec[.[0].card] != null);
    map(objects) | group_by(.card) as $g | ($g | map(select(cdone) | .[0])) as $end | ($g | map(select(cdone | not) | .[0])) as $open
    | (($end | map(.card) | idx) + $aec) as $ec | ($g | map(.[0].card) | idx) as $have | ($r | map(.card | strings) | idx) as $rs
    | ($r | map(.issue | select(. != null and . != 0)) | unique) as $ri
    | ([($ta[0][], $re[0][]) | select((.card | type) == "string" and $ec[.card] == null) | .card, (.was // [])[]]
      + [$re[0][] | select((.card | type) == "string" and $ec[.card] == null) | .sha | strings | . as $s | $r[] | select(.red == $s) | .card]
      | map(select($rs[.] != null and $have[.] == null)) | unique) as $rc
    | {cards: (($open | map(.card)) + $rc + [$ta[0][] | select(.card == null or ((.card | type) == "string" and $ec[.card] == null and ($have[.card] != null or $rs[.card] != null))) | .id | strings] | unique), issues: ($open | map(.issue | select(. != 0))),
       retries: ($ri - ($g | map(.[0].issue)))}' "$hd/cards") \
    || { echo "conveyor: the card records could not be read; nothing filed" >&2; return 1; }
  if jq -e '.retries != []' <<<"$busy" >/dev/null; then
    if openissues number > "$hd/issues" && jq -se 'length == 1 and (.[0] | type == "array" and all(.[]; .number | type == "number"))' "$hd/issues" >/dev/null; then
      busy=$(jq -c --slurpfile gh "$hd/issues" 'INDEX($gh[0][]; .number) as $open
        | .retries |= map(select($open[tostring] != null))' <<<"$busy") || return 1
    else
      echo "conveyor: cannot read open issues. Entries for retried issues will wait." >&2
    fi
  fi
  printf '%s\n' "$busy"
}
# `conveyor.sh heals batch <area | ->` (the Board's Self-heals panel, "File a batch card"): one audit card for the
# entries of the self-heals list in <area> (an area label; - for the entries with none) that no batch card holds yet
# and whose card has ended (healsbusy()), with them as its scope; more than healsbatchmax() of them go to several cards of at
# most that many each, grouped by file, line and test file (healsgroups()), each filed as below with its own entries, its title
# "<kind>: <area> (<i> of <n>, <k> findings)" (or --title's text and " (<i> of <n>)"), a line each, then a line of
# them all. With docs (`conveyor.sh heals docs <area | ->`, the
# Board's "File a docs sweep card", and the loop: healssweep()), docs sweep cards for the entries of the docs
# list in <area>, packed in the same way into cards of at most healsbatchmax() entries each (healsgroups()). With the control record's rules.followupissues false it is a card with no GitHub issue (tcput(),
# lib/testaction.sh, under the cards lock, taken before the list's), as a review follow-up is; else an issue. Either way
# it has the pack's last priority and the area's label, and no follow-up depth: it is a first card, whose own review
# fixes its findings. A batch card with a self-heals or harm entry has the pack's type label (a bug card: its fix has a test
# that fails on main), and never holds a cleanup entry: those go to cards of their own (healsparts()); one of cleanup and already guarded entries alone, and a docs sweep card, has none, as a cleanup
# follow-up has none (followups()): no test can fail on main for them. The card's text tells it to check that the guard
# each already-guarded entry names still holds, and to fix one whose guard no longer does with a test; only a card of
# cleanup entries alone has the Cleanup: line, under which a change to what the code does is a finding. Each entry it
# holds keeps its issue number or card id (batched), so a second ask files none for them.
# The list's lock is held from the reading of the entries to their mark: two asks at once file one batch. Exit 2 when
# the area has no open entry whose card has ended.
# The Board's batch sheet (the Self-heals page, parts/heals-page.js) names the entries it keeps (<id>..., of any area: the card still has
# <area>'s label), its title (--title) and level (--prio P2 or P3, a label as healsharm() maps one; else the pack's last
# priority), and files it held (--held: a card with no GitHub issue held as it is made, an issue made with the built
# label, then held, healsholdnow()) or queued (--queue: an issue released at once, healsholdnow(), so a project whose
# new issues start held does not hold it). Named ids that are not open entries of the list file nothing (exit 2); one
# whose card has not ended waits, as above. --count (the sheet's card count) files nothing: it prints the number of
# cards the same ask would file now, from the same entries, waits and packing (0 when none is ready), and exits 0. It
# takes no lock, as it writes nothing: the sheet asks it again while a filing of the list runs, and it must not wait.
healsbatch() { # <area | -> [docs] [--held | --queue | --count] [--prio P2|P3] [--title <text>] [<id>...]
  local use="usage: conveyor.sh heals batch <area | -> [--held | --queue | --count] [--prio P2|P3] [--title <text>] [<id>...] | heals docs <area | -> [the same]"
  [[ $# -ge 1 && -n $1 && $1 != *$'\n'* && ${2:-docs} =~ ^(docs)?$ ]] || { echo "$use" >&2; return 2; }
  local a=$1 lf=$SELFHEALS what='self-heals list' kind='Self-heals batch' pack=healsparts held='' queued='' count='' lvl='' name=''; [ "$a" != - ] || a=''
  [ -z "${2:-}" ] || lf=$DOCSDRIFT what='docs list' kind='Docs sweep' pack=healsgroups
  shift; [ $# = 0 ] || shift
  while [ $# -gt 0 ]; do case $1 in
    --held) [ -z "$queued$count" ] || { echo "$use" >&2; return 2; }; held=held; shift ;;
    --queue) [ -z "$held$count" ] || { echo "$use" >&2; return 2; }; queued=1; shift ;;
    --count) [ -z "$held$queued" ] || { echo "$use" >&2; return 2; }; count=1; shift ;;
    --prio) [[ ${2:-} =~ ^P[23]$ ]] || { echo "$use" >&2; return 2; }; lvl=${2#P}; shift 2 ;;
    --title) [[ -n ${2:-} && ${#2} -le 200 && $2 != *$'\n'* ]] || { echo "$use" >&2; return 2; }; name=$2; shift 2 ;;
    *) break ;; esac; done
  healsidsok hd "$@" || { echo "$use" >&2; return 2; }
  # The trap removes the folder before healsholdnow(), which exits; it gets the subshell's exit status back first.
  ( hold=(); queue=(); heldwhy='it was filed held'; hd=''; trc=0
    trap 'trc=$?; [ -z "$hd" ] || rm -rf "$hd"; (exit "$trc"); healsholdnow "${hold[@]}"' EXIT
    [ -n "$count" ] || healslocks || exit 1
    # The loop's sweep (healssweep(), HEALSRECHECK set) checks its area again under the lock: one the Board's sweep
    # filed while this waited (its entries now marked swept) or an open sweep card of the area files no second (exit 2).
    if [ -n "${HEALSRECHECK:-}" ]; then
      r=$(healssweptnow) || { echo "conveyor: the docs list could not be read; nothing filed" >&2; exit 1; }
      ! jq -e --arg a "$a" 'any(.[]; . == $a)' <<<"$r" >/dev/null && ! healssweepopen "$a" || exit 2
    fi
    # The list is read once, to a file the named ids and the entries both come from: --count holds no lock, so a filing
    # that marks a named entry between two reads would drop it from the count, not refuse it (exit 2) as a filing does.
    hd=$(mktemp -d) && { cat "$lf" 2>/dev/null || :; } > "$hd/list" \
      || { echo "conveyor: the $what could not be read; nothing filed" >&2; exit 1; }
    if [ "$#" -gt 0 ]; then
      miss=$(healsopenjq "$hd/list" '' -rn '$ARGS.positional - $have | join(" ")' "$@") \
        || { echo "conveyor: the $what could not be read; nothing filed" >&2; exit 1; }
      [ -z "$miss" ] || { echo "conveyor: the $what has no open entry $miss; nothing filed" >&2; exit 2; }
    fi
    busy=$(healsbusy "$hd") || exit 1
    # One pass over the list: the named ids, the busy cards and issues and each card the Tests page gave a new card for
    # (the first that names it in its was) are looked up by key (tojson, so 5 and "5" stay apart), not scanned again
    # for each entry.
    es=$(jq -cs --arg a "$a" --slurpfile b <(printf '%s\n' "$busy") --slurpfile tc "$hd/tac" \
      'def idx: map({key: tojson, value: true}) | from_entries; $ARGS.positional as $ids
      | ($ids | idx) as $want | ($b[0].cards | idx) as $bc | ($b[0] | .issues + .retries | idx) as $bi
      | (reduce $tc[0][] as $t ({}; reduce (($t.was // []) | arrays | .[] | tojson) as $w (.; if has($w) then . else .[$w] = $t.card end))) as $new
      | map(objects | select((if $ids == [] then (.area // "") == $a else $want[.id | tojson] != null end) and .batched == null))
      | map(.card as $c | . + {wait: (([$c, ($new[$c | tojson] // $c)] | any($bc[tojson] != null)) or (.from == "review" and $bi[.issue | tojson] != null))})' --args "$@" < "$hd/list") || exit 1
    # A parked [cleanup] entry written as harm before cleanmark() (cleanparked) files as cleanup: healsparked() has not set it when the loop has not run upkeep since the upgrade (bug: a bug label and no Cleanup: line).
    harmargs ha; w=$(jq 'map(select(.wait)) | length' <<<"$es") && es=$(jq -c "${ha[@]}" "$HEALSHARMJQ"'map(select(.wait | not) | del(.wait) | if cleanparked then .effect = "cleanup" else . end)' <<<"$es") || exit 1
    k=$(jq length <<<"$es")
    [ "$k" -gt 0 ] || [ -z "$count" ] || { echo 0; exit 0; }
    [ "$k" -gt 0 ] || { echo "conveyor: the $what holds no open entry in ${a:-no area}$([ "$w" = 0 ] || echo " whose card has ended ($w wait for theirs to end)"); nothing filed" >&2; exit 2; }
    # Both lists go to cards of at most healsbatchmax() entries: self-heals via healsparts() (cleanup apart), docs via healsgroups().
    cards=$("$pack" "$es") || { echo "conveyor: the entries could not be grouped by file; nothing filed" >&2; exit 1; }
    m=$k n=$(jq length <<<"$cards") said="$([ "$w" = 0 ] || echo "; $w wait for their card to end and stay on the list")"
    [ -z "$count" ] || { echo "$n"; exit 0; }
    # Automatic batches group the whole part by file but queue only its first card this pass.
    [ -z "${HEALSFIRST:-}" ] || n=1
    for ((i = 1; i <= n; i++)); do
      es=$(jq -c --argjson i "$i" '.[$i - 1]' <<<"$cards") || exit 1
      healsbatchone "$([ "$n" -gt 1 ] || printf '%s' "$said")"
    done
    [ "$n" = 1 ] || echo "conveyor: filed $n $([ "$lf" = "$DOCSDRIFT" ] && echo 'docs sweep' || echo batch) cards for $m entries of ${a:-no area}$said" ) 9>>"$lf.lock"
}
# The rule Batch card size: the most entries one batch card of the self-heals list or docs sweep card holds, the control record's
# rules.batchsize (a whole number from 1 to 20, which ctlcheck(), lib/control.sh, tests; control-defaults.json's 10 in
# a record with no such key), or 10 when the record cannot be read. A whole number written with a point (5.0, which
# ctlcheck() takes) reads as that number. Each filing reads it once: healsparts(), healsgroups(), or healsbatchareas()
# (lib/healsharmbatch.sh), which hands its read to healsgroups() through HEALSBATCHN, so a card already filed keeps
# its entries.
healsbatchmax() {
  local n
  n=$(ctl 2>/dev/null | jq -r '.rules.batchsize | floor' 2>/dev/null)
  echo "${n:-10}"
}
# The cards of a batch (healsbatch()), a JSON list of lists of the entries <entries json>, of at most healsbatchmax()
# entries each. "Soonest to leave" is healsexpiry()'s order: oldest seen, else time; an entry with neither last.
# - Clusters: the entries of a file the test map names (healsmap(), lib/healspos.sh: a source, a test file or a shared
#   source of the pack's test.map, such as .conveyor/engine-areas.json) sorted by the line of the file's first
#   file:line in the finding; a run of entries each within 40 lines of the one before is one cluster. The file's
#   entries with no file:line are one more cluster. An entry with no file (fileof, lib/areas.sh), or in a file the map
#   does not name, is grouped by its file alone, soonest to leave first, as before the map was read. A cluster of more
#   than healsbatchmax() (or HEALSBATCHN, the size a loop step read for its filing) is cut in its order (line, else
#   soonest to leave) into parts of that size.
# - Groups: the clusters of a source file the map maps to test files (the file of the cluster soonest to leave first)
#   take the clusters of those test files that no group took yet, after them; before any other cluster is a group of
#   its own, so a test file's cluster that leaves first still goes with its source. A group is cut between its
#   clusters: each source cluster starts a part, and the test files' clusters are put in two ways. First: each in turn
#   (soonest to leave first) goes to the first part it fits in. Second: the largest first (soonest to leave among equals)
#   goes to the fullest part it fits in, kept for a group when it makes fewer parts. In each, a cluster that fits in no
#   part is a part of its own. Both cuts are packed into cards, and the second is kept only when it makes fewer cards
#   after packing than the first (so a tighter cut of one group never leaves less room for later groups and adds a card).
# - Cards: a card takes the group soonest to leave whole, then, while one fits, the group whose files share the most
#   leading path segments with the files of its first group, the soonest to leave of those that share as many.
# The Board's batch sheet gets its card count from this rule too: it asks `heals batch|docs --count` (healsbatch(),
# .claude/dashboard/parts/heals-cards.js), which packs the same entries and files nothing.
# A test map that is off, not made or cannot be read pairs no file and clusters no line. Fails when the area map
# cannot be read.
# jq: leave, of an entry, its "soonest to leave" key (above): healsgroups(), healsparts() and healsbatchareas()
# (lib/healsharmbatch.sh) order by it.
HEALSLEAVEJQ='def leave: try ((.seen // .time) | fromdateiso8601) catch 1e18;'
healsgroups() { # <entries json>
  local m max=${HEALSBATCHN:-}
  m=$(areamap) || return 1
  [[ $max =~ ^[1-9][0-9]?$ ]] || max=$(healsbatchmax)
  # The map goes to jq as a file, not an argument: a project's map can be over the 128 KiB Linux takes in one.
  jq -c --argjson m "$m" --slurpfile tm <(healsmap) --arg c "${CARDS:-}" --argjson max "$max" "$AREAJQ$HEALSPOSJQ$HEALSLEAVEJQ"'
    def segs($a; $b): if $a == null or $b == null then 0 else ($a | split("/")) as $x | ($b | split("/")) as $y
      | ([$x, $y] | map(length) | min) as $n | first((range(0; $n) | select($x[.] != $y[.])), $n) end;
    def near($f; $g): [$f[] as $a | $g[] as $b | segs($a; $b)] | max // 0;
    def pack: if . == [] then [] else .[0].fs as $fs | {es: .[0].es, left: .[1:]}
      | until(. as $s | all($s.left[]; (.es | length) + ($s.es | length) > $max); . as $s
          | ([$s.left | to_entries[] | select((.value.es | length) + ($s.es | length) <= $max) | {k: .key, n: -near($fs; .value.fs)}] | sort_by(.n) | .[0].k) as $p
          | .es += $s.left[$p].es | .left = $s.left[:$p] + $s.left[$p + 1:])
      | [.es] + (.left | pack) end;
    $tm[0] as $tm | ($tm | healsnamed) as $named
    | map(healspos($m; $c; $tm; $named) as $p | . + {"(file)": $p.file, "(line)": $p.line, "(tests)": $p.tests})
    | group_by(."(file)")
    | map((map(select(."(line)" != null)) | sort_by(."(line)", leave)
            | reduce .[] as $e ([]; if length > 0 and $e."(line)" - .[-1][-1]."(line)" <= 40 then .[-1] += [$e] else . + [[$e]] end))
          + (map(select(."(line)" == null)) | sort_by(leave) | if . == [] then [] else [.] end)
        | .[] | . as $k | range(0; length; $max) as $i | {f: $k[0]."(file)", ts: $k[0]."(tests)", es: $k[$i:$i + $max]})
    | sort_by([.es[] | leave] | min)
    | . as $u | reduce ([range(0; length)] | sort_by($u[.].ts == []))[] as $i ({t: {}, gs: []}; if .t["\($i)"] then . else .t as $t
        | $u[$i] as {f: $f, ts: $ts} | [range(0; $u | length) | select($t["\(.)"] | not)] as $free
        | [$free[] | select($u[.].f == $f)] as $is | [$free[] | select($u[.].f != $f and ($u[.].f | IN($ts[])))] as $js
        | .t += ([$is[], $js[]] | map({key: "\(.)", value: true}) | from_entries) | .gs += [{s: [$is[] | $u[.]], k: [$js[] | $u[.]]}] end)
    | def cut($ks; $full): reduce $ks[] as $k (map([.]); ([range(0; length) as $p | (.[$p] | map(.es | length) | add) as $n
          | select($n + ($k.es | length) <= $max) | {p: $p, n: (if $full then -$n else 0 end)}] | sort_by(.n) | .[0].p) as $p
          | if $p == null then . + [[$k]] else .[$p] += [$k] end);
      def parts($best): [.gs[] | .k as $ks | (.s | cut($ks; false)) as $a
          | (if $best then (.s | cut($ks | sort_by(-(.es | length)); true)) as $b | if ($b | length) < ($a | length) then $b else $a end else $a end)
          | .[] | {fs: map(.f), es: [.[].es[] | del(."(file)", ."(line)", ."(tests)")]}]
        | sort_by([.es[] | leave] | min) | pack;
      parts(false) as $p1 | parts(true) as $p2 | if ($p2 | length) < ($p1 | length) then $p2 else $p1 end' <<<"$1"
}
# The cards of a batch of the self-heals list (healsbatch()), as healsgroups() makes them, with the cleanup entries of
# <entries json> packed apart from the rest: a card holds cleanup entries alone (no type label, its Cleanup: line:
# healsbatchone()) or none. A part with no entry makes no card. Bug: a cleanup entry packed beside a self-heals one got
# the type label, so its card was held to a test that must fail on main, which a cleanup has none of, and blocked
# (#3188). Both parts are packed by one read of healsbatchmax() (or HEALSBATCHN), and the cards of both are then put
# in leave order (the card whose entry leaves first is first; the self-heals one among equals). The parts go to jq on
# its input, not as an argument (Linux refuses one over 128 KiB). Fails when a part cannot be grouped.
healsparts() { # <entries json>
  local max=${HEALSBATCHN:-} s c
  [[ $max =~ ^[1-9][0-9]?$ ]] || max=$(healsbatchmax)
  s=$(jq -c 'map(select(.effect != "cleanup"))' <<<"$1") && c=$(jq -c 'map(select(.effect == "cleanup"))' <<<"$1") || return 1
  [ "$s" = '[]' ] || s=$(HEALSBATCHN=$max healsgroups "$s") || return 1
  [ "$c" = '[]' ] || c=$(HEALSBATCHN=$max healsgroups "$c") || return 1
  printf '%s\n' "$s" "$c" | jq -cs "$HEALSLEAVEJQ"'add | sort_by([.[] | leave] | min)'
}
# One card of a batch (healsbatch(), in its subshell, which holds the list's lock): the entries es, card i
# of n, filed and its entries marked with it; then its line, with <said> after it. Exits the subshell on a failure.
# Not named healsfile: that is followups.sh's list picker (healsadd()), which a later definition would replace.
healsbatchone() { # <said>
    # Duplicates are one finding: entries whose findings name the same first file:line, with the same text after it
    # once lower-cased and stripped of punctuation and extra spaces. The file:line is the first <path>:<line> (the whole
    # path, up to a space, colon, quote, backtick or bracket) that repopath (lib/areas.sh) reads as a file, as that path
    # from the repository root, or that names a file at the root that main's checkout tracks (LICENSE, which has no / or
    # extension): a clock time (10:02) is none, and a path in a card's worktree is its repository path.
    # Its line is the first entry's, with the ids of all; each entry keeps its own Kind line. A finding with no
    # file:line is never merged. Each entry is still marked batched. The filed line counts the findings, and so does the
    # title Conveyor makes; a title given with --title (the Board's) has no finding count: it is used as given for one
    # card, and with " (<i> of <n>)" after it when the batch files several.
    local gs kf rt
    rt=$(git -C "$MAIN" ls-files -z -- ':(glob)*' 2>/dev/null | gitpathset) || rt='{}'
    gs=$(jq -c --arg c "${CARDS:-}" --argjson rt "$rt" "$AREAJQ"'def dup: ((.finding // "") | tostring) as $t
        | first($t | match("([^[:space:]:`\\x27\"()<>\\[\\]{}]+):([0-9]{1,9})"; "g") | ([.captures[0].string | repopath($c), select($rt[.] != null)] | .[0]) as $f
          | select($f != null) | [$f, (.captures[1].string | tonumber), ($t[.offset + .length:] | ascii_downcase | gsub("[[:punct:]]"; "") | gsub("\\s+"; " ") | ltrimstr(" ") | rtrimstr(" "))]) // null;
      reduce .[] as $e ([]; ($e | dup) as $k | (if $k == null then null else first(range(0; length) as $p | select(.[$p].k == $k) | $p) // null end) as $p
        | if $p == null then . + [{k: $k, es: [$e]}] else .[$p].es += [$e] end) | map(.es)' <<<"$es") && kf=$(jq length <<<"$gs") \
      || { echo "conveyor: the findings of $kind card $i of $n could not be read; that card is not filed" >&2; exit 1; }
    if [ "$n" -gt 1 ]; then title=${name:+"$name ($i of $n)"}; title=${title:-"$kind: ${a:-no area} ($i of $n, $kf finding$([ "$kf" = 1 ] || echo s))"}
    else title=${name:-"$kind: $kf finding$([ "$kf" = 1 ] || echo s) of ${a:-no area}"}; fi
    # The type label only for a batch with a self-heals or harm entry (above); an entry with no effect was written as self-heals.
    t=''; [ "$lf" = "$DOCSDRIFT" ] || ! jq -e 'any(.[]; (.effect // "self-heals") | IN("self-heals", "harm"))' <<<"$es" >/dev/null || t=$TYPE
    # The Done-when bullet (gh_write files no issue without one, lib/issueform.sh) asks only what the batch's kind asks.
    local dw='- The fault each self-heals finding above names cannot come back, and a test shows it.'
    if [ "$lf" = "$DOCSDRIFT" ]; then
      dw='- Each finding above that still holds is fixed: the docs say what the code does.'
      body="Conveyor's docs list holds the findings below, of ${a:-no area}. The judge sorted each as docs drift: a guide or README omits or misdescribes what the code does correctly. Make the docs match what users see, in this card. Check each one against main first: fix one that still holds; name in the reply one that is already fixed or no longer true, and why. Change no code."
    else
      body="Conveyor's self-heals list holds the findings below, of ${a:-no area}. The judge sorted each by what its failure does, its kind under it: self-heals (its failure heals itself: a card waits longer, a step runs again, text the next poll corrects, extra work with no wrong result), cleanup (its fix changes no behaviour) or already guarded (another check, which its reason names as file:line, already stops the bad outcome). Fix them together in this card. Check each one against main first: fix one that still holds, a self-heals one with a test that fails without the fix; name in the reply one that is already fixed or no longer true, and why. For an already-guarded one, check first that the check its reason names still stops the outcome: when it no longer does, the finding is harm, so fix it here with a test that fails without the fix."
      # The Cleanup: line (a change to what the code does is a finding: REVIEWER, lib/prompts.sh) only when every entry is
      # cleanup: an already-guarded entry whose guard no longer holds asks for such a change.
      ! jq -e 'all(.[]; .effect == "cleanup")' <<<"$es" >/dev/null \
        || { body+=$'\nCleanup: each finding here is cleanup, so no test has to fail on main for it. The change must keep what the code does: the review judges that it does.'
          dw='- Each finding above that still holds is fixed, and the code does what it did before.'; }
    fi
    # A reason the engine wrote when it parked the finding (parkedwhy: a follow-up's P2 or P3, the depth cap, ...) is
    # not the judge's, so it is not given as the judge's.
    body+=$'\n\n## Findings\n'$(jq -r "${ha[@]}" "$HEALSHARMJQ"'map("- \(.[0].finding)\(if length > 1 then " (list entries \(map(.id) | join(", ")))" else "" end)"
        + (map("\n  - Kind: \(.effect // "self-heals"). From: card \(.card), issue #\(.issue). \(if parkedwhy then "Why it is listed" else "The judge" end): \(.why) (list entry \(.id))") | join(""))) | join("\n")' <<<"$gs")
    body+=$'\n\n## Done when\n'"$dw"
    if [ -z "$lvl" ]; then prio=$(jq -r '.[-1] // empty' <<<"$PRIOS")
    else prio=$(jq -r --argjson i "$lvl" 'if $i == 3 and length < 4 then "" else .[[$i, length - 1] | min] // "" end' <<<"$PRIOS"); fi
    # Its area label: the area's, else (a batch of no area) that of the file its first finding names, else the map's other (lib/areas.sh).
    la=$(filearea "$a" "$(jq -r '.[0].finding' <<<"$es")") || la=$a
    if [ "$noissue" = 1 ]; then
      num=$(tcput "" "$title" "$body" "$held" "$kind: ${a:-no area}" "$(jq -cn '$ARGS.positional' --args ${t:+"$t"} ${prio:+"$prio"} ${la:+"$la"})") || exit 1
    else
      pm=$(privmode)
      [ "$pm" != public ] || body=$(privmask "$body") || { echo "conveyor: the privacy check could not be made; nothing filed" >&2; exit 1; }
      out=$(gh_write issue create --title "$title" ${t:+--label "$t"} ${prio:+--label "$prio"} ${la:+--label "$la"} ${held:+--label "$BUILT"} --body "$body" 2>&1) \
        && num=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1) && num=${num##*/} && [ -n "$num" ] || { echo "conveyor: the $kind card was not filed: ${out:0:400}" >&2; exit 1; }
      [ -z "$held" ] || hold+=("$num"); [ -z "$queued" ] || queue+=("$num"); [ -n "$held$queued" ] || waketouch
    fi
    # A docs sweep's entries also keep the sweep's area and time (swept), which healssweptnow() reads: a shut card's
    # give-back (healsfree()) and a closed issue leave it, and an entry added from another area keeps the card's area.
    # swept also names the card (batched). Each earlier swept that this sweep replaces (of the same area or another)
    # stays in sweptwas ({<area>: {time?, batched: [...], legacy?}}), keeping every prior sweep card's id (and legacy
    # when a pre-upgrade stamp had no batched) so retrying an older sweep of that area (healstake()) still holds it open
    # (healssweepopen()); time stays only for areas other than the current swept.area, whose time is swept.time.
    # Each entry keeps the effect the card filed it as: a parked [cleanup] entry (cleanparked, healsbatch()) stays
    # cleanup on the list, so healssweepopen() (harmentry) sees its card. Bug: it stayed self-heals there.
    jq -c --argjson ids "$(jq -c 'map(.id)' <<<"$es")" --argjson ef "$(jq -c 'map(select(.effect != null) | {key: (.id | tostring), value: .effect}) | from_entries' <<<"$es")" \
      --arg b "$num" --arg sw "$([ "$lf" != "$DOCSDRIFT" ] || clock)" --arg a "$a" \
      'def ids: if type == "array" then . elif . == null then [] else [.] end;
      if type == "object" and (.id | IN($ids[])) then .batched = ($b | tonumber? // $b) | ($ef[.id | tostring]) as $e | (if $e == null then . else .effect = $e end) | if $sw == "" then . else
        (if (.swept | type) == "object" then (.swept.area // "") as $oa | ((.sweptwas | objects | .[$oa] | objects) // {}) as $p
          | (($p.batched | ids) + (.swept.batched | ids) | unique) as $bs
          | ($p.legacy == true or (($p | length) > 0 and $p.batched == null) or .swept.batched == null) as $leg
          | .sweptwas = (((.sweptwas | objects) // {}) + {($oa): ((if $oa != $a and (.swept.time // $p.time) != null then {time: (.swept.time // $p.time)} else {} end)
            + (if $bs != [] then {batched: $bs} else {} end) + (if $leg then {legacy: true} else {} end))}
            | if .[$a] | type == "object" then .[$a] |= del(.time) else . end) else . end)
        | .swept = {area: $a, time: $sw, batched} end else . end' "$lf" > "$lf.new" \
      && mv -f "$lf.new" "$lf" || { rm -f "$lf.new"; echo "conveyor: the $kind card $num is filed, but the list could not mark its entries" >&2; exit 1; }
    echo "conveyor: filed $num with $kf finding$([ "$kf" = 1 ] || echo s) of ${a:-no area}$1"
}
# 0 when every <id> is a valid list id: mode h (self-heals h...) or hd (self-heals h... or docs d...).
# Callers needing at least one id check $#.
healsidsok() { # <h|hd> [<id>...]
  local rx x
  case ${1:-} in h) rx='^h[0-9A-Za-z-]{1,40}$' ;; hd) rx='^[hd][0-9A-Za-z-]{1,40}$' ;; *) return 1 ;; esac
  shift
  for x; do [[ $x =~ $rx ]] || return 1; done
}
# Run jq with <flags> (-rn or -cn) on the open entry ids of <list> (no batch card holds them; with <pred>, matching
# that jq predicate too) as $have, with <expr> and <id>... in $ARGS.positional. Fails when <list> does not read.
healsopenjq() { # <list> <pred> <flags> <expr> [<id>...]
  { cat "$1" 2>/dev/null || :; } \
    | jq "$3" "[inputs | objects | select(.batched == null${2:+ and ($2)}) | .id] as \$have | $4" --args "${@:5}"
}
# The ids given that are not open entries of the self-heals list (none such, or one a batch card holds), one line;
# empty when each is. Fails when the list cannot be read. The caller holds the list's lock.
healsmissing() { # <id>...
  healsopenjq "$SELFHEALS" '' -rn '$ARGS.positional - $have | join(" ")' "$@"
}
# Entries <ids> (a JSON list) of the self-heals list leave it for the dropped record (HEALSDROPPED), each with dropped {time, why: <why>} and, when given, filed: for a move up to harm its card's issue number or id, for why fixed (healsfixed()) the landed card's id or the ended batch card's (healsbatchgone(), lib/healsrejudge.sh).
# Only open entries (no batch card holds them) leave, but with <batched> (healsbatchgone() alone) those the batch card known by it holds too, each with dropped.batch: <batched> (with no <batched>, why fixed has batch: false, a fix main has), so a reader (the Board's batch sheet) tells a batch card's end from healsfixed()'s; with <list> (the docs list) they leave that list. Its freed goes, so a retry of
# the batch card that gave it back (healstake(), lib/followups.sh) does not take it back to the list. Its expired mark stays only when it is a move up to harm (a review listed the entry again after that move), so the Board's harm tile
# still counts the move. The dropped lines are written before the list is, as healsexpiry() writes them: a failure between the two leaves an entry in both, never in neither. The caller holds the list's lock (and the self-heals list's, for the dropped record).
healsgone() { # <ids json> <why> [<filed>] [<batched>] [<list>]
  local f=${5:-$SELFHEALS} t q
  t=$(clock) || return 1
  q='def gone: type == "object" and (.id | IN($ids[])) and (.batched == null or ($b != "" and (.batched | tostring) == $b));'
  jq -c --argjson ids "$1" --arg t "$t" --arg why "$2" --arg n "${3:-}" --arg b "${4:-}" "$q"'select(gone) | del(.batched)
    | del(.freed) | if .expired.why == "harm" then . else del(.expired) end | . + {dropped: ({time: $t, why: $why} + if $n == "" then {} else {filed: ($n | tonumber? // $n)} end
      + if $b != "" then {batch: ($b | tonumber? // $b)} elif $why == "fixed" then {batch: false} else {} end)}' "$f" >> "$HEALSDROPPED" \
    && jq -c --argjson ids "$1" --arg b "${4:-}" "$q"'select(gone | not)' "$f" > "$f.new" && mv -f "$f.new" "$f" \
    || { rm -f "$f.new"; return 1; }
}
# `conveyor.sh heals drop <id>...` (the Board's Self-heals page, "Drop now"): the owner takes entries off the self-heals
# list before their days run out. Each leaves for the dropped record with dropped {time, why: dropped}, kept there as an
# expired one is: the same finding listed again takes its line back (healsadd(), lib/followups.sh). Skip missing
# and batch-held entries. Only a selection with no open entry returns 2.
healsdiscard() { # <id>...
  [ $# -ge 1 ] && healsidsok h "$@" || { echo "usage: conveyor.sh heals drop <id>..." >&2; return 2; }
  ( flock 9 || exit 1
    counts=$(jq -rn '($ARGS.positional | unique) as $ids | [inputs | objects | select(.id | IN($ids[]))] as $found
      | [$found[] | select(.batched == null) | .id] as $open
      | [($open | length), (($ids - [$found[].id]) | length), (($found | length) - ($open | length)), ($open | tojson)] | @tsv' \
      --args "$@" < "$SELFHEALS") || { echo "conveyor: the self-heals list could not be read; nothing dropped" >&2; exit 1; }
    read -r n missing held ids <<<"$counts"
    note=''
    (( missing == 0 )) || note="; $missing no longer on the list"
    (( held == 0 )) || note+="; batch cards hold $held"
    (( n )) || { echo "conveyor: the self-heals list has no open entry $*$note; nothing dropped" >&2; exit 2; }
    healsgone "$ids" dropped || { echo "conveyor: the self-heals list could not be written; nothing dropped" >&2; exit 1; }
    echo "conveyor: dropped $n entr$([ "$n" = 1 ] && echo y || echo ies) from the self-heals list$note" ) 9>>"$SELFHEALS.lock"
}
# What stands in for the issue of main-red fix card <card> (redissue(), lib/redfix.sh). $MAINRED no longer names a card
# given back by `retry` and picked again, nor one that blocked or closed and that pushred() replaces. Its entry, which
# may name a new card or none yet, is found by main's commit: the card's picked line names it, in the card records or, once
# given back, in the retried file (read in that order, as `retry` writes it there first). Fails for any other card.
healsred() { # <card>
  local s
  redissue "$1" && return 0
  # jq reads to the end: one that stops at its match fails the pipe (pipefail) when more lines follow than it holds.
  s=$({ stdb ask card "$1" && stdb ask lines retried; } | jq -rn --arg c "$1" '[inputs | objects | select(.card == $c) | .mainRed | strings] | first // empty') && [ -n "$s" ] || return 1
  redissue "$s"
}
# `conveyor.sh heals harm <id>...` (the Board's Self-heals page, "Move up to harm"): the owner saw the finding of each
# entry <id> of the self-heals list in real logs or records, so it is harm and gets its own follow-up card at once, as
# followups() files a harm finding: the pack's follow-up label, its type label (none for a cleanup entry), the priority
# of the finding's [P<n>] (P1 when it names none) and an area label: its parent's (the entry's issue, else the card with
# no GitHub issue that listed it), else that of the file the finding names, else the map's other (filearea(),
# lib/areas.sh), else the entry's; an entry whose issue's labels cannot be read is not filed. With rules.followupissues
# false a card with no GitHub issue (the locks of healslocks()). Each entry then leaves the list for the dropped record (healsgone(),
# why: harm, filed: the card), so it is neither on the list nor lost; it is marked right after its own card is filed, so
# a failure on a later entry leaves none filed twice. When an id is not an open entry of the list, nothing is filed (exit 2).
# A finding that names one of the pack's pipelineFiles (onpipeline(), lib/followups.sh) is filed held, as followups()
# files one, with its "Cost to every card:" line: a card with no GitHub issue held as it is made; an issue made with the
# built label, which the pick skips, then held in the control record and the label taken off (healsholdnow()).
# With harmcap set to the finding (healscap(): a P0 or P1 at the follow-up depth cap, one id), the card files that text,
# not the entry's (a sort's entry keeps the text the sort stored, healsagain()), its body says that the cap filed it, not
# the owner, and the entry leaves the list with no new dropped record: it was never a list entry the Board shows. One
# that came back from the dropped record goes back there as it was, so the dropped record keeps the rows it had.
healsharm() { # <id>...
  [ $# -ge 1 ] && healsidsok h "$@" || { echo "usage: conveyor.sh heals harm <id>..." >&2; return 2; }
  ( hold=(); trap 'healsholdnow "${hold[@]}"' EXIT
    healslocks || exit 1
    miss=$(healsmissing "$@") || { echo "conveyor: the self-heals list could not be read; nothing filed" >&2; exit 1; }
    [ -z "$miss" ] || { echo "conveyor: the self-heals list has no open entry $miss; nothing filed" >&2; exit 2; }
    pm=''; [ "$noissue" = 1 ] || pm=$(privmode)
    pipe=''; packget pipelineFiles pipe || { echo "conveyor: the pack's pipeline files could not be read; nothing filed" >&2; exit 1; }
    for id; do
      e=$(jq -cn --arg id "$id" 'first(inputs | select(type == "object" and .id == $id))' "$SELFHEALS") || { echo "conveyor: entry $id could not be read; it is not filed" >&2; exit 1; }
      healsharmone "$pipe" # files it (lib/healsharmagain.sh): num
      if [ -n "${harmcap:-}" ]; then # no new dropped record: the Board would count it under Moved up to harm and list it in Dropped entries
        # One that healsagain() took back from the dropped record (expired) goes back there with its mark as it was, so an
        # earlier move up to harm stays counted. The dropped line is written first, as healsgone() writes it.
        jq -c --arg id "$id" "$HEALSBACK"'select(type == "object" and .id == $id and .batched == null and .expired != null) | healsback | del(.freed)' "$SELFHEALS" >> "$HEALSDROPPED" \
          && jq -c --arg id "$id" 'select(type != "object" or .id != $id or .batched != null)' "$SELFHEALS" > "$SELFHEALS.new" && mv -f "$SELFHEALS.new" "$SELFHEALS" \
          || { rm -f "$SELFHEALS.new"; echo "conveyor: entry $id is filed as $num, but it could not leave the self-heals list" >&2; exit 1; }
      else healsgone "$(jq -cn '[$ARGS.positional[0]]' --args "$id")" harm "$num" || { echo "conveyor: entry $id is filed as $num, but it could not leave the self-heals list" >&2; exit 1; }; fi
      echo "conveyor: entry $id moved up to harm: filed $num"
    done ) 9>>"$SELFHEALS.lock"
}
# <card> <issue> <area | ""> <finding>: a harm finding of a card at the follow-up depth cap (capheals(), lib/fufile.sh;
# followups(), lib/followups.sh). A P2 or P3 goes on the self-heals list (healsadd()) with FUCAP as its reason and effect harm, or cleanup when marked [cleanup] (cleanmark()). A P0
# or P1 (P1 when it names none) goes there and is moved up at once (healsharm(), harmcap set to this finding: the card
# has this text and level, whatever entry it matched, and its body names the cap), so it gets its own card and leaves
# no list entry and no new dropped record; one already in a batch card is that card's (capown()). Prints the card it filed (#<issue>, or the card id), even when the hold of a held one then fails. Bug: a P1 at the cap was only listed.
healscap() {
  local id out rc e=harm; capown "$4" || ! cleanmark "$4" || e=cleanup # e: cleanup for a listed P2 or P3 marked so
  id=$(healsadd "$1" "$2" "$3" "$FUCAP" "$4" review "$e") || return 1
  capown "$4" || return 0
  out=$(harmcap=$4 FUPEND=$CARDS/$1.fucards healsharm "$id"); rc=$?; [ "$rc" != 2 ] || return 0 # FUPEND: its card's or issue's pending line (fupend(), lib/fufile.sh)
  out=$(sed -n 's/^conveyor: entry .* moved up to harm: filed \([^ ]*\)$/\1/p' <<<"$out" | tail -n 1)
  [[ ! $out =~ ^[0-9]+$ ]] || out="#$out"; [ -z "$out" ] || printf '%s\n' "$out"
  return "$rc"
}
capown() { local re='\[P([0-3])\]'; ! [[ $1 =~ $re ]] || [[ ${BASH_REMATCH[1]} != [23] ]]; } # <finding>: whether healscap() files it as its own card: its first [P<n>] is P0 or P1, or it names none (P1)
# On the exit of healsharm()'s or healsbatch()'s subshell, whatever ended it (heldwhy: why it is held, a pipeline file
# when unset): each issue <n> it filed with the built label is held in the
# control record (`control hold`), then the label taken off; each issue of queue (healsbatch()'s --queue) is released
# (`control release`): the owner's File and queue, so adopted() (lib/control.sh) never holds it, whatever where new
# issues start. The list's lock and the cards lock are let go first: `retry`
# takes the records' lock before the list's (healstake(), lib/followups.sh), so a hold asked under the list's lock could
# wait for that retry while it waits for this list. Keeps the subshell's exit status, else 1 when an issue is left
# unheld or unreleased.
healsholdnow() { # <n>...
  local rc=$? n woke=0
  flock -u 9 2>/dev/null; [ -z "${tl:-}" ] || flock -u "$tl" 2>/dev/null
  for n in ${queue[@]+"${queue[@]}"}; do
    woke=1
    locked control release "$n" > /dev/null 2>&1 \
      || { rc=1; echo "conveyor: #$n is filed, but could not be queued: release it (conveyor.sh control release $n), as a project whose new issues start held holds it" >&2; }
  done
  for n; do
    woke=1
    if ! locked control hold "$n" > /dev/null 2>&1; then rc=1; echo "conveyor: #$n is filed, but could not be held (${heldwhy:-its finding names a pipeline file}): hold it (conveyor.sh control hold $n) unless the owner has said yes to it, and take the $BUILT label off it, which the belt skips" >&2
    elif gh_write issue edit "$n" --remove-label "$BUILT" > /dev/null 2>&1; then echo "conveyor: #$n is held, as ${heldwhy:-its finding names a pipeline file}: release it (conveyor.sh control release $n) once the owner says yes"
    else rc=1; echo "conveyor: #$n is held, as ${heldwhy:-its finding names a pipeline file}, but the $BUILT label could not be taken off it: take it off before you release it (conveyor.sh control release $n), as the belt skips an issue with it" >&2; fi
  done
  [ "$woke" = 0 ] || waketouch
  exit "$rc"
}
# The loop's docs sweeps (the Self-heals upkeep job, turnupkeep(), lib/run.sh, while the loop runs, which starts at most
# once in UPKEEPGAP seconds; in one process, at most once a minute: HEALSSWEPT, this
# process's, set only by a call that checks with the rule on; a call that may be at the end of a `run` (not a serve:
# runends(), in run()'s own variables; turnask() makes that call when no upkeep job runs) checks whatever
# the minute, so the run does not end with a sweep ready),
# only while the control record's rules.docsweeps is true (`control rules docsweeps=on`; false at first
# and in a record with no such key): for each area of the docs list with an open entry, no docs sweep card of that area open
# (healssweepopen()) and none filed in the last HEALSSWEEPGAP seconds (healssweptnow()), docs sweep cards
# (healsbatch() docs, packed via healsgroups() into cards of at most healsbatchmax() entries each) with all the area's open entries, so docs drift is fixed between releases, never all at once by
# release-prep, and an area gets at most one sweep a day. healsbatch() checks both again under the docs list's
# lock (HEALSRECHECK), as the Board's sweep can file while this waits for it. An area whose entries all wait for their
# card, or that the check under the lock holds back (exit 2), files none. Prints what it filed; a card that could not be
# filed is said on stderr, and the loop tries again.
# The Board's sweep (`conveyor.sh heals docs`) calls healsbatch() itself, so neither this limit nor the rule holds it.
HEALSSWEPT=-1000000
HEALSSWEEPGAP=86400 # seconds: the loop files at most one docs sweep per area in this time
declare -gA HEALSENDED=() # the docs sweep and harm batch cards with no GitHub issue (TACARDS ids) seen ended in the card records (healsendstep), not asked again
healssweep() {
  [ -s "$DOCSDRIFT" ] && { [ $((SECONDS - HEALSSWEPT)) -ge 60 ] || { [ -z "${serve-x}" ] && runends; }; } || return 0
  [ "$(ctl 2>/dev/null | jq -r '.rules.docsweeps' 2>/dev/null)" = true ] || return 0 # the rule is off, or the record cannot be read: no card
  HEALSSWEPT=$SECONDS
  local a out recent
  recent=$(healssweptnow) || { echo "conveyor: the docs list could not be read; no docs sweep card was filed" >&2; return 0; }
  while IFS= read -r a; do
    ! jq -e --arg a "$a" 'any(.[]; . == $a)' <<<"$recent" >/dev/null || continue
    ! healssweepopen "$a" || continue
    out=$(HEALSRECHECK=1 healsbatch "${a:--}" docs 2>&1); case $? in
      0) printf '%s\n' "$out" ;; 2) ;;
      *) echo "conveyor: no docs sweep card of ${a:-no area} was filed: ${out:0:400}" >&2 ;; esac
  done < <(jq -r 'objects | select(.batched == null) | .area // ""' "$DOCSDRIFT" 2>/dev/null | sort -u)
  return 0
}
# The areas ("" for no area), as a JSON list, with a docs sweep card filed in the last HEALSSWEEPGAP seconds: the area
# and time each entry of the docs list keeps of the last sweep card that took it (swept, healsbatch()), and of an
# earlier sweep of another area that sweep replaced (sweptwas), so a restart
# of the loop does not reset the limit, nor does a sweep shut before it lands (healsfree() keeps swept), a sweep that landed (its entries leave for the
# dropped record as fixed with swept and filed, healsbatchgone()), a sweep issue closed before its pick, or an entry the Board's sweep added from another area. An entry with no swept that a card
# with no GitHub issue holds (batched: its id in TACARDS; or filed, its card there, once it left as fixed) counts with its own area at that card's time there (when it was filed), so the
# card stops a second sweep of the area for the day too. The Tests page's cards go to jq as a file, as they grow
# (healsbatch()). Fails when the list or a TACARDS that is there cannot be read, so no card is filed on no answer.
healssweptnow() {
  local now tc='{}'
  now=$(clock) || return 1
  [ ! -e "$TACARDS" ] || tc=$(jq -c '[.cards[]? | select(.id | type == "string") | {key: .id, value: .time}, (select(.card | type == "string") | {key: .card, value: .time})] | from_entries' "$TACARDS") || return 1
  jq -cs --arg now "$now" --argjson gap "$HEALSSWEEPGAP" --slurpfile tc <(printf '%s' "$tc") --slurpfile d <(cat "$HEALSDROPPED" 2>/dev/null || :) 'def sec: sub("\\.[0-9]+"; "") | fromdateiso8601? // null;
    ($now | sec) as $n | $tc[0] as $tc | [(.[], ($d[] | objects | select((.id | strings | startswith("d")) and .dropped.why == "fixed"))) | objects
      | (if (.swept | type) == "object" then .swept elif (.batched | type) == "string" then {area, time: $tc[.batched]} elif (.dropped.filed | type) == "string" then {area, time: $tc[.dropped.filed]} else empty end),
        (.sweptwas | objects | to_entries[] | {area: .key, time: (.value | objects | .time)})
      | select((.time | strings | sec) as $t | $t != null and $n - $t < $gap) | .area // ""] | unique' "$DOCSDRIFT"
}
# The area of a sweep shut before it landed keeps its day's limit and card ids in sweptwas (healsbatchone()), so a
# retry of any earlier sweep of that area (or a pre-upgrade sweep whose stamp had no batched) still holds it open.
# 0 when a docs sweep card of <area> ("" for no area) is open: the card an entry of the area, or an entry a docs sweep
# of the area holds (swept.area: one the Board's sweep added from another area; or sweptwas.<area>, whose batched list
# names the card, or whose pre-upgrade legacy stamp matches a card claimed by no other area), is held by (batched) is an
# issue GitHub does not say is closed and with a card in the card records or the ended list that has no landed, closed or
# completed whole-feature review line (HEALSENDEDJQ, lib/healsharmbatch.sh; or with no card there), or a card with no
# GitHub issue (TACARDS, lib/testaction.sh) not yet picked or whose card has no such line (cardall(), lib/records.sh). An answer that cannot be read counts as open, so
# no second card is filed on no answer. A card shut before it lands gives its entries back (healsfree(),
# lib/followups.sh), so it holds none. With <list> the self-heals list (healsharmbatch()), the same for a card that
# holds an entry of <area> that a harm batch card takes (a harm batch card: harmentry, lib/healsharmbatch.sh); with
# self after it (healsselfbatch()), for a card that holds an entry of <area> that harmentry does not accept.
healssweepopen() { # <area> [<list> [self]]
  local b st c lf=${2:-$DOCSDRIFT} h='' ha; [ "$lf" != "$SELFHEALS" ] || h=${3:-harm}; harmargs ha
  while IFS= read -r b; do
    [ -z "${batchstop:-}" ] || return 0
    [ -n "$b" ] && [ -z "${HEALSENDED[$b]:-}" ] || continue
    if [[ $b =~ ^[0-9]+$ ]]; then
      # An issue whose every card has ended (HEALSENDEDJQ: landed, closed or completed whole-feature review) in the card records or the ended list (endedrecs()) has ended,
      # though GitHub has it open: with Push on landing off until a push, or reopened after the archive run moved it.
      # Subshell resets caught traps before the pipeline runs in bash 5.3 (see pushunpushed(), lib/push.sh).
      if ! ( { endedrecs && stdb ask issue cards "$b"; } 2>/dev/null | jq -es --argjson n "$b" "$HEALSENDEDJQ"'map(objects | select(.issue == $n))
        | healscardsended' ) >/dev/null 2>&1; then
        st=$(gh_run --timeout 20 issue view "$b" --json closed 2>/dev/null | jq -r '.closed' 2>/dev/null) || st=''
        [ "$st" = true ] || return 0
        continue # closed on GitHub alone: not kept in HEALSENDED, as a person can reopen it, so the next check asks again
      fi
    elif [ -e "$TACARDS" ]; then
      c=$(jq -r --arg b "$b" 'first(.cards[]? | select(.id == $b)) | .card // "queued"' "$TACARDS" 2>/dev/null) || return 0
      [ "$c" != queued ] || return 0
      [ -z "$c" ] || ( cardall "$c" | jq -e "$HEALSENDSTEPJQ"'select(healsendstep)' >/dev/null 2>&1 ) || return 0
    fi
    # An issue is read again each time: it can get a new card after all its cards ended (reopened, or a `land-branch`
    # card named for it). Bug: kept as ended, that open card did not hold the area, and a second card was filed.
    [[ $b =~ ^[0-9]+$ ]] || HEALSENDED[$b]=1
  done < <(jq -r --arg a "$1" --arg h "$h" "${ha[@]}" "$HEALSHARMJQ"'def ids: if type == "array" then . elif . == null then [] else [.] end | map(tostring);
    def known: [(.swept | objects | .batched | ids[]), (.sweptwas | objects | .[] | objects | .batched | ids[])];
    def was($a): ((.sweptwas | objects | .[$a] | objects) // null) as $w | (.batched | tostring) as $b | known as $kn
      | $w != null and (($b | IN(($w.batched | ids)[])) or (($w.legacy == true or $w.batched == null) and ($b | IN($kn[]) | not)));
    objects | select(.batched != null and ((.area // "") == $a or ((.swept | objects | .area) // null) == $a
    or was($a)) and ($h == "" or ($h == "harm") == harmentry)) | .batched | tostring' "$lf" 2>/dev/null | sort -u)
  return 1
}
# release-prep (commands/release-prep.sh): the docs list's open entries by area, one line ("area:board 2, no area 1"),
# empty when it has none. It files nothing: the loop files the docs sweep cards (healssweep()).
healsdocsopen() {
  jq -rs '[.[] | objects | select(.batched == null) | .area // "no area"] | group_by(.) | map("\(.[0]) \(length)") | join(", ")' "$DOCSDRIFT" 2>/dev/null || :
}
# What the sort's judge is told (healssort()), then the findings, numbered.
healsprompt() {
  printf '%s\n' 'You sort open review findings of this project. Each finding at the end of this message was filed for a fix,
as a follow-up card or an issue, before the rule below existed. Read the code each one names, as it stands in this
worktree (main), when you need it to tell what its failure does. Do not run tests or builds, and change nothing.' "$HARMRULE" \
    'Answer with exactly one line for each finding, in order, and no other line:
`F<n> HARM: <one-line reason>`
`F<n> SELF-HEALS: <one-line reason>`
`F<n> CLEANUP: <one-line reason>`
`F<n> ALREADY GUARDED: <one-line reason that names the check as file:line>`
`F<n> DOCS DRIFT: <one-line reason>`'
}
# jq: a finding of an issue of many is a body line `- **<id> [P<n>] ...` (ispart) and the indented lines under it,
# its line $s of the body's lines $l; partend is the line after them, partof its text as the judge is given it.
# healsitems() reads it, and healsmove() reads it again from the body as it is now, so it moves only the text the
# judge read.
HEALSPART='def ispart: test("^- \\*\\*[A-Za-z]+[0-9]+ \\[P[0-3]\\]");
  def partend($l; $s): first(range($s + 1; $l | length) | select($l[.] | test("^\\s") | not)) // ($l | length);
  def partof($l; $s): $l[$s:partend($l; $s)] | map(gsub("^\\s+|\\s+$"; "")) | .[0] |= ltrimstr("- ") | join(" ") | gsub("\\*\\*"; "");'
# The items the sort reads, one JSON line each, numbered n from 1: {kind: card, id, issue (the issue it follows up),
# area, from (the card it came from), finding} for each queued review follow-up card (TACARDS: not picked, with the
# pack's follow-up label, held or not: one held when the sort runs is built once it is released, so it is sorted now
# like the others); {kind: issue, issue, area, from, finding} for each open issue that is one finding
# (a [P0] to [P3] title, and a Proof in its title or body: its body's "Finding:" line, else its title); {kind: part,
# issue, area, from, head (its first line), fid (its id), finding} for each finding of an open issue that holds many
# (a body line `- **<id> [P<n>] ...`, with the indented lines under it), but one an earlier sort moved to the list
# (the sort never edits a body, so it stays there). An issue the owner ordered that is no finding has neither shape and is not sorted; nor is a held issue
# (healsheld(): it stays held, whatever its kind), one with the pack's built label, or one with a card that has not
# landed, closed, or completed a whole-feature review. A card or issue whose body has a "Kind:" line was filed by followups() under this rule, with
# the judge's kind: it is sorted already, and never sent to the judge again. Fails when the holds cannot be read.
healsitems() { # <the open issues json>
  local h busy
  h=$(healsheld "$1") || return 1
  busy=$(stdb ask lines cards 2>/dev/null | jq -cs "$HEALSENDSTEPJQ"'group_by(.card) | map(select(any(healsendstep) | not) | .[0].issue)' 2>/dev/null) || busy='[]'
  { jq -c --arg fu "$FOLLOWUP" --arg p "$AREA" '.cards[]? | select(.card == null and ((.labels // []) | index($fu) != null))
      | select(.body // "" | test("(?:^|\n)Kind: ") | not)
      | {kind: "card", id, issue: (.parent // 0), area: ((.labels // []) | map(select(startswith($p))) | .[0] // null),
         from: ([.body // "" | match("Conveyor card (c[^)[:space:]]+)") | .captures[0].string][0] // .id),
         finding: ([.body // "" | match("(?:^|\n)Finding: ([^\n]*)") | .captures[0].string][0] // null)}' "$TACARDS" 2>/dev/null
    jq -c --argjson h "$h" --arg built "$BUILT" --arg p "$AREA" --argjson busy "${busy:-[]}" --slurpfile ls <(healslisted) "$HEALSPART$HEALSONE"'
      .[]? | select((.number | IN($h[]) or IN($busy[])) | not) | select(any(.labels[]?; .name == $built) | not) | select(.body // "" | test("(?:^|\n)Kind: ") | not)
      | (.labels // [] | map(.name | select(startswith($p))) | .[0] // null) as $a
      | ([.body // "" | match("Conveyor card (c[^)[:space:]]+)") | .captures[0].string][0] // "#\(.number)") as $from
      | if (.title | test("^\\s*\\[P[0-3]\\]")) and ((.title + "\n" + (.body // "")) | test("Proof:")) then
          {kind: "issue", issue: .number, area: $a, from: $from, finding: ([.body // "" | match("(?:^|\n)Finding: ([^\n]*)") | .captures[0].string][0] // .title)}
        else .number as $n | (.body // "" | split("\n")) as $l
          | range(0; $l | length) as $s | select($l[$s] | ispart) | select({issue: $n, finding: (partof($l; $s) | one)} | IN($ls[]) | not)
          | {kind: "part", issue: $n, area: $a, from: "#\($n)", head: $l[$s], fid: ($l[$s] | capture("^- \\*\\*(?<i>[A-Za-z]+[0-9]+) ").i),
             finding: partof($l; $s)}
        end' <<<"$1"
  } | jq -c -s 'to_entries | map(.value + {n: (.key + 1)}) | .[]'
}
# The findings of issues that a sort moved to the self-heals list or the docs list, {issue, finding} a line, those that
# expired off the self-heals list too (HEALSDROPPED): the issue's body still holds them, and they are not sorted again.
healslisted() { cat "$SELFHEALS" "$HEALSDROPPED" "$DOCSDRIFT" 2>/dev/null | jq -c 'objects | select(.from == "sort") | {issue, finding}' 2>/dev/null || :; }
# The open issues held now, as a JSON list: the control record's held with the holds adopted() adds to it for these
# issues (a span of startHeld, the filing mark, an author outside the project, a collaborator while startCollaborator
# is held), as pick reads them. Fails when the
# control record cannot be read: then no issue may be sorted.
healsheld() { # <the open issues json>
  local c; c=$(ctl 2>/dev/null) && adopted "$c" "$1" 2>/dev/null | jq -ce '.held // [] | arrays' 2>/dev/null
}
# The judge's kind of each item with a finding (healsitems() in <folder>/items): its answer read into <folder>/rulings, {n, effect,
# why} a line, one for each item it gave exactly one readable line; an item it gave none is harm (healsapply()). A
# finding whose Proof says it was seen in real logs or records is harm whatever it said (SEENRX, lib/followups.sh), as
# is an already-guarded one whose reason names no check found at a file:line of main (guardless(), lib/guardat.sh).
# Prints the judge's fields (judgecall(), lib/review.sh); fails, printing them with failed, when it gave no answer.
healsjudge() { # <folder>
  local j x rc ACCT RACCT bad
  mapfile -t x < <(SEATCARD='' cardaccts "$(ctl 2>/dev/null)")
  # shellcheck disable=SC2034 # ACCT and RACCT are read by judgecall() in lib/review.sh: the accounts a card started now would use
  ACCT=${x[0]-} RACCT=${x[1]-}
  git -C "$MAIN" worktree add -q --detach "$1/wt" >/dev/null 2>&1 || { jq -cn '{failed: "no worktree of main could be made for the judge"}'; return 1; }
  j=$(CALLSTEP=sort CALLACT='the judge sorts the queued follow-ups and open finding issues' judgecall "$1/wt" "$(healsprompt)" \
    "# The findings"$'\n'"$(jq -r 'select((.finding // "") | test("[^[:space:]]")) | "F\(.n) [\(if .kind == "card" then "card " + .id else "issue #\(.issue)" end)] \(.finding)"' "$1/items")"); rc=$?
  [ $rc != 0 ] || jq -cRn --slurpfile i <(jq -c . "$1/items") --arg seen "$SEENRX" '[inputs | gsub("^([[:space:]`*-]|[0-9]+[.)])+|[[:space:]`*]+$"; "")
      | capture("^F(?<n>[0-9]+) (?<e>HARM|SELF-HEALS|CLEANUP|ALREADY[ -]GUARDED|DOCS[ -]DRIFT):[[:space:]]*(?<r>.*[^[:space:]].*)$"; "i") | .n |= tonumber
      | .e |= (ascii_downcase | sub("-"; " ") | sub("^self heals$"; "self-heals"))] | group_by(.n) | map(select(length == 1) | .[0])[]
    | .n as $n | (first($i[] | select(.n == $n)) // null) as $x | select($x != null)
    | (.e != "harm" and ($x.finding | test($seen; "i"))) as $seenit
    | {n: $n, effect: (if $seenit then "harm" else .e end), why: (.r + if $seenit then " (its Proof says it was seen in real logs or records, so it is harm)" else "" end)}' \
    "$1/wt.judge" > "$1/rulings" 2>/dev/null || : > "$1/rulings"
  # An already-guarded ruling whose guard is not found in main's worktree, read before it goes, is harm; a check that
  # cannot be made keeps no ruling, so each item stays, as harm.
  bad=$(jq -r 'select(.effect == "already guarded") | [.n, .why] | map(tostring | gsub("[[:space:]]+"; " ")) | join("\t")' "$1/rulings" 2>/dev/null | guardless "$1/wt") \
    || { bad='[]'; : > "$1/rulings"; }
  [ "$bad" = '[]' ] || { jq -c --argjson b "$bad" --arg w "$GUARDLESS" 'if .n | IN($b[]) then .effect = "harm" | .why += $w else . end' "$1/rulings" > "$1/rulings.new" \
    && mv -f "$1/rulings.new" "$1/rulings" || : > "$1/rulings"; }
  git -C "$MAIN" worktree remove --force "$1/wt" >/dev/null 2>&1
  printf '%s\n' "$j"; return $rc
}
# Each item of <folder>/items given its kind (<folder>/rulings; with none, or with no finding text, it is harm). A harm
# item stays as it is. One of a kind kept off the belt (self-heals, cleanup, already guarded or docs drift) goes to the
# list of its kind first (healsadd(), from: sort), so it is never lost, then: a
# card leaves the queue (tcdrop(); one a card picked meanwhile is built, and its line says so); a one-finding issue is
# read again once its entry is written, just before its close (healssame()): one changed, closed or held since the
# judge read it stays open and its entry leaves the list (healsdrop()); else it is closed as not planned, with a
# comment that names its list entry (healsclose(): one changed as it closed is opened again, and its entry leaves the
# list too). Such findings of an issue of many go to their lists with one comment on the issue (healsmove()).
# The sort never edits an issue's body. An issue held now (healsheld(), read again after the judge: a hold added while it
# read stays) is left as it is. Writes the log's items to <folder>/log, one JSON line each (healslog()), and for each
# issue of many, {issue, moved, closed, done, note}.
healsapply() { # <folder>
  local it k n e why id f a from iss entry note ok h parts=()
  : > "$1/log"
  h=$(healsheld "$(cat "$1/issues")") || h=null
  while IFS= read -r it; do
    k=$(jq -r .kind <<<"$it") n=$(jq -r .n <<<"$it") f=$(jq -r '.finding // ""' <<<"$it") a=$(jq -r '.area // ""' <<<"$it")
    from=$(jq -r .from <<<"$it") iss=$(jq -r .issue <<<"$it") id=$(jq -r '.id // ""' <<<"$it")
    e=$(jq -r --argjson n "$n" 'select(.n == $n) | .effect' "$1/rulings" 2>/dev/null | head -n 1)
    why=$(jq -r --argjson n "$n" 'select(.n == $n) | .why' "$1/rulings" 2>/dev/null | head -n 1)
    if [[ $f != *[![:space:]]* ]]; then e=harm why='it holds no finding text, so it stays, as harm'
    elif [ -z "$e" ]; then e=harm why='the judge gave no line for it that could be read, so it stays, as harm'
    elif [ "$e" = harm ]; then healsseen "$([ "$k" = card ] && printf '%s' "$id" || printf '%s' "$from")" "$iss" "$f" || echo "conveyor: the self-heals list could not be told that issue $iss's finding was seen again" >&2; fi
    entry='' note='' ok=true
    if [ "$e" != harm ] && [ "$k" != card ] && ! jq -e --argjson i "$iss" 'arrays | index($i) == null' <<<"$h" >/dev/null 2>&1; then
      ok=false note='it is held now, or its holds could not be read, so it stays as it is'
    elif [ "$e" != harm ] && [ "$k" = part ]; then
      parts+=("$(jq -c --arg why "$why" --arg e "$e" '. + {why: $why, effect: $e}' <<<"$it")"); continue
    elif [ "$e" != harm ]; then
      if ! entry=$(healsadd "$from" "$iss" "$a" "$why" "$f" sort "$e"); then entry='' ok=false note='its list could not be written, so it stays'
      elif [ "$k" = card ]; then
        tcdrop "$id"; ! jq -e --arg c "$id" 'any(.cards[]?; .id == $c)' "$TACARDS" >/dev/null 2>&1 || { ok=false note='a card picked it before it could leave the queue, so it is built'; }
      elif ! healssame "$1" "$iss"; then
        ok=false note='it was changed, closed or held on GitHub after the judge read it, or could not be read again, so it stays as it is'
        healsdrop "$entry" || note+=', and its entry could not leave its list'
        entry=''
      elif ! healsclose "$iss" "$(jq -c --argjson n "$iss" 'first(.[] | select(.number == $n))' "$1/issues")" \
          "Conveyor sorted this finding by what its failure does: the judge sorted it as $e. It is now entry $entry of the $(healswhat "$e"), which a $(healscard "$e") of its area fixes with the others, so this issue is closed."; then
        ok=false note='it could not be closed, or it changed as it was closed and was opened again, so it stays'
        healsdrop "$entry" || note+=', and its entry could not leave its list'
        entry=''
      fi
    fi
    healslog "$k" "$id" "$iss" "$f" "$e" "$why" "$entry" "$ok" "$note" >> "$1/log"
  done < "$1/items"
  [ ${#parts[@]} = 0 ] || healsmove "${parts[@]}" >> "$1/log"
}
# Issue <n> closed as not planned with <comment>, then read again: when its title or body is no longer that of <the
# issue json> (an edit made after the last read, as it closed) or it cannot be read, it is opened again with a comment
# that says why, and healsclose fails: an issue is never left closed on a ruling of text the judge did not read.
healsclose() { # <issue> <the issue json> <comment>
  local now
  gh_write issue close "$1" --reason "not planned" --comment "$3" >/dev/null 2>&1 || return 1
  now=$(gh_run --timeout 60 issue view "$1" --json title,body 2>/dev/null) \
    && jq -e --argjson o "$2" '.title == $o.title and (.body // "") == ($o.body // "")' <<<"$now" >/dev/null 2>&1 && return 0
  gh_write issue reopen "$1" --comment "Conveyor opened this issue again: it changed as the sort closed it, or could not be read again, so the ruling of its earlier text does not hold. Its findings are not on the self-heals list; the next sort reads it again." >/dev/null 2>&1 \
    || echo "conveyor: #$1 changed as the sort closed it, and could not be opened again: open it by hand" >&2
  return 1
}
# A log line of the sort for one item: {card or issue, finding (its first 300 characters), effect, why, entry (a
# self-heals one's list id), done (false when its action failed), note (what failed)}.
healslog() { # <kind> <card id> <issue> <finding> <effect> <why> <entry> <done> <note>
  jq -cn --arg k "$1" --arg id "$2" --argjson i "$3" --arg f "$4" --arg e "$5" --arg why "$6" --arg en "$7" --argjson d "$8" --arg note "$9" \
    '(if $k == "card" then {card: $id} else {issue: $i} end) + {finding: $f[0:300], effect: $e, why: $why, done: $d}
     + (if $en == "" then {} else {entry: $en} end) + (if $note == "" then {} else {note: $note} end)'
}
# Issue <n> as GitHub holds it now ({number, state, title, body, labels, stateReason: a REOPENED one is held}), when it is open and not held
# (healsheld()); fails otherwise. healssame() and healsmove() read an issue with it just before they close or comment on it, so an
# edit made before that read is never closed on. Bug: read with no stateReason, an issue reopened as the judge ran was closed.
healsnow() { # <issue>
  local cur
  cur=$(gh_run --timeout 60 issue view "$1" --json number,state,title,body,labels,stateReason 2>/dev/null) \
    && jq -e '.state == "OPEN"' <<<"$cur" >/dev/null 2>&1 \
    && jq -e --argjson i "$1" 'index($i) == null' <<<"$(healsheld "[$cur]")" >/dev/null 2>&1 && printf '%s\n' "$cur"
}
# Whether issue <n>, read again from GitHub now (healsnow()), is open, not held, and has the title and body the judge
# read (<folder>/issues): a one-finding issue whose Proof was edited since the judge read it is not closed on a ruling
# of the old text.
healssame() { # <folder> <issue>
  local cur
  cur=$(healsnow "$2") && jq -e --argjson n "$2" --slurpfile w "$1/issues" 'first($w[0][] | select(.number == $n)) as $o
      | .title == $o.title and (.body // "") == ($o.body // "")' <<<"$cur" >/dev/null 2>&1
}
# The entry <id> a sort wrote to the self-heals list or the docs list (healsadd(), from: sort; a d id is the docs
# list's) for a finding it then left where it was (healsapply(), healsmove()): taken off the list, so the finding is
# not both in its issue and on the list. An entry a batch card holds already stays; one that was taken back from the
# dropped record goes back to it. Fails when the list cannot be written again.
healsdrop() { # <entry id>
  local f=$SELFHEALS; [[ $1 != d* ]] || f=$DOCSDRIFT
  ( flock 9 || exit 1
    # An entry that came back from the dropped record (healsagain(), lib/followups.sh) goes back to it as it expired, written
    # before the list is, so a failure between the two leaves it in both, never in neither.
    [ "$f" != "$SELFHEALS" ] || jq -c --arg id "$1" "$HEALSBACK"'select(type == "object" and .id == $id and .from == "sort" and .batched == null and .expired != null) | healsback' "$f" >> "$HEALSDROPPED" || exit 1
    jq -c --arg id "$1" 'select(type != "object" or .id != $id or .from != "sort" or .batched != null)' "$f" > "$f.new" \
      && mv -f "$f.new" "$f" || { rm -f "$f.new"; exit 1; } ) 9>>"$f.lock"
}
# <kind>: the name of its list, and of the card that fixes an area's entries of that list (healsbatch()).
healswhat() { if [ "$1" = 'docs drift' ]; then echo 'docs list'; else echo 'self-heals list'; fi; }
healscard() { if [ "$1" = 'docs drift' ]; then echo 'docs sweep card'; else echo 'batch card'; fi; }
# The findings of each issue of many that the judge sorted as a kind kept off the belt (healsapply(): each its item, a
# JSON line with the judge's why and kind, effect; each goes to the list of its kind). The
# issue is read again first (healsnow()): one closed or held meanwhile is left as it is. A finding moves only when the
# body still holds it as the judge read it (its first line, head, with the lines under it: partof()); one changed or no
# longer there stays in the issue and off the list. Each one that moves goes to the list (healsadd()). The body is
# never edited: a read, change and write of it would lose an edit made between the read and the write. ONE comment
# names the findings that moved and their entries; when every finding of the body is on the list, the issue is closed
# as not planned with it instead (healsclose()). When the comment or the close fails, the entries this sort wrote
# leave the list (healsdrop()), so a finding is on the list only when its issue says so. Prints a log line for each
# finding (healslog()) and {issue, moved (the entries), closed, done, note} for each issue.
healsmove() { # <part item>...
  local iss cur p entry f why e msg note ok closed hit left logs
  for iss in $(printf '%s\n' "$@" | jq -r .issue | sort -un); do
    note='' ok=true closed=false hit='' logs=''
    cur=$(healsnow "$iss") || cur=''
    while IFS= read -r p; do
      f=$(jq -r .finding <<<"$p") why=$(jq -r .why <<<"$p") e=$(jq -r '.effect // "self-heals"' <<<"$p") entry=''
      if [ -z "$cur" ]; then logs+=$(healslog part '' "$iss" "$f" "$e" "$why" '' false 'its issue could not be read again, is closed or is held now, so it stays in the issue')$'\n'
      elif ! jq -e --argjson c "$cur" "$HEALSPART"'.head as $h | .finding as $f | ($c.body // "" | split("\n")) as $l
          | any(range($l | length); $l[.] == $h and partof($l; .) == $f)' <<<"$p" >/dev/null 2>&1; then
        logs+=$(healslog part '' "$iss" "$f" "$e" "$why" '' false 'it was changed or removed in the issue while the judge read it, so it stays')$'\n'
      elif ! entry=$(healsadd "$(jq -r .from <<<"$p")" "$iss" "$(jq -r '.area // ""' <<<"$p")" "$why" "$f" sort "$e"); then
        logs+=$(healslog part '' "$iss" "$f" "$e" "$why" '' false 'its list could not be written, so it stays in the issue')$'\n'
      else
        logs+=$(healslog part '' "$iss" "$f" "$e" "$why" "$entry" true '')$'\n'; hit+=$(jq -c --arg e "$entry" '{fid, entry: $e}' <<<"$p")$'\n'
      fi
    done < <(printf '%s\n' "$@" | jq -c --argjson i "$iss" 'select(.issue == $i)')
    hit=$(printf '%s' "$hit" | jq -cs .)
    if [ "$hit" = '[]' ]; then ok=false note='no finding of it went to the list, so it was left as it is'
    else
      # How many findings of the body are not on the list: this sort's or an earlier one's.
      left=$(jq -n --argjson c "$cur" --argjson i "$iss" --slurpfile ls <(healslisted) "$HEALSPART$HEALSONE"'($c.body // "" | split("\n")) as $l
        | [range($l | length) | select($l[.] | ispart) | {issue: $i, finding: (partof($l; .) | one)} | select(IN($ls[]) | not)] | length') || left=''
      msg="Conveyor sorted the findings of this issue by what their failure does. The judge sorted these as no harm, so they moved to the self-heals list (self-heals, cleanup and already guarded), which a batch card of their area fixes, or to the docs list (docs drift, an entry that starts with d), which a docs sweep card of their area fixes: $(jq -r 'map("\(.fid) as \(.entry)") | join(", ")' <<<"$hit")."
      if [ "$left" = 0 ]; then
        if healsclose "$iss" "$cur" "$msg Every finding of this issue is on the list or has expired from it now, so it is closed. Its body is left as it was."; then closed=true
        else ok=false note='every finding of it is on the list or has expired from it, but it could not be closed, or it changed as it was closed and was opened again, so its findings stay in it'; fi
      elif ! gh_write issue comment "$iss" --body "$msg Its other findings stay in this issue. Its body is left as it was." >/dev/null 2>&1; then
        ok=false note='the comment that names the entries could not be posted, so its findings stay in it'
      fi
      [ "$ok" = true ] || while IFS= read -r entry; do healsdrop "$entry" || note+=", and entry $entry could not leave its list"; done < <(jq -r '.[].entry' <<<"$hit")
    fi
    # The findings' lines, each that moved given as left in the issue when its issue's comment or close failed.
    printf '%s' "$logs" | jq -c --argjson d "$ok" 'if $d or .entry == null then . else del(.entry) + {done: false, note: "its issue could not be told, so it stays in the issue"} end'
    jq -cn --argjson i "$iss" --argjson h "$hit" --argjson c "$closed" --argjson d "$ok" --arg note "$note" \
      '{issue: $i, moved: (if $d then $h | map(.entry) else [] end), closed: $c, done: $d} + (if $note == "" then {} else {note: $note} end)'
  done
}
# The loop's own sort, in run()'s own variables (turnask(), lib/run.sh, before a pick, in a `run` and
# a `serve` alike): 0 once HEALSSORT logs a sort. Until then it is 1 and the loop picks nothing, so no follow-up
# queued before the rule is built before the sort has read it. It starts healssort() as a job beside the cards
# (sorter), never counted as one, with no run lock (fd 8), when none runs and none started in the last minute
# (HEALSTRIED, this process's): a sort that could log nothing (the open issues or the holds could not be read) is tried
# again. The owner runs it again by hand.
HEALSTRIED=-1000000
# An entry of the self-heals list that no batch card holds, that is not of effect harm nor a parked cleanup one (harmentry,
# lib/healsharmbatch.sh: those never expire), and that was not seen again (healsadd() and healsseen(),
# lib/followups.sh) for rules.healsdays days leaves the list for HEALSDROPPED, with dropped: {time, why: expired}, its
# expired mark kept only when it is a move up to harm (as healsgone() keeps it). Its days
# count from its seen, else its time; one with neither (written before the list was dated) is dated now (seen), so it stays
# this run. One a shut batch card gave back (freed, healsfree()) counts its days from the give-back, and expires as the rest
# do; a retry of that card (healstake()) after that takes it back from HEALSDROPPED. The docs list never expires. Both files change under the list's lock, as healsadd()
# takes it: an entry seen again in the meantime stays. A check that finds the lock held checks nothing and tries at the next. The dropped lines are written before the list is, so a failure
# between the two leaves an entry in both, never in neither. The loop's Self-heals upkeep job (turnupkeep(), lib/run.sh) calls it, so it says
# on stderr when it could not check the list. First, the entries of each list that a batch card that ended holds leave it as fixed by that card (healsbatchgone(), lib/healsrejudge.sh).
healsexpire() { healsexpiry || { echo "conveyor: the self-heals list could not be checked for expired entries" >&2; return 1; }; }
healsexpiry() {
  local f=$SELFHEALS g=0 # g: 1 when the entries of the batch cards that ended could not be checked; the expiry runs all the same
  healsbatchgone "$SELFHEALS" && healsbatchgone "$DOCSDRIFT" || g=1
  [ -s "$f" ] || return "$g"
  # Neither the age nor the time is read before the lock is held, so an age saved while this waited is the one used. A
  # list locked by another writer (healsbatch() holds it across its GitHub calls) is left to the next check: the loop never waits on it.
  ( flock -n 9 || exit 0
    days=$(ctl 2>/dev/null | jq -r '.rules.healsdays // empty') && [ -n "$days" ] && t=$(clock) || exit 1
    # An entry of effect harm (a real bug), or a parked cleanup one (a follow-up the owner's batch files: harmentry, lib/healsharmbatch.sh), never expires, however long nobody sees it.
    harmargs ha; q=$HEALSHARMJQ'def lastat: try ((.seen // .time) | fromdateiso8601) catch null; def open: type == "object" and .batched == null;
      def expires: open and (harmentry | not) and lastat != null and lastat + $days * 86400 <= ($t | fromdateiso8601);'
    jq -c --arg t "$t" --argjson days "$days" "${ha[@]}" "$q"'select(expires)
      | . + {dropped: {time: $t, why: "expired"}} | if .expired.why == "harm" then . else del(.expired) end' "$f" > "$f.drop" \
      && jq -c --arg t "$t" --argjson days "$days" "${ha[@]}" "$q"'if open and lastat == null then .seen = $t
        elif expires then empty else . end' "$f" > "$f.new" \
      && { [ ! -s "$f.drop" ] || cat "$f.drop" >> "$HEALSDROPPED"; } && { cmp -s "$f" "$f.new" || mv -f "$f.new" "$f"; }
    rc=$?; rm -f "$f.new" "$f.drop"; exit $rc ) 9>>"$f.lock" && return "$g"
}
# Each open entry of the self-heals list (no batch card holds it) whose why is FUCAP or FULOW (lib/followups.sh) and whose effect is self-heals, as such a parked finding was written before capheals() and followups() wrote it as
# harm, gets effect harm; each open parked entry (parkedwhy) of a [cleanup] P2 or P3 (cleanfinding, lib/healsharmbatch.sh), written as harm or self-heals before they wrote it as cleanup, gets effect cleanup
# (it says how many on stderr when there are any; bug: such entries filed their batch as a bug with no Cleanup: line); no other entry changes. Under the list's lock, as healsadd() takes it; if the
# lock is held, the next upkeep job tries again. The mark (HEALSPARKED, lib/paths.sh) is written last, so a failure
# leaves the fix to run again at the next upkeep, and the fix then finds none it already marked. Before the mark, it does not run while
# <old cards> is not 0: the cards the loop adopted from the loop before it (took, run(), lib/run.sh) run the code they
# started on, which can write a parked finding as self-heals after the fix ran. Nor while the process a card's worktree
# line names (p_alive()) runs on another commit than the loop's (RAN), whether or not the card has its landed line, as
# capheals() writes after it: switchcode() (lib/card.sh) never moves a `land-branch` card to the loop's commit; nor while
# an open card picked in the last hour names no process yet, or the records (read anew, not as the loop kept them, and
# before the processes) or processes cannot be read. After the mark, each upkeep job runs it with none of these waits
# only when the list changed: a card on older code (a `land-branch` card whose pick the loop could not yet see)
# can still write such an entry. An older mark (not HEALSPARKEDAS) is no mark. turnupkeep() (lib/run.sh) calls it
# first. It says on stderr how many it marked (0 too) as it writes the mark, and when it could not fix the list.
healsparked() { # <old cards>
  local f=$SELFHEALS l o p t m
  [[ ${1:-} =~ ^[0-9]+$ ]] || { echo "conveyor: healsparked was given '${1:-}', not a count of adopted cards" >&2; return 2; }
  m=$(cat "$HEALSPARKED" 2>/dev/null); [ "$m" = "$HEALSPARKEDAS" ] || [ "$1" = 0 ] || return 0
  [ "$m" = "$HEALSPARKEDAS" ] || { o=$(stdb ask lines cards) && l=$(ps -A -o pid= | jq -Rn '[inputs | gsub(" "; "") | select(test("^[0-9]+$")) | {(.): 1}] | add // {}') || return 0
  o=$(jq -rs --arg r "$RAN" --argjson l "$l" '[group_by(.card)[] | (map(select(.step == "worktree" and (.pid | type) == "number"
    and (.started | type) == "string")) | last) as $w | if $w == null then select(all(.step | IN("landed", "closed", "blocked") | not)
    and any(.[]; .step == "picked" and (.time | fromdateiso8601? // 0) > now - 3600)) | "starting" else select(($w.engine // "") != $r and $l[$w.pid | tostring]) | "\($w.pid)\t\($w.started)" end] | .[]' <<<"$o") || return 0
  while IFS=$'\t' read -r p t; do [ -z "$p" ] || { [ "$p" != starting ] && ! p_alive "$p" "$t"; } || return 0; done <<<"$o"; }
  ( flock -n 9 || exit 0
    # FUCAP at any cap (fucapwhy): one written under another rule Follow-up depth names that cap (fudepthcap(), lib/paths.sh).
    if [ "$m" = "$HEALSPARKEDAS" ]; then
      [ -s "$f" ] || exit 0
      key=$(p_filekey "$f") || exit 1
      [ ! -f "$HEALSPARKED.key" ] || [ "$key" != "$(<"$HEALSPARKED.key")" ] || exit 0
    fi
    q=$HEALSHARMJQ'def open: type == "object" and .batched == null; def parked: open and .effect == "self-heals" and (.why == $fulow or (.why | fucapwhy)) and (cleanfinding | not); def cleaned: open and cleanparked;'
    harmargs ha; n=0 c=0; [ ! -s "$f" ] || read -r n c < <(exec 9>&-; jq -rn "${ha[@]}" "$q"'[inputs] | "\(map(select(parked)) | length) \(map(select(cleaned)) | length)"' "$f") || exit 1; [[ $n =~ ^[0-9]+$ && $c =~ ^[0-9]+$ ]] || exit 1 # the count's jq closes the lock's fd 9 first: read does not wait for it to end, and on a loaded machine it held the lock past this block, so the loop's healsexpire() (flock -n) found the list locked and expired nothing
    [ "$n$c" = 00 ] || { jq -c "${ha[@]}" "$q"'if parked then .effect = "harm" elif cleaned then .effect = "cleanup" else . end' "$f" > "$f.new" && mv -f "$f.new" "$f"; } \
      || { rm -f "$f.new"; exit 1; }
    [ "$c" = 0 ] || echo "conveyor: marked $c parked findings marked [cleanup] on the self-heals list as cleanup" >&2
    [ ! -s "$f" ] || p_filekey "$f" > "$HEALSPARKED.key" || exit 1
    if [ "$m" = "$HEALSPARKEDAS" ] && [ "$n" = 0 ]; then exit 0; fi
    echo "$HEALSPARKEDAS" > "$HEALSPARKED" || exit 1
    echo "conveyor: marked $n parked findings on the self-heals list as harm" >&2 ) 9>>"$f.lock" \
    || { echo "conveyor: the self-heals list could not be checked for parked findings to mark as harm" >&2; return 1; }
}
healsonce() {
  [ ! -s "$HEALSSORT" ] || return 0
  { [ -n "${sorter:-}" ] && p_jobruns "$sorter"; } || [ $((SECONDS - HEALSTRIED)) -lt 60 ] \
    || { HEALSTRIED=$SECONDS; ( healssort ) 8>&- < /dev/null & sorter=$!; }
  return 1
}
# Keep each call's usage and price after its temporary worktree goes away.
healsspend() { # <step JSON>
  local step usd
  step=$(jq -ce --arg now "$(clock)" '{step: "judge", time: $now, model, cli, usage, tokens, stats, unread} | del(.[] | nulls)' <<<"$1") &&
    usd=$(stepsusd <<<"[$step]") &&
    jq -c --argjson usd "$usd" '{time, step: ., usd: $usd}' <<<"$step" >> "$ST/heals-spend.jsonl" ||
    { echo "conveyor: cannot record self-heals usage in $ST/heals-spend.jsonl" >&2; return 1; }
}

# `conveyor.sh heals sort`: the sort of the work filed before the self-heals list existed, by the same rule. The loop
# runs it by itself before its first pick, until HEALSSORT logs one (healsonce()); the command runs it again by hand.
# The queued follow-up cards and the open finding issues (healsitems()) go to the judge in one call (healsjudge()), and
# each is kept or moved by its kind (healsapply()). A judge that fails moves nothing: every item stays, as harm. The
# run's line goes to HEALSSORT, which the Board and the Foreman's status read for when it ran. When the open issues or
# the holds cannot be read, it sorts nothing and logs nothing, so the loop tries again. One sort at a time (a lock of
# its own).
healssort() {
  local fd w t iss j out rc
  { exec {fd}>>"$HEALSSORT.lock"; } 2>/dev/null && flock -n "$fd" || { echo "conveyor: a sort runs already; none started" >&2; return 1; }
  w=$(mktemp -d) || { exec {fd}>&-; return 1; }
  t=$(clock)
  if ! { iss=$(openissues number,title,body,labels,authorAssociation,stateReason) && jq -e 'type == "array"' <<<"$iss" >/dev/null 2>&1; }; then
    rm -r -f -- "$w"; exec {fd}>&-; echo "conveyor: the open issues could not be read, so nothing was sorted" >&2; return 1
  fi
  printf '%s\n' "$iss" > "$w/issues"; : > "$w/rulings"
  healsitems "$iss" > "$w/items" || { rm -r -f -- "$w"; exec {fd}>&-; echo "conveyor: the held issues could not be read, so nothing was sorted" >&2; return 1; }
  j=null; [ ! -s "$w/items" ] || j=$(healsjudge "$w") || :
  jq -e objects <<<"$j" >/dev/null 2>&1 || j=null
  healsapply "$w"
  out=$(jq -cn --arg t "$t" --arg e "$(clock)" --argjson j "$j" --slurpfile i "$w/log" \
    '{time: $t, ended: $e, judge: ($j | if . == null then null else {model, failed} | del(.[] | nulls) end), items: $i}') \
    && printf '%s\n' "$out" >> "$HEALSSORT"; rc=$?
  rm -r -f -- "$w"; exec {fd}>&-
  [ $rc = 0 ] || { echo "conveyor: the sort ran, but its line could not be written to $HEALSSORT" >&2; return 1; }
  jq -r '"conveyor: sorted \(.items | map(select(.moved == null)) | length) item(s): \(.items | map(select((.effect | IN("self-heals", "cleanup", "already guarded")) and .done)) | length) moved to the self-heals list, \(.items | map(select(.effect == "docs drift" and .done)) | length) to the docs list"
    + (if .judge.failed then "; the judge failed (\(.judge.failed)), so each stays, as harm" else "" end)' <<<"$out"
}
