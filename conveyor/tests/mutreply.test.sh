#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: mutation checks (lib/mutate.sh: mutsample(), mutone(), mutapply(), mutgate(), mutrun(), mutsession()) and the reply
# a review fix round's attempts entry records (fixattempt(), lib/attempts.sh, from cardfix(), lib/card.sh) after the
# rule Mutation checks resumed the fix.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"

# Automatic checks used to run by default, rebuild the snapshot per file and set up worktrees even
# for unsupported tests. Keep Python tests with a matching JS source in the automatic queue.
# An ask between files must take priority without a second run from the cache.
t_mutidle() {
  setup "[]"
  mkdir -p "$R/t" "$ST/testactions"
  touch "$R"/t/{a.test.sh,b.spec.ts,c.test.py,c.part.js,z.test.js,skip.test.py,skip.py,manual.test.py}
  git -C "$R" add t && git -C "$R" commit -qm "idle candidates" || fail "commit"
  echo '{"action":"judge","file":"t/z.test.js","hollow":["case"]}' > "$ST/testactions/123456789abc.json"
  fx_in "$(cat <<'SH'
    mutheld() { return 1; }
    testspart() { echo build >> "$STUB/order"; echo "{}"; }
    testacts() { echo transcripts >> "$STUB/order"; }
    deps() {
      echo "$f" >> "$STUB/order"
      case $f in
        t/z.test.js) if [ "$(jq -r .runs <<<"$r")" = 1 ]; then mutate ask t/a.test.sh; fi ;;
        t/c.test.py) git -C "$MAIN" commit --allow-empty -qm "move main" ;;
      esac
    }
    mutnext
    mutate ask t/manual.test.py && mutnext || exit 1
    locked control rules mutidle=on || exit 2
    mutnext
    stopcheck() {
      local rec
      rec=$MUTS/$(mutrecs | jq -er --arg f "$1" '.[] | select(.file == $f) | .id').json || exit 4
      taput "$rec" "$(jq -c '.state = "stopped" | .end = null' "$rec")" || exit 4
    }
    # An ask during a stop must survive another stop after the resume consumes the ask.
    stopcheck t/z.test.js
    mutate ask t/z.test.js && mutnext || exit 5
    [ ! -s "$MUTS/asked" ] || exit 6
    stopcheck t/z.test.js
    stopcheck t/b.spec.ts
    locked control rules mutidle=off || exit 3
    mutnext
    stopcheck t/manual.test.py
    mutnext
SH
)"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/order")" = "$(printf '%s\n' t/manual.test.py build t/z.test.js t/a.test.sh a.test.sh t/b.spec.ts t/c.test.py build t/z.test.js t/z.test.js t/manual.test.py)" ] \
    || fail "idle queue order and builds: $(cat "$STUB/order" "$T/$CASE/run.out")"
}

# Bug it catches: mutsession() allows two resumes, and each empties <worktree>.out as it starts (session1()). When
# the first resume replied and the second exited before it replied, cardfix() recorded the fix's own reply, not the
# first resume's, so the entry the next fix prompt and a retry's brief show told an approach the round replaced.
# One review pass as card() runs it (jpasses()); the mutation check is stubbed to fail each time, the first resume
# (its brief holds MUTFIX's heading) replies, and the second exits 1 before it replies.
t_mutreplysecond() {
  judging "[$(issue 7 2026-01-01)]" off
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    'r="Moved the check to line 1."; if grep -q "^# The mutation check of your changed test files failed" "$STUB/brief"; then [ ! -e "$STUB/resumed" ] || exit 1; : > "$STUB/resumed"; r="Added a case that kills the mutant."; fi' \
    "jq -cn --arg r \"\$r\" '{type: \"result\", is_error: false, result: \$r, usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build" # stub: a fix whose first mutation resume replies and whose second fails
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  jpasses 1 'mutin() { return 0; }; mutgate() { MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }'
  [ -e "$STUB/resumed" ] || fail "no mutation resume ran after the fix: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.kind == "fix") | .approach' "$ST/attempts/7.jsonl" 2>/dev/null)" = 'Added a case that kills the mutant.' ] \
    || fail "the fix round's attempts entry lost the first resume's reply after the second resume failed: $(cat "$ST/attempts/7.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a mutation resume that failed after it printed the provider's error as its result (is_error true,
# as Claude Code does on a limit) left that error in <worktree>.out, and cardfix() took it as the round's approach,
# not the fix's reply before the resume. One review pass as card() runs it (jpasses()); the mutation check is stubbed
# to fail, and the resume (its brief holds MUTFIX's heading) prints an error result and exits 1.
t_mutreplyerror() {
  judging "[$(issue 7 2026-01-01)]" off
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    "! grep -q '^# The mutation check of your changed test files failed' \"\$STUB/brief\" || { jq -cn '{type: \"result\", is_error: true, result: \"The provider ended the session.\"}'; exit 1; }" \
    "jq -cn '{type: \"result\", is_error: false, result: \"Moved the check to line 1.\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build" # stub: a fix whose mutation resume prints an error result and fails
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  jpasses 1 'mutin() { return 0; }; mutgate() { MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }'
  grep -q '^# The mutation check of your changed test files failed' "$STUB/brief" 2>/dev/null \
    || fail "no mutation resume ran after the fix: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.kind == "fix") | .approach' "$ST/attempts/7.jsonl" 2>/dev/null)" = 'Moved the check to line 1.' ] \
    || fail "the fix round's attempts entry took the failed resume's error, not the fix's reply: $(cat "$ST/attempts/7.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry he2523e569e96. Bug it catches (cardfix(), lib/card.sh): when a fix edits files and ends with an empty
# reply (no .mutreply written) and its mutation resume fails with a provider error in <worktree>.out, cardfix() fell
# back to lastreply(<worktree>.out) and recorded the provider error as the fix's approach instead of leaving it empty.
t_mutreplyempty() {
  judging "[$(issue 7 2026-01-01)]" off
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    "! grep -q '^# The mutation check of your changed test files failed' \"\$STUB/brief\" || { jq -cn '{type: \"result\", is_error: true, result: \"Weekly limit reached.\"}'; exit 1; }" \
    "jq -cn '{type: \"result\", is_error: false, result: \"\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build" # stub: a fix with an empty reply whose mutation resume fails with a provider error
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  jpasses 1 'mutin() { return 0; }; mutgate() { MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }'
  grep -q '^# The mutation check of your changed test files failed' "$STUB/brief" 2>/dev/null \
    || fail "no mutation resume ran after the fix: $(cat "$T/$CASE/run.out")"
  jq -se 'map(select(.kind == "fix")) | length == 1 and .[0].approach == ""' "$ST/attempts/7.jsonl" >/dev/null 2>&1 \
    || fail "the fix round's attempts entry recorded the failed resume's error instead of empty approach: $(cat "$ST/attempts/7.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a test fix's (or build's) mutation resume wrote <worktree>.mutreply, which only cardfix() removed,
# so it stayed beside the card after the card ended. mutsession() as a Test-step fix runs it (cardland(),
# lib/cardland.sh), the check failing once, then the card's end (tidy(), which clean() and a landing run).
t_mutreplyclear() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> b.txt' b.txt one
  jq -cn '{type: "result", is_error: false, result: "Fixed the test.", usage: {input_tokens: 10, output_tokens: 5}}' > "$FXWT.out"
  echo "jq -cn '{type: \"result\", is_error: false, result: \"Killed the mutant.\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build" # stub: the resume replies
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'mutin() { return 0; }; mutgate() { [ ! -e "$T/$CASE/failed" ] || { MUTLINE="[]"; return 0; }; : > "$T/$CASE/failed"; MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }
    mutsession c7 7 "$FXWT" "fix the test" fix testFix "{}" > /dev/null || exit 3; [ -s "$FXWT.mutreply" ] || exit 4; tidy "$FXWT"'
  [ "$RC" = 0 ] || fail "the mutation resume or the card's end did not run (exit $RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$FXWT.mutreply" ] || fail "the card's end left the mutation resume's reply file $FXWT.mutreply"
}

# Self-heals entry h43a65c3d8451. Bug it catches (mutrun(), lib/mutate.sh; testspart(), lib/testfiles.sh): a stopped
# mutation check that resumes and is held again by mutheld() before trying a mutant wrote the exact same JSON record
# (same id, at, tried, reason, end: null), so the Board's mutSeen() kept it Queued instead of Paused.
t_mutresumeheld() {
  local sha id before after tp
  setup "[]"
  mkdir -p "$R/t"
  printf '%s\n' '#!/usr/bin/env bash' 'true' > "$R/t/a.test.sh"
  git -C "$R" add t/a.test.sh && git -C "$R" commit -qm "add test file" || fail "commit"
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ST/testactions/mutations"
  id=abcdef012345
  jq -cn --arg id "$id" --arg sha "$sha" '{id: $id, action: "mutate", file: "t/a.test.sh", project: "p", at: "2026-01-01T00:00:01Z", sha: $sha,
    seed: 1, state: "stopped", reason: "1 test run(s) on this machine ask for a test slot or hold one", base: "pass", next: 1,
    mutants: [{source: "a.sh", line: 1, kind: "sh", before: "a", after: "b"}, {source: "a.sh", line: 2, kind: "sh", before: "c", after: "d"}],
    tried: 1, killed: 1, survived: [], noresult: 0, notMutated: [], blobs: {}, end: null, runs: 1}' > "$ST/testactions/mutations/$id.json"
  before=$(jq -c . "$ST/testactions/mutations/$id.json")
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'mutheld() { echo "1 test run(s) on this machine ask for a test slot or hold one"; return 0; }
    mutate t/a.test.sh > /dev/null'
  [ "$RC" = 0 ] || fail "mutate resume failed (exit $RC): $(cat "$T/$CASE/run.out")"
  after=$(jq -c . "$ST/testactions/mutations/$id.json")
  [ "$after" != "$before" ] || fail "resuming and pausing again before a mutant left the record identical: $after"
  [ "$(jq -r .runs <<<"$after")" = 2 ] || fail "expected runs to increment to 2: $after"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'testspart "2026-01-01"'
  [ "$RC" = 0 ] || fail "testspart failed (exit $RC): $(cat "$T/$CASE/run.out")"
  tp=$(jq -r '.files[] | select(.file == "t/a.test.sh") | .mutation.runs // empty' "$T/$CASE/run.out")
  [ "$tp" = 2 ] || fail "testspart did not project mutation.runs=2: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (mutone(), lib/mutate.sh): mutone() credited any non-zero exit other than 124 (or empty TEST_RUN) as
# killed, inflating scores on file-only errors, other-file failures, syntax/import failures, 126/127, TESTRUN cannotrun,
# signals and missing evidence instead of requiring testfails() to report a non-empty named failed case in the target
# test file. Runs mutone() directly across every classification shape on one repo fixture.
t_mutoneclassify() {
  setup "[]"
  mkdir -p "$R/t"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$R/t/a.test.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$R/t/b.test.sh"
  printf '%s\n' 'export const x = (' > "$R/t/broken.mjs"
  printf '%s\n' "import './broken.mjs';" > "$R/t/bad.test.mjs"
  printf '%s\n' 'if [ 1 -eq 1 ; then' > "$R/t/syntax.sh"
  git -C "$R" add t/ && git -C "$R" commit -qm "add mutation classification fixtures" || fail "commit"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    mutheld() { return 1; }
    chk() {
      local label=$1 file=$2 want=$3
      mutone "$R" "$file"
      [ "$MUT_RES" = "$want" ] || { echo "MISMATCH $label: got=$MUT_RES want=$want"; exit 1; }
    }
    # 1. Passing run -> survived.
    printf "%s\n" "exit 0" > "$STUB/test-cmd"
    chk pass t/a.test.sh survived
    # 2. Named failed case (FAIL [case]) in target file -> killed.
    printf "%s\n" "echo \"FAIL [t_case]: expected 1\"; exit 1" > "$STUB/test-cmd"
    chk failcase t/a.test.sh killed
    # 3. TAP named failed case in target file -> killed.
    printf "%s\n" "echo \"not ok 1 - adds numbers\"; exit 1" > "$STUB/test-cmd"
    chk tapcase t/a.test.sh killed
    # 4. File-only failure with no named case -> noresult.
    printf "%s\n" "echo \"FAIL: top-level crash\"; exit 1" > "$STUB/test-cmd"
    chk fileonly t/a.test.sh noresult
    # 5. Whitespace-only case name in results/ record -> noresult.
    printf "%s\n" "mkdir -p \"\$CONVEYOR_TEST_LOG/results\"" \
      "printf '\''{\"file\":\"t/a.test.sh\",\"case\":\"   \",\"result\":\"fail\"}\n'\'' > \"\$CONVEYOR_TEST_LOG/results/r.jsonl\"" \
      "exit 1" > "$STUB/test-cmd"
    chk blankcase t/a.test.sh noresult
    # 6. Named failed case attributed only to another test file -> noresult.
    printf "%s\n" "printf \"%s\n\" \"== t/b.test.sh\" \"-- FAIL t/b.test.sh\" > \"\$CONVEYOR_TEST_LOG/other\"" \
      "printf \"%s\n\" \"== t/b.test.sh\" \"FAIL [t_other]: boom\" \"-- FAIL t/b.test.sh\"" \
      "exit 1" > "$STUB/test-cmd"
    chk otherfile t/a.test.sh noresult
    # 7. Real shell syntax error -> noresult.
    printf "%s\n" ". \"\$PWD/t/syntax.sh\"" > "$STUB/test-cmd"
    chk shsyntax t/a.test.sh noresult
    # 8. Real Node syntax/import failure -> noresult.
    printf "%s\n" "node --max-old-space-size=4096 --test \"\$CONVEYOR_TEST_FILE\"" > "$STUB/test-cmd"
    chk nodeimport t/bad.test.mjs noresult
    # 9. Exit 126 and 127 inside fileeach (logs TESTRUN cannotrun even if output prints a case line) -> noresult.
    printf "%s\n" "echo \"FAIL [t_fake]: misleading\"; exit 126" > "$STUB/test-cmd"
    chk cannotrun126 t/a.test.sh noresult
    printf "%s\n" "echo \"FAIL [t_fake]: misleading\"; exit 127" > "$STUB/test-cmd"
    chk cannotrun127 t/a.test.sh noresult
    # 10. Signal death inside fileeach -> noresult.
    printf "%s\n" "kill -9 \$\$" > "$STUB/test-cmd"
    chk filesignal t/a.test.sh noresult
    # 11. Direct exits 124, 126, 127, signal 137, ownLimit timeout, and missing/stale evidence -> noresult.
    orig_tests=$(declare -f tests)
    seed_fail() {
      mkdir -p "$R.testlog"
      printf "%s\n" "TESTRUN files=1" "== t/a.test.sh" "-- FAIL t/a.test.sh" > "$R.testlog/files"
      printf "%s\n" "== t/a.test.sh" "FAIL [t_fake]: boom" "-- FAIL t/a.test.sh" > "$R.test"
    }
    tests() { seed_fail; TEST_RUN=1; return 124; }; chk exit124 t/a.test.sh noresult
    tests() { seed_fail; TEST_RUN=1; return 126; }; chk exit126 t/a.test.sh noresult
    tests() { seed_fail; TEST_RUN=1; return 127; }; chk exit127 t/a.test.sh noresult
    tests() { seed_fail; TEST_RUN=1; return 137; }; chk signal137 t/a.test.sh noresult
    tests() { seed_fail; echo "-- timeout t/a.test.sh" >> "$R.testlog/files"; TEST_RUN=1; return 1; }; chk ownlimit t/a.test.sh noresult
    tests() { seed_fail; TEST_RUN=""; return 1; }; chk emptyrun t/a.test.sh noresult
    tests() { seed_fail; rm -f "$R.test"; TEST_RUN=1; return 1; }; chk missingtest t/a.test.sh noresult
    tests() { seed_fail; rm -rf "$R.testlog"; TEST_RUN=1; return 1; }; chk missinglog t/a.test.sh noresult
    # Stale evidence from a prior killed run must not leak when a later run writes no logs.
    eval "$orig_tests"
    printf "%s\n" "echo \"FAIL [t_real]: caught\"; exit 1" > "$STUB/test-cmd"
    chk seedkilled t/a.test.sh killed
    tests() { TEST_RUN=1; return 1; }; chk staleevidence t/a.test.sh noresult
  '
  [ "$RC" = 0 ] || fail "mutone classification failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (mutgate(), mutrun(), lib/mutate.sh): card and idle mutation callers must agree on killed/survived/
# noresult counts, exclude noresult from the score denominator, and pass a file with score null when all mutants give
# noresult.
t_mutscoreagree() {
  local rec
  setup "[]"
  mkdir -p "$R/t"
  printf '%s\n' 'export A=10' 'export B=20' 'export C=30' > "$R/t/calc.sh"
  printf '%s\n' '#!/usr/bin/env bash' '. ./t/calc.sh' \
    '[ "$A" = 10 ] || { echo "FAIL [t_a]: expected A=10 got $A"; exit 1; }' \
    '[ "$C" = 30 ] || { echo "FAIL: file-level load error without case"; exit 1; }' \
    'exit 0' > "$R/t/calc.test.sh"
  printf '%s\n' 'export X=10' > "$R/t/allnr.sh"
  printf '%s\n' '#!/usr/bin/env bash' '. ./t/allnr.sh' \
    '[ "$X" = 10 ] || { echo "FAIL: syntax error with no case"; exit 1; }' \
    'exit 0' > "$R/t/allnr.test.sh"
  git -C "$R" add t/ && git -C "$R" commit -qm "add mutation scoring fixtures" || fail "commit"
  tune '.test.fileCommand = "bash"'
  FXWT=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$FXWT" || fail "worktree"
  printf '%s\n' '# changed' >> "$FXWT/t/calc.test.sh"
  git -C "$FXWT" add t/calc.test.sh || fail "stage calc"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    mutheld() { return 1; }
    CARDCTL=$(jq -cn "{rules: {mutwhen: \"test\", mutmin: 60}}")
    mutgate "$FXWT" test; grc=$?
    [ "$grc" = 1 ] || { echo "mutgate mixed expected rc=1 got $grc: $MUTWHY / $MUTLINE"; exit 1; }
    jq -e "length == 1 and .[0].file == \"t/calc.test.sh\" and .[0].tried == 3 and .[0].killed == 1 and (.[0].survived | length) == 1 and .[0].noresult == 1 and .[0].score == 50" <<<"$MUTLINE" >/dev/null \
      || { echo "mutgate mixed record wrong: $MUTLINE"; exit 1; }
    mutate t/calc.test.sh > /dev/null || { echo "mutate calc failed"; exit 1; }
    # All-noresult file: null-score pass policy preserved in mutgate(), and mutrun() agrees.
    git -C "$FXWT" reset -q --hard HEAD
    printf "%s\n" "# changed" >> "$FXWT/t/allnr.test.sh"
    git -C "$FXWT" add t/allnr.test.sh
    mutgate "$FXWT" test; arc=$?
    [ "$arc" = 0 ] || { echo "mutgate all-noresult expected pass (rc=0) got $arc: $MUTWHY / $MUTLINE"; exit 1; }
    jq -e "length == 1 and .[0].file == \"t/allnr.test.sh\" and .[0].tried == 1 and .[0].killed == 0 and (.[0].survived | length) == 0 and .[0].noresult == 1 and .[0].score == null and .[0].why == \"no mutant gave a result\"" <<<"$MUTLINE" >/dev/null \
      || { echo "mutgate all-noresult record wrong: $MUTLINE"; exit 1; }
    mutate t/allnr.test.sh > /dev/null || { echo "mutate allnr failed"; exit 1; }
  '
  [ "$RC" = 0 ] || fail "mutgate/mutrun score agreement failed (exit $RC): $(cat "$T/$CASE/run.out")"
  rec=$(jq -cs '.' "$ST"/testactions/mutations/*.json)
  jq -e 'any(.[]; .file == "t/calc.test.sh" and .state == "done" and .tried == 3 and .killed == 1 and (.survived | length) == 1 and .noresult == 1)
    and any(.[]; .file == "t/allnr.test.sh" and .state == "done" and .tried == 1 and .killed == 0 and (.survived | length) == 0 and .noresult == 1)' <<<"$rec" >/dev/null \
    || fail "idle mutrun records disagreed with mutgate: $rec"
}

# Bug it catches (mutone(), mutrun(), lib/mutate.sh): tightening mutone() must preserve idle preemption (stopped with
# MUT_WHY) and resume from next without losing counts or misclassifying resumed mutants.
t_mutpreemptresume() {
  local rec id
  setup "[]"
  mkdir -p "$R/t"
  printf '%s\n' 'export A=10' 'export B=20' 'export C=30' > "$R/t/p.sh"
  printf '%s\n' '#!/usr/bin/env bash' '. ./t/p.sh' \
    'if [ "$A" != 10 ] || [ "$B" != 20 ] || [ "$C" != 30 ]; then' \
    '  n=0; [ ! -f "$STUB/mutn" ] || read -r n < "$STUB/mutn"; n=$((n + 1)); printf "%s\n" "$n" > "$STUB/mutn"' \
    '  if [ "$n" = 2 ] && [ -e "$STUB/preempt" ]; then : > "$STUB/in_m2"; read -r < "$STUB/hold.fifo"; fi' \
    'fi' \
    '[ "$A" = 10 ] || { echo "FAIL [t_a]: expected A=10"; exit 1; }' \
    '[ "$B" = 20 ] || { echo "FAIL: file-only error"; exit 1; }' \
    'exit 0' > "$R/t/p.test.sh"
  git -C "$R" add t/ && git -C "$R" commit -qm "add preempt/resume fixture" || fail "commit"
  tune '.test.fileCommand = "bash"'
  mkfifo "$STUB/hold.fifo" && : > "$STUB/preempt" || fail "preempt setup"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    mutheld() { [ "${1:-}" = test ] && [ -e "$STUB/in_m2" ] || return 1; echo "card c9 is in its test step"; return 0; }
    mutate t/p.test.sh > /dev/null || exit 1
  '
  [ "$RC" = 0 ] || fail "preempted mutate failed (exit $RC): $(cat "$T/$CASE/run.out")"
  rec=$(jq -cs '.[0]' "$ST"/testactions/mutations/*.json)
  jq -e '.state == "stopped" and .reason == "card c9 is in its test step" and .base == "pass" and .next == 1 and .tried == 1 and .end == null' <<<"$rec" >/dev/null \
    || fail "preempted check record unexpected: $rec"
  id=$(jq -r .id <<<"$rec")
  rm -f "$STUB/preempt" "$STUB/in_m2"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    mutheld() { return 1; }
    mutate t/p.test.sh > /dev/null || exit 1
  '
  [ "$RC" = 0 ] || fail "resumed mutate failed (exit $RC): $(cat "$T/$CASE/run.out")"
  rec=$(jq -c . "$ST/testactions/mutations/$id.json")
  jq -e '.state == "done" and .runs == 2 and .next == 3 and .tried == 3 and .killed == 1 and (.survived | length) == 1 and .noresult == 1 and .end != null' <<<"$rec" >/dev/null \
    || fail "resumed check record unexpected: $rec"
}

# Bug it catches (mutapply(), mutgate(), mutrun(), lib/mutate.sh): if mutapply() fails to restore a mutated source from
# HEAD, later mutants ran against contaminated source instead of aborting the disposable check in both mutgate() and
# mutrun().
t_mutapplyrestore() {
  local rec runs
  setup "[]"
  mkdir -p "$R/t"
  printf '%s\n' 'export A=10' 'export B=20' > "$R/t/r.sh"
  printf '%s\n' '#!/usr/bin/env bash' '. ./t/r.sh' \
    'n=0; [ ! -f "$STUB/runs" ] || read -r n < "$STUB/runs"; n=$((n + 1)); printf "%s\n" "$n" > "$STUB/runs"' \
    'if [ "$A" != 10 ] || [ "$B" != 20 ]; then rm -f t/r.sh && mkdir t/r.sh; echo "FAIL [t_r]: mutated"; exit 1; fi' \
    'exit 0' > "$R/t/r.test.sh"
  git -C "$R" add t/ && git -C "$R" commit -qm "add restore-failure fixture" || fail "commit"
  tune '.test.fileCommand = "bash"'
  FXWT=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$FXWT" || fail "worktree"
  printf '%s\n' '# changed' >> "$FXWT/t/r.test.sh"
  git -C "$FXWT" add t/r.test.sh || fail "stage"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    mutheld() { return 1; }
    CARDCTL=$(jq -cn "{rules: {mutwhen: \"test\", mutmin: 70}}")
    mutgate "$FXWT" test; grc=$?
    [ "$grc" = 2 ] || { echo "mutgate expected rc=2 on restore failure, got $grc: $MUTWHY"; exit 1; }
    [[ $MUTWHY == *"could not be restored from HEAD"* ]] || { echo "mutgate MUTWHY missing restore error: $MUTWHY"; exit 1; }
    [ ! -e "$FXWT.mut" ] || { echo "mutgate left disposable worktree $FXWT.mut"; exit 1; }
    runs=$(cat "$STUB/runs" 2>/dev/null)
    [ "$runs" = 2 ] || { echo "mutgate ran later mutant after restore failure (runs=$runs, want 2)"; exit 1; }
    rm -f "$STUB/runs"
    mutate t/r.test.sh > /dev/null; mrc=$?
    [ "$mrc" = 1 ] || { echo "mutate expected rc=1 on restore failure, got $mrc"; exit 1; }
  '
  [ "$RC" = 0 ] || fail "mutapply restore failure check failed (exit $RC): $(cat "$T/$CASE/run.out")"
  runs=$(cat "$STUB/runs" 2>/dev/null)
  [ "$runs" = 2 ] || fail "mutrun ran later mutant after restore failure (runs=$runs, want 2)"
  rec=$(jq -cs '.[0]' "$ST"/testactions/mutations/*.json)
  jq -e '.state == "failed" and (.reason | contains("could not be restored from HEAD")) and .tried == 0 and .end != null' <<<"$rec" >/dev/null \
    || fail "mutrun restore-failure record unexpected: $rec"
  [ ! -e "$T/$CASE/cards/mutate/$(jq -r .id <<<"$rec")" ] \
    || fail "mutrun left disposable worktree after restore failure"
}

# Bug it catches (mutgate(), mutsample(), lib/mutate.sh): card mutation checks sampled whole files uniformly instead of
# prioritizing changed source lines first, filling remaining slots from unchanged lines without duplicates, and capping
# > 20 changed-line candidates at 20 reproducible selections exclusively from changed lines.
t_mutcardfocus() {
  local i
  setup "[]"
  mkdir -p "$R/t"
  for i in $(seq 1 30); do printf 'export V%d=10\n' "$i"; done > "$R/t/big.sh"
  for i in $(seq 1 5); do printf 'export E%d=10\n' "$i"; done > "$R/t/extra.sh"
  printf '%s\n' '#!/usr/bin/env bash' '. ./t/big.sh' '. ./t/extra.sh' 'exit 0' > "$R/t/big.test.sh"
  git -C "$R" add t/ && git -C "$R" commit -qm "add large source fixture" || fail "commit"
  FXWT=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$FXWT" || fail "worktree"
  # 1. Partial changed lines (3 across two covered files, > 20 candidates in t/big.sh).
  awk 'NR == 4 || NR == 28 { sub(/=10$/, "=11") } { print }' "$FXWT/t/big.sh" > "$FXWT/t/big.sh.new" && mv "$FXWT/t/big.sh.new" "$FXWT/t/big.sh"
  awk 'NR == 3 { sub(/=10$/, "=11") } { print }' "$FXWT/t/extra.sh" > "$FXWT/t/extra.sh.new" && mv "$FXWT/t/extra.sh.new" "$FXWT/t/extra.sh"
  printf '%s\n' '# changed' >> "$FXWT/t/big.test.sh"
  git -C "$FXWT" add t/big.sh t/extra.sh t/big.test.sh || fail "stage partial"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    mutheld() { return 1; }
    mutone() { MUT_RES=survived; }
    CARDCTL=$(jq -cn "{rules: {mutwhen: \"test\", mutmin: 70}}")
    mutgate "$FXWT" test; grc=$?
    [ "$grc" = 1 ] || { echo "partial mutgate expected rc=1 got $grc: $MUTWHY / $MUTLINE"; exit 1; }
    jq -e "length == 1 and .[0].tried == 20 and (.[0].survived | length) == 20
      and (.[0].survived[0:3] | map([.source, .line]) | sort) == [[\"t/big.sh\", 4], [\"t/big.sh\", 28], [\"t/extra.sh\", 3]]
      and all(.[0].survived[3:][]; ([.source, .line] | IN([\"t/big.sh\", 4], [\"t/big.sh\", 28], [\"t/extra.sh\", 3])) | not)
      and (.[0].survived | map([.source, .line, .kind]) | unique | length) == 20" <<<"$MUTLINE" >/dev/null \
      || { echo "partial changed-first selection wrong: $MUTLINE"; exit 1; }
    [ ! -e "$FXWT.mut" ] && [ ! -e "$FXWT.mut.hunks" ] || { echo "mutgate left worktree or hunks file"; exit 1; }
    # 2. > 20 changed-line candidates (25 changed lines in t/big.sh): 20 reproducible selections exclusively from changed lines.
    git -C "$FXWT" reset -q --hard HEAD
    awk "NR >= 6 && NR <= 30 { sub(/=10$/, \"=12\") } { print }" "$FXWT/t/big.sh" > "$FXWT/t/big.sh.new" && mv "$FXWT/t/big.sh.new" "$FXWT/t/big.sh"
    printf "%s\n" "# changed2" >> "$FXWT/t/big.test.sh"
    git -C "$FXWT" add t/big.sh t/big.test.sh
    RANDOM=12345; mutgate "$FXWT" test; grc=$?
    [ "$grc" = 1 ] || { echo "over20 mutgate expected rc=1 got $grc: $MUTWHY / $MUTLINE"; exit 1; }
    seed1=$(jq -r ".[0].seed" <<<"$MUTLINE"); sel1=$(jq -c ".[0].survived" <<<"$MUTLINE")
    jq -e "length == 1 and .[0].tried == 20 and (.[0].survived | length) == 20
      and all(.[0].survived[]; .source == \"t/big.sh\" and .line >= 6 and .line <= 30)
      and (.[0].survived | map([.source, .line, .kind]) | unique | length) == 20" <<<"$MUTLINE" >/dev/null \
      || { echo "over20 selection did not stay exclusively in changed lines: $MUTLINE"; exit 1; }
    RANDOM=12345; mutgate "$FXWT" test; grc=$?
    [ "$grc" = 1 ] || { echo "over20 repeat expected rc=1 got $grc"; exit 1; }
    seed2=$(jq -r ".[0].seed" <<<"$MUTLINE"); sel2=$(jq -c ".[0].survived" <<<"$MUTLINE")
    [ "$seed1" = "$seed2" ] && [ "$sel1" = "$sel2" ] || { echo "over20 selection not reproducible: $seed1 vs $seed2"; exit 1; }
    git -C "$FXWT" -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --no-color --no-renames --src-prefix=a/ --dst-prefix=b/ -U0 | diffhunks 0 > "$T/$CASE/over20.hunks"
    MUT_HUNKS="$T/$CASE/over20.hunks" mutsample "$FXWT" "$seed1" t/big.sh t/extra.sh || { echo "direct mutsample failed"; exit 1; }
    [ "$MUT_LIST" = "$sel1" ] || { echo "recorded seed did not reproduce over20 selection via mutsample"; exit 1; }
    MUT_HUNKS="$T/$CASE/over20.hunks" mutsample "$FXWT" 12345 t/big.sh t/extra.sh || { echo "pinned over20 mutsample failed"; exit 1; }
    [ "$(jq -c "map(.line)" <<<"$MUT_LIST")" = "[21,7,16,19,30,10,15,12,9,22,28,18,17,14,23,20,6,13,25,8]" ] \
      || { echo "over20 changed-line shuffle drifted for pinned seed 12345: $MUT_LIST"; exit 1; }
  '
  [ "$RC" = 0 ] || fail "card focused sampling failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (mutgate(), mutrun(), mutsample(), lib/mutate.sh): 0-match diffs, deletion-only diffs, unmatched quoted
# paths, and manual/idle mutrun() checks must preserve prior whole-file Park-Miller seeded sampling.
t_mutsamplefallback() {
  local i rec
  setup "[]"
  mkdir -p "$R/t"
  for i in $(seq 1 30); do printf 'export V%d=10\n' "$i"; done > "$R/t/s.sh"
  printf '%s\n' '#!/usr/bin/env bash' '. ./t/s.sh' 'exit 0' > "$R/t/s.test.sh"
  for i in $(seq 1 30); do printf 'export Q%d=10\n' "$i"; done > "$R/t/q\"u.sh"
  git -C "$R" add t/ && git -C "$R" commit -qm "add fallback fixtures" || fail "commit1"
  # Second commit changes lines 2-3 of t/s.sh so HEAD^..HEAD has changed lines when mutrun() runs on main.
  awk 'NR == 2 || NR == 3 { sub(/=10$/, "=11") } { print }' "$R/t/s.sh" > "$R/t/s.sh.new" && mv "$R/t/s.sh.new" "$R/t/s.sh"
  git -C "$R" add t/s.sh && git -C "$R" commit -qm "touch two lines on main" || fail "commit2"
  FXWT=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$FXWT" || fail "worktree"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    mutheld() { return 1; }
    mutone() { MUT_RES=survived; }
    CARDCTL=$(jq -cn "{rules: {mutwhen: \"test\", mutmin: 70}}")
    # Independent prior Park-Miller Fisher-Yates shuffle on lines 1..N (never calls mutsample()).
    pm_lines() {
      awk -v n="$1" -v s="$2" "BEGIN {
        for (i = 0; i < n; i++) a[i] = i + 1
        k = n < 20 ? n : 20
        for (i = 0; i < k; i++) {
          s = (s * 16807) % 2147483647
          j = i + (s % (n - i))
          t = a[i]; a[i] = a[j]; a[j] = t
        }
        printf \"[\"; for (i = 0; i < k; i++) printf \"%s%d\", (i ? \",\" : \"\"), a[i]; print \"]\"
      }"
    }
    chk_whole() {
      local label=$1 src=$2 count=$3 seed=$4 got=$5 want
      want=$(pm_lines "$count" "$seed")
      jq -e --arg s "$src" --argjson want "$want" "all(.[]; .source == \$s) and map(.line) == \$want" <<<"$got" >/dev/null \
        || { echo "$label: selection diverged from prior whole-file seeded sample (seed=$seed): got $(jq -c "map(.line)" <<<"$got") want $want"; exit 1; }
    }
    # Pin literal pre-change whole-file outputs for seed 12345 on 30 lines and 27 lines.
    pin30="[16,25,15,3,26,30,27,21,11,19,13,28,4,12,29,23,8,5,20,17]"
    pin27="[25,2,19,12,7,5,9,18,14,1,8,21,27,11,15,26,6,17,16,10]"
    [ "$(pm_lines 30 12345)" = "$pin30" ] && [ "$(pm_lines 27 12345)" = "$pin27" ] || { echo "pm_lines drifted from pinned vectors"; exit 1; }
    MUT_HUNKS="" mutsample "$FXWT" 12345 t/s.sh || { echo "pinned mutsample failed"; exit 1; }
    [ "$(jq -c "map(.line)" <<<"$MUT_LIST")" = "$pin30" ] || { echo "no-hunks mutsample(12345) drifted from pinned whole-file sample: $MUT_LIST"; exit 1; }
    # 1. 0-match diff: only test file and a non-mutable comment line in source changed.
    printf "%s\n" "# comment only" >> "$FXWT/t/s.sh"
    printf "%s\n" "# changed" >> "$FXWT/t/s.test.sh"
    git -C "$FXWT" add t/s.sh t/s.test.sh
    mutgate "$FXWT" test; grc=$?
    [ "$grc" = 1 ] || { echo "zeromatch expected rc=1 got $grc: $MUTWHY"; exit 1; }
    chk_whole zeromatch t/s.sh 30 "$(jq -r ".[0].seed" <<<"$MUTLINE")" "$(jq -c ".[0].survived" <<<"$MUTLINE")"
    # 2. Deletion-only diff in source (30 -> 27 lines).
    git -C "$FXWT" reset -q --hard HEAD
    awk "NR < 10 || NR > 12" "$FXWT/t/s.sh" > "$FXWT/t/s.sh.new" && mv "$FXWT/t/s.sh.new" "$FXWT/t/s.sh"
    printf "%s\n" "# changed" >> "$FXWT/t/s.test.sh"
    git -C "$FXWT" add t/s.sh t/s.test.sh
    mutgate "$FXWT" test; grc=$?
    [ "$grc" = 1 ] || { echo "delonly expected rc=1 got $grc: $MUTWHY"; exit 1; }
    chk_whole delonly t/s.sh 27 "$(jq -r ".[0].seed" <<<"$MUTLINE")" "$(jq -c ".[0].survived" <<<"$MUTLINE")"
    # 3. Unmatched quoted path: git diff quotes paths with ", diffhunks skips them, sampling falls back to whole-file order.
    git -C "$FXWT" reset -q --hard HEAD
    awk "NR == 2 || NR == 3 { sub(/=10\$/, \"=11\") } { print }" "$FXWT/t/q\"u.sh" > "$FXWT/t/q.new" && mv "$FXWT/t/q.new" "$FXWT/t/q\"u.sh"
    printf "%s\n" "# changed" >> "$FXWT/t/s.test.sh"
    git -C "$FXWT" add "t/q\"u.sh" t/s.test.sh
    git -C "$FXWT" -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --no-color --no-renames --src-prefix=a/ --dst-prefix=b/ -U0 | diffhunks 0 > "$T/$CASE/q.hunks" \
      || { echo "quoted diffhunks failed"; exit 1; }
    ! grep -q "q" "$T/$CASE/q.hunks" || { echo "diffhunks did not skip quoted path: $(cat "$T/$CASE/q.hunks")"; exit 1; }
    MUT_HUNKS="$T/$CASE/q.hunks" mutsample "$FXWT" 12345 "t/q\"u.sh" || { echo "quoted mutsample failed"; exit 1; }
    chk_whole quoted-sample "t/q\"u.sh" 30 12345 "$MUT_LIST"
    mutgate "$FXWT" test; grc=$?
    [ "$grc" = 1 ] || { echo "quoted expected rc=1 got $grc: $MUTWHY"; exit 1; }
    chk_whole quoted-gate t/s.sh 30 "$(jq -r ".[0].seed" <<<"$MUTLINE")" "$(jq -c ".[0].survived" <<<"$MUTLINE")"
    # 4. Manual/idle mutrun(): ignores HEAD^..HEAD changed lines and preserves prior whole-file seeded sampling.
    mutate t/s.test.sh > /dev/null || { echo "mutate failed"; exit 1; }
    rec=$(jq -cs ".[0]" "$ST"/testactions/mutations/*.json)
    jq -e ".state == \"done\" and (.mutants | length) == 20" <<<"$rec" >/dev/null || { echo "mutrun record unexpected: $rec"; exit 1; }
    chk_whole mutrun t/s.sh 30 "$(jq -r .seed <<<"$rec")" "$(jq -c .mutants <<<"$rec")"
  '
  [ "$RC" = 0 ] || fail "fallback sampling failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
