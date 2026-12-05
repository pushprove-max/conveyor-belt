#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh machine-restart` (machinerestart(), lib/machine.sh), the restart of the machine's
# Conveyor once no project has a card running, and its marker, which holds every project's next card (room(),
# lib/pick.sh). t_restarthold calls turnsetup(), turnissues(), turnrun() and started(), from helpers/turnstarts.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/turnstarts.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh" # runsetup() and relwait(): the release fixture
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# <main> <running>: the project's loop.json as its loop writes it, its pid the runner's own (a process that lives).
says() { jq -cn --argjson p "$$" --arg t "$(p_started $$)" --argjson n "$2" '{pid: $p, started: $t, running: $n}' > "$1/conveyor/state/loop.json"; }
# <alpha's running> <beta's running>: two projects, alpha and beta, the host file's records, each with its loop.json.
mrsetup() {
  export XDG_CONFIG_HOME=$T/$CASE/config # the machine's folder is the case's own
  A=$T/$CASE/alpha B=$T/$CASE/beta MARK=$T/$CASE/config/conveyor/machine/restart.json
  mkdir -p "$A/conveyor/state" "$B/conveyor/state" "$XDG_CONFIG_HOME/conveyor"
  jq -n --arg a "$A" --arg b "$B" '{records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  says "$A" "$1"; says "$B" "$2"
}
# <commands>: run in alpha's checkout with the engine read as commands/machine.sh reads it, systemctl and launchctl
# logging each call to $T/$CASE/kicks and the marker as it stands then to $T/$CASE/during, then running the case's
# onkick() where it has one, and no wait between looks (each case's own sleep() stands for the wait).
mrrun() {
  ( cd "$A" && export CONVEYOR_MAIN=$A && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/machine.sh")" || exit 9
    kicked() { echo "$*" >> "$T/$CASE/kicks"; cp "$RESTARTF" "$T/$CASE/during" 2>/dev/null; ! declare -F onkick >/dev/null || onkick; }
    systemctl() { kicked systemctl "$@"; }
    launchctl() { kicked launchctl "$@"; }
    # shellcheck disable=SC2034 # MACHINE_RESTART_POLL is read by machinerestart(), from lib/machine.sh, read by the eval
    MACHINE_RESTART_POLL=0
    eval "$1" ) > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" != 9 ] || fail "the engine could not be loaded: $(cat "$T/$CASE/run.out")"
}
kick() { if [ "$(uname -s)" = Darwin ]; then echo "launchctl kickstart -k gui/$(id -u)/conveyor-machine"; else echo "systemctl --user restart conveyor-machine.service"; fi; }

# D1. Bug it catches: a restart of the service stopped every project's cards in flight (each was picked again from
# the start); and one that read only the first project restarted over the next one's cards. alpha has 2 cards
# running and beta none: at the first wait the marker stands and no restart was asked. Then alpha's loop says 0 and
# beta's 1: still no restart at the second wait. Once beta's says 0 too, the service is restarted once and the marker
# removed.
t_restartwaits() {
  mrsetup 2 0
  mrrun 'sleep() { [ ! -e "$T/$CASE/kicks" ] || cp "$T/$CASE/kicks" "$T/$CASE/early"
      if [ ! -e "$T/$CASE/looked" ]; then : > "$T/$CASE/looked"; cp "$RESTARTF" "$T/$CASE/marker"; says "$A" 0; says "$B" 1
      else : > "$T/$CASE/looked2"; says "$B" 0; fi; }
    machinerestart'
  [ "$RC" = 0 ] || fail "machine-restart with alpha at 2 cards, then 0, and beta at 0, then 1, then 0 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.pid | numbers' "$T/$CASE/marker" >/dev/null 2>&1 || fail "no marker stood while alpha had 2 cards running: $(cat "$T/$CASE/marker" 2>&1)"
  [ ! -e "$T/$CASE/early" ] && [ -e "$T/$CASE/looked2" ] || fail "the service was restarted while alpha had 2 cards, or then beta 1 card, running: $(cat "$T/$CASE/early" "$T/$CASE/run.out" 2>&1)"
  grep -qF 'alpha (2 cards running)' "$T/$CASE/run.out" && ! grep -q beta "$T/$CASE/run.out" || fail "the wait did not name alpha alone as the project with cards: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "with no card left the service was not restarted once ($(kick)): $(cat "$T/$CASE/kicks" 2>&1)"
  [ ! -e "$MARK" ] || fail "the marker was left after the restart: $(cat "$MARK")"
}
# Bug it catches: machine-restart counted only cards, so with no card running it restarted the service over a
# release run that the project's loop started (relfixes(), lib/fulltest.sh), and the restart stopped that run's
# suite with the loop. No project has a card; beta's release lock (in the cards folder its state folder keeps) is
# held as a release run holds it: at the first wait no restart was asked and beta is named. Once the lock is let go,
# the service is restarted once.
t_restartrelease() {
  mrsetup 0 0
  echo conveyor-cards-beta > "$B/conveyor/state/cards-folder" && mkdir -p "$T/$CASE/conveyor-cards-beta/release" || fail "beta's cards folder"
  mrrun 'exec 6>>"$T/$CASE/conveyor-cards-beta/release/lock"; flock -n 6 || exit 8
    sleep() { [ ! -e "$T/$CASE/kicks" ] || cp "$T/$CASE/kicks" "$T/$CASE/early"; : > "$T/$CASE/looked"; exec 6>&-; }
    machinerestart'
  [ "$RC" = 0 ] || fail "machine-restart with no card and beta's release lock held, then let go, failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ -e "$T/$CASE/looked" ] && [ ! -e "$T/$CASE/early" ] || fail "the service was restarted while beta's release run held its lock: $(cat "$T/$CASE/early" "$T/$CASE/run.out" 2>&1)"
  grep -qF 'beta (a release run is under way)' "$T/$CASE/run.out" && ! grep -q alpha "$T/$CASE/run.out" || fail "the wait did not name beta alone, for its release run: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "with the release run ended the service was not restarted once ($(kick)): $(cat "$T/$CASE/kicks" 2>&1)"
}
# No card runs, and beta's release record is a red run (not marked) in the cards folder its state folder keeps, its
# release lock free. markred(), run in mrrun, marks it restarted as beta's loop on an older pin does (relfixes(),
# lib/fulltest.sh), with no hold of the machine's lock and before release-run prep takes the release lock.
MRRED=''
mrred() {
  mrsetup 0 0
  MRRED=$T/$CASE/conveyor-cards-beta/release/run.json
  echo conveyor-cards-beta > "$B/conveyor/state/cards-folder" && mkdir -p "${MRRED%/*}" \
    && jq -cn '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-01T00:00:00Z", state: "failed", ended: "2026-11-01T01:00:00Z", restarted: null}' > "$MRRED" \
    || fail "beta's red release record"
}
MARKRED='markred() { jq -c ".restarted = \"2026-11-01T02:00:00Z\"" "$MRRED" > "$MRRED.new" && mv -f "$MRRED.new" "$MRRED"; }'
# Bug it catches: a loop on an older pin marks its red run restarted, and starts release-run prep, with no hold of the
# machine's lock, so it can mark after the go's last look; the restart then ended the loop before the run started, the
# mark stayed, and no loop starts a marked run again. The mark is made here as the service restarts (onkick), after
# every look of the real machinerestart(): the record must come out of the restart with its mark taken off.
t_restartmarklost() {
  mrred
  mrrun "$MARKRED"'
    onkick() { markred; }
    machinerestart'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "machine-restart with no card did not restart the service once (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  jq -e '.state == "failed" and .restarted == null' "$MRRED" > /dev/null || fail "beta's red run, marked restarted as the restart ended its loop on an older pin, kept the mark no loop starts again: $(cat "$MRRED" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: the mark taken off a run that its release-run prep had already taken up would let the next loop
# start that run a second time. Here the mark is made and the release lock taken once the restart lets the release
# locks go (relthaw()), before relrelost() looks (a run cannot take the lock during the restart, as
# t_restartrelrefused shows): the record keeps its mark. RELLOST_WAIT cut to 1 s: the lock is held past it.
t_restartmarkrun() {
  mrred
  mrrun "$MARKRED"'
    RELLOST_WAIT=1
    eval "heldgo() $(declare -f relthaw | tail -n +2)"
    relthaw() { heldgo; markred; exec 7>>"${MRRED%/*}/lock"; flock -n 7; }
    machinerestart'
  [ "$RC" = 0 ] || fail "machine-restart with no card failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.restarted == "2026-11-01T02:00:00Z"' "$MRRED" > /dev/null || fail "the mark of beta's red run was taken off while its release-run prep held the release lock: $(cat "$MRRED" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: a new loop's look whether a release run is under way (relunder(), lib/pick.sh) holds the release lock
# for a moment and starts no run; relrelost() took the lock with no wait, so a look that held it then kept the mark,
# and no loop started the run. Here that look, the real relunder() on beta's cards folder, runs once the restart lets
# the locks go (relthaw()); its flock holds beta's release lock until relrelost() asks for it, then lets it go: the
# mark must come off.
t_restartmarkprobe() {
  mrred
  mrrun "$MARKRED"'
    eval "heldgo() $(declare -f relthaw | tail -n +2)"
    relthaw() { heldgo; markred; : >> "${MRRED%/*}/lock" || return
      ( CARDS=${MRRED%/release/run.json}; flock() { command flock "$@" || return; : > "$T/$CASE/probe"; ev_signal held; ev_wait free; }; relunder ) & ev_wait held; }
    # The look lets go a moment after relrelost() asks: as it waits (-w), or once a try with no wait (-n) has failed.
    flock() { local r; [ -e "$T/$CASE/probe" ] || { command flock "$@"; return; }; rm -f "$T/$CASE/probe"
      if [ "$1" = -n ]; then command flock "$@"; r=$?; ev_signal free; return "$r"; fi; ev_signal free; command flock "$@"; }
    machinerestart'
  [ "$RC" = 0 ] || fail "machine-restart with no card failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.state == "failed" and .restarted == null' "$MRRED" > /dev/null || fail "beta's red run kept the mark no loop starts again, as a look at its release lock held it while relrelost() asked: $(cat "$MRRED" "$T/$CASE/run.out" 2>&1)"
}
# The release fixture (runsetup, helpers/releaseboard.sh) as beta, a project the host file's records name, and a red
# release-prep record in its cards folder, as beta's loop on an older pin starts that run again (relfixes(),
# lib/fulltest.sh). The restart runs in alpha (mrrun), the other record, whose own cards folder has no release folder:
# beta's release lock is reached only through the host file's records (relfreeze()), not through alpha's CARDS.
# beta's cards folder is the fixture's, kept by a name reccards() reads (its state's cards-folder, a link to it).
# relnow(), run in mrrun, is beta's real release-run prep 1.1.0, as a loop on an older pin starts it: in a process of
# its own, with no hold of the machine's lock; relnow [<suffix>] writes its output and exit code to during<suffix>.out
# and during<suffix>.rc. onkick() runs it once at the first call to the service manager that stops the old loop:
# kick(), or on macOS install-service's launchctl bootout. On macOS it runs it once more at launchctl bootstrap, to
# during-boot: the old loop may not have ended at the bootout, so the locks must still be held there.
RELNOW='relnow() { CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" release-run prep 1.1.0 > "$T/$CASE/during${1:-}.out" 2>&1; echo $? > "$T/$CASE/during${1:-}.rc"; }; onkick() { case $(tail -n 1 "$T/$CASE/kicks") in "$(kick)"|"launchctl bootout gui/"*"/conveyor-machine") [ -e "$T/$CASE/during.rc" ] || relnow;; "launchctl bootstrap gui/"*) [ -e "$T/$CASE/during-boot.rc" ] || relnow -boot;; esac; }'
relred() {
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo '{}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file could not be written"
  runsetup ''
  mkdir -p "${RUN%/*}" && jq -cn '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-01T00:00:00Z", state: "failed", ended: "2026-11-01T01:00:00Z", restarted: null}' > "$RUN" \
    || fail "the red release record"
  A=$T/$CASE/alpha
  mkdir -p "$A/conveyor/state" && git init -q "$A" && ln -s cards "$T/$CASE/conveyor-cards-beta" && echo conveyor-cards-beta > "$ST/cards-folder" \
    && jq -n --arg a "$A" --arg b "$R" '{records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "alpha, or beta's record and cards folder"
}
# relafter <restart>: release-run prep, started during the restart, was refused by the release lock and ran no suite;
# once the restart ended, release-run prep starts and its run's process runs the suite to a pass. The second half
# catches a restart's hold of the release locks that, by its name, took the place of the release hold release-run's
# process takes (relhold(), lib/push.sh): that process then exited before the suite.
relafter() {
  local out
  [ "$(cat "$T/$CASE/during.rc" 2>/dev/null)" = 2 ] && grep -qF 'release-prep or release is already running' "$T/$CASE/during.out" \
    || fail "$1: release-run prep, started as the service restarted, was not refused by the release lock (the restart ends its suite): exit $(cat "$T/$CASE/during.rc" 2>&1), $(cat "$T/$CASE/during.out" "$T/$CASE/run.out" 2>&1)"
  [ ! -e "$STUB/full-at" ] || fail "$1: the release suite started during the restart"
  out=$(loop release-run prep 1.1.0 2>&1) || fail "$1: release-run prep after the restart did not start the run: $out"
  # relwait: release-run starts the run in the background and returns; only its record shows when the run has ended.
  relwait "$1: the release run started after the restart did not end" '.ended != null and .ended != "2026-11-01T01:00:00Z"'
  jq -e '.state == "passed"' "$RUN" > /dev/null && [ -s "$STUB/full-at" ] \
    || fail "$1: release-run prep after the restart did not run its suite to a pass (its process stopped before the suite): $(cat "$RUN" "$T/$CASE/cards/release/run.log" 2>&1)"
}
# Bug it catches: after the go's last look, another project's loop on an older pin started release-run prep, its run
# took the release lock, and the restart ended its suite. Here machine-restart runs in alpha, and beta's real
# release-run prep starts as the service restarts, after every look of the real machinerestart(): it must be refused,
# and start and run its suite once the restart has ended. It fails if relfreeze() holds alpha's release lock alone.
t_restartrelrefused() {
  relred
  mrrun "$RELNOW"'
    machinerestart'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "machine-restart in alpha with no card did not restart the service once (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  relafter machine-restart
}
# Bug it catches: install-service's restart had the same gap: another project's loop on an older pin started
# release-run prep after the look, and the restart ended its suite. Here the real installservice() runs in alpha, on a
# pin newer than the machine's loop (the install and the service check faked), and beta's real release-run prep
# starts as the restart stops the old loop. It fails if installservice() restarts with no servicego(), or if
# relfreeze() holds alpha's release lock alone. svcrel <system>: the case, with uname -s saying <system> to the engine.
# svcrestarted <system>: whether kicked() logged installservice()'s whole restart of the loop: systemctl --user restart;
# on Darwin, launchctl bootout and a launchctl bootstrap after it (bug: a stop with no start passed as a restart).
svcrestarted() {
  local u; u=$(id -u)
  if [ "$1" = Darwin ]; then awk -v o="launchctl bootout gui/$u/conveyor-machine" -v b="launchctl bootstrap gui/$u " '$0 == o { s = 1 } s && index($0, b) == 1 { ok = 1 } END { exit !ok }' "$T/$CASE/kicks" 2>/dev/null
  else grep -qxF 'systemctl --user restart conveyor-machine.service' "$T/$CASE/kicks" 2>/dev/null; fi
}
svcrel() {
  relred
  local pin; pin=$(printf 'b%.0s' {1..40})
  export XDG_DATA_HOME=$T/$CASE/data # the installs, and the list of those in use, are the case's own
  mkdir -p "$A/.conveyor" "$XDG_DATA_HOME/conveyor/versions/$pin/conveyor" && : > "$XDG_DATA_HOME/conveyor/versions/$pin/conveyor/conveyor.sh" \
    && jq --arg c "$pin" '.plugin.commit = $c' "$R/.conveyor/project.json" > "$A/.conveyor/project.json" || fail "alpha's pack, or the pin's install"
  mrrun "$RELNOW"'
    uname() { echo '"$1"'; }
    [ "$(uname -s)" != Darwin ] || HOME=$T/$CASE/home # the per-project agents of before: looked for in the case folder, not the host
    installed() { :; }; machined() { :; }; hostadd() { :; }; servicecheck() { :; }; boardrenew() { :; }
    machinecommit() { printf "a%.0s" {1..40}; }; olderthan() { :; }
    installservice'
  [ "$RC" = 0 ] && svcrestarted "$1" \
    || fail "install-service in alpha ($1), on a pin newer than the machine's loop, failed (exit $RC; a release run beta started as the old loop stopped refuses it) or did not restart the old loop:$(cat "$T/$CASE/kicks" "$T/$CASE/during.out" "$T/$CASE/run.out" 2>&1)"
  # macOS: beta's release-run prep at launchctl bootstrap, after the bootout, must be refused too.
  [ "$1" != Darwin ] || { [ "$(cat "$T/$CASE/during-boot.rc" 2>/dev/null)" = 2 ] && grep -qF 'release-prep or release is already running' "$T/$CASE/during-boot.out"; } \
    || fail "install-service ($1): release-run prep, started at launchctl bootstrap after the bootout of the old loop, was not refused by the release lock (the old loop may still run then): exit $(cat "$T/$CASE/during-boot.rc" 2>&1), $(cat "$T/$CASE/kicks" "$T/$CASE/during-boot.out" 2>&1)"
  relafter "install-service ($1)"
}
t_servicegorelrefused() { svcrel "$(uname -s)"; }
# The same through installservice()'s macOS branch, on any host: it stops the old loop with launchctl bootout before
# its bootstrap. Bug it catches: a bootout before the release locks are held, the locks taken for the bootstrap alone.
t_servicegorelrefusedmac() { svcrel Darwin; }
# Bug it catches: on macOS install-service refused every time, naming a release run that did not exist: relfreeze()
# reached beta's release folder twice (CARDS, and the host file's record), missed the lock it already held by a test
# of /dev/fd/<n> against the file (false on macOS), and its second flock was refused by its own first hold. Here the
# real installservice() runs in beta itself with no release run under way; `[` answers each /dev/fd/<n> -ef test as
# macOS does, so the case fails on Linux too while the engine relies on that test.
t_servicegoreltwice() {
  relred
  local pin; pin=$(printf 'b%.0s' {1..40})
  export XDG_DATA_HOME=$T/$CASE/data # the installs, and the list of those in use, are the case's own
  mkdir -p "$XDG_DATA_HOME/conveyor/versions/$pin/conveyor" && : > "$XDG_DATA_HOME/conveyor/versions/$pin/conveyor/conveyor.sh" \
    && jq --arg c "$pin" '.plugin.commit = $c' "$R/.conveyor/project.json" > "$T/$CASE/pack.json" && mv "$T/$CASE/pack.json" "$R/.conveyor/project.json" \
    || fail "beta's pack, or the pin's install"
  A=$R # install-service runs in beta: its CARDS and its record name one release folder
  mrrun '
    # /dev/fd/<n> as on macOS, no link to the file: `[ <fd path> -ef <file> ]` is false, and with `!` in front true.
    [() { if [[ $# == 4 && $1 == /dev/fd/* && $2 == -ef ]]; then return 1; elif [[ $# == 5 && $1 == ! && $2 == /dev/fd/* && $3 == -ef ]]; then return 0; fi; builtin [ "$@"; }
    [ "$(uname -s)" != Darwin ] || HOME=$T/$CASE/home # the per-project agents of before: looked for in the case folder, not the host
    installed() { :; }; machined() { :; }; hostadd() { :; }; servicecheck() { :; }; boardrenew() { :; }
    machinecommit() { printf "a%.0s" {1..40}; }; olderthan() { :; }
    installservice'
  # The restart call itself: daemon-reload and enable --now also log a call, with no restart (bug: any call passed).
  [ "$RC" = 0 ] && ! grep -qF 'is under way' "$T/$CASE/run.out" && svcrestarted "$(uname -s)" \
    || fail "install-service in beta, whose release folder comes from CARDS and from its record, with no release run, refused or did not restart the service (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: install-service's restart (servicego()) had the same gap: an older pin's loop marked after its look
# for a release run, and the restart of the service left the mark. The mark is made by the restart that servicego()
# runs, through the machine's lock as installservice() calls it.
t_servicegomarklost() {
  mrred
  mrrun "$MARKRED"'
    mlocked servicego markred'
  [ "$RC" = 0 ] || fail "servicego with no release run under way failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.state == "failed" and .restarted == null' "$MRRED" > /dev/null || fail "beta's red run, marked restarted as install-service restarted the service, kept the mark no loop starts again: $(cat "$MRRED" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: --now waited for the cards like the plain command, or left the marker of a restart that waits,
# which then held every project's picks. With alpha's 2 cards running and a waiting restart's marker, --now restarts
# the service once at once and removes the marker. While it restarts, the marker is its own going one, so the
# waiting restart cannot restart the service a second time.
t_restartnow() {
  mrsetup 2 0
  mkdir -p "${MARK%/*}"; jq -cn --argjson p "$$" --arg t "$(p_started $$)" '{pid: $p, started: $t, since: "2026-11-01T00:00:00Z"}' > "$MARK"
  mrrun 'sleep() { echo slept >> "$T/$CASE/slept"; }; machinerestart --now'
  [ "$RC" = 0 ] && [ ! -e "$T/$CASE/slept" ] || fail "machine-restart --now with alpha's 2 cards running failed or waited (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e --argjson p "$$" '.go == true and .pid != $p' "$T/$CASE/during" >/dev/null 2>&1 || fail "while --now restarted, the marker was not its own going one: $(cat "$T/$CASE/during" 2>&1)"
  [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "--now did not restart the service once ($(kick)): $(cat "$T/$CASE/kicks" 2>&1)"
  [ ! -e "$MARK" ] || fail "the marker was left after --now: $(cat "$MARK")"
}
# D2 and D3. Bug it catches: a loop went on starting cards while the restart waited, so the restart never came (or
# stopped the new cards). With the marker of a machine-restart that lives, a turn with a free slot and #2 queued
# starts no card, and the reason the loop keeps for the hold (room.json) names the restart; after `machine-restart
# --cancel` the marker is gone and the next turn starts #2.
t_restarthold() {
  export XDG_CONFIG_HOME=$T/$CASE/config # the machine's folder is the case's own
  MARK=$XDG_CONFIG_HOME/conveyor/machine/restart.json
  mkdir -p "${MARK%/*}"; echo '{}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" '{pid: $p, started: $t, since: "2026-11-01T00:00:00Z"}' > "$MARK"
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')"
  turnrun
  grep -qx 'status 1' "$T/$CASE/run.out" && [ "$(started)" = "" ] \
    || fail "a turn with the restart's marker, a free slot and #2 queued started a card: started $(started); $(cat "$T/$CASE/run.out")"
  jq -e '.reason | test("machine-restart")' "$ST/room.json" >/dev/null 2>&1 || fail "the loop's reason for the hold does not name the restart: $(cat "$ST/room.json" 2>&1)"
  loop machine-restart --cancel > "$T/$CASE/cancel.out" 2>&1 && [ ! -e "$MARK" ] || fail "machine-restart --cancel did not remove the marker: $(cat "$T/$CASE/cancel.out")"
  turnrun
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 " ] || fail "the turn after --cancel did not start #2: started $(started); $(cat "$T/$CASE/run.out")"
}
# D4. Bug it catches: a card that never ended held every project's picks for good; and one that read only the first
# project missed the second one's cards. With a 1-minute limit and beta's card running on (alpha's none),
# machine-restart gives up: no restart, the marker removed, and beta named as the project with cards.
t_restartlimit() {
  mrsetup 0 1
  mrrun 'sleep() { SECONDS=$((SECONDS + 30)); }; CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ "$RC" = 1 ] || fail "machine-restart past its 1-minute limit with beta's card running did not fail (exit $RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/kicks" ] || fail "the service was restarted with beta's card running: $(cat "$T/$CASE/kicks")"
  [ ! -e "$MARK" ] || fail "the marker was left after machine-restart gave up: $(cat "$MARK")"
  grep -qF 'cards still run after 1 minute in beta (1 card running)' "$T/$CASE/run.out" && ! grep -q alpha "$T/$CASE/run.out" \
    || fail "the end does not name beta alone as the project with cards: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a loop that moves to another engine writes its record with no running count (sayself(),
# lib/run.sh), and a card that waits then is in no count, so the restart stopped it. alpha's loop lives with such a
# record: within a 1-minute limit, machine-restart restarts nothing and names alpha.
t_restartswitch() {
  mrsetup 0 0
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" '{pid: $p, started: $t, commit: null, checkout: null}' > "$A/conveyor/state/loop.json"
  mrrun 'sleep() { SECONDS=$((SECONDS + 30)); }; CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ "$RC" = 1 ] && [ ! -e "$T/$CASE/kicks" ] || fail "machine-restart restarted, or did not fail, while alpha's loop said no count (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  grep -qF "alpha (its loop's cards are not known" "$T/$CASE/run.out" || fail "the end does not name alpha, whose cards are not known: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a go that did not read the marker again under the lock (restartgo()) restarted the service after a
# --cancel that came after the last look at the cards and said the restart was stopped. Here --cancel runs through
# the real command as the go asks for the machine's lock: after the last look and after every read of the marker
# outside the lock, so a check of the marker there alone does not see it. It succeeds, and the waiting command
# restarts nothing and keeps no marker.
t_restartcancelgap() {
  mrsetup 0 0
  mrrun 'eval "$(declare -f mlocked | sed "1s/mlocked/reallocked/")"
    mlocked() { [ "$1" != restartgo ] || [ -e "$T/$CASE/cancel.rc" ] || { ( machinerestart --cancel ) > "$T/$CASE/cancel.out" 2>&1; echo $? > "$T/$CASE/cancel.rc"; }; reallocked "$@"; }
    machinerestart'
  [ "$(cat "$T/$CASE/cancel.rc" 2>/dev/null)" = 0 ] || fail "--cancel after the last look did not succeed: $(cat "$T/$CASE/cancel.out" 2>&1)"
  [ "$RC" = 1 ] && [ ! -e "$T/$CASE/kicks" ] || fail "the service was restarted after --cancel said it was stopped (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  [ ! -e "$MARK" ] || fail "a marker was left after the cancelled restart: $(cat "$MARK")"
}
# Bug it catches: a loop on a pin older than the marker reads no marker in its roomed(), so it took a slot after the
# last look at the cards found none, and the go, which read only the marker, restarted the service over that card.
# Here beta's loop runs roomed() with no marker read, through the real lock, right after that look: within a 1-minute
# limit, machine-restart restarts nothing and names beta's card.
t_restartoldpin() {
  mrsetup 0 0
  mrrun 'eval "$(declare -f restartbusy | sed "1s/restartbusy/realbusy/")"
    restartbusy() { local b; b=$(realbusy) || return 1
      [ -n "$b" ] || [ -e "$T/$CASE/took" ] || ( RUNNING=0 MSLOT=$MACH/slots/beta.json STATE=$B/conveyor/state/cards.jsonl; restarting() { return 1; }; mlocked roomed "{\"cap\":null,\"paused\":false}" > "$T/$CASE/took" )
      printf "%s" "$b"; }
    sleep() { SECONDS=$((SECONDS + 30)); }; CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ -e "$T/$CASE/took" ] && [ ! -s "$T/$CASE/took" ] || fail "beta's older roomed() took no slot after the last look: $(cat "$T/$CASE/took" "$T/$CASE/run.out" 2>&1)"
  [ "$RC" = 1 ] && [ ! -e "$T/$CASE/kicks" ] || fail "machine-restart restarted, or did not fail, over the card beta started after the last look (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  grep -qF "beta (1 card running)" "$T/$CASE/run.out" || fail "the end does not name beta's card: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the go counted only the slot files under the lock, so a card that beta's older loop started after
# the last look and that waits by its next turn (loop.json 1, written first, then the slot file 0 under the lock, as
# turncount() and slotturn() write them) was stopped by the restart. Here beta's loop takes a slot through the real
# roomed(), then its card waits (its .idle mark) and one real turn of beta's run() (the card adopted, as at a restart;
# the parts that write no count stubbed) writes both counts in the order run() calls turncount() and turnask(). The
# case writes neither count and orders neither write. After each of the two writes (turnsay(), slotturn()) the
# restart's count (restartbusy()) looks, as a go between them would, and must name beta's card: a turn that wrote the
# slot file's 0 before loop.json, or left the waiting card out of loop.json, fails there. Within a 1-minute limit,
# machine-restart restarts nothing and names beta's card.
t_restartoldidle() {
  mrsetup 0 0
  mrrun 'eval "$(declare -f restartbusy | sed "1s/restartbusy/realbusy/")"
    eval "$(declare -f turnsay | sed "1s/turnsay/realsay/")"; eval "$(declare -f slotturn | sed "1s/slotturn/realslot/")"
    turnsay() { realsay; printf "%s\n" "$(realbusy)" >> "$T/$CASE/looks"; }
    slotturn() { realslot "$@"; printf "%s\n" "$(realbusy)" >> "$T/$CASE/looks"; : > "$T/$CASE/slotted"; exit 0; } # the turn ends at its slot write
    capfree() { :; } # lib/cardland.sh, which machine.sh does not load: it lets held cards go, and no card is held here
    . "$SRC/lib/turns.sh" || exit 9 # turnmark(), which run() calls and machine.sh does not load
    # The parts of the turn of beta that write neither count: turnopen() as it reads the control record, the sweeps at
    # the start of run(), and the reads in turnask() before its slotturn(): apifresh() says an API error is fresh, so no
    # issue is asked for.
    turnopen() { now=running cap=5 ctl="{\"cap\":5}" mhold="" nopack="" nocli="" bhold="" guard="" why="" new="" dayspend="" pct=""; }; turnended() { :; }; turnside() { :; }; codesweep() { :; }; sayself() { :; }; speedretry() { :; }; jqran() { :; }
    fudepthcap() { :; }; healsparked() { :; }; healsrejudgeturn() { :; }; healsfixedturn() { :; }; healsexpire() { :; }; healssweep() { :; }; urgent() { :; }; apifresh() { :; }; nowclosed() { :; }
    bturn() { local RUNNING=0 MSLOT=$MACH/slots/beta.json STATE=$B/conveyor/state/cards.jsonl SAYS=$B/conveyor/state/loop.json CARDS=$T/$CASE/bcards; "$@"; }
    restartbusy() { local b; b=$(realbusy) || return 1
      [ -n "$b" ] || [ -e "$T/$CASE/took" ] || ( restarting() { return 1; }; bturn mlocked roomed "{\"cap\":null,\"paused\":false}" > "$T/$CASE/took" \
        && mkdir -p "$T/$CASE/bcards" && : > "$T/$CASE/bcards/c1-1.idle" && exec 8>>"$B/conveyor/state/cards.jsonl.run" \
        && CONVEYOR_ADOPT="$BASHPID c1-1 1 x" bturn run > "$T/$CASE/turn.out" 2>&1 ) # the real turn of beta, its card adopted as at a restart
      printf "%s" "$b"; }
    sleep() { SECONDS=$((SECONDS + 30)); }
    CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ -e "$T/$CASE/took" ] && [ ! -s "$T/$CASE/took" ] && [ -e "$T/$CASE/slotted" ] && jq -e '.running == 0' "$XDG_CONFIG_HOME/conveyor/machine/slots/beta.json" >/dev/null \
    && jq -e '.running == 1 and .waiting == 1' "$B/conveyor/state/loop.json" >/dev/null && [ "$(cat "$T/$CASE/looks")" = $'beta (1 card running)\nbeta (1 card running)' ] \
    || fail "beta's older loop did not take a slot and then count its card as waiting through its turn, or the restart's count after one of the turn's writes (looks) did not see beta's card: $(cat "$T/$CASE/took" "$XDG_CONFIG_HOME/conveyor/machine/slots/beta.json" "$B/conveyor/state/loop.json" "$T/$CASE/looks" "$T/$CASE/turn.out" "$T/$CASE/run.out" 2>&1)"
  [ "$RC" = 1 ] && [ ! -e "$T/$CASE/kicks" ] || fail "machine-restart restarted, or did not fail, over the waiting card beta started after the last look (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  grep -qF "beta (1 card running)" "$T/$CASE/run.out" || fail "the end does not name beta's waiting card: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the count read only the slot files that the host file's records name, so after beta's record was
# renamed (to gamma, on beta's main) or removed, and before machineloop() stopped beta's old loop, a card that loop
# took a slot for was not seen and the restart stopped it. Here the records are alpha and gamma, both loops at 0,
# and the machine's slot folder holds: beta, its loop alive with 1 card; delta, its loop alive at 0 and its run
# not a state folder's (no loop.json to read: its cards are not known); eps, its loop gone and its run lock held;
# old, its loop gone and its run lock gamma's own, held by gamma's loop (read by gamma's look); zeta, its loop gone
# and no lock held; bad, not JSON; .hid, a hidden file (a name that starts with a dot), its loop alive with 1 card;
# gamma, the slot of an older loop of another checkout, alive at 0 with 1 waiting card in its own loop.json, whose
# name the new gamma record took (the look read only the new one's). Also caught: an idle `serve` started by hand
# after its record was removed (idle: alive at 0, its loop.json at 0) held the restart as "cards not known"; lost
# (no loop.json) and stale (a loop.json of a loop that ended) are still not known. machine-restart restarts
# nothing and names beta, delta, eps, .hid, the old gamma, lost and stale alone.
t_restartorphans() {
  mrsetup 0 0
  jq -n --arg a "$A" --arg b "$B" '{records: [{repo: "alpha", main: $a}, {repo: "gamma", main: $b}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  local sl=$XDG_CONFIG_HOME/conveyor/machine/slots live dead; mkdir -p "$sl" "$T/$CASE/eps"
  live=$(p_started $$); sh -c 'exit 0' & dead=$!; wait "$dead"
  slot() { jq -cn --argjson p "$2" --arg t "$3" --argjson r "$4" --arg u "$5" '{pid: $p, started: $t, running: $r, wants: false, last: 1, run: $u}' > "$sl/$1.json"; }
  slot beta $$ "$live" 1 "$B/conveyor/state/cards.jsonl.run"
  slot delta $$ "$live" 0 "$T/$CASE/delta.run"
  slot eps "$dead" gone 2 "$T/$CASE/eps/cards.jsonl.run"
  slot old "$dead" gone 3 "$B/conveyor/state/cards.jsonl.run"
  slot zeta "$dead" gone 4 "$T/$CASE/zeta.run"; : > "$T/$CASE/zeta.run"
  slot .hid $$ "$live" 1 "$T/$CASE/hid.run"
  slot gamma $$ "$live" 0 "$T/$CASE/oldgamma/cards.jsonl.run"
  slot idle $$ "$live" 0 "$T/$CASE/idle/cards.jsonl.run"
  slot lost $$ "$live" 0 "$T/$CASE/lost/cards.jsonl.run"
  slot stale $$ "$live" 0 "$T/$CASE/stale/cards.jsonl.run"
  mkdir -p "$T/$CASE/oldgamma" "$T/$CASE/idle" "$T/$CASE/stale" # each loop.json as turncount() writes it
  jq -cn --argjson p "$$" --arg t "$live" '{pid: $p, started: $t, running: 1}' > "$T/$CASE/oldgamma/loop.json"
  jq -cn --argjson p "$$" --arg t "$live" '{pid: $p, started: $t, running: 0}' > "$T/$CASE/idle/loop.json"
  jq -cn --argjson p "$dead" '{pid: $p, started: "gone", running: 0}' > "$T/$CASE/stale/loop.json"
  echo 'not json' > "$sl/bad.json"
  mrrun 'exec 6>>"$T/$CASE/eps/cards.jsonl.run" 7>>"$B/conveyor/state/cards.jsonl.run"; flock -n 6 && flock -n 7 || exit 8
    sleep() { SECONDS=$((SECONDS + 30)); }; CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ "$RC" = 1 ] && [ ! -e "$T/$CASE/kicks" ] || fail "machine-restart with slot files of no record (beta 1 card, delta alive, eps run lock held) restarted or did not fail (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  grep -qF 'beta (1 card running, of a loop that no record' "$T/$CASE/run.out" || fail "the end does not name beta's card of its renamed record: $(cat "$T/$CASE/run.out")"
  grep -qF 'delta (a loop that no record of the host file names: its cards are not known)' "$T/$CASE/run.out" || fail "the end does not name delta's live loop: $(cat "$T/$CASE/run.out")"
  grep -qF 'eps (cards of a loop that ended, of no record' "$T/$CASE/run.out" || fail "the end does not name eps's cards, its run lock held: $(cat "$T/$CASE/run.out")"
  grep -qF '.hid (1 card running, of a loop that no record' "$T/$CASE/run.out" || fail "the end does not name .hid's card, its slot file hidden: $(cat "$T/$CASE/run.out")"
  grep -qF 'gamma (1 card running, of a loop that no record' "$T/$CASE/run.out" || fail "the end does not name the old gamma's waiting card, its name given to a new record: $(cat "$T/$CASE/run.out")"
  grep -qF 'lost (a loop that no record of the host file names: its cards are not known)' "$T/$CASE/run.out" || fail "the end does not name lost's live loop, its loop.json missing: $(cat "$T/$CASE/run.out")"
  grep -qF 'stale (a loop that no record of the host file names: its cards are not known)' "$T/$CASE/run.out" || fail "the end does not name stale's live loop, its loop.json another loop's: $(cat "$T/$CASE/run.out")"
  ! grep -qE '(^|[ ,:])(old|zeta|bad|alpha|idle) \(' "$T/$CASE/run.out" || fail "the end names a project with no card running (old's lock is gamma's, zeta's is free, bad is not JSON, idle's loop.json says 0): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a slot file of no record whose loop lives at 0 held the restart as "cards not known", so an idle
# `serve` started by hand after beta's record was removed, which the restart does not stop, made it time out. Here
# beta's slot and loop.json both say 0 for that live loop: machine-restart restarts the service once.
t_restartidleserve() {
  mrsetup 0 0
  jq -n --arg a "$A" '{records: [{repo: "alpha", main: $a}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  mkdir -p "$XDG_CONFIG_HOME/conveyor/machine/slots"
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" --arg u "$B/conveyor/state/cards.jsonl.run" \
    '{pid: $p, started: $t, running: 0, wants: false, last: 1, run: $u}' > "$XDG_CONFIG_HOME/conveyor/machine/slots/beta.json"
  mrrun 'sleep() { SECONDS=$((SECONDS + 30)); }; CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "machine-restart with only beta's idle loop of no record left did not restart the service once (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: a `serve` started by hand for beta from a checkout of another folder name, beta's record removed
# while a card ran, restarted on new code under the same pid (turnrestart(), lib/run.sh) and wrote its slot under the
# folder's name; its old beta.json, which nothing writes again, kept 1 card for that live pid, so every
# machine-restart timed out. Its state folder can change with the name too (a host file with a stateDir and no main
# gives the first record's checkout that folder, lib/paths.sh), and with it the run lock; the loop then holds only the
# new lock (run(), lib/run.sh), and a card it started before still holds the old one. Here the live loop writes
# beta-co.json (0, newer, its run lock held as the loop holds it, its loop.json at 0), and beta.json (1, older) is:
# 1. of the same run lock by another path (a stateDir of `<checkout>/conveyor/state/.`, then removed): machine-restart
#    restarts the service once (the older file is the newer one's);
# 2. of beta's state folder, its lock held as the old card holds it: machine-restart restarts nothing, names beta;
# 3. the same once that lock is free (the card ended): machine-restart restarts the service once.
t_restartrenamedserve() {
  mrsetup 0 0
  jq -n --arg a "$A" '{records: [{repo: "alpha", main: $a}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  local sl=$XDG_CONFIG_HOME/conveyor/machine/slots co=$T/$CASE/co; mkdir -p "$sl" "$co/conveyor/state"; says "$co" 0
  slot() { jq -cn --argjson p "$$" --arg t "$(p_started $$)" --argjson r "$2" --arg u "$3/conveyor/state/cards.jsonl.run" '{pid: $p, started: $t, running: $r, wants: false, last: 1, run: $u}' > "$sl/$1.json"; }
  slot beta-co 0 "$co"; slot beta 1 "$co/."; touch -t 202601010000 "$sl/beta.json"
  mrrun 'exec 6>>"$T/$CASE/co/conveyor/state/cards.jsonl.run"; flock -n 6 || exit 8
    sleep() { SECONDS=$((SECONDS + 30)); }; CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "machine-restart with beta.json (older, 1 card) and beta-co.json (newer, 0) of one live loop and one held run lock did not restart the service once (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  rm -f "$T/$CASE/kicks"; slot beta 1 "$B"; touch -t 202601010000 "$sl/beta.json"
  mrrun 'exec 6>>"$T/$CASE/co/conveyor/state/cards.jsonl.run" 7>>"$B/conveyor/state/cards.jsonl.run"; flock -n 6 && flock -n 7 || exit 8
    sleep() { SECONDS=$((SECONDS + 30)); }; CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ "$RC" = 1 ] && [ ! -e "$T/$CASE/kicks" ] && grep -qF 'beta (1 card running' "$T/$CASE/run.out" || fail "machine-restart with beta.json (older, 1 card, its run lock in beta's state folder held) and beta-co.json (newer, 0) of one live loop restarted or did not name beta's card (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  mrrun 'exec 6>>"$T/$CASE/co/conveyor/state/cards.jsonl.run"; flock -n 6 || exit 8
    sleep() { SECONDS=$((SECONDS + 30)); }; CONVEYOR_RESTART_LIMIT=1 machinerestart'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "machine-restart with beta.json (older, 1 card, its run lock in beta's state folder free) and beta-co.json (newer, 0) of one live loop did not restart the service once (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: the go let the machine's lock open before the service was restarted, so a loop on an older pin,
# which reads no marker, took a slot after the go's last count and the restart stopped that new card. Here beta's
# older roomed() asks through the real lock while the service restarts (onkick), its wait for the lock cut to 1 s:
# it gets no slot, and the restart goes on.
t_restartgolock() {
  mrsetup 0 0
  mrrun 'flock() { [ "$1" != -w ] || set -- -w 1 "${@:3}"; command flock "$@"; }
    onkick() { ( RUNNING=0 MSLOT=$MACH/slots/beta.json STATE=$B/conveyor/state/cards.jsonl; restarting() { return 1; }; mlocked roomed "{\"cap\":null,\"paused\":false}" ); echo $? > "$T/$CASE/took.rc"; }
    machinerestart'
  [ "$(cat "$T/$CASE/took.rc" 2>/dev/null)" = 1 ] && ! jq -e '.running > 0' "$XDG_CONFIG_HOME/conveyor/machine/slots/beta.json" >/dev/null 2>&1 \
    || fail "beta's older roomed() took a slot while the service restarted (exit $(cat "$T/$CASE/took.rc" 2>&1)): $(cat "$XDG_CONFIG_HOME/conveyor/machine/slots/beta.json" "$T/$CASE/run.out" 2>&1)"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] && [ ! -e "$MARK" ] \
    || fail "machine-restart with no card did not restart the service once and remove the marker (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: a --cancel while the service was being restarted said the restart was stopped. Here --cancel runs
# through the real command while the restart runs, so it waits for the machine's lock, which the go holds until the
# marker is removed (fd 4, the go's hold of it, is closed in the cancel): it fails and says nothing is stopped; the
# restart was asked once and its marker is removed.
t_restartcancellate() {
  mrsetup 0 0
  # The cancel is a child of the lock's subshell, so its status comes back through a FIFO, read once it ends; its
  # stdout is not the go's $(...), which would wait for it.
  mkfifo "$T/$CASE/cancel.fifo"
  mrrun 'onkick() { { ( machinerestart --cancel ) > "$T/$CASE/cancel.out" 2>&1; echo $? > "$T/$CASE/cancel.fifo"; } 4>&- >/dev/null 2>&1 & }
    machinerestart; rc=$?; cat "$T/$CASE/cancel.fifo" > "$T/$CASE/cancel.rc"; exit $rc'
  [ "$(cat "$T/$CASE/cancel.rc" 2>/dev/null)" = 1 ] && grep -qF 'nothing is stopped' "$T/$CASE/cancel.out" && ! grep -qF 'is not restarted' "$T/$CASE/cancel.out" \
    || fail "--cancel while the service restarted did not refuse: exit $(cat "$T/$CASE/cancel.rc" 2>&1): $(cat "$T/$CASE/cancel.out" 2>&1)"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/kicks" 2>/dev/null)" = "$(kick)" ] || fail "the restart was not asked once (exit $RC): $(cat "$T/$CASE/kicks" "$T/$CASE/run.out" 2>&1)"
  [ ! -e "$MARK" ] || fail "the marker was left after the restart: $(cat "$MARK")"
}
# Bug it catches: when the service ran an installed commit, the Foreman's procedure sent it straight to
# install-service, which restarts an older service at once and stops the cards in flight. The procedure is an
# instruction to a Claude session, so no behaviour of it can run here: the case reads the installed-commit path of
# "An engine change that landed" and asks, in this order, for the look at a pause the owner set (kept: no pause or
# resume of its own), the pause (no project starts a card), the wait of machine-restart (no card runs), the move to
# the new commit with `take wait` (install-service reads the commit the project already took, so without the move the
# service stays on the old one; a plain take ends with success while the restarted loop's own take holds the lock)
# or, for a pin, `install <commit>` first (install-service refuses a pin that is not installed), install-service, and
# the resume; and, at the wait's limit, after a cancel of the wait or after a failed move, for the resume with no
# install-service.
t_restartinstalled() {
  local s k p w t n i r
  s=$(sed -n '/^## An engine change that landed$/,/^## /p' "$SRC/foreman/procedures.md" | sed -n 's/.*When the service runs an installed commit//p')
  [ -n "$s" ] || fail "procedures.md has no installed-commit path under \"An engine change that landed\""
  k=${s%%\`mode\` in the host file; when it is \`\"pause\"\` already*} p=${s%%Run \`conveyor.sh machine pause*} w=${s%%conveyor.sh machine-restart\`, which waits*}
  t=${s%%move the project to the new commit with \`conveyor.sh take wait\`*} n=${s%%run \`conveyor.sh install <commit>\` for the new commit and then set the pack\'s \`plugin\` to it*}
  i=${s%%run \`conveyor.sh install-service*} r=${s%%and run \`conveyor.sh machine resume*}
  [ "$k" != "$s" ] && [ "$p" != "$s" ] && [ "$w" != "$s" ] && [ "$t" != "$s" ] && [ "$n" != "$s" ] && [ "$i" != "$s" ] && [ "$r" != "$s" ] \
    && [ ${#k} -lt ${#p} ] && [ ${#p} -lt ${#w} ] && [ ${#w} -lt ${#t} ] && [ ${#t} -lt ${#n} ] && [ ${#n} -lt ${#i} ] && [ ${#i} -lt ${#r} ] \
    || fail "the installed-commit path of procedures.md does not keep an owner's pause, pause, wait with machine-restart, take wait or install the new commit, run install-service, then resume, in that order: $s"
  [[ $s == *"If \`take wait\` or \`install\` fails, run \`conveyor.sh machine resume\` and do not run \`install-service\`"* ]] \
    || fail "the installed-commit path of procedures.md runs install-service after a failed move to the new commit: $s"
  [[ $s == *"run neither \`conveyor.sh machine pause\` nor \`conveyor.sh machine resume\` below, and the machine stays paused"* ]] \
    || fail "the installed-commit path of procedures.md does not keep a pause the owner set: $s"
  [[ $s == *"after its limit or \`machine-restart --cancel\` stopped the wait, run \`conveyor.sh machine resume\` and do not run \`install-service\`"* ]] \
    || fail "the installed-commit path of procedures.md does not resume without install-service at the limit or after a cancel: $s"
}
# Bug it catches: "An engine change that landed" opened with "run `conveyor.sh machine-restart`" and never said when,
# so a Foreman ran it after every landing and held every new card on the machine, though each loop of a service that
# runs from a checkout already restarts itself on the new code (turnrestart(), lib/run.sh). The procedure is an
# instruction to a Claude session, so no behaviour of it can run here: the case reads the section as
# `foreman.sh procedures` prints it, asks that its first sentence says the loops restart themselves, that a landing on
# a checkout-run service takes no step, that the loop's log line it names is the one run.sh writes, and that the
# installed-commit steps still follow.
t_restartcheckout() {
  local p s first rest
  p=$(bash "$SRC/foreman/foreman.sh" procedures) || fail "foreman.sh procedures failed: $p"
  s=$(sed -n '/^## An engine change that landed$/,/^## /{/^## /d;p}' <<<"$p")
  first=${s%%. *}
  [[ $first == "Each project's loop restarts itself on the new code at its next turn and keeps its cards in flight" ]] \
    || fail "foreman.sh procedures, section An engine change that landed, does not open with the loops' own restart: $first"
  rest=${s%%When the service runs an installed commit*}
  [[ $rest == *"when the service runs Conveyor from a checkout, take no step after a change to Conveyor's engine lands"* ]] \
    || fail "foreman.sh procedures, section An engine change that landed, does not say a landing on a checkout-run service needs no restart: $s"
  [[ ${rest%%take no step*} != *machine-restart* ]] \
    || fail "foreman.sh procedures, section An engine change that landed, names machine-restart before it says a checkout-run service takes no step: $s"
  [[ $rest == *'"restarting on the new code"'* ]] && grep -qF 'echo "conveyor: restarting on the new code;' "$SRC/lib/run.sh" \
    || fail "foreman.sh procedures, section An engine change that landed, does not name the loop's log line that run.sh writes: $s"
  [[ $s == *"When the service runs an installed commit"*"Run \`conveyor.sh machine pause\`"*"run \`conveyor.sh install-service\` in its checkout"* ]] \
    || fail "foreman.sh procedures, section An engine change that landed, lost the installed-commit steps: $s"
}
