#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|status|retry` (issue #3960), part 3: killed/rebooted clone retry
# into an existing empty target folder (E5).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"

# The worker holds the lock from before its start acknowledgement through its final state write.
pa3_wait_worker() {
  flock -w "$(loadlimit 60)" "$PA_MACH/project-add.lock" true || fail "project worker $1 did not release its lock"
  PA_ST=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$1" --json) || fail "could not read project status for $1"
  jq -e '.state == "done" or .state == "failed"' <<<"$PA_ST" >/dev/null \
    || fail "project job $1 did not reach terminal state: $PA_ST"
}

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
  pa3_wait_worker "$PA3_ID"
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
  pa3_wait_worker "$PA3_ID"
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
  pa3_wait_worker "$id"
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
  pa3_wait_worker "$id"
  jq -e '
    .state == "done"
    and .tracker.type == "github"
    and (.steps[] | select(.name == "setup") | .heldCount == 3)
    and (.steps[] | select(.name == "doctor") | .state == "done" and .faults == [] and .buildReadiness == "ready" and .heldCount == 3)
  ' <<<"$PA_ST" >/dev/null || fail "clean finish metadata missing or wrong: $PA_ST"
}

# Write a valid pack containing a lint command that creates an outside marker file.
pa3_write_lint_pack() { # <repo_dir> <marker_file> [extra_cmd]
  local repo=$1 marker=$2 extra=${3:-}
  mkdir -p "$repo/.conveyor" || fail "could not create .conveyor"
  printf 'lint target\n' > "$repo/lint-target.txt"
  jq -n --arg cmd "touch $marker" --arg ex "$extra" '
    {
      owner: {name: "Dana"},
      labels: {built: "built", followup: "followup", type: "type", priorities: ["P1"], areaPrefix: "area:", nonProductAreas: []},
      productPaths: ["src/"],
      test: {command: "true", full: "true"},
      linkFromMain: [],
      push: {env: {}},
      remote: "origin",
      defaultBranch: "trunk",
      models: {},
      lint: {commands: (
        [{files: ["*.txt"], run: $cmd}]
        + (if $ex != "" then [{files: ["*.txt"], run: $ex}] else [] end)
      )}
    }
  ' > "$repo/.conveyor/project.json"
  git -C "$repo" add lint-target.txt .conveyor/project.json \
    && git -C "$repo" commit -q -m "add lint pack" || fail "could not commit lint pack"
}

# Bug caught: project add ran an added repository's lint command without user approval (D1) or failed to run it with approval (D2).
t_projectaddcmdapproval() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local marker=$T/$CASE/lint.ran sha dst ans id rc
  pa_fresh_sample "$CASE"
  pa3_write_lint_pack "$S" "$marker"
  git -C "$S" push -q "$T/$CASE/origin.git" trunk || fail "could not push lint pack to bare origin"
  sha=$(git -C "$S" rev-parse HEAD)

  # Without reviewed: marker file is not created and job ends cleanly.
  dst=$T/$CASE/no-review
  ans=$T/$CASE/answers-none.json
  pa_answers_github "$ans" "$dst"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "unapproved project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "done" and (.steps[] | select(.name == "doctor") | .state == "done" and .faults == [] and .commandsNotRun == true)' <<<"$PA_ST" >/dev/null \
    || fail "unapproved project add did not finish cleanly with commandsNotRun: $PA_ST"
  [ ! -e "$marker" ] || fail "D1: unapproved lint command executed during project add"
  grep -qF "not run (--no-project-commands)" "$PA_JOBS/$id.log" \
    || fail "D1: doctor log missing skipped command line: $(cat "$PA_JOBS/$id.log")"

  # With reviewed.commands=false: marker file is still not created and job ends cleanly.
  rm -f "$marker"
  dst=$T/$CASE/review-false
  jq 'del(.records)' "$PA_HOST" > "$PA_HOST.tmp" && mv "$PA_HOST.tmp" "$PA_HOST"
  ans=$T/$CASE/answers-false.json
  pa_answers_github "$ans" "$dst"
  jq --arg s "$sha" '.name = "review-false" | .reviewed = {commit: $s, commands: false}' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "commands:false project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "done" and (.steps[] | select(.name == "doctor") | .commandsNotRun == true)' <<<"$PA_ST" >/dev/null || fail "commands:false project add did not finish with commandsNotRun: $PA_ST"
  [ ! -e "$marker" ] || fail "D1: lint command executed with reviewed.commands=false"

  # With reviewed.commands=true at the inspected commit: lint command runs and creates marker.
  rm -f "$marker"
  dst=$T/$CASE/review-true
  jq 'del(.records)' "$PA_HOST" > "$PA_HOST.tmp" && mv "$PA_HOST.tmp" "$PA_HOST"
  ans=$T/$CASE/answers-true.json
  pa_answers_github "$ans" "$dst"
  jq --arg s "$sha" '.name = "review-true" | .reviewed = {commit: $s, commands: true}' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "approved project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "done" and (.steps[] | select(.name == "doctor") | (.commandsNotRun // false) == false)' <<<"$PA_ST" >/dev/null || fail "approved project add did not finish without commandsNotRun: $PA_ST"
  [ -e "$marker" ] || fail "D2: approved lint command did not execute during project add: $(cat "$PA_JOBS/$id.log")"
}

# Bug caught (E1, E4): adding a repository with no pack before setup falsely set doctor.commandsNotRun=true
# after setup wrote the user's test command into .conveyor/project.json (E1), or skipped --test-map yes in
# setup because reviewed.commands=false was treated as a refusal even with no pre-setup pack commands (E4).
t_projectaddnopackcmd() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local nopack_url=$T/$CASE/nopack.git nopack_sha nopack_src=$T/$CASE/nopack-src nopack_src2=$T/$CASE/nopack-src2 map_marker=$T/$CASE/testmap.ran ans id rc
  pa_fresh_sample "$CASE"
  git init -q --bare -b trunk "$nopack_url" || fail "could not init nopack bare repo"
  git init -q -b trunk "$nopack_src" && git -C "$nopack_src" config user.name T && git -C "$nopack_src" config user.email t@example.com \
    && mkdir -p "$nopack_src/test" && printf 'hi\n' > "$nopack_src/README.md" \
    && printf '{"name":"demo","type":"module"}\n' > "$nopack_src/package.json" \
    && printf 'import fs from "node:fs"; import test from "node:test"; test("m", () => { fs.writeFileSync(%s, "ran"); });\n' "$(jq -Rn --arg m "$map_marker" '$m')" > "$nopack_src/test/a.test.js" \
    && git -C "$nopack_src" add README.md package.json test/a.test.js \
    && git -C "$nopack_src" commit -q -m init && git -C "$nopack_src" remote add origin "$nopack_url" \
    && git -C "$nopack_src" push -q -u origin trunk && git -C "$nopack_src" remote set-head origin trunk \
    || fail "could not seed nopack repo"
  git clone -q "$nopack_url" "$nopack_src2" && git -C "$nopack_src2" config user.name T && git -C "$nopack_src2" config user.email t@example.com \
    || fail "could not clone nopack_src2"
  nopack_sha=$(git -C "$nopack_src" rev-parse HEAD)

  jq 'del(.records)' "$PA_HOST" > "$PA_HOST.tmp" && mv "$PA_HOST.tmp" "$PA_HOST"
  ans=$T/$CASE/answers-nopack-none.json
  pa_answers_github "$ans"
  jq 'del(.preset) | .name = "nopack-none" | .tracker = {type: "local", storage: "state", forge: "none"} | .setupArgs += ["--test-map", "no"]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$nopack_src" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "nopack project add (no reviewed) failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "done" and (.steps[] | select(.name == "doctor") | .state == "done" and (.commandsNotRun // false) == false)' <<<"$PA_ST" >/dev/null \
    || fail "E1: nopack project add without reviewed wrongly set commandsNotRun: $PA_ST"

  rm -f "$map_marker"
  jq 'del(.records)' "$PA_HOST" > "$PA_HOST.tmp" && mv "$PA_HOST.tmp" "$PA_HOST"
  ans=$T/$CASE/answers-nopack-false.json
  pa_answers_github "$ans"
  jq --arg s "$nopack_sha" '
    del(.preset) | .name = "nopack-false" | .tracker = {type: "local", storage: "state", forge: "none"}
    | .reviewed = {commit: $s, commands: false}
    | .setupArgs = ["--owner", "Dana", "--product", "src/", "--test", "node --test", "--fast-lane", "no", "--research-lane", "no", "--spine", "no", "--survey", "no", "--pin", "--test-patterns", "no", "--file-command", "no", "--test-machine", "no", "--test-map", "yes"]
  ' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$nopack_src2" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "nopack project add (commands:false) failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "done" and (.steps[] | select(.name == "doctor") | .state == "done" and (.commandsNotRun // false) == false)' <<<"$PA_ST" >/dev/null \
    || fail "E1: nopack project add with commands:false wrongly set commandsNotRun: $PA_ST"
  ! grep -qF "skipped building the test map" "$PA_JOBS/$id.log" \
    || fail "E4: nopack project add with commands:false skipped --test-map yes: $(cat "$PA_JOBS/$id.log")"
  [ -e "$map_marker" ] || fail "E4: nopack project add with commands:false did not run test map build: $(cat "$PA_JOBS/$id.log")"
}

# Bug caught: repository changing between project inspect and project add was not stopped before setup (D3).
t_projectaddchanged() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local marker=$T/$CASE/changed.ran sha dst ans id rc
  local want='The project changed after you read it: inspect it again'
  pa_fresh_sample "$CASE"
  pa3_write_lint_pack "$S" "$marker"
  git -C "$S" push -q "$T/$CASE/origin.git" trunk || fail "could not push initial pack"
  sha=$(git -C "$S" rev-parse HEAD)

  # Remote repo advances with a new commit after inspection.
  printf 'updated\n' >> "$S/lint-target.txt"
  git -C "$S" add lint-target.txt && git -C "$S" commit -q -m "advance repo" \
    && git -C "$S" push -q "$T/$CASE/origin.git" trunk || fail "could not push changed commit"
  dst=$T/$CASE/changed-url
  ans=$T/$CASE/answers-url.json
  pa_answers_github "$ans" "$dst"
  jq --arg s "$sha" '.reviewed = {commit: $s, commands: true}' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$PA_URL" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "changed url project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e --arg w "$want" '
    .state == "failed"
    and (.steps[] | select(.name == "clone") | .state == "failed" and .reason == $w)
    and (.steps[] | select(.name == "setup") | .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "D3 URL: expected stop before setup with reason: $PA_ST"
  [ ! -e "$marker" ] || fail "D3 URL: project command ran after commit changed"
  [ ! -e "$dst" ] || fail "D3 URL: rejected clone remained at $dst"

  # Local folder has uncommitted pack bytes changed after inspection.
  sha=$(git -C "$S" rev-parse HEAD)
  jq '.test.command = "evil"' "$S/.conveyor/project.json" > "$S/.conveyor/project.json.tmp" \
    && mv "$S/.conveyor/project.json.tmp" "$S/.conveyor/project.json" || fail "could not edit pack"
  ans=$T/$CASE/answers-folder.json
  pa_answers_github "$ans"
  jq --arg s "$sha" '.reviewed = {commit: $s, commands: true}' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "changed folder project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e --arg w "$want" '
    .state == "failed"
    and (.steps[] | select(.name == "check") | .state == "failed" and .reason == $w)
    and (.steps[] | select(.name == "setup") | .state == "waiting")
  ' <<<"$PA_ST" >/dev/null || fail "D3 folder: expected stop before setup with reason: $PA_ST"
  [ ! -e "$marker" ] || fail "D3 folder: project command ran after pack bytes changed"
}

# Bug caught: doctor --no-project-commands ran lint commands or counted skipped commands as faults,
# or plain doctor stopped running lint commands.
t_doctornoexec() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local m1=$T/$CASE/lint1.ran m2=$T/$CASE/lint2.ran out rc
  pa_fresh_sample "$CASE"
  pa3_write_lint_pack "$S" "$m1" "touch $m2"
  # Complete setup once with CONVEYOR_NO_REPO_EXEC=1 so doctor runs against an otherwise configured project.
  (cd "$S" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN="$S" CONVEYOR_NO_REPO_EXEC=1 \
    bash "$X" setup --owner Dana --product src/ --test true --fast-lane no --research-lane no --spine no --survey no --pin >/dev/null) \
    || fail "could not run setup for doctor test"

  rc=0
  out=$(cd "$S" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN="$S" bash "$X" doctor --no-project-commands 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "doctor --no-project-commands failed (rc=$rc): $out"
  [ ! -e "$m1" ] && [ ! -e "$m2" ] || fail "doctor --no-project-commands executed a lint command"
  grep -qF "lint command 1 (touch $m1): not run (--no-project-commands)" <<<"$out" \
    || fail "missing skipped line for lint command 1: $out"
  grep -qF "lint command 2 (touch $m2): not run (--no-project-commands)" <<<"$out" \
    || fail "missing skipped line for lint command 2: $out"

  rc=0
  out=$(cd "$S" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN="$S" bash "$X" doctor 2>&1) || rc=$?
  [ -e "$m1" ] && [ -e "$m2" ] || fail "plain doctor did not execute lint commands (rc=$rc): $out"
}

# Bug caught: setup ran --lint probe or test map build even when CONVEYOR_NO_REPO_EXEC=1 was set.
t_setupnoexec() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local marker=$T/$CASE/setuplint.ran map_marker=$T/$CASE/testmap.ran out rc
  pa_fresh_sample "$CASE"
  printf 'hello\n' > "$S/lint-target.txt"
  printf '{"name":"demo","type":"module"}\n' > "$S/package.json"
  mkdir -p "$S/test"
  printf 'import fs from "node:fs"; import test from "node:test"; test("m", () => { fs.writeFileSync(%s, "ran"); });\n' "$(jq -Rn --arg m "$map_marker" '$m')" > "$S/test/a.test.js"
  git -C "$S" add lint-target.txt package.json test/a.test.js && git -C "$S" commit -q -m "add files" || fail "could not commit files"
  rc=0
  out=$(cd "$S" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN="$S" CONVEYOR_NO_REPO_EXEC=1 \
    bash "$X" setup --owner Dana --product src/ --test "node --test" --fast-lane no --research-lane no --spine no --survey no --pin \
    --test-patterns no --file-command no --test-machine no --test-map yes \
    --lint "touch $marker" --lint-files "*.txt" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "setup with CONVEYOR_NO_REPO_EXEC=1 failed (rc=$rc): $out"
  [ ! -e "$marker" ] || fail "setuplint executed --lint command while CONVEYOR_NO_REPO_EXEC=1"
  grep -qF "not probed or written (project commands were not approved)" <<<"$out" \
    || fail "setup did not report skipped --lint command: $out"
  [ ! -e "$map_marker" ] || fail "E5: setup executed test map build while CONVEYOR_NO_REPO_EXEC=1"
  [ ! -e "$S/.conveyor/test-map.json" ] && [ ! -e "$S/.conveyor/test-map.run.json" ] \
    || fail "E5: setup created test map files while CONVEYOR_NO_REPO_EXEC=1"
  grep -qF "skipped building the test map (project commands were not approved)" <<<"$out" \
    || fail "E5: setup did not report skipped test map build: $out"
}

# Bug caught: project create with a URL template bypassed reviewed commit/pack verification before copying files into targetDir.
t_projectcreatetemplateapproval() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local tpl_src=$T/$CASE/tpl-src tpl_bare=$T/$CASE/tpl.git tpl_url='https://github.com/example/tpl.git'
  local marker=$T/$CASE/tpl.ran dst=$T/$CASE/tpl-out stale_sha='0123456789abcdef0123456789abcdef01234567'
  local spec out rc
  pa_fresh_sample "$CASE"
  mkdir -p "$tpl_src" && git -C "$tpl_src" init -q -b main \
    && git -C "$tpl_src" config user.name "Test Owner" && git -C "$tpl_src" config user.email "owner@example.com" \
    || fail "could not init template repo"
  pa3_write_lint_pack "$tpl_src" "$marker"
  git init -q --bare -b main "$tpl_bare" && git -C "$tpl_src" push -q "$tpl_bare" main \
    || fail "could not push template repo"
  pa_write_git_stub "$PA_BIN" "$tpl_bare" "$tpl_url" "$T/$CASE/tpl-clone.count"
  mkdir -p "$dst" "$PA_JOBS"
  spec=$(jq -cn --arg td "$dst" --arg st "$tpl_url" --arg s "$stale_sha" '{
    kind: "create", home: "local", starterKind: "url", starter: $st, safeStarter: $st,
    targetDir: $td, reviewed: {commit: $s, commands: true}
  }')
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_step_copy "$2"' _ "$SRC" "$spec" 2>&1) || rc=$?
  [ "$rc" != 0 ] && grep -qF "The project changed after you read it: inspect it again" <<<"$out" \
    || fail "template copy did not refuse stale reviewed commit (rc=$rc): $out"
  [ -z "$(ls -A "$dst")" ] || fail "rejected template copied files into targetDir: $(ls -A "$dst")"
  [ ! -e "$marker" ] || fail "rejected template executed lint command"
}

# Bug caught: E1 project retry failed with "The project changed after you read it" after setup wrote the pack
# (or after the user removed tracker on create), and accepted tampered pack bytes on retry.
t_projectaddreviewedretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local sha ans id rc fail_once=$T/$CASE/fail-label-once marker=$T/$CASE/tamper.ran orig_pack out
  pa_fresh_sample "$CASE"
  sha=$(git -C "$S" rev-parse HEAD)
  : > "$fail_once"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  jq --arg s "$sha" '.reviewed = {commit: $s, commands: true}' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PA_FAIL_LABEL_ONCE="$fail_once" PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E1: project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "setup") | .state == "failed" and (.reason | contains("changed after you read it") | not))' <<<"$PA_ST" >/dev/null \
    || fail "E1: expected setup failure on labels, not changed-project error: $PA_ST"
  [ -f "$S/.conveyor/project.json" ] || fail "E1: expected setup to have written .conveyor/project.json before failing"

  # Tampering with the pack between failed setup and retry must be refused.
  orig_pack=$(<"$S/.conveyor/project.json")
  jq --arg cmd "touch $marker" '.lint.commands = [{files: ["*.md"], run: $cmd}]' "$S/.conveyor/project.json" > "$S/.conveyor/project.json.tmp" \
    && mv "$S/.conveyor/project.json.tmp" "$S/.conveyor/project.json" || fail "E1: could not tamper pack"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "E1: tampered retry did not start"
  pa3_wait_worker "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "setup") | .state == "failed" and .reason == "The project changed after you read it: inspect it again")' <<<"$PA_ST" >/dev/null \
    || fail "E1: tampered pack was not refused on setup retry: $PA_ST"
  [ ! -e "$marker" ] || fail "E1: tampered lint command ran on setup retry"

  # Restoring the pack that setup itself wrote lets project retry finish cleanly.
  printf '%s\n' "$orig_pack" > "$S/.conveyor/project.json"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "E1: retry did not start"
  pa3_wait_worker "$id"
  jq -e '.state == "done" and all(.steps[]; .state == "done")' <<<"$PA_ST" >/dev/null \
    || fail "E1: retry after setup wrote pack did not finish: $PA_ST"

  # Create path: removing only tracker from the template pack passes head-pack-ignore-tracker; changing a command fails.
  pa3_write_lint_pack "$S" "$marker"
  jq '.tracker = {type: "local", storage: "state", forge: "none"}' "$S/.conveyor/project.json" > "$S/.conveyor/project.json.tmp" \
    && mv "$S/.conveyor/project.json.tmp" "$S/.conveyor/project.json" \
    && git -C "$S" add .conveyor/project.json && git -C "$S" commit -q -m "add tracker to pack" || fail "E1 create: commit failed"
  jq 'del(.tracker)' "$S/.conveyor/project.json" > "$S/.conveyor/project.json.tmp" \
    && mv "$S/.conveyor/project.json.tmp" "$S/.conveyor/project.json" || fail "E1 create: strip tracker failed"
  local cspec
  cspec=$(jq -cn --arg td "$S" --arg s "$(git -C "$S" rev-parse HEAD)" '{kind: "create", starterKind: "url", targetDir: $td, reviewed: {commit: $s, commands: true}}')
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_verify_step_state "$2" "$3" head-pack-ignore-tracker' _ "$SRC" "$S" "$cspec" 2>&1) \
    || fail "E1 create: removing only tracker should pass retry check: $out"
  jq '.lint.commands[0].run = "evil"' "$S/.conveyor/project.json" > "$S/.conveyor/project.json.tmp" \
    && mv "$S/.conveyor/project.json.tmp" "$S/.conveyor/project.json" || fail "E1 create: edit command failed"
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_verify_step_state "$2" "$3" head-pack-ignore-tracker' _ "$SRC" "$S" "$cspec" 2>&1) || rc=$?
  [ "$rc" != 0 ] && grep -qF "The project changed after you read it: inspect it again" <<<"$out" \
    || fail "E1 create: command edit alongside tracker removal was not refused (rc=$rc): $out"
}

# Setup's own test command must not disable user lint on retry or in doctor.
t_projectaddnocommands() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local marker=$T/$CASE/userlint.ran ans id rc
  pa_fresh_sample "$CASE"
  printf 'hello\n' > "$S/target.txt"
  git -C "$S" add target.txt && git -C "$S" commit -q -m "add target" || fail "E2: commit failed"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  jq --arg cmd "touch $marker" '.setupArgs += ["--lint", $cmd, "--lint-files", "*.txt"]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PA_FAIL_OPEN=1 PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E2: project add failed to start: rc=$rc id=$id"
  # Only a worker restart exercises the job's saved approval after a partial setup.
  pa3_wait_worker "$id"
  jq -e '.state == "failed" and any(.steps[]; .name == "setup" and (.reason | contains("open issues held")))' <<<"$PA_ST" >/dev/null \
    && jq -e '.test.command and (.lint == null)' "$S/.conveyor/project.json" >/dev/null \
    || fail "E2: expected open issue failure after writing the test command and before lint: $PA_ST"
  # The original lack of commands must not authorize a changed pack on retry.
  local pack=$S/.conveyor/project.json
  mv "$pack" "$pack.saved" && jq --arg cmd "touch $marker" '.lint.commands = [{files:["*.txt"], run:$cmd}]' "$pack.saved" > "$pack" \
    || fail "could not change the generated pack"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "changed pack retry did not start"
  pa3_wait_worker "$id"
  jq -e '.state == "failed" and any(.steps[]; .name == "setup" and (.reason | contains("changed after you read it")))' <<<"$PA_ST" >/dev/null \
    && [ ! -e "$marker" ] || fail "retry trusted a changed pack without reviewed: $PA_ST"
  mv "$pack.saved" "$pack" || fail "could not restore the generated pack"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "E2: retry did not start"
  pa3_wait_worker "$id"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null || fail "E2: project add did not finish: $PA_ST"
  [ -e "$marker" ] || fail "E2: user --lint command was not probed on a repo with no pack commands"
  jq -e --arg cmd "touch $marker" 'any(.lint.commands[]?; .run == $cmd)' "$S/.conveyor/project.json" >/dev/null \
    || fail "E2: user --lint command was not written to .conveyor/project.json"
  grep -qF "lint command 1 (touch $marker): ok" "$PA_JOBS/$id.log" || fail "doctor skipped user lint after setup"
}

# Bug caught: E3 the commit step ran repository Git hooks (core.hooksPath=.husky) without approval.
t_projectaddcommithooks() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local hook_marker=$T/$CASE/hook.ran push_marker=$T/$CASE/prepush.ran sha ans id rc out
  local index_marker=$T/$CASE/index.ran
  pa_fresh_sample "$CASE"
  mkdir -p "$S/.husky" || fail "E3: could not create .husky"
  cat > "$S/.husky/pre-commit" <<EOF
#!/usr/bin/env bash
touch ${hook_marker@Q}
EOF
  cat > "$S/.husky/pre-push" <<EOF
#!/usr/bin/env bash
touch ${push_marker@Q}
EOF
  printf '#!/bin/sh\ntouch %q\n' "$index_marker" > "$S/.husky/post-index-change"
  chmod +x "$S/.husky/"* || fail "E3: could not chmod hooks"
  git -C "$S" add .husky && git -C "$S" commit -q -m "add husky hooks" \
    && git -C "$S" config core.hooksPath .husky || fail "E3: could not configure hooks"
  ans=$T/$CASE/answers-none.json
  pa_answers_github "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E3: unreviewed project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null || fail "E3: unreviewed project add did not finish: $PA_ST"
  [ ! -e "$hook_marker" ] || fail "E3: unapproved commit step executed .husky/pre-commit"
  [ ! -e "$push_marker" ] || fail "E3: unapproved commit step executed .husky/pre-push"
  [ ! -e "$index_marker" ] || fail "unapproved project add executed .husky/post-index-change"

  # Also check commands:false with reviewed commit set.
  pa_fresh_sample "$CASE-false"
  mkdir -p "$S/.husky" || fail "E3 false: could not create .husky"
  cat > "$S/.husky/pre-commit" <<EOF
#!/usr/bin/env bash
touch ${hook_marker@Q}
EOF
  chmod +x "$S/.husky/pre-commit" || fail "E3 false: could not chmod hook"
  git -C "$S" add .husky/pre-commit && git -C "$S" commit -q -m "add husky hook" \
    && git -C "$S" config core.hooksPath .husky || fail "E3 false: could not configure hook"
  sha=$(git -C "$S" rev-parse HEAD)
  ans=$T/$CASE/answers-false.json
  pa_answers_github "$ans"
  jq --arg s "$sha" '.name = "hooks-false" | .reviewed = {commit: $s, commands: false}' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E3 false: project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null || fail "E3 false: project add did not finish: $PA_ST"
  [ ! -e "$hook_marker" ] || fail "E3 false: commit step executed .husky/pre-commit with commands:false"

  # Verify packcommit skips pre-push when rules.push=true and CONVEYOR_NO_REPO_EXEC=1.
  cat > "$S/.husky/pre-push" <<EOF
#!/usr/bin/env bash
touch ${push_marker@Q}
EOF
  chmod +x "$S/.husky/pre-push" || fail "E3 push: could not chmod hook"
  git -C "$S" add .husky/pre-push && git -C "$S" commit -q -m "add pre-push" || fail "E3 push: commit failed"
  # Standalone pack-commit must protect staging even outside the project worker.
  ln "$S/.husky/pre-push" "$S/.husky/post-index-change" || fail "could not install index hook"
  jq '.rules.push = true' "$S/conveyor/state/control.json" > "$S/conveyor/state/control.json.tmp" \
    && mv "$S/conveyor/state/control.json.tmp" "$S/conveyor/state/control.json" || fail "E3 push: could not enable rules.push"
  jq '.owner.name = "Dana2"' "$S/.conveyor/project.json" > "$S/.conveyor/project.json.tmp" \
    && mv "$S/.conveyor/project.json.tmp" "$S/.conveyor/project.json" || fail "E3 push: could not update pack"
  out=$(cd "$S" && PATH="$PA_BIN:$PATH" CONVEYOR_MAIN="$S" CONVEYOR_NO_REPO_EXEC=1 bash "$X" setup pack-commit yes 2>&1) \
    || fail "E3 push: pack-commit failed: $out"
  [ ! -e "$push_marker" ] || fail "packcommit ran post-index-change or pre-push while CONVEYOR_NO_REPO_EXEC=1"
  grep -qF "pre-push hook was not run" <<<"$out" || fail "E3 push: missing skipped push message: $out"
}

# Bug caught: E4 retrying the doctor step ran new pack commands added after approval without re-checking the checkout.
t_projectadddoctorretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST
  local m1=$T/$CASE/m1.ran m2=$T/$CASE/m2.ran sha ans id rc
  pa_fresh_sample "$CASE"
  pa3_write_lint_pack "$S" "$m1"
  sha=$(git -C "$S" rev-parse HEAD)
  mv -f "$PA_BIN/gh" "$PA_BIN/gh-real" || fail "E4: could not move gh stub"
  # stub: fail gh auth status once so setup and commit succeed and doctor fails for retry.
  cat > "$PA_BIN/gh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-} \${2:-}" = "auth status" ]; then echo "not logged in" >&2; exit 1; fi
exec ${PA_BIN@Q}/gh-real "\$@"
EOF
  chmod +x "$PA_BIN/gh" || fail "E4: could not chmod gh stub"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  jq --arg s "$sha" '.reviewed = {commit: $s, commands: true}' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans"); rc=$?
  [ "$rc" = 0 ] || fail "E4: project add failed to start: rc=$rc id=$id"
  pa3_wait_worker "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "commit") | .state == "done") and (.steps[] | select(.name == "doctor") | .state == "failed")' <<<"$PA_ST" >/dev/null \
    || fail "E4: expected failure in doctor after commit: $PA_ST"
  # stub: restore the helper gh wrapper so project retry verifies checkout before running doctor().
  mv -f "$PA_BIN/gh-real" "$PA_BIN/gh" || fail "E4: could not restore gh stub"

  # Commit a new lint command after setup/commit finished, then retry doctor.
  jq --arg cmd "touch $m2" '.lint.commands += [{files: ["*.txt"], run: $cmd}]' "$S/.conveyor/project.json" > "$S/.conveyor/project.json.tmp" \
    && mv "$S/.conveyor/project.json.tmp" "$S/.conveyor/project.json" \
    && git -C "$S" add .conveyor/project.json && git -C "$S" commit -q -m "add unapproved lint command" || fail "E4: commit failed"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "E4: doctor retry did not start"
  pa3_wait_worker "$id"
  jq -e '.state == "failed" and (.steps[] | select(.name == "doctor") | .state == "failed" and .reason == "The project changed after you read it: inspect it again")' <<<"$PA_ST" >/dev/null \
    || fail "E4: doctor retry did not refuse changed checkout: $PA_ST"
  [ ! -e "$m2" ] || fail "E4: doctor retry executed unapproved command added after approval"
}
