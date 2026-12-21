#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the review of a plan (`conveyor.sh plan artifact | review | decide | gate`, lib/planreview.sh): blind
# reviewer seats run at once on a frozen packet, a Judge after them, quotes checked apart from the Judge's verdict and
# the owner's disposition, and the P0 filing gate.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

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
  # The case's own Codex home, where a Codex seat keeps its session file: the shared one is read-only (lib.sh).
  export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$CODEX_HOME" || fail "the case's Codex home could not be made"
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
[ ! -f "$STUB/pr-fail-$l" ] || { echo "the $l seat is down" >&2; exit 1; }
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

# Bug it catches: the reviewers on other CLIs than Codex ran one after another, or a Codex reviewer ran while another
# seat ran, which could read its session file; the Judge ran with them, or was told which seat or model gave
# a finding; a failed seat was left out of the consensus count; or the quote check, the Judge's verdict and the
# owner's disposition were kept in one field, so a verdict could pass for a verified quote; the reviewers' outputs were
# in the review folder while the Judge ran, so it could read which seat gave each finding; or a quote of a folder's
# listing matched as a line of the project.
t_planreviewseats() {
  local l a=() rp f fd fds
  pr_setup
  echo 'the policy keeps script-src none' > "$T/$CASE/csp"
  loop plan artifact "$PRID" decision csp "$T/$CASE/csp" > /dev/null || fail "the decision could not be stored"
  for l in codex:arch claude:csp codex:scope claude:data claude:tests codex:ops codex:more; do
    if [ "${l%%:*}" = codex ]; then a+=(--seat "codex,gpt-6.1-sol,low,${l#*:}"); else a+=(--seat "claude,claude-sonnet-5-5,high,${l#*:}"); fi
  done
  ! loop plan review "$PRID" "${a[@]}" 2> "$T/$CASE/err" && grep -q 'takes 1 to 6 --seat, not 7' "$T/$CASE/err" || fail "a seventh reviewer seat was not refused: $(cat "$T/$CASE/err")"
  [ ! -e "$ST/plans/$PRID/reviews" ] || fail "a refused review made a round"
  # F1: a P0 whose three quotes match, the third by the path ./docs/notes.txt, which git prints as docs/notes.txt (bug:
  # it was missing); F2: a P1 whose first quote is not on its line and whose second quotes line 3 of
  # `git show HEAD:docs`, the folder's listing, which is no file's line; F3: the P0 of F1 again.
  echo '{"findings": [{"severity": "P0", "title": "gate key", "quotes": [{"file": "docs/notes.txt", "line": 2, "text": "the gate reads the key"}, {"artifact": "decision/csp", "anchor": "script-src none"}, {"file": "./docs/notes.txt", "line": 2, "text": "the gate reads"}]}]}' > "$STUB/pr-ans-arch"
  printf 'my notes\n```json\n%s\n```\n' '{"findings": [{"severity": "P1", "title": "csp", "quotes": [{"file": "docs/notes.txt", "line": 1, "text": "beta"}, {"file": "docs", "line": 3, "text": "notes.txt"}]}]}' > "$STUB/pr-ans-csp"
  echo '{"findings": [{"severity": "P0", "title": "the key again"}]}' > "$STUB/pr-ans-scope"
  echo '{"verdicts": [{"finding": "F1", "verdict": "invalid", "same": ["F3"], "why": "not a flaw"}, {"finding": "F2", "verdict": "valid"}, {"finding": "F3", "verdict": "valid"}]}' > "$STUB/pr-ans-judge"
  touch "$STUB/pr-fail-ops"
  for l in csp data tests; do mkfifo "$STUB/pr-go-$l" || fail "mkfifo"; done
  # A real review in the background: each Claude seat waits on its FIFO, released last seat first, which only seats
  # that run at once can pass: one after another, the first seat would hold the rest and the write to tests would time
  # out. The Codex seats wait on none: they run after the Claude ones, one at a time.
  loop plan review "$PRID" "${a[@]:0:12}" --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 & rp=$!
  for l in tests data csp; do
    # On a failure each FIFO is held open with a line in it (a read-write open does not wait), so each seat, now or
    # later, reads its line and the review ends: no process is left.
    timeout "$(loadlimit 30)" bash -c 'echo go > "$1"' _ "$STUB/pr-go-$l" || {
      fds=(); for f in "$STUB"/pr-go-*; do exec {fd}<> "$f" && echo go >&"$fd" && fds+=("$fd"); done
      wait "$rp"; for fd in "${fds[@]}"; do exec {fd}>&-; done
      fail "seat $l was not running while the seats before it waited: $(cat "$STUB/pr-log" "$T/$CASE/out")"; }
  done
  wait "$rp" || fail "the review failed: $(cat "$T/$CASE/out")"
  [ "$(tail -n 1 "$STUB/pr-log")" = judge ] && [ "$(grep -c . "$STUB/pr-log")" = 7 ] || fail "the Judge did not run once, after the six reviewers: $(cat "$STUB/pr-log")"
  for l in arch scope ops judge; do
    [ ! -s "$STUB/pr-with-$l" ] || fail "the $l seat ran while other seats ran, which could read its session file: $(cat "$STUB/pr-with-$l")"
    [ ! -s "$STUB/pr-sess-$l" ] || fail "the $l seat could read an earlier Codex seat's session file: $(cat "$STUB/pr-sess-$l")"
  done
  [ "$(pr_round 1 .consensus)" = '{"of":6,"ok":5,"failed":1}' ] || fail "the failed seat is not in the consensus count: $(pr_round 1 .consensus)"
  [ "$(pr_round 1 '[.seats[] | select(.seat == 6 or .seat == 7) | [.role, .lens, .cli, .status]]')" = '[["reviewer","ops","codex","failed"],["judge",null,"claude","ok"]]' ] \
    && [[ $(pr_round 1 '.seats[5].reason') == *'the ops seat is down'* ]] || fail "the seats' records are wrong: $(pr_round 1 .seats)"
  grep -q '^### F3 (P0): the key again' "$STUB/pr-prompt-judge" && ! grep -q 'gpt-6.1-sol\|Lens:\|"seat"' "$STUB/pr-prompt-judge" \
    || fail "the Judge was not given the findings blind: $(cat "$STUB/pr-prompt-judge")"
  # The Judge runs after each reviewer has ended, so a reviewer's output kept in the review folder by then is there.
  [ ! -s "$STUB/pr-seen-judge" ] || fail "the Judge could read the reviewers' outputs: $(cat "$STUB/pr-seen-judge")"
  [ "$(pr_round 1 '[.findings[] | [.id, .seat, .quoteMatch, [.quotes[].match], .verdict, .disposition, .consensus]]')" \
    = '[["F1",1,"verified",["match","match","match"],"invalid",null,{"raised":2,"of":6}],["F2",2,"failed",["mismatch","missing"],"valid",null,{"raised":1,"of":6}],["F3",3,"none",[],"valid",null,{"raised":2,"of":6}]]' ] \
    || fail "the quote check, verdict, disposition or consensus of the findings are wrong: $(pr_round 1 .findings)"
  [ "$(jq -s 'map(select(.review == 1)) | length' "$ST/plans/spend.jsonl")" = 7 ] || fail "each seat's spend is not in the ledger: $(cat "$ST/plans/spend.jsonl")"
  ! (: > "$ST/plans/$PRID/reviews/1/packet/key.json") 2> /dev/null || fail "the packet can be written"
}
# Bug it catches: a review stopped while the Judge ran lost the spend of its reviewers, written only after the Judge,
# so the next round checked the cap against too small a total; or plan stop, whose TERM reaches each process of the
# review, ended the subshell that ran the Judge, so the review saved the round stopped with no ledger row for the
# Judge. A Codex Judge, whose session file holds its usage before its turn ends, so its spend is there to price.
t_planreviewstop() {
  local rp pg listed jlive r1usd
  pr_setup
  echo '{"findings": [{"severity": "P2", "title": "a name"}]}' > "$STUB/pr-ans-arch"
  mkfifo "$STUB/pr-hang-judge" || fail "mkfifo"
  loop plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch --judge codex,gpt-6.1-sol,low > "$T/$CASE/out" 2>&1 & rp=$!
  # The Judge writes its process group once it runs, and then waits for good: the read is the barrier.
  pg=$(timeout "$(loadlimit 30)" head -n 1 "$STUB/pr-hang-judge") && [ -n "$pg" ] \
    || { loop plan stop "$PRID" > /dev/null 2>&1; wait "$rp"; fail "the Judge did not run: $(cat "$T/$CASE/out")"; }
  # The issue's own state: plan.json says no run is live (done), and a bare stop must find the round that runs (bug: a
  # bare stop looked for a round only while the planner ran). The Board's --round stop is t_planreviewhaltwrite's.
  [ "$(jq -r .state "$ST/plans/$PRID/plan.json")" = "done" ] || fail "the plan's state is not the issue's: $(cat "$ST/plans/$PRID/plan.json")"
  # Bug it catches: prvjudgeseat() wrote no judge live.json, finished reviewer sidecar leaked into judge-phase activity, or planlive() dropped the Codex Judge's session-file spend when live.json existed.
  jlive=$ST/plans/$PRID/reviews/1/seats/2.live.json
  WAIT_CEILING=$(loadlimit 15) wait_until "jq -e '.role == \"judge\" and .phase == \"thinking\"' '$jlive' >/dev/null 2>&1" "cat '$jlive' 2>&1" || { kill -TERM -- "-$pg" 2> /dev/null; wait "$rp"; fail "judge live.json missing thinking phase: $(cat "$jlive" 2>&1)"; }
  [ ! -e "$ST/plans/$PRID/reviews/1/seats/1.live.json" ] || { kill -TERM -- "-$pg" 2> /dev/null; wait "$rp"; fail "finished reviewer left 1.live.json while Judge ran"; }
  r1usd=$(jq -s '[.[] | select(.review == 1 and .seat == 1) | .usd] | add' "$ST/plans/spend.jsonl")
  listed=$(loop plan list)
  loop plan stop "$PRID" > "$T/$CASE/stop" 2>&1 && grep -qx "conveyor: plan $PRID: review round 1 stopped" "$T/$CASE/stop" \
    || { kill -TERM -- "-$pg" 2> /dev/null; wait "$rp"; fail "plan stop did not stop the round: $(cat "$T/$CASE/stop")"; }
  wait "$rp"; [ $? = 143 ] || fail "the review was not stopped while the Judge ran: $(cat "$T/$CASE/out")"
  jq -e --argjson r1 "$r1usd" '.[0] | .live.kind == "review" and .live.run == .round.round and .live.startedAt == .round.created and .live.alive == true and .live.usd > $r1 and .live.activity == {phase: "thinking", reads: 0, recent: ["Thinking: checking"]}' <<<"$listed" >/dev/null || fail "missing live review, judge-only activity or judge spend (r1=$r1usd): $listed"
  [ -z "$(ls "$ST/plans/$PRID/reviews/1/seats"/*.live.json* 2>/dev/null)" ] || fail "stopped round left .live.json files"
  # Self-heals entry he00dd6ae3a46. Bug it catches: the case ended (and its folder was cleaned) while the Judge stand-in
  # still wrote. plan stop returns once each process of the review has ended (taend()), and the review is waited on.
  ! kill -0 -- "-$pg" 2> /dev/null || fail "the Judge's process group $pg runs on after plan stop"
  [ "$(pr_round 1 '[.state, [.seats[] | [.status, .reason]]]')" = '["stopped",[["ok",null],["failed","stopped by plan stop"]]]' ] \
    || fail "the stopped round was not saved stopped, its Judge stopped by the stop: $(pr_round 1 .)"
  # Each row keeps a seat's paid run: the stand-in's 100 input and 10 output tokens, priced above 0.
  [ "$(jq -sc 'map(select(.review == 1) | [.seat, .cli, .step.usage.input, .step.usage.output, .usd > 0])' "$ST/plans/spend.jsonl" 2>/dev/null)" = '[[1,"codex",100,10,true],[2,"codex",100,10,true]]' ] \
    || fail "the reviewer's or the Judge's spend is not in the ledger once after the stop: $(cat "$ST/plans/spend.jsonl" 2>/dev/null)"
}
# Bug it catches: plan stop read plan.json alone, which no review round sets running, so it said the plan had no live
# run and the round's seats ran on and spent; or, with a planner turn live too, it stopped the turn alone; or it saved
# a seat that had ended by itself (timed out) as stopped by the stop; or a seat the stop kept from starting, which has
# no output, ended the review before its save, so the seats that ran were saved skipped. Stopped, the seat's process
# group is gone, the round is saved stopped, its worktree is removed and each seat's spend is in the ledger once.
t_planreviewhalt() {
  local rp pg hp out
  pr_setup
  # Three Codex seats, run one after the other: arch times out, then scope runs until the stop, and ops never starts.
  touch "$STUB/pr-timeout-arch" && mkfifo "$STUB/pr-hang-scope" "$T/$CASE/hold" || fail "mkfifo"
  loop plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch --seat codex,gpt-6.1-sol,low,scope --seat codex,gpt-6.1-sol,low,ops \
    --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 & rp=$!
  # The seat writes its process group once it runs, and then waits for good: the read is the barrier.
  pg=$(timeout "$(loadlimit 30)" head -n 1 "$STUB/pr-hang-scope") && [ -n "$pg" ] \
    || { loop plan stop "$PRID" > /dev/null 2>&1; wait "$rp"; fail "the seat did not run: $(cat "$T/$CASE/out")"; }
  # Bug it catches: a stop confirmed for a round that has ended stopped the newer round that runs.
  out=$(loop plan stop "$PRID" --round 2 2>&1); [ $? = 2 ] && [[ $out == *"review round 2 is not the running round of plan $PRID (round 1 is); nothing stopped"* ]] \
    && kill -0 -- "-$pg" 2> /dev/null || { kill -TERM -- "-$pg" 2> /dev/null; wait "$rp"; fail "a stop of round 2 was not refused while round 1 runs: $out"; }
  # Bug it catches: an empty --round was read as no round named, so the stop ended each live run.
  out=$(loop plan stop "$PRID" --round "" 2>&1); [ $? = 2 ] && [[ $out == *'a review round is a number from 1, not ""; nothing stopped'* ]] \
    && kill -0 -- "-$pg" 2> /dev/null || { kill -TERM -- "-$pg" 2> /dev/null; wait "$rp"; fail "plan stop --round \"\" was not refused: $out"; }
  # A planner turn live beside the round: a process that waits for good, as run 2 of the plan.
  bash -c 'read -r _ <> "$1"' _ "$T/$CASE/hold" & hp=$!
  jq -c --argjson p "$hp" --arg s "$(p_started "$hp")" '. + {state: "running", run: 2, pid: $p, pstart: $s}' "$ST/plans/$PRID/plan.json" > "$T/$CASE/plan.json" \
    && mv "$T/$CASE/plan.json" "$ST/plans/$PRID/plan.json" || fail "the plan's live turn could not be written"
  # A stop that missed the round leaves the seat waiting for good: the case ends its group itself, so it fails and
  # does not hang on the review.
  loop plan stop "$PRID" > "$T/$CASE/stop" 2>&1 && [ "$(cat "$T/$CASE/stop")" = "conveyor: plan $PRID: review round 1 stopped"$'\n'"conveyor: plan $PRID: run 2 stopped" ] \
    || { kill -TERM -- "-$pg" "$hp" 2> /dev/null; wait "$rp"; fail "plan stop did not stop the round and the turn: $(cat "$T/$CASE/stop")"; }
  wait "$rp"; [ $? = 143 ] || fail "the review did not end stopped: $(cat "$T/$CASE/out")"
  wait "$hp"
  ! kill -0 -- "-$pg" 2> /dev/null || fail "the seat's process group $pg runs on after plan stop"
  [ "$(jq -r .state "$ST/plans/$PRID/plan.json")" = stopped ] || fail "the planner turn is not stopped: $(cat "$ST/plans/$PRID/plan.json")"
  [ "$(pr_round 1 '[.state, .reason, .pid, [.seats[] | [.status, .reason[0:23]]]]')" \
    = '["stopped","stopped by plan stop",null,[["failed","the seat took more than"],["failed","stopped by plan stop"],["skipped","the round was stopped"],["skipped","the round was stopped"]]]' ] \
    || fail "the round is not saved stopped, its timed out seat with its own reason, the seat it kept from starting and its Judge skipped: $(pr_round 1 .)"
  [ ! -e "$STUB/pr-prompt-ops" ] || fail "the seat after the stop ran"
  [ ! -e "$T/$CASE/cards/plans/$PRID.review1" ] || fail "the stopped round's worktree was left"
  [ "$(jq -sc 'map(select(.review == 1) | [.seat, .usd > 0])' "$ST/plans/spend.jsonl" 2>/dev/null)" = '[[1,true],[2,true]]' ] \
    || fail "each seat's spend is not in the ledger once: $(cat "$ST/plans/spend.jsonl" 2>/dev/null)"
}
# Bug it catches: plan stop sent its TERM to each process of the review, so the one that wrote a seat's ledger row as
# the stop came was ended, and the round was saved stopped with no row for that seat. A stand-in review command holds
# the round: its child, the stand-in of that write, waits until the command has the stop's TERM, then writes its row.
t_planreviewhaltwrite() {
  local rp d
  pr_setup
  d=$T/$CASE; mkdir -p "$ST/plans/$PRID/reviews/1" && mkfifo "$d/up" "$d/go" || fail "mkfifo"
  bash -c '( trap "echo cut > \"$1/row\"; exit 143" TERM; read -r _ < "$1/go"; echo row > "$1/row" ) & c=$!
    trap "echo go > \"$1/go\"" TERM; echo up > "$1/up"; wait "$c"; wait "$c"' _ "$d" & rp=$!
  # The stand-in writes once its trap is set: the read is the barrier.
  timeout "$(loadlimit 30)" head -n 1 "$d/up" > /dev/null || { kill "$rp"; fail "the stand-in review did not start"; }
  jq -cn --argjson p "$rp" --arg s "$(p_started "$rp")" '{round: 1, state: "running", pid: $p, pstart: $s, seats: []}' > "$ST/plans/$PRID/reviews/1/round.json" \
    || fail "the round could not be written"
  loop plan stop "$PRID" --round 1 > "$d/stop" 2>&1 && grep -qx "conveyor: plan $PRID: review round 1 stopped" "$d/stop" \
    || { kill -TERM "$rp" 2> /dev/null; wait "$rp"; fail "plan stop did not stop the round: $(cat "$d/stop")"; }
  wait "$rp"
  [ "$(cat "$d/row" 2> /dev/null)" = row ] || fail "plan stop ended the review's process that wrote a row: $(cat "$d/row" 2> /dev/null)"
  [ "$(pr_round 1 .state)" = '"stopped"' ] || fail "the round is not saved stopped: $(pr_round 1 .)"
}
# Bug it catches: plan stop's TERM that came after prvwait() read the stopped mark but before its wait began set the
# mark alone and did not cut the wait short, so the seat ran on and the stop waited in vain. The TERM is sent there: a
# seat runs (in prvlive, as prvblind() and prvjudge() add it), prvreview()'s trap is set, the review takes the TERM,
# then its wait begins with no check before it. The seat never ends by itself but at a bound (timeout, exit 124), so
# the case cannot hang.
t_planreviewtermgap() {
  local lim
  setup '[]'
  lim=$(loadlimit 30)
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    prvstopped="" prvlive=(); timeout '"$lim"' tail -f /dev/null & p=$!; prvlive+=("$p")
    trap prvterm TERM; kill -TERM "$BASHPID"; wait "$p"; rc=$?; echo "rc=$rc stopped=$prvstopped live=${#prvlive[@]}"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "rc=143 stopped=1 live=1" ] \
    || fail "the TERM before the wait did not end the seat (143, not the bound's 124): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a stop's TERM that reached a seat after its trap was set but before its CLI started only marked the
# seat, so the CLI started and ran on (prvseat()); or a stop's wait signalled a seat's pid that the host had given to
# another process once the seat was reaped (prvwait(), prvcut()). A stand-in trap sets the seat's trap and sends the
# seat TERM at once, so the TERM comes before the seat starts its CLI run and knows its pid (only the check after the
# start can end it). The stand-in CLI run (prvexec()) runs to a bound and writes "ran": a seat that ends it for the
# stop returns 143 with no "ran". The other process is a child of another shell, as a reused pid is: the stop's wait
# must leave it be (it is then killed here, 137, where the stop's TERM gives 143). It is a lone sleep of this case's
# shell, so that kill leaves no process behind (bug: a timeout's tail ran on after its timeout was killed).
t_planreviewseatterm() {
  local d lim o rc
  setup '[]'
  d=$T/$CASE; lim=$(loadlimit 30)
  sleep "$lim" & o=$! # sleep: a live process that is not the seat; it is killed here, not waited on for time
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    prvexec() { timeout '"$lim"' tail -f /dev/null; echo ran > "'"$d"'/ran"; }
    { trap() { builtin trap "$@"; unset -f trap; kill -TERM "$BASHPID"; }; prvseat s 1 c m e wt; } & s=$!
    wait "$s"; echo "seat=$?"
    prvstopped=1 prvlive=('"$o"'); prvwait '"$o"' 2> /dev/null'
  kill -KILL "$o" 2> /dev/null; wait "$o"; rc=$?
  [ "$(tail -n 1 "$T/$CASE/run.out")" = seat=143 ] && [ ! -e "$d/ran" ] \
    || fail "the seat's CLI ran on after a TERM that came before it started: $(cat "$T/$CASE/run.out" "$d/ran" 2> /dev/null)"
  [ "$rc" = 137 ] || fail "the stop's wait signalled a process that is not its seat: $rc"
}
# Issue 3663. Bug it catches: prvask() did not direct plan reviewers to flag duplication against existing repository
# helpers/data sources (with repository file/line quotes) or parallel implementations across proposed parts (with
# artifact anchors).
t_planreviewssot() {
  local pkt=$T/$CASE/pkt p=$T/$CASE/prompt prompt
  setup '[]'
  mkdir -p "$pkt/artifacts" && printf '[]\n' > "$pkt/manifest.json" || fail "the packet could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    prvask "'"$pkt"'" 1 arch deadbeef > "'"$p"'"'
  [ "$RC" = 0 ] || fail "prvask failed (exit $RC): $(cat "$T/$CASE/run.out")"
  prompt=$(<"$p")
  [[ $prompt == *'duplication against existing repository helpers or data sources (with repository file/line quotes)'* \
    && $prompt == *'parallel implementations across proposed parts (with artifact anchors)'* ]] \
    || fail "prvask missed SSOT duplication or parallel-implementation guidance: $prompt"
}
# Self-heals entry h0a6824439a44. Bug it catches: a Codex seat kept its session file under its home's sessions/ after
# it was priced, and a Claude seat its transcript under its config folder, where a seat that ended later, or the
# Judge, could read which seat gave each finding; the hidden outputs alone did not keep the seats blind. Bug it also
# catches: the reviewer's session file was removed only after the Judge ended, so the Judge could read it as it ran
# (pr-sess-judge, the files the Judge saw as it started).
t_planreviewnosession() {
  pr_setup
  echo '{"findings": [{"severity": "P2", "title": "a name"}]}' > "$STUB/pr-ans-arch"
  echo '{"verdicts": [{"finding": "F1", "verdict": "valid"}]}' > "$STUB/pr-ans-judge"
  loop plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 || fail "the review failed: $(cat "$T/$CASE/out")"
  [ "$(cat "$STUB/pr-log")" = $'arch\njudge' ] || fail "the reviewer and the Judge did not both run: $(cat "$STUB/pr-log")"
  [ -f "$STUB/pr-sess-judge" ] && [ ! -s "$STUB/pr-sess-judge" ] || fail "the Judge could read the reviewer's session file as it ran: $(cat "$STUB/pr-sess-judge" 2>&1)"
  [ -z "$(find "$CODEX_HOME" "$T/$CASE/plan-acct" -type f -path '*/sessions/*' -o -type f -path '*/projects/*' 2>/dev/null)" ] \
    || fail "a seat left its session where another seat can read it: $(find "$CODEX_HOME" "$T/$CASE/plan-acct" -type f 2>&1)"
}
# Bug it catches: a Codex reviewer or Judge ran with --ephemeral, so one that timed out before its turn ended left no
# usage: its spend was recorded with no price, and the plan refused each review and turn after it. Here the reviewer
# arch and the Codex Judge both time out; each is priced from its session file's running total, arch's file is gone
# before the next seat (scope) and the Judge start, no file is left, and the next round runs.
t_planreviewtimeout() {
  pr_setup
  touch "$STUB/pr-timeout-arch" "$STUB/pr-timeout-judge"
  echo '{"findings": [{"severity": "P2", "title": "a name"}]}' > "$STUB/pr-ans-scope"
  loop plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch --seat codex,gpt-6.1-sol,low,scope --judge codex,gpt-6.1-sol,low > "$T/$CASE/out" 2>&1 \
    || fail "the review failed: $(cat "$T/$CASE/out")"
  [ "$(pr_round 1 '[.seats[] | [.role, .status, (.reason // "" | startswith("the seat took more than"))]]')" \
    = '[["reviewer","failed",true],["reviewer","ok",false],["judge","failed",true]]' ] || fail "the reviewer arch and the Judge did not end as seats that timed out: $(pr_round 1 .seats)"
  [ "$(jq -sc 'map(select(.review == 1) | [.seat, .step.usage.input, .step.usage.output, .usd > 0]) | sort' "$ST/plans/spend.jsonl")" = '[[1,100,10,true],[2,100,10,true],[3,100,10,true]]' ] \
    || fail "the reviewer or the Judge that timed out was not priced from its session file: $(cat "$ST/plans/spend.jsonl")"
  [ ! -s "$STUB/pr-sess-scope" ] && [ ! -s "$STUB/pr-sess-judge" ] \
    || fail "a seat could read the session file of the seat before it as it ran: $(cat "$STUB/pr-sess-scope" "$STUB/pr-sess-judge")"
  rm -f "$STUB/pr-timeout-arch" "$STUB/pr-timeout-judge"
  loop plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch > "$T/$CASE/out" 2>&1 || fail "the round after the timeouts was refused: $(cat "$T/$CASE/out")"
  [ "$(pr_round 2 '[.seats[] | .status]')" = '["ok"]' ] || fail "the second round's seat did not answer: $(pr_round 2 .seats)"
  [ -z "$(find "$CODEX_HOME" -type f 2>/dev/null)" ] || fail "a Codex seat left its session file: $(find "$CODEX_HOME" -type f)"
}
# Issue 3237 (A7, A2, A10). Bug it catches: a round folder that a freeze cut off before its round.json (its packet
# read-only) failed each later review of the plan; a finding over 128 KiB, given to jq as one argument, ended the
# review in a jq error; or the consensus read only a finding's own `same` links, so with F1 same F2 and F2 same F3 the
# Judge's chain counted F1 and F3 one seat too few.
t_planreviewchain() {
  local big s
  pr_setup
  s=claude,claude-sonnet-5-5,high
  mkdir -p "$ST/plans/$PRID/reviews/1/packet" && cp "$ST/plans/$PRID/plan.json" "$ST/plans/$PRID/reviews/1/packet/" \
    && chmod -R a-w "$ST/plans/$PRID/reviews/1/packet" || fail "the cut-off round could not be made"
  big=$(head -c 140000 /dev/zero | tr '\0' x)
  printf '{"findings": [{"severity": "P2", "title": "one", "detail": "%s"}]}\n' "$big" > "$STUB/pr-ans-arch"
  echo '{"findings": [{"severity": "P2", "title": "two"}]}' > "$STUB/pr-ans-csp"
  echo '{"findings": [{"severity": "P2", "title": "three"}]}' > "$STUB/pr-ans-scope"
  echo '{"verdicts": [{"finding": "F1", "verdict": "valid", "same": ["F2"]}, {"finding": "F2", "verdict": "valid", "same": ["F3"]}, {"finding": "F3", "verdict": "valid"}]}' > "$STUB/pr-ans-judge"
  loop plan review "$PRID" --seat "$s,arch" --seat "$s,csp" --seat "$s,scope" --judge "$s" > "$T/$CASE/out" 2>&1 \
    || fail "the review after a cut-off freeze, with a long finding, failed: $(tail -c 2000 "$T/$CASE/out")"
  [ "$(pr_round 1 '[.state, [.findings[] | .consensus.raised], (.findings[0].detail | length)]')" = '["done",[3,3,3],140000]' ] \
    || fail "the round is not done with each finding of the chain raised by 3 seats: $(pr_round 1 '[.state, .reason, [.findings[] | .consensus]]')"
}
# Issue 3237 (A8). Bug it catches: a step of a review that failed once its worktree was made (here the quote check)
# left the round running and left the read-only worktree. A failed review must not block filing.
t_planreviewfail() {
  pr_setup
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    prvquotes() { return 1; }
    prvreview '"$PRID"' --seat codex,gpt-6.1-sol,low,arch'
  [ "$RC" = 1 ] && [ "$(pr_round 1 '[.state, .pid, .reason]')" = "[\"failed\",null,\"the review command failed (exit 1) before the round's end\"]" ] \
    && [ ! -e "$T/$CASE/cards/plans/$PRID.review1" ] \
    || fail "a review that failed after its worktree was made left the round or the worktree (exit $RC): $(pr_round 1 .) $(ls "$T/$CASE/cards/plans" 2>&1) $(cat "$T/$CASE/run.out")"
  pr_gate || fail "a failed round blocked filing: $(cat "$T/$CASE/gate")"
}
# Bug it catches: filing required a review or stayed blocked after the owner decided a P0.
# A decline must still have a reason and be recorded as an exception.
t_planreviewgate() {
  pr_setup
  pr_gate || fail "a plan with no reviews could not be filed: $(cat "$T/$CASE/gate")"
  pr_review '{"findings": [{"severity": "P0", "title": "no CSP"}, {"severity": "P2", "title": "a name"}]}'
  ! pr_gate && grep -q 'the P0 finding F1 of review round 1 is open' "$T/$CASE/gate" || fail "an open P0 did not block the gate: $(cat "$T/$CASE/gate")"
  loop plan decide "$PRID" F1 defer > /dev/null || fail "the defer failed"
  pr_gate || fail "a deferred P0 blocked filing: $(cat "$T/$CASE/gate")"
  printf '  \n' > "$T/$CASE/blank"
  ! loop plan decide "$PRID" F1 decline "$T/$CASE/blank" 2> /dev/null && ! loop plan decide "$PRID" F1 decline 2> /dev/null \
    && [ "$(pr_round 1 '.findings[0].disposition.state')" = '"defer"' ] && [ ! -e "$ST/plans/$PRID/reviews/exceptions.jsonl" ] \
    || fail "a decline with no reason was taken: $(pr_round 1 .findings)"
  echo 'the owner takes the risk' > "$T/$CASE/why"
  loop plan decide "$PRID" F1 decline "$T/$CASE/why" > /dev/null || fail "the decline failed"
  pr_gate && grep -q 'exception: F1 (P0) declined: the owner takes the risk' "$T/$CASE/gate" || fail "a declined P0 did not let the plan through: $(cat "$T/$CASE/gate")"
  [ "$(jq -c '[.round, .finding, .severity, .reason]' "$ST/plans/$PRID/reviews/exceptions.jsonl")" = '[1,"F1","P0","the owner takes the risk"]' ] \
    || fail "the exception is not recorded: $(cat "$ST/plans/$PRID/reviews/exceptions.jsonl")"
  loop plan decide "$PRID" F1 accept > /dev/null || fail "the accept failed"
  [ "$(pr_round 1 .stale)" = true ] && pr_gate || fail "accepting a P0 did not mark the round stale or blocked filing: $(cat "$T/$CASE/gate")"
  pr_review '{"findings": []}'
  pr_gate || fail "a new review with no P0 did not clear the gate: $(cat "$T/$CASE/gate")"
  # Bug it catches: a Judge that gave no verdict for a finding was taken as ok, and the finding was left unjudged.
  echo '{"findings": [{"severity": "P2", "title": "a name"}, {"severity": "P3", "title": "a word"}]}' > "$STUB/pr-ans-arch"
  echo '{"verdicts": [{"finding": "F1", "verdict": "valid"}]}' > "$STUB/pr-ans-judge"
  loop plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 || fail "the review failed: $(cat "$T/$CASE/out")"
  [ "$(pr_round 3 '[.seats[1] | .role, .status, .reason]')" = '["judge","failed","its answer does not end with a verdicts object of the form asked"]' ] \
    && pr_gate || fail "an incomplete Judge verdict was taken or blocked filing without a P0: $(pr_round 3 .seats) $(cat "$T/$CASE/gate")"
}
# A stop hid an open P0, or a clean re-review left a stale P0 impossible to clear.
t_planreviewhistory() {
  pr_setup
  pr_review '{"findings": [{"severity": "P0", "title": "no CSP"}]}'
  loop plan artifact "$PRID" mockup stage1 "$T/$CASE/out" > /dev/null || fail "mockup edit failed"
  mkdir "$ST/plans/$PRID/reviews/2" && pr_round 1 '. + {round:2,state:"stopped",findings:[]}' > "$ST/plans/$PRID/reviews/2/round.json" || fail "stopped round"
  ! pr_gate && grep -q 'round 1 is open.*plan review' "$T/$CASE/gate" || fail "stop hid the P0 or its remedy: $(cat "$T/$CASE/gate")"
  [ "$(loop plan list | jq '.[0].round.previousP0')" = 1 ] || fail "the Board lost the blocker after a stop"
  pr_review '{"findings": []}'
  pr_gate || fail "a clean re-review left a stale P0 blocking filing: $(cat "$T/$CASE/gate")"
}
# Bug it catches: a disposition the Board read on round 1 recorded on round 2's F1, a different finding with the same
# id (`plan decide` named no round), so a P0 of round 2 passed the gate with round 1's reason; or a mistaken decline
# that could not be taken back (no `open`), so it stayed in the gate's exceptions; or a Reopen the Board made on what
# it read before another tab reopened F1 and declined it again with the same reason (`plan decide --decided`, the
# finding's count of writes then) taken over that newer decline, so the gate blocked the P0 again.
t_planreviewdecide() {
  local x
  pr_setup
  x=$ST/plans/$PRID/reviews/exceptions.jsonl
  pr_review '{"findings": [{"severity": "P2", "title": "a name"}]}'
  pr_review '{"findings": [{"severity": "P0", "title": "no CSP"}]}'
  echo 'a name is fine' > "$T/$CASE/why"
  ! loop plan decide "$PRID" F1 decline "$T/$CASE/why" --round 1 2> "$T/$CASE/err" && grep -q 'review round 1 of plan [0-9a-f]* is not its latest (round 2)' "$T/$CASE/err" \
    && [ "$(pr_round 2 '.findings[0].disposition')" = null ] && [ ! -e "$x" ] && ! pr_gate \
    || fail "a decline of round 1 was recorded on round 2's F1: $(cat "$T/$CASE/err") $(pr_round 2 .findings) $(cat "$T/$CASE/gate")"
  echo 'the owner takes the risk' > "$T/$CASE/why"
  loop plan decide "$PRID" F1 decline "$T/$CASE/why" --round 2 --decided 0 > /dev/null && pr_gate || fail "a decline of the latest round named by --round was not taken: $(cat "$T/$CASE/gate")"
  loop plan decide "$PRID" F1 open --round 2 --decided 1 > /dev/null || fail "the reopen failed"
  [ "$(pr_round 2 '.findings[0].disposition')" = null ] && [ ! -s "$x" ] && ! pr_gate && grep -q 'the P0 finding F1 of review round 2 is open' "$T/$CASE/gate" \
    || fail "a reopened decline stayed in force: $(pr_round 2 .findings) $(cat "$x" "$T/$CASE/gate")"
  loop plan decide "$PRID" F1 decline "$T/$CASE/why" --round 2 --decided 2 > /dev/null || fail "the second decline failed"
  # The Board's old Reopen, made when F1 had 1 write (the first decline): the same reason is in force now.
  ! loop plan decide "$PRID" F1 open --round 2 --decided 1 2> "$T/$CASE/err" && grep -q 'finding F1 of review round 2 of plan [0-9a-f]* was decided again after you read it' "$T/$CASE/err" \
    && [ "$(pr_round 2 '[.findings[0] | .disposition.state, .disposition.reason, .decided]')" = '["decline","the owner takes the risk",3]' ] && [ "$(jq -sc 'length' "$x")" = 1 ] && pr_gate \
    || fail "an open made on an old read cleared the newer decline: $(cat "$T/$CASE/err") $(pr_round 2 .findings) $(cat "$x" "$T/$CASE/gate")"
  mkdir "$ST/plans/$PRID/reviews/3" && pr_round 2 '. + {round:3,state:"stopped",findings:[]}' > "$ST/plans/$PRID/reviews/3/round.json" || fail "stopped round"
  pr_gate && grep -q 'review round 2$' "$T/$CASE/gate" && grep -qF 'exception: F1 (P0) declined: the owner takes the risk' "$T/$CASE/gate" \
    || fail "the stopped round hid the deciding round or its exception: $(cat "$T/$CASE/gate")"
}
# Bug it catches: a changed artifact did not mark the review stale, or staleness alone blocked filing.
t_planreviewstale() {
  pr_setup
  echo 'stepper' > "$T/$CASE/m"
  loop plan artifact "$PRID" mockup stage1 "$T/$CASE/m" > /dev/null && [ "$(jq .planRev "$ST/plans/$PRID/plan.json")" = 3 ] || fail "a new mockup did not bump planRev: $(cat "$ST/plans/$PRID/plan.json")"
  pr_review '{"findings": []}'
  [ "$(pr_round 1 .key.planRev)" = 3 ] && pr_gate || fail "the review of planRev 3 did not pass the gate: $(cat "$T/$CASE/gate")"
  loop plan artifact "$PRID" mockup stage1 "$T/$CASE/m" > /dev/null && [ "$(jq .planRev "$ST/plans/$PRID/plan.json")" = 3 ] && pr_gate \
    || fail "the same mockup again changed the plan: $(cat "$ST/plans/$PRID/plan.json" "$T/$CASE/gate")"
  echo 'stepper with a pin' > "$T/$CASE/m"
  loop plan artifact "$PRID" mockup stage1 "$T/$CASE/m" > /dev/null && [ "$(jq .planRev "$ST/plans/$PRID/plan.json")" = 4 ] \
    && [ "$(pr_round 1 '[.stale, .staleWhy]')" = '[true,"the mockup stage1 changed: planRev 4"]' ] && pr_gate \
    || fail "a changed mockup did not bump planRev and make the review stale: $(pr_round 1 .) $(cat "$T/$CASE/gate")"
  pr_review '{"findings": []}'
  pr_gate || fail "the review of planRev 4 did not pass the gate: $(cat "$T/$CASE/gate")"
  echo 'two lanes' > "$T/$CASE/d"
  loop plan artifact "$PRID" decision lanes "$T/$CASE/d" > /dev/null && [ "$(jq .planRev "$ST/plans/$PRID/plan.json")" = 5 ] \
    && [ "$(pr_round 2 .stale)" = true ] && pr_gate \
    || fail "a new decision did not bump planRev and make the review stale: $(pr_round 2 .) $(cat "$T/$CASE/gate")"
}
# Bug it catches: plain talk cleared the review tick, or a pick cleared it and blocked filing without a P0.
t_planreviewtalk() {
  local rev
  pr_setup
  echo '{"id": "D-01", "title": "Store", "options": [{"id": "A", "name": "Files"}, {"id": "B", "name": "SQLite"}], "chosen": "A"}' > "$T/$CASE/d1"
  loop plan artifact "$PRID" decision d1 "$T/$CASE/d1" > /dev/null || fail "the decision could not be stored"
  pr_review '{"findings": []}'
  rev=$(jq .planRev "$ST/plans/$PRID/plan.json")
  echo 'Files keep it simple.' > "$STUB/pr-ans-judge" && echo 'why files?' > "$T/$CASE/msg" || fail "the turn's texts could not be written"
  loop plan step "$PRID" "$T/$CASE/msg" > "$T/$CASE/out" 2>&1 || fail "plan step failed: $(cat "$T/$CASE/out")"
  # The turn's runner is a process of its own that the real command leaves running; its end is seen only in the record.
  wait_until "[ \"\$(jq -r .state '$ST/plans/$PRID/plan.json')\" = done ] && [ \"\$(jq .planRev '$ST/plans/$PRID/plan.json')\" -gt $rev ]" \
    "cat '$ST/plans/$PRID/plan.json'" || fail "the plan step never ended with a higher planRev"
  [ "$(loop plan list | jq -c '.[0].saved.review')" = true ] || fail "a turn of plain talk made the review stale: $(loop plan list | jq -c '.[0].saved')"
  loop plan preflight "$PRID" > "$T/$CASE/pre" 2>&1
  grep -q "plan $PRID may be filed: review round 1" "$T/$CASE/pre" || fail "the gate of the preflight refused after a turn of plain talk: $(cat "$T/$CASE/pre")"
  loop plan pick "$PRID" d1 B > /dev/null || fail "the pick of B failed"
  [ "$(loop plan list | jq -c '.[0].saved.review')" = false ] || fail "a pick after the review left it valid: $(loop plan list | jq -c '.[0].saved')"
  loop plan preflight "$PRID" > "$T/$CASE/pre" 2>&1
  grep -q "plan $PRID may be filed: review round 1" "$T/$CASE/pre" || fail "a pick alone blocked the gate: $(cat "$T/$CASE/pre")"
}
# Bug it catches: plan list lost saved work or reported a stale review as done.
t_planlistsaved() {
  local s
  pr_setup
  s=$(loop plan list | jq -c '.[0].saved')
  [ "$s" = '{"decision":false,"mockup":false,"review":false,"filed":false}' ] || fail "a new plan listed something saved: $s"
  echo 'two lanes' > "$T/$CASE/d" && loop plan artifact "$PRID" decision lanes "$T/$CASE/d" > /dev/null || fail "the decision could not be stored"
  echo 'stepper' > "$T/$CASE/m" && loop plan artifact "$PRID" mockup stage1 "$T/$CASE/m" > /dev/null || fail "the mockup could not be stored"
  pr_review '{"findings": []}'
  s=$(loop plan list | jq -c '.[0].saved')
  # Issue 3218: a text decision is none the Board can draw or pick, so it gives no Decisions tick.
  [ "$s" = '{"decision":false,"mockup":true,"review":true,"filed":false}' ] || fail "plan list did not show the mockup and review saved, or ticked a text decision: $s"
  # Bug it catches: plan list gave no decision's text, so the Board's Decisions stage (parts/plan-decisions.js
  # decisionsOf) showed none of those saved: a JSON one comes whole, by name, a text one as null (the Board counts it
  # as not read), and batch, the filing's (commands/plan-file.sh), not at all.
  echo '{"id": "D-01", "title": "Store", "options": [{"id": "A", "name": "Files"}, {"id": "B", "name": "SQLite"}]}' > "$T/$CASE/d1"
  loop plan artifact "$PRID" decision d1 "$T/$CASE/d1" > /dev/null && loop plan artifact "$PRID" decision batch "$T/$CASE/d1" > /dev/null || fail "the decisions could not be stored"
  s=$(loop plan list | jq -c '.[0].decisions')
  [ "$s" = '[{"id":"D-01","title":"Store","options":[{"id":"A","name":"Files"},{"id":"B","name":"SQLite"}]},null]' ] || fail "plan list did not give the saved decisions: $s"
  # Bug it catches: plan list gave no decision's saved name, so the Board's Review plan (parts/plan-review.js linksOf)
  # could not link a finding that quotes decision/d1 to D-01, the decision saved as d1.
  s=$(loop plan list | jq -c '.[0].decisionNames')
  [ "$s" = '["d1","lanes"]' ] || fail "plan list did not give each decision's saved name, in the order of decisions: $s"
  echo 'stepper with a pin' > "$T/$CASE/m" && loop plan artifact "$PRID" mockup stage1 "$T/$CASE/m" > /dev/null || fail "the mockup could not be changed"
  mkdir -p "$ST/plans/$PRID/filing" && echo '{"state":"done","issues":[]}' > "$ST/plans/$PRID/filing/journal.json" || fail "the journal could not be written"
  s=$(loop plan list | jq -c '.[0].saved')
  # D-01 has no chosen yet, so still no Decisions tick (issue 3218).
  [ "$s" = '{"decision":false,"mockup":true,"review":false,"filed":true}' ] || fail "plan list kept a stale review as done, missed the filing, or ticked a decision with no choice: $s"
  # Issue 3194, review E1. Bug it catches: plan list gave no sharedAccount, so the Board's Plan page lost its line that
  # the plan spends the cards' usage limit once reloaded; or it read an older run's start event, or failed on a start
  # event still being written. The newest whole start event decides; a plan with no events is false.
  [ "$(loop plan list | jq -c '.[0].sharedAccount')" = false ] || fail "a plan with no events listed sharedAccount: $(loop plan list | jq -c '.[0].sharedAccount')"
  printf '%s\n' '{"run":1,"kind":"start","cli":"claude","sharedAccount":true}' '{"run":1,"kind":"end","state":"done"}' \
    '{"run":2,"kind":"start","cli":"claude"}' '{"run":3,"kind":"start","cli":"claude","sharedAccount":true}' > "$ST/plans/$PRID/events.jsonl" \
    && printf '{"run":4,"kind":"sta' >> "$ST/plans/$PRID/events.jsonl" || fail "the events could not be written"
  s=$(loop plan list | jq -c '.[0].sharedAccount')
  [ "$s" = true ] || fail "plan list did not give the newest whole start event's sharedAccount (true): $s"
  printf 'rt","cli":"claude"}\n' >> "$ST/plans/$PRID/events.jsonl" || fail "the event could not be ended"
  s=$(loop plan list | jq -c '.[0].sharedAccount')
  [ "$s" = false ] || fail "plan list gave an older run's sharedAccount for run 4, which has none: $s"
}
# Bug it catches: the Board linked a stale round's quote of decision/d1 through the decision saved as d1 now, so it
# showed Open D-02 for D-01's review (or, gated on the planRev, no link once a mockup was saved). plan list gives the
# round the id each name held in its packet: d1 stays D-01 after d1 is saved again as D-02.
t_planlistroundids() {
  local s mf
  pr_setup
  echo '{"id": "D-01", "title": "Store"}' > "$T/$CASE/d1" && echo 'two lanes' > "$T/$CASE/d2" \
    && loop plan artifact "$PRID" decision d1 "$T/$CASE/d1" > /dev/null && loop plan artifact "$PRID" decision lanes "$T/$CASE/d2" > /dev/null \
    || fail "the decisions could not be stored"
  pr_review '{"findings": []}'
  # Issue 3223. Bug it catches: plan list gave no sha256 of each decision, or no manifest of the round, so the Board's
  # Decisions rail could not mark a decision revisit while its text is still the one the round reviewed.
  s=$(loop plan list | jq -c '.[0] | [(.decisionNames | index("d1")) as $i | .decisionShas[$i], (.round.manifest[] | select(.artifact == "decision/d1") | .sha256)]')
  jq -e 'length == 2 and (.[0] | test("^[0-9a-f]{64}$")) and .[0] == .[1]' <<<"$s" > /dev/null || fail "plan list did not give d1 the sha256 of the round's manifest: $s"
  echo '{"id": "D-02", "title": "Store again"}' > "$T/$CASE/d1" && loop plan artifact "$PRID" decision d1 "$T/$CASE/d1" > /dev/null || fail "d1 could not be saved again"
  s=$(loop plan list | jq -c '.[0].round.decisionIds')
  [ "$s" = '{"d1":"D-01"}' ] || fail "plan list did not give the round's d1 as D-01, the decision it reviewed (a text one left out): $s"
  s=$(loop plan list | jq -c '.[0] | [(.decisionNames | index("d1")) as $i | .decisionShas[$i], (.round.manifest[] | select(.artifact == "decision/d1") | .sha256)]')
  # The list gives the sha256 of d1's new text, not the round's nor none.
  jq -e --arg now "$(p_sha256 < "$T/$CASE/d1")" 'length == 2 and .[0] == $now and .[1] != $now' <<<"$s" > /dev/null || fail "plan list did not give d1 saved again the sha256 of its new text: $s"
  # Bug it catches: the round's manifest went to jq as one argument, so a manifest over 128 KiB (here 2,000 more
  # entries) made `plan list` fail.
  mf=$ST/plans/$PRID/reviews/1/packet/manifest.json
  jq -c '. + [range(2000) | {artifact: "mockup/m\(.)-\("x" * 56)", sha256: ("a" * 64)}]' "$mf" > "$T/$CASE/mf" && chmod u+w "$mf" && cat "$T/$CASE/mf" > "$mf" || fail "the large manifest could not be written"
  s=$(loop plan list | jq -c '.[0].round.manifest | length') && [ "$s" -gt 2000 ] || fail "plan list gave no round manifest of over 128 KiB: $s"
  # Bug it catches (issue 3223): + More options showed the mean of the talk's priced answers, so a run that saved no
  # answer (a mockup turn with no page) was left out. runUsd is the mean of the ledger's priced run lines alone: a
  # review seat's line and a run with no price are left out.
  printf '{"plan":"%s","run":%s,"usd":%s}\n' "$PRID" 1 0.06 "$PRID" 2 0.10 "$PRID" 3 null >> "$ST/plans/spend.jsonl" || fail "the ledger could not be written"
  s=$(loop plan list | jq -c '.[0].runUsd')
  jq -e '. != null and ((. - 0.08) | fabs) < 1e-9' <<<"$s" > /dev/null || fail "plan list gave no runUsd of 0.08 for runs of 0.06 and 0.10: $s"
}
# Bug it catches: plan list omitted mockups, kept an old digest or put the newest version first.
t_planlistmockups() {
  local m d s1 s2
  pr_setup
  d=$ST/plans/$PRID/artifacts/mockup
  m=$(loop plan list | jq -c '.[0].mockups')
  [ "$m" = '[]' ] || fail "a plan with no mockup listed some: $m"
  echo 'stepper' > "$T/$CASE/m" && loop plan artifact "$PRID" mockup stage1 "$T/$CASE/m" > /dev/null \
    && loop plan artifact "$PRID" mockup a-copy "$T/$CASE/m" > /dev/null || fail "the mockups could not be stored"
  s1=$({ sha256sum 2> /dev/null || shasum -a 256; } < "$d/stage1" | cut -d' ' -f1)
  m=$(loop plan list | jq -c '.[0].mockups')
  [ "$m" = "[{\"name\":\"stage1\",\"sha256\":\"$s1\"},{\"name\":\"a-copy\",\"sha256\":\"$s1\"}]" ] \
    || fail "plan list did not give each mockup's name and sha256 ($s1), the one written last at the end: $m"
  echo 'stepper with a pin' > "$T/$CASE/m" && loop plan artifact "$PRID" mockup stage1 "$T/$CASE/m" > /dev/null || fail "the mockup could not be changed"
  s2=$({ sha256sum 2> /dev/null || shasum -a 256; } < "$d/stage1" | cut -d' ' -f1)
  m=$(loop plan list | jq -c '.[0].mockups')
  [ "$s2" != "$s1" ] && [ "$m" = "[{\"name\":\"a-copy\",\"sha256\":\"$s1\"},{\"name\":\"stage1\",\"sha256\":\"$s2\"}]" ] \
    || fail "plan list kept the changed mockup's old sha256 ($s1, now $s2), or not at the end: $m"
}
# Bug it catches: plan list gave no review round, so the Board's Review plan (parts/plan-review.js roundOf) showed no
# seat status or finding of a review that ended; or it gave an older round than the latest; or it gave no seatsMax (or
# one that is not PRVSEATS), so the Board could arm more reviewers than `plan review` takes.
t_planlistround() {
  local r x
  pr_setup
  x=$(sed -n 's/^PRVSEATS=\([0-9][0-9]*\).*/\1/p' "$SRC/lib/planreview.sh")
  r=$(loop plan list | jq -c '.[0] | [.round, .seatsMax]')
  [ -n "$x" ] && [ "$r" = "[null,$x]" ] || fail "a plan with no review listed a round, or no seatsMax of $x: $r"
  pr_review '{"findings": []}'
  pr_review '{"findings": [{"severity": "P0", "title": "No undo"}]}'
  r=$(loop plan list | jq -c '.[0].round | [.round, .state, [.seats[] | .lens, .status], [.findings[] | .severity, .title]]')
  [ "$r" = '[2,"done",["arch","ok"],["P0","No undo"]]' ] || fail "plan list did not give the latest round, its seats and findings: $r"
}
# Bug it catches: plan list put the round into one jq argument, so a round over Linux's 128 KiB argument limit (long
# decline reasons) broke the list of every plan; or it gave no seatUsd, or one not the mean of the ledger's priced
# review seat lines of that CLI, model and effort, so the Board's estimates could not follow the seats picked.
t_planlistbig() {
  local r u f
  pr_setup
  pr_review '{"findings": [{"severity": "P0", "title": "No undo"}]}'
  pr_review '{"findings": [{"severity": "P1", "title": "No redo"}]}'
  u=$(jq -sc '[.[] | select(.review != null and .usd > 0) | .usd] | [length, add / length]' "$ST/plans/spend.jsonl")
  r=$(loop plan list | jq -c '.[0].seatUsd | map([.cli, .model, .effort, .n, .usd])')
  [ "$r" = "$(jq -c '[["codex", "gpt-6.1-sol", "low", .[0], .[1]]]' <<<"$u")" ] && jq -e '.[0] == 2' <<<"$u" > /dev/null || fail "plan list gave no seatUsd of the 2 priced seats ($u): $r"
  f=$ST/plans/$PRID/reviews/2/round.json
  printf '%*s' 200000 '' | tr ' ' x > "$T/$CASE/why" && jq -c --rawfile w "$T/$CASE/why" '.findings[0].disposition = {state: "decline", reason: $w}' "$f" > "$f.new" \
    && mv "$f.new" "$f" || fail "the round's long reason could not be written"
  r=$(loop plan list | jq -c '.[0].round.findings[0].disposition.reason | length') || true
  [ "$r" = 200000 ] || fail "plan list broke on a round over 128 KiB: $r"
}
