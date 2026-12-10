#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: with Land as pr and Merge PR release, release merges only the landing pull request it read
# (commands/release-prep.sh release, lib/push.sh prmerge): issue 3168; a refused push names the commit the release
# commits were made on.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# Bug it catches: release read pull request #7, then merged whichever one was open (prmerge with no number), and
# checked the merge of #7. Here #7 is closed and #8 opened from the same head just after release read #7 (the stub's
# pulls-then, sourced after that read): release merges nothing, and refuses naming #8 as the open one, with no commit or tag.
t_relmergeother() {
  local out
  cutsetup true; la_prstub; tune '.push.landAs = "pr" | .push.prMerge = "release"'
  git -C "$R" push -q origin "$O:refs/heads/conveyor/landing" && git -C "$T/$CASE/origin" update-ref refs/heads/main "$O^" \
    && jq -n '{number: 7, head: "conveyor/landing", base: "main", title: "T", body: "", state: "OPEN"}' > "$STUB/pr.7" \
    || fail "the fixture could not be made"
  # shellcheck disable=SC2016 # sourced by the stub after release's read of the open pull request, once
  printf '%s\n' 'rm -f "$STUB/pulls-then"; jq ".state = \"CLOSED\"" "$STUB/pr.7" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.7"' \
    'jq ".number = 8 | .state = \"OPEN\"" "$STUB/pr.7" > "$STUB/pr.8"' > "$STUB/pulls-then"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 was not refused with #8 open in place of #7: $out"
  grep -qF 'the landing pull request was not merged: conveyor: pull request #7 is not the open one (#8 is); nothing merged' <<<"$out" \
    || fail "the refusal does not say #7, the one release read, is not the open one: $out"
  [ "$(jq -r .state "$STUB/pr.8")" = OPEN ] && [ -z "$(git -C "$R" tag -l v1.1.0)" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] \
    || fail "release merged #8, or committed or tagged: $(jq -c . "$STUB/pr.8"); $(git -C "$R" log --oneline -2); $out"
}

# Bug it catches: an empty commit reached origin's main after the release's merge of #7 and before main here was
# brought to it; the release commits were made on that commit (it holds the files checked), but the refused push said
# they were made on the merge. The refusal names the commit they were made on.
t_relmergedesc() {
  local out m e
  la_relpr
  # shellcheck disable=SC2016 # sourced by the stub's view: from the merge on, origin's main is an empty commit after it
  printf '%s\n' 'o=$(cat "$STUB/origin"); [ ! -s "$STUB/m" ] || { [ -s "$STUB/e" ] || git -C "$o" commit-tree -p "$(cat "$STUB/m")" -m empty "$(cat "$STUB/m")^{tree}" > "$STUB/e"; git -C "$o" update-ref refs/heads/main "$(cat "$STUB/e")"; } || :' > "$STUB/view-first"
  printf '#!/bin/sh\nexit 1\n' > "$T/$CASE/origin/hooks/pre-receive" && chmod +x "$T/$CASE/origin/hooks/pre-receive" || fail "the hook could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 did not fail at the refused push: $out"
  m=$(cat "$STUB/m") e=$(cat "$STUB/e") && [ -n "$e" ] || fail "the stub made no commit after the merge: $out"
  grep -qF "moved origin/main to ${m:0:12}, and the release commits were made on ${e:0:12}, a commit after that merge" <<<"$out" \
    || fail "the push's refusal does not name ${e:0:12}, the commit after the merge the release commits were made on: $out"
}
