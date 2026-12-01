#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh release <version>` over commits that change a binary file. Its fixture is
# release.test.sh's cutsetup.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# Bug (#2087): the privacy check of each commit since the last tag read the commit's diff (git show --text) through
# grep with no -a. A diff of a binary file (a NUL byte) made GNU grep print "grep: (standard input): binary file
# matches" on stderr, one line for each such commit, in place of the added lines. That stderr became the reasons of
# the released run's record, which the Foreman's wake prints as the release's end text, and the added lines of the
# binary file were never checked: an email in it (commit h, removed in the next commit) was no hit.
t_relbinary() {
  local h out AT=@; cutsetup true
  tune '.privacy.mode = "public"' || fail "the fixture could not be made"
  printf 'PNG\0\1\2\nask someone%sgmail.com\n' "$AT" > "$R/pic.bin" && git -C "$R" add pic.bin && git -C "$R" commit -qm 'add a picture' \
    && h=$(git -C "$R" rev-parse HEAD) && git -C "$R" rm -q pic.bin && git -C "$R" commit -qm 'remove the picture' \
    && printf 'PNG\0\3\4\n' > "$R/logo.bin" && git -C "$R" add logo.bin && git -C "$R" commit -qm 'add a logo' \
    && git -C "$R" push -q origin main || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] && grep -q "privacy check finds something in commits since v1.0.0: ${h:0:12} (run" <<<"$out" \
    && ! grep -q 'binary file matches' <<<"$out" || fail "release 1.1.0 over a binary file with an email in commit ${h:0:12} was not refused for that commit, or printed grep's binary line: $out"
  out=$(loop release 1.1.0 --allow-commit "${h:0:12}" --by 'the owner' 2>&1) && [ -n "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] \
    || fail "release 1.1.0 with commit ${h:0:12} passed over was refused: $out"
  ! grep -q 'binary file matches' <<<"$out" || fail "release 1.1.0 over commits that change binary files printed grep's binary line: $out"
  jq -e '.state == "released" and .reasons == []' "$T/$CASE/cards/release/run.json" > /dev/null \
    || fail "the released run's record has reasons, which the Foreman's wake prints as the release's end text: $(cat "$T/$CASE/cards/release/run.json")"
}
