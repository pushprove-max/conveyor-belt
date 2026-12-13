#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the planner (`conveyor.sh plan`, lib/planrun.sh): plans kept under the state folder's plans/, each run
# on the CLI, model and effort its start names, read-only, its spend in the planning ledger and held to the plan's cap.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The filing's case helpers: pf_bodies (a good plan, mockup and bodies) and pf_round, for the draft turn's case.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
# pl_setup: a main with no issue and the stand-in for the four CLIs.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# <pid> <name>: a process of that name runs under the pid, at any depth.
pl_under() { local c; pgrep -x "$2" -P "$1" > /dev/null && return 0; for c in $(pgrep -P "$1"); do pl_under "$c" "$2" && return 0; done; return 1; }
# <id>: a `plan stop <id>` waits for the runner to end (taend()'s sleep runs under it).
pl_stopwaits() { local p; for p in $(pgrep -f "conveyor.sh plan stop $1"); do pl_under "$p" sleep && return 0; done; return 1; }
# <cli> <model> <effort> <text the argument line must hold>...: a plan started on them runs that CLI once, with the
# model, effort and read-only flags asked, in a detached worktree of main it cannot write, which is gone at its end;
# its answer is the talk's second message, and the events say start, text, end.
pl_launch() {
  local id out x
  pl_setup
  id=$(loop plan start --cli "$1" --model "$2" --effort "$3" "$STUB/pl-msg" 2> "$T/$CASE/err") || fail "plan start on $1 failed: $(cat "$T/$CASE/err")"
  pl_wait "$id" 'done'
  out=$(cat "$STUB/pl-args")
  [ "$(wc -l < "$STUB/pl-args")" = 1 ] && [[ $out == "${1/antigravity/agy} "* ]] || fail "the $1 CLI did not run once: $out"
  for x in "${@:4}"; do [[ $out == *"$x"* ]] || fail "the $1 run did not get the seat asked ($x): $out"; done
  # One line of arguments alone: the stand-in adds a second when it could write in its folder.
  [ "$(cat "$STUB/pl-dirs")" = "$T/$CASE/cards/plans/$id.1" ] || fail "the run was not in the plan's worktree: $(cat "$STUB/pl-dirs")"
  [ ! -e "$T/$CASE/cards/plans/$id.1" ] || fail "the run's worktree was left"
  [ "$(jq -sc 'map([.role, .text])' "$ST/plans/$id/messages.jsonl")" = "[[\"user\",\"what next?\"],[\"assistant\",\"plan from ${1/antigravity/agy}\"]]" ] \
    || fail "the talk does not hold the message and the $1 answer: $(cat "$ST/plans/$id/messages.jsonl")"
  [ "$(jq -sc 'map(.kind)' "$ST/plans/$id/events.jsonl")" = '["start","text","end"]' ] || fail "the events are not start, text, end: $(cat "$ST/plans/$id/events.jsonl")"
  [ "$(jq -r '"\(.plan) \(.cli) \(.usd != null)"' "$ST/plans/spend.jsonl")" = "$id $1 true" ] || fail "the run's spend is not in the planning ledger: $(cat "$ST/plans/spend.jsonl")"
}

# Bug it catches: plan list on a host that never planned failed, or made the plans folder.
t_planfresh() {
  setup '[]'
  [ "$(loop plan list)" = '[]' ] || fail "plan list with no plan did not print []: $(loop plan list 2>&1)"
  [ ! -e "$ST/plans" ] || fail "plan list made the plans folder"
}
# Bug it catches: a Claude plan ran on a belt seat or with tools that write, or with no streamed text; or it ran on
# the default login, whose usage limit the cards' guard reads, when the host has an account no card uses; or its
# start event said it shares the cards' account (issue 3194), so the Plan page warned of a spend it does not make.
t_planclaude() {
  pl_launch claude claude-sonnet-5-5 high '--model claude-sonnet-5-5 --effort high --permission-mode default --tools Read,Grep,Glob'
  [ "$(cat "$STUB/pl-env")" = "$T/$CASE/plan-acct" ] || fail "the Claude plan did not run on the account no card uses: $(cat "$STUB/pl-env")"
  jq -se 'map(select(.kind == "start")) | length == 1 and all(has("sharedAccount") | not)' "$ST"/plans/*/events.jsonl > /dev/null \
    || fail "the start event of a plan on an account no card uses has sharedAccount: $(cat "$ST"/plans/*/events.jsonl)"
}
# Bug it catches: a Codex plan ran outside the read-only sandbox, or on another effort.
t_plancodex() { pl_launch codex gpt-6.1-sol low ' -s read-only -c approvals_reviewer="auto_review" ' '-m gpt-6.1-sol -c model_reasoning_effort="low"'; }
# Bug it catches: an OpenCode plan lost its provider-qualified model, its effort (the model's variant) or its
# read-only agent.
t_planopencode() { pl_launch opencode opencode:prov/mod-1 high '--agent conveyor-readonly' '-m prov/mod-1#high'; }
# Bug it catches: an Antigravity plan ran out of agy's sandbox, or with no effort.
t_planagy() { pl_launch antigravity gemini-4-neon high '--model gemini-4-neon --effort high --sandbox'; }
# Bug it catches: a seat the CLI cannot take (an effort not in EFFORTS, a Claude model outside the list in force, an OpenCode
# model with no provider, an Antigravity effort agy does not list the model with, on a host whose report agy had not
# made yet) started a run, or left a plan behind.
t_planseat() {
  local out rc a c m e
  pl_setup
  for a in 'claude claude-sonnet-5-5 huge' 'claude gpt-6.1-sol high' 'opencode mod-1 high' 'gemini x high' 'antigravity gemini-4-neon max'; do
    read -r c m e <<<"$a"
    out=$(loop plan start --cli "$c" --model "$m" --effort "$e" "$STUB/pl-msg" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"nothing started"* ]] || fail "plan start --cli $c --model $m --effort $e was not refused (exit $rc): $out"
  done
  [ ! -e "$STUB/pl-args" ] && ! compgen -G "$ST/plans/*/" > /dev/null || fail "a refused start ran a CLI or left a plan: $(ls "$ST/plans" 2>&1)"
}
# Issue 3194. Bug it catches: on a host whose one Claude login is the cards' (no account in the host file), each Claude
# plan was refused, though the usage guard (50%) did not hold the cards back (a reading of 26%); or the plan ran with
# no word that it spends the cards' usage limit (its start event's sharedAccount, which the Plan page reads). While the
# guard holds the cards back on that login (a reading of 62%), the start is refused with the text that says so, and
# leaves no second plan.
t_planshared() {
  local id out rc h=$XDG_CONFIG_HOME/conveyor/host.json
  pl_setup
  jq '.accounts = []' "$h" > "$h.new" && mv "$h.new" "$h" || fail "the host file's accounts could not be taken out"
  loop control guard 50 > /dev/null || fail "control guard 50 was refused"
  jq -cn '{time: (now | todate), pct: 26}' > "$ST/limit.jsonl" || fail "the reading could not be written"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg" 2> "$T/$CASE/err") \
    || fail "a Claude plan on the cards' only login, under the guard, was refused: $(cat "$T/$CASE/err")"
  pl_wait "$id" 'done'
  [ "$(cat "$STUB/pl-env")" = default ] || fail "the plan did not run on the default login: $(cat "$STUB/pl-env")"
  [ "$(jq -sc 'map(select(.kind == "start") | .sharedAccount)' "$ST/plans/$id/events.jsonl")" = '[true]' ] \
    || fail "the start event does not say the plan shares the cards' account: $(cat "$ST/plans/$id/events.jsonl")"
  jq -cn '{time: (now | todate), pct: 62}' >> "$ST/limit.jsonl" || fail "the reading could not be written"
  out=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"the usage limit holds the cards back now: the plan can start when it lets them go on, or with an account for plans in the host file ($h); nothing started"* ]] \
    || fail "a Claude plan on the cards' only login was not refused while the guard holds the cards back (exit $rc): $out"
  [ "$(compgen -G "$ST/plans/*/" | wc -l)" = 1 ] && [ "$(wc -l < "$STUB/pl-args")" = 1 ] || fail "the refused start ran a CLI or left a plan: $(ls "$ST/plans")"
}
# Self-heals entry h5a2dd241d791 (review E2). Bug it catches: when `agy models` failed on a host with no report yet,
# an Antigravity plan started on an effort agy does not list its model with (max, here), as the empty list let each
# effort through; and a step of a plan ran on its stored seat with no check that the host still offers it.
t_planagynolist() {
  local id out rc
  pl_setup
  id=$(loop plan start --cli antigravity --model gemini-4-neon --effort high "$STUB/pl-msg") || fail "plan start on agy failed"
  pl_wait "$id" 'done'
  touch "$STUB/pl-nolist"
  out=$(loop plan step "$id" "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"nothing started"* ]] && [ "$(wc -l < "$STUB/pl-args")" = 1 ] \
    || fail "a step with agy's list unread was not refused (exit $rc): $out; $(cat "$STUB/pl-args")"
  out=$(loop plan start --cli antigravity --model gemini-4-neon --effort max "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"nothing started"* ]] && [ "$(wc -l < "$STUB/pl-args")" = 1 ] \
    || fail "a start at max with agy's list unread was not refused (exit $rc): $out; $(cat "$STUB/pl-args")"
}
# Bug it catches: step ran no next turn or sent the model no talk so far; resume ran again a turn that has its answer;
# planRev went back or stood still; a relative message file was read from main, where conveyor.sh runs, not from the
# folder the command was called in. And (issue 3222): the assistant line of the step's turn and its end event had no
# usd, the amount the ledger has for that run, so the chat could show no cost; plan list gave no title, the first line
# of the first message cut to 80 characters.
t_planstep() {
  local id out rc rev u
  pl_setup
  { printf 'T%.0s' {1..85}; printf '\nthe rest of the brief\n'; } > "$STUB/pl-msg"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'; rev=$(pl_rec "$id" .planRev)
  out=$(loop plan resume "$id" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"has its answer"* ]] || fail "resume of an answered turn was not refused (exit $rc): $out"
  echo 'and then?' > "$STUB/pl-msg2"
  ( cd "$STUB" && loop plan step "$id" pl-msg2 ) || fail "plan step with a message file relative to its folder failed"
  pl_wait "$id" 'done'
  [ "$(pl_rec "$id" .run)" = 2 ] && [ "$(wc -l < "$ST/plans/$id/messages.jsonl")" = 4 ] || fail "step ran no second turn: $(cat "$ST/plans/$id/messages.jsonl")"
  grep -q 'plan from claude' "$STUB/pl-prompt" && grep -q 'and then?' "$STUB/pl-prompt" || fail "the second run was not sent the talk: $(cat "$STUB/pl-prompt")"
  [ "$(pl_rec "$id" .planRev)" -gt "$rev" ] || fail "planRev did not rise: $rev, then $(pl_rec "$id" .planRev)"
  u=$(jq -s --arg p "$id" 'map(select(.plan == $p and .run == 2)) | if length == 1 and (.[0].usd | type) == "number" and .[0].usd > 0 then .[0].usd else error("no one priced ledger line of run 2") end' "$ST/plans/spend.jsonl") \
    || fail "the ledger has no priced line of run 2: $(cat "$ST/plans/spend.jsonl")"
  jq -se --argjson u "$u" 'map(select(.run == 2 and .role == "assistant")) | length == 1 and .[0].usd == $u' "$ST/plans/$id/messages.jsonl" > /dev/null \
    || fail "the talk's assistant line of run 2 does not have usd $u: $(cat "$ST/plans/$id/messages.jsonl")"
  jq -se --argjson u "$u" 'map(select(.run == 2 and .kind == "end")) | length == 1 and .[0].usd == $u' "$ST/plans/$id/events.jsonl" > /dev/null \
    || fail "the end event of run 2 does not have usd $u: $(cat "$ST/plans/$id/events.jsonl")"
  [ "$(loop plan list | jq -r '.[0].title')" = "$(printf 'T%.0s' {1..80})" ] || fail "plan list did not give the first line of the first message, cut to 80, as title: $(loop plan list | jq -c '.[0].title')"
}
# Follow-up of 3237 (F2). Bug it catches: a step could name no seat, so the Board's /model on an open Claude plan left
# its next turn on Claude. A step with --cli, --model and --effort runs on that seat, its start event names it, and
# the record keeps it; a step on a seat the host does not offer is refused and keeps the plan's seat.
t_planstepseat() {
  local id out rc
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  out=$(loop plan step "$id" --cli codex --model gpt-0 --effort low "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"nothing started"* ]] && [ "$(pl_rec "$id" '[.cli, .run] | join(" ")')" = 'claude 1' ] \
    || fail "a step on a model codex does not run was not refused, or changed the plan (exit $rc): $out; $(pl_rec "$id" .)"
  loop plan step "$id" --cli codex --model gpt-6.1-sol --effort low "$STUB/pl-msg" || fail "plan step with a seat failed"
  pl_wait "$id" 'done'
  [ "$(tail -n 1 "$STUB/pl-args" | cut -d ' ' -f 1)" = codex ] || fail "the step did not run on codex: $(cat "$STUB/pl-args")"
  [ "$(pl_rec "$id" '[.cli, .model, .effort] | join(" ")')" = 'codex gpt-6.1-sol low' ] || fail "the record does not keep the step's seat: $(pl_rec "$id" .)"
  jq -se 'map(select(.run == 2 and .kind == "start")) | length == 1 and .[0].cli == "codex" and .[0].model == "gpt-6.1-sol"' "$ST/plans/$id/events.jsonl" > /dev/null \
    || fail "the start event of run 2 does not name the step's seat: $(cat "$ST/plans/$id/events.jsonl")"
}
# Bug it catches: the Board's /mockup confirmed a planner turn whose answer was never saved, so the plan had no
# mockup (Mockup lab never ticked); a plain turn saved one; or a mockup turn that failed saved one, or its resume saved
# none; or the mockup turn was sent the talk alone, not the decisions saved with `plan artifact`. And: each mockup
# turn saved its whole answer, the sentences around the page too, as the one artifact `mockup`, so the plan had one
# version and Compare no pair; an answer with no page was kept as a mockup; the next turn was not sent the newest
# mockup; the talk held the page.
t_planmockup() {
  local id doc
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  [ -z "$(ls -A "$ST/plans/$id/artifacts/mockup" 2>/dev/null)" ] || fail "a plain planner turn saved a mockup"
  # A decision saved after the last turn: the mockup turn writes the mockup from the decisions as they are now, so
  # its prompt must hold it. The filing's decision batch is no decision of the plan and is not sent. A mockup saved
  # by hand as `mockup` stays as it is through the next version's save.
  echo 'Use a strict CSP: no inline script.' > "$T/$CASE/dec" && echo '{"issues": []}' > "$T/$CASE/batch" && echo old > "$T/$CASE/old"
  loop plan artifact "$id" decision csp "$T/$CASE/dec" > /dev/null && loop plan artifact "$id" decision batch "$T/$CASE/batch" > /dev/null \
    || fail "the decisions could not be stored"
  doc=$'<!DOCTYPE html>\n<html><body><p>one</p></body></HTML>'
  touch "$STUB/pl-read"
  printf '<!-- From: a.txt -->\n%s\nHere is the page.\n\nTell me what to change.' "$doc" > "$STUB/pl-answer"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" 'done'
  loop plan list | jq -e '.[0].mockups[0].from == ["a.txt"]' >/dev/null || fail "the saved page lost its source"
  [[ $(cat "$STUB/pl-prompt") == *'1. Find the page'*'2. Read those files'*'3. Show the page'*'4. Start with one comment <!-- From:'*'5. For a new screen, start from the nearest existing page'*'6. Return one HTML page'*'what next?'* ]] \
    || fail "the engine did not give the six mockup instructions before the message"
  grep -qF 'Use a strict CSP: no inline script.' "$STUB/pl-prompt" && grep -qF '### decision/csp' "$STUB/pl-prompt" \
    || fail "the mockup turn was not sent the decision saved after the last turn: $(cat "$STUB/pl-prompt")"
  ! grep -qF '"issues"' "$STUB/pl-prompt" || fail "the mockup turn was sent the filing's decision batch: $(cat "$STUB/pl-prompt")"
  [ "$(cat "$ST/plans/$id/artifacts/mockup/v1" 2>/dev/null)" = "$doc" ] && [ "$(loop plan list | jq -c '.[0].saved.mockup')" = true ] \
    || fail "the first mockup turn did not save v1 as its HTML document alone, from the doctype to </html>: $(cat "$ST/plans/$id/artifacts/mockup/v1" 2>&1)"
  [ "$(tail -n 1 "$ST/plans/$id/messages.jsonl" | jq -r .text)" = $'Here is the page.\n\nTell me what to change.\n\n[mockup v1 saved]' ] \
    || fail "the talk line of the mockup turn is not the text after the page, then the saved version: $(tail -n 1 "$ST/plans/$id/messages.jsonl")"
  # Review F2 of issue 3221. Bug it catches: the talk line did not name the version, so the Board took a talk answer
  # that ends with the same line for a mockup turn and showed its saved decisions as code. A talk line names none.
  [ "$(jq -sc 'map(.mockup)' "$ST/plans/$id/messages.jsonl")" = '[null,null,null,"v1"]' ] \
    || fail "only the mockup turn's talk line names its version v1: $(jq -sc 'map(.mockup)' "$ST/plans/$id/messages.jsonl")"
  # Bug it catches: v1 alone, with no older `mockup` beside it, did not tick Mockup lab (saved.mockup checked above).
  loop plan artifact "$id" mockup mockup "$T/$CASE/old" > /dev/null || fail "the old mockup could not be stored"
  printf '<!-- From: a.txt -->\n<html><p>two</p></html>\nIs it better?' > "$STUB/pl-answer"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" 'done'
  [[ $(cat "$STUB/pl-prompt") == *$'## The newest mockup of the plan\n\n### mockup/v1\n\n'"$doc" ]] \
    || fail "the second mockup turn was not sent the newest mockup, v1: $(cat "$STUB/pl-prompt")"
  [ "$(loop plan list | jq -c '.[0].mockups | map(.name) | sort')" = '["mockup","v1","v2"]' ] && [ "$(cat "$ST/plans/$id/artifacts/mockup/mockup")" = old ] \
    && [ "$(cat "$ST/plans/$id/artifacts/mockup/v2")" = '<html><p>two</p></html>' ] \
    || fail "two mockup turns did not give v1 and v2, each its page alone, beside the old mockup: $(loop plan list | jq -c '.[0].mockups')"
  # A turn that fails, then a resume whose answer has no page: neither saves a version; the next resume does.
  touch "$STUB/pl-fail"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" failed
  rm -f "$STUB/pl-fail" && echo 'No page this time.' > "$STUB/pl-answer"
  loop plan resume "$id" || fail "the resume of the mockup turn failed"
  pl_wait "$id" failed
  [ "$(pl_rec "$id" .reason)" = 'the answer has no HTML document' ] && [ "$(loop plan list | jq -c '.[0].mockups | map(.name) | sort')" = '["mockup","v1","v2"]' ] \
    || fail "a mockup answer with no HTML document did not end failed with its reason, or saved a version: $(pl_rec "$id" .reason) $(ls "$ST/plans/$id/artifacts/mockup")"
  echo '<!-- From: a.txt --><html>three</html>' > "$STUB/pl-answer"
  loop plan resume "$id" || fail "the resume of the mockup turn failed"
  pl_wait "$id" 'done'
  [ "$(cat "$ST/plans/$id/artifacts/mockup/v3" 2>/dev/null)" = '<html>three</html>' ] || fail "the resumed mockup turn's page is not v3: $(ls "$ST/plans/$id/artifacts/mockup")"
  # Bug it catches: a mockup turn's answer, a page, was read for decision blocks too and saved one as a decision.
  { echo '<!-- From: a.txt --><html>four</html>'; pl_dec mk 2; } > "$STUB/pl-answer" || fail "the answer could not be written"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" 'done'
  [ ! -e "$ST/plans/$id/artifacts/decision/mk" ] || fail "a mockup turn saved the decision block of its answer"
  # The plan keeps 10 versions: v5 to v10 stored by hand, the 11th turn's save removes v1, the lowest.
  for doc in 5 6 7 8 9 10; do loop plan artifact "$id" mockup "v$doc" "$STUB/pl-answer" > /dev/null || fail "mockup v$doc could not be stored"; done
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" 'done'
  [ "$(loop plan list | jq -c '.[0].mockups | map(.name) | sort')" = '["mockup","v10","v11","v2","v3","v4","v5","v6","v7","v8","v9"]' ] \
    || fail "an 11th mockup version did not leave v2 to v11: $(ls "$ST/plans/$id/artifacts/mockup")"
}
# <id> <options>: a decision block of that id with that many options (A, B, ...), as the planner gives one.
pl_dec() {
  printf '```decision\n'
  jq -rn --arg id "$1" --argjson k "$2" '{id: $id, title: "Store", chosen: "A",
    options: ["ABCDEFGH"[:$k] | split("")[] | {id: ., name: "Option \(.)", pros: "p", cons: "c"}]}
    | if $k == 8 then .options[] += {visualHtml: "<b>Store</b>", worksWellWhen: ["local"], watchOutFor: ["locks"]}
        | .options[0].visualHtml += (" " * (65536 - (tojson | utf8bytelength))) else . end | tojson'
  printf '```\n'
}
# pl_talknotes <id>: the text of each note line of the plan's talk, one a line.
pl_talknotes() { jq -r 'select(.role == "note") | .text' "$ST/plans/$1/messages.jsonl"; }
# Issue 3217. Bug it catches: nothing saved the planner's decisions, so the Board's Decisions stage was empty in each
# real plan; a block again of a known id did not replace it, or dropped the owner's chosen; a bad block (not JSON, the
# id batch, past 12 a turn) was saved, failed the turn, or left no note the chat could show after a reload.
t_plandecsave() {
  local id d i
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  { echo 'Two ways to store it:'; pl_dec store 2; } > "$STUB/pl-answer" || fail "the answer could not be written"
  loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  d=$(loop plan list | jq -c '.[0].decisions')
  [ "$(jq -c 'map({id, o: [.options[].id], chosen})' <<<"$d")" = '[{"id":"store","o":["A","B"],"chosen":null}]' ] \
    || fail "the turn's decision block is not the plan's decision, with its options and no chosen of its own: $d"
  jq -c '. + {chosen: "B"}' "$ST/plans/$id/artifacts/decision/store" > "$T/$CASE/chosen" && loop plan artifact "$id" decision store "$T/$CASE/chosen" > /dev/null \
    || fail "the owner's choice could not be stored"
  # The turn and plan list must both accept all eight visual options at the byte limit and keep the pick.
  pl_dec store 8 > "$STUB/pl-answer" && loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  d=$(loop plan list | jq -c '.[0].decisions')
  [ "$(jq -c 'map({id, ids: [.options[].id] | join(""), chosen,
      last: (.options[-1] | [.visualHtml, .worksWellWhen, .watchOutFor])})' <<<"$d")" = '[{"id":"store","ids":"ABCDEFGH","chosen":"B","last":["<b>Store</b>",["local"],["locks"]]}]' ] \
    || fail "the block again with 8 visual options did not replace the decision, keeping the owner's chosen B: $d"
  { printf '```decision\n{"id": "x", \n```\n'; pl_dec batch 2; } > "$STUB/pl-answer" && loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  [ "$(ls "$ST/plans/$id/artifacts/decision")" = store ] || fail "a bad block was saved: $(ls "$ST/plans/$id/artifacts/decision")"
  [ "$(pl_talknotes "$id")" = $'decision block 1 not saved: it is not JSON\ndecision block 2 not saved: its id may not be batch' ] \
    || fail "the talk has no note of each block not saved, with its reason: $(cat "$ST/plans/$id/messages.jsonl")"
  for i in $(seq 1 13); do pl_dec "b$i" 2; done > "$STUB/pl-answer" && loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  [ "$(loop plan list | jq -c '.[0].decisionNames | length')" = 13 ] && [ -f "$ST/plans/$id/artifacts/decision/b12" ] \
    && [ ! -e "$ST/plans/$id/artifacts/decision/b13" ] || fail "a turn of 13 blocks did not save the first 12 alone: $(ls "$ST/plans/$id/artifacts/decision")"
  [ "$(pl_talknotes "$id" | tail -n 1)" = 'decision block 13 not saved: a turn saves 12 decision blocks at most' ] \
    || fail "block 13 got no note: $(pl_talknotes "$id")"
  [ "$(jq -sc '[.[] | select(.run == 5 and .kind == "saved")] | length' "$ST/plans/$id/events.jsonl")" = 12 ] \
    || fail "the 12 blocks saved have no saved event each: $(cat "$ST/plans/$id/events.jsonl")"
}
# Bug it catches (review E3 of self-heals entry haf7f9f6346bb): plandecfile() read a saved decision by its form, so
# {"id":"D-01","chosen":"B"}, saved by `plan artifact` under d1 with no title or options, had no id: a turn's valid
# D-01 block made decision/D-01 beside it, without the owner's choice, in place of repairing d1 and keeping chosen B.
t_plandecrepair() {
  local b='```decision' e='```'
  setup '[]'
  { printf '%s\n' "$b"; jq -cn '{id: "D-01", title: "Store", options: [{id: "A", name: "a"}, {id: "B", name: "b"}]}'; printf '%s\n' "$e"; } \
    > "$T/$CASE/answer" || fail "the answer could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" && : > "$PLANS/p1/messages.jsonl" && echo "{\"id\":\"D-01\",\"chosen\":\"B\"}" > "$PLANS/p1/artifacts/decision/d1" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    plandecsave p1 1 "$(<"$T/$CASE/answer")"; echo "rc=$?"
    ls "$PLANS/p1/artifacts/decision"
    jq -c "{id, n: (.options | length), chosen}" "$PLANS/p1/artifacts/decision/d1"'
  [ "$(cat "$T/$CASE/run.out")" = 'rc=0
d1
{"id":"D-01","n":2,"chosen":"B"}' ] \
    || fail "plandecsave of D-01 did not repair d1, saved with fields missing, keeping chosen B: $(cat "$T/$CASE/run.out")"
}
# Issue 3218. Bug it catches: no command stored the owner's pick, so a reload lost it and the planner read none; the
# Decisions tick was true while a decision had no choice; a pick of an option or a decision the plan does not have, at
# an old planRev, or while a turn runs (its end saves decisions too) changed the plan. The plan is written by hand, in
# the state each step needs: no turn is run.
t_planpick() {
  local id=0123456789ab d l out rc a
  setup '[]'
  mkdir -p "$ST/plans/$id" && jq -cn --arg id "$id" '{id: $id, planRev: 0, cli: "claude", model: "claude-sonnet-5-5", effort: "high", planusd: 5,
    state: "done", run: 1, pid: null, pstart: null, created: "2026-12-01T00:00:00Z", updated: "2026-12-01T00:00:00Z", reason: null}' > "$ST/plans/$id/plan.json" \
    || fail "the plan could not be written"
  for d in D-01 D-02; do
    jq -cn --arg id "$d" '{id: $id, title: "Store", options: [{id: "A", name: "Files"}, {id: "B", name: "SQLite"}]}' > "$T/$CASE/$d" \
      && loop plan artifact "$id" decision "$d" "$T/$CASE/$d" > /dev/null || fail "the decision $d could not be stored"
  done
  loop plan pick "$id" D-01 B > "$T/$CASE/out" 2>&1 || fail "plan pick D-01 B failed: $(cat "$T/$CASE/out")"
  l=$(loop plan list)
  [ "$(jq -c '.[0] | [(.decisions | map(.chosen)), .saved.decision]' <<<"$l")" = '[["B",null],false]' ] \
    || fail "the pick was not stored as D-01's chosen B, or the tick was true with D-02 not chosen: $l"
  for a in 'D-01 E' 'D-09 A' 'D-02 A --rev 0'; do
    # shellcheck disable=SC2086 # each word of $a is one argument of the pick
    out=$(loop plan pick "$id" $a 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"nothing changed"* ]] && [ "$(loop plan list)" = "$l" ] || fail "plan pick $id $a was not refused, or changed the plan (exit $rc): $out"
  done
  jq -c '.state = "running"' "$ST/plans/$id/plan.json" > "$T/$CASE/run.json" && cp "$T/$CASE/run.json" "$ST/plans/$id/plan.json" || fail "the plan could not be set running"
  l=$(loop plan list)
  out=$(loop plan pick "$id" D-02 A 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"a turn is running: pick again when it ends"* ]] && [ "$(loop plan list)" = "$l" ] \
    || fail "a pick while a turn runs was not refused, or changed the plan (exit $rc): $out"
  jq -c '.state = "done"' "$ST/plans/$id/plan.json" > "$T/$CASE/run.json" && cp "$T/$CASE/run.json" "$ST/plans/$id/plan.json" || fail "the plan could not be set done"
  loop plan pick "$id" D-02 A --rev "$(pl_rec "$id" .planRev)" > /dev/null || fail "plan pick D-02 A at the plan's planRev failed"
  [ "$(loop plan list | jq -c '.[0].saved.decision')" = true ] || fail "the tick was not true with each decision chosen: $(loop plan list)"
  loop plan pick "$id" D-01 none > /dev/null || fail "plan pick D-01 none failed"
  [ "$(loop plan list | jq -c '.[0] | [(.decisions | map(.chosen)), .saved.decision]')" = '[[null,"A"],false]' ] \
    || fail "none did not take D-01's choice away: $(loop plan list)"
}
# Issue 3219. Bug it catches: no turn wrote the plan's batch, so the filing had none in each real run (only `plan
# artifact` wrote it); a draft with a decision not chosen ran; a batch the filing refuses (1 issue) was saved, or its
# plan was; a review started on a batch drafted before the owner picked another option. The draft's runs are real
# runs, waited on in the record (pl_wait): the save is the runner's end of the run (planfinish()).
t_plandraft() {
  local id out rc n
  pl_setup; pf_bodies
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  jq -cn '{id: "D-01", title: "Store", options: [{id: "A", name: "Files"}, {id: "B", name: "SQLite"}]}' > "$T/$CASE/d" \
    && loop plan artifact "$id" decision D-01 "$T/$CASE/d" > /dev/null && loop plan artifact "$id" mockup v1 "$T/$CASE/ui.html" > /dev/null \
    || fail "the decision and the mockup could not be stored"
  out=$(loop plan draft "$id" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"each decision needs a choice first"* ]] && [ "$(pl_rec "$id" .run)" = 1 ] \
    || fail "a draft on a plan whose decision has no choice was not refused, or ran (exit $rc): $out"
  loop plan pick "$id" D-01 A > /dev/null || fail "plan pick D-01 A failed"
  pl_draft "$(jq -cn --arg b "$PFB1" '[{title: "Plan stepper", body: $b}]')"
  loop plan draft "$id" || fail "plan draft failed"
  pl_wait "$id" failed
  grep -qF 'Write the plan and its issues from the decisions as chosen and the newest mockup.' "$STUB/pl-prompt" \
    || fail "the draft turn was not sent the draft's message: $(cat "$STUB/pl-prompt")"
  # Bug it catches: the draft asked for mockup ranges as M<a>-M<b>, which the filing's reader (mockupranges()) refuses.
  # The form the prompt sent asks for, filled in as lines 1 to 5, must be read by that reader as 1 to 5.
  n=$(grep -m 1 -oE 'gives the line ranges as [^ ]+\.' "$STUB/pl-prompt") n=${n#gives the line ranges as } n=${n%.}
  n=${n//<a>/1} n=${n//<b>/5}
  out=$( (. "$SRC/lib/issueform.sh" && mockupranges draft 9 "Mockup lines: $n") 2>&1) \
    && [ "$out" = '1 5' ] || fail "the draft prompt asked for mockup ranges as \"$n\" for lines 1 to 5, which filing does not read as 1 to 5: $out"
  [[ $(pl_rec "$id" .reason) == 'the batch of the draft is not one JSON object '*' with 2 to 40 issues' ]] \
    && [ ! -e "$ST/plans/$id/artifacts/decision/batch" ] && [ ! -e "$ST/plans/$id/artifacts/decision/plan" ] \
    || fail "a draft of 1 issue did not fail with the filing reader's reason, or saved its batch or plan: $(pl_rec "$id" .reason); $(ls "$ST/plans/$id/artifacts/decision")"
  # The resume of the failed draft is a draft turn too. The decision block and the page of its answer are not saved.
  pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$PFB2" --arg c "$PFB3" '[{title: "Plan stepper", body: $a}, {title: "Plan batch store", body: $b}, {title: "Start button", body: $c}]')"
  { pl_dec mk 2; echo '<html>a page</html>'; } >> "$STUB/pl-answer" || fail "the answer could not be written"
  loop plan resume "$id" || fail "the resume of the draft failed"
  pl_wait "$id" 'done'
  [ "$(jq -c '[.plan, .mockup, (.issues | length)]' "$ST/plans/$id/artifacts/decision/batch" 2>&1)" = '["plan","v1",3]' ] \
    && cmp -s "$T/$CASE/plan.md" "$ST/plans/$id/artifacts/decision/plan" \
    || fail "the draft did not save its plan block as decision/plan and its 3 issues as decision/batch of the newest mockup: $(cat "$ST/plans/$id/artifacts/decision/batch" 2>&1)"
  [ "$(loop plan list | jq -c '.[0] | [.batchFresh, .decisionNames, (.mockups | map(.name))]')" = '[true,["D-01"],["v1"]]' ] \
    || fail "after the draft the list did not give batchFresh true, with plan no decision and no mockup saved: $(loop plan list | jq -c '.[0] | [.batchFresh, .decisionNames, .mockups]')"
  PFID=$id pf_round '[]'
  loop plan preflight "$id" > "$T/$CASE/out" 2>&1 && grep -qF "plan $id passes each check of its filing" "$T/$CASE/out" \
    || fail "the filing's preflight did not take the drafted batch of 3 issues: $(cat "$T/$CASE/out")"
  loop plan pick "$id" D-01 B > /dev/null || fail "plan pick D-01 B failed"
  [ "$(loop plan list | jq -c '.[0].batchFresh')" = false ] || fail "a pick after the draft left batchFresh true"
  n=$(wc -l < "$STUB/pl-args")
  out=$(loop plan review "$id" --seat claude,claude-sonnet-5-5,high,arch 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"the plan has no draft of its issues for the decisions as they are: run plan draft $id"* ]] \
    && [ ! -e "$ST/plans/$id/reviews/2" ] && [ "$(wc -l < "$STUB/pl-args")" = "$n" ] \
    || fail "plan review on a stale batch was not refused with the text that names plan draft, or started a round (exit $rc): $out"
}
# Bug it catches: a run that spent past its plan's --usd cap went on running (here it would hold until stopped), or
# the plan could run again, so planning spend had no bound.
t_planbudget() {
  local id out rc a b
  pl_setup
  echo 1000000 > "$STUB/pl-tokens"; touch "$STUB/pl-spend" "$STUB/pl-hold"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high --usd 0.5 "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" stopped
  [[ $(pl_rec "$id" .reason) == *"reached the plan's cap"* ]] || fail "the run was not ended at the cap: $(pl_rec "$id" .)"
  read -r a b < "$STUB/pl-tree" && ! kill -0 "$a" 2>/dev/null && ! kill -0 "$b" 2>/dev/null || fail "the CLI ($a) or its child ($b) runs on past the cap"
  jq -e --arg p "$id" 'select(.plan == $p) | .usd > 0.5' "$ST/plans/spend.jsonl" > /dev/null || fail "the run's spend is not in the ledger: $(cat "$ST/plans/spend.jsonl")"
  rm -f "$STUB/pl-hold"
  out=$(loop plan resume "$id" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"of its cap of \$0.5"* ]] || fail "a resume past the cap was not refused (exit $rc): $out"
  [ "$(wc -l < "$STUB/pl-args")" = 1 ] && [ "$(wc -l < "$ST/plans/$id/messages.jsonl")" = 1 ] || fail "a run past the cap started, or an answer was kept"
}
# Self-heals entry hcf8ad1966c2f. Bug it catches: a Codex run that spent past its cap during its turn went on (here it
# would hold until stopped): its output gives usage only at turn.completed, and the running total Codex writes to its
# session file meanwhile was never read.
t_plancodexcap() {
  local id a b
  pl_setup
  # Codex's home of the case's own: the shared one is read-only (lib.sh), and this one gets a session file.
  export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$CODEX_HOME" || fail "the case's Codex home could not be made"
  echo 1000000 > "$STUB/pl-tokens"; touch "$STUB/pl-cxlive" "$STUB/pl-hold"
  id=$(loop plan start --cli codex --model gpt-6.1-sol --effort low --usd 0.5 "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" stopped
  [[ $(pl_rec "$id" .reason) == *"reached the plan's cap"* ]] || fail "the Codex run was not ended at the cap: $(pl_rec "$id" .)"
  read -r a b < "$STUB/pl-tree" && ! kill -0 "$a" 2>/dev/null && ! kill -0 "$b" 2>/dev/null || fail "the CLI ($a) or its child ($b) runs on past the cap"
}
# Self-heals entry h142a7fa47149. Bug it catches: with the project's builder and reviewer on Codex and one issue's
# builder on Claude (`control card`), a Claude plan ran on the default login, which the guard reads for that issue's
# card (cardheld(), lib/pick.sh), so planning could spend its quota and hold the card.
t_plancardacct() {
  local id
  pl_setup
  loop control model codex gpt-6.1-sol low > /dev/null && loop control reviewer codex gpt-6.1-sol low > /dev/null \
    && loop control card 5 builder claude-sonnet-5-5 high > /dev/null || fail "the seats could not be set"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  [ "$(cat "$STUB/pl-env")" = "$T/$CASE/plan-acct" ] || fail "the Claude plan did not run on the account no card uses: $(cat "$STUB/pl-env")"
}
# Self-heals entry h1c90c1ed1371. Bug it catches: the plans folder took the checkout's umask 0002 (mode 775, and an
# older folder kept it), so another user of the host read the talks and one of the group could change plan.json and
# spend.jsonl.
t_planprivate() {
  local id
  pl_setup
  mkdir -p "$ST/plans" && chmod 775 "$ST/plans" || fail "the older plans folder could not be made"
  id=$(umask 0002 && loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  [ "$(p_owner "$ST/plans" | cut -d ' ' -f 3)" = 700 ] || fail "the plans folder is open to others: $(p_owner "$ST/plans")"
}
# Self-heals entry h5e2ca38e0cd3. Bug it catches: a message or an answer over 128 KiB (a mockup page) went to jq as one
# argument, which Linux refuses, so the mockup was never kept and the run stayed running. BASH_ENV is empty so the
# engine runs the jq program, not the runner's built-in (tools/sh-accel/load.sh), which takes an argument of any size.
t_planbig() {
  local id
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  touch "$STUB/pl-read"
  { printf '<!-- From: a.txt --><html>'; head -c 140000 /dev/zero | tr '\0' a; printf '</html>A page.'; } > "$STUB/pl-answer" && head -c 140000 /dev/zero | tr '\0' m > "$STUB/pl-big" || fail "the large texts could not be made"
  BASH_ENV='' loop plan mockup "$id" "$STUB/pl-big" || fail "plan mockup with a message of 140000 bytes failed"
  pl_wait "$id" 'done'
  [ "$(cat "$ST/plans/$id/artifacts/mockup/v1" 2>/dev/null)" = "$(sed 's/^.*-->//;s/A page\.$//' "$STUB/pl-answer")" ] || fail "the 140000-byte page was not kept as the mockup v1"
  [ "$(jq -sc 'map(.text) | .[2:] | [(.[0] | length), .[1]]' "$ST/plans/$id/messages.jsonl")" = '[140000,"A page.\n\n[mockup v1 saved]"]' ] \
    || fail "the large message and the answer outside the page are not in the talk: $(jq -sc 'map(.text | length)' "$ST/plans/$id/messages.jsonl")"
  # A newest mockup of exactly the 300,000 bytes a prompt gives whole goes in the next prompt whole: bug it catches,
  # the newline the save adds after the page was counted, so this page was called too large.
  head -c 300000 /dev/zero | tr '\0' b > "$T/$CASE/huge" && loop plan artifact "$id" mockup v2 "$T/$CASE/huge" > /dev/null || fail "mockup v2 could not be stored"
  BASH_ENV='' loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  [[ $(cat "$STUB/pl-prompt") == *$'### mockup/v2\n\n'"$(<"$T/$CASE/huge")" ]] \
    || fail "the next prompt did not give the newest mockup of 300000 bytes whole: $(tail -c 300 "$STUB/pl-prompt")"
  # One byte over is named in the next prompt by one line, not sent: bug it catches, a page of any size sent with each turn.
  printf b >> "$T/$CASE/huge" && loop plan artifact "$id" mockup v3 "$T/$CASE/huge" > /dev/null || fail "mockup v3 could not be stored"
  BASH_ENV='' loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  [[ $(cat "$STUB/pl-prompt") == *$'### mockup/v3\n\nIt is 300001 bytes, over the 300000 a prompt gives: too large to give.' ]] && ! grep -q bbbb "$STUB/pl-prompt" \
    || fail "the next prompt did not name the too large newest mockup in one line: $(tail -c 300 "$STUB/pl-prompt")"
}
# Bug it catches: plan stop left the run's CLI or a child of it running, or took away the plan's earlier files; a
# stopped turn could not be run again.
t_planstop() {
  local id a b out1
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'; out1=$(cat "$ST/plans/$id/runs/1.out")
  touch "$STUB/pl-hold"
  loop plan step "$id" - < "$STUB/pl-msg" || fail "plan step with the message on stdin failed"
  wait_until "[ -s '$STUB/pl-tree' ]" || fail "the held run never started"
  read -r a b < "$STUB/pl-tree"
  # Bug it catches: a stop confirmed for run 1 (the Board's Stop beside run 1's answer) stopped run 2, which started
  # since: a stop that names a run stops only that run.
  out1=$(loop plan stop "$id" 1 2>&1) && fail "a stop of run 1 was not refused while run 2 runs: $out1"
  [[ $out1 == *"run 1 is not the live run of plan $id (run 2 is); nothing stopped"* ]] && kill -0 "$a" && [ "$(pl_rec "$id" .state)" = running ] \
    || fail "a stop of run 1 stopped run 2, or did not say why it stopped nothing: $out1"
  out1=$(cat "$ST/plans/$id/runs/1.out")
  loop plan stop "$id" 2 > /dev/null || fail "plan stop failed"
  ! kill -0 "$a" 2>/dev/null && ! kill -0 "$b" 2>/dev/null || fail "the stopped run's CLI ($a) or its child ($b) still runs"
  [ "$(pl_rec "$id" '"\(.state) \(.run) \(.pid)"')" = 'stopped 2 null' ] || fail "the plan is not stopped: $(pl_rec "$id" .)"
  [ "$(cat "$ST/plans/$id/runs/1.out")" = "$out1" ] && [ "$(jq -sc 'map(.role)' "$ST/plans/$id/messages.jsonl")" = '["user","assistant","user"]' ] \
    || fail "the earlier run's files or the talk changed: $(cat "$ST/plans/$id/messages.jsonl")"
  [ "$(tail -n 1 "$ST/plans/$id/events.jsonl" | jq -r '"\(.run) \(.kind) \(.state)"')" = '2 end stopped' ] || fail "no end event for the stopped run"
  [ ! -e "$T/$CASE/cards/plans/$id.2" ] || fail "the stopped run's worktree was left"
  rm -f "$STUB/pl-hold"
  loop plan resume "$id" || fail "resume of the stopped turn failed"
  pl_wait "$id" 'done'
  [ "$(jq -sc 'map(.role)' "$ST/plans/$id/messages.jsonl")" = '["user","assistant","user","assistant"]' ] || fail "resume did not answer the stopped turn"
}
# Bug it catches: plan stop printed that it stopped a run whose CLI had ended before the stop reached it, while the
# runner, which no longer takes a TERM then, recorded the run done. The case holds the plans' index lock so the
# runner waits at it past that point; the stop is let go on once it has sent its TERM and waits for the runner.
t_planstopdone() {
  local id fd sp g
  pl_setup
  mkfifo "$STUB/pl-gate" || fail "the gate could not be made"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  # The open blocks until the run's CLI opens the gate. The runner takes the plans' index lock for its grounding
  # writes before it starts the CLI (planrun()), so the case takes that lock only once the CLI waits at the gate. Bug
  # of the case: it took the lock first, and the runner then never started the CLI. A CLI that never comes is ended
  # by the file's timeout.
  exec {g}> "$STUB/pl-gate"
  exec {fd}>>"$ST/plans/index.lock" && flock "$fd" || fail "the plans' index lock could not be taken"
  echo go >&"$g"; exec {g}>&-
  wait_until "pl_under $(pl_rec "$id" .pid) flock" || fail "the runner never came to the plans' lock"
  loop plan stop "$id" > "$T/$CASE/stop" 2>&1 {fd}>&- & sp=$! # the lock's descriptor closed: a copy of it holds the lock
  # The stop's process is found by its command line: the case runner may start it in its zygote, not under $sp.
  wait_until "pl_stopwaits $id" || fail "plan stop never came to wait for the runner"
  exec {fd}>&-
  wait "$sp" || fail "plan stop failed: $(cat "$T/$CASE/stop")"
  [ "$(pl_rec "$id" .state)" = 'done' ] || fail "the run the CLI had ended is not recorded done: $(pl_rec "$id" .)"
  grep -q 'run 1 ended done before the stop reached it' "$T/$CASE/stop" || fail "plan stop did not say the run had ended done: $(cat "$T/$CASE/stop")"
}
# Bug it catches: a Stop or a resume confirmed on the Board at one planRev acted on the plan after a run started since
# (the Board's Stop of run 1 stopped run 2): with --rev, plan stop and plan resume refuse a plan at another planRev.
t_planrev() {
  local id rev out rc
  pl_setup
  touch "$STUB/pl-hold"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  wait_until "[ -s '$STUB/pl-tree' ]" || fail "the held run never started"
  rev=$(pl_rec "$id" .planRev)
  out=$(loop plan stop "$id" --rev $((rev - 1)) 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"changed since it was read"* ]] || fail "a stop at an older planRev was not refused (exit $rc): $out"
  [ "$(pl_rec "$id" .state)" = running ] || fail "a stop at an older planRev stopped the run: $(pl_rec "$id" .)"
  # The Board's form: the planRev and the run its bar named (dashboard_server_plans.py's plan_script()).
  loop plan stop "$id" --rev "$rev" 1 > /dev/null || fail "plan stop of run 1 at the plan's planRev failed"
  [ "$(pl_rec "$id" '"\(.state) \(.run)"')" = 'stopped 1' ] || fail "the plan is not stopped: $(pl_rec "$id" .)"
  rev=$(pl_rec "$id" .planRev)
  out=$(loop plan resume "$id" --rev $((rev - 1)) 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"changed since it was read"* ]] || fail "a resume at an older planRev was not refused (exit $rc): $out"
  [ "$(pl_rec "$id" '"\(.state) \(.run)"')" = 'stopped 1' ] || fail "a refused resume ran the turn: $(pl_rec "$id" .)"
  out=$(loop plan stop "$id" --rev x 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"takes <id> [--rev <planRev>]"* ]] || fail "a --rev that is no number was not refused (exit $rc): $out"
}
# Bug it catches: a planning run that failed wrote its error or spend into the belt's state (its records, control
# record or limit marks), where it could hold back the cards.
t_planerror() {
  local id before
  pl_setup
  touch "$STUB/pl-fail"
  before=$(cd "$ST" && find . -path ./plans -prune -o -type f -print0 | sort -z | xargs -0 md5sum)
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" failed
  [[ $(pl_rec "$id" .reason) == "exit 1: the model service is down" ]] || fail "the error is not in the plan's record: $(pl_rec "$id" .reason)"
  [ "$(jq -r .usd "$ST/plans/spend.jsonl")" = 0 ] || fail "a run that printed nothing was not priced at 0: $(cat "$ST/plans/spend.jsonl")"
  [ "$(cd "$ST" && find . -path ./plans -prune -o -type f -print0 | sort -z | xargs -0 md5sum)" = "$before" ] \
    || fail "a planning run changed the belt's state: $(diff <(echo "$before") <(cd "$ST" && find . -path ./plans -prune -o -type f -print0 | sort -z | xargs -0 md5sum))"
}
# Bug it catches: the Mockup lab's pins and boxes had no place on the host, so a reload lost them; or keeping them
# changed the planRev or made the review stale, as an artifact does; or a list of 201 pins, one over 262,144 bytes,
# or one with an entry that is not an object was kept.
t_planpins() {
  local rev r rc x
  pf_setup
  rev=$(pl_rec "$PFID" .planRev)
  r=$(loop plan list | jq -c '.[0].pins')
  [ "$r" = '[]' ] || fail "a plan with no pins did not list pins as []: $r"
  printf '%s\n' '[{"x": 10, "y": 20, "note": "a"}, {"x": 1, "y": 2, "w": 30, "h": 40}]' > "$T/$CASE/pins"
  loop plan pins "$PFID" "$T/$CASE/pins" > /dev/null || fail "plan pins with 2 pins failed"
  r=$(loop plan list | jq -c '.[0] | [.pins, .planRev, .round.stale]')
  [ "$r" = "[[{\"x\":10,\"y\":20,\"note\":\"a\"},{\"x\":1,\"y\":2,\"w\":30,\"h\":40}],$rev,false]" ] \
    || fail "plan list did not give the 2 pins with planRev $rev and a review that is not stale: $r"
  jq -nc '[range(201) | {x: .}]' > "$T/$CASE/p201"
  jq -nc '[{note: ("x" * 262144)}]' > "$T/$CASE/pbig"
  printf '%s\n' '[{"x": 1}, 2]' > "$T/$CASE/pnum"
  for x in p201 pbig pnum; do
    r=$(loop plan pins "$PFID" "$T/$CASE/$x" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $r == *"nothing changed"* ]] || fail "plan pins of $x was not refused (exit $rc): $r"
  done
  [ "$(loop plan list | jq -c '.[0].pins | length')" = 2 ] || fail "a refused list of pins changed the kept pins: $(cat "$ST/plans/$PFID/pins.json")"
}

# Bug it catches (F1 of the fifth Mockup lab follow-up): `plan pins` replaced the whole list with no check of the
# list the sender last read, so a tab that had not read the pin another tab saved (its Undo sent before its next
# read) erased that pin. With a base, the pins are kept only while the host's pins are still that base.
t_planpinsbase() {
  local r rc
  pf_setup
  printf '%s\n' '{"pins": [{"num": 1}], "base": []}' > "$T/$CASE/a"
  loop plan pins "$PFID" "$T/$CASE/a" > /dev/null || fail "plan pins with the base [] on a plan with no pins failed"
  printf '%s\n' '[{"num": 1}, {"num": 200}]' > "$T/$CASE/b"                       # tab B saves pin 200
  loop plan pins "$PFID" "$T/$CASE/b" > /dev/null || fail "plan pins of tab B failed"
  printf '%s\n' '{"pins": [], "base": [{"num": 1}]}' > "$T/$CASE/stale"           # tab A's Undo, from its read of pin 1
  r=$(loop plan pins "$PFID" - < "$T/$CASE/stale" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $r == *"changed since they were read"*"nothing changed"* ]] || fail "plan pins on a stale base was not refused (exit $rc): $r"
  [ "$(loop plan list | jq -c '.[0].pins')" = '[{"num":1},{"num":200}]' ] || fail "a stale base changed the kept pins: $(cat "$ST/plans/$PFID/pins.json")"
  printf '%s\n' '{"pins": [], "base": [{"num": 1}, {"num": 200}], "x": 1}' > "$T/$CASE/odd"
  r=$(loop plan pins "$PFID" "$T/$CASE/odd" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $r == *"exactly pins and base"* ]] || fail "plan pins of an object with another key was not refused (exit $rc): $r"
  printf '%s\n' '{"base": [{"num": 1}, {"num": 200}], "pins": []}' > "$T/$CASE/now"
  loop plan pins "$PFID" "$T/$CASE/now" > /dev/null || fail "plan pins on the base the host holds failed"
  [ "$(loop plan list | jq -c '.[0].pins')" = '[]' ] || fail "plan pins on the base the host holds was not kept: $(cat "$ST/plans/$PFID/pins.json")"
}
