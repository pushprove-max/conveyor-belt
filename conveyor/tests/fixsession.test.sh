#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule Fix session (`control fix-session resume|fresh`, the control record's fixSession): whether a
# review fix or a test fix resumes the card's warm session (session1(), lib/session.sh), the fixSession its line
# keeps, a preset that sets it (PRESETTOP, lib/preset.sh), and the fix rounds by session of `perf --range`
# (perf_fixrounds(), lib/perf.sh); the keep-warm pings of that session and the record a fix resumes (lib/claudelast.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"

# A sleeping host used to cost the session its whole stall allowance. Only watch can show which tick kills the child.
t_watchsuspend() {
  (
    export HERE=$SRC CODE=$SRC ST=$T/$CASE STATE=$T/$CASE/state
    . "$SRC/lib/session.sh"
    local w=$T/$CASE/wt tick=0 awake_clock=100 child rc
    unset EPOCHSECONDS
    export EPOCHSECONDS=1000 LIVE=0 STUCK=10 SESSION_STUCK=600
    export awake_clock CONVEYOR_AWAKE_CMD='printenv awake_clock'
    wait() {
      builtin wait "$@" || return $?
      [ "$1" = -n ] || return 0
      case $((++tick)) in
        1) EPOCHSECONDS=1100; awake_clock=101 ;; # suspend
        2) EPOCHSECONDS=1101; awake_clock=102 ;; # still below the limit
        3) EPOCHSECONDS=1200; awake_clock=110 ;; # wake at the limit
        4) EPOCHSECONDS=1201; awake_clock=111; echo '{}' >> "$w.out" ;;
        5) EPOCHSECONDS=1210; awake_clock=120 ;;
        6) EPOCHSECONDS=1211; awake_clock=121 ;;
        *) kill "$child" ;;
      esac
    }
    sleep 10 > "$w.out" & child=$! # sleep: a silent child for watch to kill, bounded if the watchdog fails
    watch "$child" "$w.out" "$w.live" build
    rc=$?
    [ "$rc" = 143 ] && [ "$tick" = 6 ] && [ "$(<"$w.stalled")" = "$(jq -nr '1201 | todate')" ] ||
      fail "watch ended at tick $tick with exit $rc, expected TERM at tick 6 and the wall time of tick 4"
  ) || fail "watch across suspend"
}

# Sleep expires the server's prompt cache even when the local session clock barely moves.
t_fixsuspend() {
  (
    . "$SRC/lib/claudelast.sh"
    local w=$T/$CASE/wt
    unset EPOCHSECONDS
    EPOCHSECONDS=1000
    export CONVEYOR_AWAKE_CMD='echo 1001'
    echo '{"id":"warm","model":"m","account":"a","end":1000,"ctx":1}' > "$w.claudelast"
    [ "$(fixresume "$w" m a)" = warm ] || fail "fresh cache refused"
    EPOCHSECONDS=$((1000 + FIXRESUMEAGE + 1))
    [ -z "$(fixresume "$w" m a)" ] || fail "expired cache resumed after suspend"
  ) || fail "cache expiry across suspend"
}

# Claude's cache expiry used to discard Codex threads during a long review.
t_fixthreadage() {
  setup '[]'
  fx_in '
    unset EPOCHSECONDS
    w=$T/$CASE/w
    for agent in claude codex; do
      jq -cn --arg a "$agent" "{agent: \$a, id: \"thread-1\", model: \"m\", account: \"\", end: 1000, ctx: 119999}" > "$w.claudelast"
      for EPOCHSECONDS in 1280 1281 2800 2801; do
        echo "$agent $EPOCHSECONDS:$(fixresume "$w" m "" "$agent")"
      done
    done
    EPOCHSECONDS=1281
    for field in ".ctx = 120000" ".compacted = true"; do
      jq "$field" "$w.claudelast" > "$w.new" && mv "$w.new" "$w.claudelast"
      [ -z "$(fixresume "$w" m "" codex)" ] || exit 5
      jq ".ctx = 1" "$w.claudelast" > "$w.new" && mv "$w.new" "$w.claudelast"
    done'
  [ "$RC" = 0 ] && [ "$(grep ':thread-1$' "$T/$CASE/run.out")" = 'claude 1280:thread-1
codex 1280:thread-1
codex 1281:thread-1
codex 2800:thread-1' ] || fail "wrong thread age, context or compaction decision ($RC): $(cat "$T/$CASE/run.out")"
}

# A project can shorten the Codex limit without changing Claude's.
t_fixthreadtuned() {
  setup '[]'
  tune '.tunables.codexResumeAge = 60'
  fx_in 'w=$T/$CASE/w
    echo "{\"agent\":\"codex\",\"id\":\"th-1\",\"model\":\"m\",\"account\":\"\",\"end\":$((EPOCHSECONDS - 61)),\"ctx\":1}" > "$w.claudelast"
    [ -z "$(fixresume "$w" m "" codex)" ]'
  [ "$RC" = 0 ] || fail "Codex resumed past the pack limit"
}

# A warm Claude session s-warm on record for the worktree $w (<worktree>.claudelast as claudelast() writes it: the
# seat's model and account folder, ended now, a small context, and the tools cltools() gives a session now), so
# fixresume() names it, for fx_in, @SEAT@ replaced by the seat. FSWARM: card c7's worktree with it, which sets w.
FSREC='[ -e "$w.settings" ] || echo "{}" > "$w.settings" || exit 3
    s=$(seat @SEAT@) && jqget "$s" model model agent agent && r=$(seatroute "$agent" "$model") || exit 4
    { read -r model; read -r dir; read -r _; } <<<"$r"
    jq -cn --arg m "$model" --arg d "$dir" --argjson t "$(cltools "$w")" --argjson e "$EPOCHSECONDS" \
      "{id: \"s-warm\", agent: \"claude\", model: \$m, account: \$d, end: \$e, ctx: 1, step: \"build\"} + \$t" > "$w.claudelast" || exit 5
    [ -n "$(fixresume "$w" "$model" "$dir" claude "$(cltools "$w")")" ] || exit 7
    rm -f "$STUB/sessions"'
FSWARM='w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" || exit 3
    '"$FSREC"
# FSWARM, then session1 runs on that worktree as <before> session1 <worktree> "the fix brief" <step> <seat>. Its
# fields are in $T/$CASE/fix, and the claude stub's session arguments in $STUB/sessions. Fails unless it ends as
# <want>: ok (the default, exit 0) or p2cold (it failed and marked <worktree>.p2cold).
fswarm() { # <before: env assignments or a command and ;, or none> <step> <seat> [<want>]
  G=$STUB sandboxstubs
  fx_in "${FSWARM//@SEAT@/$3}"'; '"$1"' session1 "$w" "the fix brief" '"$2 $3"' > "$T/$CASE/fix" && echo ok > "$T/$CASE/end" \
      || { [ ! -e "$w.p2cold" ] || echo p2cold > "$T/$CASE/end"; }; :'
  [ "$RC" = 0 ] || fail "fswarm '$1' $2 $3 exited $RC (7: the warm record is not one fixresume() resumes): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/end" 2>/dev/null)" = "${4:-ok}" ] || fail "fswarm '$1' $2 $3 did not end ${4:-ok}: $(cat "$T/$CASE/fix" "$T/$CASE/run.out")"
}
# FSWARM, then a review fix round on it as cardfix() (lib/card.sh) runs one, with <before> run first: session on step
# fix and seat fix, mutsession() and checked(), which writes the round's fix line. The fix appends to a.txt, so
# mutsession() checks its change. That line is in $T/$CASE/line.
fsround() { # <before: commands and ;, or none>
  G=$STUB sandboxstubs
  echo 'echo fixed >> a.txt' > "$STUB/build"
  issue 7 2026-01-01 P1 > "$T/$CASE/issue7"
  fx_in "${FSWARM//@SEAT@/fix}"'; '"$1"' t=$(session "$w" "the fix brief" fix fix) && t=$(mutsession c7 7 "$w" "the fix brief" fix fix "$t") \
      && checked c7 7 "$w" "$(cat "$T/$CASE/issue7")" "the fix brief" fix "$t"; rc=$?; warmoff; exit $rc'
  [ "$RC" = 0 ] || fail "the fix round '$1' exited $RC (7: the warm record is not one fixresume() resumes): $(cat "$T/$CASE/run.out")"
  jq -c 'select(.card == "c7" and .step == "fix")' "$ST/cards.jsonl" > "$T/$CASE/line"
  [ "$(wc -l < "$T/$CASE/line")" = 1 ] || fail "the fix round '$1' did not write one fix line: $(cat "$T/$CASE/line" "$T/$CASE/run.out")"
}

# A stalled fix lost the thread after an answer. Mark the first try at watch's boundary without a real stall.
t_fixstallresume() {
  setup '[]'
  tune '.tunables.reviewPause = 0'
  printf '%s\n' 'echo fixed >> a.txt' 'echo "{\"type\":\"assistant\",\"session_id\":\"s-fix\",\"message\":{\"model\":\"m\"}}"' > "$STUB/build"
  fswarm 'watch() {
    WAITLOST="" WAITSAID=""
    wait "$1"
    if [ -e "$w.stalled" ]; then rm -f "$w.stalled"; else echo now > "$w.stalled"; fi
  };' fix fix
  [[ $(sed -n 2p "$STUB/sessions") == *"--resume s-fix"* ]] && grep -q "^Your session was cut off" "$STUB/brief" &&
    grep -q "the fix brief" "$STUB/brief" && jq -e '.resumed == 1 and .stalls == 1 and .resumedFix' "$T/$CASE/fix" >/dev/null ||
    fail "stalled fix did not continue its own session with the brief: $(cat "$STUB/sessions" "$T/$CASE/fix")"
}

FSCOLD='jq ".end -= 900 | .compacted = false | .ctx = 119999" "$w.claudelast" > "$w.new" && mv "$w.new" "$w.claudelast" || exit 8; '
# A cold cache used to force a fresh Claude fix. It must still rule out an extra P2 round.
t_fixcoldresume() {
  setup '[]'
  fswarm "$FSCOLD"'if fixcanresume "$w"; then exit 9; fi
    : > "$w.p2warm"
    if session1 "$w" brief fix fix || [ ! -e "$w.p2cold" ]; then exit 10; fi
    rm -f "$w.p2warm" "$w.p2cold";' fix fix
  grep -q -- "--resume s-warm" "$STUB/sessions" || fail "cold Claude fix started fresh"
}
fsrefused() { # <refusal events> <before>
  setup '[]'
  tune '.tunables.apiPause = 0'
  jq -cn "$1" > "$STUB/refused"
  echo 'if [ "$(wc -l < "$STUB/sessions")" -eq 1 ]; then cat "$STUB/refused"; exit 1; fi' > "$STUB/first"
  fsround "$2"'cat "$STUB/first" >> "$STUB/build";'
}
# An init followed by a zero-turn refusal used to erase the context needed for the P2 retry.
t_fixapizero() {
  fsrefused '{type:"system",subtype:"init",session_id:"s-warm"},
    {type:"result",is_error:true,num_turns:0,result:"API Error: 503"}' ': > "$w.p2warm"; '
  [ "$(grep -c -- "--resume s-warm" "$STUB/sessions")" = 2 ] && jq -e '.resumedFix and (.resumeLost == null)' "$T/$CASE/line" >/dev/null ||
    fail "Claude lost the resumed fix on a 503: $(cat "$STUB/sessions" "$T/$CASE/line")"
}
# A refusal before any model answer must not send warm P2 findings straight to filing.
t_fixapiwarm() {
  fsrefused '{type:"assistant",session_id:"s-warm",message:{model:"<synthetic>",usage:{input_tokens:0,cache_read_input_tokens:0,cache_creation_input_tokens:0}}},
    {type:"result",subtype:"success",is_error:true,num_turns:1,result:"You\u0027ve hit your weekly limit"}' ': > "$w.p2warm"; '
  [[ $(sed -n 2p "$STUB/sessions") == *"--resume s-warm"* ]] && grep -q "the fix brief" "$STUB/brief" &&
    jq -e '.resumedFix and (.resumed == null)' "$T/$CASE/line" >/dev/null ||
    fail "refusal before an answer lost the warm P2 fix: $(cat "$STUB/sessions" "$T/$CASE/line")"
}

# A second 429 before another answer used to send the third fix try cold after the first retry resumed.
t_fixapitwice() {
  # cxwarm sets up the fixture and starts the build before it returns.
  mkdir -p "$T/$CASE/stub" || fail "could not prepare the Codex stub directory"
  G=$T/$CASE/stub sandboxstubs
  cxwarm 'API_PAUSE=0
    fixrun() { session "$@"; }
    cat > "$STUB/cx-resume" <<\EOF
try=$(wc -l < "$STUB/cx-calls")
if (( try <= 3 )); then
  echo "{\"type\":\"thread.started\",\"thread_id\":\"th-1\"}"
  if (( try == 2 )); then
    echo "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"started\"}}"
  else
    cp "$STUB/cx-brief" "$STUB/retry"
  fi
  echo "{\"type\":\"turn.failed\",\"error\":{\"message\":\"last status: 429 Too Many Requests\"}}"
  exit 1
fi
EOF'
  grep -q "^Your session was cut off" "$STUB/retry" && [ "$(grep -c ' resume th-1 ' "$STUB/cx-calls")" = 3 ] &&
    jq -e '.resumedFix' "$T/$CASE/fix" >/dev/null ||
    fail "Codex lost the warm fix after two refusals: $(cat "$STUB/cx-calls" "$T/$CASE/fix")"
}

# A refused fix needs the retry brief even when the last session is still warm. Check the stored fix line too.
t_fixapiresume() {
  setup '[]'
  tune '.tunables.apiPause = 0'
  jq -cn '{type:"assistant",session_id:"s-warm",message:{model:"m"}}, {type:"result",subtype:"success",is_error:true,num_turns:1,result:"You\u0027ve hit your weekly limit"}' > "$STUB/refused"
  echo 'case $(wc -l < "$STUB/sessions") in
    1) cat "$STUB/refused"; exit 1 ;;
    2) cat "$marker" > "$STUB/stop-marker"; cp "$STUB/brief" "$STUB/retry"; echo "{\"type\":\"result\",\"is_error\":true,\"num_turns\":0,\"result\":\"No conversation found with session ID: s-warm\"}"; exit 1 ;;
  esac' > "$STUB/first"
  fsround 'export marker="$w.out.resumed"; cat "$STUB/first" >> "$STUB/build";'
  # Before the retry answers, stopuse must exclude the build's transcript.
  [ "$(cat "$STUB/stop-marker")" = warm ] || fail "a stopped fix retry would count the build again"
  [[ $(sed -n 2p "$STUB/sessions") == *"--resume s-warm"* ]] && grep -q "^Your session was cut off" "$STUB/retry" &&
    [ "$(wc -l < "$STUB/sessions")" = 3 ] && [[ $(sed -n 3p "$STUB/sessions") != *--resume* ]] &&
    jq -e '.resumed == 1 and .resumeLost' "$T/$CASE/line" >/dev/null ||
    fail "refused fix did not resume with the retry brief: $(cat "$STUB/sessions" "$T/$CASE/line")"
}

# Bug it catches: with `control fix-session fresh`, a review fix still resumed the card's warm build session, or its
# journal line did not say it ran fresh (or was refused by the record check), so perf could not tell the two ways apart.
t_fixsessionfresh() {
  setup '[]'
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  fsround ''
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && ! grep -q -- '--resume' "$STUB/sessions" \
    || fail "a review fix with fixSession fresh resumed a session: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.fixSession, .resumedFix]' "$T/$CASE/line")" = '["fresh",null]' ] \
    || fail "the fresh review fix's journal line: $(cat "$T/$CASE/line")"
}
# Bug it catches: the default (fixSession resume, as control-defaults.json has it) no longer resumed the warm session,
# or its journal line did not say it resumed.
t_fixsessionresume() {
  setup '[]'
  fsround ''
  grep -q -- '--resume s-warm' "$STUB/sessions" || fail "a review fix with the default fixSession did not resume s-warm: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.fixSession, .resumedFix]' "$T/$CASE/line")" = '["resume",true]' ] \
    || fail "the resumed review fix's journal line: $(cat "$T/$CASE/line")"
}
# Bug it catches: a Mutation checks resume of a fresh review fix (mutsession(), lib/mutate.sh: a WARMRESUME session,
# which names no fixSession) left the round's fixSession only under firstTry, so perf did not count the round. The
# check (mutin, mutgate) is stubbed to fail once: the fold of the resume into the line is under test, not the check.
t_fixsessionmutate() {
  setup '[]'
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  fsround 'mutin() { :; }; mutgate() { MUTLINE="[]"; MUTWHY="a mutant lived"; [ -e "$T/$CASE/mut1" ] && return 0; : > "$T/$CASE/mut1"; return 1; };'
  [ "$(jq -c '[.fixSession, .mutationResumes, .firstTry.spent.fixSession]' "$T/$CASE/line")" = '["fresh",1,"fresh"]' ] \
    || fail "the fresh review fix's journal line after a Mutation checks resume: $(cat "$T/$CASE/line")"
}
# Bug it catches: fixSession fresh also turned off the resume of a mechanical gate fix (WARMRESUME: the docs, lint,
# contract, zero-tests, size-split, checks and trailer fixes), which the issue keeps; and such a fix is no review or
# test fix round, so its line names no fixSession.
t_fixsessiongate() {
  setup '[]'
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  # WARMRESUME used to lose the builder session after 280 seconds.
  fswarm "$FSCOLD"WARMRESUME=1 fix builder
  grep -q -- '--resume s-warm' "$STUB/sessions" || fail "a mechanical gate fix with fixSession fresh did not resume s-warm: $(cat "$STUB/sessions")"
  [ "$(jq -c .fixSession "$T/$CASE/fix")" = null ] || fail "the gate fix's line names a fixSession: $(cat "$T/$CASE/fix")"
}
# FSWARM for <seat>, its record saying the session never compacted and was told "the card prompt" then <told after>
# in a turn of its own (claudelast()'s told), so fixwarm() finds the card prompt in it; the claude stub copies each
# prompt it is sent to $STUB/told, and runs <build> after. Then <commands>.
FSTOLD='p=$(printf "the card prompt\n\n%s" "@TOLD@"); jq -c --arg p "$p" ".compacted = false | .told = \$p" "$w.claudelast" > "$w.cl" && mv "$w.cl" "$w.claudelast" || exit 6'
fstold() { # <seat> <told after, or none> <build> <commands>
  G=$STUB sandboxstubs
  printf '%s\n' 'cp "$STUB/brief" "$STUB/told"' "$3" > "$STUB/build"
  fx_in "${FSWARM//@SEAT@/$1}; ${FSTOLD//@TOLD@/$2}; $4"
  grep -q -- '--resume s-warm' "$STUB/sessions" 2>/dev/null || fail "the $1 fix did not resume the warm session s-warm (exit $RC): $(cat "$STUB/sessions" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: a Mutation checks resume after a warm review fix (cardfix(), lib/card.sh; mutsession(),
# lib/mutate.sh) asked fixwarm() for the whole fix prompt in the session's record, which holds the card prompt and the
# fix's delta in turns of their own, so the warm resume was sent the whole prompt again. mutsession() must take the
# fix round's card prompt (card()'s sprompt), and the resume is then sent MUTFIX and the reason alone. One review pass as card()
# runs it (jpasses(): the real cardreview() and cardfix()), the build's warm session on record (FSREC, FSTOLD); the
# fix session (its brief holds the findings' heading) names that session and a context, so claudelast() keeps its
# record. The mutation check (mutin, mutgate) fails once, and warmon() starts no keep-warm worker that would outlive the case.
t_fixsessionmutwarm() {
  judging "[$(issue 7 2026-01-01)]" off
  G=$STUB sandboxstubs
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' \
    '! grep -q "^# The mutation check of your changed test files failed" "$STUB/brief" 2> /dev/null || { cp "$STUB/brief" "$STUB/told"; return 0; }' \
    'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    "jq -cn '{type: \"system\", subtype: \"init\", session_id: \"s-warm\"}'" \
    "jq -cn '{type: \"assistant\", session_id: \"s-warm\", message: {model: \"m\", usage: {input_tokens: 3, cache_read_input_tokens: 50, cache_creation_input_tokens: 7}}}'" > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  jpasses 1 'sprompt="the card prompt" w=$FXWT; '"${FSREC//@SEAT@/fix}; ${FSTOLD//@TOLD@/the lint fix of the build}"'; warmon() { :; }
    mutin() { :; }; mutgate() { MUTLINE="[]"; MUTWHY="a mutant lived"; [ -e "$T/$CASE/mut1" ] && return 0; : > "$T/$CASE/mut1"; return 1; }'
  grep -q -- '--resume s-warm' "$STUB/sessions" && [ -e "$T/$CASE/mut1" ] \
    || fail "the review fix and its mutation resume did not resume s-warm, or no mutation check ran: $(cat "$STUB/sessions" "$T/$CASE/run.out" 2>&1)"
  ! grep -qF 'the card prompt' "$STUB/told" && grep -qF 'make your tests catch these mutants' "$STUB/told" \
    || fail "the warm mutation resume after a review fix was sent the whole prompt, not MUTFIX alone: $(cat "$STUB/told" 2>&1)"
}
# Bug: a failed builder left its empty bind mount among the card's evidence.
t_failedtrailer() {
  setup '[]'
  G=$STUB sandboxstubs
  fx_wt : b.txt one
  echo 'exit 17' > "$STUB/build"
  fx_in 'echo "{}" > "$FXWT.settings"; session1 "$FXWT" brief build builder'
  [ ! -e "$FXWT.trailers" ] || fail "failed build left a trailer file"
  [ "$RC" = 1 ] && [ -s "$STUB/sessions" ] || fail "expected the builder to run and fail: $(cat "$T/$CASE/run.out" "$FXWT.err" 2>&1)"
}
fsdw() { # <what the resumed CLI does> <D2 answer>
  setup '[]'
  G=$STUB sandboxstubs
  jq -c '.fixSession = "fresh" | .fix = {cli: "claude", model: "claude-sonnet-5-5", effort: "high"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" \
    || fail "the control record could not be set"
  printf '%s\n' "$1" > "$STUB/build"
  jq -cn --arg d "$2" '{type:"result",is_error:false,result:("## Done when\nD1 met: page.md\nD2 " + $d),usage:{input_tokens:10,output_tokens:5}}' > "$STUB/claude-usage"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "${FSWARM//@SEAT@/fix}"'
    began() { :; }; record() { :; }; ownerwait() { :; }
    block() { echo "$4"; }
    echo new > "$w/page.md"
    echo "{\"type\":\"result\",\"result\":\"## Done when\\nD1 met: page.md\"}" > "$w.out"
    dwchecked c7 7 "$w" "{\"body\":\"## Done when\\n- Page\\n- Link\"}" "the card prompt" fix "{}" fix "the card prompt with findings"'
  grep -q -- '--resume s-warm' "$STUB/sessions" || fail "Done-when repair missed the fix session (exit $RC): $(cat "$T/$CASE/run.out")"
}
# A cold repair or a repeated brief loses the benefit of the last turn when prompt history is unknown.
t_fixsessiondw() {
  fsdw : 'not met: missing link'
  [ "$RC" = 1 ] && [ "$(wc -l < "$STUB/sessions")" = 1 ] && grep -qF 'failed again after its one fix session: D2 was reported not met: missing link' "$T/$CASE/run.out" \
    || fail "a still-unmet item did not block after one repair: $(cat "$T/$CASE/run.out")"
  grep -qF 'D2: no' "$STUB/brief" && ! grep -Eq 'D1|the card prompt|the reply the check read' "$STUB/brief" \
    || fail "the resumed repair did not get only the failure: $(cat "$STUB/brief")"
}
# A lost thread must get a fresh try with the original task and reply, not just the missing item.
t_fixsessiondwlost() {
  fsdw 'case " $* " in *" --resume "*) echo "{\"type\":\"result\",\"is_error\":true,\"num_turns\":0,\"result\":\"No conversation found with session ID: s-warm\"}"; exit 1 ;; esac' 'met: page.md:1'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -qF 'the card prompt with findings' "$STUB/brief" \
    && grep -qF 'D1 met: page.md' "$STUB/brief" && grep -qF 'D2: no' "$STUB/brief" \
    || fail "lost Done-when resume did not recover with the full prompt: $(cat "$T/$CASE/run.out" "$STUB/brief")"
}
# Bug it catches: the commit trailer fix (trailergate(), lib/cardtrail.sh) started a cold session with the whole
# prompt, where the other gate fixes resume the warm build session (WARMRESUME) and tell it the fix's sections alone.
t_fixsessiontrailer() {
  setup '[]'
  tune '.commit.trailers = [{"when": "^c\\.txt$", "token": "Checked-by", "ask": "Say who checked it."}]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fstold builder '' 'echo "Checked-by: the test" > ../c7.trailers' 'echo c > "$w/c.txt" && git -C "$w" add c.txt || exit 3
    c=c7 n=7 wt=$w br="" issue="{}" sprompt="the card prompt"; checkedgate() { :; }; trailergate; echo "go=$go"; warmoff'
  grep -qx 'go=next' "$T/$CASE/run.out" && ! grep -qF 'the card prompt' "$STUB/told" && grep -qF 'A commit trailer is missing' "$STUB/told" \
    || fail "the warm trailer fix was sent the whole prompt, or did not end go=next: $(cat "$STUB/told" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: with fixSession fresh, the fix round that a review's P2 findings get only while the warm session can
# fix them (<worktree>.p2warm, afterreview() in lib/card.sh) ran in a fresh session, not failing as a cold one so that
# cardfix() files them.
t_fixsessionp2warm() {
  setup '[]'
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  fswarm ': > "$w.p2warm";' fix fix p2cold
  [ ! -e "$STUB/sessions" ] || fail "the P2 round with fixSession fresh ran a session: $(cat "$STUB/sessions")"
}
# Bug it catches: a warm P2 round whose resume Claude could not find ("No conversation found", an error of no turns:
# fixlost()) ran once more fresh, a cold fix of findings that were to be filed, as session1() had removed .p2warm.
t_fixsessionp2lost() {
  setup '[]'
  # stub: a resumed session ends as the CLI ends one it cannot find, any other ends well
  echo 'case " $* " in *" --resume "*) echo "{\"type\":\"result\",\"is_error\":true,\"num_turns\":0,\"result\":\"No conversation found with session ID: s-warm\"}"; exit 1 ;; esac' > "$STUB/build"
  fswarm ': > "$w.p2warm";' fix fix p2cold
  [ "$(wc -l < "$STUB/sessions")" = 1 ] || fail "the warm P2 round ran a session after its lost resume: $(cat "$STUB/sessions")"
}
# Bug it catches: a try of a warm P2 round after the first (apitries() runs session1() again after a refused try) found
# no .p2warm, which the first try removed, so with the session gone cold it ran a fresh fix in place of filing them.
t_fixsessionp2retry() {
  setup '[]'
  fswarm ': > "$w.p2warm"; session1 "$w" "the fix brief" fix fix > /dev/null || exit 8; rm -f "$w.claudelast";' fix fix p2cold
  [ "$(wc -l < "$STUB/sessions")" = 1 ] || fail "the second try of a warm P2 round ran a session with no warm one to resume: $(cat "$STUB/sessions")"
}
# Bug it catches: a preset could not hold Fix session (PRESETTOP, lib/preset.sh, left fixSession out): its save and
# list refused it as a rule a preset never holds, so the Board's setup and a preset's apply set Resume.
t_fixsessionpreset() {
  setup '[]'
  loop preset save "Fresh fixes" --set '{"fixSession":"fresh"}' > "$T/$CASE/save" 2>&1 || fail "preset save of fixSession fresh failed: $(cat "$T/$CASE/save")"
  loop preset list > "$T/$CASE/list" || fail "preset list failed: $(cat "$T/$CASE/list")"
  [ "$(jq -c '[(.presets[] | select(.id == "fresh-fixes") | .set), [.skipped[].key]]' "$T/$CASE/list")" = '[{"fixSession":"fresh"},[]]' ] \
    || fail "preset list of a saved preset with fixSession fresh: $(cat "$T/$CASE/list")"
  loop preset apply fresh-fixes > "$T/$CASE/apply" 2>&1 || fail "preset apply fresh-fixes failed: $(cat "$T/$CASE/apply")"
  [ "$(jq -r .fixSession "$ST/control.json")" = fresh ] || fail "preset apply fresh-fixes left fixSession: $(jq -c .fixSession "$ST/control.json")"
}
# Bug it catches: perf's fix rounds by session counted a fix line with no fixSession, one before the range or a step
# that is no fix, or gave a wrong count or median of dollars or of seconds with the model (a Claude line's apiSec,
# not its seconds); or it printed a line for a range with no such round.
t_fixsessionperf() {
  setup '[]'
  # A card line of c1 on Claude: <seconds ago> <fixSession or null> <output tokens> <apiSec> <step>. Output tokens
  # alone, so each costs <tokens> at the model's output price.
  fl() { jq -cn --argjson ago "$1" --argjson f "$2" --argjson o "$3" --argjson a "$4" --arg s "${5:-fix}" \
    '{card: "c1", issue: 1, step: $s, time: (now - $ago | floor | todate), tokens: {claude: $o, codex: 0}, result: "ok", sha: "", reason: "",
      model: "claude-opus-5-5", sec: 900, usage: {input: 0, write: 0, write1h: 0, read: 0, output: $o}, stats: {apiSec: $a}}
      + (if $f == null then {} else {fixSession: $f} end)'; }
  # perf --range 24h --json's own function (perf_rangejson(), as commands/perf.sh calls it), with no read of the host:
  # the host's readings (perf_json(): /proc, ps) stubbed, the test-slot pool too (slot_pool, slot_used: the runner's
  # own pool, CONVEYOR_TEST_POOL, is live), and the hook log an empty file of the case's. Output in <file>.
  fsperf() {
    : > "$T/$CASE/hooks.jsonl"
    fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/tuning.sh" && . "$HERE/lib/perf.sh" || exit 9
      perf_json() { echo "{}"; }; slot_pool() { SLOT_N=97; }; slot_used() { echo 41; }
      CONVEYOR_HOOK_FIRE_LOG='"$T/$CASE/hooks.jsonl"' perf_rangejson 24h "$ST/perf.jsonl"'
    [ "$RC" = 0 ] || fail "perf_rangejson 24h failed: $(cat "$T/$CASE/run.out")"
    # Self-heals list. Bug it catches: the case stubbed perf_json() alone, and perf_rangejson() still read the
    # runner's live slot pool: its test slots must be the stub's 41 of 97.
    [ "$(jq -c .pipeline.testSlots "$T/$CASE/run.out")" = '{"active":41,"max":97}' ] \
      || fail "perf_rangejson read a test-slot pool other than the case's stub: $(jq -c .pipeline.testSlots "$T/$CASE/run.out")"
    cp "$T/$CASE/run.out" "$T/$CASE/$1"
  }
  # First a range whose fix rounds name no session (one with none, one before the range, one step that is no fix).
  { fl 18000 null 90000 900; fl 172800 '"fresh"' 90000 900; fl 21600 '"fresh"' 90000 900 build; } >> "$ST/cards.jsonl"
  fsperf none
  [ "$(jq -c 'has("fixRoundsBySession")' "$T/$CASE/none")" = false ] \
    || fail "perf printed fix rounds by session for a range with no fix round that names its session: $(jq -c .fixRoundsBySession "$T/$CASE/none")"
  { fl 3600 '"resume"' 10000 100; fl 7200 '"resume"' 30000 300; fl 10800 '"resume"' 20000 200; fl 14400 '"fresh"' 5000 50; } >> "$ST/cards.jsonl"
  fsperf got
  [ "$(jq -c .fixRoundsBySession "$T/$CASE/got")" = '{"fresh":{"rounds":1,"usdP50":0.1,"aiSecP50":50},"resume":{"rounds":3,"usdP50":0.4,"aiSecP50":200}}' ] \
    || fail "perf's fix rounds by session of 3 resume and 1 fresh rounds in range: $(jq -c .fixRoundsBySession "$T/$CASE/got")"
}

# Fresh cards used to start a worker, and a worker inherited resume even after a switch to fresh.
t_fixsessionwarmfresh() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "${FSWARM//@SEAT@/fix}"'; resume=$(ctl) || exit 8
    fresh=$(jq -c ".fixSession = \"fresh\"" <<<"$resume") || exit 9
    CARDCTL=$fresh
    warmon c7 7 "$w" && [ -z "${kwp:-}" ] && [ ! -e "$w.warm.live" ] || { warmoff; exit 10; }
    CARDCTL=$resume
    FIXWARMPING=1
    jq -c ".end -= 2" "$w.claudelast" > "$w.due" && mv "$w.due" "$w.claudelast" || exit 11
    warmping() {
      echo "$fresh" > "$CONTROL" || return 1
      echo "{\"ok\":true}" >> "$1.warm"
    }
    record() { echo "$3" >> "$w.steps"; }
    warmon c7 7 "$w"
    [ -n "${kwp:-}" ] || exit 12
    wait "${kwp%% *}"
    warmoff
    [ "$(cat "$w.steps")" = warm ] || exit 13
    unset CARDCTL
    warmon c7 7 "$w" && [ -z "${kwp:-}" ] || { warmoff; exit 14; }'
  [ "$RC" = 0 ] || fail "wrong keep-warm behaviour (exit $RC; 10: fresh card started, 12: resume skipped, 13: expected one ping before fresh, 14: live fresh started): $(cat "$T/$CASE/run.out")"
}

# Self-heals list. Bug it catches: warmdue() asked only the fix seat (fixcanresume()), so with a fix seat on another
# model and the testFix seat on the builder's, the session a test fix resumes (session1()) got no keep-warm ping. The
# record is one the testFix seat resumes (FSWARM exits 7 when not), and the fix seat's model is another.
t_fixsessionwarmtestfix() {
  setup '[]'
  jq -c '.fix = {cli: "claude", model: "claude-sonnet-5-5", effort: "high"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" \
    || fail "the control record could not be set"
  fx_in "${FSWARM//@SEAT@/testFix}"'; [ "$(seat fix | jq -r .model)" != "$model" ] || exit 8; ! fixcanresume "$w" || exit 6
    FIXWARMPING=240 warmdue "$w"'
  [ "$RC" = 0 ] && [[ $(tail -n 1 "$T/$CASE/run.out") =~ ^2[0-9]{2}$ ]] \
    || fail "warmdue() gave no ping time for a session only the testFix seat resumes (exit $RC; 8: both seats on one model, 6: the fix seat resumes it too): $(cat "$T/$CASE/run.out")"
}
# Self-heals list. Bug it catches: warmon() kept a keepwarm() still running from the checks before the review, which
# could have spent both its pings, so a long review ended past FIXRESUMEAGE and the fix started cold. The running one
# is a background `tail -f /dev/null` as kwp's process; keepwarm() is stubbed to mark that a new one started.
t_fixsessionwarmreview() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$CONVEYOR_CARDS/c7; tail -f /dev/null & old=$!; kwp="$old $BASHPID c7 7 $w"
    keepwarm() { echo started > "'"$T/$CASE/new"'"; }
    warmon c7 7 "$w"; p=${kwp%% *}; [ "$p" != "$old" ] || { kill "$old"; exit 6; }; wait "$p"
    ! kill -0 "$old" 2>/dev/null || { kill "$old"; exit 5; }'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/new" 2>/dev/null)" = started ] \
    || fail "warmon() for a review kept the keep-warm worker it found running, not a new one with its own two pings (exit $RC; 6: it kept the old one, 5: the old one still ran): $(cat "$T/$CASE/run.out")"
}
# Self-heals list. Bug it catches: claudelast() read the session's tools and route (cltools()) when it ended, so a
# claudeProxy the owner set while the build ran went on record as its route, and the next warm fix on that new route
# resumed it across routes. The build starts with no proxy; the claude stub sets one whose builder role is
# subscription, then names session s-route. Its record's route must be "", the route it started on.
t_fixsessionroutelaunch() {
  setup '[]'
  # The stub simulates an owner changing host settings outside the builder sandbox.
  G=$STUB sandboxstubs
  jq -n '{claudeProxy: {kind: "api", baseUrl: "https://proxy.example.com", roles: {builder: "subscription"}}}' > "$T/$CASE/proxy.json" \
    && jq -cn '{type: "system", subtype: "init", session_id: "s-route"}' > "$T/$CASE/init" || fail "the case's files could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    [ "$(proxyroute)" = "" ] || exit 4
    printf "mkdir -p %q && { cat %q 2>/dev/null || echo {}; } | jq --slurpfile p %q \". + \\\$p[0]\" > %q.new && mv %q.new %q && cat %q\n" \
      "${HOST%/*}" "$HOST" "'"$T/$CASE/proxy.json"'" "$HOST" "$HOST" "$HOST" "'"$T/$CASE/init"'" > "$STUB/build"
    session1 "$w" "the brief" build builder > /dev/null || exit 5
    [ "$(proxyroute)" = subscription ] || exit 6
    jq -c "[.id, .route]" "$w.claudelast"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '["s-route",""]' ] \
    || fail "the record of a build whose proxy changed while it ran does not hold the route it started on (exit $RC; 6: the stub set no proxy): $(cat "$T/$CASE/run.out")"
}
# Self-heals list (cleanup): warmping() read its answer's usage and the session's totals by its own copies of CLCTX and
# CLMU; it shares them now (CLUSE, CLCTXOF, CLMUDEF). Check through the real ping: its stream's last answer that gives a
# usage (a later one gives none) sets the record's ctx (3 + 50 + 7), and mu is the pinged session's last result's, not
# a later result of another session. Build prompt lean sends the ping down the stub's stream path ($STUB/claude-usage).
t_fixsessionwarmping() {
  setup '[]'
  { jq -cn '{type: "system", subtype: "init", session_id: "s-warm"}'
    jq -cn '{type: "assistant", session_id: "s-warm", message: {model: "m", usage: {input_tokens: 3, cache_read_input_tokens: 50, cache_creation_input_tokens: 7}}}'
    jq -cn '{type: "assistant", session_id: "s-warm", message: {model: "m"}}'
    jq -cn '{type: "result", is_error: false, session_id: "s-warm", modelUsage: {m: {inputTokens: 1}}}'
    jq -cn '{type: "result", is_error: false, session_id: "s-other", modelUsage: {m: {inputTokens: 9}}}'; } > "$STUB/claude-usage"
  : > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "${FSWARM//@SEAT@/builder}"'; CARDCTL=$(ctl | jq -c ".buildPrompt = \"lean\"") || exit 8
    warmping "$w" || exit 6; jq -c "[.ctx, .mu]" "$w.claudelast"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '[60,{"m":{"inputTokens":1}}]' ] \
    || fail "a ping's record did not take the context of its last answer with a usage and its own session's totals (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Self-heals list (cleanup): jq/misses.jq parsed times on its own; its secs is ISOTS's ts now. Check through
# cachemisses(): a transcript time with a fraction still reads (a two-day gap: a wait miss of 150 tokens), and one that
# is no time is no gap.
t_fixsessionmisses() {
  setup '[]'
  local w=$T/$CASE/wt a=$T/$CASE/acct d
  mkdir -p "$w" && d=$(cd "$w" && pwd -P | sed 's/[^A-Za-z0-9]/-/g') && mkdir -p "$a/projects/$d" || fail "the case's folders"
  { jq -cn '{type: "assistant", timestamp: "2026-12-01T09:00:00.900Z", message: {id: "m1", usage: {cache_read_input_tokens: 100, cache_creation_input_tokens: 50}}}'
    jq -cn '{type: "assistant", timestamp: "2026-12-03T09:00:01.100Z", message: {id: "m2", usage: {cache_read_input_tokens: 0, cache_creation_input_tokens: 150}}}'
    jq -cn '{type: "assistant", timestamp: "not a time", message: {id: "m3", usage: {cache_read_input_tokens: 0, cache_creation_input_tokens: 70}}}'; } > "$a/projects/$d/s-miss.jsonl"
  { jq -cn '{type: "system", subtype: "init", session_id: "s-miss"}'; jq -cn '{type: "assistant", message: {id: "m2"}}'; jq -cn '{type: "assistant", message: {id: "m3"}}'; } > "$T/$CASE/out"
  fx_in 'CLAUDE_CODE_PROMPT_CACHE_TTL=5m cachemisses "{}" "'"$T/$CASE/out"'" "'"$w"'" "'"$a"'" claude'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '{"misses":{"tool":{"n":0,"tokens":0},"wait":{"n":1,"tokens":150},"prefix":{"n":0,"tokens":0}}}' ] \
    || fail "cachemisses() did not count one wait miss from times with a fraction, or counted a time that does not read (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug (review of card 0): FIX tells a review fix to repeat each Assumed: line that still holds, but a fix that withdrew
# the card's only rejected reading wrote none, and that empty set kept the rejected line in <worktree>.assumed, which
# the next review is told to check. One review pass as card() runs it (jpasses(): the real cardreview() and cardfix(),
# the judge off so the NO-GO stands); the fix session's reply (its brief opens with FIX's heading) has no Assumed: line.
t_fixassumedgone() {
  judging "[$(issue 7 2026-01-01)]" off
  G=$STUB sandboxstubs
  printf '%s\n' '[P1] a.txt:1 the reading is not the issue'"'"'s. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    "jq -cn '{type: \"result\", is_error: false, result: \"Followed the issue: no reading is assumed now.\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build"
  mkdir -p "$T/$CASE/cards" && echo 'Assumed: the long reading: the issue is unclear' > "$T/$CASE/cards/c7.assumed" || fail "the rejected Assumed: line could not be kept"
  jpasses 1
  grep -qF 'no reading is assumed now' "$T/$CASE/cards/c7.out" 2>/dev/null || fail "no review fix session gave its reply: $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/cards/c7.assumed" ] || fail "the review fix's reply with no Assumed: line left the withdrawn line for the next review: $(cat "$T/$CASE/cards/c7.assumed")"
}

# Self-heals entry hce6fdb0816a2. Bug it catches: cardfix() read the fix's reply for its attempts entry from
# <worktree>.out after mutsession(), and a mutation check's resume that failed before it replied had emptied that file
# (session1()), so the entry, which the next fix prompt and a retry's brief show, had no approach. One review pass as
# card() runs it (jpasses()); the mutation check is stubbed to fail, and the resume (its brief holds MUTFIX's heading) exits 1.
t_fixattemptmutfail() {
  judging "[$(issue 7 2026-01-01)]" off
  G=$STUB sandboxstubs
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    '! grep -q "^# The mutation check of your changed test files failed" "$STUB/brief" || exit 1' \
    "jq -cn '{type: \"result\", is_error: false, result: \"Moved the check to line 1.\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  jpasses 1 'mutin() { return 0; }; mutgate() { MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }'
  grep -q '^# The mutation check of your changed test files failed' "$STUB/brief" 2>/dev/null \
    || fail "no mutation resume ran after the fix: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.kind == "fix") | .approach' "$ST/attempts/7.jsonl" 2>/dev/null)" = 'Moved the check to line 1.' ] \
    || fail "the fix round's attempts entry lost the fix's reply after its mutation resume failed: $(cat "$ST/attempts/7.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry h41007b1b8f73. Bug it catches: session1() read cltools() before clbase() and builder() re-read
# proxyenv from $HOST, so a claudeProxy.baseUrl change in that gap ran claude on route B while claudelast() recorded
# route A.
t_fixsessionretryroute() {
  setup '[]'
  G=$STUB sandboxstubs
  jq -n '{claudeProxy: {kind: "proxy", baseUrl: "https://a.example.com", roles: {builder: "proxy"}}}' > "$T/$CASE/a.json" \
    && jq -n '{claudeProxy: {kind: "proxy", baseUrl: "https://b.example.com", roles: {builder: "proxy"}}}' > "$T/$CASE/b.json" \
    && jq -cn '{type: "system", subtype: "init", session_id: "s-rt"}' > "$T/$CASE/init" || fail "the case's files"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    mkdir -p "${HOST%/*}" && cp "'"$T/$CASE/a.json"'" "$HOST" || exit 4
    printf "echo \"\$ANTHROPIC_BASE_URL\" > %q\ncat %q\n" "'"$T/$CASE/build.url"'" "'"$T/$CASE/init"'" > "$STUB/build"
    eval "clbase0() $(declare -f clbase | tail -n +2)"
    clbase() { cp "'"$T/$CASE/b.json"'" "$HOST"; clbase0 "$@"; }
    session1 "$w" "the brief" build builder > "$T/$CASE/s1.out" || { cat "$T/$CASE/s1.out" "$w.err" >&2; exit 5; }
    printf "%s %s\n" "$(jq -r ".route.baseUrl" "$w.claudelast")" "$(cat "'"$T/$CASE/build.url"'")"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'https://a.example.com https://a.example.com' ] \
    || fail "builder() re-read a changed proxy route after cltools() (exit $RC; want a a): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h41007b1b8f73. Bug it catches: warmping() checked the route with cltools() and then called proxyenv
# which re-read $HOST, so a claudeProxy.baseUrl change in that gap sent the ping to route B after passing route A.
t_fixsessionwarmpingroute() {
  setup '[]'
  jq -n '{claudeProxy: {kind: "proxy", baseUrl: "https://a.example.com", roles: {builder: "proxy"}}}' > "$T/$CASE/a.json" \
    && jq -n '{claudeProxy: {kind: "proxy", baseUrl: "https://b.example.com", roles: {builder: "proxy"}}}' > "$T/$CASE/b.json" || fail "the case's files"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'mkdir -p "${HOST%/*}" && cp "'"$T/$CASE/a.json"'" "$HOST" || exit 4
    '"${FSWARM//@SEAT@/builder}"'; CARDCTL=$(ctl | jq -c ".buildPrompt = \"lean\"") || exit 8
    printf "echo \"\$ANTHROPIC_BASE_URL\" > %q\n" "'"$T/$CASE/ping.url"'" > "$STUB/build"
    eval "cltools0() $(declare -f cltools | tail -n +2)"
    cltools() { local o; o=$(cltools0 "$@") || return; cp "'"$T/$CASE/b.json"'" "$HOST"; printf "%s\n" "$o"; }
    warmping "$w" || true
    cat "'"$T/$CASE/ping.url"'"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'https://a.example.com' ] \
    || fail "warmping() re-read a changed proxy route after its route check (exit $RC; want a): $(cat "$T/$CASE/run.out")"
}
