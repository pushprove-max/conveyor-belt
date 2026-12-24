#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Safe OpenSSH ControlMaster multiplexing, keepalives, fallback and stale-master teardown in dashboard.sh
# (dashboard_ssh.sh: ssh_mux_dir, ssh_mux_clear, onhost, hostaccounts).
# Bugs it catches: interactive dashboard.sh SSH calls spawned cold handshakes without ControlMaster/ControlPersist;
# unsafe socket paths (bad chars, '..', >45 bytes, symlinks, files) broke ssh or overflowed the 104-byte Unix socket
# limit; socket dir was created world-accessible under umask 000; unavailable socket dirs broke remote calls instead of
# falling back to plain ssh; broken/wedged masters were not evicted or healthy shared masters were evicted on slow reads.
set -euo pipefail

SOURCE=$(git rev-parse --show-toplevel)
DASH=$SOURCE/.claude/scripts/dashboard.sh
# shellcheck source=.claude/scripts/__tests__/socket_fixture.sh
. "$SOURCE/.claude/scripts/__tests__/socket_fixture.sh"
socket_fixture dsm. 24 # Leave room for /c/conveyor/board-ssh in the 45-byte limit.
T=$SOCKET_FIXTURE
trap socket_finish EXIT
fail() { echo "FAIL [dashboard-ssh-mux]: $*" >&2; exit 1; }

BIN=$T/bin MAIN=$T/main OUT=$T/out
mkdir -p "$BIN" "$MAIN/conveyor" "$OUT"
jq -cn '{host: "devbox", ssh: "user@devbox", main: "/srv/main", records: [{repo: "sample", main: "/srv/main"}]}' > "$MAIN/conveyor/host.json"

dcall() {
  local body=$1; shift
  env -u CONVEYOR_HOOK_FIRE_LOG PATH="$BIN:$PATH" CONVEYOR_MAIN="$MAIN" CONVEYOR_DASHBOARD_DIR="$OUT" \
    XDG_CONFIG_HOME="$T/noxdg" bash -c 'source <(sed "/^case \"\${1:-}\" in/,\$d" "$0"); '"$body" "$DASH" "$@"
}

# stub: simulates OpenSSH ControlPath socket states (none, stale, live, broken, hung, slow) and logs args and ops.
cat > "$BIN/ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$T_LOG/argv"
cp=''; op=''; keep=0
while :; do
  case ${1-} in
    -o) case $2 in ControlPath=*) cp=${2#*=} ;; ControlMaster=auto|ControlPersist=60) keep=$((keep + 1)) ;; esac; shift 2 ;;
    -O) op=$2; shift 2 ;;
    *) break ;;
  esac
done
cmd=${2-}
sk=${cp//%C/sock}
st=none; [ -z "$sk" ] || [ ! -e "$sk" ] || st=$(cat "$sk")
case $op in
  check) echo "check:$st" >> "$T_LOG/ops"; [ "$st" = live ] || [ "$st" = hung ] || [ "$st" = slow ]; exit ;;
  exit) echo "exit:$st" >> "$T_LOG/ops"; rm -f "$sk"; exit 0 ;;
esac
if [ "$cmd" = true ]; then
  echo "probe:$st" >> "$T_LOG/ops"
  [ "$st" = live ] || [ "$st" = slow ]
  exit
fi
echo "call:$st" >> "$T_LOG/ops"
case $st in
  broken) exit 255 ;;
  hung|slow) exit 124 ;;
  *) [ -z "$sk" ] || [ "$keep" != 2 ] || echo live > "$sk" ;;
esac
case $cmd in
  *"dashboard_limit.py accounts"*) echo '[{"email":"a@example.com"}]' ;;
  *) echo '{"groups":[],"other":[]}' ;;
esac
EOF
chmod +x "$BIN/ssh"
export T_LOG=$T/log
mkdir -p "$T_LOG"

# 1. onhost() and hostaccounts(): ControlMaster=auto, ControlPersist=60, ControlPath, keepalives, and 0700 under umask 000.
CACHE=$T/c
SOCKD=$CACHE/conveyor/board-ssh
: > "$T_LOG/argv"; : > "$T_LOG/ops"
out=$(umask 000; XDG_CACHE_HOME="$CACHE" dcall 'target=user@devbox; onhost "echo ok"')
[ "$out" = '{"groups":[],"other":[]}' ] || fail "onhost output mismatch: $out"
mode=$(stat -c '%a' "$SOCKD" 2>/dev/null || stat -f '%Lp' "$SOCKD")
[ "$mode" = 700 ] && [ ! -L "$SOCKD" ] && [ -O "$SOCKD" ] || fail "socket dir not private 0700 owned by user: mode=$mode"
for want in 'BatchMode=yes' 'ConnectTimeout=5' 'ServerAliveInterval=15' 'ServerAliveCountMax=3' \
  'ControlMaster=auto' 'ControlPersist=60' "ControlPath=$SOCKD/%C"; do
  grep -qF -- "$want" "$T_LOG/argv" || fail "onhost missing '$want': $(cat "$T_LOG/argv")"
done
[ "$(cat "$SOCKD/sock")" = live ] || fail "first onhost call did not establish live socket"

# Existing 0755 socket dir owned by user is tightened back to 0700, and hostaccounts() shares the same mux path.
chmod 755 "$SOCKD"
: > "$T_LOG/argv"; : > "$T_LOG/ops"
acc=$(XDG_CACHE_HOME="$CACHE" dcall 'hostaccounts')
[ "$acc" = '[{"email":"a@example.com"}]' ] || fail "hostaccounts output mismatch: $acc"
mode=$(stat -c '%a' "$SOCKD" 2>/dev/null || stat -f '%Lp' "$SOCKD")
[ "$mode" = 700 ] || fail "hostaccounts did not tighten 0755 socket dir to 0700: mode=$mode"
for want in 'ServerAliveInterval=15' 'ServerAliveCountMax=3' 'ControlMaster=auto' 'ControlPersist=60' "ControlPath=$SOCKD/%C"; do
  grep -qF -- "$want" "$T_LOG/argv" || fail "hostaccounts missing '$want': $(cat "$T_LOG/argv")"
done
[ "$(cat "$T_LOG/ops")" = 'call:live' ] || fail "hostaccounts did not reuse live master: $(cat "$T_LOG/ops")"

# 2. Socket-path safety: rejects bad chars, '..', relative, >45 bytes (accepting 45), symlink, regular file.
FIT="$T/$(printf '%*s' $((45 - ${#T} - 1)) '' | tr ' ' 'a')"
OVER="${FIT}x"
[ "${#FIT}" -eq 45 ] && [ "${#OVER}" -eq 46 ] || fail "boundary setup error: ${#FIT} ${#OVER}"
got=$(dcall 'ssh_mux_pick "$1"' "$FIT")
[ "$got" = "$FIT" ] || fail "45-byte socket dir was rejected: $got"

ln -s "$T/elsewhere" "$T/sym"
printf 'x' > "$T/file"
GOOD=$T/fb
for bad in "rel/dir" "$T/a b" "$T/a%b" "$T/a\$b" "$T/a/../b" "$OVER" "$T/sym" "$T/file"; do
  got=$(dcall 'ssh_mux_pick "$1" "$2"' "$bad" "$GOOD") || fail "ssh_mux_pick failed to fall back from '$bad'"
  [ "$got" = "$GOOD" ] || fail "unsafe path '$bad' was not rejected to fallback: got=$got"
done

# All candidates unusable -> ssh_mux_pick returns 1, and onhost/hostaccounts fall back to plain ssh with keepalives.
if dcall 'ssh_mux_pick "$1" "$2"' "$T/sym" "$T/file" >/dev/null; then
  fail "ssh_mux_pick succeeded when every candidate was unusable"
fi
: > "$T_LOG/argv"
fb_out=$(dcall 'ssh_mux_dir() { return 1; }; target=user@devbox; onhost "echo ok"')
[ "$fb_out" = '{"groups":[],"other":[]}' ] || fail "fallback onhost output mismatch: $fb_out"
grep -qF 'ServerAliveInterval=15' "$T_LOG/argv" && grep -qF 'ServerAliveCountMax=3' "$T_LOG/argv" \
  || fail "fallback onhost missing keepalives: $(cat "$T_LOG/argv")"
! grep -qE 'ControlMaster=|ControlPersist=|ControlPath=' "$T_LOG/argv" \
  || fail "fallback onhost still passed ControlMaster options: $(cat "$T_LOG/argv")"

# 3. Stale-master handling in onhost():
# 3a. Transport error (exit 255): evicts broken master via -O exit, returns 255 without replaying; next call recovers.
echo broken > "$SOCKD/sock"
: > "$T_LOG/ops"
rc=0; XDG_CACHE_HOME="$CACHE" dcall 'target=user@devbox; onhost "echo ok"' >/dev/null || rc=$?
[ "$rc" -eq 255 ] || fail "broken master did not return 255: rc=$rc"
[ "$(paste -sd' ' "$T_LOG/ops")" = 'call:broken exit:broken' ] || fail "broken master ops mismatch: $(paste -sd' ' "$T_LOG/ops")"
[ ! -e "$SOCKD/sock" ] || fail "broken master socket was not evicted"
: > "$T_LOG/ops"
XDG_CACHE_HOME="$CACHE" dcall 'target=user@devbox; onhost "echo ok"' >/dev/null || fail "call after eviction failed"
[ "$(cat "$T_LOG/ops")" = 'call:none' ] && [ "$(cat "$SOCKD/sock")" = live ] || fail "post-eviction call did not open fresh master"

# 3b. Dead/stale socket: ControlMaster=auto connects anew.
echo stale > "$SOCKD/sock"
: > "$T_LOG/ops"
XDG_CACHE_HOME="$CACHE" dcall 'target=user@devbox; onhost "echo ok"' >/dev/null || fail "stale socket call failed"
[ "$(cat "$T_LOG/ops")" = 'call:stale' ] && [ "$(cat "$SOCKD/sock")" = live ] || fail "stale socket did not reconnect"

# 3c. Timeout (exit 124) with wedged master: -O check ok, true probe fails -> -O exit evicts master, returns 124, no replay.
echo hung > "$SOCKD/sock"
: > "$T_LOG/ops"
rc=0; XDG_CACHE_HOME="$CACHE" dcall 'target=user@devbox; onhost "echo ok"' >/dev/null || rc=$?
[ "$rc" -eq 124 ] || fail "wedged timeout did not return 124: rc=$rc"
[ "$(paste -sd' ' "$T_LOG/ops")" = 'call:hung check:hung probe:hung exit:hung' ] \
  || fail "wedged timeout ops mismatch: $(paste -sd' ' "$T_LOG/ops")"
[ ! -e "$SOCKD/sock" ] || fail "wedged master socket was not evicted"

# 3d. Timeout (exit 124) with healthy shared master: -O check and true probe succeed -> master preserved (no -O exit).
echo slow > "$SOCKD/sock"
: > "$T_LOG/ops"
rc=0; XDG_CACHE_HOME="$CACHE" dcall 'target=user@devbox; onhost "echo ok"' >/dev/null || rc=$?
[ "$rc" -eq 124 ] || fail "slow timeout did not return 124: rc=$rc"
[ "$(paste -sd' ' "$T_LOG/ops")" = 'call:slow check:slow probe:slow' ] \
  || fail "healthy-master timeout ops mismatch: $(paste -sd' ' "$T_LOG/ops")"
[ "$(cat "$SOCKD/sock")" = slow ] || fail "healthy shared master was evicted on slow-command timeout"

# 4. Local execution (empty target) runs bash -c without invoking ssh.
: > "$T_LOG/argv"
loc=$(dcall 'target=""; onhost "printf local-ok"')
[ "$loc" = local-ok ] && [ ! -s "$T_LOG/argv" ] || fail "local onhost invoked ssh or gave wrong output: $loc"

# 5. Bug caught (E2/E4): remote conveyor() and older() ignored tracker.host appended by the remote host when GH_HOST
# was unset because _ghurlre_for and _conveyor_record_urls only read local packs when target was empty.
GHE=ghe.example.com
SNAP='{"snapshotAt":"2026-01-01T00:00:00Z","needsYou":{"waiting":[],"blocked":[]},"belt":[],"landed":[],"queue":{},"health":{},"cost":{}}'
mkdir -p "$T/rem-xdg/conveyor"
jq -cn '{host:"devbox",ssh:"user@devbox",main:"/srv/a",records:[{repo:"alpha",main:"/srv/a"},{repo:"beta",main:"/srv/b"}]}' > "$T/rem-xdg/conveyor/host.json"
rem_out=$(GH_HOST='' _S="$SNAP" _G="$GHE" _X="$T/rem-xdg" dcall '
  XDG_CONFIG_HOME=$_X
  onhost() {
    printf "%s\n" "$1" > "$RUN/cmd"
    printf "100\n%s\ngit@%s:o/a.git\n0\n%s\ngit@%s:o/b.git\n0\n@@end\n%s\n\n" "$_S" "$_G" "$_S" "$_G" "$_G"
  }
  RUN=$(mktemp -d "$OUT/.run.XXXXXX")
  conveyor
  grep -qF "ghpackhost" "$RUN/cmd" || { echo "missing ghpackhost in conveyor cmd" >&2; exit 1; }') \
  || fail "remote conveyor() with tracker.host failed: $rem_out"
[ "$(jq -r '[.records[0].repoUrl, .records[1].repoUrl] | map(. // "null") | join(",")' <<<"$rem_out")" = "https://$GHE/o/a,null" ] \
  || fail "remote conveyor() did not apply per-record tracker.host without GH_HOST: $rem_out"
old_out=$(GH_HOST='' _G="$GHE" _X="$T/rem-xdg" dcall '
  XDG_CONFIG_HOME=$_X
  onhost() {
    printf "%s\n" "$1" > "$RUN/cmd"
    printf "{\"file\":\"a.test.sh\",\"olderRuns\":[{\"cpu\":1,\"card\":\"c1-11\"}],\"olderEdits\":[]}\ngit@%s:o/a.git\n%s\n" "$_G" "$_G"
  }
  older alpha a.test.sh
  grep -qF "ghpackhost" "$RUN/cmd" || { echo "missing ghpackhost in older cmd" >&2; exit 1; }') \
  || fail "remote older() with tracker.host failed: $old_out"
[ "$(jq -r '.olderRuns[0].url' <<<"$old_out")" = "https://$GHE/o/a/issues/11" ] \
  || fail "remote older() ignored tracker.host without GH_HOST: $old_out"

echo "ok: dashboard-ssh-mux"
