# SPDX-License-Identifier: Apache-2.0
# The section `# What the review will check` (willcheck()), which only the build session and the fix session of review
# findings read when rules.willcheck is on: card() adds it as each starts (lib/card.sh: the build's after its brief, the
# fix's after its card prompt, before its findings), never to the card's prompt (sprompt), which the review, the judge
# and every other session read.
# - each item of the issue's Done when (SPLITSIZE's doneWhen, lib/slices.sh: the issue or the card's split slice is the
#   issue json the card is built against) as D<n>, under its kind's rule: one line a kind, in the order the items first
#   give it, with the reviewer's rule worded as the review prompt words it (the bullet of REVIEWT, lib/prompts.sh, that
#   WILLCHECK_RULES names, read from there and never copied). An item is named by its number, never by a part of its
#   text: its whole text is in the issue part of the same prompt, and the rules alone keep the section short. An item
#   that names a test is of the kind test; else one that names docs, a README or a comment is of the kind docs; else of
#   the kind behaviour. When at least one behaviour item exists, the reuse rule (REUSECHECK, also read from REVIEWT via
#   reviewrule(), never copied) is appended as `- reuse: <rule>`.
# - up to WILLCHECK_TOP review findings that were accepted (on the judge's accepted list; or a [P<n>] line of a review
#   the judge made no ruling on (no judge record, or one with no accepted list: a failed judge) and did not decline; a
#   reused review, which runs no judge, gives none, as the review it reuses does) in the last WILLCHECK_DAYS days
#   (CONVEYOR_NOW when set) on a file the issue names in its title or body. Each word of paths in that text (letters,
#   digits and _ . / -, its end dots cut, holding a / or a .; so a file with no extension is named too) names one file
#   or two: that path itself, and, when main ($MAIN) tracks no file of that path, the one file main tracks whose path
#   ends with a / and it (lib/a.sh names conveyor/lib/a.sh when main has no lib/a.sh and one such file); a finding is
#   listed only when its path is a named file. When the issue names no file, no record or archive is read. Otherwise,
#   they are read from the card records, the retried records (recs(), olds(), lib/records.sh, through the state store)
#   and the archive's files of the window's months (archsince()), under a shared lock on $STATE.checked.lock, the one
#   the archive run (archwrite(), lib/archive.sh) and a retry (moveout(), lib/issues.sh) move lines under, so a move
#   never falls between two of the reads; only review lines are kept before jq parses them, and the lock is freed
#   before the records are filtered. Each finding's path is read first in shown($names), and the rest of the text
#   analysis runs only when the path is a named file. Given times, willcheck() prints first a line of JSON with
#   the seconds it waited for that lock (willcheckLockSec) and the seconds of the reads and the filter after it
#   (willcheckSec), each one only when 1 s or more, which willsplit() takes off and willtimed() puts on the build or
#   fix step line; newest first, equivalent
#   findings folded with `×N` (by normalized text from HEALSKEYS in lib/healslist.sh and corroborating code anchors:
#   file + line/symbol/test, or error + file/symbol/test, keeping the newest source and never collapsing distinct defects,
#   different R<n> audit numbers, or two lines of one review with different line numbers), as `file:line`, its first
#   sentence, optional `×N`, and `(<card> r<round>)` so a
#   builder can unfold full evidence with `conveyor.sh history reviews <card>` or `conveyor.sh history excerpts <card>`.
#   The review round is numbered from all review lines of each card (matching revdetail(), lib/donewhen.sh) before the
#   window filter. A fix session's own review findings (numbered() lines, lib/donewhen.sh) come first, all of them,
#   whatever file they name; WILLCHECK_TOP counts the others only.
# - after them, before the older findings, the active bug patterns of the patterns store that a file the issue names
#   matches (WILLCHECK_PATTERNS), as `- Pattern [<id>]: <summary>`: none when the store is missing; a store that does not
#   read fails willcheck(), so the build or fix is blocked rather than given a section that leaves a pattern out.
# The findings and patterns keep the section under WILLCHECK_MAX characters: a line that does not fit is left out, with
# the ones after it. The findings part is left out when no finding or pattern is listed; with no item and none of them, willcheck() prints
# no section: nothing, or, given times, its times line alone. REVIEWT and AREAJQ (repopath, lib/areas.sh) come from lib/prompts.sh, which the loader sources before this
# file.
. "${BASH_SOURCE[0]%/*}/slices.sh" || return 1 # SPLITSIZE
. "${BASH_SOURCE[0]%/*}/limitcut.sh" || return 1 # LIMITCUT, which a LIMIT CONFLICT finding is read through
. "${BASH_SOURCE[0]%/*}/patternscan.sh" || return 1 # PSSTORE and PSSTOREONE, the patterns store's name and shape
. "${BASH_SOURCE[0]%/*}/healslist.sh" || return 1 # HEALSKEYS (exk, key, rno, healskeys), finding normalization
WILLCHECK_DAYS=30 WILLCHECK_TOP=5 WILLCHECK_MAX=2400
WILLCHECK_HEAD='# What the review will check'
# Each kind and the start of the REVIEWT bullet that is its rule (a leading `<label>:` of the bullet is not repeated).
WILLCHECK_RULES='{"test": "every test the change adds", "docs": "tests and words:", "behaviour": "behaviour:"}'
# The patterns store ($TESTACTS/$PSSTORE, psstore(), lib/patternscan.sh), read whole (jq -s) with $names: the
# lines of up to WILLCHECK_PATTERNS_TOP active patterns (status proposed or filed) whose target is a named file, or whose
# area is a named path or a folder of one, most severe first, each cut at 180 characters. It reads only one object
# with a list of patterns (PSSTOREONE) whose patterns are objects, each with a string id and a status of proposed, filed, landed, dismissed or closed, and an active
# one with a severity P0 to P3, a summary that is not blank, a target and an area that is a path or null; any other
# shape fails, with an error that names the pattern (its id, or its place when it has none).
WILLCHECK_PATTERNS_TOP=2
WILLCHECK_PATTERNS='['"$PSSTOREONE"'] | if . == [] then error("it is not one object with a list of patterns") else .[0].patterns end
  | [to_entries[] | .key as $i | .value
    | if type != "object" or (.id | type) != "string" then error("pattern \($i + 1) is not an object with a string id")
      elif (.status | IN("proposed", "filed", "landed", "dismissed", "closed") | not) then error("pattern \(.id) has the status \(.status | tojson), not proposed, filed, landed, dismissed or closed")
      elif .status | IN("landed", "dismissed", "closed") then empty
      elif (.severity | type) != "string" or (.severity | test("^P[0-3]$") | not) then error("pattern \(.id) has the severity \(.severity | tojson), not P0 to P3")
      elif (.summary | type) != "string" or (.summary | test("\\S") | not) then error("pattern \(.id) has no summary")
      elif (.target | type) != "string" or (.target | test("\\S") | not) then error("pattern \(.id) has no target")
      elif (.area | type) != "string" and .area != null then error("pattern \(.id) has the area \(.area | tojson), not a path or null")
      else select(.target as $t | (.area // "" | sub("/+$"; "")) as $a | any($names[]; . == $t or ($a != "" and (. == $a or startswith($a + "/")))))
        | {severity, line: ("- Pattern [\(.id)]: \(.summary | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; ""))" | .[0:180])} end]
  | sort_by(.severity) | .[:'"$WILLCHECK_PATTERNS_TOP"'] | map(.line)'
# Anchor-folding jq helpers for willcheck(): reuse HEALSKEYS (exk, rno, key, healskeys) from lib/healslist.sh and keep
# the full limitcut text for anchor extraction while keeping the rendered summary to its first sentence (<= 140 chars)
# so 5 Spine findings with provenance and the unfold hint still fit inside WILLCHECK_MAX (2,400 chars).
WILLCHECK_FOLD='def inwin: (try (.time | fromdateiso8601) catch null) as $t | $t != null and $t >= $now - $days * 86400 and $t <= $now;
  def shown($want): limitcut as $full
    | ($full | sub("^\\s*(\\[[^\\]]*\\]\\s*)*"; "")) as $t
    | ($t | capture("(?<w>(?<p>[A-Za-z0-9_./-]+):(?<l>[0-9]{1,9}))")) as $m | ($m.p | repopath($c)) as $p
    | select($want == null or ($p | IN($want[])))
    | ($t | if startswith($m.w) then .[($m.w | length):] else . end | split("Proof:")[0] | gsub("\\s+"; " ") | sub("^ "; "")
      | (capture("^(?<s>.*?[.!?])(\\s|$)").s // sub(" $"; "")) | .[0:140]) as $s
    | ($full | healskeys) as $hk
    | ($hk.key | (if $m.p != $p then split($m.p) | join($p) else . end) | ascii_downcase) as $key
    | ($full | ascii_downcase) as $fl
    | ([$fl | scan("\\b(?:t_[a-z][a-z0-9_]+|test_[a-z0-9_]+|[a-z0-9_.-]+\\.test\\.(?:sh|mjs|js|ts|py))\\b")] | unique) as $tests
    | ([($fl | scan("\\b([a-z_][a-z0-9_]{1,})\\(\\)") | .[0]), ($fl | scan("`([a-z_][a-z0-9_]{1,})`") | .[0])] | unique
      | map(select(. as $x | (IN("true","false","null","none","empty","json","stdout","stderr","stdin","exit","return") | not) and (any($tests[]; . == $x) | not)))) as $syms
    | ([($full | scan("\"([^\"]{4,120})\"") | .[0]), ($full | scan("(?<![A-Za-z0-9])'"'"'([^'"'"'\\n]{4,120})'"'"'(?![A-Za-z0-9])") | .[0])]
      | map(one | ascii_downcase | select(test("\\S") and (IN("error","failed","invalid","missing","unknown","true","false","null","none") | not))) | unique) as $errs
    | ([$key | split($p | ascii_downcase) | join(" ") | scan("[a-z0-9_]+")] | unique
      | map(select(. as $w | (IN("a","an","the","in","on","at","of","to","for","by","with","from","is","are","was","were","be","been","that","this","it","its","as","or","and","if","when","while","then","into","onto","does","do","did","can","will","would","should","has","have","had","only","also","so","than","still","already","there","here","which","who","whose","where","what","function","method","line","lines","file","code") | not)
        and (any($syms[]; . == $w) | not) and (any($tests[]; . == $w) | not)))) as $toks
    | {p: $p, l: $m.l, key: $key, rno: $hk.rno, syms: $syms, tests: $tests, errs: $errs, toks: $toks, line: "- \($p):\($m.l) \($s)"};
  def shown: shown(null);
  def shared($x; $y): any($x[]; . as $v | any($y[]; . == $v));
  def similar($a; $b):
    ([$a[] | . as $w | select(any($b[]; . == $w))] | length) as $c
    | (($a + $b | unique) | length) as $u
    | $c >= 2 and $c * 5 >= $u * 3;
  def anchor($a; $b):
    ($a.p == $b.p and ($a.l == $b.l or shared($a.syms; $b.syms) or shared($a.tests; $b.tests)))
    or (shared($a.errs; $b.errs) and ($a.p == $b.p or shared($a.syms; $b.syms) or shared($a.tests; $b.tests)));
  def equiv($a; $b):
    ($a.rno == null or $b.rno == null or $a.rno == $b.rno)
    and (($a.p == $b.p and $a.key == $b.key) or (anchor($a; $b) and similar($a.toks; $b.toks)));
  def fold: reduce .[] as $x ([];
    (. as $g | first(range($g | length) | select(($g[.].card != $x.card or $g[.].round != $x.round or $g[.].f.line == $x.f.line) and equiv($g[.].f; $x.f))) // null) as $i
    | if $i == null then . + [$x + {count: 1}]
      elif .[$i].card == $x.card and .[$i].round == $x.round then .
      else .[$i].count += 1 end);'
# The REVIEWT bullet that starts with <start>, its wrapped lines joined, without its "- " and a <start> that ends with a
# colon, its <spine> place filled with SPINEBRIEF when names() set SPINE (lib/spine.sh); fails when REVIEWT has no such
# bullet.
reviewrule() { # <start>
  P=$1 awk 'BEGIN { p = ENVIRON["P"] }
    index($0, "- " p) == 1 { r = substr($0, 3); if (p ~ /:$/) r = substr(r, length(p) + 2); on = 1; next }
    on && /^  [^ ]/ { r = r " " substr($0, 3); next } on { exit } END { if (r == "") exit 1; print r }' <<<"${REVIEWT//'<spine>'/"${SPINE:+ $SPINEBRIEF}"}"
}
willcheck() { # <card> <issue json> [<numbered() lines of the review a fix session fixes>] [times]
  local cc=${CARDCTL:-} enabled
  [ -n "$cc" ] || cc=$(ctl) || return 1
  enabled=$(jq -r '.rules.willcheck != false' <<<"$cc") || return 1
  if [ "$enabled" = false ]; then
    [ "${4:-}" != times ] || echo '{}'
    return 0
  fi
  local x r k s own rules='{}' l now m names files t0 t1 t2 out pf pats
  x=$(jq -c --arg area "${AREA:-}" "$SPLITSIZE"' | .doneWhen' <<<"$2") || return 1
  names=$(jq -c '[.title, .body | strings | scan("[A-Za-z0-9_./-]+") | sub("\\.+$"; "") | ltrimstr("./") | select(. != "")] | unique' <<<"$2") || return 1
  files=$(git -C "$MAIN" ls-files) || { echo "willcheck: the files main tracks could not be listed" >&2; return 1; }
  # A word with no dot or slash is a name only when main tracks it whole, as a root file with no extension
  # (`LICENSE`); it is never matched as the end of a path, as most such words are prose. Bug: such a file was
  # dropped, so an issue that named it got no line for an active pattern that targets it.
  names=$(jq -cRn --argjson n "$names" '[inputs | select(. != "")] as $f | ($f | INDEX(.)) as $t
    | [$n[] | if test("[./]") then ., (select($t[.] == null) | . as $x | [$f[] | select(endswith("/" + $x))] | select(length == 1) | .[0])
        else select($t[.] != null) end] | unique' <<<"$files") || return 1
  own=$(printf '%s' "${3:-}" | jq -sc 'map(objects | .line | strings)') || return 1
  pf=$TESTACTS/$PSSTORE; pats='[]'
  if [ -e "$pf" ]; then
    pats=$(jq -sc --argjson names "$names" "$WILLCHECK_PATTERNS" "$pf" 2>&1) \
      || { echo "willcheck: the patterns store $pf could not be read: $(sed 's/^jq: error (at [^)]*): //' <<<"${pats%%$'\n'*}")" >&2; return 1; }
  fi
  for k in $(jq -r 'keys_unsorted[]' <<<"$WILLCHECK_RULES"); do
    s=$(jq -r --arg k "$k" '.[$k]' <<<"$WILLCHECK_RULES") && r=$(reviewrule "$s") \
      || { echo "willcheck: the review prompt has no bullet that starts with \"$s\"" >&2; return 1; }
    rules=$(jq -c --arg k "$k" --arg r "$r" '. + {($k): $r}' <<<"$rules")
  done
  [ -n "${REUSECHECK:-}" ] && r=$(reviewrule "$REUSECHECK") \
    || { echo "willcheck: the review prompt has no reuse bullet" >&2; return 1; }
  rules=$(jq -c --arg r "$r" '. + {reuse: $r}' <<<"$rules")
  now=${CONVEYOR_NOW:-$(date +%s)}; m=$(jq -rn --argjson t "$now" --argjson d "$WILLCHECK_DAYS" '$t - $d * 86400 | strftime("%Y-%m")') || return 1
  # The lock is held only for the reads: its subshell ends, and frees it, before the filter below runs. Its first line
  # is the clock as the lock was taken, so the wait for the lock (t0 to t1) and the scan (t1 to t2) are timed apart.
  t0=${EPOCHREALTIME//[!0-9]/}
  if [ "$names" = '[]' ]; then
    t1=$t0 l=''
  else
    l=$( ( set -o pipefail; flock -s 5 || exit 1; echo "${EPOCHREALTIME//[!0-9]/}"
      { archsince cards "$m" && echo && archsince retried "$m" && echo && olds && echo && recs; } \
        | { LC_ALL=C grep -E '"step"[[:space:]]*:[[:space:]]*"review"' || [ $? = 1 ]; } ) 5>>"$STATE.checked.lock" 2>/dev/null) \
      || { echo "willcheck: the card records could not be read" >&2; return 1; }
    t1=${l%%$'\n'*}; [[ $l == *$'\n'* ]] && l=${l#*$'\n'} || l=''
    [[ $t1 =~ ^[0-9]+$ ]] || { echo "willcheck: the card records' read gave no lock clock" >&2; return 1; }
  fi
  out=$(jq -rRn --argjson dw "$x" --argjson names "$names" --argjson own "$own" --argjson pats "$pats" --argjson rules "$rules" --arg c "${CARDS:-}" --arg head "$WILLCHECK_HEAD" \
    --argjson now "$now" --argjson days "$WILLCHECK_DAYS" --argjson top "$WILLCHECK_TOP" --argjson max "$WILLCHECK_MAX" \
    "$AREAJQ$LIMITCUT$HEALSKEYS$WILLCHECK_FOLD"'
    def kind: if test("\\btests?\\b"; "i") then "test" elif test("\\b(docs?|readme|comments?)\\b|docs/"; "i") then "docs" else "behaviour" end;
    def uniq: reduce .[] as $f ([]; if any(.[]; . == $f) then . else . + [$f] end);
    [inputs | fromjson? | objects | select(.step == "review" and (.card | type) == "string")]
    | group_by(.card)
    | map(select(any(.[]; inwin)) | sort_by(.time // "") | to_entries | map(.value + {round: (.key + 1)}))
    | add // []
    | [.[]
      | select(inwin)
      | .time as $time | .card as $card | .round as $round
      | ((.judge | objects) // {}) as $j
      | (if ($j.accepted | type) == "array" then [$j.accepted[] | objects | .finding | strings]
         elif (.reused | type) == "string" then []
         else [$j.declined | arrays[] | objects | .finding | strings] as $no
           | [(.tail // .reason) | strings | splits("\n") | select(test("^\\s*\\[P[0-9]+\\]")) | select(. as $f | any($no[]; . == $f) | not)] end)[]
      | {time: $time, card: $card, round: $round, f: (try shown($names) catch null)} | select(.f != null)]
    | [$own[] | try shown catch null | objects] as $o
    | ($o | map(.line) | uniq) as $ol
    | (sort_by([.time, .card, .round]) | reverse | fold
       | map(select(.f as $f | any($o[]; equiv(.; $f)) | not))
       | .[:$top]
       | map("\(.f.line)\(if .count > 1 then " ×\(.count)" else "" end) (\(.card) r\(.round))")) as $older
    | ($ol + $pats + $older) as $found
    | ($dw | to_entries | map({n: (.key + 1), k: (.value | kind)})) as $dw
    | ([$dw[].k] | uniq) as $kinds
    | ([$head]
       + (if $dw == [] then [] else
           ["Done when (D1 first):"]
           + [$kinds[] as $k | "- \([$dw[] | select(.k == $k) | "D\(.n)"] | join(", ")) (\($k)): \($rules[$k])"]
           + (if any($kinds[]; . == "behaviour") then ["- reuse: \($rules.reuse)"] else [] end) end)) as $fixed
    | ($fixed | join("\n") | length) as $used
    | "unfold: conveyor.sh history reviews|excerpts <card>" as $uh
    | (if $own == [] and $pats == [] then "Accepted findings (\($days)d; \($uh)):"
       elif $pats == [] then "This review, then accepted findings (\($days)d; \($uh)):"
       elif $own == [] then "Active patterns, then accepted findings (\($days)d; \($uh)):"
       else "This review, active patterns, then accepted findings (\($days)d; \($uh)):" end) as $fh
    | (reduce $found[] as $f ({n: ($used + 1 + ($fh | length)), l: [], full: false};
        if .full or .n + 1 + ($f | length) >= $max then .full = true else .n += 1 + ($f | length) | .l += [$f] end) | .l) as $fl
    | if $dw == [] and $fl == [] then empty
      else $fixed + (if $fl == [] then [] else [$fh] + $fl end) | join("\n") end' <<<"$l") || return 1
  t2=${EPOCHREALTIME//[!0-9]/}
  [ "${4:-}" != times ] || jq -cn --argjson w "$((t1 - t0))" --argjson s "$((t2 - t1))" \
    '{willcheckLockSec: $w, willcheckSec: $s} | map_values(select(. >= 1000000) | (. / 1000 | round) / 1000)' || return 1
  [ -z "$out" ] || printf '%s\n' "$out"
}
# Parts the output of willcheck() with times, held in the variable named <section>: its first line, the times, goes to
# the variable named <times>, and <section> keeps the section (empty when willcheck() gave none).
willsplit() { # <section variable> <times variable>
  local -n wsec=$1 wtim=$2
  wtim=${wsec%%$'\n'*}; wsec=${wsec#"$wtim"}; wsec=${wsec#$'\n'}
}
# <the session's fields> with willcheckLockSec and willcheckSec of <times> (the times line of willcheck(): each kept
# only as a number; none when <times> is not one JSON object), for the build or fix step line (cardbuild(), cardfix(),
# lib/card.sh). <the session's fields> as they are when they are not one JSON object.
willtimed() { # <times> <the session's fields>
  local w
  w=$(jq -ce 'objects | with_entries(select((.key | IN("willcheckLockSec", "willcheckSec")) and (.value | type) == "number"))' <<<"$1" 2>/dev/null) || w='{}'
  jq -c --argjson w "$w" '. + $w' <<<"$2" 2>/dev/null || printf '%s\n' "$2"
}
