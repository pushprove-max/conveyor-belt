#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the hidden test store, `conveyor.sh hidden put|list|drop` (commands/hidden.sh): an issue's test files
# written apart from the card's builder, each stored only when it fails on main.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The store's files as they are ($ST/hidden, its lock left out), one `<checksum> <size> <path>` line a file.
hiddenstore() { [ ! -d "$ST/hidden" ] || (cd "$ST" && find hidden -type f ! -name .lock -exec cksum {} + | sort); }
# `hidden put <args>` is refused: exit 1, its reason line `conveyor: hidden put: <reason>: nothing stored`, and the
# store as it was.
hiddenno() { # <reason> <put argument>...
  local want=$1 was out rc; shift
  was=$(hiddenstore)
  out=$(cd "$R" && loop hidden put "$@" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "conveyor: hidden put: $want: nothing stored" ] \
    || fail "hidden put $* was not refused with exit 1 and the reason \"$want\" (exit $rc): $out"
  [ "$(hiddenstore)" = "$was" ] || fail "hidden put $*, refused, changed the store: $(hiddenstore)"
}

# Bugs it catches: a hidden test file that passes on main stored, though it checks nothing the issue changes; one that
# fails there not stored, or stored with no says or a sha256 of other bytes; a path main has, a path no test run takes
# as a test file, a sixth file of an issue, a file over 1 MB or a --says text over 200 characters stored, or refused
# with no reason or with part of it written; list that does not show a file's says; drop that leaves the store.
# Also: the run on a commit other than main's head, in the caller's checkout, or more than once; a file the test
# runner refuses with no test run stored as a failing test; a file copied through a link in the run's worktree (as
# node_modules) into a place outside it; a path stored that clashes with a stored path or one on main (in a folder of
# a file, a folder of a file, or the same with case left out); a put with too few arguments that stops on an unbound
# one, not with its usage; a list that leaves out the says of any file.
t_hiddenput() {
  local out d f=$T/$CASE/files long ran
  setup '[]'
  # Each file runs alone through test.fileCommand: bash on it, so its exit is its result.
  tune '.test.fileCommand = "bash"'
  d=$ST/hidden/7 long=$(printf 'x%.0s' {1..201})
  # fails.sh logs the commit and folder of each run of it, then fails. tests/linked is a dependency folder of the main
  # checkout, not on main, that deps() links into each worktree (linkFromMain), as node_modules.
  mkdir -p "$f" "$R/tests/linked" && printf 'printf "%%s %%s\\n" "$(git rev-parse HEAD)" "$PWD" >> %q\nexit 1\n' "$f/ran" > "$f/fails.sh" \
    && printf 'exit 1\n' > "$f/plain.sh" && printf 'exit 0\n' > "$f/passes.sh" \
    && head -c $((1024 * 1024 + 1)) /dev/zero > "$f/big.sh" || fail "the files to store could not be written"
  tune '.linkFromMain = ["tests/linked"]'
  out=$(cd "$R" && loop hidden put 7 2>&1); [ $? = 2 ] && [[ $out == usage:* ]] || fail "hidden put 7 did not stop with its usage: $out"
  out=$(cd "$R" && loop hidden put 7 tests/one.test.sh "$f/fails.sh" --says 'The count is right.' 2>&1) \
    || fail "hidden put of a file that fails on main was refused: $out"
  cmp -s "$f/fails.sh" "$d/files/tests/one.test.sh" \
    && [ "$(jq -c '.files' "$d/hidden.json" 2>&1)" = "$(jq -cn --arg h "$(p_sha256 < "$f/fails.sh")" '[{path: "tests/one.test.sh", says: "The count is right.", sha256: $h}]')" ] \
    || fail "hidden put of a file that fails on main did not store it with its path, says and sha256: $(cat "$d/hidden.json" 2>&1)"
  ran=$(cat "$f/ran" 2>&1)
  [ "$(wc -l <<<"$ran")" = 1 ] && [ "${ran%% *}" = "$(git -C "$R" rev-parse main)" ] && [[ ${ran#* } == */hiddenrun/7.* ]] \
    || fail "hidden put did not run the file once, on main's head, in a worktree of its own (each run's commit and folder): $ran"
  [ ! -e "${ran#* }" ] && out=$(git -C "$R" worktree list) && [[ $out != *hiddenrun* ]] || fail "the run on main left its worktree ${ran#* }: $out"
  hiddenno "tests/linked/x.test.sh: tests/linked is a link in a copy of main, to a place outside it, so a file put there is not the copy's own" \
    7 tests/linked/x.test.sh "$f/plain.sh" --says 'Through a link.'
  [ -z "$(ls -A "$R/tests/linked")" ] || fail "hidden put wrote through the link to the main checkout's folder: $(ls -A "$R/tests/linked")"
  out=$(cd "$R" && loop hidden put 7 tests/p.test.sh/n.test.sh "$f/plain.sh" --says 'In a folder.' 2>&1) || fail "hidden put of tests/p.test.sh/n.test.sh was refused: $out"
  # A path clashes with a stored one in both orders of file and folder, and when only its case differs: on a filesystem
  # that ignores case (macOS) the second file would be written over the first.
  hiddenno "tests/p.test.sh and the stored tests/p.test.sh/n.test.sh clash: they are one path when case is left out, or one is in a folder of the other" \
    7 tests/p.test.sh "$f/plain.sh" --says 'The folder.'
  hiddenno "tests/p.test.sh/n.test.sh/d.test.sh and the stored tests/p.test.sh/n.test.sh clash: they are one path when case is left out, or one is in a folder of the other" \
    7 tests/p.test.sh/n.test.sh/d.test.sh "$f/plain.sh" --says 'In the file.'
  hiddenno "tests/P.test.sh/N.test.sh and the stored tests/p.test.sh/n.test.sh clash: they are one path when case is left out, or one is in a folder of the other" \
    7 tests/P.test.sh/N.test.sh "$f/plain.sh" --says 'Its case.'
  hiddenno "A.test.sh clashes with a.test.sh, which exists (one path when case is left out, or one is in a folder of the other), on main at $(git -C "$R" rev-parse --short=12 main); a hidden test file is a new file" \
    7 A.test.sh "$f/fails.sh" --says 'Its case on main.'
  hiddenno "a.test.sh/x.test.sh clashes with a.test.sh, which exists (one path when case is left out, or one is in a folder of the other), on main at $(git -C "$R" rev-parse --short=12 main); a hidden test file is a new file" \
    7 a.test.sh/x.test.sh "$f/fails.sh" --says 'In a file on main.'
  hiddenno "tests/two.test.sh: it passes on main at $(git -C "$R" rev-parse --short=12 main); a hidden test file must fail there, so that it checks what the issue changes" \
    7 tests/two.test.sh "$f/passes.sh" --says 'It passes.'
  hiddenno "a.test.sh exists on main at $(git -C "$R" rev-parse --short=12 main); a hidden test file is a new file" 7 a.test.sh "$f/fails.sh" --says 'It is there.'
  hiddenno "notes/x.sh is outside the pack's test patterns (tests.patterns), so no test run takes it as a test file" 7 notes/x.sh "$f/fails.sh" --says 'No test.'
  hiddenno "$f/big.sh is larger than 1048576 bytes (1 MB)" 7 tests/big.test.sh "$f/big.sh" --says 'Too large.'
  hiddenno "the --says text is 201 characters, over 200" 7 tests/two.test.sh "$f/fails.sh" --says "$long"
  # The runner refuses a .json file with exit 2 and runs no test, as .conveyor/test-file.sh refuses a kind it does
  # not know: an empty file there fails the same way, so the failure is no test's.
  printf 'case $1 in *.json) echo "runner: $1 is no test file it knows" >&2; exit 2 ;; esac\nexec bash "$1"\n' > "$f/runner.sh" \
    && tune ".test.fileCommand = \"bash $f/runner.sh\"" || fail "the runner could not be set"
  hiddenno "tests/probe.test.json: an empty file in its place fails on main with the same output, so the failure is the test runner's, not a test's" \
    7 tests/probe.test.json "$f/plain.sh" --says 'Not run.'
  # Three more entries make five; the sixth is refused before it runs.
  jq '.files += [range(3; 6) as $i | {path: "tests/n\($i).test.sh", says: "Says \($i).", sha256: "0"}]' "$d/hidden.json" > "$f/h.json" \
    && mv "$f/h.json" "$d/hidden.json" || fail "the store's five entries could not be written"
  hiddenno "issue 7 has 5 hidden test files already, the most one issue holds" 7 tests/six.test.sh "$f/fails.sh" --says 'The sixth.'
  # Each line, so a says left out of any one of the five fails.
  out=$(cd "$R" && loop hidden list 7 2>&1) && [ "$out" = "$(printf '%s\n' 'tests/one.test.sh: The count is right.' 'tests/p.test.sh/n.test.sh: In a folder.' \
    'tests/n3.test.sh: Says 3.' 'tests/n4.test.sh: Says 4.' 'tests/n5.test.sh: Says 5.')" ] \
    || fail "hidden list 7 did not print the 5 stored files with their says: $out"
  out=$(cd "$R" && loop hidden drop 7 2>&1) && [ ! -e "$d" ] || fail "hidden drop 7 did not delete the issue's store: $out"
  # A failed write of hidden.json (a folder in the way of hidden.json.new, as a full disk) after the file is moved in
  # leaves files/tests/q.test.sh a folder with no entry; a later put of tests/q.test.sh must store a file there, not
  # move the file into that folder and record the folder.
  mkdir -p "$d/hidden.json.new" || fail "the folder in the way of hidden.json.new could not be made"
  out=$(cd "$R" && loop hidden put 7 tests/q.test.sh/n.test.sh "$f/plain.sh" --says 'Its write fails.' 2>&1)
  # Its last line: the shell's own errors of the failed write come before the reason.
  [ $? = 1 ] && [ "${out##*$'\n'}" = "conveyor: hidden put: $d could not be written: nothing stored" ] \
    || fail "hidden put of tests/q.test.sh/n.test.sh did not fail at its write of hidden.json: $out"
  rmdir "$d/hidden.json.new" || fail "the folder in the way of hidden.json.new could not be removed"
  out=$(cd "$R" && loop hidden put 7 tests/q.test.sh "$f/plain.sh" --says 'After the failed write.' 2>&1) \
    && [ -f "$d/files/tests/q.test.sh" ] && cmp -s "$f/plain.sh" "$d/files/tests/q.test.sh" \
    && [ "$(jq -c '[.files[].path]' "$d/hidden.json")" = '["tests/q.test.sh"]' ] \
    || fail "hidden put of tests/q.test.sh after a failed write did not store it as a file: $out; $(ls -lR "$d/files" 2>&1)"
  out=$(cd "$R" && loop hidden drop 7 2>&1) || fail "hidden drop 7 failed: $out"
}
