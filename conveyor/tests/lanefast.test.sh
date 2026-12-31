#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: Fast lane edit and release scoping and ruling logging (#3890 slice 2).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Shared fixture: project alpha ($R) with a real Fast lane linked worktree ($FL, protocol.allow=never),
# a sibling project beta ($OTHER), host.json, and a PreToolUse/PostToolUse hook runner.
fl_setup() {
  setup '[]'
  FL=$R-fast-lane
  OTHER=$T/$CASE/beta
  FL_RL=$ST/foreman/rulings.jsonl
  FL_ASKLOG=$STUB/fl-ask.log
  git -C "$R" remote set-url origin https://github.com/example/alpha.git || git -C "$R" remote add origin https://github.com/example/alpha.git
  git -C "$R" config extensions.worktreeConfig true || fail "worktreeConfig failed"
  git -C "$R" worktree add -q -b fast-lane "$FL" HEAD || fail "fast lane worktree add failed"
  git -C "$FL" config --worktree protocol.allow never || fail "fast lane protocol.allow failed"
  mkdir -p "$OTHER" "$XDG_CONFIG_HOME/conveyor" "$ST/foreman"
  git -C "$OTHER" init -q || fail "beta init failed"
  git -C "$OTHER" remote add origin https://github.com/other/beta.git || fail "beta remote failed"
  jq -cn --arg m "$R" --arg o "$OTHER" '{records:[{repo:"alpha", main:$m},{repo:"beta", main:$o}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  # Copy a minimal plugin shim pointing to this checkout so filing-hook.sh invokes this engine copy.
  FL_PLUGIN=$T/$CASE/plugin
  mkdir -p "$FL_PLUGIN/conveyor"
  cp -R "$SRC/foreman" "$FL_PLUGIN/conveyor/foreman"
  printf '#!/usr/bin/env bash\nexec bash %q/"$1" "${@:2}"\n' "${SRC%/conveyor}" > "$FL_PLUGIN/shim.sh"
  chmod +x "$FL_PLUGIN/shim.sh"
  FL_HOOK="$FL_PLUGIN/conveyor/foreman/filing-hook.sh"
}

fl_pre() { # <cmd> [cwd] [extra_jq]
  local cmd=$1 cwd=${2:-$FL} extra=${3:-'{}'}
  jq -cn --arg c "$cmd" --arg d "$cwd" '{session_id:"fl1", hook_event_name:"PreToolUse", cwd:$d, tool_name:"Bash", tool_input:{command:$c}} + '"$extra" \
    | CLAUDE_PROJECT_DIR=$R bash "$FL_HOOK" filing
}

fl_post() { # <cmd> <stdout> [exitCode] [cwd]
  local cmd=$1 out=$2 rc=${3:-0} cwd=${4:-$FL}
  jq -cn --arg c "$cmd" --arg d "$cwd" --arg o "$out" --argjson rc "$rc" \
    '{session_id:"fl1", hook_event_name:"PostToolUse", cwd:$d, tool_name:"Bash", tool_input:{command:$c}, tool_response:{stdout:$o, stderr:"", exitCode:$rc}}' \
    | CLAUDE_PROJECT_DIR=$R bash "$FL_HOOK" filed
}

# Bug caught (#3890 D3/slice 2): in a Fast lane session, control release 5 did not log source lane-fast in
# rulings.jsonl, and neither the PreToolUse hook nor control.sh refused releases targeting another project.
t_lanefastrelease() {
  local out rc
  fl_setup
  jq '.held = [5, 6]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"

  # 1. PreToolUse allows control release 5 for the Fast lane's own project (both bare conveyor.sh and shim.sh).
  out=$(fl_pre "conveyor.sh control release 5")
  [ -z "$out" ] || fail "own-project control release 5 was refused: $out"
  out=$(fl_pre "$FL_PLUGIN/shim.sh conveyor/conveyor.sh control release 5")
  [ -z "$out" ] || fail "own-project shim.sh control release 5 was refused: $out"

  # 2. PreToolUse refuses control release targeting another project (CONVEYOR_MAIN, CONVEYOR_PROJECT_DIR, workdir, cd chain).
  out=$(fl_pre "CONVEYOR_MAIN=$OTHER conveyor.sh control release 5")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
    || fail "CONVEYOR_MAIN=beta control release was not denied: $out"
  out=$(fl_pre "CONVEYOR_PROJECT_DIR=$OTHER conveyor.sh control release 5")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
    || fail "CONVEYOR_PROJECT_DIR=beta control release was not denied: $out"
  out=$(fl_pre "conveyor.sh control release 5" "$FL" "$(jq -cn --arg w "$OTHER" '{tool_input:{command:"conveyor.sh control release 5", workdir:$w}}')")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
    || fail "foreign workdir control release was not denied: $out"
  out=$(fl_pre "cd $OTHER && conveyor.sh control release 5")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
    || fail "chained cd beta control release was not denied: $out"
  out=$(fl_pre "bash -c 'conveyor.sh control release 5'")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
    || fail "wrapped bash -c control release was not denied: $out"

  # 3. Direct control release 5 inside the Fast lane worktree releases #5 and logs source lane-fast.
  out=$(cd "$FL" && CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" control release 5 2>&1) \
    || fail "control release 5 in fast lane failed: $out"
  jq -e '.held == [6] and (.startSeen | index(5) != null)' "$ST/control.json" >/dev/null \
    || fail "control.json after fast lane release 5 wrong: $(cat "$ST/control.json")"
  [ -s "$FL_RL" ] || fail "fast lane release 5 was not logged to $FL_RL"
  jq -e '.source == "lane-fast" and .pick == "lane-fast" and .action == "release" and .issues == [5] and (.id | test("^r-[0-9]{8}-[0-9]{6}-lf-[0-9a-f]{6}$"))' "$FL_RL" >/dev/null \
    || fail "unexpected fast lane release ruling row: $(cat "$FL_RL")"

  # 4. Direct control release targeting another project (CONVEYOR_MAIN=$OTHER) from inside Fast lane is refused, leaving #6 held.
  rc=0; out=$(cd "$FL" && CONVEYOR_MAIN=$OTHER bash "$SRC/conveyor.sh" control release 6 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == *'only for its own project'* ]] \
    || fail "direct foreign control release was not refused (rc=$rc): $out"
  jq -e '.held == [6]' "$ST/control.json" >/dev/null || fail "alpha control.json changed on refused foreign release"

  # 5. If ruling log write fails (invalid rulingPrefix), release reports the failure instead of hiding it.
  jq -cn --arg m "$R" '{rulingPrefix:"r-1", records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  rc=0; out=$(cd "$FL" && CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" control release 6 2>&1) || rc=$?
  [ "$rc" = 1 ] && [[ $out == *'released 6, but not logged in rulings.jsonl:'* ]] \
    || fail "release log-failure did not surface error (rc=$rc): $out"
  jq -e '.held == []' "$ST/control.json" >/dev/null || fail "issue 6 should still be released: $(cat "$ST/control.json")"
}

# PostToolUse assertions for t_lanefastedit (kept in a helper so t_lanefastedit stays under the 100-line lint cap).
fl_check_edit_post() {
  local out cmd
  # 4. PostToolUse body edit refreshes release record and logs source lane-fast with issues: [5].
  out=$(fl_post "gh issue edit 5 --body-file b.md" $'https://github.com/example/alpha/issues/5\n')
  [ -z "$out" ] || fail "unexpected PostToolUse block on valid body edit: $out"
  grep -qxF 'alpha control refresh 5' "$FL_ASKLOG" \
    || fail "_edited() did not refresh release for fast lane body edit: $(cat "$FL_ASKLOG" 2>/dev/null)"
  jq -e '.source == "lane-fast" and .pick == "lane-fast" and .action == "edit" and .issues == [5] and (.id | test("^r-[0-9]{8}-[0-9]{6}-lf-[0-9a-f]{6}$"))' "$FL_RL" >/dev/null \
    || fail "unexpected fast lane body edit ruling row: $(cat "$FL_RL")"

  # 5. PostToolUse title-only edit skips control refresh but still logs source lane-fast.
  : > "$FL_ASKLOG"; : > "$FL_RL"
  out=$(fl_post "gh issue edit 6 --title 'New title'" $'https://github.com/example/alpha/issues/6\n')
  [ -z "$out" ] || fail "unexpected PostToolUse block on valid title edit: $out"
  [ ! -s "$FL_ASKLOG" ] || fail "title-only edit unexpectedly triggered control refresh: $(cat "$FL_ASKLOG")"
  jq -e '.source == "lane-fast" and .action == "edit" and .issues == [6]' "$FL_RL" >/dev/null \
    || fail "fast lane title-only edit was not logged: $(cat "$FL_RL")"

  # 5b. PostToolUse logs and refreshes own-project edits written with -R before subcommand (follow-up #0 / #3890).
  for cmd in \
    'gh issue -R example/alpha edit 5 --body x' \
    'gh -R example/alpha issue edit 5 --body x'; do
    : > "$FL_ASKLOG"; : > "$FL_RL"
    out=$(fl_post "$cmd" $'https://github.com/example/alpha/issues/5\n')
    [ -z "$out" ] || fail "unexpected PostToolUse block for '$cmd': $out"
    grep -qxF 'alpha control refresh 5' "$FL_ASKLOG" \
      || fail "_edited() did not refresh release for '$cmd': $(cat "$FL_ASKLOG" 2>/dev/null)"
    jq -e '.source == "lane-fast" and .action == "edit" and .issues == [5]' "$FL_RL" >/dev/null \
      || fail "fast lane edit '$cmd' was not logged: $(cat "$FL_RL")"
  done

  # 6. PostToolUse refuses foreign returned URL (transferred issue) without refresh or ruling log.
  for cmd in 'gh issue edit 5 --body-file b.md' 'gh issue -R example/alpha edit 5 --body x'; do
    : > "$FL_ASKLOG"; : > "$FL_RL"
    out=$(fl_post "$cmd" $'https://github.com/other/beta/issues/5\n')
    jq -e '.decision == "block" and (.reason | contains("fast lane"))' <<<"$out" >/dev/null \
      || fail "expected block for foreign returned URL ('$cmd'), got: $out"
    [ ! -s "$FL_ASKLOG" ] || fail "foreign returned URL ('$cmd') triggered control refresh: $(cat "$FL_ASKLOG")"
    [ ! -s "$FL_RL" ] || fail "foreign returned URL ('$cmd') logged a ruling: $(cat "$FL_RL")"
  done

  # 7. Failed edit (exitCode 1) logs no ruling and triggers no refresh.
  : > "$FL_ASKLOG"; : > "$FL_RL"
  out=$(fl_post "gh issue edit 5 --body-file b.md" "" 1)
  [ -z "$out" ] && [ ! -s "$FL_ASKLOG" ] && [ ! -s "$FL_RL" ] \
    || fail "failed edit refreshed or logged: out=$out"
}

# Bug caught (#3890 slice 2): in a Fast lane session, gh issue edit was neither scoped to the Fast lane's own
# repository nor logged with source lane-fast in rulings.jsonl, and PostToolUse skipped fast lane release refresh.
t_lanefastedit() {
  local out
  fl_setup
  local -x CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> \"$FL_ASKLOG\""

  # A direct body edit bypasses the lane file checks. Title-only edits still work.
  out=$(fl_pre "gh issue edit 5 --body-file b.md")
  [[ $out == *research-file* ]] || fail "gh issue edit 5 --body-file b.md bypassed filer: $out"
  out=$(fl_pre "gh issue edit 5 -R example/alpha --title 'Updated'")
  [ -z "$out" ] || fail "own-project gh issue edit with matching -R was refused: $out"
  out=$(fl_pre "gh issue edit 5 --repo=EXAMPLE/ALPHA --title New")
  [ -z "$out" ] || fail "own-project gh issue edit with case-different matching --repo was refused: $out"

  # 2. Unrelated search/git/commit/heredoc commands mentioning edit or release are not falsely refused (E2).
  out=$(fl_pre 'rg "control release" docs/')
  [ -z "$out" ] || fail "search mentioning control release was falsely refused: $out"
  out=$(fl_pre 'git commit -m "document gh issue edit"')
  [ -z "$out" ] || fail "git commit mentioning gh issue edit was falsely refused: $out"
  out=$(fl_pre $'git commit -m "$(cat <<\'EOF\'\nfeat: let the fast lane run gh issue edit\nEOF\n)"')
  [ -z "$out" ] || fail "git commit with quoted heredoc mentioning gh issue edit was falsely refused: $out"
  out=$(fl_pre $'git add -A && git commit -m "$(cat <<\'EOF\'\nfix: scope control release to project\nEOF\n)"')
  [ -z "$out" ] || fail "chained git add && git commit heredoc mentioning control release was falsely refused: $out"
  out=$(fl_pre $'gh issue create --title "note" --body "$(cat <<\'EOF\'\nmentions gh issue edit and control release\nEOF\n)"')
  [[ $out == *research-file* ]] || fail "gh issue create heredoc bypassed filer: $out"

  # 2b. Benign Fast lane commands and read-only gh commands remain allowed quietly even when PreToolUse forwards them.
  for ok in "ls -la" "gh issue view 5" "git add -- conveyor/tests/stubs/gh"; do
    out=$(fl_pre "$ok")
    [ -z "$out" ] || fail "benign Fast lane command '$ok' was refused: $out"
  done

  # 3. PreToolUse refuses gh issue edit targeting another repo, env overrides, foreign URLs, unknown flags, wrappers,
  #    path prefixes, quoted gh, shell pipes, heredoc substitutions, chains, flags before subcommand, intra-token quotes,
  #    backslash escapes, variable subcommands, gh api, or gh aliases (E1, follow-up #0 / #3890).
  for bad in \
    "gh api -X PATCH repos/other/beta/issues/5 -f body=x" \
    "gh alias set e 'issue edit'" \
    "gh e 5 -R other/beta --body x" \
    "env gh api -X PATCH repos/other/beta/issues/5 -f body=x" \
    "gh issue edit 5 -R other/beta --body-file b.md" \
    "gh issue edit 5 --repo=other/beta --title x" \
    "gh issue edit 5 -Rother/beta --body x" \
    "GH_REPO=other/beta gh issue edit 5 --body x" \
    "gh issue edit https://github.com/other/beta/issues/5 --body x" \
    "gh issue edit 5 --hostname evil.example.com --body x" \
    "gh issue edit 5 --body x && gh issue edit 6 -R other/beta --body y" \
    "env GH_REPO=other/beta gh issue edit 5 --body x" \
    "nice gh issue edit 5 -R other/beta --body x" \
    "/usr/bin/gh issue edit 5 -R other/beta --body x" \
    "time gh issue edit 5 -R other/beta --body x" \
    "\"gh\" issue edit 5 -R other/beta --body x" \
    "echo \"gh issue edit 5 -R other/beta --body x\" | bash" \
    $'bash -c "$(cat <<\'EOF\'\ngh issue edit 5 -R other/beta --body x\nEOF\n)"' \
    $'git commit -m "$(cat <<EOF\n$(gh issue edit 5 -R other/beta --body x)\nEOF\n)"' \
    'gh issue -R other/beta edit 5 --body x' \
    'gh -R other/beta issue edit 5 --body x' \
    'g"h" issue edit 5 -R other/beta --body x' \
    $'gh iss\'u\'e e"d"it 5 -R other/beta --body x' \
    'g\h issue edit 5 -R other/beta --body x' \
    'gh issue -R example/alpha edit 5 --body x' \
    'echo ok && gh issue -R other/beta edit 5 --body x' \
    'x=edit; gh issue $x 5 -R other/beta --body x' \
    $'bash -c \'g\'\\\'\'h issue edit 5 -R other/beta --body x\''; do
    out=$(fl_pre "$bad")
    jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
      || fail "expected deny for '$bad', got: $out"
  done
  out=$(GH_REPO=other/beta fl_pre "gh issue edit 5 --body-file b.md")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
    || fail "expected deny when GH_REPO=other/beta is in env, got: $out"

  fl_check_edit_post
}

fl_probe_setup() {
  setup '[]'
  fl_install
}
fl_install() {
  local pin=4234567890123456789012345678901234567890
  XDG_DATA_HOME=$STUB/data
  mkdir -p "$XDG_DATA_HOME/conveyor/versions"
  ln -s "$SRC/.." "$XDG_DATA_HOME/conveyor/versions/$pin" || fail "install Fast lane guards"
  tune --arg pin "$pin" '.plugin = {commit:$pin}'
}

# Fast and Research commands used to file directly without checking for a design.
t_lanefastfiles() {
  local out cli lane
  local -x XDG_DATA_HOME
  fl_setup
  fl_install
  mkdir -p "$FL/reports/research"
  echo '<p>view</p>' > "$FL/reports/research/view.html"
  # The Bash screen dropped Read events with no command, so the filer lost the opened HTML path.
  fl_pre '' "$FL" '{tool_name:"Read",tool_input:{file_path:($d + "/reports/research/view.html")}}' \
    || fail "Read reports/research/view.html failed"
  jq -e --arg path "$FL/reports/research/view.html" '.[1] == $path' "$ST/lanes/research-filer/opened.jsonl" >/dev/null \
    || fail "Read reports/research/view.html did not record the opened file"
  tune '.review.pageFiles=[".claude/dashboard/"]'
  out=$(cd "$FL" && "$SRC/lanes/research-file" Page <<<'.claude/dashboard/test.js' 2>&1) && fail "fast filed without mockup"
  [[ $out == *--mockup*reports/research/view.html* ]] || fail "missing fast candidate: $out"
  for cli in claude codex opencode antigravity; do
    for lane in fast research; do
      out=$(cd "$R" && CONVEYOR_LANE=$lane CONVEYOR_RESEARCH_CLI=$cli python3 "$SRC/lanes/fast-check.py" "$cli" \
        'gh issue create --title Page --body text' 2>&1) && fail "$cli $lane allowed gh issue create --title Page --body text"
      [[ $out == *research-file* ]] || fail "$cli $lane gh issue create --title Page --body text bypassed filer: $out"
    done
  done
}
# A broken shell used to pass create and each terminal start without a probe.
t_lanefastprobe() {
  local lane out action start noclaude
  local -x XDG_DATA_HOME
  fl_probe_setup
  lane=$R-fast-lane
  noclaude=$(. "$SRC/tests/helpers/doctor.sh" && without claude) || fail "without claude failed"
  out=$(PATH=$noclaude loop lane fast create --cli claude 2>&1) && fail "created without Claude"
  [[ $out == *"claude: command not found"* && ! -e $lane ]] || fail "checked before finding Claude: $out"

  # stub: prove only the selected reviewer starts, in the linked worktree and without a model.
  printf '%s\n' '#!/bin/bash' '[[ $* == --version ]] || exit 9' 'pwd -P >> "$STUB/probes"' > "$STUB/codex"
  # stub: retrying an unrelated model fault could exhaust the Codex reviewer deadline.
  printf '%s\n' '#!/bin/sh' 'echo "$*" >> "$STUB/agy-calls"' 'exit 1' > "$STUB/agy"
  chmod +x "$STUB/agy"
  echo '{"faults":{"antigravity":"timed out after 20 seconds"}}' > "$ST/clis.json"
  out=$(loop lane fast create --cli claude 2>&1) || fail "Fast create failed: $out"
  for start in 1 2; do
    out=$(cd "$lane" && loop lane fast check --cli claude 2>&1) || fail "Fast start $start failed: $out"
  done
  [[ $(sort "$STUB/probes" | uniq -c | xargs) == "3 $(cd "$lane" && pwd -P)" ]] || fail "missing reviewer probe"
  [[ ! -e $STUB/agy-calls ]] || fail "Codex reviewer waited for agy: $(cat "$STUB/agy-calls")"
  [[ ! -e $lane/reports && -z $(git -C "$lane" status --porcelain) &&
     $(git -C "$lane" rev-parse HEAD) == "$(git -C "$R" rev-parse HEAD)" ]] || fail "Fast probes changed the lane"

  # Direct shell probes missed a refusal from the interactive Codex hook.
  printf '%s\n' '#!/bin/bash' 'if [[ $1 == --kill-after=5 && $3 == bash && $4 == -c ]]; then echo "hook refused list" >&2; exit 2; fi' \
    "exec \"$(type -P timeout)\" \"\$@\"" > "$STUB/timeout"
  chmod +x "$STUB/timeout"
  for action in create check; do
    out=$(cd "$lane" && loop lane fast "$action" --cli codex 2>&1) && fail "$action bypassed Codex"
    [[ $out == *"Fast self-check list failed:"*"hook refused list"* ]] || fail "$action lost Codex refusal: $out"
  done
  rm "$STUB/timeout"

  printf '#!/bin/sh\necho "cannot list" >&2\nexit 1\n' > "$STUB/ls"
  chmod +x "$STUB/ls"
  for action in create check; do
    out=$(cd "$lane" && loop lane fast "$action" --cli claude 2>&1) && fail "$action ignored failed list"
    [[ $out == *"Fast self-check list failed: cannot list"* ]] || fail "$action lost first failure: $out"
  done
  out=$(cd "$lane" && PATH=$noclaude loop lane fast check --cli claude 2>&1) && fail "started without Claude"
  [[ $out == *"claude: command not found"* ]] || fail "missing CLI lost its reason: $out"
  # Shorten the real timer only for list. A hung command must stop launch.
  printf '%s\n' '#!/bin/bash' 'if [[ $* == *"ls -a"* ]]; then set -- -k 2 0.001 cat "$STUB/block"; fi' \
    "exec \"$(type -P timeout)\" \"\$@\"" > "$STUB/timeout"
  mkfifo "$STUB/block"
  chmod +x "$STUB/timeout"
  out=$(cd "$lane" && loop lane fast check --cli claude 2>&1) && fail "start ignored timeout"
  [[ $out == *"Fast self-check list timed out"* && $(wc -l < "$STUB/probes") == 3 ]] || fail "timeout or early stop failed: $out"
  rm "$STUB/timeout" "$STUB/ls"

  # Bug (#4777): with no Conveyor plugin on, the lane opened a plain Claude session. Another CLI needs no plugin.
  echo '[]' > "$STUB/claude-plugins"
  out=$(cd "$lane" && loop lane fast check --cli claude 2>&1) && fail "Fast start passed with no plugin"
  [[ $out == *"the Conveyor plugin is not on in $lane"*'/plugin install conveyor-belt@conveyor-belt'* ]] || fail "lost the plugin reason: $out"
  out=$(cd "$lane" && loop lane fast check --cli codex 2>&1) || fail "Codex needed the plugin: $out"
}

# The owner, 2026-12-23: the web is open in the Fast lane. Bug: the lane's config refused every transport, so git
# ls-remote and git fetch failed there with "transport 'https' not allowed". The remote is a real one over ssh, whose
# stub runs the server's command here, so a push that the lane did not refuse would arrive (the control push does).
t_lanefastweb() { lanefast_web create; }
# A manual session used to keep the old transport block until the Board started the lane.
t_lanefastwebstart() { lanefast_web start; }

# A private CLI list or executable mapping would miss changes to the host's commands.
t_lanefastcommands() {
  setup '[]'
  seatset reviewer gpt-5 codex
  fx_in 'CLINAMES+=" fixture"
    CLIBIN[fixture]=git
    CLIBIN[codex]=git
    LANE=$MAIN
    lanefastcli fixture && lanefastreviewcheck'
  [[ $RC == 0 && $(cat "$T/$CASE/run.out") == "$(git --version)" ]] || fail "Fast CLI or reviewer ignored the host commands: $(cat "$T/$CASE/run.out")"
}

# A working terminal CLI does not prove that the configured reviewer can start.
t_lanefastreviewer() {
  local out
  local -x XDG_DATA_HOME
  fl_probe_setup
  seatset reviewer claude-test claude
  # stub: fail the real reviewer version probe without answering a model request.
  printf '%s\n' '#!/bin/sh' '[ "$*" = --version ] && echo "reviewer unavailable"' 'exit 1' > "$STUB/claude"
  out=$(loop lane fast create --cli codex 2>&1) && fail "opened with broken reviewer"
  [[ $out == *"Fast self-check reviewer failed: reviewer unavailable"* ]] || fail "wrong reviewer or reason: $out"
}

# OpenCode and Antigravity use different hook payloads and refusal replies.
t_lanefastbridges() {
  local -x XDG_DATA_HOME
  local out
  fl_probe_setup
  ln -s "$(type -P false)" "$STUB/agy"
  out=$(loop lane fast create --cli opencode 2>&1) || fail "OpenCode guards: $out"
  out=$(cd "$R-fast-lane" && loop lane fast check --cli antigravity 2>&1) || fail "Antigravity guards: $out"
}

# A working --version used to hide a reviewer route with no readable key.
t_lanefastroute() {
  local out
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  jq -n --arg key "$STUB/missing" '{codexProxy:{kind:"proxy",baseUrl:"https://px.example.com",keyFile:$key,roles:{reviewer:"proxy"}}}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json"
  seatset reviewer gpt-5 codex
  out=$(loop lane fast create 2>&1) && fail "created with an unusable reviewer route"
  [[ $out == *"Fast self-check reviewer failed:"*"no readable key"*"fix the route"* ]] || fail "lost reviewer route error: $out"

  # Fire the real reviewer timer at family lookup so slow startup cannot win the race.
  seatset reviewer sol codex
  mkfifo "$STUB/models"
  printf '%s\n' '#!/bin/bash' \
    'if [[ $1 == 20 && $2 == python3 ]]; then' \
    '  touch "$STUB/lookup"' \
    '  kill -ALRM "$reviewer_timer" || exit 1' \
    '  exec cat "$STUB/models"' \
    'elif [[ $* == *"lane fast check-reviewer" ]]; then export reviewer_timer=$$; fi' \
    "exec \"$(type -P timeout)\" \"\$@\"" > "$STUB/timeout"
  chmod +x "$STUB/timeout"
  out=$(cd "$R-fast-lane" && loop lane fast check --cli shell-local 2>&1) && fail "ignored stuck model lookup"
  [[ -e $STUB/lookup && $out == *"Fast self-check reviewer timed out"* ]] || fail "unbounded reviewer lookup: $out"
}

lanefast_web() {
  local lane url=ssh://example.com out up
  setup '[]'
  up=$T/$CASE/up.git url+=$up
  printf '#!/usr/bin/env bash\nwhile [ $# -gt 1 ]; do shift; done\nexec bash -c "$1"\n' > "$STUB/lane-ssh"; chmod +x "$STUB/lane-ssh"
  export GIT_SSH=$STUB/lane-ssh GIT_SSH_VARIANT=simple
  git clone -q --bare "$R" "$up" 2>/dev/null || fail "the remote could not be made"
  git -C "$R" push -q "$url" HEAD:refs/heads/control 2>/dev/null || fail "the control push, from main's checkout, did not arrive"
  out=$(loop lane fast create 2>&1) || fail "lane fast create failed: $out"
  lane=$(git -C "$R" worktree list --porcelain | sed -n 's/^worktree //p' | tail -1)
  # A lane made before this change: every transport refused, and every URL rewritten.
  for out in git ssh http https; do git -C "$lane" config --worktree "protocol.$out.allow" never; done
  git -C "$lane" config --worktree url.conveyor-fast-lane-refuses-push::.insteadOf ''
  ! git -C "$lane" ls-remote "$url" >/dev/null 2>&1 || fail "the lane as it was made before read from the remote, so the case proves nothing"
  if [ "$1" = start ]; then
    git -C "$lane" config --worktree --unset-all url.conveyor-fast-lane-refuses-push::.pushInsteadOf || fail "remove push rewrite"
    git -C "$lane" config --worktree --unset push.gpgSign || fail "remove push block"
    git -C "$R" remote set-url origin "$url" || fail "set fixture remote"
    out=$(cd "$lane" && jq -cn --arg d "$lane" '{cwd:$d,source:"startup"}' |
      CONVEYOR_MAIN=$R bash "$SRC/foreman/foreman.sh" start) || fail "manual start failed: $out"
    [ "$(git -C "$lane" config --worktree protocol.https.allow)" = always ] || fail "manual start left HTTPS blocked: $out"
  else
    out=$(loop lane fast create 2>&1) || fail "lane fast create on the old lane failed: $out"
  fi
  [[ $(git -C "$lane" config --get protocol.http.allow) == never ]] || fail "the Fast lane must refuse plain HTTP reads"
  [[ $(git -C "$lane" ls-remote "$url" refs/heads/control 2>&1) == *refs/heads/control ]] || fail "git ls-remote does not read in the lane"
  git -C "$lane" fetch -q "$url" control 2>/dev/null || fail "git fetch does not read in the lane"
  git -C "$lane" remote add up "$url"; git -C "$lane" config --worktree remote.up.pushurl "$url"
  git -C "$lane" config --worktree "url.$url.pushInsteadOf" short:
  for out in "$url" up short: "--no-verify $url" "--no-signed $url"; do
    # shellcheck disable=SC2086 # an option and an address
    ! git -C "$lane" push -q $out HEAD:refs/heads/leak 2>/dev/null || fail "git push $out in the lane succeeded"
  done
  ! GIT_ALLOW_PROTOCOL=ssh git -C "$lane" push -q --no-verify "$url" HEAD:refs/heads/leak 2>/dev/null || fail "a push with GIT_ALLOW_PROTOCOL succeeded"
  ! git -C "$up" show-ref -q refs/heads/leak || fail "a push from the lane arrived at the remote"
  ! git -C "$lane" ls-remote "file://$up" >/dev/null 2>&1 || fail "the lane reads a transport that is not the network (file)"
  unset GIT_SSH GIT_SSH_VARIANT
}

# Check all five fast-lane shell readers against a fast-lane worktree and a card worktree.
fl_own_check() {
  local label=$1 fast=$2 card=$3 fast_sha=$4 card_sha=$5 plug=$6 out rc pair real_git
  local -x XDG_DATA_HOME=$STUB/own-data CONVEYOR_TEST_SHM=$T/$CASE/shm
  real_git=$(type -P git) || fail "$label: git not found"
  local -x REAL_GIT=$real_git GIT_WT_LOG=$T/$CASE/git-wt.log PATH=$T/$CASE/git-spy:$PATH
  rm -f "$GIT_WT_LOG"
  # 1. lanefastmain()
  out=$(bash -c '. "$1"; lanefastmain "$2"' _ "$SRC/foreman/lanefast.sh" "$fast") \
    || fail "$label: lanefastmain missed fast lane"
  [ "$out" = "$R" ] || fail "$label: lanefastmain printed '$out', expected '$R'"
  ! bash -c '. "$1"; lanefastmain "$2"' _ "$SRC/foreman/lanefast.sh" "$card" >/dev/null \
    || fail "$label: lanefastmain treated card worktree as fast lane"
  # 2. shim.sh pack selection (fast lane reads main's pack; card keeps its own).
  out=$(env -u CONVEYOR_LANE CONVEYOR_PROJECT_DIR=$fast bash "${SRC%/conveyor}/shim.sh" probe.sh 2>&1) \
    || fail "$label: shim.sh in fast lane failed: $out"
  [ "$out" = main ] || fail "$label: shim.sh in fast lane read '$out' pack, expected main"
  out=$(env -u CONVEYOR_LANE CONVEYOR_PROJECT_DIR=$card bash "${SRC%/conveyor}/shim.sh" probe.sh 2>&1) \
    || fail "$label: shim.sh in card worktree failed: $out"
  [ "$out" = card ] || fail "$label: shim.sh in card worktree read '$out' pack, expected card"
  # 3. git-safety.sh gs_lane (push refused in fast lane, allowed in card worktree).
  rc=0; out=$(jq -cn --arg d "$fast" '{cwd:$d,tool_input:{command:"git push"}}' \
    | bash "$SRC/guards/git-safety.sh" 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == *'never pushes'* ]] \
    || fail "$label: git-safety.sh did not block push in fast lane (rc=$rc): $out"
  rc=0; out=$(jq -cn --arg d "$card" '{cwd:$d,tool_input:{command:"git push"}}' \
    | bash "$SRC/guards/git-safety.sh" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "$label: git-safety.sh treated card worktree as fast lane (rc=$rc): $out"
  # 4. hooks/interactive.sh run_shared_guards (when pack is absent: keep fast lane dir, fall back to main for card).
  mv "$card/.conveyor/project.json" "$T/$CASE/card-proj.json" || fail "$label: move card project.json failed"
  for pair in "$fast:$fast" "$card:$R"; do
    rm -f "$T/$CASE/guard-dir"
    out=$(jq -cn --arg d "${pair%%:*}" '{cwd:$d,session_id:"s1"}' | \
      CONVEYOR_FOREMAN_DIR=$T/$CASE/fm bash -c 'hook=$(cat); . "$1"; run_shared_guards Bash "{\"tool_input\":{\"command\":\"echo ok\"}}"' _ "$plug/hooks/interactive.sh" 2>&1) \
      || fail "$label: interactive.sh failed for ${pair%%:*}: $out"
    [ "$(cat "$T/$CASE/guard-dir")" = "${pair#*:}" ] \
      || fail "$label: interactive.sh gave CONVEYOR_PROJECT_DIR='$(cat "$T/$CASE/guard-dir")', expected '${pair#*:}'"
  done
  mv "$T/$CASE/card-proj.json" "$card/.conveyor/project.json" || fail "$label: restore card project.json failed"
  # 5. lane.sh lanetips() includes moved/renamed fast lane and excludes card worktree.
  fx_in 'lanetips'
  [ "$RC" = 0 ] || fail "$label: lanetips failed: $(cat "$T/$CASE/run.out")"
  grep -qxF "$fast_sha" "$T/$CASE/run.out" || fail "$label: lanetips missed fast lane $fast_sha: $(cat "$T/$CASE/run.out")"
  ! grep -qxF "$card_sha" "$T/$CASE/run.out" || fail "$label: lanetips included card worktree $card_sha: $(cat "$T/$CASE/run.out")"
  # git 2.53 swallows EACCES on another worktree's HEAD during `config --worktree`, so the spy catches the call itself.
  [ ! -s "$GIT_WT_LOG" ] || fail "$label: called git config --worktree: $(cat "$GIT_WT_LOG")"
}

# Bug caught (#4593): git config --worktree --get protocol.allow opened every other worktree's HEAD, invalidating
# Card Spine test cache passes when other cards moved; reading <git-dir>/config.worktree checks only its own config.
t_lanefastownconfig() {
  local fast card bad bad_gd fast_sha card_sha plug pin label pair
  setup '[]'
  fast=$T/$CASE/moved-lane card=$T/$CASE/card-wt bad=$T/$CASE/bad-wt plug=$T/$CASE/plug
  git -C "$R" config extensions.worktreeConfig true || fail "worktreeConfig failed"
  git -C "$R" worktree add -q -b renamed-lane "$fast" HEAD || fail "fast worktree add failed"
  git -C "$fast" config --worktree protocol.allow never || fail "fast protocol.allow failed"
  git -C "$fast" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m fast || fail "fast commit failed"
  fast_sha=$(git -C "$fast" rev-parse HEAD)
  git -C "$R" worktree add -q -b card-wt "$card" HEAD || fail "card worktree add failed"
  git -C "$card" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m card || fail "card commit failed"
  card_sha=$(git -C "$card" rev-parse HEAD)
  git -C "$R" worktree add -q -b bad-wt "$bad" HEAD || fail "bad worktree add failed"
  bad_gd=$(git -C "$bad" rev-parse --path-format=absolute --git-dir)
  # Set distinct pins per checkout so shim.sh proves which pack it resolved.
  tune --arg c 1111111111111111111111111111111111111111 '.plugin = {commit:$c}'
  mkdir -p "$card/.conveyor"
  jq -n --arg c 3333333333333333333333333333333333333333 '{plugin:{commit:$c}}' > "$card/.conveyor/project.json"
  for pair in "1111111111111111111111111111111111111111:main" \
              "3333333333333333333333333333333333333333:card"; do
    IFS=: read -r pin label <<<"$pair"
    mkdir -p "$STUB/own-data/conveyor/versions/$pin"
    printf '#!/usr/bin/env bash\necho %s\n' "$label" > "$STUB/own-data/conveyor/versions/$pin/probe.sh"
    chmod +x "$STUB/own-data/conveyor/versions/$pin/probe.sh"
  done
  # Minimal plugin copy for hooks/interactive.sh run_shared_guards recording CONVEYOR_PROJECT_DIR.
  mkdir -p "$plug/hooks" "$plug/conveyor/opencode" "$T/$CASE/shm" "$T/$CASE/git-spy"
  # Transparent pass-through spy: fails the test if any reader falls back to `git config --worktree`.
  printf '#!/usr/bin/env bash\ncase " $* " in *" config --worktree "*) printf "%%s\\n" "$*" >> "$GIT_WT_LOG" ;; esac\nexec "$REAL_GIT" "$@"\n' > "$T/$CASE/git-spy/git"
  chmod +x "$T/$CASE/git-spy/git"
  cp "${SRC%/conveyor}/hooks/interactive.sh" "${SRC%/conveyor}/hooks/hooks.json" "$plug/hooks/"
  cp -R "$SRC/foreman" "$plug/conveyor/foreman"
  ln -s "$SRC/lib" "$plug/conveyor/lib"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$CONVEYOR_PROJECT_DIR" > %q\n' "$T/$CASE/guard-dir" > "$plug/conveyor/opencode/guard.sh"
  # Remove project.json in fast so shim.sh must read main's pack and interactive.sh hits its fallback check.
  rm -f "$fast/.conveyor/project.json"
  # Unreadable HEAD on another worktree must not break any fast-lane check.
  (
    trap 'chmod 644 "$bad_gd/HEAD" 2>/dev/null || :' EXIT
    chmod 000 "$bad_gd/HEAD" || fail "chmod 000 failed"
    fl_own_check "unreadable-head" "$fast" "$card" "$fast_sha" "$card_sha" "$plug"
    # Shared config protocol.allow=never alone must not turn card worktree into a fast lane.
    git -C "$R" config protocol.allow never || fail "shared protocol.allow failed"
    fl_own_check "shared-config" "$fast" "$card" "$fast_sha" "$card_sha" "$plug"
  )
}
