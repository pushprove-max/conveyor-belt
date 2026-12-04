# SPDX-License-Identifier: Apache-2.0
# Sourced by lib/run.sh.
# The worktree of a card whose process is gone, made ready for block() to keep (revive(), and run() for a card of its
# own). Stopped in its batch's tests (batch(), rebatch()): its worktree holds the batch's changes, not its own; its own
# goes back first, on the commit it was on; the batch run's .rerun (batchlist()) and .keptat (testlist.sh keptadd()) go, and its .testlog (tests()) gets
# a folder batch, or .lent stays where that cannot be made: block() keeps the log, and a later caller puts the change
# back again, never keeping its passes as the card's own. It fails, saying so, when its change cannot be put back: the card is left open, as block() would keep the batch's changes as its work.
# `retry` (endcard()) and the loop (turnended(), revive()) can end the same card at once: it holds the card's block lock (<cards>/<card>.block, block()) from its look at the worktree to its end, so no block() reads the worktree between one caller's reset and apply, sees no change, and removes the worktree and the .bpatch.
# Each git command in the worktree runs under timeout WTGITWAIT (gonegit()): one that does not end is stopped and
# named on stderr, the git commands after it are not run, nothing is kept, and it fails with 3, GONEHUNG set to that
# git subcommand (endcard(), lib/run.sh, then blocks the card with its work left in the worktree). Bug: a git call in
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
  if [ -s "$wt.lent" ] && [ -d "$wt" ]; then
    { gonegit "$wt" reset -q --hard "$(<"$wt.lent")" || { [ $? != 124 ] || GONEHUNG='reset'; false; }; } \
      && { gonegit "$wt" apply --index "$wt.bpatch" || { [ $? != 124 ] || GONEHUNG='apply'; false; }; } \
      && rm -f "$wt.rerun" "$wt.keptat" && { [ -d "$wt.testlog" ] && ! mkdir -p "$wt.testlog/batch" 2>/dev/null || rm -f "$wt.lent"; } || if [ -n "$GONEHUNG" ]; then rc=3; else
      echo "conveyor: card $c had an open record and its process was gone mid-batch, and its change could not be put back in its worktree; it is left open: its change is the patch $wt.bpatch on commit $(<"$wt.lent")"; rc=1; fi
  elif [ "$3" = test ] && [ -d "$wt" ] && [ -d "$wt.testlog" ] && [ ! -d "$wt.testlog/batch" ] && f=$(testfails "$wt.test" 137); then
    h=$(gonegit "$wt" rev-parse -q --verify HEAD) || [ $? != 124 ] || GONEHUNG='rev-parse'
    [ -n "$GONEHUNG" ] || ch=$(set -o pipefail; gonegit "$wt" diff --cached --binary --no-renames HEAD | git hash-object --stdin) || [ $? != 124 ] || GONEHUNG='diff'
    [ -n "$GONEHUNG" ] || t=$(gonegit "$wt" write-tree) || [ $? != 124 ] || GONEHUNG='write-tree'
    if [ -n "$GONEHUNG" ]; then rc=3; else keptadd "$wt" 137 "$h"; rerunlist "$wt" "$ch" "$f" "$h" "$t" || rc=$?; fi
  fi; [ -z "$bl" ] || exec {bl}>&-; return $rc
}
# After revive(): each card not of the loop's own whose process was gone after its landed line with filing and before
# its filed or blocked line (a power cut while it filed its follow-ups; revive() skips a card that landed). It gets the
# blocked line with filing that a failed filing gets (landfile(), lib/cardland.sh), its review kept, and is not given
# back: it landed. Its lines are read again from the store once its process is gone, so a card that wrote its filed line
# since the turn's read stays. Bug: with no such line its filing never ended, so each issue that depends on it waited
# for good (filingnow(), DEPS in lib/prompts.sh).
FILINGGONE='the card landed, but its process was gone before it filed its follow-ups: the machine or the loop stopped. The findings are in the kept review'
revivefiling() { # <the loop's own cards, one a line>
  local c n p t
  while IFS=$'\t' read -r c n p t; do
    [ -n "$c" ] && ! grep -qxF "$c" <<<"$1" && ! p_alive "$p" "$t" || continue
    ( set -o pipefail; stdb ask card "$c" 2>/dev/null | jq -se 'any(.[]; .step | IN("filed", "closed", "blocked")) | not' ) >/dev/null || continue
    ( BLOCKFILING=1 block "$c" "$n" "$CARDS/$c" "$FILINGGONE" ) || continue
    echo "conveyor: card $c landed, and its process was gone before it filed its follow-ups; it is blocked, its review kept"
    stdbkeeps
  done < <(jq -rs '[group_by(.card)[] | select(any(.[]; .step == "landed" and .filing == true) and all(.step | IN("filed", "closed", "blocked") | not))
      | map(select(.step == "worktree" and (.pid | type) == "number" and (.started | type) == "string")) | last | select(.)
      | [.card, .issue, .pid, .started] | @tsv] | .[]' < <(turncards) 2>/dev/null)
}
