#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for when the `commit` step of `conveyor.sh project add` pushes the pack's commit and when it says why it does
# not. A refused push and its retry are in projectadd.test.sh.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"

# Run the commit step on the saved post-setup project; its last line must have each <text>.
papush_done() { # <text>...
  local x line
  pa_run_step commit
  line=$(jq -r '.steps[] | select(.name == "commit" and .state == "done") | .lastLine' <<<"$PA_ST")
  [ "$PA_STEP_RC" = 0 ] && [ -n "$line" ] || fail "commit step did not finish (rc=$PA_STEP_RC): $PA_ST"
  for x in "$@"; do [[ $line == *"$x"* ]] || fail "commit step's last line has no '$x': $line"; done
  git -C "$S" cat-file -e HEAD:.conveyor/project.json || fail "the pack is not committed"
}

# Bug caught: the job's push took the user's own unpushed commit along. The tracking branch says that the remote has
# that commit, so a check that does not ask the remote pushes it too.
t_projectaddpushwaits() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC bare=$T/$CASE/origin.git old mine saved
  pa_after_setup "$CASE"
  old=$(git -C "$bare" rev-parse trunk)
  # The project as if the user had made this commit before the job read it.
  git -C "$S" commit -q --allow-empty -m "my own work" && mine=$(git -C "$S" rev-parse HEAD) \
    && git -C "$S" update-ref refs/remotes/origin/trunk "$mine" || fail "could not make the user's commit"
  saved=$PA_JOBS/$PA_JOB_ID.reviewed-state.json
  jq -c --arg c "$mine" '.commit = $c' "$saved" > "$saved.tmp" && mv "$saved.tmp" "$saved" || fail "could not update the reviewed state"
  papush_done "not pushed" "$(git -C "$S" log -1 --format='%h %s' "$mine")"
  jq -e '.steps[] | select(.name == "commit") | .lastLine | contains("the Conveyor pack") | not' <<<"$PA_ST" >/dev/null \
    || fail "the pack's own commit is listed as another commit: $PA_ST"
  [ "$(git -C "$bare" rev-parse trunk)" = "$old" ] || fail "the job pushed the user's commit"
}

# Bug caught: a teammate's force push moved the branch back after the job had compared it, and the job's push then took
# the removed commit along with the pack. The stand-in git moves the branch right after the job's first question to the
# remote, the one the comparison uses.
t_projectaddpushrace() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC bare=$T/$CASE/origin.git old gone moved=$T/$CASE/moved
  pa_after_setup "$CASE"
  gone=$(git -C "$bare" rev-parse trunk)
  old=$(git -C "$bare" commit-tree -m "before the removed commit" "trunk^{tree}") || fail "could not make the older commit"
  # The checkout and the remote both have <gone>, and <old> is a parent of it, so a push after the move adds commits only.
  gone=$(git -C "$bare" commit-tree -p "$old" -p "$gone" -m "removed by a teammate" "trunk^{tree}") \
    && git -C "$bare" update-ref refs/heads/trunk "$gone" && git -C "$S" fetch -q "$bare" trunk && git -C "$S" reset -q "$gone" \
    || fail "could not add the commit"
  jq -c --arg c "$gone" '.commit = $c' "$PA_JOBS/$PA_JOB_ID.reviewed-state.json" > "$T/$CASE/reviewed" \
    && mv "$T/$CASE/reviewed" "$PA_JOBS/$PA_JOB_ID.reviewed-state.json" || fail "could not update the reviewed state"
  mv "$PA_BIN/git" "$PA_BIN/git-before-race" || fail "could not wrap git"
  cat > "$PA_BIN/git" <<EOF
#!/usr/bin/env bash
"$PA_BIN/git-before-race" "\$@"; rc=\$?
if [[ " \$* " == *" ls-remote --exit-code "* ]] && [ ! -e "$moved" ]; then
  : > "$moved"; $(command -v git) -C "$bare" update-ref refs/heads/trunk "$old" || exit 1
fi
exit "\$rc"
EOF
  chmod +x "$PA_BIN/git" || fail "could not wrap git"
  pa_run_step commit
  [ -e "$moved" ] && [ "$(git -C "$bare" rev-parse trunk)" = "$old" ] || fail "the job pushed the removed commit: $PA_ST"
  [ "$PA_STEP_RC" != 0 ] && jq -e 'any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains("could not push the pack") and contains("rejected")))' \
    <<<"$PA_ST" >/dev/null || fail "the refused push is not the reason (rc=$PA_STEP_RC): $PA_ST"
  papush_done "not pushed" "removed by a teammate"
}

# Bug caught: a lease lets git replace a branch, so the job's push could drop a commit that only the remote has.
t_projectaddpushbehind() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC bare=$T/$CASE/origin.git tip
  pa_after_setup "$CASE"
  tip=$(git -C "$bare" commit-tree -p trunk -m "newer on the remote" "trunk^{tree}") \
    && git -C "$bare" update-ref refs/heads/trunk "$tip" || fail "could not move the remote's branch on"
  pa_run_step commit
  [ "$PA_STEP_RC" != 0 ] && jq -e 'any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains("could not push the pack") and contains("rejected")))' \
    <<<"$PA_ST" >/dev/null || fail "the refused push is not the reason (rc=$PA_STEP_RC): $PA_ST"
  [ "$(git -C "$bare" rev-parse trunk)" = "$tip" ] || fail "the job changed the remote's branch"
}

# Bug caught: a project with no remote failed its commit step at the push.
t_projectaddpushnoremote() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC
  pa_after_setup "$CASE"
  git -C "$S" remote remove origin || fail "could not remove the remote"
  papush_done "not pushed" "no remote origin"
}

# Bug caught: the comparison read only the fetch URL, so the push sent the project's whole history to a separate push URL.
t_projectaddpushurl() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC other=$T/$CASE/other.git old
  pa_after_setup "$CASE"
  old=$(git -C "$S" log -1 --format='%h %s')
  git init -q --bare -b trunk "$other" && git -C "$S" config remote.origin.pushurl "$other" || fail "could not set push URL"
  papush_done "not pushed" "$old"
  [ -z "$(git -C "$other" for-each-ref)" ] || fail "the job pushed other commits to the push URL"
}

# Bug caught: the step named five of the user's waiting commits and only counted the rest. The long subject catches a
# second one: a line longer than one program argument may be could not be saved in the job's state. The test runs' jq
# builtin (tools/sh-accel/) has no such limit, so the case turns it off.
t_projectaddpushnamesall() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC i saved names=()
  pa_after_setup "$CASE"
  for i in 1 2 3 4 5 6; do
    { printf 'my work %s' "$i"; [ "$i" != 3 ] || printf ' %0140000d' 0; } > "$T/$CASE/message"
    git -C "$S" commit -q --allow-empty -F "$T/$CASE/message" || fail "could not make commit $i"
    names+=("$(git -C "$S" rev-parse --short HEAD) my work $i")
  done
  saved=$PA_JOBS/$PA_JOB_ID.reviewed-state.json
  jq -c --arg c "$(git -C "$S" rev-parse HEAD)" '.commit = $c' "$saved" > "$saved.tmp" && mv "$saved.tmp" "$saved" \
    || fail "could not update the reviewed state"
  # In a subshell, so that the next case in this process has the builtin.
  (
    enable -n jq 2>/dev/null || :
    [ "$(type -t jq)" = file ] || fail "jq is no file"
    papush_done "not pushed" "${names[@]}"
  ) || exit 1
}

# Bug caught: the comparison read a relative push URL as the name of another remote, which has the user's commits, so the
# push sent them to the empty repository at that path.
t_projectaddpushurlname() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC old
  pa_after_setup "$CASE"
  old=$(git -C "$S" log -1 --format='%h %s')
  git init -q --bare -b trunk "$S/backup.git" && echo /backup.git >> "$S/.git/info/exclude" \
    && git -C "$S" config remote.origin.pushurl backup.git \
    && git -C "$S" config remote.backup.git.url "$T/$CASE/origin.git" || fail "could not set the push URL and the remote"
  papush_done "not pushed" "$old"
  [ -z "$(git -C "$S/backup.git" for-each-ref)" ] || fail "the job pushed the user's commits to the push URL backup.git"
}

# Bug caught: with two push URLs, one that has the pack and one that refused it, a push that expected the pack at both
# made each retry fail.
t_projectaddpushtwourls() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC bare=$T/$CASE/origin.git other=$T/$CASE/other.git
  pa_after_setup "$CASE"
  git clone -q --bare "$bare" "$other" && git -C "$S" config remote.origin.pushurl "$bare" \
    && git -C "$S" config --add remote.origin.pushurl "$other" || fail "could not set the push URLs"
  mkdir -p "$other/hooks" && printf '#!/bin/sh\nexit 1\n' > "$other/hooks/pre-receive" \
    && chmod +x "$other/hooks/pre-receive" || fail "could not install the refusing hook"
  pa_run_step commit
  [ "$PA_STEP_RC" != 0 ] && [ "$(git -C "$bare" rev-parse trunk)" = "$(git -C "$S" rev-parse HEAD)" ] \
    || fail "expected one refused and one good push (rc=$PA_STEP_RC): $PA_ST"
  rm "$other/hooks/pre-receive"
  papush_done "pushed the pack to trunk"
  [ "$(git -C "$other" rev-parse trunk)" = "$(git -C "$S" rev-parse HEAD)" ] || fail "the second push URL has no pack"
}

# Saved post-setup project whose commands the user did not approve.
papush_unapproved() {
  local job
  pa_after_setup "$CASE"
  job=$PA_JOBS/$PA_JOB_ID.job.json
  jq -c '.reviewed.commands = false' "$job" > "$job.tmp" && mv "$job.tmp" "$job" || fail "could not update the job"
}

# Run the commit step, which must fail with <text> in its reason and keep the pack's commit off the remote.
papush_refused() { # <text>
  local old
  old=$(git -C "$T/$CASE/origin.git" rev-parse trunk)
  pa_run_step commit
  [ "$PA_STEP_RC" != 0 ] && jq -e --arg x "$1" 'any(.steps[]; .name == "commit" and .state == "failed" and (.reason | contains($x) and contains("Push trunk")))' \
    <<<"$PA_ST" >/dev/null || fail "the step did not fail with '$1' (rc=$PA_STEP_RC): $PA_ST"
  git -C "$S" cat-file -e HEAD:.conveyor/project.json || fail "the pack is not committed"
  [ "$(git -C "$T/$CASE/origin.git" rev-parse trunk)" = "$old" ] || fail "the job pushed"
}

# Bug caught: the project's remote was a folder on this machine that the project supplies, and the job's push ran the
# pre-receive hook there. After the user's own push, a retry finishes.
t_projectaddpushlocalhook() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC ran=$T/$CASE/hook.ran bare=$T/$CASE/origin.git
  papush_unapproved
  mkdir -p "$bare/hooks" && printf '#!/bin/sh\ntouch %q\n' "$ran" > "$bare/hooks/pre-receive" \
    && chmod +x "$bare/hooks/pre-receive" && git -C "$S" config remote.origin.url "$bare" || fail "could not set the local remote"
  papush_refused "project commands were not approved"
  # The user's push, made with a fetch: a real push would run the hook too.
  git -C "$bare" fetch -q "$S" trunk:trunk || fail "could not put the pack on the remote"
  papush_done "pushed the pack to trunk"
  [ ! -e "$ran" ] || fail "the job ran the hook of the local remote"
}

# Bug caught: without approval the job refused each remote helper that the user installed, also to read, so the step
# could never finish.
t_projectaddpushhelper() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC bare=$T/$CASE/origin.git
  papush_unapproved
  # stub: the real helper needs an AWS account. This one connects git to the bare repository.
  cat > "$PA_BIN/git-remote-codecommit" <<EOF
#!/usr/bin/env bash
while read -r cmd; do
  case \$cmd in
    capabilities) printf 'connect\n\n' ;;
    "connect "*) echo; exec \${cmd#connect } ${bare@Q} ;;
  esac
done
EOF
  chmod +x "$PA_BIN/git-remote-codecommit" && git -C "$S" config remote.origin.url codecommit::us-east-1://repo \
    || fail "could not set the helper remote"
  papush_done "pushed the pack to trunk"
  [ "$(git -C "$bare" rev-parse trunk)" = "$(git -C "$S" rev-parse HEAD)" ] || fail "the pack is not on the remote"
}

# Bug caught: when helpers are let through, git's ext:: transport runs a command that the project's address names, if the
# user's own Git settings allow ext.
t_projectaddpushext() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC ran=$T/$CASE/ext.ran
  papush_unapproved
  git config --global protocol.ext.allow always && git -C "$S" config remote.origin.url "ext::touch $ran" \
    || fail "could not set the ext remote"
  GIT_ALLOW_PROTOCOL=ext:file pa_run_step commit
  [ "$PA_STEP_RC" != 0 ] && jq -e 'any(.steps[]; .name == "commit" and (.reason // "" | contains("transport '\''ext'\'' not allowed")))' \
    <<<"$PA_ST" >/dev/null || fail "the step did not refuse the ext remote (rc=$PA_STEP_RC): $PA_ST"
  [ ! -e "$ran" ] || fail "the job ran the command in the remote's address"
}

# Bug caught: the step said done with the pack still local, as the project has a pre-push hook that is not approved.
# After the user's own push, a retry finishes.
t_projectaddpushhook() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC ran=$T/$CASE/hook.ran
  papush_unapproved
  mkdir -p "$S/.git/hooks" && printf '#!/bin/sh\ntouch %q\n' "$ran" > "$S/.git/hooks/pre-push" \
    && chmod +x "$S/.git/hooks/pre-push" || fail "could not install the hook"
  papush_refused "pre-push hook was not run"
  git -C "$S" push -q --no-verify "$T/$CASE/origin.git" trunk || fail "could not push as the user"
  papush_done "pushed the pack to trunk"
  [ ! -e "$ran" ] || fail "the job ran the unapproved pre-push hook"
}

# Bugs caught: the wizard sends commands:false for a repository that names no commands, and the job then never pushed;
# with hooks off, asking the remote for its branch still ran the project's own core.sshCommand; and a retry took the pack
# for pushed from the tracking branch alone, when a force push had since taken it off the remote.
t_projectaddpushsshcommand() {
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC ran=$T/$CASE/ssh.ran bare=$T/$CASE/origin.git old
  papush_unapproved
  old=$(git -C "$bare" rev-parse trunk)
  # The user's own ssh is the stand-in on the PATH (pa_write_git_stub()).
  git -C "$S" config core.sshCommand "touch $ran; false" \
    && git -C "$S" config remote.origin.url "ssh://git@example.com$bare" || fail "could not set the SSH remote"
  papush_done "pushed the pack to trunk"
  [ "$(git -C "$bare" rev-parse trunk)" = "$(git -C "$S" rev-parse HEAD)" ] || fail "the pack is not on the remote"
  git -C "$bare" update-ref refs/heads/trunk "$old" || fail "could not take the pack off the remote"
  [ "$(git -C "$S" rev-parse refs/remotes/origin/trunk)" = "$(git -C "$S" rev-parse HEAD)" ] || fail "the tracking branch does not have the pack"
  papush_done "pushed the pack to trunk"
  [ "$(git -C "$bare" rev-parse trunk)" = "$(git -C "$S" rev-parse HEAD)" ] || fail "the retry did not see that the pack is missing"
  [ ! -e "$ran" ] || fail "the job ran the unapproved core.sshCommand"
  ! compgen -G "$S/.git/conveyor-push.*" >/dev/null || fail "the job left its Git folder behind"
}
