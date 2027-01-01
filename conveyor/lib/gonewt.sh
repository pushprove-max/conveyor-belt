# SPDX-License-Identifier: Apache-2.0
# Sourced by lib/run.sh.
# The worktree of a card whose process is gone, made ready for block() to keep (revive(), and run() for a card of its
# own). Stopped in its tests, the passes of its run so far are kept for its next run (keptadd(), rerunlist()).
# `retry` (endcard()) and the loop (turnended(), revive()) can end the same card at once: it holds the card's block lock (<cards>/<card>.block, block()) from its look at the worktree to its end, so no block() reads the worktree while it does.
# Each git command in the worktree runs under timeout WTGITWAIT (gonegit()): one that does not end is stopped and
# named on stderr, the git commands after it are not run, nothing is kept, and it fails with 3, GONEHUNG set to that
# git subcommand (endcard(), lib/stuck.sh, then blocks the card with its work left in the worktree). Bug: a git call in
# the worktree that never ended kept `shut` waiting for good.
WTGITWAIT=60
gonegit() { # <worktree> <git subcommand and its arguments>: git's output; fails with 124 when it does not end in GITWAIT s (WTGITWAIT when unset; cardgit(), lib/cardgit.sh, sets STUCK)
  local w=$1 rc lim=${GITWAIT:-$WTGITWAIT}; shift
  timeout "$lim" git -C "$w" "$@" 2>/dev/null 8>&-; rc=$? # 8>&-: timeout runs the git binary, not the git() wrapper (conveyor.sh) that keeps the loop's run lock from it
  [ "$rc" != 124 ] || echo "conveyor: git -C $w $* did not end in $lim s; it was stopped" >&2
  return "$rc"
}
gonewt() { # <card> <worktree> <its last step>
  local c=$1 wt=$2 f bl rc=0 h='' ch='' t=''
  GONEHUNG=''
  { exec {bl}>>"$CARDS/$c.block" && flock "$bl"; } 2>/dev/null || { [ -z "${bl:-}" ] || exec {bl}>&-; bl=''; }
  if [ "$3" = test ] && [ -d "$wt" ] && [ -d "$wt.testlog" ] && f=$(testfails "$wt.test" 137); then
    h=$(gonegit "$wt" rev-parse -q --verify HEAD) || [ $? != 124 ] || GONEHUNG='rev-parse'
    [ -n "$GONEHUNG" ] || ch=$(set -o pipefail; gonegit "$wt" diff --cached --binary --no-renames HEAD | git hash-object --stdin) || [ $? != 124 ] || GONEHUNG='diff'
    [ -n "$GONEHUNG" ] || t=$(gonegit "$wt" write-tree) || [ $? != 124 ] || GONEHUNG='write-tree'
    if [ -n "$GONEHUNG" ]; then rc=3; else keptadd "$wt" 137 "$h"; rerunlist "$wt" "$ch" "$f" "$h" "$t" || rc=$?; fi
  fi; [ -z "$bl" ] || exec {bl}>&-; return $rc
}
# Before the loop's next pick, when picklost is set (the loop just started, or its last pick failed: turnpick(),
# lib/run.sh): each card picked and never started is blocked and given back, as revive() does for a card that named its
# process. The loop picks in its own shell, so here no pick of it is under way: an open card with no process of its
# own, that is not one of the loop's (mine), was lost when the loop itself picked it ($$: the pick ran out of time after
# its picked line), when its picker is gone, or when its line names no picker. One that names none and has a branch
# stays: a land-branch of an older engine can still be starting it, and nothing tells. Read under the records' lock, as
# partshut() (lib/partwait.sh) writes a picked line and its blocked line in one hold of it. Bug: such a card stayed open
# for good, its issue taken, and soloalone() (lib/testrun.sh) kept the Test step on for each later solo card.
pickslost() {
  local own='' rows c n p t
  [ -n "${picklost:-}" ] || return 0
  for p in "${!mine[@]}"; do own+="${mine[$p]% *}"$'\n'; done
  rows=$(set -o pipefail; locked recs | jq -rs "$CARDPROCJQ"'map(objects | select((.card | type) == "string")) | opencards
    | select([procline] == []) | first(.[] | select(.step == "picked")) | select(.pid != null or .branch == null)
    | [.card, .issue, .pid // 0, .started // ""] | @tsv') \
    || { echo "conveyor: the cards picked and never started could not be read; nothing is picked until they are" >&2; return 1; }
  while IFS=$'\t' read -r c n p t; do
    [ -n "$c" ] && ! grep -qxF "$c" <<<"$own" && { [ "$p" = "$$" ] || ! p_alive "$p" "$t"; } || continue
    ( block "$c" "$n" "$CARDS/$c" "$GONE" ) || continue # blocked meanwhile by another process: that one gives it back
    [ "$n" != 0 ] || n=$c
    if locked retry "$n"; then echo "conveyor: card $c was picked and never started; it is blocked, and $n is given back"
    else echo "conveyor: card $c was picked and never started; it is blocked, and was not given back: \`retry $n\` takes it again" >&2; fi
    stdbkeeps
  done <<<"$rows"
  picklost=''
}
# After revive(): each card not of the loop's own whose process was gone after its landed line with filing and before
# its filed or blocked line (a power cut while it filed its follow-ups; revive() skips a card that landed). It gets the
# blocked line with filing that a failed filing gets (landfile(), lib/cardland.sh), its review kept, and is not given
# back: it landed. Its lines are read again from the store once its process is gone, so a card that wrote its filed line
# since the loop's read stays. Bug: with no such line its filing never ended, so each issue that depends on it waited
# for good (filingnow(), DEPS in lib/prompts.sh). The follow-ups it filed before it stopped are withdrawn first, as a
# failed filing withdraws them (unfile(), lib/followups.sh). Bug: they stayed open and named on no card line, so an
# issue that depends on the card's issue could start before them.
FILINGGONE='the card landed, but its process was gone before it filed its follow-ups: the machine or the loop stopped. The findings are in the kept review'
revivefiling() { # <the loop's own cards, one a line>
  local c n p t rows open
  rows=$(recordask revivefiling </dev/null) || return 1
  while IFS=$'\t' read -r c n p t; do
    [ -n "$c" ] && ! grep -qxF "$c" <<<"$1" && ! p_alive "$p" "$t" || continue
    open=$(recordask filingopen "$c" </dev/null) || return 1
    [ "$open" = true ] || continue
    # The follow-ups it filed before it stopped (<card>.fucards), withdrawn as a failed filing's are. One not withdrawn
    # (GitHub down) leaves the card as it is, its filing open, so its dependents still wait; the loop tries again.
    unfile "$n" "$CARDS/$c.review" || { echo "conveyor: card $c landed, and its process was gone before it filed its follow-ups; a follow-up it filed could not be withdrawn, so its filing stays open until it is" >&2; continue; }
    ( BLOCKFILING=1 block "$c" "$n" "$CARDS/$c" "$FILINGGONE" ) || continue
    echo "conveyor: card $c landed, and its process was gone before it filed its follow-ups; it is blocked, its review kept"
    stdbkeeps
  done <<<"$rows"
}
