#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: doctor() terminal browser status check (conveyor/lib/doctor.sh, conveyor/lib/setup.sh).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# Bug (#4665): doctor() failed to report terminal browser binary/daemon status, executed the browser binary
# during probing, failed when no binary or Python 3.9+ existed, or missed an invalid CB_BROWSER_BIN setting.
t_doctorbrowser() {
  local X out nopy pb=$T/$CASE/pybin rt fakebin=$T/$CASE/fakebin marker=$T/$CASE/bin.ran spid
  doctordone
  # Keep Unix domain socket path short (< 104 bytes for macOS/Linux sun_path limits).
  rt=$(mktemp -d "${TMPDIR:-/tmp}/cbd.XXXXXX") || fail "short runtime dir was not made"
  trap 'rm -rf "$rt"' RETURN
  mkdir -p "$pb" || fail "fixture dirs were not made"
  printf '#!/usr/bin/env bash\necho ran > "%s"\nexit 99\n' "$marker" > "$fakebin" \
    && chmod +x "$fakebin" || fail "fake browser binary stub was not made"

  # Valid CB_BROWSER_BIN and absent daemon socket: ok binary, note daemon, stub never executed.
  out=$(cd "$S" && CB_BROWSER_BIN="$fakebin" CB_BROWSER_STATE_DIR="$rt" bash "$X" doctor 2>&1) || :
  [ ! -e "$marker" ] || fail "doctor executed browser binary when checking status: $out"
  grep -qxF "ok: terminal browser binary ($fakebin)" <<<"$out" \
    || fail "doctor did not report ok terminal browser binary: $out"
  grep -qF "note: terminal browser daemon is not running ($rt/" <<<"$out" \
    || fail "doctor did not report absent daemon note: $out"

  # Invalid CB_BROWSER_BIN warns instead of hiding the misconfiguration or failing doctor.
  out=$(cd "$S" && CB_BROWSER_BIN="$T/$CASE/missing-bin" CB_BROWSER_STATE_DIR="$rt" bash "$X" doctor 2>&1) || :
  grep -qF "warning: terminal browser binary invalid (" <<<"$out" \
    || fail "doctor did not warn on invalid CB_BROWSER_BIN: $out"

  # Live Unix /health socket reports ok with reservation count (FIFO barrier instead of sleep poll).
  mkfifo "$rt/ready" || fail "ready FIFO was not made"
  python3 - "$rt" "$rt/ready" <<'PY' &
import os, socket, sys
rt, ready = sys.argv[1], sys.argv[2]
p = os.path.join(rt, 'browser' + 'd.sock')
if os.path.exists(p):
    os.unlink(p)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(p)
s.listen(2)
s.settimeout(10)
with open(ready, 'w', encoding='utf-8') as f:
    f.write(p + '\n')
try:
    conn, _ = s.accept()
    conn.recv(1024)
    body = b'{"ok":true,"count":3}'
    conn.sendall(
        b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: '
        + str(len(body)).encode('ascii') + b'\r\nConnection: close\r\n\r\n' + body
    )
    conn.close()
finally:
    s.close()
    if os.path.exists(p):
        os.unlink(p)
PY
  spid=$!
  read -r _ < "$rt/ready" || { kill "$spid" 2>/dev/null || true; wait "$spid" 2>/dev/null || true; fail "fake health socket did not become ready"; }
  out=$(cd "$S" && CB_BROWSER_BIN="$fakebin" CB_BROWSER_STATE_DIR="$rt" bash "$X" doctor 2>&1) || :
  wait "$spid" 2>/dev/null || true
  grep -qF "ok: terminal browser daemon running ($rt/" <<<"$out" && grep -qF "3 reserved)" <<<"$out" \
    || fail "doctor did not report live daemon health and count: $out"

  # No Python 3.9+ on PATH prints a note and does not fail doctor.
  nopy=$(without python3 python) || fail "without python3 python gave no PATH"
  out=$(cd "$S" && PATH="$pb:$nopy" CB_BROWSER_STATE_DIR="$rt" bash "$X" doctor 2>&1) || :
  grep -qxF "note: terminal browser needs Python 3.9 or later on PATH" <<<"$out" \
    || fail "doctor did not report missing Python 3.9+ for terminal browser: $out"
}
