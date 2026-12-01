#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: setup's question --matt-skills yes|no, asked while Matt Pocock's skills (the plugin
# mattpocock-skills@claude-plugins-official, which /conveyor-belt:plan needs) are not installed (setup(), lib/setup.sh).
# The sample project and its stubbed claude are setup.test.sh's (sample()); each case takes the plugin's record out.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/setup.sh"

# skillsmissing: the sample project, on a machine whose Claude Code has no plugin installed; X is the engine.
skillsmissing() { sample; X=$D/conveyor/conveyor.sh; rm "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" || fail "the plugin record was not taken out"; }
SKILLARGS=(--fast-lane no --research-lane no --owner octo --product src/ --test t --survey no)

# Bug: setup installed the plugin without asking, so the user could not say Not now. With it missing and no answer,
# setup stops before it writes anything and names --matt-skills; a value other than yes or no is a wrong call; no skips
# the install, and setup ends ok.
t_setupskillsask() {
  local out; skillsmissing
  out=$(cd "$S" && bash "$X" setup "${SKILLARGS[@]}" 2>&1); [ $? = 2 ] || fail "setup ${SKILLARGS[*]} with the plugin missing did not exit 2: $out"
  grep -qF -- "--matt-skills <yes or no: install Matt Pocock's skills (mattpocock-skills)? /conveyor-belt:plan needs them>" <<<"$out" \
    && [ ! -e "$S/.conveyor" ] && [ ! -e "$G/claude-installs" ] || fail "setup ${SKILLARGS[*]} with the plugin missing did not name --matt-skills alone: $out"
  out=$(cd "$S" && bash "$X" setup "${SKILLARGS[@]}" --matt-skills maybe 2>&1); [ $? = 2 ] && grep -q '^usage: ' <<<"$out" \
    || fail "setup --matt-skills maybe was not refused as a wrong call: $out"
  out=$(cd "$S" && bash "$X" setup "${SKILLARGS[@]}" --matt-skills no 2>&1) || fail "setup --matt-skills no exited non-zero: $out"
  [ -e "$S/.conveyor/project.json" ] && [ ! -e "$G/claude-installs" ] \
    && grep -qF 'conveyor: the plugin mattpocock-skills@claude-plugins-official was not installed; /conveyor-belt:plan needs it (claude plugin install mattpocock-skills@claude-plugins-official)' <<<"$out" \
    || fail "setup --matt-skills no installed the plugin or did not say it skipped it: $out $(cat "$G/claude-installs" 2>&1)"
}

# Bug: a failed install stopped setup. Yes runs claude plugin install; a failed one prints the install command and
# setup still ends ok and asks again on the next run; once installed, a rerun neither asks nor installs again.
t_setupskillsyes() {
  local out; skillsmissing
  # The stubbed claude records an install in CLAUDE_CONFIG_DIR: a read-only folder makes the install fail.
  chmod a-w "$CLAUDE_CONFIG_DIR/plugins" || fail "the plugin folder was not made read-only"
  out=$(cd "$S" && bash "$X" setup "${SKILLARGS[@]}" --matt-skills yes 2>&1) || fail "setup --matt-skills yes with a failed install exited non-zero: $out"
  grep -qF 'conveyor: the plugin mattpocock-skills@claude-plugins-official could not be installed (claude plugin install mattpocock-skills@claude-plugins-official)' <<<"$out" \
    && [ -e "$S/.conveyor/project.json" ] && [ -s "$G/claude-installs" ] || fail "setup --matt-skills yes with a failed install did not try it, say so and finish: $out"
  chmod u+w "$CLAUDE_CONFIG_DIR/plugins" && rm "$G/claude-installs" || fail "the plugin folder was not made writable"
  out=$(cd "$S" && bash "$X" setup --fast-lane no --research-lane no 2>&1); [ $? = 2 ] && grep -q -- '--matt-skills' <<<"$out" \
    || fail "setup with the pack and the plugin still missing did not ask --matt-skills: $out"
  out=$(cd "$S" && bash "$X" setup --fast-lane no --research-lane no --matt-skills yes 2>&1) || fail "setup --matt-skills yes exited non-zero: $out"
  [ "$(cat "$G/claude-installs" 2>&1)" = mattpocock-skills@claude-plugins-official ] \
    && grep -qF 'conveyor: installed the plugin mattpocock-skills@claude-plugins-official, for /conveyor-belt:plan' <<<"$out" \
    || fail "setup --matt-skills yes did not install the plugin: $out $(cat "$G/claude-installs" 2>&1)"
  out=$(cd "$S" && bash "$X" setup --fast-lane no --research-lane no 2>&1) && [ "$(wc -l < "$G/claude-installs")" = 1 ] \
    || fail "setup with the plugin installed asked for it or installed it again: $out $(cat "$G/claude-installs" 2>&1)"
}
