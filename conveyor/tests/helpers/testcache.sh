# SPDX-License-Identifier: Apache-2.0
# Case helpers from testcache.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

cachelistsetup() {
  git -C "$R" add -- "$@" && git -C "$R" commit -qm files || fail "main's files could not be committed"
  tune '.test.fileCommand = "true" | .tests.patterns = ["*.test.sh"]'
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c7" || fail "the card's worktree could not be made"
}
# One manifest per test, with the repository paths that test read.
cachemanifests() {
  local f k paths dir=$ST/testcache/v1
  mkdir -p "$dir" || return 1
  while IFS=$'\t' read -r f paths; do
    [ -n "$f" ] || continue
    k=$(tc_key "$f") || return 1
    tr '\t' '\n' <<<"$paths" | sed 's/^/F /' > "$dir/$k-$(printf '%064d' 1)" || return 1
  done <<<"$LASTPASS"
}
# Run the commands in the engine shell with the card's worktree and the manifests in LASTPASS.
cachelistrun() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; wt=$T/$CASE/cards/c7
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 1
    names && cachemanifests || exit 1; eval "$1" ) > "$T/$CASE/run.out" 2>&1 \
    || fail "the engine's code could not be run: $(cat "$T/$CASE/run.out")"
}
# cacherun <card>: the card's test step in its worktree as it is, its own tests(); its output in $T/$CASE/<card>.out,
# its test line (testrec()) in <worktree>.rec. The step runs with no BASH_ENV: with the pack's test.shellAccel on, this
# runner's BASH_ENV (tools/sh-accel/load.sh, zygcall.sh) is read by each bash the step starts, under the tracer too,
# and the test would depend on the runner's own files.
cacherun() {
  local wt=$T/$CASE/cards/$1
  ( unset BASH_ENV; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 1
    names || exit 1; tests "$wt" || exit; testrec "$wt" 0 0 > "$wt.rec" ) > "$T/$CASE/$1.out" 2>&1
}
# With matching manifests, only the file with real clock checks must run.
nocachecheck() { # <uncached file> <cacheable file>...
  local f=$1 files
  printf -v files '%s\n' "$@"
  shift
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'PACK='"$(printf %q "$SRC/../.conveyor/project.json")"'; TEST_FILES='"$(printf %q "$files")"'
    tc_check() { printf "abc\tmanifest\n"; }
    TEST_FAST="" TEST_CASES="" cw=""
    packget test.fileCommand fc && cmd=$(filecmd "$fc" files) && cardkeep "$CONVEYOR_MAIN" "" && echo "$cw"'
  [ "$RC" = 0 ] && grep -Fxq "TESTRUN why"$'\t'"$f"$'\t'"its test.files entry sets noCache, so no kept pass of it is used and the test runs" "$T/$CASE/run.out" &&
    [ "$(awk -F '\t' '$1 == "pass" {print $2}' "$R.rerun")" = "$(printf '%s\n' "$@")" ] ||
    fail "cardkeep should run only $f ($RC): $(cat "$T/$CASE/run.out" "$R.rerun" 2>&1)"
}
