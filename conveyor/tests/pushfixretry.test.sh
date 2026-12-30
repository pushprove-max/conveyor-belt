#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the loop's push turn (pushturn(), lib/push.sh) when another writer or the network acts on the push
# between turns: a Push now refused after the loop's push job ended does not hide why that job did not start
# (pushended(), $PUSHLOOP); a transport failure of the immediate push of a failed run's fix card does not put that
# landing back on the batch schedule (pushfixowed()); a push block filed again on the same commit (Push now) keeps its
# blocked fix card, with the new push's log (redfix.sh pushred(); one that takes a blocked main-red fix card's entry
# closes that card: t_pushblockblockedred, pushblockfix.test.sh). The
# fixtures are pushtests.test.sh's (pushfix, pushnow, PUSHTURN, STUBPUSH), in helpers/pushtests.sh, and
# pushflaky.test.sh's (pfix), in helpers/pushflaky.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushflaky.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltestcases.sh"

# Reopening a landed fix left the file without a buildable issue. Only open issues get comments.
t_pushflakyagain() {
  pfix
  printf '%s\n' '#!/usr/bin/env bash' '[ ! -s "$STUB/ran" ] || exit 0' \
    'cat "$STUB/hook-says" >&2' 'exit 1' > "$R/.git/hooks/pre-push"
  local f
  for f in lib/b.test.sh lib/c.test.sh; do
    echo : > "$R/$f"
    echo "-- FAIL $f" >> "$STUB/hook-says"
  done
  git -C "$R" add lib && git -C "$R" commit -qm tests || fail "could not add the tests"
  echo OPEN > "$STUB/state.43"
  jq -n '{entries: [{case:"lib/a.test.sh", source:"suite", time:(now - 60 | todate)}],
    filed: [{case:"lib/a.test.sh", issue:41}, {case:"lib/b.test.sh", issue:42}, {case:"lib/c.test.sh", issue:43}]}' > "$ST/flaky.json"
  pnow
  [ ! -s "$STUB/reopened" ] &&
    jq -es 'length == 1 and (.[0].body | contains("`lib/a.test.sh` Flaky again since its fix #41.")
      and contains("`lib/b.test.sh` Flaky again since its fix #42.") and (contains("`lib/c.test.sh`") | not))' "$STUB/filed" >/dev/null &&
    jq -e '(.filed | sort_by(.case) | map(.issue)) == [100101,100101,43]' "$ST/flaky.json" >/dev/null &&
    grep -q '^43 .*lib/c.test.sh' "$STUB/comments" ||
    fail "wrong flaky issue or comment: $(cat "$T/$CASE/push.out" "$STUB/reopened" "$STUB/filed" "$STUB/comments" "$ST/flaky.json" 2>&1)"
}

# The wider PR base repeated the push file instead of running only the earlier landing's file.
t_pushprpasses() {
  local tip
  pushfix true
  loop control rules push=on pushbatch=on pushbatchtests=linked >/dev/null || fail "batch rules"
  echo good > "$R/lib/cart.js"
  echo : > "$R/lib/new.test.js"
  git -C "$R" add lib || fail "add push test"
  batchlanding repair 3
  pushnow 'cd "$R" && pushtests repair 3 "$tip" "$l2" &&
    [ "$(cat "$STUB/ran")" = "$tip lib/new.test.js" ] && : > "$STUB/ran" &&
    PUSHTESTED=$PUSHED.prtested pushtests repair 3 "$tip" "$base" &&
    jq -e "sort == [\"lib/cart.test.js\",\"lib/new.test.js\"]" <<<"$PUSHPASS"' &&
    [ "$(cat "$STUB/ran")" = "$tip lib/cart.test.js" ] ||
    fail "PR selection repeated or lost a push test: $(cat "$T/$CASE/push.out" "$STUB/ran")"
}

# Each failure rebuilt the same parent even when both files passed there.
t_pushsearchreuse() {
  pushfix true
  tune '.test.wholeCommands = []'
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; grep -qx good lib/cart.js' > "$STUB/one"
  pushnow '
    eval "orig_$(declare -f deps)"
    deps() {
      [[ $1 != *.at ]] || echo setup >> "$STUB/setups"
      orig_deps "$@"
    }
    cd "$R" && ! pushtests c2 2 "$l2" "$base"' &&
    grep -qxF "$l1 lib/cart.test.js" "$STUB/ran" &&
    grep -qxF "$l1 lib/cart-all.test.js" "$STUB/ran" &&
    [ "$(cat "$STUB/setups")" = setup ] ||
    fail "two probes should share one parent setup: $(cat "$T/$CASE/push.out" "$STUB/ran" "$STUB/setups")"
}

# Switching from all to linked must retry the old failure without rerunning the whole batch.
t_pushswitchfailed() {
  pushfix true early
  loop control rules push=on pushbatch=on pushbatchtests=all >/dev/null || fail "all batch rules"
  failbatch
  loop control rules pushbatchtests=linked >/dev/null || fail "linked batch rules"
  : > "$STUB/ran"
  pushnow
  grep -qxF "$l2 lib/cart.test.js" "$STUB/ran" &&
    ! grep -qF 'a.test.sh' "$STUB/ran" &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$base" ] ||
    fail "switching to linked lost the failure, reran all files or pushed: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}

# Without explicit patterns a push missed default test names.
t_pushownpatterns() {
  local tip
  pushfix true early
  tune 'del(.tests.patterns)'
  echo : > "$R/foo_test.go"
  echo : > "$R/foo.spec.ts"
  git -C "$R" add -A || fail "add tests"
  batchlanding tests 3
  pushnow
  [ "$(LC_ALL=C sort "$STUB/ran")" = "$(printf '%s foo.spec.ts\n%s foo_test.go' "$tip" "$tip")" ] &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] ||
    fail "push missed default tests: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}

# A folder pattern made the push run fixture data and imported modules as tests.
t_pushownfolder() {
  local tip
  pushfix true early
  tune '.tests.patterns = ["__tests__/", "tests/"]'
  mkdir -p "$R/__tests__/fixtures" "$R/tests/helpers"
  echo '{}' > "$R/__tests__/fixtures/a.json"
  echo : > "$R/__tests__/supporting.js"
  echo : > "$R/__tests__/a.test.js"
  echo 'exit 1' > "$R/tests/helpers/db.ts"
  echo '{}' > "$R/tests/data.json"
  echo '# imports helpers/db' > "$R/tests/read.test.sh"
  git -C "$R" add -A || fail "add tests and data"
  batchlanding tests 3
  pushnow
  [ "$(LC_ALL=C sort "$STUB/ran")" = "$(printf '%s __tests__/a.test.js\n%s tests/read.test.sh' "$tip" "$tip")" ] &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] ||
    fail "push ran data or a helper: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}

# Bug it catches: push-now gave its PUSHBY to each test file it ran, so a test of the push rule pushed with the rule off
# and failed, and the push stopped.
t_pushnowenv() {
  pushfix true
  # shellcheck disable=SC2016 # expanded by the stand-in runner
  echo 'echo "$1 ${PUSHBY-unset}" >> "$STUB/ran"' > "$STUB/one"
  loop push-now > "$T/$CASE/push.out" 2>&1 || fail "push-now failed: $(cat "$T/$CASE/push.out")"
  ftpushdone
  [ "$(sort -u "$STUB/ran")" = 'lib/cart.test.js unset' ] || fail "push-now gave its own variables to the test file: $(cat "$STUB/ran" 2>&1)"
}

# A later numbered fix must not add tests that only link to its change or count them in the push note.
t_pushfixlinks() {
  local tip
  pushfix true
  echo : > "$R/lib/cart-extra.test.js"
  echo : > "$R/lib/unrelated.test.js"
  git -C "$R" add lib || fail "add linked and unrelated tests"
  batchlanding first 3
  failbatch
  echo good > "$R/lib/cart.js"
  batchlanding repair 4
  pushnow 'push repair 4' &&
    [ "$(awk -v tip="$tip" '$1 == tip {print $2}' "$STUB/ran" | LC_ALL=C sort)" = lib/cart.test.js ] &&
    grep -qF '1 file that failed and 0 selected for 1 landing since' "$T/$CASE/push.out" ||
    fail "the fix did not run the failed file alone: $(cat "$T/$CASE/push.out" "$STUB/ran")"
}

# A hand commit between the failure and a fix landing left a broken test marked as passed.
t_pushresumehand() {
  local tip
  pushfix true
  loop control rules push=on pushbatch=on pushbatchtests=all >/dev/null || fail "batch rules"
  echo good > "$R/lib/other.js"
  echo 'grep -qx good lib/other.js' > "$R/lib/other.test.js"
  git -C "$R" add lib || fail "add second test"
  batchlanding first 3
  failbatch
  echo bad > "$R/lib/other.js"
  git -C "$R" commit -qam hand || fail "hand commit"
  echo good > "$R/lib/cart.js"
  batchlanding repair 4
  pushnow
  grep -qxF "$tip lib/other.test.js" "$STUB/ran" &&
    jq -e '.failed == ["lib/other.test.js"]' "$ST/pushed.tested.failed" >/dev/null &&
    grep -qF 'has no recorded landing' "$T/$CASE/push.out" ||
    fail "fix landing hid the hand commit: $(cat "$T/$CASE/push.out" "$STUB/ran")"
}

# A failed push used to repeat even unrelated passes. The second failure must keep the first fix.
t_pushresume() {
  local tip
  pushfix true
  tune '.test.cardSpine = ["lib/steady.test.js", "lib/changed.test.js"]'
  loop control rules push=on pushbatch=on pushbatchtests=linked >/dev/null || fail "batch rules"
  echo '[ -e "$STUB/tried" ] || { touch "$STUB/tried"; exit 1; }' > "$R/lib/steady.test.js"
  echo : > "$R/lib/changed.test.js"
  git -C "$R" add lib || fail "add tests"
  batchlanding first 3
  failbatch
  # A PR merge with an unchanged first-parent tree made the fix repeat unrelated passes.
  local side merge
  side=$(git -C "$R" commit-tree HEAD^{tree} -p HEAD -m remerge) &&
    merge=$(git -C "$R" commit-tree HEAD^{tree} -p HEAD -p "$side" -m merged) &&
    git -C "$R" merge -q --ff-only "$merge" || fail "merge PR before the fix"
  echo good > "$R/lib/cart.js"
  echo 'exit 1' > "$R/lib/changed.test.js"
  batchlanding second 4
  pushnow
  jq -e '.failed == ["lib/changed.test.js"] and (.passed | sort) == ["lib/cart.test.js","lib/steady.test.js"]' \
    "$ST/pushed.tested.failed" >/dev/null && ! grep -qxF "$tip lib/steady.test.js" "$STUB/ran" ||
    fail "second failure lost a pass or repeated the flaky file: $(cat "$T/$CASE/push.out" "$STUB/ran")"
  echo : > "$R/lib/changed.test.js"
  batchlanding repair 5
  pushnow 'push repair 5' &&
    [ "$(grep "^$tip " "$STUB/ran")" = "$tip lib/changed.test.js" ] &&
    grep -qF '2 passed there and do not run again' "$T/$CASE/push.out" &&
    [ ! -e "$ST/pushed.tested.failed" ] ||
    fail "fix repeated an unrelated pass or kept the record: $(cat "$T/$CASE/push.out" "$STUB/ran")"
}

# All must narrow too, but a changed command or an unrelated history must restore the normal selection.
t_pushresumekey() {
  local tip
  pushfix true
  loop control rules push=on pushbatch=on pushbatchtests=all >/dev/null || fail "batch rules"
  failbatch
  echo good > "$R/lib/cart.js"
  batchlanding repair 3
  # shellcheck disable=SC2016 # expanded inside pushnow
  pushnow 'cd "$R" && pushtests repair 3 "$tip" "$base" &&
    [ "$(grep "^$tip " "$STUB/ran")" = "$tip lib/cart.test.js" ] || exit 1
    jq --arg sha "$tip" ".sha = \$sha" "$PUSHED.tested.failed" > "$STUB/new" &&
      mv "$STUB/new" "$PUSHED.tested.failed" || exit 2
    : > "$STUB/ran"
    ! pushtests c2 2 "$l2" "$base" && grep -qxF "$l2 a.test.sh" "$STUB/ran"' &&
    grep -qF 'not in the history' "$T/$CASE/push.out" ||
    fail "wrong selection for all or unrelated history: $(cat "$T/$CASE/push.out" "$STUB/ran")"
  tune '.test.fileCommand += " "'
  batchlanding settings 4
  pushnow 'cd "$R" && pushtests settings 4 "$tip" "$base"' &&
    grep -qF 'settings, commands or tools changed' "$T/$CASE/push.out" &&
    grep -qxF "$tip a.test.sh" "$STUB/ran" ||
    fail "changed settings reused passes: $(cat "$T/$CASE/push.out" "$STUB/ran")"
}

# A pick during the second landing search used to give the fix session only the first file.
t_pushredtogether() {
  pushfix true
  tune '.test.wholeCommands = []'
  loop control rules push=on pushbatch=on pushbatchtests=all >/dev/null || fail "batch rules"
  printf '%s\n' '{"reds":[]}' > "$ST/mainred.json"
  # Both files fail twice at the tip and pass on its parent. Stop inside the second parent run.
  printf '%s\n' 'grep -qx good lib/cart.js' > "$STUB/one"
  pushnow '
    eval "orig_$(declare -f pushfile)"
    first=""
    pushfile() {
      if [ "${3:-}" = 1 ]; then
        if [ -n "$first" ] && [ "$first" != "$2" ]; then
          jq -e ".reds == []" "$MAINRED" > /dev/null || exit 72
          exit 73
        fi
        first=$2
      fi
      orig_pushfile "$@"
    }
    cd "$R" && pushtests c2 2 "$l2" "$base"
  '
  [ "$?" = 73 ] && jq -e '.reds == []' "$ST/mainred.json" >/dev/null ||
    fail "interrupted search exposed a partial fix or missed the second file: $(cat "$ST/mainred.json" "$T/$CASE/push.out")"
  pushnow
  fx_in "redissue $l2"
  jq -e '.body | contains("lib/cart.test.js") and contains("lib/cart-all.test.js")' "$T/$CASE/run.out" >/dev/null ||
    fail "retry lost a failed file in the fix brief: $(cat "$T/$CASE/run.out" "$T/$CASE/push.out")"
}

# Refusing a shared helper used to drop the real test failure from the same push.
t_pushredhelper() {
  pushfix true
  tune '.tests.patterns = ["tests/"]'
  mkdir -p "$R/tests/helpers" &&
    echo 'grep -qx good lib/cart.js' > "$R/tests/helpers/cart.js" &&
    echo 'bash tests/helpers/cart.js' > "$R/tests/cart.test.js" &&
    git -C "$R" add tests && git -C "$R" commit -qm tests || fail "shared helper fixture"
  loop control rules push=on pushbatch=on pushbatchtests=all >/dev/null || fail "batch rules"
  pushnow
  grep -qF 'tests/helpers/cart.js is a shared test helper' "$T/$CASE/push.out" &&
    jq -e '[.reds[].cases[].file] | index("tests/cart.test.js") != null and index("tests/helpers/cart.js") == null' "$ST/mainred.json" >/dev/null ||
    fail "helper refusal lost or misfiled a push failure: $(cat "$T/$CASE/push.out" "$ST/mainred.json")"
}

# A lost answer after the fetch left the worker busy, preventing the loop from sending another turn.
t_pushbusyretry() {
  setup '[]'
  fx_in 'recorddir=$STUB worker=1 nopack="" new="" IDLE=600
    check() { :; }
    packturn() { :; }
    restartdue() { :; }
    pushbatch() { return 1; }
    checkheld() { return 0; }
    # A held push sets no busy mark of its own, so the stand-in leaves the mark that the worker must clear.
    pushfillturn() { [ -n "$owed" ] || return 1; : > "$PUSHSTATE.busy"; pushbusy || exit 3; fetched=1; }
    readowed() {
      if [ -z "${fetched:-}" ]; then owed="c7 7 abc"
      elif [ -z "${lost:-}" ]; then lost=1; return 69
      else pushbusy && exit 4; owed=""; fi
    }
    pushworker <<< "turn 1
stop" && [ -n "${lost:-}" ] && [ -s "$PUSHSTATE" ] && ! pushbusy'
  [ "$RC" = 0 ] || fail "worker stayed busy or missed the next turn after losing owed (rc $RC): $(tail "$T/$CASE/run.out")"
}

# Bug it catches: the loop read why its push job did not start from $PUSHLAST, which a Push now refused (a full test
# run holds its lock) writes too. Refused between the job's end and the loop's next turn, it hid the loop's why (the
# rule Push when a card lands turned off as the job started), so once the rule was on again the same landing waited
# for the pack's pushRetry time though no push had gone. The rule is turned off in a stand-in of holdtake(), which
# push() calls first; the refusal is made through the real push-now, with the full test's lock held, before pushended().
t_pushloopwhynow() {
  pushfix true
  loop control rules push=on > /dev/null || fail "control rules push=on failed"
  # shellcheck disable=SC2016 # run by pushnow in the loop's shell
  pushnow 'nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600
    eval "orig_$(declare -f holdtake)"
    holdtake() { bash "$SRC/conveyor.sh" control rules push=off > /dev/null; orig_holdtake; }
    pushturn > /dev/null 2>&1; [ -z "$pusher" ] || wait "$pusher"
    mkdir -p "$CARDS/fulltest"; exec {fl}>>"$FULLTEST.lock"; flock "$fl"; bash "$SRC/conveyor.sh" push-now > /dev/null 2>&1; exec {fl}>&-
    echo "last: $(jq -r .by "$PUSHLAST")"
    pushended
    bash "$SRC/conveyor.sh" control rules push=on > /dev/null
    '"$STUBPUSH"'pushturn; [ -z "$pusher" ] || wait "$pusher"; jq -r .held "$PUSHWAIT"' # wait: the stub push runs in the background and writes pushcalls, read below
  [ "$(head -n 1 "$T/$CASE/push.out")" = "last: now" ] \
    || fail "the refused Push now did not write the last push before the loop's turn: $(cat "$T/$CASE/push.out")"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "c2 2" ] && [ "$(tail -n 1 "$T/$CASE/push.out")" = null ] \
    || fail "after a Push now refused between the loop's turns, the turn with the rule on again did not start the push: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Bug it catches: the fix card of a failed run before the push landed (5 landings due, 3 landed), its immediate push
# met no remote (kind transport), and that push line, as the last one, hid the failed check the fix card's case names,
# so the next turn held the landing for the rule Push after a combined test run instead of trying it again. The
# transport line is the one push() records (record(), lib/records.sh).
t_pushfixtransport() {
  local l3 c
  pushfix true
  loop control rules push=on pushbatch=on pushbatchwhen=5 > /dev/null || fail "control rules push=on pushbatch=on pushbatchwhen=5 failed"
  pushnow
  [ "$(st 'select(.step == "push") | "\(.kind) \(.check)"')" = "check lib/cart.test.js" ] \
    || fail "the run before the push did not fail lib/cart.test.js: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  fx_in 'cd "$R" && locked redpick'; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] || fail "the main-fix card of the failed run was not picked: $(cat "$T/$CASE/run.out")"
  echo good > "$R/lib/cart.js" && git -C "$R" commit -qam fix && l3=$(git -C "$R" rev-parse HEAD) || fail "the fix could not be committed"
  fx_in "append \"\$(line $c 0 landed ok '{\"sha\":\"$l3\",\"product\":true}')\""; [ "$RC" = 0 ] || fail "the fix card's landed line could not be written: $(cat "$T/$CASE/run.out")"
  fx_in "record $c 0 push fail '{\"sha\":\"$l3\",\"reason\":\"the remote could not be reached\",\"sec\":1,\"kind\":\"transport\"}'"
  [ "$RC" = 0 ] || fail "the transport failure could not be recorded: $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "$c 0" ] && [ "$(cat "$T/$CASE/push.out")" = null ] \
    || fail "after a transport failure, the landed fix card $c was held for the batch rule: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# A blocked fix held even a repair, or an unrelated landing retried a still-red push.
t_batchblockedrepair() {
  local c tip
  redbatch
  pickbatchfix
  echo '## before' >> "$R/lib/cart.test.js"
  batchlanding before 3
  fx_in "record $c 0 blocked fail"
  [ "$RC" = 0 ] || fail "block fix"
  echo '## unrelated' >> "$R/lib/cart-all.test.js"
  batchlanding other 4
  expectfixhold
  jq -e '.reds[].cases[].links["lib/cart.js"] | index("lib/cart.test.js")' "$ST/mainred.json" >/dev/null ||
    fail "missing link: $(cat "$ST/mainred.json")"
  echo broken > "$R/lib/cart.js"
  batchlanding linked 5
  pushnow "$PUSHTURN"
  [ "$(st 'select(.step == "push" and .result == "fail") | .sha' | tail -1)" = "$tip" ] &&
    [ -z "$(st 'select(.step == "closed")')" ] || fail "linked change did not retry and stay blocked: $(cat "$T/$CASE/push.out")"
  echo 'grep -qx broken lib/cart.js' > "$R/lib/cart.test.js"
  batchlanding repair 6
  pushnow "$PUSHTURN"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] &&
    [[ $(st 'select(.step == "closed") | "\(.card) \(.reason)"') == "$c main passes its cases"* ]] &&
    loop status --json | jq -e '.needsYou.count == 0' >/dev/null ||
    fail "passing batch left a blocked fix: $(cat "$T/$CASE/push.out") $(st 'select(.step == "closed")')"
}

# Main-red fix card <card>'s picked line, then its blocked line, in the card records.
blockedfix() { # <card>
  jq -cn --arg c "$1" '{card: $c, issue: 0, step: "picked", time: "2026-11-18T10:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", mainRed: "x"},
    {card: $c, issue: 0, step: "blocked", time: "2026-11-18T10:02:00Z", tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "tests failed"}' >> "$ST/cards.jsonl"
}

# A passing push closed a blocked fix for a second file outside its selected tests.
t_batchunselected() {
  local c tip
  redbatch
  pickbatchfix
  fx_in "cd \"\$R\" && record $c 0 blocked fail && mainred other lib/extra.test.js lib/extra.test.js $l2"
  [ "$RC" = 0 ] && jq -e --arg c "$c" 'any(.reds[]; .card == $c and (.cases | length) == 2)' "$ST/mainred.json" >/dev/null ||
    fail "could not add the second failure to $c"
  echo good > "$R/lib/cart.js"
  batchlanding repair 3
  pushnow "$PUSHTURN"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] &&
    [ "$(grep "^$tip " "$STUB/ran")" = "$tip lib/cart.test.js" ] &&
    [ -z "$(st 'select(.step == "closed")')" ] || fail "push cleared an untested case: $(cat "$T/$CASE/push.out" "$STUB/ran")"
}

# A second failed file erased the first released fix before the passing push could close it.
t_batchnextfailure() {
  local c first tip
  redbatch
  pickbatchfix
  first=$c
  fx_in "record $first 0 blocked fail"
  [ "$RC" = 0 ] || fail "block first fix"
  loop control rules pushbatchtests=all >/dev/null || fail "run both files"
  echo good > "$R/lib/cart.js"
  echo 'exit 1' > "$R/lib/other.test.js"
  git -C "$R" add lib/other.test.js || fail "add second file"
  batchlanding repair 3
  pushnow "$PUSHTURN"
  [ "$(st 'select(.step == "push") | .check' | tail -1)" = lib/other.test.js ] &&
    [ -z "$(st 'select(.step == "closed")')" ] || fail "expected only the second failure: $(cat "$T/$CASE/push.out")"
  pickbatchfix
  echo 'exit 0' > "$R/lib/other.test.js"
  batchlanding "$c" 0
  pushnow "$PUSHTURN"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] &&
    [ "$(st 'select(.step == "closed") | .card')" = "$first" ] &&
    loop status --json | jq -e '.needsYou.count == 0' >/dev/null ||
    fail "passing push forgot the first blocked fix: $(cat "$T/$CASE/push.out")"
}

# Losing the remote after tests passed left the blocked fix open on the successful retry.
t_batchblockedtransport() {
  local c tip turn
  redbatch
  pickbatchfix
  fx_in "record $c 0 blocked fail"
  [ "$RC" = 0 ] || fail "block fix"
  echo good > "$R/lib/cart.js"
  batchlanding repair 3
  git -C "$R" config remote.origin.pushurl "$T/$CASE/missing" || fail "disconnect push"
  pushnow "$PUSHTURN"
  [ "$(st 'select(.step == "push") | .kind' | tail -1)" = transport ] &&
    grep -Fxq "$tip lib/cart.test.js" "$STUB/ran" && [ -z "$(st 'select(.step == "closed")')" ] ||
    fail "expected failed transport after the pass: $(cat "$T/$CASE/push.out")"
  git -C "$R" config --unset remote.origin.pushurl || fail "restore push"
  # Finding the old check must not bypass pushRetry for the landing just tried.
  turn=${PUSHTURN/tried=\"\" triedat=0/tried=\"repair 3 $tip\" triedat=\$SECONDS}
  pushnow "$STUBPUSH$turn"
  [ ! -e "$STUB/pushcalls" ] && grep -q pushRetry "$T/$CASE/push.out" ||
    fail "released fix bypassed the transport retry delay: $(cat "$T/$CASE/push.out")"
  pushnow "$PUSHTURN"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] &&
    [ "$(grep -Fxc "$tip lib/cart.test.js" "$STUB/ran")" = 1 ] &&
    [ "$(st 'select(.step == "closed") | .card')" = "$c" ] &&
    loop status --json | jq -e '.needsYou.count == 0' >/dev/null ||
    fail "retry lost the passing fix or repeated tests: $(cat "$T/$CASE/push.out" "$STUB/ran")"
}

# A hook refusal erased the blocked test fix before the next successful push.
t_batchblockedhook() {
  local c first tip
  redbatch
  pickbatchfix
  first=$c
  fx_in "record $c 0 blocked fail"
  [ "$RC" = 0 ] || fail "block fix"
  echo good > "$R/lib/cart.js"
  batchlanding repair 3
  printf '%s\n' '#!/bin/sh' 'exit 1' > "$R/.git/hooks/pre-push" &&
    chmod +x "$R/.git/hooks/pre-push" || fail "install refusing hook"
  pushnow "$PUSHTURN"
  [ "$(st 'select(.step == "push") | .check' | tail -1)" = "the pre-push hook" ] &&
    [ -z "$(st 'select(.step == "closed")')" ] || fail "expected hook refusal: $(cat "$T/$CASE/push.out")"
  pickbatchfix
  chmod -x "$R/.git/hooks/pre-push" || fail "disable refusing hook"
  batchlanding "$c" 0
  pushnow "$PUSHTURN"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] &&
    [ "$(st 'select(.step == "closed") | .card')" = "$first" ] ||
    fail "passing push after hook refusal forgot the blocked fix: $(cat "$T/$CASE/push.out")"
}

# A file outside the selected tests was overlooked even with a valid kept pass.
t_batchkeptpass() {
  local c tip
  redbatch
  pickbatchfix
  echo true > "$R/lib/extra.test.js"
  git -C "$R" add lib/extra.test.js && git -C "$R" commit -qm extra || fail "add extra test"
  fx_in "cd \"\$R\" && record $c 0 blocked fail && mainred other lib/extra.test.js lib/extra.test.js $l2"
  [ "$RC" = 0 ] || fail "add the extra case"
  tune '.test.cache = "manifest"'
  echo good > "$R/lib/cart.js"
  batchlanding repair 3
  pushnow 'pushcardpass lib/extra.test.js || exit 1
    '"$PUSHTURN"
  [ "$(grep "^$tip " "$STUB/ran")" = "$tip lib/cart.test.js" ] &&
    [ "$(st 'select(.step == "closed") | .card')" = "$c" ] ||
    fail "kept pass did not cover the extra case: $(cat "$T/$CASE/push.out" "$STUB/ran")"
}

# A passing push closed a second blocked card even though another case joined it during the push.
t_batchlatecase() {
  local c tip
  redbatch
  pickbatchfix
  fx_in "record $c 0 blocked fail"
  [ "$RC" = 0 ] || fail "block fix"
  blockedfix cf
  jq --arg s "$l1" '.reds += [(.reds[0] | .card = "cf" | .sha = $s)]' "$ST/mainred.json" > "$ST/extra" &&
    mv "$ST/extra" "$ST/mainred.json" || fail "second fix entry"
  echo good > "$R/lib/cart.js"
  batchlanding repair 3
  pushnow 'eval "orig_$(declare -f pushtests)"
    pushtests() { orig_pushtests "$@" && mainred other lib/late.test.js lib/late.test.js '"$l1"'; }
    '"$PUSHTURN"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] &&
    [ "$(st 'select(.step == "closed") | .card')" = "$c" ] &&
    jq -e 'any(.reds[]; .card == "cf" and any(.cases[]; .file == "lib/late.test.js"))' "$ST/mainred.json" >/dev/null ||
    fail "push did not close only the unchanged fix: $(cat "$T/$CASE/push.out") $(st 'select(.step == "closed")')"
}

# Bug it catches: Push now (pushnow(), lib/fulltest.sh) pushes a commit the loop holds again, and its check fails the
# same way. pushred() skipped the entry's blocked fix card cf and set its card to null, so redpick() started a second
# fix card for the same failure and left cf with no entry. The block filed again keeps cf, and the pick starts none.
# Bug it catches too: the kept entry kept the first push's log, which push() prunes, so cf's retry read a gone log
# (redissue()): the entry takes the new push's log and reason.
t_pushnowsameblock() {
  local l1
  pfix
  jq -cn --arg s "$l1" '{reds: [{sha: $s, cases: [], card: "cf", push: {check: "typecheck-web", card: "c1", issue: 1, log: "old.log", reason: "old"}}]}' > "$ST/mainred.json"
  blockedfix cf
  fx_in "cd \"\$R\" && pushred $l1 typecheck-web c1 1 new.log again && locked redpick"
  [ "$RC" = 0 ] && [ "$(jq -c '[.reds[] | .card, .push.log, .push.reason]' "$ST/mainred.json")" = '["cf","new.log","again"]' ] && [ "$(st 'select(.step == "picked") | .card')" = cf ] \
    || fail "pushred $l1 typecheck-web c1 1 new.log again, its fix card cf blocked, then redpick: the entry did not keep cf with the new log and reason, or a second fix card was picked:$(cat "$T/$CASE/run.out" "$ST/mainred.json")"
}

# Bug it catches: pushworker() left CONVEYOR_STDB_SOCK exported to push, deps, lint and hook subprocesses,
# or removed it from the worker's own shell.
t_pushworkersocket() {
  setup '[]'
  fx_in 'IDLE=600
    export CONVEYOR_STDB_SOCK=$STUB/loop
    check() { return 0; }
    packturn() { :; }
    pushrestart() { :; }
    pushread() { return 0; }
    pushsave() { return 0; }
    pushturn() {
      ! printenv CONVEYOR_STDB_SOCK >/dev/null || { echo "pushturn: leaked" >&2; return 1; }
      [ "${CONVEYOR_STDB_SOCK:-}" = "$STUB/loop" ] || { echo "pushturn: unset" >&2; return 1; }
      : > "$STUB/turn.ok"
    }
    ( pushworker <<< "stop" && [ "${CONVEYOR_STDB_SOCK:-}" = "$STUB/loop" ] ) &&
      [ -f "$STUB/turn.ok" ]'
  [ "$RC" = 0 ] || fail "pushworker leaked CONVEYOR_STDB_SOCK to subprocesses or removed it from the shell: $(cat "$T/$CASE/run.out")"
}
