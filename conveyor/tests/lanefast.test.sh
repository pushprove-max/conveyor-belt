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

  # 1. PreToolUse allows gh issue edit for the Fast lane's own project (with or without matching -R).
  out=$(fl_pre "gh issue edit 5 --body-file b.md")
  [ -z "$out" ] || fail "own-project gh issue edit without -R was refused: $out"
  out=$(fl_pre "gh issue edit 5 -R example/alpha --title 'Updated'")
  [ -z "$out" ] || fail "own-project gh issue edit with matching -R was refused: $out"
  out=$(fl_pre "gh issue edit 5 --repo=EXAMPLE/ALPHA --body-file b.md")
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
  ! jq -e '.hookSpecificOutput.permissionDecisionReason // "" | contains("single plain command")' <<<"$out" >/dev/null \
    || fail "gh issue create heredoc mentioning gh issue edit was falsely refused as fast lane command: $out"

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

# The owner, 2026-12-23: the web is open in the Fast lane. Bug: the lane's config refused every transport, so git
# ls-remote and git fetch failed there with "transport 'https' not allowed". The remote is a real one over ssh, whose
# stub runs the server's command here, so a push that the lane did not refuse would arrive (the control push does).
t_lanefastweb() { lanefast_web create; }
# A manual session used to keep the old transport block until the Board started the lane.
t_lanefastwebstart() { lanefast_web start; }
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
