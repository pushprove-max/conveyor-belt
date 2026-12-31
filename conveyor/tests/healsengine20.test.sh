#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# release fix exception of the follow-up filing (followups()) and the labels of a follow-up filed as a card with no
# GitHub issue and the Test step's start line before the push checks (cardtest()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # nicards: the record of the cards with no GitHub issue

# Bug it catches: followups() read an issue as a release fix card from a `Release fix: <version>` line inside a fenced
# example of its body, so a finding on a pipeline file became a held follow-up, not a self-heals entry (PIPEHEAL); the
# body's HTML comment, which the fence reader refuses, once made it read the whole body, fence and all.
t_h20relfence() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Fix it. The fix card body looks like this:\n\n<!-- Example follows -->\n```\nRelease fix: 1.2.0\n```\n"')]"
  tune '.pipelineFiles = ["b.txt"]'
  printf '%s\n' '[P1] b.txt:1 the loop reads the wrong file. Proof: b.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && echo "pipeheal=$PIPEHEAL"'
  local w; w=$(sed -n 's/^pipeheal=//p' "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$w" ] && grep -qF "$w" "$ST/selfheals.jsonl" 2> /dev/null && [ ! -s "$STUB/filed" ] \
    || fail "followups() on an issue that quotes 'Release fix: 1.2.0' in a fence did not put its pipeline-file finding on the self-heals list (exit $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$STUB/filed" 2>&1)"
}

# Self-heals entry h6ab7f127388c. Bug it catches: unfencedkind() blanked a refused `<!--` line with awk, so a multiline
# HTML comment containing `~~~` opened a fence that the example's opening `~~~` closed, leaving `Release fix: 1.2.0`
# unfenced so followups() filed a held follow-up instead of a self-heals entry.
t_h20relcommentfence() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "<!--\n~~~\n-->\n~~~\nRelease fix: 1.2.0\n~~~"')]"
  tune '.pipelineFiles = ["b.txt"]'
  printf '%s\n' '[P1] b.txt:1 the loop reads the wrong file. Proof: b.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && echo "pipeheal=$PIPEHEAL"'
  local w; w=$(sed -n 's/^pipeheal=//p' "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$w" ] && grep -qF "$w" "$ST/selfheals.jsonl" 2> /dev/null && [ ! -s "$STUB/filed" ] \
    || fail "followups() on an issue with a multiline HTML comment containing ~~~ before a fenced Release fix did not list the pipeline finding on selfheals (exit $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$STUB/filed" 2>&1)"
}

# Self-heals list. Bug it would catch: with rules.followupissues off, the follow-up of #7 is a card with no GitHub issue
# (fufile(), lib/fufile.sh), and no case read its labels, so a filing that dropped the parent's area label (filearea(),
# lib/areas.sh) passed: the card then sorted under no area. t_leftover (review.test.sh) reads only a GitHub issue's.
t_h20fulocalarea() {
  setup "[$(issue 7 2026-01-01 area:billing P3)]"
  loop control rules followupissues=off > /dev/null || fail "control rules did not take followupissues=off"
  echo "$NOGO3" > "$STUB/r.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ ! -s "$STUB/filed" ] \
    && [ "$(jq -c '[.cards[] | .labels]' "$(nicards)" 2>&1)" = '[["conveyor-followup","bug","P0","area:billing"]]' ] \
    || fail "the follow-up card of #7 (area:billing) with followupissues off lacks its labels (exit $RC): $(cat "$(nicards)" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: cardtest() ran the push checks (pushgate()) before the Test step's start line, so the push check's
# live record (step test) did not match the card's last line and the Board showed no slot wait or hook run. The hook
# notes the card's last line as it runs.
t_h20pushlive() {
  ckpt after_build
  local h; h=$(cd "$R" && git rev-parse --path-format=absolute --git-path hooks/pre-push) || fail "the pre-push hook's path"
  mkdir -p "${h%/*}" && printf '%s\n' '#!/usr/bin/env bash' '# CONVEYOR_PUSH_GATE' \
    "jq -c 'select(.card == \"c7\") | [.step, .of]' \"$ST/cards.jsonl\" | tail -n 1 > \"$T/$CASE/seen\"" > "$h" && chmod +x "$h" || fail "the pre-push hook"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT issue="{}" sprompt="Build it." br="" parsecheck="" tmain=""
    mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; checks() { return 1; }; block() { echo "blocked: $4"; }
    go=end; cardtest; echo "go=$go"'
  [ "$(cat "$T/$CASE/seen" 2>/dev/null)" = '["start","test"]' ] \
    || fail "the push check's hook ran while the card's last line was not the Test step's start (exit $RC): $(cat "$T/$CASE/seen" "$T/$CASE/run.out" 2>&1)"
}

# c7's locals for a direct cardtest(), its gates before the Test step stubbed. note <place>: the live record as it is there.
# shellcheck disable=SC2016 # expanded in fx_in's shell
LIVESTEP='cd "$R"; c=c7 n=7 wt=$FXWT issue="{}" sprompt="Build it." br="" parsecheck="" tmain="" away="" deferred=""
  note() { echo "$1 $(jq -c "[.step, .action, (.actionAt | fromdate > 0), (.last | fromdate > 0)]" "$wt.live" 2>/dev/null || echo none)"; }
  mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; block() { head -n 1 <<<"blocked: $4"; }; orderfix() { :; }; giveway() { :; }
  ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; fitpassed() { return 1; }
  testedhere() { return 1; }; zerobounce() { :; }; marktested() { :; }; slowtests() { :; }'

# Bug it catches: the live record went once main's pre-push hook passed, and none was written for the product checks,
# the project's checks and the choice of the tests, so the Board showed Starting, with no clock, through all of them.
t_h20testlive() {
  ckpt after_build
  local h; h=$(cd "$R" && git rev-parse --path-format=absolute --git-path hooks/pre-push) || fail "the pre-push hook's path"
  mkdir -p "${h%/*}" && printf '%s\n' '#!/usr/bin/env bash' '# CONVEYOR_PUSH_GATE' "[ ! -e \"$T/$CASE/red\" ]" > "$h" && chmod +x "$h" || fail "the pre-push hook"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$LIVESTEP"'
    # A slot wait writes its record again and again: its clock keeps the time the wait began, not the last write. The
    # time moves on at each poll, and the slot opens at the third, after two writes.
    ( polls=0; slot_pool() { SLOT_HOME=""; }; date() { echo "2026-01-01T00:00:0${polls}Z"; }; slot_try() { return 1; }; slot_mine() { :; }; slot_free() { :; }
      slot_waiting() { echo "waiting for a test slot, poll $polls"; }
      slot_wait() { polls=$((polls + 1)); [ "$polls" = 3 ] || return 1; jq -r "\"\(.action) since \(.actionAt), last is now: \(.last > .actionAt)\"" "$wt.live"; }
      pushgaterun c7 "$wt" )
    rm -f "$wt.pushgate.ok" "$wt.live"
    pushgaterun c7 "$wt"; note passed; rm -f "$wt.pushgate.ok"
    touch "$T/$CASE/red"; pushgaterun c7 "$wt"; note failed; rm -f "$T/$CASE/red"
    checks() { note product >&2; }; treecheck() { note project >&2; }; tests() { note selection; }
    cardtest; note "ended rc=$rc"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' \
    'waiting for a test slot, poll 2 since 2026-01-01T00:00:00Z, last is now: true' \
    'passed ["test","running main'"'"'s pre-push hook on the card'"'"'s change",true,true]' 'failed none' \
    'product ["test","running product checks",true,true]' 'project ["test","running project checks",true,true]' \
    'selection ["test","running test selection",true,true]' 'ended rc=0 none')" ] \
    || fail "the Test step's live record did not name each part before its tests (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a Test step that ended before watch() ran (its tests skipped, a pass used again, a check that blocks)
# left its live record behind, so the Board showed the card still at its checks and stuckcard() took it for one at work.
t_h20testlivegone() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$LIVESTEP"'
    pushgate() { :; }; checks() { :; }; treecheck() { note checks >&2; }; tests() { echo "tests ran"; }
    ( testskip() { TESTSKIPPED=off; }; cardtest; note "skipped tskip=$tskip" )
    ( testedhere() { :; }; cardtest; note "reused own=$own" )
    ( treecheck() { return 2; }; cardtest; note project )
    ( checks() { return 1; }; cardtest; note product )'
  [ "$(grep -v '^blocked: ' "$T/$CASE/run.out")" = "$(printf '%s\n' \
    'checks ["test","running project checks",true,true]' 'skipped tskip=off none' \
    'checks ["test","running project checks",true,true]' 'reused own= none' 'project none' 'product none')" ] \
    && [ "$(grep -c '^blocked: ' "$T/$CASE/run.out")" = 2 ] \
    || fail "a Test step that ran no test left its live record (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the project's checks ran again after their fix with the fix's line as the card's last one, so the
# snapshot (withlive(), pylib/snapshot/rowsio.py) dropped the live record of the Test step and the Board named no action.
t_h20testlivefix() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$LIVESTEP"'
    pushgate() { :; }; checks() { :; }; redbrief() { :; }; mockupshots() { :; }; session() { echo "{}"; }
    checkedgate() { record "$c" "$n" fix ok; }; runs=0
    treecheck() { runs=$((runs + 1)); note "run $runs after $(jq -c "select(.card == \"c7\") | [.step, .of]" "$ST/cards.jsonl" | tail -n 1)" >&2; [ $runs = 2 ]; }
    cardtest; note "ended go=$go"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' \
    'run 1 after ["start","test"] ["test","running project checks",true,true]' \
    'run 2 after ["start","test"] ["test","running project checks",true,true]' 'ended go=next none')" ] \
    || fail "the project's checks after their fix ran with no Test step begun (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: once a full pool gave the card its slot, its live record still said it waited for one while
# testdispatch() chose the tests. The slot opens at the second poll, after one write of the wait's record.
t_h20testliveslot() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$LIVESTEP"'
    pushgate() { :; }; checks() { :; }; treecheck() { :; }; polls=0
    slot_pool() { SLOT_HOME="" SLOT_N=1; }; slot_claim() { :; }; slot_ask() { :; }; slot_used() { echo 1; }; slot_free() { :; }
    slot_try() { return 1; }; slot_wait() { polls=$((polls + 1)); [ $polls = 2 ] || return 1; jq -r .action "$wt.live"; }
    testdispatch() { note dispatch; return 1; }
    cardtest; note "ended rc=$rc"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'waiting for a test slot (1 of 1 in use)' \
    'dispatch ["test","running test selection",true,true]' 'ended rc=1 none')" ] \
    || fail "the live record named the slot wait, not the choice of the tests, once the slot was held (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4535): pushgate() did not record elapsed seconds and re-ran passing pre-push hooks even when HEAD,
# index tree, hook content and push.env were unchanged, or trusted a stale/failed/symlinked cache file.
t_h20pushgatecache() {
  ckpt after_build
  local h; h=$(cd "$R" && git rev-parse --path-format=absolute --git-path hooks/pre-push) || fail "the pre-push hook's path"
  mkdir -p "${h%/*}" && echo 0 > "$T/$CASE/exit" \
    && printf '%s\n' '#!/usr/bin/env bash' '# CONVEYOR_PUSH_GATE' \
      "echo run >> \"$T/$CASE/runs\"; exit \$(cat \"$T/$CASE/exit\")" > "$h" && chmod +x "$h" || fail "the pre-push hook"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; wt=$FXWT
    unset SECONDS; SECONDS=0
    envval=A=1
    pushenv() { local -n pa=$1; pa=("$envval"); }
    pushgatelive() { SECONDS=$((SECONDS + 3)); }
    block() { record "$1" "$2" blocked "" "$(jq -cn --arg r "$4" "{reason: \$r}")"; }
    runs() { wc -l < "$T/$CASE/runs" 2>/dev/null | tr -d " "; }
    pushgate c7 7 "$wt" || exit 11
    [ "$(runs)" = 1 ] && [ "$PUSH_SEC" = 3 ] && [ -f "$wt.pushgate.ok" ] && [ ! -L "$wt.pushgate.ok" ] || exit 12
    grep -q "\"name\":\"pushgate\",\"sec\":3" "$CARDS/c7.waits" || exit 13
    # 1. Exact same inputs reuse the passing result without running the hook again.
    pushgate c7 7 "$wt" || exit 14
    [ "$(runs)" = 1 ] && [ "$PUSH_SEC" = 0 ] || exit 15
    # 2. Changed push.env forces a fresh run.
    envval=A=2
    pushgate c7 7 "$wt" || exit 16
    [ "$(runs)" = 2 ] || exit 17
    # 3. Changed hook content forces a fresh run.
    echo "# changed" >> "'"$h"'"
    pushgate c7 7 "$wt" || exit 18
    [ "$(runs)" = 3 ] || exit 19
    # 4. Changed staged index tree forces a fresh run.
    echo staged > "$wt/staged.txt" && git -C "$wt" add staged.txt
    pushgate c7 7 "$wt" || exit 20
    [ "$(runs)" = 4 ] || exit 21
    # 5. Changed HEAD forces a fresh run.
    git -C "$wt" commit --allow-empty -qm moved
    pushgate c7 7 "$wt" || exit 22
    [ "$(runs)" = 5 ] || exit 23
    # 6. A failing hook on changed inputs clears the cache token and blocks with the elapsed pushgate wait recorded.
    echo fail > "$wt/fail.txt" && git -C "$wt" add fail.txt
    echo 1 > "$T/$CASE/exit"
    pushgate c7 7 "$wt" && exit 24
    [ "$(runs)" = 6 ] && [ ! -e "$wt.pushgate.ok" ] || exit 25
    # 7. After a failure, the next attempt with exit 0 runs fresh.
    echo 0 > "$T/$CASE/exit"
    pushgate c7 7 "$wt" || exit 26
    [ "$(runs)" = 7 ] && [ -f "$wt.pushgate.ok" ] || exit 27
    # 8. A symlink cache token is not trusted.
    mv "$wt.pushgate.ok" "$wt.pushgate.real" && ln -s "$wt.pushgate.real" "$wt.pushgate.ok"
    pushgate c7 7 "$wt" || exit 28
    [ "$(runs)" = 8 ] && [ -f "$wt.pushgate.ok" ] && [ ! -L "$wt.pushgate.ok" ] || exit 29
    # 9. tidy() removes both the cache token and any temp file beside the worktree.
    : > "$wt.pushgate.ok.tmp"
    tidy "$wt"
    [ ! -e "$wt.pushgate.ok" ] && [ ! -e "$wt.pushgate.ok.tmp" ] || exit 30'
  [ "$RC" = 0 ] || fail "pushgate cache/timing check failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -se 'any(.card == "c7" and .step == "blocked" and any(.waits[]?; .name == "pushgate" and .sec >= 3))' "$ST/cards.jsonl" >/dev/null \
    || fail "blocked line after failing pushgate did not carry pushgate wait duration: $(st 'select(.card == "c7" and .step == "blocked")')"
}
