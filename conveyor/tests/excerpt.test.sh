#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the lines a review's findings cite, kept from the tree the review read (#307).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: once the card's worktree is gone the owner cannot read the lines a finding cites, and main may hold other code
# there; an excerpt read from the disk rather than the reviewed tree (a file edited after staging, or a path outside
# the repository); a deleted file's lines lost, as the staged tree no longer has it; a citation of a deleted line kept
# as only the staged line now at that number, or a line a fix round deleted (one HEAD never had) lost from the review
# after that fix; an early line of a big file lost (git ended by SIGPIPE, read as a
# failure under pipefail); a wide range or a long line kept whole. It calls excerpts() alone: no card runs.
t_excerpts() {
  local w=$T/$CASE/w x fx
  mkdir -p "$w" && git -C "$w" init -q && printf '%s\n' one two three > "$w/a.txt" && printf '%s\n' old1 old2 > "$w/gone.txt" \
    && printf '%s\n' m1 m2 m3 > "$w/mid.txt" && seq 1 50 > "$w/long.txt" && seq 1 40000 > "$w/big.txt" \
    && git -C "$w" add -A && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base \
    && printf '%s\n' one TWO three > "$w/a.txt" && git -C "$w" rm -q gone.txt && printf '%s\n' "$(printf 'y%.0s' {1..400})" >> "$w/long.txt" \
    && printf '%s\n' m1 m3 > "$w/mid.txt" && printf '%s\n' f1 f2 f3 > "$w/f.txt" && git -C "$w" add -A && fx=$(git -C "$w" write-tree) \
    && printf '%s\n' f1 f3 > "$w/f.txt" && git -C "$w" add -A && echo 'unstaged' > "$w/a.txt" && echo 'outside' > "$T/$CASE/out.txt" \
    || fail "the worktree could not be made"
  # fx: the tree before a fix round, whose fix deleted f2, a line the change added and HEAD never had.
  # The finding on a.txt names it by the worktree's whole path, as a reviewer run there may.
  printf '%s\n' "[P1] $w/a.txt:2 wrong case" '[P1] gone.txt:2 still read' '[P2] ../out.txt:1 outside' "[P2] $T/$CASE/out.txt:1 abs" \
    '[P2] long.txt:45-80 too wide' '[P2] long.txt:51 long line' '[P2] a.txt:9 no such line' '[P1] mid.txt:2 the deleted m2 was needed' \
    '[P3] big.txt:1 early' '[P1] f.txt:2 the fix deleted f2' 'NEW CARD: a.txt:1 is stale' 'VERDICT: NO-GO' > "$w.review"
  # pipefail, as the loop runs with it.
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(set -o pipefail; eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; excerpts "$w" "$fx")
  [ "$(jq -c '.[0]' <<<"$x")" = '{"at":"a.txt:2","side":"new","from":2,"lines":["TWO"]}' ] \
    || fail "the cited line is not the staged one, with its side: $x"
  [ "$(jq -c '.[2] | [.at, .side, .lines]' <<<"$x")" = '["gone.txt:2","old",["old2"]]' ] || fail "a deleted file's line is not kept from the old side: $x"
  [ "$(jq -c '.[3] | [.at, .from, (.lines | length), .lines[0]]' <<<"$x")" = '["long.txt:45-80",45,7,"45"]' ] || fail "a range is not cut at the file's end: $x"
  [ "$(jq -c '.[4] | [.at, (.lines[0] | length)]' <<<"$x")" = '["long.txt:51",300]' ] || fail "a long line is not cut to 300 characters: $x"
  [ "$(jq -c '[.[] | select(.at == "mid.txt:2") | [.side, .lines]]' <<<"$x")" = '[["new",["m3"]],["old",["m2"]]]' ] \
    || fail "a cited deleted line is not kept beside the staged line at its number: $x"
  [ "$(jq -c '[.[] | select(.at == "big.txt:1") | .lines]' <<<"$x")" = '[["1"]]' ] || fail "an early line of a big file is lost: $x"
  [ "$(jq -c '[.[] | select(.at == "f.txt:2") | [.side, .lines]]' <<<"$x")" = '[["new",["f3"]],["fix",["f2"]]]' ] \
    || fail "a review after a fix round lost the line that fix deleted (HEAD never had it): $x"
  [ "$(jq -c 'map(.at)' <<<"$x")" = '["a.txt:2","a.txt:2","gone.txt:2","long.txt:45-80","long.txt:51","mid.txt:2","mid.txt:2","big.txt:1","f.txt:2","f.txt:2"]' ] \
    || fail "a path outside the repository, a line no tree has or a line that is no finding gave lines, or a changed line lost its old side: $x"
  # A range wider than EXCERPTLINES keeps that many lines.
  printf '%s\n' '[P2] long.txt:1-50 all of it' > "$w.review"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; excerpts "$w")
  [ "$(jq -c '.[0].lines | length' <<<"$x")" = 20 ] || fail "a wide range is kept whole: $x"
  # A finding the judge declined is a DECLINED line (judge step); the Board lists it with its Reviewed lines, so they are
  # kept as for an accepted finding, from the finding's place, never from one the judge's reason names.
  # Bug: a LIMIT CONFLICT line that quotes a listed decline (its finding, `Proof:` and file:line with it) cited the
  # quote's long.txt:7, not the conflict's own long.txt:9.
  printf '%s\n' '[P1] a.txt:1 kept' 'DECLINED: [P2] mid.txt:2 declined (judge: rare, see long.txt:3)' \
    '[P2] LIMIT CONFLICT: - rare case (the finding: [P2] long.txt:7 slow | x. Proof: At long.txt:7: `7`) | empty queue -> wrong count. Proof: At long.txt:9: `9`' > "$w.review"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; excerpts "$w")
  [ "$(jq -c '[.[].at] | unique' <<<"$x")" = '["a.txt:1","long.txt:9","mid.txt:2"]' ] \
    || fail "a declined finding's lines are not kept (a DECLINED line was read as no finding), or a LIMIT CONFLICT cited its quote, for the review: $(cat "$w.review"): $x"
  # Bugs caught (#1381): the lines beside each finding in the judge's message (judgefindings()) left out the lines near
  # the cited one, and, with the tree before the last fix round, the cited line that fix deleted (f2). The new f.txt's
  # staged lines are each one the inlined change adds, so they are left out (t_judgediffshown); a.txt's line 1 is not.
  echo '[{"n":1,"place":"inside","finding":"[P1] f.txt:2 the fix deleted f2"},{"n":2,"place":"inside","finding":"[P1] a.txt:2 wrong case"},{"n":3,"place":"inside","finding":"[P1] f.txt:3 f3 is wrong"}]' > "$w.judge.marks"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; judgefindings "$w" "$fx")
  [ "$(awk '/^F2 /{ exit } /^F1 /{ on = 1 } on' <<<"$x")" = 'F1 [inside the diff; proof line: none] [P1] f.txt:2 the fix deleted f2
  Lines at f.txt:2 (the code before the last fix round):
    1: f1
    2: f2
    3: f3' ] || fail "the judge's lines for f.txt:2 are not the lines the fix deleted with the lines near them: $x"
  [ "$(awk '/^F3 /{ exit } /^F2 /{ on = 1 } on' <<<"$x" | head -4)" = 'F2 [inside the diff; proof line: none] [P1] a.txt:2 wrong case
  Lines at a.txt:2 (the staged change):
    1: one
    2: TWO' ] || fail "the judge's lines for a.txt:2 leave out the line before it: $x"
  # Bug: the staged f.txt has no line 3, but its lines 1 and 2 (near the citation) counted as the cited line kept, so
  # the judge lost line 3 of the tree before the fix round (a line that fix did not delete).
  [ "$(awk '/^F3 /{ on = 1 } on' <<<"$x")" = 'F3 [inside the diff; proof line: none] [P1] f.txt:3 f3 is wrong
  Lines at f.txt:3 (the code before the last fix round):
    1: f1
    2: f2
    3: f3' ] || fail "the judge's lines for f.txt:3 leave out the fix tree's line 3 when the staged lines near it are kept: $x"
}

# Issue 2897 D2. Bug it catches: the judge's message gave each finding only 3 lines before and after the cited one
# (JUDGECONTEXT was 3), so the judge read the code around it by a tool call. It calls judgefindings() alone: no card runs.
t_judgecontext() {
  local w=$T/$CASE/w x want
  mkdir -p "$w" && git -C "$w" init -q && seq 1 40 > "$w/c.txt" && git -C "$w" add -A \
    && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base && { seq 1 19; echo twenty; seq 21 40; } > "$w/c.txt" \
    && git -C "$w" add -A || fail "the worktree could not be made"
  echo '[{"n":1,"place":"inside","finding":"[P1] c.txt:20 wrong word"}]' > "$w.judge.marks"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; judgefindings "$w")
  want=$(for i in $(seq 10 30); do if [ "$i" = 20 ]; then echo '    20: twenty'; else echo "    $i: $i"; fi; done)
  [ "$(awk '/^  Lines at / { on = /\(the staged change\):$/; next } on' <<<"$x")" = "$want" ] \
    || fail "the judge's lines for c.txt:20 are not lines 10 to 30 of the staged change: $x"
}

# Issue 2939. Bugs it catches: the judge was told to read the file of the staged change when its message held the
# whole change already, so it read the change twice; beside a finding came again staged lines that the inlined change
# adds each of (n.txt:3, a new file; m.txt:1); a finding's later file:line (its proof's c.txt:20) gave no lines, also
# when it cited n.txt:3 three times before it (the repeats took EXCERPTCITES); one finding's later citations took the
# EXCERPTS budget from the next finding's first. The lines of the other sides (HEAD's, the first ruling's) and staged
# lines the change does not add stay. The cutoff is exact: a change of JUDGEDIFFLINES lines is not inlined, and its
# judge is told of the file even when the brief quotes an inlined change. A judge call with no findings part (as
# hollowproof()'s) on a small change is told of the file too: it was not, as the file's size alone decided. It calls
# judgefindings(), judgeinlined(), judgeoc() and excerpts() alone, as judged(), judgetry() and cardreview() call them,
# with OpenCode's CLI (ocrun()) stubbed to keep what it was told; t_judgeinlinesmall and t_judgeinlinebig
# (judgeminor.test.sh) check a Claude judge's hint.
t_judgediffshown() {
  local w=$T/$CASE/w ft a n x
  mkdir -p "$w" && git -C "$w" init -q && seq 1 40 > "$w/c.txt" && echo b > "$w/m.txt" && git -C "$w" add -A \
    && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base && echo R > "$w/m.txt" \
    && git -C "$w" add -A && ft=$(git -C "$w" write-tree) && { seq 1 19; echo twenty; seq 21 40; } > "$w/c.txt" \
    && echo B > "$w/m.txt" && seq 1 5 > "$w/n.txt" && git -C "$w" add -A || fail "the worktree could not be made"
  echo '[{"n":1,"place":"inside","finding":"[P1] n.txt:3 a new line, as n.txt:3 shows. Proof: At n.txt:3: `3`; then At c.txt:20: `twenty`"},{"n":2,"place":"inside","finding":"[P1] m.txt:1 wrong letter"}]' > "$w.judge.marks"
  a=$w.asked n=$(git -C "$w" diff --cached | wc -l)
  # shellcheck disable=SC2034 # STE, TRYFOLD (lib/session.sh's), model and effort (judgecall()'s) are read by the sourced lib/review.sh
  ask() { ( eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD='' model=m effort=e; . "$SRC/lib/review.sh"; JUDGEDIFFLINES=$1
    ocrun() { cat > "$a"; } # stub: the judge's CLI; only what it is told is read
    x=$(judgefindings "$w" '' "$ft") && rm -rf "$w.rv" && mkdir "$w.rv" && JUDGEINLINE=$(judgeinlined "$x") judgeoc "$w" 'the instructions' "$2"$'\n\n'"$x" ) \
    || fail "judgefindings $w '' $ft or judgeoc failed with JUDGEDIFFLINES=$1"; }
  ask $((n + 1)) 'the brief'
  grep -qxF '# The staged change (git diff --cached)' "$a" && ! grep -qF "is the file $w.rv/staged.diff" "$a" \
    || fail "with a change of $n lines and JUDGEDIFFLINES=$((n + 1)), the judge was told to read $w.rv/staged.diff with the whole change in its message, or it was not inlined: $(cat "$a")"
  ! grep -qF 'Lines at n.txt:3 (the staged change):' "$a" && ! grep -qF 'Lines at m.txt:1 (the staged change):' "$a" \
    || fail "the staged lines of n.txt:3 or m.txt:1, each a line the inlined change adds, came again: $(cat "$a")"
  grep -qF 'Lines at m.txt:1 (the code before the change):' "$a" && grep -qF 'Lines at m.txt:1 (the code at the first ruling):' "$a" \
    || fail "the lines of m.txt:1 before the change or at the first ruling were dropped with its staged lines: $(cat "$a")"
  grep -qF 'Lines at c.txt:20 (the staged change):' "$a" && grep -qF 'Lines at c.txt:20 (the code before the change):' "$a" \
    || fail "the proof's c.txt:20, F1's citation after three of n.txt:3, gave no lines, or its staged lines 10 to 30 (only line 20 added) were dropped: $(cat "$a")"
  ask "$n" $'the brief, quoting an old judge message:\n# The staged change (git diff --cached)\ndiff --git a/q b/q'
  grep -qF "You have no shell: the staged change (\`git diff --cached\`) is the file $w.rv/staged.diff." "$a" \
    && [ "$(grep -cxF '# The staged change (git diff --cached)' "$a")" = 1 ] && grep -qF 'Lines at n.txt:3 (the staged change):' "$a" \
    || fail "with a change of $n lines and JUDGEDIFFLINES=$n, the judge was not told of its file (the brief quotes an inlined change), it was inlined, or n.txt:3 lost its staged lines: $(head -n 40 "$a")"
  # shellcheck disable=SC2034 # STE, TRYFOLD, model and effort are read by the sourced lib/review.sh
  ( eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD='' model=m effort=e; . "$SRC/lib/review.sh"
    ocrun() { cat > "$a"; } # stub: the judge's CLI; only what it is told is read
    rm -rf "$w.rv" && mkdir "$w.rv" && judgeoc "$w" 'Read the test file c.txt' 'no findings part' ) || fail "judgeoc with no findings part failed"
  grep -qF "is the file $w.rv/staged.diff." "$a" \
    || fail "a judge call with no findings part (as hollowproof()'s) on a change of $n lines (under JUDGEDIFFLINES) was not told of its file: $(cat "$a")"
  printf '%s\n' '[P1] c.txt:1 first. Proof: At c.txt:2: `2`' '[P1] c.txt:3 second' > "$w.review"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; EXCERPTS=2; excerpts "$w")
  [ "$(jq -c 'map(.at)' <<<"$x")" = '["c.txt:1","c.txt:3"]' ] \
    || fail "with EXCERPTS=2, the first finding's second citation (c.txt:2) took the second finding's first (c.txt:3): $x"
}

# #2531 D2. Bug: a judged review built the same lines again for each reader. judgemarks() and cardreview() each read
# the staged line every finding quotes (proofline()); judgefindings() built each finding's lines apart (two findings
# citing one line built it twice) and, given the tree of the card's first ruling, built the staged and HEAD sides a
# second time. Each side of a citation is now built once a (citation, tree, width), kept in <worktree>.excerpts/, and
# read there; another width or staged tree builds again, and with no folder the lines are built as before. A git
# wrapper logs each side built (cat-file -t of a tree's file) and each staged line read (cat-file blob :<file>). Five
# findings cite four lines; the first two quote one line, the fifth quotes none. It calls judgemarks(),
# judgefindings(), excerpts() and proofline() alone, as judged() and cardreview() call them: no card runs.
t_excerptsonce() {
  local w=$T/$CASE/w fx ft x
  mkdir -p "$w" && git -C "$w" init -q && printf 'l%s\n' 1 2 3 4 5 6 7 8 > "$w/a.txt" && git -C "$w" add -A \
    && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base || fail "the repository could not be made"
  stage() { printf '%s\n' l1 "$1" l3 l4 l5 l6 l7 l8 > "$w/a.txt" && git -C "$w" add a.txt && git -C "$w" write-tree; } # <line 2>: the staged tree
  ft=$(stage R2) && fx=$(stage F2) && stage S2 > /dev/null || fail "the ruling, fix and staged trees could not be made"
  printf '%s\n' '[P1] a.txt:2 the new line is wrong. Proof: At a.txt:2: `S2`' '[P2] a.txt:2 the same line again. Proof: At a.txt:2: `S2`' \
    '[P2] a.txt:4 a line kept. Proof: At a.txt:4: `l4`' '[P3] a.txt:6 a line misquoted. Proof: At a.txt:6: `l7`' '[P2] a.txt:8 no quote' 'VERDICT: NO-GO' > "$w.review"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(eval "$(grep -E '^(ROLLOUT|NOTFINDING|RX)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; . "$SRC/lib/donewhen.sh"
    git() { case "${3-} ${4-} ${5-}" in 'cat-file -t '* | 'cat-file blob :'*) printf '%s\n' "$4" >> "$w.built" ;; esac; command git "$@"; }
    built() { printf '%s:%s:%s ' "$1" "$(grep -c '^-t$' "$w.built")" "$(grep -c '^blob$' "$w.built")"; : > "$w.built"; } # <phase>: <phase>:<sides built>:<staged lines read>
    judge() { judgemarks "$w" '[]' > "$w.judge.marks" && judgefindings "$w" "$fx" "$ft"; } # as judged() calls them
    : > "$w.built"; judge > "$w.first"; built judge
    excerpts "$w" "$fx" > /dev/null; proofline "$w" > /dev/null; built card # as cardreview() calls them, width 0
    judge > "$w.again"; built again
    stage T2 > /dev/null; judge > "$w.tree"; built tree
    rm -rf "$w.excerpts"; : > "$w.excerpts"; judge > "$w.nofolder"; built nofolder)
  # judge: 4 citations x 3 sides (staged, HEAD, fix), then the ruling tree's side of each; 3 quoted lines. card: width
  # 0 builds the 12 sides again, the quoted lines are read from the folder. tree: a new staged tree builds all again.
  # nofolder: each finding apart, twice, as before (5 x 3 x 2, and 4 quotes).
  [ "$x" = 'judge:16:3 card:12:0 again:0:0 tree:16:3 nofolder:30:4 ' ] \
    || fail "judgemarks $w '[]', judgefindings $w $fx $ft, then excerpts $w $fx and proofline $w, on the review $(cat "$w.review"): the builds per phase (sides:quotes) are $x"
  cmp -s "$w.first" "$w.again" || fail "the judge's message read from $w.excerpts differs from the one built: $(diff "$w.first" "$w.again")"
  cmp -s "$w.tree" "$w.nofolder" || fail "the judge's message with no folder to keep the lines in differs from the one with it: $(diff "$w.tree" "$w.nofolder")"
  grep -qF 'F1 [inside the diff; proof line: match]' "$w.first" && grep -qF 'F4 [outside the diff; proof line: differs]' "$w.first" \
    && grep -qF '    2: R2' "$w.first" && grep -qF '    2: F2' "$w.first" && grep -qF '    2: l2' "$w.first" && grep -qF '    2: T2' "$w.tree" \
    || fail "the judge's message for the review $(cat "$w.review") lacks a proof word or the ruling, fix, HEAD or staged lines of a.txt:2: $(cat "$w.first")"
}

# Bug: the Board reads a card's reviewed lines on demand, as the snapshot leaves them out: history excerpts gives
# another card's, or leaves out which review kept each (its line's time, the Board's review step's at), so an earlier
# review shows a later one's lines at the same place. The reader is called on record lines alone.
# Bug it catches too (#2530 D4): its step list leaves out a step's start or the seconds its code reload took
# (reloadSec), or gives another card's; a start line written before reloadSec has it null, not 0.
t_exdetail() {
  setup '[]'
  jq -c . >> "$ST/cards.jsonl" <<'EOF'
{"card":"c1","issue":5,"step":"start","time":"2026-01-01T00:00:30Z","of":"build"}
{"card":"c1","issue":5,"step":"review","time":"2026-01-01T00:01:00Z","reason":"","excerpts":[{"at":"a.sh:2","side":"new","from":2,"lines":["x"]}]}
{"card":"c2","issue":6,"step":"start","time":"2026-01-01T00:01:10Z","of":"build","reloadSec":9}
{"card":"c1","issue":5,"step":"start","time":"2026-01-01T00:01:20Z","of":"fix","reloadSec":0}
{"card":"c2","issue":6,"step":"review","time":"2026-01-01T00:01:30Z","reason":"","excerpts":[{"at":"b.sh:1","side":"new","from":1,"lines":["y"]}]}
{"card":"c1","issue":5,"step":"fix","reason":""}
{"card":"c1","issue":5,"step":"start","time":"2026-01-01T00:01:50Z","of":"review","reloadSec":12.345}
{"card":"c1","issue":5,"step":"review","time":"2026-01-01T00:02:00Z","reason":"","excerpts":[{"at":"a.sh:2","side":"new","from":2,"lines":["z"]}]}
EOF
  [ "$(loop history excerpts c1 | jq -c '[.card, (.excerpts | map([.review, .at, .lines[0]]))]')" = '["c1",[["2026-01-01T00:01:00Z","a.sh:2","x"],["2026-01-01T00:02:00Z","a.sh:2","z"]]]' ] \
    || fail "history excerpts does not give the card's reviewed lines with the review that kept each: $(loop history excerpts c1)"
  [ "$(loop history excerpts c1 | jq -c '.steps')" = '[{"of":"build","time":"2026-01-01T00:00:30Z","reloadSec":null},{"of":"fix","time":"2026-01-01T00:01:20Z","reloadSec":0},{"of":"review","time":"2026-01-01T00:01:50Z","reloadSec":12.345}]' ] \
    || fail "history excerpts does not list c1's step starts, oldest first, each with its reloadSec: $(loop history excerpts c1)"
  [ "$(loop history excerpts c9)" = '{"card":"c9","excerpts":[],"steps":[]}' ] || fail "a card with no reviewed lines is not an empty list: $(loop history excerpts c9)"
}

# Bug (#2530 follow-up): once the archive run moves a finished card's lines to the monthly archive (cards-YYYY-MM and
# retried-YYYY-MM), history excerpts reads the live records alone and gives the card no steps and no excerpts. The
# card's id is of 2026-02 and its lines are in the 2026-03 files (a card's lines go to the month of its last line).
t_exdetailarchived() {
  local c=c20260228T230000-x-0
  setup '[]'; mkdir -p "$ST/archive"
  printf '%s\n' "{\"card\":\"$c\",\"step\":\"start\",\"time\":\"2026-02-28T23:00:30Z\",\"of\":\"build\",\"reloadSec\":0}" \
    | gzip -c > "$ST/archive/retried-2026-03.jsonl.gz"
  printf '%s\n' "{\"card\":\"$c\",\"step\":\"start\",\"time\":\"2026-03-01T00:00:30Z\",\"of\":\"review\",\"reloadSec\":4.5}" \
    "{\"card\":\"$c\",\"step\":\"review\",\"time\":\"2026-03-01T00:01:00Z\",\"reason\":\"\",\"excerpts\":[{\"at\":\"a.sh:2\",\"side\":\"new\",\"from\":2,\"lines\":[\"x\"]}]}" \
    | gzip -c > "$ST/archive/cards-2026-03.jsonl.gz"
  [ "$(loop history excerpts "$c" | jq -c '[(.excerpts | map([.review, .at])), .steps]')" = '[[["2026-03-01T00:01:00Z","a.sh:2"]],[{"of":"build","time":"2026-02-28T23:00:30Z","reloadSec":0},{"of":"review","time":"2026-03-01T00:00:30Z","reloadSec":4.5}]]' ] \
    || fail "history excerpts $c loses the archived card's steps or excerpts: $(loop history excerpts "$c")"
}

# Self-heals list, of #2903's cold fallback. Bug it catches: history reviews read the live and retried records alone,
# so once the archive run moved a landed card's lines to the monthly archive it gave `reviews: []` and lost the stop
# of its loopend line. The card's id is of 2026-02 and its lines are in the 2026-03 file.
t_revdetailarchived() {
  local c=c20260228T230000-x-0
  setup '[]'; mkdir -p "$ST/archive"
  printf '%s\n' "{\"card\":\"$c\",\"step\":\"review\",\"time\":\"2026-03-01T00:01:00Z\",\"result\":\"NO-GO\",\"reason\":\"[P2] a.sh:2 a leak\"}" \
    "{\"card\":\"$c\",\"step\":\"loopend\",\"time\":\"2026-03-01T00:02:00Z\",\"result\":\"ok\",\"stop\":\"new-p2\",\"pass\":1,\"rounds\":0}" \
    | gzip -c > "$ST/archive/cards-2026-03.jsonl.gz"
  [ "$(loop history reviews "$c" | jq -c '.reviews | map([.time, .verdict, .loopEnd])')" = '[["2026-03-01T00:01:00Z","NO-GO",{"stop":"new-p2","own":1,"rounds":0}]]' ] \
    || fail "history reviews $c loses the archived card's review or its loop's end: $(loop history reviews "$c")"
}

# #2032 D4. Bugs: history reviews gives another card's reviews, numbers them other than the track does, loses the
# judge's sort, effect or reason of a finding (or its order in the review), gives a review the judge did not read no
# findings (its [P<n>] lines are them), drops an answer's id or its first round and line, or drops bookSec. The reader is called on
# record lines alone: three reviews of c1, one of another card between them.
t_revdetail() {
  setup '[]'
  jq -c . >> "$ST/cards.jsonl" <<'EOF'
{"card":"c1","issue":5,"step":"review","time":"2026-01-01T00:01:00Z","result":"NO-GO","bookSec":2.5,"reason":"[P1] a.sh:2 x is lost\n[P3] b.sh:1 a name","judge":{"accepted":[{"n":1,"finding":"[P1] a.sh:2 x is lost","reason":"real","cost":"small","effect":"harm"}],"declined":[{"n":2,"finding":"[P3] b.sh:1 a name","reason":"claim wrong: it is used"}]}}
{"card":"c2","issue":6,"step":"review","time":"2026-01-01T00:01:30Z","result":"NO-GO","reason":"[P0] z.sh:1 other card"}
{"card":"c1","issue":5,"step":"fix","reason":""}
{"card":"c1","issue":5,"step":"review","time":"2026-01-01T00:02:00Z","result":"NO-GO","reason":"[P2] c.sh:4 a leak","tail":"[P2] c.sh:4 a leak\nOUTSIDE: [P2] d.sh:9 old bug (judge: not this change)","judge":{"accepted":[{"n":2,"finding":"[P2] c.sh:4 a leak","reason":"leaks","cost":"small","effect":"cleanup"}],"declined":[],"outside":[{"n":1,"finding":"[P2] d.sh:9 old bug","reason":"not this change","effect":"harm"}],"selfheals":[{"n":3,"finding":"[P3] e.sh:1 a doc","reason":"drift","effect":"docs drift","outside":true}]},"answers":[{"id":"E1","answer":"[P1] a.sh:2 x is lost","first":{"round":1,"at":"a.sh:2","line":"[P1] a.sh:2 x is lost"}}]}
{"card":"c1","issue":5,"step":"fix","reason":""}
{"card":"c1","issue":5,"step":"review","time":"2026-01-01T00:03:00Z","result":"NO-GO","reason":"[P1] a.sh:2 x is still lost\nEARLIER: E1 holds\nnot a finding","stop":"max-reviews","pass":3,"rounds":2,"judge":{"failed":"the judge call failed"},"answers":[{"id":"E1","answer":"holds","first":{"round":1,"at":"a.sh:2","line":"[P1] a.sh:2 x is lost"}}]}
EOF
  local r
  r=$(loop history reviews c1) || fail "history reviews c1 failed: $r"
  [ "$(jq -c '[.card, (.reviews | map([.round, .time, .verdict]))]' <<<"$r")" = '["c1",[[1,"2026-01-01T00:01:00Z","NO-GO"],[2,"2026-01-01T00:02:00Z","NO-GO"],[3,"2026-01-01T00:03:00Z","NO-GO"]]]' ] \
    || fail "history reviews c1 does not give c1's three reviews alone, numbered from 1: $r"
  [ "$(jq -c '.reviews[0].findings' <<<"$r")" = '[{"text":"[P1] a.sh:2 x is lost","sort":"accepted","effect":"harm","reason":"real"},{"text":"[P3] b.sh:1 a name","sort":"declined","effect":null,"reason":"claim wrong: it is used"}]' ] \
    || fail "history reviews c1: review 1 does not give the judge's accepted and declined findings with their sort, effect and reason: $r"
  [ "$(jq -c '.reviews[1].findings | map([.text, .sort, .effect, .reason])' <<<"$r")" = '[["[P2] d.sh:9 old bug","outside","harm","not this change"],["[P2] c.sh:4 a leak","accepted","cleanup","leaks"],["[P3] e.sh:1 a doc","selfheals","docs drift","drift"]]' ] \
    || fail "history reviews c1: review 2 does not give its outside, accepted and selfheals findings in the review's order: $r"
  [ "$(jq -c '.reviews[2].findings' <<<"$r")" = '[{"text":"[P1] a.sh:2 x is still lost","sort":null,"effect":null,"reason":null}]' ] \
    || fail "history reviews c1: review 3, with no judge record, does not give its [P<n>] lines with sort null: $r"
  [ "$(jq -c '.reviews | map(.answers)' <<<"$r")" = '[[],[{"id":"E1","answer":"[P1] a.sh:2 x is lost","first":{"round":1,"line":"[P1] a.sh:2 x is lost"}}],[{"id":"E1","answer":"holds","first":{"round":1,"line":"[P1] a.sh:2 x is lost"}}]]' ] \
    || fail "history reviews c1 does not give each review's answers with their id, answer and first round and line: $r"
  [ "$(jq -c '.reviews | map(.loopEnd)' <<<"$r")" = '[null,null,{"stop":"max-reviews","own":3,"rounds":2}]' ] \
    || fail "history reviews c1 does not give the loop's end on the review that ended it alone: $r"
  # Bug: history reviews dropped the review line's bookSec (bookstamp(), lib/records.sh), or gave one to a line with none.
  [ "$(jq -c '.reviews | map(.bookSec)' <<<"$r")" = '[2.5,null,null]' ] \
    || fail "history reviews c1 does not give review 1's bookSec 2.5, and null on the reviews whose line has none: $r"
  [ "$(loop history reviews c9)" = '{"card":"c9","reviews":[]}' ] || fail "history reviews c9, a card with no review, is not an empty list: $(loop history reviews c9)"
}

# Bug: a review that reuses an earlier one (reusable(), lib/review.sh) runs no judge, so its line has reused (the time of
# the review it reuses) and no judge field: history reviews gave it no findings, not the judge's ruling it stands on.
# c7: review 1 is judged (a finding declined); review 2 reuses it; review 3 reuses review 2; review 4 reuses a time no
# review of c7 has (its [P<n>] lines). Another card's review at review 1's time, with another ruling, is not taken.
t_revdetailreused() {
  setup '[]'
  jq -c . >> "$ST/cards.jsonl" <<'EOF'
{"card":"c8","issue":8,"step":"review","time":"2026-01-01T00:01:00Z","result":"NO-GO","reason":"[P0] z.sh:1 other","judge":{"accepted":[{"n":1,"finding":"[P0] z.sh:1 other","reason":"other card","effect":"harm"}],"declined":[]}}
{"card":"c7","issue":7,"step":"review","time":"2026-01-01T00:01:00Z","result":"GO","reason":"[P1] a.txt:2 wrong word","judge":{"accepted":[],"declined":[{"n":1,"finding":"[P1] a.txt:2 wrong word","reason":"claim wrong: the word is right"}]}}
{"card":"c7","issue":7,"step":"review","time":"2026-01-01T00:02:00Z","result":"GO","reason":"[P1] a.txt:2 wrong word","reused":"2026-01-01T00:01:00Z"}
{"card":"c7","issue":7,"step":"review","time":"2026-01-01T00:03:00Z","result":"GO","reason":"[P1] a.txt:2 wrong word","reused":"2026-01-01T00:02:00Z"}
{"card":"c7","issue":7,"step":"review","time":"2026-01-01T00:04:00Z","result":"NO-GO","reason":"[P2] b.txt:1 gone","reused":"2026-01-01T00:00:30Z"}
EOF
  local r d='[{"text":"[P1] a.txt:2 wrong word","sort":"declined","effect":null,"reason":"claim wrong: the word is right"}]'
  r=$(loop history reviews c7) || fail "history reviews c7 failed: $r"
  [ "$(jq -c '.reviews | map(.findings)' <<<"$r")" = "[$d,$d,$d,[{\"text\":\"[P2] b.txt:1 gone\",\"sort\":null,\"effect\":null,\"reason\":null}]]" ] \
    || fail "history reviews c7: a reused review (or a reuse of one) does not give the judge's declined finding and reason of the review it reuses, or one that reuses no review of c7 does not give its own [P<n>] lines: $r"
}

# Self-heals list, of #2744. Bug it catches: the card records got a `land refused` and a `fit` line, but no
# `conveyor.sh history` selector printed a card's record lines, so neither line could be read there. c7 has a refused
# landing and a fit; c8's line between them is not c7's; c9 has no line, so it prints nothing. Review E1: a retry
# copies an archived card's lines to the retried file, so the refusal and fit, archived, came again after them from
# retried.jsonl, out of time order; here they are in both, and a later live line follows.
t_histrecords() {
  setup '[]'; mkdir -p "$ST/archive"
  local r c7='[{"card":"c7","issue":7,"step":"land","time":"2026-01-01T00:01:00Z","result":"refused","reason":"stale","sec":4},{"card":"c7","issue":7,"step":"fit","time":"2026-01-01T00:03:00Z","result":"ok","fitKind":"clean","sec":1},{"card":"c7","issue":7,"step":"start","time":"2026-01-01T00:05:00Z","result":"ok"}]'
  jq -c '.[0], {card: "c8", issue: 8, step: "land", time: "2026-01-01T00:02:00Z", result: "refused", reason: "turn", sec: 2}, .[1]' <<<"$c7" \
    | tee -a "$ST/retried.jsonl" | gzip -c > "$ST/archive/cards-2026-01.jsonl.gz"
  jq -c '.[2]' <<<"$c7" >> "$ST/cards.jsonl"
  r=$(loop history records c7) || fail "history records c7 failed: $r"
  [ "$(jq -sc . <<<"$r")" = "$c7" ] || fail "history records c7 does not print c7's land refused, fit and start lines alone, each once, oldest first: $r"
  r=$(loop history records c9) && [ -z "$r" ] || fail "history records c9, a card with no line, does not print nothing: $r"
}

# Review follow-up of the card above. Bug it catches: `conveyor.sh history <card id>` had no case for a card id, so it
# printed usage and exited 2 even after the card recorded two fits, and its fit lines could not be read there. A word
# that is not a card id still gets the usage and exit 2.
t_histcardid() {
  setup '[]'
  local r c='c20261205T110009-demo-0' l='[{"card":"c20261205T110009-demo-0","issue":0,"step":"fit","time":"2026-01-01T00:01:00Z","result":"ok","fitKind":"clean","sec":1},{"card":"c20261205T110009-demo-0","issue":0,"step":"fit","time":"2026-01-01T00:03:00Z","result":"ok","fitKind":"clean","sec":2}]'
  jq -c '.[]' <<<"$l" >> "$ST/cards.jsonl"
  r=$(loop history "$c") || fail "history $c exited $? after two fits: $r"
  [ "$(jq -sc . <<<"$r")" = "$l" ] || fail "history $c does not print its two fit lines, oldest first: $r"
  # Review E1: a card id of the right form with no record line prints nothing and exits 0, as `history records` does.
  r=$(loop history c20261205T110009-demo-9 2>&1) && [ -z "$r" ] || fail "history c20261205T110009-demo-9, a card id with no line, does not print nothing and exit 0: $r"
  r=$(loop history nocard 2>&1); [ $? = 2 ] && [[ $r == usage:* ]] || fail "history nocard, not a card id, does not print usage and exit 2: $r"
}
