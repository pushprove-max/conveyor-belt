# SPDX-License-Identifier: Apache-2.0
# Case helpers of antigravity-opt.test.sh and antigravity.test.sh, kept apart so that the case files stay under their size limit.

# A card stopped by `control stop` in an agy session: the stopped line's model and usage, read from <worktree><file>
# (the events on stdin) as stopped() (lib/session.sh) reads them, the step <of> and the live file naming gem-1; with
# nolive, no live file (watch() removed it, as in session1()'s wait before a stalled step runs again).
agystopcase() { # <of: build, review or test> <file: .out or .events> [nolive]
  local w=$T/$CASE/cards/c1-7
  setup '[]'; mkdir -p "$w"; cat > "$w$2"; [ "${3:-}" = nolive ] || echo '{"model":"gem-1"}' > "$w.live"
  jq -cn --arg of "$1" '{card: "c1-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: "", step: "start", result: "", of: $of}' >> "$ST/cards.jsonl"
  fx_in 'stopped c1-7 7'; [ "$RC" = 0 ] || fail "stopped() exited $RC: $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2034 # LINE is read by the t_agystop* cases of antigravity-opt.test.sh and antigravity.test.sh
  LINE=$(st "select(.step == \"$1\")" | jq -c '[.result, .model, .tokens.claude, .usage, has("unread")]')
}

# AGYREAD (lib/agy.sh) on the agy events given on stdin: [tokens, usage, cache hit, unread, ok].
agyreadof() {
  local AGYREAD; HERE=$SRC eval "$(grep '^AGYREAD=' "$SRC/lib/agy.sh")"
  jq -cRn --arg m gem-1 --arg e '' --argjson s 1 "$AGYREAD" | jq -c '[.tokens.claude, .usage, .stats.cacheHit, .unread, .ok]'
}
# Card c7's build session on agy (gem-1), as the build step starts it (session(), through apitries()): what it prints,
# then its exit, in run.out. The stub agy lists gem-1 for `agy models`; each try records its arguments in $STUB/calls,
# starts conversation cv-<its number> (its init event), then ends with exit 1 on the first result left in
# $STUB/agy-errors (as its last event), else adds a line to a.txt and ends with a SUCCESS result.
agysession() { # <the result of each failed try, in order>
  setup '[]'; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  jq -c '.model = {cli: "antigravity", model: "gem-1"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  printf '%s\n' "$@" > "$STUB/agy-errors"
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<'SH'
#!/usr/bin/env bash
[ "$1" != models ] || { echo 'gem-1                Gem 1'; exit 0; }
cat > /dev/null; echo "$*" >> "$STUB/calls"; echo "{\"event\":\"init\",\"conversation_id\":\"cv-$(($(wc -l < "$STUB/calls")))\",\"init\":{\"model\":\"gem-1\"}}"
e=$(head -n 1 "$STUB/agy-errors"); tail -n +2 "$STUB/agy-errors" > "$STUB/agy-errors.new"; mv "$STUB/agy-errors.new" "$STUB/agy-errors"
[ -z "$e" ] || { echo "$e"; exit 1; }
echo two >> a.txt
echo '{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":30,"output_tokens":4}}}'
SH
  chmod +x "$STUB/agy"; : > "$STUB/calls"
  fx_in 'session "$FXWT" "Build the issue."; echo "rc=$?"'
}
# Card c7 of issue 7, its worktree with a change and no agy run yet. The stub agy runs `agy conversations clean <id>`
# alone: it records its arguments in $STUB/agy-clean, and fails for cv-1.
agycleanfx() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' b.txt one
  # stub: agy is not installed where the tests run; tidy() calls it only to clean conversations
  printf '#!/usr/bin/env bash\n[ "$1 $2" = "conversations clean" ] || exit 9\necho "$*" >> "$STUB/agy-clean"; [ "$3" != cv-1 ]\n' > "$STUB/agy"
  chmod +x "$STUB/agy"
}
# Card c7 on agy (gem-1), its worktree with no agy run yet. Each run of the stub agy adds its arguments to $STUB/calls
# and its stdin (the prompt as one stream-JSON user message) to $STUB/brief<n> (run <n>), names conversation cv-<n>
# (the one --conversation names, when given), sources $STUB/agy-<n> when it is there (the case's own events, or an
# exit), then reports three steps: a tool step of a context of 9000, one of 60000 (input_tokens holds the 59000 cache
# reads on odd runs, leaves them out on even ones) and an answer with no usage, so only the last step that reports a
# usage gives 60000; and a SUCCESS result of the session's sum, 500000 in: over FIXRESUMECTX, so a record of that sum
# would resume nothing.
agywarm() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  jq -c '.model = {cli: "antigravity", model: "gem-1"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<'SH'
#!/usr/bin/env bash
[ "$1" != models ] || { echo 'gem-1                Gem 1'; exit 0; }
echo "$*" >> "$STUB/calls"; n=$(wc -l < "$STUB/calls"); cat > "$STUB/brief$n"; c=cv-$n a="$* "; [[ " $a" != *" --conversation "* ]] || { c=${a##*--conversation }; c=${c%% *}; }
echo "{\"event\":\"init\",\"conversation_id\":\"$c\",\"init\":{\"model\":\"gem-1\"}}"
[ ! -f "$STUB/agy-$n" ] || . "$STUB/agy-$n"
i=60000; [ $((n % 2)) = 1 ] || i=1000
echo '{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"list_dir","usage":{"input_tokens":9000,"output_tokens":5}}}'
echo "{\"event\":\"step_update\",\"step_update\":{\"state\":\"DONE\",\"step_type\":\"tool\",\"tool_name\":\"view_file\",\"usage\":{\"input_tokens\":$i,\"cache_read_tokens\":59000,\"output_tokens\":5}}}"
echo '{"event":"step_update","step_update":{"state":"DONE","step_type":"agent_response"}}'
echo '{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":500000,"output_tokens":9}}}'
SH
  chmod +x "$STUB/agy"; : > "$STUB/calls"
}
