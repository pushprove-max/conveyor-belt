#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: lib/testlines.sh codesame() and linesmove() for rerunsince(), and lib/cardland.sh cardfailed().
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# A delimiter in a case name used to make rerunsince refuse the whole list after a fix.
t_reruncaseescapes() {
  setup '[]'
  fx_wt 'echo fix >> a.txt' a.test.js '' package.json '{}'
  local name=$'a\tb\rc\\t\n' cmd
  jq -cn --arg c "$name" '{passed:[],okcases:[{file:"a.test.js",cases:[$c+"ok"]}],
    files:[{file:"a.test.js",cases:[{name:$c}]}]}' > "$FXWT.fails"
  fx_in 'h=$(git -C "$FXWT" rev-parse HEAD) &&
    rerunlist "$FXWT" old "$(cat "$FXWT.fails")" "$h" "$h" &&
    rerunsince "$FXWT" new "$h" "$(git -C "$FXWT" write-tree)" || { echo "$RERUN_WHY"; exit 1; }
    mkdir -p "$FXWT.testlog" && sed -n "s/^fail/TESTRUN case/p" "$FXWT.rerun" > "$FXWT.testlog/run" &&
    testrec "$FXWT" 1 0 > "$FXWT.rec"'
  [ "$RC" = 0 ] && grep -qxF $'ok\ta.test.js\ta\\tb\\rc\\\\t\\nok' "$FXWT.rerun" &&
    jq -e --arg c "$name" '.ranCases["a.test.js"] == [$c]' "$FXWT.rec" >/dev/null ||
    fail "the card refused or changed its cases: $(cat "$T/$CASE/run.out" "$FXWT.rerun" "$FXWT.rec")"
  cmd=$(cd "$FXWT" && CONVEYOR_TEST_RERUN=$FXWT.rerun bash "$SRC/lib/filerun.sh" --which a.test.js)
  [[ $cmd == *$'--test-name-pattern=(^| )(a\tb\rc\\\\t\n)$'* ]] || fail "wrong case filter: $cmd"
}

# Bug it catches (self-heals list): codesame() kept a JS block comment that opens after code and closes on its line
# (`f(/* one note */ 1);`) as code, so an edit of its words alone ran the file's tests again. a.js changes only such a
# comment: printed. b.js keeps its comment and changes the code after it: not printed.
t_rerunkeptblock() {
  setup '[]'
  local w=$T/$CASE/cards/c7 f
  # An unclosed comment on a line of its own breaks parsing and must lose the pass.
  for f in a.js b.js c.js; do echo x > "$R/$f"; done
  cachelistsetup a.js b.js c.js
  echo x > "$w/c.js" && printf '%s\n' 'f(/* one note */ 1);' > "$w/a.js" && printf '%s\n' 'g(1); /* a note */ h();' > "$w/b.js" \
    && git -C "$w" add -A && git -C "$w" write-tree > "$T/$CASE/ta" \
    && printf '%s\n' 'f(/* another note, longer */ 1);' > "$w/a.js" && printf '%s\n' 'g(1); /* a note */ k();' > "$w/b.js" \
    && echo "/*" >> "$w/c.js" \
    && git -C "$w" add -A || fail "the two trees could not be staged"
  LASTPASS='' cachelistrun 'printf "%s\n" a.js b.js c.js | codesame "$wt" "$(cat "$T/$CASE/ta")" "$(git -C "$wt" write-tree)" || :'
  [ "$(paste -sd ' ' - < "$T/$CASE/run.out")" = "a.js" ] \
    || fail "codesame of a.js (a closed block comment's words changed), b.js (the code after such a comment changed) and c.js (unclosed comment) did not print a.js alone: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a comment-only first fix replaces uncovered line 3 (`// a`) and covered line 4 (`x(); // b`) with
# `x(); // ab` and a blank line (`@@ -3,2 +3,2 @@`). Mapping equal-count hunks 1-to-1 moved coverage to blank line 4
# and left `x();` at line 3 uncovered, so a second fix changing line 3 to `z(); // ab` kept a stale pass for v.test.sh.
t_rerunkeptlinesmove() {
  setup '[]'
  local w=$T/$CASE/cards/c7 t1 b
  echo v > "$R/v.test.sh"; echo q > "$R/q.test.sh"; printf '%s\n' 1 2 '// a' 'x(); // b' 5 > "$R/s.js"
  cachelistsetup v.test.sh q.test.sh s.js
  b=$(git -C "$R" rev-parse HEAD:s.js) && t1=$(git -C "$w" write-tree) \
    && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" && printf 'pass\t%s\n' {v,q}.test.sh >> "$w.rerun" \
    && printf '%s\n' 1 2 'x(); // ab' '' 5 > "$w/s.js" && git -C "$w" add -A || fail "the first fix could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nq.test.sh\tq.test.sh' \
    cachelistrun 'printf "v.test.sh\ts.js\t%s\t4\t4\t%s\n" '"$b $t1"' > "$TESTLINES" || exit 1
      rerunsince "$wt" one "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tv.test.sh\npass\tq.test.sh' ] \
    || fail "after a comment-only first fix moving x(); from line 4 to line 3 (rerunsince \$wt one HEAD tree), the list did not keep v.test.sh and q.test.sh (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
  printf '%s\n' 1 2 'z(); // ab' '' 5 > "$w/s.js" && git -C "$w" add -A || fail "the second fix could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nq.test.sh\tq.test.sh' \
    cachelistrun 'rerunsince "$wt" two "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tq.test.sh' ] \
    || fail "after a second fix changing moved code line 3 to z(); // ab (rerunsince \$wt two HEAD tree), the list kept a stale pass for v.test.sh (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# Shared setup for the nocase-filter cases (#3980): a card whose fix session edited a.test.sh with real code (so
# rerunsince() writes a `changed` line in try 1), with b.test.sh in test.cardSpine, a stub file runner writing TESTRUN
# logs and results/ records, a .rerun from before the fix holding pass/ok/fail for a.test.sh plus pass for b.test.sh,
# and a real flaky.json entry so flakyoff() adds `off` for b.test.sh (a.test.sh is staged, so flakyoff() skips it).
# $1 is pass, fail or empty for a.test.sh when run with no filter.
ncf_setup() {
  local mode=$1 p b t
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' '#!/usr/bin/env bash' 'echo ok' > "$R/a.test.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'echo ok' > "$R/b.test.sh"
  git -C "$R" add a.test.sh b.test.sh || fail "base tests could not be staged"
  tune --arg cmd "bash $STUB/ncf-file.sh $mode" '.test.fileCommand = $cmd | .test.cardSpine = ["a.test.sh", "b.test.sh"]'
  fx_wt ''
  p=$(git -C "$FXWT" diff --cached --binary --no-renames HEAD | git hash-object --stdin)
  b=$(git -C "$FXWT" rev-parse HEAD)
  t=$(git -C "$FXWT" write-tree)
  printf 'change\t%s\nbase\t%s\ntree\t%s\npass\tb.test.sh\npass\ta.test.sh\nok\ta.test.sh\tkeptold\nfail\ta.test.sh\tremovedcase\n' \
    "$p" "$b" "$t" > "$FXWT.rerun"
  jq -n '{entries:[{case:"b.test.sh: bflaky",source:"card",time:"2026-01-01T00:00:00Z"}],filed:[]}' > "$ST/flaky.json"
  echo 'echo newcase' >> "$FXWT/a.test.sh"
  git -C "$FXWT" add a.test.sh || fail "fix change could not be staged"
  ncf_stub "$mode"
}

# Writes the stub file runner used by the nocase-filter cases (#3980).
ncf_stub() {
  local mode=$1
  cat > "$STUB/ncf-file.sh" <<'EOF'
#!/usr/bin/env bash
mode=$1; f=$2
log=${CONVEYOR_TEST_LOG:?}
rr=${CONVEYOR_TEST_RERUN:-}
mkdir -p "$log/results"
jq -cn --arg f "$f" '{file: $f}' > "$log/results/runner.$$"
fail_cs=''; off_cs=''
if [ -n "$rr" ] && [ -f "$rr" ]; then
  fail_cs=$(awk -F'\t' -v f="$f" '$1 == "fail" && $2 == f { print ($3 == "" ? "-" : $3) }' "$rr" | paste -sd, -)
  off_cs=$(awk -F'\t' -v f="$f" '$1 == "off" && $2 == f { print ($3 == "" ? "-" : $3) }' "$rr" | paste -sd, -)
  [ "$fail_cs" != - ] || cp "$rr" "$(dirname "$0")/rerun.whole"
fi
printf '%s\t%s\t%s\t%s\n' "$f" "$fail_cs" "$off_cs" "${CONVEYOR_TEST_CASES:-}" >> "$(dirname "$0")/runs"
if [ "$f" = a.test.sh ] || [ "$f" = x.test.sh ]; then
  case ,$fail_cs, in
    *,removedcase,*) exit 0 ;;
  esac
  [ "$mode" != empty ] || exit 0
  if [ "$mode" = fail ]; then
    jq -cn --arg f "$f" '{file: $f, case: "newcase", result: "fail"}' > "$log/results/case.$$"
    echo 'FAIL [newcase]: boom'; exit 1
  fi
  jq -cn --arg f "$f" '{file: $f, case: "newcase", result: "ok"}' > "$log/results/case.$$"
  echo 'ok newcase'; exit 0
fi
jq -cn --arg f "$f" '{file: $f, case: "bcase", result: "ok"}' > "$log/results/case.$$"
echo 'ok bcase'; exit 0
EOF
  chmod +x "$STUB/ncf-file.sh"
}

# Runs cardlanding() with minimal stand-ins for gates, settle, landing, session and block.
# $1 sets initial card variables (e.g. voids=2).
ncf_run() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT issue=$(issue 7 2026-01-01) sprompt="Build the issue." br="" parsecheck="" tmain="" away="" docpass="" mk=""
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" '"${1:-}"'
    settle() { return 0; }; redbrief() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; testedhere() { return 1; }; mutstep() { return 0; }
    orderfix() { :; }; giveway() { :; }; testrulespass() { :; }; checked() { return 0; }; mutsession() { printf "%s" "$7"; }
    verdicts() { echo "{\"verdicts\":[]}"; }; hiddentest() { return 0; }; keepbody() { :; }
    cardland() { echo landed > "$T/$CASE/landed"; go=end; return 0; }
    session() { printf "%s" "$2" > "$T/$CASE/prompt"; echo "{}"; }
    block() { printf "%s" "$4" > "$T/$CASE/block"; [ ! -f "$3.rerun" ] || cp "$3.rerun" "$T/$CASE/kept.rerun"; go=end; }
    echo "{}" > "$wt.ready"
    go=end; cardlanding; echo "go=$go tfix=$tfix voids=$voids"'
}

# Bug it catches (#3980): after a real fix removes a failed test case, rerunsince() writes a `changed` line and try 1
# runs a.test.sh (filtered to the missing case, 0 cases) and b.test.sh (passes). dropfilter() must record b.test.sh's
# pass, clear changed/main lines, replace a.test.sh's result lines with a bare `fail` line, keep off lines, log why,
# and land on try 2 without re-running b.test.sh.
t_nocasefilterwhole() {
  ncf_setup pass
  ncf_run
  [ "$RC" = 0 ] && [ -s "$T/$CASE/landed" ] && [ ! -s "$T/$CASE/block" ] && [ ! -s "$T/$CASE/prompt" ] \
    || fail "cardlanding did not pass and land after dropping the empty filter (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  grep -qF 'conveyor: card c7: its filter (removedcase) ran no case, so a.test.sh runs whole' "$T/$CASE/run.out" \
    || fail "log did not report dropping the empty filter: $(cat "$T/$CASE/run.out")"
  [ "$(grep '^a\.test\.sh' "$STUB/runs")" = $'a.test.sh\tremovedcase\t\t\na.test.sh\t-\t\t' ] \
    && [ "$(grep -c '^b\.test\.sh' "$STUB/runs")" = 1 ] \
    || fail "expected try 1 to run a.test.sh (filtered) and b.test.sh once, and try 2 to run only a.test.sh whole: $(cat "$STUB/runs")"
  ! grep -qE $'^(changed|main|from|tested)\t' "$STUB/rerun.whole" \
    && ! grep -qE $'^(ok|pass)\ta\.test\.sh(\t|$)' "$STUB/rerun.whole" \
    && grep -qxF $'fail\ta.test.sh' "$STUB/rerun.whole" \
    && ! grep -qxF $'fail\ta.test.sh\tremovedcase' "$STUB/rerun.whole" \
    && grep -qxF $'pass\tb.test.sh' "$STUB/rerun.whole" \
    && grep -qxF $'off\tb.test.sh\tbflaky' "$STUB/rerun.whole" \
    || fail "rerun list passed to try 2 did not replace a.test.sh filter with bare fail, clear changed lines, and keep off and b.test.sh: $(cat "$STUB/rerun.whole")"
  grep -qxF $'pass\tb.test.sh' "$FXWT.rerun" && grep -qxF $'pass\ta.test.sh' "$FXWT.rerun" \
    || fail "rerun list after pass lost b.test.sh or a.test.sh pass: $(cat "$FXWT.rerun")"
}

# A changed file that still runs no case whole must reach a fix, even after two void runs.
t_nocasefilterempty() {
  ncf_setup empty
  ncf_run 'voids=1'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/block" ] && [ ! -s "$T/$CASE/landed" ] \
    && [ "$(grep '^a\.test\.sh' "$STUB/runs")" = $'a.test.sh\tremovedcase\t\t\na.test.sh\t-\t\t' ] \
    && grep -qF 'zero cases:' "$T/$CASE/prompt" && grep -qF 'go=next tfix=1 voids=0' "$T/$CASE/run.out" \
    || fail "empty whole retry did not reach a zero-case fix: $(cat "$T/$CASE/run.out" "$STUB/runs")"
}

# Bug it catches (#3980): when the whole-file retry after dropping an empty filter fails on a real case, the card must
# go to a fix session with that failure instead of blocking as a run with no result, without re-running b.test.sh.
t_nocasefilterfail() {
  ncf_setup fail
  ncf_run
  [ "$RC" = 0 ] && [ -s "$T/$CASE/prompt" ] && [ ! -s "$T/$CASE/block" ] && [ ! -s "$T/$CASE/landed" ] \
    || fail "whole-file failure after dropping empty filter did not go to a fix session (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  grep -qF 'newcase' "$T/$CASE/prompt" && grep -qF 'go=next tfix=1' "$T/$CASE/run.out" \
    || fail "fix prompt or state did not record the whole-file failure: $(cat "$T/$CASE/run.out" "$T/$CASE/prompt")"
  [ "$(grep -c '^b\.test\.sh' "$STUB/runs")" = 1 ] \
    || fail "kept pass b.test.sh was re-run on try 2: $(cat "$STUB/runs")"
}

# Bug it catches (#3980): when the 3rd void run hits a filter that ran no case, the card still blocks at 3 runs with the
# existing reason, and the kept .rerun drops changed lines and replaces the stale filter with bare fail so a retry runs
# the file whole without re-running b.test.sh.
t_nocasefiltervoid3() {
  ncf_setup pass
  ncf_run 'voids=2'
  [ "$RC" = 0 ] && [ -s "$T/$CASE/block" ] && [ ! -s "$T/$CASE/landed" ] \
    || fail "card with voids=2 and an empty filter did not block on the 3rd void run (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qF 'the changed tests gave no result 3 times in a row (a.test.sh: its filter (removedcase) ran no case, and the run passed); nothing landed.' "$T/$CASE/block" \
    || fail "block reason changed: $(cat "$T/$CASE/block")"
  ! grep -qE $'^(changed|main|from|tested)\t' "$T/$CASE/kept.rerun" \
    && ! grep -qE $'^(ok|pass)\ta\.test\.sh(\t|$)' "$T/$CASE/kept.rerun" \
    && grep -qxF $'fail\ta.test.sh' "$T/$CASE/kept.rerun" \
    && ! grep -qxF $'fail\ta.test.sh\tremovedcase' "$T/$CASE/kept.rerun" \
    && grep -qxF $'pass\tb.test.sh' "$T/$CASE/kept.rerun" \
    && grep -qxF $'off\tb.test.sh\tbflaky' "$T/$CASE/kept.rerun" \
    || fail "kept rerun list of blocked card did not replace a.test.sh filter with bare fail, clear changed lines, and keep off and b.test.sh: $(cat "$T/$CASE/kept.rerun")"
}

# Bug it catches (#3980): when only its fail line put x.test.sh on the list (failsleft(), not in owntests() or
# test.cardSpine), removing that fail line dropped x.test.sh on try 2 even though the log said it runs whole. Writing
# bare `fail<TAB>x.test.sh` keeps failsleft() selecting x.test.sh whole on try 2, while preserving off on x.test.sh.
t_nocasefilterfailsleft() {
  local p b t
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' '#!/usr/bin/env bash' 'echo ok' > "$R/x.test.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'echo ok' > "$R/b.test.sh"
  git -C "$R" add x.test.sh b.test.sh || fail "base tests could not be staged"
  tune --arg cmd "bash $STUB/ncf-file.sh pass" '.test.fileCommand = $cmd | .test.cardSpine = ["b.test.sh"]'
  fx_wt ''
  p=$(git -C "$FXWT" diff --cached --binary --no-renames HEAD | git hash-object --stdin)
  b=$(git -C "$FXWT" rev-parse HEAD)
  t=$(git -C "$FXWT" write-tree)
  printf 'change\t%s\nbase\t%s\ntree\t%s\npass\tb.test.sh\nfail\tx.test.sh\tremovedcase\n' "$p" "$b" "$t" > "$FXWT.rerun"
  jq -n '{entries:[{case:"x.test.sh: xflaky",source:"card",time:"2026-01-01T00:00:00Z"}],filed:[]}' > "$ST/flaky.json"
  printf '%s\n' '#!/usr/bin/env bash' 'echo ok' > "$FXWT/y.test.sh"
  git -C "$FXWT" add y.test.sh || fail "moved test file could not be staged"
  ncf_stub pass
  ncf_run
  [ "$RC" = 0 ] && [ -s "$T/$CASE/landed" ] && [ ! -s "$T/$CASE/block" ] \
    || fail "cardlanding did not pass and land with x.test.sh added only by failsleft() (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  grep -qF 'conveyor: card c7: its filter (removedcase) ran no case, so x.test.sh runs whole' "$T/$CASE/run.out" \
    || fail "log did not report x.test.sh running whole: $(cat "$T/$CASE/run.out")"
  [ "$(grep '^x\.test\.sh' "$STUB/runs")" = $'x.test.sh\tremovedcase\txflaky\t\nx.test.sh\t-\txflaky\t' ] \
    && [ "$(grep -c '^b\.test\.sh' "$STUB/runs")" = 1 ] \
    && [ "$(grep -c '^y\.test\.sh' "$STUB/runs")" = 1 ] \
    || fail "expected x.test.sh filtered then whole (keeping xflaky off), and b.test.sh and y.test.sh run only in try 1: $(cat "$STUB/runs")"
  grep -qxF $'fail\tx.test.sh' "$STUB/rerun.whole" \
    && grep -qxF $'off\tx.test.sh\txflaky' "$STUB/rerun.whole" \
    && grep -qxF $'pass\tb.test.sh' "$STUB/rerun.whole" \
    && grep -qxF $'pass\ty.test.sh' "$STUB/rerun.whole" \
    || fail "rerun list passed to try 2 did not keep bare fail and off for x.test.sh and passes for b.test.sh and y.test.sh: $(cat "$STUB/rerun.whole")"
}

# Bug it catches (h2e17e8e0dc3d): cardfailed() (lib/cardland.sh) emitted a repeat test block without the fix-round
# count (tfix), so the Board and blockhead() (lib/push.sh) both omitted the fix-round count.
t_rerunrepeathead() {
  setup '[]'; fx_wt "echo two >> a.txt" b.txt one
  mkdir -p "$FXWT.testlog"
  printf '%s\n' 'TESTRUN files=1' '== b.test' '-- FAIL b.test' > "$FXWT.testlog/files"
  printf '%s\n' '== b.test' 'FAIL [flaky]: nope' '-- FAIL b.test' > "$FXWT.test"
  fx_in 'verdicts() { echo "{\"verdicts\":[]}"; }; testrulespass() { :; }; record() { :; }; keepbody() { :; }; testattempt() { :; }
    block() { printf "%s\n" "$4" > "$T/$CASE/blocked"; }
    testsigkeep "$FXWT" "$(testfails "$FXWT.test" 1)" || exit 3
    c=c7 n=7 wt=$FXWT rc=1 sec=1 tfix=1 own="" voids=0 repaired="" tmain="" issue="{}" cardfailed
    r=$(head -n 1 "$T/$CASE/blocked")
    printf "%s\n%s\n%s\n%s\n" "$r" "$(blockhead "$r")" "$(blockhead "the changed tests failed again $(testrepeatwhy 2) (exit 1); nothing landed.")" "$(blockhead "the changed tests failed again $(testrepeatwhy) (exit 1); nothing landed.")"'
  [ "$RC" = 0 ] \
    && [[ $(sed -n 1p "$T/$CASE/run.out") == *"the same way as before an earlier test-fix round:"*", after 1 fix round (exit 1); nothing landed." ]] \
    && [ "$(sed -n 2p "$T/$CASE/run.out")" = 'the tests failed the same way after 1 fix round' ] \
    && [ "$(sed -n 3p "$T/$CASE/run.out")" = 'the tests failed the same way after 2 fix rounds' ] \
    && [ "$(sed -n 4p "$T/$CASE/run.out")" = 'the tests failed the same way as before an earlier fix round' ] \
    || fail "cardfailed or blockhead missed the repeat fix-round count (exit $RC): $(cat "$T/$CASE/run.out" 2>&1)"
}
