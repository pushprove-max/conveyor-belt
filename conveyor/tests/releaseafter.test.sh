#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the pack's release.after command (lib/relafter.sh), which `conveyor.sh release` runs once, after it has
# pushed main and the tag of a release whose suite passed. Their fixture is aftersetup, below (releaseboard.test.sh's
# runsetup). A pack with no release.after releases as before: release.test.sh's t_cutpass.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# aftersetup <suite> <exit of the command>: runsetup (gh keeps each conveyor/release-suite status it is sent), with the pack's release.after set to $STUB/after-cmd. The command notes, a line a run in $STUB/after-calls: its folder, the four facts it
# is given, the commit origin's tag v<version> is on as it runs (empty before the push) and origin's main as it runs
# (main before the release, when only the tag was pushed). It notes the run record's
# main in $STUB/after-main, commits a record on main and pushes it, as a project's deploy record would, prints two
# lines and a blank one, and exits <exit>. Its last nonblank line is `recorded <commit> $AFTERPAD`, over 300
# characters. Bug: the release's last line and the run's reason kept only the first 300 characters of that line
# (`cut -c1-300`), and the guide says they show the command's whole last line.
aftersetup() {
  AFTERPAD=$(printf '%0300d' 0)
  runsetup "$1"
  printf '%s\n' "printf '%s\n' \"\$(pwd -P) \$CONVEYOR_RELEASE_VERSION \$CONVEYOR_RELEASE_COMMIT \$CONVEYOR_RELEASE_SUITE \$CONVEYOR_RELEASE_TESTED \$(git -C $(printf %q "$T/$CASE/origin") rev-parse -q --verify \"refs/tags/v\$CONVEYOR_RELEASE_VERSION^{commit}\") \$(git -C $(printf %q "$T/$CASE/origin") rev-parse -q --verify refs/heads/main)\" >> \"\$STUB/after-calls\"" \
    "jq -r .main $(printf %q "$RUN") > \"\$STUB/after-main\"" \
    "git commit -q --allow-empty -m 'the deploy record' && git push -q origin main" \
    'echo "some output"' "echo \"recorded \$CONVEYOR_RELEASE_COMMIT $AFTERPAD\"" 'echo' "exit $2" > "$STUB/after-cmd"
  tune '.release.after = ". \"$STUB/after-cmd\""' || fail "the fixture could not be made"
}
# plainsetup <path>...: after cutsetup, a commit on main that untracks <path> (git rm -r), pushed; O is that commit.
plainsetup() {
  git -C "$R" rm -rq -- "$@" && git -C "$R" commit -qm "untrack $*" && git -C "$R" push -q origin main || fail "the fixture could not be made"
  O=$(git -C "$R" rev-parse HEAD)
}
# Bug (issue 1943): a project that is not a Claude Code plugin (no .claude-plugin/) could not release: release refused
# it at the marketplace check, so nothing was tagged and its release.after (its deploy) never ran. It tags the commit
# released (no version or marketplace file to write, so no release commit), pushes, and runs release.after once.
t_relafterplain() {
  local O RUN t out; aftersetup true 0; plainsetup .claude-plugin
  out=$(loop release 1.1.0 2>&1) || fail "release refused a project with no .claude-plugin/ (release 1.1.0): $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') && [ "$t" = "$O" ] && [ "$(git -C "$T/$CASE/origin" rev-parse 'main^')" = "$O" ] \
    || fail "origin's tag v1.1.0 ($t) or main under the deploy record is not the commit released, $O (release 1.1.0): $(git -C "$T/$CASE/origin" log --oneline -3 main) $out"
  [ ! -e "$R/.claude-plugin" ] || fail "the release wrote .claude-plugin/ in a project that is not a plugin (release 1.1.0): $(ls -A "$R/.claude-plugin")"
  [ "$(cat "$STUB/after-calls" 2>/dev/null)" = "$(cd "$R" && pwd -P) 1.1.0 $O success $O $O $O" ] \
    || fail "release.after did not run once after the push, told the tagged commit $O and the suite's success (release 1.1.0): $(cat "$STUB/after-calls" 2>&1); $out"
  grep -q '^release create v1.1.0 ' "$STUB/gh-calls" || fail "no GitHub release was made (release 1.1.0): $(cat "$STUB/gh-calls" 2>&1); $out"
}
# Bug (issue 1943): a project that tracks one of the plugin's two files is half a plugin; released as a project that
# is not one, its plugin.json version or marketplace pin goes stale. Refused, naming the file it does not track, each
# way round, and release.after does not run.
t_relafterhalf() {
  local O RUN; aftersetup true 0; plainsetup .claude-plugin/marketplace.json
  cutrefused 1.1.0 'tracks \.claude-plugin/plugin\.json but not \.claude-plugin/marketplace\.json'
  git -C "$R" checkout -q HEAD^ -- .claude-plugin/marketplace.json || fail "the fixture could not be made"; plainsetup .claude-plugin/plugin.json
  cutrefused 1.1.0 'tracks \.claude-plugin/marketplace\.json but not \.claude-plugin/plugin\.json'
  [ ! -e "$STUB/after-calls" ] || fail "release.after ran for a refused release (release 1.1.0): $(cat "$STUB/after-calls")"
}

# Bug: a release that passes runs no command after it, so a project cannot record the released commit for its deploy
# gate (it stays not deployable); or the command runs before the push (the tag is not on origin yet), runs twice, is not
# told the commit, or its last line is not in the release's last line. Bug: the command's own push onto main makes
# the run's record name a main that moved under the release made (the record's main, which the Board compares with
# main's head), so the record must name none while it runs.
t_relafterpass() {
  local O RUN t m out; aftersetup true 0
  out=$(loop release 1.1.0 2>&1) || fail "the release with release.after was refused: $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') || fail "origin has no tag v1.1.0: $out"
  # m: the main the release pushed, under the command's deploy record; the command must have seen it on origin, and
  # not $O, the main before the release, which it sees when only the tag was pushed before it ran.
  m=$(git -C "$T/$CASE/origin" rev-parse 'main^') && git -C "$T/$CASE/origin" merge-base --is-ancestor "$t" "$m" && [ "$m" != "$O" ] \
    || fail "origin's main under the deploy record ($m) does not hold the tagged commit $t (release 1.1.0): $out"
  [ "$(cat "$STUB/after-calls" 2>/dev/null)" = "$(cd "$R" && pwd -P) 1.1.0 $t success $O $t $m" ] \
    || fail "release.after did not run once in the main checkout, after the push of the tag and of main, told the tagged commit $t, the suite's success and the tested commit $O (release 1.1.0): $(cat "$STUB/after-calls" 2>&1); $out"
  [ "$(cat "$STUB/after-main")" = null ] || fail "the run's record named main $(cat "$STUB/after-main") while release.after ran (release 1.1.0)"
  [ "$(tail -n 1 <<<"$out")" = "conveyor: release: v1.1.0 is released at ${t:0:12}; release.after: recorded $t $AFTERPAD" ] \
    || fail "the release's last line does not end with release.after's last line (release 1.1.0): $out"
  # Bug: the Foreman's report of the release (suiteline(), from the record's reasons) leaves out release.after's line.
  jq -e --arg r "release.after: recorded $t $AFTERPAD" '.reasons | index($r)' "$RUN" > /dev/null \
    || fail "the run's record has no reason with release.after's last line, for the Foreman's report (release 1.1.0): $(cat "$RUN")"
  [ "$(git -C "$T/$CASE/origin" log -1 --format=%s main)" = 'the deploy record' ] && grep -q '^release create v1.1.0 ' "$STUB/gh-calls" \
    && jq -e '.state == "released"' "$RUN" > /dev/null \
    || fail "the command's push, the GitHub release or the released record is missing (release 1.1.0): $(cat "$RUN"); $out"
}
# Bug: a release that fails runs the command, so a project records a commit that was never released. Then, the suite
# passing, a command that fails undoes the release, or the release's last line does not say it failed.
t_relafterfail() {
  local O RUN t out; aftersetup false 3
  cutrefused 1.1.0 'the whole suite did not pass'
  [ ! -e "$STUB/after-calls" ] || fail "release.after ran for a refused release (release 1.1.0): $(cat "$STUB/after-calls")"
  echo true > "$STUB/full-cmd" || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1) || fail "a release whose release.after failed did not end as released: $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') && grep -q '^release create v1.1.0 ' "$STUB/gh-calls" \
    || fail "a failing release.after undid the tag or the GitHub release (release 1.1.0): $out"
  [ "$(wc -l < "$STUB/after-calls")" = 1 ] || fail "release.after did not run once (release 1.1.0): $(cat "$STUB/after-calls")"
  [ "$(tail -n 1 <<<"$out")" = "conveyor: release: v1.1.0 is released at ${t:0:12}; release.after failed (exit 3; the release stays made): recorded $t $AFTERPAD" ] \
    || fail "the release's last line does not say release.after failed, with its last line (release 1.1.0): $out"
  # Bug: the Foreman's report of the release says it went out and leaves out that release.after failed.
  jq -e --arg r "release.after failed (exit 3; the release stays made): recorded $t $AFTERPAD" '.reasons | index($r)' "$RUN" > /dev/null \
    || fail "the run's record has no reason that release.after failed, for the Foreman's report (release 1.1.0): $(cat "$RUN")"
}
# Bug: a release over a failed suite (--anyway) runs the command, which tells it the suite passed, so a project's deploy
# gate takes a red commit as tested. It runs none, and the release's last line says why.
t_relafteranyway() {
  local O RUN t out; aftersetup false 0
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep did not fail on the red suite: $out"
  out=$(loop release 1.1.0 --anyway --by 'the owner' 2>&1) && t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') \
    || fail "release --anyway was not released: $out"
  [ ! -e "$STUB/after-calls" ] || fail "release.after ran for a release over a failed suite (release 1.1.0 --anyway): $(cat "$STUB/after-calls")"
  [ "$(tail -n 1 <<<"$out")" = "conveyor: release: v1.1.0 is released at ${t:0:12}, over a failed suite by the owner; release.after is not run: the release went out over a failed suite" ] \
    || fail "the release's last line does not say release.after is not run (release 1.1.0 --anyway): $out"
  jq -e '.reasons | index("release.after is not run: the release went out over a failed suite")' "$RUN" > /dev/null \
    || fail "the run's record has no reason that release.after is not run, for the Foreman's report (release 1.1.0 --anyway): $(cat "$RUN")"
}
