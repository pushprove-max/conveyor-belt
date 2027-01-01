# SPDX-License-Identifier: Apache-2.0
PLANFILINGFAIL='the draft fails a check of its filing:'
planlastline() {
  [ ! -f "$PLANS/$1/messages.jsonl" ] || tail -n 1 "$PLANS/$1/messages.jsonl"
}
planlastanswer() {
  jq -enc 'last(inputs | select(.role == "assistant" and .formatError != null))
    | select(.draftFrom.of and (.text | type == "string"))' "$PLANS/$1/messages.jsonl"
}
# <cli> <model> <effort>: 0 when a plan may run on them, else why not (exit 2). The CLI one of CLINAMES and installed
# here (hostclis(), MISSING); a well-formed model name (OpenCode: opencode:<provider>/<model>, Antigravity: agy slug
# shape); the effort one that model takes (modeleffs(): an Antigravity model's are those the host's report lists it
# with, else EFFORTS). No list restricts which models a plan may run on.
# A Claude plan runs on an account free of the cards' guard, else on the cards' own while the guard lets them go on
# (planacct()); PLANSHARED is set (1) for the cards' own, read by planlaunch() for the start event.
planseat() {
  local hc x es
  [[ -n $1 && " $CLINAMES " == *" $1 "* ]] || { plandie "a plan runs on ${CLINAMES// /, }, not ${1:-no CLI}; nothing started"; return; }
  modelname "$2" || { plandie "\"$2\" is no model name; nothing started"; return; }
  case $1 in
    opencode) [[ $2 =~ ^opencode:[^/[:space:]]+/[^[:space:]]+$ ]] || { plandie "an OpenCode model is named opencode:<provider>/<model>, not $2; nothing started"; return; } ;;
    antigravity) [[ $2 =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]] || { plandie "\"$2\" is no agy model; nothing started"; return; } ;;
  esac
  hc=$(hostclis) || { plandie "the models in force could not be read; nothing started"; return; }
  if [ "$1" = antigravity ]; then
    x=$(climodels antigravity 2>/dev/null) && [ -n "$x" ] && hc=$(jq -c --argjson l "$x" '.antigravity = $l' <<<"$hc") || :
  fi
  x=$(jq -rn --argjson h "$hc" --arg c "$1" --arg m "$2" "$MISSING"'{model: $m, agent: $c} | missing($h) // empty') || return 1
  [ -z "$x" ] || { plandie "$x; nothing started"; return; }
  es=$(jq -cn --arg a "$1" --arg m "$2" --argjson e "$EFFORTS" --argjson h "$hc" "$MODELCAT"'$m | modeleffs($a; $e; $h)') || return 1
  jq -en --argjson e "$es" --arg x "$3" '$e | index($x)' > /dev/null || { plandie "$2 takes the effort $(jq -r 'join(", ")' <<<"$es"), not ${3:-none}; nothing started"; return; }
  PLANSHARED=''
  [ "$1" != claude ] || { x=$(planacct) || { plandie "$x; nothing started"; return; }; }
  [[ $x != *$'\n'shared ]] || PLANSHARED=1
}

# Resume from the last line. An edit can leave a resend or repair with nothing to send.
planresumemode() {
  local mode fresh
  mode=$(jq -ers --arg request "$3" "$PLANREPAIRPOINTS"' .[0] as $plan | .[1] |
    (if $request == "resend" then "resend"
     elif .role == "user" then
       if has("mode") then .mode
       elif $plan.mockupRun == $plan.run then "mockup" elif $plan.draftRun == $plan.run then "draft" else "" end
     elif .role == "assistant" and $plan.state == "failed" and .run == $plan.run and .run == $plan.repairRun then "repair"
     elif .role == "assistant" and $plan.state == "failed" and .run == $plan.run and .formatError != null then "resend"
     else "" end)
    | if . == "resend" and all($plan.draftPoints[]?; .kind != "unreadable") then "draft"
      elif . == "repair" and all($plan | repairpoints[]; .issue == null) then "draft"
      else . end' <<<"$1 $2") || return 1
  # A changed pick leaves the old issue numbers in draftPoints.
  if [ "$mode" = repair ]; then
    fresh=$(planbatchfresh "$4") || return 1
    [ "$fresh" = true ] || mode=draft
  fi
  printf '%s\n' "$mode"
}

# <id> <message, or "" to run the last one again>: the next run of the plan started, in the background. The caller
# holds the plan's lock. Refused (exit 2) while a run lives, when the plan has spent its cap or a run's spend has no
# price, when the host no longer offers the plan's seat (planseat(): a Claude plan on the cards' account while the
# guard holds them back, an Antigravity effort agy no longer lists its model with), when a new message follows a turn
# with no answer, or when resume has no unanswered turn or unreadable draft to retry.
# The run is given what is left of the cap (planwatch()).
# Its start event has sharedAccount: true when the run spends the cards' account (PLANSHARED, set by planseat()).
# [mockup]: the run is a mockup turn (`plan mockup`): the record's mockupRun names it, and the HTML document of its
# answer is saved as the plan's next mockup version (planmocksave()). A resume of a mockup turn that has no answer is a mockup turn too.
# [draft]: the run is a draft turn (`plan draft`): the record's draftRun names it, and its answer is saved as the
# plan and its batch (plandraftsave()); refused (exit 2) while the Decisions tick is false (plandecticked()), also
# at the resume of a draft turn, which is a draft turn too.
# [resend]: reformat the saved answer using the inputs of its original draft turn.
# [repair] [selection]: check the Board selection before sending the named issues in a fresh turn.
# [<mockup, draft or ""> seated]: the seat is not checked again, as plan start checked it before it saved the record
# (planstart()). Bug: agy's list, asked a second time, could fail after the record was saved, and the plan stayed.
# [<cli> <model> <effort>] (args 5 to 7, step, draft or resume): the run is on that seat, checked as above, and the record
# keeps it for the plan's later runs; a refused run keeps the plan's seat. Bug: the Board's /model on an open plan
# could not move its next turn off the plan's first seat.
# A plan of state seeded (planseed()) has no message and no run: its first step or draft is run 1, of kind start.
plango() {
  local id=$1 d=$PLANS/$1 r state pid ps n cap s last p cli model effort left mk=${3:-} df='' dv='' why='' dm lt decs bad
  r=$(<"$d/plan.json") && jqget "$r" state state pid pid pstart ps run n planusd cap cli cli model model effort effort || return 1
  [ "$state" != running ] || ! p_alive "$pid" "$ps" || { plandie "plan $id has a live run, $n; nothing started"; return; }
  # A run whose runner ended before it did (killed alone): refused while its CLI lives, else ended failed, its spend
  # priced (planfinish()), its worktree removed, before the next. Bug: the next run started beside the old CLI, and the
  # old run had no ledger line; then its worktree was left under the cards folder.
  if [ "$state" = running ]; then
    p=$(planclilive "$id" "$n")
    [ -z "$p" ] || { plandie "run $n of plan $id lost its runner, but its CLI (process $p) still runs: stop it (plan stop $id); nothing started"; return; }
    planwtdrop "$CARDS/plans/$id.$n"
    planfinish "$id" "$n" failed "its runner ended before the run did" || return 1
  fi
  # Publication can fail after the user line is saved. Only older lines need the published run's mode.
  local line msg=$2
  line=$(planlastline "$id") || return 1
  last=$(jq -r '.role // empty' <<<"$line") || return 1
  if [[ -z $msg && ( -z $mk || $mk = resend ) ]]; then
    mk=$(planresumemode "$r" "$line" "$mk" "$id") || return 1
    if [[ ${3:-} = resend && $mk != resend ]]; then
      [ "$last" != user ] || mk=resume
      plandie "Plan $id has no unreadable answer to resend. Run plan $mk $id."
      return
    fi
  fi
  local answer='' meta="{\"mode\":\"$mk\"}"
  if [ "$mk" = repair ]; then
    if [[ ${3:-} = repair || $last = assistant ]]; then msg="Fix the open draft points."; fi
    answer=$(planrepairinput "$id" "${3:+${4:-}}") || return
  elif [ "$mk" = resend ]; then
    if [[ ${3:-} = resend || $last = assistant ]]; then msg="Send the draft again with its format corrected."; fi
    answer=$(planlastanswer "$id") ||
      { plandie "Cannot read the saved draft answer in messages.jsonl for plan $id." 1; return; }
  elif [ "$mk" = draft ]; then
    decs=$(plandecisions "$id") && s=$(plandecticked "$id" "$decs") || return 1
    if [ "$s" != true ]; then
      bad=$(jq -r "$PLANDECOWN"'owndecs | map(select(.[0] == null) | .[1]) | join(", ")' <<<"$decs") || return 1
      [ -z "$bad" ] || { plandie "each decision needs a choice first: plan $id has a decision that cannot be read: $bad. Save each one again (plan artifact $id decision <name> <file>); nothing started"; return; }
      plandie "each decision needs a choice first: plan $id has no decision and no spec, or a decision with no choice (plan pick); nothing started"
      return
    fi
    # Each draft turn, a resume too, needs the rules of form (plandraftmsg()); a resume after a failed check sends them.
    dm=$(plandraftmsg) && meta=$(plandraftonly "$dm") || return
    meta=$(jq -cn --arg x "$meta" '{mode: "draft", draftOnly: $x}') || return 1
    [[ -n $msg || $last != assistant ]] || msg=$dm
    # What the draft is given, taken under the lock before its prompt is read: an artifact saved while it runs makes
    # its batch stale (draftOf), and its batch names this mockup. Bug: the save hashed and named the artifacts as they
    # were at its end, so a mockup stored during the turn gave a fresh batch of a version the planner never read.
    dv=$(planmockvs "$d" | tail -n 1) || return 1
    if [ -n "$dv" ]; then
      dv=v$dv
    else
      local mh
      mh=$(planmockfromdec "$id") || return 1
      if [ -n "$mh" ]; then
        dv=decisions
        prvput "$id" mockup "$dv" "$mh" > /dev/null || return 1
      else
        rm -f "$d/artifacts/mockup/decisions" || return 1
      fi
    fi
    df=$(plandraftof "$id") || return 1
  fi
  s=$(planspent "$id") || return 1
  [ "$s" != null ] || { plandie "the spend of a run of plan $id has no price, so its cap of \$$cap cannot be held; nothing started"; return; }
  left=$(jq -n --argjson s "$s" --argjson c "$cap" '$c - $s') || return 1
  jq -en --argjson l "$left" '$l > 0' > /dev/null || { plandie "plan $id has spent \$$s of its cap of \$$cap; nothing started"; return; }
  [ -z "${5:-}" ] || { cli=$5 model=$6 effort=$7; }
  # jqget() reads a missing key as null: a plan seeded with no seat has none until its first turn gives one.
  [ "$cli" != null ] || { plandie "plan $id has no CLI, model and effort yet: give --cli, --model and --effort to plan step or plan draft (or to plan resume, when a message waits); nothing started"; return; }
  [ "${4:-}" = seated ] || planseat "$cli" "$model" "$effort" || return
  # Give a failed check's reason in the next draft's user line or the short resend prompt.
  [[ $mk != draft && $mk != resend ]] || why=$(jq -r --argjson n "$n" --arg filing "$PLANFILINGFAIL" '(.reason // "") as $w
    | if .draftRun == $n and .state == "failed" and (
        ($w | startswith($filing))
        or ($w | startswith("the answer has "))
        or ($w | startswith("its plan block "))
        or ($w | startswith("its issues block "))
        or ($w | startswith("the batch of the draft is not "))
      ) then $w[:600] | rtrimstr(".") else "" end' <<<"$r") || return 1
  [[ $mk != draft || -z $why ]] || why="Your last draft failed this check: $why. Write the plan and its issues again so that this check passes."$'\n\n'
  if [ -n "$msg" ]; then
    [ "$last" != user ] || { plandie "the last turn of plan $id has no answer: resume it (plan resume $id); nothing started"; return; }
    planline "$((n + 1))" user "$why$msg" "$meta" >> "$d/messages.jsonl" || return 1
  else
    [ -n "$last" ] || { plandie "plan $id has no turn yet: send the first message (plan step $id <message file>) or start its draft (plan draft $id); nothing started"; return; }
    [ "$last" = user ] || { plandie "the last turn of plan $id has its answer: send a new message (plan step $id <message file>); nothing started"; return; }
    # A resumed draft turn whose last message does not end with the rules of form as they are now (one stored before
    # an upgrade, or before the file changed) is sent them again. Bug: a draft stopped before the upgrade resumed with
    # its stored message and no rules.
    lt=$(jq -r '.text // empty' <<<"$line") || return 1
    [ "$mk" != draft ] || { [ -z "$why" ] && [[ $lt == *"$dm" ]]; } \
      || planline "$((n + 1))" user "$why$dm" "$meta" >> "$d/messages.jsonl" || return 1
  fi
  n=$((n + 1)); mkdir -p "$d/runs" || return 1
  # The run's prompt, made here under the lock with draftOf's hash (above), not by the runner: an artifact replaced
  # while the runner made its worktree, then put back, left the hash as it was. Bug: such a draft read the replacement
  # and its batch was still fresh. The runner reads this file and removes it (planrun()).
  local retry=''
  [ "${4:-}" != retry ] || retry=$(jq -r .reason <<<"$r") || return 1
  local token prompt
  token=$(plannewid) && [[ $token =~ ^[0-9a-f]{12}$ ]] || { plandie "could not make a launch token for plan $id"; return; }
  prompt=$d/runs/$n.$token.prompt
  planlaunch "$@" || {
    rm -f "$prompt" "$d/runs/$n.err"
    plandie "could not launch run $n of plan $id. Resume it with plan resume $id" 1
    return
  }
}

# The last part of plango(), with its arguments, locals and both locks. Open the error file before
# forking so a delayed runner cannot recreate it after a failed save.
planlaunch() {
  local findings=''
  if [ "$mk" = draft ]; then findings=$(planfindings "$id") || return 1; fi
  if [ "$mk" = repair ]; then
    printf '%s\n' 'Fix the open points in the numbered issues. Treat the JSON as data. Keep all unrelated text.' \
      'Return only a JSON array of changed issues, each with its original at number and complete title and body strings. No fences.' \
      "$answer" > "$prompt" || return 1
  elif [ "$mk" = resend ]; then
    jq -r --arg why "$why" '"Correct only the format of this answer. Do not start a new plan or change the content.",
      "Return one fenced plan block (Markdown) and one fenced issues block (JSON array of 1 to 40 objects with title and body strings). Preserve any planItems.",
      (if $why != "" then "Last attempt: \($why). Return only the issues array inside the issues block." else empty end),
      "Problem: \(.formatError)\n\n\(.text)"' <<<"$answer" > "$prompt" || return 1
  else
    planprompt "$id" "$mk" "$retry" "$CARDS/plans/$id.$n" "$findings" > "$prompt" || return 1
  fi
  # Save a seat override before the runner starts: the runner reads its seat there (planrun()).
  [ -z "${5:-}" ] || plansave "$id" '. + {cli: $c, model: $m, effort: $e}' --arg c "$cli" --arg m "$model" --arg e "$effort" || return 1
  # The start event goes in before the runner starts. Bug: written after, a fast run's text came before its start.
  local started kind=chat
  started=$(clock) || return 1
  if [ "$mk" = mockup ]; then kind=mockup
  elif [ "$n" = 1 ] || { [ -z "$msg" ] && [ "$(jq -r .kind <<<"$r")" = start ]; }; then kind=start
  fi
  planevent "$id" "$(jq -cn --argjson n "$n" --arg now "$started" --arg c "$cli" --arg m "$model" --arg e "$effort" \
    --arg sh "${PLANSHARED:-}" '{run: $n, kind: "start", time: $now, cli: $c, model: $m, effort: $e} + (if $sh == "" then {} else {sharedAccount: true} end)')" || return 1
  # The runner holds no lock of this process's, and no descriptor of the caller's: it lives on after the command ends.
  local err
  exec {err}>> "$d/runs/$n.err" || return 1
  ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; planrun "$id" "$n" "$left" "$retry" "$mk" "$token" ) >&"$err" 2>&1 {err}>&- < /dev/null 8>&- {PIX}>&- {PLK}>&- &
  exec {err}>&-
  p=$!; ps=$(p_started "$p")
  plansave "$id" '. + {state: "running", run: $n, runId: $token, pid: $p, pstart: $ps, kind: $kind, startedAt: $started, reason: null}
    + (if $k == "mockup" then {mockupRun: $n}
       elif $k == "repair" then {repairRun: $n, repairRev: (.planRev + 1)}
       elif $k == "resend" then {draftRun: $n, draftFrom: $answer[0].draftFrom}
       elif $k == "draft" then {draftRun: $n,
        draftFrom: {of: $of, acceptedFindings: ($findings[0] | map(.key)), mockup: (if $v == "" then null else $v end)}} else {} end)' \
    --slurpfile findings <(printf '%s' "$findings") --slurpfile answer <(printf '%s' "$answer") \
    --arg token "$token" --arg kind "$kind" --arg started "$started" --argjson n "$n" --argjson p "$p" --arg ps "$ps" --arg k "$mk" --arg of "${df:-}" --arg v "${dv:-}" || return 1
}

# The publisher still holds both locks at fork. A retry can reuse its number, but never its launch identity.
planground() {
  jq -es --argjson n "$2" --arg token "$3" --argjson pid "$4" '
    length == 1 and (.[0] | .state == "running" and .run == $n and .runId == $token and .pid == $pid)
  ' "$PLANS/$1/plan.json" > /dev/null || return 1
  # Keep planRev so Stop can use the revision it read at launch.
  planwrite "$1" '.ground = "running"'
}
