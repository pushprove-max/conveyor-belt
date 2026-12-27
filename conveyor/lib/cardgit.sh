# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The worktree, with a branch's tip merged in, before anything asks GitHub for the issue (splitcheck(), modelpick(), cardopen()): a stray staged change blocks the card at once, not when GitHub answers. go: ''.
cardtree() {
  err=$(git worktree add -q --detach "$wt" "refs/heads/$BRANCH" 2>&1) || { block "$c" "$n" "$wt" "worktree: $err"; return; }
  [ -z "$br" ] || err=$(git -C "$wt" merge -q --squash "$tip" 2>&1) \
    || { block "$c" "$n" "$wt" "worktree: branch $br does not merge into main as it stands; rebase it on main and land it again: ${err:0:400}"; return; }
  # A staged change in the new worktree of main (a checkout hook's), before a kept patch is applied (resumeplan()), is no work of this card: it stops.
  [ -n "$br" ] || err=$(git -C "$wt" diff --cached --name-only 2>&1) || { block "$c" "$n" "$wt" "worktree: the engine could not read the staged change of the new worktree: ${err:0:400}"; return; }
  [ -n "$br" ] || [ -z "$err" ] || { block "$c" "$n" "$wt" "worktree: the new worktree already holds a staged change that is no kept work of this issue: $(paste -sd ' ' - <<<"$err" | cut -c 1-400)"; return; }
  go=''
}

# A card's own git calls between its watched steps (`git add -A`, `git write-tree` in card(), lib/card.sh and
# lib/cardland.sh) under a time limit of STUCK seconds, as a step that makes no progress for that long is ended
# (watch(), lib/session.sh). Sourced by lib/card.sh.
# Bug: these calls ran with no time limit in the card's own process; one that hung (as the judge's write-tree did)
# held the card with no reason, its live record still that of the last watched step, so the loop's stuck check never
# ended it.
. "${BASH_SOURCE[0]%/*}/gonewt.sh" || return 1 # gonegit(): a git call in a worktree under a time limit

# Runs `git -C <worktree> <arguments>` under STUCK seconds (gonegit()): git's output and exit, 124 when it did not end.
# One that did not end leaves the reason in <worktree>.githung for cardhung(); each call first removes the one an
# earlier call left, so the file names this call's hang alone.
cardgit() { # <worktree> <git subcommand and its arguments>
  local w=$1 rc; shift
  rm -f "$w.githung"
  if [[ $# == 2 && $1 == add && $2 == -A && -f $w.mockup.html ]]; then
    local excludes=()
    mockupexcludes "$w" excludes
    set -- "$@" -- "${excludes[@]}"
  fi
  GITWAIT=$STUCK gonegit "$w" "$@"; rc=$?
  [ "$rc" != 124 ] || printf 'git %s did not end in %ss, so the engine stopped it\n' "$*" "$STUCK" > "$w.githung"
  return "$rc"
}
# Stages the whole worktree (cardgit() add -A) and says whether a change is staged (`diff --cached --quiet`, with
# <diff arguments>): exit 0 when one is (or diff failed some other way, as before), 1 when none is, the stage failed,
# or either call did not end (its reason in <worktree>.githung, which the caller asks cardhung() about).
# Bug: `add -A && ! cardgit diff` read a diff that did not end (124) as a change, so no caller asked cardhung().
cardchange() { # <worktree> [<diff arguments>]
  local rc
  cardgit "$1" add -A || return 1
  cardgit "$1" diff --cached --quiet "${@:2}"; rc=$?
  [ "$rc" != 0 ] && [ "$rc" != 124 ]
}
# After a cardgit() call that failed: when it did not end (<worktree>.githung), blocks the card with that reason after
# <step> and returns 0; else returns 1, and the caller goes on as for any failed git call.
cardhung() { # <card> <issue> <worktree> <step, as the reason names it: build, review 2, fix>
  local why
  [ -s "$3.githung" ] || return 1
  why=$(<"$3.githung"); rm -f "$3.githung"
  # BLOCKLEAVE: block() runs no more git in a worktree whose git did not end (its own `git add -A` had no time limit
  # and could hang there in turn); the work stays in the worktree, as endcard() (lib/stuck.sh) leaves it.
  BLOCKLEAVE=1 block "$1" "$2" "$3" "$4: $why"; return 0
}
