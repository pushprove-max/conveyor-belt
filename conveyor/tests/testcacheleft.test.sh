#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the count of the test files a card's list leaves out by the cap, when the changed-tests command names
# one of them for the change (listcmd() and alsoin(), lib/cardlist.sh), and the note of a cap whose
# files the links all brought back (linkskept(), lib/testlist.sh) or that ran past it as their last pass read a
# changed file (MAPREAD), and the files the command selects when the card's own test file is the only mapped one
# (listown()). Its own file, with the fixture of
# testcache.test.sh (cachelistsetup, cachelistrun), which is near the size limit of a case file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# The changed-tests command (sel.sh) selects no file and names <file> in the file CONVEYOR_TEST_ALSO; main holds sel.sh.
alsoleftsel() { # <file>
  printf '%s\n' ': > "$CONVEYOR_TEST_LIST"' '[ -z "${CONVEYOR_TEST_ALSO:-}" ] || echo '"$1"' > "$CONVEYOR_TEST_ALSO"' > "$R/sel.sh"
  tune '.test.changed = "sel.sh" | .test.command = "bash sel.sh"'
}

# Card c7 changes only doc.md, to which the test map gives l0 to l6: the cap keeps l0 to l4, and the command names
# l6.test.sh, which runs. The list says one file was left out, not two. Bug it catches: a file the cap left out that the
# command names (a caller's case file that .conveyor/test-changed.sh callersof gives) ran, and .testlist still counted
# it as left out (CAPLEFT).
t_alsoleftlinked() {
  setup '[]'
  local i ls=()
  for i in 0 1 2 3 4 5 6; do echo x > "$R/l$i.test.sh"; ls+=("l$i.test.sh"); done; echo d > "$R/doc.md"; alsoleftsel l6.test.sh
  cachelistsetup "${ls[@]}" doc.md sel.sh
  echo two >> "$T/$CASE/cards/c7/doc.md" && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" '"${ls[*]}"'; }
    listcmd "$wt" && echo $TEST_FILES > "$T/$CASE/got"; jq -c "[.files, .left]" "$wt.testlist" > "$T/$CASE/rec"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = "l0.test.sh l1.test.sh l2.test.sh l3.test.sh l4.test.sh l6.test.sh" ] && [ "$(cat "$T/$CASE/rec" 2>&1)" = '[6,1]' ] \
    || fail "doc.md changed, the map gives l0 to l6 and the command names l6.test.sh: the list is '$(cat "$T/$CASE/got" 2>&1)' and [files, left] is $(cat "$T/$CASE/rec" 2>&1), want l0 to l4 and l6 and [6,1]: $(head -c 600 "$T/$CASE/run.out")"
}
# Card c7 changes the case t_one of its own o.test.sh and src.txt, to which the test map gives m0 to m6: the cap keeps
# m0 to m4, and the command names m6.test.sh, which runs. The list and its note say one map file did not run, not two.
# Bug it catches: as above, for a card with a test file of its own (mleft, the note's MAPLEFT).
t_alsoleftmap() {
  setup '[]'
  local i ms=()
  printf 't_one() {\n  :\n}\n' > "$R/o.test.sh"; echo s > "$R/src.txt"; alsoleftsel m6.test.sh
  for i in 0 1 2 3 4 5 6; do echo x > "$R/m$i.test.sh"; ms+=("m$i.test.sh"); done; cachelistsetup o.test.sh src.txt sel.sh "${ms[@]}"
  printf 't_one() {\n  echo one\n}\n' > "$T/$CASE/cards/c7/o.test.sh" && echo two >> "$T/$CASE/cards/c7/src.txt" \
    && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" o.test.sh '"${ms[*]}"'; }
    listcmd "$wt" && echo $TEST_FILES > "$T/$CASE/got"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = "o.test.sh m0.test.sh m1.test.sh m2.test.sh m3.test.sh m4.test.sh m6.test.sh" ] \
    && jq -e '.left == 1 and .why == "the card ran 1 changed case of 1 test file, and 5 more test files for the other files that the change touches (1 of the 7 did not run, as the cap chose 5 of them, those that failed most recently first), and 1 test file that the test command names for the change"' \
      "$T/$CASE/cards/c7.testlist" > /dev/null \
    || fail "o.test.sh's t_one and src.txt changed, the map gives m0 to m6 and the command names m6.test.sh: the list is '$(cat "$T/$CASE/got" 2>&1)', want o.test.sh, m0 to m4 and m6, and .testlist is $(cat "$T/$CASE/cards/c7.testlist" 2>&1), want left 1 and a note of 1 of the 7 not run: $(head -c 600 "$T/$CASE/run.out")"
}

# Card c7 changes only src.txt, to which the test map gives l0 to l6 and .conveyor/test-links.json links l5 and l6:
# the cap keeps l0 to l4 and the links bring back l5 and l6, so no file is left out. Bug it catches: with CAPLEFT 0,
# .testlist had no why, so the Board showed nothing of the cap or of the 2 files the links ran past it (a change to
# foreman.sh alone ran its 9 linked files with no note).
t_capleftlinksnote() {
  setup '[]'
  local i ls=()
  for i in 0 1 2 3 4 5 6; do echo x > "$R/l$i.test.sh"; ls+=("l$i.test.sh"); done; echo s > "$R/src.txt"
  mkdir -p "$R/.conveyor" && echo '{"src.txt": ["l5.test.sh", "l6.test.sh"]}' > "$R/.conveyor/test-links.json" \
    && git -C "$R" add -f .conveyor/test-links.json || fail "the links could not be staged"
  cachelistsetup "${ls[@]}" src.txt
  echo two >> "$T/$CASE/cards/c7/src.txt" && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" '"${ls[*]}"'; }
    listcmd "$wt" && echo $TEST_FILES > "$T/$CASE/got"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = "l0.test.sh l1.test.sh l2.test.sh l3.test.sh l4.test.sh l5.test.sh l6.test.sh" ] \
    && jq -e '(has("left") | not) and (.why | startswith("the change adds or changes no test file, so the cap chose 5 of the 7 test files linked to it,"))
      and (.why | endswith(" It also ran 2 more of the linked files, because .conveyor/test-links.json links them to a file that the change touches."))' \
      "$T/$CASE/cards/c7.testlist" > /dev/null \
    || fail "src.txt changed, the map gives l0 to l6 and the links l5 and l6: the list is '$(cat "$T/$CASE/got" 2>&1)', want l0 to l6, and .testlist is $(cat "$T/$CASE/cards/c7.testlist" 2>&1), want no left and a note of 5 of the 7 and 2 more for the links: $(head -c 600 "$T/$CASE/run.out")"
  # The Board's track of a passed test step with this list (its row, jq/rows.jq, then jq/track.jq, as the snapshot draws
  # it) shows the note. Bug it catches: rows.jq kept a list only with left or cases, so the track had no note.
  local why got
  why=$(jq -r .why "$T/$CASE/cards/c7.testlist")
  got=$(jq -c '{card: "c7", issue: 7, step: "picked", time: "2026-11-17T11:00:00Z"}, {card: "c7", issue: 7, step: "test", result: "pass", time: "2026-11-17T12:00:00Z", list: .}' "$T/$CASE/cards/c7.testlist" \
    | jq -cs --argjson max 3 --arg nodeps x --arg yes x --arg lintyes x --arg shut x --arg ownshut x --arg engshut x -f "$SRC/jq/rows.jq" \
    | jq -r "$(<"$SRC/jq/track.jq")"' .[0] | track(null; null) | .records[] | select(.name == "tests passed") | .why' 2>&1)
  [ -n "$why" ] && [ "$got" = "$why" ] || fail "a passed test line with list $(cat "$T/$CASE/cards/c7.testlist" 2>&1): the Board's track shows '$got', want the list's note"
}

# Card c7 changes o.test.sh's t_one and src.txt, to which the test map gives m0 to m6; the cap keeps m0 to m4, and
# m5 and m6 run past it as their last pass read src.txt, so no file is left out. Bug it catches: the note said
# "7 more test files" with no word of the cap, so the Board gave no reason why more than 5 ran.
t_capleftmapread() {
  setup '[]'
  local i ms=()
  printf 't_one() {\n  :\n}\n' > "$R/o.test.sh"; echo s > "$R/src.txt"
  for i in 0 1 2 3 4 5 6; do echo x > "$R/m$i.test.sh"; ms+=("m$i.test.sh"); done; cachelistsetup o.test.sh src.txt "${ms[@]}"
  printf 't_one() {\n  echo one\n}\n' > "$T/$CASE/cards/c7/o.test.sh" && echo two >> "$T/$CASE/cards/c7/src.txt" \
    && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  LASTPASS=$'m5.test.sh\tsrc.txt\nm6.test.sh\tsrc.txt' cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" o.test.sh '"${ms[*]}"'; }
    listcmd "$wt" && echo $TEST_FILES > "$T/$CASE/got"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = "o.test.sh m0.test.sh m1.test.sh m2.test.sh m3.test.sh m4.test.sh m5.test.sh m6.test.sh" ] \
    && jq -e '(has("left") | not) and .why == "the card ran 1 changed case of 1 test file, and 5 more test files for the other files that the change touches, and 2 more of them past the cap of 5, because their last pass read a file that the change touches"' \
      "$T/$CASE/cards/c7.testlist" > /dev/null \
    || fail "o.test.sh's t_one and src.txt changed, the map gives m0 to m6 and the last pass of m5 and m6 read src.txt: the list is '$(cat "$T/$CASE/got" 2>&1)', want o.test.sh and m0 to m6, and .testlist is $(cat "$T/$CASE/cards/c7.testlist" 2>&1), want no left and a note of 5 by the cap and 2 past it: $(head -c 600 "$T/$CASE/run.out")"
}
# Card c7 changes the case t_one of its own o.test.sh and src.txt, to which the test map gives o.test.sh alone; the
# command is given the mapped list, keeps it, adds x.test.sh (a case file its coverage map selects) and says it
# narrowed the list. x.test.sh runs once, and o.test.sh once with only t_one. Bug it catches: with the card's own file
# the only mapped one, listown() asked no command, so a change to priceset() and t_pricesset never ran
# dashboard-server-prices.test.sh, which the coverage map selects.
t_alsoleftownonly() {
  setup '[]'
  printf 't_one() {\n  :\n}\nt_two() {\n  :\n}\n' > "$R/o.test.sh"; echo s > "$R/src.txt"; echo x > "$R/x.test.sh"
  printf '%s\n' '{ cat "$CONVEYOR_TEST_FILELIST"; echo x.test.sh; } > "$CONVEYOR_TEST_LIST"' \
    '[ -z "${CONVEYOR_TEST_NARROWED:-}" ] || : > "$CONVEYOR_TEST_NARROWED"' > "$R/sel.sh"
  tune '.test.changed = "sel.sh" | .test.command = "bash sel.sh"'; cachelistsetup o.test.sh src.txt x.test.sh sel.sh
  printf 't_one() {\n  echo one\n}\nt_two() {\n  :\n}\n' > "$T/$CASE/cards/c7/o.test.sh" && echo two >> "$T/$CASE/cards/c7/src.txt" \
    && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" o.test.sh; }
    listcmd "$wt" && printf "%s|%s" "$(echo $TEST_FILES)" "$TEST_CASES" > "$T/$CASE/got"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = $'o.test.sh x.test.sh|o.test.sh\tone' ] \
    || fail "o.test.sh's t_one and src.txt changed, the map gives o.test.sh alone and the command adds x.test.sh, narrowed: the list is '$(cat "$T/$CASE/got" 2>&1)', want 'o.test.sh x.test.sh|o.test.sh<TAB>one': $(head -c 600 "$T/$CASE/run.out")"
  # selfirst() given the card's own file keeps it off its list and its count (SELN, listown()'s cap of map files).
  LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'fs=(o.test.sh) own=(o.test.sh); selfirst "$wt" && echo "${fs[*]}|$SELN|$SELALL" > "$T/$CASE/sel"'
  [ "$(cat "$T/$CASE/sel" 2>&1)" = 'x.test.sh|1|1' ] \
    || fail "selfirst with fs and own both o.test.sh and the command adding x.test.sh, narrowed: fs|SELN|SELALL is '$(cat "$T/$CASE/sel" 2>&1)', want 'x.test.sh|1|1': $(head -c 600 "$T/$CASE/run.out")"
  # A command that lists only x.test.sh, with no narrowed file, left out the card's own file alone: no map file was
  # narrowed, so x.test.sh stays off (bug: the own file's absence read as a narrowed list).
  LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'echo "echo x.test.sh > \"\$CONVEYOR_TEST_LIST\"" > "$wt/sel.sh"
    fs=(o.test.sh) own=(o.test.sh); selfirst "$wt" && echo "${fs[*]}|$SELN|$SELALL" > "$T/$CASE/drop"'
  [ "$(cat "$T/$CASE/drop" 2>&1)" = '|0|0' ] \
    || fail "selfirst with fs and own both o.test.sh and the command listing only x.test.sh, not narrowed: fs|SELN|SELALL is '$(cat "$T/$CASE/drop" 2>&1)', want '|0|0': $(head -c 600 "$T/$CASE/run.out")"
}
# Card c7 changes only the body of flaky() in flaky.sh, to which the test map gives l0.test.sh; the changed-tests
# command keeps it, adds failfast.test.sh (a case file its coverage map selects for flaky()), says it narrowed the list,
# and names flaky as the function that selected failfast.test.sh (CONVEYOR_TEST_WHY; its second line for that file, a
# later function, is not read). failfast.test.sh's reason is cov:flaky; l0.test.sh, which the command gives no
# function, keeps cov:flaky.sh. Bug it catches: the list gave failfast.test.sh cov:flaky.sh, the changed file, not
# the function that selected it (listreasons(), lib/cardlist.sh). A why file with a line of another shape (a function
# name with a space, an empty line) or of a file not on the command's list is refused, naming the line, and no file
# gets a function as its reason (covwhy()).
t_covwhyreason() {
  setup '[]'
  printf 'flaky() {\n  :\n}\n' > "$R/flaky.sh"; echo x > "$R/l0.test.sh"; echo x > "$R/failfast.test.sh"
  printf '%s\n' '{ cat "$CONVEYOR_TEST_FILELIST"; echo failfast.test.sh; } > "$CONVEYOR_TEST_LIST"' \
    '[ -z "${CONVEYOR_TEST_NARROWED:-}" ] || : > "$CONVEYOR_TEST_NARROWED"' '[ -z "${CONVEYOR_TEST_WHY:-}" ] || cp why.in "$CONVEYOR_TEST_WHY"' > "$R/sel.sh"
  tune '.test.changed = "sel.sh" | .test.command = "bash sel.sh"'; cachelistsetup flaky.sh l0.test.sh failfast.test.sh sel.sh
  printf 'flaky() {\n  echo flaky\n}\n' > "$T/$CASE/cards/c7/flaky.sh" && git -C "$T/$CASE/cards/c7" add flaky.sh || fail "the card's change could not be staged"
  local why in
  for why in $'failfast.test.sh\tflaky\nfailfast.test.sh\tother' $'failfast.test.sh\tfl aky' $'failfast.test.sh\tflaky\n' $'nope.test.sh\tflaky'; do
    printf '%s\n' "$why" > "$T/$CASE/why.in"; in=$(sed -n l "$T/$CASE/why.in" | paste -sd ' ' -)
    LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'cp "$T/$CASE/why.in" "$wt/why.in"; testsel() { printf "%s\n" "{\"by\": \"map\"}" l0.test.sh; }
      listcmd "$wt" && jq -c .reasons "$wt.testlist" > "$T/$CASE/got"'
    case $why in
      *other) [ "$(cat "$T/$CASE/got" 2>&1)" = '{"l0.test.sh":"cov:flaky.sh","failfast.test.sh":"cov:flaky"}' ] \
        || fail "flaky()'s body changed, the command adds failfast.test.sh and its why file is '$in': reasons $(cat "$T/$CASE/got" 2>&1), want failfast.test.sh cov:flaky and l0.test.sh cov:flaky.sh: $(head -c 600 "$T/$CASE/run.out")" ;;
      *) [ "$(cat "$T/$CASE/got" 2>&1)" = '{"l0.test.sh":"cov:flaky.sh","failfast.test.sh":"cov:flaky.sh"}' ] && grep -q 'covwhy: .* line [12]: ' "$T/$CASE/run.out" \
        || fail "flaky()'s body changed, the command adds failfast.test.sh and its why file is '$in': reasons $(cat "$T/$CASE/got" 2>&1), want each cov:flaky.sh and an error naming the line: $(head -c 600 "$T/$CASE/run.out")" ;;
    esac
  done
}
