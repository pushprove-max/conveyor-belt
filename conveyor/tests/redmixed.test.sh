#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"

mixedbuild() {
  pushfix true
  echo 'grep -qx good lib/cart.js' > "$R/lib/second.test.js"
  printf '%s\n' 'grep -qx good lib/third || { echo "third broken"; exit 1; }' \
    'if [ -e "$STUB/vary" ] && ! grep -qx good lib/cart.js; then mkdir "$STUB/once"; fi' > "$R/lib/third.test.js"
  echo bad > "$R/lib/third"
  git -C "$R" add lib && batchlanding broken 3
  loop control rules push=on pushbatch=on pushbatchwhen=5 pushbatchtests=all >/dev/null || fail "batch rules"
  pushnow
  jq -e '.reds[0].cases | length == 3' "$ST/mainred.json" >/dev/null || fail "three failures: $(cat "$T/$CASE/push.out")"
  pickbatchfix
  echo good > "$R/lib/third"
  batchlanding other 4
  wt=$T/$CASE/cards/$c
  git -C "$R" worktree add -q --detach "$wt" HEAD || fail "fix worktree"
  echo "$1" > "$STUB/scenario"
  pushnow '
    c=$(jq -r ".reds[0].card" "$MAINRED")
    n=0 br="" from="" mode="" wt=$CONVEYOR_CARDS/$c sf="" waitsec=0 mainsec=0 go=end fixed=0
    issue=$(redissue "$c") && sprompt=$(issuepart "$issue") && rprompt=$sprompt || exit 1
    session() {
      if [ "${3:-build}" = build ]; then
        echo good > "$1/lib/cart.js"
        case $(cat "$STUB/scenario") in
          break) echo bad > "$1/lib/third" ;;
          vary) touch "$STUB/vary" ;;
        esac
      else echo "$2" > "$STUB/fixprompt"; fi
      echo "{}"
    }
    checked() { record "$1" "$2" "$6" ok "$7"; }
    block() { echo "$4" > "$STUB/block"; }
    cardbuild
    echo "$go" > "$STUB/route"'
}

# A passing file used to block the repair of the other two and hold the push.
t_redmixedpush() {
  local c wt tip
  mixedbuild repair
  [ -z "$(cat "$STUB/route")" ] && grep -Fq "passed on main at $tip without the change: \`lib/third.test.js\`" "$wt.unfixed" &&
    jq -e --arg sha "$tip" '.reds[0] | .repaired == [{case:"lib/third.test.js", sha:$sha}]
      and ([.cases[].file] | sort) == ["lib/cart.test.js","lib/second.test.js"]' "$ST/mainred.json" >/dev/null ||
    fail "mixed proof: $(cat "$T/$CASE/push.out" "$wt.unfixed" "$ST/mainred.json")"
  git -C "$wt" diff --cached | git -C "$R" apply || fail "apply proved patch"
  batchlanding "$c" 0
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = "$c 0" ] || fail "fix did not trigger push: $(cat "$T/$CASE/push.out")"
}

# Dropping a passing file from the patched run would land a regression.
t_redmixedbreak() {
  local c wt tip
  mixedbuild break
  grep -q 'third broken' "$STUB/fixprompt" && grep -q 'third.test.js.*still fails' "$STUB/block" &&
    [ "$(cat "$STUB/route")" = end ] || fail "regression missed: $(cat "$T/$CASE/push.out" "$wt.unfixed")"
}

# One lucky pass cannot clear a file that failed both push runs.
t_redmixedvary() {
  local c wt tip
  mixedbuild vary
  [ -d "$STUB/once" ] && grep -q 'passes with it: .*third.test.js' "$wt.unfixed" &&
    jq -e '.reds[0].cases | length == 3' "$ST/mainred.json" >/dev/null ||
    fail "split result dropped: $(cat "$T/$CASE/push.out" "$wt.unfixed")"
}

# A fresh report of a repaired flaky case must not be consumed by the earlier proof at landing.
t_redmixedlate() {
  local got
  redsetup one
  redworktree
  echo '{"entries":[{"case":"a.test: one","source":"earlier"}],"filed":[]}' > "$ST/flaky.json"
  tune '.test.fileCommand = "echo \"$CONVEYOR_TEST_FILE\" >> \"$STUB/runs\"; " + .test.fileCommand'
  got=$(eng '
    c=cfix n=0 wt=$CONVEYOR_CARDS/cfix notesctl="" extra="{}"
    echo c.test >> "$wt/ok.txt"
    bugproof "$c" "$wt" "$(redissue "$c")" || exit 1
    mainred later "a.test: one" a.test "$(git rev-parse HEAD)" || exit 1
    landfile() { :; }
    landfinish
    [ "$go" = landed ]' 2>&1) || fail "late report: $got"
  [ "$(grep -cxF a.test "$STUB/runs")" = 3 ] &&
    jq -e '.reds[0] | .card == "" and [.cases[].by] == ["later"]' "$ST/mainred.json" >/dev/null ||
    fail "missed confirmation or lost the new failure: $(cat "$STUB/runs" "$ST/mainred.json")"
}

# Fixture for gone-case redproof()/redgreen() checks: a .test.mjs runner that records each invocation in
# $STUB/runs, returns exit 0 with no case result when a named case is absent from the file, and passes/fails
# whole-file runs according to $STUB/whole-rc (default 0).
gonesetup() { # <file path> <file contents> [whole-rc] [case-rc]; sets s to HEAD
  local f=$1 body=$2 wrc=${3:-0} crc=${4:-0}
  setup "[$(issue 7 2026-01-01)]"
  if [ "$f" != absent ]; then
    printf '%s\n' "$body" > "$R/$f" && git -C "$R" add "$f" && git -C "$R" commit -qm "add $f" || fail "commit $f"
  fi
  echo "$wrc" > "$STUB/whole-rc"; echo "$crc" > "$STUB/case-rc"
  printf '%s\n' 'L=$CONVEYOR_TEST_LOG/r; rc=0' \
    'while IFS=$'"'"'\t'"'"' read -r k f c; do' \
    '  [ "$k" = fail ] && { [ -z "${CONVEYOR_TEST_FILE:-}" ] || [ "$f" = "$CONVEYOR_TEST_FILE" ]; } || continue' \
    '  echo "${f}${c:+	$c}" >> "$STUB/runs"; echo "== $f" | tee -a "$L"' \
    '  if [ -z "$c" ]; then' \
    '    wrc=$(cat "$STUB/whole-rc")' \
    '    if [ "$wrc" = 0 ]; then echo "-- ok $f" >> "$L"; else echo "FAIL [whole]: broken"; echo "-- FAIL $f" >> "$L"; rc=1; fi' \
    '  else' \
    '    crc=$(cat "$STUB/case-rc")' \
    '    if [ "$crc" = 0 ]; then echo "-- ok $f" >> "$L"; else echo "-- FAIL $f" >> "$L"; rc=$crc; fi' \
    '  fi' \
    'done < "$CONVEYOR_TEST_RERUN"' 'exit $rc' > "$STUB/mainrun-cmd"
  s=$(git -C "$R" rev-parse HEAD)
}

# Bug it catches (#4720): a main-red card whose case(s) another landing removed (leaving the old name in a comment)
# blocked with "gave no result" even though the whole file passed on main. Both redproof() and redgreen() (via
# cardbuild()) close it as already done naming the case, file and commit, run the whole file once for two gone cases
# in the same file, and keep REDPASS empty so redflaky() never records removed cases as flaky.
t_redgonecloses() {
  local s out
  gonesetup a.test.mjs $'// test(\x27old one\x27, () => {});\n// old two\ntest(\x27kept\x27, () => {});' 0 0
  eng 'mainred c1 "a.test.mjs: old one" a.test.mjs '"$s"' && mainred c1 "a.test.mjs: old two" a.test.mjs '"$s" || fail "record"
  redworktree
  out=$(eng 'redproof cfix "$CONVEYOR_CARDS/cfix" "$(redissue cfix)"; echo "exit $?"; echo "REDPASS=$REDPASS"; head -n 1 "$CONVEYOR_CARDS/cfix.unfixed"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 3' ] && [ "$(sed -n 2p <<<"$out")" = 'REDPASS=[]' ] \
    && grep -qF "a.test.mjs: old one" <<<"$out" && grep -qF "a.test.mjs: old two" <<<"$out" \
    && grep -qF "a.test.mjs" <<<"$out" && grep -qF "$s" <<<"$out" \
    && [ "$(grep -cxF 'a.test.mjs' "$STUB/runs")" = 1 ] \
    || fail "redproof did not close removed cases or ran whole file more than once: $out; runs=$(cat "$STUB/runs")"
  : > "$STUB/runs"; git -C "$R" worktree remove --force "$T/$CASE/cards/cfix" 2>/dev/null; rm -f "$T/$CASE/cards/cfix.unfixed"
  out=$(redbuild)
  [ ! -e "$STUB/sessions" ] && [ -n "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    && [ -z "$(st 'select(.card == "cfix" and .step == "blocked")')" ] && [ ! -e "$ST/flaky.json" ] \
    && [ "$(grep -cxF 'a.test.mjs' "$STUB/runs")" = 1 ] \
    || fail "cardbuild/redgreen did not close before starting a build session: $out; runs=$(cat "$STUB/runs"); $(st 'select(.card == "cfix")')"
}

# Bug it catches (#4720): when a removed case's file fails on main, neither redproof() nor redgreen() may close it.
t_redgonefilefails() {
  local s out
  gonesetup a.test.mjs $'// test(\x27old one\x27, () => {});\ntest(\x27kept\x27, () => {});' 1 0
  eng 'mainred c1 "a.test.mjs: old one" a.test.mjs '"$s" || fail "record"
  redworktree
  out=$(eng 'redproof cfix "$CONVEYOR_CARDS/cfix" "$(redissue cfix)"; echo "exit $?"; head -n 1 "$CONVEYOR_CARDS/cfix.unfixed"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 2' ] && grep -qF 'gave no result' <<<"$out" \
    && [ "$(grep -cxF 'a.test.mjs' "$STUB/runs")" = 1 ] \
    && [ -s "$ST/kept/cfix/cfix.redrun-without.out" ] \
    && ! grep -qF 'FAIL [whole]: broken' "$ST/kept/cfix/cfix.redrun-without.out" \
    || fail "redproof closed a removed case whose file failed or replaced its kept per-case output: $out; runs=$(cat "$STUB/runs"); kept=$(cat "$ST/kept/cfix/cfix.redrun-without.out" 2>/dev/null)"
  git -C "$R" worktree remove --force "$T/$CASE/cards/cfix" 2>/dev/null; rm -f "$T/$CASE/cards/cfix.unfixed"
  out=$(redbuild)
  [ "$(wc -l < "$STUB/sessions" 2>/dev/null)" = 1 ] && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "cardbuild/redgreen closed when the whole file failed: $out"
}

# Bug it catches (#4720): a case still defined in the file that gives verdict "none" with exit 0 must block as now
# without running the whole file.
t_redstillthere() {
  local s out
  gonesetup a.test.mjs $'test(\x27still here\x27, () => {});' 0 0
  eng 'mainred c1 "a.test.mjs: still here" a.test.mjs '"$s" || fail "record"
  redworktree
  out=$(eng 'redproof cfix "$CONVEYOR_CARDS/cfix" "$(redissue cfix)"; echo "exit $?"; head -n 1 "$CONVEYOR_CARDS/cfix.unfixed"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 2' ] && grep -qF 'gave no result' <<<"$out" \
    && [ "$(grep -cxF 'a.test.mjs' "$STUB/runs")" = 0 ] \
    || fail "redproof ran whole file or closed a live case: $out; runs=$(cat "$STUB/runs")"
}

# Bug it catches (#4720): a file removed from main with exit 0 and verdict "none" counts as gone with no whole-file run.
t_redgonefilemissing() {
  local s out
  gonesetup absent '' 0 0
  eng 'mainred c1 "gone.test.mjs: old one" gone.test.mjs '"$s" || fail "record"
  redworktree
  out=$(eng 'redproof cfix "$CONVEYOR_CARDS/cfix" "$(redissue cfix)"; echo "exit $?"; echo "REDPASS=$REDPASS"; head -n 1 "$CONVEYOR_CARDS/cfix.unfixed"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 3' ] && [ "$(sed -n 2p <<<"$out")" = 'REDPASS=[]' ] \
    && grep -qF 'gone.test.mjs: old one' <<<"$out" && grep -qF 'no longer on main' <<<"$out" && grep -qF "$s" <<<"$out" \
    && [ "$(grep -cxF 'gone.test.mjs' "$STUB/runs")" = 0 ] \
    || fail "missing file did not close without running whole file: $out; runs=$(cat "$STUB/runs")"
}

# Bug it catches (#4720): unknown test-file language (casenames() fails) must block as now with no whole-file run.
t_redgoneunknown() {
  local s out
  gonesetup a.test $'t_other() { :; }' 0 0
  eng 'mainred c1 "a.test: old" a.test '"$s" || fail "record"
  redworktree
  out=$(eng 'redproof cfix "$CONVEYOR_CARDS/cfix" "$(redissue cfix)"; echo "exit $?"; head -n 1 "$CONVEYOR_CARDS/cfix.unfixed"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 2' ] && grep -qF 'gave no result' <<<"$out" \
    && [ "$(grep -cxF 'a.test' "$STUB/runs")" = 0 ] \
    || fail "unknown file type did not block without running whole file: $out; runs=$(cat "$STUB/runs")"
}

# Bug it catches (#4720): a non-zero run exit with verdict "none" must block as now with no whole-file run.
t_redgonenonzero() {
  local s out
  gonesetup a.test.mjs $'// old one\ntest(\x27kept\x27, () => {});' 0 1
  eng 'mainred c1 "a.test.mjs: old one" a.test.mjs '"$s" || fail "record"
  redworktree
  out=$(eng 'redproof cfix "$CONVEYOR_CARDS/cfix" "$(redissue cfix)"; echo "exit $?"; head -n 1 "$CONVEYOR_CARDS/cfix.unfixed"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 2' ] && grep -qF 'gave no result' <<<"$out" \
    && [ "$(grep -cxF 'a.test.mjs' "$STUB/runs")" = 0 ] \
    || fail "non-zero exit did not block without running whole file: $out; runs=$(cat "$STUB/runs")"
}

# Bug it catches (#4720 E1): redcasein() must share casedef() with tadebug(), so a .bats helper t_bats() does not count as a test case.
t_redgonebats() {
  local s out
  gonesetup a.test.bats $'@test "kept" {\n  :\n}\nt_bats() { :; }' 0 0
  eng 'mainred c1 "a.test.bats: t_bats" a.test.bats '"$s" || fail "record"
  redworktree
  out=$(eng 'redproof cfix "$CONVEYOR_CARDS/cfix" "$(redissue cfix)"; echo "exit $?"; head -n 1 "$CONVEYOR_CARDS/cfix.unfixed"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 3' ] && grep -qF 'a.test.bats: t_bats' <<<"$out" \
    && [ "$(grep -cxF 'a.test.bats' "$STUB/runs")" = 1 ] \
    || fail ".bats helper counted as live case: $out; runs=$(cat "$STUB/runs")"
}

# Bug it catches (F1 follow-up to #4720): when another case fails so redrun() exits non-zero, neither redgreen() nor
# redproof() may treat a verdict-"none" case whose file passed as gone or run its whole file.
t_redmixedgone() {
  local s out
  gonesetup a.test.mjs $'// test(\x27old one\x27, () => {});\ntest(\x27kept\x27, () => {});' 0 0
  printf '%s\n' 'test("x", () => {});' > "$R/b.test.mjs" && echo bad > "$R/b.txt"
  git -C "$R" add b.test.mjs b.txt && git -C "$R" commit -qm "add b" || fail "commit b"
  s=$(git -C "$R" rev-parse HEAD)
  printf '%s\n' 'L=$CONVEYOR_TEST_LOG/r; rc=0' \
    'while IFS=$'"'"'\t'"'"' read -r k f c; do' \
    '  [ "$k" = fail ] && { [ -z "${CONVEYOR_TEST_FILE:-}" ] || [ "$f" = "$CONVEYOR_TEST_FILE" ]; } || continue' \
    '  echo "${f}${c:+	$c}" >> "$STUB/runs"; echo "== $f" | tee -a "$L"' \
    '  if [ "$f" = b.test.mjs ]; then' \
    '    if grep -qx good b.txt; then echo "ok x"; echo "-- ok $f" >> "$L"; else echo "FAIL [x]: broken"; echo "-- FAIL $f" >> "$L"; rc=1; fi' \
    '  else echo "-- ok $f" >> "$L"; fi' \
    'done < "$CONVEYOR_TEST_RERUN"' 'exit $rc' > "$STUB/mainrun-cmd"
  eng 'mainred c1 "a.test.mjs: old one" a.test.mjs '"$s"' && mainred c1 "b.test.mjs: x" b.test.mjs '"$s" || fail "record"
  redworktree
  out=$(eng 'redgreen cfix "$CONVEYOR_CARDS/cfix"; echo "exit $?"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 1' ] \
    && [ "$(grep -cxF 'a.test.mjs' "$STUB/runs")" = 0 ] \
    || fail "redgreen ran whole file or closed on non-zero mixed run: $out; runs=$(cat "$STUB/runs")"
  : > "$STUB/runs"
  out=$(eng 'redproof cfix "$CONVEYOR_CARDS/cfix" "$(redissue cfix)"; echo "exit $?"; head -n 1 "$CONVEYOR_CARDS/cfix.unfixed"' 2>&1)
  [ "$(sed -n 1p <<<"$out")" = 'exit 2' ] \
    && grep -qF 'gave no result' <<<"$out" && grep -qF 'a.test.mjs: old one' <<<"$out" \
    && [ "$(grep -cxF 'a.test.mjs' "$STUB/runs")" = 0 ] \
    || fail "redproof treated a verdict-none case as gone or ran whole file on non-zero mixed run: $out; runs=$(cat "$STUB/runs")"
}
