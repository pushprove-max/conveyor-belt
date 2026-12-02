# SPDX-License-Identifier: Apache-2.0
# The section `# What the review will check` (willcheck()), which only the build session and the fix session of review
# findings read: card() adds it to their own prompts as each starts (lib/card.sh: the build's after its brief, the
# fix's after its card prompt, before its findings), never to the card's prompt (sprompt), which the review, the judge
# and every other session read.
# - each item of the issue's Done when (SPLITSIZE's doneWhen, lib/slices.sh: the issue or the card's split slice is the
#   issue json the card is built against) as D<n>, under its kind's rule: one line a kind, in the order the items first
#   give it, with the reviewer's rule worded as the review prompt words it (the bullet of REVIEWT, lib/prompts.sh, that
#   WILLCHECK_RULES names, read from there and never copied). An item is named by its number, never by a part of its
#   text: its whole text is in the issue part of the same prompt, and the rules alone keep the section short. An item
#   that names a test is of the kind test; else one that names docs, a README or a comment is of the kind docs; else of
#   the kind behaviour.
# - up to WILLCHECK_TOP review findings that were accepted (on the judge's accepted list; or a [P<n>] line of a review
#   the judge made no ruling on (no judge record, or one with no accepted list: a failed judge) and did not decline; a
#   reused review, which runs no judge, gives none, as the review it reuses does) in the last WILLCHECK_DAYS days
#   (CONVEYOR_NOW when set) on a file the issue names in its title or body. Each word of paths in that text (letters,
#   digits and _ . / -, its end dots cut, holding a / or a .; so a file with no extension is named too) names one file
#   or two: that path itself, and, when main ($MAIN) tracks no file of that path, the one file main tracks whose path
#   ends with a / and it (lib/a.sh names conveyor/lib/a.sh when main has no lib/a.sh and one such file); a finding is
#   listed only when its path is a named file. They are read from the card records, the retried records (recs(),
#   olds(), lib/records.sh, through the state store) and the archive's files of the window's months (archsince()),
#   under a shared lock on $STATE.checked.lock, the one the archive run (archwrite(), lib/archive.sh) and a retry
#   (moveout(), lib/issues.sh) move lines under, so a move never falls between two of the reads, and freed before the
#   records are filtered; given times, willcheck() prints first a line of JSON with the seconds it waited for that
#   lock (willcheckLockSec) and the seconds of the reads and the filter after it (willcheckSec), each one only when
#   1 s or more, which willsplit() takes off and willtimed() puts on the build or fix step line; newest first, each
#   once, as `file:line` and its first sentence. A fix session's own review findings
#   (numbered() lines, lib/donewhen.sh) come first, all of them, whatever file they name; WILLCHECK_TOP counts the
#   others only.
# The findings keep the section under WILLCHECK_MAX characters: a finding that does not fit is left out, with the ones
# after it. The findings part is left out when no finding is listed; with no item and no finding, willcheck() prints
# no section: nothing, or, given times, its times line alone. REVIEWT and AREAJQ (repopath, lib/areas.sh) come from lib/prompts.sh, which the loader sources before this
# file.
. "${BASH_SOURCE[0]%/*}/slices.sh" || return 1 # SPLITSIZE
. "${BASH_SOURCE[0]%/*}/limitcut.sh" || return 1 # LIMITCUT, which a LIMIT CONFLICT finding is read through
WILLCHECK_DAYS=30 WILLCHECK_TOP=5 WILLCHECK_MAX=2000
WILLCHECK_HEAD='# What the review will check'
# Each kind and the start of the REVIEWT bullet that is its rule (a leading `<label>:` of the bullet is not repeated).
WILLCHECK_RULES='{"test": "every test the change adds", "docs": "tests and words:", "behaviour": "behaviour:"}'
# The REVIEWT bullet that starts with <start>, its wrapped lines joined, without its "- " and a <start> that ends with a
# colon; fails when REVIEWT has no such bullet.
reviewrule() { # <start>
  awk -v p="$1" 'index($0, "- " p) == 1 { r = substr($0, 3); if (p ~ /:$/) r = substr(r, length(p) + 2); on = 1; next }
    on && /^  [^ ]/ { r = r " " substr($0, 3); next } on { exit } END { if (r == "") exit 1; print r }' <<<"$REVIEWT"
}
willcheck() { # <card> <issue json> [<numbered() lines of the review a fix session fixes>] [times]
  local x r k s own rules='{}' l now m names files t0 t1 t2 out
  x=$(jq -c --arg area "${AREA:-}" "$SPLITSIZE"' | .doneWhen' <<<"$2") || return 1
  names=$(jq -c '[.title, .body | strings | scan("[A-Za-z0-9_./-]+") | sub("\\.+$"; "") | ltrimstr("./") | select(test("[./]"))] | unique' <<<"$2") || return 1
  files=$(git -C "$MAIN" ls-files) || { echo "willcheck: the files main tracks could not be listed" >&2; return 1; }
  names=$(jq -cRn --argjson n "$names" '[inputs | select(. != "")] as $f | ($f | INDEX(.)) as $t
    | [$n[] | ., (select($t[.] == null) | . as $x | [$f[] | select(endswith("/" + $x))] | select(length == 1) | .[0])] | unique' <<<"$files") || return 1
  own=$(printf '%s' "${3:-}" | jq -sc 'map(objects | .line | strings)') || return 1
  for k in $(jq -r 'keys_unsorted[]' <<<"$WILLCHECK_RULES"); do
    s=$(jq -r --arg k "$k" '.[$k]' <<<"$WILLCHECK_RULES") && r=$(reviewrule "$s") \
      || { echo "willcheck: the review prompt has no bullet that starts with \"$s\"" >&2; return 1; }
    rules=$(jq -c --arg k "$k" --arg r "$r" '. + {($k): $r}' <<<"$rules")
  done
  now=${CONVEYOR_NOW:-$(date +%s)}; m=$(jq -rn --argjson t "$now" --argjson d "$WILLCHECK_DAYS" '$t - $d * 86400 | strftime("%Y-%m")') || return 1
  # The lock is held only for the reads: its subshell ends, and frees it, before the filter below runs. Its first line
  # is the clock as the lock was taken, so the wait for the lock (t0 to t1) and the scan (t1 to t2) are timed apart.
  t0=${EPOCHREALTIME//[!0-9]/}
  l=$( ( flock -s 5 || exit 1; echo "${EPOCHREALTIME//[!0-9]/}"; archsince cards "$m" && echo && archsince retried "$m" && echo && olds && echo && recs ) 5>>"$STATE.checked.lock" 2>/dev/null) \
    || { echo "willcheck: the card records could not be read" >&2; return 1; }
  t1=${l%%$'\n'*}; [[ $l == *$'\n'* ]] && l=${l#*$'\n'} || l=''
  [[ $t1 =~ ^[0-9]+$ ]] || { echo "willcheck: the card records' read gave no lock clock" >&2; return 1; }
  out=$(jq -rRn --argjson dw "$x" --argjson names "$names" --argjson own "$own" --argjson rules "$rules" --arg c "${CARDS:-}" --arg head "$WILLCHECK_HEAD" \
    --argjson now "$now" --argjson days "$WILLCHECK_DAYS" --argjson top "$WILLCHECK_TOP" --argjson max "$WILLCHECK_MAX" \
    "$AREAJQ$LIMITCUT"'
    def kind: if test("\\btests?\\b"; "i") then "test" elif test("\\b(docs?|readme|comments?)\\b|docs/"; "i") then "docs" else "behaviour" end;
    def shown: limitcut | sub("^\\s*(\\[[^\\]]*\\]\\s*)*"; "") as $t
      | ($t | capture("(?<w>(?<p>[A-Za-z0-9_./-]+):(?<l>[0-9]{1,9}))")) as $m | ($m.p | repopath($c)) as $p
      | ($t | if startswith($m.w) then .[($m.w | length):] else . end | split("Proof:")[0] | gsub("\\s+"; " ") | sub("^ "; "")
        | (capture("^(?<s>.*?[.!?])(\\s|$)").s // sub(" $"; "")) | .[0:200]) as $s
      | {p: $p, line: "- \($p):\($m.l) \($s)"};
    def uniq: reduce .[] as $f ([]; if any(.[]; . == $f) then . else . + [$f] end);
    [inputs | fromjson? | objects | select(.step == "review" and (.card | type) == "string")
      | select((try (.time | fromdateiso8601) catch null) as $t | $t != null and $t >= $now - $days * 86400 and $t <= $now)
      | .time as $time
      | ((.judge | objects) // {}) as $j
      | (if ($j.accepted | type) == "array" then [$j.accepted[] | objects | .finding | strings]
         elif (.reused | type) == "string" then []
         else [$j.declined | arrays[] | objects | .finding | strings] as $no
           | [(.tail // .reason) | strings | splits("\n") | select(test("^\\s*\\[P[0-9]+\\]")) | select(. as $f | any($no[]; . == $f) | not)] end)[]
      | {time: $time, f: (try shown catch null)} | select(.f != null and (.f.p | IN($names[])))]
    | ([$own[] | try shown catch null | objects | .line] | uniq) as $o
    | ($o + (sort_by(.time) | reverse | map(.f.line) | uniq | map(select(. as $f | any($o[]; . == $f) | not)) | .[:$top])) as $found
    | ($dw | to_entries | map({n: (.key + 1), k: (.value | kind)})) as $dw
    | ([$dw[].k] | uniq) as $kinds
    | ([$head]
       + (if $dw == [] then [] else
           ["The review holds each line of the issue'"'"'s Done when (D1 is its first line) to the reviewer'"'"'s rule for its kind, as the review prompt words it:"]
           + [$kinds[] as $k | "- \([$dw[] | select(.k == $k) | "D\(.n)"] | join(", ")) (\($k)): \($rules[$k])"] end)) as $fixed
    | ($fixed | join("\n") | length) as $used
    | (if $own == [] then "Review findings accepted in the last \($days) days on the files this issue names, newest first:"
       else "This review'"'"'s findings first, then review findings accepted in the last \($days) days on the files this issue names, newest first:" end) as $fh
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
