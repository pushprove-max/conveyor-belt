#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card's own git calls between its watched steps (cardgit(), cardhung(), lib/cardgit.sh) under the
# pack's `tunables.stuck`: one that hangs is stopped and blocks the card with a reason that names it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"

# Bug it catches: the card's `git write-tree` after the judge ran in the card's own process with no time limit; one
# that hung held the card with no reason that named it. Here the review is a NO-GO, its judge accepts the finding, and
# the fix step's first write-tree (card.sh cardfix(), as the fix step's start line is written) never ends: the card is
# blocked within `stuck` seconds of it (and some slack for load), with a reason that names `git write-tree`, the hung
# git is gone, and `retry --fresh` takes the blocked card. reviewPause is 20 s, so the loop's own stuck check
# (stuckcard(), lib/run.sh: after stuck and reviewPause) comes later: before the fix it was the one that ended the
# card, at 22 s, with a reason that does not name the git call.
t_cardgithang() {
  local g s b h
  judging "[$(issue 7 2026-01-01)]"; tune '.tunables.stuck = 2 | .tunables.reviewPause = 20'; mkdir -p "$T/$CASE/bin"; export PATH=$T/$CASE/bin:$PATH
  printf '%s\n' '[P1] a.txt:1 wrong word' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo 'F1 ACCEPT: the word is wrong. Cost to every card: none' > "$STUB/judge.1"
  g=$(command -v git) || fail "git is not on PATH"
  # The stand-in hangs the first `git -C <card worktree> write-tree` once the judge's CLI has run ($STUB/judges, the
  # judge stub's) and the fix step's start line is written, keeping its pid and when it began, and whether it got the
  # loop's run lock (fd 8, $STUB/fd8); it notes each `git -C <card worktree> add` after that hang ($STUB/addafter); every
  # other git call is the real git's.
  { echo '#!/usr/bin/env bash'; printf 'cj=%q\n' "$ST/cards.jsonl"; cat <<'EOF'
[ ! -e "$STUB/hung" ] || [ "${1:-}" != -C ] || [[ ${2:-} != "$CONVEYOR_CARDS"/* ]] || [ "${3:-}" != add ] || echo "$*" >> "$STUB/addafter"
if [ $# = 3 ] && [ "$1" = -C ] && [ "$3" = write-tree ] && [[ $2 == "$CONVEYOR_CARDS"/* ]] && [ -s "$STUB/judges" ] && [ ! -e "$STUB/hung" ] \
  && jq -e 'select(.step == "start" and .of == "fix")' "$cj" > /dev/null 2>&1; then
  echo "$$ $EPOCHSECONDS" > "$STUB/hung"; { : >&8; } 2>/dev/null && echo "$$" > "$STUB/fd8"
  exec sleep 300 # sleep: a write-tree that hangs, stopped by cardgit()'s time limit
fi
EOF
    printf 'exec %q "$@"\n' "$g"; } > "$T/$CASE/bin/git" && chmod +x "$T/$CASE/bin/git" || fail "the git stand-in could not be written"
  s=$SECONDS
  loop run > "$STUB/log" 2>&1 # loop: the hang is in card()'s fix step after the review's judge, which no stage checkpoint reaches with a judge that ran
  [ -s "$STUB/hung" ] || fail "no write-tree ran in the fix step after the judge: $(st '"\(.step) \(.of // "") \(.result) \(.reason[0:300])"' | tr '\n' ,)"
  [ $((SECONDS - s)) -lt "$(loadlimit 45)" ] || fail "the card's hung git write-tree was not stopped: the run took $((SECONDS - s)) s"
  ! kill -0 "$(cut -d' ' -f1 "$STUB/hung")" 2>/dev/null || fail "the hung git write-tree (pid $(cut -d' ' -f1 "$STUB/hung")) still runs after the card blocked"
  [ "$(st 'select(.issue == 7 and .step == "blocked") | .reason' | grep -cxF 'fix: git write-tree did not end in 2s, so the engine stopped it')" = 1 ] \
    || fail "the card was not blocked once with a reason that names the hung git write-tree: $(st 'select(.issue == 7) | "\(.step) \(.result) \(.reason[0:200])"' | tr '\n' ,)"
  h=$(cut -d' ' -f2 "$STUB/hung"); b=$(st 'select(.issue == 7 and .step == "blocked") | .time | fromdate')
  [ $((b - h)) -lt "$((2 + $(loadlimit 5)))" ] || fail "the card blocked $((b - h)) s after its git write-tree hung, not within stuck (2 s) and the slack for load"
  b=$(st 'select(.issue == 7 and .step == "blocked") | .card')
  [ ! -e "$T/$CASE/cards/$b.githung" ] || fail "the hang's reason file was left beside the blocked card's worktree"
  # Bug it catches: block() staged the worktree again with its own `git add -A`, with no time limit, in the worktree
  # whose git had just hung (cardhung() now blocks with BLOCKLEAVE), so the card could hang there with no reason.
  [ ! -s "$STUB/addafter" ] || fail "a git add ran in the card's worktree after its git write-tree hung: $(cat "$STUB/addafter")"
  [ -d "$T/$CASE/cards/$b" ] || fail "the blocked card's worktree, which holds its work, was not left in place"
  # Bug it catches: the timed git ran with the loop's run lock (fd 8) open, as timeout runs the git binary, not the
  # git() wrapper (conveyor.sh) that closes it; a hung git then held the lock.
  [ ! -e "$STUB/fd8" ] || fail "the card's timed git write-tree (pid $(cat "$STUB/fd8")) got the loop's run lock, fd 8"
  loop retry 7 --fresh > "$STUB/retry" 2>&1 || fail "retry 7 --fresh did not take the card blocked by the hung git: $(cat "$STUB/retry")"
  [ -z "$(st "select(.card == \"$b\") | .card")" ] || fail "retry 7 --fresh left the blocked card $b on the belt: $(cat "$STUB/retry")"
}

# Bug it catches: a hang's reason file left by an earlier call (a card ended before cardhung() read it) made a later
# git call that failed for another reason block the card as hung. cardgit() removes it first: a git call that fails
# at once (no repository) leaves no reason file, cardhung() blocks nothing and says so (1), and git's exit stays.
t_cardgitstale() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/cards/w"
  echo 'git write-tree did not end in 2s, so the engine stopped it' > "$T/$CASE/cards/w.githung"
  fx_in 'block() { echo "blocked: $*"; }; cardgit "$CARDS/w" write-tree; echo "rc=$?"; cardhung c 7 "$CARDS/w" fix; echo "hung=$?"'
  [ "$(grep -E '^(rc|hung|blocked)' "$T/$CASE/run.out" | tr '\n' ' ')" = 'rc=128 hung=1 ' ] && [ ! -e "$T/$CASE/cards/w.githung" ] \
    || fail "cardgit write-tree outside a repository, with a stale hang file, then cardhung: not git's exit and no block: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a rebuild after a landing conflict that left no change has the reviewed change only in the patch the
# landing saved beside the worktree (<worktree>.patch, .base). When the `git add -A` after that rebuild hung, the card
# was blocked with its worktree left (BLOCKLEAVE), and block() deleted that patch with the worktree's other files: the
# card's work was gone. Here the rebuild changes nothing and that add -A never ends: the card is blocked with a reason
# that names it, the hung git is gone, and the reviewed patch stays beside the worktree that is left.
t_cardgitempty() {
  local g p
  rebasesetup 12; tune '.tunables.stuck = 2'; echo ': > "$STUB/rebuilt"' > "$STUB/rebuild"
  g=$(command -v git) || fail "git is not on PATH"; mkdir -p "$T/$CASE/bin"
  # The stand-in hangs the first `git -C <card worktree> add -A` run under a time limit (cardgit()'s, its parent
  # timeout, by the basename of its command) after the rebuild ran ($STUB/rebuilt), keeping its pid; every other git
  # call is the real git's.
  { echo '#!/usr/bin/env bash'; cat <<'EOF'
if [ $# = 4 ] && [ "$1" = -C ] && [[ $2 == "$CONVEYOR_CARDS"/* ]] && [ "$3 $4" = 'add -A' ] && [ -e "$STUB/rebuilt" ] && [ ! -e "$STUB/hung" ] \
  && c=$(ps -o comm= -p "$PPID" 2>/dev/null) && [ "${c##*/}" = timeout ]; then
  echo "$$" > "$STUB/hung"
  exec sleep 30 # sleep: an add -A that hangs, stopped by cardgit()'s time limit
fi
EOF
    printf 'exec %q "$@"\n' "$g"; } > "$T/$CASE/bin/git" && chmod +x "$T/$CASE/bin/git" || fail "the git stand-in could not be written"
  # Bug it catches: macOS's `ps -o comm=` prints the path of the executable (Homebrew's timeout, which p_path() puts
  # first), not its bare name, so a stand-in that compared the bare name never hung there. This ps prints that path
  # form on every host; the engine itself reads no `ps -o comm=`.
  p=$(command -v ps) || fail "ps is not on PATH"
  { echo '#!/usr/bin/env bash'; printf 'c=$(%q "$@") || exit\n' "$p"; cat <<'EOF'
if [ "$1 $2" = '-o comm=' ] && [[ $c != */* ]] && w=$(command -v "$c"); then echo "$w"; else echo "$c"; fi
EOF
  } > "$T/$CASE/bin/ps" && chmod +x "$T/$CASE/bin/ps" || fail "the ps stand-in could not be written"
  export PATH=$T/$CASE/bin:$PATH
  conflicted 12 'land1; go=end; landconflict'
  [ -s "$STUB/hung" ] || fail "no git add -A ran in the card's worktree after the rebuild: $(cat "$T/$CASE/run.out")"
  ! kill -0 "$(cat "$STUB/hung")" 2>/dev/null || fail "the hung git add -A (pid $(cat "$STUB/hung")) still runs after the card blocked"
  [ "$(st 'select(.issue == 12 and .step == "blocked") | .reason' | grep -cxF 'rebase: git add -A did not end in 2s, so the engine stopped it')" = 1 ] \
    || fail "the card was not blocked once with a reason that names the hung git add -A: $(st 'select(.issue == 12) | "\(.step) \(.result) \(.reason[0:200])"' | tr '\n' ,)"
  [ -d "$T/$CASE/cards/c7" ] && grep -qx '+two' "$T/$CASE/cards/c7.patch" && [ "$(cat "$T/$CASE/cards/c7.base")" = "$(git -C "$R" rev-parse HEAD~1)" ] \
    || fail "the reviewed patch was not left beside the card's worktree after its git add -A hung: $(ls "$T/$CASE/cards")"
}
