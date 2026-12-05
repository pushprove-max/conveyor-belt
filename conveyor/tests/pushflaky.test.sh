#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1079): a push whose pre-push hook failed naming test files (lib/pushrun.sh hookalone()): each file runs
# alone, once; when each passes, the same commit is pushed again through the hook (never --no-verify, #2909) and, once
# that passes, the files go on the flaky-test record and one
# issue holds them, held only when rules.flakyheld is true (lib/flaky.sh flakypush()); a file that fails alone too, or a hook that failed a check that is
# no test file, holds the push as before. A file flaky twice within the flaky days reopens the issue of its earlier fix,
# and the Tests page names it (testspart(), lib/testfiles.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushflaky.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The control record's rules.flakyheld set to <true|false> (seed()'s record has none).
pheld() {
  jq -c --argjson b "$1" '.rules.flakyheld = $b' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "rules.flakyheld could not be set"
}
# flakypush() alone, as pushone() calls it (lib/push.sh) for c1's commit, the hook's output and lib/a.test.sh: the
# cases of rules.flakyheld on need no push, only what the function holds.
fnow() { pnow flakypush "$l1" "$(cat "$STUB/hook-says")" lib/a.test.sh; }
origin() { git -C "$T/$CASE/origin" rev-parse main; }
# `foreman status` (watch-conveyor.sh --status) of the engine's own snapshot now, kept in $T/$CASE/snap.json: the
# Foreman's wake is made of the same lines.
pfstatus() {
  local snap=$T/$CASE/snap.json
  loop snapshot --fresh > "$snap" || { echo "the snapshot failed"; return 1; }
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || { echo "the host file could not be written"; return 1; }
  XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $snap" CONVEYOR_MAIN=$R bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1
}

# Main's pre-push hook made as most are: under set -e, its tests, then a later privacy check. Its tests fail on its
# first run only (they print $STUB/hook-says), as a test does under load, so that run exits before the privacy check.
# Each run of the check adds a line to $STUB/later; the check fails (FAILED privacy) when $STUB/later-fails is there.
pearly() {
  printf '%s\n' '#!/usr/bin/env bash' 'set -e' 'echo run >> "$STUB/hookruns"' \
    '[ $(($(wc -l < "$STUB/hookruns"))) != 1 ] || { cat "$STUB/hook-says" >&2; exit 1; }' \
    'echo privacy >> "$STUB/later"' '[ ! -e "$STUB/later-fails" ] || { echo "push-checks: FAILED privacy" >&2; exit 1; }' \
    > "$R/.git/hooks/pre-push" || fail "the pre-push hook could not be written"
}

# Done when 1. Bug it catches: a hook that failed on a busy machine naming a test file that passes alone held the
# push until someone ran the tests again by hand; or the push went on with nothing recorded, or filed one issue a file.
t_pushflaky() {
  local base l1 c
  pfix; pearly; pnow
  [ "$(origin)" = "$l1" ] || fail "the push was held: $(cat "$T/$CASE/push.out")"
  # Issue 2909 D2. Bug it catches: the push went on with --no-verify, so the hook's later privacy check, which its
  # first run exited before, never ran.
  [ "$(cat "$STUB/ran" 2>&1)" = lib/a.test.sh ] && [ $(($(wc -l < "$STUB/hookruns"))) = 2 ] && [ "$(cat "$STUB/later" 2>&1)" = privacy ] \
    || fail "the file did not run alone once, or the hook did not run again, once, to its later privacy check: ran $(cat "$STUB/ran" 2>&1), hook $(cat "$STUB/hookruns"), later $(cat "$STUB/later" 2>&1)"
  [ "$(jq -c '.entries | map([.case, .source])' "$ST/flaky.json")" = "[[\"lib/a.test.sh\",\"push ${l1:0:12}\"]]" ] \
    || fail "the file is not on the flaky-test record: $(cat "$ST/flaky.json" 2>&1)"
  [ $(($(wc -l < "$STUB/filed"))) = 1 ] && jq -e '.title | contains("lib/a.test.sh") and contains("passed alone")' "$STUB/filed" >/dev/null \
    && jq -e '.body | contains("-- FAIL lib/a.test.sh")' "$STUB/filed" >/dev/null || fail "not one issue naming the file: $(cat "$STUB/filed" 2>&1)"
  # #1790 D1: the record has no rules.flakyheld (seed()'s), so the issue is not held and the loop may pick it.
  # Bug it catches: a flaky issue held with the rule off or missing waits for the owner, though nobody asked for that.
  jq -e '(.rules | has("flakyheld") | not) and (.held | index(100101) | not)' "$ST/control.json" >/dev/null \
    || fail "push of c1, flakypush lib/a.test.sh with no rules.flakyheld: the flaky issue #100101 is held: $(cat "$ST/control.json")"
  [ "$(st 'select(.step == "pushed") | .flaky' | jq -c .)" = '{"files":["lib/a.test.sh"],"issues":[100101]}' ] && [ -z "$(st 'select(.step == "push")')" ] \
    || fail "the pushed line does not name the flaky file and its issue, or a push failed: $(st 'select(.step | startswith("push"))')"
  loop check || fail "the record check refuses the pushed line"
  # Issue 2707 D2. Bug it catches: a push whose failing file passed alone was told as a block that "will not pass on a
  # retry", so the Foreman took a flaky test for a real failure.
  c=$(pfstatus) && grep -qF 'push went on: the pre-push hook failed naming lib/a.test.sh, flaky: passed alone' <<<"$c" && ! grep -qF 'will not pass on a retry' <<<"$c" \
    || fail "foreman status of the push of c1 over a hook that failed naming lib/a.test.sh, which passed alone: no flaky line, or one says it will not pass on a retry: $c"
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
  [ $(($(wc -l < "$STUB/filed"))) = 1 ] && jq -e '.held | index(100101)' "$ST/control.json" >/dev/null \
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
  [ $(($(wc -l < "$STUB/filed"))) = 1 ] && [ "$(cat "$ST/control.json")" = "$c" ] && ! grep -q 'could not be held' "$T/$CASE/push.out" \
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

# Issue 2707 D1. Bug it catches: a push held by its check kept none of the check's output, so the Foreman's wake and
# `foreman status` said the check will not pass on a retry with nothing to judge the failure by. And (review E1) an
# excerpt cut from the end of the whole output showed the files that passed after the failed one in place of its
# output. The hook's runner prints, each under its `== <file>` line, lib/a.test.sh (40 lines, then its failure, in
# colour) failed, lib/b.test.sh (45 lines) passed, lib/c.test.sh (20 lines) failed: the push line keeps the failed
# files' parts, with no colour code and none of lib/b.test.sh's lines, cut to their last 2000 characters; health's
# pushError (of `health` and of the snapshot) and the status line show them.
t_pushblockexcerpt() {
  local base l1 x out i
  pfix; touch "$STUB/a-fails"
  { echo '== lib/a.test.sh'; for i in {10..49}; do printf 'a line %s %s\n' "$i" "$(printf '.%.0s' {1..50})"; done
    printf '%s\n' $'\e[31mnot ok 1 - adds two\e[0m' 'actual: false expected: true' '-- FAIL lib/a.test.sh' '== lib/b.test.sh'
    for i in {10..54}; do echo "b passes $i"; done; printf '%s\n' '-- ok lib/b.test.sh' '== lib/c.test.sh'
    for i in {10..29}; do printf 'c line %s %s\n' "$i" "$(printf '.%.0s' {1..50})"; done; printf '%s\n' '-- FAIL lib/c.test.sh' 'FAILED (failures=1)'
  } > "$STUB/hook-says" || fail "the hook's output could not be written"
  pnow
  [ "$(origin)" = "$base" ] || fail "a commit whose test file fails alone too was pushed: $(cat "$T/$CASE/push.out")"
  x=$(st 'select(.step == "push") | .excerpt | tojson')
  jq -e 'length == 2000 and (contains("\u001b") | not) and (contains("b passes") | not) and (contains("FAILED (failures=1)") | not)
    and contains("a line 49 ") and contains("\nnot ok 1 - adds two\nactual: false expected: true\n== lib/c.test.sh\nc line 10 ")
    and endswith("c line 29 " + ("." * 50))' <<<"$x" > /dev/null \
    || fail "the push line's excerpt is not the last 2000 characters of the failed files' parts of the hook's output, with no colour code and no line of the file that passed: $x"
  [ "$(loop health | jq -c .pushError.excerpt)" = "$x" ] || fail "health pushError.excerpt is not the push line's: $(loop health | jq -c .pushError)"
  out=$(pfstatus) || fail "foreman status failed: $out"
  [ "$(jq -c .health.pushError.excerpt "$T/$CASE/snap.json")" = "$x" ] || fail "the snapshot's pushError.excerpt is not the push line's: $(jq -c .health.pushError "$T/$CASE/snap.json")"
  grep -E '^needs you: push blocked: .* failed after #1; it will not pass on a retry; .*; the end of its output: .*a line 49 \.+ not ok 1 - adds two actual: false expected: true == lib/c\.test\.sh c line 10 .*c line 29 \.+$' <<<"$out" > /dev/null \
    || fail "foreman status of the push held by lib/a.test.sh: no push blocked line that ends with the failed files' output: $out"
}

# Issue 2707 D1, odd data. Bug it catches: an excerpt of a hook whose output has no `== <file>` part for a failed file
# was empty, or kept colour codes and the end's white space. Such an output gives its last 40 lines, at most the last
# 2000 characters; an empty one gives none.
t_hookexcerptplain() {
  local x i
  x=$( . "$SRC/lib/failat.sh" && . "$SRC/lib/pushrun.sh" && hookexcerpt "$(for i in {1..45}; do echo "line $i"; done; printf '\e[31mFAILED\e[0m (fast-checks)\n\n')") \
    || fail "hookexcerpt of a plain output failed: $x"
  jq -en --arg x "$x" '$x | startswith("line 7\n") and endswith("line 45\nFAILED (fast-checks)") and (contains("\u001b") | not)' > /dev/null \
    || fail "hookexcerpt of 45 lines and a coloured FAILED line, with no == part: not its last 40 lines, colour and end space out: $x"
  x=$( . "$SRC/lib/failat.sh" && . "$SRC/lib/pushrun.sh" && hookexcerpt "$(printf '%s\n' '== lib/a.test.sh' '-- FAIL lib/a.test.sh'; printf 'y%.0s' {1..2500})") \
    || fail "hookexcerpt of a failed file with no lines failed: $x"
  jq -en --arg x "$x" '$x == ("y" * 2000)' > /dev/null \
    || fail "hookexcerpt of a failed file with no lines of its own, then 2500 characters: not the last 2000 characters of the output: $x"
  x=$( . "$SRC/lib/failat.sh" && . "$SRC/lib/pushrun.sh" && hookexcerpt '') || fail "hookexcerpt of an empty output failed: $x"
  [ -z "$x" ] || fail "hookexcerpt of an empty output is not empty: $x"
}

# Bug it catches: a hook that failed a check that is no test file (FAILED fast-checks) as well as a test file that
# passes alone was pushed with no hook, past the check that failed.
t_pushflakyother() {
  local base l1
  pfix; echo 'push-checks: FAILED fast-checks' >> "$STUB/hook-says"; pnow
  [ "$(origin)" = "$base" ] && [ ! -e "$STUB/ran" ] || fail "a hook that failed more than test files was pushed past: $(cat "$T/$CASE/push.out")"
  [ "$(st 'select(.step == "push") | [.kind, .check] | join(" ")')" = 'check fast-checks' ] || fail "the push line: $(st 'select(.step == "push")')"
}

# Issue 2909 D1, D3. Bug it catches: a hook that exited at its first failed test, before its later privacy check, was
# pushed past with --no-verify once that test passed alone, so the check never ran. Its run again reaches the check,
# which fails: the push is held as a check failure that names it, and nothing goes on the flaky-test record.
t_pushflakylater() {
  local base l1
  pfix; pearly; touch "$STUB/later-fails"; pnow
  [ "$(origin)" = "$base" ] && [ "$(cat "$STUB/ran" 2>&1)" = lib/a.test.sh ] && [ $(($(wc -l < "$STUB/hookruns"))) = 2 ] && [ "$(cat "$STUB/later" 2>&1)" = privacy ] \
    || fail "a hook whose later privacy check fails was pushed past, or did not run again to the check: origin $(origin), ran $(cat "$STUB/ran" 2>&1), hook $(cat "$STUB/hookruns"), later $(cat "$STUB/later" 2>&1): $(cat "$T/$CASE/push.out")"
  [ "$(st 'select(.step == "push") | [.kind, .check] | join(" ")')" = 'check privacy' ] || fail "the push line does not hold the push naming privacy: $(st 'select(.step == "push")')"
  [ ! -e "$STUB/filed" ] && [ ! -s "$ST/flaky.json" ] || fail "a push held by its privacy check was recorded flaky: $(cat "$STUB/filed" "$ST/flaky.json" 2>&1)"
}

# Review follow-up of #2909, F1. Bug it catches: pearly's hook compared the text of `wc -l` with 1, and macOS's wc pads
# the count (`       1`), so the hook passed its first run there and the cases that use it failed. The hook runs
# once with a wc in front of PATH that pads as macOS's does: it must fail at the test and stop before the privacy check.
t_pushflakymacwc() {
  local base l1 d=$T/$CASE/macwc
  pfix; pearly
  mkdir -p "$d" && printf '%s\n' '#!/usr/bin/env bash' 'n=0; while IFS= read -r _; do n=$((n + 1)); done; printf "%8d\n" "$n"' > "$d/wc" \
    && chmod +x "$d/wc" || fail "the padding wc could not be written"
  ! PATH=$d:$PATH bash "$R/.git/hooks/pre-push" > "$T/$CASE/hook.out" 2>&1 && grep -qF -- '-- FAIL lib/a.test.sh' "$T/$CASE/hook.out" && [ ! -e "$STUB/later" ] \
    || fail "pearly's hook, run once with a wc that pads its count: it did not fail at the test before the privacy check: $(cat "$T/$CASE/hook.out"), later $(cat "$STUB/later" 2>&1)"
}

# Review follow-up of #2909, F2. Bug it catches: a hook that fails again on its run again, naming only a test file that
# passes alone, was given one more run alone and one more hook run, over and over (the rh guard in push()). pfix's hook
# fails each run naming lib/a.test.sh: the file runs alone once, the hook runs twice, and the push is held, not flaky.
t_pushflakytwice() {
  local base l1
  pfix; pnow
  [ "$(origin)" = "$base" ] && [ "$(cat "$STUB/ran" 2>&1)" = lib/a.test.sh ] && [ $(($(wc -l < "$STUB/hookruns"))) = 2 ] \
    || fail "a hook that failed again on its run again naming lib/a.test.sh: pushed, or not one run alone and two hook runs: origin $(origin), ran $(cat "$STUB/ran" 2>&1), hook $(cat "$STUB/hookruns"): $(cat "$T/$CASE/push.out")"
  [ ! -e "$STUB/filed" ] && [ ! -s "$ST/flaky.json" ] || fail "a hook that failed twice was recorded flaky: $(cat "$STUB/filed" "$ST/flaky.json" 2>&1)"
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
# pfix with pearly's hook, and lib/a.test.sh flaky once before, in card c9 two days ago, under #77, closed since.
pagain() {
  pfix; pearly; echo CLOSED > "$STUB/state.77"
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
