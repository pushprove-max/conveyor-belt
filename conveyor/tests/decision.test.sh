#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a build session asks the owner one decision (lib/decision.sh), waits with its slot and worktree, and
# goes on in the same session with the answer of `conveyor.sh decide <card> <option number>`.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdline, usdcard: a card's worktree and its priced step lines
. "$(dirname "${BASH_SOURCE[0]}")/helpers/bugproof.sh" # nopush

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
ASKJSON='{"question": "Which line goes in a.txt?", "options": ["one", "two", "three"]}'
askcard() { st 'select(.step == "decision") | .card' | head -n 1; }

# Bug it catches: a card that meets a choice the issue does not settle could only stop or guess, and a new session
# started from nothing. A build session that writes the decision file gets a decision line with its question and
# options, keeps its worktree and its process while it waits, and `decide <card> 2` resumes that same session (--resume
# of its id) with option 2 as its whole next message.
t_decisionask() {
  local c out
  # shellcheck disable=SC2016 # expanded by the stub, in the worktree
  asksetup 'case " $* " in *" --resume "*) cp "$STUB/brief" "$STUB/answer"; echo two >> a.txt ;; *) mkdir -p .conveyor && cp "$STUB/ask.json" .conveyor/decision.json ;; esac'
  # decide with no card gives its usage, not an unset-variable error of `set -u` (decideanswer() reads $1).
  out=$(loop decide 2>&1); [ $? = 2 ] && [[ $out == *'decide <card id>'* ]] && [[ $out != *'unbound'* ]] \
    || fail "decide with no arguments did not print its usage and exit 2: $out"
  # The build stage has no checkpoint before it: only the card's own process shows it holding its slot and worktree
  # loop: while it waits, and taking the answer that another process (decide) gives it, then going on in its build.
  watchturns; loop run --only 7 > "$T/$CASE/run.log" 2>&1 & local run=$!
  wait_until '[ -n "$(askcard)" ]' "cat '$T/$CASE/run.log'" || fail "the build session wrote the decision file and the card got no decision line"
  c=$(askcard)
  [ "$(st "select(.card == \"$c\" and .step == \"decision\") | .decision" | jq -c .)" = "$(jq -c . <<<"$ASKJSON")" ] \
    || fail "the decision line of $c does not hold the question and the options: $(st "select(.card == \"$c\" and .step == \"decision\")")"
  jq -c 'select(.step == "decision")' "$ST/cards.jsonl" > "$T/$CASE/decision.jsonl"; recok "$T/$CASE/decision.jsonl" "askowner()'s decision step"
  # The card's own process (the pid of its worktree line, not the loop's) is alive, holds no mark that takes it off the
  # cap (<worktree>.nocap, capmark()), and the loop still counts it against the cap turns after it asked.
  local pid; pid=$(st "select(.card == \"$c\" and .step == \"worktree\") | .pid")
  [ -d "$T/$CASE/cards/$c" ] && [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && [ ! -e "$T/$CASE/cards/$c.nocap" ] \
    || fail "card $c gave up its worktree, its process (${pid:-no pid}) or its slot while it waits for the decision"
  turns 2; [ "$(loop health | jq -r .building)" = 1 ] \
    || fail "the loop does not count card $c against the cap while it waits for the decision: $(loop health | jq -c '{building, waitingCount}')"
  # The belt shows the card in step decision (rows.jq), which `foreman status` names "waits for your decision"
  # (status-decision.test.sh).
  [ "$(loop snapshot --fresh | jq -r --arg c "$c" '.belt[] | select(.card == $c) | .step')" = decision ] \
    || fail "the snapshot's belt does not show card $c in step decision: $(loop snapshot --fresh | jq -c '.belt')"
  local n
  for n in 4 0 x; do
    if out=$(loop decide "$c" "$n" 2>&1); then fail "decide $c $n, of a decision of 3 options, was accepted: $out"; fi
    [[ $out == *"1 to 3"* ]] && [ -s "$T/$CASE/cards/$c/.conveyor/decision.json" ] || fail "decide $c $n did not name the options 1 to 3, or ended the wait: $out"
  done
  out=$(loop decide "$c" 2 2>&1) || fail "decide $c 2 failed: $out"
  wait "$run" || fail "the loop run with card $c failed after its answer: $(cat "$T/$CASE/run.log")"
  [ "$(grep -c . "$STUB/sessions")" -ge 2 ] && sed -n 2p "$STUB/sessions" | grep -q -- '--resume b1-2' \
    || fail "decide $c 2 did not resume the build session b1-2: $(cat "$STUB/sessions")"
  [ "$(head -n 1 "$STUB/answer")" = "# The owner's decision" ] && grep -qx 'The owner chose option 2: two' "$STUB/answer" \
    && [ "$(wc -l < "$STUB/answer")" -le 4 ] \
    || fail "the resumed session's next message is not option 2 alone: $(cat "$STUB/answer")"
  # The build line prices both sessions: the one that asked is its first try.
  [ "$(st "select(.card == \"$c\" and .step == \"build\") | .firstTry.reason")" = 'it asked the owner a decision' ] \
    || fail "card $c's build line does not hold the session that asked as its first try: $(st "select(.card == \"$c\" and .step == \"build\")")"
}

# Bug it catches: a card that waits for the owner's decision could not be stopped, as its process waits with no time
# limit. `conveyor.sh shut <card>` ends it as it ends any open card: closed by the owner, its process gone. And the
# work the shut card keeps (block(), lib/push.sh) held the decision file as a change of its own.
t_decisionshut() {
  local c out
  # shellcheck disable=SC2016 # expanded by the stub, in the worktree
  asksetup 'mkdir -p .conveyor && cp "$STUB/ask.json" .conveyor/decision.json'
  # loop: the shut ends the card's own process, which waits in the loop's run for the answer.
  loop run --only 7 > "$T/$CASE/run.log" 2>&1 & local run=$!
  wait_until '[ -n "$(askcard)" ]' "cat '$T/$CASE/run.log'" || fail "the build session wrote the decision file and the card got no decision line"
  c=$(askcard); out=$(loop shut "$c" 2>&1) || fail "shut $c of a card that waits for its decision failed: $out"
  wait "$run"
  [ "$(st "select(.card == \"$c\" and .step == \"closed\") | .reason")" = 'shut by the owner' ] \
    || fail "shut $c did not close the card that waits for its decision as the owner's stop: $(st "select(.card == \"$c\") | .step + \" \" + .reason"): $out"
  # The session changed no file but the decision file: the card keeps no patch.
  [ ! -e "$ST/kept/$c/$c.patch" ] || fail "shut $c kept the decision file as the card's work: $(cat "$ST/kept/$c/$c.patch")"
}

# Bug it catches: the build session that a failed bug proof sends the card back to (cardbuild(), lib/card.sh) lost its
# request: session() removed the decision file, as that build did not run through buildsession(). Main holds src/w.sh
# and src/k.test.sh, which the issue names and which fails on w.sh's old word. The first build changes a.txt alone, so
# the proof fails and sends the card back to build; that second session asks, and the card waits on its decision.
t_decisionretry() {
  local c
  # shellcheck disable=SC2016 # expanded by the stub, in the worktree
  asksetup 'if [ "$(wc -l < "$STUB/sessions")" = 1 ]; then echo two >> a.txt; else mkdir -p .conveyor && cp "$STUB/ask.json" .conveyor/decision.json; fi' \
    "[$(issue 7 2026-01-01 bug | jq -c '.body = "body\n\n## Done when\nsrc/k.test.sh fails on main and passes with the fix."')]"
  nopush; mkdir "$R/src"; printf '#!/usr/bin/env bash\n# an old word\n' > "$R/src/w.sh"; echo '! grep -q old src/w.sh' > "$R/src/k.test.sh"
  git -C "$R" add src && git -C "$R" commit -qm 'a comment and its test' && git -C "$R" push -q origin main || fail "main's files"
  echo 'bash src/k.test.sh' > "$STUB/mainrun-cmd"
  # loop: only the card's own run takes it through the failed proof to the build that it sends the card back to.
  loop run --only 7 > "$T/$CASE/run.log" 2>&1 & local run=$!
  wait_until "[ -n \"\$(askcard)\" ] || ! kill -0 $run 2>/dev/null" "cat '$T/$CASE/run.log'" || fail "the loop run neither asked nor ended"
  c=$(askcard)
  [ -n "$c" ] && [ "$(grep -c . "$STUB/sessions")" = 2 ] \
    || { wait "$run"; fail "the second build session, after the failed proof, wrote the decision file and the card got no decision line: $(st 'select(.issue == 7) | .step + " " + .reason')"; }
  loop shut "$c" > /dev/null 2>&1 || fail "shut $c failed"
  wait "$run"
}

# Bug it catches: a card picked after the kept snapshot was built, and that asked before the next build, showed as
# building: the snapshot adds it to its belt from its records (fromRecords), which read no decision line. #1 waits on
# its decision; #2 was answered (a build start line after its decision line) and builds again. The kept snapshot is
# read with its lock held, so no build replaces it.
t_decisionsnap() {
  local s t lk now
  setup "$(jq -cs . <(issue 1 2026-11-01) <(issue 2 2026-11-01))"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20)); now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
  jq -cn --arg t "$now" '({issue: 1, card: "c20261117T100000-r-1", step: "picked"}, {issue: 1, card: "c20261117T100000-r-1", step: "start", of: "build"},
      {issue: 1, card: "c20261117T100000-r-1", step: "decision"}, {issue: 2, card: "c20261117T100000-r-2", step: "picked"},
      {issue: 2, card: "c20261117T100000-r-2", step: "decision"}, {issue: 2, card: "c20261117T100000-r-2", step: "start", of: "build"})
    | {card} + . + {time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "r", title: "t"}' >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  s=$(loop snapshot | jq -c '[.belt[] | select(.fromRecords) | [.issue, .step]] | sort')
  exec {lk}>&-
  [ "$s" = '[[1,"decision"],[2,"build"]]' ] \
    || fail "the steps of the cards the kept snapshot adds to its belt: #1 that waits on its decision, #2 answered: $s"
}

# Bug it catches (#2541): health listed no card that waits on its decision, so the Foreman's turn-end check, which
# reads health (foreman/lib.sh blocked_now), never named one. #1 waits on its decision; #2 was answered (a build start
# line after its decision line); #3 was shut while it waited. health's asks lists #1 alone, with its question and the
# time it asked.
t_decisionhealth() {
  local h
  setup "$(jq -cs . <(issue 1 2026-11-01) <(issue 2 2026-11-01) <(issue 3 2026-11-01))"
  jq -cn --argjson q "$ASKJSON" '({issue: 1, card: "c20261117T100000-r-1", step: "decision", decision: $q, time: "2026-11-17T10:01:00Z"},
      {issue: 2, card: "c20261117T100000-r-2", step: "decision", decision: $q}, {issue: 2, card: "c20261117T100000-r-2", step: "start", of: "build"},
      {issue: 3, card: "c20261117T100000-r-3", step: "decision", decision: $q}, {issue: 3, card: "c20261117T100000-r-3", step: "closed", reason: "shut by the owner"})
    | {card} + {time: "2026-11-17T10:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "r", title: "t"} + .' >> "$ST/cards.jsonl"
  h=$(loop health | jq -c .asks)
  [ "$h" = '[{"card":"c20261117T100000-r-1","issue":1,"question":"Which line goes in a.txt?","since":"2026-11-17T10:01:00Z"}]' ] \
    || fail "health's asks of #1 waiting on its decision, #2 answered and #3 shut while it waited: $h"
}

# Bug it catches: a session could ask without end, holding its slot. Each answer resumes the session, which asks
# again: the first two are asked, and the third request blocks the card with the reason "asked more than 2 decisions".
t_decisionthird() {
  local c i
  # shellcheck disable=SC2016 # expanded by the stub, in the worktree
  asksetup 'mkdir -p .conveyor && cp "$STUB/ask.json" .conveyor/decision.json'
  # loop: the requests are the answers of one card's process to the owner's decide calls, in order.
  loop run --only 7 > "$T/$CASE/run.log" 2>&1 & local run=$!
  for i in 1 2; do
    wait_until "[ \"\$(st 'select(.step == \"decision\") | .card' | grep -c .)\" = $i ]" "cat '$T/$CASE/run.log'" \
      || fail "the build session's request $i got no decision line of its own"
    c=$(askcard); loop decide "$c" "$i" > /dev/null 2>&1 || fail "decide $c $i failed"
  done
  wait "$run"
  [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .reason")" = 'build: asked more than 2 decisions' ] \
    || fail "card $c was not blocked for its third request: $(st "select(.card == \"$c\") | .step + \" \" + .reason")"
  [ "$(st 'select(.step == "decision") | .card' | grep -c .)" = 2 ] || fail "the third request got a decision line of its own"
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
  # shellcheck disable=SC2034 # read by the commands fx_in runs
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

# Bug it catches: decide made <worktree>.decided and wrote the number into it after, so a card that looked between the
# two read an empty answer and blocked while decide said it went on. decide is held just before the answer takes its
# name (its ln): the card's answer file is not there yet, and once decide goes on the card goes on with option 1.
t_decisionanswer() {
  local c=c20260101T000000-belt-7 b=$T/$CASE/bin d seen
  setup '[]'; echo 'echo two >> a.txt' > "$STUB/build"; usdcard 7 "$c"
  mkdir -p "$b" && mkfifo "$T/$CASE/go" \
    && printf '#!/usr/bin/env bash\n: > %q; read -r -t 100 _ < %q; exec %q "$@"\n' "$T/$CASE/at" "$T/$CASE/go" "$(command -v ln)" > "$b/ln" \
    && chmod +x "$b/ln" || fail "the ln that holds decide could not be written"
  askstart "$c"
  PATH=$b:$PATH loop decide "$c" 1 > "$T/$CASE/decide.out" 2>&1 & d=$!
  wait_until "[ -e '$T/$CASE/at' ] || ! kill -0 $d 2>/dev/null" "cat '$T/$CASE/decide.out'" || fail "decide neither linked its answer nor ended"
  [ -e "$T/$CASE/at" ] || { wait "$ASKPID"; fail "decide $c 1 wrote its answer in place, not by a link: $(cat "$T/$CASE/decide.out")"; }
  seen=absent; [ ! -e "$CARDS/$c.decided" ] || seen="there, holding '$(cat "$CARDS/$c.decided")'"
  echo go > "$T/$CASE/go"; wait "$d" || fail "decide $c 1 failed: $(cat "$T/$CASE/decide.out")"
  [ "$seen" = absent ] || fail "the answer file of $c was $seen before decide gave it its whole answer"
  wait "$ASKPID"
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "the card did not go on with the answer decide gave: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: another card's build session ran `conveyor.sh decide` on a waiting card (its process carries
# CONVEYOR_CARDRUN) and answered it, so the card could close as won't fix on an answer no one gave. decide refuses it,
# leaves no answer file, and the owner's answer after it still goes through.
t_decisioncardrun() {
  local c=c20260101T000000-belt-7 out rc
  setup '[]'; usdcard 7 "$c"
  askstart "$c"
  out=$(CONVEYOR_CARDRUN=c20260101T000000-belt-8 loop decide "$c" 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [ ! -e "$CARDS/$c.decided" ] && [[ $out == *"a card answers no decision"* ]] \
    || { loop decide "$c" 1 > /dev/null 2>&1; wait "$ASKPID"; fail "decide $c 1 from card c20260101T000000-belt-8's process was not refused (exit $rc): $out"; }
  loop decide "$c" 1 > /dev/null 2>&1 || fail "the owner's decide $c 1 after the refused one failed"
  wait "$ASKPID"
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "the card did not go on with the owner's answer: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a Board button of a question the card no longer asks answered the card's next question with its
# number, and one of a card that waits on no decision fell through to carddecide(), which keeps the number as a blocked
# card's decision. While c7 waits, its records name a second question (asked at Q2): decide --asked with the time of
# the first is refused and leaves no answer; with Q2's time c7 goes on; once it went on, the same call is refused by
# decide itself, never by carddecide().
t_decisionasked() {
  local c=c20260101T000000-belt-7 at out q2=2099-01-01T00:00:00Z
  setup '[]'; echo 'echo two >> a.txt' > "$STUB/build"; usdcard 7 "$c"
  askstart "$c"
  at=$(st "select(.card == \"$c\" and .step == \"decision\") | .time")
  jq -cn --arg c "$c" --arg t "$q2" '{card: $c, issue: 7, step: "decision", time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: "", result: "ok",
    decision: {question: "Which line goes in b.txt?", options: ["one", "two"]}}' >> "$ST/cards.jsonl"
  if out=$(loop decide "$c" 1 --asked "$at" 2>&1); then fail "decide $c 1 --asked $at was taken though c7 asks the question of $q2 now: $out"; fi
  [[ $out == *"waits on no decision asked at $at now"* ]] && [ ! -e "$CARDS/$c.decided" ] \
    || fail "decide $c 1 --asked $at (a question c7 no longer asks) did not refuse with no answer kept: $out"
  loop decide "$c" 1 --asked "$q2" > "$T/$CASE/decide.out" 2>&1 || fail "decide $c 1 --asked $q2 (the question c7 asks) failed: $(cat "$T/$CASE/decide.out")"
  wait "$ASKPID"
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "the card did not go on with the answer: $(cat "$T/$CASE/run.out")"
  if out=$(loop decide "$c" 2 --asked "$q2" 2>&1); then fail "decide $c 2 --asked $q2 was taken after c7 went on: $out"; fi
  [[ $out == *"waits on no decision asked at $q2 now"* ]] && [[ $out != *'a decision is kept only'* ]] \
    || fail "decide $c 2 --asked $q2, after c7 went on, was not refused by decide itself (it reached carddecide()): $out"
}

# Bug it catches: the answer resumed a card past its dollar limit, as the session that asked was on no line yet. With
# cardusd 5, $4 on the card's lines and $2 in the asking session, the resumed session does not start, the card blocks
# at $6, and its blocked line keeps the asking session, so the card and its issue are charged for it.
t_decisionusd() {
  setup '[]'; echo "echo ran >> '$STUB/ran'" > "$STUB/build"
  loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  usdcard 7 c20260101T000000-belt-7; usdline c20260101T000000-belt-7 7 build 4
  askdirect c20260101T000000-belt-7
  [ "$(st 'select(.card == "c20260101T000000-belt-7" and .step == "blocked") | .reason')" = 'build: stopped at the dollar limit of the card: it spent $6 of $5' ] && [ ! -e "$STUB/ran" ] \
    || fail "an answer past the card's dollar limit (with the asking session's \$2) started the session, or did not block on the limit: $(cat "$T/$CASE/run.out") $(st 'select(.step == "blocked") | .reason')"
  [ "$(st 'select(.card == "c20260101T000000-belt-7" and .step == "blocked") | .spent.usage.output')" = 100000 ] \
    || fail "the blocked line does not keep the asking session's cost: $(st 'select(.step == "blocked") | .spent')"
}

# Bug it catches (#2212): the answer starts the build step again (began()), and a card that takes a newer Conveyor
# commit there has switchcode() say so on stdout, which was inside askowner()'s output: the build session's fields
# were that line and the JSON, dwfields() could not read them, and the build line had no tokens, model or usd ("1 step
# not priced"). loop.json names commit new2 for the card's process; dwchecked() writes the build line from askowner()'s
# output, as checked() does after cardbuild().
t_decisionswitch() {
  local c=c20260101T000000-belt-7 l
  setup '[]'; echo 'echo two >> a.txt' > "$STUB/build"; usdcard 7 "$c"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  askdirect "$c" 'RAN=old1; jq -cn --argjson p "$$" '\''{pid: $p, commit: "new2"}'\'' > "$SAYS" || exit 1' \
    'dwchecked "$ASKC" 7 "$w" "$(issue 7 2026-01-01)" prompt build "$t"
    jq -cs --arg c "$ASKC" '\''map(select(.card == $c and .step == "build"))'\'' "$STATE" | stepswork > "$STUB/work"'
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "askowner() failed: $(cat "$T/$CASE/run.out")"
  ! grep -q 'could not be put on its build line' "$T/$CASE/run.out" || fail "the build session's fields were not put on the build line: $(cat "$T/$CASE/run.out")"
  # 100000 tokens of the asking session (askstart()) and 35 of the resumed one (the stub's usage: 10 in, 20 written, 5 out).
  l=$(st "select(.card == \"$c\" and .step == \"build\")" | jq -c .)
  jq -e '.tokens.claude == 100035 and .model == "claude-opus-5-5" and .firstTry.reason == "it asked the owner a decision"' <<<"$l" >/dev/null \
    || fail "card $c's build line does not hold both sessions' tokens (100035), the model and the asking session as its first try: $l"
  jq -e '.unpriced == 0 and .usd > 2' "$STUB/work" >/dev/null \
    || fail "card $c's build line is not priced at more than the asking session's \$2: $(cat "$STUB/work") $l"
  # The case met the commit switch it is about: what switchcode() says is in the log.
  grep -q 'Conveyor took commit new2' "$T/$CASE/run.out" || fail "the card did not meet commit new2 as the answer began its build: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#2729): the answer began the build step again in askowner()'s $(...), so switchcode() took the loop's
# newer commit there alone and removed the copy of the old commit that the card's own process still ran from (CODE):
# the card's next Python call, the reviewer's seat lookup, failed with "No module named 'pylib'". The card's copy of
# old1 is cardload()'s, in the card's shell, so its .code.pid names that shell as a card's run makes it. The new commit
# is $R's HEAD; the copies (codeuse: the old one a link to this engine) and the engine-file diff (noengine) are
# stand-ins, so the switch reaches its removal of old copies. Bug it catches too: a subshell that took no commit at all
# started the answer's build on the old rules (a commit that changes the card rules alone, t_switchlight). The answer
# takes the commit; the card's next step, begun in its own shell, takes it again and removes the old copy.
t_decisionswitchsub() {
  local c=c20260101T000000-belt-7 p
  setup '[]'; echo 'echo two >> a.txt' > "$STUB/build"; usdcard 7 "$c"; p=$(git -C "$R" rev-parse HEAD)
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  askdirect "$c" 'OWN="" RAN=old1 issue='"'$(issue 7 2026-01-01)'"' vrule=""
    noengine() { return 1; }; codeuse() { if [ "$2" = cardcache ]; then ln -s "$HERE" "$4/conveyor"; else mkdir -p "$6/conveyor"; fi && : > "${5}"; }
    cardload old1 "$ASKC" && [ "$CODE" = "$CARDS/$ASKC.code/old1/conveyor" ] || exit 1
    jq -cn --argjson p "$$" --arg c "$(git -C "$R" rev-parse HEAD)" --arg d "$R" '\''{pid: $p, commit: $c, checkout: $d}'\'' > "$SAYS" || exit 1' \
    '[ -d "$CODE/pylib" ] && echo "copy kept"; CONVEYOR_STDB_DIRECT=1 SEAT_K=x seat reviewer > /dev/null && echo "seat ok"
    began "$ASKC" 7 review && echo "ran $RAN"; [ -e "$CARDS/$ASKC.code/old1" ] || echo "old copy gone"'
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "askowner() failed: $(cat "$T/$CASE/run.out")"
  grep -qxF 'copy kept' "$T/$CASE/run.out" && grep -qxF 'seat ok' "$T/$CASE/run.out" && ! grep -q 'pylib' "$T/$CASE/run.out" \
    || fail "the answer's build start in askowner()'s subshell removed the card's code copy, or the seat lookup after it failed: $(cat "$T/$CASE/run.out")"
  grep -qF "Conveyor took commit $p; the card goes on with the new code from its build step" "$T/$CASE/run.out" \
    || fail "the answer's build did not take commit $p: $(cat "$T/$CASE/run.out")"
  grep -qF "Conveyor took commit $p; the card goes on with the new code from its review step" "$T/$CASE/run.out" \
    && grep -qxF "ran $p" "$T/$CASE/run.out" && grep -qxF 'old copy gone' "$T/$CASE/run.out" \
    || fail "the card's own shell did not take commit $p at its review step and remove its copy of old1: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the answer resumed the session on the builder's seat of the time of the answer, so a seat moved to
# another model while the card waited started that session on it. And the belt still showed the card waiting once
# the answer came, as no line marked its build again. The resume runs on claude-opus-5-5 though the seat is m now,
# and a build start line follows the decision line.
t_decisionseat() {
  setup '[]'; echo 'echo two >> a.txt' > "$STUB/build"
  usdcard 7 c20260101T000000-belt-7; loop control model claude m high >/dev/null || fail "control model claude m high was refused"
  askdirect c20260101T000000-belt-7
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "askowner() failed: $(cat "$T/$CASE/run.out")"
  grep -- '--resume b1-2' "$STUB/sessions" | grep -q -- '--model claude-opus-5-5 --effort medium' \
    || fail "the answer did not resume b1-2 on the model it asked from (claude-opus-5-5, medium): $(cat "$STUB/sessions")"
  [ "$(st 'select(.card == "c20260101T000000-belt-7") | .step + (.of // "" | if . == "" then "" else " " + . end)' | tail -n 2 | tr '\n' ,)" = 'decision,start build,' ] \
    || fail "the answer did not mark the card's build again after its decision line: $(st 'select(.card == "c20260101T000000-belt-7") | .step' | tr '\n' ,)"
}

# D1 of #2728. Bug it catches: after the owner answered a card blocked on its build's question (here in the issue
# body) and gave it back with `retry`, the new card's build resumed the old card's Claude session (--resume b1-2), a
# session of another worktree, so it made no change and stopped, and the answer never reached a build. The new
# card's first build session starts fresh (no --resume) in a worktree of its own, with the answer in its brief.
t_decisionretrynew() {
  local c1 c2 at
  # shellcheck disable=SC2016 # expanded by the stub, in the worktree: the first session (b1-2) changes nothing and
  # asks the owner; the second, the retried card's, keeps its brief and worktree and makes the change (session c3-4).
  asksetup 'n=$(wc -l < "$STUB/sessions"); if [ "$n" = 1 ]; then jq -cn '"'"'{type: "system", subtype: "init", session_id: "b1-2"}, {type: "result", is_error: false, session_id: "b1-2", num_turns: 1, result: "Changed nothing.\nNEEDS-OWNER: one or two in a.txt", usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}'"'"' > "$STUB/claude-usage"
    elif [ "$n" = 2 ]; then cp "$STUB/brief" "$STUB/brief.2"; echo "$PWD" > "$STUB/wt.2"; echo two >> a.txt; jq -cn '"'"'{type: "system", subtype: "init", session_id: "c3-4"}, {type: "result", is_error: false, session_id: "c3-4", num_turns: 1, result: "Added two.", usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}'"'"' > "$STUB/claude-usage"; fi'
  # loop: the block comes from the card's real build and block steps, and the old card's .claudelast from its session.
  loop run --only 7 > "$T/$CASE/run1.log" 2>&1
  c1=$(st 'select(.issue == 7 and .step == "blocked") | .card' | head -n 1)
  [ -n "$c1" ] && [[ $(st "select(.card == \"$c1\" and .step == \"blocked\") | .reason") == *"waits for the owner's decision: one or two in a.txt" ]] \
    || fail "#7's build (reply NEEDS-OWNER: one or two in a.txt) did not block on the owner's question: $(st 'select(.issue == 7) | .step + " " + .reason')"
  # The owner's answer, an edit of the issue's body a second after the block, as `retry` reads it (ownerdecided()).
  at=$(st "select(.card == \"$c1\" and .step == \"blocked\") | .time | fromdate + 1 | todate")
  jq -c --arg at "$at" 'map(if .number == 7 then .edits = [{by: "o", at: .createdAt, text: .body}, {by: "o", at: $at, text: (.body + "\n\nOwner decision: option two.")}]
    | .body += "\n\nOwner decision: option two." else . end)' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json" \
    || fail "the owner's answer on #7 could not be put in the gh stub"
  loop retry 7 > "$T/$CASE/retry.log" 2>&1 || fail "retry 7 after the owner's answer in the body failed: $(cat "$T/$CASE/retry.log")"
  # It runs with the ASKRESUME and ASKSEAT of the old card's session, as a process the answered session started had
  # them (askowner() exported them to it): the engine must take neither from its environment.
  # loop: the retried card's own pick, worktree and brief make the build session this case reads.
  ASKRESUME=b1-2 ASKSEAT='{"model":"m-old","agent":"claude","effort":"low"}' loop run --only 7 > "$T/$CASE/run2.log" 2>&1
  c2=$(st "select(.issue == 7 and .step == \"picked\" and .card != \"$c1\") | .card" | head -n 1)
  [ -n "$c2" ] && [ -s "$STUB/brief.2" ] || fail "retry 7 gave no new card a build session: $(st 'select(.issue == 7) | .card + " " + .step + " " + .reason'); $(cat "$T/$CASE/run2.log")"
  ! sed -n 2p "$STUB/sessions" | grep -q -- '--resume\|m-old' || fail "the retried card $c2's build resumed a session, or ran on the old card's seat, instead of starting fresh: $(sed -n 2p "$STUB/sessions")"
  ! grep -q -- '--resume b1-2' "$STUB/sessions" || fail "a session after the retry resumed the old card $c1's session b1-2: $(cat "$STUB/sessions")"
  [ "$(cat "$STUB/wt.2")" = "$T/$CASE/cards/$c2" ] || fail "the retried card's build ran in $(cat "$STUB/wt.2"), not in its own worktree cards/$c2"
  grep -qF 'Owner decision: option two.' "$STUB/brief.2" || fail "the retried card $c2's build brief does not hold the owner's answer: $(head -c 2000 "$STUB/brief.2")"
}

# D1 of #2728. Bug it catches: askowner() gave the resumed session its id as ASKRESUME=<id> before the call, which
# bash exports, so each process that session started (an engine command among them) held the old card's session id.
# The answer still resumes b1-2, and the claude process it runs holds no ASKRESUME or ASKSEAT.
t_decisionnoexport() {
  setup "[$(issue 7 2026-01-01)]"
  echo 'echo "${ASKRESUME-unset} ${ASKSEAT-unset}" > "$STUB/askenv"; echo two >> a.txt' > "$STUB/build"
  usdcard 7 c20260101T000000-belt-7; askdirect c20260101T000000-belt-7
  grep -q '^ask: 0$' "$T/$CASE/run.out" && grep -q -- '--resume b1-2' "$STUB/sessions" \
    || fail "the answer did not resume b1-2: $(cat "$STUB/sessions" "$T/$CASE/run.out")"
  [ "$(cat "$STUB/askenv")" = 'unset unset' ] || fail "the resumed session's claude process holds ASKRESUME and ASKSEAT (want 'unset unset'): $(cat "$STUB/askenv")"
}

# Bug it catches: a fix (or rebase) session that wrote the decision file left it in the change, or made the card wait.
# Only the build session that cardbuild() runs with ASKOK keeps the file for askowner(); session() removes any other's.
t_decisionfix() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/cards"
  echo 'mkdir -p .conveyor && echo "{\"question\": \"q\", \"options\": [\"a\", \"b\"]}" > .conveyor/decision.json' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    session "$w" "the fix brief" fix fix > /dev/null || exit 4
    [ ! -e "$w/$ASKFILE" ] || exit 5
    ASKOK=1 session "$w" "the build brief" > /dev/null || exit 6
    [ -s "$w/$ASKFILE" ] || exit 7'
  [ "$RC" = 0 ] || fail "a fix session's decision file was kept (exit 5), or a build session's was not (exit 7): exit $RC: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a decision file of another shape was asked as it read, or blocked with no word of why. askread()
# takes one object of a question and 2 to 4 options alone, each a text that is not blank nor over its limit.
t_decisionread() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/cards/c7/.conveyor"
  # 498: one over ASKOMAX, the ledger's 500 less the "4. " of an option's number there (askcards(), lib/needsask.sh),
  # so an option askread() takes is never cut in the ledger; 497 ($l[1:]) is taken.
  local long; long=$(printf 'x%.0s' $(seq 498))
  jq -cn --arg l "$long" '
    {q: "Which?", o: ["a", "b"], ok: true}, {q: "Which?", o: ["a", "b", "c", "d"], ok: true}, {q: "Which?", o: ["a", $l[1:]], ok: true},
    {q: "Which?", o: ["a"], ok: false}, {q: "Which?", o: ["a", "b", "c", "d", "e"], ok: false}, {q: "Which?", o: [], ok: false},
    {q: " ", o: ["a", "b"], ok: false}, {q: "Which?", o: ["a", " "], ok: false}, {q: "Which?", o: ["a", 2], ok: false},
    {q: "Which?", o: ["a", $l], ok: false}, {q: 7, o: ["a", "b"], ok: false}' > "$T/$CASE/shapes"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'w=$CONVEYOR_CARDS/c7; f=$w/$ASKFILE
    while read -r s; do jq -c "{question: .q, options: .o}" <<<"$s" > "$f"
      if askread "$w" > "$T/$CASE/got"; then r=true; else r=false; fi; echo "$r $s"
    done < "$T/$CASE/shapes"
    for x in "" "not json" "{\"question\": \"q\", \"options\": [\"a\", \"b\"]} {\"question\": \"q\", \"options\": [\"a\", \"b\"]}" \
        "{\"question\": \"q\", \"options\": [\"a\", \"b\"], \"more\": 1}" "[\"q\", \"a\", \"b\"]"; do
      printf "%s" "$x" > "$f"; if askread "$w" > "$T/$CASE/got"; then echo "true odd $x"; else echo "false odd $x $(cat "$T/$CASE/got")"; fi
    done
    rm -f "$f"; askread "$w" > /dev/null && echo "true odd missing"; :'
  [ "$RC" = 0 ] || fail "askread could not be run: $(cat "$T/$CASE/run.out")"
  local l
  while IFS= read -r l; do
    case $l in
      'true odd'*) fail "askread took a decision file it does not understand: $l" ;;
      'false odd'*) [[ $l == *"is not one JSON object of a question"* ]] || fail "askread refused a file without saying why: $l" ;;
      true*|false*) [ "${l%% *}" = "$(jq -r .ok <<<"${l#* }")" ] || fail "askread answered ${l%% *} for $(jq -c '{q, o: (.o | map(tostring | .[0:8]))}' <<<"${l#* }")" ;;
    esac
  done < "$T/$CASE/run.out"
  [ "$(grep -c '^false odd' "$T/$CASE/run.out")" = 5 ] && [ "$(grep -c '^true {' "$T/$CASE/run.out")" = 3 ] \
    || fail "askread did not read each shape: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the snapshot gave no card's question or options, so the Board's Needs you could not show a waiting
# card's decision; and the belt kept the answered card in step decision until its build line, as the build start line
# the answer writes is a mark (rows.jq). needsYou.asks holds the asking card c7 with its question and options; once a
# build start line follows its decision line, the kept snapshot read at once (recordsNow's lines) and the next build
# both leave it out, and the belt shows c7 in its build.
t_decisionasks() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$ST"
  local c=c20260101T000000-belt-7 out now lk
  # shellcheck disable=SC2016 # jq's own variables
  jq -cn --arg c "$c" --argjson q "$ASKJSON" '{card: $c, issue: 7, tokens: {claude: 0, codex: 0}, sha: "", reason: "", result: "ok"}
    | (. + {step: "picked", time: "2026-01-01T00:00:00Z", title: "Add a line"}), (. + {step: "decision", time: "2026-01-01T00:01:00Z", decision: $q})' > "$ST/cards.jsonl"
  out=$(loop snapshot --fresh) || fail "the snapshot exited non-zero"
  jq -e --arg c "$c" --argjson q "$ASKJSON" '.needsYou.asks == [{card: $c, issue: 7, name: null, title: "Add a line", question: $q.question, options: $q.options, since: "2026-01-01T00:01:00Z"}]
    and ([.belt[] | select(.card == $c) | .step] == ["decision"])' <<<"$out" > /dev/null \
    || fail "the snapshot does not give c7's question and options in needsYou.asks: $(jq -c '{asks: .needsYou.asks, belt: [.belt[] | {card, step}]}' <<<"$out")"
  now=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)
  jq -cn --arg c "$c" --arg t "$now" '{card: $c, issue: 7, step: "start", of: "build", time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: "", result: "ok"}' >> "$ST/cards.jsonl"
  # The kept lock is held while it reads, so no writer replaces the kept snapshot under it: the reader gives the kept one.
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(loop snapshot) || fail "the reader exited non-zero"
  exec {lk}>&-
  jq -e --arg c "$c" '.recordsNewer == true and .recordsNow.lines == [$c] and .needsYou.asks == []' <<<"$out" > /dev/null \
    || fail "the kept snapshot read after the answer still lists c7 as asking: $(jq -c '{recordsNewer, lines: .recordsNow.lines, asks: .needsYou.asks}' <<<"$out")"
  out=$(loop snapshot --fresh) || fail "the snapshot after the answer exited non-zero"
  jq -e --arg c "$c" '.needsYou.asks == [] and ([.belt[] | select(.card == $c) | .step] == ["build"])' <<<"$out" > /dev/null \
    || fail "the build after the answer lists c7 as asking, or not in its build: $(jq -c '{asks: .needsYou.asks, belt: [.belt[] | {card, step}]}' <<<"$out")"
  # Bug it catches too: the kept snapshot kept c7's first question when its last line since is its next decision, so
  # a button on the Board answered the next question with the first one's number. A second and a third question each
  # follow: the build gives the second, and the kept snapshot read after the third leaves the second out.
  jq -cn --arg c "$c" --arg t "$now" '{card: $c, issue: 7, step: "decision", time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: "", result: "ok"}
    | (. + {decision: {question: "Second?", options: ["a", "b"]}}), (. + {decision: {question: "Third?", options: ["c", "d"]}})' > "$T/$CASE/next"
  head -n 1 "$T/$CASE/next" >> "$ST/cards.jsonl"
  out=$(loop snapshot --fresh) || fail "the snapshot after the second question exited non-zero"
  jq -e '[.needsYou.asks[].question] == ["Second?"]' <<<"$out" > /dev/null || fail "the build does not give c7's second question: $(jq -c .needsYou.asks <<<"$out")"
  tail -n 1 "$T/$CASE/next" >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(loop snapshot) || fail "the reader exited non-zero"
  exec {lk}>&-
  jq -e '.recordsNewer == true and .needsYou.asks == []' <<<"$out" > /dev/null \
    || fail "the kept snapshot read after the third question still shows the second: $(jq -c '{recordsNewer, asks: .needsYou.asks}' <<<"$out")"
}

# Issue 2165. Bug it catches: a Codex build's <worktree>.claudelast (its thread, agent codex) was taken for the Claude
# session that asked, and the answer would resume that thread with claude --resume. askowner() refuses it at once, with
# no decision line, as it refuses any session that is not a Claude build.
t_decisioncodex() {
  local c=c20260101T000000-belt-7
  setup '[]'; usdcard 7 "$c"
  mkdir -p "$CARDS/$c/.conveyor" && printf '%s\n' "$ASKJSON" > "$CARDS/$c/.conveyor/decision.json" \
    && jq -cn '{id: "th-1", agent: "codex", end: 0, ctx: 1, model: "cx-1", account: "", step: "build"}' > "$CARDS/$c.claudelast" \
    || fail "the asking session's files could not be written"
  fx_in 'cd "$R" || exit 1; askowner '"$c"' 7 "$CARDS/'"$c"'" "{\"model\":\"cx-1\",\"sec\":1}"; echo "ask: $?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'ask: 1' ] && grep -qF 'only a Claude build session can ask' "$T/$CASE/run.out" \
    && [ -z "$(st 'select(.step == "decision") | .card')" ] || fail "askowner() on a Codex build's record did not refuse it: $(cat "$T/$CASE/run.out")"
}

# Issue 2725. Bug it catches: a Claude build whose output names its session id and model but no usage on its last
# answer (it ended on its question) got no .claudelast from claudelast(), so askowner() blocked it with "only a Claude
# build session can ask" and the owner never saw the question. The card's build session (buildsession(), as
# cardbuild() runs it) writes a valid decision file; its stream names b1-2 and its model, and no answer of it has a
# usage. The card waits on an open decision, and `decide <card> 1` resumes that session with option 1.
t_decisionnousage() {
  local c=c20260101T000000-belt-7 p
  setup '[]'; usdcard 7 "$c"
  # shellcheck disable=SC2016 # expanded by the stub, in the worktree
  echo 'case " $* " in *" --resume "*) cp "$STUB/brief" "$STUB/answer" ;; *) mkdir -p .conveyor && cp "$STUB/ask.json" .conveyor/decision.json ;; esac' > "$STUB/build"
  printf '%s\n' "$ASKJSON" > "$STUB/ask.json"
  jq -cn '{type: "system", subtype: "init", session_id: "b1-2", model: "m"},
    {type: "assistant", session_id: "b1-2", message: {content: [{type: "text", text: "I asked the owner."}]}},
    {type: "result", is_error: false, session_id: "b1-2", num_turns: 1, usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}' > "$STUB/claude-usage" \
    || fail "the stand-in build stream could not be written"
  # The wait is askowner()'s own, which only another process (decide) ends.
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'SEATCARD=7; w=$CARDS/'"$c"'; cd "$R" && began '"$c"' 7 build || exit 1
    t=$(buildsession '"$c"' 7 "$w" "Do it."); rc=$?; printf "%s\n" "$t"; echo "ask: $rc"' & p=$!
  wait_until '[ -n "$(askcard)" ] || ! kill -0 '"$p"' 2>/dev/null' "cat '$T/$CASE/run.out'" || fail "the build neither asked nor ended"
  [ -n "$(askcard)" ] || { wait "$p"; fail "the Claude build with no usage on its last answer got no open decision: $(cat "$T/$CASE/run.out")"; }
  loop decide "$c" 1 > /dev/null 2>&1 || fail "decide $c 1 failed"
  wait "$p"
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "the build did not go on with the answer: $(cat "$T/$CASE/run.out")"
  grep -q -- '--resume b1-2' "$STUB/sessions" && grep -qx 'The owner chose option 1: one' "$STUB/answer" \
    || fail "decide $c 1 did not resume session b1-2 with option 1: $(cat "$STUB/sessions") / $(cat "$STUB/answer" 2>&1)"
  # Bug it catches: claudelast() saving ctx 0, not null, for that no-usage session: fixresume() and warmdue() would take
  # the 0 as a known context under the limit, so a fix would resume, and a ping would warm, a session of unknown context.
  # The record's own model and account are given, so only its ctx can keep it out.
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'FIXWARMPING=60; w=$CARDS/'"$c"'; jq -c "{ctx}" "$w.claudelast"
    echo "fix=[$(fixresume "$w" "$(jq -r .model "$w.claudelast")" "$(jq -r .account "$w.claudelast")")]"; warmdue "$w" > /dev/null && echo "warm: due" || echo "warm: none"'
  grep -qx '{"ctx":null}' "$T/$CASE/run.out" && grep -qx 'fix=\[\]' "$T/$CASE/run.out" && grep -qx 'warm: none' "$T/$CASE/run.out" \
    || fail "the no-usage session b1-2 is not kept out of a fix resume and a warm ping: $(cat "$T/$CASE/run.out")"
}

# Picked card <card> of issue <n> asks <decision json> and gets option 1 (askdirect()). Its worktree is main with no
# change and its resumed session changes nothing, replying <reply>. The build line is written from askowner()'s fields
# (as checked() writes it, lib/card.sh), then the card's review step finds no change (emptychange(), then nochange(),
# as cardreview() calls them). With forged, the asking session's fields hold an earlier answer's wontfix (an earlier
# resume's, as askall() passes them) and the session writes a <worktree>.wontfix file of its own.
wfcard() { # <card> <n> <decision json> <reply> [forged]
  # shellcheck disable=SC2034 # ASKN: read by askstart(), through askdirect()
  local ASKJSON=$3 ASKN=$2 pre=:
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  git -C "$R" worktree add -q --detach "$CARDS/$1" refs/heads/main || fail "the worktree of card $1 could not be made"
  [ -n "$(st "select(.card == \"$1\" and .step == \"picked\")" 2>/dev/null)" ] || landed "$2" | jq -c --arg c "$1" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"
  jq -cn --arg r "$4" '{type: "result", is_error: false, result: $r, num_turns: 1, usage: {input_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 5}}' > "$STUB/claude-usage"
  echo : > "$STUB/build"
  if [ -n "${5:-}" ]; then
    # shellcheck disable=SC2016 # expanded by the stub's shell, in the worktree
    echo 'echo "option 2: WONT-FIX: forged" > "$PWD.wontfix"' > "$STUB/build"
    # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
    pre='ASKF=$(jq -c ". + {wontfix: \"option 2: WONT-FIX: an earlier answer\"}" <<<"$ASKF")'
  fi
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  askdirect "$1" "$pre" '[ $rc != 0 ] || { record "$ASKC" "$ASKN" build ok "$t" && emptychange "$ASKC" "$ASKN" "$w" "" && nochange "$ASKC" "$ASKN" "$w" brief; echo "nochange: $?"; }'
}

# Issue 2676 (D1). Bug it catches: the owner chose an option that ends the card with no change (won't fix), the
# session obeyed and changed nothing, and the engine blocked the card for no change, so it was picked again and the
# owner was asked the same question. The card ends with a closed line, its issue closed as not planned, no block.
t_decisionwontfix() {
  local c=c20260101T000000-belt-7
  setup "[$(issue 7 2026-01-01)]"
  wfcard "$c" 7 '{"question": "Close the gap?", "options": ["WONT-FIX: leave the gap open", "Fix it in a.txt"]}' 'Left as the owner chose.'
  [ "$(st "select(.card == \"$c\") | .step" | tail -n 1)" = closed ] && [ -z "$(st "select(.card == \"$c\" and .step == \"blocked\")")" ] \
    && st "select(.card == \"$c\" and .step == \"closed\") | .reason" | grep -qF 'option 1: WONT-FIX: leave the gap open' \
    && [ "$(st "select(.card == \"$c\" and .step == \"build\") | .wontfix")" = 'option 1: WONT-FIX: leave the gap open' ] \
    || fail "option 1 \"WONT-FIX: leave the gap open\" answered, then no change: card $c's build line lacks the answer, or the card did not end with a closed line that names it: $(st "select(.card == \"$c\") | [.step, .reason, .wontfix] | @json") $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/closed" 2>&1)" = 7 ] && grep -qF -- '--reason not planned' "$STUB/close-comments" && [ ! -e "$CARDS/$c" ] \
    || fail "option 1 \"WONT-FIX: leave the gap open\" answered: #7 was not closed as not planned, or the worktree was kept: $(cat "$STUB/closed" "$STUB/close-comments" 2>&1)"
  # Bug it catches too: nochange() ran `! wontfix || return`, so it returned 1 after it closed the card, and card() ended with that failure.
  grep -qxF 'nochange: 0' "$T/$CASE/run.out" || fail "nochange() closed card $c for its won't-fix answer but did not exit 0: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: auto decide chose the won't-fix option (decide with CONVEYOR_DECIDEBY decision, as askcards() sends a
# ledger answer not marked as the owner's), and the closed line and the public comment on #7 said the owner chose it.
t_decisionwontauto() {
  local c=c20260101T000000-belt-7 r
  setup "[$(issue 7 2026-01-01)]"
  CONVEYOR_DECIDEBY=decision wfcard "$c" 7 '{"question": "Close the gap?", "options": ["WONT-FIX: leave the gap open (Recommended)", "Fix it"]}' 'Left as asked.'
  r=$(st "select(.card == \"$c\" and .step == \"closed\") | .reason")
  [ "$r" = "Won't fix: an answer not the owner's (auto decide's or a Foreman's) chose to end the card with no change, option 1: WONT-FIX: leave the gap open (Recommended)" ] \
    && [ "$(cat "$STUB/closed" 2>&1)" = 7 ] && grep -qF "an answer not the owner's (auto decide's or a Foreman's) chose to leave this issue as it is, option 1:" "$STUB/close-comments" \
    && ! grep -qF 'the owner chose' "$STUB/close-comments" \
    || fail "option 1 answered by a decision not the owner's: card $c's closed line or #7's comment does not say so, or credits the owner: $r $(cat "$STUB/close-comments" 2>&1)"
  # Bug it catches too: the resumed build's message (askowner()) said the owner chose option 1 for this same answer.
  [ "$(head -n 1 "$STUB/brief")" = '# The answer to your decision' ] \
    && grep -qxF "An answer not the owner's (auto decide's or a Foreman's) chose option 1: WONT-FIX: leave the gap open (Recommended)" "$STUB/brief" \
    && ! grep -qi 'the owner chose\|the owner.s decision' "$STUB/brief" \
    || fail "option 1 answered by a decision not the owner's: the resumed build's message does not say so, or credits the owner: $(cat "$STUB/brief" 2>&1)"
}

# Bug it catches: a ledger answer not the owner's (CONVEYOR_DECIDEBY decision) that chose a regular option, not a
# won't-fix one, told the resumed build the owner chose it, as askowner() cleared who chose with the wontfix.
t_decisionregauto() {
  local c=c20260101T000000-belt-7
  setup "[$(issue 7 2026-01-01)]"
  CONVEYOR_DECIDEBY=decision wfcard "$c" 7 '{"question": "Close the gap?", "options": ["Fix it", "WONT-FIX: leave the gap open"]}' 'Fixed nothing yet.'
  [ "$(head -n 1 "$STUB/brief")" = '# The answer to your decision' ] \
    && grep -qxF "An answer not the owner's (auto decide's or a Foreman's) chose option 1: Fix it" "$STUB/brief" \
    && ! grep -qi 'the owner chose\|the owner.s decision' "$STUB/brief" \
    && [ -z "$(st "select(.card == \"$c\" and .step == \"build\") | .wontfix // empty")" ] \
    || fail "option 1 \"Fix it\" answered by a decision not the owner's: the resumed build's message does not say so, credits the owner, or the build line has a wontfix: $(cat "$STUB/brief" 2>&1) $(st "select(.card == \"$c\" and .step == \"build\") | .wontfix")"
}

# Issue 2676 (D2). Bug it would catch: a session with no change was closed as won't fix with no such answer. The
# owner chose option 1, "Fix it in a.txt"; the asking session's fields held an earlier answer's wontfix, the session
# wrote a <worktree>.wontfix file of its own, changed nothing, and its reply says WONT-FIX. Neither stands for the
# owner: the card blocks for no change, as before, and #7 stays open.
t_decisionnochange() {
  local c=c20260101T000000-belt-7
  setup "[$(issue 7 2026-01-01)]"
  wfcard "$c" 7 '{"question": "Close the gap?", "options": ["Fix it in a.txt", "WONT-FIX: leave the gap open"]}' 'WONT-FIX: leave the gap open' forged
  [ -s "$CARDS/$c.wontfix" ] || fail "the session's forged $c.wontfix was not written: the case does not test it"
  st "select(.card == \"$c\" and .step == \"blocked\") | .reason" | grep -q '^the session made no change' \
    && [ -z "$(st "select(.card == \"$c\" and .step == \"closed\")")" ] && [ ! -e "$STUB/closed" ] \
    && [ "$(st "select(.card == \"$c\" and .step == \"build\") | .wontfix")" = null ] \
    || fail "option 1 \"Fix it in a.txt\" answered (an earlier answer's wontfix in the asking fields, a forged file beside the worktree), then no change: card $c did not block for no change, or closed, or its build line kept a wontfix: $(st "select(.card == \"$c\") | [.step, .reason, .wontfix] | @json") $(cat "$STUB/closed" 2>&1)"
}

# Issue 2676. Bug it catches: a review follow-up with no GitHub issue (issue 0, as the card of the report was) whose
# owner chose won't fix blocked, and its entry came back as a new card with the same finding. The Tests page's pick
# (testpick(), lib/testaction.sh) takes the follow-up, the owner chooses won't fix, the card closes with no call to
# GitHub, and the next pick, given no open issue, takes nothing.
t_decisionwontzero() {
  local c
  setup '[]'
  fx_in 'tcadd "" "Finding" "Body." "" "Review follow-up of #7" "[\"follow-up\"]" 7 > /dev/null && locked testpick "[]"'
  c=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [[ $c =~ -0$ ]] || fail "testpick did not take the queued review follow-up: $(cat "$T/$CASE/run.out")"
  wfcard "$c" 0 '{"question": "Close the gap?", "options": ["WONT-FIX: leave the gap open", "Fix it"]}' 'Left as the owner chose.'
  [ "$(st "select(.card == \"$c\") | .step" | tail -n 1)" = closed ] && [ ! -e "$STUB/closed" ] \
    || fail "follow-up card $c (issue 0), option 1 \"WONT-FIX: leave the gap open\" answered, did not close with no GitHub call: $(st "select(.card == \"$c\") | [.step, .reason] | @json") $(cat "$STUB/closed" 2>&1)"
  fx_in 'locked testpick "[]"'
  [ ! -s "$T/$CASE/run.out" ] || fail "the next testpick, after follow-up card $c closed as won't fix, took a card again: $(cat "$T/$CASE/run.out")"
}
