#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the pack's release.versionCommand (relversion(), lib/relversion.sh), which `conveyor.sh release` runs
# in its commit step to set the version in a project's own files (#3121). Its fixture is release.sh's cutsetup.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# rvnoplugin: cutsetup's main with the plugin's two files removed, pushed: a project that is not a Claude Code plugin.
# O is its head.
rvnoplugin() {
  git -C "$R" rm -rq .claude-plugin && git -C "$R" commit -qm 'chore: not a plugin' && git -C "$R" push -q origin main \
    || fail "the fixture could not be made"
  O=$(git -C "$R" rev-parse HEAD)
}

# An untracked manifest must not hide the warning, and cached main must not keep it after a pack edit.
t_relversionsnap() {
  cutsetup true
  loop snapshot --fresh | jq -e '.release.versionCommandMissing == false' >/dev/null || fail "snapshot warned for a plugin"
  git -C "$R" rm -q --cached .claude-plugin/marketplace.json && git -C "$R" commit -qm 'stop tracking the marketplace' \
    || fail "could not untrack the marketplace"
  loop snapshot --fresh | jq -e '.release.versionCommandMissing == true' >/dev/null || fail "snapshot missed the untracked marketplace"
  tune '.release.versionCommand = "true"'
  loop snapshot --fresh | jq -e '.release.versionCommandMissing == false' >/dev/null || fail "snapshot kept the warning after a pack edit"
}

# Only the suite itself can show that the warning reached the log before the suite started.
t_relprepwarn() {
  local out
  cutsetup 'grep -qF release.versionCommand "$STUB/../cards/release/run.log"'
  rvnoplugin
  out=$(loop release-prep 1.1.0) || fail "prep failed or the suite did not see the warning: $out"
  [[ $out == *release.versionCommand*'the suite runs on'* ]] || fail "prep did not warn up front on stdout: $out"
}

# Prep must not warn when release updates the plugin manifests or runs the project's command.
t_relprepplugin() {
  local out; cutsetup true
  out=$(loop release-prep 1.1.0) || fail "prep failed for a plugin: $out"
  [[ $out != *release.versionCommand* ]] || fail "prep warned for a plugin: $out"
}
t_relprepcmd() {
  local out; cutsetup true; rvnoplugin; tune '.release.versionCommand = "true"'
  out=$(loop release-prep 1.1.0) || fail "prep failed with a version command: $out"
  [[ $out != *release.versionCommand* ]] || fail "prep warned with a version command: $out"
}

# Bug (#3121): a release of a project that is not a plugin tagged and pushed the version while the project's own
# version file still named the version before it. With release.versionCommand set, the file the command writes is in
# the release commit with the version, and the tag is on that commit. Bug (#3126): the pack sets no test.checkCommand,
# so the file went out with no check and no word of it; the release says it is released unchecked.
t_relvernoplugin() {
  local out t; cutsetup true; rvnoplugin; tune '.release.versionCommand = "printf \"%s\\n\" {version} > VERSION"'
  out=$(loop release 1.1.0 2>&1) && t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "release 1.1.0 failed: $out"
  grep -qxF 'conveyor: the pack has no test.checkCommand: the files release.versionCommand changed are released unchecked' <<<"$out" \
    || fail "the release did not say that the command's files are released unchecked: $out"
  [ "$(git -C "$T/$CASE/origin" show "$t:VERSION" 2>&1)" = 1.1.0 ] && [ "$(git -C "$T/$CASE/origin" rev-parse "$t^")" = "$O" ] \
    && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$t" ] \
    || fail "the tag v1.1.0 is not on one release commit on $O holding VERSION with 1.1.0: $(git -C "$T/$CASE/origin" log --stat --oneline -2 "$t" 2>&1) $out"
}

# Bug (#3121): a failing release.versionCommand must stop the release before the commit and the tag, name the command,
# and leave none of its changes (a tracked file changed, a new file) in the checkout.
t_relverfail() {
  local out was; cutsetup true 'old text'; tune '.release.versionCommand = "echo {version} > old.txt; touch NEWFILE; echo VERCMD-SAID; exit 1"'
  was=$(git -C "$R" status --porcelain --untracked-files=all)
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 was not stopped by the failing command: $out"
  grep -qF 'release.versionCommand (echo 1.1.0 > old.txt; touch NEWFILE; echo VERCMD-SAID; exit 1) exited 1: VERCMD-SAID' <<<"$out" \
    || fail "the reason does not name the command and its output: $out"
  [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] && [ -z "$(git -C "$R" tag -l v1.1.0)" ] && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] \
    || fail "the failed release committed or tagged: $(git -C "$R" log --oneline -2) $(git -C "$R" tag -l)"
  [ "$(git -C "$R" status --porcelain --untracked-files=all)" = "$was" ] && [ "$(cat "$R/old.txt")" = 'old text' ] \
    || fail "the command's changes stayed in the checkout: $(git -C "$R" status --porcelain --untracked-files=all)"
}

# Bug: a command that wrote VERSION and then ignored the TERM at the time limit kept running, as the limit had no kill
# deadline, and the release waited on it with VERSION in the checkout. A KILL follows the TERM, so the release stops
# well before the command's 50-second sleep ends, names the limit, and puts the checkout back. The limit is 1 second
# here (CONVEYOR_TEST_RELVSEC), so the case does not wait the real 120.
t_relverhang() {
  local out was t0; cutsetup true; rvnoplugin; tune '.release.versionCommand = "echo {version} > VERSION; trap \"\" TERM; sleep 50"' # sleep: the command must still be running at the limit
  was=$(git -C "$R" status --porcelain --untracked-files=all); t0=$EPOCHSECONDS
  out=$(CONVEYOR_TEST_RELVSEC=1 loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 was not stopped by the time limit: $out"
  [ $((EPOCHSECONDS - t0)) -lt 40 ] || fail "the release waited $((EPOCHSECONDS - t0)) seconds on a command that ignores TERM: $out"
  grep -qF 'ran over 1 seconds' <<<"$out" || fail "the reason does not name the time limit: $out"
  [ ! -e "$R/VERSION" ] && [ "$(git -C "$R" status --porcelain --untracked-files=all)" = "$was" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] \
    && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] || fail "VERSION stayed, or the release committed or tagged: $(git -C "$R" status --porcelain --untracked-files=all) $out"
}

# Bug (#3121): with no release.versionCommand, a release of a project that is not a plugin said nothing of the version
# files it left as they are. It says so in one line, and its tag is on the commit released, as before.
t_relverunset() {
  local out; cutsetup true; rvnoplugin
  out=$(loop release 1.1.0 2>&1) || fail "release 1.1.0 failed: $out"
  grep -qxF 'conveyor: the pack has no release.versionCommand: the release changes no version file' <<<"$out" \
    || fail "the release did not say that it changes no version file: $out"
  [ "$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}')" = "$O" ] || fail "the release made a commit with nothing to change: $out"
}

# Bug (#3121): for a plugin, the plugin's version and the command's file must be in the one release commit the tag is on.
t_relverplugin() {
  local out t; cutsetup true; tune '.release.versionCommand = "printf \"%s\\n\" {version} > VERSION"'
  out=$(loop release 1.1.0 2>&1) && t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "release 1.1.0 failed: $out"
  [ "$(git -C "$T/$CASE/origin" show "$t:VERSION" 2>&1)" = 1.1.0 ] && [ "$(git -C "$T/$CASE/origin" show "$t:.claude-plugin/plugin.json" | jq -r .version)" = 1.1.0 ] \
    && [ "$(git -C "$T/$CASE/origin" rev-parse "$t^")" = "$O" ] \
    || fail "the tagged commit does not hold both the plugin's version and VERSION on $O: $(git -C "$T/$CASE/origin" log --stat --oneline -2 "$t" 2>&1) $out"
  ! grep -q 'no release.versionCommand' <<<"$out" || fail "the release said the pack has no release.versionCommand: $out"
}

# Bug (#3121): a failed command that edited and staged app.env, a file not tracked that was in the checkout before it
# ran, had app.env taken for a file it added, and the undo deleted it. It is put back as it was, and not staged.
t_relverhad() {
  local out was; cutsetup true; tune '.release.versionCommand = "echo {version} >> app.env; git add app.env; exit 1"'
  echo 'VERSION=1.0.0' > "$R/app.env" && was=$(git -C "$R" status --porcelain --untracked-files=all) || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 was not stopped by the failing command: $out"
  [ "$(cat "$R/app.env" 2>&1)" = 'VERSION=1.0.0' ] && [ "$(git -C "$R" status --porcelain --untracked-files=all)" = "$was" ] \
    || fail "app.env was not put back as it was before the command: $(cat "$R/app.env" 2>&1) $(git -C "$R" status --porcelain --untracked-files=all) $out"
}

# Bug (#3121): in a public repository the privacy check skipped a symbolic link the command made, though Git commits
# the link's target text: a dangling link to a path with an email address was pushed. The release is refused, the
# reason names the link, and the link is gone.
t_relverlink() {
  local out AT=@; export XDG_CONFIG_HOME=$T/$CASE/config; cutsetup true; rvnoplugin
  tune --arg c "ln -s 'someone${AT}gmail.com/v{version}' LINK" '.release.versionCommand = $c'; echo PUBLIC > "$STUB/visibility"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 was not stopped by the link's target: $out"
  grep -qF "the privacy check finds something in the files release.versionCommand changed: LINK (its link's target)" <<<"$out" \
    || fail "the reason does not name the link: $out"
  [ ! -L "$R/LINK" ] && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] || fail "the link stayed, or the release was tagged: $out"
}

# Bug (#3121): a `release-run stop` while the command ran ended the release before its changes were listed or put back,
# and the next release found a changed checkout. The command here sends the stop's TERM to the run's pid itself and
# ends, so the release's trap (relsig()) runs at that point, before relversion() reads what changed.
t_relverstop() {
  local out was; cutsetup true 'old text'
  tune --arg c "echo {version} > old.txt; touch NEWFILE; kill -TERM \$(jq -r .pid '$T/$CASE/cards/release/run.json')" '.release.versionCommand = $c'
  was=$(git -C "$R" status --porcelain --untracked-files=all)
  out=$(loop release 1.1.0 2>&1); [ $? = 143 ] || fail "release 1.1.0 did not end on the stop: $out"
  [ "$(git -C "$R" status --porcelain --untracked-files=all)" = "$was" ] && [ "$(cat "$R/old.txt")" = 'old text' ] \
    && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] || fail "the command's changes stayed in the checkout after the stop: $(git -C "$R" status --porcelain --untracked-files=all) $out"
}

# Bug (#3126): a release.versionCommand that exits 0 but writes a broken file was committed, tagged and pushed with no
# check on the file. The project's checks (test.checkCommand) run on the checkout after the command and fail on it: the
# release makes no commit and no tag, names the checks, and leaves none of the command's changes.
t_relverchkfail() {
  local out was; cutsetup true; rvnoplugin
  # The check prints CHECK-SAID-BAD from two parts, so the text is in its output only, not in the command that
  # treecheck()'s failure header quotes: the reason must carry the output itself.
  tune '.release.versionCommand = "echo broken > VERSION" | .test.checkCommand = "grep -qx \"[0-9]*[.][0-9]*[.][0-9]*\" VERSION || { printf \"CHECK-%s\\n\" SAID-BAD; exit 3; }"'
  was=$(git -C "$R" status --porcelain --untracked-files=all)
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 was not stopped by the failing checks: $out"
  grep -qF "the project's checks (test.checkCommand) failed on the files release.versionCommand changed: " <<<"$out" && grep -qF CHECK-SAID-BAD <<<"$out" \
    || fail "the reason does not name the checks and their output: $out"
  [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] && [ -z "$(git -C "$R" tag -l v1.1.0)" ] && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] \
    || fail "the release committed or tagged over the failing checks: $(git -C "$R" log --oneline -2) $(git -C "$R" tag -l)"
  [ ! -e "$R/VERSION" ] && [ "$(git -C "$R" status --porcelain --untracked-files=all)" = "$was" ] \
    || fail "the command's changes stayed in the checkout: $(git -C "$R" status --porcelain --untracked-files=all)"
}

# Bug (#3126): a `release-run stop` while the project's checks ran on the command's files left them in the checkout, as
# relversion() had returned and its stop no longer put them back. The check sends the stop's TERM itself, so the trap
# (relsig()) runs while the checks run.
t_relverchkstop() {
  local out was; cutsetup true 'old text'
  tune --arg c "kill -TERM \$(jq -r .pid '$T/$CASE/cards/release/run.json')" '.release.versionCommand = "echo {version} > old.txt; touch NEWFILE" | .test.checkCommand = $c'
  was=$(git -C "$R" status --porcelain --untracked-files=all)
  out=$(loop release 1.1.0 2>&1); [ $? = 143 ] || fail "release 1.1.0 did not end on the stop: $out"
  [ "$(git -C "$R" status --porcelain --untracked-files=all)" = "$was" ] && [ "$(cat "$R/old.txt")" = 'old text' ] \
    && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] || fail "the command's changes stayed in the checkout after a stop in the checks: $(git -C "$R" status --porcelain --untracked-files=all) $out"
}

# Bug (#3126): RELVF lists every file that differs from HEAD, so for a plugin it held the plugin's two files and the
# notes, and a command that changed nothing had the checks run on the release's own edits. Here the checks always fail,
# and the release of a plugin whose command changes no file goes on with no check and no "released unchecked" line.
t_relverchknone() {
  local out; cutsetup true; tune '.release.versionCommand = "true" | .test.checkCommand = "echo CHECK-RAN; exit 1"'
  out=$(loop release 1.1.0 2>&1) || fail "release 1.1.0 was stopped though the command changed no file: $out"
  ! grep -qE 'CHECK-RAN|released unchecked' <<<"$out" || fail "the checks ran, or the release spoke of them, with no file of the command's: $out"
}

# Bug (#3126): the checks skipped a file by its name when the release also edits it, so a command that changed only the
# plugin's plugin.json after the release wrote it went out with no check. The checks always fail here: the release stops.
t_relverchkown() {
  local out; cutsetup true
  tune '.release.versionCommand = "jq \".x = 1\" .claude-plugin/plugin.json > p.new && mv p.new .claude-plugin/plugin.json" | .test.checkCommand = "exit 1"'
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 went on with no check on the plugin.json the command changed: $out"
  grep -qF "the project's checks (test.checkCommand) failed on the files release.versionCommand changed" <<<"$out" \
    && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] || fail "the release did not stop on the checks: $out"
}

# Bug (#3126): the release committed and tagged the command's file with no check run on it. With the checks on, the
# check copies VERSION out of the checkout: the copy shows that it ran, and on the file as the command left it; the
# release commit holds VERSION and the tag is on it.
t_relverchkpass() {
  local out t; cutsetup true; rvnoplugin
  tune --arg c "grep -qx 1.1.0 VERSION && cp VERSION '$T/$CASE/checked'" '.release.versionCommand = "echo {version} > VERSION" | .test.checkCommand = $c'
  out=$(loop release 1.1.0 2>&1) && t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "release 1.1.0 failed: $out"
  [ "$(cat "$T/$CASE/checked" 2>&1)" = 1.1.0 ] || fail "the checks did not run on the VERSION the command wrote: $out"
  [ "$(git -C "$T/$CASE/origin" show "$t:VERSION" 2>&1)" = 1.1.0 ] && [ "$(git -C "$T/$CASE/origin" rev-parse "$t^")" = "$O" ] \
    || fail "the tag v1.1.0 is not on one release commit on $O holding VERSION: $(git -C "$T/$CASE/origin" log --stat --oneline -2 "$t" 2>&1) $out"
}
