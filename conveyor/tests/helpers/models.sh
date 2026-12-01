# SPDX-License-Identifier: Apache-2.0
# Case helpers from models.test.sh that other case files use too: each file that uses one sources this file.

# An engine function called alone in the engine shell, as `conveyor.sh <command>` loads it (the libraries
# commands/<command>.sh sources), with no loop run: a case about one function (the review, a session's route, doctor's
# route lines) pays for that function, not for a whole card around it.
modelsengine() { # <run|doctor|snapshot> <the engine command>
  mkdir -p "$T/$CASE/cards"
  # shellcheck source=/dev/null # the command's libraries, by its . lines or its SNAPLIBS list (commands/snapshot.sh)
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep -e '^\. "\$HERE/lib/' -e '^SNAPLIBS=' "$SRC/commands/$1.sh")" \
    && for l in ${SNAPLIBS-}; do . "$HERE/lib/$l.sh" || exit 1; done && names && eval "$2" )
}

# A worktree of main, cards/c$n, with the build's change staged, as a card's review step finds it (engine code).
# shellcheck disable=SC2016 # expanded in the engine shell (modelsengine)
RVWT='w=$CARDS/c$n && git -C "$MAIN" worktree add -q --detach "$w" && echo two >> "$w/a.txt" && git -C "$w" add a.txt'
# reviewed() alone, as a card's review step calls it, on that worktree: what it prints, then a line of its exit and the
# verdict it left (rc=<exit> <verdict>). With fix, the review after a fix round follows, as a card's next review is
# given it: that round's diff in <worktree>.rounds and its re-review section (donewhen.sh rereview()) in the brief.
rvcall() { # <n> [fix]
  # shellcheck disable=SC2016 # expanded in the engine shell (modelsengine)
  modelsengine run "n=$1 f=${2:-}; $RVWT"' && { reviewed "$w" "# Issue: body of the issue"; echo "rc=$? $(verdict "$w.review" 2>/dev/null)"; } \
    && { [ -z "$f" ] || { mkdir -p "$w.rounds" && git -C "$w" diff --cached > "$w.rounds/1.diff" && : > "$w.rounds/findings.jsonl" \
      && b="# Issue: body of the issue

$(rereview "c$n" "$w" 1)" && { reviewed "$w" "$b"; echo "rc=$? $(verdict "$w.review" 2>/dev/null)"; }; }; }'
}
