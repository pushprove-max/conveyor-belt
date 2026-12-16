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

# Self-heals entry he52cc4a0b527. Bug it catches: relskipgo() defaulted CONVEYOR_RELSKIP_WAIT to 30 s, so a release
# taking longer than 30 s printed a running line and returned 0 instead of waiting for the tag address or refusal.
# Shadowing `read` to fail any `-t` simulates a >30 s release without sleeping 30 s; unset CONVEYOR_RELSKIP_WAIT must
# wait with no `-t` and print the release line, while an explicit wait limit still prints the running line on timeout.
t_relwaitskipslow() {
  local out rc
  cutsetup true
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/relskip.sh" || exit 3
    read() { case " $* " in *" -t "*) return 1 ;; esac; builtin read "$@"; }
    unset CONVEYOR_RELSKIP_WAIT
    mkdir -p "$CARDS/release" && relskipgo skip 1.1.0 --by owner'
  out=$(cat "$T/$CASE/run.out"); rc=$RC
  [ "$rc" = 0 ] && [[ $out == *"v1.1.0 is released at "* ]] && [[ $out != *"is running without the test suite"* ]] \
    || fail "release-run skip with default wait did not wait for a slow release's result (exit $rc): $out"
  # Explicit CONVEYOR_RELSKIP_WAIT (as the Board passes) still bounds the wait and prints the running line on timeout.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/relskip.sh" || exit 3
    read() { case " $* " in *" -t "*) return 1 ;; esac; builtin read "$@"; }
    CONVEYOR_RELSKIP_WAIT=1 relskipgo skip 1.2.0 --by owner
    rc=$?; [ ! -p "${RELWAITDIR:-}/end" ] || builtin read -r -t 10 _ < "$RELWAITDIR/end" || :; exit "$rc"'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"is running without the test suite"* ]] \
    || fail "release-run skip with explicit CONVEYOR_RELSKIP_WAIT did not print the running line on timeout (exit $RC): $out"
}
