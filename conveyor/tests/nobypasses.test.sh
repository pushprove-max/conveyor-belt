#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/nobypasseslimit.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ownerland.sh" # ownerlandblock()

# Ordinary bug reviews must keep the test instruction without describing the removed proof step.
t_bugreviewnotest() {
  setup '[]'
  issue 7 2026-01-01 bug P1 > "$T/$CASE/issue.json"
  fx_wt 'echo two >> a.txt' b.txt one
  fx_in 'wt=$FXWT sk="" sf="" issue=$(cat "$T/$CASE/issue.json")
    bugfirst "$issue" && loadseen && echo "$more"'
  [ "$RC" = 0 ] && grep -qF "write or find a failing case" "$T/$CASE/run.out" \
    && grep -qF "Judge whether each new test would fail without the fix." "$T/$CASE/run.out" \
    && ! grep -Eq 'The bug-card check|The check did not run' "$T/$CASE/run.out" \
    || fail "ordinary bug without a test (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A passing file hid a renamed red case behind the same reason as a run with no file result.
t_bugproofrename() {
  local got w=$T/$CASE/cards/cfix
  redsetup ''
  got=$(redcheck $'rename:one\nc.test')
  [[ $got == "exit 2"$'\n'*"a.test: one"*"renamed or removed the case"* ]] || fail "rename: $got"
  git -C "$R" worktree remove --force "$w"
  got=$(redcheck $'one\nc.test')
  [[ $got == "exit 0"$'\n'*"passes with it"*"a.test: one"* ]] || fail "same name: $got"
  git -C "$R" worktree remove --force "$w"
  got=$(redcheck $'stop:one\nc.test')
  [[ $got == "exit 2"$'\n'*'with the change gave no result for `a.test: one`, so it proves nothing either way'* ]] || fail "no file result: $got"
}

# A partial repair used to block without showing the remaining failure to a fix session.
redpartial() {
  local repair=$1 got
  redsetup ''
  redworktree
  got=$(eng '
    c=cfix n=0 br="" from="" mode="" wt=$CONVEYOR_CARDS/cfix sf="" waitsec=0 mainsec=0 go=end fixed=0
    issue=$(redissue cfix) && sprompt=$(issuepart "$issue") && rprompt=$sprompt || exit 1
    sha=$(git rev-parse HEAD)
    session() {
      echo "${3:-build} ${4:-builder}" >> "$STUB/sessions"
      if [ "${3:-build}" = build ]; then
        # The passing file runs last and pushes the failure out of the last 30 lines.
        for i in {1..40}; do
          echo "t_pass$i() { :; }" >> "$1/c.test"
          echo "pass$i" >> "$1/ok.txt"
        done
        [ "$repair" != yes ] || mainred c2 joined.test joined.test "$sha" || return 1
      else
        echo "$2" > "$STUB/fixprompt"
        if [ "$repair" = yes ]; then
          printf "%s\n" one joined.test >> "$1/ok.txt"
          mainred c3 later.test later.test "$sha" || return 1
        fi
      fi
      echo "{}"
    }
    checked() { record "$1" "$2" "$6" ok "$7"; }
    block() { echo "$4" > "$STUB/block"; }
    cardbuild
    echo "route $go/$fixed/$tfix"
    if [ "$repair" = yes ] && [ -z "$go" ]; then
      # A proof fix before review must leave the first review its normal fix round.
      finding="[P2] a.txt:1 the change drops a case"
      printf "%s\n" "$finding" "VERDICT: NO-GO" > "$wt.review"
      printf "{\"finding\":\"%s\",\"effect\":\"harm\",\"round1\":true}\n" "$finding" > "$wt.effects"
      res=NO-GO fin="" earlier="" pass=1 rounds=0 rebased="" lfix="" privfix=0 p1fix=""
      afterreview && echo "review $after $stop"
      notesctl="" extra="{}"
      landfile() { :; }
      landfinish
      locked redpick
    fi' 2>&1) || fail "partial proof: $got"
  [ "$(cat "$STUB/sessions")" = $'build builder\nfix testFix' ] &&
    grep -qF '`a.test: one` still fails with the change' "$STUB/fixprompt" &&
    grep -qF 'FAIL [one]: broken' "$STUB/fixprompt" || fail "missing fix or failed output: $got"
  if [ "$repair" = yes ]; then
    [[ $got == *'review fix'* ]] || fail "proof fix ended review early: $got"
    [[ $got == *'route /1/1'* ]] && grep -qF 'joined.test' "$STUB/fixprompt" &&
      grep -qF 'joined.test' "$STUB/redlist" &&
      jq -e '.reds[0] | (.card != "" and .card != "cfix") and [.cases[].case] == ["later.test"]' "$ST/mainred.json" >/dev/null ||
      fail "the fix missed the new case, checked a later one or lost it at landing: $got"
  else
    [[ $got == *'route end/1/1'* ]] && grep -qF '`a.test: one` still fails with the change' "$STUB/block" ||
      fail "a second failure must block after one fix: $got"
  fi
}
t_redpartialreview() { redpartial yes; }
t_redpartialblock() { redpartial no; }

# The files given, each line indented, for a failure message: the fixture's own run logs `== a.test.sh` and
# `-- ok a.test.sh` lines, which the Test step running this file would read as a second test file and stop the run.
indented() { cat "$@" 2>&1 | sed 's/^/  /'; } # <file>...

pushproofsetup() {
  setup '[]'
  echo '{"reds":[{"card":"c7","push":{}}]}' > "$ST/mainred.json" || fail "the push repair"
  echo 'bash "$CONVEYOR_TEST_FILE"' > "$STUB/mainrun-cmd"
  issue 7 2026-01-01 > "$T/$CASE/issue.json" || fail "the issue"
}

# Bug it catches (#3150): a changed test file that reads its stdin to the end waited with no end in the check of a bug
# card, as its stdin was not at its end. a.test.sh reads its stdin whole, then fails on main's code (a.txt has one line
# fewer) and passes with the fix. With stdin from /dev/null the read ends at once and the check holds the test as its
# proof (exit 0); with stdin left open the file waits until its `# timeout: 20` line stops it, which proves nothing.
t_bugproofstdin() {
  pushproofsetup
  local n=$(($(wc -l < "$R/a.txt") + 1)) t0=$SECONDS
  fx_wt "echo two >> a.txt; printf '%s\n' '# timeout: 20' 'cat > /dev/null' '[ \"\$(wc -l < a.txt)\" -ge $n ]' > a.test.sh" b.txt one
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 0 ] && [ $((SECONDS - t0)) -lt 20 ] && grep -qF 'at least one fails without the fix, as it should' "$FXWT.unfixed" \
    || fail "a.test.sh, which reads its stdin to the end, was not held as proof before its 20 s limit (exit $RC, $((SECONDS - t0)) s): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3150): a test file that ran past its time limit on main's code was taken as a failing test, so a file
# that waits for ever (the Board's pool worker, run as a test file) was taken as proof of the bug. a.test.sh sleeps
# past its `# timeout: 2` line: the check ends it at that limit (the result names the 2 s limit, and the check ends
# before a 10 s stop could), and the card gets the reason of a run with no failing test (UNFIXED, exit 1), not a proof
# (exit 0) and not a block for a run with no result (exit 2).
t_bugprooflate() {
  pushproofsetup
  # Start the clock in the file so proof worktree setup cannot use up the ten seconds.
  fx_wt "echo two >> a.txt; printf '%s\n' '# timeout: 2' 'echo \$EPOCHSECONDS > \"\$STUB/start\"' 'sleep 60' > a.test.sh" b.txt one # sleep: the file must outrun its limit
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/why"; exit $r'
  local t0
  read -r t0 < "$STUB/start" || fail "a.test.sh did not record its start"
  [ "$RC" = 1 ] && [ $((EPOCHSECONDS - t0)) -lt 10 ] && [ "$(cat "$T/$CASE/why" 2>/dev/null)" = 'the new tests pass without the fix, so they do not prove it' ] \
    && grep -qF 'a.test.sh timed out: it ran past its time limit, 2 s,' "$FXWT.unfixed" && grep -qF 'but no test failed in it' "$FXWT.unfixed" \
    || fail "a.test.sh, which sleeps past its 2 s limit, did not end at that limit with the reason of a run with no failing test (exit $RC, $((EPOCHSECONDS - t0)) s, reason $(cat "$T/$CASE/why" 2>&1)): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3150 review): one file a time limit ended hid that another file gave no result. a.test.sh sleeps past
# its `# timeout: 2` line; b.test.sh logs that it was not started for want of room (`TESTRUN host`, as test-file.sh
# does). The check runs once more and blocks on b.test.sh's missing result (exit 2), not sends the card back as a run
# with no failing test (exit 1).
t_bugprooflatenoresult() {
  pushproofsetup
  fx_wt "echo two >> a.txt; printf '%s\n' '# timeout: 2' 'sleep 60' > a.test.sh; printf '%s\n' 'printf \"TESTRUN host\tb.test.sh\tno room\n\" >> \"\$CONVEYOR_TEST_LOG/test-file.log\"' 'exit 1' > b.test.sh" b.txt one # sleep: a.test.sh must outrun its limit, which only time passing does
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 2 ] && grep -qF 'the proof run on main gave no result for b.test.sh' "$FXWT.unfixed" \
    || fail "b.test.sh, which gave no result beside a.test.sh that timed out, did not block the check on its missing result (exit $RC): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3150 review): the bug-card check's run (testlist.sh bugrun()) named only the first file a time limit
# stopped in <worktree>.late, so with two such files the check took the second as a file with no result and blocked
# the card (exit 2). a.test.sh and c.test.sh each sleep past their `# timeout: 2` line: the card gets the reason of a run
# with no failing test (exit 1).
t_bugprooflatetwo() {
  pushproofsetup
  fx_wt "echo two >> a.txt; printf '%s\n' '# timeout: 2' 'sleep 60' > a.test.sh; cp a.test.sh c.test.sh" b.txt one # sleep: the files must outrun their limit, which only time passing does
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/why"; exit $r'
  [ "$RC" = 1 ] && [ "$(cat "$T/$CASE/why" 2>/dev/null)" = 'the new tests pass without the fix, so they do not prove it' ] \
    || fail "a.test.sh and c.test.sh, which both sleep past their 2 s limit, did not give the reason of a run with no failing test (exit $RC, reason $(cat "$T/$CASE/why" 2>&1)): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# A product file outside the test map used to count as proof without a test.
t_unmappedbug() {
  setup '[]'
  fx_wt 'echo true > unmapped.sh' b.txt one
  # shellcheck disable=SC2016
  fx_in 'echo "{\"reds\":[{\"card\":\"c7\",\"push\":{}}]}" > "$MAINRED" || exit 9
    bugproof c7 "$FXWT" "$(issue 7 2026-01-01)"; r=$?; echo "$BUGWHY"; exit $r'
  [ "$RC" = 1 ] && grep -q 'focused test' "$T/$CASE/run.out" || fail "unmapped bug returned $RC: $WHY $(cat "$T/$CASE/run.out")"
}

# Solo used to skip the hidden run, even though the builder could not run it.
t_solohidden() {
  setup '[]'
  fx_wt 'echo two >> a.txt' b.txt one
  # shellcheck disable=SC2016
  fx_in 'c=c7 n=7 wt=$FXWT issue=$(issue 7 2026-01-01) docpass="" br="" sprompt="" mk="" sec=0
    redbrief() { :; }; settle() { :; }
    CARDCTL="{\"cap\":1,\"rules\":{\"teststep\":\"solo\",\"teststeponly\":false}}"
    ctl() { echo "$CARDCTL"; }
    parsecheck=""
    lintgate() { :; }; contractgate() { :; }; began() { :; }; pushgate() { :; }; checks() { :; }
    orderfix() { :; }; treecheck() { :; }; ownland() { return 1; }
    hiddentest() { HIDDENREC="{\"pass\":true}"; }
    record() { echo "$5"; exit; }
    cardlanding'
  jq -e '.hidden.pass and (.reason | contains("Off with 1 card"))' "$T/$CASE/run.out" >/dev/null || fail "solo bypassed hidden tests: $(cat "$T/$CASE/run.out")"
}

# A failed pack or history read must not clear a push or replace the previous pass.
t_pushreadfail() {
  setup '[]'
  local reader
  for reader in packget stdb "git rev-list"; do
    # shellcheck disable=SC2016
    fx_in 'cd "$R"; reader="'"$reader"'"; echo previous > "$PUSHED.tested"
      pushcheck() { return 0; }; pushall() { return 1; }
      packget() { [ "$reader" != packget ] || return 1; fc=bash; tc=bash; lm=""; }
      stdb() { [ "$reader" != stdb ]; }
      git() { [ "$reader" != "git $1" ] && command git "$@"; }
      pushtests c7 7 HEAD; r=$?
      [ "$r" = 1 ] && [ "$(cat "$PUSHED.tested")" = previous ]'
    [ "$RC" = 0 ] && grep -Fq "$reader" "$T/$CASE/run.out" || fail "$reader failure did not hold push and preserve pass: $(cat "$T/$CASE/run.out")"
  done
}

# A conditional yes sent Land it back to the review limit. Batch would divert the P2 to self-heals.
t_ownerland() {
  ownerlandblock
  issue 7 2026-01-01 | jq '[.body += "\nVisible change approved: yes; condition: keep the label"]' > "$STUB/issues.json"
  loop retry 7 --land || fail "owner could not land the kept review"
  rulecard 7
  ownerlanded
}

ownerlanded() {
  [ "$(git -C "$R" show main:a.txt | tail -1)" = two ] &&
    jq -se 'map(select(.issue == 7)) | any(.step == "landed") and any(.step == "test" and .result == "pass") and all(.step != "build" and .step != "review")' "$ST/cards.jsonl" >/dev/null ||
    fail "kept patch did not land directly: $(st 'select(.issue == 7) | [.step,.result,.reason]')"
  releasedfinding
}

releasedfinding() {
  local fu
  fu=$(st 'select(.issue == 7 and .step == "filed") | .followups[]')
  [[ $fu =~ ^[0-9]+$ ]] && jq -e --argjson n "$fu" '(.startSeen | index($n)) != null and (.held | index($n)) == null' "$ST/control.json" >/dev/null ||
    fail "expected one released follow-up ($fu): $(jq '{startSeen,held}' "$ST/control.json")"
}

# A new filing process lost Land it and sent the P2 to the batch instead of releasing it.
t_ownerlandrefile() {
  ownerlandblock
  loop retry 7 --land || fail "retry refused the kept review"
  failfiling
  loop retry 7 || fail "could not retry the failed filing"
  ownerlanded
}

failfiling() {
  echo "echo 'HTTP 502: Bad Gateway' >&2; exit 1" > "$STUB/create-cmd"
  rulecard 7
  jq -se 'any(.step == "landed") and any(.step == "blocked" and .filing == true)' "$ST/cards.jsonl" >/dev/null ||
    fail "filing did not block after landing"
  rm -f "$STUB/create-cmd"
}

# Main moves after the kept patch applied. The review limit must still allow one port review.
t_ownerlandclash() {
  ownerlandblock
  G=$STUB sandboxstubs
  echo '[ -e "$STUB/moved" ] || { : > "$STUB/moved"; echo main >> "$R/a.txt"; git -C "$R" commit -qam "main moves"; }' > "$STUB/test-cmd"
  echo "$GO" > "$STUB/review.1"
  loop retry 7 --land || fail "retry refused the kept review"
  rulecard 7
  jq -se 'map(select(.issue == 7)) | any(.step == "rebase" and .port == true) and
    ([.[] | select(.step == "review")] | length) == 1 and any(.step == "landed")' "$ST/cards.jsonl" >/dev/null &&
    [ "$(git -C "$R" show main:a.txt | tail -2)" = $'main\ntwo' ] ||
    fail "the port did not land after one review: $(st '[.step,.result,.reason]')"
}

# Land it at reviewsmax blocked the merge when a competing claim moved main before Test.
t_ownerlandwait() { ownerlandwait session; }
# The fast resolver also sent high-consequence merges back to the exhausted limit.
t_ownerlandfast() { ownerlandwait judge; }
# An ordered card passing during Test left a small resolver merge blocked at reviewsmax.
t_ownerlandordered() { ownerlandwait judge ordered; }

# A second port after a NO-GO replaced the owner's kept finding with the first port's finding.
t_ownerlandtwice() { ownerlandtwice session; }
# A second fast merge lost the first merge review's finding when the next review said GO.
t_ownerlandfasttwice() { ownerlandtwice judge; }

ownerlandtwice() {
  ownerlandwait "$1" twice
  jq -se --arg kind "$1" 'map(select(.issue == 7)) | (map(select(.step == "fit" and .fitKind == $kind and .result == "ok")) | length) == 2 and
    (map(select(.step == "review") | .result) == ["NO-GO","GO"]) and any(.step == "landed")' "$ST/cards.jsonl" >/dev/null ||
    fail "the second port did not land: $(st '[.step,.result,.reason]')"
  jq -se 'length == 2 and any(.title | contains("second line needs a period")) and any(.title | contains("missing heading"))' "$STUB/filed" >/dev/null ||
    fail "the second port lost a finding: $(jq -r .title "$STUB/filed")"
}

ownerlandwait() {
  ownerlandblock
  G=$STUB sandboxstubs
  rulewt c8-8 'echo main >> a.txt'
  echo 'printf "one\nmain\ntwo\n" > a.txt' > "$STUB/build"
  echo "$GO" > "$STUB/review.1"
  loop retry 7 --land || fail "retry refused the kept review"
  local resolver=''
  if [ "$1" = judge ]; then
    # shellcheck disable=SC2016 # The judge runs in the engine shell.
    resolver='
      judgeon() { :; }
      judgecall() {
        jq -cn --arg text "$(tail -n +2 "$R/a.txt")" "{\"1\":\"combined\\nchanges\\n\" + \$text + \"\\ntwo\"}" > "$1.judge"
        echo "{\"sec\":1}"
      }'
    [ "${2:-}" = ordered ] || resolver+=$'\nFITLINES=1'
  fi
  if [ "${2:-}" = twice ]; then
    # A saved test pass defers the second fit to the locked landing instead of settle.
    loop control rules testskip=on >/dev/null || fail "could not select the fit before landing"
    echo 'git show HEAD:a.txt > a.txt && echo two >> a.txt' > "$STUB/build"
    # shellcheck disable=SC2016 # Take the turn while the first port is under review.
    resolver+='
      reviewed() {
        if [ "$pass" = 1 ]; then
          local peer=$CARDS/c9-9
          git -C "$R" worktree add -q --detach "$peer" main &&
            echo third >> "$peer/a.txt" && git -C "$peer" add a.txt &&
            record c9-9 9 picked ok &&
            record c9-9 9 review GO "{\"patch\":\"$(cardpatch "$CARDS/c9-9")\"}" &&
            echo "{}" > "$peer.ready" && tested "$peer" &&
            locked claim c9-9 "$peer" "$$" &&
            jq -e ".to == 9" "$1.claim" >/dev/null &&
            echo third >> "$R/a.txt" && git -C "$R" commit -qam "main moves again" &&
            record c9-9 9 landed ok || return 1
          printf "%s\n" "[P2] [kept] a.txt:1 missing heading" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"
        else cat "$STUB/review.1" > "$1.review"; fi
        echo "{}"
      }'
  fi
  # shellcheck disable=SC2016 # The peer claims and commits in the engine shell.
  resolver+='
    cd "$R" || exit 3
    peerclaim() { record c8-8 8 picked ok && locked claim c8-8 "$CARDS/c8-8" "$$" || exit 3; }
    peerland() { echo main >> "$R/a.txt" && git -C "$R" commit -qam "main moves" && record c8-8 8 landed ok || exit 3; }'
  if [ "${2:-}" = ordered ]; then
    loop control order 8 >/dev/null || fail "could not put the competing card first"
    # shellcheck disable=SC2016 # Only the first Test loses its claim to the ordered card.
    resolver+='
      tests() {
        if [ "$pass" = 0 ]; then
          peerclaim
          jq -e ".passed" "$wt.claim" >/dev/null || exit 3
          peerland
        fi
      }'
  else
    # shellcheck disable=SC2016 # Forward other waits in the engine shell.
    local timer='command sleep "$@"' # sleep: preserve engine timers outside the claim wait
    # shellcheck disable=SC2016 # The wait runs in the engine shell.
    resolver+='
      peerclaim
      sleep() {
        if [ "${FUNCNAME[1]}" = settle ]; then peerland
        else '"$timer"'; fi
      }'
  fi
  rulecard 7 "$resolver"
  [ "${2:-}" != twice ] || return 0
  jq -se --arg kind "$1" 'map(select(.issue == 7)) | any(.step == "fit" and .fitKind == $kind and .result == "ok") and
    ([.[] | select(.step == "review")] | length) == 1 and any(.step == "test" and .result == "pass") and
    any(.step == "landed") and any(.step == "filed" and (.followups | length) == 1)' "$ST/cards.jsonl" >/dev/null &&
    [ "$(git -C "$R" show main:a.txt | tail -2)" = $'main\ntwo' ] ||
    fail "merge before Test did not land after one review: $(st '[.step,.result,.reason]')"
}

# Land it must neither fix nor land a patch that turns a test red.
t_ownerlandred() {
  ownerlandblock
  echo 'exit 1' > "$STUB/test-cmd"
  loop retry 7 --land || fail "retry refused the kept patch"
  rulecard 7
  jq -se 'any(.step == "test" and .result == "fail") and any(.step == "blocked" and (.reason | startswith("test:"))) and all(.step != "landed" and .step != "fix")' "$ST/cards.jsonl" &&
    [ "$(git -C "$R" show main:a.txt | tail -1)" != two ] || fail "red test did not stop Land it: $(st '.step,.reason')"
}

# Missing work must not move even one record to the retried list.
t_ownerlandmissing() {
  local before why
  ckpt blocked_kept
  before=$(cat "$ST/cards.jsonl")
  rm "$ST/kept/c7/c7.patch"
  why=$(loop retry 7 --land 2>&1) && fail "land accepted a missing patch"
  [[ $why == *"kept patch"* ]] && [ "$before" = "$(cat "$ST/cards.jsonl")" ] && [ ! -s "$ST/retried.jsonl" ] ||
    fail "missing patch changed the card or gave no reason: $why"
}

# The owner releases even pipeline P0 and P1 findings, each once when the merge repeats one.
t_ownerlandfindings() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.pipelineFiles = ["b.txt"]'
  local p1='[P1] b.txt:1 reads the wrong file'
  printf '%s\n' "$p1" '[P0] a.txt:2 drops a record' "$p1" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  # shellcheck disable=SC2016
  fx_in 'rland=owner-land followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && jq -e --slurpfile ids "$T/$CASE/run.out" '($ids[0] | unique) as $f
    | ($f | length) == 2 and ($ids[0] | length) == 2 and ($f - .startSeen) == [] and ($f - .held) == $f' "$ST/control.json" >/dev/null ||
    fail "P0 and P1 were grouped, held or duplicated: $(cat "$T/$CASE/run.out")"
}

# The review limit released a held pipeline finding and split the other findings into separate issues.
t_limitgroups() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Release fix: 1.1.0"')]"
  tune '.pipelineFiles = ["b.txt"]'
  printf '%s\n' '[P2] a.txt:1 missing word' '[P3] a.txt:2 missing period' '[P2] b.txt:1 missing check' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  # shellcheck disable=SC2016
  fx_in 'atmax=1 followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && jq -e --slurpfile ids "$T/$CASE/run.out" '$ids[0] as $f |
    ($f | length) == 2 and (.startSeen | index($f[0])) != null and (.held | index($f[0])) == null
    and (.held | index($f[1])) != null' "$ST/control.json" >/dev/null ||
    fail "expected one released group and one held pipeline follow-up: $(cat "$T/$CASE/run.out")"
}

# Full auto gave the second review block back to land without review.
t_noreviewland() {
  setup "[$(issue 7 2026-01-01)]"
  local c=c20261101T000300-main-7 ledger=$T/$CASE/ledger.jsonl
  CONVEYOR_LEDGER=$ledger loop auto on >/dev/null && loop auto standing review-retry on >/dev/null || fail "could not start review-retry"
  mkdir -p "$ST/kept/c2" && echo patch > "$ST/kept/c2/$c.patch" || fail "could not keep the blocked patch"
  jq -cn --arg c "$c" '{card:$c, issue:7, repo:"main", step:"blocked", result:"blocked", kept:"kept/c2",
    sha:"", tokens:{claude:0,codex:0}, time:"2026-12-01T00:00:00Z",
    reason:"the fix for [P1] a.txt did not hold after 3 rounds"}' > "$ST/cards.jsonl"
  jq -c '. + {card:"c20261101T000000-main-7", time:"2026-11-01T00:01:00Z", retriedAt:"2026-11-01T00:02:00Z",
    retriedBy:"review-retry", kept:"kept/c1"}
    | ., (. + {card:"c20261101T000200-main-7", time:"2026-11-01T00:02:30Z", retriedAt:"2026-11-01T00:02:45Z",
      retriedBy:"owner", kept:"kept/owner"})' "$ST/cards.jsonl" > "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl; needsjob'
  jq -es --arg c "$c" 'all(.card != $c)' "$ST/retried.jsonl" >/dev/null || fail "the owner's retry let auto retry $c again"
  CONVEYOR_LEDGER=$ledger CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" list | jq -e --arg id "blocked-$c" \
    'any(.[]; .id == $id and (.question | contains("blocked by its review again")))' >/dev/null \
    || fail "no second review decision for $c: $(cat "$T/$CASE/run.out")"
}

# A GO after a serious fix left a deferred P2 without a verdict for retry.
t_limitkept() {
  mixedfix 'echo "echo '\''HTTP 502: Bad Gateway'\'' >&2; exit 1" > "$STUB/create-cmd"
    limitreview "$GO" || exit 4
    '"$LIMITLAND"' || :'
  [ "$RC" = 0 ] || fail "kept deferred P2 flow failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -se '[.[] | select((.step | IN("review","fix","landed")) or (.step == "blocked" and .filing == true)) | .step] == ["review","fix","review","landed","blocked"]
    and any(.step == "review" and .result == "GO")' "$ST/cards.jsonl" >/dev/null ||
    fail "filing did not block after review, fix, GO and landing: $(st '[.step,.result,.filing,.reason]')"
  local k
  k=$(st 'select(.step == "blocked" and .filing == true) | .kept')
  [ -n "$k" ] && grep -qF 'missing period' "$ST/$k"/*.review || fail "missing deferred P2: $k"
  # shellcheck disable=SC2016 # expanded inside fx_in
  KEPT="$ST/$k" fx_in 'verdict "$KEPT"/*.review'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = NO-GO ] ||
    fail "no kept verdict for the deferred P2: $k"
}

# A test repair at the limit blocked before review or lost the P2 on GO.
t_limitrepair() {
  onereview
  echo '[ "$(wc -l < a.txt)" -ge 3 ]' > "$STUB/test-cmd"
  rulecard 7
  [ "$RC" = 0 ] || fail "card failed: $(tail -n 20 "$T/$CASE/run.out")"
  jq -se 'map(select(.issue == 7)) | all(.step != "blocked") and
    ([.[] | select(.step | IN("review","fix","landed","filed")) | .step] == ["review","fix","review","landed","filed"])
    and any(.step == "test" and .result == "fail") and any(.step == "review" and .result == "GO")' "$ST/cards.jsonl" >/dev/null &&
    grep -qF "missing period" "$STUB/filed" && [ "$(wc -l < "$R/a.txt")" = 3 ] ||
    fail "repair lost the released P2: $(st '[.step,.result,.reason]')"
  releasedfinding
}

limitblocked() {
  mixedfix 'limitreview "[P1] [E1] a.txt:2 drops the total" "USER-VISIBLE: no" "VERDICT: NO-GO" || exit 4
    cardfix'
  [ "$RC" = 0 ] && jq -se 'any(.step == "blocked" and (.reason | contains("did not hold")))' "$ST/cards.jsonl" >/dev/null ||
    fail "no repeat block (exit $RC): $(st '[.step,.reason]')"
  G=$STUB sandboxstubs
}

# A repeated serious finding blocked with only the latest review, losing the deferred P2 on retry.
t_limitretry() {
  limitblocked
  loop retry 7 --land || fail "could not land the kept fix"
  # A lint repair replaces the kept review. Deferred P2s used to mask its P1.
  echo "$GO" > "$STUB/review.1"
  rulecard 7 'lintgate() { if [ "$mode" = land ]; then echo lint >> "$wt/a.txt" && git -C "$wt" add a.txt || return 1; return 2; fi; }'
  grep -qF 'drops the total' "$STUB/filed" || fail "retry lost the kept P1 after lint: $(tail "$T/$CASE/run.out")"
  grep -qF 'missing period' "$STUB/filed" || fail "retry lost P2: $(st '[.step,.reason]')"
}

# The retry inherited the review limit and blocked the first time its own fix failed.
rebuiltretry() {
  local end=$1 finding=$'[P1] a.txt:1 wrong word\nUSER-VISIBLE: no\nVERDICT: NO-GO'
  limitblocked
  loop retry 7 || fail "could not retry the blocked patch"
  echo "$finding" > "$STUB/review.1"
  echo "$finding" > "$STUB/review.2"
  if [ "$end" = landed ]; then echo "$GO"; else echo "$finding"; fi > "$STUB/review.3"
  # The card loop must carry the old reviews through a new build and review both fixes.
  rulecard 7
  [ "$RC" = 0 ] && jq -se --arg end "$end" '
    map(select(.issue == 7 and (.step | IN("build","review","fix","blocked","landed")))) |
    map(.step) == ["build","review","fix","review","fix","review",$end] and
    (if $end == "landed" then .[-2].result == "GO" else .[-2].stop == "repeat" end)
  ' "$ST/cards.jsonl" >/dev/null || fail "expected $end after two retry fixes: $(st '[.step,.result,.reason]')"
}

t_retryfixgo() { rebuiltretry landed; }
t_retryfixblock() { rebuiltretry blocked; }

# Two proofs of one finding used to create two batch entries after a test repair.
t_limitduplicate() {
  nogo_onereview p2followups=batch
  printf '%s\n' '[P2] a.txt:2 missing period. Proof: ends in a letter' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  # shellcheck disable=SC2016 # runs inside fx_in with the engine loaded
  fx_in "$LIMITSTATE"'
    tfix=1 last=1 res=NO-GO
    limitreview "[P2] a.txt:2 missing period. Proof: read line 2" "USER-VISIBLE: no" "VERDICT: NO-GO" || exit 3
    '"$LIMITLAND"' && [ "$go" = landed ]'
  [ "$RC" = 0 ] &&
    jq -se '[.[] | select(.step | IN("review","landed")) | .step] == ["review","review","landed"]' "$ST/cards.jsonl" >/dev/null &&
    jq -se 'map({finding, s: (.sightings // 0)}) == [{finding: "[P2] a.txt:2 missing period. Proof: read line 2", s: 0}]' "$ST/selfheals.jsonl" >/dev/null ||
    fail "expected only the latest proof once (exit $RC): $(st '[.step,.result]') $(cat "$ST/selfheals.jsonl" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

# The first P1 landed unfixed and the deferred P2 bypassed the owner's batch rule.
t_limitserious() {
  mixedfix 'limitreview "$GO" || exit 4
    '"$LIMITLAND"' && [ "$go" = landed ]' p2followups=batch
  [ "$RC" = 0 ] && grep -Fq 'drops the total' "$STUB/brief" && ! grep -Fq 'missing period' "$STUB/brief" &&
    [ "$(git -C "$R" show main:a.txt)" = $'one\ntwo\nfixed' ] &&
    jq -se '[.[] | select(.step | IN("review","fix","blocked","landed")) | .step] == ["review","fix","review","landed"]
      and any(.step == "review" and .result == "GO")' "$ST/cards.jsonl" >/dev/null &&
    jq -se 'map(.finding) == ["[P2] b.txt:1 missing period"]' "$ST/selfheals.jsonl" >/dev/null &&
    [ ! -s "$STUB/filed" ] ||
    fail "wrong fix or filing for mixed review (exit $RC): $(st '[.step,.result,.reason]') $(cat "$T/$CASE/run.out")"
}

# A fresh P1 after a fix must reach the dollar check even above the review count.
t_limitspend() {
  nogo_onereview cardusd=2 issueusd=off
  fx_settings
  G=$STUB sandboxstubs
  seatset model claude-opus-5-5 && seatset reviewer gpt-6.1-sol || fail "could not price both seats"
  printf '%s\n' '{"type":"result","is_error":false,"result":"done","usage":{"input_tokens":10,"output_tokens":1000000}}' > "$STUB/claude-usage"
  # shellcheck disable=SC2016 # runs inside fx_in with the engine loaded
  fx_in "$LIMITSTATE"'
    trap warmoff EXIT
    go=end
    cardfix && [ "$go" = next ] || exit 3
    limitreview "[P1] a.txt:3 loses the next entry" "USER-VISIBLE: no" "VERDICT: NO-GO" || exit 4
    cardfix'
  [ "$RC" = 0 ] && jq -se '([.[] | select(.step == "review") | .result] == ["NO-GO","NO-GO"]) and
    any(.step == "blocked" and (.reason | contains("stopped at the dollar limit of the card"))) and all(.step != "landed")' "$ST/cards.jsonl" >/dev/null ||
    fail "P1 loop missed the card limit (exit $RC): $(st '[.step,.result,.reason]') $(cat "$T/$CASE/run.out")"
}

# A GO at the limit blocked the rebuild before the merged patch could be reviewed.
t_conflictreviewlimit() {
  onereview
  echo "$GO" > "$STUB/review.1"
  echo "main competing" > "$STUB/move"
  rulecard 7
  [ "$RC" = 0 ] || fail "card failed: $(tail -n 20 "$T/$CASE/run.out")"
  jq -se '[.[] | select(.step | IN("review","rebase","blocked","landed")) | .step] == ["review","rebase","review","landed"]
    and all(.[] | select(.step == "review"); .result == "GO")' "$ST/cards.jsonl" >/dev/null &&
    [ "$(git -C "$R" show main:a.txt)" = $'main\ntwo' ] ||
    fail "merge after GO did not land: $(st '[.step,.result,.reason]')"
}

# A Markdown resolution needs review even when the rest of the patch is unchanged and the merge is not in doubt.
t_reviewmarkdown() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in conflicted
  conflicted 7 '
    reviewcount=3
    git -C "$wt" restore --staged --worktree a.txt || exit 3
    echo card >> "$wt/b.txt"; echo card > "$wt/README.md"
    echo main > README.md; git add README.md && git commit -qm docs || exit 3
    land1; t=${t/a.txt/README.md}
    session() { echo card >> "$1/b.txt"; echo resolved > "$1/README.md"; echo "{}"; }
    checked() { :; }
    go=end; landconflict; outcome; test ! -s "$wt.whole"'
  jq -e '.go == "next" and .rebased == "1" and .kept == ""' <<<"$OUTCOME" >/dev/null || fail "Markdown rebuild skipped review: $OUTCOME"
}
