# SPDX-License-Identifier: Apache-2.0
# Shared helpers for the planner tests in plan*.test.sh.

pl_rec() { jq -r "$2" "$ST/plans/$1/plan.json" 2>/dev/null; } # <id> <jq filter>: of the plan's record
# <id> <state>: true when plan.json's state is <state>, pre-filtering in bash so polling skips jq while running.
pl_state() {
  local s=''
  [ -f "$ST/plans/$1/plan.json" ] && { IFS= read -r -d '' s < "$ST/plans/$1/plan.json" || :; } \
    && [[ $s == *'"state"'*"\"$2\""* ]] && [ "$(pl_rec "$1" .state)" = "$2" ]
}
# <id>: true when plan.json's state is no longer running, pre-filtering in bash before calling jq.
pl_ended() {
  local s=''
  [ -f "$ST/plans/$1/plan.json" ] && { IFS= read -r -d '' s < "$ST/plans/$1/plan.json" || :; } \
    && [[ $s != *'"state":"running"'* ]] && [ "$(pl_rec "$1" .state)" != running ]
}
# <id> <state>: waits until the plan's record says the state. The runner is a process of its own that the real command
# leaves running when it ends, and its end is seen only in the record it writes.
pl_wait() {
  wait_until "pl_state '$1' '$2'" "pl_rec '$1' . ; cat \"$ST/plans/$1/runs/\"*.err" || fail "plan $1 never came to $2"
}
# <issues json> [<file>]: a draft answer, a plan block of pf_bodies' plan.md and an issues block of the JSON, as the
# planner gives them, in the file ($STUB/pl-answer when not given).
pl_draft() {
  { printf 'The plan and its issues.\n```plan\n'; cat "$T/$CASE/plan.md"; printf '```\n\n```issues\n%s\n```\n' "$1"; } > "${2:-$STUB/pl-answer}" || fail "the answer could not be written"
}
# Lightweight valid bare plan for non-runner CRUD cases (no filing artifacts, no review rounds, no jq start).
pl_bare() {
  setup '[]'
  PFID=0123456789ab
  mkdir -p "$ST/plans/$PFID" && chmod 700 "$ST/plans" "$ST/plans/$PFID" \
    && printf '%s\n' '{"id":"0123456789ab","planRev":0,"cli":"claude","model":"claude-sonnet-5-5","effort":"high","planusd":5,"state":"done","run":1,"pid":null,"pstart":null,"created":"2026-12-01T00:00:00Z","updated":"2026-12-01T00:00:00Z","reason":null}' > "$ST/plans/$PFID/plan.json" \
    || fail "the bare plan could not be written"
}
# pl_bare in the project alpha, and a second project beta to move the plan to. Sets the caller's src, tgt and tplans.
pl_move_setup() {
  pl_bare
  src=$ST/plans/$PFID
  tgt=$T/$CASE/beta
  tplans=$tgt/conveyor/state/plans
  mkdir -p "$tgt/.conveyor" "$tplans" "$XDG_CONFIG_HOME/conveyor" && git init -q "$tgt" && cp "$R/.conveyor/project.json" "$tgt/.conveyor/project.json" || fail "target dir failed"
  jq -n --arg a "$R" --arg b "$tgt" '{records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "host file failed"
}

# The hostless setup of a plan case: a main with no issue and no host file (avoiding loop state-dir and keeping the
# slot Zygote active for cases that do not test account routing), and one stand-in for the four CLIs (claude, codex,
# opencode, agy), which reads a.txt with $STUB/pl-read, keeps each run's name and arguments ($STUB/pl-args), folder
# ($STUB/pl-dirs) and prompt ($STUB/pl-prompt), notes in pl-args a write it could make in its folder, and in
# $STUB/pl-env the Claude config folder it ran with. With the FIFO $STUB/pl-gate it waits for a line on it first. The
# FIFO pl-stream sends events before the whole answer. With $STUB/pl-spend a Claude run first writes an answer that
# spent $STUB/pl-tokens input tokens. With $STUB/pl-hold it starts a child and waits for it, the pids of both in
# $STUB/pl-tree, until it is stopped; with $STUB/pl-fail it ends with exit 1 and an error, printing nothing; else it
# answers "plan from <name>" (the text of $STUB/pl-answer when there; what $STUB/pl-dispatch sets in $t when sourced
# inline with $p holding the prompt; else what the program $STUB/pl-answerer prints from the run's prompt on its stdin,
# when that is there) in its CLI's output form, with $STUB/pl-tokens input tokens (100 when not there). With
# $STUB/pl-cxlive Codex first opens its thread, adds a running total of $STUB/pl-tokens input tokens to its session
# file and prints an item, as its turn goes on, before any hold. agy lists one model, gemini-4-neon at the effort high
# alone (with $STUB/pl-nolist its list fails).
pl_setup_nohost() {
  setup '[]'
  pl_stubs
}
pl_stubs() {
  # stub: one stand-in for the four CLIs that can hold until a plan stop ends it; the shared stubs have no agy and cannot hold
  cat > "$STUB/pl-cli" <<'EOF'
#!/usr/bin/env bash
c=${0##*/}
case "$c:$*" in
  codex:--version) echo 'codex-cli 1.0'; exit 0 ;;
  'codex:app-server '*) exec python3 "$STUB/server.py" "$@" ;;
  claude:--help) echo 'Usage: claude [options] [command] [prompt]'; exit 0 ;;
  'codex:exec --help' | 'codex:features list' | 'codex:debug models') exit 0 ;;
  opencode:--version) echo 'opencode v2.4.4'; exit 0 ;;
  opencode:models) echo 'prov/mod-1'; exit 0 ;;
  agy:models) [ ! -f "$STUB/pl-nolist" ] || exit 1; [ ! -f "$STUB/pl-agymodels" ] || { cat "$STUB/pl-agymodels"; exit 0; }; echo 'gemini-4-neon-high  Gemini 4 Neon (high)'; exit 0 ;;
  'opencode:run --help') printf '%s\n' '  --standalone  run without the shared service' '  --archived  archive the session when it ends'; exit 0 ;;
esac
printf '%s %s\n' "$c" "$*" >> "$STUB/pl-args"; echo "$PWD" >> "$STUB/pl-dirs"; cat > "$STUB/pl-prompt"
echo "${CLAUDE_CONFIG_DIR:-default}" > "$STUB/pl-env"
{ echo x > pl-wrote; } 2> /dev/null && echo "wrote in $PWD" >> "$STUB/pl-args"
[ ! -p "$STUB/pl-gate" ] || read -r _ < "$STUB/pl-gate"
if [ "$c" = codex ] && [ -f "$STUB/pl-cxlive" ]; then
  echo '{"type": "thread.started", "thread_id": "th-live"}'
  s=${CODEX_HOME:-$HOME/.codex}/sessions/2026; mkdir -p "$s"
  jq -cn --argjson i "$(cat "$STUB/pl-tokens")" \
    '{type: "event_msg", payload: {type: "token_count", info: {total_token_usage: {input_tokens: $i, cached_input_tokens: 0, output_tokens: 10}}}}' \
    >> "$s/rollout-2026-01-01T00-00-00-th-live.jsonl"
  echo '{"type": "item.completed", "item": {"type": "reasoning", "text": "thinking"}}'
fi
if [ -f "$STUB/pl-hold" ]; then tail -f /dev/null & echo "$$ $!" > "$STUB/pl-tree"; fi
[ ! -f "$STUB/pl-spend" ] || jq -cn --argjson i "$(cat "$STUB/pl-tokens")" \
  '{type: "assistant", message: {id: "m1", model: "claude-sonnet-5-5", content: [{type: "text", text: "a long plan"}], usage: {input_tokens: $i, output_tokens: 10}}}'
[ ! -f "$STUB/pl-hold" ] || wait
[ ! -f "$STUB/pl-fail" ] || { echo 'the model service is down' >&2; exit 1; }
t="plan from $c" i=100
[ ! -f "$STUB/pl-tokens" ] || IFS= read -r i < "$STUB/pl-tokens"
[ ! -f "$STUB/pl-answer" ] || t=$(<"$STUB/pl-answer")
if [ -f "$STUB/pl-dispatch" ]; then
  IFS= read -r -d '' p < "$STUB/pl-prompt" || :
  # shellcheck disable=SC1091 # optional inline turn dispatcher written by the case
  . "$STUB/pl-dispatch"
elif [ -x "$STUB/pl-answerer" ]; then
  t=$("$STUB/pl-answerer" < "$STUB/pl-prompt")
fi
# The Codex read is a line of several commands, as a real planner writes them (ls; cd dir && cat file | head): a
# check that judged only the first word of the line refused each real mockup turn as one that read no file.
# Progress before a read used to hide the final page's leading From comment.
if [ -f "$STUB/pl-read" ] && cat a.txt >/dev/null; then
  if [ "$c" = codex ]; then
    echo '{"type":"item.completed","item":{"type":"agent_message","text":"I will check the <html> element."}}'
    echo '{"type":"item.completed","item":{"type":"command_execution","command":"/bin/bash -lc \"ls; cd .conveyor && cat test-links.json | head -2\"","exit_code":0}}'
  else echo '{"type":"assistant","message":{"content":[{"type":"text","text":"I will read the page first."},{"type":"tool_use","name":"Read","input":{"file_path":"a.txt"}}]}}'; fi
fi
if [ -p "$STUB/pl-stream" ]; then
  while IFS= read -r line; do printf '%s\n' "$line"; done < "$STUB/pl-stream"
fi
reply() { printf '%s' "$t" | jq -n "$1" --rawfile text /dev/stdin --argjson i "$i" '$text | '"$2"; }
case $c in
  claude) reply -r '({type: "assistant", message: {content: [{type: "text", text: .}]}} | tojson),
      ({type: "result", is_error: false, result: "x", num_turns: 1, usage: {input_tokens: $i, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 10}} | tojson)' ;;
  codex) reply -r '({type: "item.completed", item: {type: "agent_message", text: .}} | tojson),
      ({type: "turn.completed", usage: {input_tokens: $i, cached_input_tokens: 0, output_tokens: 10}} | tojson)' ;;
  opencode) reply -r '({type: "step_start", timestamp: 1, sessionID: "s1", part: {type: "step-start"}} | tojson),
      ({type: "text", timestamp: 2, sessionID: "s1", part: {type: "text", text: .}} | tojson),
      ({type: "step_finish", timestamp: 3, sessionID: "s1", part: {type: "step-finish", cost: 0.01, tokens: {input: $i, output: 10, reasoning: 0, cache: {read: 0, write: 0}}}} | tojson)' ;;
  agy) reply -c '{event: "result", result: {status: "SUCCESS", response: ., num_turns: 1, usage: {input_tokens: $i, output_tokens: 10}}}' ;;
esac
EOF
  chmod +x "$STUB/pl-cli" && for c in claude codex opencode agy; do ln -sf pl-cli "$STUB/$c" || return 1; done || fail "the stand-in CLIs could not be made"
  echo 'what next?' > "$STUB/pl-msg"
}
# The account-aware setup of a plan case: writes a host file with one Claude account, plan-acct, which no card uses
# (as a Claude plan runs on no account whose usage limit holds the cards back), then runs pl_setup_nohost.
pl_setup() {
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -cn --arg a "$T/$CASE/plan-acct" '{accounts: [{name: "plan-acct", configDir: $a}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file could not be written"
  pl_setup_nohost
}
