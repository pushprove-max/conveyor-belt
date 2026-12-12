# SPDX-License-Identifier: Apache-2.0
# The planner: `conveyor.sh plan start | step | mockup | draft | resume | stop | list` (commands/plan.sh). A plan is a talk between the
# owner and one model, on the CLI, model and effort the owner names at its start (planseat()): no belt seat, no
# askmodel() (lib/pick.sh), no builder model in its place. The plan's state is this host's, in PLANS:
#   index.lock          the lock of the plans folder, taken first (planlocked()); `plan list` holds it shared.
#   spend.jsonl         the planning spend ledger, one line a run: {plan, run, time, cli, model, effort, usd, step};
#                       usd null when the run's usage could not be priced (stepsusd(), lib/records.sh). A review seat's
#                       line has review and seat in place of run (lib/planreview.sh).
#   <id>/artifacts/, <id>/reviews/  the plan's decisions and mockups and its review rounds (lib/planreview.sh).
#   <id>/lock           the plan's own lock, taken second.
#   <id>/plan.json      its record, each write to a new file then moved over it (plansave()): {id, planRev (1 at the
#                       start, one more at each write), cli, model, effort, planusd (its cap in dollars), state (running,
#                       done, stopped, failed or timed out), run (the number of its last run), pid and pstart (its live
#                       runner), created, updated, reason, and mockupRun (the last mockup turn's run, plango()) once
#                       there is one, draftRun (the last draft turn's run, plango()), draftFrom ({of: plandraftof(),
#                       mockup: the newest mockup version or null}, at the start of that turn, before its prompt is
#                       read, plango()) and draftOf (draftFrom's of, when a draft saved its batch, plandraftsave()),
#                       and ground, the grounding state of its runs once one has started: running (set as a run
#                       starts, before its worktree is made), complete (its worktree made and the plan holds 1 or
#                       more decisions, plangrounded()) or failed (no worktree, or a run ended with no decision in the plan),
#                       planrun() and planfinish(), with no planRev more (planground()); plan list gives pending for a record with none}.
#   <id>/messages.jsonl the talk, one message a line: {run, role (user or assistant, or note: the engine's, as a
#                       decision block of the answer not saved, plandecsave()), text, time}, and on an assistant line
#                       usd (the run's spend, planfinish(); none on a line written before it was added) and mockup:
#                       the version its mockup turn saved, or null (planline()).
#   <id>/events.jsonl   the runs' events, one a line, only ever added to: {run, kind: start, time, cli, model, effort}
#                       (and sharedAccount: true when the run spends the cards' Claude account, plango()),
#                       {run, kind: text, time, text} as the model writes, {run, kind: saved, time, artifact} and
#                       {run, kind: note, time, level: error, text} for its decision blocks (plandecsave()),
#                       {run, kind: end, time, state, reason, usd} (no usd on an event written before it was added). A
#                       reader keeps the count of lines it has read as its cursor and reads on from there.
#   <id>/runs/<n>.out   run n's CLI output as it came, and <n>.err its errors; <n>.cap when the run was cut at the
#                       plan's cap (planwatch()); <n>.prompt its prompt from its start (plango()) until it ends;
#                       <n>.cli the pid of its CLI and its start (planrun(), planclilive()); <n>.wt once its worktree
#                       is made (planrun(), plangrounded()).
# A run reads only: it works in a detached worktree of main ($CARDS/plans/<id>.<n>) that no one may write, with the
# CLI's read-only tools (planexec()), and is sent the whole talk each time, so no CLI resumes a session for it. A plan's
# runs, errors and spend are written under PLANS alone: no card record, control record or limit mark, so a plan that
# fails, spends or meets a rate limit stops no card. Sourced by commands/plan.sh.
PLANS=$ST/plans
PLANUSD0=5       # a plan's cap in dollars when its start gives no --usd
PLANLIMIT=1800   # the seconds one run may take
PLANTICK=5       # the seconds a quiet Codex run waits before its session file is read again (planwatch())
PLANTITLE=80     # the most characters of a plan's title in plan list (plantitle())
# One whole decision of the form (decwhy, jq/plandecision.jq), on one line: the example that PLANASK shows the
# planner, its one reader. Bug: the form was given in words alone, and a planner wrote comparison rows as objects.
PLANDECEXAMPLE='{"id":"page-layout","title":"Layout of the settings page","summary":"How the settings page puts its groups on the screen.","category":"design","options":[{"id":"A","name":"One long page","summary":"All groups on one page, one under the other.","pros":"A browser search finds each setting; no clicks between groups","cons":"Long to scroll","visual":"split"},{"id":"B","name":"Tabs","summary":"One tab for each group.","pros":"Short pages; clear groups","cons":"A browser search finds only the open tab","visual":"table"},{"id":"C","name":"Side menu","summary":"A menu at the left opens each group.","pros":"Room for many groups","cons":"Less width for the settings; more work to build","visual":"grid"}],"comparison":[["Clicks to reach a setting","0","1","1"],["Work to build","Small","Medium","Large"]],"recommended":"B"}'
PLANASK="You are the planner of this project. You and its owner make a plan of work together. This folder is a copy of the main branch: read what you need of it. Read only: change no file, run no command that writes, and file nothing. Answer the owner's last message below. The talk so far follows, oldest first, then the plan's saved decisions, if any. When the work has a choice that the owner must make, give it as a decision: a fenced block that starts with three backticks and the word decision and holds one JSON object with id, title, summary, category, options (2 to 4, each an object of the fields: id, the letter A, B, C or D in order; name, one text; summary, one text; pros, one text, several points apart with semicolons; cons, one text, several points apart with semicolons; visual, one of split, table, swim or grid, the layout that fits the option best), comparison (rows of a label and one cell for each option) and recommended (an option id). Write each decision block in exactly this form:
\`\`\`decision
$PLANDECEXAMPLE
\`\`\`
The example has 3 options: a decision has 2 to 4. Give no chosen: the choice is the owner's. Give one block for each decision. To change a decision or add options to it, give its block again whole with the same id. Write the rest of your answer as Markdown."
# The form of a decision and its blocks in an answer (jq/plandecision.jq), and the limits of the blocks a turn saves
# (plandecsave()): the blocks read in one turn, the decisions of one plan, the bytes of one block.
PLANDECJQ=$(<"$CODE/jq/plandecision.jq")
PLANDECTURN=12
PLANDECMAX=20
PLANDECBYTES=16384
PLANMOCKUPS=10           # the mockup versions a plan keeps (planmocksave())
PLANMOCKUPBYTES=300000   # the largest newest mockup a run's prompt gives whole (planprompt())
# The owner's message of a draft turn (`plan draft`, plancmd() and plango()), whose answer the engine saves as the plan
# and its batch: the form of the answer. The rules of form that the filing's checks apply (pfdraftcheck(),
# commands/plan-file.sh; planissues and heldcheck(), commands/parts.sh) are in PLANFORM, which plandraftmsg() puts
# after it. Bug: the message named some of those rules only, so each draft that followed it met the next check.
PLANDRAFT='Write the plan and its issues from the decisions as chosen and the newest mockup. Answer with one fenced block that starts with three backticks and the word plan and holds the plan as Markdown, and one fenced block that starts with three backticks and the word issues and holds a JSON array of 2 to 40 objects with title and body: first the parent issue, then its parts in the order they land. The plan and each body follow the rules below.'
PLANFORM=$HERE/lib/plan-issue-form.md # the rules of form of a plan and its issues, the one text of them a planner gets
# The text events of a run, from its CLI's output lines (TATEXT, lib/testaction.sh): Claude's, Codex's, OpenCode's and agy's.
PLANTEXT="($TATEXT) as \$t | {run: \$n, kind: \"text\", time: (now | todate), text: \$t}"
plandie() { echo "conveyor: $1" >&2; return "${2:-2}"; } # <why> [exit]
# The message of a draft turn: PLANDRAFT, a blank line, then the text of PLANFORM. Exit 2 when that file is missing or
# holds no text, as a draft without its rules fails the filing's checks.
plandraftmsg() {
  local f
  f=$(cat -- "$PLANFORM" 2>/dev/null) && [ -n "${f//[[:space:]]/}" ] \
    || { plandie "the rules of form of a plan's issues, $PLANFORM, are missing or empty: install the plugin again (/plugin install conveyor-belt@conveyor-belt); no draft started"; return; }
  printf '%s\n\n%s' "$PLANDRAFT" "$f"
}
planok() { [[ ${1:-} =~ ^[0-9a-f]{12}$ ]] && [ -f "$PLANS/$1/plan.json" ]; } # <id>: a plan of this host
# The plans folder made, it and each folder and file under it open to its owner alone (an older one made with the umask
# too, at each plan command: plancmd()): the talks are private, and only the planner may change a record or the ledger.
# Bug: with the umask 0002 another user of the host read the talks and one of the checkout's group could edit plan.json
# and spend.jsonl, and a folder made before the fix stayed open until a plan started or changed; with the plans folder
# alone closed, a user who had opened a plan's folder before kept reading and editing it through that handle. Files are
# closed too: a hard link to one from outside the plans folder reaches it with no folder of it. Bug: with folders alone
# closed, such a link to a mode-664 spend.jsonl kept its group write. A file or folder that goes while this runs (one
# renamed away by prvput() or plansave(), a filing's folder, commands/plan-file.sh) is no fault. Bug: `chmod -R` that
# met a file renamed away failed the command, so a Board refresh failed during a save.
planhome() {
  local x
  mkdir -p "$PLANS" || return 1
  while IFS= read -r -d '' x; do
    chmod go-rwx "$x" 2> /dev/null || [ ! -e "$x" ] || return 1
  done < <(find "$PLANS" \( -type d -o -type f \) -perm /077 -print0 2> /dev/null)
}
# <id> <command...>: the command run with the plans' index lock held, then the plan's own: always in that order.
planlocked() {
  local id=$1; shift
  planhome || return 1
  ( exec {PIX}>>"$PLANS/index.lock" && flock "$PIX" && exec {PLK}>>"$PLANS/$id/lock" && flock "$PLK" && "$@" )
}
# <id> <jq filter> [jq option...]: plan.json changed by the filter, written to a new file then moved over it. The
# caller holds the plan's lock.
planwrite() {
  local f=$PLANS/$1/plan.json n
  n=$f.$BASHPID
  jq -c "${@:3}" "$2" "$f" > "$n" && mv -f "$n" "$f" || { rm -f "$n"; return 1; }
}
# <id> <jq filter> [jq option...]: plan.json changed by the filter, with planRev one more than the file on disk and
# updated now. The caller holds the plan's lock.
plansave() { planwrite "$1" "($2) | .planRev += 1 | .updated = \$now" "${@:3}" --arg now "$(clock)"; }
planevent() { printf '%s\n' "$2" >> "$PLANS/$1/events.jsonl"; } # <id> <event json>
planrevdie() { plandie "plan $1 is at planRev $2, not $3: it changed since it was read; nothing changed"; } # <id> <rev> <wanted>
# <id> <planRev, or "" for any> <command...>: the command run only while plan.json is at that planRev, else refused
# (exit 2) with nothing changed. The caller holds the plan's lock, so no run starts between the check and the command.
planat() {
  local id=$1 want=$2 rev
  shift 2
  rev=$(jq -r '.planRev' "$PLANS/$id/plan.json") || return 1
  [ -z "$want" ] || [ "$rev" = "$want" ] || { planrevdie "$id" "$rev" "$want"; return; }
  "$@"
}
# <id>: what the plan has spent, the sum of its ledger lines; null when one of them has no price.
planspent() {
  [ -s "$PLANS/spend.jsonl" ] || { echo 0; return 0; }
  jq -sc --arg p "$1" '[.[] | objects | select(.plan == $p)] | if any(.usd == null) then null else (map(.usd) | add // 0) end' "$PLANS/spend.jsonl"
}
# <id>: the mean cost of one of the plan's runs so far, as the Board's + More options shows it: the mean usd of its
# ledger's run lines (planfinish(): a run that saved no answer in the talk too; a review seat's line has no run) that
# have a price; null with none.
planrunusd() {
  [ -s "$PLANS/spend.jsonl" ] || { echo null; return 0; }
  jq -sc --arg p "$1" '[.[] | objects | select(.plan == $p and .run != null and (.usd | type) == "number" and .usd >= 0) | .usd]
    | if length == 0 then null else add / length end' "$PLANS/spend.jsonl"
}
. "$HERE/lib/planpins.sh" || exit 1 # the Mockup lab's pins (planpinsput(), planpins())
. "$HERE/lib/planrename.sh" || exit 1
# <cli> <model> <effort>: 0 when a plan may run on them, else why not (exit 2). The CLI one of CLINAMES and installed
# here (hostclis(), MISSING); a Claude or Codex model one of MODELS0; an OpenCode one opencode:<provider>/<model>; an
# Antigravity one an agy slug; the effort one that model takes (modeleffs(): an Antigravity model's are those the
# host's report lists it with, else EFFORTS), as `control <seat>` checks a seat: agy's list asked afresh
# (climodels()), as a report not yet read lists no Antigravity model and lets each effort through, and not written
# to the report, which is the belt's; a list that cannot be read refuses the plan (bug: each effort went through).
# A Claude plan runs on an account free of the cards' guard, else on the cards' own while the guard lets them go on
# (planacct()); PLANSHARED is set (1) for the cards' own, read by plango() for the start event.
planseat() {
  local hc x es
  [[ -n $1 && " $CLINAMES " == *" $1 "* ]] || { plandie "a plan runs on ${CLINAMES// /, }, not ${1:-no CLI}; nothing started"; return; }
  modelname "$2" || { plandie "\"$2\" is no model name; nothing started"; return; }
  case $1 in
    claude | codex) jq -en --arg c "$1" --arg m "$2" --argjson l "$MODELS0" '$l[$c] | index($m)' > /dev/null \
      || { plandie "$1 runs the models $(jq -r --arg c "$1" '.[$c] | join(", ")' <<<"$MODELS0"), not $2; nothing started"; return; } ;;
    opencode) [[ $2 =~ ^opencode:[^/[:space:]]+/[^[:space:]]+$ ]] || { plandie "an OpenCode model is named opencode:<provider>/<model>, not $2; nothing started"; return; } ;;
    antigravity) [[ $2 =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]] || { plandie "\"$2\" is no agy model; nothing started"; return; } ;;
  esac
  hc=$(hostclis) || return 1
  if [ "$1" = antigravity ]; then
    x=$(climodels antigravity) || { plandie "agy's list of models could not be read, so the efforts $2 takes are not known; nothing started"; return; }
    hc=$(jq -c --argjson l "$x" '.antigravity = $l' <<<"$hc") || return 1
  fi
  x=$(jq -rn --argjson h "$hc" --arg c "$1" --arg m "$2" "$MISSING"'{model: $m, agent: $c} | missing($h) // empty') || return 1
  [ -z "$x" ] || { plandie "$x; nothing started"; return; }
  es=$(jq -cn --arg a "$1" --arg m "$2" --argjson e "$EFFORTS" --argjson h "$hc" "$OKMODELS"'$m | modeleffs($a; $e; $h)') || return 1
  jq -en --argjson e "$es" --arg x "$3" '$e | index($x)' > /dev/null || { plandie "$2 takes the effort $(jq -r 'join(", ")' <<<"$es"), not ${3:-none}; nothing started"; return; }
  PLANSHARED=''
  [ "$1" != claude ] || { x=$(planacct) || { plandie "$x; nothing started"; return; }; }
  [[ $x != *$'\n'shared ]] || PLANSHARED=1
}
# <message file | ->: the owner's message, which has some text. A relative file is read from the folder the command
# was called in (CALLED, lib/records.sh), not from main, where conveyor.sh runs.
planmsg() {
  local m f=$1
  [[ $f == /* || $f == - ]] || f=$CALLED/$f
  if [ "$f" = - ]; then m=$(cat); else [ -f "$f" ] && m=$(<"$f") || { plandie "the message file $1 cannot be read; nothing started"; return; }; fi
  [[ $m == *[![:space:]]* ]] || { plandie "the message is empty; nothing started"; return; }
  printf '%s' "$m"
}
# <run> <role> <text> [<JSON object of more fields>]: the talk's line of a message, {run, role, text, time}, mockup null
# on an assistant's line, and those fields: mockup, the version a mockup turn saved (planmocksave()): the Board reads a
# mockup turn by it, not by its text, and an assistant's line with no mockup (saved before it was written) by its text.
# The text goes to jq on stdin: Linux starts no program with one argument over 128 KiB, and a planner's mockup page can
# be larger (bug: its answer was never kept).
planline() {
  local x=${4:-}
  [ -n "$x" ] || x='{}'
  printf '%s' "$3" | jq -Rsc --argjson n "$1" --arg r "$2" --arg now "$(clock)" --argjson x "$x" \
    '{run: $n, role: $r, text: ., time: $now} + (if $r == "assistant" then {mockup: null} else {} end) + $x'
}
# <id> <message, or "" to run the last one again>: the next run of the plan started, in the background. The caller
# holds the plan's lock. Refused (exit 2) while a run lives, when the plan has spent its cap or a run's spend has no
# price, when the host no longer offers the plan's seat (planseat(): a Claude plan on the cards' account while the
# guard holds them back, an Antigravity effort agy no longer lists its model with), when a new message follows a turn
# with no answer, or when there is no such turn to run again. The run is given what is left of the cap (planwatch()).
# Its start event has sharedAccount: true when the run spends the cards' account (PLANSHARED, set by planseat()).
# [mockup]: the run is a mockup turn (`plan mockup`): the record's mockupRun names it, and the HTML document of its
# answer is saved as the plan's next mockup version (planmocksave()). A resume of a mockup turn that has no answer is a mockup turn too.
# [draft]: the run is a draft turn (`plan draft`): the record's draftRun names it, and its answer is saved as the
# plan and its batch (plandraftsave()); refused (exit 2) while the Decisions tick is false (plandecticked()), also
# at the resume of a draft turn, which is a draft turn too.
# [<mockup, draft or ""> seated]: the seat is not checked again, as plan start checked it before it saved the record
# (planstart()). Bug: agy's list, asked a second time, could fail after the record was saved, and the plan stayed.
# [<cli> <model> <effort>] (args 5 to 7, `plan step --cli`): the run is on that seat, checked as above, and the record
# keeps it for the plan's later runs; a refused run keeps the plan's seat. Bug: the Board's /model on an open plan
# could not move its next turn off the plan's first seat.
plango() {
  local id=$1 d=$PLANS/$1 r state pid ps n cap s last p cli model effort left mk=${3:-} df='' dv='' why='' dm lt
  r=$(<"$d/plan.json") && jqget "$r" state state pid pid pstart ps run n planusd cap cli cli model model effort effort || return 1
  [ -n "$2" ] || mk=$(jq -r --argjson n "$n" 'if .mockupRun == $n then "mockup" elif .draftRun == $n then "draft" else "" end' <<<"$r") || return 1
  [ "$state" != running ] || ! p_alive "$pid" "$ps" || { plandie "plan $id has a live run, $n; nothing started"; return; }
  # A run whose runner ended before it did (killed alone): refused while its CLI lives, else ended failed, its spend
  # priced (planfinish()), its worktree removed, before the next. Bug: the next run started beside the old CLI, and the
  # old run had no ledger line; then its worktree was left under the cards folder.
  if [ "$state" = running ]; then
    p=$(planclilive "$id" "$n")
    [ -z "$p" ] || { plandie "run $n of plan $id lost its runner, but its CLI (process $p) still runs: stop it (plan stop $id); nothing started"; return; }
    [ ! -e "$CARDS/plans/$id.$n" ] || tadrop "$CARDS/plans/$id.$n"
    planfinish "$id" "$n" failed "its runner ended before the run did" || return 1
  fi
  if [ "$mk" = draft ]; then
    s=$(plandecticked "$id") || return 1
    [ "$s" = true ] || { plandie "each decision needs a choice first: plan $id has no decision, or one with no choice (plan pick); nothing started"; return; }
    # Each draft turn, a resume too, needs the rules of form (plandraftmsg()); a resume after a failed check sends them.
    dm=$(plandraftmsg) || return
    # What the draft is given, taken under the lock before its prompt is read: an artifact saved while it runs makes
    # its batch stale (draftOf), and its batch names this mockup. Bug: the save hashed and named the artifacts as they
    # were at its end, so a mockup stored during the turn gave a fresh batch of a version the planner never read.
    df=$(plandraftof "$id") && dv=$(planmockvs "$d" | tail -n 1) || return 1
  fi
  s=$(planspent "$id") || return 1
  [ "$s" != null ] || { plandie "the spend of a run of plan $id has no price, so its cap of \$$cap cannot be held; nothing started"; return; }
  left=$(jq -n --argjson s "$s" --argjson c "$cap" '$c - $s') || return 1
  jq -en --argjson l "$left" '$l > 0' > /dev/null || { plandie "plan $id has spent \$$s of its cap of \$$cap; nothing started"; return; }
  [ -z "${5:-}" ] || { cli=$5 model=$6 effort=$7; }
  [ "${4:-}" = seated ] || planseat "$cli" "$model" "$effort" || return
  # A draft turn after a draft run that failed a check of its filing (plandraftsave()) is told that run's reason,
  # before the draft's message, in a user line of its own run: a resume gets that line too. Bug: the resumed turn got
  # the same message and no reason, and the planner made the same fault again.
  [ "$mk" != draft ] || why=$(jq -r --argjson n "$n" 'if .draftRun == $n and .state == "failed"
    and ((.reason // "") | startswith("the draft fails a check of its filing:")) then .reason[:600] | rtrimstr(".") else "" end' <<<"$r") || return 1
  [ -z "$why" ] || why="Your last draft failed this check: $why. Write the plan and its issues again so that this check passes."$'\n\n'
  last=$(tail -n 1 "$d/messages.jsonl" 2>/dev/null | jq -r '.role // empty' 2>/dev/null)
  if [ -n "$2" ]; then
    [ "$last" != user ] || { plandie "the last turn of plan $id has no answer: resume it (plan resume $id); nothing started"; return; }
    planline "$((n + 1))" user "$why$2" >> "$d/messages.jsonl" || return 1
  else
    [ "$last" = user ] || { plandie "the last turn of plan $id has its answer: send a new message (plan step $id <message file>); nothing started"; return; }
    # A resumed draft turn whose last message does not end with the rules of form as they are now (one stored before
    # an upgrade, or before the file changed) is sent them again. Bug: a draft stopped before the upgrade resumed with
    # its stored message and no rules.
    lt=$(tail -n 1 "$d/messages.jsonl" | jq -r '.text // empty') || return 1
    [ "$mk" != draft ] || { [ -z "$why" ] && [[ $lt == *"$dm" ]]; } \
      || planline "$((n + 1))" user "$why$dm" >> "$d/messages.jsonl" || return 1
  fi
  n=$((n + 1)); mkdir -p "$d/runs" || return 1
  # The run's prompt, made here under the lock with draftOf's hash (above), not by the runner: an artifact replaced
  # while the runner made its worktree, then put back, left the hash as it was. Bug: such a draft read the replacement
  # and its batch was still fresh. The runner reads this file and removes it (planrun()).
  planprompt "$id" > "$d/runs/$n.prompt" || return 1
  # A step's seat goes in the record before the runner starts: the runner reads its seat there (planrun()).
  [ -z "${5:-}" ] || plansave "$id" '. + {cli: $c, model: $m, effort: $e}' --arg c "$cli" --arg m "$model" --arg e "$effort" || return 1
  # The start event goes in before the runner starts. Bug: written after, a fast run's text came before its start.
  planevent "$id" "$(jq -cn --argjson n "$n" --arg now "$(clock)" --arg c "$cli" --arg m "$model" --arg e "$effort" \
    --arg sh "${PLANSHARED:-}" '{run: $n, kind: "start", time: $now, cli: $c, model: $m, effort: $e} + (if $sh == "" then {} else {sharedAccount: true} end)')" || return 1
  # The runner holds no lock of this process's, and no descriptor of the caller's: it lives on after the command ends.
  ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; planrun "$id" "$n" "$left" ) >> "$d/runs/$n.err" 2>&1 < /dev/null 8>&- {PIX}>&- {PLK}>&- &
  p=$!; ps=$(p_started "$p")
  plansave "$id" '. + {state: "running", run: $n, pid: $p, pstart: $ps, reason: null}
    + (if $k == "mockup" then {mockupRun: $n} elif $k == "draft" then {draftRun: $n, draftFrom: {of: $of, mockup: (if $v == "" then null else "v\($v)" end)}} else {} end)' \
    --argjson n "$n" --argjson p "$p" --arg ps "$ps" --arg k "$mk" --arg of "${df:-}" --arg v "${dv:-}" || return 1
}
# The Claude account a plan's run uses, "" for the default login, else why there is none (exit 1). Through a proxy
# (proxyroute(), the builder's route), which spends no usage limit, the builder's account; on the subscription the
# first of the default login and the host's accounts (acctnames()) whose usage limit the guard does not read for the
# cards (subaccts(), guardread()), so a plan cannot spend the quota that holds the cards back: those of the project's
# seats and of the seats the record keeps for each issue (`control card`: SEATCARD, as cardheld() of lib/pick.sh reads
# them). Bug: with Codex project seats and a Claude builder for one issue, a plan ran on that card's login.
# With none, the first of that list, the cards' own, and a second line "shared" (the start event's sharedAccount,
# plango()); refused while the guard holds the cards back on it (its last reading at or over the control record's
# guard, as state() says "paused by guard"). Issue 3194: on a host with one login, each Claude plan was refused.
planacct() {
  local c a n p f='' g=$'\n'
  c=$(ctl 2>/dev/null)
  [ "$(proxyroute 2>/dev/null)" != proxy ] || { ctlacct "$c"; return 0; }
  while IFS= read -r a; do g+=${a#* }$'\n'; done < <(subaccts "$c"
    jq -r '.cards // {} | objects | keys[]' <<<"${c:-null}" 2>/dev/null | while IFS= read -r n; do SEATCARD=$n subaccts "$c"; done)
  while IFS= read -r a; do
    [[ $g == *$'\n'"$a"$'\n'* ]] || { printf '%s\n' "$a"; return 0; }
    [ -n "$f" ] || f=$a$'\n'
  done < <(printf '\n'; acctnames | jq -r '.[]')
  a=${f%$'\n'}; p=$(ACCT=$a lastread | jq -r '.pct // empty' 2>/dev/null)
  if [ -n "$p" ] && jq -en --argjson c "${c:-null}" --argjson p "$p" '$c.guard != null and $p >= $c.guard' > /dev/null 2>&1; then
    echo "the usage limit holds the cards back now: the plan can start when it lets them go on, or with an account for plans in the host file ($HOST)"
    return 1
  fi
  printf '%s\nshared\n' "$a"
}
# <folder of a plan, or of a review's packet>: the names of its decisions (artifacts/decision/<name>), by name, one a
# line. The decisions batch and plan are the filing's (commands/plan-file.sh; a draft turn writes both,
# plandraftsave()), not ones of the plan's: they are left out. A decision
# being saved is not yet one: its file has a name with a dot first until it is renamed (prvput(), lib/planreview.sh).
plandecnames() {
  local f
  for f in "$1"/artifacts/decision/*; do
    [ -f "$f" ] && [ "${f##*/}" != batch ] && [ "${f##*/}" != plan ] || continue
    printf '%s\n' "${f##*/}"
  done
}
# <id>: the prompt of its next run, PLANASK, the talk, then the plan's decisions as they are now (plandecnames(), read
# as plango() starts the run, under the plan's lock), so a decision saved after the last turn reaches it, then the
# findings of each review round that the owner accepted into the plan after the planner's last answer, so no turn of it
# has had them (prvset(), lib/planreview.sh: each with its round, severity, title and detail; bug: an accept reached no
# later turn, so the owner had to say the finding again, and then a new round hid an accept of the round before), then
# one mockup, whole up to PLANMOCKUPBYTES, else a line that it is too large: the one that the owner's last message
# names when it is the Board's pins turn (`Update mockup <name> `, parts/plan-mockup.js) and the plan has it, else its
# newest version (planmockvs()). Bug: a pins turn on v1 with v2 saved was given v2.
planprompt() {
  local x hd='' f s n w r h t k
  printf '%s\n\n' "$PLANASK"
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
  n=$(planmockvs "$PLANS/$1" | tail -n 1) x=v$n
  w=$(jq -rs 'map(select(.role == "user")) | last | .text // ""' "$PLANS/$1/messages.jsonl" | sed -n '1s/^Update mockup \([A-Za-z0-9][A-Za-z0-9._-]*\) .*/\1/p')
  [ -z "$w" ] || [ ! -f "$PLANS/$1/artifacts/mockup/$w" ] || x=$w
  f=$PLANS/$1/artifacts/mockup/$x
  # $((s - 1)): the page's bytes, less the newline prvput() adds after it (and macOS pads the count with spaces).
  # Bug: the newline was counted, so a page of exactly PLANMOCKUPBYTES was called too large.
  { [ -n "$n" ] || [ "$x" = "$w" ]; } && s=$(wc -c < "$f" 2> /dev/null) && s=$((s - 1)) || return 0
  if [ "$x" = "v$n" ]; then h='The newest mockup of the plan'; else h="The mockup of the plan that the owner's last message names${n:+ (the newest is v$n)}"; fi
  printf '## %s\n\n### mockup/%s\n\n' "$h" "$x"
  if [ "$s" -le "$PLANMOCKUPBYTES" ]; then printf '%s\n' "$(<"$f")"
  else printf 'It is %s bytes, over the %s a prompt gives: too large to give.\n' "$s" "$PLANMOCKUPBYTES"; fi
}
# <plan folder>: the numbers of its mockup versions (artifacts/mockup/v<n>), lowest first, one a line.
planmockvs() {
  local f
  for f in "$1"/artifacts/mockup/v*; do
    [[ -f $f && ${f##*/} =~ ^v[1-9][0-9]*$ ]] && printf '%s\n' "${f##*/v}"
  done | sort -n
}
# <id> <run> <answer> <usd of the run, JSON>: the HTML document of a mockup turn's answer, from its first `<!doctype html` or `<html` (any
# case) to its last `</html>`, saved (prvput(), lib/planreview.sh) as mockup/v<n>, n one more than the plan's highest
# version, and the lowest versions removed past PLANMOCKUPS; then the talk line: the text outside the document and
# "[mockup v<n> saved]", with that usd and mockup v<n> (planline()). An artifact of another name (`mockup`, from before the versions) is left as it is. Exit 3,
# with nothing saved, when the answer has no such document. The caller holds the plan's lock.
planmocksave() {
  local d=$PLANS/$1 h=() vs v t k
  mapfile -d '' -t h < <(printf '%s' "$3" | python3 -I -S -c 'import re, sys
t = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
s = re.search(r"<!doctype html|<html", t, re.I)
e = s and re.search(r".*</html>", t[s.start():], re.I | re.S)
if e:
    a, b = s.start(), s.start() + e.end()
    o = "\n\n".join(x for x in (t[:a].rstrip(), t[b:].lstrip()) if x)
    sys.stdout.buffer.write((t[a:b] + "\0" + o + "\0").encode("utf-8", "surrogateescape"))') && wait "$!" || return 1
  [ "${#h[@]}" = 2 ] || return 3
  mapfile -t vs < <(planmockvs "$d")
  v=1; [ "${#vs[@]}" = 0 ] || v=$((vs[${#vs[@]} - 1] + 1))
  prvput "$1" mockup "v$v" "${h[0]}" > /dev/null || return 1
  for ((k = 0; k < ${#vs[@]} + 1 - PLANMOCKUPS; k++)); do rm -f "$d/artifacts/mockup/v${vs[k]}" || return 1; done
  t=${h[1]}; [ -z "$t" ] || t+=$'\n\n'
  planline "$2" assistant "${t}[mockup v$v saved]" "{\"usd\": $4, \"mockup\": \"v$v\"}" >> "$d/messages.jsonl"
}
# <id> <run> <answer> <usd of the run, JSON>: a draft turn's answer saved as the plan and its batch: its one plan block (fenceblocks,
# jq/plandecision.jq, of the answer as planmarked() marks it) as decision/plan, and {plan: "plan", mockup: the mockup
# version the turn was given (the record's draftFrom, plango()) or null, issues: its one issues block} as
# decision/batch, but only when the filing's reader takes it (pfbatch(), commands/plan-file.sh); then draftOf (draftFrom's
# of, the artifacts as the turn started) in the record and the answer in the talk, with that usd. Its decision blocks and any page are
# not saved. Exit 3, with the reason printed and nothing saved (no talk line either, so `plan resume` runs the draft
# again), when the record has no draftFrom, a block is missing, given twice or not closed, the issues are not JSON,
# pfbatch() refuses the batch, or a check of the filing refuses the plan and batch, with the reason a preflight gives
# (pfdraftcheck(), commands/plan-file.sh). The caller holds the plan's lock.
plandraftsave() {
  local d=$PLANS/$1 m x v o b p why rc
  m=$(planmarked "$3") || return 1
  o=$(jq -r '.draftFrom.of // ""' "$d/plan.json") && v=$(jq -r '.draftFrom.mockup // ""' "$d/plan.json") || return 1
  [ -n "$o" ] || { echo "the record of plan $1 has no draftFrom: what the draft was given is not known"; return 3; }
  x=$(jq -Rsc --arg v "$v" "$PLANDECJQ"'def one($w): fenceblocks($w) | if length == 0 then {why: "the answer has no \($w) block"}
      elif length > 1 then {why: "the answer has \(length) \($w) blocks, not one"}
      elif .[0] == null then {why: "its \($w) block has no closing line of three backticks"} else {t: .[0]} end;
    one("plan") as $p | one("issues") as $i
    | if $p.why != null then $p elif $i.why != null then $i elif ($p.t | test("\\S") | not) then {why: "its plan block is empty"}
      else (try {v: ($i.t | fromjson)} catch {why: "its issues block is not JSON"}) as $j
        | if $j.why != null then $j
          else {plan: $p.t, batch: {plan: "plan", mockup: (if $v == "" then null else $v end), issues: $j.v}} end end' <<<"$m") \
    && why=$(jq -r '.why // empty' <<<"$x") || return 1
  [ -z "$why" ] || { printf '%s\n' "$why"; return 3; }
  b=$(jq -c .batch <<<"$x") || return 1
  b=$(pfbatch <(printf '%s\n' "$b")) || b=''
  [ -n "$b" ] || { printf 'the batch of the draft is not %s\n' "$PFBATCHFORM"; return 3; }
  p=$(jq -r .plan <<<"$x") || return 1
  why=$(pfdraftcheck "$1" "$p" "$b") || { rc=$?; [ "$rc" != 3 ] || printf 'the draft fails a check of its filing: %s\n' "$why"; return "$rc"; }
  prvput "$1" decision plan "$p" > /dev/null && prvput "$1" decision batch "$b" > /dev/null \
    && plansave "$1" '. + {draftOf: $h}' --arg h "$o" && planline "$2" assistant "$3" "{\"usd\": $4}" >> "$d/messages.jsonl"
}
# <id>: the sha256 of the manifest of its artifacts (prvmanifest(), lib/planreview.sh) but decision/batch and
# decision/plan, the two a draft writes: the state of the decisions and mockups a batch was drafted from (draftOf).
plandraftof() {
  local m
  m=$(prvmanifest "$PLANS/$1/artifacts") && m=$(jq -c 'map(select(.artifact | IN("decision/batch", "decision/plan") | not))' <<<"$m") && p_sha256 <<<"$m"
}
# <id>: batchFresh of `plan list`, true when the plan has a decision batch drafted from its decisions and mockups as
# they are now (its draftOf is plandraftof() now), or one stored by hand (plan artifact) with no draftOf; false with no
# batch, or one drafted from others (a pick, a decision or a mockup saved since its draft turn started, while it ran
# too: draftOf is the hash from that start, plango()). `plan review` needs it true (prvfreeze()).
planbatchfresh() {
  local o x
  [ -f "$PLANS/$1/artifacts/decision/batch" ] || { echo false; return 0; }
  o=$(jq -r '.draftOf // empty' "$PLANS/$1/plan.json") || return 1
  [ -n "$o" ] || { echo true; return 0; }
  x=$(plandraftof "$1") || return 1
  if [ "$x" = "$o" ]; then echo true; else echo false; fi
}
# <cli> <model> <effort> <worktree>: the CLI run read-only in the worktree, its prompt on stdin and its events on
# stdout, as a test action's session runs (tarun(), lib/testaction.sh), under PLANLIMIT. timeout is the process this
# subshell becomes, the leader of a process group with the CLI and all it starts. No run keeps a Claude transcript
# (each is sent the whole talk). A Codex run keeps its session file, where its usage is read (rollout()): as it runs
# for a plan's run (planwatch()), and after it for a review seat, also one that timed out before its turn ended. A
# seat's file is removed once it is priced, before another seat starts (prvgroup() of lib/planreview.sh). Bug: a seat
# run with --ephemeral that timed out left no usage, so its spend had no price and the plan ran nothing more.
planexec() {
  local d a
  unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN
  case $1 in
    claude) a=$(planacct) && a=${a%%$'\n'*} && d=$(acctenv "$a") || { echo "${d:-$a}" >&2; exit 1; }; claudedyn
      cd "$4" && proxyenv && cacheenv && acctrun "$d" && exec timeout --kill-after=30 "$PLANLIMIT" claude -p --model "$2" --effort "$3" --permission-mode default \
        --tools Read,Grep,Glob --setting-sources "" --strict-mcp-config --no-session-persistence --output-format stream-json --verbose "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" ;;
    codex) d=$(codexmodel "$2") || { echo "$d" >&2; exit 1; }
      cd "$4" && codexargs && exec timeout --kill-after=30 "$PLANLIMIT" codex exec --json --skip-git-repo-check -s read-only "${CODEX_PX[@]}" -m "$d" \
        -c "model_reasoning_effort=\"$3\"" -c 'web_search="disabled"' - ;;
    opencode) REVIEW_TIMEOUT=$PLANLIMIT ocrun "$4" "$2" "$3" ;;
    antigravity) REVIEW_TIMEOUT=$PLANLIMIT agyro "$4" "$2" "$3" ;;
  esac
  exit 1
}
# <cli> <model> <effort> <output>: the run's usage as a step line {step, model, usage, tokens or stats, time, cli},
# read by its CLI's own reader (SESSIONREAD, CODEXREAD, OPENCODEREAD, AGYREAD), with unread when it could not be read.
planuse() {
  local d=''
  case $1 in
    claude) jq -cRn --arg m "$2" --arg e "$3" --argjson s 0 "$SESSIONREAD" "$4" | tail -n 1 \
      | jq -c --arg t "$(clock)" '{step: "plan", model, usage, stats, time: $t, cli: "claude"} + (if (.unread | type) == "string" then {unread} else {} end)' ;;
    codex) d=$(rollout "$4"); [ -z "$d" ] || d=$(cxtotal "$d")
      jq -Rcn --arg m "$2" --arg e "$3" --argjson s 0 --argjson run "${d:-null}" --arg now "$(clock)" "$CODEXREAD"' | {step: "plan", model, time: $now, cli: "codex"}
        + if .tokens != null then {usage, tokens} else {unread: "the run output holds no token usage"} end' "$4" ;;
    opencode) jq -Rcn --arg m "$2" --argjson s 0 --arg now "$(clock)" "$OPENCODEREAD"' | {step: "plan", model, time: $now, cli: "opencode"}
        + (if .tokens != null then {usage, tokens} else {} end) + (if (.unread | type) == "string" then {unread} else {} end)' "$4" ;;
    antigravity) jq -cRn --arg m "$2" --arg e "$3" --argjson s 0 "$AGYREAD" "$4" | tail -n 1 \
      | jq -c --arg t "$(clock)" '{step: "plan", model, usage, tokens, stats, time: $t, cli: "antigravity", unread} | del(.[] | nulls)' ;;
  esac
}
# <ledger line json> <cli> <model> <effort> <output>: the line, with the usd and step of the run's output, added to
# the ledger: an output with no JSON event reached no model and costs 0; else its usage is priced, null when it has no
# price. A plan's runs (planfinish()) and its review seats (lib/planreview.sh) write it. The usd written is printed.
planspend() {
  local u usd=0
  if jq -Rne 'any(inputs; fromjson? | objects)' "$5" > /dev/null 2>&1; then
    u=$(planuse "$2" "$3" "$4" "$5") && [ -n "$u" ] || u=$(jq -cn --arg m "$3" --arg c "$2" '{step: "plan", model: $m, cli: $c, unread: "the usage reader failed"}')
    usd=$(printf '[%s]' "$u" | stepsusd)
  else u=null; fi
  jq -c --argjson usd "$usd" --argjson u "$u" '. + {usd: $usd, step: $u}' <<<"$1" >> "$PLANS/spend.jsonl" && printf '%s\n' "$usd"
}
# <id> <run> <why>: a note of the engine on run n: a note event and a note line in the talk, so the chat shows it after
# a reload (plandecsave()).
plandecnote() {
  planevent "$1" "$(jq -cn --argjson n "$2" --arg now "$(clock)" --arg t "$3" '{run: $n, kind: "note", time: $now, level: "error", text: $t}')" \
    && planline "$2" note "$3" >> "$PLANS/$1/messages.jsonl"
}
# <folder of a plan> <id of a decision>: the name of the decision saved with that id (the first, as `plan list` and the
# Board read them), which may differ from the id (`plan artifact` saves a decision under any name); else the id itself,
# when no decision has a name that is the id in any case (a volume that ignores case reads them as one file); else
# nothing, exit 1.
plandecfile() {
  local x i taken=''
  while IFS= read -r x; do
    i=$(jq -Rsr 'try (fromjson | .id? | strings) catch empty' "$1/artifacts/decision/$x") || return 1 # the whole file, as plan list reads it, of the form or not (a turn repairs one with fields missing). Bugs: read a line at a time, a decision of JSON over several lines had no id; read by its form, one with fields missing had none
    [ "$i" != "$2" ] || { printf '%s\n' "$x"; return 0; }
    [ "${x,,}" != "${2,,}" ] || taken=1
  done < <(plandecnames "$1")
  [ -z "$taken" ] && printf '%s\n' "$2"
}
# <answer>: the answer as the fence reader marks it in its loose read (unfenced() of pylib/fences.py), for the block
# readers of jq/plandecision.jq (plandecsave(), plandraftsave()). Isolated (-I), with the engine's own pylib first on
# the path: a host project's `pylib` or `fences` is never read.
planmarked() {
  printf '%s' "$1" | python3 -I -S -c 'import sys
sys.path.insert(0, sys.argv[1])
import fences
t = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
sys.stdout.buffer.write(fences.unfenced(t, mark=True, loose=True).encode("utf-8", "surrogateescape"))' "${FENCES_PY%/*}"
}
# <id> <run> <answer>: the decision blocks of a done turn's answer (decblocks, jq/plandecision.jq, of the answer as the
# fence reader marks it in its loose read: unfenced() of pylib/fences.py, which refuses no answer and reads no fence in
# an HTML block or a quote), in order, each saved (prvput(), lib/planreview.sh) as the
# decision of its id (plandecfile()), which it replaces, or as decision/<its id>, with the event saved. The stored
# decision's chosen stays when the block still has that option: the choice is the owner's. A block not saved (past
# PLANDECTURN of the turn, with no closing line, over PLANDECBYTES, not JSON or not of the form: decblock; an id that
# names the file of another decision; or a new id when the plan has PLANDECMAX decisions) gets a note (plandecnote()).
# Before the check, an option's pros or cons that is a list of texts becomes one text, its items joined with "; ": a
# planner writes them as lists, and the form (decwhy) takes text. A list with an item that is not text is refused. And a
# comparison row that is an object of just a text label and a list of texts cells becomes [label, cells...]: a planner
# writes rows so, and the form takes a row as one list of texts. Any other row goes to the check as it is.
# Bug: the strict read refused an answer with a `<details>` block or a fence in a quote, so none of its blocks was
# saved. The stored decision goes to jq as a file, as a decision saved by `plan artifact` can be over the 128 KiB of
# one argument on Linux (planline()). The turn still ends done. The caller holds the plan's lock.
plandecsave() {
  local id=$1 n=$2 d=$PLANS/$1 k=0 b x why f o m
  m=$(planmarked "$3") || return 1
  while IFS= read -r b; do
    k=$((k + 1)) why=''
    if [ "$k" -gt "$PLANDECTURN" ]; then why="a turn saves $PLANDECTURN decision blocks at most"
    else
      x=$(jq -c --argjson m "$PLANDECBYTES" "$PLANDECJQ"'(if . != null and utf8bytelength <= $m then try {v: fromjson} catch null
          else null end) as $p
        | if $p == null then decblock($m)
          else $p.v | if type == "object" and (.options | type) == "array" then .options |= map(if type == "object" then with_entries(
              if (.key == "pros" or .key == "cons") and (.value | type) == "array" and all(.value[]; type == "string") then .value |= join("; ") else . end)
            else . end) else . end
          | if type == "object" and (.comparison | type) == "array" then .comparison |= map(
              if type == "object" and keys == ["cells", "label"] and (.label | type) == "string" and (.cells | type) == "array"
                and all(.cells[]; type == "string") then [.label] + .cells else . end) else . end | decof end' <<<"$b") && why=$(jq -r '.why // empty' <<<"$x") || return 1
    fi
    if [ -z "$why" ]; then
      if f=$(plandecfile "$d" "$(jq -r .dec.id <<<"$x")"); then
        f=$d/artifacts/decision/$f
        [ -f "$f" ] || [ "$(plandecnames "$d" | wc -l)" -lt "$PLANDECMAX" ] || why="the plan has $PLANDECMAX decisions, the most it keeps"
      else why="its id names the file of another decision"; fi
    fi
    if [ -n "$why" ]; then
      plandecnote "$id" "$n" "decision block $k not saved: $why" || return 1
      continue
    fi
    o=/dev/null; [ ! -f "$f" ] || o=$f
    x=$(jq -cn --argjson x "$x" --rawfile o "$o" '($o | try fromjson catch null) as $o | $x.dec
      + (if ($o | type) == "object" and ($o.chosen | type) == "string" and any($x.dec.options[]; .id == $o.chosen) then {chosen: $o.chosen} else {} end)') \
      && prvput "$id" decision "${f##*/}" "$x" > /dev/null \
      && planevent "$id" "$(jq -cn --argjson n "$n" --arg now "$(clock)" --arg a "decision/${f##*/}" '{run: $n, kind: "saved", time: $now, artifact: $a}')" || return 1
  done < <(jq -Rsc "$PLANDECJQ"'decblocks[]' <<<"$m")
}
# Why a run whose answer could not be saved failed (planfinish()).
PLANNOSAVE="its answer could not be saved in the plan's folder"
# <id> <run> <state> <reason, or "">: run n ended, once: its spend added to the ledger (planspend()), the answer of one that is done
# added to the talk and its decision blocks saved as decisions (plandecsave()); for the run mockupRun names, its HTML
# document saved as the next mockup version and the text outside it added to the talk (planmocksave()), or, with no
# document, the run failed with nothing saved and no talk line, so `plan resume` runs the mockup turn again; for the
# run draftRun names, its plan and batch saved (plandraftsave()), or the run failed with its reason and nothing saved;
# the end event added and then the record's state set, so a reader that sees the state sees the end event too. The
# assistant line and the end event have usd, the run's spend as the ledger has it (null when it has no price), for the
# cost the chat shows. Nothing when the plan's run is no longer n or
# no longer running (its runner or `plan stop` ended it already). The caller holds the plan's lock. A save of the
# answer that fails (a write the plan's folder refuses) ends the run failed with PLANNOSAVE, its end event and state
# written all the same; and a run the ledger has a line of already is not priced again. Bug: the plan stayed running
# with no process, and the stop after it added the run's spend a second time. The record's ground is set with its
# state: the fifth argument when given (failed, from a runner whose worktree could not be made), else complete when
# the plan holds 1 or more decisions (plandecnames()) after the answer is saved, else failed.
planfinish() {
  local id=$1 n=$2 st=$3 why=$4 d=$PLANS/$1 r cli model effort o=$PLANS/$1/runs/$2.out a rc usd gr
  r=$(<"$d/plan.json") && jq -e --argjson n "$n" '.state == "running" and .run == $n' <<<"$r" > /dev/null || return 0
  jqget "$r" cli cli model model effort effort || return 1
  usd=$(jq -rn --arg p "$id" --argjson n "$n" 'first(inputs | objects | select(.plan == $p and .run == $n) | .usd | tojson) // empty' "$PLANS/spend.jsonl" 2> /dev/null) || usd=''
  [ -n "$usd" ] || { usd=$(planspend "$(jq -cn --arg p "$id" --argjson n "$n" --arg now "$(clock)" --arg c "$cli" --arg m "$model" --arg e "$effort" \
    '{plan: $p, run: $n, time: $now, cli: $c, model: $m, effort: $e}')" "$cli" "$model" "$effort" "$o") && [ -n "$usd" ]; } || return 1
  if [ "$st" = 'done' ]; then
    a=$(jq -Rrj "$TATEXT" "$o" 2>/dev/null)
    if [[ $a != *[![:space:]]* ]]; then st=failed why="the model gave no answer"
    elif jq -e --argjson n "$n" '.mockupRun == $n' <<<"$r" > /dev/null; then
      rc=0; planmocksave "$id" "$n" "$a" "$usd" || rc=$?
      if [ "$rc" = 3 ]; then st=failed why="the answer has no HTML document"
      elif [ "$rc" != 0 ]; then st=failed why=$PLANNOSAVE; fi
    elif jq -e --argjson n "$n" '.draftRun == $n' <<<"$r" > /dev/null; then
      rc=0; why=$(plandraftsave "$id" "$n" "$a" "$usd") || rc=$?
      [ "$rc" = 0 ] || [ "$rc" = 3 ] || why=$PLANNOSAVE
      [ "$rc" = 0 ] || st=failed
    else planline "$n" assistant "$a" "{\"usd\": $usd}" >> "$d/messages.jsonl" && plandecsave "$id" "$n" "$a" || st=failed why=$PLANNOSAVE; fi
  fi
  gr=${5:-}
  [ -n "$gr" ] || { gr=failed; [ -z "$(plandecnames "$d")" ] || gr=complete; }
  planevent "$id" "$(jq -cn --argjson n "$n" --arg now "$(clock)" --arg s "$st" --arg w "$why" --argjson u "$usd" '{run: $n, kind: "end", time: $now, state: $s, reason: (if $w == "" then null else $w end), usd: $u}')" || return 1
  plansave "$id" '. + {state: $s, pid: null, pstart: null, reason: (if $w == "" then null else $w end), ground: $g}' --arg s "$st" --arg w "$why" --arg g "$gr"
}
# <id> <run> <ground>: the record's grounding state (plan.json's ground) set, only while run n is its live run, so a
# runner late to the lock writes nothing over a stop or the next run. No planRev more: the state is the runner's, and
# a reader's planRev (`plan stop --rev`) still names the same run. Bug: each grounding write raised planRev, and a stop
# with the revision read as the run started was refused. The caller holds the plan's lock.
planground() {
  jq -e --argjson n "$2" '.state == "running" and .run == $n' "$PLANS/$1/plan.json" > /dev/null || return 0
  planwrite "$1" '. + {ground: $g}' --arg g "$3"
}
# <id>: ground complete when its live run's worktree is made (runs/<n>.wt, planrun()) and the plan holds 1 or more
# decisions (plandecnames()); else nothing. The runner calls it once its worktree is made, and each decision saved
# (prvput(), lib/planreview.sh) calls it, so whichever comes second sets it. Bug: a decision saved by `plan artifact`
# while the run lived left running until the run ended. The caller holds the plan's lock.
plangrounded() {
  local n
  n=$(jq -r 'select(.state == "running") | .run // empty' "$PLANS/$1/plan.json") || return 1
  [ -n "$n" ] && [ -e "$PLANS/$1/runs/$n.wt" ] && [ -n "$(plandecnames "$PLANS/$1")" ] || return 0
  planground "$1" "$n" complete
}
# <id> <run> <cli> <model> <effort> <dollars left of the cap> <runner pid>: the run's output, a line at a time from
# stdin, added to runs/<n>.out and its text to the events. Each line that can carry usage prices the output so far
# (planuse(), stepsusd()); once that reaches the dollars left, runs/<n>.cap is made and the runner sent a TERM, which
# ends the CLI's tree (planrun()). A CLI that writes its usage only at its end is cut there, when it has spent it.
# Codex writes its running total during a turn to its session file (rollout(), lib/claudelast.sh), not to its output:
# each output line after that file grew, and each PLANTICK seconds with no line, prices the run too (a part of a line
# read before the wait ended is kept for the rest of it). Bug: a Codex run went on past the cap until its turn ended, or
# while its output was quiet.
planwatch() {
  local d=$PLANS/$1 o=$PLANS/$1/runs/$2.out l p='' rc=0 u usd cut='' rf='' rs='' x t=()
  [ "$3" != codex ] || t=(-t "$PLANTICK")
  while [ "$rc" = 0 ] || [ "$rc" -gt 128 ]; do
    l=''; IFS= read -r "${t[@]}" l; rc=$?
    if [ "$rc" -gt 128 ]; then p+=$l
    else
      l=$p$l p=''
      [ "$rc" = 0 ] || [ -n "$l" ] || break
      printf '%s\n' "$l" >> "$o"
      jq -Rc --argjson n "$2" "$PLANTEXT" <<<"$l" >> "$d/events.jsonl" 2> /dev/null
    fi
    [ -z "$cut" ] || continue
    if [ "$rc" -le 128 ] && [[ $l == *'"usage"'* || $l == *'"tokens"'* ]]; then :
    elif [ "$3" = codex ] && { [ -n "$rf" ] || rf=$(rollout "$o"); } && [ -n "$rf" ] && x=$(wc -c < "$rf" 2> /dev/null) && [ "$x" != "$rs" ]; then rs=$x
    else continue; fi
    u=$(planuse "$3" "$4" "$5" "$o") && [ -n "$u" ] && usd=$(printf '[%s]' "$u" | stepsusd) && [ "$usd" != null ] || continue
    jq -en --argjson s "$usd" --argjson c "$6" '$s >= $c' > /dev/null || continue
    cut=1; : > "$d/runs/$2.cap"; kill -TERM "$7" 2> /dev/null
  done
}
# <id> <run>: the pid of the run's CLI (runs/<n>.cli, planrun()) while it lives, else nothing. The CLI is a child of
# the runner, and lives on after a kill of the runner alone, as planwatch() does, which still writes its output.
planclilive() {
  local p ps
  [ -f "$PLANS/$1/runs/$2.cli" ] && read -r p ps < "$PLANS/$1/runs/$2.cli" && p_alive "$p" "$ps" && echo "$p"
  return 0
}
# <id> <run> <dollars left of the cap>: one run, in the background (plango()): its worktree made, its CLI run on the
# prompt plango() saved (runs/<n>.prompt, removed as the run ends) with its output going to runs/<n>.out and its text
# to the events as it comes (planwatch()), the CLI's process and its start in runs/<n>.cli (planclilive()), then the worktree removed and
# the run ended (planfinish()), so a record that says the run ended has no worktree left. A TERM (`plan stop`, which
# ends the whole tree, or planwatch() at the cap) ends the CLI, and the run ends stopped.
planrun() {
  local id=$1 n=$2 d=$PLANS/$1 wt=$CARDS/plans/$1.$2 r cli model effort sha x tx txp tp rc=0 stopped='' st='done' why='' gr='' me=$BASHPID
  trap 'stopped=1' TERM
  r=$(<"$d/plan.json") && jqget "$r" cli cli model model effort effort || return 1
  : > "$d/runs/$n.out"
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  planlocked "$id" planground "$id" "$n" running || return 1
  if ! x=$( { [ -n "$sha" ] || { echo "$BRANCH has no commit"; false; }; } && mkdir -p "$CARDS/plans" \
    && git -C "$MAIN" worktree add -q --detach "$wt" "$sha" 2>&1 < /dev/null && { [ "$cli" != antigravity ] || agyready "$wt" readonly; } && chmod -R a-w "$wt" 2>&1); then
    st=failed why="the read-only worktree could not be made: ${x:0:400}" gr=failed
  else
    # A write that fails here leaves running, which the run's end sets again (planfinish()): the run goes on, as a
    # return would leave its worktree behind. Its error is in runs/<n>.err.
    # The mark goes in before the check, under no lock: a decision saved before the check is seen by it, and one
    # saved after it sees the mark (plangrounded()).
    : > "$d/runs/$n.wt" && planlocked "$id" plangrounded "$id" || :
    exec {tx}> >(planwatch "$id" "$n" "$cli" "$model" "$effort" "$3" "$me"); txp=$!
    ( planexec "$cli" "$model" "$effort" "$wt" ) < "$d/runs/$n.prompt" 1>&"$tx" 2>> "$d/runs/$n.err" & tp=$!
    printf '%s %s\n' "$tp" "$(p_started "$tp")" > "$d/runs/$n.cli"
    [ -n "$stopped" ] || { wait "$tp"; rc=$?; }
    if [ -n "$stopped" ]; then trap '' TERM; kill -TERM -- "-$tp" "$tp" 2>/dev/null; wait "$tp" 2>/dev/null; rc=$?; fi
    exec {tx}>&-; wait "$txp" 2>/dev/null
    if [ "$rc" = 124 ]; then st="timed out" why="the run took more than $PLANLIMIT seconds"
    elif [ "$rc" != 0 ]; then st=failed why="exit $rc: $(tail -n 5 "$d/runs/$n.err" 2>/dev/null | cut -c1-300)"; fi
  fi
  # At the cap, a CLI that had ended well already keeps its answer; a stop is a stop whatever the CLI's exit, and a
  # stop while the worktree was made too.
  if [ -e "$d/runs/$n.cap" ]; then [ "$rc" = 0 ] || { st=stopped why="the run reached the plan's cap: it had \$$3 of it left"; }
  elif [ -n "$stopped" ]; then st=stopped why="stopped by plan stop"; fi
  trap '' TERM
  [ ! -e "$wt" ] || tadrop "$wt"
  rm -f "$d/runs/$n.prompt"
  planlocked "$id" planfinish "$id" "$n" "$st" "$why" "$gr"
}
# <id> [<run>] [<planRev>] [<round>]: its live run ended with the whole tree it started (taend(), lib/testaction.sh), and the run
# ended stopped (planfinish()); its talk, events and earlier runs' files are kept. No lock is held while the tree ends,
# as the runner takes the plan's lock to write its own end. A plan with no live run is left as it is. What it prints is
# the state the run's end event holds (planfinish()): a run whose CLI had ended before the stop reached it is recorded
# by its runner as it ended (done, say), and the stop then says so. The event, not the record, as a resume can start the
# next run once the lock is let go (bug: the stop printed that run's state as the end of the one it stopped). With a run, another live run is refused (exit 2); with a
# planRev, a record at another one (a run started since the caller read it) is refused (exit 2): nothing is stopped,
# and both are checked on the same read the stop acts on. With no run named, a running review round of the plan (its
# latest, round.json, which plan.json does not name) is stopped too, first (prvhalt(), lib/planreview.sh), and the run
# after it when one lives (bug: a live run left the round's seats running). With a round, only that round is stopped:
# while another round runs, it is refused (exit 2), so a stop confirmed for a round that has ended stops no newer one.
planstop() {
  local id=$1 want=${3:-} k=${4:-} r state pid ps n rev l
  r=$(<"$PLANS/$id/plan.json") && jqget "$r" state state pid pid pstart ps run n planRev rev || return 1
  [ -z "$want" ] || [ "$rev" = "$want" ] || { planrevdie "$id" "$rev" "$want"; return; }
  if [ -z "${2:-}" ]; then
    l=$(prvrunning "$id") || return 1
    if [ -n "$k" ]; then
      [ -z "$l" ] || [ "$l" = "$k" ] || { plandie "review round $k is not the running round of plan $id (round $l is); nothing stopped"; return; }
      [ -f "$PLANS/$id/reviews/$k/round.json" ] || { plandie "plan $id has no review round $k; nothing stopped"; return; }
      prvhalt "$id" "$k"; return
    fi
    [ -z "$l" ] || prvhalt "$id" "$l" || return 1
    [ -z "$l" ] || [ "$state" = running ] || return 0
  fi
  [ "$state" = running ] || { echo "conveyor: plan $id has no live run (its last ended $state); nothing changed"; return 0; }
  [ -z "${2:-}" ] || [ "$2" = "$n" ] || { plandie "run $2 is not the live run of plan $id (run $n is); nothing stopped"; return; }
  ! p_alive "$pid" "$ps" || taend "$pid"
  l=$(planclilive "$id" "$n"); [ -z "$l" ] || taend "$l" # the CLI of a run whose runner was killed alone
  [ ! -e "$CARDS/plans/$id.$n" ] || tadrop "$CARDS/plans/$id.$n"
  planlocked "$id" planfinish "$id" "$n" stopped "stopped by plan stop" || return 1
  state=$(jq -rn --argjson n "$n" '[inputs | select(.run == $n and .kind == "end") | .state] | last // "running"' "$PLANS/$id/events.jsonl") || return 1
  if [ "$state" = stopped ]; then echo "conveyor: plan $id: run $n stopped"
  else echo "conveyor: plan $id: run $n ended $state before the stop reached it; nothing stopped"; fi
}
# <id> <decision> <option | none>: the owner's pick, the option's id as the chosen of the decision saved as
# decision/<decision> (prvput(), lib/planreview.sh: one more planRev and the latest round stale); none takes the
# chosen key away (also a null or empty one), and a pick that leaves the decision as it is changes nothing. Refused
# (exit 2), with nothing changed: a running turn (its end saves the decision blocks of its answer, plandecsave()), a
# decision the plan does not have (plandecnames()) or not of the form (plandecread()), and an option the decision does
# not have. The caller holds the plan's lock and checks a --rev (planat()), so no turn starts between the checks and
# the write.
planpick() {
  local id=$1 dec=$2 opt=$3 state x y
  state=$(jq -r '.state' "$PLANS/$id/plan.json") || return 1
  [ "$state" != running ] || { plandie "a turn is running: pick again when it ends; nothing changed"; return; }
  x=$(plandecnames "$PLANS/$id") || return 1
  [[ $'\n'$x$'\n' == *$'\n'"$dec"$'\n'* ]] || { plandie "plan $id has no decision $dec; nothing changed"; return; }
  x=$(plandecread "$PLANS/$id/artifacts/decision/$dec") || return 1
  [ "$x" != null ] || { plandie "the decision $dec is not of the form of a decision; nothing changed"; return; }
  [ "$opt" = none ] || jq -e --arg o "$opt" 'any(.options[]; .id == $o)' <<<"$x" > /dev/null \
    || { plandie "the decision $dec has no option $opt: it has $(jq -r '[.options[].id] | join(", ")' <<<"$x"); nothing changed"; return; }
  y=$(jq -c --arg o "$opt" 'if $o == "none" then del(.chosen) else .chosen = $o end' <<<"$x") || return 1
  [ "$y" != "$x" ] || { echo "conveyor: plan $id: the decision $dec has the choice $opt already; nothing changed"; return 0; }
  prvput "$id" decision "$dec" "$y"
}
# --cli <cli> --model <model> --effort <effort> [--usd <dollars>] <message file | ->: a new plan, its first run
# started; prints its id.
planstart() {
  local cli='' model='' effort='' cap=$PLANUSD0 m id
  while [ $# -gt 1 ]; do
    case $1 in
      --cli) cli=$2 ;; --model) model=$2 ;; --effort) effort=$2 ;; --usd) cap=$2 ;;
      *) plandie "plan start takes --cli, --model, --effort and --usd, then the message file, not $1; nothing started"; return ;;
    esac
    shift 2
  done
  [ $# = 1 ] || { plandie "plan start needs the message file, or - for stdin, at its end; nothing started"; return; }
  [[ $cap =~ ^[0-9]+(\.[0-9]+)?$ ]] && jq -en --argjson c "$cap" '$c > 0' > /dev/null || { plandie "--usd is a number of dollars above 0, not $cap; nothing started"; return; }
  planseat "$cli" "$model" "$effort" || return
  m=$(planmsg "$1") || return
  planhome || return 1
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  ( exec {PIX}>>"$PLANS/index.lock" && flock "$PIX" && mkdir "$PLANS/$id" \
    && jq -cn --arg id "$id" --arg c "$cli" --arg m "$model" --arg e "$effort" --argjson u "$cap" --arg now "$(clock)" \
      '{id: $id, planRev: 0, cli: $c, model: $m, effort: $e, planusd: $u, state: "new", run: 0, pid: null, pstart: null, created: $now, updated: $now, reason: null}' > "$PLANS/$id/plan.json" ) \
    || { plandie "the plan's folder could not be made; nothing started" 1; return; }
  planlocked "$id" plango "$id" "$m" "" seated || return
  echo "$id"
}
# <id>: what the plan has saved after its record, as the Board's Plan stepper reads it
# (parts/ct-shell-rules.js planSaved): {decision, mockup, review, filed}, each true when the Decisions tick is
# (plandecticked()), a mockup artifact
# (or a decision batch that needs none: one the filing takes, pfbatch(), commands/plan-file.sh, that names no mockup
# and has no `Mockup lines:` line outside fenced blocks, pfuiats()), a latest review round done, not stale and of the plan's artifacts now
# (its key's artifactManifestSha, prvmanifest(), lib/planreview.sh: a turn of talk alone, which raises planRev, leaves
# it valid), and a filing journal done (commands/plan-file.sh).
plansaved() {
  local d=$PLANS/$1 f n b m dec mk=false rv=false fl=false
  dec=$(plandecticked "$1") || return 1
  for f in "$d"/artifacts/mockup/*; do if [ -f "$f" ]; then mk=true; break; fi; done
  if [ "$mk" = false ] && [ -f "$d/artifacts/decision/batch" ] && b=$(pfbatch "$d/artifacts/decision/batch") && [ -n "$b" ] \
    && jq -e '.mockup == null' <<<"$b" > /dev/null && [ "$(pfuiats "$b" 2> /dev/null)" = '[]' ]; then mk=true; fi
  n=$(prvlast "$1")
  if [ "$n" -gt 0 ] && m=$(prvmanifest "$d/artifacts") && jq -e --arg a "$(p_sha256 <<<"$m")" '.state == "done" and .stale != true and .key.artifactManifestSha == $a' \
    "$d/reviews/$n/round.json" > /dev/null 2>&1; then rv=true; fi
  if jq -e '.state == "done"' "$d/filing/journal.json" > /dev/null 2>&1; then fl=true; fi
  jq -cn --argjson a "$dec" --argjson b "$mk" --argjson c "$rv" --argjson e "$fl" '{decision: $a, mockup: $b, review: $c, filed: $e}'
}
# <id>: the Decisions tick, true when the plan has 1 decision or more of the form (plandecisions(): JSON that decwhy,
# jq/plandecision.jq, takes; the files batch and plan, in any case, not counted) and each of them has a chosen, else
# false. plansaved() gives it, and a draft turn needs it (plango()).
plandecticked() {
  local dec
  dec=$(plandecisions "$1") && jq '[.decisions, .names] | transpose | map(select(.[0] != null and (.[1] | ascii_downcase | IN("batch", "plan") | not)) | .[0])
    | length > 0 and all(.chosen | type == "string" and . != "")' <<<"$dec"
}
# <id>: the plan's mockup artifacts as the Board's Mockup lab reads them (parts/plan-mockup.js versionsOf), a JSON
# array of {name, sha256}, the one written last at the end (by mtime, then name); [] with none.
planmockups() {
  local f s t m
  m=$(for f in "$PLANS/$1"/artifacts/mockup/*; do
    [ -f "$f" ] || continue
    t=$(p_mtimens "$f") && s=$(p_sha256 < "$f") && jq -cn --arg n "${f##*/}" --arg s "$s" --arg t "$t" '{name: $n, sha256: $s, t: $t}' || exit 1
  done) || return 1
  jq -cs 'sort_by(.t, .name) | map(del(.t))' <<<"$m"
}
# <file>: a decision's text read as JSON, or null when it is not JSON or not of the form of a decision (decwhy,
# jq/plandecision.jq), as plandecisions() lists it and planpick() picks from it.
plandecread() { jq -Rsc "$PLANDECJQ"'try (fromjson | if decwhy == null then . else null end) catch null' "$1"; }
# <id>: its decisions as the Board's Decisions stage reads them (parts/plan-decisions.js decisionsOf), a JSON object
# {decisions, names, shas}: decisions the text of each decision (plandecnames()) by name, read as JSON, or null when it
# is not JSON or not of the form of a decision (decwhy, jq/plandecision.jq); names each one's <name>, in the same order
# (a review quotes a decision as decision/<name>); shas the sha256 of each one's file, in the same order, as a round's
# manifest gives it (prvmanifest(), lib/planreview.sh), so the Board can tell a decision a round reviewed from one
# saved again since.
plandecisions() {
  local x s out=() names=() shas=()
  while IFS= read -r x; do
    out+=("$(plandecread "$PLANS/$1/artifacts/decision/$x")") || return 1
    s=$(p_sha256 < "$PLANS/$1/artifacts/decision/$x") || return 1
    names+=("$x") shas+=("$s")
  done < <(plandecnames "$PLANS/$1")
  [ ${#out[@]} -gt 0 ] || { echo '{"decisions":[],"names":[],"shas":[]}'; return 0; }
  printf '%s\n' "${out[@]}" | jq -cs --argjson n "${#names[@]}" --args '{decisions: ., names: $ARGS.positional[:$n], shas: $ARGS.positional[$n:]}' "${names[@]}" "${shas[@]}"
}
# <id>: the plan's latest review round as the Board's Review plan reads it (parts/plan-review.js roundOf), its
# round.json whole (lib/planreview.sh) with decisionIds: each name its packet saved a decision as (plandecnames()), to
# the id that decision had then (a decision of no text id, or not JSON, left out), so a quote of decision/<name> links
# the decision the round reviewed, not one saved under that name since; and manifest: its packet's manifest.json (the
# sha256 of each artifact it reviewed, prvmanifest(), lib/planreview.sh), null when it has none or it is no JSON array,
# which the Board's Decisions rail compares with plandecisions()'s shas to mark a decision revisit. null with no round,
# or one that is no JSON object.
planround() {
  local n d x r mf ids='{}'
  n=$(prvlast "$1") d=$PLANS/$1/reviews/$n
  [ "$n" -gt 0 ] && r=$(jq -ce 'objects' "$d/round.json" 2> /dev/null) || { echo null; return 0; }
  while IFS= read -r x; do
    ids=$(jq -Rsc --argjson m "$ids" --arg n "$x" '(try fromjson catch null) as $x
      | if ($x | type) == "object" and ($x.id | type) == "string" then $m + {($n): $x.id} else $m end' "$d/packet/artifacts/decision/$x") || return 1
  done < <(plandecnames "$d/packet")
  mf=$(jq -Rsc 'try (fromjson | arrays) catch null // null' "$d/packet/manifest.json" 2> /dev/null) && [ -n "$mf" ] || mf=null
  # The round and its manifest go to jq on stdin, not as an argument: a manifest of many artifacts is over Linux's
  # limit for one argument (128 KiB), and jq could not start.
  printf '%s\n%s\n' "$r" "$mf" | jq -cs --argjson m "$ids" '.[0] + {decisionIds: $m, manifest: .[1]}'
}
# The mean cost of one review seat on this host by its CLI, model and effort, as the Board's Review plan estimates the
# next round's seats: a JSON array of {cli, model, effort, usd, n (the seats it is the mean of)}, from the ledger's
# review seat lines (prvspend()) with a price above 0 (a seat whose output reached no model costs 0); [] with none.
planseatusd() {
  [ -s "$PLANS/spend.jsonl" ] || { echo '[]'; return 0; }
  jq -sc '[.[] | objects | select(.review != null and (.usd | type) == "number" and .usd > 0) | {cli, model, effort, usd}]
    | group_by([.cli, .model, .effort]) | map(.[0] + {usd: (map(.usd) | add / length), n: length})' "$PLANS/spend.jsonl"
}
# <id>: the plan's batch as the Board's stage 5 reads it (parts/plan-file.js batchOf), a JSON array of {at, title,
# body, ui, mockupLines, mockupRanges, batchMockup, batchMockupSha, seen, section, approved, benefit} in order: the batch its filing
# froze (filing/batch.json, commands/plan-file.sh) once a filing has begun, else its decision batch while that is of
# the form a filing takes (PFOK) and the plan and mockup it names are stored; "refused" for a stored decision batch
# that is not, so the Board sends you to
# the preflight for the validator's refusal; null with neither. Each title and body is as `plan file` files it
# (heldform() with the plan's line, then ghnamed(), lib/issues.sh: each `Depends on: @<k>` of an issue the journal has
# filed as its number); ui is the journal's (a child with a `Mockup lines:` line outside fenced blocks, pfuiats(), of
# a batch with a mockup), mockupLines that line of a UI child (pfuilines()), else null, and mockupRanges its ranges in
# the batch's mockup (pfuiranges()), else null; batchMockup is the name of the mockup the batch names, or null, and
# batchMockupSha its sha256 (the frozen copy's once a filing has begun, so a mockup saved again under that name is not
# taken for it), or null; seen,
# section and approved (approvals > 0) are the engine's reading of its visible change (SEE, lib/prompts.sh); benefit is
# hold (benefitwait, lib/benefit.sh, as the pick reads the filed text: a claim of no live benefit outside a code fence
# with no approval line outside one, or a claim in a text the fence reader refuses), missing (no `Benefit:` or
# `Guards:` line with text, as heldcheck() refuses, commands/parts.sh) or ok.
planbatch() {
  local d=$PLANS/$1 b p line mk mn ms='' mf ui rs='[]' x k t y tb=() ns=() out=()
  if [ -f "$d/filing/batch.json" ]; then
    b=$(<"$d/filing/batch.json") && line=$(jq -r '"Plan: \(.plan.name) \(.plan.sha256[0:12])"' <<<"$b") || return 1
    mn=$(jq -r '.mockup.name // empty' <<<"$b") && ms=$(jq -r '.mockup.sha256 // empty' <<<"$b") && mf=$d/filing/mockup.html || return 1
    [ ! -f "$d/filing/journal.json" ] || x=$(jq -r '.issues[] | select(.state == "filed") | .number' "$d/filing/journal.json") || return 1
    [ -z "${x:-}" ] || mapfile -t ns <<<"$x"
  else
    [ -f "$d/artifacts/decision/batch" ] || { echo null; return 0; }
    # The filing's own reader (pfbatch, commands/plan-file.sh): a batch it refuses is refused here, not an error of the list.
    b=$(pfbatch "$d/artifacts/decision/batch") || b=''
    p=$(jq -r '.plan // empty' <<<"${b:-null}") && mn=$(jq -r '.mockup // empty' <<<"${b:-null}") && mf=$d/artifacts/mockup/$mn || return 1
    [ -n "$b" ] && [ -f "$d/artifacts/decision/$p" ] && { [ -z "$mn" ] || [ -f "$mf" ]; } || { echo '"refused"'; return 0; }
    line="Plan: $p $(p_sha256 < "$d/artifacts/decision/$p" | cut -c1-12)"
    [ -z "$mn" ] || ms=$(p_sha256 < "$mf") || return 1
  fi
  # Each title and body to a NUL (jq -j), as $(...) would drop a body's last line ends.
  mk=$(jq '.mockup != null' <<<"$b") && x=$(jq '.issues | length' <<<"$b") && mapfile -d '' tb < <(jq -j '.issues[] | .title, "\u0000", .body, "\u0000"' <<<"$b") \
    && [ ${#tb[@]} = $((2 * x)) ] || return 1
  for ((k = 0; k < x; k++)); do
    heldform t y "${tb[2 * k]}" "${tb[2 * k + 1]}" "$line" "${ns[@]:0:k}"
    ghnamed t "$t"; ghnamed y "$y"; out+=("$t" "$y")
  done
  x=$(printf '%s\0' "${out[@]}" | jq -Rsc 'split("\u0000")[:-1] | [range(0; length; 2) as $i | {at: ($i / 2 + 1), title: .[$i], body: .[$i + 1]}]') \
    && x=$(benefitmarked "$x" 2> /dev/null) || return 1
  ui='[]'; [ "$mk" = false ] || { ui=$(pfuilines "$b") && rs=$(pfuiranges "$ui" "$mf"); } || return 1 # a fenced `Mockup lines:` line is an example
  jq -c --argjson mk "$mk" --argjson ui "$ui" --argjson rs "$rs" --arg mn "$mn" --arg ms "$ms" "$SEE$BENEFIT"'map(($mk and .at > 1 and $ui[.at - 1] != null) as $u | {at, title, body} + {ui: $u,
    mockupLines: (if $u then $ui[.at - 1] else null end), mockupRanges: (if $u then $rs[.at - 1] else null end),
    batchMockup: (if $mk then $mn else null end), batchMockupSha: (if $mk then $ms else null end), seen: seen, section: section, approved: (approvals > 0),
    benefit: (if (.body | benefitclaims) and (.benefitmarked | type != "string" or (benefitclaims and (benefitapproves | not))) then "hold"
      elif .body | test("(^|\n)[ \t]*(Benefit|Guards):[ \t]*[^[:space:]]") then "ok" else "missing" end)})' <<<"$x"
}
# <id>: the plan's filing journal as the Board's stage 5 reads it (parts/plan-file.js filingOf): {state, reason,
# running, issues: [{at, title, state, url, number, ready, attached, ui, mockup}]}, running true while the filing
# command its journal names runs (a filing whose command ended is stopped by the next `plan file`, pfclaim()), mockup
# true once the UI child's mockup is stored; null with no journal.
planfiling() {
  local j=$PLANS/$1/filing/journal.json st pid ps r=false
  [ -f "$j" ] || { echo null; return 0; }
  jqget "$(<"$j")" state st pid pid pstart ps || return 1
  [ "$st" != filing ] || ! p_alive "$pid" "$ps" || r=true
  jq -c --argjson r "$r" '{state, reason, running: $r, issues: [.issues[] | {at, title, state, url, number, ready, attached, ui, mockup: (.mockup != null)}]}' "$j"
}
# <id>: true when the plan's newest start event has sharedAccount (its run spends the cards' Claude account, plango()),
# else false, as the Board's Plan page reads it after a reload. A line still being added is not JSON yet: it is
# skipped, so the list does not fail while a run starts.
planshared() {
  local e=$PLANS/$1/events.jsonl
  [ -f "$e" ] || { echo false; return 0; }
  jq -Rs 'split("\n") | map(fromjson? | select(type == "object" and .kind == "start")) | last | .sharedAccount == true' "$e"
}
# <id>: the plan's title as JSON, the first line of the first user message of its talk (no CR of a CRLF ending),
# PLANTITLE characters at most;
# null when the talk has no user message. A line that is not JSON is skipped, as planshared() does.
plantitle() {
  local m=$PLANS/$1/messages.jsonl
  [ -f "$m" ] || { echo null; return 0; }
  jq -Rn --argjson k "$PLANTITLE" 'first(inputs | fromjson? | select(type == "object" and .role == "user") | .text | strings) // null
    | if . == null then . else split("\n")[0] | rtrimstr("\r") | .[0:$k] end' "$m"
}
# The plans, newest first, as one JSON array of their records, each with spent (planspent()), saved (plansaved()),
# mockups (planmockups()), decisions, decisionNames and decisionShas (plandecisions()), round (planround()), seatsMax (PRVSEATS, the most reviewers a
# review takes) and seatUsd (planseatusd()), the last three for the Board's Review plan, batch (planbatch()) and filing
# (planfiling()), sharedAccount (planshared()), batchFresh (planbatchfresh()), title (plantitle()), runUsd (planrunusd()), pins (planpins()),
# ground (the record's, pending when it has none); [] with none. Each goes to jq on stdin, not as an argument: a round's findings and reasons have no
# bound, a batch of 40 long bodies is over Linux's limit for one argument (128 KiB), and jq could not start.
# The reads hold the index lock shared, and each writer of a plan holds it (planlocked()), so each value of a plan is
# of one state of it. Bug: a pick between two reads gave a planRev with the decisions of before it, so a `plan pick
# --rev` made on that list wrote over the newer choice; or a Decisions tick that its decisions did not give.
planlist() {
  local f id u b out=()
  [ -d "$PLANS" ] || { echo '[]'; return 0; }
  u=$(planseatusd) || return 1
  (
    exec {PIX}>>"$PLANS/index.lock" && flock -s "$PIX" || exit 1
    for f in "$PLANS"/*/plan.json; do
      [ -f "$f" ] || continue
      id=${f%/plan.json}; id=${id##*/}
      b=$(cat "$f" && planspent "$id" && plansaved "$id" && planmockups "$id" && plandecisions "$id" && planround "$id" && planbatch "$id" && planfiling "$id" && planshared "$id" \
        && planbatchfresh "$id" && plantitle "$id" && planrunusd "$id" && planpins "$id") \
        && out+=("$(jq -cs --argjson x "$PRVSEATS" --argjson u "$u" 'if length == 13 then .[0] + {ground: (.[0].ground // "pending"), spent: .[1], saved: .[2], mockups: .[3], decisions: .[4].decisions, decisionNames: .[4].names, decisionShas: .[4].shas, round: .[5],
          seatsMax: $x, seatUsd: $u, batch: .[6], filing: .[7], sharedAccount: .[8], batchFresh: .[9], title: .[10], runUsd: .[11], pins: .[12]} else error("not 13 values") end' <<<"$b")") \
        || exit 1
    done
    [ ${#out[@]} -gt 0 ] || { echo '[]'; exit 0; }
    printf '%s\n' "${out[@]}" | jq -cs 'sort_by(.created) | reverse'
  )
}
# <subcommand> <its arguments>: the one plancmd names; a wrong form is refused (exit 2) with the forms conveyor.sh's
# command table gives (`conveyor.sh` with no command prints them).
plancmd() {
  local c=${1:-} m run='' rnd='' rs='' ks=''
  shift
  [ ! -d "$PLANS" ] || planhome || { plandie "the plans folder $PLANS could not be made open to its owner alone; nothing done" 1; return; }
  case $c:$# in
    start:*) planstart "$@" ;;
    list:0) planlist ;;
    rename:4 | step:2 | step:8 | mockup:2 | draft:1 | draft:3 | resume:1 | resume:3 | stop:[1-5] | pick:3 | pick:5 | review:[1-9]* | artifact:4 | pins:2 | decide:[3-8] | gate:1 | preflight:1 | file:[1-5])
      planok "$1" || { plandie "$1 is no plan of this host; nothing changed"; return; }
      # A stop's run is its last word when it has two or four: `stop <id> [--rev <planRev>] [<run> | --round <n>]`; a
      # --round <n> ends it when it has three or five, and is taken off before the rest is read. Each given is checked
      # as given (rs, ks), so an empty one is refused, not read as none (bug: `--round ""` stopped each live run).
      if [ "$c" = stop ]; then
        m=' [<run> | --round <n>]'
        if (($# % 2)) && [ $# -ge 3 ] && [ "${*: -2:1}" = --round ]; then rnd=${!#} ks=1; set -- "${@:1:$#-2}"
        elif ! (($# % 2)); then run=${!#} rs=1; fi
      fi
      [[ $c != resume && $c != stop && $c != draft || $# = 1 || ($c = stop && $# = 2 && -z $ks) || ($2 = --rev && $3 =~ ^(0|[1-9][0-9]{0,8})$) ]] \
        || { plandie "plan $c takes <id> [--rev <planRev>]$m, not: $*"; return; }
      [[ $c != pick || $# = 3 || ($4 = --rev && $5 =~ ^(0|[1-9][0-9]{0,8})$) ]] \
        || { plandie "plan pick takes <id> <decision> <option | none> [--rev <planRev>], not: $*; nothing changed"; return; }
      # A filing's --rev comes first, then pfclaim()'s own words; with no --rev, a fourth word is refused there.
      [[ $c != file || ${2-} != --rev || ${3-} =~ ^(0|[1-9][0-9]{0,8})$ ]] \
        || { plandie "plan file takes <id> [--rev <planRev>] [--found <issue link> | --not-filed], not: $*; nothing filed"; return; }
      # A step's seat is whole, each word given, or none: an empty one is refused, not read as the plan's own.
      [[ $c != step || $# = 2 || ($2 = --cli && $4 = --model && $6 = --effort && -n $3 && -n $5 && -n $7) ]] \
        || { plandie "plan step takes <id> [--cli <cli> --model <model> --effort <effort>] <message file | ->, not: $*; nothing started"; return; }
      [ -z "$rs" ] || [[ $run =~ ^[1-9][0-9]{0,8}$ ]] || { plandie "a run is a number from 1, not \"$run\"; nothing stopped"; return; }
      [ -z "$ks" ] || [[ $rnd =~ ^[1-9][0-9]{0,8}$ ]] || { plandie "a review round is a number from 1, not \"$rnd\"; nothing stopped"; return; }
      case $c in
        rename) planrename "$@" ;;
        step) m=$(planmsg "${!#}") || return; planlocked "$1" plango "$1" "$m" "" "" "${3:-}" "${5:-}" "${7:-}" ;;
        mockup) m=$(planmsg "$2") || return; planlocked "$1" plango "$1" "$m" mockup ;;
        draft) m=$(plandraftmsg) || return; planlocked "$1" planat "$1" "${3:-}" plango "$1" "$m" draft ;;
        resume) planlocked "$1" planat "$1" "${3:-}" plango "$1" "" ;;
        stop) planstop "$1" "$run" "${3:-}" "$rnd" ;;
        pick) planlocked "$1" planat "$1" "${5:-}" planpick "$1" "$2" "$3" ;;
        review) prvreview "$@" ;;
        artifact) prvartifact "$@" ;;
        pins) planpinsput "$@" ;;
        decide) prvdecide "$@" ;;
        gate) prvgate "$1" ;;
        preflight) pfpreflight "$1" ;;
        file) pffile "$@" ;;
      esac ;;
    *) plandie "plan takes start, step <id> [--cli <cli> --model <model> --effort <effort>] <message file>, mockup <id> <message file>, draft <id> [--rev <planRev>], rename <id> --rev <planRev> -, resume <id> [--rev <planRev>], stop <id> [--rev <planRev>] [<run> | --round <n>], pick <id> <decision> <option | none> [--rev <planRev>], list, review <id> --seat ..., artifact <id> decision|mockup <name> <file>, pins <id> <file>, decide <id> <finding> accept|defer|decline|open [<reason file>] [--round <n> [--decided <k>]], gate <id>, preflight <id> or file <id> [--rev <planRev>] [--found <issue link> | --not-filed], not: ${c:-nothing}${*:+ $*} (conveyor.sh with no command prints each form); nothing changed" ;;
  esac
}
