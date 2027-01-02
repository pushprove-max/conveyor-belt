#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: dirty registered Research lane folder reporting and --new-folder (#4011 slice 3), and --default-model.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A direct Claude start hid a failed repair of tracked settings and left the worktree behind main.
t_researchtrackedsettings() {
  setup '[]'
  local w=$R-research out
  mkdir -p "$R/.claude" &&
    echo '{"env":{"CLAUDE_CODE_SHELL":"/bin/false"}}' > "$R/.claude/settings.local.json" &&
    git -C "$R" add -f .claude/settings.local.json &&
    git -C "$R" commit -qm "track settings" &&
    git -C "$R" worktree add -q --detach "$w" HEAD &&
    git -C "$R" commit --allow-empty -qm "advance main" &&
    git -C "$R" push -q origin main || fail "prepare stale research worktree with tracked settings"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_LANE=research CONVEYOR_RESEARCH_CLI=claude CLAUDE_CODE_SHELL=/bin/false \
    bash "$SRC/lanes/research.sh" start <<<"$(jq -cn --arg cwd "$w" '{source:"startup",cwd:$cwd}')") ||
    fail "direct Claude start failed"
  [[ $out == *"untracked settings"*"# Your code is main at $(git -C "$R" rev-parse --short HEAD)."* ]] ||
    fail "start text omitted the repair error or the new commit: $out"
  [ "$(git -C "$w" rev-parse HEAD)" = "$(git -C "$R" rev-parse HEAD)" ] || fail "research stayed behind main"
}

. "$(dirname "${BASH_SOURCE[0]}")/helpers/research.sh"

# Old worktrees must start without a second create or losing their reports.
t_researcholdreports() {
  local pin=a234567890123456789012345678901234567890
  setup '[]'
  export XDG_DATA_HOME=$STUB/data
  local engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  mkdir -p "$engine/lanes"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude",model:"m",effort:"high"}'
  local w=$R-research out
  savedreports
  echo history > "$w/reports/INDEX.md"
  chmod a-w "$w" "$w/reports"
  echo 'cat reports/old.md > "$STUB/read"' > "$STUB/build"
  out=$(loop lane research exec --cli claude </dev/null 2>&1) || fail "restart old lane: $out"
  grep -qx finding "$STUB/read" && grep -qx history "$w/reports/INDEX.md" && grep -qxF '*' "$w/reports/.gitignore" ||
    fail "old reports lost at startup"
  grep -qxF '*' "$w/reports/research/.gitignore" && [ ! -e "$w/reports/research/INDEX.md" ] ||
    fail "old index copied or new ignore file missing"
  out=$(jq -cn --arg d "$w/reports" '{cwd:$d,source:"compact"}' | bash "$SRC/lanes/research.sh" start)
  [[ $out == *"reports/research/INDEX.md"*"reports/INDEX.md"* && $out == *"An MCP server runs outside the sandbox"* ]] ||
    fail "old lane start omits an index or MCP warning: $out"
  [[ $out == *'$CB_BROWSER_URL'* && $out == *'$PLAYWRIGHT_MCP_CDP_ENDPOINT'* ]] ||
    fail "research start omits browser discovery line: $out"
  # A saved pane can still have a PATH from before the browser command shipped.
  local cli tool clean=$STUB/old-path expected
  mkdir "$clean" || fail "make the saved pane's PATH"
  for tool in bash cat dirname git jq python3 uname; do
    ln -s "$(type -P "$tool")" "$clean/$tool" || fail "put $tool on the saved pane's PATH"
  done
  printf -v expected %q "$SRC/../bin/"
  for cli in claude codex opencode antigravity; do
    out=$(jq -cn --arg d "$w/reports" '{cwd:$d,source:"compact"}' |
      PATH=$clean CONVEYOR_RESEARCH_CLI=$cli bash "$SRC/lanes/research.sh" start) ||
      fail "$cli research start failed without the browser command on PATH"
    [[ $out == *"$expected"* && $out == *"Build a mockup where the owner can watch it."* && $out == *"If a subagent builds it"* && $out != *"watch <file.html>"* && $out != *"The Browser dock opens it by itself."* ]] ||
      fail "$cli research start omitted the mockup steps rule or kept manual watch: $out"
    out_b=$(jq -cn --arg d "$w/reports" '{cwd:$d,source:"compact"}' |
      PATH=$clean CB_BROWSER_URL=http://127.0.0.1:20001 CONVEYOR_RESEARCH_CLI=$cli bash "$SRC/lanes/research.sh" start) ||
      fail "$cli research start failed with browser env"
    [[ $out_b == *"The Browser dock opens it by itself."* ]] ||
      fail "$cli research start with browser env omitted auto-open sentence: $out_b"
  done
}

savedreports() {
  local w=$R-research
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "make old worktree"
  mkdir -p "$w/reports"
  echo '*' > "$w/reports/.gitignore"
  echo finding > "$w/reports/old.md"
}

reportfollow() {
  setup '[]'
  savedreports
  local w=$R-research
  mkdir -p "$R/reports/research"
  echo project > "$R/reports/$1"
  git -C "$R" add reports && git -C "$R" commit -qm report && git -C "$R" push -q origin main || fail "publish project report"
  out=$(jq -cn --arg d "$w" '{cwd:$d,source:"startup"}' |
    CONVEYOR_MAIN=$R CONVEYOR_LANE=research CONVEYOR_RESEARCH_CLI=$2 CONVEYOR_RESEARCH_REPORTS=$w/reports \
      bash "$SRC/lanes/research.sh" start) ||
    fail "saved command could not start: $out"
}

# Saved launches skip exec and can miss the new reports folder on CLIs without Claude's shell refresh.
checksavedlaunch() {
  local out
  reportfollow old.md "$1"
  local w=$R-research
  grep -qx finding "$w/reports/old.md" && grep -qxF '*' "$w/reports/research/.gitignore" &&
    [[ $out == *"update from main failed"* ]] || fail "saved launch lost a report or hid the collision: $out"
  cat "$w/reports/old.md" > "$w/reports/research/new.md" || fail "$1 cannot write a report after a saved launch"
}

t_researchsavedlaunch() { checksavedlaunch claude; }
t_researchsavedopencode() { checksavedlaunch opencode; }

# Without Foreman the first tool call must upgrade the old settings without SessionStart.
savedguard() {
  setup '[]'
  savedreports
  local w=$R-research ld=$ST/lanes/research out cmd G=$STUB/sandbox
  local -x TMPDIR=$T/$CASE/tmp PATH=$G:$PATH
  mkdir -p "$G" "$ld" "$TMPDIR"
  . "$SRC/tests/helpers/setup.sh"
  sandboxstubs
  out=$(jq -cn --arg d "$w" '{cwd:$d,tool_name:"Bash",tool_input:{command:"cat reports/old.md > reports/research/new.md"}}' |
    CONVEYOR_MAIN=$R CONVEYOR_LANE=research CONVEYOR_RESEARCH_CLI=$1 CONVEYOR_RESEARCH_REPORTS=$w/reports \
      CONVEYOR_RESEARCH_DIR=$ld bash "$SRC/lanes/research.sh" guard) || fail "$1 guard failed: $out"
  cmd=$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$out") &&
    (cd "$w" && bash -c "$cmd") && grep -qx finding "$w/reports/research/new.md" &&
    grep -qx finding "$w/reports/old.md" && grep -qxF '*' "$w/reports/research/.gitignore" ||
    fail "$1 failed to read and write reports on first use: $out"
}

t_researchsavedcodex() { savedguard codex; }
t_researchsavedantigravity() { savedguard antigravity; }

# Following main after the launch check must not introduce a tracked file that breaks every shell command.
t_researchfollowcollision() {
  local out
  reportfollow research/project.md claude
  [[ $out == *"update from main failed"*"reports/research/project.md"* && ! -e $R-research/reports/research/project.md ]] ||
    fail "follow broke the writable folder or hid the tracked file: $out"
}

# A tracked file in the new folder must stop launch before the lane touches its ignore file.
t_researchreportcollision() {
  setup '[]'
  local pin=a234567890123456789012345678901234567890
  local -x XDG_DATA_HOME=$STUB/data PATH=$STUB/sandbox:$PATH TMPDIR=$T/$CASE/tmp
  mkdir -p "$TMPDIR"
  researchver "$XDG_DATA_HOME/conveyor/versions/$pin"
  # A refused first setup saves no choice, so the retry needs all three flags.
  tune --arg pin "$pin" '.plugin = {commit:$pin} | del(.lanes.research)'
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  jq -n '{at:now,clis:{claude:["opus"]}}' > "$ST/clis.json"
  local choice=(--cli claude --model opus --effort high)
  local out
  mkdir -p "$R/reports/research"
  echo project > "$R/reports/research/project file"
  git -C "$R" add reports && git -C "$R" commit -qm collision || fail "track project report"
  out=$(loop lane research create "${choice[@]}" 2>&1) && fail "create accepted tracked report"
  [[ $out == *"reports/research/project file"* && ! -e $R-research/reports/research/.gitignore ]] ||
    fail "create changed the folder or omitted the tracked path: $out"
  # A plain retry reuses the detached worktree that still tracks the file.
  [[ $out == *"default branch"*"commit"*"conveyor.sh lane research create --new-folder"*"--cli"*"--model"*"--effort"* ]] ||
    fail "refusal did not explain how to leave the stale worktree: $out"
  git -C "$R" mv "reports/research/project file" reports/ && git -C "$R" commit -qm relocate || fail "move project report"
  out=$(loop lane research create --new-folder "${choice[@]}" 2>&1) || fail "refusal advice failed: $out"
  local cmd
  cmd=$(sed -n 's/^conveyor: start the research lane with: //p' <<<"$out")
  # Without a host record, resolving the folder again opens the old, blocked worktree.
  unlink "$XDG_CONFIG_HOME/conveyor/host.json" || fail "remove host record"
  echo 'pwd -P > "$STUB/started"' > "$STUB/build"
  PATH=$STUB:$PATH bash -c "$cmd" </dev/null && [ "$(cat "$STUB/started")" = "$(cd "$R-research-2" && pwd -P)" ] ||
    fail "new launch command did not start in the recovered worktree: $out"
  grep -qx project "$R-research/reports/research/project file" &&
    grep -qx project "$R-research-2/reports/project file" &&
    grep -qxF '*' "$R-research-2/reports/research/.gitignore" || fail "retry lost the old worktree or missed the move"
}

# Bug caught (#4011 slice 3): lane research create reported no branch/file count for dirty registered folders,
# offered no --new-folder path to leave the dirty folder untouched, and left orphaned worktrees on failed --new-folder.
t_researchnewfolder() {
  local pin=a234567890123456789012345678901234567890 engine host old_w new_w new_w2 out host_before mode_before wt_before
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  host=$XDG_CONFIG_HOME/conveyor/host.json
  old_w=$T/$CASE/custom-dirty
  new_w=$R-research
  new_w2=$R-research-2
  mkdir -p "$engine/lanes" "$XDG_CONFIG_HOME/conveyor"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  # stub: fail codex readiness check first to prove failed --new-folder cleans up its new worktree.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then echo 'codex-cli 0.200.0'; exit 0; fi
if [ "$*" = 'exec --help' ]; then echo 'no bypass flag'; exit 0; fi
exit 1
EOF
  chmod +x "$STUB/codex"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | del(.lanes)'
  jq -n '{at:now,clis:{codex:["gpt-6.2-sol"]}}' > "$ST/clis.json"

  # Register an existing dirty folder on branch wip-notes with a modified file and a renamed file.
  git -C "$R" worktree add -q -b wip-notes "$old_w" HEAD || fail "worktree add failed"
  echo "second" > "$old_w/b.txt" && git -C "$old_w" add b.txt && git -C "$old_w" commit -qm "add b"
  echo "dirty" > "$old_w/a.txt"
  git -C "$old_w" mv b.txt b-renamed.txt
  mkdir -p "$old_w/reports" && echo "note" > "$old_w/reports/untracked.md"
  mode_before=$(p_owner "$old_w/a.txt" | cut -d ' ' -f 3)
  wt_before=$(git -C "$R" worktree list --porcelain | grep -c '^worktree ')
  jq -cn --arg m "$R" --arg w "$old_w" '{records:[{repo:"alpha",main:$m,lanes:{research:{worktree:$w}}}]}' > "$host"
  host_before=$(cat "$host")

  # 1. Invalid --new-folder usage (duplicate, exec mode) is refused with exit 2.
  local rc=0
  loop lane research create --cli codex --model gpt-6.2-sol --effort high --new-folder --new-folder >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "expected exit 2 for duplicate --new-folder, got $rc"
  rc=0
  loop lane research exec --cli codex --model gpt-6.2-sol --effort high --new-folder >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "expected exit 2 for --new-folder in exec mode, got $rc"

  # 2. Create without --new-folder reports branch name and exact changed file count (rename counts as 1, untracked ignored).
  out=$(loop lane research create --cli codex --model gpt-6.2-sol --effort high 2>&1) \
    && fail "create succeeded on dirty registered folder: $out"
  grep -qxF "conveyor: the research lane's worktree $old_w is on wip-notes with 2 changed files; commit or drop them, or run create with --new-folder" <<<"$out" \
    || fail "unexpected dirty-branch message: $out"
  [ "$(git -C "$old_w" symbolic-ref -q --short HEAD)" = wip-notes ] || fail "old folder left branch wip-notes"
  [ "$(cat "$old_w/a.txt")" = dirty ] || fail "old folder lost modification"
  [ -f "$old_w/b-renamed.txt" ] && [ ! -e "$old_w/b.txt" ] || fail "old folder lost rename"
  [ "$(p_owner "$old_w/a.txt" | cut -d ' ' -f 3)" = "$mode_before" ] || fail "old folder mode changed"
  [ "$(cat "$host")" = "$host_before" ] || fail "dirty create mutated host.json: $(cat "$host")"
  [ ! -e "$new_w" ] || fail "dirty create made new folder without --new-folder"

  # 2b. Failed --new-folder run (cxready fails after worktree add) removes the new worktree and keeps host/old folder intact.
  out=$(loop lane research create --cli codex --model gpt-6.2-sol --effort high --new-folder 2>&1) \
    && fail "create --new-folder succeeded despite failing cxready: $out"
  [ ! -e "$new_w" ] || fail "failed --new-folder left worktree $new_w behind"
  [ "$(git -C "$R" worktree list --porcelain | grep -c '^worktree ')" = "$wt_before" ] \
    || fail "failed --new-folder left worktree metadata behind"
  [ "$(cat "$host")" = "$host_before" ] || fail "failed --new-folder mutated host.json: $(cat "$host")"
  [ "$(git -C "$old_w" symbolic-ref -q --short HEAD)" = wip-notes ] && [ "$(cat "$old_w/a.txt")" = dirty ] \
    && [ "$(p_owner "$old_w/a.txt" | cut -d ' ' -f 3)" = "$mode_before" ] \
    || fail "failed --new-folder modified old dirty folder"

  # stub: record codex argv/cwd without invoking a real network CLI.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then echo 'codex-cli 0.200.0'; exit 0; fi
if [ "$*" = 'exec --help' ]; then echo '  --dangerously-bypass-hook-trust'; exit 0; fi
printf '%s\n' "$PWD" > "$STUB/nf-codex-cwd"
EOF
  chmod +x "$STUB/codex"

  # 3. Create with --new-folder leaves old folder untouched, creates $R-research, registers it, and exec runs there.
  out=$(loop lane research create --cli codex --model gpt-6.2-sol --effort high --new-folder 2>&1) \
    || fail "create --new-folder failed: $out"
  [ -d "$new_w" ] || fail "expected new worktree $new_w"
  ! git -C "$new_w" symbolic-ref -q HEAD >/dev/null || fail "new worktree is not detached"
  jq -e --arg w "$new_w" '.records[0].lanes.research == {worktree:$w,cli:"codex",model:"gpt-6.2-sol",effort:"high"}' "$host" >/dev/null \
    || fail "host.json did not register new folder and choice: $(cat "$host")"
  [ "$(git -C "$old_w" symbolic-ref -q --short HEAD)" = wip-notes ] && [ "$(cat "$old_w/a.txt")" = dirty ] \
    && [ "$(p_owner "$old_w/a.txt" | cut -d ' ' -f 3)" = "$mode_before" ] \
    || fail "create --new-folder modified old dirty folder"
  loop lane research exec --cli codex > "$STUB/nf-exec.out" 2>&1 || fail "exec in new folder failed: $(cat "$STUB/nf-exec.out")"
  [ "$(cat "$STUB/nf-codex-cwd")" = "$(cd "$new_w" && pwd -P)" ] || fail "exec did not run in new folder"

  # 4. When $R-research already exists and is dirty, --new-folder picks $R-research-2 without touching either older folder.
  chmod -R u+w "$new_w" && git -C "$new_w" checkout -q -b other-dirty && echo x > "$new_w/a.txt"
  out=$(loop lane research create --cli codex --model gpt-6.2-sol --effort high --new-folder 2>&1) \
    || fail "second create --new-folder failed: $out"
  [ -d "$new_w2" ] || fail "expected numbered new worktree $new_w2"
  jq -e --arg w "$new_w2" '.records[0].lanes.research.worktree == $w' "$host" >/dev/null \
    || fail "host.json did not update to $new_w2: $(cat "$host")"
  [ "$(git -C "$new_w" symbolic-ref -q --short HEAD)" = other-dirty ] && [ "$(cat "$new_w/a.txt")" = x ] \
    || fail "second --new-folder touched $new_w"
  return 0
}

# Bug caught: a CLI whose model list could not be read had no Research lane, as create and exec both needed a model.
t_researchdefaultmodel() {
  local pin=9234567890123456789012345678901234567892 host out cli rec
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$XDG_DATA_HOME/conveyor/versions/$pin/conveyor/lanes" "${host%/*}"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "$XDG_DATA_HOME/conveyor/versions/$pin"
  researchtimeout
  researchexec_stubs
  tune --arg pin "$pin" '.plugin = {commit:$pin} | del(.lanes)'
  # An earlier choice's model and effort must not stay beside the new CLI.
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m,lanes:{research:{cli:"codex",model:"m",effort:"high"}}}]}' > "$host"
  for cli in claude codex opencode antigravity; do
    rec=$STUB/exec-${cli/antigravity/agy}.json
    out=$(loop lane research create --cli "$cli" --default-model 2>&1) || fail "$cli create failed: $out"
    [[ $out == *"exec --cli $cli --default-model"* ]] || fail "$cli create printed another start command: $out"
    jq -e --arg c "$cli" --arg w "$R-research" '.records[0].lanes.research == {worktree:$w,cli:$c}' "$host" >/dev/null \
      || fail "$cli create saved a model: $(cat "$host")"
    loop lane research exec --cli "$cli" --default-model > "$STUB/dm.out" 2>&1 || fail "$cli exec failed: $(cat "$STUB/dm.out")"
    jq -e '(.args | all(test("^--(model|effort)$|model_reasoning_effort") | not)) and .model == null' "$rec" >/dev/null \
      || fail "$cli got a model: $(cat "$rec")"
  done
  jq -e 'has("model") or has("effortLevel") | not' "$R-research/.claude/settings.local.json" >/dev/null \
    || fail "the Claude settings name a model or effort"
  out=$(loop lane research create --cli codex --default-model --effort high 2>&1) && fail "create took an effort with no model: $out"
  return 0
}
