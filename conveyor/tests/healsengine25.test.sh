#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# turn's reading of today's spend (dayspent()), the dollar cap of a retry after the model API's refusal (apitries(),
# usdleft()), a build's end with no reply once that limit is spent (session1()) and the OUTSIDE rulings a no-issue card's judge is given (outsideruled()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdline(), usdcard(), usdsession()

# History readers in subshells used to start a fresh database process for every read.
t_h25turnhistory() {
  setup '[]'
  qrec 6 > "$ST/cards.jsonl"
  fx_in 'CONVEYOR_STDB_DIRECT=1
    stdbkeeps || exit 1
    python3() { return 1; }
    turncards history'
  [ "$RC" = 0 ] && jq -es 'map(.issue) == [6]' "$T/$CASE/run.out" >/dev/null \
    || fail "turncards history could not reuse the parent reading: $(cat "$T/$CASE/run.out")"
}

# A failed question left the day file empty, so the next reader priced the same day again.
t_h25dayfailed() {
  setup '[]'
  fx_in 'DAYSPENT=$STATE.day
    recordask() { echo "$1" >> "$T/$CASE/questions"; return 2; }
    if dayspent || dayspent; then exit 1; fi
    [ "$(<"$DAYSPENT")" = - ] && [ "$(<"$T/$CASE/questions")" = dayspent ]'
  [ "$RC" = 0 ] || fail "dayspent did not keep a failed reading for the turn: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: usdleft() raised the cap of a retry to one cent when the tries before it had spent all of USDBASE,
# so a build the API refused after it spent the $2 left ran again (four more tries) past the dollar limit; and it
# rounded what was left, so $0.006 left gave a cap of one cent, over the limit. Here the one try spends $1.994 of
# USDBASE 2 (99,700 output tokens at $20 a million) and is refused (API Error 529): less than a cent is left, so no
# second try runs, and the reason names the limit.
t_h25usdretry() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'USDBASE=2; sleep() { :; }; apihold() { :; }; apimark() { :; }
    session1() { echo try >> "$T/$CASE/tries"; : > "$FXWT.err"
      echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"API Error: 529 overloaded\"}" > "$FXWT.out"
      echo "{\"step\":\"build\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input\":0,\"write\":0,\"write1h\":0,\"read\":0,\"output\":99700}}" > "$FXWT.spent"
      echo "session failed (exit 1)"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT"'
  [ "$RC" != 0 ] && [ "$(wc -l < "$T/$CASE/tries")" = 1 ] && grep -q 'dollar limit' "$T/$CASE/run.out" \
    || fail "a build refused after it spent \$1.994 of USDBASE 2 ran again, or its reason names no dollar limit (exit $RC, tries $(wc -l < "$T/$CASE/tries" 2>&1)): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals list): the pricer rounded step spend to 4 decimal places, so 99,502 output tokens of
# claude-opus-5-5 ($1.99004 at $20/M) rounded to $1.99 and usdleft() gave a $0.01 retry cap when only $0.00996 was left
# of USDBASE 2. Also checks that 99,500 tokens ($1.99 exact) still allows $0.01 and scientific-notation spend (1 token,
# 2e-05) lowers USDLEFT below $2 rather than being zeroed.
t_h25usdsubcent() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'USDBASE=2; sleep() { :; }; apihold() { :; }; apimark() { :; }
    session1() { echo try >> "$T/$CASE/tries"; : > "$FXWT.err"
      echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"API Error: 529 overloaded\"}" > "$FXWT.out"
      echo "{\"step\":\"build\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input\":0,\"write\":0,\"write1h\":0,\"read\":0,\"output\":99502}}" > "$FXWT.spent"
      echo "session failed (exit 1)"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT"; echo "api_rc=$?"
    d99500=$(jq -cn "[{step:\"build\",model:\"claude-opus-5-5\",usage:{input:0,write:0,write1h:0,read:0,output:99500}}]" | stepswork floor | jq -r ".usd // 0")
    usdleft "$d99500"; echo "exact_rc=$? exact_left=$USDLEFT"
    d1=$(jq -cn "[{step:\"build\",model:\"claude-opus-5-5\",usage:{input:0,write:0,write1h:0,read:0,output:1}}]" | stepswork floor | jq -r ".usd // 0")
    usdleft "$d1"; echo "tiny_rc=$? tiny_left=$USDLEFT"'
  [ "$(wc -l < "$T/$CASE/tries")" = 1 ] && grep -qx 'api_rc=1' "$T/$CASE/run.out" && grep -q 'dollar limit' "$T/$CASE/run.out" \
    || fail "a build refused after spending \$1.99004 (99,502 output tokens) of USDBASE 2 ran a retry (tries $(wc -l < "$T/$CASE/tries" 2>&1)): $(cat "$T/$CASE/run.out")"
  grep -qx 'exact_rc=0 exact_left=0.01' "$T/$CASE/run.out" \
    || fail "99,500 output tokens (\$1.99 exact) of USDBASE 2 did not leave USDLEFT=0.01: $(cat "$T/$CASE/run.out")"
  grep -qx 'tiny_rc=0 tiny_left=1.99' "$T/$CASE/run.out" \
    || fail "1 output token (\$0.00002, scientific notation) of USDBASE 2 did not lower USDLEFT to 1.99: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a build that ended with exit 0, no reply and no change after its tries spent all its dollar limit
# left was not resumed, but session1() took the success path, so the card blocked as a session that left no reply and
# its reason named no limit. Here the shared claude stub answers with an assistant event, no reply, no change and
# 100,000 output tokens of the builder seat's Claude Opus 5.5 ($2 at $20 a million) under USDBASE 0.01: one session
# runs, session1 fails, and its reason names the dollar limit.
t_h25emptyspent() {
  setup '[]'; fx_wt : b.txt one
  jq -cn '{type: "system", subtype: "init", session_id: "s-1"}, {type: "assistant", session_id: "s-1", message: {model: "claude-opus-5-5", content: []}},
    {type: "result", subtype: "success", is_error: false, result: "", session_id: "s-1",
     usage: {input_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100000}}' > "$STUB/claude-usage" \
    && : > "$STUB/build" || fail "the stub's stream, and its build that changes nothing"
  loop control model claude claude-opus-5-5 medium > /dev/null || fail "the builder seat on a priced model"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'echo "{}" > "$FXWT.settings"; USDBASE=0.01; session1 "$FXWT" "the brief" build builder; echo "rc $?"'
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && grep -qx 'rc 1' "$T/$CASE/run.out" && grep -q 'dollar limit' "$T/$CASE/run.out" \
    || fail "a build that ended with no reply after it spent all of USDBASE ran again, or did not fail naming the dollar limit (sessions $(wc -l < "$STUB/sessions" 2>&1)): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: stdbrpc() runs the caller's own command where no daemon listens on the socket named; a caller whose
# command it ran wrong (another module, or the folder given to pylib.views, which takes none) gave another answer than
# with no socket named. stdb() and pyview() are asked with CONVEYOR_STDB_SOCK naming a file no daemon listens on, then
# with CONVEYOR_STDB_DIRECT: the answers are the same and not empty.
t_h25rpcgone() {
  setup '[]'
  usdline c0-a 0 build 1 || fail "the priced line"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  # Where the loader installed no stdb_rpc builtin (macOS), a stand-in answers as it does with no daemon: 69, nothing sent.
  fx_in '[ "$(type -t stdb_rpc)" = builtin ] || stdb_rpc() { return 69; }
    : > "$T/$CASE/none.sock"; export CONVEYOR_STDB_SOCK=$T/$CASE/none.sock; unset CONVEYOR_STDB_DIRECT
    a=$(stdb ask card c0-a | pyview steps | jq -c "map(.step)"); echo "gone: $a"
    export CONVEYOR_STDB_DIRECT=1; b=$(stdb ask card c0-a | pyview steps | jq -c "map(.step)"); echo "direct: $b"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'gone: ["build"]\ndirect: ["build"]' ] \
    || fail "stdb and pyview where no daemon listens on the socket did not answer as with none named (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: outsideruled() of a card with no GitHub issue asked the state database for the retried lines of
# issue 0, every no-issue card's (split parts are such cards), and cut them down to the card only in jq: each review
# read a history that grows. Here c0-a's retried review holds an OUTSIDE ruling and c0-b's another: c0-a's judge gets
# its own alone, and no question of issue 0's retried lines is asked.
t_h25outsideone() {
  local l
  setup '[]'
  for l in a b; do
    jq -cn --arg c "c0-$l" --arg repo "${R##*/}" '{card: $c, issue: 0, step: "review", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: "", reason: "", repo: $repo, judge: {outside: [{finding: "finding of \($c)", reason: "elsewhere"}]}}' >> "$ST/retried.jsonl" \
      || fail "the retried review line of c0-$l"
  done
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { printf "%s\n" "$*" >> "$T/$CASE/asked"; real_stdb "$@"; }
    outsideruled c0-a 0'
  [ "$RC" = 0 ] && grep -q 'finding of c0-a' "$T/$CASE/run.out" && ! grep -q 'finding of c0-b' "$T/$CASE/run.out" \
    && ! grep -qx 'ask issue retried 0' "$T/$CASE/asked" \
    || fail "outsideruled c0-a 0 did not give c0-a's ruling alone, or asked for every no-issue card's retried lines (exit $RC): $(cat "$T/$CASE/run.out") asked: $(cat "$T/$CASE/asked" 2>&1)"
}

# Self-heals entry h172e14e816a7. Bug it catches: spent() dropped judge charges from the issue total (pyview issue),
# so a judge charge on an earlier card of an issue that put the issue over issueusd did not stop usdstop() from
# starting the next card's session. Card c1 (retried, issue #5) spent $3 in build, $1 in review and $7 in its review's
# judge ($11 total, $4 without the judge) under issueusd=10 and cardusd=off: card c2's session must be refused at the
# issue limit.
t_h25usdissue() {
  setup '[]'
  loop control rules issueusd=10 cardusd=off > /dev/null || fail "the issue dollar limit could not be set"
  usdline c1 5 build 3 "$ST/retried.jsonl" || fail "c1's build line"
  jq -cn --arg repo "${R##*/}" '{card:"c1",issue:5,step:"review",time:"2026-11-01T00:01:00Z",tokens:{claude:50000,codex:0},result:"NO-GO",sha:"",reason:"",repo:$repo,model:"claude-opus-5-5",usage:{input:0,write:0,write1h:0,read:0,output:50000},judge:{sec:2,model:"claude-opus-5-5",usage:{input:0,write:0,write1h:0,read:0,output:350000}}}' >> "$ST/retried.jsonl" \
    || fail "c1's review line with judge charge"
  usdcard 5 c2
  usdsession 5 c2 build
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "step: 1" ] && [ ! -e "$STUB/sessions" ] \
    && jq -es 'any(.[]; .card == "c2" and .step == "blocked" and (.reason | contains("stopped at the dollar limit of issue #5: its cards spent $11 of $10")))' "$ST/cards.jsonl" > /dev/null \
    || fail "usdstop() did not count c1's judge charge toward issue #5's \$10 limit (sessions $(wc -l < "$STUB/sessions" 2>/dev/null || echo 0)): $(cat "$T/$CASE/run.out") $(tail -n 3 "$ST/cards.jsonl")"
}

# Issue #4533 D1/D2. Bug it catches: local review-followup cards (including depth-2 follow-ups of follow-ups and
# follow-ups of split slices) lacked parent/rootIssue on their picked line, escaped their root issue's issueusd and
# usdraise in spent()/usdstop()/usdcheck(), or failed to raise the root limit after root/slices landed; also verifies
# tcparent() on retried .was[] entries and standalone issue 0 isolation.
t_h25furootline() {
  local f1 f1r f2 s0 out fu1iss
  setup '[]'
  loop control rules followupissues=off cardusd=off issueusd=25 > /dev/null || fail "rules setup"
  # Root #5 ($3) closed as split into GitHub slice #7 ($4), which landed.
  jq -cn --arg repo "${R##*/}" '{card:"c1-5",issue:5,step:"split",time:"2026-11-01T00:00:00Z",tokens:{claude:0,codex:0},result:"split",sha:"",reason:"",repo:$repo,split:{mode:"on",hash:"h",size:{doneWhen:4,files:5,areas:1,chars:100},verdict:"split",why:"two parts",filed:[7]}}' >> "$ST/cards.jsonl"
  jq -cn --arg repo "${R##*/}" '{card:"c1-5",issue:5,step:"closed",time:"2026-11-01T00:01:00Z",tokens:{claude:0,codex:0},result:"closed",sha:"",reason:"split into slices",repo:$repo}' >> "$ST/cards.jsonl"
  usdline c1-5 5 build 3
  usdline c1-7 7 build 4
  jq -cn --arg repo "${R##*/}" '{card:"c1-7",issue:7,step:"landed",time:"2026-11-01T00:02:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"abc",reason:"",repo:$repo,product:true}' >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [
    {id:"c20261201T000001-x-0",card:null,title:"fu1",body:"Fix f1.",label:"Review follow-up of #7",parent:7},
    {id:"c20261201T000003-x-0",card:null,title:"solo",body:"Solo test.",file:"t.test.sh"}
  ]}' > "$ST/testactions/cards.json"
  # Pick depth-1 follow-up via tctake() and verify parent=7, rootIssue=5.
  fx_in 'rec=$(jq -ce ".cards" "$TACARDS"); exec {lock}>>"$TACARDS.lock"; tctake "$rec" 0 followup "$lock"'
  f1=$(jq -r '.cards[0].card' "$ST/testactions/cards.json")
  jq -se --arg c "$f1" 'any(.[]; .card == $c and .step == "picked" and .parent == 7 and .rootIssue == 5)' "$ST/cards.jsonl" > /dev/null \
    || fail "depth-1 follow-up picked line missing parent=7/rootIssue=5: $(cat "$ST/cards.jsonl")"
  usdline "$f1" 0 build 8
  jq -cn --arg c "$f1" --arg repo "${R##*/}" '{card:$c,issue:0,step:"blocked",time:"2026-11-01T00:03:00Z",tokens:{claude:0,codex:0},result:"blocked",sha:"",reason:"build: stopped for retry",repo:$repo}' >> "$ST/cards.jsonl"
  # Retry and re-pick f1 so f1 sits in .was[] while f1r is .card.
  loop retry "$f1" > /dev/null || fail "retry $f1 failed"
  fx_in 'rec=$(jq -ce ".cards" "$TACARDS"); exec {lock}>>"$TACARDS.lock"; tctake "$rec" 0 followup "$lock"'
  f1r=$(jq -r '.cards[0].card' "$ST/testactions/cards.json")
  jq -e --arg old "$f1" --arg cur "$f1r" '.cards[0].card == $cur and (.cards[0].was | index($old) != null)' "$ST/testactions/cards.json" > /dev/null \
    || fail "f1 was not moved into .was[] on re-pick: $(cat "$ST/testactions/cards.json")"
  # tcparent() finds f1 in .was[], and followups() keeps direct parent #7 while tctake() records root #5.
  fx_in '[ "$(tcparent "'"$f1"'")" = 7 ]'
  [ "$RC" = 0 ] || fail "tcparent() failed on retried .was[] entry $f1 (rc $RC): $(cat "$T/$CASE/run.out")"
  printf '%s\n' '[P1] a.txt:1 depth-2 bug. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/fu1.review"
  fu1iss=$(jq -cn '{number:0,title:"fu1",body:"Fix f1.\n\nReview follow-up of #7",labels:[{name:"review-followup"}]}')
  fx_in 'followups "'"$f1"'" '"$(printf '%q' "$fu1iss")"' "$STUB/fu1.review"'
  [ "$RC" = 0 ] || fail "followups() from depth-1 follow-up $f1 failed (rc $RC): $(cat "$T/$CASE/run.out")"
  jq -e --arg c "$f1" '.cards[2].parent == 7 and .cards[2].label == "Review follow-up of #7" and (.cards[2].body | startswith("Follow-up to #7 (Conveyor card \($c))."))' "$ST/testactions/cards.json" > /dev/null \
    || fail "followups() collapsed split slice parent #7 in TACARDS: $(cat "$ST/testactions/cards.json")"
  fx_in 'rec=$(jq -ce ".cards" "$TACARDS"); exec {lock}>>"$TACARDS.lock"; tctake "$rec" 2 followup "$lock"'
  [ "$RC" = 0 ] || fail "depth-2 follow-up pick failed (rc $RC): $(cat "$T/$CASE/run.out")"
  f2=$(jq -r '.cards[2].card' "$ST/testactions/cards.json")
  jq -se --arg c "$f2" 'any(.[]; .card == $c and .step == "picked" and .parent == 7 and .rootIssue == 5)' "$ST/cards.jsonl" > /dev/null \
    || fail "depth-2 follow-up picked line missing parent=7/rootIssue=5: $(cat "$ST/cards.jsonl")"
  # Trim f1's entry from TACARDS so f1 ($8, in retried.jsonl) must count via its picked line's rootIssue.
  jq -c '.cards |= [.[] | select(.card != "'"$f1r"'")]' "$ST/testactions/cards.json" > "$ST/testactions/cards.json.new" && mv "$ST/testactions/cards.json.new" "$ST/testactions/cards.json"
  # Pick standalone issue 0 card (no parent/rootIssue).
  fx_in 'rec=$(jq -ce ".cards" "$TACARDS"); exec {lock}>>"$TACARDS.lock"; tctake "$rec" 0 test "$lock"'
  s0=$(jq -r '.cards[0].card' "$ST/testactions/cards.json")
  jq -se --arg c "$s0" 'any(.[]; .card == $c and .step == "picked" and (has("parent") | not) and (has("rootIssue") | not))' "$ST/cards.jsonl" > /dev/null \
    || fail "standalone local card got parent/rootIssue: $(cat "$ST/cards.jsonl")"
  # Standalone spent() stays issue: null.
  fx_in 'spent "'"$s0"'" 0'
  jq -e '.issue == null' <<<"$(tail -n 1 "$T/$CASE/run.out")" > /dev/null \
    || fail "standalone card spent() got an issue total: $(cat "$T/$CASE/run.out")"
  # Depth-2 follow-up spends $10 -> #5 ($3) + #7 ($4) + trimmed retried f1 ($8) + f2 ($10) = $25 -> blocked at issueusd=25.
  usdline "$f2" 0 build 10
  fx_in 'spent "'"$f2"'" 0'
  jq -e '.card == 10 and .issue == 25' <<<"$(tail -n 1 "$T/$CASE/run.out")" > /dev/null \
    || fail "spent() did not aggregate root + split slice + trimmed depth-1 + depth-2 follow-ups: $(cat "$T/$CASE/run.out")"
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  git -C "$R" worktree add -q --detach "$CARDS/$f2" refs/heads/main || fail "f2 worktree"
  usdsession 0 "$f2" build
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "step: 1" ] && [ ! -e "$STUB/sessions" ] \
    && jq -es --arg c "$f2" 'any(.[]; .card == $c and .step == "blocked" and (.reason | contains("stopped at the dollar limit of issue #5: its cards spent $25 of $25")))' "$ST/cards.jsonl" > /dev/null \
    || fail "usdstop() did not block depth-2 follow-up at root #5 issueusd: $(cat "$T/$CASE/run.out") $(tail -n 3 "$ST/cards.jsonl")"
  # After root #5 closed as split and slice #7 landed, retry 5 --usd respects descendant spend and raises/gives back f2.
  out=$(loop retry 5 --usd 25 2>&1) && fail "retry 5 --usd 25 ignored descendant follow-ups"
  [[ $out == *'spent $25 already'* ]] || fail "wrong retry refusal: $out"
  out=$(loop retry 5 --usd 30 2>&1) || fail "retry 5 --usd 30 failed after split slice landed: $out"
  jq -e '.usdraise["5"] == 30' "$ST/control.json" > /dev/null || fail "retry 5 --usd 30 did not persist usdraise: $(cat "$ST/control.json")"
  jq -se --arg c "$f2" 'any(.[]; .card == $c and .step == "blocked")' "$ST/retried.jsonl" > /dev/null \
    || fail "retry 5 --usd 30 did not give back blocked follow-up $f2: $out"
  fx_in 'usdstop "$T/$CASE/cards/'"$f2"'"'
  [ "$RC" = 0 ] || fail "raised root #5 limit did not unblock depth-2 follow-up (rc $RC): $(cat "$T/$CASE/run.out")"
  # Standalone card is unaffected by root #5's limit (checks cardusd only).
  git -C "$R" worktree add -q --detach "$CARDS/$s0" refs/heads/main || fail "s0 worktree"
  fx_in 'usdstop "$T/$CASE/cards/'"$s0"'"'
  [ "$RC" = 0 ] || fail "standalone card hit root #5's issue limit (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Issue #4533 E1/D2. Bug it catches: after a non-split root issue landed, retry <root> --usd rolled back the raise and
# stranded its blocked local review-followup card; a landed issue with no unlanded follow-up must still refuse --usd.
t_h25fuusdnonsplit() {
  local f1 out
  setup '[]'
  loop control rules followupissues=off cardusd=off issueusd=25 > /dev/null || fail "rules setup"
  usdline c1-5 5 build 10
  jq -cn --arg repo "${R##*/}" '{card:"c1-5",issue:5,step:"landed",time:"2026-11-01T00:01:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"abc",reason:"",repo:$repo,product:true}' >> "$ST/cards.jsonl"
  usdline c1-6 6 build 5
  jq -cn --arg repo "${R##*/}" '{card:"c1-6",issue:6,step:"landed",time:"2026-11-01T00:01:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"def",reason:"",repo:$repo,product:true}' >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [{id:"c20261201T000011-x-0",card:null,title:"fu1",body:"Fix f1.",label:"Review follow-up of #5",parent:5}]}' > "$ST/testactions/cards.json"
  fx_in 'rec=$(jq -ce ".cards" "$TACARDS"); exec {lock}>>"$TACARDS.lock"; tctake "$rec" 0 followup "$lock"'
  f1=$(jq -r '.cards[0].card' "$ST/testactions/cards.json")
  usdline "$f1" 0 build 15
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  git -C "$R" worktree add -q --detach "$CARDS/$f1" refs/heads/main || fail "f1 worktree"
  usdsession 0 "$f1" build
  out=$(loop retry 5 --usd 30 2>&1) || fail "retry 5 --usd 30 failed after non-split #5 landed: $out"
  jq -e '.usdraise["5"] == 30' "$ST/control.json" > /dev/null || fail "usdraise 5 not saved: $(cat "$ST/control.json")"
  jq -se --arg c "$f1" 'any(.[]; .card == $c and .step == "blocked")' "$ST/retried.jsonl" > /dev/null \
    || fail "retry 5 --usd 30 did not give back $f1: $out"
  fx_in 'usdstop "$T/$CASE/cards/'"$f1"'"'
  [ "$RC" = 0 ] || fail "raised #5 limit did not unblock $f1 (rc $RC): $(cat "$T/$CASE/run.out")"
  out=$(loop retry 6 --usd 30 2>&1) && fail "retry 6 --usd 30 succeeded with no unlanded follow-up: $out"
  jq -e '(.usdraise["6"] // null) == null' "$ST/control.json" > /dev/null || fail "usdraise 6 was kept after refusal: $(cat "$ST/control.json")"
}

# Issue #4533 E2/E5. Bug it catches: healsharmone() resolved a depth-cap local follow-up card's parent with tcparent()
# (losing the parent after the entry was trimmed from TACARDS) or usdroot() (collapsing a split slice's direct parent
# #7 to umbrella #5) instead of usdparent().
t_h25fucaptrim() {
  local c=c20261201T000021-x-0 fnew
  setup '[]'
  loop control rules followupissues=off > /dev/null || fail "rules setup"
  mkdir -p "$ST/testactions"
  echo '{"cards":[]}' > "$ST/testactions/cards.json"
  jq -cn --arg repo "${R##*/}" '{card:"c1-5",issue:5,step:"split",time:"2026-11-01T00:00:00Z",tokens:{claude:0,codex:0},result:"split",sha:"",reason:"",repo:$repo,split:{mode:"on",hash:"h",size:{doneWhen:4,files:5,areas:1,chars:100},verdict:"split",why:"two parts",filed:[7]}}' >> "$ST/cards.jsonl"
  jq -cn --arg c "$c" --arg repo "${R##*/}" '{card:$c,issue:0,step:"picked",time:"2026-11-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:$repo,noIssue:"Review follow-up of #7",parent:7,rootIssue:5}' >> "$ST/cards.jsonl"
  fx_in 'names; noissue=1 harmcap="[P1] a.txt:1 cap bug" pm=public id=hcap1
    e=$(jq -cn --arg c "'"$c"'" "{id:\"hcap1\",card:\$c,issue:0,finding:\"[P1] a.txt:1 cap bug\",why:\"at cap\",effect:\"harm\"}")
    healsharmone "[]"'
  [ "$RC" = 0 ] || fail "healsharmone() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.cards[0].parent == 7 and .cards[0].label == "Review follow-up of #7"' "$ST/testactions/cards.json" > /dev/null \
    || fail "healsharmone() lost or collapsed parent #7 for trimmed depth-cap follow-up: $(cat "$ST/testactions/cards.json")"
  fx_in 'rec=$(jq -ce ".cards" "$TACARDS"); exec {lock}>>"$TACARDS.lock"; tctake "$rec" 0 followup "$lock"'
  fnew=$(jq -r '.cards[0].card' "$ST/testactions/cards.json")
  jq -se --arg c "$fnew" 'any(.[]; .card == $c and .step == "picked" and .parent == 7 and .rootIssue == 5)' "$ST/cards.jsonl" > /dev/null \
    || fail "picked depth-cap follow-up missing parent=7/rootIssue=5: $(cat "$ST/cards.jsonl")"
}

# Issue #4533 D3. Bug it catches: p2followups=batch with harmbatch=false silently stranded P2/P3 follow-ups on the
# self-heals list with no warning. Also verifies default followupdepth stays 3.
t_h25fup2batchwarn() {
  local err
  setup '[]'
  [ "$(loop control | jq -r '.rules.followupdepth')" = 3 ] || fail "default followupdepth changed from 3"
  err=$(loop control rules p2followups=batch 2>&1 >/dev/null) || fail "control rules p2followups=batch failed: $err"
  [[ $err == *'rules.p2followups is batch while rules.harmbatch is off'* ]] \
    || fail "setting p2followups=batch with harmbatch=false gave no warning: $err"
  fx_in 'p2rule "[P2] a.txt:1 nit"'
  [ "$RC" = 0 ] && grep -qx 'batch' "$T/$CASE/run.out" \
    && grep -Fq 'rules.p2followups is batch while rules.harmbatch is off' "$T/$CASE/run.out" \
    || fail "p2rule() did not return batch and warn with harmbatch=false: $(cat "$T/$CASE/run.out")"
  fx_in 'p2rule "[P1] a.txt:1 bug"'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] \
    || fail "p2rule() warned or batched a P1 review: $(cat "$T/$CASE/run.out")"
  err=$(loop control rules harmbatch=on 2>&1 >/dev/null) || fail "harmbatch=on failed: $err"
  [ -z "$err" ] || fail "unexpected warning with harmbatch=on: $err"
  err=$(loop control rules p2followups=batch 2>&1 >/dev/null) || fail "p2followups=batch with harmbatch=on failed: $err"
  [ -z "$err" ] || fail "unexpected warning when harmbatch=on: $err"
  fx_in 'p2rule "[P2] a.txt:1 nit"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = batch ] \
    || fail "p2rule() warned when harmbatch=on: $(cat "$T/$CASE/run.out")"
  err=$(loop control rules harmbatch=off 2>&1 >/dev/null) || fail "harmbatch=off failed: $err"
  [[ $err == *'rules.p2followups is batch while rules.harmbatch is off'* ]] \
    || fail "turning harmbatch=off with p2followups=batch gave no warning: $err"
}
