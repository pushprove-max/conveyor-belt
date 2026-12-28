# SPDX-License-Identifier: Apache-2.0
# Case helpers from mainredproof.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/mainred.sh"

# Issue 181: the bug-card check of a main-red fix card (bugproof.sh redproof()) is main's own failing cases, not new tests. The
# fixture's cases: `a.test: one` and the file c.test, failing naming no case; each passes when ok.txt holds its name
# (`one`, `c.test`), a named case printing `ok <case>`; `rename:one` changes the name and `stop:one` ends the run
# before the result. The run on main is a runner that logs each file a `fail` line of its list names, as the test step's
# runner does, and keeps that list in $STUB/redlist. The fix card's entry holds both cases.
redsetup() { # <ok.txt on main, or nothing>
  redrunner "$1"
  local s; s=$(git -C "$R" rev-parse HEAD)
  eng 'mainred c1 "a.test: one" a.test '"$s"' && mainred c1 c.test c.test '"$s" || fail "the cases were not recorded"
}
# redsetup's fixture and run on main, with no entry in the main-red record. Run alone on a file (CONVEYOR_TEST_FILE,
# test.fileCommand), the runner runs that file's lines alone; a line naming no case runs the cases the file defines
# (its `t_<case>() {` lines), as a runner given a whole file does, or the file as one when it defines none.
redrunner() { # <ok.txt on main, or nothing>
  setup "[$(issue 7 2026-01-01)]"
  [ -z "$1" ] || { printf '%s\n' "$1" > "$R/ok.txt"; git -C "$R" add ok.txt; git -C "$R" commit -qm "ok.txt"; }
  printf '%s\n' 'cp "$CONVEYOR_TEST_RERUN" "$STUB/redlist"; L=$CONVEYOR_TEST_LOG/r; rc=0' \
    'while IFS=$'"'"'\t'"'"' read -r k f c; do' \
    '  [ "$k" = fail ] && { [ -z "${CONVEYOR_TEST_FILE:-}" ] || [ "$f" = "$CONVEYOR_TEST_FILE" ]; } || continue; echo "== $f" | tee -a "$L"' \
    '  cs=("$c"); [ -n "$c" ] || mapfile -t cs < <(sed -n "s/^t_\([a-z0-9_-]*\)() {.*/\1/p" "$f" 2>/dev/null); [ ${#cs[@]} != 0 ] || cs=(""); r=ok' \
    '  for c in "${cs[@]}"; do' \
    '    if grep -qx "${c:-$f}" ok.txt 2>/dev/null; then [ -z "$c" ] || echo "ok $c"' \
    '    elif [ -n "$c" ] && grep -qx "gone:$c" ok.txt 2>/dev/null; then :' \
    '    elif grep -qx "rename:$c" ok.txt 2>/dev/null; then echo "ok renamed"' \
    '    elif grep -qx "stop:$c" ok.txt 2>/dev/null; then exit 1' \
    '    else echo "FAIL [${c:-$f}]: broken"; r=FAIL; rc=1; fi' \
    '  done; echo "-- $r $f" >> "$L"' \
    'done < "$CONVEYOR_TEST_RERUN"' 'exit $rc' > "$STUB/mainrun-cmd"
}
# Main's runner (redrunner()) with its runs of a.test counted in $STUB/n: from the second on, ok.txt in the run's
# worktree no longer names `one`, so `a.test: one` passes its first run on main only.
redfailagain() {
  printf '%s\n' '[ "${CONVEYOR_TEST_FILE:-}" = a.test ] && { n=$(($(cat "$STUB/n" 2>/dev/null || echo 0) + 1)); echo $n > "$STUB/n"; [ $n = 1 ] || { grep -vx one ok.txt > ok.new; mv ok.new ok.txt; }; }' \
    | cat - "$STUB/mainrun-cmd" > "$STUB/mainrun-cmd.new" && mv "$STUB/mainrun-cmd.new" "$STUB/mainrun-cmd" || fail "the counting runner could not be made"
}
# The check alone (bugproof.sh bugproof(), which calls redproof()) on a fix card cfix whose worktree holds <ok.txt> staged: its
# exit and the first line of its result.
redcheck() { # <ok.txt in the change> [<new test with a product change>]
  local w=$T/$CASE/cards/cfix
  jq -c '.reds[0].card = "cfix"' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json"
  git -C "$R" worktree add -q --detach "$w" HEAD && printf '%s\n' "$1" > "$w/ok.txt" && git -C "$w" add ok.txt || fail "the fix card's worktree could not be made"
  if [ -n "${2:-}" ]; then
    echo 'echo changed' > "$w/fix.sh" && printf '%s\n' "$2" > "$w/a.test.sh" &&
      git -C "$w" add fix.sh a.test.sh || fail "could not stage the fix and its test"
  fi
  eng 'bugproof cfix '"$w"' "$(redissue cfix)"; echo "exit $?"; head -n 1 '"$w"'.unfixed'
}

# Passing cases must not close a push or post-landing fix, and the repair must not skip its new test.
redcheckproof() {
  local got
  echo 'bash "$CONVEYOR_TEST_FILE"' > "$STUB/mainrun-cmd"
  got=$(redcheck changed 'cat ok.txt > "$STUB/proof-input"')
  [ "$(head -n 1 <<<"$got")" = "exit 1" ] && cmp "$R/ok.txt" "$STUB/proof-input" \
    || fail "expected the new test to pass on main and send the fix back to Build: $got"
}

redworktree() {
  local w=$T/$CASE/cards/cfix
  jq -c '.reds[0].card = "cfix"' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json"
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "the fix card's worktree could not be made"
}

# card.sh cardbuild() on fix card cfix's fixture state, as card() takes it (its locals; waitsec, the card's wait), with
# a stand-in build session (session(): it notes each call in $STUB/sessions and fails, so the card ends there). Prints
# cardbuild()'s output.
redbuild() {
  redworktree
  eng 'session() { echo x >> "$STUB/sessions"; return 1; }
    c=cfix n=0 br="" from="" mode="" wt=$CONVEYOR_CARDS/cfix sprompt=brief sf="" waitsec=4 mainsec=0 go=end; issue=$(redissue cfix) && cardbuild; echo "go $go"' 2>&1
}

# Issue 1313: cards c7, c8 and c9 fail `a.test: one` on a red main (redrunner's: no ok.txt, so a.test's one fails
# there), at main's commit s. Each run of a file on main adds a line naming it to $STUB/mainruns. Given <ok.txt>, main
# has it (redrunner()); while $STUB/broken stands, the machine fails c.test, which ends its run with nothing logged.
mrshared() { # [<ok.txt on main>]
  redrunner "${1:-}"
  echo 't_one() { false; }' > "$R/a.test" && git -C "$R" add a.test && git -C "$R" commit -qm a.test || fail "main's a.test could not be committed"
  { echo 'awk -F"\t" -v f="${CONVEYOR_TEST_FILE:-}" '"'"'$1 == "fail" && (f == "" || $2 == f) { print $2 }'"'"' "$CONVEYOR_TEST_RERUN" >> "$STUB/mainruns"'
    echo '[ "${CONVEYOR_TEST_FILE:-}" != c.test ] || [ ! -e "$STUB/broken" ] || exit 1'
    cat "$STUB/mainrun-cmd"; } > "$STUB/cmd.new" && mv "$STUB/cmd.new" "$STUB/mainrun-cmd" || fail "main's runs could not be counted"
  s=$(git -C "$R" rev-parse HEAD); mkdir -p "$T/$CASE/cards"
}
# verdicts() of card <card> (its worktree made on main's commit when there is none) given <its last run's failures>:
# its output in $STUB/v.<card>, its errors in $STUB/v.<card>.err.
mrv() { # <card> <testfails() json>
  [ -d "$T/$CASE/cards/$1" ] || git -C "$R" worktree add -q --detach "$T/$CASE/cards/$1" || fail "card $1's worktree could not be made"
  eng 'TEST_WAIT=; TEST_RUN=; TEST_FREE=; verdicts '"$1"' "$CONVEYOR_CARDS/'"$1"'" '"'$2'"'' > "$STUB/v.$1" 2> "$STUB/v.$1.err"
}
