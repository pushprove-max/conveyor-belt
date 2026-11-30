#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the Foreman's idle wake ("Conveyor is idle", conveyor/foreman/watch-conveyor.sh) on the kept snapshot
# as a reader prints it (snapprint, commands/snapshot.sh), when the control record changed after the build began
# (controlNewer).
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
