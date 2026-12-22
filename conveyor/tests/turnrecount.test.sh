#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: what the loop's turn (lib/run.sh) counts again after its count: a `land-branch` card started before
# the pick commits (pickrun(), lib/pick.sh), the machine hold's look on a moved pin (turncount(), pinends()), the
# counts loop.json says after the picks (turnpickstep()), what a turn that asks GitHub for nothing does (turnask()),
# and a pause saved between two picks of one turn (turnpicks(), lib/pick.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh" # gonecard()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs()
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Review finding E2 of self-heals entry h8532fbcface7. Bug it catches: the turn's ordinary pick checked the cap only
# against the turn's count, so a `land-branch` card that started during the same-file check (overlap(), outside the
# records' lock) was missed: at cap 2 with one loop card building, the pick started #7 as a third card. The stand-in
# overlap() writes that card's worktree line (an open card of #9 naming a live process) when the check runs.
t_pickcapother() {
  local alive
  setup "[$(issue 7 2026-01-01)]"; loop control cap 2 > /dev/null || fail "cap 2 was refused"
  sleep 600 & alive=$! # sleep: the land-branch command's process, alive
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; asked() { cat "$STUB/issues.json"; }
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
  fx_in 'cd "$R" || exit 8; cp "$STUB/kept.json" "$ISSUES"
    record c1-10 10 closed ok "$(jq -cn --arg r "$SHUT" "{reason: \$r}")"
    declare -A shuts=() took=() mine=([999999]="c20260101T000000-t-7 7"); asking="" urgent="" building=1 others=0 cap=1 left=-1 pct="" now=running inuse=1 running=1 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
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
    turnask; echo "asking=$asking waits=$waits"; sample 0 4 running > /dev/null'
  grep -qx 'asking= waits=1' "$T/$CASE/run.out" || fail "the turn did not wait for GitHub's limit: $(cat "$T/$CASE/run.out")"
  [ ! -e "$STUB/listed" ] || fail "before GitHub's limit resets, the turn or the sample asked GitHub for the open issues $(wc -l < "$STUB/listed") times: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a pause saved in the middle of a turn did not stop the picks the turn still made. Here the turn has 3
# issues to pick at cap 3, and `control pause` is saved after its first pick (in stdbkeeps(), which turnpicks() runs
# between two picks): 1 card is picked, not 3.
t_turnpausemid() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"; loop control cap 3 > /dev/null || fail "cap 3 was refused"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; asked() { cat "$STUB/issues.json"; }; overlap() { OVL=$1; }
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
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; asked() { cat "$STUB/issues.json"; }; overlap() { OVL=$1; }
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
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; ev_wait picked; }; asked() { cat "$STUB/issues.json"; }; overlap() { OVL=$1; }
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
# (asking=failed) keeps REFUSETOLD so the same refusal does not repeat on the next turn; after an empty turn clears
# it, the same refusal prints once again; and a restart marker prints once per marker even across a host pause.
# Runs run() itself instead of calling turnpickstep() directly so it also fails if run() stops calling turnpickstep()
# or refusetell(), or fails to keep REFUSETOLD and RESTARTTOLD across turns when turnask() sets asking=failed.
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
    nojobs; asked() { cat "$STUB/issues.json"; }; pushdecided() { return 0; }; turnwait() { :; }
    mkdir -p "$MACH/slots" || exit 1
    jq -cn --argjson p "$RR_PID" --arg s "$RR_STARTED" '\''{pid:$p,started:$s,running:1}'\'' > "$MACH/slots/other-busy.json" || exit 1
    echo "{\"cap\":1}" > "$HOST" || exit 1
    runends() { turns=$((${turns:-0} + 1)); [ "$turns" -ge 2 ]; }
    ( turns=0; run 1 ) > "$RR_OUT/two" 2>&1 || exit 1
    jq -cn --argjson p "$RR_PID" --arg s "$RR_STARTED" '\''{pid:$p,started:$s,running:2}'\'' > "$MACH/slots/other-busy.json" || exit 1
    echo "{\"cap\":2}" > "$HOST" || exit 1
    runends() { turns=$((${turns:-0} + 1)); [ "$turns" -ge 1 ]; }
    ( turns=0; run 1 ) > "$RR_OUT/cap2" 2>&1 || exit 1
    asked() { return 1; }
    ( turns=0; run 1 serve ) > "$RR_OUT/askfail" 2>&1 || { echo "askfail failed: $(cat "$RR_OUT/askfail")" >&2; exit 1; }
    [ -e "$REFUSETOLD" ] || { echo "refuse-told was cleared by a failed issue read" >&2; exit 1; }
    asked() { cat "$STUB/issues.json"; }
    ( turns=0; run 1 ) > "$RR_OUT/afterfail" 2>&1 || exit 1
    echo "{\"mode\":\"pause\"}" > "$HOST" || exit 1
    ( turns=0; run 1 ) > "$RR_OUT/pause" 2>&1 || exit 1
    echo "[]" > "$STUB/issues.json" || exit 1
    ( turns=0; run 1 ) > "$RR_OUT/empty" 2>&1 || exit 1
    [ ! -e "$REFUSETOLD" ] && [ ! -e "$ROOMWHYF" ] || { echo "refuse-told or room-why survived empty turn" >&2; exit 1; }
    cp "$RR_OUT/issues-one.json" "$STUB/issues.json" || exit 1
    ( turns=0; run 1 ) > "$RR_OUT/again" 2>&1 || exit 1
    echo "{}" > "$HOST" || exit 1
    rm -f "$MACH/slots/other-busy.json" || exit 1
    jq -cn --argjson p "$RR_PID" --arg s "$RR_STARTED" '\''{pid:$p,started:$s,since:"2026-12-21T00:00:01Z"}'\'' > "$RESTARTF" || exit 1
    ( turns=0; run 1 ) > "$RR_OUT/mk1" 2>&1 || exit 1
    echo "{\"mode\":\"pause\"}" > "$HOST" || exit 1
    ( turns=0; run 1 ) > "$RR_OUT/mkpause" 2>&1 || exit 1
    echo "{}" > "$HOST" || exit 1
    ( turns=0; run 1 ) > "$RR_OUT/mkback" 2>&1 || exit 1
    echo "{\"mode\":\"pause\"}" > "$HOST" || exit 1
    ( turns=0; run 1 ) > "$RR_OUT/mkpause2" 2>&1 || exit 1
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
# count, commit list, or stop warning when mine is empty versus non-empty. Called through turnbroke() with a stub
# replacement script so exec returns cleanly without starting a real loop.
t_restartmsg() {
  setup '[]'
  local stub=$STUB/next.sh
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$stub" && chmod +x "$stub" || fail "the stub script could not be written"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'turndue() { due="'"$stub"'"; }; cardcode() { echo "${2:-$RAN}"; }; tree() { :; }; turnlog() { :; }; p_inhibit_stop() { :; }
    PICKJQ=$STATE.pickjq
    ( : > "$PICKJQ"; declare -A mine=() kids=() took=() ranon=(); FOLLOW="" RAN=abc123 pusher="" keeper="" self=x inhibitor=""
      turnbroke )
    ( : > "$PICKJQ"; declare -A mine=([999999]="c20260101T000000-t-7 7") kids=() took=() ranon=([999999]=def456); FOLLOW="" RAN=abc123 pusher="" keeper="" self=x inhibitor=""
      turnbroke )'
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
  fx_in 'cd "$R" || exit 8; pickidle() { return 1; }; pickkept() { :; }; turnbroke() { :; }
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
