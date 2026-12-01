# SPDX-License-Identifier: Apache-2.0
# Case helpers from lintgate.test.sh that other case files use too: each file that uses one sources this file.

# The case's main ($R, setup with <issues json>) with the stub linter $STUB/lint as the pack's one lint command, on
# *.txt and *.md files (each given to it): it notes each run in $STUB/lint-args and prints `<file>:<n>: E1 a bad word`
# for each line holding BAD; exit 1 with a finding, else 0. <run> (default `$L {files}`) is the command, $L in it the
# stub linter.
gatesetup() { # <issues json> [<run>]
  setup "$1"
  printf '%s\n' 'echo "run $*" >> "$STUB/lint-args"; r=0' \
    'for f; do n=0; while IFS= read -r l; do n=$((n + 1)); [[ $l != *BAD* ]] || { echo "$f:$n: E1 a bad word"; r=1; }; done < "$f"; done; exit $r' \
    > "$STUB/lint" || fail "the stub linter"
  tune --arg l "bash $STUB/lint" --arg r "${2:-\$L {files\}}" '.lint = {commands: [{files: ["*.txt", "*.md"], run: ($r | gsub("\\$L"; $l))}]}'
}
# Every session of card #7 is $STUB/build: a lint fix session (its brief holds the heading of LINTFIX) runs <lint fix>,
# a review fix session (FIX's heading) <review fix>, a rebuild (a landing conflict) <rebuild>, and the build <build>.
# Each notes its kind in $STUB/did.
gatesessions() { # <build> <lint fix> [<review fix>] [<rebuild>]
  printf '%s\n' "if grep -q '^# Lint findings: fix them' \"\$STUB/brief\"; then echo lintfix >> \"\$STUB/did\"; $2" \
    "elif grep -q '^# Reviewer findings' \"\$STUB/brief\"; then echo fix >> \"\$STUB/did\"; ${3:-:}" \
    "elif grep -q '^# \(Landing conflict\|Main moved\)' \"\$STUB/brief\"; then echo rebuild >> \"\$STUB/did\"; ${4:-:}" \
    "else echo build >> \"\$STUB/did\"; $1; fi" > "$STUB/build"
}
did() { paste -sd' ' "$STUB/did" 2>/dev/null; }

# The landing gate's card #7: the build adds a line and a BAD line to a.txt, which the lint command finds only in a tree that holds
# gone.txt, so the review gate passes it. The card's first test run puts gone.txt on main, so the merge onto main
# brings the finding to the landing gate. The lint fix runs <lint fix>; review 1 is a GO, review 2 <review 2>.
# gone.txt is the command's trigger, as a file that changes its result is: main changes none of the card's files, and a
# trigger it changes is what keeps the landing gate's earlier pass from standing (lintstands()).
landgate() { # <lint fix> <review 2> [<build>]
  gatesetup "[$(issue 7 2026-01-01)]" '[ ! -e gone.txt ] || $L {files}'; tune '.lint.commands[0].triggers = ["gone.txt"]'
  echo "$GO" > "$STUB/review.1"; printf '%s\n' "$2" > "$STUB/review.2"
  gatesessions "${3:-echo seven >> a.txt; echo BAD >> a.txt}" "$1"
  echo '[ -e "$STUB/moved" ] || { : > "$STUB/moved"; echo gone > "$R/gone.txt"; git -C "$R" add gone.txt; git -C "$R" commit -qm "main moves"; }' >> "$STUB/test-cmd"
}
