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
# FIFO $STUB/pr-go-<lens> it waits for a line on it first; with $STUB/pr-fail-<lens> it ends with exit 1 and an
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
[ ! -f "$STUB/pr-fail-$l" ] || { echo "the $l seat is down" >&2; exit 1; }
[ ! -f "$STUB/pr-timeout-$l" ] || { jq -cn '{type: "item.completed", item: {type: "reasoning", text: "reading"}}'; exit 124; }
t=$(cat "$STUB/pr-ans-$l" 2>/dev/null || echo '{"findings": []}')
case $c in
  claude) jq -cn --arg t "$t" '{type: "assistant", message: {content: [{type: "text", text: $t}]}}'
    jq -cn '{type: "result", is_error: false, result: "x", num_turns: 1, usage: {input_tokens: 100, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 10}}' ;;
  *) jq -cn --arg t "$t" '{type: "item.completed", item: {type: "agent_message", text: $t}}'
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
# Bug it catches: a review stopped (TERM) while the Judge ran lost the spend of its reviewers, written only after the
# Judge, so the next round checked the cap against too small a total.
t_planreviewstop() {
  local rp fd
  pr_setup
  echo '{"findings": [{"severity": "P2", "title": "a name"}]}' > "$STUB/pr-ans-arch"
  # pr-end-judge: the Judge stand-in writes a line to it as it exits, which the case reads before it ends.
  mkfifo "$STUB/pr-go-judge" "$STUB/pr-end-judge" || fail "mkfifo"
  # The review's own process, not a subshell of loop(), so the TERM reaches it.
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch \
    --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 & rp=$!
  # The open of the Judge's FIFO for write ends only when the Judge opens it to read: the Judge runs. Then the TERM;
  # the FIFO closes with no line, so the Judge ends too.
  timeout "$(loadlimit 30)" bash -c 'exec 3> "$1" && kill -TERM "$2"' _ "$STUB/pr-go-judge" "$rp" \
    || { kill -TERM "$rp"; exec {fd}<> "$STUB/pr-go-judge" && echo go >&"$fd"; wait "$rp"; exec {fd}>&-
      timeout "$(loadlimit 30)" cat "$STUB/pr-end-judge" > /dev/null; fail "the Judge did not run: $(cat "$T/$CASE/out")"; }
  wait "$rp"; [ $? = 143 ] || fail "the review was not stopped while the Judge ran: $(cat "$T/$CASE/out")"
  # Self-heals entry he00dd6ae3a46. Bug it catches: the TERM ends the review alone; the Judge stand-in, its child, reads
  # the FIFO's end and goes on to write its files, so the case ended (and its folder was cleaned) while it still wrote.
  # The case waits on the Judge's exit line (an event, not a poll) before it reads the ledger or ends.
  timeout "$(loadlimit 30)" cat "$STUB/pr-end-judge" > /dev/null || fail "the Judge stand-in did not end after the review was stopped"
  # The row keeps the seat's paid run: the stand-in's 100 input and 10 output tokens, priced above 0.
  [ "$(jq -sc 'map(select(.review == 1) | [.seat, .cli, .step.usage.input, .step.usage.output, .usd > 0])' "$ST/plans/spend.jsonl" 2>/dev/null)" = '[[1,"codex",100,10,true]]' ] \
    || fail "the reviewer's spend is not in the ledger after the stop: $(cat "$ST/plans/spend.jsonl" 2>/dev/null)"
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
# Bug it catches: a P0 that was deferred or accepted with no new review let the plan be filed; a decline with a blank
# reason was taken; or a decline with a reason was not recorded as an exception.
t_planreviewgate() {
  pr_setup
  pr_review '{"findings": [{"severity": "P0", "title": "no CSP"}, {"severity": "P2", "title": "a name"}]}'
  ! pr_gate && grep -q 'the P0 finding F1 of review round 1 is open' "$T/$CASE/gate" || fail "an open P0 did not block the gate: $(cat "$T/$CASE/gate")"
  loop plan decide "$PRID" F1 defer > /dev/null || fail "the defer failed"
  ! pr_gate && grep -q 'F1 of review round 1 is defer' "$T/$CASE/gate" || fail "a deferred P0 did not block the gate: $(cat "$T/$CASE/gate")"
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
  ! pr_gate && grep -q 'review round 1 is stale: the finding F1 was accepted' "$T/$CASE/gate" || fail "an accepted P0 with no new review let the plan through: $(cat "$T/$CASE/gate")"
  pr_review '{"findings": []}'
  pr_gate || fail "a new review with no P0 did not clear the gate: $(cat "$T/$CASE/gate")"
  # Bug it catches: a Judge that gave no verdict for a finding was taken as ok, and the finding was left unjudged.
  echo '{"findings": [{"severity": "P2", "title": "a name"}, {"severity": "P3", "title": "a word"}]}' > "$STUB/pr-ans-arch"
  echo '{"verdicts": [{"finding": "F1", "verdict": "valid"}]}' > "$STUB/pr-ans-judge"
  loop plan review "$PRID" --seat codex,gpt-6.1-sol,low,arch --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 || fail "the review failed: $(cat "$T/$CASE/out")"
  [ "$(pr_round 3 '[.seats[1] | .role, .status, .reason]')" = '["judge","failed","its answer does not end with a verdicts object of the form asked"]' ] \
    && ! pr_gate && grep -q 'seat 2 of review round 3 failed' "$T/$CASE/gate" || fail "a Judge that left out a finding was taken: $(pr_round 3 .seats) $(cat "$T/$CASE/gate")"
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
}
# Bug it catches: a change of a decision or a mockup left planRev as it was, or left the review before it fresh, so
# the plan could be filed on a review of what it no longer is.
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
    && [ "$(pr_round 1 '[.stale, .staleWhy]')" = '[true,"the mockup stage1 changed: planRev 4"]' ] && ! pr_gate \
    || fail "a changed mockup did not bump planRev and make the review stale: $(pr_round 1 .) $(cat "$T/$CASE/gate")"
  pr_review '{"findings": []}'
  pr_gate || fail "the review of planRev 4 did not pass the gate: $(cat "$T/$CASE/gate")"
  echo 'two lanes' > "$T/$CASE/d"
  loop plan artifact "$PRID" decision lanes "$T/$CASE/d" > /dev/null && [ "$(jq .planRev "$ST/plans/$PRID/plan.json")" = 5 ] \
    && [ "$(pr_round 2 .stale)" = true ] && ! pr_gate && grep -q 'the decisions or mockups changed after review round 2' "$T/$CASE/gate" \
    || fail "a new decision did not bump planRev and make the review stale: $(pr_round 2 .) $(cat "$T/$CASE/gate")"
}
# Issue 3218. Bug it catches: the review tick (plansaved()) and the gate (prvgate()) compared planRev, which each turn
# of talk raises, so one question after a review shut the filing until a new paid review; or a pick after the review
# still let the plan through, or gave another reason than a change of the decisions.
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
  ! loop plan preflight "$PRID" > "$T/$CASE/pre" 2>&1 && grep -q 'the decisions or mockups changed after review round 1' "$T/$CASE/pre" \
    || fail "the preflight did not refuse a pick after the review as a change of the decisions: $(cat "$T/$CASE/pre")"
}
# Bug it catches: plan list gave the plan's record alone, so the Board's Plan stepper (parts/ct-shell-rules.js
# planSaved) read no saved decision, mockup, review or filing and kept Decisions and each stage after it shut; or a
# stale review still read as done.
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
# Bug it catches: plan list gave no mockups, so the Board's Mockup lab (parts/plan-mockup.js versionsOf) found no
# version and never showed a saved mockup; or it kept a changed mockup's old sha256 (its pins stayed on the new text),
# or did not put the one changed last at the end (the lab shows the last).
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
