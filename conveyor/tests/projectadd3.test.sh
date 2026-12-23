#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|status|retry` (issue #3960), part 3: killed/rebooted clone retry
# into an existing empty target folder (E5).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"

# Start a project add targeting an existing empty dir, pause inside git clone after partial files exist, and SIGKILL the worker.
pa3_kill_at_clone() { # <target_dir> <name> <answers_file> <enter> <release> <pid_file> <my_pgid> -> sets PA3_ID
  local target=$1 name=$2 ans=$3 enter=$4 release=$5 pid_file=$6 my_pgid=$7 rc=0
  mkfifo "$enter" "$release" || fail "E5: could not create fifos"
  pa_answers_github "$ans" "$target"
  jq --arg n "$name" '.name = $n' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  PA3_ID=$(PA_CLONE_BARRIER_ENTER="$enter" PA_CLONE_BARRIER_RELEASE="$release" PA_CLONE_BARRIER_PID="$pid_file" \
    PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E5 ($name): job did not start: rc=$rc id=$PA3_ID"
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = entered ] || fail "E5 ($name): clone barrier did not fire"
  git_pid=$(cat "$pid_file" 2>/dev/null || :)
  wpid=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$PA3_ID" --json | jq -r '.workerPid')
  [[ $wpid =~ ^[0-9]+$ ]] && [ "$wpid" -gt 1 ] || fail "E5 ($name): missing workerPid"
  kill -KILL "$wpid" 2>/dev/null || :
  WAIT_CEILING=10 wait_until '! kill -0 "$wpid" 2>/dev/null' || fail "E5 ($name): worker still alive"
  if [ "$wpid" -gt 1 ] && [ "$wpid" != "$my_pgid" ]; then
    kill -KILL -- "-$wpid" 2>/dev/null || :
  fi
  [ -z "$git_pid" ] || { kill -KILL "$git_pid" 2>/dev/null || :; WAIT_CEILING=10 wait_until '! kill -0 "$git_pid" 2>/dev/null' || fail "E5 ($name): git stub still alive"; }
  wpid='' git_pid=''
  rm -f "$enter" "$release" "$pid_file"
}

# Bug caught: E5 killed/rebooted clone into an existing empty targetDir left partial files that broke project retry.
t_projectaddclonekill() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST base=$CASE dst real_empty link other ans PA3_ID=''
  local enter release pid_file wpid='' git_pid='' my_pgid=''
  trap 'if [[ ${wpid:-} =~ ^[0-9]+$ ]] && [ "$wpid" -gt 1 ] && [ "$wpid" != "${my_pgid:-}" ]; then kill -KILL -- "-$wpid" 2>/dev/null || :; fi; pa_stop_pid "${git_pid:-}"; rm -f "${enter:-}" "${release:-}" "${pid_file:-}"' EXIT
  my_pgid=$(ps -o pgid= -p "$$" 2>/dev/null | tr -d ' ' || :)
  pa_fresh_sample "$base"
  dst=$T/$CASE/clone-kill-app
  mkdir -p "$dst" || fail "E5: could not create empty targetDir"
  enter=$T/$CASE/clone.enter; release=$T/$CASE/clone.rel; pid_file=$T/$CASE/clone.pid
  ans=$T/$CASE/answers.json
  pa3_kill_at_clone "$dst" "kill-app" "$ans" "$enter" "$release" "$pid_file" "$my_pgid"
  PA_ST=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$PA3_ID" --json)
  jq -e '.state == "failed" and (.steps[] | select(.name == "clone") | .state == "failed" and (.reason | test("worker stopped"))) and (.steps[] | select(.name == "check") | .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "E5: expected worker stopped failure in clone: $PA_ST"
  [ -d "$dst/.git" ] && [ -f "$dst/partial.txt" ] || fail "E5: expected partial clone files to remain after kill"
  [ -f "$PA_MACH/project-jobs/$PA3_ID.clone-dir" ] || fail "E5: clone ownership marker missing after kill"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA3_ID" >/dev/null || fail "E5: project retry failed"
  pa_wait_terminal "$PA3_ID"
  jq -e '.state == "done" and all(.steps[]; .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "E5: retry after killed clone into existing empty targetDir did not finish: $PA_ST"
  [ -d "$dst/.git" ] && [ ! -e "$dst/partial.txt" ] || fail "E5: retry left partial.txt or missed .git"
  [ ! -e "$PA_JOBS/$PA3_ID.clone-dir" ] || fail "E5: clone ownership marker not cleaned up after clone finished"
  [ "$(cat "$T/$CASE/clone.count")" = 2 ] || fail "E5: expected 2 clone attempts, got $(cat "$T/$CASE/clone.count")"

  real_empty=$T/$CASE/real-empty; other=$T/$CASE/other-dir; link=$T/$CASE/link-kill-app
  mkdir -p "$real_empty" "$other" && printf 'keep\n' > "$other/keep.txt" && ln -s "$real_empty" "$link" \
    || fail "E5 link: could not prepare symlink fixture"
  pa3_kill_at_clone "$link" "link-kill-app" "$ans" "$enter" "$release" "$pid_file" "$my_pgid"
  ln -sfn "$other" "$link" || fail "E5 link: could not repoint symlink"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA3_ID" >/dev/null || fail "E5 link: retry did not start"
  pa_wait_terminal "$PA3_ID"
  jq -e '.state == "failed" and (.steps[] | select(.name == "clone") | .state == "failed" and (.reason | test("is not empty")))' <<<"$PA_ST" >/dev/null \
    || fail "E5 link: repointed symlink was not refused: $PA_ST"
  [ -f "$other/keep.txt" ] || fail "E5 link: repointed symlink contents were deleted"
}

# Bug caught: E1 _pa_git_clone wrapped git clone in timeout 60, killing large project add clones.
t_projectaddclonenotimeout() {
  local bin=$T/$CASE/bin tlog=$T/$CASE/timeout.log glog=$T/$CASE/git.log out rc=0
  mkdir -p "$bin" || fail "E1: could not create bin dir"
  cat > "$bin/timeout" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> ${tlog@Q}
exit 124
EOF
  cat > "$bin/git" <<EOF
#!/usr/bin/env bash
printf 'prompt=%s %s\n' "\${GIT_TERMINAL_PROMPT:-}" "\$*" >> ${glog@Q}
exit 0
EOF
  chmod +x "$bin/timeout" "$bin/git" || fail "E1: could not chmod stubs"
  out=$(
    PATH="$bin:$PATH"
    # shellcheck disable=SC1091 # loaded from $SRC
    . "$SRC/lib/projectadd.sh"
    _pa_git_clone "https://github.com/example/large.git" "$T/$CASE/dst"
  ) || rc=$?
  [ "$rc" = 0 ] || fail "E1: _pa_git_clone failed (rc=$rc): $out"
  [ ! -e "$tlog" ] || fail "E1: _pa_git_clone must not invoke timeout: $(cat "$tlog")"
  grep -qF "prompt=0 " "$glog" && grep -qF " clone -- https://github.com/example/large.git $T/$CASE/dst" "$glog" \
    || fail "E1: unexpected git clone invocation: $(cat "$glog")"
  rc=0
  out=$(
    PATH="$bin:$PATH"
    # shellcheck disable=SC1091 # loaded from $SRC
    . "$SRC/lib/projectadd.sh"
    _pa_git_remote 30 ls-remote -- "https://github.com/example/empty.git"
  ) || rc=$?
  # fixed limit: checks the exact 30s argument passed to the timeout stub
  [ "$rc" = 124 ] && grep -q "^30 git " "$tlog" || fail "E1: _pa_git_remote did not pass limit 30 to timeout (rc=$rc): $(cat "$tlog" 2>/dev/null || :)"
}

# Bug caught: job state omitted tracker, doctor faults/fixes, build readiness, or held open issue count for the finish page;
# or missing CLAUDE.md/AGENTS.md (not faults in doctor()) were counted in faults and made a clean project look not ready (E1).
t_projectadddoctorsummary() {
  local PA_URL PA_MACH PA_JOBS PA_BIN PA_ST ans id rc
  pa_fresh_sample "$CASE"
  git -C "$S" rm -qf --ignore-unmatch -- CLAUDE.md AGENTS.md || fail "could not remove agent instruction files"
  git -C "$S" diff --cached --quiet || git -C "$S" commit -q -m "remove agent instruction files" || fail "could not commit removal"
  printf '[{"number":1,"state":"open"},{"number":2,"state":"open"},{"number":3,"state":"open"},{"number":8,"state":"closed"}]\n' > "$G/issues"
  mv -f "$PA_BIN/gh" "$PA_BIN/gh-real" || fail "could not move gh stub"
  # stub: fail gh auth status only so check/setup/commit succeed and real doctor() emits its fault line.
  cat > "$PA_BIN/gh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-} \${2:-}" = "auth status" ]; then echo "not logged in" >&2; exit 1; fi
exec ${PA_BIN@Q}/gh-real "\$@"
EOF
  chmod +x "$PA_BIN/gh" || fail "could not chmod gh wrapper"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "fault project add did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  jq -e '
    .state == "failed"
    and .tracker.type == "github"
    and (.steps[] | select(.name == "setup") | .heldCount == 3)
    and (.steps[] | select(.name == "doctor")
      | .state == "failed"
      and .buildReadiness == "not ready"
      and .heldCount == 3
      and any(.faults[]; .issue == "gh signed in" and (.fix | contains("gh auth login")))
      and all(.faults[]; (.issue | test("^(CLAUDE|AGENTS)\\.md at the root of ") | not)))
  ' <<<"$PA_ST" >/dev/null || fail "doctor fault metadata missing or wrong: $PA_ST"

  # Restore gh and retry the same job so only doctor() re-runs against the already set-up project.
  # stub: restore the helper gh wrapper so project retry runs doctor() signed in.
  mv -f "$PA_BIN/gh-real" "$PA_BIN/gh" || fail "could not restore gh stub"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "clean project retry failed"
  pa_wait_terminal "$id"
  jq -e '
    .state == "done"
    and .tracker.type == "github"
    and (.steps[] | select(.name == "setup") | .heldCount == 3)
    and (.steps[] | select(.name == "doctor") | .state == "done" and .faults == [] and .buildReadiness == "ready" and .heldCount == 3)
  ' <<<"$PA_ST" >/dev/null || fail "clean finish metadata missing or wrong: $PA_ST"
}
