#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"

# The private review home was visible only to codexreview, losing Work now context and stopped usage.
t_codexreviewreaders() {
  [[ $OSTYPE == linux* ]] || return 0
  cxroundsetup
  fx_wt : a.txt base
  mkfifo "$STUB/ready" "$STUB/resume" || fail "review barriers"
  cat > "$STUB/review-cmd" <<'EOF'
unset CXTESTHOME
cxstart th-7 900 100 8 || exit 1
roll=$(cxrollof th-7)
echo '{"type":"token_usage_record","payload":{"usage":{"input_tokens":30,"cached_input_tokens":10}}}' >> "$roll"
echo '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"cached_input_tokens":60},"total_token_usage":{"input_tokens":920,"cached_input_tokens":100,"output_tokens":8}}}}' >> "$roll"
echo ready > "$STUB/ready"
read -r _ < "$STUB/resume"
EOF
  # Read outside the review shell after the token count, before apitries removes its private folder.
  fx_in '. "$HERE/lib/busy.sh" || exit 1
    record c7 7 start ok "{\"of\":\"review\"}" || exit 2
    exec {ready}<>"$STUB/ready" {resume}<>"$STUB/resume"
    REVIEW_TIMEOUT=30 apitries "$FXWT" review "$FXWT.events" codexreview "$FXWT" brief instructions cx-1 low &
    pid=$!
    read -r -t 15 -u "$ready" _ && busy_context "$CARDS" c7 > "$STUB/context" && stopped c7 7
    rc=$?
    echo resume >&"$resume"
    wait "$pid" && exit "$rc"'
  [ "$RC" = 0 ] && jq -e '. == {tokens:100,cacheHitPct:60}' "$STUB/context" >/dev/null &&
    jq -se 'any(.[]; .step == "review" and .result == "stopped" and .tokens.codex == 828 and
      .cacheFirst == {input:30,cached:10})' "$ST/cards.jsonl" >/dev/null ||
    fail "private Codex review context or stopped usage: $(cat "$STUB/context" "$ST/cards.jsonl" "$T/$CASE/run.out")"
}

# Codex's own sandbox cannot start inside the builder's bwrap, so each command of a build cost a call of its approval
# reviewer (209 reviewer sessions on 2026-12-28).
t_codexnoreviewer() {
  [[ $OSTYPE == linux* ]] || return 0
  cxroundsetup
  fx_wt : b.txt one
  cat > "$STUB/cx-cmd" <<'EOF'
printf '%s\n' "$*" > "$STUB/cx-line"
echo two >> a.txt
cxstart th-1 100 60 7
echo '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":7}}'
EOF
  fx_in 'cardsettings "$FXWT.settings" && session "$FXWT" "Build issue 7."'
  [ "$RC" = 0 ] && grep -qF -- '--dangerously-bypass-approvals-and-sandbox' "$STUB/cx-line" &&
    ! grep -qE 'approvals_reviewer|workspace-write' "$STUB/cx-line" && grep -qF 'hooks.PreToolUse=' "$STUB/cx-line" ||
    fail "a Codex build asks its approval reviewer or lost the guard hook: $(cat "$STUB/cx-line" "$T/$CASE/run.out")"
}

# A build and fix used to load personal instructions and hooks. Renewing the login must reach the same thread.
t_codexcardhome() {
  unset CONVEYOR_CODEX_LOGIN_HOME
  cxwarm 'echo renewed > "$CODEX_HOME/new"; mv "$CODEX_HOME/new" "$CODEX_HOME/auth.json"'
  [ "$(cat "$STUB/cx-homes")" = "$(printf '%s\n' "$CXTESTHOME first" "$CXTESTHOME renewed")" ] &&
    [ "$(readlink "$CXTESTHOME/auth.json")" = "$CODEX_HOME/auth.json" ] &&
    [ ! -e "$CXTESTHOME/AGENTS.md" ] && [ ! -e "$CXTESTHOME/hooks.json" ] &&
    [ -f "$CODEX_HOME/AGENTS.md" ] && [ -f "$CODEX_HOME/hooks.json" ] &&
    [ "$(jq -r .resumedFix "$T/$CASE/fix")" = true ] || fail "wrong Codex home or login: $(cat "$STUB/cx-homes")"
}

# Losing the old rollout on upgrade would send a resumed fix to an empty home.
t_codexoldhome() {
  unset CONVEYOR_CODEX_LOGIN_HOME
  cxwarm 'mv "$CXHOME/sessions/2026/"*.jsonl "$CODEX_HOME/sessions/2026/" || exit 7'
  [ "$(tail -1 "$STUB/cx-homes")" = "$CODEX_HOME first" ] &&
    [ "$(jq -r .resumedFix "$T/$CASE/fix")" = true ] || fail "the fix lost the pre-upgrade thread: $(cat "$STUB/cx-homes")"
}

# Charging the build again on resume would price the fix at $0.045 instead of $0.015.
t_codexhomeprice() {
  cxroundsetup
  seatset model gpt-6.1-sol
  cat > "$STUB/cx-cmd" <<'EOF'
if [[ " $* " == *" resume th-1 "* ]]; then set -- 15000 1500; else set -- 10000 1000; fi
cxstart th-1 "$1" 0 "$2"
echo '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":5000}}}}' >> "$(cxrollof th-1)"
echo '{"type":"item.completed","item":{"type":"agent_message","text":"done"}}'
echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":$1,\"cached_input_tokens\":0,\"cache_write_input_tokens\":0,\"output_tokens\":$2}}"
EOF
  fx_wt : a.txt base
  fx_in 'echo "{}" > "$FXWT.settings"
    for step in build fix; do
      fields=$(session1 "$FXWT" brief "$step" "${step/build/builder}") && record c7 7 "$step" ok "$fields" || exit 1
      jq -s --arg s "$step" "map(select(.step == \$s))" "$ST/cards.jsonl" | stepsusd
    done > "$T/$CASE/prices"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/prices")" = $'0.03\n0.015' ] ||
    fail "wrong build and resumed fix prices: $(cat "$T/$CASE/prices" "$T/$CASE/run.out"); $(st .usage)"
}

# A completed fix used to charge every earlier turn again. These are the token_count totals at three
# successive task_complete events in a Codex exec 0.179.0 rollout, with the thread id replaced.
t_codexrounds() {
  cxroundsetup
  cat > "$STUB/cx-cmd" <<'EOF'
echo "$*" >> "$STUB/cx-calls"
case $(wc -l < "$STUB/cx-calls") in
  *1) set -- 111549 87414 3874 ;;
  *2) set -- 154936 119729 11527 ;;
  *3) set -- 1306051 1229830 16534 ;;
esac
cxstart th-1 "$@"
echo '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":5000}}}}' >> "$(cxrollof th-1)"
echo '{"type":"item.completed","item":{"type":"agent_message","text":"done"}}'
echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":$1,\"cached_input_tokens\":$2,\"cache_write_input_tokens\":0,\"output_tokens\":$3}}"
EOF
  fx_wt : a.txt base
  fx_in 'w=$CONVEYOR_CARDS/c7; echo "{}" > "$w.settings"
    for step in build fix fix; do
      linefields=$(session1 "$w" brief "$step" "${step/build/builder}") || { echo "$linefields"; head -c 500 "$w.spent" "$w.err" "$w.out"; exit 2; }
      record c7 7 "$step" ok "$linefields" || exit 3
      rm -f "$(cxrollof th-1)"
    done
    jq -e ".cxTotal.input_tokens == 1306051" "$w.claudelast" &&
      jq -e ".total.input_tokens == 154936" "$w.out.cxbase"'
  [ "$RC" = 0 ] && jq -se 'map(select(.card == "c7")) |
    map(.resumedFix) == [null,true,true] and (map(.usage.input) | add) == 76221 and
    (map(.usage.read) | add) == 1229830 and (map(.usage.output) | add) == 16534' "$ST/cards.jsonl" >/dev/null ||
    fail "resumed card lines did not sum to the last thread total: $(cat "$T/$CASE/run.out"); $(st .usage)"
}

# Turn-only versions must keep a smaller part and a larger turn proved by the running count.
t_codexturnonly() {
  local base='{"id":"th","total":{"input_tokens":100,"cached_input_tokens":50,"cache_write_input_tokens":10,"output_tokens":5}}' run
  for run in null '{"input_tokens":300,"cached_input_tokens":150,"cache_write_input_tokens":30,"output_tokens":15}'; do
    printf '%s\n' '{"type":"thread.started","thread_id":"th"}' \
      "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":200,\"cached_input_tokens\":100,\"cache_write_input_tokens\":20,\"output_tokens\":$([ "$run" = null ] && echo 4 || echo 10)}}" |
      jq -Rne --arg m cx --arg e low --argjson s 0 --argjson cxb "$base" --argjson run "$run" \
        "$CPDEFS$CODEXUSAGE$(<"$SRC/jq/codexread.jq")"' | .usage == {input:80,read:100,write:20,write1h:0,output:(if $run == null then 4 else 10 end)}' >/dev/null ||
      fail "turn usage reduced with running total $run"
  done
}

# A cut-off turn with a stale rollout must not subtract tokens from the card or rewind the saved total.
t_codexstaletotal() {
  echo '{"type":"thread.started","thread_id":"th"}' |
    jq -Rne --arg m cx --arg e low --argjson s 0 --argjson cxb '{"id":"th","total":{"input_tokens":100}}' \
      --argjson run '{"input_tokens":90}' "$CPDEFS$CODEXUSAGE$(<"$SRC/jq/codexread.jq")"' |
        .usage == null and .cxThread.total.input_tokens == 100 and (.unread | contains("below"))' >/dev/null ||
    fail "stale rollout reduced the thread total"
}

# The retry used to bill the stalled try twice and leave impossible per-call counts off self-heals.
t_codexstallcount() {
  local tune_stall='watch() {
    WAITLOST="" WAITSAID=""
    wait "$1"
    if [ -e "$w.stalled" ]; then rm -f "$w.stalled"; else echo now > "$w.stalled"; fi
  }
  REVIEW_PAUSE=0
  fixrun() {
    session1 "$@" || return 1
    jq -e ".finding | contains(\"Codex counting fault\")" "$SELFHEALS" >/dev/null
  }'
  cxwarm "$tune_stall"'
    cat > "$STUB/cx-resume" <<EOF
if [ -e "$w.stalled" ]; then i=22000; else i=10000; fi
cxstart th-1 \$i 4000 100
echo "{\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"token_count\\",\\"info\\":{\\"model_context_window\\":11000}}}" >> "$(cxrollof th-1)"
echo "{\\"type\\":\\"item.completed\\",\\"item\\":{\\"type\\":\\"agent_message\\"}}"
echo "{\\"type\\":\\"turn.completed\\",\\"usage\\":{\\"input_tokens\\":\$i,\\"cached_input_tokens\\":4000,\\"output_tokens\\":100}}"
exit 0
EOF'
  jq -e '.resumed == 1 and .usage.input == 13000 and .usage.read == 0' "$T/$CASE/fix" >/dev/null ||
    fail "stalled try counted twice: $(cat "$T/$CASE/fix")"
}

codexreadok() {
  local want=$1 got
  shift
  got=$(printf '%s\n' "$@" | jq -Rn --arg m cx-1 --arg e low --argjson s 1 --argjson run null "$CPDEFS$(<"$SRC/jq/codexusage.jq")$(<"$SRC/jq/codexread.jq") | .ok")
  [ "$got" = "$want" ] || fail "Codex ok was $got, expected $want for $*"
}

# A stalled first try made the second try's tokens look like the whole judge cost.
t_judgestallspend() {
  setup '[]'
  fx_wt : b.txt one
  fx_in 'REVIEW_PAUSE=0
    judgerun() {
      if [ ! -e "$1.stalled" ]; then echo stopped > "$1.stalled"; return 1; fi
      rm "$1.stalled"
      echo accepted > "$1.judge"
      echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":100,\"cached_input_tokens\":60,\"output_tokens\":7}}" > "$1.judge.events"
    }
    j=$(CALLSTEP=sort CALLSEAT="{\"agent\":\"codex\",\"model\":\"gpt-a\",\"effort\":\"medium\"}" judgecall "$FXWT" instructions brief) || exit 8
    reviewlines c7 7 ok "{\"judge\":$j}" || exit 9
    cardsteps c7 > "$STUB/steps" && jq -cs "$SPENTSTEPS" "$ST/cards.jsonl" > "$STUB/jqsteps"'
  [ "$RC" = 0 ] && jq -se 'length == 2 and all(.[]; [.[] | select(.step == "judge")] |
    length == 1 and .[0].usage.output == 7 and (.[0].unread | contains("stalled")))' "$STUB/steps" "$STUB/jqsteps" >/dev/null \
    || fail "judge retry lost its usage or the stall warning (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -se 'length == 1 and .[0].step.usage.output == 7 and (.[0].step.unread | contains("stalled"))' "$ST/heals-spend.jsonl" >/dev/null \
    || fail "Self-heals saved the second try as the whole cost before marking the stall"
}

# Bug it catches (#4530): a stalled first judge try with readable tokens was discarded, and reusing s0 would double-count sec.
# Also checks that a model switch across tries places try 1 in alsoUsed for pricing compatibility.
t_judgestallfold() {
  setup '[]'
  fx_wt : b.txt one
  fx_in 'REVIEW_PAUSE=0
    judgerun() {
      if [ ! -e "$1.stalled" ]; then
        echo stopped > "$1.stalled"
        echo "gpt-a" > "$1.rv/model"
        echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":50,\"cached_input_tokens\":10,\"output_tokens\":3}}" > "$1.judge.events"
        SECONDS=$((SECONDS + 20)); return 1
      fi
      rm "$1.stalled"
      echo "gpt-a" > "$1.rv/model"
      echo accepted > "$1.judge"
      echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":100,\"cached_input_tokens\":60,\"output_tokens\":7}}" > "$1.judge.events"
      SECONDS=$((SECONDS + 5))
    }
    j=$(CALLSTEP=sort CALLSEAT="{\"agent\":\"codex\",\"model\":\"gpt-a\",\"effort\":\"medium\"}" judgecall "$FXWT" instructions brief) || exit 8
    printf "%s\n" "$j" > "$STUB/j1"
    judgerun() {
      if [ ! -e "$1.stalled" ]; then
        echo stopped > "$1.stalled"
        echo "gpt-a" > "$1.rv/model"
        echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":40,\"cached_input_tokens\":0,\"output_tokens\":2}}" > "$1.judge.events"
        SECONDS=$((SECONDS + 10)); return 1
      fi
      rm "$1.stalled"
      echo "gpt-b" > "$1.rv/model"
      echo accepted > "$1.judge"
      echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":80,\"cached_input_tokens\":20,\"output_tokens\":6}}" > "$1.judge.events"
      SECONDS=$((SECONDS + 4))
    }
    j2=$(CALLSTEP=sort CALLSEAT="{\"agent\":\"codex\",\"model\":\"gpt-a\",\"effort\":\"medium\"}" judgecall "$FXWT" instructions brief) || exit 9
    printf "%s\n" "$j2" > "$STUB/j2"
    reviewlines c7 7 ok "{\"judge\":$j2}" || exit 10
    cardsteps c7 > "$STUB/steps" && jq -cs "$SPENTSTEPS" "$ST/cards.jsonl" > "$STUB/jqsteps"'
  [ "$RC" = 0 ] || fail "judgecall stall fold failed (rc $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.usage.output == 10 and .tokens.codex == 90 and .sec == 25 and (.unread == null) and .firstTry.spent.usage.output == 3' "$STUB/j1" >/dev/null \
    || fail "same-model stalled try 1 did not fold cleanly without double-counting sec: $(cat "$STUB/j1")"
  jq -e '.model == "gpt-b" and .sec == 14 and (.alsoUsed | length == 1 and .[0].model == "gpt-a" and .[0].usage.output == 2) and (.unread | type == "string")' "$STUB/j2" >/dev/null \
    || fail "model-switched stalled try 1 did not move into alsoUsed: $(cat "$STUB/j2")"
  jq -se 'length == 2 and .[0].step.step == "judge" and .[0].step.of == "sort" and .[0].step.usage.output == 10 and .[1].step.of == "sort" and (.[1].step.alsoUsed | length == 1 and .[0].model == "gpt-a" and .[0].usage.output == 2) and (.[1].step.unread | type == "string")' "$ST/heals-spend.jsonl" >/dev/null \
    || fail "heals-spend.jsonl did not keep folded sort spend with of=sort and alsoUsed: $(cat "$ST/heals-spend.jsonl")"
  jq -se 'length == 2 and all(.[]; [.[] | select(.step == "judge")] | length == 1 and .[0].model == "gpt-b" and (.[0].alsoUsed | length == 1 and .[0].model == "gpt-a" and .[0].usage.output == 2) and (.[0].unread | type == "string"))' "$STUB/steps" "$STUB/jqsteps" >/dev/null \
    || fail "reviewjudge/SPENTSTEPS/pyview dropped alsoUsed from judge step: $(cat "$STUB/steps" "$STUB/jqsteps")"
}

# Bug it catches (#4530 E2): when try 2's judgetry() failed to start (no .model), judgefold() set .model //= $m
# after BOTHTRIES, turning try 1 into a false model-switch unread/alsoUsed and dropping .usage, and skipping healsspend.
t_judgestallstartfail() {
  setup '[]'
  fx_wt : b.txt one
  fx_in 'REVIEW_PAUSE=0
    judgerun() {
      echo stopped > "$1.stalled"
      echo "gpt-a" > "$1.rv/model"
      echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":40,\"cached_input_tokens\":0,\"output_tokens\":4}}" > "$1.judge.events"
      SECONDS=$((SECONDS + 12)); return 1
    }
    orig_judgetry=$(declare -f judgetry)
    eval "${orig_judgetry/judgetry ()/orig_judgetry ()}"
    judgetry() {
      if [ -e "$1.stalled" ]; then
        jq -cn "{failed: \"retry could not start\"}"
        return 1
      fi
      orig_judgetry "$@"
    }
    j=$(CALLSTEP=sort CALLSEAT="{\"agent\":\"codex\",\"model\":\"gpt-a\",\"effort\":\"medium\"}" judgecall "$FXWT" instructions brief); jrc=$?
    printf "%s\n" "$j" > "$STUB/j"
    [ "$jrc" = 1 ]'
  [ "$RC" = 0 ] || fail "judgecall did not return 1 when try 2 failed to start (rc $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.model == "gpt-a" and .usage.output == 4 and .tokens.codex == 44 and (.alsoUsed == null) and .unread == "the token usage of the last attempt could not be read" and .failed == "retry could not start"' "$STUB/j" >/dev/null \
    || fail "try 2 start failure lost try 1 usage or reported a false model switch: $(cat "$STUB/j")"
  jq -se 'length == 1 and .[0].step.step == "judge" and .[0].step.of == "sort" and .[0].step.model == "gpt-a" and .[0].step.usage.output == 4 and (.[0].step.alsoUsed == null) and .[0].step.unread == "the token usage of the last attempt could not be read"' "$ST/heals-spend.jsonl" >/dev/null \
    || fail "heals-spend.jsonl missed stalled try 1 when try 2 failed to start: $(cat "$ST/heals-spend.jsonl")"
  # Bug it catches (#4530 E2, family-name seat): when try 1 resolves Codex family name "sol" to "gpt-6.2-sol" and try 2
  # fails pre-launch with no .model, judgefold() filled .model from raw seat "sol" instead of $f.spent.model, triggering
  # a false model-switch unread/alsoUsed and dropping .usage.
  fx_in 'REVIEW_PAUSE=0
    rm -f "$FXWT.stalled" "$ST/heals-spend.jsonl"
    judgerun() {
      echo stopped > "$1.stalled"
      echo "gpt-6.2-sol" > "$1.rv/model"
      echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":40,\"cached_input_tokens\":0,\"output_tokens\":4}}" > "$1.judge.events"
      SECONDS=$((SECONDS + 12)); return 1
    }
    orig_judgetry=$(declare -f judgetry)
    eval "${orig_judgetry/judgetry ()/orig_judgetry ()}"
    judgetry() {
      if [ -e "$1.stalled" ]; then
        jq -cn "{failed: \"codexmodel failed after proxy drop\"}"
        return 1
      fi
      orig_judgetry "$@"
    }
    j=$(CALLSTEP=sort CALLSEAT="{\"agent\":\"codex\",\"model\":\"sol\",\"effort\":\"medium\"}" judgecall "$FXWT" instructions brief); jrc=$?
    printf "%s\n" "$j" > "$STUB/jf"
    [ "$jrc" = 1 ]'
  [ "$RC" = 0 ] || fail "judgecall did not return 1 for family-name seat when try 2 failed to start (rc $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.model == "gpt-6.2-sol" and .usage.output == 4 and .tokens.codex == 44 and (.alsoUsed == null) and .unread == "the token usage of the last attempt could not be read" and .failed == "codexmodel failed after proxy drop"' "$STUB/jf" >/dev/null \
    || fail "family-name try 2 start failure triggered false model switch or lost resolved model: $(cat "$STUB/jf")"
}

t_codexcheckjudge() {
  # A missing nested copy hid the paired judge's checks from both spend readers.
  setup '[]'
  fx_wt : b.txt one
  fx_in 'd=$T/$CASE
    f=$(jq -cn "{of: \"review\", sec: 2, stats: {approvals: {parts: [{checks: 3}]}}}")
    record c7 7 judge ok "$f"
    record c7 7 review ok "$(jq -cn "{judge: {sec: 2, stats: {approvals: {missing: true}}}}")"
    pyview steps < "$ST/cards.jsonl" > "$d/steps" &&
      jq -cs "$SPENTSTEPS" "$ST/cards.jsonl" > "$d/jqsteps"'
  [ "$RC" = 0 ] && jq -se 'length == 2 and all(.[]; [.[] | select(.step == "judge") | .stats.approvals.parts[].checks] == [3])' \
    "$T/$CASE/steps" "$T/$CASE/jqsteps" >/dev/null || fail "paired judge checks: $(cat "$T/$CASE/run.out")"
}

# A resumed turn counted the build's checks, and a step above one in four never reached self-heals.
t_codexchecks() {
  setup '[]'
  fx_wt : b.txt one
  export CODEX_HOME=$T/$CASE/codex-home
  local d=$CODEX_HOME/sessions
  mkdir -p "$d"
  echo GO > "$STUB/codex-answer"
  jq -cn '{type:"thread.started",thread_id:"th-7"},
    (range(4) | {type:"item.completed",item:{type:"command_execution"}}),
    {type:"turn.completed",usage:{input_tokens:100,cached_input_tokens:60,output_tokens:7}}' > "$STUB/codex-usage"
  jq -cn '("old","now") | {timestamp:"2026-01-01T00:00:00Z",payload:{type:"task_started",turn_id:.}}' > "$d/rollout-test-th-7.jsonl"
  jq -cn '{payload:{thread_source:"guardian_review",parent_thread_id:"th-7"}},
    (["old","now"][] | {payload:{type:"task_started",turn_attribution:{parent_turn_id:.}}},
      {type:"turn_context",payload:{model:"codex-auto-review"}},
      {payload:{type:"token_count",info:{total_token_usage:{input_tokens:(if . == "old" then 100 else 170 end),output_tokens:5}}}},
      {payload:{role:"user",content:[{text:">>> APPROVAL REQUEST START\n"},{text:"Planned action JSON:\n"},
        {text:({tool:"apply_patch",patch:"private"}|tojson)}]}})' > "$d/rollout-test-guardian.jsonl"
  fx_in 'REVIEW_TIMEOUT=60
    f=$(codexreview "$FXWT" brief instructions cx-1 low) &&
      record c7 7 review ok "$f" &&
      p=$(jq -cn "{stats:{approvals:{checks:2,commands:1,causes:{patch:2}}},sec:1}") &&
      f=$(jq -c --argjson p "$p" "$APIFOLD" <<<"$f") &&
      record c7 7 fix ok "$f" &&
      record c7 7 blocked blocked "$(jq -c "{reason: \"failed\", spent: (. + {step: \"build\"})}" <<<"$f")"'
  [ "$RC" = 0 ] && [ "$(st '(.spent // .).stats.approvals.checks')" = $'1\n3\n3' ] &&
    [ "$(st '(.spent // .).stats.approvals.parts[0].usage.input')" = $'70\n70\n70' ] &&
    jq -se 'length == 2 and (.[0].finding | contains("fix")) and (.[1].finding | contains("build"))
      and all(.[].finding; contains("3 approval checks for 5 commands") and contains("patch") and (contains("private")|not))' "$ST/selfheals.jsonl" >/dev/null \
    || fail "Codex review threshold or retry count: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl" "$ST/selfheals.jsonl")"
}

# A turn hid the first request's cache miss and both judges lost cacheFirst on the way to the record.
t_reviewcachefirst() {
  setup '[]'
  echo GO > "$STUB/codex-answer"
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":7}}' \
    '{"type":"turn.completed","usage":{"input_tokens":20,"cached_input_tokens":10,"output_tokens":2}}' > "$STUB/codex-usage"
  echo '{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":120,"cached_input_tokens":70,"output_tokens":9}}}}' > "$STUB/total"
  printf '%s\n' '{"type":"token_usage_record","payload":{"usage":{"input_tokens":30,"cached_input_tokens":0}}}' \
    '{"type":"token_usage_record","payload":{"usage":{"input_tokens":70,"cached_input_tokens":60}}}' > "$STUB/requests"
  printf '%s\n' '{"type":"assistant","message":{"model":"m","usage":{"input_tokens":2,"cache_read_input_tokens":8,"cache_creation_input_tokens":3,"output_tokens":1}}}' \
    '{"type":"result","subtype":"success","usage":{"input_tokens":8,"cache_read_input_tokens":18,"cache_creation_input_tokens":3,"output_tokens":4}}' > "$STUB/claude-usage"
  fx_in 'w=$CARDS/c7
    git -C "$MAIN" worktree add -q --detach "$w" || exit 1
    rollout() {
      [ "$source" != missing ] || return 0
      if [ "$source" = partial ]; then cat "$STUB/requests" > "$w.roll"
      else
        cat "$STUB/total" > "$w.roll"
        if [ "$source" = requests ]; then cat "$STUB/requests" >> "$w.roll"; fi
      fi
      echo "$w.roll"
    }
    judgerun() { cat "$STUB/$agent-usage" > "$1.judge.events"; }
    model=cx-1 effort=low agent=codex s0=$SECONDS REVIEW_TIMEOUT=60
    for source in requests missing total stopped partial claude; do
      if [ "$source" = claude ]; then agent=claude model=m
      else
        if [ "$source" = stopped ]; then : > "$STUB/codex-usage"; fi
        codexreview "$w" brief instructions cx-1 low > "$w.result" || {
          [ ! -s "$STUB/codex-usage" ] || exit 1
          cat "$w.spent" > "$w.result"
        }
        jq -c "if has(\"cacheFirst\") then .cacheFirst else false end" "$w.result" >> "$STUB/first"
      fi
      judgetry "$w" instructions brief || exit 1
      reviewlines c7 7 ok "$(jq -cn --argjson j "$f" "{judge: \$j}")" || exit 1
    done'
  [ "$RC" = 0 ] || fail "review or judge failed: $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "reviewlines with Codex and Claude judges"
  local want='[{"input":30,"cached":0},{"input":100,"cached":60},{"input":100,"cached":60},false,{"input":30,"cached":0}]'
  jq -se --argjson want "$want" '. == $want' "$STUB/first" >/dev/null || fail "Codex review first requests: $(cat "$STUB/first")"
  jq -se --argjson want "$want" '[.[] | select(.step == "judge") | if has("cacheFirst") then .cacheFirst else false end] == $want + [{read:8,write:3}]' "$ST/cards.jsonl" >/dev/null \
    || fail "judge first requests: $(st 'select(.step == "judge")')"
}

# A review lost its sign-in after spending tokens, but the last error never reached the pause or resume record.
t_reviewrefresh() {
  setup '[]'
  : > "$STUB/codex-answer"
  echo 1 > "$STUB/codex-rc"
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":7}}' \
    '{"type":"turn.failed","error":{"message":"Your access token could not be refreshed. Please sign in again."}}' > "$STUB/codex-usage"
  fx_in 'w=$CARDS/c7-7
    git -C "$MAIN" worktree add -q --detach "$w" || exit 1
    rc=0
    REVIEW_TIMEOUT=60 codexreview "$w" brief instructions cx-1 low || rc=$?
    [ "$rc" = 2 ]'
  [ "$RC" = 0 ] && grep -q '^the Codex sign-in was refused' "$T/$CASE/run.out" \
    && jq -e '.start.signin and .start.seat == "reviewer"' "$T/$CASE/cards/c7-7.spent" >/dev/null \
    && jq -e '.mode == "pause" and .signin != null' "$ST/control.json" >/dev/null \
    || fail "Codex review did not pause for sign-in: $(cat "$T/$CASE/run.out")"
}

# A recovered disconnect blocked a completed build. Only a later completion clears a reconnect.
t_codexreadreconnect() {
  local reconnect='{"type":"error","message":"Reconnecting... 1/5 (stream disconnected before completion)"}'
  local done='{"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":1}}'
  local failed='{"type":"turn.failed"}'
  codexreadok true "$reconnect" "$done"
  codexreadok false '{"type":"error","message":"quota exceeded"}' "$done"
  codexreadok false "$done" "$reconnect"
  codexreadok false "$reconnect" "$failed"
  codexreadok false "$done" "$failed"
}

# Writes used to count as fresh input. An overfull turn must not reduce another turn's fresh input.
t_codexreadwrites() {
  setup '[]'
  local d=$T/$CASE
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":6,"output_tokens":1}}' > "$d/absent"
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":5,"cached_input_tokens":4,"cache_write_input_tokens":3,"output_tokens":2}}' \
    '{"type":"turn.completed","usage":{"input_tokens":13,"cached_input_tokens":6,"cache_write_input_tokens":2,"output_tokens":3}}' > "$d/writes"
  fx_in 'for reader in "$CODEXREAD" "$REVIEWREAD"; do
    for file in absent writes; do
      jq -cRn --arg m cx-1 --arg e low --argjson s 1 --argjson run null "$reader | [.usage.input,.usage.write,.tokens.codex,.stats.cacheHit]" "$T/$CASE/$file"
    done
  done'
  local want='[4,0,5,0.6]
[5,5,15,0.5]'
  [ "$(cat "$d/run.out")" = "$want"$'\n'"$want" ] || fail "Codex session and review [input,write,tokens,hit] without and with writes: $(cat "$d/run.out")"
}

# Self-heals entry hf1f9d740291d. Bug it catches: watch() subtracted only cached_input_tokens and hardcoded write: 0 for
# both Codex turn.completed events and rollout running totals, disagreeing with CODEXREAD when cache_write_input_tokens
# is reported. A resumed turn must also exclude the base from both live sources.
t_codexwatchwrites() {
  setup '[]'
  local d=$T/$CASE
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'd="'"$d"'"; LIVE=0.01
    mkfifo "$d/go" || exit 3
    sleep() { if [ -e "$d/stop" ]; then rm -f "$d/stop"; echo ok > "$d/go"; else : > "$d/stop"; fi; }
    cat > "$d/roll.jsonl" <<EOF
{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":23,"cached_input_tokens":10,"cache_write_input_tokens":3,"output_tokens":5}}}}
EOF
    rollout() { echo "$d/roll.jsonl"; }
    echo "{\"type\":\"thread.started\",\"thread_id\":\"th\"}" > "$d/out"
    echo "{\"id\":\"th\",\"total\":{\"input_tokens\":10,\"cached_input_tokens\":4,\"cache_write_input_tokens\":1,\"output_tokens\":2}}" > "$d/out.cxbase"
    rm -f "$d/stop"
    ( read -r _ < "$d/go" ) & p=$!
    watch "$p" "$d/out" "$d/live1" build cx-1 codex low codex
    u1=$(jq -c ".usage" <<<"$WATCHED")
    rollout() { :; }
    echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":23,\"cached_input_tokens\":10,\"cache_write_input_tokens\":3,\"output_tokens\":5}}" >> "$d/out"
    rm -f "$d/stop"
    ( read -r _ < "$d/go" ) & p=$!
    watch "$p" "$d/out" "$d/live2" build cx-1 codex low codex
    u2=$(jq -c ".usage" <<<"$WATCHED")
    u3=$(liveusage | jq -c "$CODEXUSAGE[.] | codexusage | {input, write, write1h: 0, read, output}")
    printf "%s\n%s\n%s\n" "$u1" "$u2" "$u3" > "$d/usage"'
  local want='{"input":5,"write":2,"write1h":0,"read":6,"output":3}'
  [ "$RC" = 0 ] && [ "$(cat "$d/usage")" = "$want"$'\n'"$want"$'\n'"$want" ] \
    || fail "watch() or liveusage() for Codex rollout and turn.completed disagreed with codexusage (exit $RC): $(cat "$d/usage" "$d/run.out")"
}

# Bug caught: concurrent Codex cards shared one card home and auth.json symlink, cxcardargs overwrote a regular-file
# auth.json, rollout()/seatroute() ignored .acct/CXACCT (cross-account resume or missing rollout), or auxiliary Codex
# callers bypassed cxcardargs() and fell back to default ~/.codex.
t_codexmultiaccount() {
  export HOME=$T/$CASE/home XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor"
  unset CONVEYOR_CODEX_LOGIN_HOME
  cxroundsetup
  local cred=$HOME/.codex-second
  mkdir -p -m 700 "$cred" && printf '{"tokens":{"account_id":"acct-2"}}\n' > "$cred/auth.json" && chmod 600 "$cred/auth.json"
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  jq -n '{codexAccounts: [{name: "second", home: "~/.codex-second"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  # stub: records CODEX_HOME and argv per caller tag without launching real Codex.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in "exec --help") echo "      --dangerously-bypass-hook-trust"; exit 0 ;; debug) exit 1 ;; esac
printf "%s\t%s\n" "${TAG:-?}" "$CODEX_HOME" >> "$STUB/caller-homes"
printf "%s\t%s\n" "${TAG:-?}" "$*" >> "$STUB/caller-args"
case " $* " in *" -o "*) p=; for a in "$@"; do [ "$p" != -o ] || echo ok > "$a"; p=$a; done ;; esac
echo '{"type":"thread.started","thread_id":"th-'"${TAG:-x}"'"}'
echo '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":2}}'
EOF
  chmod +x "$STUB/codex"
  fx_in '
    # 1. Concurrent default and second homes have independent auth.json symlinks and sessions/ dirs.
    ( CXACCT= cxcardargs && echo "$CODEX_HOME|$(readlink "$CODEX_HOME/auth.json")" ) > "$T/$CASE/h1" &
    ( CXACCT=second cxcardargs && echo "$CODEX_HOME|$(readlink "$CODEX_HOME/auth.json")" ) > "$T/$CASE/h2" &
    wait || exit 1
    h1=$(cat "$T/$CASE/h1"); h2=$(cat "$T/$CASE/h2")
    [ "${h1%%|*}" = "$XDG_DATA_HOME/conveyor/codex" ] && [ "${h1#*|}" = "$CODEX_HOME/auth.json" ] || exit 2
    [ "${h2%%|*}" = "$XDG_DATA_HOME/conveyor/codex-accounts/second" ] && [ "${h2#*|}" = "$HOME/.codex-second/auth.json" ] || exit 3
    # 2. Regular-file auth.json is refused without overwriting.
    rm -f "${h2%%|*}/auth.json" && echo newer > "${h2%%|*}/auth.json"
    CXACCT=second cxcardargs 2>"$T/$CASE/reg.err" && exit 4
    grep -qF "regular file" "$T/$CASE/reg.err" && [ "$(cat "${h2%%|*}/auth.json")" = newer ] || exit 5
    rm -f "${h2%%|*}/auth.json"
    # 3. rollout(), claudelast() read .acct sidecar; seatroute() blocks cross-account resume.
    w=$CARDS/c-acct; mkdir -p "$w" "${h2%%|*}/sessions/2026"
    echo "{\"type\":\"thread.started\",\"thread_id\":\"th-sec\"}" > "$w.out"
    printf "%s\n" "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":1234}}}}" > "${h2%%|*}/sessions/2026/rollout-2026-01-01-th-sec.jsonl"
    acctsidecar_write "$w" out codex builder second abcdef0123456789 1 1 || exit 6
    [ "$(rollout "$w.out")" = "${h2%%|*}/sessions/2026/rollout-2026-01-01-th-sec.jsonl" ] || exit 7
    CXACCT=second claudelast "$w" codex cx-1 "$HOME/.codex-second" build "brief" "" "{}" "low" "sig" || exit 17
    [ "$(jq -c "{ctx, compacted}" "$w.claudelast")" = "{\"ctx\":1234,\"compacted\":false}" ] || { cat "$w.claudelast"; exit 18; }
    r_def=$(CXACCT= seatroute codex cx-1); r_sec=$(CXACCT=second seatroute codex cx-1)
    [ "$(sed -n 2p <<<"$r_def")" = "" ] && [ "$(sed -n 2p <<<"$r_sec")" = "$HOME/.codex-second" ] || exit 8
    jq -cn --arg a "$HOME/.codex-second" "{id:\"th-sec\",agent:\"codex\",model:\"cx-1\",account:\$a,end:($EPOCHSECONDS),ctx:100,compacted:false}" > "$w.claudelast"
    [ -z "$(fixresume "$w" cx-1 "" codex)" ] && [ "$(fixresume "$w" cx-1 "$HOME/.codex-second" codex)" = th-sec ] || exit 9
    # 3b. Trailing-slash symlink rejected by cxcredcheck() (E4).
    ln -sfn "$HOME/.codex-second" "$HOME/.codex-sym"
    cxcredcheck "$HOME/.codex-sym/" 2>"$T/$CASE/sym.err" && exit 19
    grep -qF "non-symlink directory" "$T/$CASE/sym.err" || exit 20
    # 4. Auxiliary callers honor CXACCT=second and pass cli_auth_credentials_store=file.
    . "$HERE/lib/planexec.sh" && . "$HERE/lib/healscheck.sh" && . "$HERE/lib/tasess.sh"
    git -C "$MAIN" worktree add -q --detach "$CARDS/c-aux" && mkdir -p "$CARDS/c-aux.rv"
    d=$(mktemp -d) && : > "$d/h.ask"
    ASKSEAT="" CXACCT=second TAG=ask askmodel "$d" 60 low "" q || exit 10
    ( CXACCT=second TAG=heals healsrun "{\"agent\":\"codex\",\"model\":\"cx-1\",\"effort\":\"low\"}" "$CARDS/c-aux" "$d/h" 60 ) || exit 11
    CXACCT=second TAG=ta stopped="" tasess codex cx-1 low second "$CARDS/c-aux" q "$d/ta.txt" "$d/ta.ev" "$d/ta.err" 60
    [ "$rc" = 0 ] || { echo "ta failed rc=$rc err=$(cat "$d/ta.err")"; exit 12; }
    ( CXACCT=second TAG=plan PLANLIMIT=60 planexec codex cx-1 low "$CARDS/c-aux" <<<q ) >"$T/$CASE/plan.out" 2>"$T/$CASE/plan.err" || { cat "$T/$CASE/plan.err"; exit 13; }
    CXACCT=second TAG=start startcheck "{\"seat\":\"builder\",\"cli\":\"codex\",\"model\":\"cx-1\",\"account\":\"second\"}" || exit 14
    CXACCT=second TAG=judge CALLSEAT="{\"agent\":\"codex\",\"model\":\"cx-1\",\"effort\":\"low\"}" judgecall "$CARDS/c-aux" ins find >/dev/null || exit 15
    ( cd "$CARDS/c-aux" && CXACCT=second TAG=rask CONVEYOR_MAIN="$MAIN" bash "$HERE/lanes/research-ask" --cli codex --model cx-1 <<<q ) >/dev/null 2>"$T/$CASE/rask.err" || { cat "$T/$CASE/rask.err"; exit 16; }'
  [ "$RC" = 0 ] || fail "multi-account codex check failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  local tag want="$XDG_DATA_HOME/conveyor/codex-accounts/second" args
  for tag in ask heals ta plan start judge rask; do
    grep -qxF "$tag	$want" "$STUB/caller-homes" || fail "caller $tag did not use $want: $(cat "$STUB/caller-homes")"
    args=$(grep "^$tag	" "$STUB/caller-args")
    grep -qF "cli_auth_credentials_store=file" <<<"$args" \
      || fail "caller $tag missing cli_auth_credentials_store=file: $args"
  done
}

# Bug it catches (E8, h7e5cf959133d): session1(), apirun(), and codexreview() must record CXACCT in .start.account
# when a named Codex account fails sign-in or hits 5 API refusals.
t_codexstartaccount() {
  export HOME=$T/$CASE/home XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p -m 700 "$HOME" "$HOME/.codex-second" "$XDG_CONFIG_HOME/conveyor"
  cxroundsetup
  printf '{"tokens":{"account_id":"acct-2"}}\n' > "$HOME/.codex-second/auth.json" && chmod 600 "$HOME/.codex-second/auth.json"
  jq -n '{codexAccounts: [{name: "second", home: "~/.codex-second"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  fx_wt 'echo x > f.txt' a.txt base
  # stub: returns login error or API 500 error according to MODE without invoking real Codex.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in "exec --help") echo "      --dangerously-bypass-hook-trust"; exit 0 ;; debug) exit 1 ;; esac
if [ "${MODE:-login}" = api ]; then
  echo '{"type":"error","message":"API Error: 500 Internal server error"}'
else
  echo '{"type":"error","message":"Not logged in. Please sign in again."}'
fi
exit 1
EOF
  chmod +x "$STUB/codex"
  fx_in 'mkdir -p "$FXWT.briefs" "$FXWT.rv"; echo "{}" > "$FXWT.settings"
    export ASKSEAT="{\"agent\":\"codex\",\"model\":\"cx-1\",\"effort\":\"low\"}"
    # 1. session1() login refusal records .start.account == "second".
    rm -f "$FXWT.spent"
    CXACCT=second MODE=login session1 "$FXWT" "brief" build builder
    [ "$(jq -r ".start.account // \"\"" "$FXWT.spent")" = second ] || { echo "session1: $(cat "$FXWT.spent")"; exit 1; }
    # 2. apirun() 5th API refusal on session1() records .start.account == "second".
    rm -f "$FXWT.spent"
    API_PAUSE=0 CXACCT=second MODE=api apirun "$FXWT" build "$FXWT.out" session1 "$FXWT" "brief" build builder
    [ "$(jq -r ".start.account // \"\"" "$FXWT.spent")" = second ] || { echo "apirun: $(cat "$FXWT.spent")"; exit 2; }
    # 3. codexreview() login refusal records .start.account == "second".
    rm -f "$FXWT.spent"
    CXACCT=second MODE=login REVIEW_TIMEOUT=60 codexreview "$FXWT" "brief" "instructions" cx-1 low
    [ "$(jq -r ".start.account // \"\"" "$FXWT.spent")" = second ] || { echo "codexreview: $(cat "$FXWT.spent")"; exit 3; }'
  [ "$RC" = 0 ] || fail "codex .start.account check failed (rc=$RC): $(cat "$T/$CASE/run.out")"
}
