#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the hidden test store, `conveyor.sh hidden put|list|drop` (commands/hidden.sh): an issue's test files
# written apart from the card's builder, each stored only when it fails on main; and their run in a card's Test step
# (hiddentest(), hiddenfailed(), lib/hidden.sh); and the card's marks of them: seen, after a session whose output names
# the store (hiddenseen()), and landedDiffers, at landing (hiddenlanded()).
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
  local out d f=$T/$CASE/files long ran was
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
  # The retired writer option must not delete hand-stored files.
  was=$(hiddenstore)
  out=$(cd "$R" && loop hidden drop 7 --false-positive 2>&1)
  [ "$?" = 2 ] && [ "$(hiddenstore)" = "$was" ] || fail "hidden drop 7 --false-positive did not refuse and preserve the store: $out"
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

# Stores <content> for issue 7 at <path> by hand, as put stores it, with <says>: the file in files/<path>, its entry
# added to hidden.json.
hiddenkeep() { # <path> <says> <content>
  local d=$ST/hidden/7 j
  j=$(cat "$d/hidden.json" 2>/dev/null) || j='{"files": []}'
  mkdir -p "$(dirname "$d/files/$1")" && printf '%s\n' "$3" > "$d/files/$1" \
    && jq -c --arg p "$1" --arg s "$2" --arg h "$(p_sha256 < "$d/files/$1")" '.files += [{path: $p, says: $s, sha256: $h}]' <<<"$j" > "$d/hidden.json" \
    || fail "issue 7's hidden test file $1 could not be stored"
}
# hiddencard()'s default store: one hidden test file, tests/h.test.sh, that prints HIDDENOUT, then passes only when
# s.txt holds "seven".
HIDDENOUT=hidden-output-line-of-h
hiddenh() { hiddenkeep tests/h.test.sh 's.txt holds seven.' "echo $HIDDENOUT"$'\n''grep -qx seven s.txt'; }
# Card c7 of issue 7 with s.txt changed to <its content> (main holds "six"), and issue 7's hidden test files stored by
# <store> (hiddenh when not given). Then the real cardlanding() and cardtest() as card() calls them, with real tests()
# for the hidden run; its own tests count as passed on this tree (testedhere()), and its gates, its landing, block()
# (its reason goes to $T/$CASE/block) and the fix session are stand-ins (the session keeps its prompt and its warm part
# in $T/$CASE/prompt and delta, and changes nothing; the real one stays as realsession). With again, the step runs once more after it. After the step,
# brief() and cardrules() of the issue go to $T/$CASE/brief. Prints go and tfix in run.out after each step. <code>, when
# given, runs after the stand-ins, so it can replace one.
hiddencard() { # <s.txt's content in the card's change> [again|''] [<store>] [<code>]
  setup "[$(issue 7 2026-01-01)]"
  tune '.test.fileCommand = "bash"'
  fx_wt "echo $1 > s.txt" s.txt six
  "${3:-hiddenh}"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT issue=$(issue 7 2026-01-01) sprompt="Build the issue." br="" parsecheck="" tmain="" away="" docpass="" mk=""
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed=""
    eval "$(declare -f session | sed "1s/^session /realsession /")" # the real session() before its stand-in, for <code>
    eval "$(declare -f block | sed "1s/^block /realblock /")" # and the real block()
    fitpassed() { return 1; } # No previous check pass. Only the ordinary tests are stubbed as passed below.
    settle() { return 0; }; redbrief() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; testedhere() { return 0; }; mutstep() { return 0; }
    orderfix() { :; }; giveway() { :; }; cardland() { go=end; return 0; }; testrulespass() { :; }; checked() { return 0; }; mutsession() { printf "%s" "$7"; }
    session() { printf "%s" "$2" > "$T/$CASE/prompt"; printf "%s" "$5" > "$T/$CASE/delta"; echo "{}"; }
    block() { printf "%s" "$4" > "$T/$CASE/block"; go=end; }; keepbody() { :; }
    '"${4:-}"'
    go=end; cardlanding; echo "go=$go tfix=$tfix"
    [ "'"${2:-}"'" != again ] || { go=end; cardlanding; echo "go=$go tfix=$tfix"; }
    { brief c7 "$issue" "$(header)"; cardrules "$issue"; } > "$T/$CASE/brief" 2>&1'
}
# The builder's worktree after the step holds no stored file, by path or by its text, and no hidden run's worktree is
# left; the brief and the card rules name neither the store nor its command.
hiddenapart() {
  local o
  [ ! -e "$FXWT/tests/h.test.sh" ] && [ -z "$(grep -rlF "$HIDDENOUT" "$FXWT" 2>/dev/null)" ] \
    || fail "the builder's worktree holds the hidden test file after the Test step: $(grep -rlF "$HIDDENOUT" "$FXWT" 2>&1)"
  o=$(git -C "$R" worktree list) && [[ $o != *hiddenrun* ]] || fail "the hidden run left its worktree: $o"
  [ -s "$T/$CASE/brief" ] && ! grep -qE 'hidden/|hidden (put|list|drop)' "$T/$CASE/brief" \
    || fail "the brief or the card rules name the hidden store or its command: $(grep -E 'hidden/|hidden (put|list|drop)' "$T/$CASE/brief" 2>&1 | head -n 3)"
}

# Bugs it catches: the Test step that does not run the issue's hidden test file, so a card lands with no proof the
# file passes (no hidden record), or a record with no commit, patch-id or exit of each file; a patch-id that is not
# the one of the card's change (its s.txt) in that commit; the run's output not kept; the stored file copied into the
# builder's worktree, or the brief that names the store; a record marked seen when no session named the store.
t_hiddenpass() {
  local l cm
  hiddencard seven
  [ "$RC" = 0 ] && grep -qx 'go=end tfix=' "$T/$CASE/run.out" || fail "the Test step of a change that makes the hidden file pass did not go on to land: $(cat "$T/$CASE/run.out")"
  l=$(jq -c 'select(.step == "test")' "$ST/cards.jsonl") cm=$(jq -r '.hidden.commit // ""' <<<"$l" 2>/dev/null)
  jq -e 'select(.result == "pass") | .hidden | .pass == true and .seen == false and (.commit | test("^[0-9a-f]{40}$"))
    and .files == [{path: "tests/h.test.sh", says: "s.txt holds seven.", rc: 0, seconds: .files[0].seconds}]' <<<"$l" > /dev/null \
    && [ "$(git -C "$R" rev-parse "$cm^")" = "$(git -C "$FXWT" rev-parse HEAD)" ] \
    && [ "$(git -C "$R" diff --name-only "$cm^" "$cm")" = s.txt ] && [ "$(git -C "$R" show "$cm:s.txt")" = seven ] \
    || fail "the passing test line has no hidden record of pass true, seen false (no session ran), the card's commit of its change (on its HEAD) and the file's says (the Board's pill tip) and exit 0: $l"
  [ "$(jq -r .hidden.patchId <<<"$l")" = "$(git -C "$R" diff "$cm^" "$cm" | git -C "$R" patch-id --stable | cut -d ' ' -f 1)" ] \
    || fail "the hidden record's patchId is not the git patch-id of the card's change: $l"
  grep -qF "$HIDDENOUT" "$ST/hidden/7/runs/c7.log" || fail "the hidden run's output is not in the issue's runs/c7.log: $(cat "$ST/hidden/7/runs/c7.log" 2>&1)"
  hiddenapart
}

# Bugs it catches: a hidden file that fails and the card goes on to land; a failure that is no Test step failure (no
# fail line, no fix round counted in tfix); a fixer told the file's path or a line of its output, so the builder sees
# the hidden test; the says sentence left out of what the fixer is told.
t_hiddenfail() {
  local p
  hiddencard six
  [ "$RC" = 0 ] && grep -qx 'go=next tfix=1' "$T/$CASE/run.out" || fail "a hidden file that fails did not give the card a test-fix round: $(cat "$T/$CASE/run.out")"
  jq -e 'select(.step == "test") | .result == "fail" and .hidden.pass == false and .hidden.files[0].rc != 0' "$ST/cards.jsonl" > /dev/null \
    || fail "the failed hidden file did not give a failed test line with its hidden record: $(grep '"step":"test"' "$ST/cards.jsonl")"
  for p in prompt delta; do
    grep -qxF 'A hidden test failed. It checks: s.txt holds seven.' "$T/$CASE/$p" && ! grep -qF -e tests/h.test.sh -e "$HIDDENOUT" -e hidden/ "$T/$CASE/$p" \
      || fail "the fixer's $p does not have the says line, or names the hidden file's path or output: $(cat "$T/$CASE/$p" 2>&1)"
  done
  [ "$(cat "$T/$CASE/delta")" = 'A hidden test failed. It checks: s.txt holds seven.' ] || fail "the fixer's warm text is more than the says line: $(cat "$T/$CASE/delta")"
  hiddenapart
}

# Bug it catches: a fix round that leaves the card's tree as it was, with the hidden file failing the same way on the
# same main, gets the next fix round up to the limit, where a failed run of the card's own tests blocks at once
# (testroute(), lib/mainred.sh).
t_hiddenrepeat() {
  hiddencard six again
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'go=next tfix=1\ngo=end tfix=1' ] \
    || fail "the Test step after a fix round that changed nothing did not block at once: $(cat "$T/$CASE/run.out")"
  [[ $(cat "$T/$CASE/block" 2>&1) == "a hidden test failed again the same way as before an earlier test-fix round"*$'\nA hidden test failed. It checks: s.txt holds seven.' ]] \
    || fail "the block's reason is not the repeat with the says line: $(cat "$T/$CASE/block" 2>&1)"
}

# Issue 7's store of two hidden files, where the first, as it runs, replaces the second as put does: new bytes, which
# print new-bytes-of-b, with the says "new says.". The stored second prints old-bytes-of-b; both fail.
hiddenswap() {
  local d=$ST/hidden/7 n=$T/$CASE/newb nj=$T/$CASE/newjson
  hiddenkeep tests/a.test.sh 'a runs.' "cp $(printf %q "$n") $(printf %q "$d/files/tests/b.test.sh") && cp $(printf %q "$nj") $(printf %q "$d/hidden.json")"
  hiddenkeep tests/b.test.sh 'old says.' $'echo old-bytes-of-b\nexit 1'
  printf '%s\n' 'echo new-bytes-of-b' 'exit 1' > "$n" \
    && jq -c --arg h "$(p_sha256 < "$n")" '.files[1] += {says: "new says.", sha256: $h}' "$d/hidden.json" > "$nj" || fail "the replacement could not be made"
}
# Bug it catches: put replacing a stored file while the Test step runs the files before it, so the step runs the new
# bytes, which it never checked against their sha256, and tells the fixer the old file's says.
t_hiddenswap() {
  local log
  hiddencard seven '' hiddenswap
  log=$ST/hidden/7/runs/c7.log
  jq -e '.files[1].says == "new says."' "$ST/hidden/7/hidden.json" > /dev/null || fail "the first hidden file did not replace the second in the store: $(cat "$ST/hidden/7/hidden.json")"
  [ "$RC" = 0 ] && grep -qx 'go=next tfix=1' "$T/$CASE/run.out" || fail "the failed second hidden file did not give the card a test-fix round: $(cat "$T/$CASE/run.out")"
  grep -qx old-bytes-of-b "$log" && ! grep -q new-bytes-of-b "$log" \
    || fail "the Test step did not run the second file as it was when the step read the store: $(cat "$log" 2>&1)"
  [ "$(cat "$T/$CASE/delta")" = 'A hidden test failed. It checks: old says.' ] || fail "the fixer was not told the says of the file that ran: $(cat "$T/$CASE/delta")"
}

# Bug it catches: a card whose own run failed on a case that is the machine's, which the repair lane then passes
# (cardfailed(): repairlane()), goes on to land with no run of its issue's hidden test files, though one fails.
t_hiddenrepair() {
  # Its own run (tests() and voidrun() on its worktree alone) fails with a result; the hidden run is the real one.
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard six '' '' 'echo "{}" > "$wt.ready" || exit 3
    testedhere() { return 1; }; depsmissing() { :; }; carriedrec() { echo "{}"; }; testfails() { echo null; }
    eval "$(declare -f tests | sed "1s/^tests /realtests /")"; eval "$(declare -f voidrun | sed "1s/^voidrun /realvoidrun /")"
    tests() { [ "$1" != "$wt" ] || return 1; realtests "$@"; }; voidrun() { [ "$1" != "$wt" ] || return 1; realvoidrun "$@"; }
    verdicts() { echo "{\"verdicts\":[]}"; }; testroute() { echo machine; }; failline() { echo "{}"; }
    repairlane() { REPAIRED="the repair lane passed it"; return 0; }'
  [ "$RC" = 0 ] && grep -qx 'go=next tfix=1' "$T/$CASE/run.out" \
    || fail "a card the repair lane passed, whose hidden file fails, did not get a test-fix round: $(cat "$T/$CASE/run.out")"
  jq -e 'select(.step == "test" and .result == "pass")' "$ST/cards.jsonl" > /dev/null && fail "the card the repair lane passed has a passing test line, though its hidden file failed"
  [ "$(cat "$T/$CASE/delta")" = 'A hidden test failed. It checks: s.txt holds seven.' ] || fail "the fixer was not told the says line: $(cat "$T/$CASE/delta" 2>&1)"
}

# Bug it catches: a fix round after which `hidden put` replaced the failing file with another that fails with the same
# exit and output, taken as the same failure, so the card blocks where the new file should get the next fix round.
t_hiddenreplaced() {
  # The session of the fix round replaces the stored file, as put does: its bytes and its sha256 in hidden.json.
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard six again hiddenreplace 'session() { cp "$T/$CASE/newb" "$ST/hidden/7/files/tests/h.test.sh" && cp "$T/$CASE/newjson" "$ST/hidden/7/hidden.json"; echo "{}"; }'
  cmp -s "$T/$CASE/newb" "$ST/hidden/7/files/tests/h.test.sh" || fail "the fix round did not replace the stored file"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'go=next tfix=1\ngo=next tfix=2' ] \
    || fail "the replaced hidden file did not get the next fix round: $(cat "$T/$CASE/run.out"; cat "$T/$CASE/block" 2>&1)"
}
# hiddenh's store, and the replacement of its file that the case's session puts: the same lines and a comment line.
hiddenreplace() {
  hiddenh
  { cat "$ST/hidden/7/files/tests/h.test.sh" && echo '# the second version'; } > "$T/$CASE/newb" \
    && jq -c --arg h "$(p_sha256 < "$T/$CASE/newb")" '.files[0].sha256 = $h' "$ST/hidden/7/hidden.json" > "$T/$CASE/newjson" \
    || fail "the replacement could not be made"
}

# A put stand-in that holds the store's lock as put holds it: it writes the new file (new-bytes-of-h, says "new says.",
# which passes when s.txt holds seven), says so on the FIFO ready, and writes hidden.json once told on the FIFO go.
hiddenputting() {
  local d=$ST/hidden/7 n=$T/$CASE/newh nj=$T/$CASE/newjson
  hiddenh
  printf '%s\n' 'echo new-bytes-of-h' 'grep -qx seven s.txt' > "$n" && mkfifo "$T/$CASE/ready" "$T/$CASE/go" \
    && jq -c --arg h "$(p_sha256 < "$n")" '.files[0] += {says: "new says.", sha256: $h}' "$d/hidden.json" > "$nj" || fail "the new file could not be made"
  ( flock 9 || exit 1; cp -- "$n" "$d/files/tests/h.test.sh"; echo mixed > "$T/$CASE/ready"; read -r _ < "$T/$CASE/go"; cp -- "$nj" "$d/hidden.json" ) 9>>"$ST/hidden/.lock" &
  HIDDENPUTPID=$!
  read -r _ < "$T/$CASE/ready"
}
# Bug it catches: the Test step that copies the store while a put is between its file's write and its hidden.json's,
# so the copy has the new file and the old entry, and the card is blocked on a sha256 that both versions meet. The
# step's first take of a lock in its hidden run tells the writer to finish, so a step that copies with no lock copies
# the store halfway written.
t_hiddenputlock() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard seven '' hiddenputting 'flock() { [[ " ${FUNCNAME[*]} " != *" hiddentest "* || -e "$T/$CASE/went" ]] || { : > "$T/$CASE/went"; echo go > "$T/$CASE/go"; }; command flock "$@"; }'
  kill "$HIDDENPUTPID" 2>/dev/null; wait "$HIDDENPUTPID" 2>/dev/null
  [ "$RC" = 0 ] && grep -qx 'go=end tfix=' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/block" ] \
    || fail "the Test step during a put did not run the put's whole store: $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  grep -qx new-bytes-of-h "$ST/hidden/7/runs/c7.log" || fail "the Test step did not run the put's new file: $(cat "$ST/hidden/7/runs/c7.log" 2>&1)"
}
# The real `conveyor.sh hidden drop 7`, in the background. An rm stand-in on its PATH stops its delete of issue 7's
# folder: it writes to the FIFO ready whether another open of the store's lock was refused then (held: drop holds the
# lock), and waits for a line on the FIFO go. BASH_ENV is empty so the command runs the rm on PATH, not the runner's
# built-in one (tools/sh-accel/load.sh).
hiddendropping() {
  local b=$T/$CASE/bin rm
  hiddenh
  rm=$(type -P rm) && mkdir -p "$b" && mkfifo "$T/$CASE/ready" "$T/$CASE/go" && printf '%s\n' '#!/usr/bin/env bash' \
    "if [[ \" \$* \" == *'/hidden/7 '* ]]; then if flock -n '$ST/hidden/.lock' true; then echo free; else echo held; fi > '$T/$CASE/ready'; read -r _ < '$T/$CASE/go'; fi" \
    "exec \"$rm\" \"\$@\"" > "$b/rm" && chmod +x "$b/rm" || fail "the rm stand-in or the FIFOs could not be made"
  (BASH_ENV='' PATH=$b:$PATH loop hidden drop 7 > "$T/$CASE/drop.out" 2>&1; echo $? > "$T/$CASE/drop.rc") &
  HIDDENPUTPID=$!
  read -r HIDDENHELD < "$T/$CASE/ready"
}
# Self-heals entry hbb553baf1c97. Bug it catches: the Test step that saw issue 7's hidden.json while `hidden drop` held
# the store's lock copied the deleted file once the drop let go, and blocked the card; with no store left it has no
# hidden file to run and goes on. The drop is the real command, so the case fails too if it stops taking the lock.
t_hiddendroplock() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard seven '' hiddendropping 'flock() { [[ " ${FUNCNAME[*]} " != *" hiddentest "* || -e "$T/$CASE/went" ]] || { : > "$T/$CASE/went"; echo go > "$T/$CASE/go"; }; command flock "$@"; }'
  [ -e "$T/$CASE/went" ] || echo go > "$T/$CASE/go" # the step took no lock: the drop is let go so the case ends
  wait "$HIDDENPUTPID"
  [ "$HIDDENHELD" = held ] || fail "hidden drop deleted the store without its lock ($HIDDENHELD)"
  [ "$(cat "$T/$CASE/drop.rc")" = 0 ] && [ ! -e "$ST/hidden/7" ] || fail "hidden drop did not delete the store: $(cat "$T/$CASE/drop.out")"
  [ "$RC" = 0 ] && grep -qx 'go=end tfix=' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/block" ] \
    || fail "the Test step during a drop did not go on with no hidden file: $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  ! jq -e 'select(.step == "test") | .hidden' "$ST/cards.jsonl" > /dev/null || fail "the test line has a hidden record of a dropped store: $(grep '"step":"test"' "$ST/cards.jsonl")"
}

# Bug it catches: a hidden run whose output could not be added to the issue's runs/<card>.log (here the file run
# makes that log a folder, as a full disk fails the write) recorded as a pass, so the card lands with no kept output.
t_hiddenlog() {
  hiddencard seven '' hiddenlogfolder
  [ "$RC" = 0 ] && grep -qx 'go=end tfix=' "$T/$CASE/run.out" \
    && [ "$(cat "$T/$CASE/block" 2>&1)" = "test: a hidden test file of the issue could not run: the output of entry 1 could not be kept in the log of the issue's hidden test runs; nothing landed." ] \
    || fail "a hidden run whose output could not be kept did not block the card with why: $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  jq -e 'select(.step == "test" and .result == "pass")' "$ST/cards.jsonl" > /dev/null && fail "the hidden run whose output was lost has a passing test line"
  return 0
}
hiddenlogfolder() { local l=$ST/hidden/7/runs/c7.log; hiddenkeep tests/h.test.sh 'It passes.' "rm -f $(printf %q "$l") && mkdir $(printf %q "$l")"; }

# Bug it catches: a build session whose output shows it read the issue's hidden test file (a path under the store's
# folder hidden/7/) leaves no mark, so the Test step's hidden record says seen false and no one knows the builder saw
# the tests it is checked by.
t_hiddenseen() {
  # The real session() (realsession), its CLI run (apitries()) a stand-in that writes the output a read of the file gives.
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard seven '' '' 'claudedyn() { :; }; usdstop() { return 0; }
    apitries() { printf "%s\n" "{\"type\":\"assistant\",\"tool\":\"Read\",\"file_path\":\"$ST/hidden/7/files/tests/h.test.sh\"}" > "$3"; echo "{}"; }
    SEATCARD=7 realsession "$wt" "Build the issue." build > /dev/null'
  [ "$RC" = 0 ] && grep -qx 'go=end tfix=' "$T/$CASE/run.out" || fail "the Test step after the build session did not go on to land: $(cat "$T/$CASE/run.out")"
  jq -e 'select(.step == "test") | .hidden.seen == true' "$ST/cards.jsonl" > /dev/null \
    || fail "a build session whose output names hidden/7/ did not give the hidden record seen true: $(grep '"step":"test"' "$ST/cards.jsonl")"
}

# Bug it catches: a test-fix session after a failed hidden file that names hidden/7/ and then fails (a time limit), so
# the card blocks before another Test step, and its record keeps only the failed run's seen false.
t_hiddenseenblock() {
  # The real session() and block(); the session's CLI run (apitries()) writes the output of a read of the file, then fails.
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard six '' '' 'claudedyn() { :; }; usdstop() { return 0; }; block() { realblock "$@"; go=end; }
    apitries() { printf "%s\n" "{\"type\":\"assistant\",\"tool\":\"Read\",\"file_path\":\"$ST/hidden/7/files/tests/h.test.sh\"}" > "$3"; echo "the session timed out"; return 1; }
    session() { SEATCARD=7 realsession "$@"; }'
  [ "$RC" = 0 ] && grep -qx 'go=end tfix=1' "$T/$CASE/run.out" || fail "the failed test-fix session did not block the card: $(cat "$T/$CASE/run.out")"
  jq -se '[.[] | select(.step == "test")] == [.[] | select(.step == "test" and .hidden.seen == false)]
    and ([.[] | select(.hidden)] | last | .step == "blocked" and .hidden.seen == true and .hidden.pass == false)' "$ST/cards.jsonl" > /dev/null \
    || fail "the blocked line of a card whose fix session named hidden/7/ has no hidden record with seen true: $(grep -e '"step":"test"' -e '"step":"blocked"' "$ST/cards.jsonl")"
}

# c7 (ckpt ready_to_land) with a test line whose hidden record has the patch-id of its staged change as it is now,
# made as hiddentest() makes it: the diff of its commit from its HEAD.
hiddenchecked() {
  local p
  p=$(git -C "$FXWT" diff --cached | git -C "$FXWT" patch-id --stable | cut -d ' ' -f 1) && [ -n "$p" ] \
    && jq -cn --arg p "$p" '{card: "c7", issue: 7, step: "test", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "pass", sha: "", reason: "",
      hidden: {commit: "0000000000000000000000000000000000000000", patchId: $p, files: [], pass: true, seen: false}}' >> "$ST/cards.jsonl" \
    || fail "c7's test line with its hidden record could not be written"
}
# c7 lands (the real land()); prints its landed line.
hiddenland() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'land c7 7 "$FXWT" "$(jq -r .msg "$FXWT.ready")"'
  [ "$RC" = 0 ] || fail "c7 did not land: $(cat "$T/$CASE/run.out")"
  jq -c 'select(.card == "c7" and .step == "landed")' "$ST/cards.jsonl"
}

# Bug it catches: a card whose change was changed after its hidden tests ran (here one more line in a.txt) lands with
# no mark, so its record says the hidden tests checked the change that landed.
t_hiddenlanddiffers() {
  local l
  ckpt ready_to_land
  hiddenchecked
  echo three >> "$FXWT/a.txt" && git -C "$FXWT" add a.txt || fail "c7's change could not be changed"
  l=$(hiddenland)
  jq -e '.landedDiffers == true' <<<"$l" > /dev/null || fail "a landed change whose patch-id is not the hidden record's has no landedDiffers true: $l"
}

# Bug it catches: a card fitted onto a main that moved (an unchanged rebase: its change the same, on a new base) marked
# landedDiffers, though the hidden tests checked the change that landed.
t_hiddenlandsame() {
  local l
  ckpt ready_to_land
  hiddenchecked
  echo other > "$R/c.txt" && git -C "$R" add c.txt && git -C "$R" commit -qm 'main moves' \
    && git -C "$FXWT" checkout -q --detach main || fail "c7 could not be moved onto main's new commit"
  l=$(hiddenland)
  [ "$(jq -r .sha <<<"$l")" = "$(git -C "$R" rev-parse main)" ] && [ "$(git -C "$R" rev-parse main^)" = "$(git -C "$FXWT" rev-parse HEAD)" ] \
    || fail "c7 did not land on main's new commit: $l"
  jq -e 'has("landedDiffers") | not' <<<"$l" > /dev/null || fail "an unchanged rebase of c7's change has landedDiffers on its landed line: $l"
}

# Issue 7 split into two parts, cards c1 and c2 with no GitHub issue (the split line of card c0, and their entries in
# the cards record, as splitcards() makes them, lib/slices.sh), with hiddenh's store, each part's issue in
# $T/$CASE/part<i>.json. Part c1's change, p1.txt, is staged in a worktree of its own, $T/$CASE/wt1; part c2's is
# hiddencard()'s s.txt, in the card's worktree.
hiddenparts() {
  local i tc=$ST/testactions/cards.json
  hiddenh
  for i in 1 2; do
    jq -cn --argjson i "$i" '{number: 0, title: "part \($i) of 7", labels: [], milestone: null,
      body: "Follow-up of #7: slice \($i) of 2. Conveyor card c0 split #7 under the rule Split large issues.\n\n## Done when\n- part \($i)"}' > "$T/$CASE/part$i.json" \
      || fail "the issue of part $i could not be written"
  done
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{card: "c1", parent: 7, label: "Split part of #7"}, {card: "c2", parent: 7, label: "Split part of #7"}]}' > "$tc" \
    && jq -cn '{card: "c0", issue: 7, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: {filed: [], cards: ["c1", "c2"]}}' >> "$ST/cards.jsonl" \
    && git -C "$R" worktree add -q --detach "$T/$CASE/wt1" && echo one > "$T/$CASE/wt1/p1.txt" && git -C "$T/$CASE/wt1" add p1.txt \
    || fail "the split of issue 7 into two parts could not be made"
}
# Bugs it catches: the hidden files of a split issue run by no part, so the issue lands whole with none run; run by
# the first part while the second is still open; run by the last part on its HEAD from before main got the first part
# (main moved after its fit, before its Test step started), so on a commit without the part that landed first; a
# hidden file that fails on the last part's commit and the part goes on to land.
t_hiddensplit() {
  local l cm
  # Part c1's Test step, with c2 open. Then part c2's, whose change leaves the file failing: c1 lands on main after
  # c2's fit and just before its Test step starts (its mergeparse() call), so c2 is the last part on a HEAD behind main
  # and that pass runs no hidden file; the fit onto main (settle()) then starts c2's step again, and the hidden file
  # runs and fails there.
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard eight '' hiddenparts 'mergeparse() { [ "$c" = c2 ] && [ ! -e "$T/$CASE/landed1" ] || return 0; : > "$T/$CASE/landed1"
      git -C "$T/$CASE/wt1" commit -qm "part 1" && git -C "$R" merge -q --ff-only "$(git -C "$T/$CASE/wt1" rev-parse HEAD)" \
        && record c1 0 landed ok "{\"sha\": \"$(git -C "$R" rev-parse HEAD)\"}"; }
    settle() { ! git -C "$R" cat-file -e HEAD:p1.txt 2>/dev/null || [ -e "$3/p1.txt" ] \
      || { git -C "$3" reset -q "$(git -C "$R" rev-parse HEAD)" && git -C "$3" checkout -q HEAD -- p1.txt && git -C "$3" add -A; }; }
    c=c1 n=0 wt=$T/$CASE/wt1 issue=$(cat "$T/$CASE/part1.json"); go=end; cardlanding; echo "go=$go tfix=$tfix"
    c=c2 wt=$FXWT issue=$(cat "$T/$CASE/part2.json")'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'go=end tfix=\ngo=next tfix=1' ] \
    || fail "the first part did not go on to land and the last part did not get a test-fix round for its failed hidden file: $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  jq -e 'select(.card == "c1" and .step == "test") | .result == "pass" and has("hidden") == false' "$ST/cards.jsonl" > /dev/null && [ ! -e "$ST/hidden/7/runs/c1.log" ] \
    || fail "the first part, with the second still open, ran the hidden files: $(grep '"step":"test"' "$ST/cards.jsonl"; ls "$ST/hidden/7/runs" 2>&1)"
  l=$(jq -sc 'map(select(.card == "c2" and .step == "test"))' "$ST/cards.jsonl") cm=$(jq -r '.[1].hidden.commit // ""' <<<"$l" 2>/dev/null)
  jq -e 'length == 2 and .[0].result == "pass" and (.[0] | has("hidden")) == false' <<<"$l" > /dev/null \
    || fail "the last part ran the hidden files on its HEAD behind main, before its fit onto the first part: $l"
  jq -e '.[1].result == "fail" and .[1].hidden.pass == false and .[1].hidden.files[0].rc != 0' <<<"$l" > /dev/null && [ -s "$ST/hidden/7/runs/c2.log" ] \
    && [ "$(git -C "$R" rev-parse "$cm^" 2>&1)" = "$(jq -r 'select(.card == "c1" and .step == "landed") | .sha' "$ST/cards.jsonl")" ] \
    && [ "$(git -C "$R" show "$cm:p1.txt" 2>&1)" = one ] && [ "$(git -C "$R" show "$cm:s.txt" 2>&1)" = eight ] \
    || fail "the last part's Test step did not fail on the hidden file run on its own commit, fitted onto the first part's landed commit: $l"
  [ "$(cat "$T/$CASE/delta")" = 'A hidden test failed. It checks: s.txt holds seven.' ] || fail "the last part's fixer was not told the says line: $(cat "$T/$CASE/delta" 2>&1)"
}
# Bug it catches: part c1 ends as already done on main (a closed line that is no shut) during part c2's own tests, so
# main does not move: c2 read whether it was the last part after its tests, not as its Test step started, and ran the
# hidden files in a step that started while c1 was open.
t_hiddenstartopen() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard eight '' hiddenparts 'testedhere() { [ -e "$T/$CASE/closed1" ] && return 0; : > "$T/$CASE/closed1"; record c1 0 closed ok "{\"reason\": \"its Done-when items are already done on main\"}"; }
    c=c2 n=0 issue=$(cat "$T/$CASE/part2.json")'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'go=end tfix=' ] \
    && jq -e 'select(.card == "c2" and .step == "test") | .result == "pass" and has("hidden") == false' "$ST/cards.jsonl" > /dev/null && [ ! -e "$ST/hidden/7/runs/c2.log" ] \
    || fail "part c2, whose Test step started while c1 was open, ran the hidden files: $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1; ls "$ST/hidden/7/runs" 2>&1)"
}
# Bug it catches: issue 7 split into parts filed as issues #11 and #12, and #11 shut from the Board (its closed line,
# reason SHUT): part #12 was read as not the last part, as a shut filed part was not counted as ended, so the hidden
# files of #7 ran in no part.
t_hiddenfiledshut() {
  setup "[$(issue 7 2026-01-01)]"
  jq -cn '{card: "c0", issue: 7, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: {filed: [11, 12], cards: []}}' >> "$ST/cards.jsonl" \
    || fail "the split line of issue 7 could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'cd "$R"; record c11 11 closed ok "$(jq -cn --arg r "$SHUT" "{reason: \$r}")"
    hiddenlast 7 c12 12; echo "last=$?"; hiddenlast 7 c11 11; echo "last=$?"'
  [ "$(tail -n 2 "$T/$CASE/run.out")" = $'last=0\nlast=1' ] \
    || fail "with #11 shut, hiddenlast 7 c12 12 did not read #12 as the last part (want last=0), or hiddenlast 7 c11 11 read #11 as the last part with #12 open (want last=1): $(cat "$T/$CASE/run.out")"
}

# A last part that passed the hidden files used to start Test over after an unrelated landing.
t_hiddensplitpass() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hiddencard seven '' hiddenparts 'c=c2 n=0 issue=$(cat "$T/$CASE/part2.json")
    record c1 0 closed ok "$(jq -cn --arg r "$SHUT" "{reason: \$r}")"
    echo "{}" > "$wt.ready" && tested "$wt" || exit 3
    cardland() {
      echo other > other.txt && git add other.txt && git commit -qm "main moves" || exit 3
      locked land "$c" "$n" "$wt" "part 2" "{}" || exit 4
      go=landed
    }'
  [ "$RC" = 0 ] && [ "$(git -C "$R" show main:s.txt)" = seven ] \
    && jq -se 'map(select(.card == "c2" and (.step == "test" or .step == "landed"))) |
      length == 2 and .[0].hidden.pass and .[1].passedOn != null' "$ST/cards.jsonl" >/dev/null \
    || fail "the last part lost its hidden pass after main moved: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: two concurrent split parts of #7 (with hidden.json) both enter cardtest() while the other is open
# so both skip hiddentest(). If c1 lands first, c2 must run the hidden files before it can close #7.
t_hiddensplitrefit() {
  local l cm
  setup "[$(issue 7 2026-01-01)]"
  tune '.test.fileCommand = "bash"'
  fx_wt 'echo eight > s.txt' s.txt six
  hiddenparts
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" || exit 9
    redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; mutstep() { return 0; }
    orderfix() { :; }; testrulespass() { :; }; checked() { return 0; }; mutsession() { printf "%s" "$7"; }
    session() { printf "%s" "$5" > "$T/$CASE/delta"; echo "{}"; }
    block() { printf "%s" "$4" > "$T/$CASE/block"; go=end; }; keepbody() { :; }
    releasewait() { [ "$c" = c2 ] && [ ! -e "$T/$CASE/landed1" ] || return 0; : > "$T/$CASE/landed1"
      git -C "$T/$CASE/wt1" commit -qm "part 1" && git -C "$R" merge -q --ff-only "$(git -C "$T/$CASE/wt1" rev-parse HEAD)" \
        && record c1 0 landed ok "{\"sha\": \"$(git -C "$R" rev-parse HEAD)\"}"; }
    c=c2 n=0 wt=$FXWT issue=$(cat "$T/$CASE/part2.json") sprompt="Build the issue." br="" parsecheck="" tmain="" away="" docpass="" mk=""
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" fileup="" cwaived="" me=$BASHPID
    cmsg=$'"'"'part 2\n\nSplit part of #7'"'"'
    echo "{\"pid\":$me,\"paths\":[\"s.txt\"]}" > "$FXWT.claim" && echo "{}" > "$FXWT.ready" || exit 3
    go=end; cardlanding; echo "go=$go tfix=$tfix"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'go=next tfix=1' ] \
    || fail "c2 did not settle onto c1, and fail hidden tests into a fix round: $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  [ "$(git -C "$R" show main:p1.txt 2>&1)" = one ] && [ "$(git -C "$R" show main:s.txt 2>&1)" = six ] \
    || fail "c2 landed without passing #7's hidden tests, or c1 did not land: $(git -C "$R" log --oneline)"
  [ "$(jq -sc 'map(select(.card == "c2" and ((.step == "land" and .result == "refused") or .step == "fit")) | "\(.step) \(.result) \(if .step == "fit" then .fitKind else .reason end)")' "$ST/cards.jsonl")" = '["land refused stale","fit ok clean"]' ] \
    || fail "c2 did not get a STALE refusal before settling onto c1: $(jq -c 'select(.card == "c2")' "$ST/cards.jsonl")"
  l=$(jq -sc 'map(select(.card == "c2" and .step == "test"))' "$ST/cards.jsonl") cm=$(jq -r 'last | .hidden.commit // ""' <<<"$l" 2>/dev/null)
  jq -e 'length >= 2 and .[0].result == "pass" and (.[0] | has("hidden")) == false and last.result == "fail" and last.hidden.pass == false' <<<"$l" > /dev/null \
    && [ -s "$ST/hidden/7/runs/c2.log" ] \
    && [ "$(git -C "$R" rev-parse "$cm^" 2>&1)" = "$(jq -r 'select(.card == "c1" and .step == "landed") | .sha' "$ST/cards.jsonl")" ] \
    && [ "$(git -C "$R" show "$cm:p1.txt" 2>&1)" = one ] && [ "$(git -C "$R" show "$cm:s.txt" 2>&1)" = eight ] \
    || fail "c2's hidden tests did not run and fail on c2 fitted onto c1's commit: $l"
  [ "$(cat "$T/$CASE/delta")" = 'A hidden test failed. It checks: s.txt holds seven.' ] \
    || fail "c2's fixer was not told the says line: $(cat "$T/$CASE/delta" 2>&1)"
}

# Bug it catches: hiddentest() runs in $CARDS/hiddenrun/<card>.* with no $CARDS/<card>.live file, so stuckcard()
# falsely kills a live card past STUCK + REVIEW_PAUSE, or leaks $CARDS/<card>.live after exit, or leaks the hidden
# test path inside $CARDS/<card>.live's action field.
t_hiddentestlive() {
  local saw=$T/$CASE/saw.live
  . "$SRC/tests/helpers/revive.sh"
  hiddenlivefile() {
    hiddenkeep tests/h.test.sh 's.txt holds seven.' "cp $(printf %q "$T/$CASE/cards/c7.live") $(printf %q "$saw") 2>/dev/null; grep -qx seven s.txt"
  }
  hiddencard seven '' hiddenlivefile
  [ "$RC" = 0 ] && [ -s "$saw" ] \
    && jq -e '.step == "test" and (.action | type == "string" and length > 0 and (contains("tests/h.test.sh") | not))' "$saw" >/dev/null \
    || fail "hiddentest() did not write step=test live file without leaking path: $(cat "$saw" 2>&1)"
  [ ! -e "$T/$CASE/cards/c7.live" ] && [ ! -e "$T/$CASE/cards/c7.live.tmp" ] \
    || fail "hiddentest() left $T/$CASE/cards/c7.live behind after passing run"

  # Failing run also removes $T/$CASE/cards/c7.live, and stuckcard() recognizes the captured live record as live.
  rm -f "$saw"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'cd "$R"; echo six > "$FXWT/s.txt"; git -C "$FXWT" add s.txt
    hiddentest c7 7 "$FXWT" "$(jq -cn "{number:7,body:\"\"}")"; echo "fail_rc=$?"'
  [ "$RC" = 0 ] && grep -qx 'fail_rc=1' "$T/$CASE/run.out" && [ -s "$saw" ] \
    && [ ! -e "$T/$CASE/cards/c7.live" ] && [ ! -e "$T/$CASE/cards/c7.live.tmp" ] \
    || fail "hiddentest() did not write and clean up $T/$CASE/cards/c7.live on failing run: $(cat "$T/$CASE/run.out")"
  gonecard c7 7 $$ "$(p_started $$)" test
  cp "$saw" "$T/$CASE/saved.live"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'c=c7; now=$(date +%s); unset EPOCHSECONDS
    STUCK=10 REVIEW_PAUSE=2
    export awake_clock=100 CONVEYOR_AWAKE_CMD="printenv awake_clock"
    EPOCHSECONDS=$((now + 100))
    stuckcard "$c" && exit 10
    cp "$T/$CASE/saved.live" "$CARDS/$c.live"
    touch -d "@$((now - 10))" "$CARDS/$c.live"
    EPOCHSECONDS=$((now + 3600)); awake_clock=200
    stuckcard "$c" && exit 11
    rm -f "$CARDS/$c.live"
    EPOCHSECONDS=$((now + 3620)); awake_clock=220
    stuckcard "$c"'
  [ "$RC" = 0 ] && grep -qx "$$ test stuck" "$T/$CASE/run.out" \
    || fail "stuckcard() did not recognize hiddentest() live record as alive (RC=$RC): $(cat "$T/$CASE/run.out")"
}
