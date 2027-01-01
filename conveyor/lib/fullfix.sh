# SPDX-License-Identifier: Apache-2.0
# Fix issue filing for a full test run's repeat failures (fullopen(), fullfix()). Sourced by lib/fulltest.sh after
# lib/areabatch.sh (for NAMEMATCHJQ, fullarea() and areabatch()).
FULL_FIX_LIMIT=5
# Open issues and open Tests page cards, including cards with no GitHub number.
# Drop released issues flagged as edited after release, held unreleased issues (except debug fixes filed by File this
# fix / testissue() in $TAFILED and not in handHeld, as relfixheld() in lib/relfixcards.sh keeps its own held issues),
# and unreleased outside-contributor or unqueued-collaborator issues. Released issues (including those held while a
# card's question or split stays open, which keep their release entry) are read by the body and title kept at
# release (relfixtexts() and reltitle(), lib/relfix.sh) using one control record snapshot for eligibility and text
# checks. Keep Tests page cards using the release reader's card state rules with the individual card id.
fullopen() {
  local cs ce c is ow=${PACKOWNERS:-[]} ta='{}' ns n t titles='{}'
  is=$(NOFAR=1 openissues number,title,body,authorAssociation) && c=$(ctl) || return 1
  [ ! -e "$TAFILED" ] || ta=$(jq -cs '[.[] | objects | select(.event == "filed" and (.issue | type) == "number" and (.file | type) == "string") | {key: (.issue | tostring), value: .file}] | from_entries' "$TAFILED") || return 1
  is=$(jq -ce --argjson ow "$ow" --argjson ta "$ta" --slurpfile c <(printf '%s' "$c") "$OPENEDBY$NAMEMATCHJQ"'
    def isdebugfix($ta):
      ($ta[.number | tostring]) as $f
      | $f != null
        and (.title | strings | startswith("Fix "))
        and (.body | strings | test("^A debug run of the case \"[^\n]+\" of " + ($f | esc) + " \\("));
    def helddebug($c; $ta): isdebugfix($ta) and (.number | IN(($c.handHeld // [])[]) | not);
    [.[] | ($c[0].released[.number | tostring] // null) as $r
      | select((($r | type) != "object" or $r.changed == null)
        and (($r != null)
          or (((.number | IN(($c[0].held // [])[]) | not) or helddebug($c[0]; $ta))
            and openedby($ow).role != "outside"
            and ((.number | IN(($c[0].startSeen // [])[])) or helddebug($c[0]; $ta) or (heldnew($ow; $c[0]) | not)))))]' <<<"$is") \
    && is=$(relfixtexts "$is" "$c") || return 1
  ns=$(jq -r --slurpfile c <(printf '%s' "$c") '.[] | ($c[0].released[.number | tostring] // null) as $r
    | select(($r | type) == "object" and ($r.sum | type) == "string" and $r.sum != "") | .number' <<<"$is") || return 1
  for n in $ns; do
    if t=$(reltitle "$n"); then
      titles=$(jq -c --arg k "$n" --arg t "$t" '.[$k] = $t' <<<"$titles") || return 1
    else
      titles=$(jq -c --arg k "$n" '.[$k] = null' <<<"$titles") || return 1
    fi
  done
  is=$(jq -c --slurpfile t <(printf '%s' "$titles") '$t[0] as $t | map((.number | tostring) as $k | if $t | has($k) | not then . elif $t[$k] == null then empty else .title = $t[$k] end)' <<<"$is") || return 1
  printf '%s\n' "$is"
  [ -e "$TESTACTS/cards.json" ] || return 0
  cs=$(stdb ask lines cards) && ce=$(endedrecs) || return 1
  jq -ce --slurpfile c <(printf '%s\n%s' "$ce" "$cs") "$RELFIXJQ"'
    [.cards[] as $t | select(([] | relfixlist(""; ""; $t.id; $c; [$t]; []))[0].state == "open") | $t]' "$TESTACTS/cards.json"
}
# The fix issues of a run's confirmed cases at <commit> (fulljudge()), from <file> (a JSON object a line: {case, line,
# runs, cause}). The cases are grouped by area (fullarea(), areabatch(): lib/areabatch.sh), and each AREA_BATCH cases of an area go to one issue titled
# "Full test suite fails: <n> cases in <area> at <sha12>", whose body gives each case's failure line, runs alone and
# cause, then a Done-when line for each. The issues $FULLTEST records for an area's cases (a case recorded with no area
# takes its file's area now) are asked of GitHub, newest filed first, past closed ones and those GitHub gives no state of (a
# deleted one): the first open one takes each batch of the area as a comment ("It fails again." and the batch's body),
# and no issue is filed for the area; when none is open and GitHub did not say of one, none is filed either. An issue's labels are the pack's type, its second priority and the area label of its
# first case's file (filearea(), lib/areas.sh). Prints [{case, area, issue, reused, why}], one a case.
fullfix() { # <commit> <file>
  local sha=$1 c f b a n x state out prio body r open hold; local -A at=()
  local count=0 left=0
  prio=$(jq -r '.[[1, length - 1] | min]' <<<"$PRIOS")
  while IFS= read -r c; do
    f=$(casefile "$(jq -r .case <<<"$c")"); [ -n "${at[k$f]+x}" ] || at[k$f]=$(fullarea "$sha" "$f")
    jq -c --arg a "${at[k$f]}" --arg l "$(filearea "" "$f" || :)" '. + {area: $a, label: $l}' <<<"$c"
  done < <(jq -c 'objects | select((.case | type) == "string")' "$2") > "$2.areas"
  if ! fullopen > "$2.open"; then
    jq -cs 'map({case, area, issue: null, reused: false, why: "Could not read the open issues or fix cards. No issue filed."})' "$2.areas"
    return
  fi
  # A new issue can be absent from the list. Check earlier filings by number, including cases added by comment.
  # Keep only issues that could cover a current case or take a comment for its area, ordered by newest filing (not reuse).
  local history=/dev/null
  [ ! -e "$FULLTEST" ] || history=$FULLTEST
  jq -rs --slurpfile now "$2.areas" --slurpfile o "$2.open" '
    ($now | INDEX(.case)) as $cases | ($now | INDEX(.area)) as $areas
    | [.[] | .cases[]? | select((.issue | type) == "number" and .covered != true)
       | select($cases[.case] or .area == null or $areas[.area])]
    | to_entries | group_by(.value.issue) | sort_by((map(select(.value.reused != true) | .key) | max) // .[0].key) | reverse | .[] | reverse | map(.value)
    | [.[0].area // "", .[0].issue, .[0].case, (.[0].issue | IN($o[0][].number)), (map(select(.why == null) | .case) | tojson)]
    | join("\u001f")' "$history" > "$2.history" || return 1
  local listed names
  local -A active=() unknown=()
  while IFS=$'\x1f' read -r x n c listed names; do
    [ -n "$x" ] || { f=$(casefile "$c"); [ -n "${at[k$f]+x}" ] || at[k$f]=$(fullarea "$sha" "$f"); x=${at[k$f]}; }
    state=OPEN
    [ "$listed" = true ] || state=$(gh_run --timeout 20 issue view "$n" --json state | jq -r .state) || state=''
    case $state in
      OPEN)
        active[$x]=${active[$x]:-$n}
        jq -c --argjson n "$n" --arg a "$x" '.[] | {case: ., issue: $n, area: $a}' <<<"$names" ;;
      CLOSED) ;;
      *) unknown[$x]=${unknown[$x]:-$n} ;;
    esac
  done < "$2.history" > "$2.past"
  jq -c --slurpfile past "$2.past" --slurpfile o "$2.open" "$NAMEMATCHJQ"'
    def hasexact($c):
      ($c | esc) as $e
      | test("(^|[^A-Za-z0-9._/-])" + $e + "\\r?(\\n|$)")
        or test("`" + $e + "`")
        or test("\"" + $e + "\"");
    def hascase($c):
      ($c | index(": ")) as $s
      | any(.title, .body | strings; hasexact($c))
        or ($s != null and (
          ($c[:$s]) as $f | ($c[$s + 2:]) as $k
          | any(.title | strings; hasname("Fix " + $k + " in " + $f))
            or any(.body | strings; hasname("case \"" + $k + "\" of " + $f))));
    .case as $c
    | (first($past[] | select(.case == $c)) //
       first($o[][] | select(hascase($c)) | {issue: .number, covered: true, card: .id}) // null) as $hit
    | if $hit then {case, area, reused: true, why: null} + $hit else . end' "$2.areas" > "$2.checked" || return 1
  jq -c 'select(.reused != true)' "$2.checked" > "$2.todo" || return 1
  jq -c 'select(.reused)' "$2.checked" > "$2.results" || return 1
  areabatch "$2.todo" > "$2.batches" || return 1
  while IFS= read -r b; do
    a=$(jq -r .area <<<"$b"); r=''
    body=$(jq -r --arg s "${sha:0:12}" '"The full test suite (the pack'\''s test.full) failed at \($s), and each case below fails alone too: the failure is in the code.\n\n"
      + ([.cases[] | "Case: \(.case)\nFailure: \(.line)\nRuns alone at \($s): \(.runs | join(", "))\nCause: \(.cause)"] | join("\n\n"))
      + "\n\n## Done when\n" + ([.cases[] | "- \(.case) passes on main, and the cause of its failure is fixed."] | join("\n"))' <<<"$b")
    open=${active[$a]:-}
    hold=${unknown[$a]:-}
    if [ -n "$open" ]; then
      if gh_write issue comment "$open" --body $'It fails again.\n\n'"$body" >/dev/null 2>&1; then r=$(jq -cn --argjson n "$open" '{issue: $n, reused: true, why: null}')
      else r=$(jq -cn --argjson n "$open" '{issue: $n, reused: true, why: "the comment could not be added to it"}'); fi
    elif [ -n "$hold" ]; then r=$(jq -cn --argjson n "$hold" '{issue: $n, reused: true, why: "GitHub did not say whether the open issue of its area is still open, so no second issue was filed"}')
    elif [ "$count" -ge "$FULL_FIX_LIMIT" ]; then
      left=$((left + 1))
      r=$(jq -cn --argjson k "$left" --arg limit "$FULL_FIX_LIMIT" '{issue: null, reused: false, leftOutBatch: $k, why: "The run reached its limit of \($limit) new issues."}')
    else
      count=$((count + 1))
      f=$(jq -r '.cases[0].label' <<<"$b")
      out=$(gh_write issue create --title "$(jq -r --arg s "${sha:0:12}" '"Full test suite fails: \(.cases | length) cases in \(.area) at \($s)" | .[0:200]' <<<"$b")" \
        --label "$TYPE" --label "$prio" ${f:+--label "$f"} --body "$body" 2>&1) \
        && n=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1) && n=${n##*/} && [ -n "$n" ] \
        && r=$(jq -cn --argjson n "$n" '{issue: $n, reused: false, why: null}') \
        || r=$(jq -cn --arg r "${out:0:300}" '{issue: null, reused: false, why: ("its issue could not be filed: " + $r)}')
    fi
    jq -c --argjson r "$r" '.cases[] | {case, area} + $r' <<<"$b"
  done < "$2.batches" >> "$2.results"
  jq -cs . "$2.results"
}
