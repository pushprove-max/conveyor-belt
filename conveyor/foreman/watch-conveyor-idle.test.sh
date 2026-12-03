#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's Conveyor watcher, watch-conveyor.sh, between two polls while the Board is idle (issue 2673): it polls
# every 600 s while the idle.json of the Board installed here says idle, and every 60 s from the tick after it clears.
# The watcher's main loop runs here, not --once: the wait between two polls is that loop's, and --once ends before it.
# sleep is an exported function, so the watcher's 60 s ticks take no time: each is logged, and the last stops the
# watcher. idle (the flag's reader, shared with the Board) has its own cases in dashboard-idle.test.sh.
# Each case has a fixture of its own: the Board's job (as dashboard.sh --install writes it) is installed for the
# project alpha, and the Foreman runs in the project beta, so the flag is in alpha's state folder only. The two cases
# run side by side. conveyor/foreman/ is outside the area map: .conveyor/test-links.json links watch-conveyor.sh,
# pollwait.sh, dashboard_service.sh and board-open.sh to this file.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(cd "$SRC/../.." && pwd -P)
. "$ROOT/.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_SESSION_PID CONVEYOR_FOREMAN_NOW CONVEYOR_DASHBOARD_DIR \
  CLAUDE_PROJECT_DIR XDG_CONFIG_HOME XDG_DATA_HOME
# The shapes dashboard_stream.py's idle_doc writes.
IDLE='{"idle":true,"since":"2027-01-15T08:05:00Z"}'
printf '%s\n' '{"idle":false,"since":"2027-01-15T08:06:00Z"}' > "$T/awake.json"
# A snapshot with a card on the belt and nothing to report: each poll gives no wake, so the loop goes on.
jq -cn '{belt: [{card: "x"}], queue: {next: []}, health: {time: "2026-11-20T12:00:00Z", loop: true, gh: true,
  ghReached: true, state: "running", stuck: [], waiting: [], blocked: []}}' > "$T/snap"

# fixture <case>: $T/<case>: home/ with the host file (alpha and beta) and the Board's job for alpha, the checkouts
# alpha/ and beta/, and the Foreman's folder foreman/; BOARD_<case> is alpha's Board folder, with the idle flag set.
fixture() {
  local c=$T/$1 s=$ROOT/.claude/scripts/dashboard.sh d
  mkdir -p "$c/home/.config/conveyor" "$c/foreman" && jq -n --arg a "$c/alpha" --arg b "$c/beta" \
    '{records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}]}' > "$c/home/.config/conveyor/host.json" || return 1
  for d in alpha beta; do git init -q "$c/$d" && mkdir -p "$c/$d/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$c/$d/.conveyor/project.json" || return 1; done
  if [ "$(uname -s)" = Darwin ]; then
    mkdir -p "$c/home/Library/LaunchAgents" && printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' "<plist version=\"1.0\"><dict><key>ProgramArguments</key><array><string>/bin/bash</string><string>$s</string><string>--loop</string></array><key>EnvironmentVariables</key><dict><key>CONVEYOR_MAIN</key><string>$c/alpha</string></dict></dict></plist>" > "$c/home/Library/LaunchAgents/com.conveyor.dashboard.plist" || return 1
  else
    mkdir -p "$c/home/.config/systemd/user" && printf '%s\n' "ExecStart=\"/bin/bash\" \"$s\" --loop" "Environment=\"CONVEYOR_MAIN=$c/alpha\"" > "$c/home/.config/systemd/user/dashboard.service" || return 1
  fi
  d=$(HOME=$c/home CONVEYOR_MAIN=$c/alpha bash "$ROOT/conveyor/conveyor.sh" state-dir) && [ -n "$d" ] && mkdir -p "$d/dashboard" \
    && printf '%s\n' "$IDLE" > "$d/dashboard/idle.json" && printf -v "BOARD_$1" '%s' "$d/dashboard"
}
BOARD_cadence='' BOARD_gap=''
fixture cadence && fixture gap || { echo "FAIL [watch-conveyor-idle]: the fixture was not made" >&2; exit 1; }
export AWAKEF=$T/awake.json
# Each 60 s tick: "t" in SEQ (with the outage's failed polls, the third word of DOWN, when DOWN is set); at tick CLEAR
# the feed clears the flag in BOARD; at each tick of AGE the outage's last failed poll is made 1000 s older, as if that
# much time went by; at tick STOP the watcher is stopped. $$ in the background sleep's subshell is the watcher's own.
sleep() {
  [ "$1" = 60 ] || return 0
  local n f l c
  echo t >> "$SEQ"; n=$(grep -c '^t$' "$SEQ")
  [ -z "${DOWN:-}" ] || { read -r f l c < "$DOWN"; echo "$c" >> "$SEQ.fails"; }
  [[ " ${AGE:-} " != *" $n "* ]] || echo "$f $((l - 1000)) $c" > "$DOWN"
  [ "$n" -ne "$CLEAR" ] || cat "$AWAKEF" > "$BOARD/idle.json"
  [ "$n" -lt "$STOP" ] || kill -TERM $$
}
export -f sleep
# watch <case> <ask> [VAR=value ...]: the watcher's loop for beta, in <case>'s fixture, until its sleep stops it.
watch() {
  local c=$T/$1
  env HOME="$c/home" CONVEYOR_FOREMAN_DIR="$c/foreman" CONVEYOR_MAIN="$c/beta" CLAUDE_CONFIG_DIR="$c/cc" SEQ="$c/seq" \
    CONVEYOR_FOREMAN_ASK="$2" "${@:3}" timeout "$(loadlimit 50)" bash "$SRC/watch-conveyor.sh" 2> "$c/err"
  echo "$?" > "$c/rc"
}
fails=0
fail() { echo "FAIL [watch-conveyor-idle]: $*" >&2; fails=$((fails + 1)); }

# Case cadence. Bug caught: the watcher slept a fixed 60 s, so an empty belt cost an ssh poll a minute; or it read the
# flag in its own project's state folder (beta), not the installed Board's (alpha); or it slowed with no tie to the
# flag, so a card change after the flag cleared waited up to 600 s; or it renewed the Foreman's notes only at a poll,
# so a live Foreman's note (a 300 s lease) lapsed during a 600 s wait. The Foreman holds the role, its Claude process
# (this test's) runs that session, and it wrote a note in beta: each renewal is an ask, "n" in SEQ; a poll's is "p".
sid=11111111-2222-3333-4444-555555555555 C=$T/cadence
mkdir -p "$C/cc/sessions" && echo "$sid 1" > "$C/foreman/session" && printf '%s\n' "$sid" beta > "$C/foreman/noted" \
  && echo "$$" > "$C/foreman/claude.pid" && jq -n --arg s "$sid" '{sessionId: $s}' > "$C/cc/sessions/$$.json" || fail "the cadence fixture was not made"
watch cadence "case \$CONVEYOR_CMD in *renew*) echo n >> $C/seq ;; *) echo p >> $C/seq; cat $T/snap ;; esac" \
  BOARD="$BOARD_cadence" CLEAR=23 STOP=25 &
# Case gap. Bug caught: "polls in a row" stayed polls under 180 s apart, so with 600 s polls while idle an outage's
# failed polls never counted in a row; or the gap was timed by the clock, so a machine asleep during a 60 s wait made
# failed polls hours apart count in a row. Each read fails; the 600 s wait ends at tick 10, where the flag clears.
watch gap 'exit 1' BOARD="$BOARD_gap" DOWN="$T/gap/foreman/conveyor-down-beta.txt" AGE='10 11' CLEAR=10 STOP=12 &
wait

# The cadence: polls 600 s apart twice while idle, the notes renewed at each tick; the flag clears at the third tick of
# the third wait, which ends there, and the next wait is one 60 s tick.
idle10="$(printf 't n %.0s' {1..9})t "
want="n p $idle10""n p $idle10""n p t n t n t n p t n p t"
got=$(paste -sd' ' "$C/seq")
[ "$(cat "$C/rc")" = 143 ] && [ "$got" = "$want" ] \
  || fail "cadence: given $IDLE in alpha's Board folder $BOARD_cadence, cleared at tick 23, and a live note in beta, the polls (p), renewals (n) and ticks (t) were '$got', not '$want' (exit $(cat "$C/rc")): $(cat "$C/err")"
# The gap: the outage's count of failed polls at ticks 11 and 12, each after a poll whose last failed poll was 1000 s
# before: 2 after the 600 s wait (in a row), 1 after the 60 s one (a new outage).
got=$(sed -n '11,12p' "$T/gap/seq.fails" | paste -sd' ')
[ "$(cat "$T/gap/rc")" = 143 ] && [ "$got" = '2 1' ] \
  || fail "gap: given $IDLE cleared at tick 10 and the last failed poll made 1000 s older at ticks 10 and 11, the failed-poll counts at ticks 11 and 12 were '$got', not '2 1' (exit $(cat "$T/gap/rc")): $(cat "$T/gap/err")"
[ "$fails" = 0 ] || exit 1
echo "ok watch-conveyor-idle"
