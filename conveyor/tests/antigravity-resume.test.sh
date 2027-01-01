#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: an agy session resumes the card's last agy conversation (agy --conversation <id>, agyrun()): a review
# fix or a test fix while its cache is warm (<worktree>.claudelast, claudelast() and fixresume(), lib/claudelast.sh),
# and a build cut off by a stall or the model API (resumeid(), RESUMEBRIEF); a resumed try that gives no result, or a
# zero-turn error without an API error (which apitries() retries), runs once more fresh (fixlost()).
# Split from antigravity-opt.test.sh so that file stays under the 600-line case file limit.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# A resumed result charged the previous conversation again while the CLI was still running.
t_agyliveresume() {
  printf '%s\n' '{"id":"c1","total":{"input":300,"read":500,"output":60}}' > "$T/$CASE/wt.out.agybase"
  agywatched <<'SH'
echo '{"event":"init","conversation_id":"c1"}'
echo '{"event":"result","result":{"usage":{"input_tokens":1000,"cache_read_tokens":600,"output_tokens":80}}}'
exec sleep 20 # sleep: watch ends the stalled CLI after it records the result
SH
  jq -e '.usage.input == 100 and .usage.read == 100 and .usage.output == 20' <<<"$REC" >/dev/null \
    || fail "live result counted earlier agy turns: $REC"
}

# Bugs: an agy build left no <worktree>.claudelast, or one with the result's sum of the session (500000), the context
# of its first step that reports a usage (9000) or of its last step, which reports none, and not the context of its last
# step that reports a usage (60000, in either token split), so a fix on the same model started cold; the fix was not
# run with --conversation <the build's id> on the fix brief, or its line had no resumedFix; or .agyids kept the id twice.
t_agywarmfix() {
  agywarm; fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; cp "$FXWT.claudelast" "$STUB/last"; session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; jq -c "[.id, .ctx, .step]" "$FXWT.claudelast"; cat "$FXWT.agyids"'
  jq -e '.id == "cv-1" and .agent == "antigravity" and .ctx == 60000 and .model == "gem-1" and .account == "" and .step == "build" and (.end | type) == "number"' "$STUB/last" >/dev/null \
    || fail "the agy build's <worktree>.claudelast (steps of 9000 in, then 60000 in, 59000 of them cache reads, then none) does not name its conversation, agent, model and last context: $(cat "$STUB/last" 2>&1) $(cat "$T/$CASE/run.out")"
  [[ $(sed -n 2p "$STUB/calls") == *' --conversation cv-1' ]] && [ "$(jq -r .message.content "$STUB/brief2")" = 'the fix brief' ] && [ "$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fix")" = '[true,null]' ] \
    || fail "the agy fix did not resume cv-1 on the fix brief, its line resumedFix true: $(cat "$STUB/calls") / $(cat "$STUB/brief2") / $(cat "$T/$CASE/fix")"
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' '["cv-1",60000,"fix"]' cv-1)" ] || fail "after the fix (steps of 9000 in, then 1000 in and 59000 cache reads apart, then none), the record is not cv-1 of context 60000, or .agyids not cv-1 once: $(cat "$T/$CASE/run.out")"
}

# Bug: an agy fix whose --conversation agy no longer finds (an error result of no turns, exit 1) failed the step or ran
# fresh more than once, or its line did not say resumeLost.
t_agywarmfixlost() {
  agywarm; echo "echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"conversation cv-1 not found\"}}'; exit 1" > "$STUB/agy-2"
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; jq -c "[.id, .step]" "$FXWT.claudelast"'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls")" = 3 ] && [[ $(sed -n 2p "$STUB/calls") == *'--conversation cv-1'* ]] && [[ $(sed -n 3p "$STUB/calls") != *--conversation* ]] \
    && [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '["cv-3","fix"]' ] \
    || fail "an agy fix whose resumed conversation ended on an error of no turns: not run once more fresh, resumeLost, the record the fresh cv-3 (exit $RC): $(cat "$STUB/calls") / $(cat "$T/$CASE/fix" 2>&1) / $(cat "$T/$CASE/run.out")"
}

# Bug (#4732): a resumed agy fix that a usage limit refused, named on stderr alone, was taken for a lost conversation
# (fixlost()) and ran fresh at once, before the reset.
t_agywarmfixlimit() {
  agywarm; G=$STUB sandboxstubs; : > "$STUB/holds"
  cat > "$STUB/agy-2" <<'SH'
echo 'AGY_ERROR: {"status":"RESOURCE_EXHAUSTED","error_code":429,"short_error":"5-hour third-party usage limit reached. Switch to Gemini models or wait for your limit to reset. Resets in 3h31m1s."}' >&2; exit 3
SH
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$AGYCLOCK"'session1 "$FXWT" brief build > /dev/null || exit 4; session "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix"; echo "fix=$?"'
  [ "$(wc -l < "$STUB/calls")" = 3 ] && [[ $(sed -n 2p "$STUB/calls") == *'--conversation cv-1'* ]] && grep -qx 'fix=0' "$T/$CASE/run.out" \
    && jq -se 'length == 1 and .[0].s > 12600 and .[0].marks == {"antigravity:third-party": "limit"}' "$STUB/holds" > /dev/null \
    || fail "a resumed agy fix that hit its usage limit did not wait for the reset: $(cat "$STUB/calls" "$STUB/holds" "$T/$CASE/run.out")"
}

# Bugs: an agy build the model API refused (a 429) after a step of the model ran its retry from nothing, not with
# --conversation and the resume brief; or a resumed retry that gave no result failed the build, or did not run fresh.
# session() runs its tries through apitries(), as the build step does.
t_agyapiresume() {
  agywarm; echo 'exit 1' > "$STUB/agy-2"
  printf '%s\n' "echo '{\"event\":\"step_update\",\"step_update\":{\"state\":\"DONE\",\"step_type\":\"tool\",\"tool_name\":\"list_dir\"}}'" \
    "echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":{\"code\":429,\"message\":\"Resource has been exhausted\"}}}'; exit 1" > "$STUB/agy-1"
  fx_in 'session "$FXWT" "Build the issue."'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls")" = 3 ] && [[ $(sed -n 2p "$STUB/calls") == *'--conversation cv-1'* ]] && [[ $(sed -n 3p "$STUB/calls") != *--conversation* ]] \
    && [[ $(jq -r .message.content "$STUB/brief2") == 'Your session was cut off'* ]] && [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c '[.resumed, .resumeLost]')" = '[1,true]' ] \
    || fail "an agy build refused with a 429 after a step: not resumed with --conversation cv-1 and the resume brief, then run fresh when that gave no result (exit $RC): $(cat "$STUB/calls") / $(head -c 200 "$STUB/brief2") / $(tail -n 3 "$T/$CASE/run.out")"
}

# Bugs: an agy fix resumed a record of another agent, model, age or context, an id not of OCIDRE's form or a file of two
# records; fixlost() took an agy try that answered (a SUCCESS, an error after turns), was refused by the API (a 429) or
# resumed nothing for a lost conversation; resumeid() resumed a build cut off before a step of the model; or an output
# with no step usage kept the build context and let the next fix resume.
t_agyresumeodd() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'w=$T/$CASE/w ok="{\"id\":\"cv-1\",\"agent\":\"antigravity\",\"end\":$EPOCHSECONDS,\"ctx\":60000,\"model\":\"gem-1\",\"account\":\"\",\"step\":\"build\"}" e="{\"event\":\"result\",\"result\":{\"status\":"
    r() { printf "%s\n" "$2" > "$w.claudelast"; printf "%s=[%s]\n" "$1" "$(fixresume "$w" "${3:-gem-1}" "" antigravity)"; }
    r ok "$ok"; r old "$(jq -c ".end -= 300" <<<"$ok")"; r big "$(jq -c ".ctx = 130000" <<<"$ok")"; r model "$ok" gem-2; r badid "$(jq -c ".id = \"cv 1\"" <<<"$ok")"
    r codex "$(jq -c ".agent = \"codex\"" <<<"$ok")"; r two "$ok$ok"; r empty ""; rm -f "$w.claudelast"; printf "missing=[%s]\n" "$(fixresume "$w" gem-1 "" antigravity)"
    l() { printf "%s\n" "$2" > "$w.out"; if fixlost "$w" "${3-1}" 1 antigravity 2>/dev/null; then echo "$1=lost"; else echo "$1=found"; fi; }
    l none "{\"event\":\"init\",\"conversation_id\":\"cv-1\"}"; l noturns "$e\"ERROR\",\"error\":\"not found\"}}"; l turns "$e\"ERROR\",\"num_turns\":2}}"; l success "$e\"SUCCESS\"}}"
    l api "$e\"ERROR\",\"error\":{\"code\":429,\"message\":\"Resource has been exhausted\"}}}"; l fresh "" ""
    echo "{\"event\":\"init\",\"conversation_id\":\"cv-1\"}" > "$w.out"; resumeid "$w.out" antigravity || echo noanswer=none
    printf "%s\n" "$ok" > "$w.claudelast"; claudelast "$w" antigravity gem-1 "" fix
    jq -c "select(has(\"ctx\")) | {id, step, ctx}" "$w.claudelast"
    printf "nousage=[%s]\n" "$(fixresume "$w" gem-1 "" antigravity)"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'ok=[cv-1]' 'old=[]' 'big=[]' 'model=[]' 'badid=[]' 'codex=[]' 'two=[]' 'empty=[]' 'missing=[]' none=lost noturns=lost turns=found success=found api=found fresh=found noanswer=none '{"id":"cv-1","step":"fix","ctx":null}' 'nousage=[]')" ] \
    || fail "fixresume(), fixlost(), resumeid() or claudelast() on odd agy records and outputs: $(cat "$T/$CASE/run.out")"
}

# Shared setup for resumed-usage cases: a stub agy that replays the events in $STUB/agy-out-<n> for run <n> (defaulting
# model to gem-1 or the given model) and keeps --conversation's id when given.
agyreplayfx() { # [model]
  local m=${1:-gem-1}
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  jq -c --arg m "$m" '.model = {cli: "antigravity", model: $m}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<SH
#!/usr/bin/env bash
[ "\$1" != models ] || { echo '$m                Test Model'; exit 0; }
echo "\$*" >> "\$STUB/calls"; n=\$(wc -l < "\$STUB/calls"); cat > /dev/null
cat "\$STUB/agy-out-\$n"
[ ! -f "\$STUB/agy-rc-\$n" ] || exit "\$(<"\$STUB/agy-rc-\$n")"
SH
  chmod +x "$STUB/agy"; : > "$STUB/calls"
}

# Bug: a resumed agy fix's line held the whole conversation's result.usage instead of only the new session's tokens
# (including an exclusive-shape delta where delta_input >= delta_read, which raw subtraction before agyuse misclassifies).
t_agyresumetotal() {
  agyreplayfx
  cat > "$STUB/agy-out-1" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":800,"cache_read_tokens":5000,"output_tokens":10}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":800,"cache_read_tokens":5000,"output_tokens":10}}}
EOF
  cat > "$STUB/agy-out-2" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":500,"cache_read_tokens":100,"output_tokens":5}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":1300,"cache_read_tokens":5100,"output_tokens":15}}}
EOF
  fx_in 'session "$FXWT" brief build > "$T/$CASE/b" || exit 4; session "$FXWT" "fix brief" fix fix > "$T/$CASE/f" || exit 6'
  [ "$RC" = 0 ] || fail "exclusive-shape build+fix failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  local b f
  b=$(jq -c '[.tokens.claude, .usage, .resumedFix]' "$T/$CASE/b")
  f=$(jq -c '[.tokens.claude, .usage, .resumedFix]' "$T/$CASE/f")
  [ "$b" = '[810,{"input":800,"write":0,"write1h":0,"read":5000,"output":10},null]' ] || fail "build line wrong: $b"
  [ "$f" = '[505,{"input":500,"write":0,"write1h":0,"read":100,"output":5},true]' ] || fail "resumed exclusive fix line kept prior conversation tokens or misclassified delta_input >= delta_read: $f"
  # Inclusive shape (input_tokens >= cache_read_tokens): 1000/600/80 then 1600/900/120 -> delta 300/300/40.
  cat > "$STUB/agy-out-3" <<'EOF'
{"event":"init","conversation_id":"cv-2","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":1000,"cache_read_tokens":600,"output_tokens":80}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":1000,"cache_read_tokens":600,"output_tokens":80}}}
EOF
  cat > "$STUB/agy-out-4" <<'EOF'
{"event":"init","conversation_id":"cv-2","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":600,"cache_read_tokens":300,"output_tokens":40}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":1600,"cache_read_tokens":900,"output_tokens":120}}}
EOF
  fx_in 'session "$FXWT" brief build > "$T/$CASE/b2" || exit 4; session "$FXWT" "fix brief" fix fix > "$T/$CASE/f2" || exit 6'
  [ "$RC" = 0 ] || fail "inclusive-shape build+fix failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  f=$(jq -c '[.tokens.claude, .usage, .resumedFix]' "$T/$CASE/f2")
  [ "$f" = '[340,{"input":300,"write":0,"write1h":0,"read":300,"output":40},true]' ] || fail "resumed inclusive fix line wrong: $f"
}

# Bug: resuming the same agy conversation twice lost the accumulated base, so the three lines together exceeded the last result's total.
t_agyresumetwice() {
  agyreplayfx
  cat > "$STUB/agy-out-1" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":100,"cache_read_tokens":1000,"output_tokens":10}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":100,"cache_read_tokens":1000,"output_tokens":10}}}
EOF
  cat > "$STUB/agy-out-2" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":40,"cache_read_tokens":500,"output_tokens":7}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":140,"cache_read_tokens":1500,"output_tokens":17}}}
EOF
  cat > "$STUB/agy-out-3" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":25,"cache_read_tokens":300,"output_tokens":3}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":165,"cache_read_tokens":1800,"output_tokens":20}}}
EOF
  fx_in 'session "$FXWT" brief build > "$T/$CASE/l1" || exit 4
    session "$FXWT" "fix 1" fix fix > "$T/$CASE/l2" || exit 5
    session "$FXWT" "fix 2" fix fix > "$T/$CASE/l3" || exit 6'
  [ "$RC" = 0 ] || fail "two resumed fixes failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  local sum
  sum=$(jq -cs '{tok: (map(.tokens.claude) | add), input: (map(.usage.input) | add), write: (map(.usage.write) | add), write1h: (map(.usage.write1h) | add), read: (map(.usage.read) | add), output: (map(.usage.output) | add), each: map(.tokens.claude)}' "$T/$CASE/l1" "$T/$CASE/l2" "$T/$CASE/l3")
  [ "$sum" = '{"tok":185,"input":165,"write":0,"write1h":0,"read":1800,"output":20,"each":[110,47,28]}' ] \
    || fail "three lines of twice-resumed agy conversation do not equal last total (165/1800/20): $sum"
}

# Bug: a resumed agy session cut off before its result subtracted the base from its own steps, or failed to advance
# agyTotal by base + steps for the next resume; also a build resumed after a 429 API refusal double-counted try 1.
t_agyresumecutoff() {
  agyreplayfx
  cat > "$STUB/agy-out-1" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":100,"cache_read_tokens":500,"output_tokens":10}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":100,"cache_read_tokens":500,"output_tokens":10}}}
EOF
  cat > "$STUB/agy-out-2" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":30,"cache_read_tokens":200,"output_tokens":5}}}
EOF
  echo 124 > "$STUB/agy-rc-2"
  cat > "$STUB/agy-out-3" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":20,"cache_read_tokens":100,"output_tokens":5}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":150,"cache_read_tokens":800,"output_tokens":20}}}
EOF
  fx_in 'session "$FXWT" brief build > "$T/$CASE/l1" || exit 4
    session "$FXWT" "fix 1" fix fix > /dev/null 2>&1; cp "$FXWT.spent" "$T/$CASE/l2"; cp "$FXWT.claudelast" "$T/$CASE/cl2"
    session "$FXWT" "fix 2" fix fix > "$T/$CASE/l3" || exit 6'
  [ "$RC" = 0 ] || fail "cutoff + follow-up resume failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '[.tokens.claude, .usage]' "$T/$CASE/l2")" = '[35,{"input":30,"write":0,"write1h":0,"read":200,"output":5}]' ] \
    || fail "cut-off resumed fix did not keep its own steps' sum (30/200/5): $(cat "$T/$CASE/l2")"
  [ "$(jq -c '.agyTotal' "$T/$CASE/cl2")" = '{"input":130,"write":0,"write1h":0,"read":700,"output":15}' ] \
    || fail "claudelast() did not save base + steps (130/700/15) after cut-off resumed fix: $(cat "$T/$CASE/cl2")"
  [ "$(jq -c '[.tokens.claude, .usage]' "$T/$CASE/l3")" = '[25,{"input":20,"write":0,"write1h":0,"read":100,"output":5}]' ] \
    || fail "resume after cut-off session did not subtract base + steps: $(cat "$T/$CASE/l3")"
  local sum
  sum=$(jq -cs '{tok: (map(.tokens.claude) | add), input: (map(.usage.input) | add), read: (map(.usage.read) | add), output: (map(.usage.output) | add)}' "$T/$CASE/l1" "$T/$CASE/l2" "$T/$CASE/l3")
  [ "$sum" = '{"tok":170,"input":150,"read":800,"output":20}' ] \
    || fail "build + cut-off fix + final fix do not equal last total (150/800/20): $sum"
  # API refusal resume (resumeid()): try 1 reports 100/500/10 on a 429, try 2 resumes cv-9 with total 140/700/18.
  cat > "$STUB/agy-out-4" <<'EOF'
{"event":"init","conversation_id":"cv-9","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"list_dir","usage":{"input_tokens":100,"cache_read_tokens":500,"output_tokens":10}}}
{"event":"result","result":{"status":"ERROR","error":{"code":429,"message":"Resource has been exhausted"},"usage":{"input_tokens":100,"cache_read_tokens":500,"output_tokens":10}}}
EOF
  echo 1 > "$STUB/agy-rc-4"
  cat > "$STUB/agy-out-5" <<'EOF'
{"event":"init","conversation_id":"cv-9","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":40,"cache_read_tokens":200,"output_tokens":8}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":140,"cache_read_tokens":700,"output_tokens":18}}}
EOF
  fx_in 'rm -f "$FXWT.claudelast"; session "$FXWT" "build again" build > "$T/$CASE/api" || exit 7'
  [ "$RC" = 0 ] || fail "API refusal resume failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '[.resumed, .tokens.claude, .usage]' "$T/$CASE/api")" = '[1,158,{"input":140,"write":0,"write1h":0,"read":700,"output":18}]' ] \
    || fail "API-resumed build double-counted try 1: $(cat "$T/$CASE/api")"
}

# Bug: AGYREAD subtracted a base for a different conversation id, for an output with no id, or produced negative usage
# when a result was smaller than the base; agystopped() ignored .out.agybase on a stopped resumed session; or tidy()
# left .out.agybase behind after a stopped card (clean()).
t_agyresumebaseodd() {
  local AGYREAD b='{"id":"cv-1","total":{"input":500,"write":0,"write1h":0,"read":1000,"output":50}}'
  CODE=$SRC eval "$(grep '^AGYUSE=' "$SRC/lib/agy.sh")"; CODE=$SRC eval "$(grep '^AGYREAD=' "$SRC/lib/agy.sh")"
  r() { jq -cRn --arg m gem-1 --arg e '' --argjson s 1 --argjson agyb "$1" "$AGYREAD" | jq -c '[.tokens.claude, .usage]'; }
  local got
  got=$(printf '%s\n' \
    "diff=$(printf '%s\n' '{"event":"init","conversation_id":"cv-2"}' '{"event":"result","result":{"status":"SUCCESS","usage":{"input_tokens":600,"cache_read_tokens":1200,"output_tokens":70}}}' | r "$b")" \
    "nobase=$(printf '%s\n' '{"event":"init","conversation_id":"cv-1"}' '{"event":"result","result":{"status":"SUCCESS","usage":{"input_tokens":600,"cache_read_tokens":1200,"output_tokens":70}}}' | r null)" \
    "noid=$(r "$b" <<<'{"event":"result","result":{"status":"SUCCESS","usage":{"input_tokens":600,"cache_read_tokens":1200,"output_tokens":70}}}')" \
    "resdiff=$(printf '%s\n' '{"event":"init","conversation_id":"cv-1"}' '{"event":"result","result":{"conversation_id":"cv-2","status":"SUCCESS","usage":{"input_tokens":600,"cache_read_tokens":1200,"output_tokens":70}}}' | r "$b")" \
    "clamp=$(printf '%s\n' '{"event":"init","conversation_id":"cv-1"}' '{"event":"result","result":{"status":"SUCCESS","usage":{"input_tokens":200,"cache_read_tokens":800,"output_tokens":10}}}' | r "$b")")
  [ "$got" = "$(printf '%s\n' \
    'diff=[670,{"input":600,"write":0,"write1h":0,"read":1200,"output":70}]' \
    'nobase=[670,{"input":600,"write":0,"write1h":0,"read":1200,"output":70}]' \
    'noid=[670,{"input":600,"write":0,"write1h":0,"read":1200,"output":70}]' \
    'resdiff=[670,{"input":600,"write":0,"write1h":0,"read":1200,"output":70}]' \
    'clamp=[0,{"input":0,"write":0,"write1h":0,"read":0,"output":0}]')" ] \
    || fail "AGYREAD base edge cases wrong: $got"
  # Also verify agystopped() subtracts .out.agybase for a stopped resumed session.
  local w=$T/$CASE/cards/c1-7
  setup '[]'; mkdir -p "$w"
  printf '%s\n' '{"event":"init","conversation_id":"cv-1","init":{"model":"gem-1"}}' \
    '{"event":"result","result":{"status":"SUCCESS","usage":{"input_tokens":600,"cache_read_tokens":1200,"output_tokens":70}}}' > "$w.out"
  printf '%s\n' "$b" > "$w.out.agybase"
  echo '{"model":"gem-1"}' > "$w.live"
  jq -cn '{card: "c1-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: "", step: "start", result: "", of: "fix"}' >> "$ST/cards.jsonl"
  fx_in 'stopped c1-7 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "fix")' | jq -c '[.tokens.claude, .usage]')" = '[120,{"input":100,"write":0,"write1h":0,"read":200,"output":20}]' ] \
    || fail "agystopped() did not subtract .out.agybase: $(st 'select(.step == "fix")')"
  # Also verify agytotal() leaves the base unchanged when a result holds no whole usage, adds cut-off steps onto the
  # base, recovers a result total over the base, and keeps the base when a result is smaller; and tidy() removes .out.agybase.
  local atg
  printf '%s\n' '{"event":"init","conversation_id":"cv-1"}' '{"event":"result","result":{"status":"ERROR"}}' > "$w.out"
  fx_in 'agytotal "$T/$CASE/cards/c1-7.out" cv-1 '\''{"input":500,"write":0,"write1h":0,"read":1000,"output":50}'\'''
  atg="nowhole=$(cat "$T/$CASE/run.out")"
  printf '%s\n' '{"event":"init","conversation_id":"cv-1"}' '{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":30,"cache_read_tokens":200,"output_tokens":5}}}' > "$w.out"
  fx_in 'agytotal "$T/$CASE/cards/c1-7.out" cv-1 '\''{"input":100,"write":0,"write1h":0,"read":500,"output":10}'\'''
  atg+=$'\n'"cutoff=$(cat "$T/$CASE/run.out")"
  printf '%s\n' '{"event":"init","conversation_id":"cv-1"}' '{"event":"result","result":{"status":"SUCCESS","usage":{"input_tokens":150,"cache_read_tokens":800,"output_tokens":20}}}' > "$w.out"
  fx_in 'agytotal "$T/$CASE/cards/c1-7.out" cv-1 '\''{"input":130,"write":0,"write1h":0,"read":700,"output":15}'\'''
  atg+=$'\n'"result=$(cat "$T/$CASE/run.out")"
  fx_in 'agytotal "$T/$CASE/cards/c1-7.out" cv-1 '\''{"input":500,"write":0,"write1h":0,"read":1000,"output":50}'\'''
  atg+=$'\n'"smaller=$(cat "$T/$CASE/run.out")"
  [ "$atg" = "$(printf '%s\n' \
    'nowhole={"input":500,"write":0,"write1h":0,"read":1000,"output":50}' \
    'cutoff={"input":130,"write":0,"write1h":0,"read":700,"output":15}' \
    'result={"input":150,"write":0,"write1h":0,"read":800,"output":20}' \
    'smaller={"input":500,"write":0,"write1h":0,"read":1000,"output":50}')" ] \
    || fail "agytotal() wrong: $atg"
  printf '%s\n' "$b" > "$w.out.agybase"
  fx_in 'tidy "$T/$CASE/cards/c1-7"'
  [ ! -e "$w.out.agybase" ] || fail "tidy() left .out.agybase behind"
}

# Bug: after a resumed agy fix, usdstop() counted the first session's tokens twice and blocked the card under cardusd.
t_agyresumeusdleft() {
  # gemini-4-neon: $3/M input, $15/M output, $0.15/M cache read.
  # Build: 500k in ($1.50) + 2M read ($0.30) + 20k out ($0.30) = $2.10.
  # Fix delta: 100k in ($0.30) + 1M read ($0.15) + 10k out ($0.15) = $0.60. Total = $2.70.
  # With cardusd=4: fix leaves $1.30 (allowed); double-counted it would be $4.80 (blocked).
  agyreplayfx gemini-4-neon
  jq -c '.rules.cardusd = 4' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  cat > "$STUB/agy-out-1" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gemini-4-neon"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":50000,"cache_read_tokens":60000,"output_tokens":1000}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":500000,"cache_read_tokens":2000000,"output_tokens":20000}}}
EOF
  cat > "$STUB/agy-out-2" <<'EOF'
{"event":"init","conversation_id":"cv-1","init":{"model":"gemini-4-neon"}}
{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"view_file","usage":{"input_tokens":50000,"cache_read_tokens":60000,"output_tokens":1000}}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":600000,"cache_read_tokens":3000000,"output_tokens":30000}}}
EOF
  fx_in 'repo=${R##*/}; c=${FXWT##*/}
    b=$(session "$FXWT" brief build) || exit 4
    jq -cn --arg c "$c" --arg r "$repo" --argjson b "$b" "{card:\$c,issue:7,step:\"build\",time:\"2026-12-22T00:00:00Z\",result:\"ok\",sha:\"\",reason:\"\",repo:\$r} + \$b" >> "$ST/cards.jsonl"
    f=$(session "$FXWT" "fix brief" fix fix) || exit 5
    jq -cn --arg c "$c" --arg r "$repo" --argjson f "$f" "{card:\$c,issue:7,step:\"fix\",time:\"2026-12-22T00:01:00Z\",result:\"ok\",sha:\"\",reason:\"\",repo:\$r} + \$f" >> "$ST/cards.jsonl"
    SEATCARD=7 usdstop "$FXWT"; echo "rc=$? left=$USDLEFT"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'rc=0 left=1.3' ] \
    || fail "usdstop() after resumed agy fix did not leave \$1.30 of \$4 (double-counted first session): $(cat "$T/$CASE/run.out")"
}

# Bug: antigravity fixes fell through to FIXRESUMEAGE=280 on launch (losing warm sessions after lint/test/review),
# or resumed past 1800s, with .p2warm, without launch, or when compacted/ctx/model/account guards should reject.
t_agylaunchwindow() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'w=$T/$CASE/w
    unset EPOCHSECONDS
    EPOCHSECONDS=10000
    now=$EPOCHSECONDS
    ok=$(jq -cn --argjson e "$now" "{id:\"cv-1\",agent:\"antigravity\",end:\$e,ctx:119999,model:\"gem-1\",account:\"\",step:\"build\"}")
    chk() {
      printf "%s\n" "$2" > "$w.claudelast"
      rm -f "$w.p2warm"; [ -z "${6:-}" ] || : > "$w.p2warm"
      printf "%s=[%s]\n" "$1" "$(fixresume "$w" "${3:-gem-1}" "${4:-}" antigravity "" "" "${5-launch}")"
    }
    chk age281 "$(jq -c ".end -= 281" <<<"$ok")"
    chk age1799 "$(jq -c ".end -= 1799" <<<"$ok")"
    chk age1800 "$(jq -c ".end -= 1800" <<<"$ok")"
    chk age1801 "$(jq -c ".end -= 1801" <<<"$ok")"
    chk p2warm "$(jq -c ".end -= 281" <<<"$ok")" "" "" launch 1
    chk nolaunch "$(jq -c ".end -= 281" <<<"$ok")" "" "" ""
    chk compacted "$(jq -c ".end -= 281 | .compacted = true" <<<"$ok")"
    chk ctx120k "$(jq -c ".end -= 281 | .ctx = 120000" <<<"$ok")"
    chk model "$(jq -c ".end -= 281" <<<"$ok")" gem-2
    chk account "$(jq -c ".end -= 281" <<<"$ok")" gem-1 other'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' \
    'age281=[cv-1]' 'age1799=[cv-1]' 'age1800=[cv-1]' 'age1801=[]' 'p2warm=[]' \
    'nolaunch=[]' 'compacted=[]' 'ctx120k=[]' 'model=[]' 'account=[]')" ] \
    || fail "antigravity launch fixresume() window/guards wrong (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug: when session1() fell back to fixSession "lost", no fixResumeMiss reason was recorded (or a resumed/fresh fix
# carried one), hiding why fixes restarted cold.
t_fixresumemiss() {
  agywarm
  G=$STUB sandboxstubs
  fx_in '
    base=$(jq -cn --argjson e "$EPOCHSECONDS" "{id:\"cv-1\",agent:\"antigravity\",end:\$e,ctx:60000,model:\"gem-1\",account:\"\",step:\"build\"}")
    run1() {
      printf "%s\n" "$2" > "$FXWT.claudelast"
      [ -n "$2" ] || rm -f "$FXWT.claudelast"
      line=$(session1 "$FXWT" "the fix brief" fix fix) || exit 6
      printf "%s=%s\n" "$1" "$(jq -c "[.fixSession, .fixResumeMiss // null, .resumeLost // null]" <<<"$line")"
    }
    run1 age "$(jq -c ".end -= 1801" <<<"$base")"
    run1 ctx "$(jq -c ".ctx = 120000" <<<"$base")"
    run1 compacted "$(jq -c ".compacted = true" <<<"$base")"
    run1 model "$(jq -c ".model = \"gem-2\"" <<<"$base")"
    run1 account "$(jq -c ".account = \"other\"" <<<"$base")"
    run1 agent "$(jq -c ".agent = \"codex\"" <<<"$base")"
    run1 missing ""
    # Resumed fix hits error of no turns -> fixlost() -> fresh try records empty-reply.
    session1 "$FXWT" brief build > /dev/null || exit 4
    bid=$(jq -r .id "$FXWT.claudelast")
    nxt=$(( $(wc -l < "$STUB/calls") + 1 ))
    echo "echo '\''{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"conversation $bid not found\"}}'\''; exit 1" > "$STUB/agy-$nxt"
    echo "empty-reply=$(session1 "$FXWT" "the fix brief" fix fix 2>/dev/null | jq -c "[.fixSession, .fixResumeMiss // null, .resumeLost // null]")"
    # Happy path: resumed fix omits fixResumeMiss.
    echo "resume=$(session1 "$FXWT" "the fix brief" fix fix | jq -c "[.fixSession, .fixResumeMiss // null]")"
    # Fresh rule omits fixResumeMiss.
    jq -c ".fixSession = \"fresh\"" "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
    echo "fresh=$(session1 "$FXWT" "the fix brief" fix fix | jq -c "[.fixSession, .fixResumeMiss // null]")"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' \
    'age=["lost","age",null]' 'ctx=["lost","ctx",null]' 'compacted=["lost","compacted",null]' \
    'model=["lost","model",null]' 'account=["lost","account",null]' 'agent=["lost","agent",null]' \
    'missing=["lost","missing",null]' 'empty-reply=["lost","empty-reply",true]' \
    'resume=["resume",null]' 'fresh=["fresh",null]')" ] \
    || fail "fixResumeMiss from agy session1() wrong (exit $RC): $(cat "$T/$CASE/run.out")"
  # Verify Claude tools mismatch through session1() on the same fixture.
  fx_in 'jq -c ".fixSession = \"resume\" | .fix = {cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\"}" "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
    s=$(seat fix) && jqget "$s" model model agent agent && r=$(seatroute "$agent" "$model") || exit 4
    { read -r model; read -r dir; read -r _; } <<<"$r"
    jq -cn --arg m "$model" --arg d "$dir" --argjson t "$(cltools "$FXWT")" --argjson e "$EPOCHSECONDS" \
      "{id:\"s-warm\",agent:\"claude\",model:\$m,account:\$d,end:\$e,ctx:1,step:\"build\"} + (\$t | .disallowed = \"other\")" > "$FXWT.claudelast"
    session1 "$FXWT" "the fix brief" fix fix | jq -c "[.fixSession, .fixResumeMiss // null]"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '["lost","tools"]' ] \
    || fail "fixResumeMiss tools mismatch from Claude session1() wrong (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug: APIFOLD dropped the first try's fixResumeMiss when an API retry ran fresh and wrote no reason of its own.
t_fixresumemissfold() {
  agywarm
  G=$STUB sandboxstubs
  echo 'echo "{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":{\"code\":429,\"message\":\"Resource has been exhausted\"}}}"; exit 1' > "$STUB/agy-1"
  fx_in 'jq -cn --argjson e "$((EPOCHSECONDS - 1801))" "{id:\"cv-1\",agent:\"antigravity\",end:\$e,ctx:60000,model:\"gem-1\",account:\"\",step:\"build\"}" > "$FXWT.claudelast"
    session "$FXWT" "the fix brief" fix fix'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls")" = 2 ] && ! grep -q -- '--conversation' "$STUB/calls" \
    && [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c '[.fixSession, .fixResumeMiss // null]')" = '["lost","age"]' ] \
    || fail "APIFOLD did not carry fixResumeMiss from refused try (exit $RC): $(cat "$STUB/calls") / $(cat "$T/$CASE/run.out")"
}
