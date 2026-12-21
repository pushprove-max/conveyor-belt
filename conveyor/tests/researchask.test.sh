#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: out-of-sandbox read-only cross-CLI broker (research-ask and conveyor.sh lane ask).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Shared recording stubs for claude, codex, opencode, and agy that record argv, cwd, stdin, and key env vars.
researchask_stubs() {
  mkdir -p "$STUB/ask-bin"
  # stub: capture exact argv, cwd, stdin, and isolation env vars instead of calling real model CLIs.
  cat > "$STUB/ask-bin/record" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
name=${1:?}; shift
if [ "$name" = claude ] && [ "${1:-}" = --version ]; then echo '2.1.329 (Claude Code)'; exit 0; fi
if [ "$name" = claude ] && [ "${1:-}" = --help ]; then
  printf '%s\n' '--exclude-dynamic-system-prompt-sections' '--disable-slash-commands' '--no-chrome' '--permission-prompts' '--restricted'
  exit 0
fi
if [ "$name" = codex ] && [ "${1:-}" = --version ]; then echo 'codex-cli 0.200.0'; exit 0; fi
if [ "$name" = codex ] && [ "$*" = 'exec --help' ]; then
  printf '%s\n' '  --ignore-user-config' '  --ignore-rules' '  --output-schema'
  exit 0
fi
if [ "$name" = codex ] && [ "$*" = 'features list' ]; then exit 0; fi
if [ "$name" = opencode ] && [ "${1:-}" = --version ]; then echo 'opencode v2.4.4'; exit 0; fi
if [ "$name" = opencode ] && [ "$*" = 'run --help' ]; then printf '%s\n' '  --standalone' '  --archived'; exit 0; fi
prompt=$(cat)
python3 -I -c '
import json, os, sys
name, rec, prompt = sys.argv[1], sys.argv[2], sys.argv[3]
keys = [
  "OPENCODE_CONFIG_CONTENT",
  "OPENCODE_CONFIG_DIR",
  "OPENCODE_PERMISSION",
  "OPENCODE_DISABLE_PROJECT_CONFIG",
  "CONVEYOR_AGY_FORM",
]
with open(rec, "w", encoding="utf-8") as f:
  json.dump({"cli": name, "cwd": os.getcwd(), "args": sys.argv[4:], "prompt": prompt,
             "env": {k: os.environ.get(k) for k in keys}}, f)
' "$name" "$STUB/ask-$name.json" "$prompt" "$@"
if [ -n "${ASK_MUTATE:-}" ]; then echo mutated >> "$ASK_MUTATE"; fi
if [ -n "${ASK_STDERR:-}" ]; then printf '%s\n' "$ASK_STDERR" >&2; fi
if [ "${ASK_RC:-0}" != 0 ]; then exit "$ASK_RC"; fi
if [ "$name" = agy ]; then
  jq -cn --arg r "${ASK_REPLY:-agy review ok}" '{event:"result",result:{status:"SUCCESS",response:$r,num_turns:1}}'
elif [ "$name" = opencode ]; then
  printf '%s\n' '{"type":"step_start"}'
  jq -cn --arg r "${ASK_REPLY:-opencode review ok}" '{type:"text",part:{text:$r}}'
else
  printf '%s\n' "${ASK_REPLY:-$name review ok}"
fi
EOF
  chmod +x "$STUB/ask-bin/record"
  local c
  for c in claude codex opencode agy; do
    # stub: route each CLI binary to the shared recorder so no network or real credentials are needed.
    printf '#!/usr/bin/env bash\nexec "%s/ask-bin/record" %s "$@"\n' "$STUB" "$c" > "$STUB/ask-bin/$c"
    chmod +x "$STUB/ask-bin/$c"
  done
}

# Bug caught (#3880 slice 1): research-ask must refuse mutating/unknown/duplicate/malformed flags, empty prompts,
# disallowed models, and conflicting Antigravity efforts before running any CLI, and --serve-one must reject any
# broker JSON outside the strict {ask: {cli, model?, effort?, prompt}} allowlist.
t_researchaskrefuse() {
  local out bad r
  setup '[]'
  researchask_stubs
  tune '.lanes.research = {cli:"claude", model:"m", effort:"high"}
    | .models.allowed += {claude:["m"], codex:["cx-rev"], "codex-builder":["cx-bld"], opencode:["opencode:p/model"], antigravity:["gemini-4-neon-low","gemini-4-neon-high"]}'

  for bad in \
    "" \
    "--cli" \
    "--cli shell-local" \
    "--model m" \
    "--cli claude --cli codex" \
    "--cli claude --model m --model m2" \
    "--cli claude --effort high --effort low" \
    "--cli claude --model -bad" \
    "--cli claude extra" \
    "--cli claude --sandbox danger-full-access" \
    "--cli claude --dangerously-skip-permissions" \
    "--cli codex --dangerously-bypass-approvals-and-sandbox" \
    "--cli claude --mode yolo" \
    "--cli claude --permission-mode bypassPermissions" \
    "--cli claude --tools Bash" \
    "--cli claude --allowedTools Bash" \
    "--cli claude --disallowedTools Read" \
    "--cli claude --add-dir /tmp" \
    "--cli claude --settings /tmp/s.json" \
    "--cli claude --write" \
    "--cli claude --edit" \
    "--cli codex -c sandbox_mode=danger-full-access"; do
    # shellcheck disable=SC2086
    out=$(cd "$R" && PATH=$STUB/ask-bin:$PATH bash "$SRC/lanes/research-ask" $bad <<<'review this' 2>&1) \
      && fail "research-ask accepted invalid args ($bad): $out"
  done

  out=$(cd "$R" && PATH=$STUB/ask-bin:$PATH bash "$SRC/lanes/research-ask" --cli claude --model 'bad model' <<<'review this' 2>&1) \
    && fail "research-ask accepted model with space: $out"

  out=$(cd "$R" && PATH=$STUB/ask-bin:$PATH bash "$SRC/lanes/research-ask" --cli claude <<<$'  \n\t ' 2>&1) \
    && fail "research-ask accepted whitespace-only prompt: $out"
  [[ $out == *"prompt on stdin is empty"* ]] || fail "unexpected empty-prompt error: $out"

  out=$(cd "$R" && PATH=$STUB/ask-bin:$PATH bash "$SRC/lanes/research-ask" --cli codex --model not-allowed <<<'hi' 2>&1) \
    && fail "research-ask accepted disallowed model: $out"
  [[ $out == *"not one of the models in force"* ]] || fail "unexpected model refusal: $out"

  out=$(cd "$R" && PATH=$STUB/ask-bin:$PATH bash "$SRC/lanes/research-ask" --cli codex --effort ultra <<<'hi' 2>&1) \
    && fail "research-ask accepted invalid effort: $out"
  [[ $out == *"invalid research lane effort"* ]] || fail "unexpected effort refusal: $out"

  out=$(cd "$R" && PATH=$STUB/ask-bin:$PATH bash "$SRC/lanes/research-ask" --cli antigravity --model gemini-4-neon-high --effort low <<<'hi' 2>&1) \
    && fail "research-ask accepted conflicting antigravity effort: $out"
  [[ $out == *"conflicts with --effort low"* ]] || fail "unexpected antigravity effort conflict: $out"

  # Broker JSON allowlist rejects extra top-level keys, extra ask keys, wrong types, and empty prompt.
  for bad in \
    'not-json' \
    '[]' \
    '{"ask":{"cli":"codex","prompt":"hi"},"extra":true}' \
    '{"ask":{"cli":"codex","prompt":"hi","flags":["--sandbox","danger-full-access"]}}' \
    '{"ask":{"cli":"codex","prompt":"hi","cwd":"/tmp"}}' \
    '{"ask":{"cli":"codex","prompt":"hi","mode":"yolo"}}' \
    '{"ask":{"cli":"codex","prompt":"   "}}' \
    '{"ask":{"cli":"codex","model":123,"prompt":"hi"}}' \
    '{"ask":{"cli":"codex","model":"-bad","prompt":"hi"}}'; do
    r=$(cd "$R" && PATH=$STUB/ask-bin:$PATH bash "$SRC/lanes/research-ask" --serve-one <<<"$bad")
    jq -e '.ok == false and .rc == 2 and (.stderr | length > 0)' <<<"$r" >/dev/null \
      || fail "--serve-one accepted bad request ($bad): $r"
  done
  [ ! -e "$STUB/ask-claude.json" ] && [ ! -e "$STUB/ask-codex.json" ] \
    || fail "a refused request invoked a CLI stub"
}

# Bug caught (#3880 slice 1): each of claude, codex, opencode, and antigravity must run strictly read-only with its
# own guard/isolation flags, never write into a read-only worktree (agy scratch dir + .rv symlink), preserve stdout,
# stderr, and exit code, and fail when a CLI modifies a tracked file.
t_researchaskclis() {
  local w out err rc
  setup '[]'
  researchask_stubs
  tune '.lanes.research = {cli:"claude", model:"m", effort:"high"}
    | .models.allowed += {claude:["m"], codex:["cx-rev"], "codex-builder":["cx-bld"], opencode:["opencode:p/model"], antigravity:["gemini-4-neon-low","gemini-4-neon-high"]}'
  w=$R-research
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "worktree add failed"
  chmod a-w "$w/a.txt" "$w"

  # 1. Claude: plan mode, read-only tool allowlist, strict empty MCP, no setting sources, effort & prompt preserved.
  out=$(cd "$w" && PATH=$STUB/ask-bin:$PATH ASK_REPLY='claude ok' ASK_STDERR='claude warn' \
    bash "$SRC/lanes/research-ask" --cli claude --model m --effort low <<<'review claude' 2>"$STUB/c.err") \
    || fail "claude ask failed: $(cat "$STUB/c.err")"
  [ "$out" = 'claude ok' ] && [ "$(cat "$STUB/c.err")" = 'claude warn' ] || fail "claude stdout/stderr mismatch"
  jq -e '.args as $a | ($a | index("-p") != null)
    and ($a | index("--permission-mode") as $i | $i != null and $a[$i+1] == "plan")
    and ($a | index("--tools") as $i | $i != null and $a[$i+1] == "Read,Grep,Glob")
    and ($a | index("--strict-mcp-config") != null)
    and ($a | index("--setting-sources") as $i | $i != null and $a[$i+1] == "")
    and ($a | index("--no-session-persistence") != null)
    and ($a | index("--model") as $i | $i != null and $a[$i+1] == "m")
    and ($a | index("--effort") as $i | $i != null and $a[$i+1] == "low")
    and .prompt == "review claude"' "$STUB/ask-claude.json" >/dev/null \
    || fail "claude wrong read-only argv: $(cat "$STUB/ask-claude.json")"

  # 2. Codex: accepts reviewer model (defaulting when --model omitted), runs with -s read-only and auto_review.
  out=$(cd "$w" && PATH=$STUB/ask-bin:$PATH ASK_REPLY='codex ok' ASK_STDERR='codex note' \
    bash "$SRC/lanes/research-ask" --cli codex <<<'review codex' 2>"$STUB/x.err") \
    || fail "codex ask failed: $(cat "$STUB/x.err")"
  [ "$out" = 'codex ok' ] && [ "$(cat "$STUB/x.err")" = 'codex note' ] || fail "codex stdout/stderr mismatch"
  jq -e '.args as $a | $a[0] == "exec"
    and ($a | index("-s") as $i | $i != null and $a[$i+1] == "read-only")
    and ($a | any(. == "approvals_reviewer=\"auto_review\""))
    and ($a | any(. == "web_search=\"disabled\""))
    and ($a | index("-m") as $i | $i != null and $a[$i+1] == "cx-rev")
    and ($a | any(. == "model_reasoning_effort=\"medium\""))
    and .prompt == "review codex"' "$STUB/ask-codex.json" >/dev/null \
    || fail "codex wrong read-only argv: $(cat "$STUB/ask-codex.json")"

  # 3. OpenCode: delegates to ocrun() (conveyor-readonly agent, --format json parsed with OPENCODEANSWER), strips ambient overrides.
  out=$(cd "$w" && PATH=$STUB/ask-bin:$PATH OPENCODE_CONFIG_DIR=/bad OPENCODE_PERMISSION=allow \
    ASK_REPLY='oc ok' bash "$SRC/lanes/research-ask" --cli opencode --model opencode:p/model --effort high <<<'review oc' 2>"$STUB/o.err") \
    || fail "opencode ask failed: $(cat "$STUB/o.err")"
  [ "$out" = 'oc ok' ] || fail "opencode stdout mismatch: $out"
  jq -e '.args == ["run", "--standalone", "--archived", "--format", "json", "--agent", "conveyor-readonly", "-m", "p/model#high"]
    and .env.OPENCODE_CONFIG_DIR == null and .env.OPENCODE_PERMISSION == null
    and .env.OPENCODE_DISABLE_PROJECT_CONFIG == "1"
    and (.env.OPENCODE_CONFIG_CONTENT | fromjson | .default_agent == "conveyor-readonly"
      and .permission["*"] == "deny" and .permission.read == "allow" and .permission.external_directory["*"] == "deny")
    and .prompt == "review oc"' "$STUB/ask-opencode.json" >/dev/null \
    || fail "opencode wrong read-only config: $(cat "$STUB/ask-opencode.json")"

  # 4. Antigravity: suffixed model omits --effort, runs --sandbox with --add-dir $wt without creating $wt/.agents.
  out=$(cd "$w" && PATH=$STUB/ask-bin:$PATH ASK_REPLY='agy ok' \
    bash "$SRC/lanes/research-ask" --cli antigravity --model gemini-4-neon-high <<<'review agy' 2>"$STUB/a.err") \
    || fail "antigravity ask failed: $(cat "$STUB/a.err")"
  [ "$out" = 'agy ok' ] && [ ! -e "$w/.agents" ] || fail "antigravity answer wrong or touched worktree: $out"
  jq -e --arg w "$(cd "$w" && pwd -P)" '.args as $a | ($a | index("--sandbox") != null)
    and ($a | index("--add-dir") as $i | $i != null and $a[$i+1] == $w)
    and ($a | index("--model") as $i | $i != null and $a[$i+1] == "gemini-4-neon-high")
    and ($a | index("--effort") == null)
    and (.prompt | fromjson | .message.content == "review agy")' "$STUB/ask-agy.json" >/dev/null \
    || fail "antigravity wrong read-only argv: $(cat "$STUB/ask-agy.json")"

  # 5. Non-zero exit code and stderr are forwarded faithfully.
  rc=0
  err=$(cd "$w" && PATH=$STUB/ask-bin:$PATH ASK_RC=17 ASK_STDERR='boom' \
    bash "$SRC/lanes/research-ask" --cli codex --model cx-rev <<<'fail please' 2>&1) || rc=$?
  [ "$rc" = 17 ] && [[ $err == *boom* ]] || fail "expected rc=17 and stderr 'boom', got rc=$rc err=$err"

  # 6. Detects a tracked-file write in a writable worktree (e.g. Fast lane) and fails instead of reporting success.
  rc=0
  err=$(cd "$R" && PATH=$STUB/ask-bin:$PATH ASK_MUTATE="$R/a.txt" \
    bash "$SRC/lanes/research-ask" --cli codex --model cx-rev <<<'mutate' 2>&1) || rc=$?
  [ "$rc" != 0 ] && [[ $err == *"modified tracked files"* ]] \
    || fail "research-ask did not refuse tracked-file modification: rc=$rc err=$err"
  git -C "$R" checkout -q -- a.txt
  chmod u+w "$w" "$w/a.txt"
}

# Verify research.sh guard() allowlists $HERE/research-ask, denies reports/research-ask and mutating git, and start() documents it.
researchask_check_guard() { # <worktree> <lane dir>
  local w=$1 ld=$2 ver raq out wrapped
  ver=$T/$CASE/ver; mkdir -p "$ver/conveyor/lanes"
  cp -a "$SRC/lanes/." "$ver/conveyor/lanes/"
  raq=$(printf %q "$ver/conveyor/lanes/research-ask")
  printf '#!/bin/sh\necho fake\n' > "$w/reports/research-ask" && chmod +x "$w/reports/research-ask"
  out=$(CLAUDE_CODE_SHELL=$ver/conveyor/lanes/research-bash CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld \
    bash "$ver/conveyor/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" --arg c "$raq --cli codex --model cx-rev <<<'ok'" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')")
  [ -z "$out" ] || fail "claude guard denied engine research-ask: $out"
  out=$(CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld \
    bash "$ver/conveyor/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" --arg c "$raq --cli codex --model cx-rev <<<'ok'" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')")
  wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command // empty' <<<"$out") || fail "codex guard did not allow/wrap research-ask: $out"
  [[ $wrapped == *"research-bash"* ]] || fail "codex guard did not wrap research-ask in research-bash: $wrapped"
  for out in \
    "$(CLAUDE_CODE_SHELL=$ver/conveyor/lanes/research-bash CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld bash "$ver/conveyor/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" '{cwd:$d,tool_name:"Bash",tool_input:{command:"reports/research-ask --cli codex"}}')")" \
    "$(CLAUDE_CODE_SHELL=$ver/conveyor/lanes/research-bash CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld bash "$ver/conveyor/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" --arg c "$raq --cli codex <<<'ok'; git commit -m x" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')")" \
    "$(CLAUDE_CODE_SHELL=$ver/conveyor/lanes/research-bash CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld bash "$ver/conveyor/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" --arg f "$w/a.txt" '{cwd:$d,tool_name:"Write",tool_input:{file_path:$f,content:"x"}}')")"; do
    jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null || fail "guard allowed forbidden action: $out"
  done
  out=$(CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld \
    bash "$ver/conveyor/lanes/research.sh" start <<<'{"source":"compact"}')
  [[ $out == *"research-ask"* && $out == *"conveyor.sh lane ask"* && $out != *"Bash runs in a sandbox"* && $out != *"Bash has no network"* ]] \
    || fail "start() missing research-ask docs or leaked sandbox wording: $out"
}

# Bug caught (#3880 slice 1): research-ask must run outside research-bash over the fd 7/6 broker alongside
# research-file (held-issue filing and --tell unchanged), conveyor.sh lane ask must not create state files, and
# research.sh writable()/guard()/start() must allowlist only $HERE/research-ask while keeping a-w, git, and report guards.
t_researchaskbroker() {
  local w ld bin f calls startf out wake pin=9234567890123456789012345678901234567890 tmp pd
  setup '[]'
  researchask_stubs
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude", model:"m", effort:"high"}
    | .models.allowed += {claude:["m"], codex:["cx-rev"], "codex-builder":["cx-bld"], opencode:["opencode:p/model"], antigravity:["gemini-4-neon-high"]}'
  git -C "$R" remote set-url origin https://github.com/example/alpha.git || git -C "$R" remote add origin https://github.com/example/alpha.git
  w=$R-research
  ld=$ST/lanes/research
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "worktree add failed"
  mkdir -p "$w/reports" "$ld" "$ST/lanes/research-filer" "$XDG_CONFIG_HOME/conveyor"
  echo '*' > "$w/reports/.gitignore"
  chmod a-w "$w/a.txt" "$w"

  # 1. Multiplexed fd 7/6 broker: ask + tell + held-issue filing share research-file --serve cleanly.
  bin=$STUB/broker-bin; mkdir -p "$bin"
  ln -s "$STUB/ask-bin/"* "$bin/"
  # stub: gh records arguments and returns a fake issue link so broker tests never reach GitHub.
  cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$STUB/b-gh"
echo 'https://github.com/example/alpha/issues/101'
EOF
  chmod +x "$bin/gh"
  calls=$STUB/b-calls; startf=$STUB/b-start; echo queue > "$startf"
  jq -cn --arg m "$R" '{records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  local -x CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> \"$calls\"; case \$CONVEYOR_CMD in control) printf '{\"start\":\"%s\"}\n' \"\$(cat \"$startf\")\" ;; 'control start '*) set -- \$CONVEYOR_CMD; echo \"\$3\" > \"$startf\" ;; 'control adopt'*) echo '{\"held\":[101]}' ;; 'plugin-issue --judge') echo 'project: own code' ;; esac"
  f=$(mktemp -d) && mkfifo "$f/q" "$f/a" || fail "mkfifo failed"
  (cd "$w" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$ST/lanes/research-filer PATH=$bin:$PATH \
    exec bash "$SRC/lanes/research-file" --serve) < "$f/q" > "$f/a" 2>/dev/null &
  local spid=$!
  exec 7>"$f/q" 6<"$f/a"
  rm -rf "$f"
  # Call ask through conveyor.sh lane ask (with fd 7/6 open) and directly via research-ask, forwarding rc and stderr.
  out=$(cd "$w" && CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" lane ask --cli codex --model cx-rev <<<'via broker' 2>"$STUB/b.err") \
    || { exec 7>&- 6<&-; wait "$spid" 2>/dev/null; fail "conveyor.sh lane ask via broker failed: $(cat "$STUB/b.err")"; }
  [ "$out" = 'codex review ok' ] || { exec 7>&- 6<&-; wait "$spid" 2>/dev/null; fail "unexpected broker reply: $out"; }
  out=$(cd "$w" && bash "$SRC/lanes/research-ask" --cli codex --model cx-rev <<<'direct broker' 2>&1) \
    || { exec 7>&- 6<&-; wait "$spid" 2>/dev/null; fail "research-ask via broker failed: $out"; }
  [ "$out" = 'codex review ok' ] || { exec 7>&- 6<&-; wait "$spid" 2>/dev/null; fail "unexpected research-ask broker reply: $out"; }
  # Confirm filing still holds issues and --tell still delivers wakes on the exact same broker.
  out=$(cd "$w" && bash "$SRC/lanes/research-file" "Broker issue" <<<$'Benefit: keeps broker working.\n## Done when\n- Issue starts held.\n' 2>&1) \
    || { exec 7>&- 6<&-; wait "$spid" 2>/dev/null; fail "research-file via broker failed: $out"; }
  [[ $out == *'issues/101'* ]] && grep -qxF 'alpha control start held' "$calls" && grep -qxF 'alpha control adopt 101' "$calls" \
    && grep -qxF 'alpha control start queue filed' "$calls" || { exec 7>&- 6<&-; wait "$spid" 2>/dev/null; fail "filing did not start held: $(cat "$calls")"; }
  bash "$SRC/lanes/research-file" --tell 'broker wake' >/dev/null || { exec 7>&- 6<&-; wait "$spid" 2>/dev/null; fail "research-file --tell failed"; }
  exec 7>&- 6<&-; wait "$spid" 2>/dev/null || true
  wake=$(cat "$ST/foreman/pending"/*.wake 2>/dev/null)
  [[ $wake == *'Message from the research lane: broker wake'* ]] || fail "missing Foreman wake: $wake"
  [ ! -w "$w/a.txt" ] || fail "tracked file became writable after broker run"

  # 2. Direct call refuses when CONVEYOR_RESEARCH_CLI=claude and fd 7/6 are closed.
  out=$(cd "$w" && CONVEYOR_RESEARCH_CLI=claude bash "$SRC/lanes/research-ask" --cli codex --model cx-rev <<<'no pipe' 2>&1) \
    && fail "research-ask ran directly under CONVEYOR_RESEARCH_CLI=claude: $out"
  [[ $out == *'no broker here'* ]] || fail "unexpected claude no-broker error: $out"

  # 3. `conveyor.sh lane ask` does not create state/cards/retried files.
  local fresh_st=$T/$CASE/fresh-st
  out=$(cd "$w" && CONVEYOR_MAIN=$R CONVEYOR_STATE_DIR=$fresh_st PATH=$bin:$PATH \
    bash "$SRC/conveyor.sh" lane ask --cli codex --model cx-rev <<<'no state' 2>&1) \
    || fail "direct conveyor.sh lane ask failed: $out"
  [ "$out" = 'codex review ok' ] && [ ! -e "$fresh_st" ] || fail "conveyor.sh lane ask created state dir or wrong output: $out"

  # 4. Real research-bash sandbox check when bwrap/sandbox-exec works on this host.
  pd=$(mktemp -d) && git init -q "$pd/w" && mkdir -p "$pd/w/reports" "$pd/ld" "$pd/tmp" || fail "mktemp failed"
  if CONVEYOR_RESEARCH_REPORTS=$pd/w/reports CONVEYOR_RESEARCH_DIR=$pd/ld TMPDIR=$pd/tmp \
    timeout "$(loadlimit 10)" "$SRC/lanes/research-bash" -c true >/dev/null 2>&1; then
    tmp=$T/$CASE/rbtmp; mkdir -p "$tmp"
    out=$(cd "$w" && CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld TMPDIR=$tmp PATH=$bin:$PATH \
      "$SRC/lanes/research-bash" -c "$(printf %q "$SRC/lanes/research-ask") --cli codex --model cx-rev <<<'sandbox ask'" 2>&1) \
      || { rm -rf "$pd"; fail "research-ask inside research-bash failed: $out"; }
    [ "$out" = 'codex review ok' ] || { rm -rf "$pd"; fail "unexpected sandbox ask output: $out"; }
  fi
  rm -rf "$pd"

  researchask_check_guard "$w" "$ld"
  chmod u+w "$w" "$w/a.txt"
}
