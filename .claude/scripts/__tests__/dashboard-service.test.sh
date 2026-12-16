#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Service lifecycle checks for dashboard.sh --install and --loop (dashboard_service.sh).
set -euo pipefail
# iso's date -d is a GNU call: on macOS it runs Homebrew's, as Conveyor's do (portable.sh).
. "$(dirname "$0")/../../../conveyor/lib/portable.sh"; p_tools
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$(dirname "$0")/../../../.conveyor/tests/loadlimit-helper.sh"
SOURCE=$(git rev-parse --show-toplevel)
HERE=$SOURCE/.claude/scripts
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-service-test.XXXXXX)" && pwd -P)
LOOP_PID=''
trap '[ -z "$LOOP_PID" ] || kill -TERM -- -"$LOOP_PID" 2>/dev/null || true; rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# Bug it catches (h9bde9f5dd022, E1): switching an installed Board to a new release kept the old data.js (VIEW_DATA),
# so the restarted server served the previous release's install in Health before its first cycle published.
# Invariant: when the new release's page server starts, data.js holds no previous release's update row. Other writer:
# the previous release's running --loop publishing data.js with its own install between install()'s clear and the
# service restart. Both install() and --loop must scrub it, with --loop closing the gap before dashboard_server.py runs.
SW=$T/switch
INST_V=$(printf 'b%.0s' {1..40})
OLD_DASH='window.DASH = {"updatedAt":"2026-12-09T11:00:00Z","panels":{"board":{"data":{"ok":true}},"health":{"data":{"update":{"checkedAt":"2026-12-09T11:00:00Z","head":null,"error":null,"ahead":null,"moved":null,"install":"aaaaaaaaaaaa"}}}}};'
CUR_DASH='window.DASH = {"updatedAt":"2026-12-09T11:00:00Z","panels":{"board":{"data":{"ok":true}},"health":{"data":{"update":{"checkedAt":"2026-12-09T11:00:00Z","head":null,"error":null,"ahead":null,"moved":null,"install":"bbbbbbbbbbbb"}}}}};'
mkdir -p "$SW/versions/$INST_V/.claude/scripts" "$SW/versions/$INST_V/.claude/dashboard/parts" \
  "$SW/versions/$INST_V/conveyor/lib" "$SW/proj" "$SW/out" "$SW/home" "$SW/bin" \
  "$SW/data/conveyor/board-venv/bin"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$SW/versions/$INST_V/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$SW/versions/$INST_V/conveyor/lib/"
printf '<html></html>\n' > "$SW/versions/$INST_V/.claude/dashboard/index.html"
printf 'body{}\n' > "$SW/versions/$INST_V/.claude/dashboard/ct-shell.css"
printf '/* shell */\n' > "$SW/versions/$INST_V/.claude/dashboard/parts/ct-shell.js"
cat > "$SW/bin/systemctl" <<EOF
#!/usr/bin/env bash
if [ "\${2:-}" = restart ]; then
  cp "$SW/out/data.js" "$SW/after-install.js"
  # Simulate the previous release's still-running --loop publishing its own install right before restart stops it.
  printf '%s\n' '$OLD_DASH' > "$SW/out/data.js"
fi
exit 0
EOF
chmod +x "$SW/bin/systemctl"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SW/bin/timeout" && chmod +x "$SW/bin/timeout"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SW/bin/python3" && chmod +x "$SW/bin/python3"
cat > "$SW/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
case "\${2:-}" in
  make-cert) echo "certificate kept: stub"; exit 0 ;;
  can-open) exit 0 ;;
esac
if [ "\${1:-}" = -c ]; then exit 0; fi
if [ -n "\${3:-}" ] && [ -e "\$3/data.js" ] && [ ! -e "$SW/served-data.js" ]; then
  cp "\$3/data.js" "$SW/served-data.js"
  printf 'started\n' > "$SW/served.fifo"
fi
exit 0
EOF
chmod +x "$SW/data/conveyor/board-venv/bin/python3"
printf '%s\n' "$OLD_DASH" > "$SW/out/data.js"

# Step 1: dashboard.sh --install scrubs data.js before restart; the stubbed restart forces the old loop to republish.
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$SW/home" XDG_DATA_HOME="$SW/data" PATH="$SW/bin:$PATH" CONVEYOR_HOST_OS=Linux \
  CONVEYOR_MAIN="$SW/proj" CONVEYOR_DASHBOARD_DIR="$SW/out" \
  bash "$SW/versions/$INST_V/.claude/scripts/dashboard.sh" --install >/dev/null \
  || fail "dashboard.sh --install failed during release-switch check"
[ -s "$SW/after-install.js" ] || fail "dashboard.sh --install did not call systemctl --user restart"
sw_install=$(sed '1s/^window\.DASH = //; $s/;[[:space:]]*$//' "$SW/after-install.js")
[ "$(jq -c '[.panels.health.data.update, .panels.board.data.ok]' <<<"$sw_install")" = '[null,true]' ] \
  || fail "install() left the previous release in retained data.js before restart: $sw_install"

# run_loop_once -- starts the installed --loop in its own process group, waits on the server-start FIFO barrier, and stops it.
run_loop_once() {
  rm -f "$SW/served-data.js" "$SW/served.fifo" "$SW/loop.err"
  mkfifo "$SW/served.fifo"
  python3 -c 'import os, sys; os.setpgrp(); os.execvp(sys.argv[1], sys.argv[1:])' \
    env -u CONVEYOR_HOOK_FIRE_LOG HOME="$SW/home" XDG_DATA_HOME="$SW/data" PATH="$SW/bin:$PATH" CONVEYOR_HOST_OS=Linux \
    CONVEYOR_MAIN="$SW/proj" CONVEYOR_DASHBOARD_DIR="$SW/out" \
    bash "$SW/versions/$INST_V/.claude/scripts/dashboard.sh" --loop </dev/null >/dev/null 2>"$SW/loop.err" &
  LOOP_PID=$!
  local started=''
  started=$(timeout "$(loadlimit 15)" head -n 1 "$SW/served.fifo" 2>/dev/null) || true
  kill -TERM "$LOOP_PID" 2>/dev/null || true
  wait "$LOOP_PID" 2>/dev/null || true
  kill -TERM -- -"$LOOP_PID" 2>/dev/null || true
  LOOP_PID=''
  [ "$started" = started ] && [ -s "$SW/served-data.js" ] \
    || fail "dashboard.sh --loop did not start dashboard_server.py (err: $(cat "$SW/loop.err"))"
}

# Step 2: the newly started --loop scrubs the old release row that the previous loop wrote before stopping, prior to
# launching dashboard_server.py.
run_loop_once
sw_served=$(sed '1s/^window\.DASH = //; $s/;[[:space:]]*$//' "$SW/served-data.js")
[ "$(jq -c '[.panels.health.data.update, .panels.board.data.ok]' <<<"$sw_served")" = '[null,true]' ] \
  || fail "--loop started dashboard_server.py with the previous release still in data.js: $sw_served"

# Step 3: when data.js already names this Board's own release, --loop leaves panels.health.data.update intact.
printf '%s\n' "$CUR_DASH" > "$SW/out/data.js"
run_loop_once
sw_kept=$(sed '1s/^window\.DASH = //; $s/;[[:space:]]*$//' "$SW/served-data.js")
[ "$(jq -c '[.panels.health.data.update.install, .panels.board.data.ok]' <<<"$sw_kept")" = '["bbbbbbbbbbbb",true]' ] \
  || fail "--loop scrubbed this Board's own release row from data.js: $sw_kept"

echo "dashboard-service: ok"
