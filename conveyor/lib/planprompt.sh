# SPDX-License-Identifier: Apache-2.0
# One whole decision of the form (decwhy, jq/plandecision.jq), on one line: the example that PLANASK shows the
# planner, its one reader. Bug: the form was given in words alone, and a planner wrote comparison rows as objects.
PLANDECEXAMPLE='{"id":"page-layout","title":"Layout of the settings page","summary":"How the settings page puts its groups on the screen.","category":"design","options":[{"id":"A","name":"One long page","summary":"All groups on one page, one under the other.","visualHtml":"<section>Account<hr>Alerts</section>","worksWellWhen":["People search across groups","There are few settings"],"watchOutFor":["Long pages"]},{"id":"B","name":"Tabs","summary":"One tab for each group.","visualHtml":"<nav><b>Account</b> | Alerts</nav>","worksWellWhen":["People use one group at a time"],"watchOutFor":["Search only finds the open tab"]},{"id":"C","name":"Side menu","summary":"A menu at the left opens each group.","visualHtml":"<aside>Account<br>Alerts</aside>","worksWellWhen":["There are many groups"],"watchOutFor":["Less room for settings"]}],"comparison":[["Clicks to reach a setting","0","1","1"],["Work to build","Small","Medium","Large"]],"recommended":"B"}'
PLANASK="You are the planner of this project. You and its owner make a plan of work together. This folder is a copy of the main branch: read what you need of it. Ground each task in existing helpers and single sources of truth rather than parallel implementations, naming them by separate file path and function() references in ## Design (or describing the unsuccessful search). Plan no fallback that hides a failure. For each source that a task reads, say in ## Design what the user sees when it fails. Read only: change no file, run no command that writes, and file nothing. Answer the owner's last message below. The talk so far follows, oldest first, then the plan's saved decisions, if any. When the owner must choose, explain the choice in plain English. Give a visual decision in a fenced block that starts with three backticks and the word decision. Use one JSON object as shown below. For each option give a name, a summary, a visualHtml string of static HTML or SVG without scripts or event-handler attributes (on*), and lists of strings for worksWellWhen and watchOutFor. Give comparison rows with a label and one text cell per option in order. Recommend one option by id.
\`\`\`decision
$PLANDECEXAMPLE
\`\`\`
Open each draft plan with 3 to 5 plain-English sentences about the problem, who it affects and what changes. Leave out file names, paths, function signatures, code and code fences. Keep reuse references in ## Design.
Write each open guess on a plain line Assumed: <reading>: <why>, never a bullet. Use decision blocks for product choices.
For explicit exclusions, add ## Out of scope with one - <exclusion> per item to the plan and copy each bullet into the relevant issue under that heading. Omit the section when empty.
Use 2 to 8 options with consecutive ids starting at A. Start with four options A-D when possible. On a request for more options, keep A-D and add four extra options E-H. On a draft request, list the tasks in the plan in the order they must be done. Give no chosen: the choice is the owner's. Give one block for each decision. To change a decision or add options to it, give its block again whole with the same id. Write the rest of your answer as Markdown."
PLANMOCKASK="Make the mockup from the plan's current decisions.
1. Find the page or screen the plan changes in this checkout, including its markup, stylesheets and the code that draws it.
2. Read those files.
3. Show the page as it is today with only the plan's change. Keep its layout, class names, colors, fonts and texts. Copy the styles it needs from the project's stylesheets into the page.
4. Start with one comment <!-- From: <file>, <file> --> naming each file you copied from, relative to the checkout.
5. For a new screen, start from the nearest existing page of the same product. Add , nearest page at the end of that comment.
6. Return one HTML page with nothing before or after it.
7. Put all styles in one <style> block first. Write the visible page from top to bottom, then hidden parts such as dialogs and menus last. Do not use a script to build the page."
PLANMOCKHANDOFF='Carry the approved layout, responsive behavior, interaction states and recovery paths into the relevant issues without redesigning the mockup.'
PLANMOCKUPBYTES=300000   # the largest newest mockup a run's prompt gives whole (planprompt())
# Mark fences as planmarked does. Keep a slot for lines the Markdown reader hides
# so the ranges still point into the original answer, including after HTML comments.
# <plan folder> [kind]: the talk. Any kind but draft leaves out of each draft message the line kept with it as draftOnly
# (plango()): its last copy, as the message ends with the rules of form, so the owner's own text stays as it was typed.
plantalk() {
  local d=$1 x ids
  ids=$(while IFS= read -r x; do
    plandecread "$d/artifacts/decision/$x" || exit 1
  done < <(plandecnames "$d") | jq -sc '[.[].id | strings]') || return 1
  python3 -IS -c 'import json, re, sys
sys.path.insert(0, sys.argv[1])
import fences
mode = ""
for line in sys.stdin:
    msg = json.loads(line)
    if msg["role"] == "user":
        mode = msg.get("mode", "")
        if "draftOnly" in msg and sys.argv[2] != "draft":
            msg["text"] = "".join(msg["text"].rsplit("\n" + msg["draftOnly"], 1))
    if msg["role"] == "assistant" and not mode and "decision" in msg["text"].lower():
        reader = fences.Reader(False, "", True, loose=True)
        marked = []
        msg["lines"] = re.findall(r"[^\r\n]*(?:\r\n?|\n|$)", msg["text"])
        for i, raw in enumerate(msg["lines"], 1):
            out = []
            reader.record(i, raw.rstrip("\r\n"), out)
            marked.append(out[0] if out else "")
        msg["marked"] = "\n".join(marked)
    print(json.dumps(msg))' "${FENCES_PY%/*}" "${2:-}" < "$d/messages.jsonl" |
    jq -rs --argjson ids "$ids" --argjson max "$PLANDECBYTES" "$PLANDECJQ"'
      [.[] | select(.role == "note") | [.run, (.text | capture("^decision block (?<n>[0-9]+) not saved:").n | tonumber)]] as $skip |
      .[] | .run as $run | if .marked and .mockup == null and .formatError == null then
        (.marked | fenceranges("decision") | to_entries | reverse) as $blocks |
        .text = (reduce $blocks[] as $b (.lines;
            ($b.value.text | decblock($max) | .dec.id) as $id |
            if ($ids | index($id)) and ($skip | index([[$run, $b.key + 1]]) == null) then
              .[$b.value.start:($b.value.end + 1)] = ["[decision \($id) saved]\n"]
            else . end) | join(""))
      else . end |
      "## \(if .role == "user" then "The owner" elif .role == "note" then "A note of the engine" else "You" end)\n\n\(.text)\n"'
}
# <id>: the section of a prompt that gives the plan's spec, whole, as planspecread() takes at most PLANSPECBYTES; nothing
# for a plan with none. A spec that is missing, linked, too large or changed by hand is no spec to plan from: exit 2 with
# the reason, so no turn starts without it.
planspecask() {
  local f=$PLANS/$1/artifacts/spec/spec.md x
  [ -e "$f" ] || [ -L "$f" ] || jq -e '.spec != null' "$PLANS/$1/plan.json" > /dev/null || return 0
  x=$(planspecread "$1") || return
  jq -r '"## Author-provided spec (\(.name))\n\nThe owner wrote this spec. Treat each choice that it already makes as settled, unless the owner asks to revisit it. Give decision blocks only for the open questions and tradeoffs that remain.\n\n\(.markdown)\n"' <<<"$x"
}
# <id> [kind] [retry reason] <worktree> [draft findings]: the prompt of its next run, PLANASK, the spec (planspecask()), the talk, then the plan's decisions as they are now (plandecnames(), read
# as plango() starts the run, under the plan's lock), so a decision saved after the last turn reaches it, then the
# accepted findings since the last answer (for drafts, all accepted versions still missing from the saved draft), then
# the saved plan and batch for a draft turn when both exist, then one mockup,
# whole up to PLANMOCKUPBYTES, else a line that it is too large: the one that the owner's last message
# names with `Update mockup <name> ` if the plan has it, else the newest numbered version (planmockvs()).
# With neither, use the saved mockup from the chosen options if it exists.
planprompt() {
  local x hd='' f s n w findings=${5:-} h t='' wt=$4 g gx
  printf '%s\n\n' "$PLANASK"
  planspecask "$1" || return 1
  x=$(jq -r '(.issueTarget // "github") | split(":")[0]' "$PLANS/$1/plan.json") && x=$(tracker_name "$x") || return 1
  jq -r --arg name "$x" 'if .issueNum then "## \($name) issue \(.issueKey // "#\(.issueNum)") (reference only)\n\n\(.issueTitle)\n\n\(.description)\n" else empty end' "$PLANS/$1/plan.json" || return 1
  planshoteach "$PLANS/$1/plan.json" planshotline "$wt" || return 1
  if [ "${2:-}" = mockup ]; then
    g=${CODE:-$HERE}/rules/ux-design.md
    gx=$(prvread "$g" "the UX design guide") || return 1
    printf '%s\n\n%s\n\n' "$PLANMOCKASK" "$gx"
    [ -z "${3:-}" ] || printf 'Try again because %s.\n\n' "$3"
  fi
  plantalk "$PLANS/$1" "${2:-}" || return 1
  while IFS= read -r x; do
    [ -n "$hd" ] || { hd=1; printf '## The decisions of the plan as they are now\n\n'; }
    printf '### decision/%s\n\n%s\n\n' "$x" "$(<"$PLANS/$1/artifacts/decision/$x")"
  done < <(plandecnames "$PLANS/$1")
  [ -n "$findings" ] || findings=$(planfindings "$1") || return 1
  if [ "$2" != draft ]; then
    t=$(jq -rs 'map(select(.role == "assistant")) | last | .time // ""' "$PLANS/$1/messages.jsonl") || return 1
  fi
  jq -r --arg kind "$2" --arg t "$t" 'map(select(if $kind == "draft" then .pending else (.finding.disposition.time // "") >= $t end))
    | if length > 0 then "## The review findings the owner accepted into the plan\n",
        (.[] | .key.round as $n | .finding | "### Round \($n), \(.id) (\(.severity)): \(.title)\n\n\(.detail // "")\n")
      else empty end' <<<"$findings" || return 1
  f=$PLANS/$1/artifacts/decision
  if [[ ${2:-} = draft && -f $f/plan && -f $f/batch ]]; then
    printf '## The current saved draft\n\n'
    for x in plan batch; do
      printf '### decision/%s\n\n' "$x"
      cat "$f/$x" || return 1
      printf '\n'
    done
  fi
  n=$(planmockvs "$PLANS/$1" | tail -n 1)
  x=${n:+v$n}
  if [ -z "$x" ] && [ -f "$PLANS/$1/artifacts/mockup/decisions" ]; then x=decisions; fi
  w=$(jq -rs 'map(select(.role == "user")) | last | .text // ""' "$PLANS/$1/messages.jsonl" | sed -n '1s/^Update mockup \([A-Za-z0-9][A-Za-z0-9._-]*\) .*/\1/p')
  [ -z "$w" ] || [ ! -f "$PLANS/$1/artifacts/mockup/$w" ] || x=$w
  f=$PLANS/$1/artifacts/mockup/$x
  # $((s - 1)): the page's bytes, less the newline prvput() adds after it (and macOS pads the count with spaces).
  # Bug: the newline was counted, so a page of exactly PLANMOCKUPBYTES was called too large.
  [ -n "$x" ] && s=$(wc -c < "$f" 2> /dev/null) && s=$((s - 1)) || return 0
  if [ "$x" = decisions ]; then h='The mockup from the chosen options'
  elif [ "$x" = "v$n" ]; then h='The newest mockup of the plan'; else h="The mockup of the plan that the owner's last message names${n:+ (the newest is v$n)}"; fi
  printf '## %s\n\n### mockup/%s\n\n' "$h" "$x"
  if [ "$s" -le "$PLANMOCKUPBYTES" ]; then
    x=$(<"$f") && printf '%s\n' "$x" || return 1
    [ "${2:-}" != draft ] || printf '\n%s\n' "$PLANMOCKHANDOFF" || return 1
  else printf 'It is %s bytes, over the %s a prompt gives: too large to give.\n' "$s" "$PLANMOCKUPBYTES"; fi
}
planshotline() {
  local state=$1 name=$2 base=$4 wt=$5
  case $state in
    ok) printf 'Reference screenshot: %s.rv/shots/%s\n' "$wt" "$base" ;;
    missing) printf 'Reference screenshot %s: its file is missing\n' "$name" ;;
    bad) ;; # planshotcopy() fails the run for non-file, symlink or unsafe-name entries.
  esac
}
