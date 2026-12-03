#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Board opens when `foreman.sh claim` makes a session the Foreman (board_open, .claude/hooks/lib/board-open.sh,
# the check and opener the SessionStart hook uses too; its own cases are in .claude/hooks/__tests__/board-open.test.sh).
# Bug (#106): only a fresh session start opened the Board, so an owner who starts the Foreman by claiming it in a
# running session never saw it open. No browser: open and xdg-open are stubs that record what they were asked to open.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
. "$SRC/../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
. "$SRC/../tests/wait.sh"
B=$(mktemp -d) || exit 1
LSN=''
trap 'kill $LSN $(cat "$B"/*/server 2>/dev/null) 2>/dev/null; rm -rf "$B"' EXIT
cd "$B" || exit 1
# A card session runs with CLAUDE_CODE_PROMPT_CACHE_TTL=5m (card-settings.json): the claim would print its cache
# warning as line 2, where t_down and t_fresh read the Board line.
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_CARD CONVEYOR_LANE CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR CLAUDE_PLUGIN_OPTION_boardAutoOpen CLAUDE_CODE_PROMPT_CACHE_TTL
# Records cannot be asked here: the live summary says so, which the claim's context prints all the same.
export CONVEYOR_FOREMAN_ASK='exit 3'
mkdir -p "$B/bin"
for o in open xdg-open; do printf '#!/usr/bin/env bash\necho "$1" >> "$OPENED"\n' > "$B/bin/$o"; chmod +x "$B/bin/$o"; done
export PATH=$B/bin:$PATH
free_port() { python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# One Board for every case: the Board's own page server, on its own virtualenv, with its login store and certificate
# here (the cases' CONVEYOR_DASHBOARD_AUTH), so board_open's check passes only for it.
PY=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
export CONVEYOR_DASHBOARD_AUTH=$B/auth/dashboard-auth.json
mkdir -p "$B/auth" "$B/out" && cp "$SRC/../../.claude/dashboard/login.html" "$B/out/" || exit 1
"$PY" "$SRC/../../.claude/scripts/dashboard_server.py" make-cert >/dev/null || exit 1
PORT=$(free_port)
"$PY" "$SRC/../../.claude/scripts/dashboard_server.py" "$PORT" "$B/out" 2>/dev/null & LSN=$!
WAIT_CEILING=$(loadlimit 20) wait_until 'curl -sk -o /dev/null "https://127.0.0.1:$PORT/login"' || exit 1
export CONVEYOR_DASHBOARD_PORT=$PORT

# fixture <case>: a project alpha and its Foreman's folder; what the stub opener is asked to open goes to $OPENED.
fixture() {
  T=$B/$1 CASE=$1
  export HOME=$T/home XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate OPENED=$T/opened
  M=$T/alpha FD=$T/foreman
  export CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M
  mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" "$FD" && git init -q "$M" && mkdir -p "$M/.conveyor" \
    && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the fixture was not made"
}
fail() { echo "FAIL [board-open-$CASE]: $*" >&2; exit 1; }
opened() { cat "$OPENED" 2>/dev/null; }
# settle: time for an opener that a claim wrongly started to record its tab, before a case checks that none did.
settle() { sleep 0.5; } # sleep: nothing is expected to happen; this lets a wrong open show

# A claim opens the Board once, on localhost, and its first line is still the claim's.
t_once() {
  fixture once
  out=$(bash "$SRC/foreman.sh" claim s1) || fail "the claim failed: $out"
  [ "$(head -n 1 <<<"$out")" = "This session is now the Foreman: its watchers start at the end of this turn." ] \
    || fail "the claim's first line is not the claim: $out"
  wait_until '[ -s "$OPENED" ]' || fail "the claim did not open the Board"
  settle
  [ "$(opened)" = "https://localhost:$PORT/" ] || fail "the claim did not open the Board once, on localhost: $(opened)"
}
# A second claim by the session that already holds the role opens no second tab.
t_again() {
  fixture again
  bash "$SRC/foreman.sh" claim s1 > /dev/null || fail "the claim failed"
  wait_until '[ -s "$OPENED" ]' || fail "the first claim did not open the Board"
  bash "$SRC/foreman.sh" claim s1 > /dev/null || fail "the repeated claim failed"
  settle
  [ "$(opened)" = "https://localhost:$PORT/" ] || fail "the repeated claim opened another tab: $(opened)"
}
# The plugin option boardAutoOpen false: the claim opens nothing.
t_off() {
  fixture off
  out=$(CLAUDE_PLUGIN_OPTION_boardAutoOpen=false bash "$SRC/foreman.sh" claim s1) || fail "the claim failed: $out"
  settle
  [ -z "$(opened)" ] || fail "the option off still opened the Board: $(opened)"
  ! grep -qF 'the Board is not running' <<<"$out" || fail "the option off still checked the Board: $out"
}
# No Board on the port: the claim says so in one line, starts the Board from the project's checkout (the owner's rule
# for #106: started first, then opened), opens it once it answers, and the session is the Foreman all the same.
# Bug: the claim only said the Board was not running, so the owner still saw no Board. The start is a stub that
# records where it ran and serves the Board's own page on the port, as `conveyor.sh board` would.
t_down() {
  fixture down
  local dead; dead=$(free_port)
  export CONVEYOR_BOARD_START_CMD="pwd -P > '$T/started'; '$PY' '$SRC/../../.claude/scripts/dashboard_server.py' $dead '$B/out' >/dev/null 2>&1 & echo \$! > '$T/server'"
  out=$(CONVEYOR_DASHBOARD_PORT=$dead bash "$SRC/foreman.sh" claim s1) || fail "the claim with no Board failed: $out"
  [[ $(sed -n 2p <<<"$out") == "conveyor: the Board is not running (nothing serves https://localhost:$dead/), so conveyor.sh board starts it; it opens when it answers (the start's output: "*")" ]] \
    || fail "the claim does not say in one line that the Board is not running and is started: $out"
  [ "$(cut -d' ' -f1 "$FD/session")" = s1 ] || fail "the claim with no Board did not mark the session: $(cat "$FD/session")"
  WAIT_CEILING=$(loadlimit 30) wait_until '[ -s "$OPENED" ]' || fail "the started Board was not opened"
  kill "$(cat "$T/server")" 2>/dev/null
  [ "$(cat "$T/started")" = "$(cd "$M" && pwd -P)" ] || fail "the Board was not started from the project's checkout: $(cat "$T/started")"
  [ "$(opened)" = "https://localhost:$dead/" ] || fail "the started Board did not open once, on localhost: $(opened)"
}

# A fresh install: no certificate yet (its own login store's folder has no dashboard-tls) and no Board. Bug caught
# (#183): curl 8.18 takes a --cacert file that does not exist for a usage error (exit 2, not 7), so the claim gave
# "nothing serves ... not opened" and never started the Board. The start makes the certificate there, then serves.
t_fresh() {
  fixture fresh
  local dead; dead=$(free_port)
  export CONVEYOR_DASHBOARD_AUTH=$T/auth/dashboard-auth.json; mkdir -p "$T/auth"
  export CONVEYOR_BOARD_START_CMD="'$PY' '$SRC/../../.claude/scripts/dashboard_server.py' make-cert >/dev/null && { '$PY' '$SRC/../../.claude/scripts/dashboard_server.py' $dead '$B/out' >/dev/null 2>&1 & echo \$! > '$T/server'; }"
  out=$(CONVEYOR_DASHBOARD_PORT=$dead bash "$SRC/foreman.sh" claim s1) || fail "the claim on a fresh install failed: $out"
  [[ $(sed -n 2p <<<"$out") == "conveyor: the Board is not running (nothing serves https://localhost:$dead/), so conveyor.sh board starts it; it opens when it answers (the start's output: "*")" ]] \
    || fail "the claim on a fresh install did not start the Board: $out"
  WAIT_CEILING=$(loadlimit 30) wait_until '[ -s "$OPENED" ]' || fail "the Board started on a fresh install was not opened"
  settle
  kill "$(cat "$T/server")" 2>/dev/null
  [ "$(opened)" = "https://localhost:$dead/" ] || fail "the Board started on a fresh install did not open once, on localhost: $(opened)"
}

# The live summary a claim prints while the Board is being started in the background ends, and says "wait: pid N is
# not a child of this shell" at most once. Bug (#1239): the claim's context runs the live summary in a subshell that
# inherits the claim's background start, and its bare `wait` then looped on that line for ever and wrote gigabytes.
# The limit is a timeout, so a loop ends the case; the stderr is cut to 100 lines, so a loop cannot fill the disk.
t_live() {
  fixture live
  local dead rc n; dead=$(free_port)
  export CONVEYOR_BOARD_START_CMD=true
  CONVEYOR_DASHBOARD_PORT=$dead timeout "$(loadlimit 20)" bash "$SRC/foreman.sh" claim s1 2>&1 >"$T/live.out" | head -n 100 > "$T/live.err"; rc=${PIPESTATUS[0]}
  [ "$rc" = 0 ] || fail "the claim with its live summary did not end within its $(loadlimit 20) s limit (20 s times the load factor $CASE_LOAD) (status $rc): $(head -c 400 "$T/live.err")"
  n=$(grep -c 'is not a child of this shell' "$T/live.err")
  [ "$n" -le 1 ] || fail "the live summary printed the wait line $n times: $(head -c 400 "$T/live.err")"
  grep -q '^# Live summary' "$T/live.out" || fail "the claim did not print the live summary: $(head -c 400 "$T/live.out")"
}

# as_cc <session id>: this case's shell stands for the Claude Code process: its sessions/<pid>.json names that
# session, as Claude Code writes it. Call it directly, not in $( ): $BASHPID must be the case's own shell, read before
# the redirect, which jq's own process expands.
as_cc() {
  local p=$BASHPID
  mkdir -p "$HOME/.claude/sessions" && jq -cn --argjson p "$p" --arg s "$1" '{pid: $p, sessionId: $s, kind: "interactive"}' \
    > "$HOME/.claude/sessions/$p.json"
}
# hook <source> <session id>: the SessionStart hook board-open.sh, as Claude Code runs it in the project.
hook() {
  jq -cn --arg src "$1" --arg s "$2" --arg m "$M" '{hook_event_name: "SessionStart", session_id: $s, source: $src, cwd: $m}' \
    | CLAUDE_PROJECT_DIR=$M bash "$SRC/../../.claude/hooks/board-open.sh"
}
REC=conveyor/state/board-opened
# Bug (#1787): a /clear gives the session a new id in the same Claude Code process, so a claim after it compared the
# new id with the old mark and opened another tab after every /clear. The Board opens at most once per Claude Code
# process: a fresh start opens it; a /clear start, the Foreman's start after it and a claim by the new id open nothing.
t_clear() {
  fixture clear
  as_cc s1
  out=$(hook startup s1) || fail "the fresh start failed: $out"
  # A wait, not a direct check: the hook returns before its background check of the port runs the opener.
  wait_until '[ -s "$OPENED" ]' || fail "the fresh start did not open the Board"
  grep -qE "^$BASHPID [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z\$" "$M/$REC" || fail "the open was not recorded for pid $BASHPID: $(cat "$M/$REC" 2>&1)"
  as_cc s2
  out=$(hook clear s2) || fail "the /clear start failed: $out"
  jq -cn '{session_id: "s2", source: "clear", transcript_path: ""}' | bash "$SRC/foreman.sh" start > /dev/null || fail "foreman.sh start after /clear failed"
  out=$(bash "$SRC/foreman.sh" claim s2) || fail "the claim after /clear failed: $out"
  settle
  [ "$(opened)" = "https://localhost:$PORT/" ] || fail "a /clear, start or claim in the same process opened another tab: $(opened)"
  [ "$(wc -l < "$M/$REC")" = 1 ] || fail "a skipped open was recorded: $(cat "$M/$REC")"
}
# Another Claude Code process (another pid) opens the Board once again, and the record keeps the 20 newest lines.
t_proc() {
  fixture proc
  mkdir -p "$M/conveyor/state" && for i in $(seq 1 25); do echo "99999$i 2026-01-01T00:00:00Z"; done > "$M/$REC"
  as_cc s1
  hook startup s1 > /dev/null || fail "the first process's start failed"
  # Waits, not direct checks: each hook returns before its background check of the port runs the opener.
  wait_until '[ -s "$OPENED" ]' || fail "the first process's start did not open the Board"
  ( as_cc s9; hook startup s9 > /dev/null; echo "$BASHPID" > "$T/other" ) || fail "the second process's start failed"
  wait_until '[ "$(wc -l < "$OPENED")" = 2 ]' || fail "a start in another Claude Code process did not open the Board again: $(opened)"
  [ "$(wc -l < "$M/$REC")" = 20 ] || fail "the record does not keep the 20 newest lines: $(wc -l < "$M/$REC")"
  [ "$(tail -n 1 "$M/$REC" | cut -d' ' -f1)" = "$(cat "$T/other")" ] || fail "the newest line is not the second process's: $(tail -n 2 "$M/$REC")"
}
# No Claude Code process found (a call from a shell): the Board opens as before and no line is written.
t_shell() {
  fixture shell
  out=$(hook startup s1) || fail "the start failed: $out"
  # A wait, not a direct check: the hook returns before its background check of the port runs the opener.
  wait_until '[ -s "$OPENED" ]' || fail "a start with no Claude Code process did not open the Board"
  [ ! -e "$M/$REC" ] || fail "a start with no Claude Code process wrote the record: $(cat "$M/$REC")"
}
# Customize's Open at start set to Off (open.json in the Board's folder, which the Board's server writes): a fresh
# start opens nothing and says nothing. Bug it catches: the choice saved on the server but never read by board_open.
# Bug it catches too: board_open read open.json from the calling project's state folder, so Off set on the Board that
# another project (beta) installed still opened that Board from a session in alpha. One Board serves the machine: its
# job (written here as `dashboard.sh --install` writes it, both the systemd unit and the launchd plist) names the folder.
t_openoff() {
  fixture openoff
  local beta=$T/beta dir=$T/beta/conveyor/state/dashboard
  local script=$SRC/../../.claude/scripts/dashboard.sh
  mkdir -p "$beta" "$dir" "$HOME/.config/systemd/user" "$HOME/Library/LaunchAgents" \
    && echo '{"openAtStart":false}' > "$dir/open.json" || fail "open.json was not written"
  printf 'ExecStart="%s" "%s" --loop\nEnvironment="CONVEYOR_MAIN=%s"\n' "$BASH" "$script" "$beta" \
    > "$HOME/.config/systemd/user/dashboard.service"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>ProgramArguments</key><array><string>%s</string><string>%s</string><string>--loop</string></array><key>EnvironmentVariables</key><dict><key>CONVEYOR_MAIN</key><string>%s</string></dict></dict></plist>\n' \
    "$BASH" "$script" "$beta" > "$HOME/Library/LaunchAgents/com.conveyor.dashboard.plist"
  as_cc s1
  out=$(hook startup s1) || fail "the start failed: $out"
  settle
  [ -z "$(opened)" ] || fail "Open at start Off still opened the Board: $(opened)"
  [ -z "$out" ] || fail "Open at start Off still said something: $out"
}
# Two Claude Code starts at once keep both lines of the record. What must stay true: a start's copy of the record and
# its replace are one step, so another start's line written between them is kept. The other writer is a second real
# hook start. The first start is paused at the weak point, in the date call between its copy and its replace (a date
# stub), until the second start's own date call comes, or for a second when it is held back by the lock. Bug it
# catches: both copied the old record, the last replace dropped the other's pid, and a claim in that process then
# opened a second tab.
t_race() {
  fixture race
  local real; real=$(command -v date)
  mkdir -p "$T/slow" && cat > "$T/slow/date" <<EOF || fail "the date stub was not written"
#!/usr/bin/env bash
if [ "\$*" = "-u +%Y-%m-%dT%H:%M:%SZ" ]; then
  if [ -n "\${PAUSE:-}" ]; then
    : > "$T/a-paused"
    for _ in \$(seq 20); do [ -e "$T/b-dated" ] && break; sleep 0.05; done # sleep: holds the first start at the weak point
  else
    : > "$T/b-dated"
  fi
fi
exec "$real" "\$@"
EOF
  chmod +x "$T/slow/date"
  ( as_cc a; echo "$BASHPID" > "$T/a"; PATH=$T/slow:$PATH PAUSE=1 hook startup a > /dev/null ) & local ap=$!
  # A wait, not a direct check: the first start runs in the background so the second can run while it is paused.
  wait_until '[ -e "$T/a-paused" ]' || fail "the first start did not reach its write of the record"
  ( as_cc b; echo "$BASHPID" > "$T/b"; PATH=$T/slow:$PATH hook startup b > /dev/null ) || fail "the second start failed"
  wait "$ap" || fail "the first start failed"
  local p
  for p in "$(cat "$T/a")" "$(cat "$T/b")"; do
    grep -q "^$p " "$M/$REC" || fail "two starts at once dropped pid $p from the record: $(cat "$M/$REC")"
  done
}

# Two starts that find the same abandoned lock keep both lines of the record. What must stay true: only one start may
# break an abandoned lock, and it removes only the lock whose dead pid it read, never a lock another start took since.
# The other writer is a second real hook start. The first start (b) is paused at the weak point, after its second read
# of the dead pid (a cat stub), until the breaker's flock has refused the second (a) (a flock stub that notes a refusal
# only once the real flock returned it) or a holds the lock (its date call), or for 2 s: so with no refusal, a has
# taken the lock over before b goes on. a is paused in its date call until b acts again (b's date call or a later
# read), or for 3 s. Bug it catches: both passed the dead-pid checks, b removed the lock a took over, both copied the old record, and
# the last replace dropped a's pid, so a claim in that process opened a second tab.
t_stale() {
  fixture stale
  local rcat rdate rflock dead; rcat=$(command -v cat); rdate=$(command -v date); rflock=$(command -v flock)
  dead=$(bash -c 'echo $$')
  mkdir -p "$M/$REC.lock" && echo "$dead" > "$M/$REC.lock/pid" || fail "the abandoned lock was not made"
  mkdir -p "$T/slow" && cat > "$T/slow/cat" <<EOF && cat > "$T/slow/date" <<EOF2 && cat > "$T/slow/flock" <<EOF3 \
    || fail "the stubs were not written"
#!/usr/bin/env bash
if [ -n "\${PAUSE:-}" ] && [ "\$*" = "$M/$REC.lock/pid" ]; then
  if [ ! -e "$T/b-read" ]; then : > "$T/b-read"
  elif [ ! -e "$T/b-reread" ]; then
    "$rcat" "\$@"; : > "$T/b-reread"
    for _ in \$(seq 40); do [ -e "$T/a-refused" ] || [ -e "$T/a-in" ] && break; sleep 0.05; done # sleep: holds b
    exit 0
  else : > "$T/b-acted"
  fi
fi
exec "$rcat" "\$@"
EOF
#!/usr/bin/env bash
if [ "\$*" = "-u +%Y-%m-%dT%H:%M:%SZ" ] && [ -z "\${PAUSE:-}" ]; then
  : > "$T/a-in"
  for _ in \$(seq 60); do [ -e "$T/b-acted" ] && break; sleep 0.05; done # sleep: holds a inside the lock it took
elif [ "\$*" = "-u +%Y-%m-%dT%H:%M:%SZ" ]; then
  : > "$T/b-acted"
fi
exec "$rdate" "\$@"
EOF2
#!/usr/bin/env bash
"$rflock" "\$@"; rc=\$?
[ "\$rc" = 0 ] || [ -n "\${PAUSE:-}" ] || [ "\$*" != "-n 9" ] || : > "$T/a-refused"
exit "\$rc"
EOF3
  chmod +x "$T/slow/cat" "$T/slow/date" "$T/slow/flock" || fail "the stubs were not made runnable"
  ( as_cc b; echo "$BASHPID" > "$T/b"; PATH=$T/slow:$PATH PAUSE=1 hook startup b > /dev/null ) & local bp=$!
  # A wait, not a direct check: b runs in the background so a can try the takeover while b is paused.
  wait_until '[ -e "$T/b-reread" ]' || fail "the first start did not read the abandoned lock twice"
  ( as_cc a; echo "$BASHPID" > "$T/a"; PATH=$T/slow:$PATH hook startup a > /dev/null ) || fail "the second start failed"
  wait "$bp" || fail "the first start failed"
  local p
  for p in "$(cat "$T/a")" "$(cat "$T/b")"; do
    grep -q "^$p " "$M/$REC" || fail "two starts at an abandoned lock dropped pid $p from the record: $(cat "$M/$REC")"
  done
}

# A start that died in the middle of a takeover does not leave the lock stuck: the file it held flock on stays, and
# its lock went with it. Bug it catches: a mark a dead breaker left made every later start wait out the lock and open
# the Board without recording it, so a claim in that process opened a second tab.
t_stuck() {
  fixture stuck
  local dead; dead=$(bash -c 'echo $$')
  mkdir -p "$M/$REC.lock" && echo "$dead" > "$M/$REC.lock/pid" && : > "$M/$REC.lock.break" \
    || fail "the abandoned lock with a dead breaker's flock file was not made"
  ( as_cc a; echo "$BASHPID" > "$T/a"; hook startup a > /dev/null ) || fail "the start failed"
  grep -q "^$(cat "$T/a") " "$M/$REC" 2>/dev/null \
    || fail "a start at a lock with a dead breaker's flock file did not record its pid: $(cat "$M/$REC" 2>&1)"
}

# A lock with an empty id, as a start that died in its ps call (a reboot) leaves it, is taken over. Bug it catches:
# a start skipped the takeover for a lock with no id, so every later start waited it out and opened the Board
# without recording it, and a claim in that process then opened a second tab.
t_noid() {
  fixture noid
  mkdir -p "$M/$REC.lock" && : > "$M/$REC.lock/pid" || fail "the lock with an empty id was not made"
  ( as_cc a; echo "$BASHPID" > "$T/a"; hook startup a > /dev/null ) || fail "the start failed"
  grep -q "^$(cat "$T/a") " "$M/$REC" 2>/dev/null \
    || fail "a start at a lock with an empty id did not record its pid: $(cat "$M/$REC" 2>&1)"
}

# A start that has made the lock but not yet written its id keeps it. What must stay true: no start takes over a lock
# whose taker is still writing its id. The other writer is a real start a, run while b is held in the ps call of its
# take (a ps stub). Bug it catches: once a lock with no id could be taken over, a took b's lock in that moment, and
# both wrote the record at once.
t_taking() {
  fixture taking
  local rps; rps=$(command -v ps)
  mkdir -p "$T/slow" && cat > "$T/slow/ps" <<EOF || fail "the ps stub was not written"
#!/usr/bin/env bash
if [ -n "\${PAUSE:-}" ] && [ "\$1 \$2" = "-o lstart=" ] && [ ! -e "$T/b-taking" ]; then
  : > "$T/b-taking"
  for _ in \$(seq 200); do [ -e "$T/go" ] && break; sleep 0.05; done # sleep: holds b between its mkdir and its id
fi
exec "$rps" "\$@"
EOF
  chmod +x "$T/slow/ps" || fail "the ps stub was not made runnable"
  ( as_cc b; echo "$BASHPID" > "$T/b"; PATH=$T/slow:$PATH PAUSE=1 hook startup b > /dev/null ) & local bp=$!
  # A wait, not a direct check: b runs in the background so a can act while b is held.
  wait_until '[ -e "$T/b-taking" ]' || fail "the first start did not reach the ps call of its take"
  ( as_cc a; echo "$BASHPID" > "$T/a"; hook startup a > /dev/null ) || fail "the second start failed"
  local was; was=$(cat "$M/$REC" 2>&1)
  : > "$T/go"
  wait "$bp" || fail "the first start failed"
  ! grep -q "^$(cat "$T/a") " <<<"$was" || fail "a start took over a lock whose taker was writing its id: record $was"
  grep -q "^$(cat "$T/b") " "$M/$REC" 2>/dev/null \
    || fail "the start held in its take did not record its pid: $(cat "$M/$REC" 2>&1)"
}

# A breaker killed while its mv runs never moves a lock taken after it. What must stay true: while a breaker's rename
# of the abandoned lock can still happen, no other start breaks or takes that lock. The other writer is a second real
# hook start (a). The first start (b) is stopped at the weak point: its mv (a stub) notes its parent shell and waits;
# the case kills that shell (SIGKILL, so the mv lives on). a then finds the abandoned lock with no live breaker. b's
# mv goes on once the breaker's flock has refused a (a flock stub that notes a refusal only once the real flock returned
# it) or a holds the lock (its date call), or after 3 s: so if the mv does not hold the flock, a breaks the lock and
# takes a new one before b's mv runs. a's date call waits for b's mv to end, then notes the pid the lock holds (none:
# it was moved away). Bug it catches: a took the lock over, and b's late mv moved it away while a still held it, so a
# third start could copy the record beside a.
t_late() {
  fixture late
  local rmv rdate rflock dead; rmv=$(command -v mv); rdate=$(command -v date); rflock=$(command -v flock)
  dead=$(bash -c 'echo $$')
  mkdir -p "$M/$REC.lock" && echo "$dead" > "$M/$REC.lock/pid" || fail "the abandoned lock was not made"
  mkdir -p "$T/slow" && cat > "$T/slow/mv" <<EOF && cat > "$T/slow/date" <<EOF2 && cat > "$T/slow/flock" <<EOF3 \
    || fail "the stubs were not written"
#!/usr/bin/env bash
if [ -n "\${PAUSE:-}" ] && [ "\$1" = "$M/$REC.lock" ]; then
  echo "\$PPID" > "$T/b-shell"
  for _ in \$(seq 60); do [ -e "$T/a-refused" ] || [ -e "$T/a-in" ] && break; sleep 0.05; done # sleep: holds b's mv
  "$rmv" "\$@"; rc=\$?; : > "$T/b-moved"; exit "\$rc"
fi
exec "$rmv" "\$@"
EOF
#!/usr/bin/env bash
if [ "\$*" = "-u +%Y-%m-%dT%H:%M:%SZ" ] && [ -z "\${PAUSE:-}" ]; then
  : > "$T/a-in"
  for _ in \$(seq 60); do [ -e "$T/b-moved" ] && break; sleep 0.05; done # sleep: holds a inside the lock it took
  cat "$M/$REC.lock/pid" > "$T/a-held" 2>/dev/null
fi
exec "$rdate" "\$@"
EOF2
#!/usr/bin/env bash
"$rflock" "\$@"; rc=\$?
[ "\$rc" = 0 ] || [ -n "\${PAUSE:-}" ] || [ "\$*" != "-n 9" ] || : > "$T/a-refused"
exit "\$rc"
EOF3
  chmod +x "$T/slow/mv" "$T/slow/date" "$T/slow/flock" || fail "the stubs were not made runnable"
  ( as_cc b; PATH=$T/slow:$PATH PAUSE=1 hook startup b > /dev/null ) 2>/dev/null &
  # A wait, not a direct check: b runs in the background so its shell can be killed while its mv runs.
  wait_until '[ -s "$T/b-shell" ]' || fail "the first start did not try to rename the abandoned lock"
  kill -9 "$(cat "$T/b-shell")" || fail "the first start's shell could not be killed"
  ( as_cc a; PATH=$T/slow:$PATH hook startup a > /dev/null ) || fail "the second start failed"
  [ -e "$T/b-moved" ] || fail "the killed breaker's mv never ran"
  # a is the one start left, so a lock that names a pid while a is inside it is a's own.
  [ -e "$T/a-held" ] || fail "the second start never held the lock"
  [ -n "$(cat "$T/a-held")" ] || fail "the killed breaker's late mv moved away the lock the second start held"
}
# held <case>: a real start b, held inside the lock it took (a date stub) until $T/go exists (or for 10 s). Once
# $T/reboot exists, a ps stub gives every live process a new start time, as after a reboot in which the OS gave each
# pid to a new process.
held() {
  fixture "$1"
  local rdate rps; rdate=$(command -v date); rps=$(command -v ps)
  mkdir -p "$T/slow" && cat > "$T/slow/date" <<EOF && cat > "$T/slow/ps" <<EOF2 \
    || fail "the stubs were not written"
#!/usr/bin/env bash
if [ -n "\${PAUSE:-}" ] && [ "\$*" = "-u +%Y-%m-%dT%H:%M:%SZ" ]; then
  : > "$T/b-held"
  for _ in \$(seq 200); do [ -e "$T/go" ] && break; sleep 0.05; done # sleep: holds b inside the lock it took
fi
exec "$rdate" "\$@"
EOF
#!/usr/bin/env bash
if [ -e "$T/reboot" ] && [ "\$1 \$2" = "-o lstart=" ]; then
  "$rps" "\$@" > /dev/null && echo 'Sat Nov 28 23:59:59 2026'
  exit
fi
exec "$rps" "\$@"
EOF2
  chmod +x "$T/slow/date" "$T/slow/ps" || fail "the stubs were not made runnable"
  ( as_cc b; echo "$BASHPID" > "$T/b"; PATH=$T/slow:$PATH PAUSE=1 hook startup b > /dev/null ) & bp=$!
  # A wait, not a direct check: b runs in the background so a can act while b is held.
  wait_until '[ -e "$T/b-held" ]' || fail "the first start did not reach its weak point"
}
# b's pid stays live but, after a reboot, names another process. A start a still takes the lock over and records its
# pid. Bug it catches: the live pid in the lock b holds passed as b, so no start broke the lock, each waited it out
# and opened the Board without recording it, and a claim in that process then opened a second tab.
t_reusedpid() {
  held reusedpid
  : > "$T/reboot"
  ( as_cc a; echo "$BASHPID" > "$T/a"; PATH=$T/slow:$PATH hook startup a > /dev/null ) || fail "the second start failed"
  local rec; rec=$(cat "$M/$REC" 2>&1)
  : > "$T/go"
  wait "$bp" || fail "the first start failed"
  grep -q "^$(cat "$T/a") " <<<"$rec" \
    || fail "a start at a lock that names reused pid $(cat "$T/b") did not record its pid: $rec"
}
# A start in another time zone leaves a live start's lock alone. What must stay true: only a start whose holder has
# gone may take the lock over. The other writer is a real start a in TZ=EST5, run while b (TZ=UTC0) is held inside the
# lock it took. Bug it catches: ps gave b's start time in each caller's own zone, so a saw another id, took b's live
# lock over and wrote the record while b was still writing it.
t_tz() {
  export TZ=UTC0
  held tz
  local was rec lock; was=$(cat "$M/$REC.lock/pid" 2>&1)
  ( as_cc a; echo "$BASHPID" > "$T/a"; TZ=EST5 PATH=$T/slow:$PATH hook startup a > /dev/null ) \
    || fail "the second start failed"
  rec=$(cat "$M/$REC" 2>&1) lock=$(cat "$M/$REC.lock/pid" 2>&1)
  : > "$T/go"
  wait "$bp" || fail "the first start failed"
  [ "$lock" = "$was" ] && ! grep -q "^$(cat "$T/a") " <<<"$rec" \
    || fail "a TZ=EST5 start took over the live lock ($was) of a TZ=UTC0 start: lock $lock, record $rec"
}

cases=(once again off down fresh live clear proc shell openoff race stale stuck noid taking late reusedpid tz)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
pids=()
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & pids+=($!); done
[ ${#pids[@]} = 0 ] || wait "${pids[@]}" # with no pid, wait waits for the Board's server too
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" board-open- "${cases[@]}" || exit 1
echo "ok [board-open]"
