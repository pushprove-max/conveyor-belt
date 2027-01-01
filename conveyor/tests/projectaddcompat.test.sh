#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|retry` on a machine whose service or Board runs an older Conveyor commit than the
# new project's, and for the lines a job keeps for the wizard's last page (t_projectaddtodo). The checks of an installed
# older service are t_projectaddoldmachine (projectadd.test.sh).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"

# Bugs caught: `project add` from a Board left on the older install ran that install's own checks and pin, not those of
# the machine's default version; and the real older service took the new project but its loop never went on to the
# target commit, or setup restarted the service.
t_projectaddoldlive() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PA_OLD_SHA='' PA_NEW_SHA='' PA_LOOP_PID='' ans id before says old err
  local PA_VERSIONS
  pa_fresh_sample "$CASE"
  trap 'pa_stop_pid "${PA_LOOP_PID:-}"; chmod -R u+w "$T/$CASE" 2>/dev/null || :' EXIT
  PA_VERSIONS=$XDG_DATA_HOME/conveyor/versions
  pa_seed_compat_versions "$T/$CASE/compat-origin.git"
  old=$PA_VERSIONS/$PA_OLD_SHA/conveyor/conveyor.sh
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  # A default version that is not installed is named, for a retry too, and never replaced by the older install.
  printf 'versions/%040d/\n' 7 > "$XDG_DATA_HOME/conveyor/default-version"
  ! err=$(PATH="$PA_BIN:$PATH" bash "$old" project retry some-job 2>&1) && [[ $err == *"default Conveyor version 0000000 is not in"* ]] \
    || fail "retry with a missing default version did not name it: $err"
  printf 'versions/%s/\n' "$PA_NEW_SHA" > "$XDG_DATA_HOME/conveyor/default-version"
  pa_start_machine "$old"
  before=$(<"$PA_MACH/loop.json")
  jq -e --arg c "$PA_OLD_SHA" '.commit == $c' <<<"$before" >/dev/null || fail "the machine does not run the older commit: $before"
  id=$(PATH="$PA_BIN:$PATH" bash "$old" project add "$S" --answers "$ans") || fail "project add did not start: $id"
  pa_wait_terminal "$id"
  jq -e '.steps[] | select(.name == "setup") | .state == "done"' <<<"$PA_ST" >/dev/null \
    || fail "setup did not end well under the older service: $PA_ST log=$(tail -n 30 "$PA_JOBS/$id.log")"
  jq -e --arg c "$PA_NEW_SHA" '.plugin.commit == $c' "$S/.conveyor/project.json" >/dev/null \
    || fail "the project is not pinned to the default version: $(jq -c .plugin "$S/.conveyor/project.json")"
  says=$(cd "$S" && CONVEYOR_MAIN=$S bash "$PA_VERSIONS/$PA_NEW_SHA/conveyor/conveyor.sh" state-dir)/loop.json
  wait_until "jq -e '.commit == \"$PA_NEW_SHA\"' '$says' >/dev/null 2>&1" \
    || fail "the new project's loop did not go on to the target commit: $(cat "$says" 2>&1) machine: $(tail -n 20 "$T/$CASE/machine.out")"
  [ "$(<"$PA_MACH/loop.json")" = "$before" ] && kill -0 "$PA_LOOP_PID" || fail "setup restarted the machine's Conveyor: $before"
}

# Bug caught: a service that runs from a checkout records no commit, so an older one passed unchecked, and the loop it
# starts follows the checkout and never goes on to the project's commit.
t_projectaddcheckoutmachine() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PA_OLD_SHA='' PA_NEW_SHA='' PA_LOOP_PID='' ans co
  local PA_VERSIONS
  pa_fresh_sample "$CASE"
  trap 'pa_stop_pid "${PA_LOOP_PID:-}"; chmod -R u+w "$T/$CASE" 2>/dev/null || :' EXIT
  PA_VERSIONS=$XDG_DATA_HOME/conveyor/versions
  pa_seed_compat_versions "$T/$CASE/compat-origin.git"
  co=$T/$CASE/checkout
  pa_clone_at "$T/$CASE/compat-origin.git" "$PA_OLD_SHA" "$co" || fail "could not make the service's checkout"
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  jq '.setupArgs -= ["--pin"]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans" || fail "could not take --pin out of the answers"
  local -x PA_RELEASE_TAG=v2.0.0 PA_RELEASE_SHA=$PA_NEW_SHA
  pa_start_machine "$co/conveyor/conveyor.sh"
  pa_check_add "$S" --answers "$ans"
  pa_refused_once "runs from the checkout $co on commit ${PA_OLD_SHA:0:7}, which cannot start a loop on commit ${PA_NEW_SHA:0:7}: update Conveyor first" "a service on an older checkout"
  kill -0 "$PA_LOOP_PID" || fail "the check stopped the service"
  [ ! -e "$S/.conveyor/project.json" ] && [ -z "$(git -C "$S" status --porcelain)" ] || fail "folder changed despite an older checkout"
  git -C "$co" -c advice.detachedHead=false checkout -q --detach "$PA_NEW_SHA" || fail "could not update the checkout"
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" = 0 ] || fail "a service whose checkout holds the target commit failed check (rc=$PA_CHK_RC): $PA_CHK_OUT"
}

# Bugs caught: a Board that hands the project over to the project's own commit was refused for a pack only that commit
# reads; and a Board that reads the pack itself, or has no reader of the host file, passed for one it cannot read.
t_projectaddoldboard() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_CHK_OUT PA_CHK_RC PA_OLD_SHA='' PA_NEW_SHA='' base cs
  local PA_VERSIONS
  pa_fresh_sample "$CASE"
  PA_VERSIONS=$XDG_DATA_HOME/conveyor/versions
  pa_seed_compat_versions "$T/$CASE/compat-origin.git"
  base=$PA_VERSIONS/$PA_OLD_SHA cs=$PA_VERSIONS/$PA_OLD_SHA/conveyor/conveyor.sh
  jq -n --arg m "$S" '{records:[{repo:"sample",main:$m}]}' > "$PA_HOST"
  mkdir -p "$S/.conveyor"
  jq --arg c "$PA_NEW_SHA" '.plugin = {commit:$c} | .tracker = {type:"jira"}' "$DOCTORTPL/sample/.conveyor/project.json" > "$S/.conveyor/project.json"
  pa_check_old_board jira
  [ "$PA_CHK_RC" = 0 ] || fail "a Board that hands over to the target commit failed check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  # A Board from before the hand-over reads the pack itself: it leaves out a field it does not know, not a value.
  chmod -R u+w "$base"
  sed 's/CONVEYOR_RERAN=1 exec bash "\$ol_e"/: "$ol_e"/' "$cs" > "$T/$CASE/cs.tmp" && ! cmp -s "$cs" "$T/$CASE/cs.tmp" && cat "$T/$CASE/cs.tmp" > "$cs" \
    || fail "could not make the Board from before the hand-over"
  pa_check_old_board jira
  pa_refused_once "cannot read this project's records: update Conveyor first" "a Board that cannot read the tracker"
  # The pack of a new project is not written yet, so the answers' tracker counts.
  rm -f "$S/.conveyor/project.json"
  pa_check_old_board jira
  pa_refused_once "cannot read this project's records: update Conveyor first" "a Board that cannot read the tracker of the answers"
  jq --arg c "$PA_NEW_SHA" '.plugin = {commit:$c} | .futureField = true' "$DOCTORTPL/sample/.conveyor/project.json" > "$S/.conveyor/project.json"
  pa_check_old_board github
  [ "$PA_CHK_RC" = 0 ] || fail "a Board that leaves out an unknown field failed check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  rm -f "$base/.claude/scripts/hostfile.sh"
  pa_check_old_board github
  pa_refused_once "cannot read this project's records: update Conveyor first" "a Board with no host file reader"
}

# Bugs caught: the job dropped the lines of setup and doctor that do not fail it, or kept them with the home path (also
# when the checkout is the home folder itself); and a line of setup stayed after the user fixed it and doctor ran again.
t_projectaddtodo() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC spec out
  pa_after_setup "$CASE"
  git -C "$S" rm -qf -- CLAUDE.md && git -C "$S" commit -q -m "remove CLAUDE.md" || fail "could not remove CLAUDE.md"
  # The commit above is newer than the saved review, so the job runs as one with no review.
  rm -f "$PA_JOBS/$PA_JOB_ID.reviewed-state.json" "$PA_JOBS/$PA_JOB_ID.pre-setup-commands"
  spec=$(jq -c 'del(.reviewed)' "$PA_JOBS/$PA_JOB_ID.job.json") || fail "could not update job spec"
  HOME=${S%/*} pa_run_step doctor "$PA_JOB_ID" "$spec"
  [ "$PA_STEP_RC" = 0 ] && jq -e --arg main "~/${S##*/}" '
    .steps[] | select(.name == "doctor") | .state == "done" and .buildReadiness == "ready" and .faults == []
      and any(.todo[]; .kind == "missing" and (.issue | startswith("CLAUDE.md at the root of \($main),")) and (.fix | startswith("run /conveyor-belt:setup")))
      and any(.todo[]; .kind == "warning" and (.issue | startswith("the pack sets no labels.areaPaths")) and (.fix | startswith("add the map")))
      and any(.todo[]; .kind == "note" and (.issue | startswith("no .conveyor/card-rules.md")))
  ' <<<"$PA_ST" >/dev/null || fail "lines still to do are missing or wrong (rc=$PA_STEP_RC): $PA_ST"

  echo "Rules." > "$S/.conveyor/card-rules.md"
  HOME=$S pa_run_step doctor "$PA_JOB_ID" "$spec"
  [ "$PA_STEP_RC" = 0 ] && jq -e '
    ([.steps[].todo[]?.issue] | any(startswith("no .conveyor/card-rules.md")) | not)
    and any(.steps[].todo[]?.issue; startswith("CLAUDE.md at the root of ~,"))
  ' <<<"$PA_ST" >/dev/null || fail "a second doctor kept a fixed line or the home path (rc=$PA_STEP_RC): $PA_ST"

  # Of setup's own lines, those that doctor checks again are left to it, and the others stay. A folder whose name only
  # starts with the home folder's, or whose path has the home folder's path in it, keeps its path.
  printf 'conveyor: warning: git could not write %s in the local config of %s\n' core.commitGraph "$S" \
    core.preloadIndex "$S+work" gc.writeCommitGraph "/mnt$S/work" > "$T/$CASE/setup.out"
  echo "warning: conveyor-term was not installed because tmux does not support -D; fix: install tmux 3.2 or newer" >> "$T/$CASE/setup.out"
  out=$(HOME=$S _pa_step_meta setup "$T/$CASE/setup.out") || fail "the lines of setup could not be read"
  jq -e --arg d "$S" '[.todo[] | [.kind, .issue, .fix]] == [
    ["warning", "git could not write core.preloadIndex in the local config of \($d)+work", ""],
    ["warning", "git could not write gc.writeCommitGraph in the local config of /mnt\($d)/work", ""]]' \
    <<<"$out" >/dev/null || fail "setup's own warnings are missing or wrong: $out"
}

# Bugs caught: after a key file that is not there, Try again ran the first answers again, so the job could never end; and
# a retry wrote its new answers while a worker of the machine ran. The job file must stay as it is while a worker holds
# project-add.lock, as the worker reads its answers from it. A real worker, as only its log shows which steps ran twice.
t_projectaddretryanswers() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST ans=$T/$CASE/answers.json new=$T/$CASE/new.json id before err held
  pa_fresh_sample "$CASE"
  if [ -e "$PA_HOST" ]; then
    jq 'del(.claudeProxy)' "$PA_HOST" > "$PA_HOST.tmp" && mv "$PA_HOST.tmp" "$PA_HOST" || fail "could not drop the route"
  fi
  pa_answers_github "$ans"
  jq --arg f "$T/$CASE/no-such-key" '.setupArgs += ["--claude-key", $f]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans" \
    || fail "could not prepare answers"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project add "$S" --answers "$ans") || fail "project add failed to start"
  pa_wait_terminal "$id"
  jq -e '.state == "failed" and any(.steps[]; .name == "setup" and .state == "failed" and (.reason | contains("no-such-key")))' \
    <<<"$PA_ST" >/dev/null || fail "setup did not name the missing key file: $PA_ST"

  jq -n --slurpfile a "$ans" '{name: "renamed", setupArgs: ($a[0].setupArgs[:-1] + ["None"])}' > "$new" || fail "could not write new answers"
  before=$(<"$PA_JOBS/$id.job.json")
  exec {held}>>"$PA_MACH/project-add.lock" && flock -n "$held" || fail "could not hold the worker's lock"
  ! err=$(PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" --answers "$new" 2>&1) && [[ $err == *"already running"* ]] \
    || fail "retry was not refused while a worker ran: $err"
  exec {held}>&-
  # Bug caught: the step check was done, so a new name that is taken went to setup, which wrote the pack and then failed.
  jq --arg m "$T/$CASE/other" '.records += [{repo: "taken", main: $m}]' "$PA_HOST" > "$PA_HOST.tmp" && mv "$PA_HOST.tmp" "$PA_HOST" || fail "could not take the name"
  jq '.name = "taken"' "$new" > "$new.taken" || fail "could not write the taken name"
  ! err=$(PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" --answers "$new.taken" 2>&1) && [[ $err == *"record name 'taken' is already taken"* ]] \
    || fail "retry took a name that is on the Board: $err"
  [ "$(<"$PA_JOBS/$id.job.json")" = "$before" ] && [ ! -e "$S/.conveyor/project.json" ] || fail "a refused retry changed the job or the project"

  [ "$(PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" --answers "$new")" = "$id" ] || fail "retry with new answers did not keep the job"
  pa_wait_terminal "$id"
  jq -e '.state == "done" and .name == "renamed"' <<<"$PA_ST" >/dev/null || fail "the job did not end with the new answers: $PA_ST"
  jq -e --arg m "$S" '.claudeProxy.kind == "subscription" and any(.records[]; .main == $m and .repo == "renamed")' "$PA_HOST" >/dev/null \
    || fail "the new answers are not in the host file: $(cat "$PA_HOST")"
  [ "$(jq -r .owner.name "$S/.conveyor/project.json")" = Dana ] || fail "the typed owner name is not in the pack"
  [ "$(grep -cx '=== setup ===' "$PA_JOBS/$id.log")" = 2 ] \
    && [ -z "$(grep -x '=== .* ===' "$PA_JOBS/$id.log" | grep -vx '=== setup ===' | sort | uniq -d)" ] \
    || fail "a step that was done ran again: $(grep -x '=== .* ===' "$PA_JOBS/$id.log")"
}

# Bugs caught: with the Git host gone, the answers of a job could not be read after its clone; and an owner name that
# starts with -- was read as an option of setup.
t_projectinspectjob() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST id=20260101T000000Z-1-1 out
  pa_fresh_sample "$CASE"
  mkdir -p "$PA_JOBS" || fail "could not make the job folder"
  jq -n --arg d "$S" '{kind: "url", name: "demo", source: "ssh://git@127.0.0.1:1/gone.git", targetDir: $d,
    setupArgs: ["--owner", "--team", "--claude-key", "/gone", "--pin", "--no-tests", "--product", "a/", "--product", "b/"]}' > "$PA_JOBS/$id.job.json" \
    && jq -n '{state: "failed", steps: [{name: "check", state: "done"}, {name: "clone", state: "done"}, {name: "setup", state: "failed"}]}' > "$PA_JOBS/$id.state.json" \
    || fail "could not write the job"
  out=$(PATH="$PA_BIN:$PATH" bash "$X" project inspect --job "$id" --json) || fail "the job's questions could not be read without its Git host"
  jq -e '.answers == {"--owner": ["--team"], "--claude-key": ["/gone"], "--pin": [], "--no-tests": [], "--product": ["a/", "b/"]}
    and any(.questions[]; .flag == "--owner")' <<<"$out" >/dev/null || fail "wrong answers of the job: $out"
}

# Bugs caught: a new project whose name was taken at the first check needed a new job; and only the browser tab that
# started a job had its questions and answers.
t_projectcreaterename() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST ans=$T/$CASE/answers.json id out dst=$T/$CASE/folder repos
  pa_fresh_sample "$CASE"
  repos=$XDG_DATA_HOME/conveyor/repos
  mkdir -p "${PA_HOST%/*}" && { [ -e "$PA_HOST" ] || echo '{}' > "$PA_HOST"; } \
    && jq --arg m "$T/$CASE/other" '.records = [{repo: "taken", main: $m}]' "$PA_HOST" > "$PA_HOST.tmp" && mv "$PA_HOST.tmp" "$PA_HOST" \
    || fail "could not take the name"
  jq -n '{setupArgs: ["--owner", "Dana", "--fast-lane", "no", "--research-lane", "no"]}' > "$ans" || fail "could not write answers"
  id=$(PATH="$PA_BIN:$PATH" bash "$X" project create --name taken --folder "$dst" --starter empty --home local --answers "$ans") || fail "project create failed"
  pa_wait_terminal "$id"
  jq -e '.steps[0] | .name == "check" and .state == "failed" and (.reason | startswith("record name '\''taken'\'' is already taken in "))' <<<"$PA_ST" >/dev/null \
    || fail "check did not refuse the name: $PA_ST"
  out=$(PATH="$PA_BIN:$PATH" bash "$X" project inspect --job "$id" --json) || fail "the job's questions could not be read"
  jq -e --arg d "$dst" '.kind == "create" and .name == "taken" and .targetDir == $d and .answers["--owner"] == ["Dana"]
    and any(.questions[]; .flag == "--owner")' <<<"$out" >/dev/null || fail "wrong answers of the job: $out"

  jq '.name = "free"' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans" || fail "could not change the name"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" --answers "$ans" >/dev/null || fail "retry with a new name failed to start"
  pa_wait_terminal "$id"
  jq -e --arg s "$repos/free.git" '.state == "done" and .name == "free" and .source == $s' <<<"$PA_ST" >/dev/null || fail "the job did not end with the new name: $PA_ST"
  [ -d "$repos/free.git" ] && [ ! -e "$repos/taken.git" ] && [ "$(git -C "$dst" remote get-url origin)" = "$repos/free.git" ] \
    && jq -e --arg m "$dst" 'any(.records[]; .repo == "free" and .main == $m)' "$PA_HOST" >/dev/null || fail "the new name is not in use: $(cat "$PA_HOST")"
}

# Bug caught: with no systemd --user and conveyor-term live in the foreground, doctor calls the service running, and the
# job dropped setup's warnings that it was not installed and how to run it.
t_projectaddtodoterm() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC
  local -x CONVEYOR_HOST_OS=Linux # on a Mac, setup does not look for systemd
  pa_after_setup "$CASE"
  pa_run_step setup
  [ "$PA_STEP_RC" = 0 ] || fail "setup failed (rc=$PA_STEP_RC): $PA_ST"
  pa_run_step doctor
  [ "$PA_STEP_RC" = 0 ] && grep -q '^ok: the conveyor-term service (socket ' "$PA_JOBS/$PA_JOB_ID.log" \
    || fail "doctor did not find conveyor-term live (rc=$PA_STEP_RC): $PA_ST"
  jq -e '[.steps[].todo[]? | select(.kind == "warning") | .issue]
    | any(startswith("conveyor-term was not installed because systemd --user is not available"))
      and any(startswith("run conveyor-term in the foreground instead: bash "))' <<<"$PA_ST" >/dev/null \
    || fail "setup's warnings of conveyor-term are not kept: $PA_ST"
}
