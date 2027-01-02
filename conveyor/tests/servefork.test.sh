#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the forks of `serve` (its jobs beside the cards, run() in lib/run.sh, and its cards) end with their
# work and do not spin on a core, and doctor and health name one that did. The card records' read of the needs job: t_recsbothbig (needsheals.test.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"

# Even a price cache hit used to grep both histories. A model must still age out on an idle belt.
t_priceidle() {
  setup '[]'
  printf '%s\n' '{"step":"build","time":"2026-01-01T00:00:00Z","model":"sample-12"}' > "$ST/retried.jsonl"
  fx_in 'export CONVEYOR_NOW=1769817600
    grep() { [ "$1" != -hF ] || echo scan >> "$STUB/scans"; command grep "$@"; }
    NOPRICE_CMD="echo check >> \"\$STUB/checks\"; jq .models > \"\$STUB/priced\" && echo []"
    noprice && noprice || exit 2
    grep -q sample-12 "$STUB/priced" || exit 3
    # A second session of the same model and expiry of the first used to rerun both price checks.
    before=$(p_filekey "$NOPRICE") || exit 5
    echo "{\"step\":\"build\",\"time\":\"2026-01-02T00:00:00Z\",\"model\":\"sample-12\"}" >> "$STATE"
    noprice || exit 6
    CONVEYOR_NOW=$((CONVEYOR_NOW + 1))
    noprice && noprice || exit 7
    [ "$(wc -l < "$STUB/checks")" -eq 2 ] && [ "$(p_filekey "$NOPRICE")" = "$before" ] || exit 8
    CONVEYOR_NOW=$((CONVEYOR_NOW + 86400))
    noprice && ! grep -q sample-12 "$STUB/priced" || exit 4
    echo "{\"step\":\"review\",\"time\":\"2026-01-03T00:00:00Z\",\"model\":\"sample-13\"}" >> "$STATE"
    noprice && grep -q sample-13 "$STUB/priced"'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/scans")" -eq 5 ] \
    || fail "unneeded price check or stale prices after expiry or append ($RC): $(cat "$STUB"/{scans,checks,priced} "$T/$CASE/run.out")"
}

# A fresh survey fork used to lose the last price key and run both checks again on unchanged inputs.
t_serveprices() {
  setup '[]'
  fx_in 'unset SECONDS
    serve=1 new= nopack= mtried=120 utried=120 stried=-1000 surveyor=
    survey() { echo "$SECONDS" >> "$STUB/surveys"; }
    for SECONDS in 0 60; do
      NOPRICE_CMD="echo $SECONDS >> \"\$STUB/prices\"; echo []"
      turnside
      wait "$surveyor" || exit 1
    done'
  [ "$RC" = 0 ] && [ "$(xargs < "$STUB/surveys")" = "0 60" ] && [ "$(xargs < "$STUB/prices")" = "0 0" ] \
    || fail "two surveys should check unchanged prices only once: $(cat "$STUB"/{surveys,prices} "$T/$CASE/run.out")"
}

# Bug it catches: the needs job, a fork of `serve` (askjob(), lib/run.sh), split the card records with bash pattern
# removal (recsboth(), lib/needsask.sh), whose time grows with the square of the records' size: on large records each
# such fork, with no child, spun on a core and never ended, and a loop restarted on new code started one more. Here
# `serve` is restarted as turnrestart() (lib/run.sh) restarts it: the loop's process, with card c-5's process its
# child and the run lock on fd 8, execs `conveyor.sh serve` with CONVEYOR_ADOPT naming that child. The new loop keeps
# c-5 while it runs, picks issue 7, whose card lands and ends, and pushes it; then c-5's process ends and the loop
# blocks it. All with 250 KB of card records of 1100 closed cards (the old split took minutes of a core on them).
# Then no fork of the loop that had no child at either end of a 10 s window may use more than 1 s of processor time.
t_serveforkcpu() {
  local lp cp kids hot
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"
  loop control rules push=on > /dev/null || fail "control rules push=on failed"
  # Closed now, so the loop's archive run (lib/archive.sh: finished over ARCHIVE_DAYS ago) leaves them in the records.
  jq -cn --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" 'range(1100) | {card: "c20260101T000000-main-\(. + 1000)", issue: (. + 1000),
    step: "closed", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ("closed by hand " * 12), repo: "main"}' \
    >> "$ST/cards.jsonl" || fail "the closed cards' lines were not written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'append "$(line c-5 5 picked ok)"'; [ "$RC" = 0 ] || fail "c-5's picked line was not written: $(cat "$T/$CASE/run.out")"
  # A real process, not the Zygote's (loop()), as the Zygote is not given fd 8, the run lock a restart keeps; the exec
  # keeps the pid, so c-5's process (the sleep) is the new loop's child, as a card in flight is after turnrestart().
  # Its pid is kept in c5.pid: found by name under the loop, it could be read with the loop's own turn timer, a sleep too.
  ( sleep 300 & echo "$!" > "$STUB/c5.pid" # sleep: c-5's card process, in flight until the case ends it below; no wait on it
    # loop: only a real `serve`, restarted with a card in flight, shows the forks it leaves while it waits for work
    CONVEYOR_ADOPT="$! c-5 5 x" CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards exec bash "$SRC/conveyor.sh" serve
  ) 8>> "$ST/cards.jsonl.run" > "$STUB/serve.out" 2>&1 & lp=$!
  wait_until "[ -n \"\$(st 'select(.issue == 7 and .step == \"pushed\")')\" ]" \
    || { pkill -P "$lp" 2>/dev/null; loopend "$lp"; fail "the loop did not land and push issue 7's card (blocks: $(st 'select(.issue == 7 and .step == "blocked") | .reason' | head -c 600)): $(tail -n 20 "$STUB/serve.out")"; }
  cp=$(cat "$STUB/c5.pid" 2>/dev/null)
  [ -n "$cp" ] && kill -0 "$cp" 2>/dev/null && [ -z "$(st 'select(.card == "c-5" and .step == "blocked")')" ] \
    || { pkill -P "$lp" 2>/dev/null; loopend "$lp"; fail "the restarted loop did not keep c-5 while its process ran (process: ${cp:-gone}): $(tail -n 20 "$STUB/serve.out")"; }
  kill "$cp"
  wait_until "[ -n \"\$(st 'select(.card == \"c-5\" and .step == \"blocked\")')\" ]" \
    || { pkill -P "$lp" 2>/dev/null; loopend "$lp"; fail "the restarted loop did not block c-5 once its process ended: $(tail -n 20 "$STUB/serve.out")"; }
  # The processes that have a child as the window opens; busy_table (lib/busy.sh) gives each process's own processor
  # use over the window (Linux: its clock ticks in /proc at both ends) and its parent at the end. A fork that starts
  # within the window has no first reading and is not counted: the forks the paths above left all started before it.
  kids=$(ps -A -o ppid= | tr -d ' ' | sort -u)
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/busy.sh" && busy_table 10 > "$T/$CASE/busy"'
  pkill -P "$lp" 2>/dev/null; loopend "$lp"
  [ "$RC" = 0 ] && [ -s "$T/$CASE/busy" ] || fail "busy_table gave no reading: $(cat "$T/$CASE/run.out")"
  # A fork of serve is a process under the loop whose command is the loop's own; more than 1 s in 10 s is over 10% of
  # a core. Only a fork with a child at both ends is left out: one that loses its child within the window is counted.
  hot=$(awk -F '\t' -v r="$lp" 'NR == FNR { k[$1] = 1; next }
    { pp[$1] = $2; u[$1] = $3; cmd[$1] = $5; n[$2]++ }
    END { for (p in pp) { q = p; while ((q in pp) && q != r && q + 0 > 1) q = pp[q]
        if (q != r || p == r || cmd[p] !~ /conveyor\.sh serve/ || ((p in k) && n[p])) continue
        if (u[p] != "-" && u[p] + 0 > 10) print p " used " u[p] "% of a core" } }' <(printf '%s\n' "$kids") "$T/$CASE/busy")
  [ -z "$hot" ] || fail "a fork of serve with no child used more than 1 s of processor time in 10 s: $hot; the loop's output: $(tail -n 20 "$STUB/serve.out")"
  grep -qF 'conveyor: card c-5 ended without a result' "$STUB/serve.out" || fail "the restarted loop did not say it blocked c-5: $(tail -n 20 "$STUB/serve.out")"
}

# Bug it catches: a fork of the loop that spins with no child went unseen, as neither doctor nor health named it
# (issue 3162: 8.5 of 16 cores lost). The loop is this shell (loop.json names it, its run lock held); ps lists under it
# a planted fork that spins (no child, 79 min of processor time), and forks that must not be named: one with a child,
# one at exactly 5 min, a process that is not a fork (another conveyor.sh command) and a fork of another loop. A
# grandchild fork over 5 min is named too, though it runs the old install's conveyor.sh with another bash: a restart on
# new code (turnrestart) leaves such forks. doctor itself runs, so its call of the check is tested too. The stub
# stands in for ps's whole list only: no real fork can use 5 min in a case.
t_spinforkline() {
  local fd want
  setup '[]'
  mkdir -p "$STUB/psbin" && jq -cn --argjson p "$$" --arg t "$(p_started "$$")" '{pid: $p, started: $t}' > "$ST/loop.json" \
    || fail "loop.json was not written"
  printf '%s\n' "$$ 1 1-02:00:00 00:00:10 bash /x/conveyor.sh serve" "900001 $$ 02:27:40 01:19:00 bash /x/conveyor.sh serve" \
    "900002 $$ 30:00 00:06:00 bash /x/conveyor.sh serve" "900003 900002 30:00 00:00:00 git fetch" \
    "900005 $$ 30:00 00:05:00 bash /x/conveyor.sh serve" "900006 $$ 30:00 01:00:00 bash /x/conveyor.sh health" \
    "900008 900002 10:00 00:10:00 /usr/bin/bash /old/install/conveyor/conveyor.sh serve" "900009 1 30:00 01:00:00 bash /x/conveyor.sh serve" > "$STUB/ps.list"
  # A ps of every process with its age (etime) gives the planted list; every other ps call (p_alive's) is the real one.
  printf '#!/usr/bin/env bash\ncase " $* " in *" -o etime= "*) cat %q ;; *) exec %q "$@" ;; esac\n' "$STUB/ps.list" "$(type -P ps)" > "$STUB/psbin/ps" \
    && chmod +x "$STUB/psbin/ps" || fail "the ps stub was not written"
  # Bug it catches too: doctor read the machine's own services (services(), under HOME), ran the machine's Board
  # virtualenv (BOARD_VENV, which paths.sh sets from HOME when the engine loads) and asked the machine's Board
  # (board_page()'s curl). The engine loads here with HOME and XDG_DATA_HOME a case folder, and a curl that logs its
  # call and answers as no Board.
  printf '#!/bin/sh\necho "$*" >> %q\nexit 7\n' "$STUB/curl.calls" > "$STUB/psbin/curl" && chmod +x "$STUB/psbin/curl" \
    && mkdir -p "$T/$CASE/home/Library/LaunchAgents" \
    && printf '<string>%s/missing/conveyor.sh</string>\n' "$T/$CASE" > "$T/$CASE/home/Library/LaunchAgents/conveyor.test.plist" \
    || fail "the curl stub or the case's HOME service was not made"
  exec {fd}>> "$ST/cards.jsonl.run" && flock -n "$fd" || fail "the run lock could not be taken"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  HOME=$T/$CASE/home XDG_DATA_HOME=$T/$CASE/home/.local/share fx_in '. "$HERE/lib/setup.sh" || exit 9; PATH=$STUB/psbin:$PATH
    { doctor 2>&1 || :; } > "$T/$CASE/doctor.out"; grep -F "the loop'"'"'s fork" "$T/$CASE/doctor.out"; whole && health | jq -c .spinningForks'
  exec {fd}>&-
  [ "$RC" = 0 ] || fail "doctor's line or health failed: $(cat "$T/$CASE/run.out")"
  grep -qF '/login' "$STUB/curl.calls" 2>/dev/null || fail "doctor's check of the Board did not go to the case's curl stub, so it asked the machine's own Board"
  grep -qF "the Board's virtualenv $T/$CASE/home/.local/share/conveyor/board-venv" "$T/$CASE/doctor.out" \
    || fail "doctor did not check the case's Board virtualenv, so it ran the machine's own: $(cat "$T/$CASE/doctor.out")"
  # Self-heals entry h8a6b6e5f13de: verify services() reads the case's HOME LaunchAgents, not the host's.
  grep -qF "the service $T/$CASE/home/Library/LaunchAgents/conveyor.test.plist starts" "$T/$CASE/doctor.out" \
    || fail "doctor did not read the case's HOME LaunchAgents, so it scanned the host's services: $(cat "$T/$CASE/doctor.out")"
  want="warning: the loop's fork 900001 has no child process and has used 79 min 0 s of processor time since it started 147 min 40 s ago; fix: stop it with kill 900001 (SIGTERM)
warning: the loop's fork 900008 has no child process and has used 10 min 0 s of processor time since it started 10 min 0 s ago; fix: stop it with kill 900008 (SIGTERM)
[{\"pid\":900001,\"ageSec\":8860,\"cpuSec\":4740},{\"pid\":900008,\"ageSec\":600,\"cpuSec\":600}]"
  [ "$(cat "$T/$CASE/run.out")" = "$want" ] || fail "doctor's lines and health's spinningForks are not the two spinning forks': $(cat "$T/$CASE/run.out")"
}
