#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh shots <mockup> <page>` (commands/shots.sh), a card's one browser step: pictures of its
# mockup and its page, one browser on the machine at a time, holding a test slot, under a time limit and a run limit.
# No case starts a browser (the owner's order of 2026-11-14): each stubs the browser step (shotsbrowse) and the
# browser's program (shotsbin), and the stub writes the pictures.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slots.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/ckpt.sh"

# shotsin [<slots>]: the command loaded in this case's shell, on a pool of the case's own of <slots> (1) slots
# (slotpool), its host file the case's, so its machine lock is too; worktrees wt1 and wt2 (git repositories), each with
# m.html and p.html. The browser's program is a stub path (shotsbin); each case stubs the browser step itself. CALLED is wt1.
shotsin() {
  local w
  slotpool "${1:-1}"; unset CONVEYOR_CARD
  # shellcheck disable=SC2034 # HERE is read by commands/shots.sh
  HERE=$SRC HOST=$XDG_CONFIG_HOME/conveyor/host.json CALLED=$T/$CASE/wt1
  for w in wt1 wt2; do
    git init -q "$T/$CASE/$w" && printf '<p>m</p>\n' > "$T/$CASE/$w/m.html" && printf '<p>p</p>\n' > "$T/$CASE/$w/p.html" || fail "the worktree $w"
  done
  . "$SRC/lib/portable.sh" && . "$SRC/lib/slots.sh" && . "$SRC/commands/shots.sh" || fail "commands/shots.sh did not load"
  shotsbin() { echo "$T/$CASE/browser"; }
  LOCK=${HOST%/*}/machine/shots.lock
}
# The four pictures a browser step writes to <out> (its second argument).
shotsdraw() { local w; for w in 1280 390; do echo png > "$2/mockup-$w.png" && echo png > "$2/page-$w.png" || return 1; done; }
# The worktree's real path, as git names it (the scratch folder may be under a link).
shotsreal() { (cd "$T/$CASE/$1" && pwd -P); }

# Bugs caught: the pictures are not beside the worktree or their paths are not printed; the browser runs without the
# machine's lock, so two cards' browsers crowd the machine; or without a test slot, so its CPU is on no core's count;
# or the lock or the slot stays held once the run ended.
t_shotscmdpaths() {
  local out rc w f want=''
  shotsin
  shotsbrowse() {
    { if flock -n "$LOCK" true; then echo "lock free"; else echo "lock held"; fi
      if flock -n "$T/$CASE/slots/1" true; then echo "slot free"; else echo "slot held"; fi; } > "$T/$CASE/held"
    shotsdraw "$@"
  }
  out=$(shots m.html p.html 2>&1); rc=$?
  w=$(shotsreal wt1)
  for f in mockup-1280 mockup-390 page-1280 page-390; do want+=$w.shots/$f.png$'\n'; done
  [ "$rc" = 0 ] && [ "$out" = "${want%$'\n'}" ] || fail "shots m.html p.html did not print the four paths beside $w (exit $rc): $out"
  for f in $out; do [ -s "$f" ] || fail "shots printed $f, which is not there"; done
  [ "$(cat "$T/$CASE/held" 2>/dev/null)" = $'lock held\nslot held' ] \
    || fail "the browser step ran without the machine's lock ($LOCK) and the pool's one slot held: $(cat "$T/$CASE/held" 2>&1)"
  flock -n "$LOCK" true && flock -n "$T/$CASE/slots/1" true || fail "the run ended and still holds the machine's lock or its test slot"
}

# Bugs caught (issue 2962): the page is pictured with the Board's Needs you dock open over it (no dock=closed added),
# a caller's dock=open is overwritten, or the added part breaks the caller's other parts or its #fragment.
t_shotscmddock() {
  local w a want got
  shotsin
  shotsbrowse() { printf '%s\n' "$5" > "$T/$CASE/page"; shotsdraw "$@"; }
  w=$(shotsreal wt1)
  for a in 'p.html|p.html?dock=closed' 'p.html?dock=open|p.html?dock=open' 'p.html?tab=rules&view=x#r|p.html?tab=rules&view=x&dock=closed#r' \
    'p.html#r|p.html?dock=closed#r' 'p.html?|p.html?dock=closed' 'p.html?dockx=1|p.html?dockx=1&dock=closed'; do
    rm -f "$w.shots.count" "$T/$CASE/page"; want=$T/$CASE/wt1/${a#*|}
    shots m.html "${a%%|*}" > "$T/$CASE/out" 2>&1 || fail "shots m.html ${a%%|*} failed: $(cat "$T/$CASE/out")"
    got=$(cat "$T/$CASE/page" 2>&1)
    [ "$got" = "$want" ] || fail "shots m.html ${a%%|*} gave the browser the page $got, not $want"
  done
}

# Bugs caught: a second card's run starts a browser while the first holds the lock, or waits with no limit, so a card
# blocks on another's browser; or a run that waits does not get the lock once the first ended (an immediate try in
# place of a wait), so the next card goes without pictures.
t_shotscmdwait() {
  local out rc p1 p3 one
  shotsin 2 # a slot for each run: only the lock keeps the second from its browser
  mkfifo "$T/$CASE/up" "$T/$CASE/go" || fail "the case's FIFOs"
  # The first run's step says it runs (up), then waits for the case (go); every step notes its worktree in runs.
  shotsbrowse() {
    echo "$CALLED" >> "$T/$CASE/runs"
    [ "$CALLED" != "$T/$CASE/wt1" ] || { echo up > "$T/$CASE/up"; read -r _ < "$T/$CASE/go"; }
    shotsdraw "$@"
  }
  ( shots m.html p.html > "$T/$CASE/first" 2>&1; echo $? > "$T/$CASE/first.rc" ) & p1=$!
  read -r _ < "$T/$CASE/up"
  out=$(CALLED=$T/$CASE/wt2 SHOTS_WAIT=1; shots m.html p.html 2>&1); rc=$?
  [ "$rc" = 3 ] && [ "$out" = "shots: another card holds the browser; no pictures taken" ] \
    || { echo go > "$T/$CASE/go"; wait "$p1"; fail "a second run while the first held the browser did not end 3 with its line (exit $rc): $out"; }
  [ ! -e "$T/$CASE/wt2.shots" ] || { echo go > "$T/$CASE/go"; wait "$p1"; fail "the second run, refused, left pictures: $(ls "$T/$CASE/wt2.shots")"; }
  # A third run waits for the lock while the first still holds it; the first ends only once the kernel lists the
  # third's flock as the lock's waiter (lockwaits), or the third has ended: a mark made before its flock call could let
  # the first end first, and an immediate try in place of the wait would then pass.
  ( CALLED=$T/$CASE/wt2 SHOTS_WAIT=60; shots m.html p.html > "$T/$CASE/third" 2>&1; echo $? > "$T/$CASE/third.rc" ) & p3=$!
  wait_until "lockwaits $p3 || [ -s '$T/$CASE/third.rc' ]" || { echo go > "$T/$CASE/go"; wait "$p1"; wait "$p3"; fail "the third run neither waited at the lock nor ended"; }
  one=$(cat "$T/$CASE/runs")
  echo go > "$T/$CASE/go"; wait "$p1"; wait "$p3"
  [ "$one" = "$T/$CASE/wt1" ] || fail "a run started a browser while the first held the lock: $one"
  [ "$(cat "$T/$CASE/first.rc")" = 0 ] && [ -s "$(shotsreal wt1).shots/page-390.png" ] || fail "the first run did not end with its pictures: $(cat "$T/$CASE/first")"
  [ "$(cat "$T/$CASE/third.rc")" = 0 ] && [ "$(cat "$T/$CASE/runs")" = "$T/$CASE/wt1"$'\n'"$T/$CASE/wt2" ] \
    || fail "a run that waited for the lock did not get the browser once the first ended (exit $(cat "$T/$CASE/third.rc")): $(cat "$T/$CASE/third")"
}

# Bug caught (the review of issue 2957): the Board's page (it loads app.js, which reads data.js) is pictured with no
# --data, so its pictures show "The Board could not read the rules" or the loading page, not the card's change, and use
# one of the card's runs. Such a run must end 2 before the browser and the run count; with --data it still runs, and a
# page that loads no app.js (a plain page, the guide) needs no --data.
t_shotscmdnodata() {
  local out rc w b
  shotsin
  shotsbrowse() { printf '%s\n' "$5|$6" >> "$T/$CASE/runs"; shotsdraw "$@"; }
  w=$(shotsreal wt1) b=$(cd "$SRC/../.claude/dashboard" && pwd -P) || fail "the Board's folder"
  # A snapshot with a panels object, as the Board's data.js has: the browser step refuses one with none (snapshot()).
  echo '{"panels": {}}' > "$T/$CASE/wt1/s.json" || fail "the snapshot"
  out=$(shots m.html "$b/index.html?tab=rules" 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = "shots: $b/index.html is the Board's page, which shows no data with no --data <snapshot.json>; no pictures taken" ] \
    || fail "shots m.html '$b/index.html?tab=rules' (no --data) did not end 2 with its line (exit $rc): $out"
  [ ! -e "$T/$CASE/runs" ] && [ ! -e "$w.shots.count" ] || fail "a Board page with no --data started the browser or used a run: $(cat "$T/$CASE/runs" "$w.shots.count" 2>&1)"
  out=$(shots m.html "$b/index.html?tab=rules" --data s.json 2>&1) && out=$(shots m.html "$b/guide.html" 2>&1) \
    || fail "shots on the Board page with --data, or on the guide with none, did not run: $out"
  [ "$(cat "$T/$CASE/runs")" = "$b/index.html?tab=rules&dock=closed|$T/$CASE/wt1/s.json"$'\n'"$b/guide.html?dock=closed|" ] \
    || fail "the browser did not get the Board page with its snapshot and the guide with none: $(cat "$T/$CASE/runs")"
}

# Bug caught: two runs of one card at once both read the same run count and both start a browser, so a card runs
# more than the most it may. The first run is held between its read of the count and its write (in its head call), the
# second is started then, and the first goes on only once the kernel lists the second's flock as the count lock's waiter
# (lockwaits), or the second has ended: a mark made before its flock call could let the first write the count first.
t_shotscmdrace() {
  local p1 p2 w
  shotsin 2 # a slot for each run: only the count keeps the second from its browser
  w=$(shotsreal wt1); echo 2 > "$w.shots.count" || fail "the run count"
  mkfifo "$T/$CASE/read" "$T/$CASE/go" || fail "the case's FIFOs"
  shotsbrowse() { echo run >> "$T/$CASE/runs"; shotsdraw "$@"; }
  head() { command head "$@"; local rc=$?; [ -z "${HOLD:-}" ] || [[ $* != *.shots.count ]] || { echo read > "$T/$CASE/read"; read -r _ < "$T/$CASE/go"; }; return $rc; }
  ( HOLD=1; shots m.html p.html > "$T/$CASE/a" 2>&1; echo $? > "$T/$CASE/a.rc" ) & p1=$!
  read -r _ < "$T/$CASE/read"
  ( shots m.html p.html > "$T/$CASE/b" 2>&1; echo $? > "$T/$CASE/b.rc" ) & p2=$!
  wait_until "lockwaits $p2 || [ -s '$T/$CASE/b.rc' ]" || { echo go > "$T/$CASE/go"; wait "$p1"; wait "$p2"; fail "the second run neither waited at the count lock nor ended"; }
  echo go > "$T/$CASE/go"; wait "$p1"; wait "$p2"
  [ "$(wc -l < "$T/$CASE/runs")" = 1 ] && [ "$(sort "$T/$CASE/a.rc" "$T/$CASE/b.rc" | tr '\n' ' ')" = "0 5 " ] && [ "$(cat "$w.shots.count")" = 3 ] \
    || fail "two runs at once on a count of 2 did not end one run and one refusal (runs $(wc -l < "$T/$CASE/runs"), count $(cat "$w.shots.count")): $(cat "$T/$CASE/a" "$T/$CASE/b")"
}

# Bugs caught: a run waits for a test slot with no end while it holds the machine's lock, so every other card's run
# waits on it; or it starts the browser with no slot.
t_shotscmdslot() {
  local out rc fd
  shotsin
  shotsbrowse() { echo run >> "$T/$CASE/runs"; shotsdraw "$@"; }
  mkdir -p "$T/$CASE/slots" && exec {fd}>>"$T/$CASE/slots/1" && flock -n "$fd" || fail "the case could not hold the pool's one slot"
  # shellcheck disable=SC2034 # SHOTS_WAIT is read by shots
  out=$(SHOTS_WAIT=1; shots m.html p.html 2>&1); rc=$?
  exec {fd}>&-
  [ "$rc" = 1 ] && [ "$out" = "shots: no test slot came free in 1 s; no pictures taken" ] \
    || fail "a run with every slot held did not end 1 with its line once its wait passed (exit $rc): $out"
  [ ! -e "$T/$CASE/runs" ] || fail "a run with no test slot started the browser"
  flock -n "$LOCK" true || fail "a run that got no slot still holds the machine's lock"
}

# Bugs caught: a browser past the time limit runs on; only the step's first process is ended and what it started
# (the browser's own processes) runs on; or the late run leaves pictures a card would read as its page's.
t_shotscmdlate() {
  local out rc c s
  shotsin
  # The child's output is not the case's pipe: the case's $(...) would wait for it to end on its own.
  shotsbrowse() { shotsdraw "$@"; sleep 60 > /dev/null 2>&1 & echo $! > "$T/$CASE/child"; wait; } # sleep: a browser process that runs past the limit, never waited out

  # shellcheck disable=SC2034 # SHOTS_LIMIT is read by shots
  out=$(SHOTS_LIMIT=1; shots m.html p.html 2>&1); rc=$?
  [ "$rc" = 4 ] && [ "$out" = "shots: the browser passed 1 s; no pictures taken" ] || fail "a step past the limit did not end 4 with its line (exit $rc): $out"
  c=$(cat "$T/$CASE/child") && s=$(ps -o stat= -p "$c")
  [ -z "$s" ] || [[ $s == *Z* ]] || { kill "$c"; fail "the step's child $c outlived the time limit: the step's process group was not ended"; }
  [ -z "$(find "$T/$CASE" -maxdepth 2 -path "*wt1.shots*" -name '*.png')" ] || fail "the late run left pictures: $(find "$T/$CASE" -path '*wt1.shots*')"
  flock -n "$LOCK" true || fail "the late run still holds the machine's lock"
}

# Bugs caught: a card runs the browser with no end; or a count that is not a number starts over from none.
t_shotscmdcount() {
  local out rc i w
  shotsin
  shotsbrowse() { echo run >> "$T/$CASE/runs"; shotsdraw "$@"; }
  for i in 1 2 3; do out=$(shots m.html p.html 2>&1) || fail "run $i of 3 failed: $out"; done
  out=$(shots m.html p.html 2>&1); rc=$?
  [ "$rc" = 5 ] && [ "$out" = "shots: this card has run shots 3 times, the most a card may; no pictures taken" ] \
    || fail "the fourth run for one card did not end 5 with its line (exit $rc): $out"
  [ "$(wc -l < "$T/$CASE/runs")" = 3 ] || fail "the fourth run started a browser"
  w=$(shotsreal wt1); echo 'two' > "$w.shots.count"
  out=$(shots m.html p.html 2>&1); rc=$?
  [ "$rc" = 5 ] && [ "$out" = "shots: $w.shots.count, line 1, is 'two', not a count of runs; no pictures taken" ] \
    || fail "a run count that is not a number was not refused with its line (exit $rc): $out"
}

# Bug caught (the follow-up of issue 2956): a card that used its runs in the build still refuses a run in its fix
# round, so the round cannot take the pictures its review asks for; or a review step resets the count, so the cap of
# one round no longer holds.
t_shotscmdround() {
  local out rc i
  ckpt after_build
  echo 3 > "$FXWT.shots.count" || fail "the card's run count"
  fx_in 'cd "$R" && began c7 7 review || exit 1'
  [ "$RC" = 0 ] && [ "$(cat "$FXWT.shots.count" 2>&1)" = 3 ] || fail "began review (exit $RC) did not keep the run count: $(cat "$T/$CASE/run.out" "$FXWT.shots.count" 2>&1)"
  fx_in 'cd "$R" && began c7 7 fix || exit 1'
  [ "$RC" = 0 ] || fail "began fix failed: $(cat "$T/$CASE/run.out")"
  shotsin; CALLED=$FXWT
  shotsbrowse() { shotsdraw "$@"; }
  # Bug caught: a fix start that leaves a count of 1 or 2 in place of none passes the first run but refuses the second or third.
  for i in 1 2 3; do
    rm -rf "$FXWT.shots"; out=$(shots "$T/$CASE/wt1/m.html" "$T/$CASE/wt1/p.html" 2>&1); rc=$?
    [ "$rc" = 0 ] && [ -s "$(cd "$FXWT" && pwd -P).shots/page-390.png" ] || fail "run $i of 3 of the card's fix round took no pictures (exit $rc): $out"
  done
  out=$(shots "$T/$CASE/wt1/m.html" "$T/$CASE/wt1/p.html" 2>&1); rc=$?
  [ "$rc" = 5 ] || fail "a fourth run in the fix round was not refused (exit $rc): $out"
}

# Bug caught: shotsbin takes an install that did not finish, or the older of two (by text, 7 after 12), so the
# browser is a broken or old one; or a host with none is not named.
t_shotscmdbin() {
  local b=$T/$CASE/browsers k got
  shotsin; unset -f shotsbin; . "$SRC/commands/shots.sh"
  for k in 7 12 20; do
    mkdir -p "$b/chromium-$k/chrome-linux64" "$b/chromium-$k/chrome-mac/Chromium.app/Contents/MacOS" || fail "the browsers folder"
    for got in "$b/chromium-$k/chrome-linux64/chrome" "$b/chromium-$k/chrome-mac/Chromium.app/Contents/MacOS/Chromium"; do printf '#!/bin/sh\n' > "$got" && chmod +x "$got"; done
    [ "$k" = 20 ] || : > "$b/chromium-$k/INSTALLATION_COMPLETE"
  done
  got=$(SHOTS_BROWSERS=$b shotsbin) && [[ $got == "$b/chromium-12/"* ]] || fail "shotsbin did not pick chromium-12, the newest install that finished: $got"
  mkdir -p "$T/$CASE/none"
  got=$(SHOTS_BROWSERS=$T/$CASE/none shotsnote)
  [[ $got == "note: no browser on this host, so conveyor.sh shots takes no pictures of a card's page;"* ]] || fail "shotsnote did not name a host with no browser: $got"
  [ -z "$(SHOTS_BROWSERS=$b shotsnote)" ] || fail "shotsnote named a missing browser on a host that has one"
}

# One run of the real command (conveyor.sh and its command table): a host with no browser ends 6 with its line. A
# process start, as only the command table is under test here. Bug caught: the command is not reachable by its name,
# or a host with no browser does not say so.
t_shotscmdnobrowser() {
  local out rc
  setup '[]'
  printf '<p>m</p>\n' > "$T/$CASE/m.html"; mkdir -p "$T/$CASE/none"
  out=$(cd "$R" && SHOTS_BROWSERS=$T/$CASE/none loop shots "$T/$CASE/m.html" "$T/$CASE/m.html" 2>&1); rc=$?
  [ "$rc" = 6 ] && [ "$out" = "shots: no browser on this host" ] || fail "conveyor.sh shots on a host with no browser did not end 6 with its line (exit $rc): $out"
}

# Bug caught: doctor names a host with no browser for shots as missing (a failure), or not at all.
t_shotscmddoctor() {
  local X out; doctordone
  mkdir -p "$T/$CASE/none"
  out=$(cd "$S" && SHOTS_BROWSERS=$T/$CASE/none bash "$X" doctor 2>&1) || fail "doctor failed on a host with no browser for shots: $out"
  grep -q "^note: no browser on this host, so conveyor.sh shots" <<<"$out" || fail "doctor did not note a host with no browser for shots: $out"
}

# Bug caught: the pictures, the run count and a killed run's files stay beside the worktree once the card ends.
t_shotscmdgone() {
  ckpt after_build
  mkdir -p "$FXWT.shots" "$FXWT.shots.new" && echo png > "$FXWT.shots/page-390.png" && echo 2 > "$FXWT.shots.count" || fail "the card's pictures"
  fx_in "tidy '$FXWT'"
  [ -z "$(compgen -G "$FXWT.shots*")" ] || fail "the card ended and left: $(compgen -G "$FXWT.shots*")"
}
