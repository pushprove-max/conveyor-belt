#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card without a qualifying review waits while main is red (cardland.sh mainredhold(), claim.sh settle(),
# mainred.sh redhere() and redholdwait()): with a main-red entry for main's commit whose fix card is not landed, it waits
# for main to change; once main is at a commit with no such entry, it runs them. A card of a loop with no limit on its
# picks waits (run.sh cardrun(): LOOPFIX), as only that loop is sure to start the fix card; any other card waits only
# while that fix card runs (redrunning()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

# A failure with unchanged inputs was blamed on main because the probe missed the card's manifest.
t_mainmanifest() {
  setup '[]'
  tune '.test.cache = "manifest" | .test.fileCommand = "true"'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 1
    cachedeps() { echo "$STUB/tracer.so"; }
    tests() { : > "$1.test"; }
    echo "F a.txt" > "$STUB/manifest" &&
      TC_CMD=$(fullcmdkey "$R" "test.fileCommand: true") &&
      tc_store "$R" a.test "$STUB/manifest" 0 && [ -n "$TC_STORED" ] || exit 1
    unset TC_CMD
    mainprobe c7 "[{\"file\":\"a.test\",\"case\":null}]" "[]" "[]" ""
    jq -e ". == [\"a.test\"]" <<<"$hits"'
  [ "$RC" = 0 ] || fail "mainprobe missed a.test on unchanged main: $(cat "$T/$CASE/run.out")"
}

# Run a failure before review or at the Test step. Only the probe on main decides which failures it shares.
redreview() {
  if [[ $1 = pre* ]]; then ckpt after_build; else ckpt ready_to_land; fi
  case $1 in land|slow|both) la_prstub ;; esac
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'kind='"${1#pre}"'
    c=c7 n=7 br="" wt=$FXWT rc=1 own="" sec=1 go=end last="" res=GO fileup="" dec="" left="" yesfrom="" ro="[]" cwaived="" tskip=""
    if [ -f "$FXWT.ready" ]; then cmsg=$(jq -r .msg "$FXWT.ready"); fi
    issue=$(jq -c ".[0]" "$STUB/issues.json") sprompt="" tmain="" tfix="" repaired="" fixed=0 mainsec=0 waitsec=0 behind="[]"
    failures=$(jq -cn "{files:[{file:\"a.test\",cases:[{name:\"one\"},{name:\"two\"}]}]}")
    depsblame() { :; }; voidrun() { return 1; }; testrulespass() { :; }
    case $kind in slow|both|edited|slowrepair|assertion)
      file=a.test
      # Use a tracked file so a check of additions alone cannot catch the edit.
      if [ "$kind" = edited ]; then file=.gitignore; echo changed >> "$wt/$file"; git -C "$wt" add "$file" || exit 1; fi
      mkdir -p "$wt.testlog"
      printf "%s\n" "== $file" "-- FAIL $file" > "$wt.testlog/files"
      echo "== $file" > "$wt.test"
      [ "$kind" != both ] || echo "FAIL [one]: mismatch" >> "$wt.test"
      [ "$kind" != assertion ] || jq -cn "{failures:{files:[{file:\"a.test\",cases:[{name:\"two\",line:\"FAIL [two]: mismatch\"}]}]}}" > "$wt.first"
      scale=""; [ "$kind" != both ] || scale=", 20 s, times the load factor 1.50"
      echo "FAIL [two]: timed out after 30 s (its file'\''s # timeout: line$scale); the case and its process group were stopped" >> "$wt.test"
      failline() { echo "$5"; }
      ;;
    *) testfails() { echo "$failures"; }; failline() { echo "{}"; }
    esac
    mainprobe() {
      echo "$2" > "$STUB/probed"
      sha=$(git rev-parse HEAD); mf=$failures
      case $kind in mixed|both) mf=$(jq -c ".files[0].cases |= .[:1]" <<<"$mf") ;; slow|edited|slowrepair|assertion|exhausted) mf=null ;; esac
      m=$(jq -cn --arg s "$sha" --argjson f "$mf" "{sha:\$s,sec:1,exit:(if \$f then 1 else 0 end)}")
    }
    mainwaited() { echo waited; }; settle() { return 1; }
    session() { echo "$3 $4" > "$STUB/fix"; echo "{}"; }; checked() { :; }; mutsession() { echo "{}"; }
    if [[ $kind = @(repair|slowrepair) ]]; then
      n=0
      name=one; [ "$kind" != slowrepair ] || name=two
      jq -cn --arg s "$(git rev-parse HEAD)" "{reds:[{sha:\$s,card:\"c7\",cases:[{case:\"a.test: $name\",file:\"a.test\"}]}]}" > "$MAINRED"
    elif [ "$kind" = unreadable ]; then
      n=0
      mainred() { return 1; }
      echo "{" > "$MAINRED"
      block() { echo "blocked $4"; }
    fi
    if [[ '"$1"' = pre* ]]; then
      res="" fin="" pass=1 voids=0 pretold=""
      testskip() { return 1; }; owntests() { echo changed.test; }; treecheck() { :; }; stepwait() { :; }
      tests() { return 1; }; passrec() { echo "{}"; }
      pretest || exit 1
      if [ -z "$go" ]; then echo "$pretold" > "$STUB/review"; fi
      exit 0
    fi
    if [ "$kind" = exhausted ]; then
      res=NO-GO last=1 reviewcount=3
      block() { echo "blocked $4"; }
    fi
    cardfailed || [ "$kind" = unreadable ] || exit 1
    echo "route=$route go=$go"
    if [[ $kind = @(land|slow|both) ]] && [ -z "$go" ]; then
      reading() { :; }
      cardland
      [ "$go" = landed ] && landpr "c7 7 $(git rev-parse HEAD)"
    fi'
  [ "$RC" = 0 ] && ! grep -qx waited "$T/$CASE/run.out" || fail "$1 waited or failed: $(tail "$T/$CASE/run.out")"
}

# Before review a shared failure used to wait for main, and a timeout went to a fix.
t_mainprewait() {
  redreview preland
  grep -Fq "a.test: one: main" "$STUB/review" && grep -Fq "a.test: two: main" "$STUB/review" ||
    fail "review missing main failures: $(tail "$T/$CASE/run.out")"
  jq -es '[.[] | select(.card == "c7" and .step == "test" and .result == "pass" and .before == "review").reason]
    == ["a.test: one: main, a.test: two: main"]' "$ST/cards.jsonl" >/dev/null ||
    fail "the Board should show the failed cases without instructions to the reviewer"
}
t_mainpreslow() {
  redreview preslow
  grep -Fq "a.test: two: slow" "$STUB/review" || fail "review missing timeout: $(tail "$T/$CASE/run.out")"
}

# A shared failure must not send a card-only failure straight to review.
t_mainpreown() {
  redreview premixed
  [ ! -f "$STUB/review" ] && [ "$(cat "$STUB/fix")" = "fix testFix" ] || fail "missing fix before review"
}

# A GO used to wait for main. The landing and the PR must name both failures on that same pass.
t_mainreviewland() {
  redreview land
  redreason 'Tests: landed with a.test: one (fails on main too), a.test: two (fails on main too)'
}
redreason() {
  local why=$1
  jq -es --arg r "$why" '[.[] | select(.card == "c7" and .step == "landed") | .reason] == [$r]' "$ST/cards.jsonl" >/dev/null &&
    jq -e --arg r "- $why" '.body | split("\n") | any(. == $r)' "$STUB/pr.7" >/dev/null ||
    fail "missing landing or PR reason: $(tail "$T/$CASE/run.out")"
}

# A case that only ran out of time used to send a GO to a fix round.
t_mainreviewslow() {
  redreview slow
  redreason 'Tests: landed with a.test: two (ran out of time)'
  jq -e '[.entries[] | select(.source == "c7").case] == ["a.test: two"]' "$ST/flaky.json" >/dev/null || fail "missing slow sighting"
}

# Main's failure must not hide the slow case on either landing line.
t_mainreviewboth() {
  redreview both
  redreason 'Tests: landed with a.test: one (fails on main too), a.test: two (ran out of time)'
}

# Skipping a whole edited file would hide a real assertion beside a timeout.
t_mainstagedmixed() {
  setup '[]'
  fx_wt 'echo change >> a.test' a.test original
  fx_in 'mainprobe() { echo "$2" > "$STUB/probed"; }
    verdicts c7 "$FXWT" "{\"files\":[{\"file\":\"a.test\",\"cases\":[{\"name\":\"one\"},{\"name\":\"two\",\"timedOut\":true}]}]}"'
  [ "$RC" = 0 ] && jq -e '. == [{file:"a.test",case:"one"}]' "$STUB/probed" >/dev/null ||
    fail "main did not get just the assertion from the staged file: $(cat "$T/$CASE/run.out")"
}

# A timeout in a test the card changes still needs a fix.
t_mainreviewedited() {
  redreview edited
  [ ! -e "$STUB/probed" ] || fail "staged timeout ran on main: $(cat "$STUB/probed")"
  [ "$(cat "$STUB/fix")" = 'fix testFix' ] &&
    jq -es 'any(.step == "test" and .verdicts == [{case:".gitignore: two", verdict:"card"}])' "$ST/cards.jsonl" >/dev/null ||
    fail "edited test escaped its fix round: $(tail "$T/$CASE/run.out")"
}

# The case a main-red card repairs must pass even when its only failure is a timeout.
t_mainreviewslowrepair() {
  redreview slowrepair
  [ "$(cat "$STUB/fix")" = 'fix testFix' ] &&
    jq -es 'any(.step == "test" and .verdicts == [{case:"a.test: two", verdict:"slow"}])' "$ST/cards.jsonl" >/dev/null ||
    fail "repair escaped its timed-out case: $(tail "$T/$CASE/run.out")"
}

# A timeout on retry must not hide the first run's assertion.
t_mainreviewassertion() {
  redreview assertion
  [ "$(cat "$STUB/fix")" = 'fix testFix' ] &&
    jq -es 'any(.step == "test" and .verdicts == [{case:"a.test: two", verdict:"card"}])' "$ST/cards.jsonl" >/dev/null ||
    fail "timeout hid an assertion: $(tail "$T/$CASE/run.out")"
}

# A NO-GO at the limit blocked the test fix.
t_testfixlimit() {
  redreview exhausted
  [ -s "$STUB/fix" ] && ! grep -q '^blocked' "$T/$CASE/run.out" ||
    fail "review count stopped test repair: $(tail "$T/$CASE/run.out")"
}

# A shared failure must not excuse the second, card-only failure or send it to main's fix card.
t_mainreviewmixed() {
  redreview mixed
  grep -qx 'route=fix go=next' "$T/$CASE/run.out" && [ "$(cat "$STUB/fix")" = 'fix testFix' ] &&
    jq -e '[.reds[].cases[].case] == ["a.test: one"]' "$ST/mainred.json" >/dev/null || fail "wrong mixed fix: $(tail "$T/$CASE/run.out")"
}

# Even a GO cannot excuse the failure the main-red card was picked to repair.
t_mainreviewrepair() {
  redreview repair
  grep -qx 'route=fix go=next' "$T/$CASE/run.out" && [ "$(cat "$STUB/fix")" = 'fix testFix' ] ||
    fail "repair escaped its own failure: $(tail "$T/$CASE/run.out")"
}

# A broken record must not make an issue-zero repair look like an ordinary reviewed card.
t_mainreviewunreadable() {
  redreview unreadable
  grep -q '^blocked .*main-red record' "$T/$CASE/run.out" || fail "could not verify repair ownership: $(tail "$T/$CASE/run.out")"
}

# Card c7's test step as card() calls cardtest() for it, in a loop with no limit on its picks (LOOPFIX), with every step around its own run stubbed: tests() only writes a
# line to $T/$CASE/own, settle() ends its wait at once unless the case sets REALSETTLE, and the wait for main
# (redholdwait()) runs for real.
# redholdsetup makes main and the worktree. <commands> run first (they file the main-red entry, set c7's ready file or
# claim, change a stub); then cardtest() is called <times> times, each printing its go and how many times the tests ran
# so far. Prints through fx_in's run.out.
redholdsetup() { setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven >> a.txt' b.txt base; }
redholdcard() { # <commands> <times>; after redholdsetup
  fx_in 'cd "$R"; LOOPFIX=1 c=c7 n=7 wt=$FXWT issue="{}" sprompt="" br="" parsecheck="" tmain="" away="" me=$$ cmsg=x mainsec=0 waitsec=0 behind="[]" LIVE=0.2
    echo "{\"issue\":7}" > "$wt.ready"
    lintgate() { return 0; }; checks() { :; }; treecheck() { :; }; testedhere() { return 1; }
    tests() { echo own >> "$T/$CASE/own"; return 0; }
    [ -n "${REALSETTLE:-}" ] || settle() { return 0; }; s=$(git rev-parse "refs/heads/$BRANCH"); '"$1"'
    for i in $(seq '"$2"'); do go=end; cardtest; echo "pass $i: go=$go tests run $(cat "$T/$CASE/own" 2>/dev/null | wc -l)"; done'
}
# The main-red record with two entries, as it is when a fix card of an older commit is still open as a newer commit goes
# red: card c7's entry for <older commit>, and card cnew's for <main's commit>.
redtwo() { # <main's commit>
  jq -cn --arg s "$1" '{reds: [{sha: "old", cases: [{case: "a.test: one"}], card: "c7"}, {sha: $s, cases: [{case: "a.test: two"}], card: "cnew"}]}' > "$MAINRED"
}
# Two passes of c7's test step in the background, with <commands> first;
# once its live record says it waits for main, no test has run; then main moves to a commit the record holds no
# entry for, <what to do once main has moved> runs, and the case waits for the passes.
# Background: the wait is a loop of the card's own, so only its live record shows that the card stands in it.
redholdwaits() { # <commands> [<a command of this shell: what to do once main has moved>]
  local first
  ( redholdcard "$1" 2 ) & first=$!
  wait_until "grep -qs 'waiting for main to change: a.test: one fail on main at' '$T/$CASE/cards/c7.live' || grep -qs '^pass' '$T/$CASE/run.out'" 'cat "$T/$CASE/run.out"' \
    || fail "the card did not wait for main to change with main red at its commit: $(cat "$T/$CASE/run.out" 2>/dev/null)"
  [ ! -e "$T/$CASE/own" ] || fail "the card's tests ran while main was red at its commit: $(cat "$T/$CASE/run.out" 2>/dev/null)"
  git -C "$R" commit -q --allow-empty -m "main moves" || fail "main could not move"
  ${2:-:}
  wait "$first"
}

# One pass of c7's test step, with <commands> first, that must run its tests at once: it fails, naming <what it checks>,
# when the card waits for main (its live record says so: the step's checks have one too) or does not run its tests once.
# Background: a card that waits does so for good, so the case ends on the pass or that record, whichever comes first,
# not on its time limit.
redholdnow() { # <commands> <what it checks>; after redholdsetup
  local first
  ( redholdcard "$1" 1 ) & first=$!
  wait_until "grep -qs '^pass 1' '$T/$CASE/run.out' || grep -qs 'waiting for main to change' '$FXWT.live'" 'cat "$T/$CASE/run.out"' || fail "$2: the card did not end its pass: $(cat "$T/$CASE/run.out" 2>/dev/null)"
  [ "$(cat "$T/$CASE/run.out")" = 'pass 1: go= tests run 1' ] || fail "$2: the card did not run its tests at once: $(cat "$T/$CASE/run.out") $(cat "$FXWT.live" 2>&1)"
  wait "$first" || : # fx_in's own status is that of a read of a file a fix card leaves; the pass above is what is checked
}

# Bug it catches (#1592): a card's Test step started with main red at its commit, the run failed on main's own failure
# and was run again on main, 25 of 34 failed runs in a day. With the entry for main's commit and its fix card open, the
# card's tests do not run: it waits (its live record says for main to change), and once main moves past that commit
# its next pass runs them. Main moves to a commit the record holds no entry for, and the card does not stay held there
# (a card that reaches its test step there starts its tests). Run in the background: the wait is polled as it runs.
t_mainredholdwait() {
  redholdsetup
  redholdwaits 'mainred c1 "a.test: one" a.test "$s"'
  [ "$(grep '^pass' "$T/$CASE/run.out")" = "$(printf '%s\n' 'pass 1: go=again tests run 0' 'pass 2: go= tests run 1')" ] \
    || fail "once main moved the card did not go on to run its tests on its next pass: $(cat "$T/$CASE/run.out")"
}

# A last review with only P2 left must get to run even when main was already red. P1 still holds it.
t_mainreviewlast() {
  redholdsetup
  # shellcheck disable=SC2016 # expanded by fx_in
  redholdcard 'mainred c1 "a.test: one" a.test "$s"
    res=NO-GO last=1
    redholdwait() { echo held; }
    echo "[P1] a.txt:1 broken" > "$wt.review"
    mainredhold
    echo "[P2] a.txt:1 typo" > "$wt.review"' 1
  [ "$(grep -cx held "$T/$CASE/run.out")" = 1 ] && grep -qx 'pass 1: go= tests run 1' "$T/$CASE/run.out" ||
    fail "wrong wait after last review: $(tail "$T/$CASE/run.out")"
}

# Bug it catches: a card whose tests passed on the change it holds (testedhere()) skipped the wait, and went on to land
# on main's red commit. It waits as any card, its pass kept: its ready file holds the pass, so it stays.
t_mainredholdtested() {
  redholdsetup
  redholdwaits 'mainred c1 "a.test: one" a.test "$s"; testedhere() { return 0; }; echo "{\"issue\":7,\"tested\":true}" > "$wt.ready"'
  [ "$(grep '^pass' "$T/$CASE/run.out")" = "$(printf '%s\n' 'pass 1: go=again tests run 0' 'pass 2: go= tests run 0')" ] \
    || fail "the card with its pass did not wait for main and then go on: $(cat "$T/$CASE/run.out")"
  jq -e '.tested == true' "$FXWT.ready" >/dev/null 2>&1 || fail "the card lost the ready file that holds its pass while it waited: $(cat "$FXWT.ready" 2>&1)"
}

# Bug it catches: the wait taken for any card: with no main-red entry, the Test step starts as before, running its tests
# at once and waiting for nothing.
t_mainredholdnone() {
  redholdsetup
  redholdcard : 1
  [ "$(cat "$T/$CASE/run.out")" = 'pass 1: go= tests run 1' ] && [ ! -e "$T/$CASE/cards/c7.live" ] \
    || fail "with no main-red entry the card's tests did not run at once: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a main-red fix card (c7 here, named by its entry of an older commit) waited on the entry of another fix
# card for main's commit. The newer entry's card cannot take the slot beyond the card cap while c7 holds it, and both
# waited for good.
t_mainredholdfix() {
  redholdsetup
  redholdnow 'redtwo "$s"; n=0' "a fix card waited on another fix card's entry"
}

# Bug it catches (E6): every card of issue 0 went on at once, as a main-red fix card does, and with it a Tests page card
# and a land-branch card (issue 0 too, no entry names them), whose tests then failed on main's own failure. Only a card
# an entry names, or a Tests page card about a file main fails (t_mainredholdtests), is exempt: this card has issue 0
# and a branch, and waits for main to change as any card does.
t_mainredholdzero() {
  redholdsetup
  redholdwaits 'mainred c1 "a.test: one" a.test "$s"; n=0 br=feature'
  [ "$(grep '^pass' "$T/$CASE/run.out")" = "$(printf '%s\n' 'pass 1: go=again tests run 0' 'pass 2: go= tests run 1')" ] \
    || fail "a card of issue 0 that no entry names did not wait for main and then go on: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (follow-up of #1813): the fix a Foreman files for a red main is a Tests page card about the failing
# test file ($TACARDS; no entry of the main-red record names it), which the loop starts beyond the cap (pick.sh
# redtests()). It reached its test step and waited for main to change as any card: for its own repair, and for good when
# no other fix card comes. Card c7 of issue 0, the Foreman's Tests page card about a.test (foreman), with main failing
# a.test: one, runs its tests at once.
t_mainredholdtests() {
  redholdsetup
  redholdnow 'mainred c1 "a.test: one" a.test "$s"; n=0; mkdir -p "${TACARDS%/*}"; echo "{\"cards\": [{\"id\": \"t1\", \"file\": \"a.test\", \"title\": \"Tests page: a.test\", \"card\": \"c7\", \"foreman\": true}]}" > "$TACARDS"' \
    "the Tests page card c7 about a.test, with main failing a.test: one"
}

# Bug it catches: the exemption of t_mainredholdtests taken too wide or read loosely. redhere() for card c7, with main's
# entry failing `a.test: one` and the file b.test: only a Tests page card record that names c7 as its card now with one
# of those files, with a Foreman repair title and mark, lets it run. No record, an empty one, c7 about another file, another card about a.test, c7 only in an
# entry's earlier cards (was), a file that is a whole case name, c7 about a.test with no foreman mark, and a record that
# is not json each leave it waiting. Each record but the unmarked one has the foreman mark, so it waits for its own fault alone.
t_redheretests() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'cd "$R" || exit 8; LOOPFIX=1; s=$(git rev-parse "refs/heads/$BRANCH"); mkdir -p "${TACARDS%/*}"
    echo "{\"reds\": [{\"sha\": \"$s\", \"cases\": [{\"case\": \"a.test: one\"}, {\"case\": \"b.test\"}], \"card\": \"cfix\"}]}" > "$MAINRED"
    for r in none "{\"cards\": []}" "{\"cards\": [{\"file\": \"z.test\", \"title\": \"Tests page: z.test\", \"card\": \"c7\", \"foreman\": true}, {\"file\": \"a.test\", \"title\": \"Tests page: a.test\", \"card\": \"c8\", \"foreman\": true}]}" \
      "{\"cards\": [{\"file\": \"b.test\", \"title\": \"Tests page: b.test\", \"card\": \"c9\", \"was\": [\"c7\"], \"foreman\": true}]}" "{\"cards\": [{\"file\": \"a.test: one\", \"title\": \"Tests page: a.test: one\", \"card\": \"c7\", \"foreman\": true}]}" \
      "{\"cards\": [{\"file\": \"a.test\", \"title\": \"Tests page: a.test\", \"card\": \"c7\"}]}" "not json" \
      "{\"cards\": [{\"file\": \"z.test\", \"title\": \"Tests page: z.test\", \"card\": \"c8\"}, {\"file\": \"a.test\", \"title\": \"Tests page: a.test\", \"card\": \"c7\", \"foreman\": true}]}" "{\"cards\": [{\"file\": \"b.test\", \"title\": \"Tests page: b.test\", \"card\": \"c7\", \"foreman\": true}]}"; do
      if [ "$r" = none ]; then rm -f "$TACARDS"; else printf "%s\n" "$r" > "$TACARDS"; fi
      if redhere c7 > /dev/null; then echo "waits: $r"; else echo "runs: $r"; fi
    done'
  [ "$(grep -c '^waits: ' "$T/$CASE/run.out")" = 7 ] && [ "$(grep -c '^runs: ' "$T/$CASE/run.out")" = 2 ] \
    && [ "$(tail -n 2 "$T/$CASE/run.out" | cut -d: -f1 | tr '\n' ' ')" = 'runs runs ' ] \
    || fail "redhere c7 with main failing a.test: one and b.test, for each Tests page card record (none, empty, c7 on z.test and c8 on a.test, c7 only in was, a case name as file, c7 on a.test unmarked, not json; then c7 on a.test, c7 on b.test): not the first seven waiting and the last two running: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (E7): a run limited by --only (ONLY) started no fix card (pick.sh; run.sh redfix()) and its loop lets no
# second one start, yet its card waited on main's open entry for a fix that never came. In that run it starts its tests.
t_mainredholdonly() {
  redholdsetup
  redholdnow 'mainred c1 "a.test: one" a.test "$s"; ONLY="[7]"' "a card of a run limited by --only waited for a fix card that run cannot start"
}

# Bug it catches: a card waited on an entry whose fix card landed, a red main that no longer is one.
t_mainredholdlanded() {
  redholdsetup
  redholdnow 'mainred c1 "a.test: one" a.test "$s"; jq -c ".reds[0].card = \"cfix\"" "$MAINRED" > "$MAINRED.new" && mv "$MAINRED.new" "$MAINRED"; append "$(line cfix 0 landed ok "{}")"' \
    "the card waited on an entry whose fix card landed"
}

# Bug it catches: a card that has given way GIVEWAY times kept its claim (giveway() refused to give it up), so it ran its
# tests on red main, and they failed there on main's cases. It now gives its files way for the wait (giveway() red), so
# the fix card of main's commit that needs them is not held up, and waits for main as any card does. Its claim, with
# gave at 3 and settle() stubbed, is away after the wait: nothing claimed it again.
t_mainredholdclaim() {
  redholdsetup
  redholdwaits 'mainred c1 "a.test: one" a.test "$s"; echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":true,\"gave\":3}" > "$wt.claim"'
  [ "$(jq -c '[.held, .away]' "$FXWT.claim" 2>&1)" = '[false,true]' ] \
    || fail "a card that had given way 3 times kept its claim while it waited for main: $(cat "$FXWT.claim" 2>&1)"
}

# Bug it catches: a card that had given way GIVEWAY times, whose tests then failed only on cases that fail on main too,
# waited for main to change in cardfailed() with its claim held, as giveway() refused it: the main-red fix card that
# needs the same files waited at its claim, and nothing freed either. cardfailed() runs its main route, each step
# around the wait stubbed: mainwaited() prints the claim as the wait starts, and settle() stops the card.
# MUTWHY is left unset, as in pretest() before any mutation check ran: cardfailed() read it bare and set -u ended it.
t_mainredfailclaim() {
  # shellcheck disable=SC2034 # FXWT is read by fx_in, a fix card's worktree; this case has none
  local FXWT=$T/$CASE/none
  setup '[]'
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'c=c7 n=7 wt=$T/$CASE/c7 rc=1 own="" sec=1 mainsec=0 br="" sprompt="" issue=""
    echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":true,\"gave\":3}" > "$wt.claim"
    depsmissing() { :; }; voidrun() { return 1; }; testfails() { :; }; testroute() { echo main; }
    verdicts() { echo "{\"mainRun\":{\"sha\":\"abc\"},\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"main\"}]}"; }
    record() { :; }; failline() { :; }; testrulespass() { :; }; began() { :; }; redbrief() { :; }; settle() { return 1; }
    mainwaited() { echo "waits with claim $(jq -c "[.held, .away]" "$wt.claim")"; }
    cardfailed || :'
  grep -qx 'waits with claim \[false,true\]' "$T/$CASE/run.out" \
    || fail "cardfailed of a card at the give-way limit whose failed case fails on main waited with its claim held: $(tr '\n' '|' < "$T/$CASE/run.out")"
}

# Fix card cfix of the entry for main's commit lands (the entry then holds main red no more), run from a case's stubs.
redclose() { jq -c '.reds[0].card = "cfix"' "$MAINRED" > "$MAINRED.new" && mv "$MAINRED.new" "$MAINRED"; append "$(line cfix 0 landed ok "{}")"; }
# The stubs around settle() for a card at its claim, run in fx_in's shell: it waits on card c8 until the case frees it
# with $T/$CASE/free; a run of its own tests writes a line to $T/$CASE/own.
redsettlestubs() {
  claim() { [ -e "$T/$CASE/free" ] || echo "{\"on\":\"c8\",\"paths\":[\"a.txt\"]}"; }; began() { :; }; capowed() { :; }
  checks() { return 0; }; tests() { echo own >> "$T/$CASE/own"; return 0; }; record() { :; }; testrulespass() { :; }
  testrec() { echo "{}"; }; firstrun() { echo "{}"; }; slowrec() { echo "{}"; }; slowtests() { :; }
}

# Bug it catches (E10, E11): main moved past the red commit while the card waited at its claim for a card that changes the
# same lines (the repair landed on other files), and settle() ran the card's own tests on its worktree, still on the red
# commit, before the fit onto main: they failed on the old failure. The entry for that commit is in the record still, its fix
# card landed, so the card waits out the claim with no run, is fitted onto main, and keeps its ready file (it has no pass to
# keep: a run after the fit marks that file). Real settle(), the real git.
t_mainredholdbase() {
  local first
  redholdsetup
  # shellcheck disable=SC2016 # run by fx_in's eval
  ( fx_in 'cd "$R"; LOOPFIX=1 LIVE=0.1 waitsec=0 mainsec=0 parsecheck="" behind="[]"; s=$(git rev-parse "refs/heads/$BRANCH")
      mainred c1 "a.test: one" a.test "$s"; redclose; git commit -q --allow-empty -m "the repair lands"
      echo "{\"issue\":7}" > "$FXWT.ready"; redsettlestubs
      settle c7 7 "$FXWT" prompt land "{}"; echo "settle $? at $(git -C "$FXWT" rev-parse HEAD) of main $(git rev-parse "refs/heads/$BRANCH")"' ) & first=$!
  wait_until "[ -e '$FXWT.idle' ] || [ -e '$T/$CASE/own' ]" 'cat "$T/$CASE/run.out"' || fail "the card's wait did not start: $(cat "$T/$CASE/run.out" 2>/dev/null)"
  [ ! -e "$T/$CASE/own" ] || fail "a card waiting at its claim ran its tests on its worktree, which is on the red commit, after main moved past it"
  : > "$T/$CASE/free"
  wait "$first"
  [ ! -e "$T/$CASE/own" ] && grep -Eq '^settle 0 at ([0-9a-f]+) of main \1$' "$T/$CASE/run.out" \
    || fail "the card was not fitted onto main with no test run once its claim was free: $(cat "$T/$CASE/run.out" 2>/dev/null)"
  jq -e '.issue == 7' "$FXWT.ready" >/dev/null 2>&1 || fail "the card lost its ready file while it waited at its claim: $(cat "$FXWT.ready" 2>&1)"
}

# What the card does once main has moved, in t_mainredholdstale: it waits on card c8's claim (settle() writes its live
# record, then <worktree>.idle at the end of a look that found nothing to run); its tests have not run yet; c8 lets go.
redstalewait() {
  wait_until "grep -qs 'waiting on card c8' '$T/$CASE/cards/c7.live' && [ -e '$FXWT.idle' ]" 'cat "$T/$CASE/run.out"' \
    || fail "the card did not wait on the claim of card c8 once main moved: $(cat "$T/$CASE/run.out" 2>/dev/null)"
  [ ! -e "$T/$CASE/own" ] || fail "the card ran its tests, on the worktree of the red commit, while it waited on a claim after main moved: $(cat "$T/$CASE/own")"
  : > "$T/$CASE/free"
}

# Bug it catches (E8, E11): main moved while the card waited, and the card went on to settle() for its claim with its
# worktree still on the red commit and its ready file untested. settle() ran the card's own tests there (main is no
# longer red at its commit, so redhere() let them): they failed on the old failure, before the fit onto main. Taking
# the ready file away to stop that run left the card's pass after the wait unmarked (tested() marks a file that
# exists), so it was not ready to land. It waits out card c8's claim with no run, is fitted onto main, and its tests run
# there and mark its ready file. Real settle() and mainredhold(), the real git; the claim of c8 stands until the case
# frees it.
t_mainredholdstale() {
  local -x REALSETTLE=1 # read by redholdcard(): the real settle(), not its stub
  redholdsetup
  redholdwaits 'mainred c1 "a.test: one" a.test "$s"
      claim() { [ -e "$T/$CASE/free" ] || echo "{\"on\":\"c8\",\"paths\":[\"a.txt\"]}"; }; began() { :; }; capowed() { :; }
      record() { :; }; testrulespass() { :; }; testrec() { echo "{}"; }; firstrun() { echo "{}"; }; slowrec() { echo "{}"; }; slowtests() { :; }
      tests() { git -C "$wt" rev-parse HEAD >> "$T/$CASE/own"; return 0; }' redstalewait
  [ "$(grep '^pass' "$T/$CASE/run.out")" = "$(printf '%s\n' 'pass 1: go=again tests run 0' 'pass 2: go= tests run 1')" ] \
    || fail "once main moved and the claim was free the card did not run its tests once: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/own")" = "$(git -C "$R" rev-parse HEAD)" ] \
    || fail "the card's tests did not run on main as it is now: $(cat "$T/$CASE/own"), main: $(git -C "$R" rev-parse HEAD)"
  jq -e '.tested == true' "$FXWT.ready" >/dev/null 2>&1 \
    || fail "the card's ready file was lost while it waited, so its pass after the wait was not marked: $(cat "$FXWT.ready" 2>&1)"
}

# Bug it catches (E9): `land-branch`, which runs no loop and may be landing the very repair of main, waited for main to
# change as any card does, and so would a card of a run of a number of cards (`run 1`) once its picks are spent: no fix card
# starts, and the wait never ends. cardrun() marks (LOOPFIX) only a card of a loop with no limit on its picks; without the
# mark the card runs its tests at once, with the entry for main's commit open and no fix card of it running.
t_mainredholdnoloop() {
  redholdsetup
  redholdnow 'mainred c1 "a.test: one" a.test "$s"; unset LOOPFIX' "a card that no loop with no limit on its picks runs waited for main"
}

# What a card sees in LOOPFIX when the loop's pick turn (turnpick(), with run()'s variables as t_locklimit sets them for a
# turn with room below the cap) starts it with <picks left> in run()'s `left`; the real cardrun(), card() only says.
redpickmark() { # <picks left>
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'mkdir -p "$CARDS"; card() { echo "loopfix=${LOOPFIX:-none}"; }
    asking=1 urgent="" red="" building=0 cap=3 left='"$1"' pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=(); turnpick; wait'
  # The marks the cards were started with: run.out also holds the loop log (the release limit's reason, rellimit()).
  MARKS=$(grep '^loopfix=' "$T/$CASE/run.out")
}
# Bug it catches (E9): the mark never reached a card, or reached each card of a run of a number of cards: with no limit
# on its picks the loop starts a fix card whenever main is red, so its cards wait for it.
t_mainredholdunlimited() {
  redpickmark -1
  [ "$MARKS" = 'loopfix=1' ] || fail "a card of a loop with no limit on its picks was not marked: $(cat "$T/$CASE/run.out")"
}
# Bug it catches (E9): a card of `run 1` waited for a fix card its loop cannot pick once its one pick is spent.
t_mainredholdlimited() {
  redpickmark 1
  [ "$MARKS" = 'loopfix=none' ] || fail "a card of a loop with a limit on its picks was marked: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h6260ca1551af. Bug it catches: with main moved since the card's failed run, mainwait() ran its first
# run on main (mainprobe(), which can wait long for another card's probe lock) before it wrote its first wait record,
# so health, which reads that record (mainwaits), listed the card as stuck. The real mainwait(); mainprobe() is
# stubbed to print the card's live record as the probe starts, then fail, which ends the wait.
t_mainwaitfirst() {
  setup '[]'; mkdir -p "$T/$CASE/cards"; echo '{"reds": []}' > "$ST/mainred.json"
  fx_in 'cd "$R" || exit 8; probelet() { :; }
    mainprobe() { m=null; jq -r .action "$CARDS/c7.live" 2>&1 || echo "no live record"; return 1; }
    mainwait "$CARDS/c7" 0000000000000000000000000000000000000000 "a.test: one"'
  [ "$(cat "$T/$CASE/run.out")" = 'waiting for main to change: a.test: one fail on main at 000000000000 too' ] \
    || fail "mainwait (main moved past 0000) had no wait record as its first run on main began: $(cat "$T/$CASE/run.out")"
}

# A timeout on a new commit used to leave the card asleep until main moved again.
t_mainwaittimeout() {
  setup '[]'; mkdir -p "$T/$CASE/cards"; echo '{"reds":[]}' > "$ST/mainred.json"
  fx_in 'cd "$R" || exit 8
    mainprobe() {
      sha=$(git rev-parse HEAD); m=null; hits=[]; cf=[]; echo "$sha" > "$STUB/probed"
      mf="{\"files\":[{\"file\":\"a.test\",\"cases\":[{\"name\":\"one\",\"timedOut\":true}]}]}"
    }
    sleep() { exit 7; }
    mainwait "$CARDS/c7" old "a.test: one"
    [ "$(cat "$STUB/probed")" = "$(git rev-parse HEAD)" ]'
  [ "$RC" = 0 ] || fail "mainwait kept waiting on a timeout: $(cat "$T/$CASE/run.out")"
}

# redhere() for card c7 after <commands>, with main's commit in s and the main-red record and the Tests page record in
# place; prints "<label>: waits" or "<label>: runs" for each `ask <label>` the commands make.
redask() { # <commands>
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'cd "$R" || exit 8; s=$(git rev-parse "refs/heads/$BRANCH"); mkdir -p "${TACARDS%/*}"
    ask() { if redhere c7 > /dev/null; then echo "$1: waits"; else echo "$1: runs"; fi; }
    '"$1"
}

# Bug it catches: a card of `run 2`, of a run limited by --only or of land-branch (no LOOPFIX, or ONLY) ran its tests on
# red main while the fix card of main's commit was running: the run failed on main's own case. It waits while that fix
# card is open and its process alive, and runs once the fix card is blocked, as no loop is sure to start it again.
t_mainredholdlive() {
  redask 'echo "{\"reds\": [{\"sha\": \"$s\", \"cases\": [{\"case\": \"a.test: one\"}], \"card\": \"cfix\"}]}" > "$MAINRED"
    append "$(line cfix 0 worktree ok "{\"pid\": $$, \"started\": \"$(p_started $$)\"}")" || exit 8
    (unset LOOPFIX; ask numbered); (LOOPFIX=1 ONLY="[7]"; ask only)
    append "$(line cfix 0 blocked ok "{}")" || exit 8
    (unset LOOPFIX; ask blocked)'
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = 'numbered: waits only: waits blocked: runs ' ] \
    || fail "redhere with the fix card of main's commit running, then blocked, for a card of run 2 and of --only: not waits, waits, then runs: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: `conveyor.sh shut <fix card>` wrote a closed line, which redopen() reads as done, so a card started its
# tests on main still red at that commit. A fix card shut by hand holds as an open one does; one closed as already done
# (its cases passed on main: bugproof.sh redclosed()) holds no more.
t_mainredholdshut() {
  redask 'LOOPFIX=1; echo "{\"reds\": [{\"sha\": \"$s\", \"cases\": [{\"case\": \"a.test: one\"}], \"card\": \"cfix\"}]}" > "$MAINRED"
    append "$(line cfix 0 closed ok "{\"reason\": \"$OWNSHUT\"}")" || exit 8; ask shut
    jq -c ".reds[0].card = \"cdone\"" "$MAINRED" > "$MAINRED.new" && mv "$MAINRED.new" "$MAINRED" || exit 8
    append "$(line cdone 0 closed ok "{\"reason\": \"failed on main, then passed its one run alone on main: closed as already done\"}")" || exit 8; ask done'
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = 'shut: waits done: runs ' ] \
    || fail "redhere with the fix card shut by the owner, then closed as already done: not waits, then runs: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the Foreman's fix for a failure of an older red commit (a.test, whose entry's fix card is still open)
# waited on the entry of main's commit now (b.test): redhere() read the Tests page exemption against that entry alone.
t_mainredholdolder() {
  redask 'LOOPFIX=1; git commit -q --allow-empty -m newer || exit 8; old=$s; s=$(git rev-parse "refs/heads/$BRANCH")
    echo "{\"reds\": [{\"sha\": \"$old\", \"cases\": [{\"case\": \"a.test: one\"}], \"card\": \"cold\"}, {\"sha\": \"$s\", \"cases\": [{\"case\": \"b.test: two\"}], \"card\": \"cnew\"}]}" > "$MAINRED"
    echo "{\"cards\": [{\"file\": \"a.test\", \"title\": \"Tests page: a.test\", \"card\": \"c7\", \"foreman\": true}]}" > "$TACARDS"; ask older'
  [ "$(cat "$T/$CASE/run.out")" = 'older: runs' ] || fail "the Tests page card for the older entry's a.test waited on the entry of main's commit: $(cat "$T/$CASE/run.out")"
}
