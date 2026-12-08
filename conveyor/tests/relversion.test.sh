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

# Bug (#3121): a release of a project that is not a plugin tagged and pushed the version while the project's own
# version file still named the version before it. With release.versionCommand set, the file the command writes is in
# the release commit with the version, and the tag is on that commit.
t_relvernoplugin() {
  local out t; cutsetup true; rvnoplugin; tune '.release.versionCommand = "printf \"%s\\n\" {version} > VERSION"'
  out=$(loop release 1.1.0 2>&1) && t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "release 1.1.0 failed: $out"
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
