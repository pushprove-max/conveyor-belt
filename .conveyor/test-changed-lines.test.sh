#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Issue 1830: a change runs only the cases that ran a changed line. The coverage map (coverage.sh) keeps, for a
# function more than 50 units ran, the units that ran each of its lines, and test-changed.sh (covof, covlines) runs
# only those of the changed lines. Bug it catches: a 2-line change to one branch of testrun.sh tests(), which 573 of
# 3132 cases ran, picked 387 test files; and a function the map did not hold with more than 25 callers ran its file's
# whole area (callersof's cap): 86 files for cardland.sh. And a change to a condition line ran every unit that tested
# it, not the units that ran the code it guards (the rule `branch`): 586 units for testrun.sh tests()'s pretest `if`,
# whose branch 1 unit ran.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P); ROOT=$(dirname "$HERE")
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
# The loop's test step sets these: left set, the scratch test-changed.sh runs below would select the card's files too.
unset CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_LOG CONVEYOR_TEST_FILELIST CONVEYOR_TEST_RERUN CONVEYOR_TEST_CASES
# Each covof below also runs its bash twin (covsh), and a run whose pylib.testsel answer differs stops (#2193).
export CONVEYOR_PY_VERIFY=1
bad=0; n=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
no() { n=$((n + 1)); echo "not ok $n - $1"; bad=1; }

# A scratch checkout: f.sh's big() (line 4 runs on the x path alone, line 6 on the other) and gate() (its guarded
# lines 12, 15 and 19 run on the x path alone, 16 and 22 on none), run by the 60 cases of a.test.sh (c01 and c02 take
# the x path); g.sh's lone(), which the map does not hold, named by 26 functions of
# h.sh and by b.test.sh's case alone; g.sh's area also lists d.test.sh, which names none of them.
R=$T/r; mkdir -p "$R/.conveyor" "$R/conveyor/lib" "$R/conveyor/tests"
cp "$HERE/coverage.sh" "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/lint-shell.sh" "$R/.conveyor/"
cp "$ROOT/conveyor/lib/portable.sh" "$ROOT/conveyor/lib/loadfactor.sh" "$ROOT/conveyor/lib/code.awk" "$R/conveyor/lib/"
# The scratch test-changed.sh runs the engine's pylib.testsel (tsel): the scratch checkout holds no pylib/.
export CONVEYOR_TESTSEL_CODE=$ROOT/conveyor
printf '%s\n' '{"outside": "conveyor/lib/portable.sh"}' '{"outside": "conveyor/lib/loadfactor.sh"}' '{"outside": "conveyor/lib/code.awk"}' '{"area": "a", "file": "conveyor/lib/f.sh"}' '{"area": "a", "test": "a.test.sh"}' \
  '{"area": "g", "file": "conveyor/lib/g.sh"}' '{"area": "g", "file": "conveyor/lib/h.sh"}' '{"area": "g", "test": "b.test.sh"}' \
  '{"area": "g", "test": "d.test.sh"}' '{"area": "g", "file": "conveyor/conveyor.sh"}' > "$R/.conveyor/engine-areas.json"
# callersof reads conveyor.sh's start-up lines (a changed function they name runs the area).
printf '#!/usr/bin/env bash\ntrue\n' > "$R/conveyor/conveyor.sh"
printf '%s\n' 'big() {' '  echo start' '  if [ "${1:-}" = x ]; then' '    echo x' '  else' '    echo y' '  fi' '  echo end' '}' \
  'gate() {' '  if [ "${1:-}" = x ]; then' '    echo x' '  fi' '  case "${1:-}" in' '    x) echo cx ;;' '    z) echo cz ;;' '  esac' \
  '  [ "${1:-}" != x ] || {' '    echo gx' '  }' '  if [ "${1:-}" = z ]; then' '    echo z' '  fi' '}' > "$R/conveyor/lib/f.sh"
printf 'lone() {\n  echo lone\n}\n' > "$R/conveyor/lib/g.sh"
for i in $(seq -w 1 26); do printf 'hc%s() {\n  lone\n}\n' "$i"; done > "$R/conveyor/lib/h.sh"
for i in $(seq -w 1 60); do [ "$i" -le 2 ] && a=x || a=y; printf 't_c%s() {\n  big %s\n  gate %s\n}\n' "$i" "$a" "$a"; done > "$R/conveyor/tests/a.test.sh"
printf 't_bone() {\n  hc01\n}\n' > "$R/conveyor/tests/b.test.sh"
printf 't_done() {\n  :\n}\n' > "$R/conveyor/tests/d.test.sh"
cat > "$R/conveyor/conveyor.test.sh" <<'EOF'
cd "$(dirname "$0")/.." || exit 1
. conveyor/lib/portable.sh && p_tools || exit 1
for f in conveyor/lib/f.sh conveyor/lib/g.sh conveyor/lib/h.sh conveyor/tests/*.test.sh; do . "$f"; done
for c in ${CONVEYOR_SHELL_TEST_CASE//,/ }; do "t_$c" > /dev/null || exit 1; done
EOF
for c in test-lint no-browser-tests no-records-split; do : > "$R/.conveyor/$c.sh"; done
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init || no "the scratch checkout could not be made"
SHA=$(git -C "$R" rev-parse HEAD)
M=$R/.conveyor/coverage.jsonl F=$T/fx; mkdir -p "$F"
(cd "$R" && bash .conveyor/test-changed.sh --funcs conveyor/lib/f.sh) | sed 's|^|conveyor/lib/f.sh\t|' > "$F/sums"
# The map as coverage.sh writes it from a trace of the 60 cases (--write): big() run by each, its lines 2, 3 and 8 by
# each, line 4 by c01 and c02, line 6 by the rest.
for i in $(seq -w 1 60); do
  printf 'conveyor/lib/f.sh\tbig\tconveyor/conveyor.test.sh\tc%s\n' "$i" >> "$F/runs"
  for l in 2 3 8 $([ "$i" -le 2 ] && echo 4 || echo 6); do printf 'conveyor/lib/f.sh\tbig\t%s\tconveyor/conveyor.test.sh\tc%s\n' "$l" "$i"; done >> "$F/lines"
done
mapat() { # <sha>: the map, committed
  bash "$HERE/coverage.sh" --write 2026-11-27T00:00:00Z "$F/sums" "$F/runs" "$F/lines" "$1" > "$M" && git -C "$R" add -A && git -C "$R" commit -qm map
}
# cases: the engine cases test-changed.sh runs for the working tree's change (its log's TESTRUN case lines), sorted;
# its exit status in $F/rc.
cases() {
  rm -rf "$F/log"; mkdir "$F/log"; (cd "$R" && CONVEYOR_TEST_LOG=$F/log bash .conveyor/test-changed.sh) > "$F/out" 2>&1; echo $? > "$F/rc"
  sed -n 's/^TESTRUN case	conveyor\/tests\/a.test.sh	//p' "$F/log/test-changed.log" | LC_ALL=C sort | paste -sd ' ' -
}
mapat "$SHA" || no "the map could not be written"

# Done when 1: a change to line 4, which only c01 and c02 ran, runs those two and no other case of big()'s 60.
sed -i.bak '4s/echo x/echo X/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(cases)
[ "$got" = "c01 c02" ] && grep -qxF 'coverage map rule: conveyor/lib/f.sh big(): lines' "$F/out" \
  && ok "a change to a line two of a function's 60 cases ran runs those two, by the rule lines" \
  || no "line 4 of big() changed (run by c01, c02): ran '$got': $(cat "$F/out")"
# #2193: covof's math is pylib.testsel's (covpy), and under CONVEYOR_PY_VERIFY=1 (as each run here) its bash twin
# (covsh) gives the same answer or the run stops. Bug it catches: a twin never compared, so this file's runs prove no
# parity; the twin's answer used in place of pylib.testsel's; or a run that names the mismatch and still exits 0
# (its exit is checked, not only its lines). The twin here reads no changed line (no covlines);
# the scratch test-changed.sh so edited is a changed shell file of the run too, which the run may read first.
cp "$R/.conveyor/test-changed.sh" "$F/tc.sh" && sed -i.bak 's/^  covlines "\$f" "\$a" "\$@"$/  :/' "$R/.conveyor/test-changed.sh" \
  && rm -f "$R/.conveyor/test-changed.sh.bak" && ! cmp -s "$F/tc.sh" "$R/.conveyor/test-changed.sh" || no "the scratch twin could not be made to differ"
got=$(cases)
[ -z "$got" ] && [ "$(cat "$F/rc")" = 1 ] && grep -qE '^test-changed: CONVEYOR_PY_VERIFY: covof of [^ ]+: pylib.testsel gives \{.*\}, its bash twin \(covsh\) \{.*\}; nothing run$' "$F/out" \
  && ok "under CONVEYOR_PY_VERIFY=1, a bash twin whose answer differs from pylib.testsel's stops the run, naming both" \
  || no "line 4 of big() changed, the twin reading no line: ran '$got', exit $(cat "$F/rc"), want 1: $(cat "$F/out")"
got=$(CONVEYOR_PY_VERIFY=0 cases)
[ "$got" = "c01 c02" ] && ok "with no CONVEYOR_PY_VERIFY, the selection is pylib.testsel's (the twin, which reads no line, is not run)" \
  || no "line 4 of big() changed, CONVEYOR_PY_VERIFY=0: ran '$got', want 'c01 c02': $(cat "$F/out")"
cp "$F/tc.sh" "$R/.conveyor/test-changed.sh"
# #2193: a coverage map pylib.testsel refuses (a merge marker left in it) is left out, as the bash selector left it, and
# the run says the line it refused. Bugs it catches: the refusal was dropped, so nothing said why the map chose nothing;
# and (E8) a fallback that drops or adds cases: the run selects what it selects with no map at all, and under
# CONVEYOR_PY_VERIFY=1 its bash twin, which reads no broken map either, is compared too (a differing twin exits 1).
# Each file's cases, not a.test.sh's alone: a fallback that added b.test.sh's or d.test.sh's case passed (E8).
allcases() { cases > /dev/null; grep -a '^TESTRUN case	' "$F/log/test-changed.log" | cut -f2,3 | LC_ALL=C sort | paste -sd ' ' -; }
git -C "$R" rm -q "$M" && git -C "$R" commit -qm 'no map' -- "$M" && want=$(allcases) && git -C "$R" reset -q HEAD~1 \
  && git -C "$R" checkout -q -- "$M" && [ -n "$want" ] || no "the selection with no map could not be read: '$want'"
printf '<<<<<<< HEAD\n' >> "$M" && git -C "$R" commit -qm 'a broken map' -- "$M" || no "the broken map could not be committed"
got=$(allcases)
[ "$(cat "$F/rc")" = 0 ] && [ "$got" = "$want" ] \
  && grep -qE '^test-changed: pylib.testsel cov of conveyor/lib/f.sh refused its input: testsel: coverage.jsonl line [0-9]+: no JSON$' "$F/out" \
  && ok "a coverage map with a broken line is left out, and the run names the line" \
  || no "line 4 of big() changed, a merge marker in the map: ran '$got', want '$want' (no map), exit $(cat "$F/rc"), want 0 and the refused line: $(cat "$F/out")"
git -C "$R" reset -q HEAD~1 && git -C "$R" checkout -q -- "$M"
git -C "$R" checkout -q -- conveyor/lib/f.sh
# A line no command started on in the trace (`else`, line 5) stands as the nearest lines before and after it that have
# rows: 4 and 6. (A comment added to it would be a comment-only change, which runs no test at all.)
sed -i.bak '5s/else/else :/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(cases); want=$(seq -w 1 60 | sed 's/^/c/' | paste -sd ' ' -)
[ "$got" = "$want" ] && ok "a changed line with no row (else) runs the cases of the lines around it" || no "line 5 (else) changed: ran '$got'"
git -C "$R" checkout -q -- conveyor/lib/f.sh
# Card 1798: a comment line changed beside a changed line of code is no changed line. A comment added after line 4
# (the x path, which c01 and c02 ran) with a change to line 6 (the other path) runs the 58 cases of line 6. Bug it
# catches: the comment stood as the lines around it, so the cases of the x path ran too (on the engine, a comment
# changed above a changed line of control() ran the 47 units of the branch above it, none of which reaches the line).
edit() { awk "$1" "$R/conveyor/lib/f.sh" > "$T/e" && cat "$T/e" > "$R/conveyor/lib/f.sh"; } # <awk program>
edit 'NR == 6 { sub(/echo y/, "echo Y") } { print } NR == 4 { print "    # a note" }'
got=$(cases); want=$(seq -w 3 60 | sed 's/^/c/' | paste -sd ' ' -)
[ "$got" = "$want" ] && grep -qxF 'coverage map rule: conveyor/lib/f.sh big(): lines' "$F/out" \
  && ok "a comment added beside a changed line of code selects no case of its own" \
  || no "a comment added after line 4 and line 6 of big() changed (run by c03 to c60): ran '$got': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh
# A function whose comment lines alone changed is no changed function: a comment added in gate(), which the map does
# not hold, with a change to line 4 of big(), runs the two cases of that line. Bug it catches: gate() counted as
# changed, the map had no row of it, and each test that names it ran (all 60 cases).
edit 'NR == 4 { sub(/echo x/, "echo X") } { print } NR == 11 { print "    # a note" }'
got=$(cases)
[ "$got" = "c01 c02" ] && grep -qxF 'coverage map rule: conveyor/lib/f.sh big(): lines' "$F/out" && ! grep -qF 'gate()' "$F/out" \
  && ok "a function whose comment lines alone changed selects no case" \
  || no "a comment added in gate() and line 4 of big() changed (run by c01, c02): ran '$got': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh
# Issue 1829: a function the change adds to one file (added(), g.sh) and calls from a new line of a function of another
# file (big(), f.sh, its line 4) is reached only through that line, whose cases the map gives: c01 and c02. Bug it
# catches: callersof took big() as a caller of added() and ran each test file that holds the word `big`, whole: all 60
# cases of a.test.sh (on the engine, 19 case files and 2 Board test files that hold the word `verdicts`).
printf 'added() {\n  echo added\n}\n' >> "$R/conveyor/lib/g.sh"
sed -i.bak '4s/echo x/added/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(cases)
[ "$got" = "c01 c02" ] && grep -qxF 'coverage map rule: conveyor/lib/g.sh added(): callersof' "$F/out" \
  && grep -qxF 'coverage map rule: conveyor/lib/f.sh big(): lines' "$F/out" \
  && ok "an added function called from a new line of another changed file runs the cases of that line, not each test that names the caller" \
  || no "added() added to g.sh and called from line 4 of big() (run by c01, c02): ran '$got': $(cat "$F/out")"
# A run again after a session changed g.sh (the list's `changed` line; a.test.sh passed before): g.sh is picked alone,
# as a file of the same change, and the two cases of the calling line run again. Bugs it catches: picked alone, added()
# ran each case that names big (60); and with its caller left out, a change to it ran no case again.
printf 'change\tabc\npass\tconveyor/tests/a.test.sh\nchanged\tconveyor/lib/g.sh\n' > "$F/rerun"
rm -rf "$F/log"; mkdir "$F/log"; (cd "$R" && CONVEYOR_TEST_LOG=$F/log CONVEYOR_TEST_RERUN=$F/rerun bash .conveyor/test-changed.sh) > "$F/out" 2>&1
got=$(sed -n 's/^TESTRUN case	conveyor\/tests\/a.test.sh	//p' "$F/log/test-changed.log" | LC_ALL=C sort | paste -sd ' ' -)
[ "$got" = "c01 c02" ] && ok "a run again after a session changed the added function runs the cases of the line that calls it" \
  || no "a run again, g.sh changed by a session, a.test.sh passed before: ran '$got': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh
# The caller's file is not in the change (big() called added() before): its name still brings its tests, as lone()'s
# callers do below. added() changed alone runs each case of a.test.sh, which names big.
sed -i.bak '4s/echo x/added/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak" && git -C "$R" commit -qam "big calls added" \
  || no "the commit of big()'s call could not be made"
sed -i.bak 's/echo added/echo more/' "$R/conveyor/lib/g.sh" && rm -f "$R/conveyor/lib/g.sh.bak"
got=$(cases); want=$(seq -w 1 60 | sed 's/^/c/' | paste -sd ' ' -)
[ "$got" = "$want" ] && ok "a changed function runs the tests that name a caller the change does not touch" \
  || no "added() changed, called by big() since before the change: ran '$got': $(cat "$F/out")"
git -C "$R" reset -q --hard HEAD~1
# Issue 1829: a link of f.sh to a.test.sh (a landing that changed f.sh broke it once). The map holds each case of
# a.test.sh, so a change to line 4 of big() runs the two cases that ran the line. Bug it catches: the link ran the case
# file whole, all 60 cases (on the engine, six case files whole, none of whose 70 cases runs the changed function).
echo '{"conveyor/lib/f.sh": ["conveyor/tests/a.test.sh"]}' > "$R/.conveyor/test-links.json" && git -C "$R" add -A && git -C "$R" commit -qm link \
  || no "the link could not be committed"
sed -i.bak '4s/echo x/echo X/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(cases)
[ "$got" = "c01 c02" ] && ok "a linked case file whose cases the map holds runs the cases the map gives the change, not whole" \
  || no "line 4 of big() changed, f.sh linked to a.test.sh: ran '$got': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh
# Issue 1829: the links are read as the engine reads them. f.sh links two Board test files; with no pass on record
# both are listed, and with a pass of w.test.mjs on record in the state folder (the files it read) only v.test.mjs is:
# the engine runs w.test.mjs when that pass read a changed file. Bug it catches: a session's own run followed each
# link of the file, so it ran tests a card's Test step does not (the Board test files a link of mainred.sh names).
mkdir -p "$R/.claude/scripts/__tests__" "$R/conveyor/jq" "$F/state" && cp "$ROOT/conveyor/jq/linkslive.jq" "$R/conveyor/jq/"
for i in v w; do printf "test('%s', () => {});\n" "$i" > "$R/.claude/scripts/__tests__/$i.test.mjs"; done
echo '{"conveyor/lib/f.sh": [".claude/scripts/__tests__/v.test.mjs", ".claude/scripts/__tests__/w.test.mjs"]}' > "$R/.conveyor/test-links.json"
printf '#!/usr/bin/env bash\n[ "${1:-}" != state-dir ] || echo "%s"\n' "$F/state" > "$R/conveyor/conveyor.sh"
git -C "$R" add -A && git -C "$R" commit -qm 'board links' || no "the Board links could not be committed"
sed -i.bak '4s/echo x/echo X/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
listed() { (cd "$R" && CONVEYOR_TEST_LIST=$F/ls bash .conveyor/test-changed.sh) > "$F/out" 2>&1; grep -F .test.mjs "$F/ls" | sed 's|.*/||' | LC_ALL=C sort | paste -sd ' ' -; }
got=$(listed)
[ "$got" = "v.test.mjs w.test.mjs" ] && ok "with no pass on record each linked test file is listed" || no "f.sh changed, no pass on record: listed '$got': $(cat "$F/out")"
printf 'h1\tc0\t.claude/scripts/__tests__/w.test.mjs\tconveyor/lib/g.sh\n' > "$F/state/testpasses.tsv"
got=$(listed)
[ "$got" = v.test.mjs ] && ok "a link to a test file that has a pass on record is not followed, as in a card's Test step" \
  || no "f.sh changed, a pass of w.test.mjs on record: listed '$got': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh; git -C "$R" reset -q --hard HEAD~1
# The loop asks which files of its list a run would start with no case (CONVEYOR_TEST_NOCASE, in the list mode): of
# a.test.sh, b.test.sh and d.test.sh, the two that hold no case of the change, and a one-file run of one of them runs
# no case. Bug it catches: the loop started each linked case file, and its one-file run made the selection and ran no
# case (4 files of card 1829, 26 s each).
sed -i.bak '4s/echo x/echo X/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
printf 'conveyor/tests/%s.test.sh\n' a b d > "$F/fl"; rm -f "$F/nc" "$F/ls" "$F/nw" "$F/why"
(cd "$R" && CONVEYOR_TEST_LIST=$F/ls CONVEYOR_TEST_NOCASE=$F/nc CONVEYOR_TEST_NARROWED=$F/nw CONVEYOR_TEST_WHY=$F/why CONVEYOR_TEST_FILELIST=$F/fl bash .conveyor/test-changed.sh) > "$F/out" 2>&1
[ "$(LC_ALL=C sort "$F/nc" 2>&1 | paste -sd ' ' -)" = "conveyor/tests/b.test.sh conveyor/tests/d.test.sh" ] && grep -qxF conveyor/tests/a.test.sh "$F/ls" \
  && ok "the list mode names the listed case files a run would start with no case" \
  || no "line 4 of big() changed, the list a, b and d: no-case files '$(cat "$F/nc" 2>&1)', list '$(cat "$F/ls" 2>&1)': $(cat "$F/out")"
# The same list says the coverage map chose it (CONVEYOR_TEST_NARROWED). Bug it catches: a list the map chose that kept
# every linked file was read by the loop as a whole area, and its cap left out linked files and the map's other files
# (conveyor/lib/testlist.sh selfirst()).
[ -e "$F/nw" ] && ok "the list mode says the coverage map narrowed its list" \
  || no "line 4 of big() changed, the list a, b and d: no narrowed file: $(cat "$F/out")"
# The same list names the function that selected each file the map chose (CONVEYOR_TEST_WHY): big() for a.test.sh,
# whose cases c01 and c02 ran its line 4. Bug it catches: the loop gave a.test.sh the reason cov:conveyor/lib/f.sh, the
# changed file, as it could not learn the function (conveyor/lib/cardlist.sh listreasons()).
[ "$(cat "$F/why" 2>&1)" = $'conveyor/tests/a.test.sh\tbig' ] && ok "the list mode names the function that selected each file the map chose" \
  || no "line 4 of big() changed, the list a, b and d: why file '$(cat "$F/why" 2>&1)': $(cat "$F/out")"
# It says so too when the map's list keeps every file the loop gave (a.test.sh alone, whose c01 and c02 the map
# selects). Bug it catches: a marker made only when a linked file was left out leaves this list read as a whole area.
printf 'conveyor/tests/a.test.sh\n' > "$F/fa"; rm -f "$F/ls" "$F/nw"
(cd "$R" && CONVEYOR_TEST_LIST=$F/ls CONVEYOR_TEST_NARROWED=$F/nw CONVEYOR_TEST_FILELIST=$F/fa bash .conveyor/test-changed.sh) > "$F/out" 2>&1
[ "$(cat "$F/ls" 2>&1)" = conveyor/tests/a.test.sh ] && [ -e "$F/nw" ] \
  && ok "the list mode says the coverage map narrowed a list that keeps every linked file" \
  || no "line 4 of big() changed, the list a alone: list '$(cat "$F/ls" 2>&1)', narrowed file there: $([ -e "$F/nw" ] && echo yes || echo no): $(cat "$F/out")"
(cd "$R" && CONVEYOR_TEST_FILELIST=$F/fl bash .conveyor/test-changed.sh --file conveyor/tests/b.test.sh) > "$F/out" 2>&1
grep -qxF 'test-changed: --file: the coverage map selects none of the cases of conveyor/tests/b.test.sh for this change: none run' "$F/out" \
  && ok "a one-file run of a file the list mode names so runs no case" || no "a one-file run of b.test.sh, line 4 of big() changed: $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh
# A test file outside the engine's runner that the map traced (a Board test, as the map gives control() to
# dashboard-server-setup.test.sh) gets its function in the why file too: x.test.sh ran big()'s line 4 as a whole file.
# Bugs it catches: with no COVFN line for such a file the loop gave it the reason cov:conveyor/lib/f.sh, the changed
# file, and the why check above sees only an engine case file's reason (COVCASEFN); and pylib.testsel's units with no
# function first, which covof refused, so the map chose no file at all.
X=.claude/scripts/__tests__/x.test.sh; mkdir -p "$R/${X%/*}" && printf 'true\n' > "$R/$X"
printf 'conveyor/lib/f.sh\tbig\t%s\t\n' "$X" | cat "$F/runs" - > "$F/xruns"
printf 'conveyor/lib/f.sh\tbig\t%s\t%s\t\n' 2 "$X" 3 "$X" 4 "$X" 8 "$X" | cat "$F/lines" - > "$F/xlines"
bash "$HERE/coverage.sh" --write 2026-11-27T00:00:00Z "$F/sums" "$F/xruns" "$F/xlines" "$SHA" > "$M" \
  && git -C "$R" add -A && git -C "$R" commit -qm 'x.test.sh traced' || no "the map with x.test.sh could not be committed"
sed -i.bak '4s/echo x/echo X/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
rm -f "$F/ls" "$F/why"
(cd "$R" && CONVEYOR_TEST_LIST=$F/ls CONVEYOR_TEST_WHY=$F/why bash .conveyor/test-changed.sh) > "$F/out" 2>&1
grep -qxF "$X" "$F/ls" && grep -qxF "$X"$'\tbig' "$F/why" \
  && ok "the list mode names the function that selected a test file outside the engine's runner" \
  || no "line 4 of big() changed, run by $X too: list '$(cat "$F/ls" 2>&1)', why file '$(cat "$F/why" 2>&1)': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh; git -C "$R" reset -q --hard HEAD~1
# The selection of a tree is made once a step: two one-file runs of a.test.sh in one step's log folder run the same
# two cases, and the second says it kept the selection; a third, of another tree (line 6 changed too), makes its own
# and runs each case. Bug it catches: each one-file run made the whole selection again (26 s each on card 1829).
sed -i.bak '4s/echo x/echo X/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
rm -rf "$F/log"; mkdir "$F/log"
onerun() {
  : > "$F/log/test-changed.log"; (cd "$R" && CONVEYOR_TEST_LOG=$F/log bash .conveyor/test-changed.sh --file conveyor/tests/a.test.sh) > "$F/one$1" 2>&1
  sed -n 's/^TESTRUN case	conveyor\/tests\/a.test.sh	//p' "$F/log/test-changed.log" | LC_ALL=C sort | paste -sd ' ' -
}
kept='test-changed: the selection of this tree was made before this one-file run of this step (an earlier one): it is kept'
got=$(onerun 1); got2=$(onerun 2)
[ "$got" = "c01 c02" ] && [ "$got2" = "c01 c02" ] && ! grep -qxF "$kept" "$F/one1" && grep -qxF "$kept" "$F/one2" \
  && grep -qxF 'coverage map rule: conveyor/lib/f.sh big(): lines' "$F/one2" \
  && [ "$(grep -vxF "$kept" "$F/one2" | grep -v '^test-changed: the checks of this tree')" = "$(grep -v '^test-changed: the checks of this tree' "$F/one1")" ] \
  && ok "a second one-file run of a tree in a step keeps the first one's selection, and runs and prints the same" \
  || no "two one-file runs of a.test.sh, line 4 of big() changed: ran '$got' and '$got2': first: $(cat "$F/one1"); second: $(cat "$F/one2")"
sed -i.bak '6s/echo y/echo Y/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(onerun 3); want=$(seq -w 1 60 | sed 's/^/c/' | paste -sd ' ' -)
[ "$got" = "$want" ] && ! grep -qxF "$kept" "$F/one3" && ok "a one-file run of another tree makes its own selection" \
  || no "a one-file run after line 6 changed too: ran '$got': $(cat "$F/one3")"
# Each link of the change is in a step's log once, however many one-file runs of the step make the selection. Bug it
# catches: each one-file run wrote each link again (756 `TESTRUN linked` lines for the 9 links of one card's step).
: > "$F/log/test-changed.log"
for i in 1 2; do (cd "$R" && CONVEYOR_TEST_LOG=$F/log bash .conveyor/test-changed.sh --file conveyor/tests/a.test.sh) > "$F/one$i" 2>&1; done
[ "$(grep -c '^TESTRUN linked' "$F/log/test-changed.log")" = 1 ] && ok "two one-file runs of a step log each link once" \
  || no "two one-file runs, f.sh linked to a.test.sh: $(grep -c '^TESTRUN linked' "$F/log/test-changed.log") linked lines: $(cat "$F/one2")"
git -C "$R" checkout -q -- conveyor/lib/f.sh
# A change outside every function is not the map's to pick: the link runs the case file whole.
sed -i.bak '1s/^/X=1\n/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(cases); want=$(seq -w 1 60 | sed 's/^/c/' | paste -sd ' ' -)
[ "$got" = "$want" ] && ok "a linked case file runs whole for a change the coverage map does not pick" \
  || no "a line outside the functions of f.sh changed, f.sh linked to a.test.sh: ran '$got': $(cat "$F/out")"
# Nor does its list say it is narrowed: the loop caps a whole area's files (conveyor/lib/testlist.sh selfirst()).
rm -f "$F/nw" "$F/ls"; (cd "$R" && CONVEYOR_TEST_LIST=$F/ls CONVEYOR_TEST_NARROWED=$F/nw CONVEYOR_TEST_FILELIST=$F/fl bash .conveyor/test-changed.sh) > "$F/out" 2>&1
[ -s "$F/ls" ] && [ ! -e "$F/nw" ] && ok "the list mode does not say a list the coverage map did not pick is narrowed" \
  || no "a line outside the functions of f.sh changed, the list a, b and d: list '$(cat "$F/ls" 2>&1)', narrowed file there: $([ -e "$F/nw" ] && echo yes || echo no): $(cat "$F/out")"
git -C "$R" reset -q --hard HEAD~1

# The rule branch: a changed condition line that more than 50 units ran runs the units that ran the code it guards.
# gate()'s map: its condition lines 11, 14, 18 and 21 run by each case, its guarded lines 12, 15 and 19 by c01 and c02.
for i in $(seq -w 1 60); do
  printf 'conveyor/lib/f.sh\tgate\tconveyor/conveyor.test.sh\tc%s\n' "$i"
done | cat "$F/runs" - > "$F/gruns"
for i in $(seq -w 1 60); do
  for l in 11 14 18 21 $([ "$i" -le 2 ] && echo 12 15 19); do printf 'conveyor/lib/f.sh\tgate\t%s\tconveyor/conveyor.test.sh\tc%s\n' "$l" "$i"; done
done | cat "$F/lines" - > "$F/glines"
bash "$HERE/coverage.sh" --write 2026-11-27T00:00:00Z "$F/sums" "$F/gruns" "$F/glines" "$SHA" > "$M" && git -C "$R" add -A && git -C "$R" commit -qm gmap \
  || no "the map of gate() could not be written"
two="c01 c02"; all=$(seq -w 1 60 | sed 's/^/c/' | paste -sd ' ' -)
# <line> <sed> <cases> <rule> <what>: a change (<sed>) to line <line> of f.sh runs <cases>, by <rule>.
branch() {
  sed -i.bak "$1$2" "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
  got=$(cases)
  [ "$got" = "$3" ] && grep -qxF "coverage map rule: conveyor/lib/f.sh $4" "$F/out" && ok "$5" || no "$5: line $1 changed: ran '$got': $(cat "$F/out")"
  git -C "$R" checkout -q -- conveyor/lib/f.sh
}
branch 11 s/x/X/ "$two" "gate(): branch" "a changed if line 60 cases ran runs the 2 that ran its then branch, by the rule branch"
branch 3 s/x/X/ "$all" "big(): branch" "a changed if line with an else runs the cases of both its branches, by the rule branch"
branch 14 s/:-// "$two" "gate(): branch" "a changed case line runs the cases that ran its branches"
branch 18 s/x/X/ "$two" "gate(): branch" "a changed || { line runs the cases that ran the group it guards"
branch 21 s/z/Z/ "$all" "gate(): lines" "a changed if line whose branch no case ran runs the cases that ran the line"

# Main added two lines above big() since the trace: the lines are read as the map's commit had them, so a change to
# line 6 (now line 8: echo y) runs the 58 cases of the y path.
{ printf '# a\n# b\n'; cat "$R/conveyor/lib/f.sh"; } > "$T/e" && cat "$T/e" > "$R/conveyor/lib/f.sh" && git -C "$R" commit -qam "main moves big" \
  || no "the main commit could not be made"
sed -i.bak '8s/echo y/echo Y/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(cases); want=$(seq -w 3 60 | sed 's/^/c/' | paste -sd ' ' -)
[ "$got" = "$want" ] && grep -qxF 'coverage map rule: conveyor/lib/f.sh big(): lines' "$F/out" \
  && ok "lines main moved since the trace are read as the map's commit had them" || no "line 8 (was 6) changed after main moved big(): ran '$got': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh

# Main added a comment line inside big() since the trace (after its line 4, now line 6): its code is the same, so the
# lines still hold, each read as the map's commit had it: a change to `echo y` (now line 9) runs the 58 cases of the
# y path. Bug it catches: any hunk of main inside the function turned its lines off, and every case that ran it ran.
awk '{ print } NR == 6 { print "    # a note of main" }' "$R/conveyor/lib/f.sh" > "$T/e" && cat "$T/e" > "$R/conveyor/lib/f.sh" \
  && git -C "$R" commit -qam "main notes big" || no "the main commit of a comment could not be made"
sed -i.bak '9s/echo y/echo Y/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(cases); want=$(seq -w 3 60 | sed 's/^/c/' | paste -sd ' ' -)
[ "$got" = "$want" ] && grep -qxF 'coverage map rule: conveyor/lib/f.sh big(): lines' "$F/out" \
  && ok "a comment main added inside a function since the trace leaves its lines in force" \
  || no "line 9 (was 6) changed after main added a comment inside big(): ran '$got': $(cat "$F/out")"
git -C "$R" reset -q --hard HEAD~1

# Done when 3: main changed a line inside big() since the trace (line 4 of the map's commit): the lines can no longer be
# trusted, and a change to it runs the cases that ran the function, by its row (covof).
sed -i.bak '10s/echo end/echo fin/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak" && git -C "$R" commit -qam "main edits big" \
  || no "the main edit could not be made"
sed -i.bak '6s/echo x/echo X/' "$R/conveyor/lib/f.sh" && rm -f "$R/conveyor/lib/f.sh.bak"
got=$(cases); want=$(seq -w 1 60 | sed 's/^/c/' | paste -sd ' ' -)
[ "$got" = "$want" ] && ! grep -q 'big(): lines' "$F/out" \
  && ok "a function main changed since the trace runs every case that ran it, not by its lines" || no "big() edited on main, then line 6 changed: ran '$got': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/f.sh

# Done when 2: lone(), which the map does not hold and 26 functions call, runs the test files that call it (b.test.sh
# names hc01) and not its area's d.test.sh.
printf 'lone() {\n  echo alone\n}\n' > "$R/conveyor/lib/g.sh"
rm -rf "$F/log"; mkdir "$F/log"; (cd "$R" && CONVEYOR_TEST_LOG=$F/log bash .conveyor/test-changed.sh) > "$F/out" 2>&1
got=$(sed -n 's/^TESTRUN case	conveyor\/tests\///p' "$F/log/test-changed.log" | cut -f1 | LC_ALL=C sort -u | paste -sd ' ' -)
[ "$got" = b.test.sh ] && grep -qxF 'coverage map rule: conveyor/lib/g.sh lone(): callersof' "$F/out" \
  && ok "a function the map does not hold with 26 callers runs its callers' tests, not its area" \
  || no "lone() changed (26 callers, not in the map): ran '$got': $(cat "$F/out")"
git -C "$R" checkout -q -- conveyor/lib/g.sh

# Done when 4: a map over its limit drops the line rows of the functions with the most lines first, and says which.
# small() has 2 line rows, big() 5: under a limit that holds the rest and small()'s rows, big()'s go.
for i in $(seq -w 1 60); do
  printf 'conveyor/lib/f.sh\tsmall\tconveyor/conveyor.test.sh\tc%s\n' "$i"
done >> "$F/runs"
for i in $(seq -w 1 60); do printf 'conveyor/lib/f.sh\tsmall\t%s\tconveyor/conveyor.test.sh\tc%s\n' 20 "$i" 21 "$i"; done >> "$F/lines"
printf 'conveyor/lib/f.sh\tsmall\t1\n' >> "$F/sums"
bash "$HERE/coverage.sh" --write 2026-11-27T00:00:00Z "$F/sums" "$F/runs" "$F/lines" "$SHA" > "$F/full"
whole=$(wc -c < "$F/full"); bigb=$(jq -c 'select(.fn == "big" and has("line"))' "$F/full" | wc -c)
COVERAGE_MAX_BYTES=$((whole - bigb + 1)) bash "$HERE/coverage.sh" --write 2026-11-27T00:00:00Z "$F/sums" "$F/runs" "$F/lines" "$SHA" > "$F/cut" 2> "$F/cut.err"
[ "$(jq -c 'select(has("line")) | .fn' "$F/full" | sort | uniq -c | awk '{ print $2 $1 }' | paste -sd ' ' -)" = '"big"5 "small"2' ] \
  && [ "$(jq -c 'select(has("line")) | .fn' "$F/cut" | sort -u | paste -sd ' ' -)" = '"small"' ] && [ "$(wc -c < "$F/cut")" -le $((whole - bigb + 1)) ] \
  && grep -qF 'the line rows of conveyor/lib/f.sh big() are dropped' "$F/cut.err" \
  && ok "a map over its limit drops the line rows of the function with the most lines, and says so" \
  || no "limit $((whole - bigb + 1)) of $whole bytes: rows $(jq -c 'select(has("line")) | [.fn, .line]' "$F/cut" | paste -sd ' ' -): $(cat "$F/cut.err")"
# A function 50 units or fewer ran keeps no line rows (its units are few already), and the map names its commit.
head -n 50 "$F/runs" | grep -v small > "$F/runs50"
bash "$HERE/coverage.sh" --write 2026-11-27T00:00:00Z "$F/sums" "$F/runs50" "$F/lines" "$SHA" > "$F/few"
[ -z "$(jq -c 'select(has("line"))' "$F/few")" ] && [ "$(jq -r 'select(has("traced")) | .sha' "$F/few")" = "$SHA" ] \
  && ok "a function 50 units ran has no line rows, and the map names the commit it traced" || no "50 units: $(grep line "$F/few" | head -n 3)"
# A unit whose lines are not known (`*`: it ran the function from another text) is in each line row of the function,
# once; a function only such units ran has no line rows. Bug: fileeach()'s rows held only the script lines of the units
# that ran it from filecmd()'s script, so a change to its line 61 skipped them.
{ printf 'conveyor/lib/f.sh\tbig\t2\tconveyor/conveyor.test.sh\tc01\n'
  for i in $(seq -w 1 60); do printf 'conveyor/lib/f.sh\t%s\t*\tconveyor/conveyor.test.sh\tc%s\n' big "$i" small "$i"; done; } > "$F/slines"
bash "$HERE/coverage.sh" --write 2026-11-27T00:00:00Z "$F/sums" "$F/runs" "$F/slines" "$SHA" > "$F/star"
got=$(jq -c 'select(has("line")) | [.fn, .line, (.units | length), (.units | unique | length)]' "$F/star" | paste -sd ' ' -)
[ "$got" = '["big",2,60,60]' ] && ok "a unit of unknown lines is in each line row of its function once, and alone makes no row" \
  || no "lines '$(tr '\n' ' ' < "$F/slines" | cut -c1-200)...': rows '$got', want big's line 2 with its 60 units"
# Issue 2072: the trace gives line 0 for a one-line function (`git() { command git "$@" 8>&-; }`). Bug it catches: the
# map held `"line":0` rows, which the map's reader (--since, oldmap) refuses, so each release traced every unit. Line 0
# is no line of the file: a unit of it is one of unknown lines, as `*`.
{ printf 'conveyor/lib/f.sh\tbig\t%s\tconveyor/conveyor.test.sh\tc%s\n' 2 02 0 01
  for i in $(seq -w 1 60); do printf 'conveyor/lib/f.sh\tsmall\t0\tconveyor/conveyor.test.sh\tc%s\n' "$i"; done; } > "$F/zlines"
bash "$HERE/coverage.sh" --write 2026-11-27T00:00:00Z "$F/sums" "$F/runs" "$F/zlines" "$SHA" > "$F/zero"
got=$(jq -c 'select(has("line")) | [.fn, .line, (.units | length)]' "$F/zero" | paste -sd ' ' -)
[ "$got" = '["big",2,2]' ] && [ "$(jq -c 'select(.fn == "small" and has("sum")) | .units | length' "$F/zero")" = 60 ] \
  && ok "a trace line of 0 makes no line row; its unit is in each line row of the function, and in its function row" \
  || no "lines '$(tr '\n' ' ' < "$F/zlines" | cut -c1-200)...': rows '$got', want big's line 2 with c01 and c02 alone, small with 60 units"

# The trace itself (coverage.sh run on the scratch checkout): bash's line of each command goes into the line rows.
# The trace runs the real tracer because only its per-unit read of bash's trace lines shows which text a line is of.
# e.test.sh's t_gen runs big() from a text of its own (eval), as the runner's keeper reads each function from
# `declare -f`: 30 lines before big's, so bash's lines of it are past the end of f.sh. Bug: those lines became rows
# of big() (fileeach()'s went to line 213 of 156), and its rows of f.sh lacked t_gen, so a change to a line it ran
# (line 6) skipped it. t_gen is in each row, and adds none.
cat > "$R/conveyor/tests/e.test.sh" <<'EOF'
t_gen() {
  eval "$(printf '%.0s:\n' $(seq 30))"$'\n'"$(declare -f big)"; big y > /dev/null
}
EOF
git -C "$R" checkout -q "$SHA" -- conveyor/lib/f.sh && git -C "$R" add -A && git -C "$R" commit -qm "f back, t_gen" || no "f.sh could not be put back"
(cd "$R" && bash .conveyor/coverage.sh) > "$F/trace.out" 2>&1
# linecases <line>: the cases the traced map lists on that line of big(), sorted.
linecases() {
  jq -rn --argjson l "$1" '[inputs] as $m | (reduce ($m[] | select(has("unit"))) as $x ({}; .[$x.unit | tostring] = $x.case)) as $u
    | $m[] | select(.fn == "big" and .line == $l) | [.units[] | $u[tostring]] | sort | join(" ")' "$M" 2>/dev/null
}
l4=$(linecases 4); l6=$(linecases 6)
# Line 6 too, which t_gen ran (big y). Bug it catches: a row of line 6 that left out gen passed, as only line 4's was read.
[ "$l4" = "c01 c02 gen" ] && [ "$l6" = "$(seq -w 3 60 | sed 's/^/c/' | paste -sd ' ' -) gen" ] \
  && [ "$(jq -c 'select(.fn == "big" and has("line")) | .line' "$M" | sort -n | paste -sd ' ' -)" = "2 3 4 6 8" ] \
  && ok "a traced run keeps, of a function 60 cases ran, the cases that ran each of its lines" \
  || no "traced line rows of big(): line 4 '$l4', line 6 '$l6', lines $(jq -c 'select(.fn == "big" and has("line")) | .line' "$M" | paste -sd ' ' -): $(tail -n 20 "$F/trace.out")"
exit $bad
