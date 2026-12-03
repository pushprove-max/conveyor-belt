#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the cards of issue 0 that `machine-restart --now` stops (restartnowput(), lib/machine.sh), or that
# another stop ends, are given back with their work kept by the next loop's look (revive(), lib/run.sh). (A card of an
# issue whose process is gone: revive.test.sh.)
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh"

# A card with no GitHub issue (a split slice, issue 0), in flight in its build with a change in its worktree, its
# process ended. The project's loop.json is the one turnrestart() writes while it hands the card on to new code: its
# pid the runner's own (a loop that lives), and no cards field.
# RN is the list of the cards --now stopped.
RSTNOWC=c20260101T000000-t-0
rstnowsetup() {
  local ended
  setup "[]"
  RN=$XDG_CONFIG_HOME/conveyor/machine/restart-now.json
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  jq -cn --arg c "$RSTNOWC" --argjson p "$ended" --arg s "$(date)" '{card:$c,issue:0,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""}
    | (. + {step:"picked",noIssue:"Split part of #7"}), (. + {step:"worktree",pid:$p,started:$s}), (. + {step:"start",of:"build"})' >> "$ST/cards.jsonl"
  wtchange $RSTNOWC
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" --arg c "$RSTNOWC" '{pid: $p, started: $t, running: 1}' > "$ST/loop.json"
}
# rstnowkept <what ran>: the card's change is kept as its patch.
rstnowkept() {
  [ "$(git apply --numstat "$ST/kept/$RSTNOWC/$RSTNOWC.patch" 2>/dev/null | cut -f3)" = a.txt ] \
    || fail "$1: the card's change was not kept as its patch: $(ls -R "$ST/kept" 2>&1) $(cat "$T/$CASE/run.out")"
}

# D1. Bug it catches: the cards that machine-restart --now stopped were blocked by the next loop as for a crash, and
# stayed blocked until someone ran `retry` on each. Here --now runs with the card in flight (its process alive, the
# service manager a stub), then the new loop's look (revive()) finds its process gone: the card is blocked with its
# change kept and given back at once (its lines moved to the retried file, as `retry <card>` moves them), and its entry
# leaves the list. Another project's entry, left by an earlier --now, stays. loop.json names no cards (rstnowsetup):
# --now that read the cards from it missed this card, and the look left it blocked.
t_restartnowback() {
  rstnowsetup
  mkdir -p "${RN%/*}" && echo '[{"repo":"other","card":"c-x"}]' > "$RN" || fail "the other project's entry"
  local k now
  CONVEYOR_MACHINE_ID=t.1 sleep 60 & k=$! # sleep: no wait; a stand-in for the card's process under the service (its mark), alive while --now reads, then killed by the service stop and reaped before the look
  jq -cn --arg c "$RSTNOWC" --argjson p "$k" --arg s "$(p_started "$k")" '{card:$c,issue:0,time:"2026-01-01T00:00:01Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",step:"worktree",pid:$p,started:$s}' >> "$ST/cards.jsonl"
  fx_in 'systemctl() { echo "systemctl $*" >> "$STUB/kicks"; kill "$k"; }; launchctl() { echo "launchctl $*" >> "$STUB/kicks"; kill "$k"; }
    machinerestart --now || exit 3
    cp "$RESTARTNOW" "$STUB/listed"'
  now="exit $RC: $(cat "$T/$CASE/run.out")"
  kill "$k" 2>/dev/null; wait "$k" # the stub's kill ended it already when it ran
  fx_in 'revive ""'
  [[ $now == "exit 0:"* ]] && [ "$RC" = 0 ] && [ -s "$STUB/kicks" ] || fail "machine-restart --now ($now), then the loop's look (exit $RC), failed or restarted nothing: $(cat "$STUB/kicks" "$T/$CASE/run.out" 2>&1)"
  [ "$(jq -cS 'sort_by(.card)' "$STUB/listed")" = "[{\"card\":\"c-x\",\"repo\":\"other\"},{\"card\":\"$RSTNOWC\",\"repo\":\"main\"}]" ] \
    || fail "--now did not add the card in flight to the list beside the other project's entry: $(cat "$STUB/listed" 2>&1)"
  [ "$(jq -r "select(.card == \"$RSTNOWC\" and .step == \"blocked\") | .reason" "$ST/retried.jsonl" 2>/dev/null)" = "its process was gone: the machine or the loop stopped" ] \
    && [ -z "$(st "select(.card == \"$RSTNOWC\")")" ] \
    || fail "the card --now stopped was not blocked and given back: $(st "select(.card == \"$RSTNOWC\") | .step" | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  grep -qF "card $RSTNOWC had an open record and its process was gone: machine-restart --now stopped it; it is blocked, its work kept, and it is given back" "$T/$CASE/run.out" \
    || fail "the look did not say the card was given back: $(cat "$T/$CASE/run.out")"
  rstnowkept "--now, then the look"
  [ "$(jq -c . "$RN" 2>&1)" = '[{"repo":"other","card":"c-x"}]' ] || fail "the list after the look is not the other project's entry alone: $(cat "$RN" 2>&1)"
}

# D2. Bug it catches (#2644): a card of issue 0 (a review follow-up, a split slice) whose process a stop of the machine
# or its service ended with no machine-restart --now (so no list) was left blocked, its work lost to the belt, while an
# issue's card was given back. The look blocks it with its change kept and gives it back by its card id, and does not
# say --now stopped it.
t_restartnowcrash() {
  rstnowsetup
  fx_in 'revive ""'
  [ "$RC" = 0 ] || fail "the loop's look failed (exit $RC): $(cat "$T/$CASE/run.out")"
  rstnowback "a stop with no --now, then the look"
  rstnowkept "a stop with no --now, then the look"
  grep -qF "card $RSTNOWC had an open record and its process was gone; it is blocked, its work kept, and it is given back" "$T/$CASE/run.out" \
    || fail "the look did not say the card was given back, or said --now stopped it: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a list that does not read (an object, not a list) read as one, so the cards it seems to name were
# said to be stopped by --now. The look names the file and gives the card back as one with no list (t_restartnowcrash),
# not naming --now; the file is left as it is.
t_restartnowunread() {
  rstnowsetup
  mkdir -p "${RN%/*}" && jq -cn --arg c "$RSTNOWC" '{repo: "main", card: $c}' > "$RN" || fail "the list"
  fx_in 'revive ""'
  [ "$(jq -r "select(.card == \"$RSTNOWC\") | .step" "$ST/retried.jsonl" 2>/dev/null | tail -n 1)" = blocked ] && [ -z "$(st "select(.card == \"$RSTNOWC\")")" ] \
    && grep -qF "card $RSTNOWC had an open record and its process was gone; it is blocked, its work kept, and it is given back" "$T/$CASE/run.out" \
    || fail "the card named by a list that does not read was not given back as one with no list: $(st "select(.card == \"$RSTNOWC\") | .step" | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  grep -qF "$RN does not read as a list of {repo, card}" "$T/$CASE/run.out" || fail "the list that does not read was not named: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c . "$RN")" = "{\"repo\":\"main\",\"card\":\"$RSTNOWC\"}" ] || fail "the list that does not read was changed: $(cat "$RN")"
}

# rstnowback <what ran>: the card was blocked and given back (its lines moved to the retried file, as `retry <card>`
# moves them), and the list, its one entry gone, was removed.
rstnowback() {
  [ "$(jq -r "select(.card == \"$RSTNOWC\") | .step" "$ST/retried.jsonl" 2>/dev/null | tail -n 1)" = blocked ] && [ -z "$(st "select(.card == \"$RSTNOWC\")")" ] \
    || fail "$1: the card --now stopped was not given back: $(st "select(.card == \"$RSTNOWC\") | .step" | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  [ ! -e "$RN" ] || fail "$1: the list was not removed once its card was given back: $(cat "$RN")"
}

# F1. Bug it catches: --now listed only the cards whose worktree line named a live process, so a card still starting
# (its picked line only) that wrote its worktree line after that read and before the service stopped was not listed,
# and the next look left it blocked. The service manager stub writes that line (its process already ended) as the
# card would in that gap; the card is listed, and the look gives it back.
t_restartnowstarting() {
  setup "[]"
  RN=$XDG_CONFIG_HOME/conveyor/machine/restart-now.json
  jq -cn --arg c "$RSTNOWC" '{card:$c,issue:0,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",step:"picked",noIssue:"Split part of #7"}' >> "$ST/cards.jsonl"
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" '{pid: $p, started: $t, running: 1}' > "$ST/loop.json"
  local ended; sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card process the restart ends
  fx_in 'systemctl() {
      jq -cn --arg c "$RSTNOWC" --argjson p "$ended" --arg s "$(date)" "{card:\$c,issue:0,time:\"2026-01-01T00:00:01Z\",tokens:{claude:0,codex:0},result:\"ok\",sha:\"\",reason:\"\",step:\"worktree\",pid:\$p,started:\$s}" >> "$ST/cards.jsonl"; }
    launchctl() { systemctl "$@"; }
    machinerestart --now || exit 3
    cp "$RESTARTNOW" "$STUB/listed"
    revive ""'
  [ "$RC" = 0 ] || fail "machine-restart --now, then the look, failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c . "$STUB/listed" 2>&1)" = "[{\"repo\":\"main\",\"card\":\"$RSTNOWC\"}]" ] \
    || fail "--now did not list the card that was still starting: $(cat "$STUB/listed" 2>&1)"
  rstnowback "--now while the card started, then the look"
}

# E1. Bugs it catches: a card whose pick began after --now read the records (its slot taken, room(), and no line yet)
# wrote its picked and worktree lines before the stop: no read before the stop named it, and the next look left it
# blocked. And the new service's look read the list before --now wrote it again after the stop. The service manager
# stub writes both lines (the card's process already ended), then starts the new loop's look while the restart still
# holds the machine's lock (its fd closed, as a service-started loop has none). A card whose process was gone before
# --now (a crash's) is not one the restart stopped: it is given back, not said to be stopped by --now (#2644).
t_restartnowpicked() {
  setup "[]"
  RN=$XDG_CONFIG_HOME/conveyor/machine/restart-now.json
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" '{pid: $p, started: $t, running: 1}' > "$ST/loop.json"
  local ended crashed=c20260101T000000-t-1; sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the processes ended
  # A review follow-up (its picked line's noIssue, as testaction.sh writes it), the kind of card #2644 left blocked.
  jq -cn --arg c "$crashed" --argjson p "$ended" --arg s "$(date)" '{card:$c,issue:0,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""}
    | (. + {step:"picked",noIssue:"Review follow-up of #7"}), (. + {step:"worktree",pid:$p,started:$s}), (. + {step:"start",of:"build"})' >> "$ST/cards.jsonl"
  # The stub returns, and --now writes the list again (restartnowafter()), only once the look has tried the machine's
  # lock for its read of the list (its first flock), or has read the list when it takes no lock: so the look always
  # tries its read first, and only that lock holds the read back until the list is written. Bug it catches: a look
  # that read the list with no lock missed the card picked during --now; look.lock only waits for the look to end.
  fx_in "$(declare -f ev_pipe ev_signal ev_wait); declare -gA EV_FD=()"'
    looktried() { [ -e "$STUB/tried" ] || { : > "$STUB/tried" && ev_signal looktried; }; } # once: the stub waits for one
    systemctl() {
      jq -cn --arg c "$RSTNOWC" --argjson p "$ended" --arg s "$(date)" "{card:\$c,issue:0,time:\"2026-01-01T00:00:01Z\",tokens:{claude:0,codex:0},result:\"ok\",sha:\"\",reason:\"\"}
        | (. + {step:\"picked\",noIssue:\"Split part of #7\"}), (. + {step:\"worktree\",pid:\$p,started:\$s})" >> "$ST/cards.jsonl"
      exec 7> "$STUB/look.lock" && flock 7 && { (
          flock() { looktried; command flock "$@"; }
          src=$(declare -f restartnowget) && eval "rnget0${src#restartnowget}" && restartnowget() { rnget0; local rc=$?; looktried; return "$rc"; }
          revive "" > "$STUB/look.out" 2>&1 ) 4>&- & } && exec 7>&- && ev_wait looktried; } # the look holds look.lock to its end
    launchctl() { systemctl "$@"; }
    machinerestart --now || exit 3
    flock "$STUB/look.lock" true'
  [ "$RC" = 0 ] || fail "machine-restart --now with the look started in it failed (exit $RC): $(cat "$T/$CASE/run.out" "$STUB/look.out" 2>&1)"
  rstnowback "a card picked during --now, then the new loop's look"
  [ -z "$(st "select(.card == \"$crashed\")")" ] \
    && grep -qF "card $crashed had an open record and its process was gone; it is blocked, its work kept, and it is given back" "$STUB/look.out" \
    || fail "the card a crash stopped before --now was not given back, or was said to be stopped by --now: $(st "select(.card == \"$crashed\") | .step" | tr '\n' ' ') $(cat "$STUB/look.out")"
}

# Bugs it catches: --now listed cards whose processes the service does not run (a `land-branch` from a terminal), so
# when such a process died the look said --now stopped its card, as a card the restart ended, not as a crash's
# (t_restartnowcrash). Card A's process lives at the read before the stop and dies during the stop (the stub kills
# it): the second read found it gone and listed it. Card B still starts at that read (no process named, so it is
# listed then), names a live process during the stop, outlives the restart and dies after: it stayed listed. Neither
# carries the machine's mark (CONVEYOR_MACHINE_ID). The list after --now names neither, beside another project's
# entry, and the look gives both back as a crash's, not naming --now.
t_restartnowsurvived() {
  rstnowsetup
  mkdir -p "${RN%/*}" && echo '[{"repo":"other","card":"c-x"}]' > "$RN" || fail "the other project's entry"
  local sa sb now c cb=c20260101T000000-t-2 # sa, sb: not a and b, which restartgo() makes local
  env -u CONVEYOR_MACHINE_ID sleep 60 & sa=$! # sleep: no wait; card A's land-branch process, killed in the stub's stop
  env -u CONVEYOR_MACHINE_ID sleep 60 & sb=$! # sleep: no wait; card B's land-branch process, alive through --now, killed after
  jq -cn --arg c "$RSTNOWC" --argjson p "$sa" --arg s "$(p_started "$sa")" '{card:$c,issue:0,time:"2026-01-01T00:00:01Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",step:"worktree",pid:$p,started:$s}' >> "$ST/cards.jsonl"
  jq -cn --arg c "$cb" '{card:$c,issue:0,time:"2026-01-01T00:00:01Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",step:"picked",noIssue:"Split part of #7"}' >> "$ST/cards.jsonl"
  fx_in 'systemctl() { kill "$sa"
      jq -cn --arg c "$cb" --argjson p "$sb" --arg s "$(p_started "$sb")" "{card:\$c,issue:0,time:\"2026-01-01T00:00:02Z\",tokens:{claude:0,codex:0},result:\"ok\",sha:\"\",reason:\"\",step:\"worktree\",pid:\$p,started:\$s}" >> "$ST/cards.jsonl"; }
    launchctl() { systemctl "$@"; }
    machinerestart --now || exit 3
    cp "$RESTARTNOW" "$STUB/listed"'
  now="exit $RC: $(cat "$T/$CASE/run.out")"
  kill "$sa" "$sb" 2>/dev/null; wait "$sa" "$sb" # the stub's kill ended A already
  [[ $now == "exit 0:"* ]] || fail "machine-restart --now failed ($now)"
  [ "$(jq -c . "$STUB/listed" 2>&1)" = '[{"repo":"other","card":"c-x"}]' ] \
    || fail "--now listed a card the service does not run (A died during the stop, B outlived it), or lost the other project's entry: $(cat "$STUB/listed" 2>&1)"
  fx_in 'revive ""'
  [ "$RC" = 0 ] || fail "the loop's look failed (exit $RC): $(cat "$T/$CASE/run.out")"
  for c in "$RSTNOWC" "$cb"; do
    [ "$(jq -r "select(.card == \"$c\") | .step" "$ST/retried.jsonl" 2>/dev/null | tail -n 1)" = blocked ] && [ -z "$(st "select(.card == \"$c\")")" ] \
      || fail "card $c, whose land-branch process died, was not given back: $(st "select(.card == \"$c\") | .step" | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
    grep -qF "card $c had an open record and its process was gone; it is blocked, its work kept, and it is given back" "$T/$CASE/run.out" \
      || fail "the look said --now stopped card $c, which the service does not run: $(cat "$T/$CASE/run.out")"
  done
}

# Bug it catches: a `land-branch` from a terminal that named its process only during the stop, and whose process
# died before the read after it, was listed, and the look said --now stopped it. Card A has its picked line alone at
# the read before the stop; card B has no line then. In the stop each card's process, a branch card's with no
# CONVEYOR_MACHINE_ID (a terminal's), writes its worktree line through the real writer, cardopen() (lib/card.sh), and
# dies at once after it (killed in deps(), its next step), with no closing line. The list after --now names neither,
# beside another project's entry, and the look gives both back as a crash's.
t_restartnowlatecrash() {
  setup "[]"
  RN=$XDG_CONFIG_HOME/conveyor/machine/restart-now.json
  mkdir -p "${RN%/*}" && echo '[{"repo":"other","card":"c-x"}]' > "$RN" || fail "the other project's entry"
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" '{pid: $p, started: $t, running: 1}' > "$ST/loop.json"
  git -C "$R" branch lb main || fail "the branch the cards land"
  local now c cb=c20260101T000000-t-2
  jq -cn --arg c "$RSTNOWC" '{card:$c,issue:0,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",step:"picked",branch:"lb"}' >> "$ST/cards.jsonl"
  fx_in 'cd "$R" || exit 3
    crashed() { # <card>: its process runs it (card(), as land-branch does) outside the service and dies after its worktree line
      ( unset CONVEYOR_MACHINE_ID; cp=$BASHPID
        deps() { kill -9 "$cp"; }
        card "$1" 0 lb "$(git rev-parse lb)"; exit 3 ) & wait $!
      [ $? = 137 ] || { echo "card $1 did not die in its deps step"; exit 3; }
    }
    systemctl() {
      crashed "$RSTNOWC"
      jq -cn --arg c "$cb" "{card:\$c,issue:0,time:\"2026-01-01T00:00:01Z\",tokens:{claude:0,codex:0},result:\"ok\",sha:\"\",reason:\"\",step:\"picked\",branch:\"lb\"}" >> "$ST/cards.jsonl"
      crashed "$cb"; }
    launchctl() { systemctl "$@"; }
    machinerestart --now || exit 3
    cp "$RESTARTNOW" "$STUB/listed"'
  now="exit $RC: $(cat "$T/$CASE/run.out")"
  [[ $now == "exit 0:"* ]] || fail "machine-restart --now failed ($now)"
  for c in "$RSTNOWC" "$cb"; do
    [ "$(st "select(.card == \"$c\") | .step" | tr '\n' ' ')" = "picked worktree " ] && [ "$(st "select(.card == \"$c\" and .step == \"worktree\") | .offService")" = true ] \
      || fail "card $c's worktree line, as cardopen() writes it, does not mark its process as outside the service, or the card did not end there: $(st "select(.card == \"$c\")")"
  done
  recok "$ST/cards.jsonl" "pidfields() for a worktree line" # bug: the record check refused the mark
  [ "$(jq -c . "$STUB/listed" 2>&1)" = '[{"repo":"other","card":"c-x"}]' ] \
    || fail "--now listed a land-branch card that named its process during the stop and died (A: picked before, B: no line before), or lost the other project's entry: $(cat "$STUB/listed" 2>&1)"
  fx_in 'revive ""'
  [ "$RC" = 0 ] || fail "the loop's look failed (exit $RC): $(cat "$T/$CASE/run.out")"
  for c in "$RSTNOWC" "$cb"; do
    grep -qF "card $c had an open record and its process was gone; it is blocked, its work kept, and it is given back" "$T/$CASE/run.out" \
      || fail "the look said --now stopped card $c, which the service does not run, or did not give it back: $(cat "$T/$CASE/run.out")"
  done
}

# F2. Bug it catches: a look that blocked a listed card (block(): its change kept, its worktree gone) and was stopped
# by a second --now before `retry` gave it back left it blocked: the next look skipped every blocked card and dropped
# its entry. Here the block is the real one; the next look gives the card back with its change kept.
t_restartnowblocked() {
  rstnowsetup
  mkdir -p "${RN%/*}" && jq -cn --arg c "$RSTNOWC" '[{repo: "main", card: $c}]' > "$RN" || fail "the list"
  fx_in 'block "$RSTNOWC" 0 "$CARDS/$RSTNOWC" "$GONE"'
  [ "$RC" = 0 ] && [ ! -d "$T/$CASE/cards/$RSTNOWC" ] || fail "the block before the stop failed (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'revive ""'
  [ "$RC" = 0 ] || fail "the look failed (exit $RC): $(cat "$T/$CASE/run.out")"
  rstnowback "a block, a stop before its retry, then the look"
  rstnowkept "a block, a stop before its retry, then the look"
}
