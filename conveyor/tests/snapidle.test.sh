#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the Foreman's idle wake ("Conveyor is idle", conveyor/foreman/watch-conveyor.sh) on the kept snapshot
# as a reader prints it (snapprint, commands/snapshot.sh), when the control record changed after the build began
# (controlNewer), and when that change, or a failed read, comes while the watcher reads a second record.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# The kept snapshot built once with nothing on the belt and nothing to pick (its one open issue, #1, held). The case
# then holds the kept lock, so no writer replaces the kept snapshot while it reads it.
snapidle_build() {
  setup "$(jq -cs . <(issue 1 2026-11-01))"; mkdir -p "$ST"
  loop control hold 1 > /dev/null || fail "hold 1 was refused"
  loop snapshot --fresh > /dev/null || fail "the snapshot exited non-zero"
  jq -e '.belt == [] and .queue.next == []' "$ST/snapshot.json" > /dev/null \
    || fail "the snapshot built with #1 held has a belt or a next issue, so the case proves nothing: $(jq -c '{belt, next: .queue.next}' "$ST/snapshot.json")"
}
# The reader's snapshot, into <T>/<case>/snap, for the watcher's ask seam.
snapidle_read() {
  loop snapshot < /dev/null > "$T/$CASE/snap" || fail "the reader exited non-zero"
}
# One poll (--once) of the watcher on <T>/<case>/snap, <n> minutes after the first; wake: the wake it put in pending,
# or empty. Its own Foreman folder, host file and main checkout, set for the watcher alone: the engine's own commands
# in the case keep the state folder setup gave them.
snapidle_poll() { # <n>
  local w=$T/$CASE/watch fd=$T/$CASE/watch/foreman
  if [ ! -d "$w/main" ]; then
    mkdir -p "$w/home" "$w/config/conveyor" && jq -n --arg m "$w/main" '{records: [{repo: "alpha", main: $m}]}' > "$w/config/conveyor/host.json" \
      && git init -q "$w/main" && mkdir -p "$w/main/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$w/main/.conveyor/project.json" \
      || fail "the watcher's fixture was not made"
  fi
  rm -f "$fd"/pending/*.wake
  env -u CONVEYOR_FOREMAN -u CLAUDE_PROJECT_DIR HOME="$w/home" XDG_CONFIG_HOME="$w/config" CONVEYOR_FOREMAN_DIR="$fd" CONVEYOR_MAIN="$w/main" \
    CONVEYOR_FOREMAN_NOW=$(($(date +%s) + 60 * $1)) CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in snapshot) cat '$T/$CASE/snap' ;; *) exit 3 ;; esac" \
    bash "$SRC/foreman/watch-conveyor.sh" --once 2>> "$T/$CASE/watch.err"
  wake=$(cat "$fd"/pending/*.wake 2>/dev/null)
}

# Bug (#1961): `control release` writes the control record alone, so the kept snapshot built before it still had an
# empty queue.next and recordsNewer false (the card records had not changed), and the watcher woke the Foreman with
# "Conveyor is idle" while the released issue was ready to pick. The reader now says controlNewer, and the watcher
# calls no such snapshot idle, on two polls in a row (idle wakes on the second).
t_snapidlerelease() {
  local lk out
  snapidle_build
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  # The owner releases #1 after the build began and before the watcher's next poll.
  loop control release 1 > /dev/null || fail "control release 1 was refused"
  snapidle_read
  out=$(jq -c '{recordsNewer, controlNewer, belt, next: .queue.next}' "$T/$CASE/snap")
  [ "$(jq -r .controlNewer "$T/$CASE/snap")" = true ] || fail "after control release 1, the reader did not say controlNewer: $out"
  snapidle_poll 0; ! grep -qF 'Conveyor is idle' <<<"$wake" || fail "the first poll of $out woke as idle: $wake"
  snapidle_poll 1; ! grep -qF 'Conveyor is idle' <<<"$wake" \
    || fail "the second poll of the snapshot built before control release 1 ($out) woke as idle: $wake $(cat "$T/$CASE/watch.err")"
  exec {lk}>&-
}
# A belt that is idle as of the newest record (no control or card-record write since the build): the second poll wakes
# with idle, once, and the third poll of the same idle state sends no second wake. It also proves the case above: the
# same fixture with no release does wake.
t_snapidlequiet() {
  local lk out
  snapidle_build
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  snapidle_read
  out=$(jq -c '{recordsNewer, controlNewer, belt, next: .queue.next}' "$T/$CASE/snap")
  jq -e '.controlNewer == false and .recordsNewer == false and .belt == [] and .queue.next == []' "$T/$CASE/snap" > /dev/null \
    || fail "the snapshot read with no change since its build is not idle and current: $out"
  snapidle_poll 0; ! grep -qF 'Conveyor is idle' <<<"$wake" || fail "the first poll of $out woke as idle (idle wakes on the second): $wake"
  snapidle_poll 1; [ "$(grep -cF 'Conveyor is idle' <<<"$wake")" = 1 ] \
    || fail "the second poll of the idle snapshot $out did not wake as idle once: ${wake:-no wake} $(cat "$T/$CASE/watch.err")"
  snapidle_poll 2; ! grep -qF 'Conveyor is idle' <<<"$wake" || fail "the third poll of the same idle snapshot $out woke as idle again: $wake"
  exec {lk}>&-
}

# The watcher's ask for two records, alpha then beta (SI_*: the case's folder, main checkout, engine, HOME and config,
# as the case's own engine commands have them). Alpha's snapshot is the reader's, read anew at each ask; beta's is
# <case>/snap with #2 next, so not idle, or with <case>/betaidle the reader's too. Beta's read first runs the engine
# command <case>/during names, once: what happens while the watcher waits for the second record; "fail" there makes
# each later read of alpha fail, and "reread <command>" runs the command at beta's next read in the poll instead, the
# wakes then in pending kept in <case>/before.
# shellcheck disable=SC2016 # expanded by the watcher's ask, not here
SNAPIDLE_ASK='eng() { HOME=$SI_HOME XDG_CONFIG_HOME=$SI_XDG CONVEYOR_MAIN=$SI_R CONVEYOR_CARDS=$SI_C/cards bash "$SI_SRC/conveyor.sh" "$@" < /dev/null; }
  case $CONVEYOR_REPO:$CONVEYOR_CMD in
    alpha:snapshot) [ ! -e "$SI_C/alphafail" ] || exit 1; eng snapshot ;;
    beta:snapshot) d=$(cat "$SI_C/during" 2>/dev/null); rm -f "$SI_C/during"
      [ ! -e "$SI_C/reread" ] || { d=$(cat "$SI_C/reread"); rm -f "$SI_C/reread"; cat "$CONVEYOR_FOREMAN_DIR"/pending/*.wake > "$SI_C/before" 2>/dev/null; }
      case $d in "") ;; fail) touch "$SI_C/alphafail" ;; reread\ *) printf "%s\n" "${d#reread }" > "$SI_C/reread" ;;
        *) read -ra a <<<"$d"; eng "${a[@]}" > /dev/null || exit 9 ;; esac
      if [ -e "$SI_C/betaidle" ]; then eng snapshot; else jq ".queue.next = [2]" "$SI_C/snap"; fi ;;
    *) exit 3 ;;
  esac'
# One poll (--once) of the watcher on SNAPIDLE_ASK, <n> minutes after the first. wake: as snapidle_poll's.
snapidle_two() { # <n>
  local w=$T/$CASE/two fd=$T/$CASE/two/foreman
  if [ ! -d "$w/main" ]; then
    mkdir -p "$w/home" "$w/config/conveyor" && jq -n --arg m "$w/main" '{foreman: {groups: [["alpha", "beta"]]}, records: [{repo: "alpha", main: $m}, {repo: "beta", main: ($m + "-beta")}]}' > "$w/config/conveyor/host.json" \
      && git init -q "$w/main" && mkdir -p "$w/main/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$w/main/.conveyor/project.json" \
      || fail "the two-record watcher's fixture was not made"
  fi
  rm -f "$fd"/pending/*.wake
  env -u CONVEYOR_FOREMAN -u CLAUDE_PROJECT_DIR SI_C="$T/$CASE" SI_R="$R" SI_SRC="$SRC" SI_HOME="$HOME" SI_XDG="$XDG_CONFIG_HOME" \
    HOME="$w/home" XDG_CONFIG_HOME="$w/config" CONVEYOR_FOREMAN_DIR="$fd" CONVEYOR_MAIN="$w/main" \
    CONVEYOR_FOREMAN_NOW=$(($(date +%s) + 60 * $1)) CONVEYOR_FOREMAN_ASK="$SNAPIDLE_ASK" \
    bash "$SRC/foreman/watch-conveyor.sh" --once 2>> "$T/$CASE/watch.err"
  wake=$(cat "$fd"/pending/*.wake 2>/dev/null)
}
# Alpha idle and current on the first poll (no wake: idle wakes on the second); on the second, <during> runs while the
# watcher reads beta; with <beta idle> "betaidle", beta is idle as alpha is. wake: the second poll's.
snapidle_late() { # <during> [betaidle]
  local lk
  snapidle_build
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  [ -z "${2:-}" ] || touch "$T/$CASE/betaidle"
  snapidle_read
  jq -e '.controlNewer == false and .recordsNewer == false' "$T/$CASE/snap" > /dev/null || fail "the snapshot read with no change since its build is not current"
  snapidle_two 0; ! grep -qF 'Conveyor is idle' <<<"$wake" || fail "the first poll woke as idle (idle wakes on the second): $wake"
  [ -z "$1" ] || printf '%s\n' "$1" > "$T/$CASE/during"
  snapidle_two 1
  [ ! -e "$T/$CASE/during" ] || fail "beta's read did not run '$1' during the second poll: $(cat "$T/$CASE/watch.err")"
  exec {lk}>&-
}
# Bug: in a poll of two records, the first one idle on its second poll, a `control release 1` while the watcher read
# the second record gave a false idle wake: the watcher sent the first record's idle row without reading it again.
t_snapidlelate() {
  snapidle_late 'control release 1'
  ! grep -qF 'Conveyor is idle' <<<"$wake" \
    || fail "with 'control release 1' run while the watcher read beta, the second poll woke alpha as idle: $wake $(cat "$T/$CASE/watch.err")"
}
# Bug: in a poll of two records, both idle on their second poll, a `control release 1` while the watcher read beta
# again (after it read alpha again) gave a false idle wake: the watcher put every idle row in one wake at the poll's
# end, after all the reads. Now no idle wake is put after the release: alpha's read and wake both come before it.
t_snapidlelatesent() {
  local before
  snapidle_late 'reread control release 1' betaidle
  [ ! -e "$T/$CASE/reread" ] || fail "beta was not read again in the second poll, so the case proves nothing: $(cat "$T/$CASE/watch.err")"
  before=$(cat "$T/$CASE/before" 2>/dev/null)
  [ "$(grep -c 'Conveyor is idle' <<<"$wake")" = "$(grep -c 'Conveyor is idle' <<<"$before")" ] \
    || fail "with 'control release 1' run while the watcher read beta again, an idle wake was put after the release: before it '${before:-no wake}', at the poll's end '${wake:-no wake}' $(cat "$T/$CASE/watch.err")"
  grep -qF 'alpha: Conveyor is idle' <<<"$before" \
    || fail "alpha, idle when read again before 'control release 1', had no idle wake in pending before beta's read: ${before:-no wake} $(cat "$T/$CASE/watch.err")"
}
# The same two records with nothing run: alpha, still idle when read again, wakes as idle once. Catches a re-read
# that drops every idle row.
t_snapidlelatequiet() {
  snapidle_late ''
  [ "$(grep -cF 'Conveyor is idle' <<<"$wake")" = 1 ] \
    || fail "with nothing run while the watcher read beta, the second poll did not wake alpha as idle once: ${wake:-no wake} $(cat "$T/$CASE/watch.err")"
}
# The same, with alpha's snapshot failing to read again: no idle wake from a read that did not happen. The idle marker
# stays, so the next poll that reads alpha idle wakes.
t_snapidlelatefail() {
  snapidle_late fail
  ! grep -qF 'Conveyor is idle' <<<"$wake" || fail "with alpha's second read failing, the second poll woke alpha as idle: $wake"
  rm -f "$T/$CASE/alphafail"
  snapidle_two 2; [ "$(grep -cF 'Conveyor is idle' <<<"$wake")" = 1 ] \
    || fail "the third poll, with alpha read idle again, did not wake alpha as idle once: ${wake:-no wake} $(cat "$T/$CASE/watch.err")"
}
