#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's Conveyor watcher, watch-conveyor.sh, on the note of a set-aside record that a read gives on its stderr:
# one poll (--once) at a time of a snapshot and health given by CONVEYOR_FOREMAN_ASK, the clock set by
# CONVEYOR_FOREMAN_NOW. Each case has a Foreman folder of its own.
# Bug caught: the note of a set-aside record whose card's lines moved is said once (qsay(), lib/views.sh, marks it said
# when stderr is a file). The poll sent the read's stderr to its error file and read that file only for a failed
# poll's unreachable line, so the first poll with no kept snapshot used up the note: no wake held it, and no later
# `conveyor.sh check` or `foreman status` printed it.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
. "$SRC/../lib/portable.sh" # p_execsid
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0 NOW=$(date +%s) M=$T/alpha
export HOME=$T/home XDG_CONFIG_HOME=$T/config
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CLAUDE_PROJECT_DIR
mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  && git init -q "$M" && mkdir -p "$M/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
  && jq -cn '{time: "2026-11-20T12:00:00Z", loop: true, gh: true, ghReached: true, ghWhy: null, ghRead: "r1", state: "running",
    reason: null, stuck: [], waiting: [], blocked: [], pushError: null, pushFailingSince: null, before: []}' > "$T/health" \
  && jq -c '{belt: [{card: "x"}], queue: {next: []}, health: .}' "$T/health" > "$T/snap" \
  || { echo "FAIL [watch-setaside]: the fixture was not made" >&2; exit 1; }
N1="conveyor: a set-aside record of card c9 passes the record check now, but the card's lines have left $T/state and no file of $T/archive holds them; it stays in $T/q.jsonl"
N2="conveyor: a set-aside record of card c7 passes the record check now; it is back in $T/state"
ANEW='conveyor: the snapshot is being made from the whole card records (no summary of them is kept yet); this one takes longer'
printf '%s\n' "$N1" > "$T/n1"; printf '%s\n' "$N2" > "$T/n2"; printf '%s\n' "$ANEW" > "$T/anew"; : > "$T/none"
# One poll of the case's Foreman, <n> seconds after the first; the snapshot read gives <snap err> on its stderr (a
# file of this folder) and reads, or with "fail" exits 1; health gives <health err>. ASK and CFG, when set, give the
# ask and the config folder in place of these. The watcher's exit (--once: 0 with a wake put, else 1), or 9 when a
# wake put in pending does not read; wake holds the wake, empty with none; $T/<case>.now the poll's own stderr.
# Each poll first adds the key alpha/unheard, which no row has, to the reported keys: only a poll that ends rewrites them without it.
poll() { # <case> <n> <snap err> <health err> [fail]
  local fd=$T/$1/foreman snap="cat $T/snap" rc
  [ -z "${5-}" ] || snap='exit 1'
  mkdir -p "$fd" && rm -f "$fd"/pending/*.wake && echo alpha/unheard >> "$fd/conveyor-reported.txt" || return 9
  wake=
  XDG_CONFIG_HOME=${CFG:-$XDG_CONFIG_HOME} CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_NOW=$((NOW + $2)) \
    CONVEYOR_FOREMAN_ASK=${ASK:-"case \$CONVEYOR_CMD in snapshot) cat $T/$3 >&2; $snap ;; health) cat $T/$4 >&2; cat $T/health ;; *) exit 3 ;; esac"} \
    bash "$SRC/watch-conveyor.sh" --once 2> "$T/$1.now"; rc=$?
  cat "$T/$1.now" >> "$T/$1.err"
  set -- "$fd"/pending/*.wake
  [ ! -e "$1" ] || wake=$(cat -- "$@") || rc=9
  return "$rc"
}
# The poll ran to its end and woke nothing. Bug caught: --once exits 1 for a poll that failed too (a reported-keys
# write that failed, a wake not put), so exit 1 alone passed a no-wake check the watcher never reached. Here, nothing in
# pending, nothing on the poll's stderr, and the reported keys written again at the poll's end (alpha/unheard gone).
nowake() { poll "$@"; [ $? = 1 ] && [ -z "$wake" ] && ! [ -s "$T/$1.now" ] && ! grep -qxF alpha/unheard "$T/$1/foreman/conveyor-reported.txt"; }
check() { if "${@:2}"; then echo "ok [watch-setaside]: $1"; else echo "FAIL [watch-setaside]: $1: ${wake:-no wake} $(cat "$T"/*.err 2>/dev/null)" >&2; fails=$((fails + 1)); fi; }

# The finding's input: the first poll, no kept snapshot, a snapshot that reads with the moved note (and the made-anew
# notice, which is no wake) on its stderr. The note wakes once; the next poll, with no note, wakes nothing.
moved() {
  poll moved 0 n1 none && grep -qxF "alpha: $N1" <<<"$wake" && ! grep -qF 'made from the whole' <<<"$wake" || return 1
  nowake moved 60 anew none
}
check 'a snapshot that reads with the moved note on its stderr wakes on that note once' moved

# Two notes in one poll, the snapshot's and health's (a failed snapshot read: health read in its place), each in the
# wake once: health's stderr is added to the error file after the snapshot's.
failed() {
  poll failed 0 n1 n2 fail && grep -qxF "alpha: $N1" <<<"$wake" && grep -qxF "alpha: $N2" <<<"$wake" \
    && [ "$(grep -c 'a set-aside record' <<<"$wake")" = 2 ]
}
check 'a failed snapshot read and the health read after it each wake on the note they gave' failed

# A read with no note on its stderr wakes nothing for it.
quiet() { nowake quiet 0 anew none; }
check 'a snapshot that reads with only the made-anew notice on its stderr wakes nothing' quiet

# Two projects, alpha then beta; alpha's new block wakes early, and the waiter that relays that wake stops the watcher
# (TERM to its process group, as waiter.sh does) while beta's snapshot is still being read. Poll 1 is stopped after
# beta's read said the moved note (so it is marked said), poll 2 after beta's next read emptied the error file, and
# poll 3 runs to its end. Bug caught: the note lived only in the error file, which no wake held before a stop and the
# next read emptied, so no wake and no later read ever showed it. The watcher runs as a real process, stopped mid-read:
# only a signal to a running poll shows what is left on disk for the next one.
early() {
  local c=$T/early/config fd=$T/early/foreman B=$T/beta ask rc
  mkdir -p "$c/conveyor" && git init -q "$B" && mkdir -p "$B/.conveyor" && cp "$M/.conveyor/project.json" "$B/.conveyor/" && mkfifo "$T/began" \
    && jq -n --arg m "$M" --arg b "$B" '{records: [{repo: "alpha", main: $m}, {repo: "beta", main: $b}], foreman: {groups: [["alpha", "beta"]]}}' > "$c/conveyor/host.json" \
    && jq -c '.health.blocked = [{card: "c8", issue: 8, since: "2026-11-20T11:59:00Z", reason: "tests failed twice"}]' "$T/snap" > "$T/snap8" || return
  # beta's snapshot by $T/mode: ok reads; note says the note, then hangs; hang hangs.
  ask="case \$CONVEYOR_REPO:\$CONVEYOR_CMD in alpha:snapshot) cat $T/snap8 ;; *:health) cat $T/health ;;
    beta:snapshot) m=\$(cat $T/mode); [ \"\$m\" != ok ] || exec cat $T/snap; [ \"\$m\" = hang ] || cat $T/n1 >&2; echo >> $T/began; exec sleep 60 ;; *) exit 3 ;; esac" # sleep: beta's slow snapshot read, which the waiter's stop comes in
  exec 3<> "$T/began" # opened read-write, so beta's write never waits and the read below can time out
  for m in note hang; do
    echo "$m" > "$T/mode"
    XDG_CONFIG_HOME=$c CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_NOW=$NOW CONVEYOR_FOREMAN_ASK=$ask \
      p_execsid bash "$SRC/watch-conveyor.sh" --once 2>> "$T/early.err" & local w=$!
    read -r -t 30 -u 3 _; rc=$?
    kill -TERM -- "-$w" 2>/dev/null; wait "$w" 2>/dev/null
    [ "$rc" = 0 ] || { exec 3<&-; wake="beta's $m read never began"; return 1; }
  done
  exec 3<&-; echo ok > "$T/mode"
  CFG=$c ASK=$ask poll early 120 && grep -qxF "beta: $N1" <<<"$wake" && [ "$(grep -c 'a set-aside record' <<<"$wake")" = 1 ] || return 1
  # The note wakes once: the next poll, which does not hear it, wakes nothing and keeps it no more.
  CFG=$c ASK=$ask nowake early 180 && ! [ -e "$fd/conveyor-setaside-beta.txt" ]
}
check 'a moved note said in a read the waiter stops, and kept past the next stopped read, wakes once at the next full poll' early

# The finding's input: a snapshot with a stuck card, which recheck() (lib.sh) reads health again for, and that health
# read says the moved note (over SSH its stderr is a channel, so qsay() marks it said). The waiter then stops the
# watcher (TERM to its process group, as waiter.sh does) while that read still runs, as it does when an earlier
# project woke it. The next poll's health reads say no note, and that poll wakes on the note once.
# Bug caught: recheck() sent health's stderr to /dev/null, and then to a temporary file it read only once the read
# ended, so a stop mid-read lost the note and no later read said it.
STUCK='.stuck = [{card: "c5", issue: 5, step: "build", since: "2026-11-20T11:00:00Z"}]'
jq -c "$STUCK" "$T/health" > "$T/health5" && jq -c '{belt: [{card: "x"}], queue: {next: []}, health: .}' "$T/health5" > "$T/snap5" || { echo "FAIL [watch-setaside]: the fixture was not made" >&2; exit 1; }
# stopped <case> <n> <health read>: one poll of the case's Foreman, <n> seconds after the first, whose alpha health
# read number <health read> (healthask()) says the note, then hangs until the waiter's stop. ASK and CFG as for poll().
stopped() {
  local fd=$T/$1/foreman b=$T/$1/began w rc
  mkdir -p "$fd" && mkfifo "$b" || return 9
  exec 4<> "$b" # opened read-write, so the ask's write never waits and the read below can time out
  XDG_CONFIG_HOME=${CFG:-$XDG_CONFIG_HOME} CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_NOW=$((NOW + $2)) \
    CONVEYOR_FOREMAN_ASK=$ASK p_execsid bash "$SRC/watch-conveyor.sh" --once 2>> "$T/$1.err" & w=$!
  read -r -t 30 -u 4 _; rc=$?
  kill -TERM -- "-$w" 2>/dev/null; wait "$w" 2>/dev/null; exec 4<&-
  [ "$rc" = 0 ] || wake="alpha's health read $3 never began"
  return "$rc"
}
# Its wc pads the count with spaces, as macOS's does, so each host runs the macOS shape. Bug caught: the count was
# compared as text, so on macOS the padded count never equalled the read number, and the case never signalled its FIFO.
healthask() { # <case> <the health read that says the note and hangs>: alpha's health, for the ask
  printf '%s' "alpha:health) wc() { printf '%8s\n' \"\$(command wc \"\$@\")\"; }; echo >> $T/$1/health.n; if [ \$((\$(wc -l < $T/$1/health.n))) = $2 ]; then cat $T/n2 >&2; echo >> $T/$1/began; exec sleep 60; fi; cat $T/health5 ;;" # sleep: the slow health read the waiter's stop comes in
}
rechecked() {
  local ask
  ask="case \$CONVEYOR_REPO:\$CONVEYOR_CMD in alpha:snapshot) cat $T/snap5 ;; $(healthask rechecked 1) *) exit 3 ;; esac"
  ASK=$ask stopped rechecked 0 1 || return 1
  ASK=$ask poll rechecked 60 && grep -qxF "alpha: $N2" <<<"$wake" && [ "$(grep -c 'a set-aside record' <<<"$wake")" = 1 ]
}
check 'a moved note that the health read of a snapshot stuck card says, in a read the waiter stops, wakes once at the next poll' rechecked

# The same for restuck() (lib.sh): alpha's stuck card wakes at its second poll a poll apart (the first holds it),
# where restuck() checks it again from its kept snapshot after beta's read; only that health read of alpha, its third,
# says the note, and the waiter stops the watcher in it. Bug caught: restuck() ran recheck() with the note dropped,
# and then with the note held in a temporary file until the read ended, so the stop lost it.
restuck2() {
  local c=$T/restuck2/config B=$T/beta2 ask
  mkdir -p "$c/conveyor" && git init -q "$B" && mkdir -p "$B/.conveyor" && cp "$M/.conveyor/project.json" "$B/.conveyor/" \
    && jq -n --arg m "$M" --arg b "$B" '{records: [{repo: "alpha", main: $m}, {repo: "beta", main: $b}], foreman: {groups: [["alpha", "beta"]]}}' > "$c/conveyor/host.json" || return
  ask="case \$CONVEYOR_REPO:\$CONVEYOR_CMD in alpha:snapshot) cat $T/snap5 ;; beta:snapshot) cat $T/snap ;; $(healthask restuck2 3) *) exit 3 ;; esac"
  CFG=$c ASK=$ask poll restuck2 0; [ $? = 1 ] && [ -z "$wake" ] || return 1
  CFG=$c ASK=$ask stopped restuck2 60 3 || return 1
  CFG=$c ASK=$ask poll restuck2 120 && grep -qxF "alpha: $N2" <<<"$wake" && [ "$(grep -c 'a set-aside record' <<<"$wake")" = 1 ]
}
check 'a moved note that the health read of restuck() says, in a read the waiter stops, wakes once at the next poll' restuck2

# setasidekeep() direct: a kept file with a note already woken (its key in the reported keys) and one not, and the
# read's notes, two of them and one a copy of the kept one. Bug caught: a woken note kept on would never leave the
# file, and one not woken dropped is lost; a note kept twice would be a second row. Then all woken, and no notes: the file goes.
kept() (
  . "$SRC/lib.sh" || exit 1
  local f=$T/kept.txt k1 k2 n3="${N2/c7/c6}"
  SEEN=$T/kept.seen; printf '%s\n' "$N1" "$N2" > "$f"
  k1=$(setasiderows "$N1" | cut -f1) && k2=$(setasiderows "$N2" | cut -f1) && printf 'beta/%s\n' "$k1" > "$SEEN" || exit 1
  setasidekeep "$f" beta "$N2"$'\n'"$n3" && [ "$(cat "$f")" = "$N2"$'\n'"$n3" ] || { wake="kept: $(cat "$f")"; exit 1; }
  setasiderows "$n3" | cut -f1 | sed 's|^|beta/|' >> "$SEEN" && printf 'beta/%s\n' "$k2" >> "$SEEN" && setasidekeep "$f" beta '' && ! [ -e "$f" ]
)
check 'the kept notes drop each one woken, keep each one not, once, and the file goes with none left' kept

[ "$fails" = 0 ]
