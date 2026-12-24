#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: dirty registered Research lane folder reporting and --new-folder (#4011 slice 3).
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
  # The probe needs a working shell even on hosts without a sandbox.
  ln -s "$(type -P true)" "$engine/lanes/research-bash"
  ln -s "$SRC/codex" "$engine/"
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
