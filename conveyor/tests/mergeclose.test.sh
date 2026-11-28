#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the issue close after the merge of the landing pull request (lib/push.sh prmerge, mergeone), when
# GitHub refuses the engine's close. Its cases call la_prstub(), la_land() and la_eng(), defined in landas.test.sh: the
# runner sources every area file. .conveyor/test-links.json links landas.test.sh to this file, so a change to those
# helpers runs these cases too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# Card 1 pushed into pull request 7, its issue read OPEN before the close, and GitHub's refusal of the engine's close;
# with <closed>, GitHub's own close of the issue lands just before that refusal, as it does a few seconds after a merge.
mc_refused() { # [closed]
  setup "[$(issue 1 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  echo OPEN > "$STUB/state.1"
  { [ -z "${1:-}" ] || echo 'echo CLOSED > "$STUB/state.1"'
    echo "echo 'GraphQL: Could not close the issue. (closeIssue)' >&2; exit 1"; } > "$STUB/close-cmd"
}
# The issue line of card 1 after the merge: its result and reason.
mc_issueline() { jq -c 'select(.card == "c1" and .step == "issue") | [.result, .reason]' "$ST/cards.jsonl"; }

# Issue 1866. Bug it catches: GitHub closed the issue itself between the engine's read and its close, refused the
# engine's close, and the merge that worked was reported as not done (exit 3), with the card's line issue fail; and a
# refused close then found CLOSED that still printed GitHub's error, or any other text, on stderr.
t_mergeclosedlate() {
  local out err rc=0
  mc_refused closed
  out=$(la_eng prmerge owner 2>"$T/$CASE/prmerge.err") || rc=$?
  err=$(cat "$T/$CASE/prmerge.err")
  [ "$rc" = 0 ] || fail "prmerge owner (close refused, issue then CLOSED) exited $rc, not 0: $out $err"
  [ "$(mc_issueline)" = '["ok",""]' ] || fail "prmerge owner (close refused, issue then CLOSED): card 1's issue line is not ok: $(mc_issueline)"
  [ -z "$err" ] || fail "prmerge owner (close refused, issue then CLOSED) printed on stderr: $err"
  ! grep -q 'was not closed\|Could not close' <<<"$out" || fail "prmerge owner (close refused, issue then CLOSED) reported the refused close on stdout: $out"
}
# Issue 1866. Bug it catches: a second read that took any answer for closed, so an issue still open after a refused
# close was reported closed; and a failure message printed on stdout, not on stderr.
t_mergeclosedopen() {
  local out err rc=0
  mc_refused
  out=$(la_eng prmerge owner 2>"$T/$CASE/prmerge.err") || rc=$?
  err=$(cat "$T/$CASE/prmerge.err")
  [ "$rc" = 3 ] || fail "prmerge owner (close refused, issue still OPEN) exited $rc, not 3: $out $err"
  [ "$(mc_issueline | jq -r '.[0]')" = fail ] || fail "prmerge owner (close refused, issue still OPEN): card 1's issue line is not fail: $(mc_issueline)"
  grep -q 'issue #1 was not closed after the merge: .*Could not close the issue' <<<"$err" || fail "prmerge owner (close refused, issue still OPEN) did not give GitHub's reason on stderr: $err"
  ! grep -q 'was not closed' <<<"$out" || fail "prmerge owner (close refused, issue still OPEN) printed the failure on stdout: $out"
}
