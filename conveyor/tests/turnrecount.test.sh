#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: what the loop's turn (lib/run.sh) counts again after its count: a `land-branch` card started before
# the pick commits (pick(), lib/pickserver.sh), the machine hold's look on a moved pin (turncount(), pinends()), the
# counts loop.json says after the picks (turnpickstep()), what a turn that asks GitHub for nothing does (turnask()),
# and a pause saved between two picks of one turn (turnpicks(), lib/pick.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh" # gonecard()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# loop: only run owns the child and decides whether a failed turn reaches a pick.
t_recordrestart() {
  setup '[]'
  serveeng "$SRC" 'nojobs
    unset CONVEYOR_STDB_DIRECT
    # A card must not see the socket inherited from the loop before exec.
    export CONVEYOR_STDB_SOCK=$STUB/old/sock
    checksession() {
      ! printenv CONVEYOR_STDB_SOCK && [[ " ${tmpbinds[*]} " != *" $recorddir/sock "* ]]
    }
    startpicked() {
      # A card must use its own code even if the server dies between the write and its return.
      [ -z "${CONVEYOR_STDB_SOCK:-}" ] && [ -z "${recorddir:-}" ] || exit 7
      python3() {
        command python3 "$@" || return
        if [[ $* == *" append cards"* ]]; then
          kill -KILL "$recordpid" || exit 5
          echo written >> "$STUB/writes"
        fi
      }
      record c7 7 picked ok
    }
    pushstart() {
      [ "$(printenv CONVEYOR_STDB_SOCK)" = "$recorddir/sock" ] && [ -S "$CONVEYOR_STDB_SOCK" ] || exit 3
      echo "$recorddir" > "$STUB/server"
      # Even a session launched with a live socket must get neither its path nor its mount.
      apitries "$STUB/work" build "$STUB/out" checksession || exit 4
      ( wakeloop() { :; }; cardrun c7 7 )
      [ "$(<"$CARDS/c7.exit")" = 0 ] && [ "$(<"$STUB/writes")" = written ] || exit 9
      wait "$recordpid" 2>/dev/null
      return 0
    }
    turnended() { jq -es "map(.issue) == [7]" <<< "$TURNOPEN" || exit 6; exit 0; }
    run 1' > "$STUB/run.out" 2>&1 && grep -q "restarting the record server" "$STUB/run.out" \
    || fail "the loop lost the open card after its server died: $(tail "$STUB/run.out")"
  [ ! -e "$(<"$STUB/server")" ] || fail "the loop left its restarted server socket behind"
}

# loop: only run can switch the whole turn to direct reads when the server fails to start.
t_recordnostart() {
  setup '[{"number":7,"title":"build"}]'
  serveeng "$SRC" 'nojobs
    unset CONVEYOR_SH_ACCEL_SO BASH_ENV
    # Direct fallback must not restore the socket inherited across exec.
    export CONVEYOR_STDB_SOCK=$STUB/old/sock
    export XDG_CACHE_HOME=$STUB/empty
    if [ "$(type -t jq)" = builtin ]; then enable -d jq; fi
    recordlaunch() { return 1; }
    pushstart() {
      [ -z "${CONVEYOR_STDB_SOCK:-}" ] && [ "$(type -t jq)" = file ] || exit 3
      record c7 7 picked ok || exit 4
    }
    turnended() { jq -es "map(.issue) == [7]" <<< "$TURNOPEN" || exit 5; exit 0; }
    run 1' > "$STUB/run.out" 2>&1 && grep -q "runs Python directly" "$STUB/run.out" \
    || fail "run failed to use external jq and direct reads: $(tail "$STUB/run.out")"
}

# The machine must enable a cached build even when its own shell started without BASH_ENV.
t_machineaccel() {
  shaccel_host || return 0
  setup '[]'
  shaccel_env XDG_CACHE_HOME="$STUB/cache" bash "$SRC/tools/sh-accel/load.sh" || fail "cannot build sh-accel"
  serveeng "$SRC" '
    . "$SRC/lib/machine.sh"
    unset CONVEYOR_SH_ACCEL_SO BASH_ENV
    export XDG_CACHE_HOME=$STUB/cache
    if [ "$(type -t jq)" = builtin ]; then enable -d jq; fi
    subreaper() { return 0; }
    MACH=$STUB/machine
    machinegone() {
      [ "$(type -t jq)" = builtin ] && [ "$(type -t stdb_rpc)" = builtin ] && jq -en "true" || exit 3
      exit 0
    }
    machineloop' || fail "machine did not load cached jq and stdb_rpc"
}

# A separate process walk for each root used to read the process list repeatedly.
t_recordtrees() {
  setup '[]'
  fx_in 'ps() { echo read >> "$STUB/reads"; printf "%s\n" "30 20" "20 10" "50 40"; }
    localprocs=$(p_children) || exit 1
    tree 10; tree 40'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/reads")" = read ] && [ "$(cat "$T/$CASE/run.out")" = $'10\n20\n30\n40\n50' ] \
    || fail "two trees did not share one process list: $(tail "$T/$CASE/run.out")"
}

# Review finding E2 of self-heals entry h8532fbcface7. Bug it catches: the turn's ordinary pick checked the cap only
# against the turn's count, so a `land-branch` card that started during the same-file check (overlap(), outside the
# records' lock) was missed: at cap 2 with one loop card building, the pick started #7 as a third card. The stand-in
# overlap() writes that card's worktree line (an open card of #9 naming a live process) when the check runs.
t_pickcapother() {
  local alive
  setup "[$(issue 7 2026-01-01)]"; loop control cap 2 > /dev/null || fail "cap 2 was refused"
  sleep 600 & alive=$! # sleep: the land-branch command's process, alive
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; cp "$STUB/issues.json" "$ISSUES"
    overlap() { gonecard c20260101T000000-t-9 9 '"$alive"' "$(p_started '"$alive"')"; OVL=$1; }
    declare -A shuts=() took=() mine=([999999]="cA 5"); asking="" urgent="" building=1 others=0 cap=2 left=5 pct="" now=running inuse=1 running=1 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues="" OVLTURN=open
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpick'
  kill $alive 2>/dev/null; wait $alive 2>/dev/null
  ! grep -q 'did not ask' "$T/$CASE/run.out" || fail "the case's turn did not reach its pick: $(cat "$T/$CASE/run.out")"
  [ -n "$(st 'select(.issue == 9 and .step == "worktree")')" ] || fail "the same-file check was not run, so no land-branch card started during it: $(cat "$T/$CASE/run.out")"
  [ -z "$(st 'select(.issue == 7)')" ] || fail "cap 2, one loop card and a land-branch card started during the same-file check: the pick started #7 as a third card: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
}

# Self-heals entries hd65056e12999 and h71942758c9f0. Bug it catches: loop.json counted a live `land-branch` card in
# building but named it nowhere, so a kept snapshot counted it again as picked since loop.json's write (2/4 slots for
# one card, recordsnow(), commands/snapshot.sh). The turn's count (cardsbusy()) and turnsay() must name it in others.
t_saysothers() {
  local alive
  setup "[]"
  sleep 600 & alive=$! # sleep: the land-branch command's process, alive
  gonecard c20260101T000000-t-9 9 "$alive" "$(p_started "$alive")"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'declare -A took=() mine=(); others=0 othercards="" said="" self=x now=running why="" blockrun=null bhold=""
    cardsbusy; turnsay; jq -c "[.building, .others]" "$SAYS"'
  kill $alive 2>/dev/null; wait $alive 2>/dev/null
  [ "$(tail -n 1 "$T/$CASE/run.out")" = '[1,["c20260101T000000-t-9"]]' ] \
    || fail "a live land-branch card of #9 beside no loop card: loop.json [building, others] is not [1,[#9's card]]: $(cat "$T/$CASE/run.out")"
}

# Review finding E1 of self-heals entry ha03a28f7f155. Bug it catches: with a moved pin, no card and no push, each turn
# started a new machine hold look once the last had taken tunables.poll seconds, before the exit on the moved pin could
# see the last one end, so a run whose look kept failing never ended. Each look here takes longer than the poll (1 s)
# and leaves one line; the hold stands until the third look, so the bug shows as 3 lines, the fix as 1.
t_runoldprobeonce() {
  setup "[]"; rm -f "$STUB/probed"; tune '.tunables.poll = 1'
  slowprobe() { sleep 1.2; echo look >> "$STUB/probed"; } # sleep: a look longer than the poll, which a new turn may outrun
  # run() itself: the look's start and the exit on a moved pin are two parts of its turns.
  serveeng "$SRC" "nojobs; $(declare -f slowprobe)"'; stale() { return 0; }; relwait() { return 1; }
    machineheld() { [ ! -e "$STUB/probed" ] || [ "$(wc -l < "$STUB/probed")" -lt 3 ] || return 0; echo "the machine hold stands"; }
    machineprobe() { slowprobe; }; run 1' > "$STUB/run.out" 2>&1
  unset -f slowprobe
  [ "$(wc -l < "$STUB/probed" 2>/dev/null)" = 1 ] || fail "run 1 with a moved pin and a failing machine hold look started $(wc -l < "$STUB/probed" 2>/dev/null) looks, not one, before it ended: $(cat "$STUB/run.out")"
}

# Self-heals entry hf67e1cc3340a. Bug it catches: after the picks started a card, loop.json had running and cards
# counted again but building and waiting as the turn counted them before the picks (the same-file check can take
# OVERLAP_TIMEOUT), so it said three cards building and none waiting beside one running. Of the loop's two cards, #8's
# (a job of the loop) ends and #9's (adopted, as after a restart) starts to wait (its .idle mark) while the picks run:
# one card runs, builds and waits, and #8's is gone from running and cards. The case runs run() itself, so it fails too
# if run() stops counting again after its picks (turnpickstep()). Stand-ins: the ask (turnask()), the picks' idle check
# (pickidle()), the pick itself (turnpicks(), which starts one card and ends #8's), the heals batches, the background
# jobs (nojobs) and turnmark(), which starts #8's card as the first turn opens and reads loop.json as the next opens,
# before that turn counts again.
t_pickedsay() {
  local a
  setup '[]'
  sleep 600 & a=$! # sleep: the card of #9, alive, adopted by the loop (took)
  # shellcheck disable=SC2016 # expanded in the engine shell
  serveeng "$SRC" 'nojobs; turnask() { asking=1; }; pickidle() { return 1; }; healsharmbatch() { return 1; }; healsselfbatch() { return 1; }
    turnpicks() { ev_signal c8; wait "$b"; mkdir -p "$CARDS" && : > "$CARDS/c20260101T000000-t-9.idle"; started=$((started + 1)); building=$((building + 1)); return 0; }
    eval "orig_$(declare -f turnmark)"
    turnmark() { [ "$1" != open ] || [ -z "${opened:-}" ] || { jq -c "[.building, .waiting, .running, .cards]" "$SAYS"; exit 0; }
      [ "$1" != open ] || { ev_wait c8 & b=$! mine[$!]="c20260101T000000-t-8 8" opened=1; }
      orig_turnmark "$@"; }
    CONVEYOR_ADOPT="'"$a"' c20260101T000000-t-9 9 x" run 1' 8>> "$ST/cards.jsonl.run" > "$STUB/run.out" 2>&1
  kill "$a" 2>/dev/null; wait "$a" 2>/dev/null
  [ "$(tail -n 1 "$STUB/run.out")" = '[1,1,1,["c20260101T000000-t-9"]]' ] \
    || fail "run() after a pick that started a card while #8's card ended and #9's started to wait did not say [building, waiting, running, cards] [1,1,1,[#9's]] in loop.json: $(cat "$STUB/run.out")"
}

# Self-heals entries hb13090125b5a and h0e16a86f99c8. Bug it catches: umbrellas() ran only on a turn that asked GitHub
# for the open issues, so with the cap full (cap 1, #7's card on it) an umbrella whose last slice ended stayed open
# until a slot was free. The kept issues (ISSUES) are old: #3, an umbrella whose split slice #5 landed, had no parts
# in them, but #6 was attached to it since and is open, so it stays open; #4's one part #8 is closed, so #4 closes.
# Bugs it also catches: a close from the kept issues alone closed #3, and leaving out each issue with parts left #4 open.
# The cached read counted #9's shut filed slice #10, but the fresh close left #9 open.
t_umbrellafull() {
  setup "[$(issue 7 2026-01-01),$(issue 3 2026-01-01),$(issue 4 2026-01-02),$(issue 6 2026-01-03),$(issue 9 2026-01-04)]"
  printf '3 6\n4 8\n' > "$STUB/subs"
  jq -cs '.[1].parts = [{ref: "#8", number: 8, open: false}]' <(issue 3 2026-01-01) <(issue 4 2026-01-02) <(issue 9 2026-01-04) > "$STUB/kept.json"
  { landed 5; jq -cn '{card: "c1-3", issue: 3, step: "split", time: "2026-11-01T00:00:01Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "",
    split: {verdict: "split", why: "two parts", filed: [5]}} | ., (.card = "c1-9" | .issue = 9 | .split.filed += [10])'; } >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cp "$STUB/kept.json" "$ISSUES" && touch -d "1 hour ago" "$ISSUES" || exit 8
    record c1-10 10 closed ok "$(jq -cn --arg r "$SHUT" "{reason: \$r}")"
    declare -A shuts=() took=() mine=([999999]="c20260101T000000-t-7 7"); asking="" urgent="" building=1 others=0 cap=1 left=-1 pct="" now=running inuse=1 running=1 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    asked >/dev/null || exit 1
    turnask; echo "asking=$asking"'
  grep -qx 'asking=' "$T/$CASE/run.out" || fail "the case's turn asked GitHub to pick, though the cap is full: $(cat "$T/$CASE/run.out")"
  [ "$(sort "$STUB/closed")" = $'4\n9' ] && grep -qF 'not built: #10.' "$STUB/close-comments" \
    || fail "at full cap expected #4 and #9 closed, #10 named as shut and #3 open: $(cat "$STUB/closed" "$STUB/close-comments" "$T/$CASE/run.out")"
}

# Self-heals entry hebe48d3887e4. Bug it catches: before GitHub's limit resets ($ST/ghlimit), a turn with #5 on the
# now list still asked GitHub for the open issues (nowclosed()), and so did the minute's sample once its kept issues
# were old, though no open issues are asked for then. Each `gh issue list` of the open issues leaves a line in listed.
t_ghlimitask() {
  setup "[$(issue 5 2026-01-01)]"; loop control now 5 > /dev/null || fail "control now 5 was refused"
  # shellcheck disable=SC2016 # expanded by the gh stub, which sources it
  echo 'echo list >> "$STUB/listed"' > "$STUB/list-cmd"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; jq -cn --argjson t $((EPOCHSECONDS + 3600)) "{until: (\$t | todate)}" > "$GHLIMIT"
    cp "$STUB/issues.json" "$ISSUES" && touch -t 202001010000 "$ISSUES"
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=0 others=0 cap=4 left=-1 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    # Observe the reader reaching its timer under the limit, before the sample runs.
    loopid=$BASHPID reader="" ktried=$SECONDS
    ev_open paused || exit 1
    sleep() { ev_signal paused; ev_wait stop; }
    turnask
    ev_wait paused 10 && echo "asking=$asking waits=$waits"
    issuesend
    unset -f sleep
    sample 0 4 running > /dev/null'
  grep -qx 'asking= waits=1' "$T/$CASE/run.out" || fail "the turn did not wait for GitHub's limit: $(cat "$T/$CASE/run.out")"
  [ ! -e "$STUB/listed" ] || fail "before GitHub's limit resets, the reader, turn or sample asked GitHub for the open issues $(wc -l < "$STUB/listed") times: $(cat "$T/$CASE/run.out")"
}

# A truncated GraphQL reply used to replace the saved queue even when another page was due.
t_issuepartial() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8
    now=paused
    asked > "$STUB/saved" || exit 1
    echo "[]" > "$STUB/issues.json"
    gh_run() {
      if [ "$1 $2" != "api graphql" ]; then gh "$@"; return; fi
      case $reply in
        failed) return 1 ;;
        missing) return 0 ;;
        partial) gh "$@" | jq ".data.repository.issues.pageInfo.hasNextPage = true" ;;
        incomplete) gh "$@" | jq ".data.repository.issues.nodes = [null]" ;;
        errors) gh "$@" | jq ".errors = [{message: \"incomplete\"}]" ;;
        complete) gh "$@" ;;
      esac
    }
    for reply in partial missing incomplete errors failed; do
      echo "$reply"
      asked >/dev/null && exit 2
      cmp "$STUB/saved" "$ISSUES" || exit 3
    done
    reply=complete
    asked >/dev/null && jq -e ". == []" "$ISSUES"'
  [ "$RC" = 0 ] || fail "reader accepted a bad reply or changed the queue: $(cat "$T/$CASE/run.out")"
}

# A blocked list read must not stop the next start after the saved list ages.
t_issuereader() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"
  loop control cap 1 >/dev/null || fail "cap 1 was refused"
  # Only the loop can show that a real pick runs while its reader is still waiting.
  # shellcheck disable=SC2016 # expanded in serveeng
  serveeng "$SRC" 'nojobs
    ev_open reading && ev_open answered && ev_open finish && asked >/dev/null || exit 2
    ghissues() { ev_signal reading; ev_wait answered 90 || echo timeout >> "$STUB/late"; return 1; }
    overlap() { OVL=$1; }
    cardrun() {
      echo "$2" >> "$STUB/started"
      if [ "$2" = 7 ]; then ev_wait reading 90 && ev_wait finish 90 && touch -t 202001010000 "$ISSUES"; fi
    }
    turnwait() {
      if [ "$running" != 0 ]; then
        # Keep the slot full until the turn that read the young list has finished picking.
        ev_signal finish && wait "${!mine[@]}" || exit 3
        return
      fi
      kill "$timer"
      ev_signal answered
      exit 0
    }
    run 2 serve' > "$STUB/run.out" 2>&1 &&
    [ ! -e "$STUB/late" ] && [ "$(cat "$STUB/started")" = $'7\n8' ] \
    || fail "expected both cards before GitHub answered: $(tail "$STUB/run.out")"
}

# Filing during a read used to touch only the watch file. Only run installs the signal forwarding.
t_issuereaderwake() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in serveeng
  serveeng "$SRC" 'nojobs
    ev_open first && ev_open release && ev_open saved || exit 1
    eval "real_$(declare -f asked)"
    asked() {
      if [ ! -e "$ISSUES" ]; then
        ev_signal first && ev_wait release 10 || return 1
        echo "[]" > "$ISSUES"
      else
        real_asked && ev_signal saved
      fi
    }
    turnwait() {
      ev_wait first 10 || exit 2
      # serveeng runs in a subshell, so the loop PID here differs from $$.
      jq --argjson p "$BASHPID" --arg t "$(p_started "$loopid")" ".pid=\$p | .started=\$t" "$SAYS" > "$SAYS.new" && mv "$SAYS.new" "$SAYS" || exit 5
      testissue a.txt "Speed up a" "Speed up the test

## Done when
- The test takes less time." || exit 6
      ev_signal release && ev_wait saved 10 || exit 3
      kill "$timer"
      jq -e ".[0].number == 7 and (.[0].readAt | fromdate > 0)" "$ISSUES" || exit 4
      exit 0
    }
    run 1 serve' > "$STUB/run.out" 2>&1 || fail "wake did not refresh the saved list: $(tail "$STUB/run.out")"
}

# Only run can prove an empty pick does not end the run while the last card's follow-up is missing.
t_issuereaderend() {
  setup "[$(issue 7 2026-01-01)]"
  echo "[$(issue 8 2026-01-02)]" > "$STUB/next"
  # shellcheck disable=SC2016 # expanded in serveeng
  serveeng "$SRC" 'nojobs
    ev_open reading && ev_open release && asked >/dev/null || exit 2
    ghissues() {
      if [ ! -e "$STUB/first" ]; then
        touch "$STUB/first"
        ev_signal reading && ev_wait release 60 || return 1
        echo "[]"
      else
        cat "$STUB/issues.json"
      fi
    }
    overlap() { OVL=$1; }
    cardrun() {
      echo "$2" >> "$STUB/started"
      if [ "$2" = 7 ]; then
        ev_wait reading 60 && mv "$STUB/next" "$STUB/issues.json"
      fi
    }
    eval "real_$(declare -f turnwait)"
    turnwait() {
      if [ "$running" = 0 ] && [ ! -e "$STUB/next" ]; then ev_signal release; fi
      real_turnwait "$@"
    }
    run 2' > "$STUB/run.out" 2>&1 &&
    [ "$(cat "$STUB/started")" = $'7\n8' ] || fail "run missed the follow-up: $(tail "$STUB/run.out")"
}

# Sleeping a whole idle interval after a slow read let the list expire between reads.
t_issuereaderpace() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'serve=1 POLL=30 IDLE=60 SAMPLE=60
    echo "{\"running\":0}" > "$SAYS"
    asked() { SECONDS=$((SECONDS + 52)); }
    sleep() { echo "$1" > "$STUB/gap"; ev_signal timer; ev_wait stop 30; }
    ev_open timer || exit 1
    loopid=$BASHPID
    issuereader "$loopid" & reader=$!
    ev_wait timer 10 || exit 2
    issuesend'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/gap")" -le 7 ] || fail "reader slept too long after a 52 s read: $(cat "$T/$CASE/run.out")"
}

# A slow retry erased the last GitHub error before the Board could show it.
t_issuereadererror() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'attempt=0 serve="" POLL=1 SAMPLE=60
    asked() {
      (( ++attempt ))
      if (( attempt == 1 )); then echo "HTTP 503" >&2; return 1; fi
      if (( attempt == 3 )); then
        [ ! -e "$ISSUES.err" ] && [ ! -e "$ISSUES.waiting" ] || exit 3
        exit 0
      fi
      [ -e "$ISSUES.waiting" ] && grep -qx "HTTP 503" "$ISSUES.err" || exit 2
      echo "[]" > "$ISSUES"
    }
    sleep() { :; }
    ( issuereader "$BASHPID" )'
  [ "$RC" = 0 ] || fail "retry lost the queue error: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4146): a pick checked the age of the turn's copy of the open issues, so a turn whose same-file check
# took longer than the age limit started no card. The queue can age before or during the turn.
picklistage() { # saved|stale|closed|label|empty
  local extra=''
  [ "$1" != closed ] || extra=",$(issue 8 2026-01-02)"
  setup "[$(issue 7 2026-01-01)$extra]"
  [ "$1" != label ] || echo "[$(issue 7 2026-01-01 awaiting-deploy)]" > "$STUB/labelled"
  # shellcheck disable=SC2016 # expanded in the engine shell
  HOW=$1 fx_in 'cd "$R" || exit 8; card() { echo "started: issue $2"; }; cp "$STUB/issues.json" "$ISSUES"
    if [ "$HOW" = stale ]; then
      ONLYNAMED="[7,9]" ONLY="[7,9]"
      echo "9 8 CLOSED" > "$STUB/subs"
      old=$((EPOCHSECONDS - 3600))
      CONVEYOR_NOW=$old asked >/dev/null && touch -d "@$old" "$ISSUES" || exit 8
      gh_run() { echo "$*" >> "$STUB/asked"; return 1; }
      sample 0 1 running
      jq -e "has(\"queued\") and .queued == null" "$SAMPLES" >/dev/null || exit 8
      card() {
        local issue size h who PICK
        CARDCTL=$(jq -c ".rules.pick = \"on\"" <<<"$CARDCTL")
        pickjudge() { :; }
        [ "$ONLY" = "[7,9,8]" ] && splitread "$2" && modelpick "$1" "$2" && [ -n "$PICK" ] &&
          cardissueof "$1" "$2" "" "" >/dev/null && depsback "$1" "$2" "$CARDS/$1" && echo "started: issue $2"
      }
    fi
    overlap() {
      OVL=$1
      case $HOW in
        saved) touch -d "1 hour ago" "$ISSUES" ;;
        closed|empty) issuesdrop "[7]" || exit 8 ;;
        label) cp "$STUB/labelled" "$STUB/issues.json" && asked >/dev/null || exit 8 ;;
      esac
    }
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=0 others=0 cap=1 left=5 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    idles=0 self= why= blockrun=0 rev=0 tst=0 said= # as run() sets them: turnsay() reads them after each start
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpicks; wait
    echo "end: $TURNEND"
    if [ "$HOW" = empty ]; then echo "probe: $(NOISSUE=1 PICKEMPTY=1 pick "" "" "$issues" "$ctl")"; fi'
  out=$(cat "$T/$CASE/run.out")
  ! grep -q 'did not ask' <<<"$out" || fail "$1: the turn did not reach its picks: $out"
}
# An absent or unreadable queue must leave the loop waiting with a reason.
t_issuefirstread() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'ISSUES=$STUB/unread
    ! issuesaved && [[ $issuewhy == *"Waiting for the first"* ]] || exit 1
    echo "{}" > "$ISSUES"
    ! issuesaved && [[ $issuewhy == *"cannot read"*"Waiting"* ]]'
  [ "$RC" = 0 ] || fail "missing or unreadable queue did not report a wait: $(cat "$T/$CASE/run.out")"
}

t_picklistsaved() {
  local out; picklistage saved
  grep -qx 'started: issue 7' <<<"$out" || fail "the saved list aged during the same-file check, and no card started: $out"
}
# A fresh list used to let the turn start #7 after it closed during the same-file check.
t_picklistclosed() {
  local out; picklistage closed
  grep -qx 'started: issue 8' <<<"$out" || fail "the pick did not pass over closed #7 for open #8: $out"
}
# The number alone still matched after the reader saved a label the owner never builds.
t_picklistlabel() {
  local out; picklistage label
  grep -qx 'end: empty' <<<"$out" && ! grep -q '^started:' <<<"$out" || fail "the pick kept newly labelled #7 ready: $out"
}
# A closed last issue left the turn at none and sent the next NOISSUE probe back to overlap().
t_picklistempty() {
  local out; picklistage empty
  grep -qx 'end: empty' <<<"$out" && grep -qx 'probe: empty' <<<"$out" || fail "the turn or probe kept closed #7 ready: $out"
}
# An hour without GitHub stopped ready cards and left no record of the queue copy used.
t_pickliststale() {
  local out; picklistage stale
  grep -qx 'started: issue 7' <<<"$out" && [ ! -e "$STUB/asked" ] &&
    jq -e --slurpfile q "$ST/issues.json" 'select(.step == "picked" and .issue == 7) | .queueReadAt == $q[0][0].readAt and .queueReadAt != null' "$ST/cards.jsonl" >/dev/null ||
    fail "expected #7 from the hour-old queue with its read time and no GitHub call: $out"
}

# Bug it catches: a pause saved in the middle of a turn did not stop the picks the turn still made. Here the turn has 3
# issues to pick at cap 3, and `control pause` is saved after its first pick (in stdbkeeps(), which turnpicks() runs
# between two picks): 1 card is picked, not 3.
t_turnpausemid() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"; loop control cap 3 > /dev/null || fail "cap 3 was refused"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; cp "$STUB/issues.json" "$ISSUES"; overlap() { OVL=$1; }
    stdbkeeps() { [ -e "$STUB/paused" ] || { loop control pause > /dev/null && : >"$STUB/paused"; } || echo "control pause was refused"; }
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=0 others=0 cap=3 left=5 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    idles=0 self= why= blockrun=0 rev=0 tst=0 said= # as run() sets them: turnsay() reads them after each start
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpicks; wait'
  local out; out=$(cat "$T/$CASE/run.out")
  [ -e "$STUB/paused" ] && ! grep -q 'did not ask' <<<"$out" || fail "the turn did not reach its picks, or the pause was not saved after the first: $out"
  [ "$(grep -c '^started: issue' <<<"$out")" = 1 ] || fail "a pause saved after the turn's first pick: the turn picked $(grep -c '^started: issue' <<<"$out") cards, not 1: $out"
}

# Bug it catches (self-heals list): a pick waits in room() for the machine's lock, which another project can hold, and
# `control pause` takes the control record's lock alone, so it was saved meanwhile; the pick then took the machine's
# slot and wrote its picked line on the mode it had read. Here the host file names the machine (so room() takes the
# lock), and the pause is saved under that lock just before roomed() grants the slot: no card is picked.
t_turnpauseroom() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; cp "$STUB/issues.json" "$ISSUES"; overlap() { OVL=$1; }
    mkdir -p "${HOST%/*}" && echo "{}" > "$HOST" || exit 8
    eval "real_$(declare -f roomed)"; roomed() { loop control pause > /dev/null && : > "$STUB/paused"; real_roomed "$@"; }
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=0 others=0 cap=3 left=5 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    idles=0 self= why= blockrun=0 rev=0 tst=0 said= # as run() sets them: turnsay() reads them after each start
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpicks; wait; rm -f "$HOST"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ -e "$STUB/paused" ] && ! grep -q 'did not ask' <<<"$out" || fail "the turn did not reach room(), or the pause was not saved there: $out"
  ! grep -q '^started: issue' <<<"$out" && [ -z "$(st 'select(.step == "picked") | .card')" ] \
    || fail "a pause saved while the pick waited in room(): the turn still picked a card: $out"
}

# Self-heals entry hd305d1846df3. Bug it catches: loop.json was written before a turn's picks and after them only, so
# a snapshot made between two picks read the count from before the first (recordsNow.building 0) beside the card it
# started on the belt, and /units showed 0/4 slots. Here stdbkeeps(), which turnpicks() runs between two picks, reads
# loop.json after the first pick, then pauses the loop so the turn picks no more.
t_picksaybuilding() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"; loop control cap 4 > /dev/null || fail "cap 4 was refused"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; ev_wait picked; }; cp "$STUB/issues.json" "$ISSUES"; overlap() { OVL=$1; }
    stdbkeeps() { [ -e "$STUB/paused" ] || { echo "loop.json: $(jq -c .building "$SAYS")"; loop control pause > /dev/null && : >"$STUB/paused"; } || echo "control pause was refused"; }
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=0 others=0 cap=4 left=5 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    idles=0 self= why= blockrun=0 rev=0 tst=0 said=
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpicks; [ "$started" = 0 ] || ev_signal picked; wait'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(grep -c '^started: issue' <<<"$out")" = 1 ] || fail "the turn did not pick one card before its pause: $out"
  grep -qx 'loop.json: 1' <<<"$out" || fail "between two picks of one turn, after one card started, loop.json did not say building 1: $out"
}

# Bug it catches (#3929 D6): the pick discarded room()'s refusal reason to /dev/null, so a turn held back by the
# machine's room logged nothing. Over two turns with the machine cap full, the refusal reason is printed once; when
# the reason changes (different cap or host pause), the new reason prints once; a turn whose issue read fails
# keeps REFUSETOLD so the same refusal does not repeat on the next turn; after an empty turn clears
# it, the same refusal prints once again; and a restart marker prints once per marker even across a host pause.
# The repeated turns, failed read, recovery and empty turn need run() to check when it calls the pick
# and whether it preserves or clears the previous refusal.
t_roomrefuseonce() {
  local d=$T/$CASE started out cnt why1 why2 whyp whyr
  setup "[$(issue 7 2026-01-01)]"
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  why1="waiting for a machine slot: 1 of the machine cap 1 in use"
  why2="waiting for a machine slot: 2 of the machine cap 2 in use"
  whyp="the machine's Conveyor is paused (the host file's mode)"
  whyr="the machine's Conveyor restarts once every project's cards and release runs are done (conveyor.sh machine-restart): no new card starts until then"
  cp "$STUB/issues.json" "$d/issues-one.json" || fail "could not save stub issues"
  # shellcheck disable=SC2016 # expanded inside serveeng
  out=$(RR_PID=$$ RR_STARTED=$started RR_OUT=$d serveeng "$SRC" '
    nojobs; stubissues; turnwait() { :; }
    # With #7 ready, exercise the real pick and refusal path without starting another loop.
    refused() { (
      cd "$R" || exit 1
      declare -A mine=()
      asking=1 building=0 running=0 RUNNING=0 started=0 cap=1 left=1 PICKJQ=$STATE.pickjq
      serve="" urgent="" red="" pct="" waits="" pusher="" now=running
      ctl=$(ctl) && issuesaved || exit 1
      turnpickstep
      [ "$?" = 1 ] && [ -s "$ROOMWHYF" ]
    ) > "$RR_OUT/$1" 2>&1 || { echo "$1 did not refuse: $(cat "$RR_OUT/$1")" >&2; exit 1; }; }
    mkdir -p "$MACH/slots" || exit 1
    jq -cn --argjson p "$RR_PID" --arg s "$RR_STARTED" '\''{pid:$p,started:$s,running:1}'\'' > "$MACH/slots/other-busy.json" || exit 1
    echo "{\"cap\":1}" > "$HOST" || exit 1
    runends() { turns=$((${turns:-0} + 1)); [ "$turns" -ge 2 ]; }
    ( turns=0; run 1 ) > "$RR_OUT/two" 2>&1 || exit 1
    jq -cn --argjson p "$RR_PID" --arg s "$RR_STARTED" '\''{pid:$p,started:$s,running:2}'\'' > "$MACH/slots/other-busy.json" || exit 1
    echo "{\"cap\":2}" > "$HOST" || exit 1
    runends() { turns=$((${turns:-0} + 1)); [ "$turns" -ge 1 ]; }
    refused cap2
    issuesaved() { return 1; }
    ( turns=0; run 1 serve ) > "$RR_OUT/askfail" 2>&1 || { echo "askfail failed: $(cat "$RR_OUT/askfail")" >&2; exit 1; }
    [ -e "$REFUSETOLD" ] || { echo "refuse-told was cleared by a failed issue read" >&2; exit 1; }
    stubissues
    ( turns=0; run 1 ) > "$RR_OUT/afterfail" 2>&1 || exit 1
    echo "{\"mode\":\"pause\"}" > "$HOST" || exit 1
    refused pause
    echo "[]" > "$STUB/issues.json" || exit 1
    ( turns=0; run 1 ) > "$RR_OUT/empty" 2>&1 || exit 1
    [ ! -e "$REFUSETOLD" ] && [ ! -e "$ROOMWHYF" ] || { echo "refuse-told or room-why survived empty turn" >&2; exit 1; }
    cp "$RR_OUT/issues-one.json" "$STUB/issues.json" || exit 1
    refused again
    echo "{}" > "$HOST" || exit 1
    rm -f "$MACH/slots/other-busy.json" || exit 1
    jq -cn --argjson p "$RR_PID" --arg s "$RR_STARTED" '\''{pid:$p,started:$s,since:"2026-12-21T00:00:01Z"}'\'' > "$RESTARTF" || exit 1
    refused mk1
    echo "{\"mode\":\"pause\"}" > "$HOST" || exit 1
    refused mkpause
    echo "{}" > "$HOST" || exit 1
    refused mkback
    echo "{\"mode\":\"pause\"}" > "$HOST" || exit 1
    refused mkpause2
    rm -f "$RESTARTF" || exit 1' 2>&1) || fail "roomrefuseonce runs failed: $out"
  cnt=$(grep -cF "$why1" "$d/two" || :)
  [ "$cnt" = 1 ] || fail "expected 1 machine-cap refusal over 2 turns (got $cnt): $(cat "$d/two")"
  cnt=$(grep -cF "$why2" "$d/cap2" || :)
  [ "$cnt" = 1 ] || fail "changed machine-cap refusal did not print once (got $cnt): $(cat "$d/cap2")"
  cnt=$(grep -cF "$why2" "$d/afterfail" || :)
  [ "$cnt" = 0 ] || fail "failed issue read caused refusal to print again (got $cnt): $(cat "$d/afterfail")"
  cnt=$(grep -cF "$whyp" "$d/pause" || :)
  [ "$cnt" = 1 ] && [ "$(jq -r '.reason // ""' "$ST/room.json" 2>/dev/null)" = "$whyp" ] \
    || fail "host pause refusal did not print once or update room.json (got $cnt): $(cat "$d/pause")"
  cnt=$(grep -cF "$whyp" "$d/empty" || :)
  [ "$cnt" = 0 ] || fail "empty turn reprinted refusal (got $cnt): $(cat "$d/empty")"
  cnt=$(grep -cF "$whyp" "$d/again" || :)
  [ "$cnt" = 1 ] || fail "returning refusal after empty turn did not print once (got $cnt): $(cat "$d/again")"
  cnt=$(grep -cF "$whyr" "$d/mk1" || :)
  [ "$cnt" = 1 ] || fail "restart marker did not print once (got $cnt): $(cat "$d/mk1")"
  cnt=$(grep -cF "$whyp" "$d/mkpause" || :)
  [ "$cnt" = 1 ] || fail "host pause during restart marker did not print once (got $cnt): $(cat "$d/mkpause")"
  cnt=$(grep -cF "$whyr" "$d/mkback" || :)
  [ "$cnt" = 0 ] || fail "same restart marker printed again after host pause cleared (got $cnt): $(cat "$d/mkback")"
  cnt=$(grep -cF "$whyp" "$d/mkpause2" || :)
  [ "$cnt" = 1 ] || fail "returning host pause after silent restart marker did not print once (got $cnt): $(cat "$d/mkpause2")"
}

# Self-heals entries hc7557c2b706f and hbee4f41a334a. Bug it catches: turnrestart() prints the wrong cards-in-flight
# count, commit list, or stop warning when mine is empty versus non-empty. Called directly with a stub
# replacement script so exec returns cleanly without starting a real loop.
t_restartmsg() {
  setup '[]'
  local stub=$STUB/next.sh
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$stub" && chmod +x "$stub" || fail "the stub script could not be written"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'new="'"$stub"'"; cardcode() { echo "${2:-$RAN}"; }; tree() { :; }; turnlog() { :; }; p_inhibit_stop() { :; }
    ( declare -A mine=() kids=() took=() ranon=(); FOLLOW="" RAN=abc123 pusher="" keeper="" self=x inhibitor=""
      turnrestart )
    ( declare -A mine=([999999]="c20260101T000000-t-7 7") kids=() took=() ranon=([999999]=def456); FOLLOW="" RAN=abc123 pusher="" keeper="" self=x inhibitor=""
      turnrestart )'
  local want
  want="conveyor: restarting on the new code; 0 cards in flight carry on on abc123
conveyor: restarting on the new code; 1 cards in flight carry on on def456; a stop of this loop or of the machine's Conveyor, or a restart of its service, ends them"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "turnrestart() restart lines for 0 and 1 cards in flight did not match (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entries hc90154703390 and h092f7bb40f9f. Bug it catches: cardsrun() counted every adopted card in took
# without checking whether its process was still alive, so when an adopted card ended during turnpicks() (e.g. during
# the same-file check) and a replacement started, turnpickstep()'s post-pick loop.json still listed and counted the
# ended adopted card.
t_pickedsayadopted() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; pickidle() { return 1; }; pickkept() { :; }
    ev_wait c9 & a=$!
    declare -A mine=([$a]="c20260101T000000-t-9 9") took=([$a]=x)
    PICKJQ=$STATE.pickjq started=0 building=1 running=1 others=0 othercards="" idles=0 inuse=1 rev=0 tst=0 said="" self=x now=running why="" blockrun=null bhold="" cap=2
    turnpicks() { ev_signal c9; wait "$a"; ev_wait c10 & b=$!; mine[$b]="c20260101T000001-t-10 10"; started=$((started + 1)); building=$((building + 1)); return 0; }
    turnpickstep; jq -c "[.building, .running, .cards]" "$SAYS"
    ev_signal c10; wait "$b" 2>/dev/null'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = '[1,1,["c20260101T000001-t-10"]]' ] \
    || fail "after an adopted card ended during turnpicks() and #10 started, loop.json still counted the ended adopted card: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h2dfafcf11f39. Bug it catches: onlyreport() at the start of `run --only` called openissues() without
# checking ghwait(), asking GitHub for open issues before $ST/ghlimit reset.
t_ghlimitonly() {
  setup "[$(issue 5 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded by the gh stub
  echo 'echo list >> "$STUB/listed"' > "$STUB/list-cmd"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq -cn --argjson t $((EPOCHSECONDS + 3600)) "{until: (\$t | todate)}" > "$GHLIMIT"
    ONLY="[5]" onlyreport'
  [ "$RC" = 0 ] && [ ! -e "$STUB/listed" ] && grep -qF "GitHub's limit for this account is used up" "$T/$CASE/run.out" \
    || fail "onlyreport() with active ghlimit called gh issue list $(wc -l < "$STUB/listed" 2>/dev/null) times or omitted the notice: $(cat "$T/$CASE/run.out")"
}
