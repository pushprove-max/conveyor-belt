# SPDX-License-Identifier: Apache-2.0
# <id> [list]: read accepted findings from all rounds. A reopened finding keeps its id but gets a new decided count.
planfindings() {
  local r k f
  local -a files=()
  r=$(prvlast "$1") || return 1
  for ((k = 1; k <= r; k++)); do
    f=$PLANS/$1/reviews/$k/round.json
    [ ! -f "$f" ] || files+=("$f")
  done
  jq -nc --arg mode "${2:-}" 'def version: [.round, .findingId, .decidedVersion] | tojson;
    input as $plan
    | INDEX($plan.incorporatedFindings[]?; version) as $saved
    | [inputs | .round as $round | .findings[]? | select(.disposition.state == "accept")
       | {round: $round, findingId: .id, decidedVersion: (.decided // 0)} as $key
       | {key: $key, finding: ., pending: ($saved[$key | version] == null)}] as $accepted
    | if $mode == "list" then ($accepted | map(select(.pending) | .key)) as $pending
        | $plan + {unappliedFindings: $pending, unappliedCount: ($pending | length)}
      else $accepted end' "$PLANS/$1/plan.json" "${files[@]}"
}

PLANPLACE='def place($items):
  (.body | gsub("[\u0009-\u000d ]+"; " ")) as $body
  | (reduce $items[] as $t ([];
      if ($body | contains($t)) or index($t) then . else . + [$t] end)) as $add
  | if $add == [] then . else
      ($add | map("- " + .) | join("\n")) as $bullets
      | "(?:^|\n) {0,3}##[ \t]+From the plan[ \t]*\r?(?=\n|$)" as $heading
      | .body |= (if test($heading) then
          sub("(?<section>" + $heading + "(?:\n- [^\n]*)*)"; "\(.section)\n\($bullets)")
        else . + "\n\n## From the plan\n" + $bullets end)
    end;'

# <id> <run> <answer> <usd of the run, JSON>: a draft turn's answer saved as the plan and its batch: its one plan block (fenceblocks,
# jq/plandecision.jq, of the answer as planmarked() marks it) as decision/plan, and {plan: "plan", mockup: the mockup
# name the turn was given (the record's draftFrom, plango()) or null, issues: its one issues block} as
# decision/batch, but only when the filing's reader takes it (pfbatch(), commands/plan-file.sh); then draftOf (draftFrom's
# of, the artifacts as the turn started) in the record and the answer in the talk, with that usd. Its decision blocks and any page are
# not saved. Exit 3 gives planfinish the format error to keep with the answer. Exit 4 leaves the turn
# unanswered for resume (missing draftFrom or a batch the reader refuses). The caller holds the plan's lock.
plandraftsave() {
  local d=$PLANS/$1 m x v o b p why rc rep='' qn=0 cn=0 rn=''
  m=$(planmarked "$3") || return 1
  o=$(jq -r '.draftFrom.of // ""' "$d/plan.json") && v=$(jq -r '.draftFrom.mockup // ""' "$d/plan.json") || return 1
  [ -n "$o" ] || { echo "the record of plan $1 has no draftFrom: what the draft was given is not known"; return 4; }
  x=$(jq -nc --rawfile answer /dev/stdin --arg v "$v" "$PLANDECJQ"'def one($w): fenceblocks($w) | if length == 0 then {why: "the answer has no \($w) block"}
      elif length > 1 then {why: "the answer has \(length) \($w) blocks, not one"}
      elif .[0] == null then {why: "its \($w) block has no closing line of three backticks"} else {t: .[0]} end;
    $answer | one("plan") as $p | one("issues") as $i
    | if $p.why != null then $p elif $i.why != null then $i elif ($p.t | test("\\S") | not) then {why: "its plan block is empty"}
      else (try {v: ($i.t | fromjson)} catch null) as $j
        | if $j == null then {plan: $p.t, repair: $i.t}
          else {plan: $p.t, batch: {plan: "plan", mockup: (if $v == "" then null else $v end), issues: $j.v}} end end' <<<"$m") \
    && why=$(jq -r '.why // empty' <<<"$x") || return 1
  [ -z "$why" ] || { printf '%s\n' "$why"; return 3; }
  if jq -e 'has("repair")' <<<"$x" > /dev/null; then
    rc=0
    rep=$(set -o pipefail; jq -j '.repair' <<<"$x" | python3 -I -S "${FENCES_PY%/*}/planrepair.py") || rc=$?
    if [ "$rc" = 3 ]; then printf '%s\n' "$rep"; return 3; fi
    [ "$rc" = 0 ] || return 1
    qn=$(jq -r '.quotes' <<<"$rep") && cn=$(jq -r '.controls' <<<"$rep") || return 1
    if [ "$qn" -eq 1 ]; then rn='1 quote mark repaired'
    elif [ "$qn" -gt 1 ]; then rn="$qn quote marks repaired"
    elif [ "$cn" -eq 1 ]; then rn='1 line break or tab repaired'
    elif [ "$cn" -gt 1 ]; then rn="$cn line breaks or tabs repaired"
    fi
    b=$(jq -c --arg v "$v" '{plan: "plan", mockup: (if $v == "" then null else $v end), issues: .issues}' <<<"$rep") || return 1
  else
    b=$(jq -c .batch <<<"$x") || return 1
  fi
  p=$(jq -r .plan <<<"$x") || return 1
  local rows placed faults='[]'
  if jq -e '.issues | type == "array" and any(.[] | objects; has("planItems"))' <<<"$b" >/dev/null; then
    # On a fence refusal, leave placement to the editor. The filing check reports the fence.
    rc=0
    rows=$(plandraftitems "$p") || rc=$?
    if [ "$rc" = 2 ]; then
      b=$(jq -c 'del(.issues[] | objects | .planItems)' <<<"$b") || return 1
    else
      [ "$rc" = 0 ] || return 1
      placed=$(jq -c --rawfile rows <(printf '%s' "$rows") "$PLANPLACE"'
      [$rows | split("\n")[] | split("\t") | select(.[0] == "I") | .[2]] as $items
      | reduce (.issues | to_entries[] | select(.value | objects | has("planItems") and (.body | type == "string"))) as $entry
          ({batch: ., faults: []};
           $entry.value.planItems as $numbers
           | [$numbers | arrays | .[] | numbers | select(floor == . and . >= 1 and . <= ($items | length))] as $valid
           | if ($numbers | type) != "array" or ($numbers | length) != ($valid | length) then
               .faults += [{kind:"planItems", issue:($entry.key + 1), line:null,
                 text:"The planner gave invalid item numbers. Check this issue against the plan and save the draft."}]
             else . end
           | .batch.issues[$entry.key] |= (del(.planItems) | place([$valid | unique[] | $items[. - 1]])))' <<<"$b") || return 1
      b=$(jq -c .batch <<<"$placed") && faults=$(jq -c .faults <<<"$placed") || return 1
    fi
  fi
  b=$(pfbatch <(printf '%s\n' "$b")) || b=''
  [ -n "$b" ] || { printf 'the batch of the draft is not %s\n' "$PFBATCHFORM"; return 4; }
  [[ ${5:-} != preview ]] || return 0
  why=$(pfdraftcheck "$1" "$p" "$b") || return 1
  prvput "$1" decision plan "$p" > /dev/null && prvput "$1" decision batch "$b" > /dev/null \
    && plansave "$1" '(. + {draftOf: $h, draftPoints: ($faults + $points[0])}) | del(.batchStale) | if $rn == "" then del(.draftRepair) else .draftRepair = $rn end' \
      --argjson faults "$faults" \
      --slurpfile points <(printf '%s' "$why") --arg h "$o" --arg rn "$rn" \
    && planline "$2" assistant "$3" "{\"usd\": $4}" >> "$d/messages.jsonl" \
    && { [ -z "$rn" ] || plandecnote "$1" "$2" "$rn" info; }
}
# A list preview stops before writing. Recovery repeats the checks under the plan lock.
planrecover() {
  local d=$PLANS/$1 n cli a why rc end=null usd=null file written ended=''
  n=$(jq -r --arg filing "$PLANFILINGFAIL" 'select(.state == "failed" and .run == .draftRun and
    (.reason | startswith($filing))) | .run' "$d/plan.json") || return 1
  [[ $n =~ ^[1-9][0-9]*$ ]] || { plandie "Plan $1 has no failed filing check to recover."; return; }
  if [ -e "$d/events.jsonl" ]; then
    end=$(jq -nc --argjson n "$n" 'first(inputs | select(.run == $n and .kind == "end")
      | if .state == "failed" then . else error("The draft run did not fail.") end)' "$d/events.jsonl") || return 1
    [ -n "$end" ] || { plandie "The event log has no end for run $n."; return; }
    usd=$(jq -c .usd <<<"$end") || return 1
  fi
  for file in "$d"/artifacts/decision/{plan,batch}; do
    [ -e "$file" ] || continue
    if [ -z "$ended" ]; then
      ended=$(jq -er '.time | fromdateiso8601' <<<"$end") || { plandie "Cannot read the end time of run $n."; return; }
    fi
    written=$(p_mtimens "$file")
    # The end event has whole seconds. A write in that second could be a later edit.
    [[ $written =~ ^[0-9]+$ ]] || { plandie "Cannot read the save time of the ${file##*/}."; return; }
    if (( written / 1000000000 >= ended )); then
      plandie "The saved ${file##*/} is as new as the end of run $n or newer. Recovery would replace it."
      return
    fi
  done
  if [ -e "$d/runs/$n.out" ]; then
    cli=$(jq -r .cli "$d/plan.json") && a=$(plananswer "$cli" "$d/runs/$n.out") || return 1
  else
    echo "Run $n has no output file. Reading its answer from events.jsonl." >&2
    a=$(jq -j --argjson n "$n" 'select(.run == $n and .kind == "text") | .text' "$d/events.jsonl") || return 1
  fi
  [[ $a == *[![:space:]]* ]] || { plandie "The log of run $n has no answer."; return; }
  why=$(plandraftsave "$1" "$n" "$a" "$usd" "${2:-}") || {
    rc=$?
    if [ "$rc" = 1 ]; then plandie "$PLANNOSAVE" 1; else plandie "$why"; fi
    return
  }
  [[ ${2:-} != preview ]] || return 0
  plansave "$1" '.state = "done" | .reason = null | .incorporatedFindings = .draftFrom.acceptedFindings'
}
# <id> [manifest]: the sha256 of the manifest of its artifacts (prvmanifest(), lib/planreview.sh) but decision/batch and
# decision/plan, the two a draft writes: the state of the decisions, mockups and specs a batch was drafted from (draftOf).
plandraftof() {
  local m=${2-}
  if [ $# -eq 1 ]; then m=$(prvmanifest "$PLANS/$1/artifacts") || return 1; fi
  m=$(jq -c 'map(select(.artifact | IN("decision/batch", "decision/plan") | not))' <<<"$m") && p_sha256 <<<"$m"
}
# <id> [manifest]: batchFresh of `plan list`, true when the plan has a decision batch drafted from its decisions, mockups
# and specs as they are now (its draftOf is plandraftof() now), or one stored by hand (plan artifact) with no draftOf; false
# with no batch, one saved before the last spec change (batchStale, planspecstore(): the old spec put back does not make it
# fresh), or one drafted from others (a pick, a decision, a mockup or a spec saved since its draft turn started, while it
# ran too: draftOf is the hash from that start, plango()). `plan review` needs it true (prvfreeze()).
planbatchfresh() {
  local o x
  [ -f "${planlistroot:-$PLANS/$1/artifacts}/decision/batch" ] || { echo false; return 0; }
  o=$(jq -r 'if .batchStale then "stale" else .draftOf // empty end' "$PLANS/$1/plan.json") || return 1
  [ -n "$o" ] || { echo true; return 0; }
  [ "$o" != stale ] || { echo false; return 0; }
  x=$(plandraftof "$@") || return 1
  if [ "$x" = "$o" ]; then echo true; else echo false; fi
}
