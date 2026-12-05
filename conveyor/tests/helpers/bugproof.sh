# SPDX-License-Identifier: Apache-2.0
# Case helpers from bugproof.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# The control record's rule "Push when a card lands" off, after setup: no case here checks a push, and the push after a
# landing was about a seventh of a landing card's CPU (where the pack sets test.fileCommand, it runs the landing's test
# files before the push, pushtests(); with the default pack it runs none).
nopush() { jq -c '.rules.push = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record"; }

# bugproof.sh bugproof() called as card() calls it, on card c7 of #7 ($ISSUE, when set, is its issue json): its worktree on main
# runs <change>, staged, and main holds the <file> <content> pairs first (fx_wt). Each run on main runs
# $STUB/mainrun-cmd, which the case writes after setup. The check's exit is in $RC, its reason (BUGWHY) in $BW.
bugwt() { # <change> [<file> <content>]...
  local ISSUE=${ISSUE:-'{"number": 7}'}
  fx_wt "$@"
  fx_in 'bugproof c7 "$FXWT" "$ISSUE"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/bugwhy"; exit $r'
  BW=$(cat "$T/$CASE/bugwhy" 2>/dev/null)
}
# bugwt() on a change that fixes a.txt (adds `two`; runs $FIX in its place when set, `:` for no fix) and, unless
# <test> is empty, writes <test> into a.test.sh (or the file $TF names), which main holds as `true`; main holds the
# <file> <content> pairs too. Each run on main notes its folder and staged files in $STUB/mainran and runs that test
# file. $TUNE, when set, is a jq filter of the pack (tune); $LINKS, when set, is main's committed test links (linkset).
bugtest() { # <test> [<file> <content>]...
  local t=$1 tf=${TF:-a.test.sh}; shift
  setup '[]'
  [ -z "${TUNE:-}" ] || tune "$TUNE"
  [ -z "${LINKS:-}" ] || linkset "$LINKS"
  echo '{ pwd; git diff --cached --name-only; } >> "$STUB/mainran"; '"bash '$tf'" > "$STUB/mainrun-cmd"
  bugwt "${FIX-echo two >> a.txt}${t:+; mkdir -p \"\$(dirname '$tf')\"; printf '%s\n' '$t' > '$tf'}" a.test.sh true "$@"
}
# bugtest() on an issue whose body is <body>, with the new test <test>, which fails on main's code (the fix adds the
# line it greps for). RC and BW are the check's exit and reason.
bugerr() { # <body> <test>
  local ISSUE
  # shellcheck disable=SC2034 # ISSUE is read by bugwt(), which bugtest() calls
  ISSUE=$(jq -cn --arg b "$1" '{number: 7, body: $b}')
  bugtest "$2"
}

# bugwt() on a change that only rewords a comment of s.sh (`# an old word` becomes `# a new word`), on a main that holds
# s.sh and w.test.sh holding <test>; its issue's body is <body>. The run on main runs each file its CONVEYOR_TEST_RERUN
# list names as `fail`; with none, it selects nothing (its log says files=0), as a runner does for a comment-only
# change. Each run notes in $STUB/mainran its staged files, whether s.sh holds the fix and its fail lines.
commentwt() { # <test> <body>
  setup '[]'
  local ISSUE; ISSUE=$(jq -cn --arg b "$2" '{number: 7, body: $b}')
  cat > "$STUB/mainrun-cmd" <<'EOF'
n=0 r=0; while IFS=$'\t' read -r k f; do [ "$k" = fail ] || continue; n=$((n + 1)); bash "$f" || r=1; done < "${CONVEYOR_TEST_RERUN:-/dev/null}"
echo "staged: $(git diff --cached --name-only | tr '\n' ' ')fix: $(grep -c new s.sh) ran: $n" >> "$STUB/mainran"
[ $n != 0 ] || echo 'TESTRUN files=0 of=1' >> "$CONVEYOR_TEST_LOG/r"; exit $r
EOF
  bugwt "printf '#!/usr/bin/env bash\n# a new word\n' > s.sh" s.sh $'#!/usr/bin/env bash\n# an old word' w.test.sh "$1"
}
