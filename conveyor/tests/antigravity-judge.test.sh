#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The judge must keep decisions across tool calls and repeated answers.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serena.sh"

# A staged path before the rules breaks the shared judge prefix. Partial markers must leave the brief intact.
t_judgerulesfirst() {
  agysetup '[]'; serenaon '["judge"]' serena; fx_wt : b.txt one
  fx_in "$(cat <<'SH'
    # Capture each launcher's stdin in its events file without starting a model.
    slot_keepwords() { KEEP=(bash -c cat); }
    ocrun() { cat; }
    agyro() { cat; }
    model=m effort=low js=() sec=$SECONDS
    d=$(acctenv "$ACCT") || exit 1
    codexsb read-only
    printf -v gap '\n\n'
    rules="# Rules${gap}shared$gap"
    card="Conveyor card ${FXWT##*/}. header${gap}findings"
    for cli in judgeclaude judgeoc judgecodex agyjudge; do
      static=Instructions
      [ "$cli" = judgeoc ] || static+="$gap$SERENATIP"
      path=$FXWT.rv/staged.diff
      [ "$cli" != judgecodex ] || path=
      for brief in "$rules$card" "$card" "${rules}findings"; do
        mkdir -p "$FXWT.rv" || exit 1
        ("$cli" "$FXWT" Instructions "$brief" gem-1 low) || { echo "$cli failed"; exit 1; }
        p=$(<"$FXWT.judge.events")
        prefix=$static suffix=$brief
        if [ "$brief" = "$rules$card" ]; then prefix=$rules$static; suffix=$card; fi
        [[ $p == "$prefix"*"$path"*"$gap$suffix" ]] || {
          echo "$cli misplaced rules, instructions, Serena, diff or findings for $brief: ${p:0:200}"
          exit 1
        }
      done
    done
SH
)"
  [ "$RC" = 0 ] || fail "$(tail -n 15 "$T/$CASE/run.out")"
}

agyfinishfx() {
  judging "[$(issue 7 2026-01-01)]"; agystub
  # no-op: antigravity models come from catalogue
  loop control judge antigravity gem-1 >/dev/null || fail "could not set the agy judge"
  printf '%s\n' '[P2] a.txt:2 wrong path' 'VERDICT: NO-GO' > "$STUB/review"
  echo finish > "$STUB/tool"
  cat > "$STUB/agy-cmd" <<'SH'
cmd=$(jq -er '.["conveyor-card-guard"].PreToolUse[0].hooks[0].command' .agents/hooks.json) || exit 1
jq -cn --arg t "$(cat "$STUB/tool")" '{toolCall:{name:$t,args:{}}}' | bash -c "$cmd" > "$STUB/decision" || exit 1
cat "$STUB/events"
SH
}

judgepath() {
  judgeone 7 "$STUB/review"
  [ "$(jf 7 '[.judge.failed, [.judge.declined[] | [.n,.reason]]] | @json')" = '[null,[[1,"other: The guard checks the path."]]]' ] \
    || fail "expected one decline for the path and no judge failure: $(jf 7 .judge)"
}

# agy 1.5.30, last agent response, finish and result. Conversation id replaced and the echoed schema omitted.
# A denied finish used to leave the judge with no decision. A build must still be refused.
t_agyfinish() {
  agyfinishfx
  cat > "$STUB/events" <<'EOF'
{"event":"step_update","step_update":{"conversation_id":"cv-1","step_index":5,"state":"DONE","step_type":"agent_response","text_delta":"{\"decisions\":[{\"decision\":\"DECLINE\",\"decline_kind\":\"other\",\"n\":1,\"reason\":\"The guard checks the path.\"}]}\n","duration_seconds":13.712517716,"usage":{"input_tokens":14733,"output_tokens":133,"thinking_tokens":89,"cache_read_tokens":0,"total_tokens":14866}}}
{"event":"step_update","step_update":{"conversation_id":"cv-1","step_index":6,"state":"DONE","step_type":"finish","duration_seconds":0.015637647}}
{"event":"result","result":{"conversation_id":"cv-1","status":"SUCCESS","response":"{\"decisions\":[{\"decision\":\"DECLINE\",\"decline_kind\":\"other\",\"finding_id\":\"F1\",\"reason\":\"The guard checks the path.\"}]}\n{\"decisions\":[{\"decision\":\"DECLINE\",\"decline_kind\":\"other\",\"n\":\"F1\",\"reason\":\"The guard checks the path.\"}]}\n{\"decisions\":[{\"decision\":\"DECLINE\",\"decline_kind\":\"other\",\"n\":1,\"reason\":\"The guard checks the path.\"}]}\n","duration_seconds":38.609906207,"num_turns":1,"structured_output":{"decisions":[{"decision":"DECLINE","decline_kind":"other","n":1,"reason":"The guard checks the path."}]},"usage":{"input_tokens":29043,"output_tokens":2382,"thinking_tokens":2242,"cache_read_tokens":11977,"total_tokens":31425}}}
EOF
  judgepath
  jq -e '.decision == "auto_approve"' "$STUB/decision" >/dev/null || fail "judge finish: $(cat "$STUB/decision")"
  FXWT=$T/$CASE/cards/c7
  echo '{}' > "$FXWT.settings"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'agyready "$FXWT" && cd "$FXWT" && agyrun "$FXWT" build gem-1'
  [ "$RC" = 0 ] && jq -e '.decision == "deny" and (.reason | contains("finish"))' "$STUB/decision" >/dev/null \
    || fail "build finish: exit $RC, $(cat "$STUB/decision")"
}

# An empty response lost agent text, and repeated lines cancelled one another.
t_agyrepeat() {
  agyfinishfx
  cat > "$STUB/events" <<'EOF'
{"event":"step_update","step_update":{"step_type":"agent_response","state":"DONE","text_delta":"Another answer\nF1 DECLINE: other: The guard checks the path.\nBlocked: try again\nF1 DECLINE: other: The guard checks the path."}}
{"event":"result","result":{"status":"SUCCESS","response":"","num_turns":1,"usage":{"input_tokens":10,"output_tokens":2}}}
EOF
  judgepath
}

# A failed judge and reviewer used to hide which tool the hook refused.
t_agyrefused() {
  agyfinishfx
  echo write_to_file > "$STUB/tool"
  echo '{"event":"result","result":{"status":"SUCCESS","response":"Blocked","num_turns":1}}' > "$STUB/events"
  judgeone 7 "$STUB/review"
  [[ $(jf 7 .judge.failed) == *"the guard refused the tool write_to_file"* ]] || fail "judge write_to_file: $(jf 7 .judge)"
  FXWT=$T/$CASE/cards/c7
  : > "$STUB/events"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'antigravityreview "$FXWT" brief instructions gem-1 ""'
  [ "$RC" != 0 ] && grep -qF 'the guard refused the tool write_to_file' "$T/$CASE/run.out" \
    || fail "review write_to_file: $(cat "$T/$CASE/run.out")"
}

# OpenCode used to lose the decision after a denied tool if another step followed it.
t_ocjudgetext() {
  ocsetup
  loop control judge on >/dev/null && loop control judge opencode prov/mod-1 >/dev/null || fail "could not set the OpenCode judge"
  printf '%s\n' '[P2] a.txt:2 wrong path' 'VERDICT: NO-GO' > "$STUB/review"
  echo '{}' > "$STUB/card.settings" || fail "could not write OpenCode guard settings"
  CONVEYOR_GUARD_SETTINGS=$STUB/card.settings node --input-type=module - "$SRC/opencode/v2/server.mjs" > "$STUB/refusal" <<'JS' || fail "OpenCode guard did not refuse finish"
const guard = (await import(process.argv[2])).default
let before
await guard.setup({tool: {hook: (_, fn) => { before = fn }}})
try {
  before({tool: "finish"})
  throw new Error("finish allowed")
} catch (e) {
  if (!e.message.includes("the tool finish")) throw e
  console.log(JSON.stringify({type: "tool_use", part: {type: "tool", tool: "finish", state: {status: "error", error: e.message}}}))
}
JS
  cat > "$STUB/oc-cmd" <<'SH'
echo '{"type":"text","part":{"text":"F1 DECLINE: other: First draft."}}'
cat "$STUB/refusal"
echo '{"type":"step_start"}'
echo '{"type":"text","part":{"text":"F1 DECLINE: other: The guard checks the path."}}'
SH
  judgepath
  cat >> "$STUB/oc-cmd" <<'SH'
echo '{"type":"step_start"}'
echo '{"type":"text","part":{"text":"Done"}}'
SH
  judgepath
}
