# SPDX-License-Identifier: Apache-2.0
# Case helpers from decision.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

ASKJSON='{"question": "Which line goes in a.txt?", "options": ["one", "two", "three"]}'
askcard() { st 'select(.step == "decision") | .card' | head -n 1; }
# Issue 7 (or the issues given) set up with each Claude session's stream naming session b1-2, with the context its
# .claudelast needs (as warmfix() gives it), and $STUB/build set to <build>: the stub runs it in the worktree, with the
# claude arguments in $*.
asksetup() { # <build> [issues, a JSON array]
  setup "${2:-[$(issue 7 2026-01-01)]}"
  jq -cn '{type: "system", subtype: "init", session_id: "b1-2"},
    {type: "assistant", session_id: "b1-2", message: {usage: {input_tokens: 10, cache_read_input_tokens: 990, cache_creation_input_tokens: 100, output_tokens: 5}}},
    {type: "result", is_error: false, session_id: "b1-2", num_turns: 1, usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}' > "$STUB/claude-usage"
  printf '%s\n' "$1" > "$STUB/build"; printf '%s\n' "$ASKJSON" > "$STUB/ask.json"
}

# askowner() as cardbuild() calls it, for card <card> of issue 7 (its worktree and picked line: usdcard): the build
# session that asked, b1-2, ran on claude-opus-5-5 at effort medium (its .claudelast, as claudelast() writes it) and
# spent $2 (usdline's price); `conveyor.sh decide <card> 1` answers it; block() when it fails. run.out ends with
# "ask: <exit>". The case waits for the decision line: the wait is askowner()'s own, which only another process ends.
askdirect() { # <card> [<commands before askowner()>] [<commands after it>], as askstart() takes them
  askstart "$@"; loop decide "$1" 1 > /dev/null 2>&1 || fail "decide $1 1 failed"
  wait "$ASKPID"
}
# askdirect() up to the decision line: askowner() waits, in the background process ASKPID. <commands before> run in
# askowner()'s shell before it, <commands after> after it, with $t its output and $w the worktree. The card's issue is
# ASKN, 7 when unset.
askstart() { # <card> [<commands before askowner()>] [<commands after it>]
  local w=$CARDS/$1 p
  mkdir -p "$w/.conveyor" && printf '%s\n' "$ASKJSON" > "$w/.conveyor/decision.json" \
    && jq -cn '{id: "b1-2", end: 0, ctx: 1, model: "claude-opus-5-5", account: "", step: "build"}' > "$w.claudelast" \
    || fail "the asking session's files could not be written"
  ASKC=$1 ASKF='{"model":"claude-opus-5-5","effort":"medium","sec":1,"tokens":{"claude":100000,"codex":0},"usage":{"input":0,"write":0,"write1h":0,"read":0,"output":100000},"ok":true}'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'SEATCARD=${ASKN:-7}; w=$CARDS/$ASKC; cd "$R" || exit 1
    '"${2:-:}"'
    t=$(askowner "$ASKC" "${ASKN:-7}" "$w" "$ASKF"); rc=$?; [ $rc = 0 ] || block "$ASKC" "${ASKN:-7}" "$w" "build: $t"
    '"${3:-:}"'
    echo "ask: $rc"' & p=$!
  wait_until '[ -n "$(askcard)" ]' "cat '$T/$CASE/run.out'" || fail "askowner() wrote no decision line"
  ASKPID=$p
}
