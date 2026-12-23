# SPDX-License-Identifier: Apache-2.0
# One whole decision of the form (decwhy, jq/plandecision.jq), on one line: the example that PLANASK shows the
# planner, its one reader. Bug: the form was given in words alone, and a planner wrote comparison rows as objects.
PLANDECEXAMPLE='{"id":"page-layout","title":"Layout of the settings page","summary":"How the settings page puts its groups on the screen.","category":"design","options":[{"id":"A","name":"One long page","summary":"All groups on one page, one under the other.","visualHtml":"<section>Account<hr>Alerts</section>","worksWellWhen":["People search across groups","There are few settings"],"watchOutFor":["Long pages"]},{"id":"B","name":"Tabs","summary":"One tab for each group.","visualHtml":"<nav><b>Account</b> | Alerts</nav>","worksWellWhen":["People use one group at a time"],"watchOutFor":["Search only finds the open tab"]},{"id":"C","name":"Side menu","summary":"A menu at the left opens each group.","visualHtml":"<aside>Account<br>Alerts</aside>","worksWellWhen":["There are many groups"],"watchOutFor":["Less room for settings"]}],"comparison":[["Clicks to reach a setting","0","1","1"],["Work to build","Small","Medium","Large"]],"recommended":"B"}'
PLANASK="You are the planner of this project. You and its owner make a plan of work together. This folder is a copy of the main branch: read what you need of it. Ground each task in existing helpers and single sources of truth rather than parallel implementations, naming them by separate file path and function() references in ## Design (or describing the unsuccessful search). Plan no fallback that hides a failure. For each source that a task reads, say in ## Design what the user sees when it fails. Read only: change no file, run no command that writes, and file nothing. Answer the owner's last message below. The talk so far follows, oldest first, then the plan's saved decisions, if any. When the owner must choose, explain the choice in plain English. Give a visual decision in a fenced block that starts with three backticks and the word decision. Use one JSON object as shown below. For each option give a name, a summary, a visualHtml string of static HTML or SVG without scripts or event-handler attributes (on*), and lists of strings for worksWellWhen and watchOutFor. Give comparison rows with a label and one text cell per option in order. Recommend one option by id.
\`\`\`decision
$PLANDECEXAMPLE
\`\`\`
Use 2 to 8 options with consecutive ids starting at A. Start with four options A-D when possible. On a request for more options, keep A-D and add four extra options E-H. On a draft request, list the tasks in the plan in the order they must be done. Give no chosen: the choice is the owner's. Give one block for each decision. To change a decision or add options to it, give its block again whole with the same id. Write the rest of your answer as Markdown."
PLANMOCKASK="Make the mockup from the plan's current decisions.
1. Find the page or screen the plan changes in this checkout, including its markup, stylesheets and the code that draws it.
2. Read those files.
3. Show the page as it is today with only the plan's change. Keep its layout, class names, colours, fonts and texts. Copy the styles it needs from the project's stylesheets into the page.
4. Start with one comment <!-- From: <file>, <file> --> naming each file you copied from, relative to the checkout.
5. For a new screen, start from the nearest existing page of the same product. Add , nearest page at the end of that comment.
6. Return one HTML page with nothing before or after it.
7. Put all styles in one <style> block first. Write the visible page from top to bottom, then hidden parts such as dialogs and menus last. Do not use a script to build the page."
PLANMOCKUPBYTES=300000   # the largest newest mockup a run's prompt gives whole (planprompt())
# <id> [kind] [retry reason] <worktree>: the prompt of its next run, PLANASK, the talk, then the plan's decisions as they are now (plandecnames(), read
# as plango() starts the run, under the plan's lock), so a decision saved after the last turn reaches it, then the
# findings of each review round that the owner accepted into the plan after the planner's last answer, so no turn of it
# has had them (prvset(), lib/planreview.sh: each with its round, severity, title and detail; bug: an accept reached no
# later turn, so the owner had to say the finding again, and then a new round hid an accept of the round before), then
# the saved plan and batch for a draft turn when both exist, then one mockup,
# whole up to PLANMOCKUPBYTES, else a line that it is too large: the one that the owner's last message
# names with `Update mockup <name> ` if the plan has it, else the newest numbered version (planmockvs()).
# With neither, use the saved mockup from the chosen options if it exists.
planprompt() {
  local x hd='' f s n w r h t k wt=$4
  printf '%s\n\n' "$PLANASK"
  jq -r 'if .issueNum then "## GitHub issue #\(.issueNum) (reference only)\n\n\(.issueTitle)\n\n\(.description)\n" else empty end' "$PLANS/$1/plan.json" || return 1
  planshoteach "$PLANS/$1/plan.json" planshotline "$wt" || return 1
  if [ "${2:-}" = mockup ]; then
    printf '%s\n\n' "$PLANMOCKASK"
    [ -z "${3:-}" ] || printf 'Try again because %s.\n\n' "$3"
  fi
  jq -r '"## \(if .role == "user" then "The owner" elif .role == "note" then "A note of the engine" else "You" end)\n\n\(.text)\n"' "$PLANS/$1/messages.jsonl"
  while IFS= read -r x; do
    [ -n "$hd" ] || { hd=1; printf '## The decisions of the plan as they are now\n\n'; }
    printf '### decision/%s\n\n%s\n\n' "$x" "$(<"$PLANS/$1/artifacts/decision/$x")"
  done < <(plandecnames "$PLANS/$1")
  r=$(prvlast "$1") || return 1
  # The time of the planner's last answer: an accept at or after it has reached no turn ("" with none: each accept).
  t=$(jq -rs 'map(select(.role == "assistant")) | last | .time // ""' "$PLANS/$1/messages.jsonl" 2> /dev/null) || t=''
  for ((k = 1; k <= r; k++)); do [ ! -f "$PLANS/$1/reviews/$k/round.json" ] || cat "$PLANS/$1/reviews/$k/round.json"; done \
    | jq -rs --arg t "$t" '[.[] | .round as $n | .findings[]? | select(.disposition.state? == "accept" and (.disposition.time // "") >= $t) | {n: $n} + .]
      | if length > 0 then "## The review findings the owner accepted into the plan\n", (.[] | "### Round \(.n), \(.id) (\(.severity)): \(.title)\n\n\(.detail // "")\n") else empty end' 2> /dev/null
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
  if [ "$s" -le "$PLANMOCKUPBYTES" ]; then printf '%s\n' "$(<"$f")"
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
