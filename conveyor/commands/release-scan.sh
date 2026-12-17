# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh release-scan dismiss <pattern id> <file> <line> --why <reason> [--sha <commit>] [--base <tag>]` and
# `conveyor.sh release-scan keep <pattern id> <file> <line> [--sha <commit>] [--base <tag>]`: the one writer of the diff scan's store of dismissals
# ($CARDS/$RELSCANSTORE, lib/relscan.sh), which relscan() reads. The last scan is the patternWarnings of the release
# run's record ($CARDS/release/run.json); the key of a dismissal is the pattern id, the file and the text of the line
# where the diff of that scan has it (relscanwline(): at the tag for a "del" pattern). dismiss adds one entry and, past
# RELSCANKEEP entries, drops the oldest; keep removes the entry. Each refuses with exit 2, and writes nothing, a warning
# that the last scan does not hold (none of its items, more or dismissedItems has that pattern id, file and line; keep also:
# the store has no entry of that line's key; dismiss also: the store has one, so a stale Board tab never replaces the
# reason saved first), and, with --sha or --base (the Board sends the scan it drew), a last scan whose commit or tag
# is another. A dismiss of one in dismissedItems redoes a dismissal that a keep took back after that scan. Each also
# moves the warning, with each other warning of that key, in the last scan's record (to dismissedItems with its reason,
# or back to items and more: the first RELSCANMAX in items, the rest in more), under the records' lock and the record's own (relrunjq(), lib/relrun.sh), so that record always
# agrees with the store, even when its scan read the store before the write: the Board
# keeps what a page sent only until a scan's record agrees with it (parts/release-scan.js). Sourced by conveyor.sh.
# `conveyor.sh release-scan file <pattern id>:<file>:<line>...` (rsfile()) files one fix card for those warnings of the
# last scan, the one writer of the store of filed warnings ($CARDS/$RELSCANFILED, lib/relscan.sh).
. "$HERE/lib/relscan.sh" || exit 1
RSUSAGE='usage: conveyor.sh release-scan dismiss <pattern id> <file> <line> --why <reason> [--sha <commit>] [--base <tag>] | release-scan keep <pattern id> <file> <line> [--sha <commit>] [--base <tag>] | release-scan file <pattern id>:<file>:<line>...'
RSWARN='^([^:]+):(.+):([1-9][0-9]*)$' # <pattern id>:<file>:<line>, the file up to the last colon
# One fix card (the Board's Diff Scan view, File a fix card) for the warnings named, each one of the last scan's items:
# its scope names each one's pattern id, file:line, kind and summary. It has the pack's type label, its last priority and
# the area label of the file most of them name (the first named of those that tie: filearea(), lib/areas.sh). It is
# queued, as `heals batch --queue` files one (the owner's second click is the yes), but held, with healsharm()'s "Cost
# to every card" line, when a warning names one of the pack's pipelineFiles (onpipeline(), lib/followups.sh). With the
# control record's rules.releaseissues false it is a card with no GitHub issue (tcadd(), lib/testaction.sh); else an
# issue, held or released once the store's lock is let go (healsholdnow(), lib/heals.sh). A warning whose key
# (relscankeys(): its line read where the diff has it, at the tag for a "del" pattern) an entry of the store holds,
# with a card that has not ended (relscanfiled(), relscanheld()), goes in no second card. The store gets an entry for
# each warning filed (in place of an older one of its key at that line of that commit), and, past RELSCANKEEP entries,
# loses those of cards that have ended; the run's record gets its filed mark. Refused,
# with nothing filed: a warning the last scan does not hold (exit 2), every warning named already in such a card
# (exit 2), a store that does not read or a line that does not read (exit 1).
rsfile() { # <pattern id>:<file>:<line>...
  local x ws='[]' rc
  for x; do
    [[ $x =~ $RSWARN ]] || return 2
    ws=$(jq -c --arg i "${BASH_REMATCH[1]}" --arg f "${BASH_REMATCH[2]}" --argjson l "${BASH_REMATCH[3]}" '{id: $i, file: $f, line: $l} as $w | if index([$w]) then . else . + [$w] end' <<<"$ws") || return 1
  done
  mkdir -p "$CARDS/release" || return 1
  ( hold=(); queue=(); heldwhy='a warning names a pipeline file'; trap 'healsholdnow "${hold[@]}"' EXIT
    flock 9 || exit 1
    run=$CARDS/release/run.json
    pw=$(jq -ce '.patternWarnings | select(type == "object" and (.sha | type) == "string")' "$run" 2>/dev/null) \
      || { echo "conveyor: release-scan: there is no diff scan in $run, so no warning to file; nothing filed" >&2; exit 2; }
    sha=$(jq -r .sha <<<"$pw") base=$(jq -r '.baseTag // ""' <<<"$pw")
    its=$(jq -c '[.items[]?]' <<<"$pw") || exit 1
    es=$(jq -c --argjson ws "$ws" '. as $it | [$ws[] | . as $w | (first($it | to_entries[] | select(.value.id == $w.id and .value.file == $w.file and .value.line == $w.line)
      | .value + {i: .key}) | del(.filed)) // ($w + {missing: true})]' <<<"$its") || exit 1
    x=$(jq -r 'map(select(.missing) | "\(.id) at \(.file):\(.line)") | join(", ")' <<<"$es")
    [ -z "$x" ] || { echo "conveyor: release-scan: the last diff scan (${sha:0:12}) holds no warning $x; nothing filed" >&2; exit 2; }
    s=$(jq -ce 'select(type == "array" and all(.[]; type == "object"))' "$CARDS/$RELSCANFILED" 2>/dev/null) || { [ ! -e "$CARDS/$RELSCANFILED" ] && s='[]'; } \
      || { echo "conveyor: release-scan: the store of filed warnings, $CARDS/$RELSCANFILED, is not a JSON list that reads; nothing filed" >&2; exit 1; }
    got=$(relscanfiled "$sha" "$base" "$its") || exit 1
    left=$(jq -r --argjson got "$got" 'map(select($got[.i | tostring] != null) | "\(.id) at \(.file):\(.line) (in card \($got[.i | tostring]))") | join(", ")' <<<"$es")
    es=$(jq -c --argjson got "$got" 'map(select($got[.i | tostring] == null))' <<<"$es") || exit 1
    [ "$es" != '[]' ] || { echo "conveyor: release-scan: each warning named is in a card that has not ended: $left; nothing filed" >&2; exit 2; }
    ks=$(relscankeys "$sha" "$base" "$its" "$es") || exit 1
    x=$(jq -r --argjson ks "$ks" 'map(select(.i as $i | any($ks[]; .i == $i) | not) | "line \(.line) of \(.file)") | join(", ")' <<<"$es")
    [ -z "$x" ] || { echo "conveyor: release-scan: $x cannot be read where the diff of ${base:-no tag}..${sha:0:12} has it; nothing filed" >&2; exit 1; }
    pipe=''; packget pipelineFiles pipe || { echo "conveyor: release-scan: the pack's pipeline files could not be read; nothing filed" >&2; exit 1; }
    held=''
    while IFS= read -r f; do
      x=$(onpipeline "$f" <<<"$pipe") || { echo "conveyor: release-scan: whether $f is a pipeline file could not be told; nothing filed" >&2; exit 1; }
      [ -z "$x" ] || held=held
    done < <(jq -r '.[].file' <<<"$es")
    n=$(jq length <<<"$es")
    title="Diff scan: $n warning$([ "$n" = 1 ] || echo s) of ${base:-no tag}..${sha:0:12}"
    body="Release-prep's diff scan of ${base:-no tag}..${sha:0:12} gave the warnings below, and the owner filed them for a fix. A warning stops no release. Check each one against main first: fix one that still holds, with a test that fails without the fix; name in the reply one that is a false hit or already fixed, and why."
    body+=$'\n\n## Warnings\n'$(jq -r 'map("- \(.id) at \(.file):\(.line) (\(.kind)): \(.summary)") | join("\n")' <<<"$es")
    [ -z "$held" ] || body+=$'\nCost to every card: not assessed'
    body+=$'\n\n## Done when\n- Each warning above that still holds is fixed, with a test that fails without the fix, and the diff scan no longer gives it.'
    f=$(jq -r '[.[].file] as $fs | $fs | unique | map(. as $x | {f: $x, n: ($fs | map(select(. == $x)) | length), at: ($fs | index($x))}) | sort_by(-.n, .at) | .[0].f' <<<"$es")
    la=$(filearea "" "$f") || la=''
    prio=$(jq -r '.[-1] // empty' <<<"$PRIOS")
    if [ "$(ctl 2>/dev/null | jq -r '.rules.releaseissues' 2>/dev/null)" = false ]; then
      num=$(tcadd "" "$title" "$body" "$held" "Diff scan fix" "$(jq -cn '$ARGS.positional' --args ${TYPE:+"$TYPE"} ${prio:+"$prio"} ${la:+"$la"})") || exit 1
      [ -z "$held" ] || echo "conveyor: card $num is held, as $heldwhy: release it (conveyor.sh control release $num) once the owner says yes" >&2
    else
      [ "$(privmode)" != public ] || body=$(privmask "$body") || { echo "conveyor: release-scan: the privacy check could not be made; nothing filed" >&2; exit 1; }
      out=$(gh_write issue create --title "$title" ${TYPE:+--label "$TYPE"} ${prio:+--label "$prio"} ${la:+--label "$la"} ${held:+--label "$BUILT"} --body "$body" 2>&1); rc=$?
      num=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1); num=${num##*/}
      [ -n "$num" ] || { ghunfiled "the diff scan's fix card" "$rc" "$out"; exit 1; }
      if [ -n "$held" ]; then hold+=("$num"); else queue+=("$num"); fi
    fi
    # An older entry of a filed warning's key, line and blob/commit (of a card that has ended, or none) gives way to its new one.
    new=$(jq -c --argjson es "$es" --argjson ks "$ks" --arg c "$num" --arg now "$(clock)" '($c | tonumber? // $c) as $c
      | [$ks[] | . as $k | select(any($es[]; .i == $k.i)) | {id, file, text, line, at, blob, card: $c, time: $now}] as $add
      | map(. as $e | select(any($add[]; [.id, .file, .text, .line] == [$e.id, $e.file, $e.text, $e.line]
          and ((.blob != null and .blob == $e.blob) or (.at != null and .at == $e.at))) | not)) + $add' <<<"$s") || new=''
    # Past RELSCANKEEP entries, those of cards that have ended go: an entry of a card that has not ended stays, so that
    # its warnings go in no second card.
    if [ -n "$new" ] && [ "$(jq length <<<"$new")" -gt "$RELSCANKEEP" ]; then
      ended='[]'
      while IFS= read -r c; do
        [ "$c" = "$num" ] || relscanopen "$c" || ended=$(jq -c --arg c "$c" '. + [$c]' <<<"$ended")
      done < <(jq -r '[.[].card | tostring] | unique[]' <<<"$new")
      new=$(jq -c --argjson e "$ended" 'map(select(.card | tostring | IN($e[]) | not))' <<<"$new") || new=''
    fi
    [ -n "$new" ] && printf '%s\n' "$new" > "$CARDS/$RELSCANFILED.new" && mv -f "$CARDS/$RELSCANFILED.new" "$CARDS/$RELSCANFILED" \
      || { rm -f "$CARDS/$RELSCANFILED.new"; echo "conveyor: release-scan: $num is filed, but $CARDS/$RELSCANFILED could not be written: its warnings may be filed again" >&2; exit 1; }
    # The run's record shows the mark at once; the next scan sets it from the store (relscan()).
    relrunjq --argjson es "$es" --arg c "$num" --arg s "$sha" 'if .patternWarnings.sha == $s then .patternWarnings.items |= map(. as $w
      | if any($es[]; .id == $w.id and .file == $w.file and .line == $w.line) then . + {filed: ($c | tonumber? // $c)} else . end) else . end' \
      || echo "conveyor: release-scan: $num is filed, but the run's record could not mark its warnings: the next diff scan marks them" >&2
    echo "conveyor: release-scan: filed $num with $n warning$([ "$n" = 1 ] || echo s)${left:+; already in a card, so left out: $left}"
  ) 9>>"$CARDS/$RELSCANFILED.lock"
}
if [ "${2:-}" = file ]; then
  [ $# -ge 3 ] || { echo "$RSUSAGE" >&2; exit 2; }
  for x in "${@:3}"; do [[ $x =~ $RSWARN ]] || { echo "$RSUSAGE" >&2; exit 2; }; done
  # The files commands/heals.sh sources for its filings, in its order: tcadd(), onpipeline(), healsholdnow(), names().
  . "$HERE/lib/slots.sh" && . "$HERE/lib/prompts.sh" && . "$HERE/lib/control.sh" && . "$HERE/lib/issues.sh" && . "$HERE/lib/pick.sh" \
    && . "$HERE/lib/session.sh" && . "$HERE/lib/review.sh" && . "$HERE/lib/followups.sh" && . "$HERE/lib/testaction.sh" \
    && . "$HERE/lib/redfix.sh" && . "$HERE/lib/heals.sh" && names || exit 1
  rsfile "${@:3}"; exit
fi
# [--sha <commit>] [--base <tag>], each at most once: sets rsat and rsbase ("=<tag>" when given, so an empty tag counts).
rsopts() {
  while [ $# -ge 2 ]; do
    case $1 in
      --sha) [ -z "$rsat" ] && [[ $2 =~ ^[0-9a-f]{7,64}$ ]] && rsat=$2 ;;
      --base) [ -z "$rsbase" ] && rsbase="=$2" ;;
      *) false ;;
    esac || return 1
    shift 2
  done
  [ $# = 0 ]
}
rswhy='' rsat='' rsbase=''
[ $# -ge 5 ] && case $2 in
  dismiss) [ "${6:-}" = --why ] && [ -n "${7:-}" ] && rswhy=$7 && rsopts "${@:8}" ;;
  keep) rsopts "${@:6}" ;;
  *) false ;;
esac && [ -n "$3" ] && [ -n "$4" ] && [[ $5 =~ ^[1-9][0-9]*$ ]] || { echo "$RSUSAGE" >&2; exit 2; }
# <dismiss | keep> <pattern id> <file> <line> <reason, or empty> <the scan's commit, or empty> <"=" and the scan's tag,
# or empty>: run under the records' lock, so two writes never race.
rswrite() {
  local sha base t s new ls side run=$CARDS/release/run.json
  sha=$(jq -er '.patternWarnings | select(type == "object") | .sha | strings' "$run" 2>/dev/null) \
    || { echo "conveyor: release-scan: there is no diff scan in $run, so no warning $2 at $3:$4 to $1; nothing changed" >&2; return 2; }
  base=$(jq -r '.patternWarnings.baseTag // ""' "$run")
  # A form drawn on an older scan names a line whose text may have changed since: the Board sends the scan it drew,
  # its commit and its tag (a "del" pattern's line is read at the tag, so a newer tag of the same commit changes it).
  { [ -z "$6" ] || [[ $sha == "$6"* ]]; } && { [ -z "$7" ] || [ "=$base" = "$7" ]; } \
    || { echo "conveyor: release-scan: the last diff scan is ${base:-no tag}..${sha:0:12}, not ${7:+${7#=}..}${6:0:12}: reload the Diff Scan and try again; nothing changed" >&2; return 2; }
  # A record saved before it kept more (its warnings past the first RELSCANMAX in its count alone): a dismiss or keep
  # cannot see those warnings, so it cannot show the write, and the record would keep its old counts. Nothing is written.
  # Bug: the store was written and the record left, so the Board showed the old counts until the next diff scan.
  local old='def oldrec: (.more | type) != "array" and ((.count | numbers) // 0) > ([.items[]?] | length);'
  ! jq -e "$old"' .patternWarnings | oldrec' "$run" > /dev/null 2>&1 \
    || { echo "conveyor: release-scan: the last diff scan was saved before an update and keeps the warnings past its first $RELSCANMAX in its count alone: run the diff scan again, then try again; nothing changed" >&2; return 2; }
  # side: the warning's, as the scan read its pattern (relscanwline()); in a scan kept from before side was recorded,
  # its pattern's in the patterns file as it is now (relscansides()).
  if ! side=$(jq -er --arg i "$2" --arg f "$3" --argjson l "$4" --argjson sides "$(relscansides || echo '{}')" '.patternWarnings | first(.items[]?, .more[]?, .dismissedItems[]?
      | select(.id == $i and .file == $f and .line == $l)) | (.side | strings) // $sides[.id | tostring] // "add"' "$run" 2>/dev/null); then
    echo "conveyor: release-scan: the last diff scan (${sha:0:12}) holds no warning $2 at $3:$4; nothing changed" >&2; return 2
  fi
  t=$(relscanwline "$sha" "$base" "$side" "$3" "$4") || { echo "conveyor: release-scan: line $4 of $3 where the diff of ${base:-no tag}..${sha:0:12} has it cannot be read; nothing changed" >&2; return 1; }
  s=$(relscanstore) || { echo "conveyor: release-scan: $s; nothing changed" >&2; return 1; }
  if [ "$1" = keep ]; then
    jq -e --arg i "$2" --arg f "$3" --arg t "$t" 'any(.[]; .id == $i and .file == $f and .text == $t)' <<<"$s" > /dev/null \
      || { echo "conveyor: release-scan: no dismissal of $2 at $3:$4 is kept; nothing changed" >&2; return 2; }
    new=$(jq -c --arg i "$2" --arg f "$3" --arg t "$t" 'map(select((.id == $i and .file == $f and .text == $t) | not))' <<<"$s")
  else
    # A second dismiss (a stale tab's) never replaces the reason saved first: keep takes it back, then dismiss again.
    ! jq -e --arg i "$2" --arg f "$3" --arg t "$t" 'any(.[]; .id == $i and .file == $f and .text == $t)' <<<"$s" > /dev/null \
      || { echo "conveyor: release-scan: $2 at $3:$4 is already dismissed: keep it first to give another reason; nothing changed" >&2; return 2; }
    new=$(jq -c --arg i "$2" --arg f "$3" --arg t "$t" --arg w "$5" --argjson k "$RELSCANKEEP" \
      '. + [{id: $i, file: $f, text: $t, why: $w, time: (now | todate)}] | .[-$k:]' <<<"$s")
  fi
  mkdir -p "$CARDS/release" && printf '%s\n' "$new" > "$CARDS/$RELSCANSTORE.new" && mv -f "$CARDS/$RELSCANSTORE.new" "$CARDS/$RELSCANSTORE" \
    || { echo "conveyor: release-scan: $CARDS/$RELSCANSTORE could not be written" >&2; return 1; }
  # The last scan's record shows the write at once: each warning the store's entry holds (that pattern id and file, and
  # a line of the same text, relscankeys(); this line alone when they cannot be read) moves to dismissedItems with its
  # reason, or back to the warnings not dismissed (items, the first RELSCANMAX of them, and more, the rest: a dismiss
  # moves and counts each one of both), under the record's lock (relrunjq(), lib/relrun.sh).
  # rev counts these writes: the Board keeps what a page sent until it draws a record of the rev the answer names (rv).
  ls=$(jq -c "$([ "$1" = keep ] && echo '[.patternWarnings.dismissedItems[]?]' || echo '[.patternWarnings | .items[]?, .more[]?]')" "$run" 2>/dev/null) \
    && ls=$(relscankeys "$sha" "$base" "$ls" "$(jq -cn --arg i "$2" --arg f "$3" '[{id: $i, file: $f}]')") \
    && ls=$(jq -c --arg t "$t" --argjson l "$4" '[.[] | select(.text == $t) | .line] + [$l] | unique' <<<"$ls") || ls="[$4]"
  # A record saved before it kept more (oldrec, above) that replaced the last one since that check is left as it is:
  # the write would move some of its warnings and count them wrong (jq fails: the record is not written).
  local rv='' rec
  # rv: the record's rev once it shows the write, which the answer names (the Board's Diff Scan keeps what it sent
  # until it draws a record of that rev or a later one, split() in parts/release-scan.js); a later write's is higher.
  # It is read from the record as written under the lock (--print): a release-prep may replace the file once it is free.
  rec=$(relrunjq --print --arg s "$sha" --arg b "$base" --arg k "$1" --arg i "$2" --arg f "$3" --slurpfile ls <(printf '%s\n' "$ls") --arg w "$5" --argjson max "$RELSCANMAX" \
    "$RELREV$old"' if .patternWarnings.sha == $s and (.patternWarnings.baseTag // "") == $b and (.patternWarnings | oldrec) then error("saved before more")
    elif .patternWarnings.sha == $s and (.patternWarnings.baseTag // "") == $b then .patternWarnings |= (($k == "keep") as $back
      | def hit: .id == $i and .file == $f and (.line | IN($ls[0][]));
      [.items[]?, .more[]?] as $kept | (if $back then [.dismissedItems[]?] else $kept end) as $src | [$src[] | select(hit)] as $m
      | (if $back then {k: ($kept + [$m[] | del(.why)]), d: [$src[] | select(hit | not)]}
         else {k: [$src[] | select(hit | not)], d: ([.dismissedItems[]?] + [$m[] | . + {why: $w}])} end) as $o
      | (($o.k | length) - ($kept | length)) as $n
      | .items = $o.k[:$max] | .more = $o.k[$max:] | .dismissedItems = $o.d | .count += $n | .dismissed -= $n
      | .rev = rev(.rev)) else . end') \
    && { rv=$(jq -r --arg s "$sha" --arg b "$base" '.patternWarnings | select(.sha == $s and (.baseTag // "") == $b) | .rev | numbers' <<<"$rec" 2>/dev/null) || rv=''; } \
    || if jq -e "$old"' .patternWarnings | oldrec' "$run" > /dev/null 2>&1; then
      echo "conveyor: release-scan: the run's record, a diff scan saved before an update, keeps the warnings past its first $RELSCANMAX in its count alone, so it could not show it: the next diff scan does" >&2
    else echo "conveyor: release-scan: the run's record could not show it: the next diff scan does" >&2; fi
  [ -z "$rv" ] || rv=" (the run's record: rev $rv)"
  if [ "$1" = keep ]; then echo "conveyor: release-scan: $2 at $3:$4 is no longer dismissed: the next diff scan gives it again$rv"
  else echo "conveyor: release-scan: dismissed $2 at $3:$4: the diff scan leaves it out while that line stays as it is$rv"; fi
}
locked rswrite "$2" "$3" "$4" "$5" "$rswhy" "$rsat" "$rsbase"
