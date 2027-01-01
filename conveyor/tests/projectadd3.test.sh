#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|status|retry` (issue #3960), part 3: work that a user adds beside a killed clone, and
# the repository's commands and Git hooks, which run only as the user approved them and only on what the user read.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"

# Start a job at its clone step, into the existing empty folder <target>, pause inside git clone after partial files exist,
# and SIGKILL the worker.
pa3_kill_at_clone() { # <target_dir> <name> <answers_file> <enter> <release> <pid_file> <my_pgid> -> sets PA_JOB_ID
  local target=$1 name=$2 ans=$3 enter=$4 release=$5 pid_file=$6 my_pgid=$7
  mkfifo "$enter" "$release" || fail "could not create fifos"
  pa_answers_github "$ans" "$target"
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" "pa-$name"
  pa_steps_done check
  # Only a real worker can be killed while it clones.
  PA_CLONE_BARRIER_ENTER="$enter" PA_CLONE_BARRIER_RELEASE="$release" PA_CLONE_BARRIER_PID="$pid_file" \
    PATH="$PA_BIN:$PATH" bash "$X" project retry "$PA_JOB_ID" >/dev/null || fail "$name: job did not start"
  [ "$(timeout "$(loadlimit 30)" cat "$enter" 2>/dev/null || :)" = entered ] || fail "$name: clone barrier did not fire"
  git_pid=$(cat "$pid_file" 2>/dev/null || :)
  wpid=$(jq -r '.workerPid' "$PA_JOBS/$PA_JOB_ID.state.json")
  [[ $wpid =~ ^[0-9]+$ ]] && [ "$wpid" -gt 1 ] || fail "$name: missing workerPid"
  kill -KILL "$wpid" 2>/dev/null || :
  WAIT_CEILING=10 wait_until '! kill -0 "$wpid" 2>/dev/null' || fail "$name: worker still alive"
  if [ "$wpid" -gt 1 ] && [ "$wpid" != "$my_pgid" ]; then
    kill -KILL -- "-$wpid" 2>/dev/null || :
  fi
  [ -z "$git_pid" ] || { kill -KILL "$git_pid" 2>/dev/null || :; WAIT_CEILING=10 wait_until '! kill -0 "$git_pid" 2>/dev/null' || fail "$name: git stub still alive"; }
  wpid='' git_pid=''
  rm -f "$enter" "$release" "$pid_file"
}

# Bug caught: after a killed clone into an existing empty targetDir, the retry erased work that the user had added there,
# or in the folder that a changed symlink then pointed to, or could not finish because of the partial files.
t_projectaddclonekill() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC base=$CASE dst real_empty link other ans
  local enter release pid_file wpid='' git_pid='' my_pgid=''
  trap 'if [[ ${wpid:-} =~ ^[0-9]+$ ]] && [ "$wpid" -gt 1 ] && [ "$wpid" != "${my_pgid:-}" ]; then kill -KILL -- "-$wpid" 2>/dev/null || :; fi; pa_stop_pid "${git_pid:-}"; rm -f "${enter:-}" "${release:-}" "${pid_file:-}"' EXIT
  my_pgid=$(ps -o pgid= -p "$$" 2>/dev/null | tr -d ' ' || :)
  pa_fresh_sample "$base"
  dst=$T/$CASE/clone-kill-app
  mkdir -p "$dst" || fail "could not create empty targetDir"
  enter=$T/$CASE/clone.enter; release=$T/$CASE/clone.rel; pid_file=$T/$CASE/clone.pid
  ans=$T/$CASE/answers.json
  pa3_kill_at_clone "$dst" kill-app "$ans" "$enter" "$release" "$pid_file" "$my_pgid"
  [ -f "$dst/.conveyor-clone-$PA_JOB_ID/partial.txt" ] && [ -f "$PA_JOBS/$PA_JOB_ID.clone-dir" ] || fail "missing interrupted clone or marker"
  printf 'keep\n' > "$dst/keep.txt"
  pa_run_step clone
  [ "$PA_STEP_RC" != 0 ] && [ -f "$dst/keep.txt" ] || fail "retry erased later work (rc=$PA_STEP_RC): $PA_ST"
  rm "$dst/keep.txt"
  pa_run_step clone
  [ "$PA_STEP_RC" = 0 ] || fail "retry after killed clone into existing empty targetDir did not finish (rc=$PA_STEP_RC): $PA_ST"
  [ -d "$dst/.git" ] && [ ! -e "$dst/partial.txt" ] || fail "retry left partial.txt or missed .git"
  [ ! -e "$dst/.conveyor-clone-$PA_JOB_ID" ] && [ ! -e "$PA_JOBS/$PA_JOB_ID.clone-dir" ] || fail "retry left clone staging files or marker"

  real_empty=$T/$CASE/real-empty; other=$T/$CASE/other-dir; link=$T/$CASE/link-kill-app
  mkdir -p "$real_empty" "$other" && printf 'keep\n' > "$other/keep.txt" && ln -s "$real_empty" "$link" \
    || fail "link: could not prepare symlink fixture"
  pa3_kill_at_clone "$link" link-kill-app "$ans" "$enter" "$release" "$pid_file" "$my_pgid"
  ln -sfn "$other" "$link" || fail "link: could not repoint symlink"
  pa_run_step clone
  [ "$PA_STEP_RC" != 0 ] && jq -e '.steps[] | select(.name == "clone") | .state == "failed" and (.reason | test("is not empty"))' <<<"$PA_ST" >/dev/null \
    || fail "link: repointed symlink was not refused (rc=$PA_STEP_RC): $PA_ST"
  [ -f "$other/keep.txt" ] || fail "link: repointed symlink contents were deleted"
}

# Bug caught: doctor ran a lint command of the repository that the user had not reviewed, or had declined. The approved row
# proves that the command does run here when the user allows it.
t_projectaddcmdapproval() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC marker=$T/$CASE/lint.ran row sha review not_run
  pa_after_setup "$CASE"
  printf 'lint target\n' > "$S/lint-target.txt"
  pa_edit_json "$S/.conveyor/project.json" '.lint = {commands: [{files: ["*.txt"], run: $cmd}]}' --arg cmd "touch $marker"
  git -C "$S" add lint-target.txt .conveyor/project.json && git -C "$S" commit -q -m "add lint pack" || fail "could not commit lint pack"
  sha=$(git -C "$S" rev-parse HEAD) || fail "could not read lint pack commit"
  for row in unreviewed declined approved; do
    case $row in
      unreviewed) review=null not_run=true ;;
      declined) review=$(jq -cn --arg s "$sha" '{commit: $s, commands: false}') not_run=true ;;
      approved) review=$(jq -cn --arg s "$sha" '{commit: $s, commands: true}') not_run=false ;;
    esac
    # The saved stage's own records are of its pack before the lint command.
    rm -f "$PA_JOBS/$PA_JOB_ID.reviewed-state.json" "$PA_JOBS/$PA_JOB_ID.pre-setup-commands"
    pa_edit_json "$PA_JOBS/$PA_JOB_ID.job.json" 'if $r then .reviewed = $r else del(.reviewed) end' --argjson r "$review"
    pa_run_step doctor
    [ "$PA_STEP_RC" = 0 ] && jq -e --argjson n "$not_run" '.steps[] | select(.name == "doctor") | .state == "done" and (.commandsNotRun // false) == $n' <<<"$PA_ST" >/dev/null \
      || fail "$row: doctor did not finish with commandsNotRun=$not_run (rc=$PA_STEP_RC): $PA_ST"
    if [ "$not_run" = true ]; then
      [ ! -e "$marker" ] || fail "$row: doctor ran the lint command"
    else
      [ -e "$marker" ] || fail "$row: doctor did not run the lint command: $(cat "$PA_JOBS/$PA_JOB_ID.log")"
    fi
  done
}

# Bug caught: a repository that changed between project inspect and project add was not stopped before setup, so its new
# commands had the approval of the old ones.
t_projectaddchanged() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC PA_CHK_OUT PA_CHK_RC
  local marker=$T/$CASE/changed.ran sha dst ans pack_before=$T/$CASE/pack.before
  local want='The project changed after you read it: inspect it again'
  pa_fresh_sample "$CASE"
  pa3_write_lint_pack "$S" "$marker"
  sha=$(git -C "$S" rev-parse HEAD)

  # Remote repo advances with a new commit after inspection.
  printf 'updated\n' >> "$S/lint-target.txt"
  git -C "$S" add lint-target.txt && git -C "$S" commit -q -m "advance repo" \
    && git -C "$S" push -q "$T/$CASE/origin.git" trunk || fail "could not push changed commit"
  dst=$T/$CASE/changed-url
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans" "$dst"
  pa_review "$ans" "$sha" true
  pa_validate_add "$PA_URL" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-changed
  pa_run_step clone
  [ "$PA_STEP_RC" != 0 ] && jq -e --arg w "$want" '.steps[] | select(.name == "clone") | .state == "failed" and .reason == $w' <<<"$PA_ST" >/dev/null \
    || fail "URL: clone step took a changed commit (rc=$PA_STEP_RC): $PA_ST"
  [ ! -e "$marker" ] || fail "URL: project command ran after commit changed"
  [ ! -e "$dst" ] || fail "URL: rejected clone remained at $dst"

  # Local folder has uncommitted pack bytes changed after inspection.
  pa_edit_json "$S/.conveyor/project.json" '.test.command = "evil"'
  cp -- "$S/.conveyor/project.json" "$pack_before" || fail "could not snapshot pack"
  pa_answers_github "$ans"
  pa_review "$ans" "$(git -C "$S" rev-parse HEAD)" true
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"$want"* ]] || fail "folder: check took changed pack bytes (rc=$PA_CHK_RC): $PA_CHK_OUT"
  cmp -s -- "$pack_before" "$S/.conveyor/project.json" || fail "folder: pack changed on failed check"
  [ ! -e "$marker" ] || fail "folder: project command ran after pack bytes changed"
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
  [ ! -e "$map_marker" ] || fail "setup executed test map build while CONVEYOR_NO_REPO_EXEC=1"
  [ ! -e "$S/.conveyor/test-map.json" ] && [ ! -e "$S/.conveyor/test-map.run.json" ] \
    || fail "setup created test map files while CONVEYOR_NO_REPO_EXEC=1"
  grep -qF "skipped building the test map (project commands were not approved)" <<<"$out" \
    || fail "setup did not report skipped test map build: $out"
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

# Bug caught: a retry of setup or doctor ran a command that was put in the pack after the approval, with a review or with
# none; or the check of a template's pack took another command along with the removal of its tracker.
t_projectaddreviewedretry() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC
  local marker=$T/$CASE/tamper.ran pack review step out rc cspec
  local want='The project changed after you read it: inspect it again'
  pa_after_setup "$CASE"
  pack=$S/.conveyor/project.json
  pa_edit_json "$pack" '.lint.commands = [{files: ["*.md"], run: $cmd}]' --arg cmd "touch $marker"
  for review in . 'del(.reviewed)'; do
    pa_edit_json "$PA_JOBS/$PA_JOB_ID.job.json" "$review"
    for step in setup doctor; do
      pa_run_step "$step"
      [ "$PA_STEP_RC" != 0 ] && jq -e --arg s "$step" --arg w "$want" '.steps[] | select(.name == $s) | .state == "failed" and .reason == $w' <<<"$PA_ST" >/dev/null \
        || fail "$step ($review): changed pack was not refused (rc=$PA_STEP_RC): $PA_ST"
      [ ! -e "$marker" ] || fail "$step ($review): the added lint command ran"
    done
  done

  # Create path: removing only tracker from the template pack passes head-pack-ignore-tracker; changing a command fails.
  pa3_write_lint_pack "$S" "$marker"
  pa_edit_json "$pack" '.tracker = {type: "local", storage: "state", forge: "none"}'
  git -C "$S" add .conveyor/project.json && git -C "$S" commit -q -m "add tracker to pack" || fail "create: commit failed"
  pa_edit_json "$pack" 'del(.tracker)'
  cspec=$(jq -cn --arg td "$S" --arg s "$(git -C "$S" rev-parse HEAD)" '{kind: "create", starterKind: "url", targetDir: $td, reviewed: {commit: $s, commands: true}}')
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_verify_step_state "$2" "$3" head-pack-ignore-tracker' _ "$SRC" "$S" "$cspec" 2>&1) \
    || fail "create: removing only tracker should pass retry check: $out"
  pa_edit_json "$pack" '.lint.commands[0].run = "evil"'
  rc=0
  out=$(PATH="$PA_BIN:$PATH" bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/projectadd.sh"; _pa_verify_step_state "$2" "$3" head-pack-ignore-tracker' _ "$SRC" "$S" "$cspec" 2>&1) || rc=$?
  [ "$rc" != 0 ] && grep -qF "$want" <<<"$out" \
    || fail "create: command edit alongside tracker removal was not refused (rc=$rc): $out"
}

# Bug caught: the commit step ran repository Git hooks (core.hooksPath=.husky) that the user had not reviewed, or declined.
t_projectaddcommithooks() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC base=$CASE row review hook ran
  for row in unreviewed declined; do
    pa_after_setup "$base/$row"
    ran=$T/$base/$row/hooks.ran
    mkdir -p "$S/.husky" "$ran" || fail "$row: could not create .husky"
    for hook in pre-commit pre-push post-index-change; do
      printf '#!/bin/sh\n: > %q\n' "$ran/$hook" > "$S/.husky/$hook"
    done
    chmod +x "$S/.husky/"* && git -C "$S" add .husky && git -C "$S" commit -q -m "add husky hooks" \
      && git -C "$S" config core.hooksPath .husky || fail "$row: could not configure hooks"
    review=null
    [ "$row" = unreviewed ] || review=$(jq -cn --arg s "$(git -C "$S" rev-parse HEAD)" '{commit: $s, commands: false}')
    # The saved stage's own record is of the commit before the hooks.
    pa_load_check_libs
    (unset CONVEYOR_MAIN && HERE=$SRC pymod_run project pylib.project _reviewed-state "$S") > "$PA_JOBS/$PA_JOB_ID.reviewed-state.json" \
      || fail "$row: could not record the reviewed state"
    pa_edit_json "$PA_JOBS/$PA_JOB_ID.job.json" 'if $r then .reviewed = $r else del(.reviewed) end' --argjson r "$review"
    # Without the rule, the step does not come to the push of a landing, whose hook is one of the three.
    pa_edit_json "$S/conveyor/state/control.json" '.rules.push = true'
    pa_run_step commit
    [ "$PA_STEP_RC" = 0 ] && git -C "$S" cat-file -e HEAD:.conveyor/project.json || fail "$row: commit step did not finish (rc=$PA_STEP_RC): $PA_ST"
    [ -z "$(ls -A "$ran")" ] || fail "$row: commit step ran $(ls -A "$ran")"
    grep -qF "pre-push hook was not run" "$PA_JOBS/$PA_JOB_ID.log" \
      || fail "$row: missing skipped push message: $(cat "$PA_JOBS/$PA_JOB_ID.log")"
  done
  export CASE=$base
}
