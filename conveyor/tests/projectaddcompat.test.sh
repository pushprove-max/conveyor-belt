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
