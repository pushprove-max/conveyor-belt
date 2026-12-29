# SPDX-License-Identifier: Apache-2.0
# Read these at print time. Auto can change without a rebuild of the kept snapshot.
. "$HERE/lib/standing.sh" || exit 1
. "$HERE/lib/packread.sh" || exit 1

triage() {
  local mode standing reserved held rl today log count=0 logs=() filter=$1
  shift
  packget auto.standing standing auto.reserved reserved || { standing='[]'; reserved=null; }
  heldlist held || held=null
  mode=$(automode "$ST/auto/mode.json") || mode=null
  rl=$(rulingslog) || rl=''
  for log in "$rl" "$ST/auto/rulings.jsonl"; do
    [ ! -f "$log" ] || logs+=("$log")
  done
  printf -v today '%(%F)T' "${CONVEYOR_NOW:--1}"
  for log in "$ST/auto/$today"-*.md; do
    [ ! -f "$log" ] || count=$((count + $(autologged "$log")))
  done
  jq -c --argjson mode "$mode" --argjson standing "$standing" --argjson reserved "$reserved" \
    --argjson held "$held" --argjson count "$count" --arg today "$today" --arg stop "$USDSTOPAT" \
    --slurpfile rulings <(if [ "${#logs[@]}" -gt 0 ]; then
      jq -Rc 'fromjson? | objects | select(.void != true and (.source == "ask" or .source == "standing") and (.answer | type == "string"))
        | {id,utc,time,source,kind,question,answer,pick}' "${logs[@]}"
    fi) --slurpfile prior <(if [ -s "$RETRIED" ]; then
      grep -F '"blocked"' "$RETRIED" | jq -Rc 'fromjson? | objects | select(.step == "blocked") | {issue,card,reason}'
    fi) -f <(printf '%s' "$HELDIN$TRIAGE$filter"' | triage') "$@"
}

# Apply the guard after choosing the action so even an onMain or push item can be reserved.
TRIAGE='
def testblock: (.reason // "") | test("^(the )?(changed )?tests? (failed|blocked)|^test:"; "i");
def keywords: [strings | ascii_downcase | scan("[a-z0-9]{4,}") | select(IN("what","which","should","this","that","with","from","have","would","does","when","where","will","card") | not)] | unique;
def precedent($rows):
  (.question | keywords) as $words
  | [$rows[] | select(.source == "ask") | . as $row
     | [(.question | keywords)[] | select(IN($words[]))]
     | select(length >= 2 and length * 2 > ($words | length))
     | {score:length, row:$row}] | max_by(.score).row;
def choice($label;$action;$args): {label:$label,action:$action,args:$args};
# Match TEST_ISSUE_BODY in .claude/scripts/dashboard_server_control.py and keep lines printable for comment-retry.
def comment_body: gsub("\r\n?"; "\n") | gsub("\t"; " ") | gsub("[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]"; "") | .[0:2500];
def diagnose($group;$rows):
  . as $c
  | (.reason // .question // .sentence // .title // .cost // $group) as $why
  | ([.. | strings] | join("\n")) as $text
  | ($group == "asks" or $group == "decisions") as $ask
  | ($group == "blocked" and ((.reason // "") | startswith($stop) or test("(budget|dollar|usd|\\$[0-9.]+) cap";"i"))) as $cap
  | (if $ask then precedent($rows) else null end) as $match
  | (if $cap then "Budget cap raise"
     elif $ask then "Product design"
     elif $group == "engine" or .engine == true then "Engine"
     elif $group == "pipeline" or .pipeline == true then "Pipeline"
     elif $reserved == null or $held == null then "Check the project pack and owner profile"
     else ($text | heldnames($held) | first) end) as $guard
  | choice("Review";"review";[.card // .issue // $group]) as $review
  | (if $cap and .issue > 0 then
       ["The card reached its dollar limit.", choice("Retry with $30";"retry";[.issue,"--usd",30]), [$review]]
     elif $ask then
       ["The card needs a design decision.", choice("Answer";"answer";[.card // .id]), [$review]]
     elif $group == "blocked" and .push == true and .fix.state == "blocked" then
       [.reason, choice("Retry the fix";"retry";[.fix.card]), [choice("Start the fix over";"retry";[.fix.card,"--fresh"])]]
     elif $group == "blocked" and .push == true then
       ["Main has changes to push.", choice("Push now";"push-now";[]), [choice("Merge PR";"merge-pr";[])],true,
        {kind:"push-retry",label:"Retry a failed push once"}]
     elif $group == "blocked" and .onMain == true then
       ["The change is already on main.", choice("Shut";"shut";[.card] + (if .part then ["--done"] else [] end)), [$review],true,
        {kind:"shut-on-main",label:"Shut cards already on main"}]
     elif $group == "blocked" and testblock and
       (any($prior[]; testblock and (.card == $c.card or ($c.issue > 0 and .issue == $c.issue))) | not) then
       ["Tests blocked the card for the first time.", if .issue > 0 then choice("Comment and retry";"comment-retry";[.issue,(.reason | comment_body)])
         else choice("Retry";"retry";[.card]) end, [$review],true,{kind:"first-test-retry",label:"Retry the first test failure"}]
     elif $group == "heldCards" then
       [$why, choice("Release";"release";[.card]), [choice("Shut";"shut";[.card])]]
     elif $group == "shutDeps" and .direct == true then
       ["A dependency has a shut card.", choice("Remove dependency";"depends";["remove",.issue,.dependency]),
        [choice("Release";"release";[.dependency])]]
     else [$why,$review,[]] end) as $plan
  | {diag:$plan[0], ruling:$match, guardrail:$guard, safe:($guard == null and $plan[3] == true),
     recommended:($plan[1] + {why:($match.answer // $why)}), alternatives:$plan[2],
     alwaysRule:(if $guard == null then $plan[4] else null end)};
def triage:
  ($rulings | unique_by([.id,.utc,.question,.answer]) | sort_by(.utc)) as $rows
  | .autopilot = {on:($mode != null), scope:$mode.scope, standing:$standing, reserved:($reserved // []),
      handledToday:($count + ([$rows[] | select(.source == "standing" and .kind != "asked-fix"
        and ((.time // .utc // "") | startswith($today)))] | length)),
      recentRulings:($rows[-20:] | reverse)}
  | (.needsYou | objects) |= with_entries(.key as $group |
      (.value | if type == "array" then .[] else . end | objects) |= (.triage = diagnose($group;$rows)));
'
