#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the checkout a release suite runs in on a box over ssh (lib/suitehost.sh, hostcheckout()). Its own
# file, to keep the suitehost case file under the 600 lines a case file may have. The stand-in ssh is that file's
# (boxsetup, BOX).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suitehost.sh"

# Bug (#1993): the box's checkout had HEAD alone, with no origin/main, so a project suite that diffs against main
# (`git merge-base HEAD origin/main`) stopped before any test. Here HEAD is a landing head one commit ahead of main:
# the box's origin/main must be main's commit, not HEAD, so the suite's new-code checks see the landing commit. A
# function call, not a release run: only hostcheckout() is under test.
t_boxmain() {
  local out m h wt=$T/$CASE/wt
  setup '[]'; boxsetup 3
  m=$(git -C "$R" rev-parse "refs/heads/main") && git -C "$R" checkout -q -b conveyor/landing main \
    && git -C "$R" commit -q --allow-empty -m landing-only && h=$(git -C "$R" rev-parse HEAD) && git -C "$R" checkout -q main \
    && git -C "$R" update-ref refs/remotes/origin/main "$m" && git -C "$R" merge -q --ff-only "$h" \
    || fail "the fixture could not be made"
  # The remote's main at the base, and local main at the landing head, as `release` with Merge PR release needs it: a
  # box given local main would get the landing head as origin/main, and an empty diff. Else the case shows nothing.
  [ "$h" != "$m" ] && [ "$(git -C "$R" rev-parse refs/remotes/origin/main)" = "$m" ] && [ "$(git -C "$R" rev-parse refs/heads/main)" = "$h" ] \
    || fail "the landing head $h is not one commit ahead of origin/main $m, with local main at it"
  # shellcheck disable=SC2034,SC2088 # the box's ~ is text; the variables are suitehost.sh's and prompts.sh's, read by hostcheckout()
  out=$( (cd "$R" && REPO=main REMOTE=origin BRANCH=main; relrec() { :; }; deps() { :; }; packget() { printf -v "$2" %s ''; }
    . "$SRC/lib/suitehost.sh" && SH_KIND=ssh SH_TARGET=tester@box.example.com SH_NAME=box.example.com SH_DIR='~/suite' && hostd \
    && hostcheckout prep "$wt" "$h") 2>&1) || fail "hostcheckout of the landing head $h on the box failed: $out"
  [ "$(git -C "$BOX/wt" rev-parse HEAD 2>&1)" = "$h" ] || fail "the box's checkout is not the landing head $h: $(git -C "$BOX/wt" rev-parse HEAD 2>&1)"
  [ "$(git -C "$BOX/wt" merge-base HEAD origin/main 2>&1)" = "$m" ] \
    || fail "git merge-base HEAD origin/main in the box's checkout of $h is not main's $m: $(git -C "$BOX/wt" merge-base HEAD origin/main 2>&1)"
  [ "$(git -C "$BOX/wt" rev-parse refs/remotes/origin/main 2>&1)" = "$m" ] \
    || fail "the box's origin/main is not main's $m (HEAD is $h): $(git -C "$BOX/wt" rev-parse refs/remotes/origin/main 2>&1)"
  [ -z "$(git -C "$BOX/wt" remote)" ] || fail "the box's checkout was given a remote, though it needs no clone access: $(git -C "$BOX/wt" remote -v)"
  # A main with no commit here: the box is not reached (no ssh call), and the reason names it, not a suite stopped on the box later.
  local calls; calls=$(wc -l < "$STUB/ssh-calls")
  # shellcheck disable=SC2034,SC2088 # as above
  out=$( (cd "$R" && REPO=main REMOTE=origin BRANCH=gone; relrec() { :; }; deps() { :; }; packget() { printf -v "$2" %s ''; }
    . "$SRC/lib/suitehost.sh" && SH_KIND=ssh SH_TARGET=tester@box.example.com SH_NAME=box.example.com SH_DIR='~/suite' && hostd \
    && hostcheckout prep "$wt" "$h") 2>&1) && fail "hostcheckout of $h with main named gone, a branch with no commit, passed: $out"
  [[ $out == *'origin/gone has no commit here'* ]] || fail "hostcheckout of $h with main named gone did not say origin/gone has no commit: $out"
  [ "$(wc -l < "$STUB/ssh-calls")" = "$calls" ] || fail "hostcheckout of $h with main named gone, a branch with no commit, still reached the box: $(tail -n +$((calls + 1)) "$STUB/ssh-calls")"
}
