#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#2967): `conveyor.sh tests record` (commands/tests.sh, suitehand() of lib/suiterecord.sh) keeps the results
# of a run of chosen test files, run by hand, in the record of suite runs that the Tests page reads.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Main commits two test files, t/a.test.sh and t/b.test.sh; the record of suite runs holds one earlier line.
recsetup() {
  setup '[]'
  mkdir -p "$R/t" && echo : > "$R/t/a.test.sh" && echo : > "$R/t/b.test.sh" \
    && git -C "$R" add -A && git -C "$R" commit -qm tests || fail "main's test files could not be committed"
  echo '{"time":"2026-12-01T00:00:00Z","how":"full","sha":"abc","wall":10,"files":{"t/a.test.sh":{"result":"ok","sec":1,"cpu":1}}}' > "$ST/suiteruns.jsonl"
  cp "$ST/suiteruns.jsonl" "$T/$CASE/was"
}
# The exit status of <command>... run while another writer holds the suite record's lock: 124 (timeout's) when the
# command still waited for the lock at the limit. A direct check cannot show a wait: the command must be stopped while
# the lock is held, so it runs under timeout.
recheld() { # <command>...
  ( flock 9 && timeout "$(loadlimit 3)" "$@" ) 9>>"$ST/suiteruns.jsonl.lock" > /dev/null 2>&1
}

# Bug it catches: a run of chosen files by hand left no record, so the Tests page called files that ran "Never run".
# A results file of two files (one with clock and CPU seconds, one with neither) is one line of suiterec()'s shape,
# how "hand", wall null, on main's head, with the note; and it is written under the suite record's lock: while another
# writer holds that lock, the command waits (a writer that refused at once, with flock -n, exits 1) and writes nothing.
# Also: a relative results file is of the folder the command was called from, not of main's checkout.
t_testsrecordtwo() {
  local head out rc
  recsetup; head=$(git -C "$R" rev-parse HEAD)
  printf 't/a.test.sh\tok\t2.5\t3\nt/b.test.sh\tfail\n' > "$T/$CASE/res"
  recheld env CONVEYOR_NOW=1764979200 CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" tests record "$T/$CASE/res" --note 'ran by hand'; rc=$?
  [ $rc = 124 ] && cmp -s "$ST/suiteruns.jsonl" "$T/$CASE/was" \
    || fail "tests record $T/$CASE/res did not wait for the suite record's held lock (rc $rc, 124 is a wait), or wrote: $(cat "$ST/suiteruns.jsonl")"
  out=$(cd "$T/$CASE" && CONVEYOR_NOW=1764979200 loop tests record res --note 'ran by hand' 2>&1) || fail "tests record res, called in $T/$CASE, failed: $out"
  # Also: a success prints its one summary line and no error (it ran test discovery and printed a missing function's error).
  [ "$out" = "conveyor: tests record: 2 file(s), 1 failed, on ${head:0:12}: recorded in $ST/suiteruns.jsonl" ] \
    || fail "tests record res, called in $T/$CASE, printed more or other than its summary line: $out"
  [ "$(sed -n 1p "$ST/suiteruns.jsonl")" = "$(cat "$T/$CASE/was")" ] && [ "$(wc -l < "$ST/suiteruns.jsonl")" = 2 ] \
    || fail "tests record $T/$CASE/res did not append one line after the earlier one: $(cat "$ST/suiteruns.jsonl")"
  [ "$(tail -n 1 "$ST/suiteruns.jsonl")" = "$(jq -cn --arg s "$head" '{time: "2025-12-06T00:00:00Z", how: "hand", sha: $s, wall: null,
      files: {"t/a.test.sh": {result: "ok", sec: 2.5, cpu: 3}, "t/b.test.sh": {result: "fail", sec: null, cpu: null}}, note: "ran by hand"}')" ] \
    || fail "tests record $T/$CASE/res --note 'ran by hand' appended a line not of suiterec()'s shape with how hand on main's head: $(tail -n 1 "$ST/suiteruns.jsonl")"
}

# Bug it catches: a line the Tests page would count wrongly (a file git does not have, a result it cannot read) went
# into the record. Each refusal writes nothing, also when the line before it was right, and names the bad line.
t_testsrecordrefused() {
  local out rc f
  recsetup; echo : > "$R/t/new.test.sh" # in the checkout, not committed: git does not list it
  printf 't/a.test.sh\tok\nt/new.test.sh\tok\n' > "$T/$CASE/untracked"
  printf 't/a.test.sh\tok\nt/b.test.sh\tpassed\n' > "$T/$CASE/badresult"
  : > "$T/$CASE/empty"
  for f in untracked:'line 2: git does not list "t/new.test.sh"' badresult:'line 2: the result "passed" is not ok or fail' empty:'names no test file'; do
    out=$(loop tests record "$T/$CASE/${f%%:*}" 2>&1); rc=$?
    [ $rc = 2 ] && [[ $out == *"${f#*:}"*"nothing recorded"* ]] || fail "tests record $T/$CASE/${f%%:*} did not refuse (2) naming '${f#*:}': rc $rc, $out"
    cmp -s "$ST/suiteruns.jsonl" "$T/$CASE/was" || fail "tests record $T/$CASE/${f%%:*} wrote to the record: $(cat "$ST/suiteruns.jsonl")"
  done
}

# Bug it catches: --sha was not the commit of both the check and the line. Main's head removed t/b.test.sh, which the
# commit before it has: with no --sha the command refuses it at the head; with that commit it records it, on that commit.
t_testsrecordsha() {
  local old out rc
  recsetup; old=$(git -C "$R" rev-parse HEAD)
  git -C "$R" rm -q t/b.test.sh && git -C "$R" commit -qm 'drop b' || fail "main's t/b.test.sh could not be removed"
  printf 't/a.test.sh\tok\nt/b.test.sh\tok\n' > "$T/$CASE/res"
  out=$(loop tests record "$T/$CASE/res" 2>&1); rc=$?
  [ $rc = 2 ] && [[ $out == *'git does not list "t/b.test.sh"'* ]] && cmp -s "$ST/suiteruns.jsonl" "$T/$CASE/was" \
    || fail "tests record $T/$CASE/res, with no --sha, did not refuse t/b.test.sh, absent at main's head: rc $rc, $out"
  out=$(loop tests record "$T/$CASE/res" --sha "$old" 2>&1) || fail "tests record $T/$CASE/res --sha $old refused a file that commit has: $out"
  [ "$(wc -l < "$ST/suiteruns.jsonl")" = 2 ] && [ "$(tail -n 1 "$ST/suiteruns.jsonl" | jq -r '.sha + " " + (.files | keys | join(","))')" = "$old t/a.test.sh,t/b.test.sh" ] \
    || fail "tests record $T/$CASE/res --sha $old did not append one line on $old: $(cat "$ST/suiteruns.jsonl")"
}

# suiterec() of a whole run's output in <worktree>, in a shell that loads it as commands/tests.sh does.
recsuite() {
  export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
  . "$SRC/conveyor.sh" state-dir > /dev/null && . "$HERE/lib/prompts.sh" && . "$HERE/lib/control.sh" && . "$HERE/lib/testlist.sh" \
    && suiterec "$1" full 0123abcd 5
}
# Bug it catches: suiterec()'s writers and tests record took no common lock, so a whole run's line and a hand run's
# line could interleave in the record. While the lock tests record takes is held, suiterec() waits and writes nothing.
t_testsrecordsuitelock() {
  local rc
  recsetup; printf 'TESTRUN sec\tt/a.test.sh\t1\n-- ok t/a.test.sh\n' > "$T/$CASE/wt.test"
  ( export -f recsuite; export R T CASE SRC; recheld bash -c 'recsuite "$1"' _ "$T/$CASE/wt" ); rc=$?
  [ $rc = 124 ] && cmp -s "$ST/suiteruns.jsonl" "$T/$CASE/was" \
    || fail "suiterec $T/$CASE/wt full did not wait for the suite record's held lock (rc $rc, 124 is a wait), or wrote: $(cat "$ST/suiteruns.jsonl")"
  ( recsuite "$T/$CASE/wt" ) > /dev/null 2>&1 && [ "$(tail -n 1 "$ST/suiteruns.jsonl" | jq -r '.how + " " + (.files | keys | join(","))')" = 'full t/a.test.sh' ] \
    || fail "suiterec $T/$CASE/wt full, with the lock free, did not append its line: $(cat "$ST/suiteruns.jsonl")"
}
