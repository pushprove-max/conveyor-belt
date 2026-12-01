#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the privacy check of `conveyor.sh release <version>` in a project whose pack's privacy.mode is private.
# Its fixture is release.test.sh's cutsetup. The same check with privacy.mode public, or with no privacy.mode, is
# release.test.sh's t_cutprivacy and t_cutallow.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# Bug (#1956): with privacy.mode private, the release still ran the privacy check over every tracked file and each
# commit since the last tag, so a private repo whose tests hold a host term, an email address or a token-like string
# could never be released: those files and commits are not published. The release notes are published (the GitHub
# release's body), so a term in them still refuses the release, and the refusal names only the notes.
t_relprivate() {
  local out tok AT=@; export XDG_CONFIG_HOME=$T/$CASE/config; cutsetup true "Zed wrote this"
  tok=ghp_$(printf 'a%.0s' {1..36}) # put together here, so this file holds no token itself
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo 'case:Zed' > "$STUB/terms" && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && tune '.privacy.mode = "private"' && printf 'Zed\nask someone%sgmail.com\n%s\n' "$AT" "$tok" > "$R/new.txt" && git -C "$R" add -A \
    && git -C "$R" commit -qm "test: Zed asks someone${AT}gmail.com" && printf '# 1.1.0\n\n## Fixes\n\n- A fix for Zed\n' > "$R/docs/releases/1.1.0.md" \
    && git -C "$R" commit -qam 'docs: notes' && git -C "$R" push -q origin main || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] && grep -q 'refused, nothing tagged or released: the privacy check finds something in the release notes, docs/releases/1.1.0.md, which the GitHub release publishes: -:5: private term (terms file line 1)' <<<"$out" \
    && ! grep -qE 'privacy check finds something in (the tracked files|commits since)' <<<"$out" && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] \
    || fail "release 1.1.0 with privacy.mode private and a term in its notes was not refused for the notes alone, or was tagged: $out"
  printf '# 1.1.0\n\n## Fixes\n\n- A fix\n' > "$R/docs/releases/1.1.0.md" && git -C "$R" commit -qam 'docs: notes' && git -C "$R" push -q origin main \
    || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1) && [ -n "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] \
    || fail "release 1.1.0 with privacy.mode private was refused for a term, an email or a token in its tracked files and commits: $out"
}
