#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the push address of `conveyor.sh push-anyway` (quickaddr(), lib/pushanyway.sh): it works only with one
# address for fetch and push, read in the worktree that the push is made from. And the cases for which
# pushanyway.test.sh has no room: the suite of Push landed after a Push anyway, main that cannot be read, and the Foreman
# after a Push anyway that failed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/engine.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushanyway.sh"

# Bugs it catches: the push goes to a repository that is behind the one git fetches from, by remote.<name>.pushurl or by a
# second address that git's settings give the push worktree alone, and the private name in a commit that only that one
# lacks was sent unread; or the refusal ended the push that runs, here in its hook, or took its worktree away.
t_anywaypushurl() {
  local tip old sent out rc at hold evp push origin=$T/$CASE/origin behind=$T/$CASE/behind
  psfix; paterms
  old=$(git -C "$R" rev-parse HEAD)
  psland 1 lib/names.txt 'written by Zed'; sent=$tip
  git -C "$R" push -q --no-verify origin "$tip:refs/heads/main" && git clone -q --bare "$origin" "$behind" && git -C "$behind" update-ref refs/heads/main "$old" \
    && git -C "$R" config remote.origin.pushurl "$behind" || fail "no push repository"
  psland 2 lib/names.txt 'written by no one'
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"only with one address for fetch and push"*"another address"* ]] && [ "$(git -C "$behind" rev-parse refs/heads/main)" = "$old" ] \
    || fail "a push address that git does not fetch from was not refused with the reason (exit $rc): $out"
  git -C "$R" config --unset remote.origin.pushurl
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  pahook "echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold")"
  pushnow 'push c2 2' & push=$!
  ev_wait at || fail "the hook did not start: $(paout)"
  git config -f "$STUB/two" remote.origin.pushurl "$(git -C "$R" remote get-url origin)" && git config -f "$STUB/two" --add remote.origin.pushurl "$behind" \
    && git -C "$R" config "includeIf.gitdir:**/worktrees/push.path" "$STUB/two" || fail "no setting for the push worktree"
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"more than one address"* && $out != *"$behind"* ]] && [ "$(ftorigin)" = "$sent" ] && [ "$(git -C "$behind" rev-parse refs/heads/main)" = "$old" ] \
    || fail "a second address of the push worktree was not refused with the reason (exit $rc): $out"
  echo 1 1<> "$hold"; wait "$push"
  [ "$(ftorigin)" = "$tip" ] && [ -z "$(st 'select(.step == "push")')" ] || fail "the refused press ended or broke the push that ran: $(st 'select(.step == "push")') $(paout)"
}
# Bug it catches: the push address changed after the privacy scan, and the worker, which takes a scan of the same commit as
# done, sent the new repository a commit with a private name that the scan had passed over, as the old one holds it. The
# setting is changed right after the press's two checks.
t_anywayaddrlate() {
  local tip old behind=$T/$CASE/behind
  psfix; paterms; old=$(ftorigin)
  psland 1 lib/names.txt 'written by Zed'
  git -C "$R" push -q --no-verify origin "$tip:refs/heads/main" && git clone -q --bare "$T/$CASE/origin" "$behind" && git -C "$behind" update-ref refs/heads/main "$old" || fail "no second repository"
  psland 2 lib/names.txt 'written by no one'
  # shellcheck disable=SC2016 # run in the command's shell
  BEHIND=$behind pashell 'eval "orig_$(declare -f anywaystop)"
    anywaystop() { orig_anywaystop "$@" && git config remote.origin.pushurl "$BEHIND"; }
    pushanyway' > "$T/$CASE/press.out" 2>&1 || fail "the press failed: $(paout)"
  paended
  [ "$(git -C "$behind" rev-parse refs/heads/main)" = "$old" ] && [[ $(st 'select(.step == "push") | .reason') == *"changed after the privacy scan"* ]] && [ -z "$(st 'select(.step == "pushed" and .card == "c2")')" ] \
    || fail "a repository that the scan did not read got the commits, or the reason is not in the push line: $(st 'select(.step == "push" or .step == "pushed")') $(paout)"
}
# Bug it catches: origin could not be fetched, its old copy here held the landing that origin had lost, and the press said
# that nothing waits.
t_anywaynofetch() {
  local tip old out rc
  psfix; old=$(ftorigin)
  psland 1 lib/a.txt x
  git -C "$R" push -q --no-verify origin "$tip:refs/heads/main" && git -C "$T/$CASE/origin" update-ref refs/heads/main "$old" && mv "$T/$CASE/origin" "$T/$CASE/away" || fail "no unreachable origin"
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"what waits for a push is not known: the fetch of origin/main failed"* && $out != *"no landed commit"* ]] && jq -e '.why | contains("the fetch of origin/main failed")' "$ST/pushlast" > /dev/null \
    || fail "the failed fetch is not the reason (exit $rc): $out"
}
# Bug it catches: the full suite of Push landed could not start a file for want of temporary space, and that file was left
# off the record of the tests that Push anyway skipped.
t_anywayunrun() {
  local tip
  psfix; tune '.push.check = false'
  ftflakynotrun
  psland 1 skip.test x
  loop full-test push > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ftended 1
  [ "$(jq -r .state "$ST/fulltest.jsonl")" = failed ] || fail "the suite did not fail: $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log")"
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed after the suite: $(paout)"
  paended
  [ "$(ftorigin)" = "$tip" ] && [[ $(paskips) == *" / skip.test" ]] || fail "the file that did not start is not on record: $(paskips) $(jq -c . "$ST/fulltest.jsonl") $(paout)"
}
# As t_anywayunrun, for a suite that Push anyway ends while it runs its failed case again: its logs are then of that rerun.
# Its runner ended early and named no result for lib/b.test.sh. The suite's process is the one under way at the press.
t_anywayunrunstop() {
  local tip at hold evp
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  pafull "[ -z \"\${CONVEYOR_TEST_RERUN:-}\" ] || { echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold"); }
printf '%s\n' 'TESTRUN files=3' '-- ok a.test.sh' '== lib/a.test.sh' '-- FAIL lib/a.test.sh' >> \"\$CONVEYOR_TEST_LOG/run.log\"; exit 1" '.push.check = false'
  psland 1 lib/a.test.sh 'exit 1'; psland 2 lib/b.test.sh 'exit 0'
  loop full-test push > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ev_wait at || fail "the failed file did not run again: $(cat "$ST/fulltest.jsonl.log")"
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed beside the suite: $(paout)"
  paended
  [ "$(ftorigin)" = "$tip" ] && [ "$(paskips)" = "$tip owner lib/a.test.sh / lib/b.test.sh" ] || fail "the file that the stopped suite did not run is not on record: $(paskips) $(paout)"
}
# Bug it catches: the address is one relative path, which names the repository beside the checkout for the fetch and the
# one beside the push worktree for the push, so the two looked the same and the scan read what the wrong one lacks.
t_anywayrelative() {
  local tip old out rc beside=$T/$CASE/cards/origin
  psfix; paterms
  old=$(git -C "$R" rev-parse HEAD)
  psland 1 lib/names.txt 'written by Zed'
  git -C "$R" push -q --no-verify origin "$tip:refs/heads/main" && mkdir -p "${beside%/*}" && git clone -q --bare "$T/$CASE/origin" "$beside" \
    && git -C "$beside" update-ref refs/heads/main "$old" && git -C "$R" remote set-url origin ../origin && git -C "$R" fetch -q || fail "no relative address"
  psland 2 lib/names.txt 'written by no one'
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"is a relative path"* ]] && [ "$(git -C "$beside" rev-parse refs/heads/main)" = "$old" ] || fail "a relative push address was not refused with the reason (exit $rc): $out"
}
# Bugs it catches: Push landed ran the file that Push anyway skipped, though no landing changed it, and its failure held
# the push; the file ran once more alone or filed an issue; or the file still held no push after a landing changed it.
t_anywaylanded() {
  local tip any
  psfix
  psland 1 lib/a.test.sh 'exit 1'
  pushnow 'push c1 1'
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed after a failed push: $(paout)"
  paended
  # A suite that does not read the list runs the file all the same. The command for changed tests selects it too.
  pafull 'echo run >> "$STUB/suites"; echo TESTRUN files=2; echo "-- ok a.test.sh"; echo "== lib/a.test.sh"; echo "-- FAIL lib/a.test.sh"; exit 1' \
    '.test.command = "echo lib/a.test.sh > \"$CONVEYOR_TEST_LIST\""'
  psland 2 lib/b.txt x
  loop full-test push > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ftended 1
  [ "$(ftorigin)" = "$tip" ] && [ "$(cat "$STUB/suites")" = run ] && [ "$(jq -r '"\(.state) \(.pushed.ok) \(.cases | map("\(.case) \(.why) \(.issue)") | join(","))"' "$ST/fulltest.jsonl")" = 'failed true lib/a.test.sh Push anyway skipped this file: not run again null' ] \
    || fail "the skipped file held Push landed, or ran again: $(cat "$STUB/suites" "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log")"
  # One that reads it is given the file there, and not among the files to run again, though it failed in the last suite.
  pafull '[ "$(cat "$CONVEYOR_SUITE_CACHED")" = lib/a.test.sh ] && ! grep -qx lib/a.test.sh "$CONVEYOR_SUITE_FILES" && echo TESTRUN files=1 && echo "-- ok a.test.sh"' .
  psland 3 lib/c.txt x
  loop full-test push > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ftended 2
  any=$tip
  [ "$(ftorigin)" = "$tip" ] && [ "$(tail -n 1 "$ST/fulltest.jsonl" | jq -r .state)" = passed ] || fail "the suite was not told to leave the skipped file out: $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log")"
  pafull '[ -z "${CONVEYOR_SUITE_CACHED:-}" ] && echo TESTRUN files=1; echo "== lib/a.test.sh"; echo "-- FAIL lib/a.test.sh"; exit 1' .
  psland 4 lib/a.test.sh 'exit 1 # changed'
  loop full-test push > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ftended 3
  [ "$(ftorigin)" = "$any" ] && [ "$(tail -n 1 "$ST/fulltest.jsonl" | jq -r '"\(.state) \(.pushed)"')" = 'failed null' ] || fail "a skipped file that a landing changed and that fails was pushed: $(tail -n 1 "$ST/fulltest.jsonl")"
}
# Nothing was pushed past <commit>, as main could not be read, and <text>, from the last push's result or its log, says so.
# The records are writable again.
paunread() { # <commit that origin holds> <text>
  chmod u+w "$ST/cards.jsonl"
  [ "$(ftorigin)" = "$1" ] && [ ! -e "$ST/pushing" ] && jq -e '.by == "anyway" and .ok == false' "$ST/pushlast" > /dev/null && [[ $2 == *"main could not be read"* ]] \
    || fail "a commit that the two checks did not read was sent, or the reason is not shown: $(cat "$ST/pushlast") $(paout)"
}
# Bug it catches: a card landed after the press had checked main, the worker could not read main under the records' lock,
# and it sent the newest commit, with a private name, unchecked. The press is held between the two.
t_anywayunread() {
  local tip evp go press old
  psfix; paterms; old=$(ftorigin)
  psland 1 lib/a.txt x
  ev_open stopped; ev_pipe go; go=$evp
  # shellcheck disable=SC2016 # run in the command's shell
  pashell 'eval "orig_$(declare -f anywaystop)"
    anywaystop() { orig_anywaystop "$@" || return; ev_signal stopped; read -r _ <> '"$(printf %q "$go")"'; }
    pushanyway' > "$T/$CASE/press.out" 2>&1 & press=$!
  ev_wait stopped || fail "push-anyway did not get to the stop: $(paout)"
  psland 2 lib/names.txt 'written by Zed'
  chmod a-w "$ST/cards.jsonl" || fail "the card records could not be made read-only"
  echo 1 1<> "$go"; wait "$press" || fail "the press failed: $(paout)"
  paended
  paunread "$old" "$(jq -r .why "$ST/pushlast")"
}
# Bug it catches: the remote refused the push, main took its commit in a merge, main could then not be read, and the merge
# was sent unchecked. Another clone pushes, and the records are made read-only, right before and after the merge's fetch.
t_anywayunreadmerge() {
  local tip other=$T/$CASE/other theirs
  psfix
  psland 1 lib/a.txt x
  git clone -q "$T/$CASE/origin" "$other" && echo y > "$other/other.txt" && git -C "$other" add other.txt && git -C "$other" -c user.name=t -c user.email=t@example.com commit -qm other \
    && theirs=$(git -C "$other" rev-parse HEAD) || fail "no other clone"
  # shellcheck disable=SC2016 # run in the command's shell
  OTHER=$other pashell 'eval "orig_$(declare -f pushtested)"; eval "orig_$(declare -f theirs)"
    pushtested() { orig_pushtested "$@" || return; [ -e "$STUB/sent" ] || { git -C "$OTHER" push -q origin HEAD:main && : > "$STUB/sent"; }; }
    theirs() { orig_theirs "$@" && chmod a-w "$STATE" && : > "$STUB/merged"; }
    pushanyway' > "$T/$CASE/press.out" 2>&1 || fail "the press failed: $(paout)"
  paended
  [ -e "$STUB/merged" ] || fail "main did not take the remote's commit: $(paout)"
  paunread "$theirs" "$(cat "$ST/pushanyway.log")"
}
# Bug it catches: a Push anyway that failed outside Conveyor's tests, as its pull request could not be opened, was passed
# over, and the older push that failed on a test let the Foreman skip the tests again.
t_anywayforemanpr() {
  local tip out rc
  psfix; la_prstub; tune '.push.landAs = "pr"'
  psland 1 lib/a.test.sh 'exit 1'
  pushnow 'push c1 1'
  [ "$(st 'select(.step == "push") | "\(.result) \(.failedChecks)"')" = 'fail ["lib/a.test.sh"]' ] || fail "the push before it did not fail on its test file: $(paout)"
  mv "$STUB/gh" "$STUB/gh.prs"
  # stub: a token that may not open a pull request, which the shared gh has no answer for
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1 $2" != "pr create" ] || { echo "HTTP 403" >&2; exit 1; }' 'exec "$STUB/gh.prs" "$@"' > "$STUB/gh" && chmod +x "$STUB/gh" || fail "no gh"
  CONVEYOR_FOREMAN=1 loop push-anyway --why 'the test is wrong' > "$T/$CASE/any.out" 2>&1 || fail "the Foreman's first press was refused: $(paout)"
  paended
  [ "$(st 'select(.step == "push") | "\(.result) \(.kind) \(.stage)"' | tail -n 1)" = 'fail transport anyway' ] || fail "the pull request did not fail: $(st 'select(.step == "push")') $(paout)"
  out=$(CONVEYOR_FOREMAN=1 loop push-anyway --why 'the test is wrong' 2>&1); rc=$?
  paended
  [ "$rc" = 2 ] && [[ $out == *"did not fail on a test file in Conveyor's own push tests"* ]] || fail "the Foreman skipped the tests after a push that failed outside them (exit $rc): $out"
  # The owner's press still works then, and still records the file that the older push failed on.
  # stub: puts the fixture's own gh back, which opens the pull request
  mv "$STUB/gh.prs" "$STUB/gh"
  out=$(loop push-anyway 2>&1) || fail "the owner's press was refused: $out"
  paended
  [ "$(st 'select(.step == "pushed") | .testsSkipped')" = owner ] && [ "$(paskips | tail -n 1)" = "$tip owner lib/a.test.sh / " ] || fail "the owner's press did not push, or lost the failed file: $(paskips) $(paout)"
}
# Bug it catches: a push after the one that failed on a test ended with no line in the card records, so that older failure
# was still the last one there, and the Foreman skipped the tests. First the loop's push, as the records could not be
# written, with a next push that runs its tests at the press; then a Push anyway that sent the branch and could not lock
# the pull request.
t_anywayforemanunrecorded() {
  local tip out rc at go evp push
  psfix; la_prstub; tune '.push.landAs = "pr"'
  ev_open at; ev_pipe at; at=$evp; ev_pipe go; go=$evp
  psland 1 lib/a.test.sh "[ ! -e \"\$STUB/hold\" ] || { echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$go"); }; exit 1"
  paforeman() { # <what the last push was>
    out=$(CONVEYOR_FOREMAN=1 loop push-anyway --why 'the test is wrong' 2>&1); rc=$?
    paended
    [ "$rc" = 2 ] && [[ $out == *"did not fail on a test file in Conveyor's own push tests"* ]] || fail "the Foreman skipped the tests after $1 (exit $rc): $out $(paout)"
  }
  pushnow 'push c1 1'
  # shellcheck disable=SC2016 # run in the engine's shell, which needs the records writable as it starts
  pushnow 'chmod a-w "$STATE"; push c1 1'; chmod u+w "$ST/cards.jsonl"
  grep -q 'has no line in the card records' "$T/$CASE/push.out" && [ "$(st 'select(.step == "push") | .failedChecks[0]')" = lib/a.test.sh ] || fail "not one recorded push that failed on its test file: $(st 'select(.step == "push")') $(paout)"
  paforeman 'a push that could not write its line'
  : > "$STUB/hold"; pushnow 'push c1 1' & push=$!
  ev_wait at || fail "the next push did not run its test: $(paout)"
  paforeman 'a push that could not write its line, while the next one runs'
  rm "$STUB/hold"; echo 1 1<> "$go"; wait "$push"
  : >> "$ST/landingpr.json.lock"; chmod a-w "$ST/landingpr.json.lock"
  out=$(loop push-anyway 2>&1) || fail "the owner's press was refused: $out"
  paended; chmod u+w "$ST/landingpr.json.lock"
  grep -q 'cannot lock the landing pull request' "$ST/pushanyway.log" && [ "$(st 'select(.step == "push") | .failedChecks[0]' | tail -n 1)" = lib/a.test.sh ] && [ -z "$(st 'select(.step == "pushed")')" ] \
    || fail "the press did not end with no line after the failed test: $(st 'select(.step | startswith("push"))') $(paout)"
  paforeman 'a Push anyway that could not lock the pull request'
}
# c1's push failed on its test. Its next push passes that test and is in its pre-push hook, which then fails: $push, and
# hold to let the hook end.
pahookpush() {
  local at evp
  ev_open at; ev_pipe at; at=$evp; ev_pipe hold; hold=$evp
  psland 1 lib/a.test.sh '[ -e "$STUB/pass" ]'
  pushnow 'push c1 1'
  [ "$(st 'select(.step == "push") | "\(.result) \(.failedChecks)"')" = 'fail ["lib/a.test.sh"]' ] || fail "the first push did not fail on its test file: $(paout)"
  : > "$STUB/pass"
  pahook "echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold"); echo 'FAILED lint'; exit 1"
  pushnow 'push c1 1' & push=$!
  ev_wait at || fail "the hook did not start: $(paout)"
}
# Bug it catches: the Foreman was let through by an older test failure, the push that ran meanwhile failed in its pre-push
# hook during the two checks, and the tests were skipped all the same. That push ends right after the checks.
t_anywayforemanlate() {
  local tip hold push rc
  psfix; pahookpush
  # shellcheck disable=SC2016 # run in the command's shell
  CONVEYOR_FOREMAN=1 HOLD=$hold pashell 'eval "orig_$(declare -f anywaystop)"
    anywaystop() { echo 1 1<> "$HOLD"; flock "$PUSHED.lock" true; orig_anywaystop "$@"; }
    pushanyway --why "the test is wrong"' > "$T/$CASE/press.out" 2>&1; rc=$?
  wait "$push"; paended
  [ "$(st 'select(.step == "push") | "\(.result) \(.kind)"' | tail -n 1)" = 'fail check' ] || fail "the push did not fail in its hook: $(st 'select(.step == "push")') $(paout)"
  [ "$rc" = 2 ] && [[ $(paout) == *"did not fail on a test file in Conveyor's own push tests"* ]] && [ "$(ftorigin)" != "$tip" ] || fail "the Foreman skipped the tests after a newer hook failure (exit $rc): $(paout)"
}
# Bug it catches: the second look at the last push took the push that the press itself had just stopped for the last one,
# and the Foreman could not end a push that runs.
t_anywayforemanstops() {
  local tip hold push
  psfix; pahookpush
  CONVEYOR_FOREMAN=1 loop push-anyway --why 'the test is wrong' > "$T/$CASE/any.out" 2>&1 || fail "the Foreman's press was refused: $(paout)"
  wait "$push"; paended
  [ "$(ftorigin)" = "$tip" ] && [ "$(st 'select(.step == "push") | .result' | tail -n 1)" = stopped ] && [ "$(st 'select(.step == "pushed") | .testsSkipped')" = Foreman ] || fail "the Foreman's press did not stop the push and push: $(st 'select(.step | startswith("push"))') $(paout)"
}
# Bug it catches: the press read the push address in the push worktree while the push that runs made its own, so one took
# the other's away and that push failed. The press is held with the worktree made, and the push gets there.
t_anywayaddrgate() {
  local tip at go hold evp press push out
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe go; go=$evp
  ev_pipe hold; hold=$evp
  ev_open made; ev_open reached; ev_pipe reached
  psland 1 lib/a.test.sh "echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$go")"
  git -C "$R" config remote.origin.pushurl "$(git -C "$R" remote get-url origin)" && git -C "$R" config --add remote.origin.pushurl "$T/$CASE/origin/." || fail "no second address"
  # The wrapper of flock only says that the push, past its tests, asks for the lock.
  # shellcheck disable=SC2016 # run in the engine's shell
  pushnow 'flock() { if p_fdis "${*: -1}" "$PUSHED.gate" && [ "$(jq -r .stage "$PUSHING" 2>/dev/null)" = ready ]; then ev_signal reached; fi; command flock "$@"; }
    push c1 1' & push=$!
  ev_wait at || fail "the push's test did not start: $(paout)"
  # shellcheck disable=SC2016 # run in the command's shell
  pashell 'eval "orig_$(declare -f pushwtnew)"
    pushwtnew() { orig_pushwtnew "$@" || return; ev_signal made; read -r _ <> '"$(printf %q "$hold")"'; }
    pushanyway' > "$T/$CASE/press.out" 2>&1 & press=$!
  ev_wait made || fail "push-anyway did not make the worktree: $(paout)"
  echo 1 1<> "$go"
  ev_wait reached || fail "the push did not get to its worktree: $(paout)"
  echo 1 1<> "$hold"
  wait "$press" && fail "two push addresses were not refused: $(paout)"
  wait "$push"; paended
  out=$(cat "$T/$CASE/press.out")
  [[ $out == *"more than one address"* ]] && [ "$(ftorigin)" = "$tip" ] && [ -z "$(st 'select(.step == "push")')" ] \
    || fail "the press could not read the address, or the push that ran failed: $out $(st 'select(.step == "push")') $(paout)"
}
