#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: dynamic schema enum and 4-CLI exhaustiveness contracts (slice 2 of #3795).
# Checks pack.schema.json plugin.follow enum values against enginepin(), verifies routes(), tasess(),
# and healsrun() each have explicit branches for all CLIs in CLINAMES with no silent fallthrough,
# and verifies hooks/*-hook.sh preserve per-command Cwd/workdir into filing-hook.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$SRC/tests/helpers/agy.sh"
. "$SRC/tests/helpers/engine.sh"
. "$SRC/tests/helpers/opencode.sh" # CLINAMES, CLIBIN from lib/paths.sh

SCHEMA=$SRC/schema/pack.schema.json

# Populate the caller's named array with the canonical CLI list read from pack.schema.json and assert it matches CLINAMES from lib/paths.sh.
schema_clis() { # <array-name>
  local -n _sc_out=$1
  local raw want
  read -r -a want <<<"$CLINAMES"
  [ "${#want[@]}" -gt 0 ] || fail "CLINAMES could not be read from $SRC/lib/paths.sh"
  raw=$(jq -r '.properties.lanes.properties.research.properties.cli.enum[]' "$SCHEMA") \
    || fail "pack.schema.json cli enum could not be read from $SCHEMA"
  if [ -n "$raw" ]; then mapfile -t _sc_out <<<"$raw"; else _sc_out=(); fi
  [ "${_sc_out[*]}" = "${want[*]}" ] \
    || fail "pack.schema.json cli enum (${_sc_out[*]}) drifted from CLINAMES (${want[*]})"
}

# Create recording CLI wrappers in <dir>/bin that log the invoked CLI name to <dir>/called before delegating to $STUB.
cli_rec_bins() { # <dir>
  local d=$1 c bin target
  mkdir -p "$d/bin"
  for c in $CLINAMES; do
    bin=${CLIBIN[$c]:-$c}
    target=$STUB/$bin
    # stub: records which CLI executable was invoked before delegating to the shared stub
    cat > "$d/bin/$bin" <<EOF
#!/usr/bin/env bash
echo "$bin" >> "$d/called"
exec "$target" "\$@"
EOF
    chmod +x "$d/bin/$bin"
  done
}

# Bug (#3795): enginepin() rejecting a valid plugin.follow enum value from pack.schema.json or accepting an unknown one.
t_enumenginepin() {
  local d=$T/$CASE/pin sha follow_vals
  sha=0123456789abcdef0123456789abcdef01234567
  setup '[]'
  mkdir -p "$d"
  mapfile -t follow_vals < <(jq -r '.properties.plugin.properties.follow.enum[]' "$SCHEMA")
  [ "${#follow_vals[@]}" -gt 0 ] || fail "pack.schema.json plugin.follow enum is empty"
  printf '%s\n' "$sha" > "$d/sha"
  # shellcheck disable=SC2016 # expanded inside fx_in
  FOLLOW_LIST=$(printf '%s\n' "${follow_vals[@]}") fx_in '
    sha=$(cat "'"$d"'/sha")
    mkdir -p "${ENGINE%/*}"
    jq -cn --arg c "$sha" "{commit: \$c}" > "$ENGINE"
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      jq --arg f "$v" ".plugin = {follow: \$f}" "$PACK" > "$PACK.tmp" && mv "$PACK.tmp" "$PACK" || exit 11
      c="" f=""
      enginepin c f || { echo "enginepin failed for follow=$v"; exit 12; }
      [ "$f" = "$v" ] || { echo "enginepin follow=$f, want $v"; exit 13; }
      [ "$c" = "$sha" ] || { echo "enginepin commit=$c, want $sha"; exit 14; }
    done <<<"$FOLLOW_LIST"
    jq ".plugin = {follow: \"__unknown_follow__\"}" "$PACK" > "$PACK.tmp" && mv "$PACK.tmp" "$PACK" || exit 15
    c="" f=""
    if enginepin c f 2>"'"$d"'/bad.err"; then
      echo "enginepin accepted __unknown_follow__"; exit 16
    fi
  '
  [ "$RC" = 0 ] || fail "t_enumenginepin failed (exit $RC): $(cat "$T/$CASE/run.out" 2>/dev/null)"
}

# Bug (#3795): routes() had no explicit codex branch and silently fell through to codex for unknown CLIs.
t_cliroutes() {
  local d=$T/$CASE/rt clis cli
  setup '[]'; agystub
  schema_clis clis
  cli_rec_bins "$d"
  # no-op: models come from catalogue
  echo '{}' > "$d/host.json"
  for cli in "${clis[@]}"; do
    local model=""
    case $cli in
      claude) model=cl-1 ;;
      codex) model=cx-1 ;;
      opencode) model=opencode:p/m ;;
      antigravity) model=gem-1 ;;
      *) fail "no test model configured for CLI $cli in t_cliroutes" ;;
    esac
    rm -f "$d/called" "$d/$cli.out"
    # shellcheck disable=SC2016 # expanded inside fx_in
    PATH=$d/bin:$PATH HOST=$d/host.json CLI=$cli MODEL=$model fx_in '
      unset ANTHROPIC_BASE_URL GOOGLE_GEMINI_BASE_URL
      seat() { jq -cn --arg a "$CLI" --arg m "$MODEL" "{agent: \$a, model: \$m, effort: \"low\"}"; }
      routes > "'"$d"'/$CLI.out" 2>&1
    '
    [ "$RC" = 0 ] || fail "routes() failed for $cli (exit $RC): $(cat "$d/$cli.out" "$T/$CASE/run.out" 2>/dev/null)"
    grep -qF "builder: $model ($cli)" "$d/$cli.out" \
      || fail "routes() did not print ($cli) for builder: $(cat "$d/$cli.out")"
    grep -qF "reviewer: $model ($cli)" "$d/$cli.out" \
      || fail "routes() did not print ($cli) for reviewer: $(cat "$d/$cli.out")"
    if [ "$cli" != codex ] && [ -e "$d/called" ] && grep -qx 'codex' "$d/called"; then
      fail "routes() invoked codex for $cli"
    fi
  done
  rm -f "$d/called" "$d/bogus.out"
  # shellcheck disable=SC2016 # expanded inside fx_in
  PATH=$d/bin:$PATH HOST=$d/host.json fx_in '
    seat() { echo "{\"agent\":\"bogus\",\"model\":\"bogus-1\",\"effort\":\"low\"}"; }
    routes > "'"$d"'/bogus.out" 2>&1
  '
  [ "$RC" != 0 ] || fail "routes() silently succeeded for bogus CLI: $(cat "$d/bogus.out")"
  grep -qF 'unsupported CLI' "$d/bogus.out" \
    || fail "routes() did not report unsupported CLI for bogus: $(cat "$d/bogus.out")"
  [ ! -e "$d/called" ] || fail "routes() invoked a CLI for bogus: $(cat "$d/called")"
}

# Bug (#3795): tasess() had no *) branch so an unknown CLI silently exited 0 instead of failing.
t_clitasess() {
  local d=$T/$CASE/ta clis cli w want_bin
  setup '[]'; agystub
  schema_clis clis
  cli_rec_bins "$d"
  echo 'OK' > "$STUB/codex-answer"
  echo 'OK' > "$STUB/opencode-answer"
  printf '%s\n' 'echo '\''{"type":"result","is_error":false,"subtype":"success","result":"OK","num_turns":1,"usage":{"input_tokens":1,"output_tokens":1}}'\''' > "$STUB/build"
  printf '%s\n' 'echo '\''{"event":"result","result":{"status":"SUCCESS","response":"OK","num_turns":1,"usage":{"input_tokens":1,"output_tokens":1}}}'\''' > "$STUB/agy-cmd"
  w=$T/$CASE/cards/wt
  git -C "$R" worktree add -q --detach "$w"
  mkdir -p "$w.rv" "$d/out"
  echo '{}' > "$w.settings"
  for cli in "${clis[@]}"; do
    want_bin=${CLIBIN[$cli]:-$cli}
    rm -f "$d/called" "$d/out/$cli.txt" "$d/out/$cli.ev" "$d/out/$cli.err"
    # shellcheck disable=SC2016 # expanded inside fx_in
    PATH=$d/bin:$PATH CLI=$cli W=$w D=$d fx_in '
      export REVIEW_TIMEOUT=30; stopped=""
      tasess "$CLI" m low "" "$W" q "$D/out/$CLI.txt" "$D/out/$CLI.ev" "$D/out/$CLI.err" 30
      exit "$rc"
    '
    [ "$RC" = 0 ] || fail "tasess() failed for $cli (exit $RC): $(cat "$d/out/$cli.err" "$T/$CASE/run.out" 2>/dev/null)"
    [ -s "$d/called" ] && [ "$(sort -u "$d/called")" = "$want_bin" ] \
      || fail "tasess() for $cli invoked wrong CLI(s): $(cat "$d/called" 2>/dev/null)"
  done
  rm -f "$d/called" "$d/out/bogus.txt" "$d/out/bogus.ev" "$d/out/bogus.err"
  # shellcheck disable=SC2016 # expanded inside fx_in
  PATH=$d/bin:$PATH W=$w D=$d fx_in '
    stopped=""
    tasess bogus m low "" "$W" q "$D/out/bogus.txt" "$D/out/bogus.ev" "$D/out/bogus.err" 30
    exit "$rc"
  '
  [ "$RC" != 0 ] || fail "tasess() silently succeeded for bogus CLI"
  grep -qF 'unsupported CLI bogus' "$d/out/bogus.err" \
    || fail "tasess() did not name bogus in error: $(cat "$d/out/bogus.err")"
  [ ! -e "$d/called" ] || fail "tasess() invoked a CLI for bogus: $(cat "$d/called")"
}

# Bug (#3795): healsrun() must dispatch each of the 4 CLIs to its own branch and fail loudly on unknown CLIs.
t_clihealsrun() {
  local d=$T/$CASE/hc clis cli w want_bin
  setup '[]'; agystub
  schema_clis clis
  cli_rec_bins "$d"
  echo 'OK' > "$STUB/codex-answer"
  echo 'OK' > "$STUB/opencode-answer"
  printf '%s\n' 'echo '\''{"type":"result","is_error":false,"result":"OK","usage":{"input_tokens":1,"output_tokens":1}}'\''' > "$STUB/build"
  printf '%s\n' 'echo '\''{"event":"result","result":{"status":"SUCCESS","response":"OK","num_turns":1,"usage":{"input_tokens":1,"output_tokens":1}}}'\''' > "$STUB/agy-cmd"
  w=$T/$CASE/cards/wt
  git -C "$R" worktree add -q --detach "$w"
  mkdir -p "$d/out"
  for cli in "${clis[@]}"; do
    want_bin=${CLIBIN[$cli]:-$cli}
    rm -f "$d/called" "$d/out/$cli.ask" "$d/out/$cli.out" "$d/out/$cli.err" "$d/out/$cli.ans" "$d/out/$cli.use"
    echo 'check' > "$d/out/$cli.ask"
    # shellcheck disable=SC2016 # expanded inside fx_in
    PATH=$d/bin:$PATH CLI=$cli W=$w D=$d fx_in '
      . "$HERE/lib/healscheck.sh"
      step=$(jq -cn --arg a "$CLI" "{agent: \$a, model: \"m\", effort: \"low\"}")
      healsrun "$step" "$W" "$D/out/$CLI" 30
    '
    [ "$RC" = 0 ] || fail "healsrun() failed for $cli (exit $RC): $(cat "$d/out/$cli.err" "$T/$CASE/run.out" 2>/dev/null)"
    [ "$(jq -r .cli "$d/out/$cli.use")" = "$cli" ] \
      || fail "healsrun() .use cli mismatch for $cli: $(cat "$d/out/$cli.use" 2>/dev/null)"
    [ -s "$d/called" ] && [ "$(sort -u "$d/called")" = "$want_bin" ] \
      || fail "healsrun() for $cli invoked wrong CLI(s): $(cat "$d/called" 2>/dev/null)"
  done
  rm -f "$d/called" "$d/out/bogus.err"
  echo 'check' > "$d/out/bogus.ask"
  # shellcheck disable=SC2016 # expanded inside fx_in
  PATH=$d/bin:$PATH W=$w D=$d fx_in '
    . "$HERE/lib/healscheck.sh"
    healsrun "{\"agent\":\"bogus\",\"model\":\"m\",\"effort\":\"low\"}" "$W" "$D/out/bogus" 30
  '
  [ "$RC" = 1 ] || fail "healsrun() did not exit 1 for bogus CLI (exit $RC)"
  grep -qF 'not bogus' "$d/out/bogus.err" \
    || fail "healsrun() did not name bogus in error: $(cat "$d/out/bogus.err")"
  [ ! -e "$d/called" ] || fail "healsrun() invoked a CLI for bogus: $(cat "$d/called")"
}

# Bug (#3795): any hooks/*-hook.sh dropping per-command Cwd/workdir before calling filing-hook.sh would hold/adopt the wrong project.
t_hookscwd() {
  local d=$T/$CASE/hk plug alpha beta beta_real hook name pre_ev post_ev pre_in post_in got_n got_cwd
  mkdir -p "$d/plug" "$d/alpha/.conveyor" "$d/beta/.conveyor"
  plug=$d/plug alpha=$d/alpha beta=$d/beta
  copy_engine "$plug/conveyor"
  cp -a "$SRC/../hooks" "$plug/hooks"
  cat > "$plug/shim.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = conveyor/foreman/foreman.sh ] && { [ "\${2:-}" = filing ] || [ "\${2:-}" = filed ]; }; then
  jq -c --arg mode "\$2" '{mode: \$mode, cwd: .cwd}' >> "$d/shim.log"
fi
echo '{}'
EOF
  chmod +x "$plug/shim.sh"
  for r in "$alpha" "$beta"; do
    git -C "$r" init -q
    git -C "$r" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
    echo '{"labels":{"built":"built","followup":"followup","type":"bug","priorities":["P1"],"areaPrefix":"area:","nonProductAreas":[]}}' > "$r/.conveyor/project.json"
  done
  beta_real=$(cd "$beta" && pwd -P)
  local seen=()
  for hook in "$plug"/hooks/*-hook.sh; do
    name=${hook##*/}
    seen+=("$name")
    case $name in
      agy-hook.sh)
        pre_ev=PreToolUse post_ev=PostToolUse
        pre_in=$(jq -cn --arg d "$alpha" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"1",args:{CommandLine:"gh issue create --title x --body y",Cwd:"../beta"}}}')
        post_in=$(jq -cn --arg d "$alpha" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"1",args:{CommandLine:"gh issue create --title x --body y",Cwd:"../beta"}},toolResponse:{output:"ok"}}')
        ;;
      codex-hook.sh)
        pre_ev=PreToolUse post_ev=PostToolUse
        pre_in=$(jq -cn --arg d "$alpha" '{session_id:"s1",cwd:$d,transcript_path:"",tool_name:"Bash",tool_use_id:"1",tool_input:{command:"gh issue create --title x --body y",workdir:"../beta"}}')
        post_in=$(jq -cn --arg d "$alpha" '{session_id:"s1",cwd:$d,transcript_path:"",tool_name:"Bash",tool_use_id:"1",tool_input:{command:"gh issue create --title x --body y",workdir:"../beta"},tool_response:{output:"ok"}}')
        ;;
      opencode-hook.sh)
        pre_ev=pretool post_ev=posttool
        pre_in=$(jq -cn --arg d "$alpha" '{session_id:"s1",cwd:$d,tool_name:"Bash",tool_use_id:"1",tool_input:{command:"gh issue create --title x --body y",workdir:"../beta"}}')
        post_in=$(jq -cn --arg d "$alpha" '{session_id:"s1",cwd:$d,tool_name:"Bash",tool_use_id:"1",tool_input:{command:"gh issue create --title x --body y",workdir:"../beta"},tool_response:{output:"ok"}}')
        ;;
      *) fail "unhandled hook file $name in t_hookscwd" ;;
    esac
    : > "$d/shim.log"
    HOME=$d XDG_STATE_HOME=$d/state CONVEYOR_CODEX_CMD=$d/missing bash "$hook" "$pre_ev" <<<"$pre_in" > "$d/$name.pre.out" 2>&1 \
      || fail "$name $pre_ev failed: $(cat "$d/$name.pre.out")"
    HOME=$d XDG_STATE_HOME=$d/state CONVEYOR_CODEX_CMD=$d/missing bash "$hook" "$post_ev" <<<"$post_in" > "$d/$name.post.out" 2>&1 \
      || fail "$name $post_ev failed: $(cat "$d/$name.post.out")"
    got_n=$(wc -l < "$d/shim.log")
    [ "$got_n" = 2 ] || fail "$name did not forward both filing and filed to filing-hook.sh (got $got_n): $(cat "$d/shim.log" "$d/$name.pre.out" "$d/$name.post.out")"
    for mode in filing filed; do
      got_cwd=$(jq -r --arg m "$mode" 'select(.mode == $m) | .cwd' "$d/shim.log")
      [ -n "$got_cwd" ] && got_cwd=$(cd "$got_cwd" 2>/dev/null && pwd -P)
      [ "$got_cwd" = "$beta_real" ] \
        || fail "$name $mode passed cwd=$got_cwd, want $beta_real: $(cat "$d/shim.log")"
    done
  done
  [ "${seen[*]}" = "agy-hook.sh codex-hook.sh opencode-hook.sh" ] \
    || fail "unexpected hooks/*-hook.sh list: ${seen[*]}"
}

# Bug (#4610): tasess() gave non-debug Claude sessions no Bash tool and no review-records folder, ocrun() denied
# OpenCode's shell, and PSASK/TAEXPLAIN omitted git diff guidance or denied git existed.
t_tasessreadonly() {
  local d=$T/$CASE/ro w=$T/$CASE/cards/wt
  setup '[]'
  mkdir -p "$d/bin" "$d/out" "$ST/testactions" "$d/outside/sub"
  echo secret > "$d/outside/target.txt"
  git -C "$R" worktree add -q --detach "$w" || fail "worktree"
  touch "$w/target.txt"
  ln -s "$d/outside/sub" "$w/link"
  printf '{"id":"h111111111111","finding":"heal-seed"}\n' > "$ST/selfheals.jsonl"
  printf '{"id":"d222222222222","finding":"declined-seed"}\n' > "$ST/declined.jsonl"
  mkfifo "$d/ready" "$d/hold" || fail "stop fifo"
  # stub: records claude args, prompt, read-only records folder check, and optionally holds on FIFO for TERM stop
  cat > "$d/bin/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --help ] || { printf '%s\n' '  --restricted'; exit 0; }
[ "${1:-}" != --version ] || { echo '2.1.329 (Claude Code)'; exit 0; }
printf '%s\n' "$*" > "$RO_OUT.args"
cat > "$RO_OUT.prompt"
if [ -d "$RO_WT.rv" ]; then
  { cp "$RO_WT.rv/selfheals.jsonl" "$RO_OUT.heals" 2>/dev/null; cp "$RO_WT.rv/declined.jsonl" "$RO_OUT.dec" 2>/dev/null; }
  { echo x > "$RO_WT.rv/probe"; } 2>/dev/null; echo "rv_write=$?" > "$RO_OUT.rv"
  [ ! -e "$RO_WT.rv/probe" ] || rm -f "$RO_WT.rv/probe"
else
  echo "rv_missing" > "$RO_OUT.rv"
fi
if [ -n "${RO_STOP:-}" ]; then
  echo ready > "$RO_READY"; read -r < "$RO_HOLD"; exit 143
fi
echo '{"type":"result","is_error":false,"subtype":"success","result":"OK","num_turns":1,"usage":{"input_tokens":1,"output_tokens":1}}'
EOF
  chmod +x "$d/bin/claude"
  # stub: records opencode config/env and runs opencode/v2 execute.before in --readonly mode against real guard rules
  cat > "$d/bin/opencode" <<'EOF'
#!/usr/bin/env bash
[ "$1" != --version ] || { echo 'opencode v2.4.4'; exit 0; }
[ "$*" != 'run --help' ] || { printf '%s\n' '  --archived' '  --standalone'; exit 0; }
cat > "$RO_OUT.prompt"
printf '%s\n' "$OPENCODE_CONFIG_CONTENT" > "$RO_OUT.cfg"
printf '%s\n' "${CONVEYOR_GUARD_SETTINGS:-}" > "$RO_OUT.gs"
p=$(jq -r '.plugin[0]' <<<"$OPENCODE_CONFIG_CONTENT"); p=${p#file://}
node --input-type=module -e '
import { join } from "node:path"
const [p, wt] = process.argv.slice(1)
const e = (await import("node:fs")).readFileSync(join(p, "package.json"), "utf8")
const mod = (await import(join(p, JSON.parse(e).exports["./server"]))).default
const hooks = {}
await mod.setup({ tool: { hook: async (n, fn) => { hooks[n] = fn } } })
const calls = [
  ["allow_git_log", "shell", { command: "git log -n 1" }],
  ["allow_rv_read", "read", { path: wt + ".rv/selfheals.jsonl" }],
  ["deny_git_out", "shell", { command: "git log --output=/tmp/x" }],
  ["deny_chain", "shell", { command: "git log -n 1 && ls" }],
  ["deny_rv_git", "shell", { command: "git log -n 1", workdir: wt + ".rv" }],
  ["deny_write", "write", { path: "a.txt", content: "x" }],
  ["deny_edit", "edit", { path: "a.txt", oldString: "a", newString: "b" }],
  ["deny_sym_shell", "shell", { command: "ls", workdir: "link/.." }],
  ["deny_sym_read", "read", { path: "link/../target.txt" }],
  ["deny_sym_grep", "grep", { pattern: "secret", path: "link/.." }],
  ["deny_sym_glob", "glob", { pattern: "*", path: "link/.." }],
  ["deny_sym_list", "list", { path: "link/.." }],
]
for (const [label, tool, input] of calls) {
  try { await hooks["execute.before"]({ tool, sessionID: "s1", input }); console.log(label + ":allow") }
  catch { console.log(label + ":deny") }
}' "$p" "$RO_WT" > "$RO_OUT.oc" 2>&1 || exit 1
echo '{"type":"text","part":{"type":"text","text":"OK"}}'
echo '{"type":"step_finish","part":{"cost":0,"tokens":{"input":1,"output":1}}}'
EOF
  chmod +x "$d/bin/opencode"

  local mode id mw rec
  for mode in pattern-scan ssot-audit; do
    id="0000000000${mode:0:1}1"
    mw=$w-$mode
    git -C "$R" worktree add -q --detach "$mw" || fail "worktree $mode"
    rec=$(jq -cn --arg id "$id" --arg a "$mode" '{id: $id, action: $a, cli: "claude", model: "m", effort: "low", state: "running"}')
    # Run through tarun() so its tools=Read,Grep,Glob,Bash setting (not tasess()'s default) is exercised.
    # shellcheck disable=SC2016 # expanded inside fx_in
    PATH=$d/bin:$PATH RO_OUT=$d/out/$mode RO_WT=$mw RO_REC=$rec fx_in '
      tarun "$RO_REC" "$RO_WT" "scan body"
    '
    [ "$RC" = 0 ] || fail "$mode claude tarun failed ($RC): $(cat "$ST/testactions/$id.err" "$T/$CASE/run.out" 2>/dev/null)"
    local args prompt
    args=$(cat "$d/out/$mode.args")
    prompt=$(cat "$d/out/$mode.prompt")
    [[ " $args " == *" --tools Read,Grep,Glob,Bash "* && " $args " == *" --permission-mode default "* && " $args " == *" --add-dir $mw.rv "* ]] \
      || fail "$mode claude missing Bash/default/add-dir: $args"
    [[ "$args" != *"Bash(git"* ]] || fail "$mode claude has forbidden git allow rule: $args"
    [[ "$prompt" == *"Bash"* && "$prompt" == *"git log"* && "$prompt" == *"$mw.rv/selfheals.jsonl"* && "$prompt" == *"$mw.rv/declined.jsonl"* ]] \
      || fail "$mode prompt missing shell or records paths: $prompt"
    grep -qF 'heal-seed' "$d/out/$mode.heals" && grep -qF 'declined-seed' "$d/out/$mode.dec" \
      && [ "$(cat "$d/out/$mode.rv")" = rv_write=1 ] \
      || fail "$mode records folder missing content or writable: $(cat "$d/out/$mode.rv" "$d/out/$mode.heals" "$d/out/$mode.dec" 2>/dev/null)"
    [ ! -e "$mw.rv" ] || fail "$mode left $mw.rv behind after run"
  done

  # Verify PSASK/TAEXPLAIN prompt text updates directly.
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in '. "$HERE/lib/patternscan.sh" || exit 1
    [[ $PSASK == *"Read the commits'\'' diffs and messages before you name a cause."* ]] || exit 2
    [[ $TAEXPLAIN != *"you have no git"* ]] || exit 3'
  [ "$RC" = 0 ] || fail "PSASK or TAEXPLAIN text mismatch (rc $RC): $(cat "$T/$CASE/run.out")"

  # Verify TERM stop cleans up <wt>.rv.
  # shellcheck disable=SC2016 # expanded inside fx_in
  PATH=$d/bin:$PATH RO_OUT=$d/out/stop RO_WT=$w RO_STOP=1 RO_READY=$d/ready RO_HOLD=$d/hold fx_in '
    ( trap "stopped=1" TERM; how=pattern-scan stopped="" tasess claude m low "" "$RO_WT" q "$RO_OUT.txt" "$RO_OUT.ev" "$RO_OUT.err" 30 ) &
    tp=$!
    exec 6<>"$RO_READY"; read -r -t 10 -u 6 _ || { kill -KILL "$tp" 2>/dev/null; exit 3; }
    [ -d "$RO_WT.rv" ] || { kill -KILL "$tp" 2>/dev/null; exit 4; }
    kill -TERM "$tp"
    wait "$tp"
  '
  [ "$RC" = 0 ] && [ ! -e "$w.rv" ] || fail "stopped run failed ($RC) or left $w.rv behind"

  # Verify debug run keeps its own args, no --add-dir, no cb-ast allow rule, no records folder, no prepended prompt.
  # shellcheck disable=SC2016 # expanded inside fx_in
  PATH=$d/bin:$PATH RO_OUT=$d/out/debug RO_WT=$w fx_in '
    how=debug stopped="" tools=Read,Grep,Glob,Bash,Edit,Write pm=acceptEdits box=(--settings "{}")
    tasess claude m low "" "$RO_WT" "debug body" "$RO_OUT.txt" "$RO_OUT.ev" "$RO_OUT.err" 30
    exit "$rc"
  '
  [ "$RC" = 0 ] || fail "debug claude tasess failed ($RC): $(cat "$d/out/debug.err")"
  local dargs dprompt
  dargs=$(cat "$d/out/debug.args")
  dprompt=$(cat "$d/out/debug.prompt")
  [[ "$dargs" == *"--tools Read,Grep,Glob,Bash,Edit,Write"* && "$dargs" == *"--permission-mode acceptEdits"* && "$dargs" != *"--add-dir"* && "$dargs" != *"cb-ast"* ]] \
    || fail "debug claude args changed: $dargs"
  [ "$dprompt" = "debug body" ] && [ "$(cat "$d/out/debug.rv")" = rv_missing ] \
    || fail "debug run got scan prompt or records folder: $dprompt / $(cat "$d/out/debug.rv")"

  # Verify OpenCode ro-shell runs opencode/v2 plugin in --readonly mode with agy/guard.mjs readcmd() screening.
  # shellcheck disable=SC2016 # expanded inside fx_in
  PATH=$d/bin:$PATH RO_OUT=$d/out/oc RO_WT=$w fx_in '
    export REVIEW_TIMEOUT=30; how=pattern-scan stopped=""
    tasess opencode opencode:p/m low "" "$RO_WT" "oc body" "$RO_OUT.txt" "$RO_OUT.ev" "$RO_OUT.err" 30
    exit "$rc"
  '
  [ "$RC" = 0 ] || fail "opencode ro-shell tasess failed ($RC): $(cat "$d/out/oc.err" "$T/$CASE/run.out" 2>/dev/null)"
  jq -e --arg rv "$w.rv/**" '.permission.shell == "allow" and .permission.external_directory[$rv] == "allow" and (.plugin | length == 1)' "$d/out/oc.cfg" >/dev/null \
    || fail "opencode ro-shell config wrong: $(cat "$d/out/oc.cfg")"
  [ "$(cat "$d/out/oc.gs")" = "--readonly" ] && [ ! -e "$w.rv" ] || fail "opencode ro-shell guard mode or cleanup wrong"
  local want_oc
  want_oc=$(printf '%s\n' allow_git_log:allow allow_rv_read:allow deny_git_out:deny deny_chain:deny deny_rv_git:deny deny_write:deny deny_edit:deny deny_sym_shell:deny deny_sym_read:deny deny_sym_grep:deny deny_sym_glob:deny deny_sym_list:deny)
  [ "$(cat "$d/out/oc.oc")" = "$want_oc" ] || fail "opencode ro-shell guard decisions wrong: $(cat "$d/out/oc.oc")"
  git -C "$R" worktree remove --force "$w" 2>/dev/null || :
}
