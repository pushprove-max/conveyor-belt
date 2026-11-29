#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1079): a push whose pre-push hook failed naming test files (lib/pushrun.sh hookalone()): each file runs
# alone, once; when each passes, the same commit is pushed with no hook, the files go on the flaky-test record and one
# issue holds them, held only when rules.flakyheld is true (lib/flaky.sh flakypush()); a file that fails alone too, or a hook that failed a check that is
# no test file, holds the push as before. A file flaky twice within the flaky days reopens the issue of its earlier fix,
# and the Tests page names it (testspart(), lib/testfiles.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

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
    eval "$(sed -n '/^\. "\$HERE\/lib\/portable.sh"/,/^\. "\$HERE\/lib\/records.sh"/p' "$SRC/conveyor.sh")"
    eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")"
    names || exit 1; "$@" ) > "$T/$CASE/push.out" 2>&1
}
# The control record's rules.flakyheld set to <true|false> (seed()'s record has none).
pheld() {
  jq -c --argjson b "$1" '.rules.flakyheld = $b' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "rules.flakyheld could not be set"
}
# flakypush() alone, as pushone() calls it (lib/push.sh) for c1's commit, the hook's output and lib/a.test.sh: the
# cases of rules.flakyheld on need no push, only what the function holds.
fnow() { pnow flakypush "$l1" "$(cat "$STUB/hook-says")" lib/a.test.sh; }
origin() { git -C "$T/$CASE/origin" rev-parse main; }

# Done when 1. Bug it catches: a hook that failed on a busy machine naming a test file that passes alone held the
# push until someone ran the tests again by hand; or the push went on with nothing recorded, or filed one issue a file.
t_pushflaky() {
  local base l1 c
  pfix; pnow
  [ "$(origin)" = "$l1" ] || fail "the push was held: $(cat "$T/$CASE/push.out")"
  [ "$(cat "$STUB/ran" 2>&1)" = lib/a.test.sh ] && [ "$(wc -l < "$STUB/hookruns")" = 1 ] \
    || fail "the file did not run alone once, or the hook ran again: ran $(cat "$STUB/ran" 2>&1), hook $(cat "$STUB/hookruns")"
  [ "$(jq -c '.entries | map([.case, .source])' "$ST/flaky.json")" = "[[\"lib/a.test.sh\",\"push ${l1:0:12}\"]]" ] \
    || fail "the file is not on the flaky-test record: $(cat "$ST/flaky.json" 2>&1)"
  [ "$(wc -l < "$STUB/filed")" = 1 ] && jq -e '.title | contains("lib/a.test.sh") and contains("passed alone")' "$STUB/filed" >/dev/null \
    && jq -e '.body | contains("-- FAIL lib/a.test.sh")' "$STUB/filed" >/dev/null || fail "not one issue naming the file: $(cat "$STUB/filed" 2>&1)"
  # #1790 D1: the record has no rules.flakyheld (seed()'s), so the issue is not held and the loop may pick it.
  # Bug it catches: a flaky issue held with the rule off or missing waits for the owner, though nobody asked for that.
  jq -e '(.rules | has("flakyheld") | not) and (.held | index(100101) | not)' "$ST/control.json" >/dev/null \
    || fail "push of c1, flakypush lib/a.test.sh with no rules.flakyheld: the flaky issue #100101 is held: $(cat "$ST/control.json")"
  [ "$(st 'select(.step == "pushed") | .flaky' | jq -c .)" = '{"files":["lib/a.test.sh"],"issues":[100101]}' ] && [ -z "$(st 'select(.step == "push")')" ] \
    || fail "the pushed line does not name the flaky file and its issue, or a push failed: $(st 'select(.step | startswith("push"))')"
  loop check || fail "the record check refuses the pushed line"
  # health pushFlaky's held (lib/views.sh) is the push's issues the control record holds now, which the Foreman
  # (watch-conveyor.sh) alone says are held for the owner. Bug it catches: every issue of the push was said held,
  # though with the rule off none was; or the push's own hold was kept, so an issue the owner released since (or one
  # held before the push, which only got a comment) was told wrong.
  [ "$(loop health | jq -c '.pushFlaky | [.issues, .held]')" = '[[100101],[]]' ] \
    || fail "push of c1 with no rules.flakyheld: health pushFlaky does not name #100101 with an empty held list: $(loop health | jq -c .pushFlaky)"
  loop control hold 100101 > /dev/null 2>&1 || fail "control hold 100101 failed"
  [ "$(loop health | jq -c '.pushFlaky.held')" = '[100101]' ] \
    || fail "push of c1, then control hold 100101: health pushFlaky.held does not name #100101: $(loop health | jq -c .pushFlaky) $(cat "$ST/control.json")"
  loop control release 100101 > /dev/null 2>&1 || fail "control release 100101 failed"
  [ "$(loop health | jq -c '.pushFlaky.held')" = '[]' ] \
    || fail "push of c1, control hold then release 100101: health pushFlaky.held still names #100101: $(loop health | jq -c .pushFlaky) $(cat "$ST/control.json")"
  # A control record that cannot be read (cut short) holds none.
  loop control hold 100101 > /dev/null 2>&1 && c=$(head -c -3 "$ST/control.json") && printf '%s' "$c" > "$ST/control.json" || fail "the control record could not be cut short"
  [ "$(loop health 2>/dev/null | jq -c '.pushFlaky.held')" = '[]' ] \
    || fail "push of c1, #100101 held in a control record cut short: health pushFlaky.held is not []: $(loop health 2>&1 | tail -c 600)"
}

# #1790 D1. Bug it catches: with rules.flakyheld true, the issue a flaky push files was not held, so the loop could
# pick it before the owner said yes.
t_pushflakyheld() {
  local base l1
  pfix; pheld true; fnow
  [ "$(wc -l < "$STUB/filed")" = 1 ] && jq -e '.held | index(100101)' "$ST/control.json" >/dev/null \
    || fail "flakypush $l1 lib/a.test.sh with rules.flakyheld true: not one issue filed, or #100101 not held: $(cat "$ST/control.json" "$STUB/filed" "$T/$CASE/push.out" 2>&1)"
}

# #1790 D1. Bug it catches: a control record that cannot be read (here cut short, though its text still says
# flakyheld true) was taken as held, so flakypush tried `control hold` on a record it could not read and failed.
t_pushflakyunread() {
  local base l1 c
  pfix; pheld true
  c=$(head -c -3 "$ST/control.json") && printf '%s' "$c" > "$ST/control.json" && ! jq -e . "$ST/control.json" >/dev/null 2>&1 \
    || fail "the control record could not be cut short"
  fnow || fail "flakypush $l1 lib/a.test.sh with an unreadable control record failed: $(cat "$T/$CASE/push.out")"
  [ "$(wc -l < "$STUB/filed")" = 1 ] && [ "$(cat "$ST/control.json")" = "$c" ] && ! grep -q 'could not be held' "$T/$CASE/push.out" \
    || fail "flakypush $l1 lib/a.test.sh with an unreadable control record: not one issue filed, or a hold was tried: $(cat "$ST/control.json" "$STUB/filed" "$T/$CASE/push.out" 2>&1)"
}

# Done when 2. Bug it catches: a file that fails alone too was taken for flaky, and a red commit was pushed.
t_pushflakyred() {
  local base l1
  pfix; touch "$STUB/a-fails"; pnow
  [ "$(origin)" = "$base" ] || fail "a commit whose test file fails alone too was pushed: $(cat "$T/$CASE/push.out")"
  [ "$(cat "$STUB/ran" 2>&1)" = lib/a.test.sh ] || fail "the file did not run alone: $(cat "$STUB/ran" 2>&1)"
  st 'select(.step == "push") | "\(.kind) \(.reason)"' | grep -qF 'check ' && st 'select(.step == "push") | .reason' | grep -qF 'lib/a.test.sh, which fails alone too' \
    || fail "the push line does not hold the push naming the file: $(st 'select(.step == "push")')"
  [ ! -e "$STUB/filed" ] && [ ! -s "$ST/flaky.json" ] || fail "a red file was recorded flaky: $(cat "$STUB/filed" "$ST/flaky.json" 2>&1)"
}

# Bug it catches: a hook that failed a check that is no test file (FAILED fast-checks) as well as a test file that
# passes alone was pushed with no hook, past the check that failed.
t_pushflakyother() {
  local base l1
  pfix; echo 'push-checks: FAILED fast-checks' >> "$STUB/hook-says"; pnow
  [ "$(origin)" = "$base" ] && [ ! -e "$STUB/ran" ] || fail "a hook that failed more than test files was pushed past: $(cat "$T/$CASE/push.out")"
  [ "$(st 'select(.step == "push") | [.kind, .check] | join(" ")')" = 'check fast-checks' ] || fail "the push line: $(st 'select(.step == "push")')"
}

# R108 of #1389. Bug it catches: a check named in brackets (FAILED (fast-checks)) was read as a count, as unittest's
# FAILED (failures=1) is, so the test file alone passed and the push went out with no hook, past the failed check.
# The hook's output is pfix's (its FAILED (failures=1) still names no check: t_pushflaky) and that line.
t_pushflakyparen() {
  local base l1
  pfix; echo 'push-checks: FAILED (fast-checks)' >> "$STUB/hook-says"; pnow
  [ "$(origin)" = "$base" ] && [ ! -e "$STUB/ran" ] \
    || fail "a hook whose output ends '$(tail -n 1 "$STUB/hook-says")' was pushed past, or its file ran alone: $(cat "$T/$CASE/push.out")"
  [ "$(st 'select(.step == "push") | .kind')" = check ] || fail "the push line is not a check failure: $(st 'select(.step == "push")')"
}

# #1084. Bug it catches: a pre-push hook whose test failed with no message of its own (a stack, actual: false, expected:
# true) held the push with a reason that named no line, so it could not be read without a run again; and the hook's
# run got no load factor to scale a time budget by. The hook prints a stack frame of its worktree's lib/a.test.sh,
# line 3, and the file fails alone too: the push line's reason ends with that line and its text, read from the commit
# (the push worktree is gone by then), and the hook was given CONVEYOR_LOAD_FACTOR. And (O267) git push, with the
# hook's tests, was cut at pushTimeout unscaled, though each file's own limit in the hook is scaled: with pushTimeout 2
# at a factor of 2, a hook of 3 s, inside its scaled 4 s, was cut at 2 s (exit 124) and wrote no factor.
t_pushflakyat() {
  local base l1 h
  pfix; touch "$STUB/a-fails"; tune '.tunables.pushTimeout = 2' || fail "the pack"
  h='sleep 3; printf %s "${CONVEYOR_LOAD_FACTOR-unset}" > "$STUB/hookfactor"' # sleep: 1.5 times pushTimeout 2, inside its scaled 4 s
  printf '%s\n' '#!/usr/bin/env bash' "$h"'; cat "$STUB/hook-says" >&2' \
    'echo "    at TestContext.<anonymous> (file://$PWD/lib/a.test.sh:3:7)" >&2; exit 1' > "$R/.git/hooks/pre-push" || fail "the hook could not be written"
  CONVEYOR_LOAD_FACTOR=2 pnow
  [ "$(origin)" = "$base" ] || fail "a commit whose test file fails alone too was pushed: $(cat "$T/$CASE/push.out")"
  st 'select(.step == "push") | .reason' | grep -qxF 'conveyor: a test of the hook failed at lib/a.test.sh:3: [ ! -e "$STUB/a-fails" ]' \
    || fail "the push line's reason does not end with where the hook's test failed: $(st 'select(.step == "push") | .reason')"
  [ "$(cat "$STUB/hookfactor" 2>&1)" = 2 ] || fail "pushTimeout 2 at a load factor of 2: the 3 s pre-push hook was cut before its scaled 4 s, or not given the factor 2: $(cat "$STUB/hookfactor" "$T/$CASE/push.out" 2>&1 | tail -n 5)"
}

# Done when 3, and the owner's 2026-11-20 ruling: a file recorded flaky twice within 7 days reopens the issue of its
# earlier fix (#77, closed since), with "flaky again since its fix #77", and files none; the Tests page names it so.
# The earlier entry and filing name its case as its runner names it (a card's, `lib/run.test.sh: adds`, as
# flakyfile() files one), and the new one the file. Bug it catches: the second time was filed as a new issue, as if
# its fix had held; or the earlier fix was missed when the record named the runner, not the case file.
# pfix, and lib/a.test.sh flaky once before, in card c9 two days ago, under #77, closed since.
pagain() {
  pfix; echo CLOSED > "$STUB/state.77"
  jq -n --arg e "$(jq -rn 'now - 2 * 86400 | todate')" \
    '{entries: [{case: "lib/run.test.sh: adds", source: "c9", time: $e, card: "c9", issue: 9}], filed: [{case: "lib/run.test.sh: adds", issue: 77}]}' > "$ST/flaky.json"
}
# #1790 D1: with rules.flakyheld false, the reopened #77 is not held, so the loop may pick it.
t_pushflakyagain() {
  local base l1 got
  pagain; pheld false; pnow
  [ "$(origin)" = "$l1" ] || fail "the push was held: $(cat "$T/$CASE/push.out")"
  [ "$(cat "$STUB/reopened" 2>&1)" = 77 ] && grep -qF 'Flaky again since its fix #77' "$STUB/reopen-comments" && [ ! -e "$STUB/filed" ] \
    || fail "#77 was not reopened as flaky again, or a new issue was filed: $(cat "$STUB/reopened" "$STUB/reopen-comments" "$STUB/filed" "$T/$CASE/push.out" 2>&1)"
  jq -e '.held | index(77) | not' "$ST/control.json" >/dev/null && [ "$(st 'select(.step == "pushed") | .flaky.issues' | jq -c .)" = '[77]' ] \
    || fail "push of c1 reopening #77 with rules.flakyheld false: #77 is held, or the pushed line does not name it: $(cat "$ST/control.json") $(st 'select(.step == "pushed")')"
  # shellcheck source=/dev/null # the snapshot's libraries, by its SNAPLIBS list (commands/snapshot.sh)
  got=$( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done \
    && testspart 2026-11-09 | jq -c '.files[] | select(.file == "lib/a.test.sh") | .flakyAgain' ) && [ "$got" = 77 ] \
    || fail "the Tests page does not name the file flaky again since #77: $got"
}

# #1790 D1. Bug it catches: with rules.flakyheld true, the issue a flaky push reopens was not held again.
t_pushflakyagainheld() {
  local base l1
  pagain; pheld true; fnow
  [ "$(cat "$STUB/reopened" 2>&1)" = 77 ] && jq -e '.held | index(77)' "$ST/control.json" >/dev/null \
    || fail "flakypush $l1 lib/a.test.sh, flaky again since #77, with rules.flakyheld true: #77 not reopened, or not held: $(cat "$ST/control.json" "$STUB/reopened" "$T/$CASE/push.out" 2>&1)"
}
