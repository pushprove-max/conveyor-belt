#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the issue close after the merge of the landing pull request (lib/push.sh prmerge, mergeone), when
# GitHub refuses the engine's close, a merge asked when none is open, and a merge of a pull request by its number. Its cases call la_prstub(), la_land() and la_eng(), from helpers/landas.sh, which this
# file sources. .conveyor/test-links.json links landas.test.sh to this file, so a change to those
# helpers runs these cases too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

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
  # The file, not $err: a capture drops trailing newlines, so a blank line on stderr would pass as nothing.
  [ ! -s "$T/$CASE/prmerge.err" ] || fail "prmerge owner (close refused, issue then CLOSED) printed on stderr: $(od -c "$T/$CASE/prmerge.err" | head -n 5)"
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
# The merge by <who> (prmerge, as `conveyor.sh pr merge` calls it with button and the release with release) with no
# pull request open from LANDING and $LANDPR as <json> (empty: no file): prints "<exit>|<stdout>|<stderr>", and fails
# when a merge was asked of GitHub.
mc_none() { # <who> <json>
  local f out rc=0
  f=$(la_rec eval 'echo "$LANDPR"'); rm -f "$f" "$STUB/pr-calls"
  [ -z "$2" ] || printf '%s\n' "$2" > "$f"
  out=$(la_eng prmerge "$1" 2>"$T/$CASE/prmerge.err") || rc=$?
  ! grep -q '^pr merge' "$STUB/pr-calls" 2>/dev/null || fail "prmerge $1 with \$LANDPR $2 asked GitHub for a merge: $(cat "$STUB/pr-calls")"
  printf '%s|%s|%s' "$rc" "$out" "$(cat "$T/$CASE/prmerge.err")"
}
# Issue 1998. Bug it catches: a Merge click after the owner's first click had merged #1994 found no open pull request
# and said "nothing merged" with exit 2, so a merge that worked read as a failure; and each of $LANDPR's merged shapes
# must name who merged it: the Merge button, the loop (idle), the release, or GitHub (merged there: no merge of ours
# recorded, or our last one refused).
t_mergealready() {
  local got t=2026-11-30T11:49:56Z x
  setup '[]'; la_prstub
  for x in "button|{\"result\":\"merged\",\"by\":\"button\",\"time\":\"$t\"}|the Merge button" \
    "idle|{\"result\":\"merged\",\"by\":\"idle\",\"time\":\"$t\"}|the loop" \
    "release|{\"result\":\"merged\",\"by\":\"release\",\"time\":\"$t\"}|the release" \
    "null|null|GitHub" \
    "refused|{\"result\":\"refused\",\"by\":\"button\",\"time\":\"$t\"}|GitHub"; do
    got=$(mc_none button "{\"number\":1994,\"url\":null,\"merged\":\"$t\",\"closed\":\"$t\",\"merge\":$(cut -d'|' -f2 <<<"$x")}")
    [ "$got" = "0|conveyor: pull request #1994 is already merged ($t, by $(cut -d'|' -f3 <<<"$x"))|" ] \
      || fail "prmerge button, no pull request open, \$LANDPR #1994 merged at $t with merge $(cut -d'|' -f1 <<<"$x"): exit|stdout|stderr was $got"
  done
}
# Issue 1998. Bug it catches: a Merge with no open pull request read as success when $LANDPR records none merged (no
# file, one closed unmerged, one unreadable): nothing was merged, so it must still exit 2 with the message it gave. And
# the release's merge (prmerge release, release-prep.sh) read a stale $LANDPR, #1994 merged, as its own merge after the
# pull request it checked, #1995, was closed unmerged before prsync() saw it: the release then tagged with nothing merged.
t_mergenoneopen() {
  local got x msg='conveyor: no pull request from conveyor/landing into main is open; nothing merged'
  setup '[]'; la_prstub
  jq -n '{number: 1995, head: "conveyor/landing", base: "main", title: "t", body: "b", state: "CLOSED"}' > "$STUB/pr.1995"
  for x in 'button|' 'button|{"number":1994,"url":null,"merged":null,"closed":"2026-11-30T11:49:56Z","merge":null}' 'button|not json' \
    'release|{"number":1994,"url":null,"merged":"2026-11-30T11:49:56Z","closed":"2026-11-30T11:49:56Z","merge":{"result":"merged","by":"button","time":"2026-11-30T11:49:56Z"}}'; do
    got=$(mc_none "${x%%|*}" "${x#*|}")
    [ "$got" = "2||$msg" ] || fail "prmerge ${x%%|*}, no pull request open (#1995 closed unmerged), \$LANDPR '${x#*|}': exit|stdout|stderr was $got"
  done
}
# Issue 2011 (review). Bug it catches: the Board's and the pane's Merge sent no number, so `conveyor.sh pr merge` merged
# whatever pull request was open then: with the confirm showing #7 and #8 opened since, #8 was merged. With a number,
# only that pull request is merged, and only its own merge is said as done.
t_mergenumber() {
  local out rc x
  setup "[$(issue 1 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  echo OPEN > "$STUB/state.1"
  jq -n '{number: 8, head: "conveyor/landing", base: "main", title: "t", body: "b", state: "OPEN"}' > "$STUB/pr.8"
  rc=0; out=$(loop pr merge 7 2>&1) || rc=$?
  [ "$rc" = 2 ] && [ "$out" = 'conveyor: pull request #7 is not the open one (#8 is); nothing merged' ] \
    || fail "pr merge 7 with #8 open since: exit $rc, said: $out"
  ! grep -q '^pr merge' "$STUB/pr-calls" && [ "$(la_prst 8)" = OPEN ] || fail "pr merge 7 with #8 open since asked GitHub for a merge: $(cat "$STUB/pr-calls")"
  la_prset 8 CLOSED
  out=$(loop pr merge 7 2>&1) || fail "pr merge 7 with #7 the open one failed: $out"
  grep -qx 'pr merge 7 --merge' "$STUB/pr-calls" && [ "$(la_prst 7)" = MERGED ] || fail "pr merge 7 with #7 the open one did not merge it: $(cat "$STUB/pr-calls")"
  # None open now, and #7 recorded merged: Merge of #7 is said as done, one of #9 is not.
  out=$(loop pr merge 7 2>&1) && grep -q '^conveyor: pull request #7 is already merged' <<<"$out" || fail "pr merge 7 again, #7 merged: $out"
  rc=0; out=$(loop pr merge 9 2>&1) || rc=$?
  [ "$rc" = 2 ] && grep -q 'nothing merged' <<<"$out" || fail "pr merge 9, none open and #7 merged: exit $rc, said: $out"
  for x in 0 x '7 8'; do
    # shellcheck disable=SC2086 # each word of x is one argument
    rc=0; out=$(loop pr merge $x 2>&1) || rc=$?
    [ "$rc" = 2 ] && grep -q '^usage: conveyor.sh pr merge' <<<"$out" || fail "pr merge $x: exit $rc, said: $out"
  done
}

# Issue 2024. Bug it catches: a merge GitHub's limit refused (GraphQL used up: gh pr merge; REST used up: the read of
# the open pull request) gave only GitHub's error, with no time the owner could merge again; the reset time given in
# this machine's zone, not the Board's (--time); a zone that is no zone name taken.
t_mergelimit() {
  local out rc at want z
  setup "[$(issue 1 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push failed"
  at=$((EPOCHSECONDS + 1800)); echo "$at" > "$STUB/ratelimit"
  echo 'GraphQL: API rate limit already exceeded for user ID 1.' > "$STUB/merge-refuse"
  for z in Asia/Tokyo Etc/GMT+5; do
    want="GitHub's limit for this account is used up; it resets at $(TZ=$z printf '%(%H:%M)T' "$at")"
    rc=0; out=$(loop pr merge 7 --time "$z" 2>&1) || rc=$?
    [ "$rc" = 1 ] && grep -qF "refused the merge of pull request #7, which stays open: $want: GraphQL: API rate limit" <<<"$out" \
      || fail "pr merge 7 --time $z, gh pr merge refused by the limit (reset $at): exit $rc, said: $out"
  done
  [ "$(la_prst 7)" = OPEN ] && jq -e --arg w "$want" '.merge.reason | startswith($w)' "$(la_rec eval 'echo "$LANDPR"')" > /dev/null \
    || fail "the refusal kept for the Board does not say when the limit resets: $(cat "$(la_rec eval 'echo "$LANDPR"')")"
  rm -f "$STUB/merge-refuse"
  mv "$STUB/gh" "$STUB/gh.pr"
  z='[[ "$1 $2" != "api repos/{owner}/{repo}/pulls?"* ]] || { echo "gh: API rate limit exceeded for user ID 1." >&2; exit 1; }'
  # stub: REST's limit used up too, for the read of the open pull request (landingprs()), which la_prstub answers
  printf '%s\n' '#!/usr/bin/env bash' "$z" 'exec "$STUB/gh.pr" "$@"' > "$STUB/gh"; chmod +x "$STUB/gh"
  rc=0; out=$(loop pr merge 7 --time Asia/Tokyo 2>&1) || rc=$?
  want="GitHub's limit for this account is used up; it resets at $(TZ=Asia/Tokyo printf '%(%H:%M)T' "$at")"
  [ "$rc" = 1 ] && grep -qF "could not be read: $want: gh: API rate limit exceeded" <<<"$out" \
    || fail "pr merge 7 --time Asia/Tokyo, the pull request read refused by the limit (reset $at): exit $rc, said: $out"
  for z in '' 'a;b' "$(printf 'x%.0s' {1..65})"; do
    rc=0; out=$(loop pr merge 7 --time "$z" 2>&1) || rc=$?
    [ "$rc" = 2 ] && grep -q '^usage: conveyor.sh pr merge' <<<"$out" || fail "pr merge 7 --time '$z': exit $rc, said: $out"
  done
}
