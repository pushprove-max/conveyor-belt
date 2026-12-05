#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a serve loop that restarts on new code adopts the cards in flight. (A loop takes up the cards whose
# process is gone, the machine or the loop stopped under them: revive.test.sh.) Its cases call serveeng(), nojobs(),
# pushstub() and turn(), from helpers/serve.sh, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/adopt.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Each case is on a main of its own: <issues json> on a pack pinned to $A, with $B installed too (coderepo,
# install.test.sh). The cases call the loop's own run() in a shell of their own (adoptrun), with no loop process to
# wait on: a restart's exec of the new loop runs the stub $STUB/adoptloop, which writes what it was handed to
# $STUB/new.*: its pid and arguments (args), CONVEYOR_ADOPT (adopt), CONVEYOR_KIDS (kids), and `held` (lock) when
# its fd 8 is the run file and the run lock is held (a new open of the file is refused it).
adoptsetup() {
  setup "$1"; mkdir -p "$T/$CASE/cards"; coderepo; kids=''; trap 'kill -KILL $kids 2>/dev/null; chmod -R u+w "$T/$CASE"' EXIT
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null && bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null || fail "the installs failed"
  tune --arg c "$A" '.plugin.commit = $c'; loop control cap 4 >/dev/null
  printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' \"\$\$ \$*\" > '$STUB/new.args'" \
    "printf '%s' \"\${CONVEYOR_ADOPT-unset}\" > '$STUB/new.adopt'; printf '%s' \"\${CONVEYOR_KIDS-unset}\" > '$STUB/new.kids'" \
    "[ /dev/fd/8 -ef '$ST/cards.jsonl.run' ] && ! flock -n '$ST/cards.jsonl.run' true && echo held > '$STUB/new.lock'" > "$STUB/adoptloop"
  chmod +x "$STUB/adoptloop"
}
# adoptrun <engine folder> <commands>: serveeng() of the commands, with no jobs beside the cards (nojobs) and the
# stub $STUB/adoptloop in place of the new loop a restart execs (run()'s exec "$BASH" <new conveyor.sh> serve).
adoptrun() { serveeng "$1" "nojobs; BASH=\$STUB/adoptloop; $2"; }
# $firstwait, in adoptrun(): the loop is ended with a KILL at the wait that ends its first turn with no pick (a turn
# that picks goes on to the next at once), and each card it starts is a stand-in that writes "<card> <issue> <its pid>" to
# $STUB/cardruns and runs until the case kills it (its pid in kids): a card that ended at once would be blocked as
# gone at the next turn.
firstwait='me=$BASHPID; cardrun() { echo "$1 $2 $BASHPID" >> "$STUB/cardruns"; standin; }; sleep() { [ "${FUNCNAME[1]:-}" != run ] || [ "$1" = 0.1 ] || { kill -KILL "$me"; exit 0; }; command sleep "$@"; }' # sleep: the engine's own, passed on as called
# adoptrec <card> <issue> <step> [extra json]: one line of the card records, as record() writes it.
adoptrec() {
  jq -cn --arg c "$1" --argjson i "$2" --arg s "$3" --argjson x "${4:-{\}}" \
    '{card:$c,issue:$i,step:$s,time:(now | todate),tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""} * $x' >> "$ST/cards.jsonl"
}
# adoptcard <card> <issue> <pid> <step>: a card in flight in its <step>, its process <pid>.
adoptcard() {
  adoptrec "$1" "$2" picked; adoptrec "$1" "$2" worktree "$(jq -cn --argjson p "$3" --arg t "$(p_started "$3")" '{pid: $p, started: $t}')"
  adoptrec "$1" "$2" start "{\"of\": \"$4\"}"
}

# Bugs: new code lands with cards in review and the loop waits for them before it restarts, so free slots sit idle;
# the restarted loop forgets those cards (does not count them, drops their claims, never pushes their landings), or
# starts them again on the new code in place of their own processes (they switch at their next step: t_switchcode); it
# restarts beside a push still running and starts a second one, or waits for the push of a card that landed during
# that push; a forged adoption takes the run lock beside a running loop.
t_adopt() {
  local out p7 p8 c9 rc me args turns
  adoptsetup "[$(issue 9 2026-01-04), $(issue 10 2026-01-05)]"
  # #7 and #8 in flight, adopted from the loop before: #7 past its claim on f7.txt, #8 in review. #6 has landed, its
  # push not made. The pin moves to $B.
  standin & p7=$!; standin & p8=$!; kids="$p7 $p8"
  adoptcard c-7 7 "$p7" land; adoptcard c-8 8 "$p8" review
  jq -cn --argjson p "$p7" '{pid: $p, paths: ["f7.txt"], held: true}' > "$T/$CASE/cards/c-7.claim"
  echo 6 > "$R/f6.txt"; git -C "$R" add f6.txt && git -C "$R" commit -qm 6 || fail "#6 did not land"
  adoptrec c-6 6 picked; adoptrec c-6 6 landed "$(jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" '{sha: $s, product: false}')"
  # The loop on $A, at cap 2 (its two cards fill it, so it picks nothing): its first turn starts #6's push (a stand-in
  # that runs until it is killed) and the pin moves to $B as that turn ends; its second turn, with the push still
  # running, does not restart, and #5 lands as it ends (the owed push is now #5's, never tried); that turn's end ends
  # the push, and the third turn restarts: at once, with both cards still running, and with no push of #5 and no
  # second push of #6. The new loop on $B, in the same process with the run
  # lock, is handed both cards and the commit each runs.
  loop control cap 2 >/dev/null || fail "cap 2 was refused"
  # The wait that ends a turn is a job of the loop's (sleep "$t" &), so the turns are counted in a file.
  turns='sleep() { [ "${FUNCNAME[1]:-}" = run ] && [ "$1" != 0.1 ] || { command sleep "$@"; return; }; echo >> "$STUB/turns"; case $(wc -l < "$STUB/turns") in 1) tune --arg c "$B" ".plugin.commit = \$c" ;; 2) echo "pusher ${pusher:-none}" > "$STUB/turn2"; echo 5 > "$R/f5.txt"; git -C "$R" add f5.txt && git -C "$R" commit -qm 5 && adoptrec c-5 5 picked && adoptrec c-5 5 landed "{\"sha\": \"$(git -C "$R" rev-parse HEAD)\", \"product\": false}"; kill -KILL "$pusher" ;; *) kill -KILL "$me" ;; esac; }' # sleep: the engine's own, passed on as called
  out=$(CONVEYOR_ADOPT="$p7 c-7 7 $A"$'\n'"$p8 c-8 8 $A" adoptrun "$V/$A/conveyor" 'me=$BASHPID; echo $me > "$STUB/me"; push() { echo "$*" >> "$STUB/pushcalls"; standin; }; '"$turns"'; run "" serve' 8>>"$ST/cards.jsonl.run" 2>&1)
  # Its line also says what ends the cards all the same (#1332: a restart of the machine's service ended them, under
  # a line that said they carry on).
  grep -qxF "conveyor: restarting on the new code; 2 cards in flight carry on on $A; a stop of this loop or of the machine's Conveyor, or a restart of its service, ends them" <<<"$out" \
    || fail "the loop did not restart with its 2 cards once the push ended, or did not say so and what ends them: $out"
  [[ "$(cat "$STUB/turn2" 2>&1)" =~ ^pusher\ [0-9]+$ ]] || fail "the loop restarted while #6's push ran, or started no push: $(cat "$STUB/turn2" 2>&1) $out"
  read -r me args < "$STUB/new.args"; [ "$me" = "$(cat "$STUB/me")" ] && [ "$args" = "$V/$B/conveyor/conveyor.sh serve" ] && [ "$(cat "$STUB/new.lock" 2>&1)" = held ] \
    || fail "the loop did not restart on $B in its own process, holding the run lock: $(cat "$STUB/new.args" "$STUB/new.lock" 2>&1)"
  [ "$(sort "$STUB/new.adopt")" = "$(printf '%s\n' "$p7 c-7 7 $A" "$p8 c-8 8 $A" | sort)" ] || fail "the new loop was not handed both cards on $A: $(cat "$STUB/new.adopt")"
  kill -0 "$p7" && kill -0 "$p8" && [ "$(cut -d' ' -f1,2 "$STUB/pushcalls" 2>&1)" = 'c-6 6' ] && [ -z "$(st 'select(.step | IN("push", "pushed"))')" ] \
    || fail "the restart ended its cards, or waited for #5's push or pushed again: $(cat "$STUB/pushcalls" 2>&1)"
  # The new loop, cap 3, given the restart's list: the adopted cards count against the cap, so it picks #9 into the
  # one free slot and leaves #10 queued. The owed push, #5's (#6's commit is under it), is a stub's that does nothing
  # (the push decision: below).
  loop control cap 3 >/dev/null || fail "cap 3 was refused"
  CONVEYOR_ADOPT=$(cat "$STUB/new.adopt") adoptrun "$V/$B/conveyor" "$firstwait; push() { :; }; run '' serve" 8>>"$ST/cards.jsonl.run" > "$STUB/run.out" 2>&1; rc=$?
  kids+=" $(awk '{ print $3 }' "$STUB/cardruns" 2>/dev/null)"
  [ "$rc" = 137 ] && [ "$(st 'select(.step == "picked" and .issue >= 9) | .issue' | paste -sd' ')" = 9 ] && [ "$(awk '{ print $2 }' "$STUB/cardruns")" = 9 ] \
    || fail "the new loop did not pick #9 alone beside the adopted #7 and #8 at cap 3 ($rc): $(st 'select(.step == "picked") | .issue' | paste -sd' ') $(cat "$STUB/run.out")"
  # The adopted #7 keeps its claim: #9, which changes f7.txt too, waits on it.
  c9=$(st 'select(.issue == 9 and .step == "picked") | .card')
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$c9" && echo two >> "$T/$CASE/cards/$c9/f7.txt" && git -C "$T/$CASE/cards/$c9" add f7.txt || fail "no worktree for #9"
  out=$(serveeng "$SRC" "locked claim '$c9' \"\$CARDS/$c9\" $$" 2>&1)
  [ "$out" = '{"on":"c-7","paths":["f7.txt"]}' ] || fail "#9 does not wait on the adopted #7's claim on f7.txt: $out"
  # A forged adoption beside a running loop (one holds the run lock, fd 9 here): refused, with fd 8 on another file,
  # and with fd 8 opened anew on the run file (the variable alone never passes the lock).
  # The lock checks need the run lock free, and the new loop's card #9 (a stand-in that is no child of this shell, so
  # wait cannot wait on it) holds it on its fd 8 until the kernel closes that fd as it dies: a direct check cannot
  # make that happen sooner, so the case polls the lock.
  kill -KILL $kids 2>/dev/null; wait "$p7" "$p8" 2>/dev/null; wait_until "flock -n '$ST/cards.jsonl.run' true" || fail "a stand-in of the new loop's card still holds the run lock"
  out=$( { flock -n 9 || exit 9; CONVEYOR_ADOPT=' ' serveeng "$SRC" run 8>>"$STUB/other.run" 9>&- 2>&1; } 9>>"$ST/cards.jsonl.run"); rc=$?
  [ "$rc" = 1 ] && grep -q 'already running' <<<"$out" || fail "an adoption with fd 8 on another file was not refused ($rc): $out"
  out=$( { flock -n 9 || exit 9; CONVEYOR_ADOPT=' ' serveeng "$SRC" run 8>>"$ST/cards.jsonl.run" 9>&- 2>&1; } 9>>"$ST/cards.jsonl.run"); rc=$?
  [ "$rc" = 1 ] && grep -q 'already running' <<<"$out" || fail "an adoption with fd 8 opened anew on the run file was not refused ($rc): $out"
  # One push at a time: none starts while a push runs (pusher, its record in $PUSHING) or once the restart is due
  # (new); the new loop's first push decision makes the owed one, #5's (#6's commit is under it).
  # R109 of #1389: the push job killed, its record stays for health to show it stale (it was deleted, so a killed push
  # was not shown at all).
  out=$(serveeng "$SRC" 'pushstub; standin & pusher=$!; pproc=$pusher pushing "$(git rev-parse HEAD)" push; pushturn; echo T >> "$STUB/pushcalls"
    k=$pusher; kill "$pusher"; wait "$pusher"; pushended; [ -z "$pusher" ] || echo "the ended push is still named"
    [ "$(loop health | jq -c "[.pushing.pid, .pushing.stale]")" = "[$k,true]" ] || echo "health does not show the killed push stale: $(loop health | jq -c .pushing)"
    new=$STUB/adoptloop; pushturn; echo T >> "$STUB/pushcalls"; new=""; turn' 2>&1)
  [ -z "$out" ] && [ "$(cut -d' ' -f1,2 "$STUB/pushcalls" | paste -sd,)" = 'T,T,c-5 5' ] \
    || fail "a push started beside another or with the restart due, or the new loop did not push #5: $out $(cat "$STUB/pushcalls")"
}

# Bugs (#1945): while the loop's code is stale and its push still runs, it picks nothing until it restarts, so with a
# stream of engine landings the free slots stay empty; a card picked then does not carry on on the commit it started
# with after the restart (it is dropped, or handed on with the new commit). Here the loop on $A, with #7 in flight and
# #6's push running (a stand-in): its first turn, at cap 1, picks nothing; at that turn's wait the pin moves to $B and
# the cap to 2. The next turn, stale with the push still running, must pick the ready #9 into the free slot; the wait
# after the turn that picks nothing more ends the push, and the turn after it restarts on $B, with the push gone,
# handing on #7 and #9, each with $A, both still running. The real new loop on $B, given that list, then keeps #9 on $A.
t_adoptstale() {
  local out p7 p9 c9 turns handed lk
  adoptsetup "[$(issue 9 2026-01-04)]"
  standin & p7=$!; kids=$p7; adoptcard c-7 7 "$p7" review
  # One open of the run file for both loops, as the restart's exec keeps the loop's fd 8: #9's stand-in holds its
  # lock, and a new open of the file beside it is refused.
  exec {lk}>>"$ST/cards.jsonl.run"
  echo 6 > "$R/f6.txt"; git -C "$R" add f6.txt && git -C "$R" commit -qm 6 || fail "#6 did not land"
  adoptrec c-6 6 picked; adoptrec c-6 6 landed "$(jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" '{sha: $s, product: false}')"
  loop control cap 1 >/dev/null || fail "cap 1 was refused"
  # The wait that ends a turn is a job of the loop's (sleep "$t" &), so the turns are counted in a file. A card the
  # loop starts is a stand-in that writes "<card> <issue> <its pid> <stale or fresh> <pushing or idle>" as it starts.
  turns='sleep() { [ "${FUNCNAME[1]:-}" = run ] && [ "$1" != 0.1 ] || { command sleep "$@"; return; }; echo >> "$STUB/turns"; case $(wc -l < "$STUB/turns") in 1) echo "${pusher:-}" > "$STUB/pusher"; tune --arg c "$B" ".plugin.commit = \$c"; loop control cap 2 >/dev/null ;; 2) ev_wait began9; kill -KILL "$pusher"; wait_until "pidended $pusher" ;; *) kill -KILL "$me" ;; esac; }' # sleep: the engine's own, passed on as called; wait 2 kills the push once #9 (a job too) wrote its line (began9), and waits for its end: under load #9 wrote after the kill (idle) or the restart, and turn 3 found the push running
  # The restart's exec runs $STUB/adoptstale, which writes whether #6's push (its pid saved at the first wait) still
  # runs (a zombie, killed and not yet reaped, has ended) to $STUB/new.push, then is the stub new loop.
  printf '%s\n' '#!/usr/bin/env bash' "p=\$(cat '$STUB/pusher' 2>/dev/null); s=\$([ -z \"\$p\" ] || ps -o stat= -p \"\$p\" 2>/dev/null)" \
    "if [ -z \"\$p\" ]; then echo unknown; elif [ -z \"\$s\" ] || [[ \$s == *Z* ]]; then echo gone; else echo running; fi > '$STUB/new.push'" \
    "exec '$STUB/adoptloop' \"\$@\"" > "$STUB/adoptstale" && chmod +x "$STUB/adoptstale" || fail "no restart stub"
  # The output goes to a file: #9's stand-in outlives the loop and would hold a $(...) open until it ends.
  CONVEYOR_ADOPT="$p7 c-7 7 $A" adoptrun "$V/$A/conveyor" 'me=$BASHPID; BASH=$STUB/adoptstale; push() { standin; }
    cardrun() { echo "$1 $2 $BASHPID $(stale && echo stale || echo fresh) $(kill -0 "${pusher:-0}" 2>/dev/null && echo pushing || echo idle)" >> "$STUB/cardruns"; ev_signal began9; standin; }; '"$turns"'; run "" serve' 8>&"$lk" > "$STUB/run.out" 2>&1
  out=$(cat "$STUB/run.out")
  read -r c9 _ p9 _ < "$STUB/cardruns" 2>/dev/null; kids+=" ${p9:-}"
  [ "$(cut -d' ' -f2,4,5 "$STUB/cardruns" 2>&1)" = '9 stale pushing' ] \
    && grep -qxF "conveyor: the pack pins another Conveyor commit than this loop's $A; cards are still picked until the restart, and the loop restarts on the pinned commit once its push is done" <<<"$out" \
    || fail "the loop on $A, stale on the pin $B with its push running, did not pick the ready #9 into its free slot, or did not say it goes on picking: $(cat "$STUB/cardruns" 2>&1) $out"
  grep -qxF "conveyor: restarting on the new code; 2 cards in flight carry on on $A; a stop of this loop or of the machine's Conveyor, or a restart of its service, ends them" <<<"$out" \
    && [ "$(cut -d' ' -f2- "$STUB/new.args" 2>&1)" = "$V/$B/conveyor/conveyor.sh serve" ] && [ "$(cat "$STUB/new.push" 2>&1)" = gone ] \
    || fail "the loop did not restart on $B once its push ended (push at the restart: $(cat "$STUB/new.push" 2>&1)), with #7 and #9 in flight on $A: $(cat "$STUB/new.args" 2>&1) $out"
  handed=$(sort "$STUB/new.adopt")
  [ "$handed" = "$(printf '%s\n' "$p7 c-7 7 $A" "$p9 $c9 9 $A" | sort)" ] && kill -0 "$p9" \
    || fail "#9, picked on $A before the restart, was not handed to the new loop on the commit it started with, or the restart ended it: $handed"
  # The real new loop on $B, given that list, adopts #9 on $A. Its second turn's start moves the pin back to $A (no wait does: the
  # loop kills one as its stub push ends), and the restart then hands #7 and #9 on again, each with the commit it started on.
  rm -f "$STUB/new.adopt" "$STUB/new.args"; : > "$STUB/turns"
  turns='sleep() { [ "${FUNCNAME[1]:-}" = run ] && [ "$1" != 0.1 ] || { command sleep "$@"; return; }; echo >> "$STUB/turns"; [ "$(wc -l < "$STUB/turns")" -lt 6 ] || kill -KILL "$me"; }' # sleep: the engine's own, passed on as called
  CONVEYOR_ADOPT=$handed adoptrun "$V/$B/conveyor" 'me=$BASHPID; push() { :; }; eval "$(declare -f turnopen | sed "1s/^turnopen/realturnopen/")"; turnopen() { adoptturn=$((${adoptturn:-0} + 1)); [ "$adoptturn" != 2 ] || tune --arg c "$A" ".plugin.commit = \$c"; realturnopen; }; '"$turns"'; run "" serve' 8>&"$lk" > "$STUB/run2.out" 2>&1
  exec {lk}>&-; out=$(cat "$STUB/run2.out")
  grep -qxF "conveyor: restarting on the new code; 2 cards in flight carry on on $A; a stop of this loop or of the machine's Conveyor, or a restart of its service, ends them" <<<"$out" \
    && [ "$(sort "$STUB/new.adopt" 2>&1)" = "$handed" ] && kill -0 "$p9" \
    || fail "the new loop on $B, handed #9 picked on $A, did not keep it in flight on $A: $(cat "$STUB/new.adopt" 2>&1) $out"
}

# Bugs (#1945), for a `serve` run from a checkout: a card it picks once the checkout has moved on to new engine code
# ran the old code's functions with the new code's files (the new card settings, the old lint brief), and its records
# and the restart named the old commit; and a turn that found the code stale after it read whether the restart is due
# said "nothing new is picked", and no line said so once picks went on. Here the loop on $A, with #7 in flight and #6's
# push running: at cap 1 its first turn picks nothing; the cap goes to 2, and $B lands in the checkout in the next turn,
# just after that turn read the restart as not due (packturn(), which turnopen() calls next). That turn must say that
# cards are still picked, never that nothing new is picked (issue 2213), and pick #9, which runs $B's code (its ctlcheck takes cap 9, which $A's refuses) as $B
# (RAN); once the push ends the restart hands #9 on with $B and #7 with $A.
t_adoptfollow() {
  local out p7 p9 j9 c9 turns
  adoptsetup "[$(issue 9 2026-01-04)]"; git -C "$D" reset -q --hard "$A" || fail "the checkout was not put back on $A"
  standin & p7=$!; kids=$p7; adoptcard c-7 7 "$p7" review
  echo 6 > "$R/f6.txt"; git -C "$R" add f6.txt && git -C "$R" commit -qm 6 || fail "#6 did not land"
  adoptrec c-6 6 picked; adoptrec c-6 6 landed "$(jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" '{sha: $s, product: false}')"
  loop control cap 1 >/dev/null || fail "cap 1 was refused"
  turns='sleep() { [ "${FUNCNAME[1]:-}" = run ] && [ "$1" != 0.1 ] || { command sleep "$@"; return; }; echo >> "$STUB/turns"; case $(wc -l < "$STUB/turns") in 1) : > "$STUB/landnow"; loop control cap 2 >/dev/null ;; 2) ;; 3) kill -KILL "$pusher"; wait_until "pidended $pusher" ;; *) kill -KILL "$me" ;; esac; }' # sleep: the engine's own, passed on as called; wait 3 waits for the push it kills to end: under load turn 4 found it running, and no restart came
  # A card the loop starts writes "<card> <issue> <its pid> <RAN> <takes or refuses cap 9>" and runs until killed.
  CONVEYOR_ADOPT="$p7 c-7 7 $A" adoptrun "$D/conveyor" 'me=$BASHPID; FOLLOW=serve RESTARTGAP=0; push() { standin; }
    eval "$(declare -f packturn | sed "1s/^packturn/realpackturn/")"; packturn() { [ ! -e "$STUB/landnow" ] || { rm -f "$STUB/landnow"; git -C "$D" merge -q --ff-only "$B"; }; realpackturn; }
    card() { echo "$1 $2 $BASHPID $RAN $(ctlcheck <<<"{\"cap\":9}" >/dev/null 2>&1 && echo takes || echo refuses)" >> "$STUB/cardruns"; standin; }; '"$turns"'; run "" serve' 8>>"$ST/cards.jsonl.run" > "$STUB/run.out" 2>&1
  out=$(cat "$STUB/run.out")
  read -r j9 c9 _ < <(awk '$3 == 9' "$STUB/new.adopt" 2>/dev/null); kids+=" ${j9:-}"
  # #9 loads $B's code in its own process, which the restart does not wait for: no direct check can tell when that
  # load ends, so the case waits for its line, or for its exit status (cardrun()) when the load failed.
  wait_until "[ -s '$STUB/cardruns' ] || [ -e '$T/$CASE/cards/${c9:-none}.exit' ]" || fail "#9 neither started nor ended: $out"
  read -r _ _ p9 _ < "$STUB/cardruns" 2>/dev/null; kids+=" ${p9:-}"
  ! grep -q 'nothing new is picked' <<<"$out" \
    && grep -qxF "conveyor: the checkout has moved on from this loop's $A; cards are still picked until the restart, and the loop restarts on the checkout's new code once its push is done" <<<"$out" \
    || fail "the loop that found its checkout moved on after it read the restart as not due stopped its picks, or did not say that it picks on: $out"
  [ "$(cut -d' ' -f2,4,5 "$STUB/cardruns" 2>&1)" = "9 $B takes" ] \
    || fail "#9, picked by the loop on $A from a checkout on $B, did not run $B's code as $B: $(cat "$STUB/cardruns" 2>&1) $out"
  grep -qxF "conveyor: restarting on the new code; 2 cards in flight carry on on $(printf '%s\n' "$A" "$B" | sort | paste -sd' ' - | sed 's/ /, /g'); a stop of this loop or of the machine's Conveyor, or a restart of its service, ends them" <<<"$out" \
    && [ "$(sort "$STUB/new.adopt" 2>&1)" = "$(printf '%s\n' "$p7 c-7 7 $A" "$j9 $c9 9 $B" | sort)" ] \
    || fail "the restart did not hand on #9 with $B, the commit it runs, and #7 with $A: $(cat "$STUB/new.adopt" 2>&1) $out"
}

# Bug (issue 2213): a `serve` run from a checkout that lands engine code every few minutes stopped its picks at each
# landing and restarted on each one, so queued cards started only in the gaps. Here a loop on $A that started just now
# (short of RESTARTGAP, lib/paths.sh) finds its checkout moved on to $B: its first turn picks the queued #9, which runs
# $B's code as $B (RAN, which its start lines name), and does not restart. A minute on, a second commit of engine code
# lands: no restart. Only the turn whose clock reaches RESTARTGAP restarts, once, on the checkout. The clock is the
# loop's own SECONDS, set at the top of a turn (turnopen()); each turn's wait returns at once.
t_followgap() {
  local out c9 j9 p9
  adoptsetup "[$(issue 9 2026-01-04)]"; git -C "$D" reset -q --hard "$A" || fail "the checkout was not put back on $A"
  adoptrun "$D/conveyor" 'me=$BASHPID; FOLLOW=serve; push() { :; }; git -C "$D" merge -q --ff-only "$B" || echo "no merge"
    eval "$(declare -f turnopen | sed "1s/^turnopen/realturnopen/")"
    turnopen() { echo >> "$STUB/turns"; case $(wc -l < "$STUB/turns") in
      2) ev_wait began9 || echo "#9 did not begin by the second turn"; echo "# x" >> "$D/conveyor/lib/run.sh" && git -C "$D" commit -qam engine2 && SECONDS=60 ;; 3) SECONDS=$RESTARTGAP ;; 4) kill -KILL "$me" ;; esac; realturnopen; }
    card() { issue=9 vrule=""; began "$1" "$2" build; echo "$2 $BASHPID $RAN" >> "$STUB/cardruns"; ev_signal began9; standin; } # began(): the build step start line, as card() writes it; began9: the second commit lands after it, as a card that began later would switch to that commit (switchcode())
    sleep() { [ "${FUNCNAME[1]:-}" = run ] && [ "$1" != 0.1 ] || command sleep "$@"; }; run "" serve' 8>>"$ST/cards.jsonl.run" > "$STUB/run.out" 2>&1 # sleep: run()'s turn wait returns at once; any other the engine's own, passed on as called
  out=$(cat "$STUB/run.out")
  read -r j9 c9 _ < <(awk '$3 == 9' "$STUB/new.adopt" 2>/dev/null); kids+=" ${j9:-}"
  # #9 loads $B's code in its own process, which the restart does not wait for: no direct check can tell when that
  # load ends, so the case waits for its line, or for its exit status (cardrun()) when the load failed.
  wait_until "[ -s '$STUB/cardruns' ] || [ -e '$T/$CASE/cards/${c9:-none}.exit' ]" || fail "#9 neither started nor ended: $out"
  read -r _ p9 _ < "$STUB/cardruns" 2>/dev/null; kids+=" ${p9:-}"
  grep -qxF "conveyor: the checkout has moved on from this loop's $A; cards are still picked until the restart, and the loop restarts on the checkout's new code once its push is done and it has run 600 seconds" <<<"$out" \
    && ! grep -q 'nothing new is picked' <<<"$out" || fail "the loop on $A from a checkout on $B did not say that it picks on until its restart: $out"
  [ "$(cut -d' ' -f1,3 "$STUB/cardruns" 2>&1)" = "9 $B" ] \
    || fail "the queued #9 was not started before the restart, on the checkout's new commit $B: $(cat "$STUB/cardruns" 2>&1) $out"
  [ "$(st "select(.card == \"$c9\" and .step == \"start\" and .of == \"build\") | .engine // \"\"")" = "$B" ] \
    || fail "#9's build start line does not name the checkout's new commit $B: $(st "select(.card == \"$c9\")" 2>&1) $out"
  [ "$(wc -l < "$STUB/turns")" = 3 ] && [ "$(grep -c 'restarting on the new code' <<<"$out")" = 1 ] \
    && [ "$(cut -d' ' -f2- "$STUB/new.args" 2>&1)" = "$D/conveyor/conveyor.sh serve" ] \
    || fail "two engine commits a minute apart did not make one restart, at the first turn past RESTARTGAP (turn 3 of $(wc -l < "$STUB/turns")): $(cat "$STUB/new.args" 2>&1) $out"
}

# Bug (issue 2213): a release run's hold (relwait(), lib/pick.sh) of a loop from its checkout said the loop restarts
# once the run ends, but a loop short of RESTARTGAP runs on its old code past that end. With the release lock held as a
# run holds it, the hold at 300 seconds names the wait of RESTARTGAP, and a hold past it does not.
t_followgaprelease() {
  local out m
  setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT
  out=$(serveeng "$D/conveyor" 'mkdir -p "$CARDS/release" && exec {lk}>>"$CARDS/release/lock" && flock -n "$lk" || exit 9
    FOLLOW=serve SECONDS=300; relwait && echo "held at 300"; RELWAITED=""; SECONDS=$RESTARTGAP; relwait && echo "held past the gap"' 2>&1)
  m="conveyor: the loop's code is stale, but a release run is under way: the loop goes on on its code, and restarts on the new code once the run ends"
  grep -qxF "$m and it has run 600 seconds" <<<"$out" && grep -qxF "$m" <<<"$out" \
    && grep -qx 'held at 300' <<<"$out" && grep -qx 'held past the gap' <<<"$out" \
    || fail "a release run's hold of a loop from its checkout, at 300 seconds and then at RESTARTGAP, did not name the restart's wait for RESTARTGAP at 300 alone: $out"
}

# Bug (#1610): after a restart on new code with cards in flight, the loop pushed the landing owed at the restart, and
# then no landing for 36 minutes. No condition of the push turn (pushturn()) held it: the loop made no turn, as one step
# of its turn (turnended(): endcard() and gonewt() read a stuck card's 1.88 GB test log with testfails(), #1609) ran all
# that time; t_pushwait has health show such a wait. Here the sequence of that night: the loop on $A, with card #7 in
# flight, pushes #5 (the real push(); the pin moves to $B as it starts, so the restart is due while the push job runs);
# its next turn restarts, the new loop's first turn finds no push owed, #11 lands at that turn's wait, and the new
# loop's next turn must start the push of #11. The restart is the real one: run()'s exec of $BASH, here $STUB/newbash,
# which execs bash on $B's own conveyor.sh serve, so that entry point must take the handoff: card #7's stand-in shares
# the loop's fd 8, so a new loop that drops CONVEYOR_ADOPT opens the run file anew, finds the run lock held and ends,
# and the new loop's loop.json must count #7. The new loop's waits run $STUB/at (atturn(): watchturns' sleep is an
# exported function, so the new bash runs it too; exit 1 keeps it for the next wait): the first lands #11, the second
# kills the loop, so a push of #11 is one the turn after its landing started.
t_adoptpush() {
  local out rc p7 j
  adoptsetup '[]'; watchturns; tune '.tunables += {poll: 1, idle: 1}'
  echo 5 > "$R/f5.txt" && git -C "$R" add f5.txt && git -C "$R" commit -qm 5 && adoptrec c-5 5 picked \
    && adoptrec c-5 5 landed "$(jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" '{sha: $s, product: false}')" || fail "#5 did not land"
  cat > "$STUB/at" <<EOF || fail "no at script"
if [ ! -e '$STUB/at.landed' ]; then
  echo 11 > '$R/f11.txt' && git -C '$R' add f11.txt && git -C '$R' commit -qm 11 && jq -cn --arg s "\$(git -C '$R' rev-parse HEAD)" \\
    '{card: "c-11", issue: 11, time: (now | todate), tokens: {claude: 0, codex: 0}, result: "ok", reason: ""} | (. + {step: "picked", sha: ""}), (. + {step: "landed", sha: \$s, product: false})' \\
    >> '$ST/cards.jsonl' && : > '$STUB/at.landed'
  exit 1
fi
echo waited > '$STUB/newwait'; kill -KILL @PID@
EOF
  # newbash is bash, not sh: dash drops the exported sleep function from the environment it passes on. Its pid is the
  # new loop's (exec).
  printf '%s\n' "#!$BASH" "echo \$\$ > '$STUB/newpid'; sed \"s/@PID@/\$\$/\" '$STUB/at' > '$TURNS.at'" "exec '$BASH' \"\$@\"" > "$STUB/newbash" \
    && chmod +x "$STUB/newbash" || fail "no newbash"
  # The output goes to a file: the jobs the killed loop leaves (its push) would hold a $(...) open until they end. The
  # loop runs beside the case, which polls for the new loop's second wait (newwait), so a loop that never gets there
  # fails the case (and is killed) rather than holding it.
  # loop: only the real entry point shows the handoff (run()'s exec of conveyor.sh serve), and the push the new loop
  # started outlives it, no child of this shell, so the case polls that push's record ($PUSHLAST, written as it ends).
  { standin & p7=$!; kids=$p7; adoptcard c-7 7 "$p7" review
    CONVEYOR_ADOPT="$p7 c-7 7 $A" adoptrun "$V/$A/conveyor" "BASH=\$STUB/newbash; eval \"realpush() \$(declare -f push | tail -n +2)\"
      push() { tune --arg c '$B' '.plugin.commit = \$c'; realpush \"\$@\"; }; run '' serve" > "$STUB/run.out" 2>&1 & j=$!; } 8>>"$ST/cards.jsonl.run"
  wait_until "[ -s '$STUB/newwait' ]" || { kill -KILL "$(cat "$STUB/newpid" 2>/dev/null)" "$j" 2>/dev/null; pkill -KILL -P "$j"
    fail "the loop did not restart, or the new loop did not wait twice: $(cat "$STUB/run.out")"; }
  wait "$j"; rc=$?; out=$(cat "$STUB/run.out")
  [ "$rc" = 137 ] && grep -qF 'conveyor: restarting on the new code; 1 cards in flight' <<<"$out" \
    || fail "the loop on $A did not restart with card #7, or the new loop was not ended at its second wait ($rc): $out"
  [ "$(jq -c '[.pid, .commit, .cards]' "$ST/loop.json")" = "[$(cat "$STUB/newpid"),\"$B\",[\"c-7\"]]" ] \
    || fail "the new loop on $B did not take card #7 handed over (CONVEYOR_ADOPT=$p7 c-7 7 $A): $(cat "$ST/loop.json") $out"
  wait_until "jq -e '.card == \"c-11\"' '$ST/pushlast' > /dev/null 2>&1" || fail "the new loop's turn after #11 landed started no push of it: $out"
  [ "$(jq -c '[.by, .started, .ok]' "$ST/pushlast")" = '["loop",true,true]' ] && [ "$(st 'select(.step == "pushed") | .card' | paste -sd' ')" = 'c-5 c-11' ] \
    && kill -0 "$p7" || fail "the pushes of #5 and #11 did not both go to origin, or the restart ended card #7: $(cat "$ST/pushlast") $out"
}

# Bugs: a second restart says the cards it adopts again run the code of the loop before it; a card killed while
# adopted stays open for good and `retry` refuses it, or its review goes on in a worktree taken away (also when it is
# killed at a restart), or a process under it that ignores TERM holds the loop for good, or one it starts on TERM
# before it ends outlives it unseen.
t_adoptkill() {
  local out k p8 p9 deaf
  adoptsetup '[]'
  # A review that ignores TERM, and on TERM starts another that ignores it too (its pid in $STUB/spawned), then ends.
  # That it does is checked here, so a spawned file that is missing later means no TERM came. It waits on its sleep
  # with `wait`, so its TERM trap runs at once: with a foreground sleep, bash ran the trap only when the sleep ended, and
  # a TERM with a KILL within that second left no spawned file (#1435). What is under test is
  # which signals the loop sends to a real process tree and what those processes then do, which no function call
  # shows: so these are real processes, and the case polls for each one's mark file, as each starts in its own time.
  cat > "$STUB/deaf.sh" <<'EOF2'
deaf() { trap '' TERM; echo "$BASHPID" > "$STUB/spawned"; while :; do sleep 1; done; } # sleep: a stand-in that goes on until it is killed
trap 'deaf & exit' TERM; : > "$STUB/deafup"
while :; do sleep 1 & wait $!; done # sleep: a stand-in that goes on until TERM
EOF2
  bash "$STUB/deaf.sh" & k=$!; until [ -e "$STUB/deafup" ] || ! kill -0 $k 2>/dev/null; do sleep 0.1; done; kill -TERM $k
  wait $k; wait_until '[ -s "$STUB/spawned" ]' # the one it started on TERM writes its pid as it starts
  [ -s "$STUB/spawned" ] && kill -0 "$(cat "$STUB/spawned")" 2>/dev/null || fail "the process that ignores TERM did not start another on TERM"
  kill -KILL "$(cat "$STUB/spawned")"; rm "$STUB/spawned" "$STUB/deafup"
  # #8 in review, that review under it, started on $A; #9 started on $B. The loop on $B restarts on $A, the pin's move back.
  bash -c 'bash "$1" & wait' bash "$STUB/deaf.sh" & p8=$!; standin & p9=$!; kids="$p8 $p9"
  # The poll: the review must have set its TERM trap before the loop looks at it (a real process: above).
  until [ -e "$STUB/deafup" ] || ! kill -0 $p8 2>/dev/null; do sleep 0.1; done; deaf=$(pgrep -P "$p8"); kids+=" $deaf"
  [ -n "$deaf" ] || fail "#8 runs no review to outlive it"
  adoptcard c-8 8 "$p8" review; adoptcard c-9 9 "$p9" build; tune --arg c "$A" '.plugin.commit = $c'
  out=$(CONVEYOR_ADOPT="$p8 c-8 8 $A"$'\n'"$p9 c-9 9 $B" adoptrun "$V/$B/conveyor" 'run "" serve' 8>>"$ST/cards.jsonl.run" 2>&1)
  grep -qxF "conveyor: restarting on the new code; 2 cards in flight carry on on $(printf '%s\n' "$A" "$B" | sort | paste -sd' ' - | sed 's/ /, /g'); a stop of this loop or of the machine's Conveyor, or a restart of its service, ends them" <<<"$out" \
    || fail "the second restart did not say #8 runs $A and #9 runs $B: $out"
  [ "$(sort "$STUB/new.adopt")" = "$(printf '%s\n' "$p8 c-8 8 $A" "$p9 c-9 9 $B" | sort)" ] && grep -q "^$p8 $deaf " "$STUB/new.kids" \
    || fail "the new loop was not handed each card's own commit, or #8's review: $(cat "$STUB/new.adopt" "$STUB/new.kids")"
  # #8's process is killed (exit 137, as cardrun() writes it) with its review still running. The new loop, given the
  # restart's lists, ends the review with a KILL alone, blocks the card with the reason, and `retry` takes it. #9 is
  # left out of its list: it runs on, and a `run` ends only once no card of its own runs.
  kill -KILL "$p8"; wait "$p8" 2>/dev/null; echo 137 > "$T/$CASE/cards/c-8.exit"
  out=$(CONVEYOR_ADOPT=$(grep "^$p8 " "$STUB/new.adopt") CONVEYOR_KIDS=$(cat "$STUB/new.kids") adoptrun "$SRC" run 8>>"$ST/cards.jsonl.run" 2>&1) \
    || fail "the run that adopted the killed #8 failed: $out"
  [[ "$(st 'select(.card == "c-8" and .step == "blocked") | .reason')" =~ ^"its process ended without a result in its review step".*"; signal KILL killed it (exit status 137)"$ ]] \
    || fail "a card killed while adopted was not blocked with the reason: $(st 'select(.card == "c-8") | .step' | paste -sd' ') $out"
  # The loop stops then kills, so it sends no TERM: had it sent one, the review that ignores TERM would have started
  # another (checked above), which would have written $STUB/spawned and could outlive the card unseen.
  [ ! -e "$STUB/spawned" ] || fail "the loop sent TERM to #8's review, and it started another: $(ps -o pid=,args= -p "$(cat "$STUB/spawned")")"
  ! kill -0 "$deaf" 2>/dev/null || fail "the review of the killed #8 runs on after its worktree went: $(ps -o pid=,args= -p "$deaf")"
  [ -z "$(st 'select(.card == "c-9" and .step == "blocked")')" ] || fail "#9, still running, was blocked"
  loop retry 8 >/dev/null || fail "retry refused the card killed while adopted"
}

# Bugs: a restart with no card in flight is not what it was: on the pin, in the same process, holding the lock;
# a second serve runs beside the restarted loop; after the restart, a ready issue with a free slot waits more than one
# turn to be picked.
t_adoptidle() {
  local out rc me args
  adoptsetup "[$(issue 11 2026-01-06)]"; tune --arg c "$B" '.plugin.commit = $c'
  out=$(adoptrun "$V/$A/conveyor" 'echo $BASHPID > "$STUB/me"; run "" serve' 2>&1)
  grep -qxF "conveyor: restarting on the new code; 0 cards in flight carry on on $A" <<<"$out" || fail "the idle loop did not restart: $out"
  read -r me args < "$STUB/new.args"; [ "$me" = "$(cat "$STUB/me")" ] && [ "$args" = "$V/$B/conveyor/conveyor.sh serve" ] && [ "$(cat "$STUB/new.lock" 2>&1)" = held ] && [ ! -s "$STUB/new.adopt" ] \
    && [ -z "$(st 'select(.step == "picked")')" ] || fail "the idle restart is not on $B in its own process, holding the lock, with no card: $(cat "$STUB/new.args" "$STUB/new.lock" "$STUB/new.adopt" 2>&1)"
  # A serve beside the restarted loop (it holds the run lock, fd 9 here) is refused.
  out=$( { flock -n 9 || exit 9; adoptrun "$V/$B/conveyor" 'run "" serve' 9>&- 2>&1; } 9>>"$ST/cards.jsonl.run"); rc=$?
  [ "$rc" = 1 ] && grep -q 'already running' <<<"$out" || fail "a second serve ran beside the loop restarted idle ($rc): $out"
  # The new loop, as the restart hands it on: its first turn picks #11.
  CONVEYOR_ADOPT=$(cat "$STUB/new.adopt") adoptrun "$V/$B/conveyor" "$firstwait; run '' serve" 8>>"$ST/cards.jsonl.run" > "$STUB/run.out" 2>&1; rc=$?
  kids=$(awk '{ print $3 }' "$STUB/cardruns" 2>/dev/null)
  [ "$rc" = 137 ] && [ "$(st 'select(.step == "picked") | .issue')" = 11 ] && [ "$(awk '{ print $2 }' "$STUB/cardruns")" = 11 ] \
    || fail "the loop restarted with no card in flight did not pick #11 in its first turn ($rc): $(cat "$STUB/run.out")"
}

# switchtry <sed script>: card c-5 of issue 5 run by the engine's own card() in a shell that loaded this engine as
# `serve` does (serveeng, serve.test.sh), on commit old1 (this engine folder, as an install's own). Its test step (the
# stub $STUB/test-cmd) writes loop.json as it passes, saying the loop runs commit new2: installed as a copy of this
# engine, its lib/card.sh changed by <sed script> and given a function newmark() of its own, its card rules
# (rules/card-core.md) ending with a line of their own. So the card meets the new commit as its land step begins
# (switchcode(), lib/card.sh, from began()). new2's redbrief(), the first function the land step calls after began(),
# saves what the card has then: the card records ($STUB/cards.land), its settings file ($STUB/settings) and its
# prompt as a session would be given it (card()'s sprompt, through newtexts(), lib/session.sh: $STUB/prompt). Then
# whether newmark() was loaded and the commit the shell runs (ran). Sets the caller's out to what that shell printed.
# [<shell>] runs in the test step too, after loop.json is written, in the card's worktree.
switchtry() { # <sed script> [<shell>]
  local new
  setup "[$(issue 5 2026-01-01)]"; export XDG_DATA_HOME=$T/$CASE/data; V=$XDG_DATA_HOME/conveyor/versions; new=$V/new2/conveyor
  echo "$GO" > "$STUB/review.1"
  printf '%s\n' 'echo x >> "$STUB/tests"; cp "$STUB/says" "$(cat "$STUB/sayspath")"' "${2:-}" > "$STUB/test-cmd"
  printf '%s\n' 'cp "$STATE" "$STUB/cards.land"; cp "$CARDS/$1.settings" "$STUB/settings"; newtexts sprompt; printf "%s\n" "$sprompt" > "$STUB/prompt"' > "$STUB/landsave"
  copy_engine "$new" --with-tests && sed -i -e "$1" -e "/^redbrief() {/r $STUB/landsave" "$new/lib/card.sh" && echo 'newmark() { :; }' >> "$new/lib/card.sh" \
    && echo 'A rule of commit new2.' >> "$new/rules/card-core.md" || fail "no copy of the engine to switch to"
  adoptrec c-5 5 picked
  out=$(serveeng "$SRC" "OWN=1 RAN=old1; jq -n --argjson p \$\$ --arg d '$new' '{pid: \$p, commit: \"new2\", checkout: \$d}' > \"\$STUB/says\" && echo \"\$SAYS\" > \"\$STUB/sayspath\" || exit 1
    cd \"\$R\" && card c-5 5; declare -F newmark >/dev/null || echo 'none of the new code loaded'; echo \"ran \$RAN\"" 2>&1)
}

# Bug: a card that a stale loop on $A starts on the checkout's $B (cardload(), lib/install.sh) read the loop's own $A
# in loop.json at its first step as a newer commit: it said it took $A, made $A its CODESEEN and wrote its build start
# line with no engine, so prune() could remove the code it runs. The loop's older commit is no switch for the card.
# cardload() here is the body a loop that predates this fix runs too: the card's guard reads only loop.json and the
# checkout. Bug: once the checkout is rolled back to $A, the card kept $B's code at its next step.
# issue and vrule stand for card()'s own, which switchcode() makes the card's rules and header from.
t_switchstale() {
  local out
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; coderepo; adoptrec c-5 5 picked
  out=$(serveeng "$D/conveyor" 'RAN=$A self=x issue=5 vrule=""; sayself "$A" "$D/conveyor" && cardload "$B" c-5 && began c-5 5 build && echo "seen $CODESEEN"
    git -C "$D" reset -q --hard "$A" && began c-5 5 test && echo "then $CODESEEN" && declare -f ctlcheck | grep -q "<= 8 and" && echo "runs A"' 2>&1)
  ! awk '/^seen /{exit} 1' <<<"$out" | grep -q 'took commit' && grep -qxF "seen $B" <<<"$out" \
    || fail "c-5, loaded on $B under a loop on $A, took the loop's older commit at its build step: $out"
  [ "$(st 'select(.step == "start" and .of == "build") | .engine // ""')" = "$B" ] \
    || fail "c-5's build start line does not name $B, the commit it runs: $(st 'select(.step == "start")' 2>&1) $out"
  grep -qF "Conveyor took commit $A; the card goes on with the new code from its test step" <<<"$out" && grep -qxF "then $A" <<<"$out" && grep -qxF "runs A" <<<"$out" \
    || fail "c-5 did not load $A's code at its test step once the checkout was rolled back to it: $out"
}

# Bug: a card that a stale loop on $A starts on the checkout's $B (cardload(), lib/install.sh) ran the engine's Python
# modules by path from the checkout, which a later landing moves past $B. cardload() keeps $B's copy at <worktree>.code
# and CODE names its conveyor/. Bugs it catches: the card runs state.py (stdb()) or dashboard_limit*.py (stepswork())
# from the checkout once it moves (here broken in the checkout, as a landing could change them), or the copy holds no
# dashboard_limit*.py; the card that takes the checkout's next commit between two steps (switchcode(), lib/card.sh)
# keeps the old copy or reads the checkout, not a copy of that commit in its place (c-5, on $A at its test step), or the
# copy is left behind when its closing line is written (record(), lib/records.sh); a loop start
# (codesweep(), lib/install.sh) keeps the copy of a card that is closed (c-7), has no lines (c-9) or died before its
# worktree line (c-10: its .code.pid names a process gone), or leaves a .code.pid with no live card (c-11), or removes
# the copy of a card in flight (c-8, cardload()'s), also when the sweep runs as c-8's cardload() makes its folder (a loop
# restarted after a push, beside a card a serve picked): mkdir is paused there to run the sweep at that point. That a
# loop start runs the sweep at all is t_codesweeprun's (switchlight.test.sh) to show: here codesweep() is called.
# $C is $B with .claude as files, not the fixture's link, so its archive holds dashboard_limit*.py.
t_codecopy() {
  local out c=$T/$CASE/cards C
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$c"; coderepo
  rm "$D/.claude" && mkdir -p "$D/.claude/scripts" && cp "$SRC"/../.claude/scripts/dashboard_limit*.py "$D/.claude/scripts/" \
    && git -C "$D" add -A && git -C "$D" commit -qm C && C=$(git -C "$D" rev-parse HEAD) || fail "commit C was not made"
  adoptrec c-5 5 picked; adoptrec c-6 6 picked; adoptrec c-7 7 picked; adoptrec c-7 7 closed; adoptrec c-8 8 picked; adoptrec c-10 10 picked
  mkdir "$c/c-7.code" "$c/c-9.code" "$c/c-10.code" && ln -s "$$"$'\t'"$(p_started $$)" "$c/c-7.code.pid" \
    && ln -s "$$"$'\tMon Jan  1 00:00:00 2001' "$c/c-10.code.pid" && ln -s "$$"$'\tMon Jan  1 00:00:00 2001' "$c/c-11.code.pid" \
    || fail "the stale copies were not made"
  out=$(serveeng "$D/conveyor" 'RAN=$A self=x issue=5 vrule=""; echo "default $CODE"; sayself "$A" "$D/conveyor" && cardload "$C" c-5 && echo "code $CODE"
    began c-5 5 build && git -C "$D" reset -q --hard "$A" && grep -q "<= 100 and" "$CODE/lib/control.sh" && echo "copy is C"
    printf "raise SystemExit(7)\n" > "$D/conveyor/pylib/state.py"; rm "$D/.claude"; mkdir "$D/.claude"
    stdb ask card c-8 | grep -q "\"c-8\"" && echo "stdb runs the copy"
    stepswork <<<"[]" | jq -e ".state == \"known\"" >/dev/null && echo "prices run the copy"
    git -C "$D" reset -q --hard "$A"; began c-5 5 test && echo "then $CODE"; [ -e "$c/c-5.code/$C" ] || echo "c-5 copy of C gone"
    cardload "$A" c-6 && [ -d "$c/c-6.code/$A/conveyor" ] && record c-6 6 blocked ok && echo "after $CODE"; [ -e "$c/c-6.code" ] || echo "c-6 copy gone"
    mkdir() { command mkdir "$@" || return; [[ "$*" != *c-8.code* ]] || codesweep; }; cardload "$A" c-8 && echo "c-8 loaded"; unset -f mkdir
    codesweep; ls "$c" | grep -E "\.code(\.pid)?$" | paste -sd, | sed "s/^/left /"' 2>&1)
  grep -qxF "default $D/conveyor" <<<"$out" && grep -qxF "code $c/c-5.code/$C/conveyor" <<<"$out" && grep -qxF "copy is C" <<<"$out" \
    && grep -qxF "stdb runs the copy" <<<"$out" && grep -qxF "prices run the copy" <<<"$out" \
    || fail "c-5, loaded on $C, does not run its Python modules from its own copy of $C once the checkout moved to $A: $out"
  grep -qxF "then $c/c-5.code/$A/conveyor" <<<"$out" && grep -qxF "c-5 copy of C gone" <<<"$out" \
    || fail "c-5, which took the checkout's $A at its test step, kept its copy of $C or does not read its own copy of $A: $out"
  grep -qxF "after $D/conveyor" <<<"$out" && grep -qxF "c-6 copy gone" <<<"$out" \
    || fail "c-6's blocked line left its copy or its CODE: $out"
  grep -qxF "c-8 loaded" <<<"$out" && grep -qxF "left c-5.code,c-5.code.pid,c-8.code,c-8.code.pid" <<<"$out" || fail "a loop start did not keep only the copies of c-5 and c-8, the cards in flight: $out"
}

# Bug: a card that a stale loop on $A starts on the checkout's $B (cardload(), lib/install.sh) read its jq and JSON
# files from the checkout, which a later commit on main moves on. Here commit D moves pylib/state.py, pylib/schema.py
# and card-settings.json while c-5 runs: its build line must still be written and read back (stdb(), state.py), with
# the line the last check called unknown (line 2, $STATE.checked) left out as skipunknown() does with $B's record check
# rules (checkver()); read from the checkout, schema.py is gone and the unknown line comes back. Its card settings are made from $B's file, and
# their guard hooks (.claude/hooks/git-safety.sh, run through guard-dispatch.sh) are $B's too, which D also moves: run
# from the checkout, the card's next tool call finds no hook and is refused. $B here holds real hook files, not the
# code repo's link to this checkout's .claude, so the card's copy has them.
t_codemove() {
  local out f
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; coderepo; adoptrec c-5 5 picked; adoptrec c-5 5 nextstep
  rm "$D/.claude" && mkdir "$D/.claude" && for f in "$SRC/../.claude"/*; do [ "${f##*/}" = hooks ] || ln -s "$f" "$D/.claude/${f##*/}" || break; done \
    && cp -a "$SRC/../.claude/hooks" "$D/.claude/hooks" && rm -rf "$D/.claude/hooks/__tests__" && git -C "$D" add -A && git -C "$D" commit -qm B2 \
    && B=$(git -C "$D" rev-parse HEAD) || fail "the commit with real hook files was not made"
  out=$(serveeng "$D/conveyor" 'RAN=$A self=x issue=5 vrule=""; sayself "$A" "$D/conveyor" && cardload "$B" c-5 && began c-5 5 build || exit 9
    printf "x\n{\"check\":\"%s\",\"unknown\":{\"count\":1,\"newest\":null,\"lines\":[2]}}\n" "$(checkver)" > "$STATE.checked"
    git -C "$D" mv conveyor/pylib/state.py conveyor/pylib/moved.py && git -C "$D" mv conveyor/pylib/schema.py conveyor/pylib/movedschema.py \
      && git -C "$D" mv conveyor/card-settings.json conveyor/moved.json && git -C "$D" mv conveyor/guard-dispatch.sh conveyor/moved.sh \
      && git -C "$D" mv .claude/hooks/git-safety.sh .claude/hooks/moved.sh && git -C "$D" commit -qm D || exit 9
    record c-5 5 build ok && recs | jq -r "select(.card == \"c-5\") | .step" | paste -sd, | sed "s/^/steps /"
    cardsettings "$T/$CASE/settings" && echo "settings made"
    for p in $(jq -r "[.. | .command? | strings] | join(\" \")" "$T/$CASE/settings" | tr -d "\\\\\047" | grep -oE "/[^ ]*/(guard-dispatch|git-safety)\.sh" | sort -u); do
      [ -f "$p" ] && echo "runs ${p##*/}"; done' 2>&1)
  grep -qxF "steps picked,start,build" <<<"$out" \
    || fail "c-5, loaded on $B, did not record and read its steps from its own copy once commit D moved state.py and schema.py: $out"
  grep -qxF "settings made" <<<"$out" || fail "c-5 made no card settings once commit D moved card-settings.json: $out"
  grep -qxF "runs guard-dispatch.sh" <<<"$out" && grep -qxF "runs git-safety.sh" <<<"$out" \
    || fail "c-5's card settings run a guard hook or its dispatcher from the checkout, which commit D moved: $out"
}

# Bug: a card on installed $B ignored a pin rolled back to $A, an older commit: its next step kept $B's hooks and rules.
# issue and vrule stand for card()'s own, as in t_switchstale.
t_switchback() {
  local out
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; coderepo; adoptrec c-5 5 picked
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null && bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null || fail "the installs failed"
  out=$(serveeng "$V/$B/conveyor" 'CODESEEN=$RAN self=x issue=5 vrule=""; echo "on $OWN"; sayself "$A" "" && began c-5 5 build && echo "seen $CODESEEN" && declare -f ctlcheck | grep -q "<= 8 and" && echo "runs A"' 2>&1)
  grep -qxF "on $B" <<<"$out" && grep -qF "Conveyor took commit $A; the card goes on with the new code from its build step" <<<"$out" \
    && grep -qxF "seen $A" <<<"$out" && grep -qxF "runs A" <<<"$out" \
    || fail "c-5 on installed $B did not load $A's code, the pin rolled back to, at its build step: $out"
}

# Bugs (#449): a card in its land step when Conveyor takes a new commit lands on the code it started with (on
# 2026-11-18 a fix to how cards test missed the three cards running when it landed), or its passed test step runs
# again after the switch, or its log does not say it switched; its next session runs the old install's hooks
# (its settings file) or the old rules (its prompt, a copy made before the switch too); prune() removes the install it
# switched to while it runs; a later restart says, and hands on, the commit it started on in place of the one it runs.
t_switchcode() {
  local out t; switchtry ''
  grep -qxF "conveyor: card c-5: Conveyor took commit new2; the card goes on with the new code from its land step, and no passed step runs again" <<<"$out" \
    || fail "c-5 did not say it switched at its land step: $out"
  ! grep -qx 'none of the new code loaded' <<<"$out" && grep -qx 'ran new2' <<<"$out" || fail "c-5's land step did not run new2's code: $out"
  # Its steps: the test step ran once, and the land step, the one start line that names new2 and the reload's seconds (reloadSec, 0 on the others: #2530 D4), went on to the landing.
  [ "$(st 'select(.step == "start") | "\(.of) \(.engine // "") \(if .reloadSec > 0 then "reloaded" else .reloadSec end)"' | paste -sd,)" = 'build  0,review  0,test  0,land new2 reloaded' ] && [ "$(wc -l < "$STUB/tests")" = 1 ] \
    && [ "$(st '.step' | tail -n 1)" = landed ] || fail "c-5's steps after the switch: $(st '"\(.step) \(.of // "") \(.engine // "")"' | paste -sd,) ($(wc -l < "$STUB/tests") test runs)"
  grep -qF "$V/new2" "$STUB/settings" && ! grep -qF "${SRC%/*}" "$STUB/settings" \
    || fail "c-5's settings after the switch do not run new2's hooks: $(cat "$STUB/settings" 2>&1)"
  grep -qxF 'A rule of commit new2.' "$STUB/prompt" && [ "$(grep -c '^# Rules$' "$STUB/prompt")" = 1 ] || fail "c-5's prompt after the switch does not carry new2's rules alone: $(cat "$STUB/prompt" 2>&1)"
  # The lines of c-5 up to its land step, as prune() reads a card in flight (inflight(), lib/install.sh).
  ( . "$SRC/lib/install.sh" && inflight "$STUB/cards.land" ) | grep -qxF new2 || fail "prune() would remove new2's install while c-5 runs on it: $(cat "$STUB/cards.land")"
  # The commit a loop that restarts names for c-5 and hands its next loop (cardcode(), lib/run.sh), the store read as
  # its lines: not old1, which c-5 left.
  t=$(stdb() { cat "$STUB/cards.land"; }; eval "$(sed -n '/^cardcode() {/,/^}/p' "$SRC/lib/run.sh")"; cardcode c-5 old1)
  [ "$t" = new2 ] || fail "a restart would say c-5 runs $t, not new2"
}

# Bug (#1457, R111): the loop a restart starts removed loop.json at its start and wrote it only at its first turn, after
# speedretry(): a card it adopted that began a step before then found no record of the loop's commit, and ran that step
# (a land, say) on its old code. Here run() starts on commit new2 (an install, a copy of this engine whose redbrief(),
# called after the step's start line, ends the card), and before its first turn (in its speedretry()) card c-5, in a
# process of the loop's own on commit old1 as an adopted card is, begins its first step: its start line names new2.
t_switchfirst() {
  local new out
  setup "[$(issue 5 2026-01-01)]"; export XDG_DATA_HOME=$T/$CASE/data; new=$XDG_DATA_HOME/conveyor/versions/new2/conveyor
  copy_engine "$new" --with-tests && sed -i '/^redbrief() {/a exit 0' "$new/lib/card.sh" || fail "no copy of the engine to switch to"
  adoptrec c-5 5 picked
  out=$(serveeng "$SRC" "OWN=new2 RAN=new2; nojobs; speedretry() { ( OWN=old1 RAN=old1; cd \"\$R\" && card c-5 5 ); exit 0; }; run 1 serve" 2>&1)
  [ "$(st 'select(.card == "c-5" and .step == "start") | "\(.of) \(.engine // "")"' | head -n 1)" = 'build new2' ] \
    || fail "c-5's first step, begun before the restarted loop's first turn, does not name new2: $(st 'select(.card == "c-5") | "\(.step) \(.of // "") \(.engine // "")"' | paste -sd,) $out"
}

# Bug (#1457, R111): a restart execs the new loop in the same process, and the new loop names its commit in loop.json
# only once its files are read. Until then the record left under that pid named the old commit, so a card that began a
# step then ran it on the old code (switchcode(), lib/card.sh). Here the loop on old1 restarts on the install new2;
# the program it execs (a stand-in for the new loop) reads loop.json as it starts: it names new2 under its pid.
t_switchrestart() {
  setup '[]'
  serveeng "$SRC" "printf '#!/bin/sh\ncat \"%s\" > \"%s\"\n' \"\$SAYS\" \"\$STUB/says\" > \"\$STUB/atexec\" && chmod +x \"\$STUB/atexec\" || exit 1
    jq -cn --argjson p \$\$ '{pid: \$p, commit: \"old1\"}' > \"\$SAYS\" && echo \$\$ > \"\$STUB/pid\" || exit 1
    OWN=old1 RAN=old1 FOLLOW='' BASH=\$STUB/atexec new=\$VERSIONS/new2/conveyor/conveyor.sh self=\$(p_started \$\$)
    declare -A mine=() took=() kids=(); turnrestart" > "$T/$CASE/run.out" 2>&1
  [ "$(jq -r --argjson p "$(cat "$STUB/pid")" 'select(.pid == $p) | .commit' "$STUB/says" 2>&1)" = new2 ] \
    || fail "loop.json, read as the restart's new loop starts, does not name new2 under the loop's pid $(cat "$STUB/pid" 2>&1): $(cat "$STUB/says" "$T/$CASE/run.out" 2>&1)"
}

# Bug (#449): a card switches to new code that reads another form of step files than its old code saved, or does not
# say why it stays on its old code.
t_switchkeep() {
  local out; switchtry "s/^STEPFILES=.*/STEPFILES=2/"
  grep -qxF "conveyor: card c-5: Conveyor took commit new2; the card goes on with its old code, commit old1: the new code cannot read the step files that the old code saved (form 1; the new code reads form 2)" <<<"$out" \
    || fail "c-5 did not say why it kept its old code: $out"
  grep -qx 'none of the new code loaded' <<<"$out" || fail "c-5 loaded new2's code: $out"
}

# Bug (#449 review): a card switches while it runs in a function the new code changes, so the rest of that function
# runs its old body beside the new code's other functions (a fix inside card() never reaches it); or its log does not
# say why it stays on its old code.
t_switchbusy() {
  local out; switchtry '/^card() {/a :'
  grep -qxF "conveyor: card c-5: Conveyor took commit new2; the card goes on with its old code, commit old1: the new code changes card(), which the card is running in" <<<"$out" \
    || fail "c-5 did not say why it kept its old code: $out"
  grep -qx 'none of the new code loaded' <<<"$out" || fail "c-5 loaded new2's code: $out"
  # #1444 (R412, review E5): the 1.6.0 notes said a card always moves to the new code at its next step, then named only
  # this case of it keeping its old code, not t_switchkeep's (another form of step files) or t_switchsave's (the card
  # not set up). A release note has no behaviour to run, so its text is checked here, beside the behaviour it describes.
  tr '\n' ' ' < "$SRC/../docs/releases/1.6.0.md" | grep -qF 'It moves to the new code at its next step, unless the new version changes a function the card is running in, saves step files in a different form, or cannot load or set up the card.' \
    || fail "the 1.6.0 release notes do not name each case where a card keeps its old code: a function it runs in changed, another form of step files, or new code that cannot load or set up the card"
}

# #1444 (R236). Bug it catches: switchcode() did not check the move of the new code's settings file into the card's,
# and said the card went on with the new code, which it loaded, though the card's settings were still the old code's.
# The settings file's place is taken, as the test step ends, by a folder holding a folder of the moved file's name:
# the move fails, and the card keeps its old code and says why.
t_switchsave() {
  local out; switchtry 's/^$//' 'rm -f "$PWD.settings" && mkdir -p "$PWD.settings/settings/x"'
  grep -qxF "conveyor: card c-5: Conveyor took commit new2; the card goes on with its old code, commit old1: the new code's settings for the card could not be saved as $T/$CASE/cards/c-5.settings" <<<"$out" \
    || fail "c-5 did not say it kept its old code as its new settings could not be saved: $out"
  grep -qx 'none of the new code loaded' <<<"$out" || fail "c-5 loaded new2's code though its settings were not saved: $out"
}

# Bug (#1849): a card in its split step when Conveyor takes a new commit was blocked: switchcode() read card()'s hdr,
# which card() sets only after the split check, and `set -u` ended the card ("hdr: unbound variable"). Here card c-5
# of #5 (big, slices.test.sh) runs the engine's own card() on commit old1 with loop.json naming new2 (a copy of this
# engine with a function newmark() of its own); the split check files the judge's two slices, its file step begins
# (began()), and the card switches to new2 there and ends closed (its `closed` record names the slices), not blocked.
t_switchsplit() {
  local new out
  slices on "$SPLIT2" "[$(big 5)]"; export XDG_DATA_HOME=$T/$CASE/data; new=$XDG_DATA_HOME/conveyor/versions/new2/conveyor
  copy_engine "$new" --with-tests && echo 'newmark() { :; }' >> "$new/lib/card.sh" || fail "no copy of the engine to switch to"
  # A git repository of its own, as an install is (installed(), lib/install.sh): new2's filing of the slices reads the
  # engine's files from it (pluginissue(), lib/issueform.sh), and refuses to file with none.
  git -C "${new%/conveyor}" init -q && git -C "${new%/conveyor}" add -A && git -C "${new%/conveyor}" commit -qm new2 || fail "new2 is no git repository"
  adoptrec c-5 5 picked
  out=$(serveeng "$SRC" "OWN=1 RAN=old1; jq -n --argjson p \$\$ --arg d '$new' '{pid: \$p, commit: \"new2\", checkout: \$d}' > \"\$SAYS\" || exit 1
    cd \"\$R\" && card c-5 5; echo \"card exit \$?\"; declare -F newmark >/dev/null || echo 'none of the new code loaded'" 2>&1)
  grep -qxF "conveyor: card c-5: Conveyor took commit new2; the card goes on with the new code from its file step, and no passed step runs again" <<<"$out" \
    && grep -qx 'card exit 0' <<<"$out" && ! grep -qx 'none of the new code loaded' <<<"$out" \
    || fail "c-5 did not switch to new2 in its split step and go on: $out"
  [ "$(st 'select(.step == "split") | .result')" = split ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] && [ -z "$(st 'select(.step == "blocked")')" ] \
    || fail "c-5 did not file its slices and end unblocked after the switch: $(st '"\(.step) \(.result)"' | paste -sd,) $out"
  # card() returns 0 with or without its closing line, and this case calls it directly, so turnended() (lib/run.sh)
  # never looks for one: a split card that switched and left no `closed` record would be blocked in the real loop.
  [ "$(st 'select(.step == "closed") | "\(.result) \(.followups | tojson)"')" = 'ok [100101,100102]' ] \
    || fail "c-5 left no closed record naming its slices after the switch: $(st '"\(.step) \(.result)"' | paste -sd,) $out"
}

# Bug: the loop that a restart starts adopts a card that has landed and not pushed yet; the card's process ends while
# the last line of the card records is still being written (a long line reaches the file in more than one write),
# the whole read of the records fails, and the loop writes `blocked` ("its process ended without a result") for the
# landed card, which then stays in Needs you after its push goes out.
t_landedrestart() {
  local out l dead sha
  setup '[]'; mkdir -p "$ST" "$T/$CASE/cards"
  echo x > "$R/n.txt"; git -C "$R" add -A; git -C "$R" commit -qm next; sha=$(git -C "$R" rev-parse HEAD)
  adoptrec c1-14 14 picked; adoptrec c1-14 14 landed "{\"sha\":\"$sha\",\"product\":false}"
  # Another card's line, half written.
  l=$(jq -cn '{card:"c2-15",issue:15,step:"picked",time:(now | todate),tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""}'); printf '%s' "${l:0:40}" >> "$ST/cards.jsonl"
  # The landed card's process, adopted from the loop before the restart, has ended.
  sleep 0 & dead=$!; wait $dead # sleep: a stand-in for a card's process that has ended
  # Its exit file: only the loop's look at a card of its own that has ended takes it away, so a run that skipped the
  # adoption (and so had no adopted card to look at) leaves it, and the case fails.
  echo 0 > "$T/$CASE/cards/c1-14.exit"
  # One `run` given the adopted card (CONVEYOR_ADOPT, with the run lock on fd 8), with the push rule off: no line of
  # its own is written after the half-written one. Its first turn sees to the adopted card, and it ends.
  pushrule() { jq --argjson p "$1" '.rules.push = $p' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"; } # <true | false>
  pushrule false
  out=$(CONVEYOR_ADOPT="$dead c1-14 14 $(git -C "$SRC" rev-parse HEAD)" serveeng "$SRC" 'nojobs; run' 8>>"$ST/cards.jsonl.run" 2>&1) || fail "the run that adopted the landed card failed: $out"
  [ ! -e "$T/$CASE/cards/c1-14.exit" ] || fail "the run did not look at the adopted card: its exit file is still there: $out"
  ! grep -q '"step":"blocked"' "$ST/cards.jsonl" || fail "the loop blocked the adopted card that had landed: $out"
  # Once the line is whole, the landed card's push is the next loop's first push decision, as for any landing.
  printf '%s\n' "${l:40}" >> "$ST/cards.jsonl"; pushrule true
  out=$(serveeng "$SRC" 'pushstub; turn' 2>&1)
  [ -z "$out" ] && [ "$(cut -d' ' -f1,2 "$STUB/pushcalls")" = 'c1-14 14' ] && [ -z "$(st 'select(.step == "blocked")')" ] && loop check \
    || fail "the landed card's push was not made, or it was blocked: $(cat "$STUB/pushcalls") $out"
}
