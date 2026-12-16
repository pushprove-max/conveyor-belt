# SPDX-License-Identifier: Apache-2.0
# Case helpers from testcache.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

cachelistsetup() {
  git -C "$R" add -- "$@" && git -C "$R" commit -qm files || fail "main's files could not be committed"
  tune '.test.fileCommand = "true" | .tests.patterns = ["*.test.sh"]'
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c7" || fail "the card's worktree could not be made"
}
# cachelistrun <code>: <code> in the engine's shell (the loop's libraries sourced, names() run), wt the card's worktree and
# $TESTCACHE holding the line `h<n><TAB>c0<TAB><line>` for the <n>th line of $LASTPASS (a pass of a file and its inputs,
# in a run on the commit c0); its output in $T/$CASE/run.out.
cachelistrun() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; wt=$T/$CASE/cards/c7
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 1
    names && mkdir -p "${TESTCACHE%/*}" && awk '{ print "h" NR "\tc0\t" $0 }' <<<"$LASTPASS" > "$TESTCACHE" || exit 1; eval "$1" ) > "$T/$CASE/run.out" 2>&1 \
    || fail "the engine's code could not be run: $(cat "$T/$CASE/run.out")"
}
# cacherun <card>: the card's test step in its worktree as it is, its own tests(); its output in $T/$CASE/<card>.out,
# its test line (testrec()) in <worktree>.rec. The step runs with no BASH_ENV: with the pack's test.shellAccel on, this
# runner's BASH_ENV (tools/sh-accel/load.sh, zygcall.sh) is read by each bash the step starts, under the tracer too,
# and its read of that file and of the builtins in the home folder is an X line, so no pass would be kept.
cacherun() {
  local wt=$T/$CASE/cards/$1
  ( unset BASH_ENV; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 1
    names || exit 1; tests "$wt" || exit; testrec "$wt" 0 0 > "$wt.rec" ) > "$T/$CASE/$1.out" 2>&1
}
# nocachecheck <file>: runs cacheoff() with this repository's pack and a kept pass of <file> at commit abc, failing
# unless the pack marks <file> noCache so it runs with no pass/off line written.
nocachecheck() { # <file>
  local f=$1 w=$T/$CASE/wt
  setup '[]'
  fx_in 'PACK='"$(printf %q "$SRC/../.conveyor/project.json")"'; cachehits() { printf "%s\tabc\n" '"$(printf %q "$f")"'; }; TEST_FILES='"$(printf %q "$f")"' cacheoff '"$(printf %q "$w")"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "TESTRUN why"$'\t'"$f"$'\t'"its test.files entry sets noCache, so no kept pass of it is used and the test runs" ] \
    && ! grep -q "$f" "$w.rerun" 2>/dev/null \
    || fail "cacheoff with this repository's pack and a kept pass of $f did not run it as noCache (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$w.rerun" 2>/dev/null)"
}
