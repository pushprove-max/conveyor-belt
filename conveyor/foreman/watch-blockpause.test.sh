#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's Conveyor watcher, watch-conveyor.sh, on health's blockPause (the loop's picks paused after cards
# blocked in a row, lib/blockrun.sh): one poll (--once) at a time of a snapshot and health given by
# CONVEYOR_FOREMAN_ASK, the clock set by CONVEYOR_FOREMAN_NOW.
# Bug caught (issue 2076): a fault that blocks every card paused the picks, and nobody heard of it: the pause must
# wake the Foreman once, with its reason and how to clear it.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0 NOW=$(date +%s) M=$T/alpha FD=$T/foreman
export HOME=$T/home XDG_CONFIG_HOME=$T/config
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CLAUDE_PROJECT_DIR
mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  && git init -q "$M" && mkdir -p "$M/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
  || { echo "FAIL [watch-blockpause]: the fixture was not made" >&2; exit 1; }
# A health record whose blockPause is <reason> (a JSON string, or null), and a snapshot holding it, with a card on the
# belt so the record is not idle.
health() { # <reason>
  jq -cn --argjson b "$1" '{time: "2026-11-20T12:00:00Z", loop: true, gh: true, ghReached: true, ghWhy: null, ghRead: "r1", state: "running",
    reason: null, stuck: [], waiting: [], blocked: [], pushError: null, pushFailingSince: null, before: [], blockPause: $b}' > "$T/health" \
    && jq -c '{belt: [{card: "x"}], queue: {next: []}, health: .}' "$T/health" > "$T/snap"
}
# One poll, <n> seconds after the first: 0 with a wake put in pending, which wake holds; 1 with none (the watcher's
# --once exits 1 with nothing new); 2 when the watcher failed, which is no proof that it would send no wake
# (nowake()). --once exits 1 too when its wake could not be put (pending_put()): the poll writes its list of the
# problems seen (conveyor-reported.txt) only after its wake is put, so the mark poll() adds to that list, still there,
# says the poll ended before it. The mark names no record: a record whose snapshot does not read keeps its own lines.
poll() { # <n>
  local rc=0
  rm -f "$FD"/pending/*.wake; wake=
  mkdir -p "$FD" && echo 'no-record/poll-unfinished' >> "$FD/conveyor-reported.txt" || return 2
  CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_NOW=$((NOW + $1)) \
    CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in snapshot) cat $T/snap ;; health) cat $T/health ;; *) exit 3 ;; esac" \
    bash "$SRC/watch-conveyor.sh" --once 2>> "$T/err" || rc=$?
  ! grep -qxF 'no-record/poll-unfinished' "$FD/conveyor-reported.txt" || return 2
  [ "$rc" = 0 ] || { [ "$rc" = 1 ] && [ -z "$(cat "$FD"/pending/*.wake 2>/dev/null)" ] && return 1; return 2; }
  wake=$(cat "$FD"/pending/*.wake 2>/dev/null) && [ -n "$wake" ] || return 2
}
nowake() { poll "$1"; [ $? = 1 ]; } # <n>: a poll that ran and sent no wake
check() { if "${@:2}"; then echo "ok [watch-blockpause]: $1"; else echo "FAIL [watch-blockpause]: $1: ${wake:-no wake} $(cat "$T/err" 2>/dev/null)" >&2; fails=$((fails + 1)); fi; }

said='the loop picks no card: 3 cards in a row blocked: #7, #8, #9; conveyor.sh control resume clears the count'
first() { health '"3 cards in a row blocked: #7, #8, #9"'; poll 0 && grep -qF "$said" <<<"$wake"; }
check "health blockPause \"3 cards in a row blocked: #7, #8, #9\" wakes the Foreman with: $said" first
again() { nowake 1; }
check 'the same blockPause on the next poll wakes nothing again' again
none() { health null; nowake 2; }
check 'health blockPause null wakes nothing' none
other() { health '"4 cards in a row blocked: #7, #8, #9, #10"'; poll 3 && grep -qF '4 cards in a row blocked: #7, #8, #9, #10' <<<"$wake"; }
check 'a pause of other cards (blockPause "4 cards in a row blocked: #7, #8, #9, #10") wakes again' other
# A snapshot that does not read: the watcher falls back to health, whose pause must still wake (readhealth()). Bug it
# caught: the fallback kept only blocked, waiting and before, and dropped blockpause.
fallback() { health '"3 cards in a row blocked: #11, #12, #13"'; rm -f "$T/snap"; poll 4 && grep -qF '3 cards in a row blocked: #11, #12, #13' <<<"$wake"; }
check 'with the snapshot failing, health blockPause "3 cards in a row blocked: #11, #12, #13" wakes the Foreman' fallback
# The no-wake check itself: a poll whose wake for a new pause cannot be put (the pending folder is a file) is no proof
# of no wake. Bug it catches: nowake() took the watcher's exit 1 from that failure as a poll that sent nothing.
unput() { health '"5 cards in a row blocked: #1, #2, #3, #4, #5"'; rm -rf "$FD/pending"; : > "$FD/pending"; ! nowake 5; local r=$?; rm -f "$FD/pending"; return $r; }
check 'a poll whose wake of blockPause "5 cards in a row blocked: #1, #2, #3, #4, #5" cannot be put is not taken as no wake' unput

[ "$fails" = 0 ]
