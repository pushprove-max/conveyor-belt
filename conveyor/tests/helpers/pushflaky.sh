# SPDX-License-Identifier: Apache-2.0
# Case helpers from pushflaky.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# The fixture of every case: one landing since origin, c1 (issue 1), adds lib/a.test.sh, which passes alone unless
# $STUB/a-fails is there (it defines the case adds and names the runner run.test.sh: a runner's name for its case,
# `lib/run.test.sh: adds`, is the file's too, caseowners in lib/testfiles.sh); the pack's test.fileCommand runs a file
# through $STUB/one, which notes it in $STUB/ran, wrapped as the Board's Record CPU time wraps it (cputwrap(),
# lib/testfiles.sh: it calls $CONVEYOR_TEST_TIME). The push check is off (push.check false), so the run before the
# push runs nothing. Main's pre-push hook notes each run in $STUB/hookruns, prints $STUB/hook-says (by default a
# runner's failure lines naming lib/a.test.sh, then Python's unittest summary, FAILED (failures=1), which names no
# check) and fails. Sets base and l1.
pfix() {
  setup '[]'
  base=$(git -C "$R" rev-parse HEAD)
  printf '%s\n' 'echo "$1" >> "$STUB/ran"; bash "$1"' > "$STUB/one"
  tune --arg c "$(. "$SRC/lib/testfiles.sh" && cputwrap '"$CONVEYOR_TEST_FILE"' 'bash "$STUB/one"')" '.push.check = false | .test.fileCommand = $c'
  mkdir -p "$R/lib" && printf '%s\n' '# its cases run through run.test.sh too' 't_adds() { :; }' '[ ! -e "$STUB/a-fails" ]' > "$R/lib/a.test.sh" \
    && git -C "$R" add -A && git -C "$R" commit -qm c1 && l1=$(git -C "$R" rev-parse HEAD) || fail "the landing could not be made"
  jq -cn --arg s "$l1" '{card: "c1", issue: 1, step: "landed", time: "2026-11-18T10:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl"
  printf '%s\n' '-- FAIL lib/a.test.sh' 'not ok 1 - adds two' 'actual: false expected: true' 'FAILED (failures=1)' > "$STUB/hook-says"
  printf '%s\n' '#!/usr/bin/env bash' 'echo run >> "$STUB/hookruns"; cat "$STUB/hook-says" >&2; exit 1' > "$R/.git/hooks/pre-push" \
    && chmod +x "$R/.git/hooks/pre-push" || fail "the pre-push hook could not be written"
}
# The loop's push of c1 (push(), as `conveyor.sh run` loads the engine), or the command given, its output in push.out.
pnow() { # [<command>...]
  [ $# != 0 ] || set -- push c1 1
  # shellcheck disable=SC2034 # HERE is read by the lines of conveyor.sh and commands/run.sh run by the eval
  ( HERE=$SRC; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    # Skip the checkout-independent dispatch block (no-arg / help / version / login) so helper calls initialize the shell.
    eval "$(sed -n '/^\. "\$HERE\/lib\/portable.sh"/,/^# Checkout-independent commands/p; /^\. "\$HERE\/lib\/paths.sh"/,/^\. "\$HERE\/lib\/records.sh"/p' "$SRC/conveyor.sh")"
    eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")"
    names || exit 1; "$@" ) > "$T/$CASE/push.out" 2>&1
}
