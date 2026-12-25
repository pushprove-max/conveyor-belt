#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# key of the kept results of a run on main (mainprobe(), probekey()) and the clean harness of the repair lane (cleanrun()).
# The main-red hold's cases of the same batch are in mainredhold.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Format 2 did not distinguish a case timeout from a failure on main.
t_h16oldtimeout() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8
    jq -cn --arg s "$(git rev-parse "refs/heads/$BRANCH")" --arg d "$(depkey; echo "format 2")" \
      "{sha: \$s, deps: \$d, hits: [], files: {\"a.test\": {ctl: [], res: {file: \"a.test\", cases: [{name: \"one\", line: \"FAIL [one]: timed out after 5s\"}]}, ok: []}}}" > "$MAINPROBE" || exit 8
    probeout() { return 0; }
    tests() { echo "fresh probe"; : > "$1.test"; }
    mainprobe c7 "[{\"file\": \"a.test\", \"case\": \"one\"}]" "[]" "[]" ""
    jq -e ".files == []" <<<"$mf"'
  [ "$RC" = 0 ] && grep -qx 'fresh probe' "$T/$CASE/run.out" || fail "reused an old timeout on main: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the key of mainprobe()'s kept results held the engine's commit (RAN), which samecode() moves on a
# plugin commit that changes no engine code, so after a documentation-only update every card ran main's tests again on
# an unchanged main. A result kept under one RAN is read under another: no run on main, the kept verdict taken.
t_h16probekey() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8; s=$(git rev-parse "refs/heads/$BRANCH"); RAN=1111111111111111111111111111111111111111
    jq -cn --arg s "$s" --arg d "$(probekey)" "{sha: \$s, deps: \$d, hits: [], files: {\"a.test\": {ctl: [], res: null, ok: []}}}" > "$MAINPROBE" || exit 8
    RAN=2222222222222222222222222222222222222222; ctl="[]"
    mainprobe c7 "[{\"file\": \"a.test\", \"case\": null}]" "[]" "[]" "" 2>&1; echo "mf $mf"'
  grep -q 'its failing cases ran on main at .* already' "$T/$CASE/run.out" && grep -qxF 'mf {"files":[]}' "$T/$CASE/run.out" \
    || fail "a result kept on main's commit under another engine commit (RAN) was not read: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: cleanrun() started the repair lane's run under env -i with no GIT_CONFIG_GLOBAL, so the run had none of
# the test git config testonce() gives a card's run (gc.auto 0, core.fsync none: testgit()), and waited on disk flushes
# and automatic gc. The run's own git reads that config; the file is gone once the run ends.
t_h16cleangit() {
  setup '[]'
  mkdir -p "$T/$CASE/wt" || fail "the worktree folder could not be made"
  # shellcheck disable=SC2016 # expanded by the run's own shell
  fx_in 'cleanrun "$T/$CASE/wt" "git config --global --get gc.auto; git config --global --get core.fsync"; echo "rc $?"'
  [ "$(cat "$T/$CASE/wt.test" 2>&1)" = "$(printf '0\nnone')" ] && grep -qx 'rc 0' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/wt.gitconfig" ] \
    || fail "the clean run's git did not read the test git config, or its file stayed: $(cat "$T/$CASE/wt.test" "$T/$CASE/run.out" 2>&1)"
}
