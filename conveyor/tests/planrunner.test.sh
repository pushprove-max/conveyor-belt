#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: a plan run whose runner was killed alone (plango in lib/planlaunch.sh, planstop in lib/planrun.sh): its CLI, its spend
# and its worktree after that kill; and the grounding state, ground, that a run writes in plan.json (planrun()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# pl_setup: a main with no issue and the stand-in for the four CLIs.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# A burst launched one event parser per line and rescanned the whole run for each usage update.
t_planwatchburst() {
  setup '[]'
  local d=$ST/plans/p1
  mkdir -p "$d/runs" || fail "plan directory"
  echo '{"cli":"claude","model":"claude-sonnet-5-5","effort":"high"}' > "$d/plan.json"
  jq -cn 'range(3) | {type:"assistant",message:{content:[{type:"text",text:tostring}],usage:{input_tokens:.}}}' > "$d/runs/1.test.prompt"
  # Run the real output pipe with a frozen clock. The prompt supplies the CLI stream.
  fx_in '. "$HERE/lib/planrun.sh" || exit 1
    unset EPOCHREALTIME
    EPOCHREALTIME=1000000000.000000
    planlocked() { :; }
    planexec() { cat; }
    planuse() { echo price >> "$PLANS/p1/prices"; }
    jq() {
      if [[ $* == *"$PLANTEXT"* ]]; then echo parser >> "$PLANS/p1/parsers"; fi
      command jq "$@"
    }
    planrun p1 1 10 "" "" test'
  [ "$RC" = 0 ] && [ "$(cat "$d/parsers")" = parser ] && [ "$(cat "$d/prices")" = price ] &&
    jq -se 'map(.text) == ["0\n","1\n","2\n"]' "$d/events.jsonl" >/dev/null ||
    fail "plan burst lost events or repeated parsing or pricing: $(cat "$T/$CASE/run.out")"
}

pl_delta() {
  jq -cn --arg t "$2" --arg cli "$1" 'if $cli == "claude" then
    {type:"stream_event", event:{type:"content_block_delta", delta:{type:"text_delta",text:$t}}}
    else {event:"step_update",step_update:{step_type:"agent_response",text_delta:$t}} end'
}

# A saved page alone cannot show a torn snapshot or partial text counted a second time.
pl_preview() {
  local id d base fd seq guide ptext doc first=$'<html><style>\n  :root { --bg: #000; }\n  p{color:red}\n</style><body><p>'
  doc="${first}one</p><p>two</p></body></html>"
  guide=$(<"$SRC/rules/ux-design.md")
  pl_setup
  grep . "$SRC/rules/ux-design.md" > "$T/$CASE/ux-lines" || fail "ux-lines"
  id=$(loop plan start --cli "$1" --model "$2" --effort high "$STUB/pl-msg") || fail "start $1"
  pl_wait "$id" 'done'
  d=$ST/plans/$id
  base=$d/runs/3.preview
  ! grep -q -- --include-partial-messages "$STUB/pl-args" || fail "partials on a plain turn"
  if [ "$1" = antigravity ]; then ptext=$(jq -er '.message.content' "$STUB/pl-prompt") || fail "bad agy chat prompt"; else ptext=$(<"$STUB/pl-prompt"); fi
  ! grep -qFf "$T/$CASE/ux-lines" <<<"$ptext" && [[ $ptext != *'without redesigning the mockup.'* ]] || fail "plain chat leaked UX guide"
  touch "$STUB/pl-read"
  printf '<!-- From: a.txt -->\n%s' "$doc" > "$STUB/pl-answer"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "baseline"
  pl_wait "$id" 'done'
  grep -qF 'one <style> block first' "$STUB/pl-prompt" || fail "missing page order"
  if [ "$1" = antigravity ]; then ptext=$(jq -er '.message.content' "$STUB/pl-prompt") || fail "bad agy mockup prompt"; else ptext=$(<"$STUB/pl-prompt"); fi
  [[ $ptext == *"$guide"* ]] && [[ $ptext != *'without redesigning the mockup.'* ]] || fail "mockup prompt UX guide mismatch"
  if [ "$1" = claude ]; then grep -q -- --include-partial-messages "$STUB/pl-args" || fail "no partials"; fi
  mkfifo "$STUB/pl-stream"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "stream"
  exec {fd}>"$STUB/pl-stream"
  pl_delta "$1" $'<!-- From: a.txt -->\n'"${first}one</p" >&"$fd"
  for seq in 1 2; do
    # Only the asynchronous writer knows when the descriptor is visible during the pause.
    wait_until "jq -e '.seq == $seq' '$base.json' >/dev/null 2>&1" || fail "no preview $seq"
    [ "$(cat "$base.html")" = "$first" ] || fail "unsafe preview $seq"
    loop plan list | jq -e --slurpfile m "$base.json" '.[0].live |
      .streams and .activity == {reads:1, files:["a.txt"], phase:"writing", recent:["I will read the page first.", "Reading a.txt"]}
      and .preview == ($m[0] | del(.run, .activity))
      and $m[0].run == 3 and .lastOutputAt > "2001"' >/dev/null || fail "missing preview or stale output at $seq"
    if [ "$seq" = 1 ]; then
      # The next delta alone must refresh the bar even when the watcher gets no usage.
      touch -t 200001010000 "$d/runs/3.out" || fail "age output"
      first+='one</p><p>'
      pl_delta "$1" '><p>two</p' >&"$fd"
    fi
  done
  exec {fd}>&-
  pl_wait "$id" 'done'
  [ ! -e "$base.html" ] && [ ! -e "$base.json" ] && [ "$(cat "$d/artifacts/mockup/v2")" = "$doc" ] || fail "preview survived or replaced the answer"
  jq -se 'def result($n): map(select(.run == $n and (.kind == "text" or .kind == "end")) | [.text,.usd]);
    result(2) == result(3) and (result(3) | length > 1 and last[1] > 0)' "$d/events.jsonl" >/dev/null || fail "different text or cost"
}
t_planpreviewclaude() { pl_preview claude claude-sonnet-5-5; }
t_planpreviewagy() { pl_preview antigravity gemini-4-neon; }

pl_server() {
  pl_setup
  export CODEX_HOME=$T/$CASE/codex-home
  mkdir -p "$CODEX_HOME"
  touch "$CODEX_HOME/config.toml" "$STUB/pl-read"
  ln -s "$SRC/tests/helpers/planserver.py" "$STUB/server.py"
  echo "$1" > "$STUB/mode"
  printf '<!-- From: a.txt -->\n<html><style></style><body>final</body></html>' > "$STUB/pl-answer"
}

# The filter discards deltas, so check the adapter wire order before the pipe.
t_plancodexwire() {
  pl_server wire
  PATH="$STUB:$PATH" python3 -IS "$SRC/pylib/codexstream.py" "$ST" "$STUB/run" model high '' -c model_provider=proxy </dev/null |
    jq -se 'length == 56 and .[0].thread_id == "th-live" and .[1].type == "turn.started"
      and (.[2:4] | map(.item.command) == ["cat a.txt","cat .conveyor/test-links.json"]
        and all(.[]; .type == "item.completed" and .item.type == "command_execution" and .item.exit_code == 0 and .item.aggregated_output == "read"))
      and all(.[4:54][]; .type == "item.delta" and .item.id == "page" and .item.type == "agent_message")
      and .[54].item.type == "agent_message" and (.[54].item.text | contains("final"))
      and .[55] == {type:"turn.completed",usage:{input_tokens:1000,cached_input_tokens:200,output_tokens:100}}' >/dev/null || fail "wrong exec stream"
  jq -e '.args | index("model_provider=proxy")' "$STUB/server" >/dev/null && [ -s "$STUB/thread-start" ] || fail "lost proxy or thread start"
}

pl_serverstart() {
  pl_server "$1"
  touch "$STUB/pl-cxlive"
  echo 100 > "$STUB/pl-tokens"
  id=$(loop plan start --cli codex --model gpt-6.1-sol --effort low "$STUB/pl-msg") || fail "start"
  pl_wait "$id" 'done'
  d=$ST/plans/$id
}

# A saved count alone cannot resume a missing thread. Only the next launch shows the arguments and talk sent.
t_plancodexgone() {
  local id d
  pl_serverstart live
  fx_in 'rm "$(cxroll th-live "")"'
  [ "$RC" = 0 ] || fail "missing first rollout: $(cat "$T/$CASE/run.out")"
  echo 'next turn' > "$STUB/pl-msg"
  loop plan step "$id" "$STUB/pl-msg" || fail "plan step"
  pl_wait "$id" done
  [ ! -e "$d/runs/2.out.cxbase" ] && ! grep -q 'resume th-live' "$STUB/pl-args" &&
    grep -qF 'what next?' "$STUB/pl-prompt" && grep -qF 'next turn' "$STUB/pl-prompt" ||
    fail "missing rollout did not start a fresh turn with both messages: $(cat "$STUB/pl-args")"
}

pl_serverrun() {
  pl_serverstart "$1"
  base=$d/runs/2.preview
  case $1 in
    live) mkfifo "$STUB/gate0" "$STUB/gate25" ;;
    fallback) mkfifo "$STUB/pl-gate" ;;
  esac
  loop plan mockup "$id" "$STUB/pl-msg" || fail "mockup"
}

# Only plan list during the two pauses shows whether the preview actually advances before the final page.
t_plancodexstream() {
  local id d base seq
  pl_serverrun live
  for seq in 1 2; do
    wait_until "jq -e '.seq == $seq' '$base.json' >/dev/null 2>&1" || fail "missing preview $seq: $(cat "$d/runs/2.err")"
    loop plan list | jq -e ".[0].live | .streams and .preview.seq == $seq" >/dev/null || fail "wrong live preview"
    echo next > "$STUB/gate$(((seq - 1) * 25))"
  done
  pl_wait "$id" 'done'
  jq -e --slurpfile s "$STUB/server" '.params | .threadId == null and .model == "gpt-6.1-sol"
    and .cwd == $s[0].cwd and (.cwd | endswith(".2")) and .sandbox == "read-only" and .approvalPolicy == "never"
    and .config.web_search == "disabled" and ($s[0].args | index("notify=[]") and index("project_doc_max_bytes=0"))' "$STUB/thread-start" >/dev/null &&
    jq -e '.params.effort == "low"' "$STUB/turn-start" >/dev/null || fail "wrong thread or limits"
  grep -q final "$d/artifacts/mockup/v1" && ! grep -q item.delta "$d/events.jsonl" "$d/runs/2.out" || fail "delta saved"
  jq -se 'any(.[]; .run == 2 and .usd > 0 and .step.usage.input == 800 and .step.usage.read == 200)' "$ST/plans/spend.jsonl" >/dev/null || fail "usage lost"
  echo fallback > "$STUB/mode"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "fallback"
  pl_wait "$id" 'done'
  ! grep -qw resume "$STUB/pl-args" && [ "$(wc -l < "$STUB/probes")" -eq 1 ] || fail "resumed a full prompt or repeated schema probe"
}

# Observe the fallback while exec still holds the prompt, before planfinish removes live state.
t_plancodexfallback() {
  local id d base
  pl_serverrun fallback
  wait_until "[ -s '$STUB/initialize' ] && [ \$(wc -l < '$STUB/pl-args') -eq 2 ]" || fail "no fallback"
  loop plan list | jq -e '.[0].live.streams == false' >/dev/null || fail "exec advertised preview"
  echo next > "$STUB/pl-gate"
  pl_wait "$id" 'done'
  grep -q final "$d/artifacts/mockup/v1" && [ -s "$STUB/pl-prompt" ] || fail "fallback lost prompt or page"
}

# A server loss after dispatch must not pay for a second model call.
t_plancodexdrop() {
  local id d base
  pl_serverrun drop
  pl_wait "$id" failed
  [ -s "$STUB/turn-start" ] && [ "$(wc -l < "$STUB/pl-args")" -eq 1 ] || fail "exec retried a dispatched turn"
}

# Stop after publication so a leftover file or child is observable.
t_plancodexinterrupt() {
  local id d base pid
  pl_serverrun stop
  wait_until "[ -s '$base.html' ] && [ -s '$base.json' ]" || fail "missing preview"
  loop plan stop "$id" || fail "stop"
  jq -e '.params == {threadId:"th-live",turnId:"turn"}' "$STUB/turn-interrupt" >/dev/null || fail "no interrupt"
  for pid in $(jq '.server,.adapter' "$STUB/server"); do ! kill -0 "$pid" 2>/dev/null || fail "surviving pid $pid"; done
  [ ! -e "$base.html" ] && [ ! -e "$base.json" ] || fail "preview survived"
}

# Only a running planner exposes the descriptor before cleanup. OpenCode must show reads without leaking tool data.
t_planactivity() {
  local id d fd
  pl_setup
  id=$(loop plan start --cli opencode --model opencode:prov/mod-1 --effort high "$STUB/pl-msg") || fail "start OpenCode"
  pl_wait "$id" 'done'
  d=$ST/plans/$id/runs
  printf '<!-- From: a.txt --><html>Page</html>' > "$STUB/pl-answer"
  mkfifo "$STUB/pl-stream"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "mockup"
  exec {fd}>"$STUB/pl-stream"
  jq -cn '["a.txt","missing",".conveyor/test-links.json","a.txt"][] |
    {type:"tool_use",part:{tool:"bash",state:{status:"completed",input:{command:("cat " + .)},output:"private"}}}' >&"$fd"
  wait_until "jq -e '.activity.reads == 3' '$d/2.preview.json' >/dev/null 2>&1" || fail "no read activity"
  jq -e 'keys == ["activity","run"] and .activity == {reads:3, files:["a.txt",".conveyor/test-links.json","a.txt"],
    phase:"reading", recent:["Running cat a.txt","Running cat missing","Running cat .conveyor/test-links.json","Running cat a.txt"]}' \
    "$d/2.preview.json" >/dev/null || fail "unexpected descriptor data"
  loop plan list | jq -e --slurpfile m "$d/2.preview.json" '.[0].live |
    .streams == false and .activity == $m[0].activity and .preview == null' >/dev/null || fail "wrong live activity"
  # Bug it catches: thinking events on a mockup turn did not publish phase and recent before the next read.
  printf '%s\n' '{"type":"reasoning","part":{"text":"Checking layout"}}' >&"$fd"
  wait_until "jq -e '.activity.phase == \"thinking\"' '$d/2.preview.json' >/dev/null 2>&1" || fail "no thinking activity"
  loop plan list | jq -e --slurpfile m "$d/2.preview.json" '.[0].live |
    .streams == false and .activity == $m[0].activity and .activity.recent[-1] == "Thinking: Checking layout" and .preview == null' >/dev/null \
    || fail "wrong live thinking activity"
  # Bug it catches: planlive() accepted malformed phase or oversized recent instead of falling back to the default shape.
  jq '.activity.phase = "bogus"' "$d/2.preview.json" > "$T/$CASE/bad.json" && mv "$T/$CASE/bad.json" "$d/2.preview.json"
  loop plan list | jq -e '.[0].live.activity == {reads:0, files:[], phase:"starting", recent:[]}' >/dev/null \
    || fail "malformed mockup phase was not rejected"
  exec {fd}>&-
  pl_wait "$id" 'done'
}

# A tool invalidates progress immediately. Stop must also remove the empty descriptor and page.
t_planpreviewstop() {
  local id base fd
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "start"
  pl_wait "$id" 'done'
  base=$ST/plans/$id/runs/2.preview
  mkfifo "$STUB/pl-stream"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "mockup"
  exec {fd}>"$STUB/pl-stream"
  # A tool after introductory prose must leave sequence 1 for the first drawable page.
  pl_delta claude 'I will read the page first.' >&"$fd"
  echo '{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use"}}}' >&"$fd"
  pl_delta claude '<html><style></style><body>' >&"$fd"
  # Stop must land while the filter is still reading the CLI, after each rename.
  wait_until "[ -s '$base.html' ] && [ -s '$base.json' ]" || fail "no preview"
  jq -e '.seq == 1 and .bytes > 0' "$base.json" >/dev/null || fail "tool published before the page"
  touch "$ST/plans/$id/runs/1.preview.html"
  fx_in '. "$HERE/lib/planmock.sh" && planpreviewclean'
  [ ! -e "$ST/plans/$id/runs/1.preview.html" ] && [ -s "$base.html" ] || fail "wrong orphan cleanup"
  echo '{"type":"assistant","message":{"content":[{"type":"tool_use"}]}}' >&"$fd"
  wait_until "jq -e '.seq == 2 and .bytes == 0' '$base.json' >/dev/null 2>&1" && [ ! -s "$base.html" ] || fail "tool left a preview"
  loop plan stop "$id" || fail "stop"
  exec {fd}>&-
  [ ! -e "$base.html" ] && [ ! -e "$base.json" ] || fail "stopped preview remains"
}

# A plausible page must not survive two attempts without a checkout read or a source comment.
pl_refused() {
  local id
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  [ -n "$1" ] || touch "$STUB/pl-read"
  printf '%s<html><body>Page</body></html>' "$1" > "$STUB/pl-answer"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  # The first refusal starts a new background run. Only its end proves the retry stopped.
  wait_until "[ \"\$(pl_rec $id .run)\" -ge 3 ]" || fail "no retry started: $(pl_rec "$id" .)"
  pl_wait "$id" refused
  [ "$(pl_rec "$id" .state)" = refused ] && [[ $(pl_rec "$id" .reason) == *"$2"* ]] \
    && grep -qF "$2" "$STUB/pl-prompt" && [ "$(wc -l < "$STUB/pl-args")" -eq 3 ] \
    && [ "$(loop plan list | jq -c '.[0].mockups')" = '[]' ] || fail "expected one retry and no version for $2: $(pl_rec "$id" .)"
}
t_planmocknoread() { pl_refused '<!-- From: a.txt -->' 'read no file of the project'; }
t_planmocknofrom() { pl_refused '' 'names no file it started from'; }

# A cd outside the checkout must not leave searches or relative reads rooted in the project.
t_planmockoutside() {
  setup '[]'
  cat > "$STUB/events" <<'EOF'
{"type":"item.completed","item":{"type":"command_execution","command":"/bin/bash -lc \"cd /tmp && rg html\"","exit_code":0}}
{"type":"item.completed","item":{"type":"command_execution","command":"cd /tmp && cat a.txt","exit_code":0}}
{"type":"item.completed","item":{"type":"command_execution","command":"cd && cat a.txt; cd ~/x && rg html; cd - && cat a.txt","exit_code":0}}
{"type":"item.completed","item":{"type":"agent_message","text":"<!-- From: a.txt --><html>Page</html>"}}
EOF
  fx_in ". \"\$HERE/lib/planmock.sh\" && planmockcheck '$R' '$STUB/events'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'the mockup turn read no file of the project' ] || fail "outside reads counted as project reads"
}

# A nonexistent source must not take v1 away from the corrected answer on the automatic retry.
t_planmockcorrected() {
  local id
  pl_setup
  id=$(loop plan start --cli codex --model gpt-6.1-sol --effort low "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  touch "$STUB/pl-read"
  # stub: the answer must change only when the retry explains the missing file.
  cat > "$STUB/pl-answerer" <<'EOF'
#!/usr/bin/env bash
if grep -qF 'names no file it started from'; then
  echo '<!-- From: a.txt, .gitignore, nearest page --><html>corrected</html>'
else echo '<!-- From: missing.html --><html>wrong</html>'; fi
EOF
  chmod +x "$STUB/pl-answerer"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  # Only the background retry can save the corrected version.
  pl_wait "$id" 'done'
  loop plan list | jq -e '.[0] | .run == 3 and (.mockups | map([.name, .from])) == [["v1", ["a.txt", ".gitignore"]]]' >/dev/null \
    && [ "$(cat "$ST/plans/$id/artifacts/mockup/v1")" = '<html>corrected</html>' ] || fail "the retry did not save the corrected page and sources as v1"
}

# A running record hid both the mockup's progress and the death of its runner.
t_planlivemockup() {
  local id d a b before after
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  d=$ST/plans/$id
  touch "$STUB/pl-hold" "$STUB/pl-spend"
  echo 10000 > "$STUB/pl-tokens"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "mockup failed to start"
  # The watcher copies the CLI's usage asynchronously. Only the output file shows when list can price it.
  wait_until "[ -s '$d/runs/2.out' ]" || fail "no mockup usage"
  read -r a b < "$STUB/pl-tree"
  before=$(loop plan list)
  # Kill the runner first so it cannot mark the run finished when the stub exits.
  kill -KILL "$(pl_rec "$id" .pid)" "$a" "$b" || fail "could not end the runner and stub"
  after=$(loop plan list)
  loop plan stop "$id" || fail "could not clean up the dead run"
  jq -e '.[0] | .kind == "mockup" and .live.kind == .kind and .live.run == 2 and .live.alive == true
    and .startedAt == .live.startedAt and (.live.startedAt | fromdate) > 0
    and (.live.lastOutputAt | fromdate) >= (.startedAt | fromdate) and .live.usd > 0' <<<"$before" >/dev/null \
    || fail "missing live mockup data: $before"
  jq -e '.[0] | .state == "running" and .live.run == 2 and .live.alive == false' <<<"$after" >/dev/null \
    || fail "a dead mockup runner still looked alive: $after"
}
# A plan accepts any well-formed Codex model (no pack list restricts it) and rejects an unsupported effort.
t_planmodels() {
  local id out rc
  pl_setup
  id=$(loop plan start --cli codex --model gpt-plan-test --effort high "$STUB/pl-msg") || fail "a well-formed Codex model was refused"
  # Only the separate runner records which model reached Codex.
  pl_wait "$id" 'done'
  grep -q -- '-m gpt-plan-test ' "$STUB/pl-args" || fail "Codex did not get the requested model"
  out=$(loop plan start --cli codex --model gpt-unlisted --effort max "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"gpt-unlisted takes the effort "*"not max; nothing started"* ]] \
    || fail "the refusal did not reject max effort on Codex (exit $rc): $out"
}

# A failed host CLI read must stop even a built-in Claude model before a plan is saved.
t_planmodelsread() {
  setup '[]'
  fx_in '. "$HERE/lib/planrun.sh" || exit 1
    hostclis() { return 1; }
    planstart --cli claude --model claude-sonnet-5-5 --effort high - <<< "plan this"'
  [ "$RC" = 2 ] && grep -Fq "the models in force could not be read; nothing started" "$T/$CASE/run.out" \
    && ! compgen -G "$ST/plans/*/" > /dev/null || fail "plan start on a failed read (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Issue 3237 (B8). Bug it catches: a resume after the runner alone was killed started a second run beside the old run's
# CLI, which lived on, and a stop then left that CLI running and the old run with no ledger line. The runner is killed
# for real, as only a real run has the tree of processes the bug needs.
t_planrunnerkilled() {
  local id a b
  pl_setup
  touch "$STUB/pl-hold"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  # The held CLI is a process of its own that the real command leaves running; its start is seen only in its file.
  wait_until "[ -s '$STUB/pl-tree' ]" || fail "the held run never started"
  read -r a b < "$STUB/pl-tree"
  kill -KILL "$(pl_rec "$id" .pid)" || fail "the runner could not be killed"
  ! loop plan resume "$id" > "$T/$CASE/out" 2>&1 && grep -q 'lost its runner, but its CLI (process [0-9]*) still runs' "$T/$CASE/out" \
    && [ "$(pl_rec "$id" .run)" = 1 ] || fail "a resume ran beside the CLI of the run whose runner was killed: $(cat "$T/$CASE/out")"
  loop plan stop "$id" > "$T/$CASE/out" 2>&1 && ! kill -0 "$a" 2> /dev/null && ! kill -0 "$b" 2> /dev/null \
    && [ "$(jq -sc --arg p "$id" 'map(select(.plan == $p) | .run)' "$ST/plans/spend.jsonl")" = '[1]' ] \
    || fail "the stop left the CLI running or the run with no ledger line: $(cat "$T/$CASE/out" "$ST/plans/spend.jsonl")"
}
# Issue 3237 (B8). Bug it catches: a resume after the runner alone was killed and its CLI then ended recorded the old
# run failed but left that run's read-only worktree under the cards folder. The CLI is let end by an end of its held child.
t_planrunnerkilledwt() {
  local id a b c
  pl_setup
  touch "$STUB/pl-hold"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  # The held CLI is a process of its own that the real command leaves running; its start is seen only in its file.
  wait_until "[ -s '$STUB/pl-tree' ]" || fail "the held run never started"
  read -r a b < "$STUB/pl-tree"; read -r c _ < "$ST/plans/$id/runs/1.cli"
  [ -e "$T/$CASE/cards/plans/$id.1" ] || fail "the run had no worktree to leave"
  kill -KILL "$(pl_rec "$id" .pid)" || fail "the runner could not be killed"
  rm -f "$STUB/pl-hold"; kill "$b" || fail "the held child could not be ended"
  # The CLI ends on its own once its child ends; it is a process the case does not own, so it is seen only by its pid.
  wait_until "! kill -0 $c 2>/dev/null && ! kill -0 $a 2>/dev/null" || fail "the run's CLI did not end"
  loop plan resume "$id" > "$T/$CASE/out" 2>&1 || fail "the resume after the CLI ended failed: $(cat "$T/$CASE/out")"
  [ ! -e "$T/$CASE/cards/plans/$id.1" ] || fail "the resume left the worktree of the run whose runner was killed"
  pl_wait "$id" 'done'
}
# <id> <ground>: plan list gives the plan that ground.
pl_ground() { [ "$(loop plan list | jq -r --arg id "$1" '.[] | select(.id == $id) | .ground')" = "$2" ] || fail "plan list does not give ground $2: $(pl_rec "$1" .)"; }
# Issue 3271. Bug it catches: the plan engine kept no grounding state, so the Board's stage 1 had no grounding chip or
# strip; or a run wrote running too late (after the CLI started), left running after a run that saved no decision, or
# did not set complete once a run saved one; or plan list gave no ground, or none (not pending) for an older record.
t_planground() {
  local id g
  pl_setup
  mkfifo "$STUB/pl-gate" || fail "the gate could not be made"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  # The open blocks until the run's CLI opens the gate, and the CLI then waits for a line on it: the barrier that the
  # run lives. A CLI that never comes is ended by the file's timeout.
  exec {g}> "$STUB/pl-gate"
  [ "$(pl_rec "$id" '"\(.state) \(.ground)"')" = 'running running' ] || fail "ground is not running while run 1 lives: $(pl_rec "$id" .)"
  pl_ground "$id" running
  echo go >&"$g"; exec {g}>&-
  pl_wait "$id" 'done'
  [ "$(pl_rec "$id" .ground)" = failed ] || fail "ground is not failed after a run that saved no decision: $(pl_rec "$id" .)"
  printf '```decision\n%s\n```\n' '{"id": "store", "title": "Store", "options": [{"id": "A", "name": "a", "pros": "p", "cons": "c"}, {"id": "B", "name": "b", "pros": "p", "cons": "c"}]}' > "$STUB/pl-answer"
  loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  exec {g}> "$STUB/pl-gate"
  [ "$(pl_rec "$id" .ground)" = running ] || fail "ground is not running while run 2, on a plan with no decision yet, lives: $(pl_rec "$id" .)"
  echo go >&"$g"; exec {g}>&-
  pl_wait "$id" 'done'
  [ -f "$ST/plans/$id/artifacts/decision/store" ] || fail "run 2 saved no decision: $(cat "$ST/plans/$id/messages.jsonl")"
  pl_ground "$id" complete
  # A file where run 3's worktree goes: its worktree cannot be made, and ground is failed though the plan has a decision.
  touch "$T/$CASE/cards/plans/$id.3" && loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" failed
  [[ $(pl_rec "$id" '"\(.ground) \(.reason)"') == "failed the read-only worktree could not be made"* ]] \
    || fail "ground is not failed after a run whose worktree could not be made: $(pl_rec "$id" .)"
  jq 'del(.ground)' "$ST/plans/$id/plan.json" > "$T/$CASE/rec" && mv "$T/$CASE/rec" "$ST/plans/$id/plan.json" || fail "the record could not be written"
  pl_ground "$id" pending
}
# Even a matching PID and run number must not authorize a worker after its launch token was replaced.
t_planwrongtoken() {
  local id
  pl_setup
  # Wait for the independent runner to exit before checking for calls or spend.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkfifo "$STUB/end" && exec {end}<>"$STUB/end" || exit 2
    eval "pl_$(declare -f planrun)"
    planrun() { pl_planrun "$@"; echo "$?" >&"$end"; }
    eval "pl_$(declare -f plansave)"
    plansave() { pl_plansave "$@" && planwrite "$1" ".runId = \"replacement\""; }
    plancmd start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg" > "$STUB/id" || exit 3
    read -r -t 60 -u "$end" rc && [ "$rc" = 1 ]'
  id=$(cat "$STUB/id")
  [ "$RC" = 0 ] && [ ! -s "$STUB/pl-args" ] && [ ! -s "$ST/plans/spend.jsonl" ] &&
    [ ! -e "$ST/plans/$id/runs/1.out" ] && ! compgen -G "$ST/plans/$id/runs/*.prompt" >/dev/null ||
    fail "worker with a replaced token ran or left a prompt ($RC): $(cat "$T/$CASE/run.out")"
}

# Issue 3271. Bugs it catches: a decision saved by `plan artifact` while a run with its worktree lived left ground
# running until the run ended; and each grounding write raised planRev, so `plan stop --rev` with the revision read
# as the run started was refused. The held CLI is the barrier that the run lives with its worktree made.
t_plangroundlive() {
  local id g r
  pl_setup
  mkfifo "$STUB/pl-gate" || fail "the gate could not be made"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  exec {g}> "$STUB/pl-gate"
  pl_ground "$id" running
  printf '%s\n' '{"id": "hand", "title": "Hand", "options": [{"id": "A", "name": "a", "pros": "p", "cons": "c"}, {"id": "B", "name": "b", "pros": "p", "cons": "c"}]}' > "$T/$CASE/dec"
  loop plan artifact "$id" decision hand "$T/$CASE/dec" > /dev/null || fail "plan artifact failed"
  pl_ground "$id" complete
  echo go >&"$g"; exec {g}>&-
  pl_wait "$id" 'done'
  # Run 2, on a plan with a decision: its runner writes running and then complete, maybe before the step returns. So
  # the revision is read before the step, and the one the step's own start write gives (plango()) is that plus 1.
  r=$(( $(pl_rec "$id" .planRev) + 1 ))
  loop plan step "$id" "$STUB/pl-msg" > /dev/null || fail "plan step failed"
  exec {g}> "$STUB/pl-gate"
  [ "$(pl_rec "$id" '"\(.ground) \(.planRev)"')" = "complete $r" ] || fail "the grounding writes changed planRev $r: $(pl_rec "$id" .)"
  loop plan stop "$id" --rev "$r" > "$T/$CASE/out" 2>&1 || fail "plan stop --rev $r refused the same run: $(cat "$T/$CASE/out")"
  exec {g}>&-
  pl_wait "$id" stopped
}
# Issue 3610. Bug it catches: planlive() omitted live.activity for start, chat and draft runs, dropped early reads once
# tool_result output exceeded 256 KB, diverged from pylib.planreads (dropping Codex shell reads like sed/rg or counting
# non-read/failed commands), or leaked raw tool outputs/secrets/worktree paths or unbounded entries.
t_planliveactivity() {
  local id d fd wt out pad
  pl_setup_nohost
  mkfifo "$STUB/pl-stream" || fail "stream fifo"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start"
  d=$ST/plans/$id/runs
  wt=$T/$CASE/cards/plans/$id.1
  exec {fd}>"$STUB/pl-stream"
  # Before any CLI output arrives, start exposes bounded default activity.
  wait_until "[ -f '$d/1.out' ]" || fail "run 1 out never created"
  loop plan list | jq -e '.[0].live | .kind == "start" and .activity == {phase:"starting", reads:0, recent:[]}' >/dev/null \
    || fail "wrong initial start activity: $(loop plan list)"
  # Stream 4 completed Read calls + 1 Grep + 1 failed Read + 1 non-read Bash, with >256 KB tool_result padding after t1.
  pad=$(head -c 280000 /dev/zero | tr '\0' 'x')
  {
    printf '%s\n' "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"Read\",\"input\":{\"file_path\":\"$wt/a.txt\"}}]}}"
    printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"RAW_SECRET_BODY %s"}]}}\n' "$pad"
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Grep","input":{"pattern":"one"}}]}}'
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t2","content":"a.txt:1:one"}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t3","name":"Read","input":{"file_path":".gitignore"}}]}}'
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t3","content":"ok"}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t4","name":"Read","input":{"file_path":"a.test.sh"}}]}}'
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t4","content":"ok"}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t5","name":"Read","input":{"file_path":"a.txt"}}]}}'
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t5","is_error":true,"content":"denied"}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t6","name":"Bash","input":{"command":"curl -H \"Authorization: Bearer secret123\" API_KEY=topsecret ghp_secretTOKEN1234"}}]}}'
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t6","content":"ok"}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t7","name":"Read","input":{"file_path":".conveyor/test-links.json"}}]}}'
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t7","content":"ok"}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"analyzing"}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"Preparing decisions.\n```json\n{\"hidden\":\"code\"}\n```"}]}}'
  } >&"$fd"
  wait_until "grep -q 'Preparing decisions' '$d/1.out'" || fail "streamed events never reached 1.out"
  out=$(loop plan list) || fail "plan list failed during start"
  jq -e --arg wt "$wt" '.[0].live.activity |
    .phase == "writing" and .reads == 5 and (.recent | length == 8) and all(.recent[]; length <= 80)
    and (.recent[-1] == "Preparing decisions.")
    and any(.recent[]; . == "Reading .conveyor/test-links.json")
    and any(.recent[]; contains("[redacted]"))
    and (tostring | (contains($wt) or contains("RAW_SECRET_BODY") or contains("secret123") or contains("topsecret") or contains("ghp_secretTOKEN1234") or contains("hidden")) | not)' \
    <<<"$out" >/dev/null || fail "unexpected start live.activity: $out"
  exec {fd}>&-
  pl_wait "$id" 'done'
  # Chat run: Codex bash -lc unwrapping, reasoning/non-command items, Antigravity tool_info.parameters/SearchDirectory/thinking/streamed agent_response, OpenCode list/repeat part.id, and 15-item cap.
  mkfifo "$STUB/pl-stream-2" || fail "second fifo"
  rm -f "$STUB/pl-stream" && mv "$STUB/pl-stream-2" "$STUB/pl-stream"
  loop plan step "$id" "$STUB/pl-msg" || fail "plan step"
  exec {fd}>"$STUB/pl-stream"
  wait_until "[ -f '$d/2.out' ]" || fail "run 2 out never created"
  {
    printf '%s\n' '{"type":"item.started","item":{"id":"c1","type":"command_execution","command":"/bin/bash -lc '\''sed -n 1,80p a.txt'\''"}}'
    printf '%s\n' '{"type":"item.completed","item":{"id":"c1","type":"command_execution","command":"/bin/bash -lc '\''sed -n 1,80p a.txt'\''","aggregated_output":"SECRET_OUT","exit_code":0}}'
    printf '%s\n' '{"type":"item.started","item":{"id":"c2","type":"command_execution","command":"rg one ."}}'
    printf '%s\n' '{"type":"item.completed","item":{"id":"c2","type":"command_execution","command":"rg one .","exit_code":0}}'
    printf '%s\n' '{"type":"item.completed","item":{"id":"c3","type":"command_execution","command":"ls -la","exit_code":0}}'
    printf '%s\n' '{"type":"item.completed","item":{"id":"c4","type":"command_execution","command":"cat a.txt","exit_code":1}}'
    printf '%s\n' '{"type":"item.completed","item":{"id":"c5","type":"mcp_tool_call","server":"docs","tool":"lookup","arguments":{"query":"plan"}}}'
    printf '%s\n' '{"type":"item.completed","item":{"id":"c6","type":"web_search","query":"shlex"}}'
    printf '%s\n' '{"type":"item.completed","item":{"id":"c7","type":"file_change","changes":[{"path":"a.txt","kind":"update"}]}}'
    printf '%s\n' '{"type":"item.completed","item":{"id":"c8","type":"reasoning","text":"**Reviewing flow**"}}'
    printf '%s\n' '{"type":"tool_use","part":{"id":"o1","tool":"list","state":{"status":"pending","input":{}}}}'
    printf '%s\n' '{"type":"tool_use","part":{"id":"o1","tool":"list","state":{"status":"completed","input":{"path":"."}}}}'
    printf '%s\n' '{"event":"step_update","step_update":{"step_index":1,"state":"RUNNING","step_type":"tool","tool_name":"read_file"}}'
    printf '%s\n' '{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"read_file","tool_info":{"parameters":{"Path":"./a.txt"}}}}'
    printf '%s\n' '{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"tool","tool_name":"find_by_name","tool_info":{"parameters":{"SearchDirectory":"."}}}}'
    printf '%s\n' '{"event":"step_update","step_update":{"step_index":3,"state":"ACTIVE","step_type":"thinking"}}'
    printf '%s\n' '{"event":"step_update","step_update":{"step_index":4,"state":"ACTIVE","step_type":"agent_response","text_delta":"Summarizing "}}'
    printf '%s\n' '{"event":"step_update","step_update":{"step_index":4,"state":"DONE","step_type":"agent_response","text_delta":"findings."}}'
  } >&"$fd"
  wait_until "grep -q 'findings.' '$d/2.out'" || fail "run 2 events never reached 2.out"
  out=$(loop plan list) || fail "plan list failed during chat"
  jq -e '.[0].live | .kind == "chat" and .activity.phase == "writing" and .activity.reads == 4
    and .activity.recent == ["Running sed -n 1,80p a.txt", "Running rg one .", "Running ls -la", "Running cat a.txt", "docs.lookup: plan", "Searching shlex", "Editing a.txt", "Thinking: Reviewing flow", "Listing .", "Reading a.txt", "Searching .", "Summarizing findings."]
    and (.activity | tostring | contains("SECRET_OUT") | not)' <<<"$out" >/dev/null \
    || fail "wrong chat live.activity or read count: $out"
  # 6 more commands verify the 15-item cap drops oldest entries while keeping <= 80 char redacted lines.
  for i in 1 2 3 4 5 6; do
    printf '{"type":"item.completed","item":{"id":"k%s","type":"command_execution","command":"/bin/bash -lc '\''echo item-%s API_KEY=s%s'\''","exit_code":0}}\n' "$i" "$i" "$i" >&"$fd"
  done
  wait_until "grep -q 'item-6' '$d/2.out'" || fail "cap events never reached 2.out"
  out=$(loop plan list) || fail "plan list failed after cap events"
  jq -e '.[0].live.activity | .reads == 4 and (.recent | length == 15)
    and (.recent[0] == "Running cat a.txt")
    and (.recent[-1] == "Running echo item-6 [redacted]")
    and all(.recent[]; length <= 80)
    and (tostring | contains("API_KEY=s") | not)' <<<"$out" >/dev/null \
    || fail "wrong capped live.activity: $out"
  # Explicit draft kind with symlink .out must refuse the symlink and return safe default activity.
  jq '.kind = "draft"' "$ST/plans/$id/plan.json" > "$T/$CASE/p.json" && mv "$T/$CASE/p.json" "$ST/plans/$id/plan.json"
  printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"a.txt"}}]}}' > "$T/$CASE/target"
  ln -sf "$T/$CASE/target" "$d/2.out"
  loop plan list | jq -e '.[0].live | .kind == "draft" and .activity == {phase:"starting", reads:0, recent:[]}' >/dev/null \
    || fail "symlink .out was read for draft live.activity: $(loop plan list)"
  rm -f "$d/2.out"
  exec {fd}>&-
  pl_wait "$id" 'done'
}
# Issue 4953. Bug it catches: planprompt() dropped ux-design.md or failed silently when missing on mockup turns.
t_planmockupmissing() {
  pl_bare
  pl_stubs
  : > "$STUB/pl-args"
  : > "$ST/plans/$PFID/messages.jsonl"
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && mkdir -p "$T/$CASE/nocode" && CODE=$T/$CASE/nocode plancmd mockup "'"$PFID"'" "$STUB/pl-msg"'
  [ "$RC" = 1 ] && grep -qF 'ux-design.md' "$T/$CASE/run.out" && [ ! -s "$STUB/pl-args" ] \
    || fail "missing UX design guide did not fail loudly before launch (exit $RC): $(cat "$T/$CASE/run.out")"
}
