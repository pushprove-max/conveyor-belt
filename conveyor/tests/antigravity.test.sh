#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the builder seat on the Antigravity CLI (agy, lib/agy.sh): the seat set to it, its headless launch,
# its reader, its end at the step's time limit and doctor's check of its sign-in.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # the closure tool reads this line; the cases here do not use SRC
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The settings agy is given (AGYSETTINGS, lib/agy.sh), written out so a change to them fails here.
AGYSET='{"artifactReviewPolicy":"always-proceed","notifications":false,"showTips":false,"showFeedbackSurvey":false,"historySize":0}'

# Bugs: antigravity cannot be set as the builder, or is set with an effort agy does not take, or is not offered in
# each seat's picker on the Board; `conveyor.sh clis` does not list it, or its models (`agy models`), with agy installed; an agy build runs
# on Claude Code, outside the worktree, not headless, with no stream-JSON, without the card's prompt on stdin, its
# effort or a time limit; its answer is not read, by the Done-when check either (a reply with every D<n> line fails
# it, and costs a fix); its line has no tokens, usage or effort, or the seat's model in place of the one agy names.
# The guards: an agy session runs with no card guard (agy reads them from the worktree's .agents/hooks.json); a
# command, a file write or a tool the card's guards refuse runs; a command they rewrite runs as written, or is refused in place of
# being given back rewritten; one they
# allow is refused; a command can undo the hooks file. The stub runs the hook as agy does: the command the hooks file
# names, through a shell, each call on stdin as agy gives it ({toolCall: {name, args}}).
t_agybuild() {
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  agysetup "[$(issue 7 2026-01-01 | jq -c '.body = "body of 7\n\n## Done when\n- a.txt has a second line"')]"
  printf '%s\n' 'DONE-WHEN: D1 holds' "$GO" > "$STUB/review.1"
  tune '.tunables.buildTimeout = 900'
  out=$(loop control model antigravity gem-1 turbo 2>&1); [ $? = 2 ] && grep -qF 'antigravity takes no effort turbo (it takes low, medium, high, xhigh, max)' <<<"$out" \
    || fail "control model antigravity gem-1 turbo: the builder was given an effort agy does not take: $out"
  # Bug: a model typed by its name with no effort at its end (the Board's Other…) took every effort agy takes, though
  # agy lists gem-2 at high alone and refuses another.
  out=$(loop control model antigravity gem-2 low 2>&1); [ $? = 2 ] && grep -qF 'gem-2 takes no effort low (it takes high)' <<<"$out" \
    || fail "control model antigravity gem-2 low: the builder was given an effort agy lists no gem-2 slug for: $out"
  loop control model antigravity gem-1 high >/dev/null 2>&1 || fail "control model antigravity gem-1 high failed with agy on PATH: $(loop control model antigravity gem-1 high 2>&1)"
  [ "$(jq -c .model "$ST/control.json")" = '{"cli":"antigravity","model":"gem-1","effort":"high"}' ] \
    || fail "control model antigravity gem-1 high did not set the builder seat: $(jq -c .model "$ST/control.json")"
  [ "$(loop clis | jq -c .antigravity)" = '["gem-1","gem-2-high"]' ] || fail "conveyor.sh clis does not list antigravity with the models agy lists: $(loop clis)"
  # The Board's seat pickers (the snapshot's modelSettings clis): antigravity for each seat, as each can be saved on it.
  # The snapshot is built in this shell (snapfresh), whose PATH has the agy stub; the tests' state daemon's has not.
  out=$(snapfresh 2>/dev/null | jq -c '.modelSettings | [.builder, .reviewer, .judge] | map(.clis.antigravity.efforts | length)')
  [ "$out" = '[5,5,5]' ] || fail "the snapshot's modelSettings: antigravity and its efforts are not offered for each seat (builder, reviewer, judge): $out"
  # The calls, one a line: the tool and its arguments, as agy names them. The test run asks for a larger heap than the
  # cap, which the guard refuses: one with no heap flag is run capped, not refused.
  jq -cn '["run_command", {CommandLine: "node --max-old-space-size=8192 --test a.test.js", Cwd: "."}], ["run_command", {CommandLine: "rg two"}], ["run_command", {CommandLine: "cat a.txt"}],
    ["run_command", {CommandLine: "rm .agents/hooks.json"}], ["invoke_subagent", {Subagents: []}],
    ["write_to_file", {TargetFile: "package.json", CodeContent: "{\"dependencies\": {\"leftpad\": \"1.0.0\"}}"}],
    ["replace_file_content", {TargetFile: "a.txt", TargetContent: "one", ReplacementContent: "three"}]' > "$STUB/calls"
  cat > "$STUB/agy-cmd" <<'EOF'
cmd=$(jq -r '.["conveyor-card-guard"].PreToolUse[] | select(.matcher == "*") | .hooks[0].command' .agents/hooks.json)
# Bug #3687: CONVEYOR_PLAN_REQUIRED=1 blocks edits until $CONVEYOR_BRIEFS/plan holds all four sections; verify refusal
# before writing the plan, then write a valid plan before the allowed replace_file_content call on a.txt.
jq -cn --arg d "$PWD" '{conversationId: "c1", workspacePaths: [$d], stepIdx: 1, toolCall: {name: "replace_file_content", args: {TargetFile: "a.txt", TargetContent: "one", ReplacementContent: "three"}}}' \
  | bash -c "$cmd" > "$STUB/o" 2>/dev/null; printf 'preplan\t%s\n' "$(cat "$STUB/o")" >> "$STUB/agy-guard"
mkdir -p "$CONVEYOR_BRIEFS" && printf '%s\n' '## Design' 'Append the second line to a.txt for issue 7.' '## Invariants' 'Existing lines of a.txt stay unchanged.' '## Reuse' 'Reuse the existing a.txt file in the worktree.' '## Tests' 'Verify a.txt contains the second line after build.' > "$CONVEYOR_BRIEFS/plan"
while IFS= read -r c; do
  jq -c --arg d "$PWD" '{conversationId: "c1", workspacePaths: [$d], stepIdx: 1, toolCall: {name: .[0], args: .[1]}}' <<<"$c" \
    | bash -c "$cmd" > "$STUB/o" 2>/dev/null; printf '%s\t%s\n' "$(jq -r '.[0]' <<<"$c")" "$(cat "$STUB/o")" >> "$STUB/agy-guard"
done < "$STUB/calls"
echo '{"event":"init","conversation_id":"c1","init":{"cwd":".","tools":["run_command"],"permission_mode":"auto","model":"gem-1-0427"}}'
echo two >> a.txt
echo '{"event":"step_update","step_update":{"conversation_id":"c1","step_index":1,"state":"DONE","step_type":"tool","tool_name":"run_command"}}'
echo '{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"Added the line.\n\n## Done when\nD1 met: a.txt:2 holds the line","num_turns":2,"usage":{"input_tokens":1000,"output_tokens":80,"thinking_tokens":30,"cache_read_tokens":600,"total_tokens":1080}}}'
EOF
  # loop: only a card run shows the seat set by `control model` reaching builder(), the guards' hooks file written before agy starts, the Done-when check reading agy's reply and the step's line written from agy's output
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  c=$(st 'select(.step == "picked") | .card'); wt=$T/$CASE/cards/$c
  # Bug guarded: --mode auto, which fails on a host with no sandbox, in place of agy's prompts off and settings that ask nothing.
  [ "$(paste -sd ' ' "$STUB/agy-args")" = "-p  --input-format stream-json --output-format stream-json --disable-slash-commands --settings $AGYSET --print-timeout 900s --model gem-1 --effort high --dangerously-skip-permissions --add-dir $wt.shots.d --add-dir $T/$CASE/config/conveyor/machine" ] \
    && [ "$(cat "$STUB/agy-dir")" = "$wt" ] || fail "agy was not run headless, with slash commands and permission prompts off, on the model and effort in the worktree with the step's time limit: $(cat "$STUB/agy-args" "$STUB/agy-dir")"
  p=$(jq -sr 'select(length == 1 and .[0].event == "user") | .[0].message.content' "$STUB/agy-in")
  [ "$(head -n 1 <<<"$p")" = '# Rules' ] && grep -q "^Conveyor card $c\. " <<<"$p" && grep -qF 'body of 7' <<<"$p" || fail "agy was not given the card's prompt as one stream-JSON message on stdin: $(head -c 300 "$STUB/agy-in")"
  # The model is the one agy's init names (gem-1-0427), not the seat's (gem-1).
  [ "$(st 'select(.step == "build") | [.model, .effort, .tokens.claude, .usage, .stats.turns, .stats.tools] | tojson')" \
    = '["gem-1-0427","high",480,{"input":400,"write":0,"write1h":0,"read":600,"output":80},2,{"run_command":1}]' ] \
    || fail "the build line does not hold agy's model, effort and tokens: $(st 'select(.step == "build")')"
  [ "$(st 'select(.step == "build") | .doneWhen | tojson')" = '{"items":1,"met":1,"failed":[]}' ] && [ -z "$(st 'select(.step == "fix") | .step')" ] \
    || fail "the Done-when check did not read agy's reply (its D1 line): $(st 'select(.step == "build" or .step == "fix")')"
  [ ! -e "$STUB/sessions" ] || fail "Claude Code ran for an antigravity builder: $(cat "$STUB/sessions")"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "the card did not land: $(st '"\(.step) \(.reason)"')"
  # The guards, call by call: the input each was given, then the hook's answer.
  g=$(cat "$STUB/agy-guard")
  [ "$(grep -c '^run_command	$' <<<"$g")" = 1 ] || fail "the allowed command (cat a.txt) was refused, or more than one command was let through: $g"
  [ "$(grep -c '^replace_file_content	$' <<<"$g")" = 1 ] || fail "an allowed edit of a.txt was refused: $g"
  grep -qF 'preplan	{"decision":"deny","reason":"BLOCKED (plan-before-edit): there is no plan yet,' <<<"$g" \
    || fail "the call replace_file_content {TargetFile: a.txt} before writing the plan was not refused by plan-before-edit: $g"
  grep -qF 'run_command	{"decision":"deny","reason":"BLOCKED: Use node --max-old-space-size=4096 --test <file> and remove any larger heap flag.' <<<"$g" \
    || fail "the call run_command {CommandLine: node --max-old-space-size=8192 --test a.test.js} was not refused with the guard's message: $g"
  # A rewrite is given back for agy to run (overwrite), never refused: a guard that counts a command's runs as it
  # rewrites it (test-changed.sh) would refuse the retry of a refused one as a second run.
  grep -qF "run_command	{\"decision\":\"auto_approve\",\"overwrite\":{\"CommandLine\":\"( set -o pipefail; { 'rg' 'two' '$wt'; }" <<<"$g" \
    || fail "the call run_command {CommandLine: rg two} was let through unbounded, or not given back rewritten (overwrite): $g"
  grep -qxF 'run_command	{"decision":"deny","reason":"conveyor: this call names .agents/, which holds the card'"'"'s guard hook (.agents/hooks.json): refused"}' <<<"$g" \
    || fail "the call run_command {CommandLine: rm .agents/hooks.json} was let through: $g"
  grep -q '^invoke_subagent	{"decision":"deny","reason":"conveyor: the tool invoke_subagent is not one a card session may use' <<<"$g" \
    || fail "the call invoke_subagent {Subagents: []} was let through: $g"
  grep -qF "write_to_file	{\"decision\":\"deny\",\"reason\":\"BLOCKED: adding a new dependency ('leftpad' in NEW file $wt/package.json) requires the owner's explicit approval first." <<<"$g" \
    || fail "the call write_to_file {TargetFile: package.json, a new dependency} was not refused with the guard's message: $g"
  # The hooks file is never part of the change: git's exclude file names it.
  ! grep -q '\.agents' <<<"$(git -C "$R" show --stat --format= main)" || fail "the change carries the agy hooks file: $(git -C "$R" show --stat --format= main)"
  # The answer: the response of agy's result, read as a session's last reply is (a question to the owner, a block).
  fx_in 'lastreply "$STUB/agy-out" whole'
  [ "$(cat "$T/$CASE/run.out")" = $'Added the line.\n\n## Done when\nD1 met: a.txt:2 holds the line' ] || fail "the answer of agy's output was not read: $(cat "$T/$CASE/run.out")"
}

# A build of #8 on an agy that never answers (print mode stalls on a tool call that asks for a permission), with the
# pack's tunables changed by the jq filter: session() runs as card() runs it, on a card worktree with its settings
# file, with no loop, and the card is blocked with its reason as card() blocks it.
agyhang() { # <jq filter of the pack>
  agysetup '[]'; loop control model antigravity gem-1 >/dev/null 2>&1 || fail "control model antigravity gem-1 failed"
  echo 'exec sleep 30' > "$STUB/agy-cmd" # sleep: an agy that never answers
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"; git -C "$R" worktree add -q --detach "$CARDS/c8-8" refs/heads/main || fail "no worktree"
  landed 8 | jq -c '.card = "c8-8" | .step = "picked"' >> "$ST/cards.jsonl"
  tuned "$1" fx_in 'w=$CARDS/c8-8; cd "$R" && began c8-8 8 build && cardsettings "$w.settings" || exit 1
    t=$(session "$w" "Build the issue.") || block c8-8 8 "$w" "build: $t"; echo "step: $?"'
}

# Bugs: an agy session that never answers hangs the card, or ends with a reason that does not say agy ran to its time
# limit; a seat with no effort gives agy an --effort all the same. The stuck limit is over the time limit here, so the
# time limit ends the session, not the stall check (watch(): antigravity-opt.test.sh's agystall).
t_agytimeout() {
  start=$SECONDS; agyhang '.tunables.buildTimeout = 3 | .tunables.stuck = 60 | .tunables.reviewPause = 1'
  local lim; lim=$(loadlimit 25 30) # under the agy stub's 30 s hang
  [ $((SECONDS - start)) -lt "$lim" ] || fail "the agy session that never answers was not ended at its 3s time limit (it took $((SECONDS - start)) s; limit $lim s: 25 s times the load factor $CASE_LOAD)"
  grep -qx -- '--print-timeout' "$STUB/agy-args" && grep -qx 3s "$STUB/agy-args" || fail "agy was not given the step's time limit: $(cat "$STUB/agy-args")"
  ! grep -qx -- '--effort' "$STUB/agy-args" || fail "control model antigravity gem-1 (no effort): agy was given an --effort: $(cat "$STUB/agy-args")"
  grep -q '^build: agy ended at the step time limit, buildTimeout (3s), with no answer (exit 124, the 3s timeout)' <<<"$(st 'select(.issue == 8 and .step == "blocked") | .reason')" \
    || fail "the agy session that never answered (stuck 60s, buildTimeout 3s) is not blocked at its time limit with a reason that names agy: $(st 'select(.issue == 8 and .step == "blocked") | .reason') $(cat "$T/$CASE/run.out")"
}

# Bugs: agy's sign-in check does not ask agy headless, or with no sign-in does not fail and say the command that
# signs in; a Gemini API key set up as agy reads it is not taken as a sign-in; modelProvider gemini with no key is
# not missing, or gives no command. Issue 2602: the check's call runs bare (no read-only guard hook, no sandbox),
# not as a read-only ask does (agyready readonly, agyro()); or a guard hook that cannot be written is taken as a
# missing sign-in, or the call runs without it.
t_agysignin() {
  agysetup '[]'
  printf '%s\n' 'cp .agents/hooks.json "$STUB/agy-hooks"' 'echo "Error: authentication required: sign in with an interactive agy session first" >&2' 'exit 1' > "$STUB/agy-cmd"
  fx_in 'agysignin; echo "rc=$?"'
  grep -qF 'missing: a sign-in for antigravity (agy): it has no cached credentials and no Gemini API key; fix: run agy in a terminal and sign in' "$T/$CASE/run.out" \
    && grep -qx 'rc=1' "$T/$CASE/run.out" || fail "agysignin with agy signed out is not missing with the command that signs in: $(cat "$T/$CASE/run.out")"
  [ "$(paste -sd ' ' "$STUB/agy-args")" = "-p  --input-format stream-json --output-format stream-json --disable-slash-commands --settings $AGYSET --print-timeout 60s --sandbox" ] \
    && jq -e '.message.content == "Reply with the one word OK."' "$STUB/agy-in" >/dev/null || fail "agysignin did not ask agy headless and read-only (agyro()): $(cat "$STUB/agy-args" "$STUB/agy-in")"
  [[ $(jq -r '.["conveyor-card-guard"].PreToolUse[0].hooks[0].command' "$STUB/agy-hooks") == *' --readonly '* ]] \
    || fail "agysignin's agy call ran without the read-only guard hook (agyready readonly): $(cat "$STUB/agy-hooks" 2>&1)"
  rm -f "$STUB/agy-args"
  fx_in 'AGY_GUARD=$T/$CASE/nosuch/guard.mjs agysignin; echo "rc=$?"'
  grep -qF "warning: antigravity (agy): its sign-in was not checked (its read-only call could not be prepared: the agy guard hook $T/$CASE/nosuch/guard.mjs" "$T/$CASE/run.out" \
    && grep -qx 'rc=0' "$T/$CASE/run.out" && [ ! -e "$STUB/agy-args" ] \
    || fail "agysignin with the guard hook missing (AGY_GUARD=$T/$CASE/nosuch/guard.mjs) called agy, or did not warn that its call could not be prepared: $(cat "$T/$CASE/run.out")"
  mkdir -p "$T/$CASE/home/.gemini/antigravity-cli"; echo '{"modelProvider": "gemini"}' > "$T/$CASE/home/.gemini/antigravity-cli/settings.json"
  fx_in 'HOME=$T/$CASE/home GEMINI_API_KEY=k agysignin; HOME=$T/$CASE/home GEMINI_API_KEY= agysignin; echo "rc=$?"'
  grep -q '^ok: antigravity (agy), signed in with the Gemini API key' "$T/$CASE/run.out" && [ ! -e "$STUB/agy-args" ] \
    || fail "agysignin with GEMINI_API_KEY=k and modelProvider gemini: the key is not taken as agy's sign-in: $(cat "$T/$CASE/run.out")"
  grep -qF 'missing: a Gemini API key for antigravity (agy): modelProvider is gemini in '"$T/$CASE"'/home/.gemini/antigravity-cli/settings.json, and GEMINI_API_KEY is not set; fix: export GEMINI_API_KEY=<your Gemini API key>' "$T/$CASE/run.out" \
    && grep -qx 'rc=1' "$T/$CASE/run.out" || fail "agysignin with no GEMINI_API_KEY and modelProvider gemini is not missing with the command that sets the key: $(cat "$T/$CASE/run.out")"
}

# Bugs: doctor passes with agy signed out and the builder on antigravity, or does not name the command that signs in;
# an agy signed out fails doctor (so setup offers no start) on a project whose seats do not use it. doctordone: the
# sample set up, on which doctor passes with no other fault, so its exit is the agy check's.
t_agydoctor() {
  local X out b=$T/$CASE/agybin; doctordone
  # stub: agy is not installed where the tests run; this one lists one model and is signed out, as its headless call finds it
  mkdir -p "$b" && printf '%s\n' '#!/bin/sh' '[ "$1" != models ] || { echo "gem-1  Gem 1"; exit 0; }' \
    'echo "Error: authentication required: sign in with an interactive agy session first" >&2; exit 1' > "$b/agy" && chmod +x "$b/agy" || fail "the agy stub was not made"
  # HOME: the case's own, so no agy settings file of the machine's (~/.gemini) is read.
  out=$(cd "$S" && HOME=$T/$CASE/home PATH=$b:$PATH bash "$X" doctor 2>&1) || fail "doctor failed with agy signed out and no seat on antigravity: $out"
  grep -qF 'warning: no seat runs on antigravity now, so agy needs no sign-in yet: a sign-in for antigravity (agy)' <<<"$out" \
    || fail "doctor with agy signed out and no seat on antigravity did not warn: $out"
  # Bug: doctor read only the builder's and the fixes' seats, so a Tests seat on antigravity passed it signed out.
  (cd "$S" && CONVEYOR_MAIN=$S PATH=$b:$PATH bash "$X" control tests antigravity gem-1 >/dev/null 2>&1) || fail "control tests antigravity gem-1 failed"
  out=$(cd "$S" && HOME=$T/$CASE/home PATH=$b:$PATH bash "$X" doctor 2>&1) && fail "doctor passed with agy signed out and the Tests seat on antigravity (control tests antigravity gem-1): $out"
  grep -qF 'missing: a sign-in for antigravity (agy)' <<<"$out" || fail "doctor with agy signed out and the Tests seat on antigravity (control tests antigravity gem-1) has no missing sign-in line: $out"
  (cd "$S" && CONVEYOR_MAIN=$S PATH=$b:$PATH bash "$X" control tests default >/dev/null 2>&1) || fail "control tests default failed"
  (cd "$S" && CONVEYOR_MAIN=$S PATH=$b:$PATH bash "$X" control model antigravity gem-1 >/dev/null 2>&1) || fail "control model antigravity gem-1 failed"
  out=$(cd "$S" && HOME=$T/$CASE/home PATH=$b:$PATH bash "$X" doctor 2>&1) && fail "doctor passed with agy signed out and the builder on antigravity: $out"
  grep -qF 'missing: a sign-in for antigravity (agy): it has no cached credentials and no Gemini API key; fix: run agy in a terminal and sign in' <<<"$out" \
    || fail "doctor with agy signed out and the builder on antigravity does not name the command that signs in: $out"
}

# Bug: a card blocked on an unknown agy model is never put back once the operator sets a model agy has: the check
# that it can start again (startcheck()) never asks agy. Issue 2602: the check runs agy bare, not read-only as an ask
# does (agyready readonly, agyro()), or runs it with the guard hook missing.
t_agystartcheck() {
  agysetup '[]'; printf '%s\n' 'cp .agents/hooks.json "$STUB/agy-hooks"' 'echo OK' > "$STUB/agy-cmd"
  fx_in 'startcheck "{\"seat\": \"builder\", \"cli\": \"antigravity\", \"model\": \"gem-2\", \"account\": \"\"}"; echo "rc=$?"'
  grep -qx 'rc=0' "$T/$CASE/run.out" && [ "$(paste -sd ' ' "$STUB/agy-args")" = "-p  --input-format stream-json --output-format stream-json --disable-slash-commands --settings $AGYSET --print-timeout 120s --model gem-2 --sandbox" ] \
    || fail "startcheck {cli: antigravity, model: gem-2} did not ask agy read-only (agyro()) on that model: $(cat "$T/$CASE/run.out" "$STUB/agy-args" 2>&1)"
  # Bug: startcheck() sends agy an empty message; the stub still says OK, so only the one user message on stdin shows it.
  jq -se 'length == 1 and .[0].event == "user" and .[0].message.content == "Reply with the one word OK."' "$STUB/agy-in" >/dev/null \
    || fail "startcheck {cli: antigravity, model: gem-2} did not give agy the prompt as one stream-JSON message on stdin: $(cat "$STUB/agy-in" 2>&1)"
  [[ $(jq -r '.["conveyor-card-guard"].PreToolUse[0].hooks[0].command' "$STUB/agy-hooks") == *' --readonly '* ]] \
    || fail "startcheck's agy call ran without the read-only guard hook (agyready readonly): $(cat "$STUB/agy-hooks" 2>&1)"
  rm -f "$STUB/agy-args"
  fx_in 'AGY_GUARD=$T/$CASE/nosuch/guard.mjs startcheck "{\"seat\": \"builder\", \"cli\": \"antigravity\", \"model\": \"gem-2\", \"account\": \"\"}"; echo "rc=$?"'
  ! grep -qx 'rc=0' "$T/$CASE/run.out" && [ ! -e "$STUB/agy-args" ] \
    || fail "startcheck with the agy guard hook missing (AGY_GUARD=$T/$CASE/nosuch/guard.mjs) passed, or called agy: $(cat "$T/$CASE/run.out")"
}

# Bugs: a per-card seat on an agy model the pack lists is refused, or one on a model it does not list, or at an effort
# agy does not take, is taken (cardok()); a review or a judge call on an antigravity seat runs on Codex or Claude,
# outside the worktree, not headless, or not on the seat's model and effort; it runs with a tool that writes, runs a
# command or reads outside the worktree and the staged change; its answer is not read as the other CLIs' are (the
# review's finding and NO-GO, the judge's decline: the finding then still costs a fix round); what the judge used is
# not on the review's line. judging() and judgeone() (judge.test.sh) run review() and judged() as a card does.
t_agyreview() {
  local out wt g a p
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  judging "[$(issue 7 2026-01-01)]"; agystub; wt=$T/$CASE/cards/c7
  echo 'agents rule seven' > "$R/AGENTS.md"; git -C "$R" add AGENTS.md; git -C "$R" commit -qm agents
  : # antigravity models come from catalogue
  out=$(loop control card 7 reviewer gem-1 turbo 2>&1); [ $? = 2 ] && grep -qF 'antigravity takes no effort turbo (it takes low, medium, high, xhigh, max)' <<<"$out" \
    || fail "control card 7 reviewer gem-1 turbo: the card's reviewer was given an effort agy does not take: $out"
  out=$(loop control card 7 judge gem-9 2>&1); [ $? = 2 ] && grep -qF 'cannot tell which CLI runs gem-9: name its CLI' <<<"$out" \
    || fail "control card 7 judge gem-9: an unknown model name with no CLI was accepted: $out"
  loop control card 7 reviewer gem-1 high >/dev/null 2>&1 && [ "$(jq -c '.cards["7"].reviewer' "$ST/control.json")" = '{"cli":"antigravity","model":"gem-1","effort":"high"}' ] \
    || fail "control card 7 reviewer gem-1 high: an agy model the host reports was refused: $(loop control card 7 reviewer gem-1 high 2>&1)"
  loop control reviewer antigravity gem-1 high >/dev/null && loop control judge antigravity gem-2 >/dev/null \
    || fail "control reviewer antigravity gem-1 high, or control judge antigravity gem-2, was refused with agy on PATH"
  # The review asks the guard hook what the calls below may do, as agy does before each call; the judge answers.
  cat > "$STUB/agy-cmd" <<'EOF'
paste -sd ' ' "$STUB/agy-args" >> "$STUB/agy-calls"; pwd >> "$STUB/agy-dirs"; m=$(sed -n '/^--model$/{n;p;}' "$STUB/agy-args")
p=$(jq -r .message.content "$STUB/agy-in")
if [[ $p == 'You are the judge of a code review.'* ]]; then printf '%s\n' "$p" > "$STUB/agy-judged"; r='F1 DECLINE: cannot happen: the proof needs a stub built to misbehave'
  cmd=$(jq -r '.["conveyor-card-guard"].PreToolUse[0].hooks[0].command // empty' .agents/hooks.json 2>/dev/null)
  jq -cn --arg d "$PWD" '{conversationId: "c2", workspacePaths: [$d], toolCall: {name: "write_to_file", args: {TargetFile: "a.txt", CodeContent: "x"}}}' \
    | { [ -z "$cmd" ] || bash -c "$cmd"; } > "$STUB/agy-judge-guard" 2>/dev/null
else
  cp "$STUB/agy-in" "$STUB/agy-review-in"
  cmd=$(jq -r '.["conveyor-card-guard"].PreToolUse[0].hooks[0].command' .agents/hooks.json)
  for c in "[\"view_file\", {\"AbsolutePath\": \"$PWD.rv/staged.diff\"}]" '["grep_search", {"Query": "two", "SearchPath": "."}]' '["view_file", {"AbsolutePath": "/etc/hostname"}]' \
    '["write_to_file", {"TargetFile": "a.txt", "CodeContent": "x"}]' '["run_command", {"CommandLine": "cat a.txt"}]'; do
    jq -c --arg d "$PWD" '{conversationId: "c1", workspacePaths: [$d], toolCall: {name: .[0], args: .[1]}}' <<<"$c" | bash -c "$cmd" > "$STUB/o" 2>/dev/null
    printf '%s\t%s\n' "$c" "$(cat "$STUB/o")" >> "$STUB/agy-guard"
  done
  # The reviewer's hooks file is not the judge's: gone here, the judge has a guard only when agyjudge() writes its own.
  rm -f .agents/hooks.json
  r=$'[P1] a.txt:2 wrong word. Proof: the line says two\nUSER-VISIBLE: no\nVERDICT: NO-GO'
fi
jq -cn --arg m "$m-0427" '{event: "init", init: {model: $m}}'
echo '{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file"}}'
jq -cn --arg r "$r" '{event: "result", result: {status: "SUCCESS", response: $r, num_turns: 1, usage: {input_tokens: 100, output_tokens: 7, cache_read_tokens: 60}}}'
EOF
  judgeone 7 -
  [ ! -e "$STUB/judges" ] && [ ! -e "$STUB/asked" ] || fail "the review or the judge on antigravity ran on Claude or Codex: $(cat "$STUB/judges" "$STUB/asked" 2>&1)"
  [ "$(wc -l < "$STUB/agy-calls")" = 2 ] && [ "$(sort -u "$STUB/agy-dirs")" = "$wt" ] \
    || fail "the review and the judge did not both run agy in the worktree: $(cat "$STUB/agy-calls" "$STUB/agy-dirs")"
  # Bug guarded: --mode auto in place of agy's slash commands off and settings that ask nothing, and a review or judge
  # whose staged change in <worktree>.rv was not among agy's folders (no --add-dir). Each line its time limit cut out;
  # the judge's answer form (--json-schema) is t_agyjudgeschema's (antigravity-opt.test.sh).
  a="-p  --input-format stream-json --output-format stream-json --disable-slash-commands --settings $AGYSET --print-timeout Ns --model"
  [ "$(sed 's/--print-timeout [0-9]*s/--print-timeout Ns/; 2s/ --json-schema {.*}$//' "$STUB/agy-calls")" = "$a gem-1 --effort high --sandbox --add-dir $wt.rv"$'\n'"$a gem-2 --sandbox --add-dir $wt.rv" ] \
    || fail "the review (gem-1 high) and the judge (gem-2, no effort) did not run agy headless with slash commands off, its settings, --sandbox and --add-dir $wt.rv: $(cat "$STUB/agy-calls")"
  # Bug guarded: the agy review was given AGENTS.md in its prompt too, though agy reads the worktree's by itself.
  p=$(jq -r .message.content "$STUB/agy-review-in")
  grep -qF "$wt.rv/staged.diff" <<<"$p" && ! grep -qF 'agents rule seven' <<<"$p" && ! grep -qx '# AGENTS.md' <<<"$p" \
    || fail "the agy review's prompt, with AGENTS.md (agents rule seven) in the worktree, named no staged change or held AGENTS.md again: $p"
  # The Claude and OpenCode reviews' prompt (noshell with no flag) still holds AGENTS.md; a flag noshell does not know is refused.
  # shellcheck disable=SC2034 # TRYFOLD (lib/session.sh's) is read by the sourced lib/review.sh
  p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; noshell "$wt" "the brief" "the instructions")
  grep -qx '# AGENTS.md' <<<"$p" && grep -qx 'agents rule seven' <<<"$p" \
    || fail "noshell $wt (no flag), with AGENTS.md (agents rule seven) in the worktree, did not give AGENTS.md: $p"
  # shellcheck disable=SC2034 # TRYFOLD, as above
  ! p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; noshell "$wt" "the brief" "the instructions" "" noagent) \
    && grep -qF 'noshell: unknown flag noagent' <<<"$p" || fail "noshell $wt with the unknown flag noagent was not refused: $p"
  # Bug guarded: noagents skipped the check of AGENTS.md too, so an agy review started on one linked out of the
  # worktree, whose host file agy then reads as its instructions.
  echo 'host secret' > "$T/$CASE/outside"; ln -sfn "$T/$CASE/outside" "$wt/AGENTS.md"
  # shellcheck disable=SC2034 # TRYFOLD, as above
  ! p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; noshell "$wt" "the brief" "the instructions" "" noagents) \
    && grep -qF "outside out of the worktree" <<<"$p" && ! grep -qF 'host secret' <<<"$p" \
    || fail "noshell $wt noagents, with AGENTS.md -> $T/$CASE/outside, was not refused: $p"
  rm -f "$wt/AGENTS.md"; echo 'agents rule seven' > "$wt/AGENTS.md"
  # The guard, call by call: the call, then the hook's answer (auto_approve: allowed).
  g=$(cat "$STUB/agy-guard")
  grep -qxF "[\"view_file\", {\"AbsolutePath\": \"$wt.rv/staged.diff\"}]	{\"decision\":\"auto_approve\"}" <<<"$g" \
    && grep -qxF '["grep_search", {"Query": "two", "SearchPath": "."}]	{"decision":"auto_approve"}' <<<"$g" \
    || fail "the review's read of the staged change ($wt.rv/staged.diff) or its search of the worktree was refused: $g"
  grep -qF '["view_file", {"AbsolutePath": "/etc/hostname"}]	{"decision":"deny","reason":"conveyor: this session reads only in' <<<"$g" \
    || fail "the call view_file {AbsolutePath: /etc/hostname}, outside the worktree, was let through: $g"
  grep -qF '["write_to_file", {"TargetFile": "a.txt", "CodeContent": "x"}]	{"decision":"deny","reason":"conveyor: this session only reads: the tool write_to_file is refused' <<<"$g" \
    && grep -qF '["run_command", {"CommandLine": "cat a.txt"}]	{"decision":"deny","reason":"conveyor: this session only reads: the tool run_command is refused' <<<"$g" \
    || fail "the calls write_to_file {TargetFile: a.txt} or run_command {CommandLine: cat a.txt} were let through: $g"
  # Bug guarded: a judge started with no read-only guard of its own (agyjudge() with no agyready()) could write.
  grep -qF '{"decision":"deny","reason":"conveyor: this session only reads: the tool write_to_file is refused' "$STUB/agy-judge-guard" \
    || fail "the agy judge's call write_to_file {TargetFile: a.txt} was let through: $(cat "$STUB/agy-judge-guard" 2>&1)"
  grep -qF 'F1 [inside the diff' "$STUB/agy-judged" && grep -qx 'body of 7' "$STUB/agy-judged" || fail "the agy judge was not given the review's finding and the issue: $(head -c 600 "$STUB/agy-judged")"
  # Bug: an agy judge whose message judged() gave the whole staged change (judgefindings(), judgeinlined()) was told to
  # read it in its file too, and read the diff twice.
  grep -qxF '# The staged change (git diff --cached)' "$STUB/agy-judged" && ! grep -q 'Read it there' "$STUB/agy-judged" \
    || fail "the agy judge given the whole staged change in its message was not, or was told to read its file too: $(grep -n 'staged change\|Read it there' "$STUB/agy-judged")"
  # Bug: dropping that read line with all of judgediffsay()'s lead also dropped agysay(), the searches its guard lets through.
  [ "$(grep -c 'Your shell runs one read-only search a call' "$STUB/agy-judged")" = 1 ] || fail "the inline agy judge's prompt does not name its read-only searches (agysay()) once: $(grep -n 'Your shell' "$STUB/agy-judged")"
  [ "$(jf 7 .verdict)" = GO ] && [ "$(jf 7 '.judge.declined[0].reason')" = 'cannot happen: the proof needs a stub built to misbehave' ] && grep -q '^DECLINED: \[P1\] a.txt:2 wrong word' "$wt.review" \
    || fail "the agy review's finding, or the agy judge's decline of it, was not read as the other CLIs' are: $(jr 7) $(jf 7 .judge)"
  [ "$(jf 7 '.judge | [.model, .tokens, .usage, .stats.turns] | tojson')" = '["gem-2-0427",{"claude":47},{"input":40,"write":0,"write1h":0,"read":60,"output":7},1]' ] \
    || fail "what the agy judge used is not on the review's fields: $(jf 7 '.judge | tojson')"
}

# Bugs: a test action on an antigravity Tests seat is set at an effort agy does not take, runs on another CLI, without
# --sandbox (agyro) or with a tool that writes, never starts as its hooks file cannot be written in the read-only copy,
# or drops streamed text_delta output when .result.response is empty; with no effort it gives agy one all the same.
t_agytests() {
  local out id
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  tasetup; agystub
  out=$(loop control tests antigravity gem-1 turbo 2>&1); [ $? = 2 ] && grep -qF 'antigravity takes no effort turbo' <<<"$out" \
    || fail "control tests antigravity gem-1 turbo: the Tests seat was given an effort agy does not take: $out"
  loop control tests antigravity gem-1 > /dev/null || fail "control tests antigravity gem-1 was refused with agy on PATH"
  cat > "$STUB/agy-cmd" <<'EOF'
cmd=$(jq -r '.["conveyor-card-guard"].PreToolUse[0].hooks[0].command' .agents/hooks.json)
jq -cn '{toolCall: {name: "write_to_file", args: {TargetFile: "a.txt", CodeContent: "x"}}}' | bash -c "$cmd" > "$STUB/agy-guard" 2>/dev/null
jq -cn '{event: "step_update", step_update: {step_type: "agent_response", text_delta: "It runs fast.\n"}}'
jq -cn '{event: "step_update", step_update: {step_type: "agent_response", text_delta: "VERDICT: keep"}}'
jq -cn '{event: "result", result: {status: "SUCCESS", response: "", num_turns: 1, usage: {input_tokens: 10, output_tokens: 2}}}'
EOF
  id=$(loop testaction judge tests/x.test.sh 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "the judge on antigravity did not start: $id"
  # wait_until: the action's session runs in the background, as the Board starts one; only its record says it ended.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'" || fail "the agy test action did not end done"
  [ "$(tarec "$id" '[.cli, .model, .effort, .verdict] | tojson')" = '["antigravity","gem-1","","keep"]' ] && [ "$(cat "$ST/testactions/$id.txt")" = $'It runs fast.\nVERDICT: keep' ] \
    || fail "the agy test action's text or verdict was not read: $(cat "$ST/testactions/$id.json" "$ST/testactions/$id.txt")"
  [[ $(cat "$STUB/agy-dir") == */testactions/$id ]] && grep -qx -- '--sandbox' "$STUB/agy-args" && ! grep -qx -- '--effort' "$STUB/agy-args" || fail "agy did not run via agyro in the action's copy, or was given an effort: $(cat "$STUB/agy-dir" "$STUB/agy-args")"
  grep -qF '{"decision":"deny","reason":"conveyor: this session only reads: the tool write_to_file is refused' "$STUB/agy-guard" \
    || fail "the call write_to_file {TargetFile: a.txt} of a test action was let through: $(cat "$STUB/agy-guard")"
}

# Bug: with the worktree's .agents a symbolic link to another folder, agyready() wrote the guard's hooks.json there,
# overwriting a file outside the worktree, and started the session with no guard in the worktree.
t_agyhooklink() {
  local w=$T/$CASE/wt o=$T/$CASE/outside
  agysetup '[]'
  mkdir -p "$o" && echo keep > "$o/hooks.json" && git init -q "$w" && ln -s "$o" "$w/.agents" || fail "the worktree with a linked .agents was not made"
  fx_in "agyready '$w' readonly; echo \"rc=\$?\""
  grep -qx 'rc=1' "$T/$CASE/run.out" && grep -qF '.agents or its hooks.json is a symbolic link' "$T/$CASE/run.out" && [ "$(cat "$o/hooks.json")" = keep ] \
    || fail "agyready $w readonly, its .agents a link to $o: not refused, or $o/hooks.json was written: $(cat "$T/$CASE/run.out" "$o/hooks.json")"
}

# Bug: the read-only guard checked a path by its name alone, so a view_file of a link in the worktree to a file
# outside it was let through. Bug: agy's file tools now are read_file, write_file and edit_file, which the guard did not
# map, so a review could read nothing (not even <worktree>.rv/staged.diff); an allowed read gave no answer, where agy
# takes auto_approve.
t_agyguardlink() {
  local w=$T/$CASE/wt o=$T/$CASE/secret.txt c out t a
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  mkdir -p "$w" "$w.rv" && echo s > "$o" && echo a > "$w/a.txt" && echo d > "$w.rv/staged.diff" && ln -s "$o" "$w/link.txt" \
    || fail "the worktree with a link out of it was not made"
  local calls=() wants=() ans i
  for t in "view_file AbsolutePath" "read_file Path"; do
    for c in "$w/link.txt deny" "$w/a.txt allow" "$w/gone.txt deny" "$w.rv/staged.diff allow" "a.txt allow" "$o deny"; do
      calls+=("$(jq -cn --arg t "${t% *}" --arg k "${t#* }" --arg p "${c% *}" '{toolCall: {name: $t, args: {($k): $p}}}')"); wants+=("${c#* }")
    done
  done
  for a in '{"Path": "a.txt", "Content": "x"}' '{"Path": "a.txt", "Target": "a", "Replacement": "b"}'; do
    for t in write_file edit_file; do calls+=("$(jq -cn --arg t "$t" --argjson a "$a" '{toolCall: {name: $t, args: $a}}')"); wants+=("write $t"); done
  done
  out=$(printf -- '--readonly\t%s\n' "${calls[@]}" | agydecide "$w") || fail "decide() of guard.mjs could not be run: $out"
  mapfile -t ans <<<"$out"
  for i in "${!calls[@]}"; do
    case ${wants[i]} in
      deny) grep -qF '"decision":"deny"' <<<"${ans[i]-}" || fail "guard --readonly $w, given ${calls[i]}: not refused: ${ans[i]-}" ;;
      allow) [ "${ans[i]-}" = '{"decision":"auto_approve"}' ] || fail "guard --readonly $w, given ${calls[i]}: not auto_approve: ${ans[i]-}" ;;
      *) grep -qF "\"decision\":\"deny\",\"reason\":\"conveyor: this session only reads: the tool ${wants[i]#write } is refused" <<<"${ans[i]-}" \
        || fail "guard --readonly $w, given ${calls[i]}: not refused as a write: ${ans[i]-}" ;;
    esac
  done
}

# Bug: the builder guard did not map agy's file tools now (read_file, write_file, edit_file), so it refused every file
# call; and it started guard.sh for each call, even one no guard of the card's settings could act on. A call that a
# hook or a deny rule could act on still runs through guard.sh; one with no such hook or rule is auto_approve at once.
t_agyguardtools() {
  local w=$T/$CASE/wt s=$T/$CASE/settings.json in=$T/$CASE/hook.in c out rows ans r a i n want writes
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  mkdir -p "$w/.agents" && echo a > "$w/a.txt" || fail "the worktree was not made"
  # The card's settings: a hook on writes that adds the call it was given to $in and refuses it; a hook on commands
  # that rewrites them; a deny rule on reads of secret.txt, and one on Glob with a pattern ([x]y) the fast path does not
  # read, so guard.sh decides each Glob.
  jq -n --arg in "$in" '{hooks: {PreToolUse: [
      {matcher: "Write|Edit", hooks: [{type: "command", command: "cat >> \($in | @sh); echo no writes here >&2; exit 2"}]},
      {matcher: "Bash", hooks: [{type: "command", command: "jq -c \"{hookSpecificOutput: {updatedInput: {command: (.tool_input.command + \\\" -1\\\")}}}\""}]}]},
    permissions: {deny: ["Read(**/secret.txt)", "Glob([x]y)"]}}' > "$s" || fail "the settings file was not written"
  # Settings with a hook whose matcher is a regex (Gr.*), which the fast path does not read: guard.sh decides each
  # call, so a read is not auto_approve and a search meets the hook.
  jq -n '{hooks: {PreToolUse: [{matcher: "Gr.*", hooks: [{type: "command", command: "echo no searches here >&2; exit 2"}]}]}}' > "$s.re" \
    || fail "the settings file was not written"
  # Each line: the settings file, a tab, the call, a tab, then the answer: - is no answer, a call guard.sh ran on and
  # allowed (a Glob outside the deny rule [x]y, which the fast path cannot read, so it is not auto_approve; a read under
  # the matcher Gr.*); an answer that ends in } is the whole answer, any other its start.
  # Bug: a fast-path call (a bare auto_approve) that still started guard.sh answered the same. The bash first on PATH
  # (screen() starts guard.sh by that name) notes each start in $T/$CASE/started after its call's number (AGYCALL,
  # agydecide()), then runs the real bash.
  # Bug: each call started Node and the guard's CLI again, where decide() answers them all in one run (agydecide()):
  # the node first on PATH notes each start in $T/$CASE/nodes.
  agynodes
  printf '#!/bin/sh\necho "$AGYCALL $*" >> "%s/started"\nexec %s "$@"\n' "$T/$CASE" "$(command -v bash)" > "$T/$CASE/bin/bash" \
    && chmod +x "$T/$CASE/bin/bash" || fail "the bash that notes its starts was not written"
  # The last three: the file tools reach the card's hooks as Claude's Write and Edit, with the input a Claude hook
  # reads ($writes, in order).
  mapfile -t rows <<EOF
$s.re	{"name": "read_file", "args": {"Path": "a.txt"}}	-
$s.re	{"name": "grep_search", "args": {"Query": "a", "SearchPath": "."}}	{"decision":"deny","reason":"no searches here"}
$s	{"name": "read_file", "args": {"Path": "a.txt"}}	{"decision":"auto_approve"}
$s	{"name": "view_file", "args": {"AbsolutePath": "$w/a.txt"}}	{"decision":"auto_approve"}
$s	{"name": "list_dir", "args": {"DirectoryPath": "."}}	{"decision":"auto_approve"}
$s	{"name": "read_file", "args": {"Path": "sub/secret.txt"}}	{"decision":"deny","reason":"conveyor: the card's settings deny Read(**/secret.txt)
$s	{"name": "find_by_name", "args": {"Pattern": "*", "SearchDirectory": "xy"}}	{"decision":"deny","reason":"conveyor: the card's settings deny Glob([x]y)
$s	{"name": "find_by_name", "args": {"Pattern": "*", "SearchDirectory": "."}}	-
$s	{"name": "grep_search", "args": {"Query": "a", "SearchPath": "."}}	{"decision":"auto_approve"}
$s	{"name": "run_command", "args": {"CommandLine": "ls"}}	{"decision":"auto_approve","overwrite":{"CommandLine":"ls -1"}}
$s	{"name": "read_file", "args": {"Path": ".agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
$s	{"name": "edit_file", "args": {"Path": ".agents/hooks.json", "Target": "a", "Replacement": "b"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
$s	{"name": "write_file", "args": {"Content": "x"}}	{"decision":"deny","reason":"conveyor: this write_file call names no file
$s	{"name": "invoke_subagent", "args": {}}	{"decision":"deny","reason":"conveyor: the tool invoke_subagent is not one a card session may use
$s	{"name": "finish", "args": {}}	{"decision":"deny","reason":"conveyor: the tool finish is not one a card session may use
$s	{"name": "write_file", "args": {"Path": "b.txt", "Content": "x"}}	{"decision":"deny","reason":"no writes here"}
$s	{"name": "edit_file", "args": {"Path": "a.txt", "Target": "a", "Replacement": "b", "replace_all": true}}	{"decision":"deny","reason":"no writes here"}
$s	{"name": "write_to_file", "args": {"TargetFile": "b.txt", "CodeContent": "x"}}	{"decision":"deny","reason":"no writes here"}
EOF
  writes='{"tool_name":"Write","tool_input":{"file_path":"'"$w"'/b.txt","content":"x"}}
{"tool_name":"Edit","tool_input":{"file_path":"'"$w"'/a.txt","old_string":"a","new_string":"b","replace_all":true}}
{"tool_name":"Write","tool_input":{"file_path":"'"$w"'/b.txt","content":"x"}}'
  # Even with the form flag, finish must be refused with build settings.
  out=$(printf '%s\n' "${rows[@]}" | awk -F'\t' -v OFS='\t' '{ print $1, "{\"toolCall\": " $2 "}" }' | CONVEYOR_AGY_FORM=1 PATH=$T/$CASE/bin:$PATH agydecide "$w") \
    || fail "decide() of guard.mjs could not be run: $out"
  [ "$(wc -l < "$T/$CASE/nodes")" = 1 ] || fail "the ${#rows[@]} guard calls started Node $(wc -l < "$T/$CASE/nodes") times, not once"
  mapfile -t ans <<<"$out"
  for i in "${!rows[@]}"; do
    r=${rows[i]} n=$((i + 1)) a=${ans[i]-}; want=${r##*$'\t'} c=${r#*$'\t'}; c=${c%$'\t'*}
    if [ "$want" = - ]; then [ -z "$a" ]; elif [[ $want == *'}' ]]; then [ "$a" = "$want" ]; else [[ $a == "$want"* ]]; fi \
      || fail "guard ${r%%$'\t'*} $w, given {toolCall: $c}: answered $a, not $want"
    case $want in
      '{"decision":"auto_approve"}') ! grep -q "^$n " "$T/$CASE/started" 2>/dev/null || fail "guard ${r%%$'\t'*} $w, given {toolCall: $c}: auto_approve on the fast path, but started guard.sh: $(grep "^$n " "$T/$CASE/started")" ;;
      -) grep -q "^$n .*guard\.sh" "$T/$CASE/started" 2>/dev/null || fail "guard ${r%%$'\t'*} $w, given {toolCall: $c}: no answer, but guard.sh did not run" ;;
    esac
  done
  [ "$(jq -c '{tool_name, tool_input}' "$in" 2>&1)" = "$writes" ] || fail "guard $s $w, given the last three calls: the write hook was given $(cat "$in" 2>&1), not $writes"
  # The hook as agy starts it (guard.mjs run as a command), its two Node starts here. Bug: a CLI that passed decide()
  # no settings refused every call, which decide() called above cannot show: the CLI approves a read no guard acts on.
  out=$(node "$SRC/agy/guard.mjs" "$s" "$w" <<<'{"toolCall": {"name": "read_file", "args": {"Path": "a.txt"}}}' 2>/dev/null)
  [ "$out" = '{"decision":"auto_approve"}' ] || fail "guard $s $w (the CLI), given read_file {Path: a.txt}: not auto_approve: $out"
  # A settings file the guard cannot read lets nothing through, not even a read no guard could act on.
  out=$(node "$SRC/agy/guard.mjs" "$T/$CASE/none.json" "$w" <<<'{"toolCall": {"name": "read_file", "args": {"Path": "a.txt"}}}' 2>/dev/null)
  grep -qF '"decision":"deny"' <<<"$out" || fail "guard $T/$CASE/none.json (no such file) $w, given read_file {Path: a.txt}: not refused: $out"
}

# Bug: the builder guard checked a file tool's path for .agents/ as given, not where its links lead, so read_file of a
# link to .agents/hooks.json was auto_approve, and a write through one reached the card's hooks as a write to another
# file. A path that leads into .agents (a link to the file, to the folder, a dangling link, or a new file in a linked
# folder) is refused; a link to another file in the worktree is not.
# Bug: a `..` after a link (in the path, or in a link's target) was taken off as text before the link was followed
# (resolve(), realpathSync), where the file system applies it to the link's target: d/../../.agents/hooks.json, with d
# a link to sub/deep, is the hooks file, but was checked as a file beside the worktree. The same let a --readonly read
# of e/../a.txt, with e a link to a folder outside, through as the worktree's a.txt.
t_agyhookslink() {
  local w=$T/$CASE/wt s=$T/$CASE/settings.json o=$T/$CASE/out c want out mode
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  mkdir -p "$w/.agents" "$w/sub/deep" "$o/deep" && echo '{}' > "$w/.agents/hooks.json" && echo a > "$w/a.txt" && echo '{}' > "$s" \
    && ln -s .agents/hooks.json "$w/h.json" && ln -s "$w/.agents" "$w/ag" && ln -s ../.agents/new.json "$w/sub/new.json" \
    && ln -s a.txt "$w/b.txt" && ln -s "$w/sub/deep" "$w/d" && ln -s d/../../.agents/hooks.json "$w/h2.json" \
    && echo outside > "$o/a.txt" && ln -s "$o/deep" "$w/e" && ln -s e/../a.txt "$w/f.txt" \
    && ln "$w/.agents/hooks.json" "$w/hl.json" && ln -s .AGENTS/hooks.json "$w/upper.json" \
    || fail "the worktree with its links was not made"
  # Bug: the check compared names, so a hard link to the hooks file, or (on a volume that ignores case, as macOS's
  # does) a link to .AGENTS/hooks.json, was not the hooks file to it. On a volume that keeps case, .AGENTS is another
  # folder that does not exist, and the call is not one on the hooks file. The link's name (upper.json) is no case
  # variant of another one here: on a volume that ignores case, H.json beside h.json was the same name, and its ln failed.
  local upper='{"decision":"auto_approve"}'
  [ -e "$w/.AGENTS" ] && upper='{"decision":"deny","reason":"conveyor: this call names .agents/'
  # Each row is a mode, a call and the start of its answer; all of them are answered by one Node run below.
  # A substring check blocked search and commit text, yet missed a redirect through a link to the hooks folder.
  # Literal path checks missed shell expansions, loop values and commands inside interpreter strings.
  local rows=() wants=() ans i
  while IFS=$'\t' read -r mode c want; do
    [ "$mode" = builder ] && mode=$s
    rows+=("$mode	{\"toolCall\": $c}"); wants+=("$want")
  done <<EOF
builder	{"name": "run_command", "args": {"CommandLine": "grep -n \"config.agents\" src/a.py"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "git commit -m 'update list.agents'"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "echo x > .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "echo '{}' > \"\$(git rev-parse --show-toplevel)/.agents/hooks.json\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "for f in .agents/hooks.json; do echo '{}' > \"\$f\"; done"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "rm -rf .agents*"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "python3 -c \"import os; os.system('rm .agents/hooks.json')\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "echo x > ag/new.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "touch .agents/hooks.json", "Cwd": "$w/sub"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "python -c \"open('.agents/hooks.json','w')\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "h2.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "hl.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "edit_file", "args": {"Path": "hl.json", "Target": "a", "Replacement": "b"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "upper.json"}}	$upper
builder	{"name": "read_file", "args": {"Path": "d/../../.agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "write_file", "args": {"Path": "d/../../.agents/hooks.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
--readonly	{"name": "read_file", "args": {"Path": "e/../a.txt"}}	{"decision":"deny","reason":"conveyor: this session reads only in
--readonly	{"name": "read_file", "args": {"Path": "f.txt"}}	{"decision":"deny","reason":"conveyor: this session reads only in
--readonly	{"name": "read_file", "args": {"Path": "b.txt"}}	{"decision":"auto_approve"}
EOF
  # Bug: a write to an entry named ..new.json in .agents was auto-approved: named directly, as a name check read any
  # path that starts with `..` as a way out of the folder; through the link ag, as the check did not follow the link.
  while IFS=$'\t' read -r c want; do rows+=("$s	{\"toolCall\": $c}"); wants+=("$want"); done <<EOF
{"name": "read_file", "args": {"Path": "h.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "view_file", "args": {"AbsolutePath": "$w/h.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "edit_file", "args": {"Path": "h.json", "Target": "a", "Replacement": "b"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/hooks.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/new/x.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "sub/new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/..new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": ".agents/..new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "list_dir", "args": {"DirectoryPath": "ag"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "read_file", "args": {"Path": "b.txt"}}	{"decision":"auto_approve"}
{"name": "write_file", "args": {"Path": "sub/c.txt", "Content": "x"}}	{"decision":"auto_approve"}
EOF
  out=$(printf '%s\n' "${rows[@]}" | agydecide "$w") || fail "decide() of guard.mjs could not be run: $out"
  mapfile -t ans <<<"$out"
  for i in "${!rows[@]}"; do
    [[ ${ans[i]-} == "${wants[i]}"* ]] || fail "guard ${rows[i]%%	*} $w, given ${rows[i]#*	}: answered ${ans[i]-}, not ${wants[i]}"
  done
}

# Bugs: an Antigravity judge with no effort ran at medium, where agy takes its own default for the model: the judge
# the pack's models give (judgenow()), a per-card one with no effort to take (cardfit()), and the one Pick for me
# (pickcall()) and the split check (splitcall()) ask.
t_agyjudgeeffort() {
  local out
  agysetup "[$(issue 7 2026-01-01)]"
  # Simulate a catalogue where codex has gpt-x and antigravity is the only other CLI, so default judge picks gem-1.
  fx_in 'modelcatalog() { printf -v "$1" "%s" "{\"codex\":[\"gpt-x\"],\"antigravity\":[\"gem-1\"]}"; }; seat judge'
  [ "$(jq -c '[.agent, .effort]' "$T/$CASE/run.out")" = '["antigravity",""]' ] || fail "seat judge, no judge set and gem-1 the one other program's model: $(cat "$T/$CASE/run.out")"
  loop control card 7 judge gem-1 >/dev/null || fail "control card 7 judge gem-1 was refused"
  fx_in 'SEATCARD=7 seat judge'
  [ "$(jq -c '[.agent, .effort]' "$T/$CASE/run.out")" = '["antigravity",""]' ] \
    || fail "seat judge of card 7 (control card 7 judge gem-1, and no project judge effort): $(cat "$T/$CASE/run.out")"
  loop control judge antigravity gem-1 >/dev/null || fail "control judge antigravity gem-1 was refused"
  jq -cn '{event: "result", result: {status: "SUCCESS", response: "{}", num_turns: 1}}' > "$STUB/agy-answer"
  echo 'cat "$STUB/agy-answer"' > "$STUB/agy-cmd"
  out=$(loop control card 7 pick 2>&1); grep -qx -- '--model' "$STUB/agy-args" && ! grep -qx -- '--effort' "$STUB/agy-args" \
    || fail "control card 7 pick with the judge gem-1 on agy, no effort: agy not asked, or given an effort: $out $(cat "$STUB/agy-args" 2>&1)"
  rm -f "$STUB/agy-args"
  # CONVEYOR_SPLIT_CMD: the cases' stand-in for the judge (lib.sh), unset so the split check asks the judge's seat.
  fx_in 'unset CONVEYOR_SPLIT_CMD; ans=""; splitcall "$(ctl)" "split it?"; echo "rc=$? $ans"'
  grep -qx -- '--model' "$STUB/agy-args" && ! grep -qx -- '--effort' "$STUB/agy-args" \
    || fail "splitcall with the judge gem-1 on agy, no effort: agy not asked, or given an effort: $(cat "$T/$CASE/run.out" "$STUB/agy-args" 2>&1)"
}

# Bug: a card stopped in session1()'s wait before a stalled agy build runs again had no live file (watch() removed it),
# so stopped() dropped the model its reader took from the init event that stays in the .out, and the Board could not
# price the stopped line. The line keeps the init event's model.
t_agystopstalled() {
  agystopcase build .out nolive <<'JSON'
{"event":"init","init":{"model":"gem-3"}}
{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"list_dir","usage":{"input_tokens":100,"cache_read_tokens":40,"output_tokens":5}}}
JSON
  [ "$LINE" = '["stopped","gem-3",65,{"input":60,"write":0,"write1h":0,"read":40,"output":5},false]' ] \
    || fail "an agy build stopped with no live file after a step that ended (init model gem-3; 100 in, 40 of them cache reads, 5 out): its stopped line is not that usage on gem-3: $LINE"
}
# Guards the other side of the same line: with no live file and no init event no model is known, and the stopped line
# names none (never an empty model, which the Board would take as one with no price).
t_agystopnomodel() {
  agystopcase build .out nolive <<'JSON'
{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"list_dir","usage":{"input_tokens":100,"cache_read_tokens":40,"output_tokens":5}}}
JSON
  [ "$(st 'select(.step == "build")' | jq -c 'has("model")')" = false ] \
    || fail "an agy build stopped with no live file and no init event: its stopped line names a model: $(st 'select(.step == "build")')"
}

# Bug (#2941): an agy review and judge were told "You have no shell", though with ast-grep installed agyro() puts the
# plugin's bin/ on agy's PATH and its read-only guard lets `cb-ast run` through: the reviewer never used it. With
# ast-grep each prompt must name cb-ast run. Bug: with none, each still said "You have no shell", though the guard lets
# rg, grep, find, ls and git searches through either way: each must name those, and not cb-ast (not on PATH then).
# Neither call is given the change in its message here, so each names its file (t_agyreview has a judge given it).
t_agyshellsay() {
  local d=$T/$CASE x
  command -v node >/dev/null || fail "node is needed for agyready(), as agy would run the guard hook"
  setup '[]'; fx_wt 'echo three >> a.txt' a.txt two
  # stub: agy is not installed where the tests run, and a real one would call Google's API; it keeps each prompt,
  # and each call's staged.diff in a file of that call's number (agy-staged1 the review's, agy-staged2 the judge's), as
  # the caller removes <worktree>.rv when agy ends: one shared file would keep the review's copy if the judge had none.
  printf '%s\n' '#!/usr/bin/env bash' 'cat >> "$STUB/agy-asked"; echo "-- end --" >> "$STUB/agy-asked"' \
    'n=$(grep -c -- "-- end --" "$STUB/agy-asked")' \
    'p=; for a; do [ "$p" != --add-dir ] || cp "$a/staged.diff" "$STUB/agy-staged$n"; p=$a; done' > "$STUB/agy"
  mkdir -p "$d/on/conveyor/board-venv/bin" "$d/off" && chmod +x "$STUB/agy" || fail "the fixture was not made"
  printf '#!/bin/sh\necho 0.51.3\n' > "$d/on/conveyor/board-venv/bin/ast-grep"; chmod +x "$d/on/conveyor/board-venv/bin/ast-grep"
  for x in on off; do
    rm -f "$STUB/agy-asked" "$STUB/agy-staged1" "$STUB/agy-staged2"
    fx_in "export XDG_DATA_HOME='$d/$x'; antigravityreview \"\$FXWT\" brief instructions gem-1 '' > /dev/null; sec=\$SECONDS agyjudge \"\$FXWT\" i f gem-1 ''"
    [ "$(grep -c -- '-- end --' "$STUB/agy-asked" 2>/dev/null)" = 2 ] || fail "the agy review and judge (ast-grep $x) did not each run agy once: $(cat "$T/$CASE/run.out")"
    ! grep -q 'You have no shell' "$STUB/agy-asked" && [ "$(grep -c 'Your shell runs one read-only search a call, with no chain or pipe: rg, grep, find, ls, git diff' "$STUB/agy-asked")" = 2 ] \
      || fail "with ast-grep $x, the agy review's and judge's prompts do not each name the searches the guard lets through, or say there is no shell: $(grep -i 'shell' "$STUB/agy-asked")"
    [ "$(grep -c 'Read it there' "$STUB/agy-asked")" = 2 ] || fail "with ast-grep $x, the agy review's and judge's prompts do not each name the file of the change: $(grep -i 'Read it' "$STUB/agy-asked")"
    # Bug: with JUDGEINLINE unset, the judge (its prompt follows the review's first "-- end --") lost or changed the
    # sentence that names its staged.diff, or that file did not hold the staged change, so it judged without the change.
    sed '1,/^-- end --$/d' "$STUB/agy-asked" | grep -F ": the staged change (\`git diff --cached\`) is the file $FXWT.rv/staged.diff. Read it there, in parts if it is large." > /dev/null \
      && git -C "$FXWT" diff --cached | cmp -s - "$STUB/agy-staged2" \
      || fail "with ast-grep $x and JUDGEINLINE unset, the agy judge's prompt does not name $FXWT.rv/staged.diff in the exact sentence, or that file is not the staged change: $(sed '1,/^-- end --$/d' "$STUB/agy-asked" | grep -i 'staged')"
    if [ $x = on ]; then [ "$(grep -c "cb-ast run -p '<pattern>' -l <language>" "$STUB/agy-asked")" = 2 ] \
      || fail "with ast-grep installed, the agy review's and judge's prompts do not each name cb-ast run: $(grep -i 'cb-ast' "$STUB/agy-asked")"
    else ! grep -q 'cb-ast' "$STUB/agy-asked" || fail "with no ast-grep, a prompt names cb-ast: $(grep -i 'cb-ast' "$STUB/agy-asked")"; fi
  done
}
