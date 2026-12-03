#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's Conveyor watcher, watch-conveyor.sh, on a card that waits: one poll (--once) at a time of a snapshot
# given by CONVEYOR_FOREMAN_ASK, the clock set by CONVEYOR_FOREMAN_NOW.
# Bug (#220): a card waiting for main to change (mainred.sh mainwait()) or on another card woke the Foreman only once
# it was stuck, 30 minutes on, and the wake only stated it; cards waited for hours. Now a wait of the pack's
# foreman.waitWake minutes (default 10) wakes it once, naming what the card waits on, and again, "still waiting",
# after each further waitWake minutes.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
AT=2026-11-17T08:00:00Z START=1794902400 # $AT in epoch seconds
mkdir -p "$T/home" "$T/config/conveyor"
check() { if "${@:2}"; then echo "ok [watch-wait]: $1"; else echo "FAIL [watch-wait]: $1" >&2; fails=$((fails + 1)); fi; }
nope() { ! "$@"; }
# The snapshot of record <repo>, its main $T/<repo>: <repo>.json.
fixture() { # <repo> <snapshot> <pack>
  git init -q "$T/$1" && mkdir -p "$T/$1/.conveyor" && echo "$3" > "$T/$1/.conveyor/project.json" && printf '%s\n' "$2" > "$T/$1.json" \
    && jq -n --arg m "$T/$1" --arg r "$1" '{records: [{repo: $r, main: $m}]}' > "$T/config/conveyor/host-$1.json"
}
poll() { # <repo> <minutes after $AT>: one poll then; 0 with a wake put in pending, which goes to $T/<repo>.wake
  rm -f "$T/$1.fd"/pending/*.wake "$T/$1.wake"; cp "$T/config/conveyor/host-$1.json" "$T/config/conveyor/host.json"
  HOME=$T/home XDG_CONFIG_HOME=$T/config CONVEYOR_MAIN=$T/$1 CONVEYOR_FOREMAN_DIR=$T/$1.fd CONVEYOR_FOREMAN_NOW=$((START + $2 * 60)) \
    CONVEYOR_FOREMAN_ASK="cat $T/$1.json" bash "$SRC/watch-conveyor.sh" --once 2>> "$T/$1.err" && cat "$T/$1.fd"/pending/*.wake > "$T/$1.wake"
}
has() { grep -qF -- "$2" "$T/$1.wake"; } # <repo> <text>
HEALTH='{time: $at, loop: true, gh: true, blocked: [], waiting: [], stuck: [], pushFailingSince: null, waitingOnCard: []}'

# A card in mainred.sh mainwait() since $AT, its main-red fix card open in its fix step.
fixture main "$(jq -cn --arg at "$AT" '{queue: {next: []}, health: '"$HEALTH"', belt: [
  {card: "c44", issue: 44, step: "tests", live: {action: "waiting for main to change: serve fail on main at 0123456789ab too", at: $at}},
  {card: "cred", issue: 0, name: "Main is red (0123456789ab)", step: "fix", landed: false, live: {action: "Bash: npm test", at: $at}}]}')" '{}'
check 'a wait under 10 minutes gives no wake' nope poll main 9
check 'a wait of 10 minutes gives a wake' poll main 10
check 'the wake names the card, what it waits on and the main-red card with its step and last action' \
  has main 'main: #44 has waited 10 minutes on main to change; main-red fix card Main is red (0123456789ab) (at fix, last action: Bash: npm test); serve fail on main at 0123456789ab too'
check 'the wake is one line for the one card' test "$(grep -c '#44' "$T/main.wake")" = 2
check 'the same wait a poll later gives no second wake' nope poll main 11
check 'the same wait 20 minutes on gives "still waiting"' poll main 20
check 'its line says still waiting' has main 'main: #44 is still waiting, 20 minutes now, on main to change'
check 'the still-waiting wake is not repeated' nope poll main 25

# Bug: the wake called every named card a main-red fix card, so a card waiting for main named a blocked review
# follow-up (health blocked) and an open Tests page card (belt) as main's fix. Only "Main is red (<commit>)" is one,
# and a blocked one (health blocked, not on the belt) is still named.
fixture follow "$(jq -cn --arg at "$AT" '{queue: {next: []}, health: ('"$HEALTH"' | .blocked = [{card: "cfu", issue: 0, name: "Review follow-up of #7", reason: "review failed", since: $at},
  {card: "cmr", issue: 0, name: "Main is red (fedcba987654)", reason: "tests failed", since: $at}]), belt: [
  {card: "c45", issue: 45, step: "tests", live: {action: "waiting for main to change: serve fail on main at 0123456789ab too", at: $at}},
  {card: "ctp", issue: 0, name: "Tests page: a.test.sh", step: "build", landed: false, live: null}]}')" '{}'
check 'a wait for main beside a blocked follow-up and a Tests page card wakes' poll follow 10
check 'its line names the blocked main-red fix card only, not the follow-up nor the Tests page card' \
  has follow 'follow: #45 has waited 10 minutes on main to change; main-red fix card Main is red (fedcba987654) (blocked: tests failed); serve fail on main at 0123456789ab too'
# Only #45's wait line: the wake also holds the blocked follow-up's own "is blocked" line, which is right.
check 'the wait line names neither the follow-up nor the Tests page card' \
  nope grep -qE '#45 has waited .*(Review follow-up|Tests page)' "$T/follow.wake"

# Bug (#1813): with the fix card for main's failing test held for the owner (a Tests page card of the queue), every
# wake of a card waiting for main said "no main-red fix card is open" for hours. The held card whose test file fails
# there is named; a held card of another file, a held one of no file and an unheld one of that file are not.
# Bug: the wake put the held cards after the failing cases and kept its first 600 characters, so a real list of
# 1,741 characters cut them out. Here src/a.test.ts fails 60 cases, about 1,600 characters.
CASES=$(seq -f 'case %02g of the long list' 60 | paste -sd, - | sed 's/,/, /g')
fixture held "$(jq -cn --arg at "$AT" --arg cases "$CASES" '{health: '"$HEALTH"', belt: [
  {card: "c46", issue: 46, step: "tests", live: {action: "waiting for main to change: src/a.test.ts: \($cases), src/b.test.ts fail on main at 0123456789ab too", at: $at}}],
  queue: {next: [], cards: [{card: "cheld", held: true, file: "src/a.test.ts"}, {card: "cother", held: true, file: "src/a.test.tsx"},
    {card: "cnofile", held: true, file: null}, {card: "cfree", held: false, file: "src/b.test.ts"}, {card: "cheldb", held: true, file: "src/b.test.ts"}]}}')" '{}'
check 'a wait for main beside a held fix card wakes' poll held 10
check 'its line names each held card of a failing test file in place of "no main-red fix card is open", before the long case list' \
  has held 'held: #46 has waited 10 minutes on main to change; fix card cheld is held for the owner; fix card cheldb is held for the owner; src/a.test.ts: case 01 of the long list, '
check 'the wait line names no held card of another file or of no file, and no unheld card' \
  nope grep -qE '#46 has waited .*(cother|cnofile|cfree|no main-red fix card is open)' "$T/held.wake"
# Bug: the cut to 600 characters took the whole line, so ten held fix cards of real card ids (over 600 characters of
# their own) lost the last ids before the case list began. Each id is named; only the case list is cut.
TEN=$(for i in $(seq -w 1 10); do printf '{"card": "c20261127T1024%s-conveyor-belt-0", "held": true, "file": "src/a.test.ts"},' "$i"; done)
fixture ten "$(jq -cn --arg at "$AT" --arg cases "$CASES" '{health: '"$HEALTH"', belt: [
  {card: "c47", issue: 47, step: "tests", live: {action: "waiting for main to change: src/a.test.ts: \($cases) fail on main at 0123456789ab too", at: $at}}],
  queue: {next: [], cards: ['"${TEN%,}"']}}')" '{}'
check 'a wait for main beside ten held fix cards wakes' poll ten 10
# Bug caught (review F2): checking the tenth id alone passed a wake that dropped any of the first nine; the line must
# hold all ten, in order, after the wait.
TENHELD=$(for i in $(seq -w 1 10); do printf 'fix card c20261127T1024%s-conveyor-belt-0 is held for the owner; ' "$i"; done)
check 'its line names all ten held fix cards, the first nine and the tenth' has ten "ten: #47 has waited 10 minutes on main to change; ${TENHELD%; }"
check 'the case list that does not fit in 600 characters is cut' nope grep -qF 'case 01 of the long list' "$T/ten.wake"

# A card waiting at its claim on a same-file card (health waitingOnCard) since $AT, that card in review; the belt's
# pack sets foreman.waitWake to 5 minutes, which the snapshot gives (the belt may be on another host, its pack not
# on this machine: the pack here sets none).
fixture card "$(jq -cn --arg at "$AT" '{waitWake: 5, queue: {next: []}, health: ('"$HEALTH"' | .waitingOnCard = [{card: "c50", issue: 50, since: $at, waitsOn: {card: "c51", issue: 51, state: "review"}}]),
  belt: [{card: "c50", issue: 50, step: "waiting", live: null}, {card: "c51", issue: 51, step: "review", live: {action: "codex review round 2", at: $at}}]}')" '{}'
check 'a wait under the pack'"'"'s waitWake gives no wake' nope poll card 4
check 'a card waiting the pack'"'"'s waitWake on another card wakes' poll card 5
check 'its line names that card, its step and its last action' has card 'card: #50 has waited 5 minutes on #51 (at review, last action: codex review round 2)'

# Bug (#1946): a card waiting on a card that still moved (a long review, a build with new actions each minute) woke the
# Foreman after waitWake minutes all the same, and it had nothing to fix. Now a wait on another card wakes only when that
# card stopped moving: its last action (the newer of its belt live.at, when the step began, and live.lastOutputAt, its
# last output) waitWake minutes old (the default 10 here), blocked (health blocked, off the belt) or gone from the belt.
# c70 is a review that began 12 minutes ago and took a new action 2 minutes ago (bug: reading live.at alone woke on it).
# One with no readable time cannot be shown to have stopped, and does not wake. Each card here has waited 12 minutes at the poll.
fixture moving "$(jq -cn --arg at "$AT" --arg new 2026-11-17T08:10:00Z '{queue: {next: []}, health: ('"$HEALTH"' | .waitingOnCard = [
    {card: "c60", issue: 60, since: $at, waitsOn: {card: "c70", issue: 70, state: "review"}},
    {card: "c61", issue: 61, since: $at, waitsOn: {card: "c71", issue: 71, state: "build"}},
    {card: "c62", issue: 62, since: $at, waitsOn: {card: "c72", issue: 72, state: "blocked"}},
    {card: "c63", issue: 63, since: $at, waitsOn: {card: "c73", issue: 73, state: "build"}},
    {card: "c64", issue: 64, since: $at, waitsOn: {card: "c74", issue: 74, state: "build"}},
    {card: "c65", issue: 65, since: $at, waitsOn: {card: "c75", issue: 75, state: "gone"}},
    {card: "c66", issue: 66, since: $at, waitsOn: {card: "c76", issue: 76, state: "landing"}},
    {card: "c67", issue: 67, since: $at, waitsOn: {card: "c77", issue: 77, state: "landing"}}]
  | .blocked = [{card: "c72", issue: 72, reason: "review failed", since: $at}]), belt: [
  {card: "c70", issue: 70, step: "review", live: {action: "codex review round 3", at: $at, lastOutputAt: $new}},
  {card: "c71", issue: 71, step: "build", live: {action: "Bash: npm test", at: $at, lastOutputAt: $at}},
  {card: "c73", issue: 73, step: "build", live: null},
  {card: "c74", issue: 74, step: "build", live: {action: "Bash: make", at: "not a time"}},
  {card: "c76", issue: 76, step: "landing", live: {action: "waiting for the release of 1.2.0: no card lands on main until it ends", at: $at, lastOutputAt: $new}},
  {card: "c77", issue: 77, step: "landing", live: {action: "queued for the next batch: card c78 has the landing turn", at: $at, lastOutputAt: $new}}]}')" '{}'
check 'a 12-minute wait beside cards that moved and stopped wakes' poll moving 12
check 'no wake for the wait on a card whose last action is 2 minutes old' nope grep -qF '#60 ' "$T/moving.wake"
check 'the wait on a card whose last action is 12 minutes old wakes' has moving 'moving: #61 has waited 12 minutes on #71 (at build, last action: Bash: npm test)'
check 'the wait on a blocked card wakes' has moving 'moving: #62 has waited 12 minutes on #72 (blocked: review failed)'
check 'no wake for the wait on a card with no last action' nope grep -qF '#63 ' "$T/moving.wake"
check 'no wake for the wait on a card whose last action time does not read' nope grep -qF '#64 ' "$T/moving.wake"
check 'the wait on a card gone from the belt wakes' has moving 'moving: #65 has waited 12 minutes on #75 (gone)'
# Bug (E3): an engine wait (push.sh releasewait(), claim.sh's landing turn) rewrites its live record each poll, so its
# lastOutputAt is 2 minutes old while it has taken no new action for 12: reading that heartbeat held these wakes.
check 'the wait on a card held 12 minutes in an engine wait with a fresh heartbeat wakes' has moving 'moving: #66 has waited 12 minutes on #76 (at landing, last action: waiting for the release of 1.2.0'
check 'the wait on a card queued 12 minutes for the next batch with a fresh heartbeat wakes' has moving 'moving: #67 has waited 12 minutes on #77 (at landing, last action: queued for the next batch'

[ "$fails" = 0 ] || { cat "$T"/*.err >&2; exit 1; }
echo "ok watch-wait" # the pass of the case its FAIL lines name, as the main-red proof reads it
