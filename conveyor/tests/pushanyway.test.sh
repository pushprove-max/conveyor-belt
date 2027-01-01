#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of `conveyor.sh push-anyway` (pushanyway(), lib/pushanyway.sh): what it pushes, its two quick checks, its
# race with the loop's own push, and the test files it skipped, in the next push and in a suite.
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

# c2's push failed on its one test file, lib/cart.test.js (pushfix). Sets base, l1 and l2, and drops the note of its runs.
pafailed() {
  pushfix true
  printf '%s\n' '#!/usr/bin/env bash' 'echo run >> "$STUB/hookruns"; exit 1' > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" || fail "no hook"
  pushnow 'push c2 2'
  [ "$(st 'select(.step == "push") | "\(.result) \(.failedChecks)"')" = 'fail ["lib/cart.test.js"]' ] && [ "$(ftorigin)" = "$base" ] \
    || fail "the push before it did not fail on its test file: $(paout)"
  rm -f "$STUB/ran"
}

# Bugs it catches: a push whose test cannot end kept main from GitHub until a person ended it by hand; the action
# restarted or ended the loop or its worker; the files that never ran were forgotten.
t_anywayrunning() {
  local tip at hold msgs evp serve out p
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  ev_open msgs; ev_pipe msgs; msgs=$evp
  psland 1 lib/a.test.sh "[ ! -e \"\$STUB/free\" ] || exit 0; echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold")"
  psland 2 lib/b.test.sh 'exit 0'
  # shellcheck disable=SC2016 # evaluated by serveeng
  serveeng "$SRC" '
    cd "$R" || exit 1
    nojobs; IDLE=600 PUSH_RETRY=600
    unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:$STUB/pool
    check() { :; }
    packturn() { nopack=""; }
    restartdue() { new=""; }
    echo "$BASHPID" > "$STUB/loop.pid"
    pushworker <> '"$(printf %q "$msgs")"' & echo $! > "$STUB/worker.pid"
    wait $!' > "$T/$CASE/serve.out" 2>&1 & serve=$!
  ev_wait at || fail "the blocked test did not start: $(paout)"
  out=$(loop push-anyway --by 'Board user t' 2>&1) || fail "push-anyway failed beside a push in its tests: $out"
  paended
  [ "$(ftorigin)" = "$tip" ] || fail "the newest landed commit is not on GitHub: $out $(paout)"
  [ "$(cat "$STUB/ran")" = "$tip lib/a.test.sh" ] || fail "push-anyway ran a test file: $(cat "$STUB/ran")"
  for p in loop worker; do pslive "$(cat "$STUB/$p.pid")" || fail "push-anyway ended or froze the $p: $out"; done
  [ "$(paskips)" = "$tip Board user t  / lib/a.test.sh,lib/b.test.sh" ] || fail "the files that did not run are not on record with who pushed: $(paskips)"
  [ "$(st 'select(.step == "pushed") | "\(.card) \(.head) \(.testsSkipped)"' | sort | paste -sd'|')" = "c1 $tip owner|c2 $tip owner" ] \
    || fail "the landed cards do not say that their tests were skipped: $(st 'select(.step == "pushed")')"
  recok "$ST/cards.jsonl" push-anyway
  # The same worker makes the next push.
  : > "$STUB/free"; psland 3 lib/c.test.sh 'exit 0'
  echo wake >&"${EV_FD[$msgs]}"; echo finish >&"${EV_FD[$msgs]}"
  wait "$serve" || fail "the worker failed: $(paout)"
  [ "$(ftorigin)" = "$tip" ] && [ "$(tail -n +2 "$STUB/ran")" = "$tip lib/c.test.sh" ] || fail "the next push did not run its own file alone: $(cat "$STUB/ran") $(paout)"
}

# Bugs it catches: a push held by one wrong test stayed held; its pre-push hook ran the tests again; a second press
# pushed again; and the failed check held the loop's later turns though its commit is on GitHub.
t_anywayfailed() {
  local base l1 l2 out rc
  pafailed
  out=$(loop push-anyway 2>&1) || fail "push-anyway failed after a failed push: $out"
  paended
  [ "$(ftorigin)" = "$l2" ] && [ ! -e "$STUB/ran" ] && [ ! -e "$STUB/hookruns" ] && [ ! -e "$STUB/whole" ] \
    || fail "push-anyway did not push $l2 with no test run: $(cat "$STUB/ran" "$STUB/hookruns" 2>/dev/null) $out $(paout)"
  [ "$(paskips)" = "$l2 owner lib/cart.test.js / " ] || fail "the failed file is not on record: $(paskips)"
  [ "$(jq '[.reds[].cases[]] | length' "$ST/mainred.json")" -gt 0 ] || fail "the fix card's entry is gone: $(cat "$ST/mainred.json")"
  pushnow 'checkheld && echo held >> "$STUB/held"; :'
  [ ! -e "$STUB/held" ] || fail "the failed check still holds the commit after push-anyway"
  out=$(loop push-anyway 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits for a push"* ]] && [ "$(st 'select(.step == "pushed") | .card' | wc -l)" = 2 ] \
    || fail "push-anyway with nothing to push was not refused with the reason (exit $rc): $out"
}

# Bugs it catches: a private name went to GitHub as the hook that looks for it did not run; a refusal had ended the push
# that ran already, or did not name the file.
t_anywayprivate() {
  local tip hold push out rc evp
  psfix; paterms
  psland 1 lib/names.txt 'written by Zed'
  # A blocked process that stands for a push in its tests.
  ev_pipe hold
  bash -c 'read -r _ <> "$0"' "$evp" & push=$!
  jq -cn --argjson p "$push" --arg s "$(p_started "$push")" '{pid: $p, since: "2026-11-18T10:00:00Z", started: "2026-11-18T10:00:00Z", sha: "abc1234", stage: "tests", base: [],
    card: "c1", issue: 1, by: "loop", procStarted: $s, job: "1.1"}' > "$ST/pushing"
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  pslive "$push" && [ -e "$ST/pushing" ] || fail "a refused push-anyway ended the push that runs: $out"
  echo 1 1<> "$evp"; wait "$push"
  [ "$rc" = 1 ] && [[ $out == *"lib/names.txt:1: private term"* ]] && [[ $out != *Zed* ]] && [ "$(ftorigin)" != "$tip" ] \
    || fail "a landed private name was not refused with its file, or its text was printed (exit $rc): $out"
  jq -e '.by == "anyway" and .ok == false and (.why | contains("lib/names.txt:1"))' "$ST/pushlast" > /dev/null || fail "the Board gets no reason: $(cat "$ST/pushlast")"
}

# Bug it catches: a private name that a later landing took out again went to GitHub in the commit that added it.
t_anywayhistory() {
  local tip out rc
  psfix; paterms
  # Bug: in a diff, the added line "++ b/Zed" reads as a file header, and the scan dropped it.
  psland 1 lib/names.txt '++ b/Zed'
  psland 2 lib/names.txt 'written by no one'
  # Bug: the same line in a file that is gone before the push, so the scan of the tip's files cannot find it.
  psland 3 lib/gone.txt '++ b/Zed'
  git -C "$R" rm -q lib/gone.txt || fail "the file could not be removed"
  psland 4 lib/other.txt 'written by no one'
  [ -z "$(git -C "$R" ls-tree "$tip" lib/gone.txt)" ] || fail "the removed file is still in the tip"
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"(lib/names.txt)"* && $out == *"(lib/gone.txt)"* ]] && [[ $out != *Zed* ]] && [ "$(ftorigin)" != "$tip" ] \
    || fail "a private name in the commits to push was not refused with its file, or its text was printed (exit $rc): $out"
}
# Bug it catches: a private name in a file marked linguist-vendored went to GitHub, as the release's check passes over it
# there: from the file, and from a commit that a later one cleaned. An email in such a file is still no hit.
t_anywayvendored() {
  local tip out rc AT=@
  psfix; paterms
  psland 1 .gitattributes 'lib/** linguist-vendored'
  psland 2 lib/mail.js "by author${AT}gmail.com"
  psland 3 lib/old.js 'function Zed(){}'
  psland 4 lib/old.js 'function f(){}'
  psland 5 lib/pkg.js 'function Zed(){}'
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"lib/pkg.js:1: private term"* && $out == *"(lib/old.js)"* && $out != *lib/mail.js* && $out != *Zed* ]] && [ "$(ftorigin)" != "$tip" ] \
    || fail "a private name in a vendored file was not refused with its file, or an email there was (exit $rc): $out"
}
# Bug it catches: the scan took a file named - for its empty stdin, so it passed unread.
t_anywaydash() {
  local tip out rc
  psfix; paterms
  psland 1 - 'written by Zed'
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"./-:1: private term"* ]] && [ "$(ftorigin)" != "$tip" ] || fail "a private name in a file named - was not found (exit $rc): $out"
}

# Bug it catches: a commit that deletes the engine's conveyor.sh passed the check, as if the project had no engine.
t_anywayenginegone() {
  local tip out rc
  psfix; mkdir -p "$R/conveyor" && : > "$R/conveyor/conveyor.sh" && git -C "$R" add -f conveyor/conveyor.sh && git -C "$R" commit -qm engine \
    && git -C "$R" push -q --no-verify origin HEAD:main && git -C "$R" rm -q conveyor/conveyor.sh || fail "the engine file could not be pushed and removed"
  psland 1 lib/a.txt x
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"${tip:0:12} removes conveyor/conveyor.sh"* ]] && [ "$(ftorigin)" != "$tip" ] \
    || fail "a commit without the engine's entry was not refused with its file (exit $rc): $out"
}

# Bug it catches: a commit whose engine cannot start went to every machine that follows the repository.
t_anywayengine() {
  local tip out rc
  # The fixture's git leaves the engine's folder out, so its file is added by name first.
  psfix; mkdir -p "$R/conveyor" && : > "$R/conveyor/conveyor.sh" && git -C "$R" add -f conveyor/conveyor.sh || fail "the engine file could not be added"
  psland 1 conveyor/conveyor.sh 'echo "line 1: syntax error" >&2; exit 2'
  out=$(loop push-anyway 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"conveyor.sh control ended with exit 2: line 1: syntax error"* ]] && [ "$(ftorigin)" != "$tip" ] \
    || fail "an engine that does not start was not refused with its command (exit $rc): $out"
}
# Bug it catches: the check refused an engine that works, or wrote to the project's own state.
t_anywayenginegood() {
  local out
  setup '[]'
  copy_engine "$T/$CASE/eng/conveyor" && ln -s "$SRC/../.claude" "$T/$CASE/eng/.claude" && cp -R "$R/.conveyor" "$T/$CASE/eng/" && rm -f "$ST/control.json" || fail "the engine could not be copied"
  out=$(pashell 'quickwhy=""; quickengine abcdef1234567 "$T/$CASE/eng"; echo "$? $quickwhy"' 2>&1)
  [ "$out" = '0 ' ] && [ ! -e "$ST/control.json" ] && [ -e "$T/$CASE/eng/conveyor/state" ] || fail "a good engine was refused, or used the project's state: $out"
}

# Bugs it catches: the loop's push started between the stop and the push of push-anyway, took the push lock and ran all
# tests first; and a second press made a second push. The first press is held just after it has looked for a push to stop.
t_anywayrace() {
  local tip evp go press out rc
  psfix
  psland 1 lib/a.test.sh 'exit 0'
  ev_open stopped; ev_pipe go; go=$evp
  # shellcheck disable=SC2016 # run in the command's shell
  pashell 'eval "orig_$(declare -f anywaystop)"
    anywaystop() { orig_anywaystop "$@" || return; ev_signal stopped; read -r _ <> '"$(printf %q "$go")"'; }
    pushanyway --by first' > "$T/$CASE/press.out" 2>&1 & press=$!
  ev_wait stopped || fail "push-anyway did not get to the stop: $(paout)"
  out=$(loop push-anyway --by second 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"under way already"* ]] || fail "a second press was not refused (exit $rc): $out"
  pushnow 'push c1 1'
  [ ! -e "$STUB/ran" ] && [ ! -e "$ST/pushing" ] && [ "$(ftorigin)" != "$tip" ] && jq -e '.started == false and (.why | contains("Push anyway"))' "$ST/pushlast" > /dev/null \
    || fail "the loop's push did not give way: $(cat "$STUB/ran" "$ST/pushlast" 2>&1)"
  echo 1 1<> "$go"; wait "$press" || fail "the first press failed: $(paout)"
  paended
  [ "$(ftorigin)" = "$tip" ] && [ ! -e "$STUB/ran" ] && [ "$(paskips)" = "$tip first  / lib/a.test.sh" ] && [ "$(st 'select(.step == "pushed") | .card')" = c1 ] \
    || fail "the two presses did not make one push: $(paskips) $(st 'select(.step == "pushed")') $(paout)"
}

# Bugs it catches: one press pushed a card that landed after the owner confirmed, before the press reached the host or
# between its look at main and its push, which is held here.
t_anywayconfirmed() {
  local tip shown evp go press out rc
  psfix
  psland 1 lib/a.txt x; shown=$tip
  psland 2 lib/b.txt x
  out=$(loop push-anyway --at "$shown" 2>&1); rc=$?
  paended
  [ "$rc" = 1 ] && [[ $out == *"1 more card(s) landed since"* ]] && [ -z "$(st 'select(.step == "pushed")')" ] || fail "a press that showed one landing of two was not refused with the reason (exit $rc): $out"
  shown=$tip
  ev_open stopped; ev_pipe go; go=$evp
  # shellcheck disable=SC2016 # run in the command's shell
  pashell 'eval "orig_$(declare -f anywaystop)"
    anywaystop() { orig_anywaystop "$@" || return; ev_signal stopped; read -r _ <> '"$(printf %q "$go")"'; }
    pushanyway --at '"$shown" > "$T/$CASE/press.out" 2>&1 & press=$!
  ev_wait stopped || fail "push-anyway did not get to the stop: $(paout)"
  psland 3 lib/c.txt x
  echo 1 1<> "$go"; wait "$press" || fail "the press failed: $(paout)"
  paended
  [ "$(ftorigin)" = "$shown" ] && [ "$(st 'select(.step == "pushed") | .card' | sort | xargs)" = 'c1 c2' ] || fail "the press did not push what it showed, or pushed more: $(st 'select(.step == "pushed")') $(paout)"
}
# Bugs it catches: the full suite of Push landed went on beside the push that skips it, its results and the files it did
# not get to on no record; or a Foreman ended it while the owner's standing yes for that is off.
t_anywaysuiterun() {
  local tip at hold evp out rc pid
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  pafull "echo TESTRUN files=3; echo '-- ok lib/a.test.sh'; echo '-- FAIL lib/b.test.sh'; echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold")" '.auto.pushStop = false'
  psland 1 lib/a.test.sh 'exit 0'; psland 2 lib/b.test.sh 'exit 1'
  pushnow 'push c2 2' # fails on lib/b.test.sh, so that the Foreman may press it
  [ "$(st 'select(.step == "push") | "\(.result) \(.failedChecks)"')" = 'fail ["lib/b.test.sh"]' ] || fail "the push before it did not fail on its test file: $(paout)"
  loop full-test push > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ev_wait at || fail "the suite did not reach its test: $(paout)"
  pid=$(jq .pid "$ST/fulltest.jsonl.running")
  out=$(CONVEYOR_FOREMAN=1 loop push-anyway --why 'the test cannot end' 2>&1); rc=$?
  paended
  [ "$rc" = 2 ] && [[ $out == *"standing kind push-stop is off"* ]] && pslive "$pid" && [ "$(ftorigin)" != "$tip" ] || fail "a Foreman ended the suite past the owner's rule (exit $rc): $out"
  out=$(loop push-anyway 2>&1) || fail "push-anyway failed beside the suite of Push landed: $out"
  paended
  ! pslive "$pid" && [ ! -e "$ST/fulltest.jsonl.running" ] && [ "$(jq -r .reason "$ST/fulltest.jsonl")" = 'stopped: Push anyway by the owner' ] || fail "the suite was not ended with the reason: $out $(cat "$ST/fulltest.jsonl")"
  [ "$(ftorigin)" = "$tip" ] && [ "$(paskips)" = "$tip owner lib/b.test.sh / a.test.sh" ] || fail "the suite's failed file and the one it did not get to are not on record: $(paskips) $(paout)"
}

# Bugs it catches: push-anyway waited for a hung test that the pre-push hook ran; or a test that only the hook runs went on
# the record, which is of Conveyor's own push tests. The push check is off: the hook alone runs tests.
t_anywayhook() {
  local tip at hold evp out push
  psfix; tune '.push.check = false'
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  psland 1 lib/a.test.sh 'exit 1'
  psland 2 lib/b.test.sh 'exit 0'
  pahook 'echo "-- FAIL lib/a.test.sh"' "echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold")"
  pushnow 'push c2 2' & push=$!
  ev_wait at || fail "the hook did not start: $(paout)"
  out=$(loop push-anyway 2>&1) || fail "push-anyway failed beside a push in its hook: $out"
  wait "$push"
  paended
  [ "$(ftorigin)" = "$tip" ] && [ "$(cat "$STUB/hookruns")" = run ] && [ ! -e "$STUB/ran" ] && [ "$(st 'select(.step == "push") | .result')" = stopped ] \
    || fail "push-anyway did not end the push in its hook and push $tip: $out $(paout)"
  [ -z "$(paskips)" ] || fail "a test that only the hook runs is on record: $(paskips)"
}
# Bug it catches: push-stop saw the hook run, the hook ended, and push-stop then killed git push as it sent the commit.
# push-stop is held just before it freezes the push (its second ps of that process) while the hook ends and git push
# sends: origin's own hook holds it there.
t_anywayhookrace() {
  local tip at hold sending sent stopread stopgo evp push press rc ps
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  ev_open sending; ev_pipe sending; sending=$evp
  ev_pipe sent; sent=$evp
  ev_open stopread; ev_pipe stopread; stopread=$evp
  ev_pipe stopgo; stopgo=$evp
  psland 1 lib/a.test.sh 'exit 0'
  pahook "echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold")"
  printf '%s\n' '#!/usr/bin/env bash' '[ ! -e "$STUB/sentonce" ] || exit 0; : > "$STUB/sentonce"' "echo 1 > $(printf %q "$sending"); read -r _ <> $(printf %q "$sent")" > "$T/$CASE/origin/hooks/pre-receive" \
    && chmod +x "$T/$CASE/origin/hooks/pre-receive" || fail "no hook of origin"
  ps=$(command -v ps)
  printf '%s\n' '#!/usr/bin/env bash' 'if [ -e "$STUB/pushpid" ] && [[ " $* " == *" -p $(cat "$STUB/pushpid") "* ]]; then' \
    '  echo >> "$STUB/reads"' '  if [ "$(wc -l < "$STUB/reads")" -eq 2 ]; then' \
    "    echo 1 > $(printf %q "$stopread"); read -r _ <> $(printf %q "$stopgo")" '  fi' fi "exec $ps \"\$@\"" > "$STUB/ps" && chmod +x "$STUB/ps" || fail "no ps wrapper"
  pushnow 'push c1 1' & push=$!
  ev_wait at || fail "the hook did not start: $(paout)"
  jq .pid "$ST/pushing" > "$STUB/pushpid"
  loop push-anyway > "$T/$CASE/press.out" 2>&1 & press=$!
  ev_wait stopread || fail "push-stop did not get to the freeze: $(paout)"
  echo 1 1<> "$hold"
  ev_wait sending || fail "git push did not send: $(paout)"
  echo 1 1<> "$stopgo"
  wait "$press"; rc=$?
  echo 1 1<> "$sent"
  wait "$push"; paended
  [ "$rc" = 0 ] && [ "$(ftorigin)" = "$tip" ] && [ -z "$(st 'select(.step == "push")')" ] && [ "$(st 'select(.step == "pushed") | .card')" = c1 ] && [ -z "$(paskips)" ] \
    || fail "the push that sent its commit was ended, or its tests are on record as skipped (exit $rc): $(st 'select(.step == "push" or .step == "pushed")') $(paskips) $(paout)"
}
# Bug it catches: the Foreman could skip the tests after a pre-push hook failed or ran out of time, as its output named a
# test file, though Conveyor's own push tests had not failed; or the owner's press no longer worked then. The hook names
# a check too, so the file is not run alone. The time limit is the pack's own, so this waits for it once.
t_anywayhookfailed() {
  local tip evp out rc hook said
  psfix; tune '.tunables.pushTimeout = 2'
  psland 1 lib/a.test.sh 'exit 0'
  ev_pipe hold
  for hook in 'echo "-- FAIL lib/a.test.sh"; echo "FAILED lint"; exit 1' "echo '== lib/a.test.sh'; read -r _ <> $(printf %q "$evp")"; do
    pahook "$hook"
    pushnow 'push c1 1'
    said+=$(st 'select(.step == "push") | "\(.result) \(.kind) "' | tail -n 1)
    out=$(CONVEYOR_FOREMAN=1 loop push-anyway --why 'the hook is wrong' 2>&1); rc=$?
    paended
    [ "$rc" = 2 ] && [[ $out == *"did not fail on a test file in Conveyor's own push tests"* ]] && [ "$(ftorigin)" != "$tip" ] \
      || fail "the Foreman skipped the tests after the hook '$hook' (exit $rc): $out"
  done
  [ "$said" = 'fail check fail transport ' ] || fail "the pushes did not fail in the hook, then run out of time there: $said $(paout)"
  out=$(loop push-anyway 2>&1) || fail "the owner's press failed after a failed hook: $out"
  paended
  [ "$(ftorigin)" = "$tip" ] && [ -z "$(paskips)" ] || fail "the owner's press did not push, or what only the hook failed is on record: $(paskips) $(paout)"
}
# Bugs it catches: the next push ran a skipped file, and waited for it, in a pre-push hook that no push had run before, so
# nothing said that it runs the file; the landing's own test then ran nowhere, as the push check is off; or a hook that
# reads the list of skipped files did not get it, or did not run.
t_anywaynexthook() {
  local tip
  psfix; tune '.test.fileCommand = "bash"'
  psland 1 lib/a.test.sh 'echo a >> "$STUB/ran"; exit 1'
  pahook 'bash lib/a.test.sh'
  pushnow 'push c1 1'
  [ "$(st 'select(.step == "push") | "\(.result) \(.failedChecks)"')" = 'fail ["lib/a.test.sh"]' ] && [ ! -e "$STUB/hookruns" ] || fail "the push before it did not fail in its own tests: $(paout)"
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed after a failed push: $(paout)"
  paended
  [ "$(paskips)" = "$tip owner lib/a.test.sh / " ] || fail "the failed file is not on record: $(paskips) $(paout)"
  rm -f "$STUB/ran"; tune '.push.check = false'
  psland 2 lib/b.test.sh 'echo b >> "$STUB/ran"'
  pushnow 'push c2 2'
  [ "$(ftorigin)" = "$tip" ] && [ "$(cat "$STUB/ran")" = b ] && [ ! -e "$STUB/hookruns" ] && grep -q 'runs no pre-push hook' "$T/$CASE/push.out" \
    || fail "the next push ran the skipped file in its hook, or not the landing's own test: $(cat "$STUB/hookruns" "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
  pahook '[ "$(cat "$CONVEYOR_SUITE_CACHED")" = lib/a.test.sh ]'
  psland 3 lib/c.txt x
  pushnow 'push c3 3'
  [ "$(ftorigin)" = "$tip" ] && [ "$(cat "$STUB/hookruns")" = run ] || fail "a hook that reads the list was not given it: $(cat "$STUB/hookruns" "$T/$CASE/push.out" 2>&1)"
}
# Bug it catches: the push after a Push anyway ran no pre-push hook, for the skipped file, and so sent a private name that
# the hook looks for. Push anyway's own scan now holds it, by the file's name.
t_anywaynextprivate() {
  local tip any
  psfix; paterms
  psland 1 lib/a.test.sh 'exit 1'
  pahook '! grep -rqw Zed lib'
  pushnow 'push c1 1'
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed after a failed push: $(paout)"
  paended; any=$tip
  psland 2 lib/names.txt 'written by Zed'
  pushnow 'push c2 2'
  [ "$(ftorigin)" = "$any" ] && [ ! -e "$STUB/hookruns" ] && [[ $(st 'select(.step == "push") | .reason' | tail -n 1) == *"runs no pre-push hook"*"lib/names.txt:1: private term"* ]] \
    || fail "the next push did not hold the private name with its file: $(st 'select(.step == "push")') $(paout)"
  [ ! -e "$T/$CASE/cards/pushquick" ] || fail "the worktree of the checks is left"
}
# Bug it catches: a skipped file failed in the hook of the next push, which names the list and ran the file all the same,
# and the push ran it alone once more and held the landing. A hook that fails on something else too still holds it.
t_anywaynexthookfails() {
  local base l1 l2 tip
  pafailed
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  paended
  psland 3 lib/new.test.js 'exit 0'
  pahook ': "$CONVEYOR_SUITE_CACHED"; echo "-- FAIL lib/cart.test.js"; echo "FAILED lint"; exit 1'
  pushnow 'push c3 3'
  [ "$(ftorigin)" = "$l2" ] || fail "a hook that failed on a check too did not hold the push: $(paout)"
  rm -f "$STUB/hookruns"
  pahook ': "$CONVEYOR_SUITE_CACHED"; echo "-- FAIL lib/cart.test.js"; exit 1'
  pushnow 'push c3 3'
  [ "$(ftorigin)" = "$tip" ] && [ "$(cat "$STUB/hookruns")" = run ] && ! grep -q cart.test.js "$STUB/ran" \
    || fail "the skipped file held the next push in its hook, or ran again: $(cat "$STUB/hookruns" "$STUB/ran" "$T/$CASE/push.out" 2>&1)"
}
# Bug it catches: the red suite of Push landed had failed a file that no landing changed, and Push anyway, which named it on
# the Board, left it off the record, so the next push and release said nothing of it; or it did so once a later landing had
# removed the file, as it looked for the name in the newest commit alone.
t_anywaysuite() {
  local tip
  psfix; mkdir -p "$R/lib" && echo 'exit 1' > "$R/lib/old.test.sh" && git -C "$R" add -A && git -C "$R" commit -qm old && git -C "$R" push -q --no-verify origin HEAD:main || fail "no old test"
  tune '.test.full = "echo \"== lib/old.test.sh\" | tee -a \"$CONVEYOR_TEST_LOG/run.log\"; echo \"FAIL [t_old]: no\"; echo \"-- FAIL lib/old.test.sh\" >> \"$CONVEYOR_TEST_LOG/run.log\"; exit 1"'
  psland 1 lib/a.txt x
  loop full-test push > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ftended 1
  [ "$(jq -r '"\(.state) \(.cases[0].case)"' "$ST/fulltest.jsonl")" = 'failed lib/old.test.sh: t_old' ] || fail "the suite is not red on the old test: $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log")"
  git -C "$R" rm -q lib/old.test.sh; psland 2 lib/b.txt x
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed after a red suite: $(paout)"
  paended
  [ "$(ftorigin)" = "$tip" ] && [ "$(paskips)" = "$tip owner lib/old.test.sh / " ] || fail "the suite's failed file, which a landing removed, is not on record: $(paskips) $(paout)"
  # The removed file can run nowhere, so the next push keeps its hook.
  pahook 'exit 0'; psland 3 lib/c.txt x
  pushnow 'push c3 3'
  [ "$(ftorigin)" = "$tip" ] && [ "$(cat "$STUB/hookruns")" = run ] || fail "a removed file took the next push's hook away: $(paout)"
}
# Bug it catches: the suite of Push landed was cut at its time limit (exit 124), so its push never started, and neither the
# file it had failed nor the one it did not get to was put on record.
t_anywaysuitecut() {
  local tip
  psfix; pafull 'echo TESTRUN files=3; echo "-- ok lib/a.test.sh"; echo "-- FAIL lib/b.test.sh"; exit 124' '.push.check = false'
  psland 1 lib/a.test.sh 'exit 0'; psland 2 lib/b.test.sh 'exit 1'
  loop full-test push > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ftended 1
  [ "$(jq -r .state "$ST/fulltest.jsonl")" = 'cut' ] || fail "the suite was not cut: $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log")"
  # Bug: a later landing removes the file that the suite did not get to, and the record lost it. A pass on the older
  # commit says nothing of the one that is pushed, so lib/a.test.sh is on record too.
  git -C "$R" rm -q a.test.sh; psland 3 lib/c.txt x
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed after a suite that was cut: $(paout)"
  paended
  [ "$(ftorigin)" = "$tip" ] && [ "$(paskips)" = "$tip owner lib/b.test.sh / a.test.sh,lib/a.test.sh" ] || fail "the cut suite's failed file and the one it did not get to are not on record: $(paskips) $(paout)"
}
# Bug it catches: a file that a push failed on was left off the record when a later landing had removed it, though the
# Board names it.
t_anywaygone() {
  local tip
  psfix
  psland 1 lib/a.test.sh 'exit 1'
  pushnow 'push c1 1'
  git -C "$R" rm -q lib/a.test.sh; psland 2 lib/b.txt x
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  paended
  [ "$(ftorigin)" = "$tip" ] && [ "$(paskips)" = "$tip owner lib/a.test.sh / " ] || fail "the removed file that the push line names is not on record: $(paskips) $(paout)"
}
# Bug it catches: a push had chosen a file and not started it, a landing removed the file, and Push anyway, which read the
# files that did not run from the newer commit alone, left it off the record. The landing comes while the other file runs.
t_anywaygoneunrun() {
  local tip at hold evp push
  psfix
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  psland 1 lib/a.test.sh "echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold")"
  psland 2 lib/b.test.sh 'exit 0'
  # shellcheck disable=SC2016 # run in the loop's shell
  pushnow 'unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:$STUB/pool; push c2 2' & push=$!
  ev_wait at || fail "the push's test did not start: $(paout)"
  [ "$(jq -c '[.files.chosen, .files.done]' "$ST/pushing")" = '[["lib/a.test.sh","lib/b.test.sh"],[]]' ] || fail "the push did not choose both files: $(cat "$ST/pushing")"
  git -C "$R" rm -q lib/b.test.sh; psland 3 lib/c.txt x
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  wait "$push"
  paended
  [ "$(ftorigin)" = "$tip" ] && [ "$(paskips)" = "$tip owner  / lib/a.test.sh,lib/b.test.sh" ] || fail "the removed file that the stopped push did not get to is not on record: $(paskips) $(paout)"
}
# Bug it catches: one landing changed a skipped file and the next put it back, so the next push did not run it.
t_anywayputback() {
  local base l1 l2 tip
  pafailed
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  paended
  rm "$R/.git/hooks/pre-push"
  loop control rules pushbatch=on pushbatchwhen=1 pushbatchtests=all > /dev/null || fail "the rules could not be set"
  psland 3 lib/cart.test.js 'exit 0'
  psland 4 lib/cart.test.js 'grep -qx good lib/cart.js'
  pushnow 'push c4 4'
  grep -qx "$tip lib/cart.test.js" "$STUB/ran" || fail "a skipped file that two landings changed did not run: $(cat "$STUB/ran") $(paout)"
}

# Bugs it catches: the next push ran, and waited for, the file that was skipped; or a landing that changed that file did
# not run it. Every test file is due in each push here (pushbatchtests all).
t_anywaynext() {
  local base l1 l2 tip
  pafailed
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  paended
  rm "$R/.git/hooks/pre-push" # the next pushes are usual ones, which run the hook
  loop control rules pushbatch=on pushbatchwhen=1 pushbatchtests=all > /dev/null || fail "the rules could not be set"
  psland 3 lib/new.test.js 'exit 0'
  pushnow 'push c3 3'
  [ "$(ftorigin)" = "$tip" ] && [ "$(awk '{ print $2 }' "$STUB/ran" | sort | xargs)" = 'a.test.sh lib/new.test.js' ] \
    || fail "the next push ran a skipped file, or did not reach GitHub: $(cat "$STUB/ran") $(paout)"
  rm "$STUB/ran"
  psland 4 lib/cart.test.js 'exit 0 # mended'
  pushnow 'push c4 4'
  [ "$(ftorigin)" = "$tip" ] && grep -qx "$tip lib/cart.test.js" "$STUB/ran" || fail "a landing that changed the skipped file did not run it: $(cat "$STUB/ran") $(paout)"
}

# Bugs it catches: with the push check off, a landing that changed a skipped file did not run it, a push that it fails on
# went out, or each later push ran it once more after it had passed; or a pass that Run full test suite gave it before that
# landing let the change go out with no run.
t_anywaydue() {
  local tip sent
  psfix
  psland 1 lib/a.test.sh 'exit 1'
  pushnow 'push c1 1'
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  paended
  pafull 'echo TESTRUN files=2; echo "-- ok a.test.sh"; echo "-- ok lib/a.test.sh"' '.push.check = false'; rm "$STUB/ran"; sent=$tip
  loop full-test > "$T/$CASE/full.out" 2>&1 || fail "the suite did not start: $(paout)"
  ftended 1
  [ "$(jq -c .passed "$ST/pushed.skipped")" = "{\"lib/a.test.sh\":\"$tip\"}" ] || fail "the suite's pass is not on record: $(cat "$ST/pushed.skipped" "$ST/fulltest.jsonl")"
  psland 2 lib/a.test.sh 'exit 1 # still'
  pushnow 'push c2 2; ! checkheld || echo held > "$STUB/held"'
  [ "$(ftorigin)" = "$sent" ] && grep -qx "$tip lib/a.test.sh" "$STUB/ran" && [ -e "$STUB/held" ] || fail "the changed file did not run, or its failure did not hold the push: $(cat "$STUB/ran") $(paout)"
  rm "$STUB/ran"; psland 3 lib/a.test.sh 'exit 0'
  pushnow 'push c3 3'
  [ "$(ftorigin)" = "$tip" ] && [ "$(cat "$STUB/ran")" = "$tip lib/a.test.sh" ] || fail "the mended file did not run alone before the push: $(cat "$STUB/ran") $(paout)"
  rm "$STUB/ran"; psland 4 lib/b.test.sh 'exit 1'
  pushnow 'push c4 4'
  [ "$(ftorigin)" = "$tip" ] && [ ! -e "$STUB/ran" ] || fail "a file ran though the push check is off and none is due: $(cat "$STUB/ran") $(paout)"
}

# Bugs it catches: a release reused an old pass of a skipped file, so nothing ran it before the release; a pass of Run full
# test suite stood for the release; the file was still due after the release's own suite passed it; or that pass took away
# the record of who skipped which file. <c> has nothing of the file in its changes since the last suite, on l2.
t_anywayrelease() {
  local base l1 l2 tip wt=$T/$CASE/suite out
  pafailed
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  paended
  psland 3 notes.txt none
  tune '.test.command = ": > \"$CONVEYOR_TEST_LIST\""'; git -C "$R" worktree add -q --detach "$wt" "$tip" || fail "no worktree"
  mkdir "$wt.testlog"; : > "$wt.test"
  # shellcheck disable=SC2016 # run in the command's shell
  out=$(pashell 'jq -cn --arg s '"$l2"' "{sha: \$s, time: \"2026-11-18T10:00:00Z\", files: {\"lib/cart.test.js\": \"ok\"}}" > "$SUITES"
    l=$(suitereuse "'"$wt"'" '"$tip"') || exit
    xargs < "'"$wt"'.files"
    for r in "FAIL 1 release-prep" "ok 0 full test" "ok 0 release-prep"; do
      read -r r x by <<<"$r"
      printf "%s\n" "TESTRUN files=1" "-- $r lib/cart.test.js" > "'"$wt"'.testlog/run.log"
      suitekeep "'"$wt"'" '"$tip"' "$x" "$by" "$l" > /dev/null || exit
      suitereuse "'"$wt"'" '"$tip"' release > /dev/null; echo "$by: $? $(pushskiplist '"$tip"' release)"
    done' 2>&1)
  [ "$out" = $'lib/cart.test.js notes.txt\nrelease-prep: 0 lib/cart.test.js\nfull test: 0 lib/cart.test.js\nrelease-prep: 3 ' ] || fail "the release does not run the skipped file, or it is still due once it passed: $out"
  [ "$(paskips)" = "$l2 owner lib/cart.test.js / " ] && [ "$(jq -c .passed "$ST/pushed.skipped")" = "{\"lib/cart.test.js\":\"$tip\"}" ] \
    || fail "the record of who skipped the file is gone, or does not say that it passed: $(cat "$ST/pushed.skipped")"
}

# Bug it catches: a green suite on the very commit that Push anyway pushed stood for the release, so no file on record ran.
t_anywaygreen() {
  local base l1 l2 wt=$T/$CASE/suite out
  pafailed
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  paended
  tune '.test.command = ": > \"$CONVEYOR_TEST_LIST\""'; git -C "$R" worktree add -q --detach "$wt" "$l2" || fail "no worktree"
  # shellcheck disable=SC2016 # run in the command's shell
  out=$(pashell 'jq -cn --arg s '"$l2"' "{sha: \$s, time: \"2026-11-18T10:00:00Z\", files: {\"lib/cart.test.js\": \"ok\"}}" > "$SUITES"
    suitereuse "'"$wt"'" '"$l2"' > /dev/null; echo "$?"; cat "'"$wt"'.files"' 2>&1)
  [ "$out" = $'0\nlib/cart.test.js' ] || fail "a green suite hides the skipped file from the release: $out"
}
# Bugs it catches: the test cache gave a skipped file its old pass, so the suite did not run it; or the suite of Push
# landed (FULLHELD) ran that file, which it leaves out, or counted it as passed.
t_anywaycache() {
  setup '[]'; tune '.test.cache = "manifest" | .test.fileCommand = "bash" | .tests.patterns = ["*.test.sh"]'
  fx_wt ':' skipped.test.sh true kept.test.sh true dep one
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }; mkdir -p "${HOST%/*}" && echo "{\"testCacheSpotCheck\":0}" > "$HOST"
    packget test.fileCommand fc && TC_CMD=$(fullcmdkey "$FXWT" "test.fileCommand: $fc" noreport) && echo "F dep" > "$STUB/m" || exit 10
    for f in skipped.test.sh kept.test.sh; do tc_store "$FXWT" "$f" "$STUB/m" 0 || exit 11; done
    sha=$(git -C "$FXWT" rev-parse HEAD); jq -cn --arg s "$sha" "{sha: \$s, failed: [\"skipped.test.sh\"], notRun: [], passed: {}, released: []}" > "$PUSHED.skipped"
    fullcached "$FXWT" "$sha" > /dev/null; cp "$FXWT.cached" "$STUB/cached"
    cp "$FXWT.run" "$STUB/run1"; rm -rf "$FXWT.run" "$FXWT.testlog"; FULLHELD=skipped.test.sh fullcached "$FXWT" "$sha" > "$STUB/held.out"; cat "$FXWT.run" > "$STUB/run2" 2>/dev/null; :'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/cached")" = kept.test.sh ] && grep -qx skipped.test.sh "$STUB/run1" || fail "the cache kept the skipped file off ($RC): $(cat "$STUB/cached" "$T/$CASE/run.out" 2>&1)"
  ! grep -q skipped.test.sh "$STUB/run2" "$STUB/held.out" && grep -qx -- '-- ok kept.test.sh (cached)' "$STUB/held.out" || fail "the suite of Push landed did not leave the skipped file out: $(cat "$STUB/run2" "$STUB/held.out")"
}

# Bug it catches: the pull request of Land as pr gave a card's own test run and did not say that the push skipped the tests.
t_anywaypr() {
  setup "[$(issue 1 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'
  la_land 1
  loop push-anyway > "$T/$CASE/any.out" 2>&1 || fail "push-anyway failed: $(paout)"
  paended
  grep -qx -- '- Before the push: Tests skipped by the owner' <<<"$(jq -r .body "$STUB/pr.7")" || fail "the pull request does not say who skipped the tests: $(jq -r .body "$STUB/pr.7" 2>&1) $(paout)"
}

# Bugs it catches: a Foreman's push gave no reason or was recorded as the owner's; it skipped the tests with no push that
# failed on one, also while a push runs its tests; or it stopped a push while the owner's standing yes for that is off.
t_anywayforeman() {
  local tip out rc evp push
  psfix
  psland 1 lib/a.test.sh 'exit 1'
  out=$(CONVEYOR_FOREMAN=1 loop push-anyway 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"must give --why"* ]] || fail "a Foreman's push with no reason was not refused (exit $rc): $out"
  tune '.auto.pushStop = false'
  ev_pipe hold
  bash -c 'read -r _ <> "$0"' "$evp" & push=$!
  jq -cn --argjson p "$push" --arg s "$(p_started "$push")" '{pid: $p, since: "2026-11-18T10:00:00Z", started: "2026-11-18T10:00:00Z", sha: "abc1234", stage: "tests", base: [],
    card: "c1", issue: 1, by: "loop", procStarted: $s, job: "1.1"}' > "$ST/pushing"
  cp "$ST/pushing" "$STUB/pushing"
  out=$(CONVEYOR_FOREMAN=1 loop push-anyway --why 'the test is wrong' 2>&1); rc=$?
  paended
  pslive "$push" && [ "$rc" = 2 ] && [[ $out == *"did not fail on a test file in Conveyor's own push tests"* ]] && [ "$(ftorigin)" != "$tip" ] || fail "the Foreman skipped tests that had not failed (exit $rc): $out"
  rm "$ST/pushing"; pushnow 'push c1 1'; cp "$STUB/pushing" "$ST/pushing"
  out=$(CONVEYOR_FOREMAN=1 loop push-anyway --why 'the test is wrong' 2>&1); rc=$?
  paended
  pslive "$push" && [ "$rc" = 2 ] && [[ $out == *"standing kind push-stop is off"* ]] && [ "$(ftorigin)" != "$tip" ] || fail "a Foreman's push went past the owner's rule (exit $rc): $out"
  echo 1 1<> "$evp"; wait "$push"; rm -f "$ST/pushing"
  out=$(CONVEYOR_FOREMAN=1 loop push-anyway --why 'the test is wrong' 2>&1) || fail "the Foreman's push failed: $out"
  paended
  [ "$(st 'select(.step == "pushed") | .testsSkipped')" = Foreman ] && jq -e '.by == "Foreman" and .why == "the test is wrong"' "$ST/pushed.skipped" > /dev/null && [[ $out == *"skipped by the Foreman: the test is wrong"* ]] \
    || fail "the Foreman's push is not recorded as theirs with the reason: $out $(cat "$ST/pushed.skipped")"
}
