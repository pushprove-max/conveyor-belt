# SPDX-License-Identifier: Apache-2.0
# The setup of a review case: a main with docs/notes.txt, a plan PRID that has ended its first run (its record written here,
# as no case needs a planning run), and one stand-in for the CLIs. Each run reads its prompt's "Lens: <lens>" line
# (judge when there is none), keeps the prompt in $STUB/pr-prompt-<lens>, the seat outputs with some text it can find
# in the review folders (its own has none yet) in $STUB/pr-seen-<lens>, the lenses of the runs live as it starts in
# $STUB/pr-with-<lens>, the Codex session files it can read as it starts (an earlier seat's) in $STUB/pr-sess-<lens>,
# and adds "<lens>" to $STUB/pr-log; with the
# FIFO $STUB/pr-go-<lens> it waits for a line on it first; with the FIFO $STUB/pr-hang-<lens> it writes its process
# group to it and then never ends by itself (it waits on a FIFO of its own that no one writes); with $STUB/pr-fail-<lens> it ends with exit 1 and an
# error; with $STUB/pr-timeout-<lens> it ends with exit 124 before its turn ends, as a CLI that timeout ended does;
# else it answers the text of $STUB/pr-ans-<lens> ({"findings": []} when there is none) in its CLI's output form. As
# the real CLIs do, Codex prints its thread (th-<lens>) first and keeps the run, with its running total of 100 input
# and 10 output tokens, in the thread's session file under its home's sessions/ unless run with --ephemeral, and Claude under its config folder's
# projects/ unless run with --no-session-persistence. The host file
# has a Claude account no card uses, as a Claude seat runs on no account that holds back the cards.
pr_setup() {
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -cn --arg a "$T/$CASE/plan-acct" '{accounts: [{name: "plan-acct", configDir: $a}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file could not be written"
  setup '[]'
  # The case's own Codex home: the shared one is read-only (lib.sh).
  export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$CODEX_HOME" || fail "the case's Codex home could not be made"
  # The case's own data folder: the engine runs a Codex seat with the home conveyor/codex in it (CXHOME), where the seat
  # keeps its session file. Bug: cases that ran side by side shared it, and read and removed each other's files.
  export XDG_DATA_HOME=$T/$CASE/data
  mkdir -p "$R/docs" && printf 'alpha\n  the gate reads the key  \n' > "$R/docs/notes.txt" && git -C "$R" add docs && git -C "$R" commit -qm notes || fail "main's notes.txt"
  PRID=0123456789ab
  mkdir -p "$ST/plans/$PRID" && jq -cn --arg id "$PRID" '{id: $id, planRev: 2, cli: "codex", model: "gpt-6.1-sol", effort: "low", planusd: 5,
    state: "done", run: 1, pid: null, pstart: null, created: "2026-12-01T00:00:00Z", updated: "2026-12-01T00:00:00Z", reason: null}' > "$ST/plans/$PRID/plan.json" \
    && printf '%s\n' '{"run":1,"role":"user","text":"plan the stepper","time":"2026-12-01T00:00:00Z"}' \
      '{"run":1,"role":"assistant","text":"five stages","time":"2026-12-01T00:00:01Z"}' > "$ST/plans/$PRID/messages.jsonl" || fail "the plan could not be written"
  # A batch stored by hand (no draftOf), which plan review needs (prvfreeze()); of the mockup stage1, so it ticks no mockup.
  mkdir -p "$ST/plans/$PRID/artifacts/decision" && printf '%s\n' '{"plan": "plan", "mockup": "stage1", "issues": [{"title": "a", "body": "b"}, {"title": "c", "body": "d"}]}' \
    > "$ST/plans/$PRID/artifacts/decision/batch" || fail "the batch could not be written"
  # stub: one stand-in for the CLIs whose answer follows the seat's lens; the shared stubs cannot answer by seat
  cat > "$STUB/pr-cli" <<'EOF'
#!/usr/bin/env bash
c=${0##*/}
case "$c:$*" in
  claude:--help) echo 'Usage: claude [options] [command] [prompt]'; exit 0 ;;
  'codex:exec --help' | 'codex:features list' | 'codex:debug models') exit 0 ;;
  opencode:--version) echo 'opencode v2.4.4'; exit 0 ;;
  opencode:models) echo 'prov/mod-1'; exit 0 ;;
  agy:models) echo 'gemini-4-neon-high  Gemini 4 Neon (high)'; exit 0 ;;
esac
p=$(cat); l=$(sed -n 's/^Lens: //p' <<<"$p"); l=${l:-judge}
printf '%s\n' "$p" > "$STUB/pr-prompt-$l"; echo "$l" >> "$STUB/pr-log"
: > "$STUB/pr-run-$l"; trap 'rm -f "$STUB/pr-run-$l"; [ ! -p "$STUB/pr-end-$l" ] || echo end > "$STUB/pr-end-$l"' EXIT
for f in "$STUB"/pr-run-*; do [ "$f" = "$STUB/pr-run-$l" ] || echo "${f##*/pr-run-}"; done > "$STUB/pr-with-$l"
find "$CODEX_HOME/sessions" -type f > "$STUB/pr-sess-$l" 2>/dev/null
case "$c: $* " in
  'claude:'*' --no-session-persistence '*) ;;
  'codex:'*' --ephemeral '*) jq -cn --arg t "th-$l" '{type: "thread.started", thread_id: $t}' ;;
  codex:*) jq -cn --arg t "th-$l" '{type: "thread.started", thread_id: $t}'
    mkdir -p "$CODEX_HOME/sessions" 2>/dev/null && { printf '%s\n' "$p"
      jq -cn '{type: "event_msg", payload: {type: "token_count", info: {total_token_usage: {input_tokens: 100, cached_input_tokens: 0, output_tokens: 10}}}}'
    } > "$CODEX_HOME/sessions/rollout-2026-12-01T00-00-00-th-$l.jsonl" ;;
  claude:*) mkdir -p "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects" 2>/dev/null && printf '%s\n' "$p" > "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$l.jsonl" ;;
esac
for f in "$ST"/plans/*/reviews/*/seats/*.out; do [ ! -s "$f" ] || echo "$f"; done > "$STUB/pr-seen-$l"
[ ! -p "$STUB/pr-go-$l" ] || read -r _ < "$STUB/pr-go-$l"
[ ! -p "$STUB/pr-hang-$l" ] || { jq -cn '{type: "item.completed", item: {id: "h1", type: "reasoning", text: "checking"}}'; ps -o pgid= -p $$ | tr -d ' ' > "$STUB/pr-hang-$l"; mkfifo "$STUB/pr-hold-$l" && read -r _ <> "$STUB/pr-hold-$l"; }
[ ! -f "$STUB/pr-fail-$l" ] || { echo "the $l seat is down token=private-value" >&2; exit 1; }
[ ! -f "$STUB/pr-timeout-$l" ] || { jq -cn '{type: "item.completed", item: {type: "reasoning", text: "reading"}}'; exit 124; }
t=$(cat "$STUB/pr-ans-$l" 2>/dev/null || echo '{"findings": []}')
# The answer goes to jq on stdin: one over 128 KiB is refused as an argument on Linux.
case $c in
  claude) printf '%s' "$t" | jq -Rsc '{type: "assistant", message: {content: [{type: "text", text: .}]}}'
    jq -cn '{type: "result", is_error: false, result: "x", num_turns: 1, usage: {input_tokens: 100, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 10}}' ;;
  *) printf '%s' "$t" | jq -Rsc '{type: "item.completed", item: {type: "agent_message", text: .}}'
    jq -cn '{type: "turn.completed", usage: {input_tokens: 100, cached_input_tokens: 0, output_tokens: 10}}' ;;
esac
EOF
  chmod +x "$STUB/pr-cli" && for c in claude codex opencode agy; do ln -sf pr-cli "$STUB/$c" || return 1; done || fail "the stand-in CLIs could not be made"
}
pr_round() { jq -c "$2" "$ST/plans/$PRID/reviews/$1/round.json" 2>/dev/null; } # <round> <jq filter>: of the round's record
# <text>: one codex reviewer seat, arch, answers it, and its round runs to its end.
pr_review() {
  printf '%s\n' "$1" > "$STUB/pr-ans-arch"
  loop plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch > "$T/$CASE/out" 2>&1 || fail "the review failed: $(cat "$T/$CASE/out")"
}
pr_gate() { loop plan gate "$PRID" > "$T/$CASE/gate" 2>&1; } # the gate's exit; its output in $T/$CASE/gate
