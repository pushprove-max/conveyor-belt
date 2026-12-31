#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project add|retry` on a machine whose service or Board runs an older Conveyor commit than the
# new project's. The checks of an installed older service are t_projectaddoldmachine (projectadd.test.sh).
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
