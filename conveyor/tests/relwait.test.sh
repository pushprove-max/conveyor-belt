#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the bounded wait of a detached release run (relwaitfifo(), relwaitend(), lib/relskip.sh), through
# `release-run skip` (relskipgo()); `release-run anyway` (releasego()) has its case in healscommands.test.sh. And a
# skip that goes out: t_relskipby.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# Bug it catches: release-run skip, once its run ended within the wait, did not give its caller the run's result (here a
# refusal: no notes) and exit, or left its FIFO folder behind.
t_relwaitskip() {
  setup '[]'
  local out rc
  out=$(loop release-run skip 9.9.9 --by owner 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"refused, nothing"* ]] && [[ $out != *"is running without the test suite"* ]] \
    || fail "release-run skip gave no result of its refused run (exit $rc): $out"
  ! compgen -G "$T/$CASE/cards/release/skip.*" > /dev/null || fail "the ended run left its FIFO folder: $(ls "$T/$CASE/cards/release")"
}

# Bug it catches (#2578 review): `release-run skip` still ran the privacy check over its --by, though the GitHub release
# it makes holds the notes alone and never names who skipped the suite, so a skip by a name the check finds was
# refused. In a public repository whose terms name Zed, a skip --by Zed is tagged and released, and the body given to
# gh is the released notes byte for byte (cmp: a $(cat) compare drops a lost final newline).
t_relskipby() {
  local out; export XDG_CONFIG_HOME=$T/$CASE/config; cutsetup true # cutsetup's gh keeps the notes file as $STUB/body
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo 'case:Zed' > "$STUB/terms" && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && echo PUBLIC > "$STUB/visibility" || fail "the fixture could not be made"
  out=$(loop release-run skip 1.1.0 --by Zed 2>&1) && [ -n "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && grep -q '^release' "$STUB/gh-calls" \
    || fail "release-run skip 1.1.0 --by Zed in a public repository was refused, or not tagged and released: $out"
  cmp -s "$STUB/body" <(git -C "$T/$CASE/origin" show v1.1.0:docs/releases/1.1.0.md) \
    || fail "the GitHub release's body is not the released notes byte for byte: $(od -c "$STUB/body" | tail -n 3)"
}
