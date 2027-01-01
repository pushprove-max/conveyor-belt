# SPDX-License-Identifier: Apache-2.0
# Keep the revision locked through the edit and use the repository recorded at start.
planupdateissue() {
  local d=$PLANS/$1 a=$PLANS/$1/artifacts/decision n repo target key decisions body TRACKERTARGET=''
  planidle "$1" || return
  target=$(jq -r '.issueTarget // empty' "$d/plan.json") && key=$(jq -r '.issueKey // empty' "$d/plan.json") || return 1
  n=$(jq -er '.issueNum | numbers' "$d/plan.json") && [[ $n =~ ^[1-9][0-9]{0,9}$ ]] && { [ -n "$target" ] ||
    { repo=$(jq -er '.issueRepo | strings' "$d/plan.json") && [[ $repo =~ ^[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+$ ]]; }; } ||
    { plandie "Start a plan with --issue <number> to link an issue."; return; }
  tracker_same "$target" "The issue of plan $1 is" || return
  TRACKERTARGET=${target:-github}
  [[ -f $a/plan && ! -L $a/plan ]] && { [ ! -e "$a/batch" ] || [ "$(planbatchfresh "$1")" = true ]; } ||
    { plandie "Run plan draft $1 to save the current plan before you update the issue."; return; }
  decisions=$(plandecisions "$1") || return 1
  body=$(jq -er --rawfile md "$a/plan" '
    select($md | test("\\S"))
    | [.decisions[] | select(.chosen) | . as $d | .options[] | select(.id == $d.chosen)
       | "- \($d.title): \(.name)"]
    | if length > 0 then "## Settled decisions\n\n" + join("\n") + "\n\n" + $md else $md end' <<<"$decisions") ||
    { plandie "Run plan draft $1 to save the plan Markdown."; return; }
  if [ -z "$target" ]; then GH_REPO=${repo#github.com/} gh_write issue edit "$n" --body-file - <<<"$body"; return; fi
  jq -Rsc --arg k "$key" '{number: $k, body: rtrimstr("\n")}' <<<"$body" | TRACKER_TIMEOUT=60 tracker_ask '' "update of $key" tracker_write edit_issue - > /dev/null
}

# Bound and decode before locking. jq alone replaces invalid UTF-8 with U+FFFD.
planedit() {
  local input
  [[ $2 = --rev && $3 =~ ^(0|[1-9][0-9]{0,8})$ ]] || { plandie "Give --rev and the current planRev."; return; }
  if [ "$#" = 5 ]; then
    [[ $4 =~ ^[1-9][0-9]*$ && $5 =~ ^([1-9][0-9]?|leave|remove|note)$ ]] ||
      { plandie "Give a plan line and an issue number, leave, remove or note."; return; }
    planlocked "$1" planat "$1" "$3" planeditsave "$1" "$3" "$4" "$5"
    return
  fi
  [[ $4 = - ]] || { plandie "Use plan edit $1 --rev <planRev> -."; return; }
  input=$(plandraftinput) || return 2
  planlocked "$1" planat "$1" "$3" planeditsave "$1" "$3" "$input"
}

plandraftinput() {
  python3 -c '
import json, sys
limit = 16 << 20
data = sys.stdin.buffer.read(limit + 1)
if len(data) > limit:
    sys.exit("The draft exceeds 16 MiB.")
def unique(pairs):
    if len(dict(pairs)) != len(pairs):
        sys.exit("Remove duplicate fields from the draft.")
    return dict(pairs)
try:
    value = json.loads(data.decode("utf-8"), object_pairs_hook=unique)
    sys.stdout.buffer.write(json.dumps(value, ensure_ascii=False, allow_nan=False).encode("utf-8"))
except (ValueError, RecursionError):
    sys.exit(sys.argv[1])
' "${1:-Give the draft as one UTF-8 JSON object.}"
}

planeditable() {
  local d=$PLANS/$1 a=$PLANS/$1/artifacts/decision b
  [[ ! -e $d/filing && ! -L $d/filing && -f $a/plan && ! -L $a/plan && -f $a/batch && ! -L $a/batch ]] &&
    [ "$(planbatchfresh "$1")" = true ] || { plandie "Edit a current draft before filing. Run plan list to check the plan."; return; }
  b=$(pfbatch "$a/batch") && [ -n "$b" ] || { plandie "Run plan draft $1 to make a readable batch."; return; }
  printf '%s\n' "$b"
}

# Only a full draft save can confirm the original item numbers.
PLANREPAIRPOINTS='def repairpoints: .draftPoints | map(select(.kind != "planItems"));'

# Use raw issue bodies. The Board preview includes text added for filing.
planrepairinput() {
  local b input
  planidle "$1" || return
  b=$(planeditable "$1") || return
  input=$(jq -ce --slurpfile record "$PLANS/$1/plan.json" "$PLANREPAIRPOINTS"'
    ($record[0] | repairpoints) as $points
    | select(.plan == "plan" and ($points | type == "array" and all(.kind != "unreadable")))
    | {draftPoints:$points, issues:[.issues | to_entries[] | (.key + 1) as $at
        | select(any($points[]; .issue == $at)) | {at:$at} + .value]}
    | select(.issues | length > 0)' <<<"$b") ||
    { plandie "Repair needs an issue with a point the planner can fix. Check invalid item numbers and save the draft with plan edit."; return; }
  if [ -n "$2" ]; then
    jq -es 'length == 2 and .[0] == .[1]' <<<"$input $2" >/dev/null ||
      { plandie "The repair request differs from the saved draft. Refresh the plan."; return; }
  fi
  printf '%s\n' "$input"
}

PLANEDITFIELD='def field: type == "string" and test("\\S") and (test("\u0000") | not) and utf8bytelength <= $max;'

planrepairapply() {
  local d=$PLANS/$1 a=$PLANS/$1/artifacts/decision b changes edit rev
  rev=$(jq -er 'select(.repairRev == .planRev) | .planRev' "$d/plan.json") ||
    { plandie "The draft changed during repair. Check plan list."; return; }
  b=$(planeditable "$1") || return
  local marked error="Give the changed issues as one JSON array."
  marked=$(planmarked "$2") || return 1
  changes=$(jq -ner --rawfile answer /dev/stdin "$PLANDECJQ"'
    $answer |
    fenceblocks("(?:json|issues)?") as $blocks
    | if ($blocks | length) == 1 then $blocks[0]
      elif $blocks == [] and (contains("\u0002") | not) then
        capture("\\A[^{}\\[\\]]*(?<array>\\[.*\\])[^{}\\[\\]]*\\z"; "m").array
      else empty end' <<<"$marked") || { plandie "$error"; return; }
  changes=$(plandraftinput "$error" <<<"$changes") || return 2
  edit=$(jq -ce --argjson max "$PFARGMAX" --arg id "$1" --argjson rev "$rev" --rawfile md "$a/plan" \
    --slurpfile record "$d/plan.json" --slurpfile old <(printf '%s' "$b") "$PLANEDITFIELD $PLANREPAIRPOINTS"'
    ($record[0] | repairpoints) as $points
    | select(type == "array" and length > 0 and length == (unique_by(.at) | length)
      and all(.[]; keys == ["at","body","title"] and (.body | field) and (.title | field)
        and (.at | type == "number" and floor == . and . >= 1 and . <= ($old[0].issues | length))
        and (.at as $at | any($points[]; .issue == $at))))
    | reduce .[] as $row ($old[0]; .issues[$row.at - 1] = ($row | del(.at)))
    | {id:$id, target:($rev + 1), markdown:$md, batch:.}' <<<"$changes") ||
    { plandie "Give changed issues only, each with its original number, title and body."; return; }
  planeditstore "$1" "$rev"
}

planeditsave() (
  local d=$PLANS/$1 a=$PLANS/$1/artifacts/decision b edit input=$3 mode=full
  planidle "$1" || return
  b=$(planeditable "$1") || return
  if [ "$#" = 4 ]; then
    mode=choice
    local rows
    rows=$(plandraftitems "$(<"$a/plan")") || { plandie "Could not read the plan items."; return; }
    input=$(jq -ce --rawfile md "$a/plan" --slurpfile record "$d/plan.json" --rawfile rows <(printf '%s' "$rows") \
      --argjson line "$3" --arg action "$4" "$PLANPLACE"'
      ($record[0].draftPoints[] | select(.line == $line and (.kind | IN("planItem","notFiled")))) as $point
      | ($rows | split("\n")[] | split("\t") | select(.[1] == ($line | tostring))) as $row
      | $row[2] as $text | {markdown: $md, issues}
      | if $point.kind == "planItem" and $row[0] == "I" then
          if $action == "leave" then .markdown += ("\n## Not filed\n- " + $text + "\n")
          else ($action | tonumber) as $n | select($n <= (.issues | length)) | .issues[$n-1] |= place([$text]) end
        elif $row[0] == "N" and ($action | IN("remove","note")) then
          .markdown |= (split("\n")
            | (first(range($line; length) as $i
                | select(.[$i] | test("^[ \\t]+\\S") == false or test("^[ \\t]+(([-*+]|[0-9]+\\.|#+)\\s|```|~~~)"))
                | $i) // length) as $end
            | (if $action == "note" then
                 ["Note: " + ([$text, (.[$line:$end][] | gsub("^\\s+|\\s+$"; ""))] | join(" ")), ""]
               else [] end) + .[:$line-1] + .[$end:] | join("\n"))
        else empty end' <<<"$b") || { plandie "Check the choice and the open point at plan line $3."; return; }
  fi
  edit=$(jq -ce --argjson max "$PFARGMAX" --arg id "$1" --argjson rev "$2" --slurpfile old <(printf '%s' "$b") "$PLANEDITFIELD"'
    select(keys == ["issues","markdown"] and (.markdown | field) and $old[0].plan == "plan"
      and (.issues | type == "array" and length == ($old[0].issues | length)
        and all(.[]; keys == ["body","title"] and (.title | field) and (.body | field))))
    | {id: $id, target: ($rev + 1), markdown, batch: ($old[0] + {issues})}' <<<"$input") ||
    { plandie "Keep the issue count. Give Markdown and each title and body nonblank text without NUL, up to $PFARGMAX bytes each."; return; }
  planeditstore "$1" "$2" "$mode"
)

# Both an edit and a repair hold the locks and supply the checked edit, d and a.
planeditstore() {
  local b md why digest tmp
  b=$(pfbatch <(jq -c .batch <<<"$edit")) && [ -n "$b" ] || { plandie "The batch must be $PFBATCHFORM."; return; }
  md=$(jq -j '.markdown, "."' <<<"$edit") || return 1
  local check=pfrecheck
  if [ "${3:-}" = full ]; then check=pfdraftcheck; fi
  why=$("$check" "$1" "${md%.}" "$b") || { plandie "Could not check the draft."; return; }
  edit=$(jq -c --slurpfile points <(printf '%s' "$why") '.draftPoints = $points[0]' <<<"$edit") || return 1
  if jq -e --rawfile md "$a/plan" --slurpfile old "$a/batch" '.markdown == $md and .batch == $old[0]' <<<"$edit" >/dev/null; then
    planwrite "$1" '.draftPoints = $points[0]' --slurpfile points <(printf '%s' "$why") || return 1
    echo "Draft unchanged · rev $2"
    return 0
  fi
  digest=$(p_sha256 <<<"$edit") && tmp=$(mktemp "$d/.edit.XXXXXX") || return 1
  printf '%s\n%s\n' "$digest" "$edit" > "$tmp" && mv -f "$tmp" "$d/.edit.pending" || { rm -f "$tmp"; return 1; }
  planeditfinish "$1" && echo "Draft saved · rev $(( $2 + 1 ))"
}

# Only under both exclusive locks. Replay the same target even after plan.json was replaced.
planeditfinish() {
  local d=$PLANS/$1 f=$PLANS/$1/.edit.pending a=$PLANS/$1/artifacts/decision digest edit target tmp key
  [[ -e $f || -L $f ]] || return 0
  [[ -f $f && ! -L $f && ! -L $d && ! -L $d/artifacts && ! -L $a && ! -e $d/filing && ! -L $d/filing ]] &&
    { IFS= read -r digest && IFS= read -r edit && ! IFS= read -r key && [ -z "$key" ]; } < "$f" &&
    [[ $digest =~ ^[a-f0-9]{64}$ && $(p_sha256 <<<"$edit") = "$digest" ]] &&
    target=$(jq -er --arg id "$1" --slurpfile p "$d/plan.json" --slurpfile old "$a/batch" "$PFOK"'
      select(.id == $id and (.batch | batchok) and .batch.plan == "plan" and (.markdown | type == "string") and (.draftPoints | type == "array")
        and (.batch.issues | length) == ($old[0].issues | length) and .batch.mockup == $old[0].mockup
        and (.target == $p[0].planRev or .target == $p[0].planRev + 1)) | .target' <<<"$edit") ||
    { plandie "Plan $1 has a damaged pending edit. Restore the plan from backup." 1; return; }
  for key in plan batch; do
    [[ -f $a/$key && ! -L $a/$key ]] || { plandie "Restore the missing or damaged $key of plan $1." 1; return; }
    tmp=$(mktemp "$a/.$key.XXXXXX") || return 1
    jq -cj --arg k "$key" 'if $k == "plan" then .markdown else .batch, "\n" end' <<<"$edit" > "$tmp" &&
      mv -f "$tmp" "$a/$key" || { rm -f "$tmp"; return 1; }
  done
  prvstale "$1" "The draft changed at revision $target." &&
    planwrite "$1" 'del(.draftRepair) | .draftPoints = $edit[0].draftPoints | .planRev = $rev | .updated = $now' \
      --slurpfile edit <(printf '%s' "$edit") --argjson rev "$target" --arg now "$(clock)" && rm -f "$f"
}
