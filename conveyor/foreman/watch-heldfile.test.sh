#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's Conveyor watcher, watch-conveyor.sh, on a held follow-up card whose `Where:` file changed on main after
# the card was made (the snapshot's queue.cards fileChanged, pylib/snapshot/parts.py fufiles()): one poll (--once) at a
# time of a snapshot given by CONVEYOR_FOREMAN_ASK, the clock set by CONVEYOR_FOREMAN_NOW.
# Bug caught (#2974): a held follow-up whose finding main had fixed stayed held for three days, as no wake named it to
# the Foreman. The wake comes once a card and commit (its key, kept in conveyor-reported.txt), and again on a new commit.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0 NOW=$(date +%s) M=$T/alpha FD=$T/foreman CARD=c20261202T035803-alpha-0
A=1111111111111111111111111111111111111111 B=2222222222222222222222222222222222222222
export HOME=$T/home XDG_CONFIG_HOME=$T/config
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CLAUDE_PROJECT_DIR
mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  && git init -q "$M" && mkdir -p "$M/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
  || { echo "FAIL [watch-heldfile]: the fixture was not made" >&2; exit 1; }
# The snapshot: a card on the belt (so the record is not idle) and the held follow-up $CARD, its file changed on main
# by commit <commit>, or with no fileChanged (what the snapshot gives for no `Where:` line or a path main does not list)
# when <commit> is empty.
snap() { # <commit>
  jq -cn --arg c "$CARD" --arg sha "$1" '{belt: [{card: "x"}], queue: {next: [], cards: [{card: $c, kind: "Review follow-up of #12",
    cardKind: "followup", held: true, created: "2026-12-02T03:58:03Z"}
    + (if $sha == "" then {} else {fileChanged: {file: "a.sh", commit: $sha, date: "2026-12-03T10:00:00Z"}} end)]},
    health: {time: "2026-12-05T12:00:00Z", loop: true, gh: true, ghReached: true, ghWhy: null, ghRead: "r1", state: "running",
      reason: null, stuck: [], waiting: [], blocked: [], pushError: null, pushFailingSince: null, before: []}}' > "$T/snap.json"
}
# One poll <n> seconds after the first; 0 with a wake put in pending, which wake holds.
poll() { # <n>
  rm -f "$FD"/pending/*.wake; wake=
  CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_NOW=$((NOW + $1)) \
    CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in snapshot) cat $T/snap.json ;; *) exit 3 ;; esac" \
    bash "$SRC/watch-conveyor.sh" --once 2>> "$T/err" || return
  wake=$(cat "$FD"/pending/*.wake)
}
check() { if "${@:2}"; then echo "ok [watch-heldfile]: $1"; else echo "FAIL [watch-heldfile]: $1: ${wake:-no wake} $(cat "$T/err" 2>/dev/null)" >&2; fails=$((fails + 1)); fi; }
says() { grep -qF "check owed: the file of the held follow-up $CARD changed on main (${1:0:12}) after the card was made: see if its finding still holds, then release or shut it" <<<"$wake"; }
nope() { ! "$@"; }
# A poll that puts no wake and says no error: a watcher that fails also puts no wake.
quiet() { ! poll "$1" && [ ! -s "$T/err" ]; }

# Bug it catches: a wake for a held follow-up with no file part (no `Where:` line, or a path main does not list).
snap ''
check 'a held follow-up with no changed file wakes nothing' quiet 0

# Bug it catches: no wake at all for a held follow-up whose file changed on main.
snap "$A"; poll 60
check 'the first poll after commit A wakes on the card and commit A' says "$A"
check 'the wake names the card once' test "$(grep -cF "held follow-up $CARD changed" <<<"$wake")" = 1

# Bug it catches: a key that is not kept, so every poll wakes the Foreman on the same card and commit.
check 'the next poll of the same card and commit wakes nothing' quiet 120

# Bug it catches: a key of the card alone, so one more commit to its file never wakes again.
snap "$B"; poll 180
check 'one more commit, B, wakes again on the card and commit B' says "$B"
check 'the new wake does not name commit A' nope says "$A"

[ "$fails" = 0 ]
