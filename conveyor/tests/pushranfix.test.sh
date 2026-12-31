#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the loop's push turn (pushturn(), lib/push.sh) after a push that did not go: a failed run of every
# test file (pushbatchtests all) no longer holds main's commit once the owner picks linked (checkheld()); the
# fix card of a failed run before the push is named by health and pushed at once past the batch rule (pushfixowed(),
# redheld()); a push the rule Push when a card lands refused as it started is tried again at once once the rule is on
# (pushended()); the run that looks for the landing that broke a file is untraced, and a failed run records its file's
# output excerpt (pushtests(), lib/pushrun.sh). The fixtures are pushtests.test.sh's (pushfix, pushnow, PUSHTURN, STUBPUSH), in helpers/pushtests.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/sigurg.sh"

batchfixture() { # <on|off> <check command>
  pushfix true
  echo good > "$R/lib/cart.js"
  echo : > "$R/lib/core.test.js"
  echo : > "$R/lib/cached.test.js"
  git -C "$R" add lib && git -C "$R" commit -qm combined && tip=$(git -C "$R" rev-parse HEAD) ||
    fail "could not make the combined commit"
  tune --arg cc "$2" '.test.cardSpine = ["lib/core.test.js","lib/cached.test.js"] | .test.checkCommand = $cc'
  loop control rules push=on "pushbatch=$1" pushbatchwhen=5 >/dev/null || fail "could not set pushbatch=$1"
}

# A transient failure held the push and started a main-fix card without a second run on the tip.
t_pushretryalone() {
  pushfix true
  tune '.test.cache = "manifest"'
  cat > "$STUB/one" <<'EOF'
echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"
if [ ! -f "$STUB/first" ]; then
  touch "$STUB/first"
  echo first-failure
  echo "-- FAIL $1" > "$CONVEYOR_TEST_LOG/first-run"
  exit 1
fi
echo second-pass
echo "-- ok $1" > "$CONVEYOR_TEST_LOG/second-run"
EOF
  pushnow
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$l2" ] &&
    [ "$(cat "$STUB/ran")" = "$(printf '%s lib/cart.test.js\n' "$l2" "$l2")" ] &&
    [ ! -e "$ST/mainred.json" ] &&
    jq -es 'map(select(.step == "pushed")) | length == 2 and all(.flaky.files == ["lib/cart.test.js"])' "$ST/cards.jsonl" >/dev/null &&
    jq -e --arg s "push ${l2:0:12}" 'any(.entries[]; .case == "lib/cart.test.js" and .source == $s)' "$ST/flaky.json" >/dev/null &&
    [ "$(grep -E 'first-failure|second-pass' "$T/$CASE/cards/pushtest.log")" = $'first-failure\nsecond-pass' ] &&
    ! compgen -G "$ST/testcache/v1/*" ||
    fail "wrong push, attempts, flaky record or cached retry: $(cat "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
}

# Reusing the pass after a transport failure used to lose the flaky files on the pushed lines.
t_pushretrycached() {
  pushfix true
  cat > "$STUB/one" <<'EOF'
echo "$1" >> "$STUB/ran"
[ "$(wc -l < "$STUB/ran")" -eq 2 ]
EOF
  # Stop after the checks so the next push finds a tested but unpushed commit.
  pushnow 'cd "$R" && pushtests c2 2 "$l2" "$base" && push c2 2'
  [ "$(wc -l < "$STUB/ran")" -eq 2 ] &&
    jq -es 'any(.step == "pushed" and .flaky.files == ["lib/cart.test.js"])' "$ST/cards.jsonl" >/dev/null ||
    fail "cached push repeated the tests or lost the flaky file: $(cat "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
}

# Checking the merge after origin rejects the push must not erase the first tip's flaky file.
t_pushretrymerge() {
  local hand
  pushfix true
  hand=$(git -C "$T/$CASE/origin" commit-tree main^{tree} -p main -m remote) || fail "remote commit"
  cat > "$STUB/one" <<'EOF'
echo "$(git rev-parse HEAD)" >> "$STUB/ran"
[ -e "$STUB/first" ] || { touch "$STUB/first"; exit 1; }
# Advance origin during the retry so git rejects the tested tip.
git -C "$ORIGIN" update-ref refs/heads/main "$HAND"
EOF
  ORIGIN="$T/$CASE/origin" HAND="$hand" pushnow
  [ "$(git -C "$T/$CASE/origin" rev-parse main^2)" = "$hand" ] &&
    [ "$(grep -cx "$l2" "$STUB/ran")" = 2 ] &&
    jq -es 'any(.step == "pushed" and .flaky.files == ["lib/cart.test.js"])' "$ST/cards.jsonl" >/dev/null ||
    fail "merge lost the first flaky file: $(cat "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
}

# A recovered file alongside a persistent failure must not get a fix or hold the batch.
t_pushretrymixed() {
  pushfix true
  tune '.test.cardSpine = ["lib/cart-all.test.js"] | .test.wholeCommands = []'
  loop control rules push=on pushbatch=on >/dev/null || fail "batch rules"
  cat > "$STUB/one" <<'EOF'
echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"
if [ "$1" = lib/cart-all.test.js ]; then
  [ -e "$STUB/first" ] && exit 0
  touch "$STUB/first"
  exit 1
fi
bash "$1"
EOF
  # The Board used to keep the first run's full bar through both retries and the search.
  pushnow 'pushstages; pushbeatcheck; push c2 2'
  [ "$(wc -l < "$STUB/beats")" -eq 2 ] || fail "no heartbeat during retries: $(cat "$T/$CASE/push.out")"
  node -e '
    const assert = require("node:assert/strict");
    global.window = global;
    global.document = {};
    for (const f of ["app-shared.js", "app.js", "parts/units-data.js"]) require(process.argv[1] + "/" + f);
    const records = require("node:fs").readFileSync(0, "utf8").trim().split("\n").map(s => JSON.parse(s));
    const steps = records.filter(r => ["retry", "search"].includes(r.stage)).map(pushing =>
      UNITS.beltRows({cards: [], pushes: [{pushing, unpushed: []}]})[0].batchPush.push);
    const [a, b] = records.filter(r => r.stage === "tests").at(-1).files.failed;
    assert.deepEqual(steps.map(p => [p.tag, p.file, p.bar?.done, p.bar?.chosen]), [
      ["Checking failures", a, 0, 2], ["Checking failures", undefined, 1, 2],
      ["Checking failures", b, 1, 2], ["Checking failures", undefined, undefined, undefined],
      // Only the run itself has a Now file: not the wait before it, nor the time after it.
      ["Finding the cause", null, 0, 1], ["Finding the cause", "lib/cart.test.js", 0, 1],
      ["Finding the cause", null, 1, 1], ["Finding the cause", null, undefined, undefined],
    ]);
    for (const p of steps) assert.equal(Number.isFinite(Date.parse(p.fileStarted)), !!p.file);
    assert.match(steps[3].text, /2 done · 1 passed · 1 failed again/);
    // c1, the oldest landing, added the file, so of the commit before it and c1 only c1 has a run.
    assert.equal(steps[5].text, `Looking for the landing that broke 1 file: run 1 of at most 1, at ${process.argv[2].slice(0, 9)}`);
    assert.match(steps[7].text, /broke 1 file: 1 of 1/);
    assert.deepEqual(steps[7].facts, [["Failed again", "lib/cart.test.js"]]);
  ' "$SRC/../.claude/dashboard" "$l1" < "$STUB/stages" || fail "wrong retry progress: $(cat "$STUB/stages")"
  jq -es 'any(.step == "push" and .failedChecks == ["lib/cart.test.js"])' "$ST/cards.jsonl" >/dev/null &&
    [ "$(grep -cF ' lib/cart-all.test.js' "$STUB/ran")" = 2 ] &&
    jq -e '[.reds[].cases[].file] == ["lib/cart.test.js"]' "$ST/mainred.json" >/dev/null &&
    jq -e '[.entries[].case] == ["lib/cart-all.test.js"]' "$ST/flaky.json" >/dev/null ||
    fail "mixed push misclassified failures: $(cat "$STUB/ran" "$T/$CASE/push.out" "$ST/mainred.json" 2>&1)"
}

# A batch runs the test files its landings changed and the combined checks once: no Spine file and no file that only links
# to a change (owner, 2026-12-28: 593 files ran for 30 landings).
t_batchspine() {
  local tip
  batchfixture on 'echo "$CONVEYOR_CHECKS_BASE $(git rev-parse HEAD) $PWD" >> "$STUB/checked"'
  tune '.test.cache = "manifest"'
  pushnow 'poststart "$base" "$l1" "$l2"
    pushcardpass lib/cached.test.js || exit 1
    echo "$tip" > "$PUSHED.tested"
    push c2 2'
  [ ! -e "$ST/postcheck.base" ] &&
    [ "$(sort "$STUB/ran")" = "$tip lib/cart.test.js" ] &&
    [ "$(cat "$STUB/checked")" = "$base $tip $T/$CASE/cards/pushtest" ] &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] ||
    fail "wrong batch files, worker, base or push: $(cat "$STUB/ran" "$STUB/checked" "$T/$CASE/push.out" 2>&1)"
}

# A combined command failure reached origin without a hold or a fix record for the batch.
t_batchcheckred() {
  local tip
  batchfixture on 'echo incompatible; exit 1'
  pushnow
  [ -e "$T/$CASE/held" ] && [ "$(st 'select(.step == "push" and .result == "fail") | .kind')" = check ] &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$base" ] &&
    jq -e --arg tip "$tip" --arg base "$base" '.reds[] | select(.sha == $tip) | .post |
      .base == $base and .checks == ["test.checkCommand"] and (.output | contains("incompatible")) and
      (.landings | contains("card c1") and contains("card c2"))' "$ST/mainred.json" >/dev/null ||
    fail "batch failure lost its hold or evidence: $(cat "$T/$CASE/push.out" "$ST/mainred.json" 2>&1)"
  # Turning batching off must release this hold even with ordinary push checks still on.
  loop control rules pushbatch=off >/dev/null || fail "could not disable batching"
  pushnow 'checkheld; [ $? = 1 ]' || fail "disabled batch checks still held the commit"
}

# A blocked post fix keeps its retry on the same commit but must not absorb a newer failure.
t_batchpostblocked() {
  local tip c old
  batchfixture on 'exit 1'
  pushnow
  pickbatchfix
  old=$c
  fx_in "record $c 0 blocked fail"
  [ "$RC" = 0 ] || fail "block fix record"
  pushnow
  [ "$(jq -r '.reds[].card' "$ST/mainred.json")" = "$old" ] || fail "same commit lost retry"
  git -C "$R" commit --allow-empty -qm later || fail "advance main"
  pushnow
  pickbatchfix
  [ "$c" != "$old" ] && [ "$(jq -r '.reds[].sha' "$ST/mainred.json")" = "$(git -C "$R" rev-parse HEAD)" ] &&
    [ "$(st 'select(.step == "closed") | .card')" = "$old" ] || fail "stale post fix survived: $(cat "$ST/mainred.json")"
}

# A clean detached checkout made a broken batch look fixed when the command compared HEAD to itself.
t_batchpostbase() {
  local tip c
  # shellcheck disable=SC2016 # expanded by the project command
  batchfixture on 'git diff --quiet "${CONVEYOR_CHECKS_BASE:-HEAD}" HEAD -- lib/core.test.js || { echo broken-range; exit 1; }'
  pushnow
  pickbatchfix
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$c" main || fail "fix worktree"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cd "$R" || exit 2
    ncblock() { echo "$4"; }
    rednochange '"$c"' 0 "$CARDS/'"$c"'" unchanged ""'
  [ "$RC" = 0 ] && grep -q 'Checks after landing still fail:' "$T/$CASE/run.out" && grep -q broken-range "$T/$CASE/run.out" ||
    fail "lost post range: $(cat "$T/$CASE/run.out")"
}

# Push landed and Push anyway used to publish the selected commit without checking it.
t_batchfull() {
  local tip
  batchfixture on 'git rev-parse HEAD > "$STUB/checked"; exit 1'
  git -C "$R" commit --allow-empty -qm later || fail "could not advance main"
  pushnow 'fullpush "$tip" c2 2'
  [ "$(cat "$STUB/checked")" = "$tip" ] && [ ! -e "$STUB/ran" ] &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$base" ] &&
    jq -e --arg tip "$tip" 'any(.reds[]; .sha == $tip and .post.checks == ["test.checkCommand"])' "$ST/mainred.json" >/dev/null ||
    fail "full push skipped checks or checked the wrong commit: $(cat "$T/$CASE/push.out")"
}

# A no-tests pack ran linked files with a guessed command instead of just checking the batch.
t_batchnotests() {
  local tip
  # With no files, the panel still said Preparing while the batch check ran.
  batchfixture on 'git rev-parse HEAD > "$STUB/checked" && cat "$PUSHING" > "$STUB/during"'
  tune '.test.command = "" | .test.cardSpine = []'
  pushnow 'export PUSHING; push c2 2'
  jq -e '.stage == "tests" and .files == null' "$STUB/during" >/dev/null ||
    fail "wrong push stage during batch checks: $(cat "$STUB/during" "$T/$CASE/push.out")"
  [ ! -e "$STUB/ran" ] && [ "$(cat "$STUB/checked")" = "$tip" ] &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] ||
    fail "no-tests batch ran files or missed checks: $(cat "$T/$CASE/push.out")"
}

# Health lost the batch fix and its landing waited for five cards.
t_batchfixowed() {
  local tip
  batchfixture on 'grep -qx fixed lib/cart.js'
  pushnow
  assertfixowed fixed
}

# A stopped command must leave the same commit eligible for retry.
t_batchcheckstop() {
  local tip
  batchfixture on 'exit 127'
  pushnow
  [ ! -e "$T/$CASE/held" ] && [ "$(st 'select(.step == "push" and .result == "fail") | .kind')" = transport ] &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$base" ] ||
    fail "stopped batch command did not leave a retry: $(cat "$T/$CASE/push.out")"
}

# An ordinary push must not repeat the landing checks or add unlinked Spine files.
t_batchoff() {
  local tip
  batchfixture off 'touch "$STUB/checked"; exit 1'
  # A leftover switch used to skip the ordinary push tests when batching was off.
  touch "$ST/push.check.off" || fail "could not leave the old push switch"
  pushnow
  [ ! -e "$STUB/checked" ] && [ "$(cat "$STUB/ran")" = "$tip lib/cart.test.js" ] &&
    [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$tip" ] ||
    fail "ordinary push ran batch checks: $(cat "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
}

# The loop's socket, chosen push and PR pass path leaked into fileeach at c2 and pushfile's rerun at c1.
t_pushfileenv() {
  pushfix true
  tune '.test.wholeCommands = []'
  cat > "$STUB/one" <<'EOF'
echo "$(git rev-parse HEAD) $1 ${CONVEYOR_TEST_N:+side}${CONVEYOR_STDB_SOCK+socket}${push_choice+choice}${PUSHTESTED+prpass}" >> "$STUB/ran"
bash "$1"
EOF
  # Report a free slot even on a one-core host so the push takes the fileeach path.
  pushnow 'slot_used() { echo 0; }
    unset CONVEYOR_TEST_N
    export CONVEYOR_STDB_SOCK="$STUB/loop.sock" CONVEYOR_STDB_DIRECT=1 PUSHTESTED="$PUSHED.prtested"
    '"$PUSHTURN"
  grep -qxF "$l2 lib/cart.test.js side" "$STUB/ran" &&
    grep -qxF "$l1 lib/cart.test.js " "$STUB/ran" ||
    fail "missing or contaminated push test runs: $(cat "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
}

# The push worker used to lose the time from the landing to the push lock.
t_dispatchpush() {
  pushfix false
  pushnow "$PUSHTURN"
  jq -es --slurpfile cards "$ST/cards.jsonl" '
    length == 1 and (.[0] | .action == "push" and .kind == "landed" and .card == "c2"
      and .event == ([$cards[] | select(.step == "landed")] | last | .time | fromdate * 1000000)
      and .event <= .choice and .choice <= .started)' "$ST/dispatch.jsonl" >/dev/null \
    || fail "missing or unordered push for c2: $(cat "$ST/dispatch.jsonl" "$T/$CASE/push.out" 2>&1)"
}

# A finite run reported success when its final owed question failed.
t_runpushedfailed() {
  setup '[]'
  fx_in 'ctl() { echo "{}"; }
    unset CONVEYOR_STDB_DIRECT
    CONVEYOR_STDB_SOCK=$T/$CASE/failed
    stdb_rpc() { return 1; }
    if runpushed; then exit 1; fi'
  [ "$RC" = 0 ] && grep -q "failed to answer owed" "$T/$CASE/run.out" \
    || fail "the finite run did not report a failed push query: $(cat "$T/$CASE/run.out")"
}

# A failed owed question cleared the waiting push, including on a recheck after a fetch.
t_pushowedfailed() {
  setup '[]'
  fx_in 'cd "$R" || exit 1
    nopack="" new="" pusher="" heldn=0
    owed="c1 1 $(git rev-parse HEAD)"
    pushheld waiting || exit 2
    ctl() { echo "{}"; }
    atorigin() { return 1; }
    pushbatch() { return 1; }
    tried=$owed triedat=$SECONDS PUSH_RETRY=600
    recordask() { [ "$available" = yes ] || return 2; echo "2026-11-18T11:00:00Z $tried"; }
    pushfillturn() { available=no; }
    for available in no yes; do
      if pushturn; then exit 3; fi
      [ "$available" = no ] && [ "$(jq -r .held "$PUSHWAIT")" = waiting ] || exit 4
    done'
  [ "$RC" = 0 ] || fail "pushturn lost the hold or accepted a failed owed query (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A failed history read used to leave pushlast without a reason for holding the push.
t_pushreadreason() {
  setup '[]'
  fx_in 'cd "$R"; pushcheck() { return 0; }; pushall() { return 1; }
    packget() { fc=bash; tc=bash; lm=""; }
    pushtests c7 7 missing-commit'
  [ "$RC" = 1 ] && jq -es 'any(.card == "c7" and .step == "push" and .result == "fail" and .kind == "transport"
    and .sha == "missing-commit" and (.reason | contains("git rev-list")))' "$ST/cards.jsonl" >/dev/null \
    || fail "history read failed without a push reason (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a failed run before the push of every test file (pushbatchtests all) held main's commit after the
# owner set pushbatchtests=linked, so the run the owner picked never started until main moved. A third commit (no
# landing) makes lib/cart.js good again, so the linked lib/cart.test.js passes, and adds lib/other.test.js, linked to no
# landing, which fails. With all, the commit is held (the run would fail the same way); with linked, the next turn
# (pushturn(), the batch due at 2 landings) starts the push.
t_pushranallheld() {
  pushfix true
  echo good > "$R/lib/cart.js" && echo 'exit 1' > "$R/lib/other.test.js" && git -C "$R" add -A && git -C "$R" commit -qm other \
    || fail "the third commit could not be made"
  loop control rules push=on pushbatch=on pushbatchwhen=2 pushbatchtests=all > /dev/null || fail "control rules push=on pushbatch=on pushbatchwhen=2 pushbatchtests=all failed"
  pushnow
  [ -e "$T/$CASE/held" ] && [ "$(st 'select(.step == "push") | "\(.kind) \(.check)"')" = "check lib/other.test.js" ] \
    || fail "the failed run of every test file did not record lib/other.test.js and hold main's commit: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  loop control rules pushbatchtests=linked > /dev/null || fail "control rules pushbatchtests=linked failed"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "c2 2" ] && [ "$(cat "$T/$CASE/push.out")" = null ] \
    || fail "with pushbatchtests=linked, the failed run of every file still held the push: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

pushsmallbatch() {
  pushfix true
  loop control rules push=on pushbatch=on pushbatchwhen=5 > /dev/null || fail "batch rule"
}

# A short batch used to stay unpushed even after the last pickable issue left the queue.
t_pushbatchidle() {
  pushsmallbatch
  echo "[$(issue 3 2026-11-19T11:00:00Z P1)]" > "$STUB/issues.json"
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && grep -q pushbatchwhen "$T/$CASE/push.out" || fail "flushed with a ready issue"
  echo '[]' > "$STUB/issues.json"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = "c2 2" ] || fail "idle batch did not flush: $(cat "$T/$CASE/push.out")"
}

# A release waiting for a missing commit could stall below the threshold while another card ran.
t_pushbatchrelease() {
  local run=$T/$CASE/cards/release/run.json
  pushsmallbatch
  fx_in 'record c3 3 picked ok'
  [ "$RC" = 0 ] || fail "could not start c3"
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && grep -q pushbatchwhen "$T/$CASE/push.out" || fail "flushed while c3 ran"
  mkdir -p "${run%/*}" && jq -n --arg s "$l1" '{kind:"release", step:"release-prep", version:"1.1.0",
    state:"failed", ended:"2026-11-18T09:00:00Z", fixes:[{issue:1, state:"landed"}],
    held:{reason:"commit", missing:[$s]}}' > "$run" || fail "release record"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = "c2 2" ] || fail "release did not flush the batch: $(cat "$T/$CASE/push.out")"
}

# An earlier fix card that confirmed a repair without landing left a later failed batch held forever.
t_pushbatchgreenclose() {
  local c tip
  pushsmallbatch
  fx_in "cd \"\$R\" && mainred c2 lib/cart.test.js lib/cart.test.js $l2"
  [ "$RC" = 0 ] || fail "could not report the earlier failure"
  pickbatchfix
  git -C "$R" commit -q --allow-empty -m unrelated || fail "could not advance main"
  failbatch
  loop control rules pushbatchwhen=3 >/dev/null || fail "batch threshold"
  echo good > "$R/lib/cart.js" && git -C "$R" commit -qam repair && tip=$(git -C "$R" rev-parse HEAD) || fail "repair"
  fx_in "append \"\$(line other 3 landed ok '{\"sha\":\"$tip\",\"product\":true}')\""
  [ "$RC" = 0 ] || fail "repair landing"
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && grep -q 'fix card' "$T/$CASE/push.out" || fail "push before confirmation"
  fx_in "cd \"\$R\" && bash lib/cart.test.js && REDRAN=\$(redcases $c) &&
    locked redclosed $c \"\$(line $c 0 closed ok '{\"reason\":\"Not needed: the session made no change.\"}')\" $tip"
  [ "$RC" = 0 ] || fail "close after repair: $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = "other 3" ] || fail "confirmed repair still held: $(cat "$T/$CASE/push.out")"
}

# Bug it catches: the fix card of a failed run before the push (pushtests() files it through mainred(), with no push
# entry) waited for the rule Push after a combined test run (5 landings, 4 landed), and health's pushError.fix and the
# snapshot's were null, so status asked for help without naming it. Picked, health and the snapshot name it; landed,
# the next turn pushes it.
t_pushranfixowed() {
  pushsmallbatch
  failbatch
  assertfixowed good
}

# A second failure without its own entry could hold a repair by another card forever.
t_batchrepeatclose() {
  local c tip
  redbatch
  pickbatchfix
  batchlanding other 3
  pushnow
  [ "$(st 'select(.step == "push" and .kind == "check") | .sha')" = "$l2"$'\n'"$tip" ] &&
    jq -e --arg s "$l2" '[.reds[].sha] == [$s]' "$ST/mainred.json" >/dev/null || fail "second failure did not share the first fix"
  echo good > "$R/lib/cart.js"
  batchlanding repair 4
  expectfixhold
  fx_in "cd \"\$R\" && bash lib/cart.test.js && REDRAN=\$(redcases $c) &&
    locked redclosed $c \"\$(line $c 0 closed ok '{\"reason\":\"Not needed: the session made no change.\"}')\" $tip"
  [ "$RC" = 0 ] || fail "close after repair: $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = 'repair 4' ] || fail "closed earlier fix still held the repair"
}

# Looking only at the last matching entry let landed G hide open F for the same file.
t_batchtwofixes() {
  local c tip
  redbatch
  pickbatchfix
  echo good > "$R/lib/cart.js"
  batchlanding G 0
  jq --arg s "$l1" '.reds += [(.reds[0] | .card = "G" | .sha = $s)]' "$ST/mainred.json" > "$ST/extra" &&
    mv "$ST/extra" "$ST/mainred.json" || fail "second fix entry"
  expectfixhold
  fx_in "record $c 0 closed ok"
  [ "$RC" = 0 ] || fail "close first fix"
  batchlanding next 3
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = 'next 3' ] || fail "closed first fix still held the batch"
}

# A hand repair leaves the last landing unchanged. A shut fix must release it without pushRetry.
t_batchhandshut() {
  local c turn
  redbatch
  echo good > "$R/lib/cart.js" && git -C "$R" commit -qam hand || fail "hand repair"
  expectfixhold
  pickbatchfix
  fx_in "record $c 0 blocked fail"
  [ "$RC" = 0 ] || fail "block fix"
  expectfixhold
  fx_in "record $c 0 closed ok \"\$(jq -cn --arg r \"\$OWNSHUT\" '{reason:\$r}')\""
  [ "$RC" = 0 ] || fail "shut fix"
  turn=${PUSHTURN/tried=\"\" triedat=0/tried=\"c2 2 $l2\" triedat=\$SECONDS}
  pushnow "$STUBPUSH$turn"
  [ "$(cat "$STUB/pushcalls")" = 'c2 2' ] || fail "shut fix still held the hand repair: $(cat "$T/$CASE/push.out")"
}

# The first file on the push line hid a waiting fix for the second failure.
t_batchsecondfile() {
  local tip first
  pushfix true
  echo 'exit 1' > "$R/lib/other.test.js"
  git -C "$R" add lib && git -C "$R" commit -qm other || fail "second file"
  loop control rules push=on pushbatch=on pushbatchwhen=2 pushbatchtests=all >/dev/null || fail "batch rules"
  pushnow
  first=$(st 'select(.step == "push" and .kind == "check") | .check')
  loop health | jq -e '.pushError.failedChecks | length == 2' >/dev/null || fail "health lost the second failed file in Pulse"
  jq -e --arg first "$first" '.reds[0].cases |= map(select(.file != $first)) |
    select(.reds[0].cases | length == 1)' "$ST/mainred.json" > "$ST/remaining" &&
    mv "$ST/remaining" "$ST/mainred.json" || fail "could not leave only the second failure"
  batchlanding other 3
  expectfixhold
}

# Each unrelated landing used to start the failed batch check again while its fix was open.
t_batchopenfix() {
  local c tip n
  batchfixture on 'exit 1'
  loop control rules pushbatchwhen=2 >/dev/null || fail "batch threshold"
  pushnow
  pickbatchfix
  for n in 3 4 5; do
    batchlanding "other$n" "$n"
    expectfixhold
  done
}

assertfixowed() {
  local l3 c other
  pickbatchfix
  [ "$(loop health | jq -r '.pushError.fix.card')" = "$c" ] || fail "health does not name the fix card $c of the failed run: $(loop health | jq -c .pushError)"
  [ "$(loop snapshot --fresh 2>/dev/null | jq -r '.health.pushError.fix.card')" = "$c" ] || fail "the snapshot does not name the fix card $c of the failed run"
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && [ "$(cat "$T/$CASE/push.out")" = 'the rule Push after a combined test run holds the push until its run is due (pushbatchwhen)' ] \
    || fail "before the fix card landed, the turn did not hold the push for the rule: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
  # An unrelated landing at the threshold used to retry the same red batch.
  git -C "$R" commit -qm unrelated --allow-empty && other=$(git -C "$R" rev-parse HEAD) || fail "unrelated commit"
  fx_in "append \"\$(line other 3 landed ok '{\"sha\":\"$other\",\"product\":true}')\""
  [ "$RC" = 0 ] || fail "unrelated landing"
  loop control rules pushbatchwhen=3 >/dev/null || fail "lower threshold"
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && grep -q 'fix card' "$T/$CASE/push.out" || fail "red batch retried: $(cat "$T/$CASE/push.out")"
  loop control rules pushbatchwhen=5 >/dev/null || fail "restore threshold"
  echo "$1" > "$R/lib/cart.js" && git -C "$R" commit -qam fix && l3=$(git -C "$R" rev-parse HEAD) || fail "the fix could not be committed"
  fx_in "append \"\$(line $c 0 landed ok '{\"sha\":\"$l3\",\"product\":true}')\""; [ "$RC" = 0 ] || fail "the fix card's landed line could not be written: $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "$c 0" ] && [ "$(cat "$T/$CASE/push.out")" = null ] \
    || fail "the landed fix card $c of the failed run before the push was not pushed at the next turn: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Bug it catches: a push the rule Push when a card lands refused as it started (turned off after the loop read it:
# pushrules()) was taken as a failed try, so once the rule was on again the same landing waited for the pack's
# pushRetry time, though no push had gone. The Board's save is made where it can come between the loop's read of the
# rule (owed()) and the push's own: in a stand-in of holdtake(), which push() calls first, as no other point holds a
# started push there. The next check, with the rule on again, starts the push.
t_pushruleoffretry() {
  pushfix true
  loop control rules push=on > /dev/null || fail "control rules push=on failed"
  # shellcheck disable=SC2016 # run by pushnow in the loop's shell
  pushnow 'nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600
    eval "orig_$(declare -f holdtake)"
    holdtake() { bash "$SRC/conveyor.sh" control rules push=off > /dev/null; orig_holdtake; }
    pushturn > /dev/null 2>&1; [ -z "$pusher" ] || wait "$pusher"; pushended
    echo "why: $(jq -r .why "$PUSHLAST")"
    bash "$SRC/conveyor.sh" control rules push=on > /dev/null
    '"$STUBPUSH"'pushturn; [ -z "$pusher" ] || wait "$pusher"; jq -r .held "$PUSHWAIT"' # wait: the stub push runs in the background and writes pushcalls, read below
  [ "$(head -n 1 "$T/$CASE/push.out")" = "why: the rule Push when a card lands was turned off after the loop read it" ] \
    || fail "the push did not stop for the rule turned off as it started: $(cat "$T/$CASE/push.out")"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "c2 2" ] && [ "$(tail -n 1 "$T/$CASE/push.out")" = null ] \
    || fail "with the rule on again, the worker did not start the push at once: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Bugs it catches: the run that looks for the landing that broke lib/cart.test.js (pushfile() in <worktree>.at) went
# with no fresh flag, so the test command traced the file's inputs into a log that nothing keeps. And the file ran at
# each landing before c0, the commit before the oldest landing c1. Here it fails at each commit and is there from c0
# (pushfix's <early>), so one run, at c0 with CONVEYOR_TEST_NOTRACE=1, says that no landing of the push broke it.
t_pushsearchnotrace() {
  pushfix true 1
  # stub: the stand-in test runner fails lib/cart.test.js at every commit and logs the trace flag of each run.
  # shellcheck disable=SC2016 # expanded by the stand-in runner
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1 ${CONVEYOR_TEST_NOTRACE:-}" >> "$STUB/ran"; [ "$1" != lib/cart.test.js ] && bash "$1"' > "$STUB/one"
  local c0
  c0=$(git -C "$R" rev-parse HEAD~2) || fail "c0, the commit before the landings, could not be read"
  # The file is older than the landings, as one that failed in the last push can be.
  pushnow 'pushchanged() { echo lib/cart.test.js; }; push c2 2'
  [ "$(tail -n +3 "$STUB/ran")" = "$c0 lib/cart.test.js 1" ] \
    || fail "after its two runs on c2 the file did not run once, untraced, at c0 ($c0): $(cat "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
  [[ $(st 'select(.step == "push") | .reason') == *"it failed before the landings since the last push too"* ]] \
    || fail "the push line does not say that the file failed before: $(st 'select(.step == "push")')"
}

# Bug it catches: the run before a push (pushtests(), lib/pushrun.sh) that failed a test file wrote its push record
# with no excerpt, so the Foreman's push blocked wake and `foreman status` had none of the file's output to show, as
# they have for a failed pre-push hook (hookexcerpt()). lib/cart.test.js fails on main, printing why: the record's
# excerpt is that output under the file's `== ` line.
t_pushtestsexcerpt() {
  pushfix true
  # shellcheck disable=SC2016 # expanded by the stand-in runner
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; bash "$1" || { echo "cart.js does not hold good"; exit 1; }' > "$STUB/one"
  pushnow
  # A repeat failure must still stop the push and identify c2 after exactly two tries there.
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$base" ] &&
    [ "$(cat "$STUB/ran")" = "$(printf '%s lib/cart.test.js\n' "$l2" "$l2" "$l1")" ] &&
    jq -e --arg s "$l2" 'any(.reds[].cases[]; .landing.sha == $s and .landing.card == "c2")' "$ST/mainred.json" >/dev/null ||
    fail "wrong retry count or breaking landing: $(cat "$STUB/ran" "$ST/mainred.json" "$T/$CASE/push.out" 2>&1)"
  [ "$(jq -r 'select(.step == "push" and .result == "fail" and .kind == "check") | .excerpt' "$ST/cards.jsonl" 2>/dev/null)" \
    = "$(printf '%s\n' '== lib/cart.test.js' 'cart.js does not hold good')" ] \
    || fail "the push record of the failed run before the push has no excerpt of lib/cart.test.js's output: $(grep '"step":"push"' "$ST/cards.jsonl") $(cat "$T/$CASE/push.out")"
}

# Bug it catches (#3912): in bash 5.3, a caught signal (the loop's URG trap) arriving during setup of a bare pipeline
# can leave the loop waiting on a writer with a full pipe before the reader starts. The push checks must finish
# with > 64 KiB of card records and still count wakes.
t_pushcheckheldsigurg() {
  local pad i rc n
  pushfix false
  printf -v pad '%0300d' 0
  # Add valid picked lines so the records exceed the 64 KiB Linux pipe buffer.
  for i in $(seq 1 650); do
    printf '{"card":"pad-%d","issue":%d,"step":"picked","time":"2026-11-18T09:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","repo":"r","title":"%s"}\n' "$i" "$((1000 + i))" "$pad"
  done >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded inside pushnow's loop shell
  pushnow "$STUBPUSH$(sigurg_wrap 'nopack=""; new=""; pusher=""; tried=""; triedat=0; PUSH_RETRY=600
stdbkeeps
for _ in $(seq 1 40); do
  pusher=""; tried=""; triedat=0
  pushturn
  while [ -n "$pusher" ] && kill -0 "$pusher" 2>/dev/null; do wait "$pusher" 2>/dev/null || :; done
done')"
  rc=$?
  [ "$rc" = 0 ] || fail "pushturn deadlocked or failed under SIGURG with > 64 KiB cards (exit $rc): $(tail -n 20 "$T/$CASE/push.out")"
  n=$(sed -n 's/^nudged=//p' "$T/$CASE/push.out")
  [[ $n =~ ^[1-9][0-9]*$ ]] || fail "the loop's URG trap did not record any wakes during pushturn: $(cat "$T/$CASE/push.out")"
  [ -s "$STUB/pushcalls" ] || fail "pushturn did not start the owed push: $(cat "$T/$CASE/push.out")"
}
