#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Run this file's cases through the shared engine runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Claude used to spend a turn reading even a tiny diff. A single long line can still overflow the prompt.
t_reviewinline() {
  local w=$T/$CASE/w p diff limit
  git init -q "$w" || fail "cannot make the review worktree"
  # shellcheck disable=SC2034 # read by review.sh
  local TRYFOLD='' ACCT='' SERENA_SAY='' REVIEW_SAY='You have no shell'
  . "$SRC/lib/review.sh"
  acctenv() { :; }
  reviewtools() { :; }
  serenaargs() { :; }
  # Capture the assembled prompt in the command substitution before the CLI starts.
  syssplit() { printf '%s' "$1"; exit 0; }
  inlineprompt() {
    git -C "$w" add a.txt && claudereview "$w" brief instructions m low
  }
  echo tiny > "$w/a.txt"
  p=$(inlineprompt) || fail "small review failed: $p"
  diff=$(git -C "$w" diff --cached)
  [[ $p == *"$JUDGEDIFFHEAD"$'\n'"$diff"* && $p != *staged.diff* ]] || fail "missing inline diff: $p"
  for limit in lines bytes; do
    if [ "$limit" = lines ]; then seq 1 "$JUDGEDIFFLINES"; else printf '%065536d\n' 1; fi > "$w/a.txt"
    p=$(inlineprompt) || fail "$limit review failed: $p"
    [[ $p == *"$w.rv/staged.diff"* && $p != *'diff --git'* ]] &&
      git -C "$w" diff --cached | cmp - "$w.rv/staged.diff" || fail "$limit cap lost the file or inlined the diff"
  done
}

inlineexcerpts() {
  eval "$(grep -E '^(ROLLOUT|DWHOLD|NOTFINDING)=' "$SRC/lib/prompts.sh")"
  . "$SRC/lib/review.sh"
}

# A wide read used to leave the exact cache cold. Context past EOF must not hide a deleted line.
t_reviewexact() {
  local w=$T/$CASE/w fix fresh cached TRYFOLD=''
  git init -q "$w" && seq 1 5 > "$w/a" && echo deleted > "$w/b" &&
    git -C "$w" add . && git -C "$w" commit -qm base || fail "cannot commit excerpt fixture"
  seq 1 6 > "$w/a"
  git -C "$w" add a && fix=$(git -C "$w" write-tree) || fail "cannot save pre-fix tree"
  printf '1\n3\n4\n5' > "$w/a"
  git -C "$w" rm -q b && git -C "$w" add a || fail "cannot stage deletions"
  printf '%s\n' '[P2] a:2-3 shifted, b:1 deleted' '[P2] a:5-6 past EOF, a:8 missing' > "$w.review"
  inlineexcerpts
  fresh=$(excerpts "$w" "$fix")
  jq -e 'any(.[]; .side == "fix" and .lines == ["5","6"]) and any(.[]; .lines == ["deleted"])' <<<"$fresh" >/dev/null ||
    fail "missing deleted lines in fresh read: $fresh"
  mv "$w.excerpts/w0" "$w.fresh" || fail "cannot save fresh cache"
  excerpts "$w" "$fix" "$w.review" "$JUDGECONTEXT" >/dev/null
  diff -r "$w.fresh" "$w.excerpts/w0" || fail "wide read did not seed identical exact files"
  # Trace child Git processes too, since the reader batches blobs in Python.
  cached=$(GIT_TRACE="$w.reads" excerpts "$w" "$fix")
  if grep -Ev 'write-tree|rev-parse' "$w.reads" | grep 'built-in: git' >/dev/null; then
    fail "exact read fetched Git content: $(<"$w.reads")"
  fi
  [ "$cached" = "$fresh" ] && [ -s "$w.reads" ] || fail "exact read changed or read Git content: $cached"
}

# A failed blob read must not seed an empty exact entry that hides the staged line.
t_reviewreaderror() {
  local w=$T/$CASE/w got
  # shellcheck disable=SC2034 # read by review.sh
  local TRYFOLD=''
  inlineexcerpts
  git init -q "$w" && echo staged > "$w/a" && git -C "$w" add a || fail "cannot stage excerpt"
  echo '[P2] a:1 missing' > "$w.review"
  # A shell function cannot intercept the batch reader's child process.
  printf '%s\n' '#!/usr/bin/env bash' 'if [ "$3" = cat-file ]; then echo "blob unavailable" >&2; exit 1; fi' \
    'exec "$REAL_GIT" "$@"' > "$w.git" && chmod +x "$w.git" && ln -s "$w.git" "$T/$CASE/git" || fail "cannot intercept Git"
  REAL_GIT=$(command -v git) PATH="$T/$CASE:$PATH" excerpts "$w" "" "$w.review" "$JUDGECONTEXT" >/dev/null 2> "$w.err"
  got=$(excerpts "$w")
  grep -qx 'blob unavailable' "$w.err" && jq -e '.[0].lines == ["staged"]' <<<"$got" >/dev/null ||
    fail "failed wide read hid the staged line: $got"
}

# Clean GO used to read trees. A zero-count GO can still need judged citations, and a
# review after a fix must retain its answers, proof totals and ordered rollout actions.
t_reviewbook() {
  ckpt after_build
  . "$SRC/tests/helpers/prereview.sh"
  local out=$T/$CASE/books median
  # shellcheck disable=SC2016 # expanded in the checkpoint shell
  fx_in "$PREREVIEW"'
    vmode="" fixtree="" rv="" pretold="" rounds=0
    pretest() { :; }
    began() { REVIEWAT=${EPOCHREALTIME//[!0-9]/}; }
    freshreview() { t="{}" rr="" tb=false go=""; }
    book() {
      verdict_text=$1; shift
      printf "%s\n" "$@" "DONE-WHEN: D2 holds" "USER-VISIBLE: no" "VERDICT: $verdict_text" > "$wt.review"
      cardreview && [ -z "$go" ] && bookstamp "$rline" >> "$T/$CASE/books" || exit 1
    }
    book GO
    [ ! -e "$wt.excerpts" ] || exit 2
    book GO "OUTSIDE: [P1] a.txt:1 At a.txt:1: \`one\` (judge: keep)"
    mkdir -p "$wt.rounds"
    echo "{\"id\":\"E1\",\"round\":1,\"at\":\"a.txt:1\",\"line\":\"first\"}" > "$wt.rounds/findings.jsonl"
    # A parent path must count as differs without aborting the batch or losing later quotes.
    book NO-GO "[P2] a.txt:2 fix At ../x.sh:1: \`foo\`" "MINOR: [P3] a.txt:2 minor" "DECLINED: [P2] a.txt:2 At a.txt:2: \`wrong\`" \
      "SELFHEALS: [P1] a.txt:1 At a.txt:1: \`one\`" "EARLIER: E1 holds" \
      "ROLLOUT: restart | stale | a.txt:1" "ROLLOUT: restart | stale | a.txt:1" "DONE-WHEN: D1 holds"'
  [ "$RC" = 0 ] || fail "cardreview failed or clean GO read excerpts ($RC): $(cat "$T/$CASE/run.out")"
  median=$(jq -es 'map(.bookSec) | sort | select(length == 3 and all(type == "number")) | .[1]' "$out")
  echo "review bookSec median $median"
  jq -e 'type == "number" and . < 2' <<<"$median" >/dev/null || fail "bookSec median $median: $(<"$out")"
  jq -es '.[0] | .counts == {P0:0,P1:0,P2:0,P3:0} and .proofLines == {match:0,differs:0,none:0}
    and .rollout == [] and (has("excerpts") or has("answers") | not)' "$out" >/dev/null &&
  jq -es '.[1] | .counts.P1 == 0 and .excerpts[0].lines == ["one"] and .proofLines.match == 1' "$out" >/dev/null &&
  jq -es '.[2] | .counts == {P0:0,P1:0,P2:1,P3:1} and .proofLines == {match:1,differs:2,none:1}
    and .doneWhenHolds == [1,2] and .rollout == [{action:"restart",fails:"stale",place:"a.txt:1"}]
    and .answers == [{id:"E1",answer:"holds",first:{round:1,at:"a.txt:1",line:"first"}}]
    and .excerpts == [{at:"a.txt:2",side:"new",from:2,lines:["two"]},{at:"a.txt:1",side:"new",from:1,lines:["one"]}]' "$out" >/dev/null ||
    fail "review fields changed: $(<"$out")"
}
