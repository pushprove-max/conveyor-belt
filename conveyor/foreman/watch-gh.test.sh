#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's Conveyor watcher, watch-conveyor.sh, on health's gh fields: one poll (--once) at a time of a snapshot
# given by CONVEYOR_FOREMAN_ASK, the clock set by CONVEYOR_FOREMAN_NOW. Each case has a Foreman folder of its own.
# Bug (#410): a gh auth status that was slow or timed out read as signed out, and woke the Foreman with "gh is signed
# out" while gh held its token. Health now says signed in (gh) from gh auth token, and GitHub reached (ghReached) from
# gh auth status; GitHub not reached and signed out each wake only on three polls in a row (#490; #715: a wake on the
# second poll cost the Foreman a turn, and the next poll had cleared it).
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0 NOW=$(date +%s) M=$T/alpha
export HOME=$T/home XDG_CONFIG_HOME=$T/config
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CLAUDE_PROJECT_DIR
mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  && git init -q "$M" && mkdir -p "$M/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
  || { echo "FAIL [watch-gh]: the fixture was not made" >&2; exit 1; }
# A snapshot whose health gives the gh, ghReached and ghWhy fields given; a card on the belt, so the record is not idle.
# Each is a new health build, with a time of its own (health.time), from the GitHub read ghRead names: a new read
# unless one is given (a snapshot built again from the same GitHub folder read).
SNAPN=0
snap() { # <gh> <ghReached> [ghWhy] [ghRead]
  SNAPN=$((SNAPN + 1))
  jq -cn --argjson n "$SNAPN" --argjson g "$1" --argjson r "$2" --arg w "${3-}" --arg read "${4:-read$SNAPN}" '{belt: [{card: "x"}], queue: {next: []}, health: {time: (1762862400 + $n | todate), loop: true,
    gh: $g, ghReached: $r, ghWhy: (if $w == "" then null else $w end), ghRead: $read, state: "running", reason: null, stuck: [], waiting: [], blocked: [], pushError: null, pushFailingSince: null}}' > "$T/snap"
}
# gh auth token, stubbed: it times out (exit 124, as `timeout 20` gives) while $T/token-timeout is there, else gives a token.
mkdir -p "$T/bin" && printf '#!/bin/sh\n[ "$1 $2" = "auth token" ] || exit 2\n[ ! -e "%s/token-timeout" ] || exit 124\necho gho_stub\n' "$T" > "$T/bin/gh" \
  && chmod +x "$T/bin/gh" || { echo "FAIL [watch-gh]: the gh stub was not made" >&2; exit 1; }
# A snapshot as health makes it from one ghok() read (lib/issues.sh) with the stub: signed in and reached, or
# signed out with ghok's reason; its read is ghok's (GHREAD). With "again", the snapshot is built again from that read.
# lib/issues.sh sources lib/benefit.sh from $HERE (the engine folder) as it loads, so HERE is set as the engine sets it;
# a read that gave nothing (issues.sh did not load) fails the case, not reads as signed out with no reason.
ghread() { # [again]
  [ -n "${1-}" ] || r=$(PATH=$T/bin:$PATH GITHUB='' HERE=$(cd "$SRC/.." && pwd -P) bash -c '. "$HERE/lib/issues.sh" && if ghok; then printf "true\t%s" "$GHREAD"; else printf "false\t%s\t%s" "$GHREAD" "$GHWHY"; fi')
  [ -n "$r" ] || { echo "FAIL [watch-gh]: ghok() gave no read: lib/issues.sh did not load" >&2; exit 1; }
  local g read why; IFS=$'\t' read -r g read why <<<"$r"
  if [ "$g" = true ]; then snap true true '' "$read"; else snap false null "$why" "$read"; fi
}
# One poll of the case's Foreman, <n> polls and [s] seconds after the first; 0 with a wake put in pending, which wake
# holds. With ASKPRE set, it runs before each read (a slow read).
poll() { # <case> <n> [s]
  local fd=$T/$1/foreman; rm -f "$fd"/pending/*.wake
  CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_NOW=$((NOW + 60 * $2 + ${3:-0})) CONVEYOR_FOREMAN_ASK="${ASKPRE:-}cat $T/snap" \
    bash "$SRC/watch-conveyor.sh" --once 2>> "$T/$1.err" || return
  wake=$(cat "$fd"/pending/*.wake)
}
check() { if "${@:2}"; then echo "ok [watch-gh]: $1"; else echo "FAIL [watch-gh]: $1: ${wake:-no wake} $(cat "$T"/*.err 2>/dev/null)" >&2; fails=$((fails + 1)); fi; }

# gh auth token works and gh auth status timed out: signed in, GitHub not reached.
unreached() {
  snap true false '' r1; wake=
  ! poll unreached 0 || return 1 # one such poll wakes nothing
  ! poll unreached 1 || return 1 # nor the same snapshot again, as the snapshot cache gives it (#490)
  snap true false '' r1; ! poll unreached 2 || return 1 # nor one built again from the same GitHub read (#490)
  snap true false '' r2; ! poll unreached 3 || return 1 # nor the second read in a row (#715)
  snap true false '' r3; poll unreached 4 && grep -qF 'alpha: GitHub not reached' <<<"$wake" && ! grep -qF 'signed out' <<<"$wake"
}
check 'GitHub not reached wakes on the third poll in a row, not the second, never as signed out' unreached

# Bug caught (#1675): a good gh auth status read that did not end the run of bad ones: two bad reads, a good one, then
# one bad read between good reads made the third bad poll and woke the Foreman with "GitHub not reached". The polls
# are a poll apart, so only the good read can end the run.
between() {
  wake=
  snap true true '' g1; ! poll between 0 || return 1
  snap true false '' b1; ! poll between 1 || return 1
  snap true false '' b2; ! poll between 2 || return 1
  snap true true '' g2; ! poll between 3 || return 1
  snap true false '' b3; ! poll between 4 || return 1 # one bad read between good reads: no wake
  snap true true '' g3; ! poll between 5
}
check 'one bad gh auth status read between good reads, after two bad ones, wakes nothing' between

# Bug caught (#1675): single bad gh auth status reads hours apart woke the Foreman with "GitHub not reached": a machine
# asleep polls only when it wakes for a moment, so each read was the next poll of the last, and three of them made
# three polls in a row. A gap of over three polls since the last bad one starts a new run.
apart() {
  wake=
  snap true false '' b1; ! poll apart 0 || return 1
  snap true false '' b2; ! poll apart 60 || return 1 # an hour later, the machine asleep between
  snap true false '' b3; ! poll apart 120 # another hour later: each read is one bad read alone
}
check 'single bad gh auth status reads hours apart wake nothing' apart

# Bug caught (#1675 review): the run was timed at the poll's start, so a poll whose reads take minutes (a slow
# snapshot and its longer read, here 3 s) put over three polls between that time and the next poll's start, and the
# run began again at every poll: GitHub not reached never woke. Each poll starts 182 s after the last, 179 s after its
# end. The reads sleep for real: the poll's end is read from the watcher's own clock, which a test cannot set.
slow() {
  local ASKPRE='sleep 3; ' # sleep: the slow read that makes the poll end 3 s after its start
  wake=
  snap true false '' s1; ! poll slow 0 || return 1
  snap true false '' s2; ! poll slow 0 182 || return 1
  snap true false '' s3; poll slow 0 364 && grep -qF 'alpha: GitHub not reached' <<<"$wake"
}
check 'GitHub not reached wakes on the third slow poll in a row, each starting over three polls after the last began' slow

# Bug (#490): one health read with gh false, while gh held its token, woke the Foreman with "gh is signed out".
# gh auth token times out once: no wake from that read, nor from the next poll that the snapshot cache gives the
# same snapshot, nor from a snapshot built again (a new health time) from the same GitHub folder read, nor from the
# good read after it. It times out on three reads in a row: the third wakes, with the reason (#715: not the second).
timedout() {
  wake=
  : > "$T/token-timeout"; ghread; ! poll timedout 0 || return 1
  ! poll timedout 1 || return 1 # the same snapshot again: one read, not two
  ghread again; ! poll timedout 2 || return 1 # built again after a card update, from the same read: still one read
  rm "$T/token-timeout"; ghread; ! poll timedout 3 || return 1
  : > "$T/token-timeout"; ghread; ! poll timedout 4 || return 1
  ghread; ! poll timedout 5 || return 1
  ghread; poll timedout 6 && grep -qF 'alpha: gh is signed out: gh auth token timed out after 20 s' <<<"$wake"
}
check 'one or two timed-out gh auth tokens in a row wake nothing; three wake as signed out, with why' timedout

[ "$fails" = 0 ] || exit 1
echo "ok watch-gh" # the pass of the case its FAIL lines name, as the main-red proof reads it
