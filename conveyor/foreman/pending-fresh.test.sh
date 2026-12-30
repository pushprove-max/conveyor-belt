#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# lib.sh pending_fresh, as waiter.sh deliver runs it before a stop relays the pending wakes: each blocked card a wake
# names that `conveyor.sh health` (a stub, CONVEYOR_FOREMAN_ASK) no longer holds blocked is taken out of the wake.
# Drain goes through the hook and termread through the waiter. The others call pending_fresh directly.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_ASK CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*"; exit 1; }
# fixture <case> [nohost]: a Foreman folder FD of its own in $B/<case> (T), the project alpha (M) whose health prints
# $T/health, and a host file that records alpha (none with nohost).
fixture() {
  CASE=$1 T=$B/$1 M=$B/$1/alpha
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat $T/health"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd/pending" "$M/.conveyor" && echo '{}' > "$M/.conveyor/project.json" || fail "the fixture was not made"
  [ "${2:-}" = nohost ] || jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file was not made"
}
# fresh <wake lines>...: the wake put, pending_fresh run on it; prints the wake left (nothing when it was removed).
fresh() {
  printf '%s\n' "$@" > "$T/fd/pending/20261209T000000Z-1-a.wake" || fail "the wake was not put"
  (. "$SRC/lib.sh" && pending_fresh) || fail "pending_fresh failed"
  cat "$T/fd/pending/20261209T000000Z-1-a.wake" 2>/dev/null
}
# perrepo: health prints each record's own file, $T/health.<repo>.
perrepo() { export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat \"$T/health.\$CONVEYOR_REPO\""; }
# linked <folder> <other repo>: the checkout $T/<folder> (M), registered as the record Work through the link $T/work,
# and a separate project <other repo> at $T/other; health is per record (perrepo).
linked() {
  M="$T/$1"; export CONVEYOR_MAIN=$M; perrepo
  mkdir -p "$M/.conveyor" "$T/other" && echo '{}' > "$M/.conveyor/project.json" && ln -s "$M" "$T/work" || fail "the checkout was not made"
  jq -n --arg o "$2" --arg a "$T/other" --arg w "$T/work" '{records: [{repo: $o, main: $a}, {repo: "Work", main: $w}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file was not made"
}

# Bug caught (self-heals list): c1, a follow-up of #7, was not yet reported when its follow-up c2 newly blocked, so the
# watcher's wake names c2 alone in its first line and adds c1's "not yet reported" line. c1 was retried before the
# wake was relayed: its stale line took the shared name out of the first line, which then no longer named c2.
t_nyrsummary() {
fixture nyrsummary
local f='Review follow-up of #7' l=' is blocked since 2026-12-08T09:58:00Z: tests failed'
echo "{\"blocked\": [{\"card\": \"c2\", \"issue\": 0, \"name\": \"$f\", \"since\": \"2026-12-08T09:58:00Z\", \"reason\": \"tests failed\"}]}" > "$T/health"
local out; out=$(fresh "Conveyor: alpha: blocked: $f" "alpha: $f (card c2)$l" "alpha: not yet reported: blocked $f (card c1)")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: blocked: $f" "alpha: $f (card c2)$l")" ] \
  || fail "for a wake of c2 newly blocked and c1 not yet reported, with health holding c2 alone blocked, pending_fresh did not keep c2 in the first line and drop c1's line: $out"
}

# Bug caught (self-heals list): with no host file, lib.sh records failed, so recmain found no checkout and a wake of a
# card retried since was relayed stale, not checked against health. With none, the project is this checkout, named
# for its folder (as pylib/foreman/common.py records reads it).
t_nohostfile() {
fixture nohostfile nohost
echo '{"blocked": []}' > "$T/health"
local out; out=$(fresh "Conveyor: alpha: blocked: #7" "alpha: #7 is blocked since 2026-12-08T09:58:00Z: tests failed")
[ -z "$out" ] || fail "with no host file, a wake of #7 blocked that health no longer holds blocked was kept: $out"
}

# Bug caught (self-heals list): with no host file, a checkout whose folder name has a space ("Alpha Work") is the
# project's name, but pending_fresh read a repo name of letters, digits, ., _ and - alone, so it read no repo in the
# wake and relayed a wake of #7 retried since, stale.
t_spacename() {
fixture spacename nohost
M="$T/Alpha Work"; export CONVEYOR_MAIN=$M
mkdir -p "$M/.conveyor" && echo '{}' > "$M/.conveyor/project.json" || fail "the checkout was not made"
echo '{"blocked": []}' > "$T/health"
local out; out=$(fresh "Conveyor: Alpha Work: blocked: #7" "Alpha Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed")
[ -z "$out" ] || fail "with no host file and the checkout 'Alpha Work', a wake of #7 blocked that health no longer holds blocked was kept: $out"
}

# Bug caught (self-heals list): with no host file, a checkout named "Alpha:" puts lines "Alpha:: #7 ...", whose repo
# pending_fresh read by a pattern that took both colons, so it found no separator, read no repo and relayed the wake
# of #7, retried since, stale.
t_colonname() {
fixture colonname nohost
M="$T/Alpha:"; export CONVEYOR_MAIN=$M
mkdir -p "$M/.conveyor" && echo '{}' > "$M/.conveyor/project.json" || fail "the checkout was not made"
echo '{"blocked": []}' > "$T/health"
local out; out=$(fresh "Conveyor: Alpha:: blocked: #7" "Alpha:: #7 is blocked since 2026-12-08T09:58:00Z: tests failed")
[ -z "$out" ] || fail "with no host file and the checkout 'Alpha:', a wake of #7 blocked that health no longer holds blocked was kept: $out"
}

# Bug caught (review finding): the checkout "Alpha: Work", not yet registered, queued a wake of #7 blocked; then the
# host file got a record Work whose main is a link to that checkout. The known names were then Alpha and Work, so the
# line fell back to Alpha, read "Work: #7" as Alpha's card and dropped the wake while #7 was still blocked.
# Bug caught (self-heals list): the folder name "Alpha: Work" was then known but not linked to the record Work, so
# its line read no health and was relayed stale after #7 was retried under Work. Each record's health is its own
# file here ($T/health.<repo>), so Alpha holds no #7 while Work still does, then not.
t_registeredname() {
fixture registeredname nohost
linked "Alpha: Work" Alpha
echo '{"blocked": []}' > "$T/health.Alpha"
echo '{"blocked": [{"issue": 7, "since": "2026-12-08T09:58:00Z", "reason": "tests failed"}]}' > "$T/health.Work"
local w=("Conveyor: Alpha: Work: blocked: #7" "Alpha: Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed") out
out=$(fresh "${w[@]}")
[ "$out" = "$(printf '%s\n' "${w[@]}")" ] || fail "the wake of 'Alpha: Work' queued before it was registered as Work, #7 still blocked in Work's health, was changed: '$out'"
echo '{"blocked": []}' > "$T/health.Work"
out=$(fresh "${w[@]}")
[ -z "$out" ] || fail "the wake of 'Alpha: Work' queued before it was registered as Work was kept after Work's health no longer holds #7 blocked: '$out'"
}

# Bug caught (review finding): the checkout "Alpha: Work" queued a wake of #7 blocked; then the host file got a record
# shop whose main is on another host, which mine takes as this checkout's own by its origin's name (repo_name).
# pending_fresh linked the folder name to a record by its path alone, so the line read no health and the wake was
# relayed after #7 was retried under shop.
t_remotename() {
fixture remotename nohost
M="$T/Alpha: Work"; export CONVEYOR_MAIN=$M; perrepo
mkdir -p "$M/.conveyor" && echo '{}' > "$M/.conveyor/project.json" || fail "the checkout was not made"
git -C "$M" init -q && git -C "$M" remote add origin git@example.com:owner/shop.git || fail "the checkout's origin was not set"
jq -n --arg m "$T/elsewhere/shop" '{records: [{repo: "shop", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file was not made"
echo '{"blocked": []}' > "$T/health.shop"
local out; out=$(fresh "Conveyor: Alpha: Work: blocked: #7" "Alpha: Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed")
[ -z "$out" ] || fail "the wake of 'Alpha: Work' queued before its origin's name shop was registered was kept after shop's health no longer holds #7 blocked: '$out'"
}

# Bug caught (self-heals list): fresh_alias matched the folder name to the records with awk -v, which reads the
# folder "Alpha\056Work" as "Alpha.Work", a different project's record; it then linked no alias, so the wake queued
# under the folder name read no health and was relayed after #7 was retried under Work, the record linked to it.
t_escapename() {
fixture escapename nohost
linked 'Alpha\056Work' Alpha.Work
echo '{"blocked": [{"issue": 7, "since": "2026-12-08T09:58:00Z", "reason": "tests failed"}]}' > "$T/health.Alpha.Work"
echo '{"blocked": []}' > "$T/health.Work"
local out; out=$(fresh "Conveyor: Alpha\\056Work: blocked: #7" "Alpha\\056Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed")
[ -z "$out" ] || fail "the wake of 'Alpha\\056Work' queued before it was registered as Work was kept after Work's health no longer holds #7 blocked: '$out'"
}

# A synchronous drain used to relay stale blocks. Retried, landed and shut cards all leave health's blocked list.
t_drain() {
fixture drain
git -C "$M" init -q || fail "could not initialize the hook checkout"
echo s1 > "$T/fd/session"
local issue out since=2026-12-08T09:58:00Z
echo "{\"blocked\":[{\"card\":\"c4\",\"issue\":4,\"since\":\"$since\",\"reason\":\"tests failed\"}]}" > "$T/health"
for issue in 1 2 3 4; do
  printf 'Conveyor: alpha: blocked: #%s\nalpha: #%s is blocked since %s: tests failed\n' "$issue" "$issue" "$since" \
    > "$T/fd/pending/$issue.wake" || fail "could not queue #$issue"
done
local fresh_wake
fresh_wake=$(cat "$T/fd/pending/4.wake")
out=$(cd "$M" && bash "$SRC/../../hooks/opencode-hook.sh" drain <<<'{"cwd":".","session_id":"s1"}') || fail "drain failed"
[ "$out" = "$fresh_wake" ] || fail "drain should relay only the still-blocked #4, got: $out"
! compgen -G "$T/fd/pending/*.wake" || fail "drain left wakes pending"
}

# Bug caught (issue 3792): pending_fresh did not re-check "no loop is running" lines against live health.loop, so a
# wake queued during a brief loop restart was relayed stale after health reported "loop": true. It must drop the line
# (and its "no loop" header segment, or the whole wake if nothing remains) only when health returns boolean true, keep
# it when health returns false, omits a boolean loop, or fails to read, and leave kept blocked refs intact.
t_noloop() {
fixture noloop
local nl='alpha: no loop is running' nld='alpha: no loop is running, and the daily limit pauses picks: a loop started now picks no card'
local bl='alpha: #7 is blocked since 2026-12-08T09:58:00Z: tests failed'
echo '{"loop": true}' > "$T/health"
local out; out=$(fresh "Conveyor: alpha: no loop" "$nl")
[ -z "$out" ] || fail "noloop wake with health loop=true and no blocked/waiting keys was kept: $out"
out=$(fresh "Conveyor: alpha: no loop" "$nld")
[ -z "$out" ] || fail "daily-limit noloop wake with health loop=true was kept: $out"
# Header cleanup with a kept blocked line of the same repo.
echo '{"loop": true, "blocked": [{"card": "c7", "issue": 7, "since": "2026-12-08T09:58:00Z", "reason": "tests failed"}]}' > "$T/health"
out=$(fresh "Conveyor: alpha: blocked: #7; no loop" "$bl" "$nl")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: blocked: #7" "$bl")" ] \
  || fail "noloop line and header segment were not stripped cleanly alongside kept blocked #7: $out"
# Multi-repo: alpha loop=true drops alpha alone; beta loop=false keeps beta.
perrepo
mkdir -p "$T/beta" && jq -n --arg a "$M" --arg b "$T/beta" '{records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
echo '{"loop": true}' > "$T/health.alpha"
echo '{"loop": false}' > "$T/health.beta"
out=$(fresh "Conveyor: alpha: no loop | beta: no loop" "$nl" "beta: no loop is running")
[ "$out" = "$(printf '%s\n' "Conveyor: beta: no loop" "beta: no loop is running")" ] \
  || fail "multi-repo noloop did not drop only alpha (loop=true) and keep beta (loop=false): $out"
# Kept when loop is false, missing, non-boolean, or health fails to read.
export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat $T/health"
for h in '{"loop": false}' '{"blocked": []}' '{"loop": "true"}'; do
  echo "$h" > "$T/health"
  out=$(fresh "Conveyor: alpha: no loop" "$nl")
  [ "$out" = "$(printf '%s\n' "Conveyor: alpha: no loop" "$nl")" ] \
    || fail "noloop wake was dropped for health=$h: $out"
done
export CONVEYOR_FOREMAN_ASK='exit 1'
out=$(fresh "Conveyor: alpha: no loop" "$nl")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: no loop" "$nl")" ] \
  || fail "noloop wake was dropped when health failed to read: $out"
}

# Grouping all reads in one subshell delayed TERM until after the wake was removed and idle read.
# Only the real waiter and off exercise the trap while off waits for waiter.lock after sending TERM.
t_termread() {
  fixture termread
  . "$SRC/../tests/wait.sh"
  export XDG_DATA_HOME=$T/data CONVEYOR_FOREMAN_SESSION_PID=$BASHPID
  export LOCKAT=$T/fd/waiter.lock LOCKED=$T/off-waiting
  export CONVEYOR_FOREMAN_ASK='
    [ "$CONVEYOR_CMD" = health ] || exit 3
    echo reading >&6 || exit 1
    : < "$LOCKED" || exit 1
    : > "$HOME/returned"
    cat "$HOME/health"'
  echo s1 > "$T/fd/session"
  echo '{"blocked":[]}' > "$HOME/health"
  local wake=$T/fd/pending/block.wake p
  printf '%s\n' 'Conveyor: alpha: blocked: #7' 'alpha: #7 is blocked since 2026-12-08T09:58:00Z: tests failed' > "$wake"
  # Bash read uses real time, so force both starts past the old 10 s deadlines even on an idle host.
  {
    echo '[[ $0 == */waiter.sh ]] || return 0' &&
    echo 'sleep 11 || exit 1' && # sleep: force startup past the former 10 s read deadline
    echo ': > "$HOME/${1:-stop}.started" || exit 1'
  } > "$T/slow" || fail "cannot set up slow waiter starts"
  # Health signals on fd 6. pylockat opens LOCKED after TERM. The file timeout bounds the waits.
  mkfifo "$T/alive" "$LOCKED" || fail "cannot make the waiter barriers"
  BASH_ENV=$T/slow bash "$SRC/waiter.sh" 6>"$T/alive" <<<'{"session_id":"s1"}' & p=$!
  exec 6<"$T/alive"
  local event
  read -r event <&6 && [ "$event" = reading ] || fail "waiter never read health"
  PYTHONPATH=$SRC/.. pylockat off </dev/null || fail "off failed to stop the waiter"
  wait "$p" || fail "waiter did not stop cleanly"
  # Waiting for the waiter alone left its detached reviver alive. All descendants inherit fd 6.
  local rc=0
  read -r _ <&6 || rc=$?
  exec 6<&-
  [ "$rc" = 1 ] || fail "waiter descendants did not close the pipe after off (read $rc)"
  [ -f "$HOME/stop.started" ] && [ -f "$HOME/--revive.started" ] || fail "did not delay both waiter starts"
  [ -f "$HOME/returned" ] || fail "health did not return while off waited for the lock"
  [ -s "$wake" ] || fail "waiter processed health after TERM and removed the wake"
}

# Bug caught: pending_fresh relayed a stale "remote checks failed on <sha>" wake after health.remoteCi turned
# green/pending/off or moved to a newer SHA, or dropped it when still red or when health lacked remoteCi.
t_remoteci() {
fixture remoteci
local sha1=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa sha2=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
local rci="alpha: remote checks failed on $sha1 (ci-gate): failed (https://github.com/example/app/actions/runs/1)"
local bl='alpha: #7 is blocked since 2026-12-08T09:58:00Z: tests failed'
# Still red on exact SHA -> kept
jq -n --arg s "$sha1" '{loop: true, blocked: [], waiting: [], remoteCi: {mode: "on", state: "red", sha: $s}}' > "$T/health"
local out; out=$(fresh "Conveyor: alpha: remote checks failed" "$rci")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: remote checks failed" "$rci")" ] \
  || fail "remoteci wake still red on same SHA was dropped or altered: $out"
# Turned green / pending / off / different SHA -> dropped
for h in \
  "{\"loop\":true,\"blocked\":[],\"waiting\":[],\"remoteCi\":{\"mode\":\"on\",\"state\":\"green\",\"sha\":\"$sha1\"}}" \
  "{\"loop\":true,\"blocked\":[],\"waiting\":[],\"remoteCi\":{\"mode\":\"on\",\"state\":\"pending\",\"sha\":\"$sha1\"}}" \
  "{\"loop\":true,\"blocked\":[],\"waiting\":[],\"remoteCi\":{\"mode\":\"off\"}}" \
  "{\"loop\":true,\"blocked\":[],\"waiting\":[],\"remoteCi\":{\"mode\":\"on\",\"state\":\"red\",\"sha\":\"$sha2\"}}"; do
  echo "$h" > "$T/health"
  out=$(fresh "Conveyor: alpha: remote checks failed" "$rci")
  [ -z "$out" ] || fail "stale remoteci wake was kept for health=$h: $out"
done
# Header cleanup alongside kept blocked line
jq -n --arg s "$sha1" '{loop: true, blocked: [{card: "c7", issue: 7, since: "2026-12-08T09:58:00Z", reason: "tests failed"}], waiting: [], remoteCi: {mode: "on", state: "green", sha: $s}}' > "$T/health"
out=$(fresh "Conveyor: alpha: blocked: #7; remote checks failed" "$bl" "$rci")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: blocked: #7" "$bl")" ] \
  || fail "remoteci line and header segment were not stripped cleanly alongside kept blocked #7: $out"
# Bug caught (E2): stale rci entry (ref=null, id=null) was not excluded from blocked header reduction and stripped "null" from a kept ref.
local blnull='alpha: Handle null config is blocked since 2026-12-08T09:58:00Z: tests failed'
jq -n --arg s "$sha1" '{loop: true, blocked: [{card: "c8", name: "Handle null config", since: "2026-12-08T09:58:00Z", reason: "tests failed"}], waiting: [], remoteCi: {mode: "on", state: "green", sha: $s}}' > "$T/health"
out=$(fresh "Conveyor: alpha: blocked: Handle null config; remote checks failed" "$blnull" "$rci")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: blocked: Handle null config" "$blnull")" ] \
  || fail "stale remoteci corrupted kept blocked ref containing 'null': $out"
# Kept when remoteCi is absent or health fails to read
echo '{"loop": true, "blocked": [], "waiting": []}' > "$T/health"
out=$(fresh "Conveyor: alpha: remote checks failed" "$rci")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: remote checks failed" "$rci")" ] \
  || fail "remoteci wake was dropped when health omitted remoteCi: $out"
export CONVEYOR_FOREMAN_ASK='exit 1'
out=$(fresh "Conveyor: alpha: remote checks failed" "$rci")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: remote checks failed" "$rci")" ] \
  || fail "remoteci wake was dropped when health failed to read: $out"
}

cases=(nyrsummary nohostfile spacename colonname registeredname remotename escapename drain noloop remoteci termread)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [pending-fresh]"
