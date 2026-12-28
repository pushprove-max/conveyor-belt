#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#2992): test.cardSpine, the Card Spine. With it set, a card's Test step lists the Spine, the card's own
# test files and the file of a case that failed in its last run, and no file the map, the links, the last passes or
# test.changed give (cardlist.sh listcmd(), spinelist(); testlist.sh runfiles()). The run before the review and
# release-prep's draft list (reltests()) are not changed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ownfiles.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"

# Exercise cardtest with the real check command, file selection, reruns and zero-test decision.
batchcard() { # <push> <pushbatch> <change> <before> <after> [spine]
  setup '[]'
  linkset '{"a.js":["a.test.sh"]}'
  # shellcheck disable=SC2016 # expanded by the project commands
  tune --argjson spine "${6-[\"s.test.sh\"]}" '.test.cardSpine = $spine |
    .test.checkCommand = "echo check-$CONVEYOR_CHECKS_BASE >> \"$STUB/ran\"; test ! -f broken" |
    .test.fileCommand = "echo $CONVEYOR_TEST_FILE >> \"$STUB/ran\"; bash \"$CONVEYOR_TEST_FILE\""'
  loop control rules "push=$1" "pushbatch=$2" >/dev/null || fail "batch rules"
  fx_wt "$3" s.test.sh : a.js old "${BATCHMAIN[@]}"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cd "$R" || exit 2
    lockfn=$(declare -f locked)
    '"$PREREVIEW"'
    eval "$lockfn"
    away="" tmain="" voids=0 res=GO go=end
    contractgate() { :; }; pushgate() { :; }; mainredhold() { return 9; }
    began() { :; }; stepwait() { :; }; slowtests() { :; }; testskip() { return 1; }
    echo "{}" > "$wt.ready"
    '"$4"'
    cardtest
    [ -z "$go" ] && [ "$rc" = 0 ] && [ ! -e "$wt.zerotests" ] || exit 3
    '"$5"
  [ "$RC" = 0 ] || fail "batch card exit $RC: $(cat "$T/$CASE/run.out" "$FXWT.test" "$T/$CASE/order" 2>&1)"
}

# A pre-review pass must survive the Test step, but a fix to the test must run again without the Spine.
t_batchcardown() {
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo : > o.test.sh' 'tests "$wt" "" pretest || exit 4
    ask=$(declare -f slot_ask)
    slot_ask() { touch "$STUB/asked"; }' '
    [ ! -e "$STUB/asked" ] && [ "$(cat "$STUB/ran")" = o.test.sh ] || exit 5
    eval "$ask"
    echo true >> "$wt/o.test.sh" && git -C "$wt" add -A || exit 6
    cardtest
    [ "$rc" = 0 ] && [ -z "$go" ] && [ "$(paste -sd, "$STUB/ran")" = o.test.sh,o.test.sh ]'
}

# A linked code change must neither bounce nor run its linked file. Unmoved main still needs a parse gate.
t_batchcardlinked() {
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo "if (" > a.js' '' '
    [ -z "$TEST_NONE" ] && [ ! -e "$STUB/ran" ] || exit 4
    failure=$(locked land "$c" "$n" "$wt" "broken (#7)" "{}"); [ $? = 3 ] || exit 5
    echo "$failure"
    parsecheck=1
    mergeparse "$failure" 1
    mergeparse "$failure" 1' '[]'
  grep -q 'a.js: .*failed' "$T/$CASE/run.out" && grep -q '^session: .*do not parse' "$T/$CASE/order" &&
    grep -q '^block: .*still does not parse' "$T/$CASE/order" && ! grep -qi merge "$T/$CASE/order" ||
    fail "missing parse failure or blamed a nonexistent merge: $(cat "$T/$CASE/run.out" "$T/$CASE/order")"
}

# A rule change before a second Test step must invalidate the saved own-only pass.
t_batchcardretest() {
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo fixed > a.js' '' '
    [ ! -e "$STUB/ran" ] || exit 4
    bash "$HERE/conveyor.sh" control rules pushbatch=off || exit 5
    cardtest
    [ "$rc" = 0 ] && [ -z "$go" ] && [ "$(paste -sd, "$STUB/ran")" = check-,s.test.sh ]'
}

# Turning batching off after landing must not let a broken change reach origin, even with push.check off.
t_batchcardowed() {
  local origin=$T/$CASE/origin before
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'touch broken' '' '
    [ ! -e "$STUB/ran" ] && locked land "$c" "$n" "$wt" "broken (#7)" "{}"'
  before=$(git -C "$origin" rev-parse main) || fail "read origin"
  loop control rules pushbatch=off >/dev/null || fail "disable batching"
  fx_in 'cd "$R" && ! push c7 7 && checkheld'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/ran")" = "check-$before" ] &&
    [ "$(git -C "$origin" rev-parse main)" = "$before" ] ||
    fail "deferred checks lost on rule change: $(cat "$T/$CASE/run.out" "$STUB/ran" 2>&1)"
}

batchdocs() { # <pushbatch during rebuild>
  local BATCHMAIN=(note.md old)
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo : > o.test.sh && echo card > note.md' '' '
    [ "$(cat "$STUB/ran")" = o.test.sh ] || exit 4
    echo main > note.md && git commit -qam main || exit 5
    t=$(locked land "$c" "$n" "$wt" "docs (#7)" "{}") && exit 6
    [[ $t == "rebase onto main conflicts: "*note.md* ]] || { echo "$t"; exit 7; }
    deferred="" rebased="" ported="" last=""
    caphold() { :; }; checked() { :; }
    session() {
      bash "$HERE/conveyor.sh" control rules pushbatch='"$1"' >/dev/null &&
        echo : > "$1/o.test.sh" && echo resolved > "$1/note.md" && echo "{}"
    }
    landconflict
    [ "$go" = next ] && [ -n "$docpass" ] && [ ! -e "$wt.whole" ] || exit 8
    readyput "$wt" "{issue, msg, extra}" || exit 9
    claimflag() { return 2; }; cardlanding
    jq -e ".tested and .batchChecks" "$wt.ready" || exit 10
    cardtest
    [ -z "$go" ] && [ "$rc" = 0 ] && locked land "$c" "$n" "$wt" "docs (#7)" "{}"'
}

# A Markdown rebuild promoted an own-only pass and skipped the Spine when batching went off.
t_batchdocsoff() {
  batchdocs off
  grep -qx check- "$STUB/ran" && grep -qx s.test.sh "$STUB/ran" ||
    fail "missing checks before push: $(cat "$STUB/ran")"
  fx_in 'cd "$R" && push c7 7'
  [ "$RC" = 0 ] && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$(git -C "$R" rev-parse HEAD)" ] ||
    fail "checked rebuild did not push: $(cat "$T/$CASE/run.out")"
}

# Reusing a Markdown pass must leave the deferred checks on the landing.
t_batchdocson() {
  batchdocs on
  [ "$(cat "$STUB/ran")" = o.test.sh ] && [ "$(st 'select(.step == "landed") | .batchChecks')" = true ] ||
    fail "rebuild reran tests or lost batchChecks on landing"
}

# A push held for deferred checks blamed a rule the owner had turned off.
t_batchowedreason() {
  local reason
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo fixed > a.js' '' 'locked land "$c" "$n" "$wt" "fixed (#7)" "{}"'
  loop control rules pushbatch=off >/dev/null || fail "disable batching"
  tune 'del(.test.fileCommand) | .test.list = "runner"'
  fx_in 'cd "$R" && ! push c7 7'
  reason=$(st 'select(.step == "push" and .result == "fail") | .reason')
  [ "$RC" = 0 ] && [[ $reason == *"project checks"* && $reason != *"Push after a combined test run"* ]] ||
    fail "wrong hold for owed checks: $reason $(cat "$T/$CASE/run.out")"
}

# An unrelated red record must not force a follow-up to run the Spine or lose its linked failure at push.
t_batchfollowup() {
  local BATCHMAIN=(a.test.sh 'grep -qx old a.js') tip
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo broken > a.js' 'n=0
    echo "{\"reds\":[]}" > "$MAINRED"' '
    [ ! -e "$STUB/ran" ] && locked land "$c" "$n" "$wt" "follow-up" "{}"'
  tip=$(git -C "$R" rev-parse HEAD) || fail "read follow-up landing"
  fx_in 'cd "$R" && ! push c7 0'
  [ "$RC" = 0 ] && grep -qx a.test.sh "$STUB/ran" &&
    st 'select(.step == "push" and .result == "fail") | .reason' |
      grep -Fq "a.test.sh (broken by the landing ${tip:0:12} of c7" ||
    fail "push missed the follow-up landing: $(cat "$T/$CASE/run.out" "$STUB/ran" 2>&1)"
}

# A release fix with no issue must prove the repair before it lands.
t_batchreleasefix() {
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo fixed > a.js' 'n=0
    issue="{\"body\":\"Release fix: 1.2.3\"}"' ':'
  [ "$(paste -sd, "$STUB/ran")" = check-,s.test.sh ] || fail "release fix deferred its tests"
}

# A main-red fix must check the whole failed range and run the Spine even with both rules on.
t_batchcardred() {
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo fixed > a.js' 'n=0
    base=$(git rev-parse HEAD~1)
    jq -cn --arg b "$base" --arg c "$c" "{reds:[{card:\$c, cases:[], post:{base:\$b}}]}" > "$MAINRED"' '
    [ "$(paste -sd, "$STUB/ran")" = "check-$base,s.test.sh" ]'
}

# A Foreman repair must run its full Test step even when another card owns the red entry.
t_batchforemanrepair() {
  # shellcheck disable=SC2016 # expanded by fx_in
  batchcard on on 'echo fixed > a.js' 'n=0
    mkdir -p "$TESTACTS" &&
    jq -cn "{reds:[{card:\"cfix\", cases:[{case:\"a.test.sh: one\"}]}]}" > "$MAINRED" &&
    jq -cn --arg c "$c" "{cards:[{card:\$c, file:\"a.test.sh\", title:\"Fix a.test.sh on main\", foreman:true}]}" > "$TACARDS" || exit 4' ':'
  [ "$(paste -sd, "$STUB/ran")" = check-,s.test.sh ] || fail "Foreman repair deferred its tests"
}

# Either rule alone must leave the per-card check and Spine in place.
t_batchcardoff() {
  batchcard on off 'echo fixed > a.js' '' ':'
  [ "$(paste -sd, "$STUB/ran")" = check-,s.test.sh ] || fail "batch off lost per-card checks"
}
# A follow-up must keep its checks and Spine when batching is off.
t_batchfollowoff() {
  batchcard on off 'echo fixed > a.js' 'n=0' ':'
  [ "$(paste -sd, "$STUB/ran")" = check-,s.test.sh ] || fail "follow-up deferred with batching off"
}
t_batchcardlandonly() {
  batchcard off on 'echo fixed > a.js' '' ':'
  [ "$(paste -sd, "$STUB/ran")" = check-,s.test.sh ] || fail "push off lost per-card checks"
}

# Main holds the fixture's a.txt, linked to a.test.sh, and two Spine files, s1.test.sh and s2.test.sh; the pack sets
# test.cardSpine to <spine json> when given. Card c7's change edits a.txt and adds its own test, o.test.sh.
spinefx() { # [spine json]
  setup '[]'
  [ -z "${1:-}" ] || tune --argjson s "$1" '.test.cardSpine = $s'
  fx_wt 'echo two >> a.txt && echo o > o.test.sh' s1.test.sh s1 s2.test.sh s2
}
# listcmd() of c7 with <env> set (eval), its list in $T/$CASE/files, its reasons in $T/$CASE/reasons, its exit in $RC.
spinelistrun() { # [env assignments]
  fx_in "$1 listcmd \"$FXWT\"; rc=\$?; printf '%s\n' \"\$TEST_FILES\" > \"$T/$CASE/files\"
    jq -c '.reasons // {}' \"$FXWT.testlist\" > \"$T/$CASE/reasons\" 2>/dev/null; exit \$rc"
}

# A main-only failure left the second Spine file unrun and parked the GO card.
t_spinemainretry() {
  spinefx '["s1.test.sh","s2.test.sh"]'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 3
    wt=$FXWT c=c7 n=7 br="" res=GO go=end rc=1 own="" sec=1 tmain="" repaired=""
    # A stopped case inside the failed file leaves no notRun entry to trigger a retry.
    listcmd "$wt" && [ -z "$TEST_FAST" ] || exit 4
    res=""
    listcmd "$wt" && [ "$TEST_FAST" = fast ] || exit 8
    res=GO
    depsblame() { :; }; voidrun() { return 1; }; record() { :; }; failline() { echo "{}"; }; testrulespass() { :; }
    testfails() { echo "{\"notRun\":[\"s2.test.sh\"]}"; }
    verdicts() { echo "{\"verdicts\":[{\"case\":\"s1.test.sh: one\",\"verdict\":\"main\"}]}"; }
    mainwaited() { exit 5; }
    # Changed tests before review stalled too, even though a complete run could go to review.
    for tbefore in "" review; do
      go=end nofast=""
      cardfailed; [ "$go" = again ] || exit 6
      listcmd "$wt" && [ -z "$TEST_FAST" ] && grep -qx s2.test.sh <<<"$TEST_FILES" || exit 7
    done
    nofast="" res="" tbefore=""
    jq -cn --arg s "$(git rev-parse HEAD)" "{reds:[{sha:\$s,cases:[{case:\"s1.test.sh: one\"}]}]}" > "$MAINRED"
    listcmd "$wt" && [ -z "$TEST_FAST" ]'
  [ "$RC" = 0 ] || fail "main failure stalled or left failfast on ($RC): $(tail "$T/$CASE/run.out")"
}

# Bug it catches: with a Spine set, the link of a.txt still added a.test.sh (a Release-Tier file), or the Spine files
# were not listed, or listed twice; each Spine file says why it is on the list.
t_cardspinelist() {
  spinefx '["s1.test.sh", "s2.test.sh", "s1.test.sh"]'
  spinelistrun 'FAILSLEFT=1'
  [ "$RC" = 0 ] || fail "the list with a Spine was not made: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/files")" = $'o.test.sh\ns1.test.sh\ns2.test.sh' ] || fail "the list is not the own file and the Spine, each once: $(cat "$T/$CASE/files")"
  [ "$(cat "$T/$CASE/reasons")" = '{"o.test.sh":"own","s1.test.sh":"spine","s2.test.sh":"spine"}' ] || fail "the reasons do not name the Spine: $(cat "$T/$CASE/reasons")"
}
# An unrelated card used to run four release replays on every Test step.
t_cardspinereplays() {
  local spine
  setup '[]'
  tune --slurpfile pack "$SRC/../.conveyor/project.json" '.test.cardSpine = $pack[0].test.cardSpine'
  mapfile -t spine < <(jq -r '.test.cardSpine[]' "$R/.conveyor/project.json")
  ownfiles "${spine[@]}"
  git -C "$R" add -f -- "${spine[@]}" || fail "could not stage the project's Spine"
  fx_wt 'echo o > o.test.sh'
  spinelistrun 'FAILSLEFT=1'
  [ "$RC" = 0 ] && jq -e '."o.test.sh" == "own" and any(.[]; . == "spine")' "$T/$CASE/reasons" >/dev/null \
    || fail "card did not list its own test and the Spine: $(cat "$T/$CASE/run.out")"
  if grep -Ex 'conveyor/tests/(lint|releaseprivate|slicesrelbody|splitrevive)\.test\.sh' "$T/$CASE/files"; then
    fail "the Spine added release replays to an unrelated card: $(cat "$T/$CASE/files")"
  fi
}
# Bug it catches: with no Spine the list changed. The link of a.txt adds a.test.sh, as before; this also shows the
# fixture's link would add it, so the case above proves the Spine kept it off.
t_cardspineunset() {
  spinefx
  spinelistrun 'FAILSLEFT=1'
  [ "$RC" = 0 ] && grep -qx a.test.sh "$T/$CASE/files" && ! grep -q '^s' "$T/$CASE/files" \
    || fail "with no Spine the linked a.test.sh was not listed, or a Spine file was: $(cat "$T/$CASE/files" "$T/$CASE/run.out")"
}
# Without a Spine the cap lost the bare failure left by an empty case filter.
t_nospinewhole() {
  setup '[]'
  fx_wt 'echo two >> b.txt' b.test.sh b c.test.sh c d.test.sh d e.test.sh e x.test.sh x
  printf 'fail\tx.test.sh\n' > "$FXWT.rerun"
  spinelistrun 'testsel() { printf "%s\n" "{}" {a,b,c,d,e,x}.test.sh; }; FAILSLEFT=1'
  [ "$RC" = 0 ] && grep -qxF x.test.sh "$T/$CASE/files" && jq -e '.["x.test.sh"] == "rerun"' "$T/$CASE/reasons" >/dev/null \
    || fail "cap lost the whole-file retry: $(cat "$T/$CASE/files" "$T/$CASE/reasons" "$T/$CASE/run.out")"
}

# Bug it catches: with a Spine, a file of a case that failed in the last run (s2.test.sh) was listed only when the
# change's map and links select it (testsel() narrow), and a file that failed with no case named (s3.test.sh) not at
# all; the Spine's list promises each file of the last run's failures (docs/configuration.md, The Card Spine).
t_cardspinefailsleft() {
  setup '[]'; tune '.test.cardSpine = ["s1.test.sh"]'
  fx_wt 'echo two >> a.txt && echo o > o.test.sh' s1.test.sh s1 s2.test.sh s2 s3.test.sh s3
  printf 'fail\ts2.test.sh\tone\nfail\ts3.test.sh\n' > "$FXWT.rerun"
  spinelistrun 'FAILSLEFT=1'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = $'o.test.sh\ns1.test.sh\ns2.test.sh\ns3.test.sh' ] \
    && [ "$(jq -c '{s2: .["s2.test.sh"], s3: .["s3.test.sh"]}' "$T/$CASE/reasons")" = '{"s2":"rerun:one","s3":"rerun"}' ] \
    || fail "the Spine's list left out a file that failed in the last run: $(cat "$T/$CASE/files" "$T/$CASE/reasons" "$T/$CASE/run.out")"
}
# Self-heals entry h2a9756c934cc. Bug it catches: rerunlist() wrote a `fail` row only for each failed case, so a file
# that failed naming no case (s3.test.sh) had none in the run's list, and with a Spine that does not hold it the next
# run's list (failsleft()) left it out. Here the list is made by rerunlist() itself from the run's failures.
t_cardspinefailnocase() {
  setup '[]'; tune '.test.cardSpine = ["s1.test.sh"]'
  fx_wt 'echo two >> a.txt && echo o > o.test.sh' s1.test.sh s1 s3.test.sh s3
  echo '{"files":[{"file":"s3.test.sh","cases":[]}]}' > "$T/$CASE/fails"
  fx_in "rerunlist \"\$FXWT\" ch \"\$(cat '$T/$CASE/fails')\" head tree"
  spinelistrun 'FAILSLEFT=1'
  [ "$RC" = 0 ] && grep -qx s3.test.sh "$T/$CASE/files" && [ "$(jq -r '.["s3.test.sh"]' "$T/$CASE/reasons")" = rerun ] \
    || fail "a file that failed naming no case was not listed again with a Spine: $(cat "$T/$CASE/files" "$T/$CASE/reasons" "$FXWT.rerun" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: an empty Spine ([]) was read as a Spine, so the links stopped adding their files.
t_cardspineempty() {
  spinefx '[]'
  spinelistrun 'FAILSLEFT=1'
  [ "$RC" = 0 ] && grep -qx a.test.sh "$T/$CASE/files" || fail "with an empty Spine the linked a.test.sh was not listed: $(cat "$T/$CASE/files" "$T/$CASE/run.out")"
}
# A rename used to look like a typo in main's list, with no way to fix the card.
t_cardspinerename() {
  spinefx '["s1.test.sh", "s2.test.sh"]'
  git -C "$FXWT" mv s2.test.sh renamed.test.sh || fail "could not rename the Spine file"
  spinelistrun ''
  [ "$RC" != 0 ] && grep -qF "names s2.test.sh, and the card removed it from that path. Put the file back at s2.test.sh" "$FXWT.stop" \
    || fail "the Test step did not say where to restore the renamed Spine file: $(cat "$FXWT.stop" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a Spine entry that is missing, not tracked or no test file was skipped in silence, so the card ran
# without it. Each stops the list, and the reason names the path.
t_cardspinebad() {
  local e
  spinefx
  echo u > "$FXWT/u.test.sh" # in the folder, not in the index
  for e in 'gone.test.sh|not a file the repository tracks' 'u.test.sh|not a file the repository tracks' "a.txt|not a test file by the pack's test patterns"; do
    tune --arg f "${e%%|*}" '.test.cardSpine = ["s1.test.sh", $f]'
    spinelistrun ''
    [ "$RC" != 0 ] && grep -qF "test.cardSpine in .conveyor/project.json names ${e%%|*}, and it is ${e#*|}" "$FXWT.stop" \
      || fail "a Spine with ${e%%|*} did not stop the list with a reason that names it: $(cat "$FXWT.stop" "$T/$CASE/run.out" 2>&1)"
    rm -f "$FXWT.stop"
  done
}
# Bug it catches: the run before the first review (OWNONLY) ran the Spine; it runs the card's own files alone.
t_cardspinepretest() {
  spinefx '["s1.test.sh"]'
  spinelistrun 'OWNONLY=1'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = o.test.sh ] || fail "the run before the review did not list the own file alone: $(cat "$T/$CASE/files" "$T/$CASE/run.out")"
}
# Bug it catches: a change to the runner's library tests/lib.sh (no case of its own) counted it as one of the card's
# own test files, so the zero-case check (nocases()) failed the card's run. tests/lib.test.sh, named as a test, stays one.
t_cardspinelibhelper() {
  setup '[]'
  fx_wt 'mkdir -p tests && echo l > tests/lib.sh && echo t > tests/lib.test.sh && echo o > o.test.sh' m.txt m
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/files\""
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = $'o.test.sh\ntests/lib.test.sh' ] \
    || fail "owntests of a change adding tests/lib.sh, tests/lib.test.sh and o.test.sh did not list the two test files alone: $(cat "$T/$CASE/files" "$T/$CASE/run.out")"
}
# Issue 3060. Bug it catches: a stand-in CLI in tests/stubs/ (no case of its own, as a mock) was one of the card's own
# test files (SHAREDJQ named no stubs/ folder), so its Test step ran it, the one-file runner could not, and main was
# marked red.
t_cardspinestub() {
  setup '[]'
  # The links give the stub a.test.sh, so the list of a card with no own test file (testsel(), not listown()) holds
  # it: an empty list from a failed listcmd cannot pass.
  linkset '{"tests/stubs/claude": ["a.test.sh"]}'
  fx_wt 'mkdir -p tests/stubs && echo s > tests/stubs/claude' m.txt m
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/own\""
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/own" ] || fail "owntests listed the stub tests/stubs/claude: $(cat "$T/$CASE/own" "$T/$CASE/run.out")"
  spinelistrun ''
  [ "$RC" = 0 ] && grep -qxF a.test.sh "$T/$CASE/files" && ! grep -qxF tests/stubs/claude "$T/$CASE/files" \
    && [ "$(jq -r .by "$FXWT.testlist")" != own ] \
    || fail "the Test step's list of a stub-only change ran the stub tests/stubs/claude, or was made as own: $(cat "$T/$CASE/files" "$FXWT.testlist" "$T/$CASE/run.out" 2>&1)"
}
# Issue 3060. Bug it catches: taking stubs/ for a helper folder took tests/stubs.test.sh, a test named so, off the list.
t_cardspinestubname() {
  setup '[]'
  fx_wt 'mkdir -p tests && echo t > tests/stubs.test.sh' m.txt m
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/files\""
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = tests/stubs.test.sh ] \
    || fail "owntests did not list the test file tests/stubs.test.sh: $(cat "$T/$CASE/files" "$T/$CASE/run.out")"
}
# Issue 3084. Bug it catches: a stand-in in a test folder whose name holds `stub` (tests/usage-stub, no case of its
# own, as usage-mock) was one of the card's own test files (SHAREDJQ's name words did not take stub), so its Test
# step ran it, the one-file runner could not, and main was marked red.
t_cardspinestubfile() {
  setup '[]'
  # The links give the stub a.test.sh, so the list of a card with no own test file (testsel(), not listown()) holds
  # it: an empty list from a failed listcmd cannot pass.
  linkset '{"tests/usage-stub": ["a.test.sh"]}'
  fx_wt 'mkdir -p tests && echo s > tests/usage-stub' m.txt m
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/own\""
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/own" ] || fail "owntests listed the stub tests/usage-stub: $(cat "$T/$CASE/own" "$T/$CASE/run.out")"
  spinelistrun ''
  [ "$RC" = 0 ] && grep -qxF a.test.sh "$T/$CASE/files" && ! grep -qxF tests/usage-stub "$T/$CASE/files" \
    && [ "$(jq -r .by "$FXWT.testlist")" != own ] \
    || fail "the Test step's list of a stub-only change ran the stub tests/usage-stub, or was made as own: $(cat "$T/$CASE/files" "$FXWT.testlist" "$T/$CASE/run.out" 2>&1)"
}
# Issue 3084. Bug it catches: the Board's usage stub, .claude/scripts/__tests__/usage-stub/sitecustomize.py (a stand-in
# in a folder named usage-stub, no case of its own), was one of the card's own test files: SHAREDJQ split the file name
# alone into words, so the folder's `stub` did not make it shared, and its Test step ran it, as in t_cardspinestubfile.
t_cardspinestubfolder() {
  setup '[]'
  # The links give the stub a.test.sh, so the list of a card with no own test file (testsel(), not listown()) holds
  # it: an empty list from a failed listcmd cannot pass.
  linkset '{".claude/scripts/__tests__/usage-stub/sitecustomize.py": ["a.test.sh"]}'
  fx_wt 'mkdir -p .claude/scripts/__tests__/usage-stub && echo s > .claude/scripts/__tests__/usage-stub/sitecustomize.py' m.txt m
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/own\""
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/own" ] || fail "owntests listed the Board's usage stub .claude/scripts/__tests__/usage-stub/sitecustomize.py: $(cat "$T/$CASE/own" "$T/$CASE/run.out")"
  spinelistrun ''
  [ "$RC" = 0 ] && grep -qxF a.test.sh "$T/$CASE/files" && ! grep -qxF .claude/scripts/__tests__/usage-stub/sitecustomize.py "$T/$CASE/files" \
    && [ "$(jq -r .by "$FXWT.testlist")" != own ] \
    || fail "the Test step's list of a usage-stub-only change ran .claude/scripts/__tests__/usage-stub/sitecustomize.py, or was made as own: $(cat "$T/$CASE/files" "$FXWT.testlist" "$T/$CASE/run.out" 2>&1)"
}
# Issue 3084. Bug it catches: taking the name words stub and stubs for a shared helper took files named as tests
# (tests/stub.test.sh, tests/stubs_spec.js) off the list; a word that only holds the letters (tests/stubborn.sh) is
# still a test, since the split is at ., _ and - and the match is on the whole word. (tests/w/stubborn.sh is in a
# folder with no file named as a test: beside tests/stub.test.sh it would be a helper module, nothelpers().)
t_cardspinestubwords() {
  setup '[]'
  fx_wt 'mkdir -p tests/w && echo t > tests/stub.test.sh && echo s > tests/stubs_spec.js && echo w > tests/w/stubborn.sh' m.txt m
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/files\""
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = $'tests/stub.test.sh\ntests/stubs_spec.js\ntests/w/stubborn.sh' ] \
    || fail "owntests did not list the test files tests/stub.test.sh, tests/stubs_spec.js and tests/w/stubborn.sh, and no other: $(cat "$T/$CASE/files" "$T/$CASE/run.out")"
}
# Issue 3095. Bug it catches: a card that changed a helper module in a test folder (infra/test/jobs-baseline.ts, which
# the default glob test/ matches, beside infra/test/stack-split.test.ts that imports it) ran the helper as its own
# test: the runner found no tests in it, the step failed and main was marked red. The test that reads it, as the links
# give it, runs in its place. A test file in that folder the change touches (infra/test/other.test.ts) still runs.
t_cardspinehelpermodule() {
  setup '[]'
  mkdir -p "$R/infra/test"
  linkset '{"infra/test/jobs-baseline.ts": ["infra/test/stack-split.test.ts"]}'
  fx_wt 'echo two >> infra/test/jobs-baseline.ts' infra/test/jobs-baseline.ts b infra/test/stack-split.test.ts s
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/own\"
    printf '%s\n' infra/test/jobs-baseline.ts infra/test/other.test.ts | nothelpers \"\$FXWT\" > \"$T/$CASE/more\""
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/own" ] && [ "$(cat "$T/$CASE/more")" = infra/test/other.test.ts ] \
    || fail "owntests listed the helper infra/test/jobs-baseline.ts, or nothelpers dropped infra/test/other.test.ts: $(cat "$T/$CASE/own" "$T/$CASE/more" "$T/$CASE/run.out")"
  spinelistrun ''
  [ "$RC" = 0 ] && grep -qxF infra/test/stack-split.test.ts "$T/$CASE/files" && ! grep -qxF infra/test/jobs-baseline.ts "$T/$CASE/files" \
    || fail "the Test step's list of a change to infra/test/jobs-baseline.ts did not run infra/test/stack-split.test.ts alone of the two: $(cat "$T/$CASE/files" "$FXWT.testlist" "$T/$CASE/run.out" 2>&1)"
}
# Issue 3086. Bug it catches: a helper word in a project folder above the test folder (mock-server/, setup-tools/,
# helper-lib/) made SHAREDJQ take each test file under it for a shared helper, so a card that changed one had no own
# test file and its Test step did not run it.
t_cardspinemockfolder() {
  setup '[]'; tune '.tests.patterns = ["**/test_*.py"]'
  fx_wt 'mkdir -p mock-server/tests && echo t > mock-server/tests/test_api.py' m.txt m
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/own\"
    printf '%s\n' setup-tools/tests/test_cli.py helper-lib/tests/test_x.py | testonly > \"$T/$CASE/more\""
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/own")" = mock-server/tests/test_api.py ] \
    || fail "owntests of a change to mock-server/tests/test_api.py did not list it: $(cat "$T/$CASE/own" "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/more")" = $'setup-tools/tests/test_cli.py\nhelper-lib/tests/test_x.py' ] \
    || fail "testonly of setup-tools/tests/test_cli.py and helper-lib/tests/test_x.py did not list both: $(cat "$T/$CASE/more" "$T/$CASE/run.out")"
}
# Issue 3060. Bug it catches: a stub's failed run on main (tests/stubs/claude) was recorded as a red case of main, and
# a fix card was made for a file that holds no case. A test file's failure (a.test.sh) is still recorded.
t_cardspinestubred() {
  setup '[]'
  fx_wt ':' m.txt m
  fx_in 's=$(git -C "$R" rev-parse HEAD); mainred c1 tests/stubs/claude tests/stubs/claude "$s"
    jq -r "[.reds[]?.cases[]?.case] | join(\",\")" "$MAINRED" 2>/dev/null > "'"$T/$CASE"'/stub"
    mainred c1 a.test.sh a.test.sh "$s"; jq -r "[.reds[]?.cases[]?.case] | join(\",\")" "$MAINRED" > "'"$T/$CASE"'/test"'
  [ "$(cat "$T/$CASE/stub" 2>/dev/null)" = '' ] || fail "main-red recorded the stub tests/stubs/claude: $(cat "$T/$CASE/stub" "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/test")" = a.test.sh ] || fail "main-red did not record the test file a.test.sh: $(cat "$T/$CASE/test" "$T/$CASE/run.out")"
}
# Bug it catches: after a session changed the change, test.changed (runfiles()) took a Spine file that passed before
# off the run. It still takes off the own file that passed and that it does not select.
t_cardspinerefit() {
  spinefx '["s1.test.sh"]'
  printf '%s\n' ': > "$CONVEYOR_TEST_LIST"' > "$STUB/changed-cmd"
  tune '.test.changed = "x" | .test.command = "bash \"$STUB/changed-cmd\""'
  printf 'changed\tx\npass\to.test.sh\npass\ts1.test.sh\n' > "$FXWT.rerun"
  fx_in "listcmd \"$FXWT\" && mkdir -p \"$FXWT.testlog\" && runfiles \"$FXWT\" && printf '%s\n' \"\$TEST_FILES\" > \"$T/$CASE/files\""
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = s1.test.sh ] || fail "test.changed took the Spine file off the run, or kept the own file it took off before: $(cat "$T/$CASE/files" "$T/$CASE/run.out" 2>&1)"
}
# A same-main fix restarted an unaffected Spine file and let test.changed skip an own file with no saved pass.
t_cardspinefixpass() {
  spinefx '["s1.test.sh", "s2.test.sh"]'
  tune '.test.cache = "manifest" | .test.changed = "x" | .test.command = ": > \"$CONVEYOR_TEST_LIST\""'
  # Stand in for the tracer only. The own file has no manifest and only s2 reads the fix.
  printf '%s\n' 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/starts"' \
    'case $CONVEYOR_TEST_FILE in' \
    '  s1.test.sh) echo "F s1.test.sh" > "$CONVEYOR_DEPS_OUT" ;;' \
    '  s2.test.sh) printf "F s2.test.sh\nF a.txt\n" > "$CONVEYOR_DEPS_OUT" ;;' \
    'esac' > "$STUB/test-cmd"
  # Only two Test steps exercise the saved list, the staged fix and the files actually started.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB
    cachedeps() { echo "$STUB/tracer.so"; }
    tests "$FXWT" || exit 1
    : > "$STUB/starts"
    echo fix >> "$FXWT/a.txt" && git -C "$FXWT" add a.txt || exit 1
    tests "$FXWT" || exit 1
    testrec "$FXWT" 0 0 > "$STUB/record"'
  [ "$RC" = 0 ] && [ "$(sort "$STUB/starts" | paste -sd,)" = o.test.sh,s2.test.sh ] &&
    jq -e --arg sha "$(git -C "$FXWT" rev-parse HEAD)" 'any(.why["s1.test.sh"][]; startswith("kept from the run at \($sha):"))' "$STUB/record" >/dev/null ||
    fail "wrong files or missing kept run after a fix: $(cat "$T/$CASE/run.out" "$STUB/starts" "$STUB/record" "$FXWT.test" 2>&1)"
}
# Bug it catches: the Spine narrowed release-prep's list of its draft's tests (reltests()): the file the links give
# docs/releases/1.1.0.md must still run, and no Spine file. The run of each file is stubbed (pushfile): this case reads
# the list, not a test's result.
t_cardspinerelease() {
  spinefx '["s1.test.sh"]'
  linkset '{"docs/releases/1.1.0.md": ["a.test.sh"]}'
  echo '# 1.1.0' > "$T/$CASE/draft.md"
  fx_in ". \"$SRC/lib/reltests.sh\" || exit 9; pushfile() { echo \"\$2\" >> \"$T/$CASE/ran\"; }; reltests 1.1.0 \"\$(git -C \"$R\" rev-parse HEAD)\" \"$T/$CASE/draft.md\""
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/ran" 2>&1)" = a.test.sh ] || fail "release-prep's draft did not run its linked file alone: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: with a Spine set, a main-red fix card still staged its entry's links in .conveyor/test-links.json
# (cardred.sh redbrief(), mainred.sh testlinks()), a file no card's list reads then. With the Spine off the same entry
# stages them: that run shows the fixture's links would land, so the first run proves the Spine kept them off.
# Bug it catches too: with a Spine the fix card's issue (redfix.sh redissue()) still said the card links the failed
# file to the landing's files, a link the card then never staged; with the Spine off it says so.
t_cardspinelinks() {
  local red='{reds: [{sha: "s", card: "c7", cases: [{case: "b", by: "c7", last: "", files: ["a.test.sh"], landing: {sha: "abcdef123456", card: "c6", issue: 5}, links: {"a.txt": ["a.test.sh"]}}]}]}' s
  spinefx '["s1.test.sh"]'
  for s in on off; do
    [ $s = on ] || tune 'del(.test.cardSpine)'
    fx_in "jq -n '$red' > \"\$MAINRED\" && wt=\"$FXWT\" issue=0 sprompt='' && redbrief c7 0 '' && redissue c7 > \"$T/$CASE/issue.$s\""
    [ "$RC" = 0 ] || fail "redbrief() with the Spine $s failed: $(cat "$T/$CASE/run.out")"
    git -C "$FXWT" diff --cached --name-only > "$T/$CASE/staged.$s"
  done
  ! grep -qx .conveyor/test-links.json "$T/$CASE/staged.on" || fail "with a Spine the main-red links were staged: $(cat "$T/$CASE/staged.on")"
  grep -qx .conveyor/test-links.json "$T/$CASE/staged.off" || fail "with no Spine the main-red links were not staged: $(cat "$T/$CASE/staged.off" "$T/$CASE/run.out")"
  ! grep -qF 'This card links a.test.sh' "$T/$CASE/issue.on" || fail "with a Spine the fix card's issue still promised links: $(cat "$T/$CASE/issue.on")"
  grep -qF 'This card links a.test.sh' "$T/$CASE/issue.off" || fail "with no Spine the fix card's issue did not name its links: $(cat "$T/$CASE/issue.off" "$T/$CASE/run.out")"
}
# Bug it catches: `tests spine` gave a wrong state line for a project (cards run the Spine, the Spine set with the rule
# Skip the Test step on, the Spine set with pipelineFiles empty, no Spine), a mean or the newest run in place of a
# file's median run time, a time for a file with no run on record, or no advice when the Spine's total is over 120 s.
# One fixture: the pack and the rule change between the runs, so each run is a project of its own state.
t_cardspineshow() {
  local out c
  setup '[]'
  # s2 named twice: the schema allows it, and a total that summed it twice would give the advice for 230 s.
  tune '.test.cardSpine = ["s1.test.sh", "s2.test.sh", "s3.test.sh", "s2.test.sh"] | .pipelineFiles = ["src/"]'
  # s1's runs, oldest first: the median 30 s differs from the newest (200), the oldest (10) and the mean (80).
  { for c in 10 30 200; do jq -cn --argjson c "$c" '{time: "2026-11-01T00:00:00Z", how: "full", sha: "abc", files: {"s1.test.sh": {result: "ok", sec: $c}}}'; done
    echo 'not json'
    jq -cn '{time: "2026-11-02T00:00:00Z", how: "hand", sha: "abc", wall: null, files: {"s2.test.sh": {result: "ok", sec: 100}}}'; } >> "$ST/suiteruns.jsonl"
  out=$(loop tests spine) || fail "tests spine failed: $out"
  [ "$out" = "s1.test.sh  30 s
s2.test.sh  100 s
s3.test.sh  no run on record
Total: 130 s
Cards run the Spine
The Spine takes 130 s: each card's Test step runs it" ] || fail "tests spine with a Spine and the Test step on printed: $out"
  loop control rules testskip=on > /dev/null || fail "control rules testskip=on failed"
  out=$(loop tests spine) || fail "tests spine with the Test step skipped failed: $out"
  grep -qx "The Spine is set, but the rule Skip the Test step is on: cards do not run it, and the rules for fewer tests are off" <<<"$out" \
    && ! grep -qx "Cards run the Spine" <<<"$out" && ! grep -q 'pipelineFiles' <<<"$out" \
    || fail "tests spine with the rule Skip the Test step on printed: $out"
  loop control rules testskip=off > /dev/null || fail "control rules testskip=off failed"
  tune '.test.cardSpine = ["s3.test.sh"] | .pipelineFiles = []'
  out=$(loop tests spine) || fail "tests spine with pipelineFiles empty failed: $out"
  [ "$out" = "s3.test.sh  no run on record
Total: 0 s
Cards run the Spine
The Spine is set, but pipelineFiles names no core path: the rules for fewer tests are off" ] \
    || fail "tests spine with the Spine set and pipelineFiles empty printed: $out"
  tune '.test.cardSpine = []'
  out=$(loop tests spine) || fail "tests spine with an empty Spine failed: $out"
  [ "$out" = "No Spine is set: a card chooses its test files" ] || fail "tests spine with an empty Spine ([]) printed: $out"
}
# Bug it catches: `control rules testskip=on` with a Spine set turned the rule on with no word that no card then runs
# the Spine and the rules for fewer tests are off (spinetext()), or refused it; or warned with no Spine set.
t_cardspineskipwarn() {
  local out w='warning: The Spine is set, but the rule Skip the Test step is on: cards do not run it, and the rules for fewer tests are off'
  setup '[]'
  out=$(loop control rules testskip=on 2>&1) || fail "control rules testskip=on with no Spine failed: $out"
  ! grep -qF 'warning:' <<<"$out" || fail "control rules testskip=on with no Spine set warned: $out"
  loop control rules testskip=off > /dev/null || fail "control rules testskip=off failed"
  tune '.test.cardSpine = ["s1.test.sh"]'
  out=$(loop control rules testskip=on 2>&1) || fail "control rules testskip=on with a Spine set was refused: $out"
  grep -qxF "$w" <<<"$out" || fail "control rules testskip=on with a Spine set printed no warning: $out"
  [ "$(loop control | jq -r .rules.testskip)" = true ] || fail "control rules testskip=on with a Spine set did not save the rule: $out"
}
# Bug it catches: `tests spine add` left a file out of test.cardSpine or pipelineFiles, took a path git does not track
# or a file only staged, not committed, or a file that is no test file (a card would then stop at its Test step), wrote the pack on a refusal, or did not end
# with setup pack-commit's question when --commit was not given.
t_cardspineadd() {
  local out was e
  spinefx
  echo u > "$R/u.test.sh" # in main's folder, not in its index
  # Staged, not committed: pack-commit commits the pack alone, so a card from main's tip would not have it.
  echo p > "$R/p.test.sh" && git -C "$R" add p.test.sh || fail "p.test.sh could not be staged"
  was=$(cat "$R/.conveyor/project.json")
  for e in 'u.test.sh|not a file the repository tracks' "a.txt|not a test file by the pack's test patterns" \
    'p.test.sh|not in the tip of main; commit it first'; do
    out=$(loop tests spine add s1.test.sh "${e%%|*}" --commit no 2>&1) && fail "tests spine add took ${e%%|*}: $out"
    grep -qF "${e%%|*} cannot join the Card Spine: it is ${e#*|}; nothing changed" <<<"$out" || fail "the refusal of ${e%%|*} did not name it and why: $out"
    [ "$(cat "$R/.conveyor/project.json")" = "$was" ] || fail "a refused add of ${e%%|*} changed the pack: $(cat "$R/.conveyor/project.json")"
  done
  # The fixture's .gitignore leaves the pack out: committed here, so the add is a change pack-commit asks about.
  git -C "$R" add -f .conveyor/project.json && git -C "$R" commit -qm pack || fail "the pack could not be committed"
  out=$(loop tests spine add s1.test.sh s2.test.sh s1.test.sh 2>&1) || fail "tests spine add failed: $out"
  jq -e '.test.cardSpine == ["s1.test.sh", "s2.test.sh"] and (.pipelineFiles | index(["s1.test.sh"]) and index(["s2.test.sh"]))' "$R/.conveyor/project.json" > /dev/null \
    || fail "add did not put each file once in test.cardSpine and in pipelineFiles: $(jq -c '{s: .test.cardSpine, p: .pipelineFiles}' "$R/.conveyor/project.json")"
  grep -q '^ask: Commit the Conveyor pack' <<<"$out" || fail "add with no --commit did not ask setup pack-commit's question: $out"
}
# A reporter can change after the owner sees the pack. Its name alone leaves both previews identical.
t_packreporterdiff() {
  local out
  setup '[]'
  mkdir -p "$R/.conveyor/reporters"
  echo first > "$R/.conveyor/reporters/sample"
  git -C "$R" add -f .conveyor/project.json .conveyor/reporters/sample && git -C "$R" commit -qm pack || fail "cannot commit the sample pack"
  echo second > "$R/.conveyor/reporters/sample"
  out=$(cd "$R" && loop setup pack-commit 2>&1) || fail "pack preview failed: $out"
  grep -qxF '+second' <<<"$out" || fail "pack preview omitted the changed reporter: $out"
}

# Bug it catches: `tests spine remove` or `clear` left a file in test.cardSpine or the pipelineFiles entry add wrote
# for it, took out an entry pipelineFiles had before add (s2.test.sh's own entry, the folder t/), or a remove of a file
# the list does not name changed the pack, or `add ... remove ...` wrote its add when its remove was refused. Also: add
# gave no own entry to a file a folder entry holds (t/x.test.sh).
t_cardspineremove() {
  local out was p='{s: .test.cardSpine, p: .pipelineFiles, w: .test.spinePipelineFiles}'
  spinefx
  mkdir -p "$R/t" && echo t > "$R/t/x.test.sh" && git -C "$R" add t && git -C "$R" commit -qm t || fail "t/x.test.sh could not be committed"
  tune '.pipelineFiles = ["s2.test.sh", "t/"]'
  out=$(loop tests spine add s1.test.sh s2.test.sh t/x.test.sh --commit no 2>&1) || fail "tests spine add failed: $out"
  jq -e '.pipelineFiles == ["s2.test.sh", "t/", "s1.test.sh", "t/x.test.sh"]' "$R/.conveyor/project.json" > /dev/null \
    || fail "add left a file out of pipelineFiles, or listed s2.test.sh twice: $(jq -c "$p" "$R/.conveyor/project.json")"
  was=$(cat "$R/.conveyor/project.json")
  out=$(loop tests spine remove gone.test.sh --commit no 2>&1) && fail "remove of a file not in the list passed: $out"
  grep -qF 'gone.test.sh is not in test.cardSpine' <<<"$out" && [ "$(cat "$R/.conveyor/project.json")" = "$was" ] || fail "remove of gone.test.sh did not refuse it with nothing changed: $out"
  out=$(loop tests spine remove s1.test.sh s2.test.sh --commit no 2>&1) || fail "tests spine remove failed: $out"
  jq -e '.test.cardSpine == ["t/x.test.sh"] and .pipelineFiles == ["s2.test.sh", "t/", "t/x.test.sh"]' "$R/.conveyor/project.json" > /dev/null \
    || fail "remove left s1.test.sh in a list, or took out s2.test.sh's entry from before add: $(jq -c "$p" "$R/.conveyor/project.json")"
  # The Rules tab's Save sends `add ... remove ...` as one call: a remove refused (the file left the list in another
  # tab) must not leave the add written.
  was=$(cat "$R/.conveyor/project.json")
  out=$(loop tests spine add s1.test.sh remove gone.test.sh --commit no 2>&1) && fail "add with a refused remove passed: $out"
  grep -qF 'gone.test.sh is not in test.cardSpine' <<<"$out" && [ "$(cat "$R/.conveyor/project.json")" = "$was" ] \
    || fail "add s1.test.sh remove gone.test.sh wrote the add though the remove was refused: $out $(jq -c "$p" "$R/.conveyor/project.json")"
  out=$(loop tests spine add s1.test.sh remove t/x.test.sh --commit no 2>&1) || fail "tests spine add ... remove ... failed: $out"
  jq -e '.test.cardSpine == ["s1.test.sh"] and .pipelineFiles == ["s2.test.sh", "t/", "s1.test.sh"]' "$R/.conveyor/project.json" > /dev/null \
    || fail "add s1.test.sh remove t/x.test.sh did not do both: $(jq -c "$p" "$R/.conveyor/project.json")"
  out=$(loop tests spine clear --commit no 2>&1) || fail "tests spine clear failed: $out"
  jq -e '.test.cardSpine == [] and .pipelineFiles == ["s2.test.sh", "t/"] and (.test | has("spinePipelineFiles") | not)' "$R/.conveyor/project.json" > /dev/null \
    || fail "clear left t/x.test.sh's entry, or took out an entry from before add: $(jq -c "$p" "$R/.conveyor/project.json")"
}

# Bug it catches: `tests spine core` left out a path of pipelineFiles or a glob whose area rule file has `Core: yes` in
# its first 10 lines, printed a marked glob without its rule file, listed a glob whose rule file says "core state" with
# no mark, has the mark past line 10 or is missing, or printed nothing when no path is core.
t_cardspinecorelist() {
  local out
  setup '[]'
  mkdir -p "$R/rules" && printf '# State\n\nCore: yes\n' > "$R/rules/state.md" \
    && printf '# Words\n\n- These paths keep core state.\n' > "$R/rules/words.md" \
    && { printf '# Late\n'; printf -- '- line\n%.0s' 1 2 3 4 5 6 7 8 9; printf 'Core: yes\n'; } > "$R/rules/late.md" \
    || fail "the area rule files could not be written"
  tune '.pipelineFiles = ["engine/core.sh", "engine/lib/"]
    | .areas = {"lib/state/*": "rules/state.md", "lib/words/*": "rules/words.md", "lib/late/*": "rules/late.md", "lib/gone/*": "rules/gone.md"}'
  out=$(loop tests spine core 2>&1) || fail "tests spine core failed: $out"
  [ "$out" = "engine/core.sh  pipelineFiles
engine/lib/  pipelineFiles
lib/state/*  rules/state.md" ] || fail "tests spine core with two pipelineFiles, one marked area, one with words only, one marked past line 10 and one with no rule file printed: $out"
  tune '.pipelineFiles = [] | del(.areas)'
  out=$(loop tests spine core 2>&1) || fail "tests spine core with no core path failed: $out"
  [ "$out" = "No core path: pipelineFiles is empty, and no area rule file has the line Core: yes" ] \
    || fail "tests spine core with pipelineFiles [] and no areas printed: $out"
}

# A helper loaded through another Spine helper can be lost at reset unless the pack protects it.
t_spinehelpers() {
  local out
  out=$(bash "$SRC/tools/closure.sh" --check-spine 2>&1) || fail "closure.sh --check-spine failed: $out"
}

# A helper finding must get its own follow-up while only the engine finding goes to PIPEHEAL.
t_spinehelperrouting() {
  local helper why
  setup "[$(issue 7 2026-01-01)]"
  helper=$(jq -er '.test.spineHelpers[0]' "$SRC/../.conveyor/project.json") || fail "no configured Spine helper"
  ownfiles "$helper" conveyor/lib/card.sh
  tune --slurpfile pack "$SRC/../.conveyor/project.json" \
    '.test.spineHelpers = $pack[0].test.spineHelpers | .pipelineFiles = $pack[0].pipelineFiles'
  printf '%s\n' "[P1] $helper:1 the fixture misses a failure. Proof: $helper:1" \
    '[P1] conveyor/lib/card.sh:1 the loop reads the wrong file. Proof: conveyor/lib/card.sh:1' \
    'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && echo "pipeheal=$PIPEHEAL"'
  why=$(sed -n 's/^pipeheal=//p' "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$why" ] && grep -Fq "$helper" "$STUB/filed" \
    && jq -se --arg why "$why" 'length == 1 and .[0].why == $why and (.[0].finding | contains("conveyor/lib/card.sh"))' "$ST/selfheals.jsonl" > /dev/null \
    || fail "wrong routing for $helper and conveyor/lib/card.sh: $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$STUB/filed" 2>&1)"
}
