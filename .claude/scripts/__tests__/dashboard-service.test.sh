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
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_panels_history.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$SW/versions/$INST_V/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$HERE/../../conveyor/lib/pluginpin.sh" "$HERE/../../conveyor/lib/selfupdate.sh" "$HERE/../../conveyor/lib/install.sh" "$HERE/../../conveyor/lib/installsystemd.sh" "$HERE/../../conveyor/lib/doctor.sh" "$HERE/../../conveyor/lib/efforts.json" "$HERE/../../conveyor/lib/mockup-max.json" "$SW/versions/$INST_V/conveyor/lib/"
printf '<html></html>\n' > "$SW/versions/$INST_V/.claude/dashboard/index.html"
printf 'body{}\n' > "$SW/versions/$INST_V/.claude/dashboard/ct-shell.css"
printf '/* shell */\n' > "$SW/versions/$INST_V/.claude/dashboard/parts/ct-shell.js"
printf '<html></html>\n' > "$SW/versions/$INST_V/.claude/dashboard/terminal.html"
printf 'body{}\n' > "$SW/versions/$INST_V/.claude/dashboard/terminal.css"
cp "$HERE/dashboard_term_service.sh" "$HERE/dashboard_term_probe.sh" "$SW/versions/$INST_V/.claude/scripts/"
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
env -u CONVEYOR_HOOK_FIRE_LOG -u XDG_CONFIG_HOME HOME="$SW/home" XDG_DATA_HOME="$SW/data" PATH="$SW/bin:$PATH" CONVEYOR_HOST_OS=Linux \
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
    env -u CONVEYOR_HOOK_FIRE_LOG -u XDG_CONFIG_HOME HOME="$SW/home" XDG_DATA_HOME="$SW/data" PATH="$SW/bin:$PATH" CONVEYOR_HOST_OS=Linux \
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

# Bug it catches (#3649): dashboard.sh --loop launched dashboard_server.py, dashboard_stream.py, and child dashboard.sh
# cycles without exporting resolved CONVEYOR_MAIN and CONVEYOR_DASHBOARD_DIR, forcing every subprocess to re-run git and
# state-dir; exporting them must preserve installed-Board vs checkout/worktree selection at dashboard.sh:131-142.
LP=$T/loop-env
mkdir -p "$LP/main/.claude/scripts" "$LP/main/.claude/dashboard" "$LP/main/conveyor/lib" \
  "$LP/inst/.claude/scripts" "$LP/inst/.claude/dashboard" "$LP/inst/conveyor/lib" \
  "$LP/home" "$LP/bin" "$LP/data/conveyor/board-venv/bin"
git init -q -b main "$LP/main"
git -C "$LP/main" config user.name test && git -C "$LP/main" config user.email test@example.com
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_panels_history.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$LP/main/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$LP/main/conveyor/lib/"
printf '#!/usr/bin/env bash\n[ "${1-}" = state-dir ] && { printf "%%s\\n" "%s/state"; exit 0; }\nexit 1\n' "$LP" > "$LP/main/conveyor/conveyor.sh"
chmod +x "$LP/main/conveyor/conveyor.sh"
printf '<html></html>\n' > "$LP/main/.claude/dashboard/index.html"
git -C "$LP/main" add . && git -C "$LP/main" commit -qm init
git -C "$LP/main" worktree add -q --detach "$LP/wt"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_panels_history.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$LP/inst/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$LP/inst/conveyor/lib/"
mkfifo "$LP/srv.fifo" "$LP/stm.fifo" "$LP/cyc.fifo"
cat > "$LP/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
case "\${2:-}" in
  make-cert) echo "certificate kept: stub"; exit 0 ;;
esac
if [ ! -e "$LP/srv.env" ]; then
  printf '%s\t%s\n' "\${CONVEYOR_MAIN:-}" "\${CONVEYOR_DASHBOARD_DIR:-}" > "$LP/srv.env"
  printf 'ok\n' > "$LP/srv.fifo"
fi
exit 0
EOF
cat > "$LP/bin/python3" <<EOF
#!/usr/bin/env bash
if [ ! -e "$LP/stm.env" ]; then
  printf '%s\t%s\n' "\${CONVEYOR_MAIN:-}" "\${CONVEYOR_DASHBOARD_DIR:-}" > "$LP/stm.env"
  printf 'ok\n' > "$LP/stm.fifo"
fi
exit 0
EOF
cat > "$LP/bin/timeout" <<EOF
#!/usr/bin/env bash
if [ ! -e "$LP/cyc.env" ]; then
  printf '%s\t%s\n' "\${CONVEYOR_MAIN:-}" "\${CONVEYOR_DASHBOARD_DIR:-}" > "$LP/cyc.env"
  printf 'ok\n' > "$LP/cyc.fifo"
fi
exit 0
EOF
chmod +x "$LP/data/conveyor/board-venv/bin/python3" "$LP/bin/python3" "$LP/bin/timeout"
python3 -c 'import os, sys; os.setpgrp(); os.execvp(sys.argv[1], sys.argv[1:])' \
  env -u CONVEYOR_HOOK_FIRE_LOG -u CONVEYOR_MAIN -u CONVEYOR_DASHBOARD_DIR HOME="$LP/home" XDG_DATA_HOME="$LP/data" PATH="$LP/bin:$PATH" CONVEYOR_HOST_OS=Linux \
  bash "$LP/main/.claude/scripts/dashboard.sh" --loop </dev/null >/dev/null 2>"$LP/loop.err" &
LOOP_PID=$!
lp_s=$(timeout "$(loadlimit 15)" head -n 1 "$LP/srv.fifo" 2>/dev/null) || true
lp_f=$(timeout "$(loadlimit 15)" head -n 1 "$LP/stm.fifo" 2>/dev/null) || true
lp_c=$(timeout "$(loadlimit 15)" head -n 1 "$LP/cyc.fifo" 2>/dev/null) || true
kill -TERM "$LOOP_PID" 2>/dev/null || true
wait "$LOOP_PID" 2>/dev/null || true
kill -TERM -- -"$LOOP_PID" 2>/dev/null || true
LOOP_PID=''
[ "$lp_s:$lp_f:$lp_c" = ok:ok:ok ] || fail "--loop did not launch server, stream, and cycle (got $lp_s:$lp_f:$lp_c; err: $(cat "$LP/loop.err"))"
want_env="$LP/main"$'\t'"$LP/state/dashboard"
for role in srv stm cyc; do
  [ "$(cat "$LP/$role.env")" = "$want_env" ] || fail "--loop did not export resolved CONVEYOR_MAIN/CONVEYOR_DASHBOARD_DIR to $role: $(cat "$LP/$role.env") != $want_env"
done
# With exported CONVEYOR_MAIN/CONVEYOR_DASHBOARD_DIR, ensure_board preserves checkout, worktree, and installed-Board selection.
board_of() { CONVEYOR_MAIN=$LP/main CONVEYOR_DASHBOARD_DIR=$LP/state/dashboard bash -c 'source <(sed "/^case \"\${1:-}\" in/,\$d" "$0"); ensure_board; printf "%s\t%s\n" "$BOARD" "$VIEW_SRC"' "$1"; }
[ "$(board_of "$LP/main/.claude/scripts/dashboard.sh")" = "$LP/main/.claude"$'\t'"$LP/main/.claude/dashboard" ] || fail "checkout ensure_board mismatch"
[ "$(board_of "$LP/wt/.claude/scripts/dashboard.sh")" = "$LP/main/.claude"$'\t'"$LP/main/.claude/dashboard" ] || fail "worktree ensure_board mismatch"
[ "$(board_of "$LP/inst/.claude/scripts/dashboard.sh")" = "$LP/inst/.claude"$'\t'"$LP/inst/.claude/dashboard" ] || fail "installed-Board ensure_board mismatch"

# Bug it catches (#3706): page_files() omitted *.wasm, so copy_view() never installed vendored .wasm assets into $OUT
# and prune_view() never removed stale .wasm files left by an earlier release.
WV=$T/wasm-view
mkdir -p "$WV/src/vendor/ghostty" "$WV/out/vendor/ghostty" "$WV/out/cache"
printf '<html></html>\n' > "$WV/src/index.html"
printf 'export const ok = true;\n' > "$WV/src/vendor/ghostty/ghostty-web.js"
printf '\000asm\001\000\000\000\001\004\001\140\000\000' > "$WV/src/vendor/ghostty/ghostty-vt.wasm"
printf 'MIT License\n' > "$WV/src/vendor/ghostty/LICENSE"
printf '# Manifest\n' > "$WV/src/vendor/ghostty/README.md"
printf 'window.DASH = {};\n' > "$WV/out/data.js"
printf 'window.DASH_ALIVE = {};\n' > "$WV/out/alive.js"
printf '\000asmstale' > "$WV/out/vendor/ghostty/stale.wasm"
printf '\000asmold' > "$WV/out/old.wasm"
printf '\000asmcache' > "$WV/out/cache/keep.wasm"
wv_call() {
  CONVEYOR_MAIN="$LP/main" CONVEYOR_DASHBOARD_DIR="$WV/out" bash -c '
    source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
    VIEW_SRC=$1 OUT=$2
    eval "$3"
  ' "$HERE/dashboard.sh" "$WV/src" "$WV/out" "$1"
}
wv_files=$(wv_call 'view_files')
want_wv=$'index.html\nvendor/ghostty/ghostty-vt.wasm\nvendor/ghostty/ghostty-web.js'
[ "$wv_files" = "$want_wv" ] || fail "page_files()/view_files() mismatch for wasm assets: got [$wv_files]"
wv_call 'copy_view' || fail "copy_view failed with .wasm asset"
cmp -s "$WV/src/vendor/ghostty/ghostty-vt.wasm" "$WV/out/vendor/ghostty/ghostty-vt.wasm" || fail "copy_view did not copy binary ghostty-vt.wasm intact"
cmp -s "$WV/src/vendor/ghostty/ghostty-web.js" "$WV/out/vendor/ghostty/ghostty-web.js" || fail "copy_view did not copy ghostty-web.js"
[ ! -e "$WV/out/vendor/ghostty/LICENSE" ] && [ ! -e "$WV/out/vendor/ghostty/README.md" ] || fail "copy_view copied non-page vendor metadata"
[ ! -e "$WV/out/vendor/ghostty/stale.wasm" ] && [ ! -e "$WV/out/old.wasm" ] || fail "prune_view did not remove stale .wasm files"
[ -f "$WV/out/data.js" ] && [ -f "$WV/out/alive.js" ] && [ -f "$WV/out/cache/keep.wasm" ] || fail "prune_view removed runtime data or non-view cache/*.wasm"
[ -s "$WV/out/.view" ] && [ "$(cat "$WV/out/.view-files")" = "$want_wv" ] || fail "copy_view did not record .wasm in .view/.view-files"
# Empty list guard: prune_view with no source files deletes nothing.
wv_call 'prune_view ""' || fail "prune_view empty list returned non-zero"
[ -f "$WV/out/vendor/ghostty/ghostty-vt.wasm" ] || fail "prune_view empty list deleted installed .wasm"
# Removing all vendor/ghostty page files from source must prune the installed .wasm and .js via .view-files history.
rm -f "$WV/src/vendor/ghostty/ghostty-vt.wasm" "$WV/src/vendor/ghostty/ghostty-web.js"
wv_call 'copy_view' || fail "copy_view failed after removing .wasm from source"
[ ! -e "$WV/out/vendor/ghostty/ghostty-vt.wasm" ] && [ ! -e "$WV/out/vendor/ghostty/ghostty-web.js" ] || fail "prune_view did not remove dropped vendor/ghostty .wasm/.js"
[ -f "$WV/out/index.html" ] && [ -f "$WV/out/data.js" ] && [ -f "$WV/out/alive.js" ] && [ -f "$WV/out/cache/keep.wasm" ] || fail "prune_view dropped kept files after vendor removal"

# Bug it catches (#3764 slice 1): dashboard_service.sh install() omitted wsproto/h11 from the $BOARD_PY import check,
# skipped checking terminal.html/terminal.css/dashboard_term_service.sh, capped systemd at MemoryMax=256M, and dropped
# CONVEYOR_TERM_* overrides from generated launchd/systemd units.
IH=$T/install-hardening
IH_INST=$IH/inst/.claude
mkdir -p "$IH_INST/scripts" "$IH_INST/dashboard/parts" "$IH/inst/conveyor/lib" \
  "$IH/proj" "$IH/out" "$IH/home" "$IH/bin" "$IH/data/conveyor/board-venv/bin"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_panels_history.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$IH_INST/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$HERE/../../conveyor/lib/pluginpin.sh" "$HERE/../../conveyor/lib/selfupdate.sh" "$HERE/../../conveyor/lib/install.sh" "$HERE/../../conveyor/lib/installsystemd.sh" "$HERE/../../conveyor/lib/doctor.sh" "$HERE/../../conveyor/lib/efforts.json" "$HERE/../../conveyor/lib/mockup-max.json" "$IH/inst/conveyor/lib/"
printf '<html></html>\n' > "$IH_INST/dashboard/index.html"
printf 'body{}\n' > "$IH_INST/dashboard/ct-shell.css"
printf '/* shell */\n' > "$IH_INST/dashboard/parts/ct-shell.js"
printf '<html></html>\n' > "$IH_INST/dashboard/terminal.html"
printf 'body{}\n' > "$IH_INST/dashboard/terminal.css"
cp "$HERE/dashboard_term_service.sh" "$HERE/dashboard_term_probe.sh" "$IH_INST/scripts/"
cat > "$IH/bin/systemctl" <<EOF
#!/usr/bin/env bash
if [ "\${2:-}" = restart ]; then : > "$IH/restarted"; fi
exit 0
EOF
cat > "$IH/bin/launchctl" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = print ] && exit 1
exit 0
EOF
cat > "$IH/data/conveyor/board-venv/bin/python3" <<'EOF'
#!/usr/bin/env bash
case "${2:-}" in
  make-cert) echo "certificate kept: stub"; exit 0 ;;
  can-open) exit 0 ;;
esac
if [ "${1:-}" = -c ]; then
  if [ -n "${FAKE_MISSING_PKG:-}" ]; then
    case ",${2#import }," in
      *" $FAKE_MISSING_PKG,"*|*",$FAKE_MISSING_PKG,"*|*" $FAKE_MISSING_PKG "*) exit 1 ;;
    esac
  fi
  exit 0
fi
exit 0
EOF
chmod +x "$IH/bin/systemctl" "$IH/bin/launchctl" "$IH/data/conveyor/board-venv/bin/python3"
IH_SVC=$IH/home/.config/systemd/user/dashboard.service
IH_PLIST=$IH/home/Library/LaunchAgents/com.conveyor.dashboard.plist
ih_install() {
  rm -f "$IH_SVC" "$IH_PLIST" "$IH/restarted" "$IH/install.err"
  env -u CONVEYOR_HOOK_FIRE_LOG -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_TMUX_BIN \
    -u CONVEYOR_DASHBOARD_AUTH -u CONVEYOR_RULING_LOG -u XDG_CONFIG_HOME -u CONVEYOR_DASHBOARD_PORT \
    HOME="$IH/home" XDG_DATA_HOME="$IH/data" PATH="$IH/bin:$PATH" \
    CONVEYOR_MAIN="$IH/proj" CONVEYOR_DASHBOARD_DIR="$IH/out" \
    "$@" bash "$IH_INST/scripts/dashboard.sh" --install >/dev/null 2>"$IH/install.err"
}

for asset in "$IH_INST/dashboard/terminal.html" "$IH_INST/dashboard/terminal.css" "$IH_INST/scripts/dashboard_term_service.sh"; do
  saved=$(cat "$asset")
  rm -f "$asset"
  ! ih_install CONVEYOR_HOST_OS=Linux || fail "install() succeeded with missing asset: $asset"
  grep -qF "$asset" "$IH/install.err" || fail "install() error did not name missing asset $asset: $(cat "$IH/install.err")"
  [ ! -e "$IH_SVC" ] && [ ! -e "$IH/restarted" ] || fail "install() wrote unit or restarted with missing asset: $asset"
  : > "$asset"
  ! ih_install CONVEYOR_HOST_OS=Linux || fail "install() succeeded with empty asset: $asset"
  grep -qF "$asset" "$IH/install.err" || fail "install() error did not name empty asset $asset: $(cat "$IH/install.err")"
  [ ! -e "$IH_SVC" ] && [ ! -e "$IH/restarted" ] || fail "install() wrote unit or restarted with empty asset: $asset"
  printf '%s\n' "$saved" > "$asset"
done

# Bug it catches (E3): install() sources lib/install.sh, which sources lib/pluginpin.sh; without pluginpin.sh in the
# pre-check list, install() silently fell back to tmode='' instead of refusing and naming the missing file.
mv "$IH/inst/conveyor/lib/pluginpin.sh" "$IH/pluginpin.sh.bak"
! ih_install CONVEYOR_HOST_OS=Linux || fail "install() succeeded with missing pluginpin.sh"
grep -qF "$IH/inst/conveyor/lib/pluginpin.sh" "$IH/install.err" || fail "install() error did not name missing pluginpin.sh: $(cat "$IH/install.err")"
[ ! -e "$IH_SVC" ] && [ ! -e "$IH/restarted" ] || fail "install() wrote unit or restarted with missing pluginpin.sh"
mv "$IH/pluginpin.sh.bak" "$IH/inst/conveyor/lib/pluginpin.sh"

for pkg in wsproto h11; do
  ! ih_install CONVEYOR_HOST_OS=Linux FAKE_MISSING_PKG="$pkg" || fail "install() succeeded without $pkg importable by BOARD_PY"
  grep -qF "packages are missing" "$IH/install.err" || fail "install() error did not report missing $pkg: $(cat "$IH/install.err")"
  [ ! -e "$IH_SVC" ] && [ ! -e "$IH/restarted" ] || fail "install() wrote unit or restarted without $pkg"
done

# Bug it catches (#3767 E3): dashboard_service.sh install() refused an older venv lacking wsproto/h11 when terminal
# mode is off, disagreeing with boardpkgs_ok() and doctor(). Malformed policy must fail closed and still require them.
mkdir -p "$IH/auth"
printf '{"mode":"off"}\n' > "$IH/auth/dashboard-term.json"
for pkg in wsproto h11; do
  ih_install CONVEYOR_HOST_OS=Linux CONVEYOR_DASHBOARD_AUTH="$IH/auth/dashboard-auth.json" FAKE_MISSING_PKG="$pkg" \
    || fail "install() failed without $pkg when terminal mode is off: $(cat "$IH/install.err")"
done
! ih_install CONVEYOR_HOST_OS=Linux CONVEYOR_DASHBOARD_AUTH="$IH/auth/dashboard-auth.json" FAKE_MISSING_PKG=pyotp \
  || fail "install() succeeded without pyotp when terminal mode is off"
grep -qF "packages are missing" "$IH/install.err" || fail "install() error did not report missing pyotp in off mode: $(cat "$IH/install.err")"
printf '{bad json\n' > "$IH/auth/dashboard-term.json"
! ih_install CONVEYOR_HOST_OS=Linux CONVEYOR_DASHBOARD_AUTH="$IH/auth/dashboard-auth.json" FAKE_MISSING_PKG=wsproto \
  || fail "install() succeeded without wsproto when dashboard-term.json is malformed"
grep -qF "packages are missing" "$IH/install.err" || fail "install() error did not report missing wsproto on malformed policy: $(cat "$IH/install.err")"
# Symlinked policy pointing to mode off must fail closed and still require wsproto and h11.
printf '{"mode":"off"}\n' > "$IH/auth/off-target.json"
ln -sf "$IH/auth/off-target.json" "$IH/auth/dashboard-term.json"
for pkg in wsproto h11; do
  ! ih_install CONVEYOR_HOST_OS=Linux CONVEYOR_DASHBOARD_AUTH="$IH/auth/dashboard-auth.json" FAKE_MISSING_PKG="$pkg" \
    || fail "install() succeeded without $pkg when dashboard-term.json is a symlink"
  grep -qF "packages are missing" "$IH/install.err" || fail "install() error did not report missing $pkg on symlinked policy: $(cat "$IH/install.err")"
  [ ! -e "$IH_SVC" ] && [ ! -e "$IH/restarted" ] || fail "install() wrote unit or restarted without $pkg on symlinked policy"
done
rm -f "$IH/auth/dashboard-term.json" "$IH/auth/off-target.json"

# Bug it catches (#3927): dashboard_service.sh install() capped Linux dashboard.service at MemoryMax=512M, causing
# conveyor.sh snapshot (~3 GB on large projects) to swap heavily; unit must set MemoryMax=8G.
# Linux systemd unit: MemoryMax=8G and CONVEYOR_TERM_* omitted when unset.
ih_install CONVEYOR_HOST_OS=Linux || fail "Linux install() failed with all assets and packages: $(cat "$IH/install.err")"
grep -qxF 'MemoryMax=8G' "$IH_SVC" || fail "systemd unit did not set MemoryMax=8G: $(cat "$IH_SVC")"
! grep -qE '^MemoryMax=(256|512)M$' "$IH_SVC" || fail "systemd unit still contains MemoryMax=256M or 512M"
! grep -qE '^Environment="CONVEYOR_TERM_(SOCKET_DIR|SOCKET|TMUX_BIN)=' "$IH_SVC" \
  || fail "systemd unit included unset CONVEYOR_TERM_* env var: $(cat "$IH_SVC")"

# Linux systemd unit: set CONVEYOR_TERM_* vars are forwarded.
TERM_DIR="$IH/term dir"
TERM_SOCK="$IH/term dir/tmux.sock"
TERM_TMUX="$IH/bin/tmux"
ih_install CONVEYOR_HOST_OS=Linux \
  CONVEYOR_TERM_SOCKET_DIR="$TERM_DIR" CONVEYOR_TERM_SOCKET="$TERM_SOCK" CONVEYOR_TERM_TMUX_BIN="$TERM_TMUX" \
  || fail "Linux install() with CONVEYOR_TERM_* failed: $(cat "$IH/install.err")"
grep -qxF "Environment=\"CONVEYOR_TERM_SOCKET_DIR=$TERM_DIR\"" "$IH_SVC" || fail "systemd unit dropped CONVEYOR_TERM_SOCKET_DIR: $(cat "$IH_SVC")"
grep -qxF "Environment=\"CONVEYOR_TERM_SOCKET=$TERM_SOCK\"" "$IH_SVC" || fail "systemd unit dropped CONVEYOR_TERM_SOCKET: $(cat "$IH_SVC")"
grep -qxF "Environment=\"CONVEYOR_TERM_TMUX_BIN=$TERM_TMUX\"" "$IH_SVC" || fail "systemd unit dropped CONVEYOR_TERM_TMUX_BIN: $(cat "$IH_SVC")"

# macOS launchd plist: CONVEYOR_TERM_* omitted when unset and XML-escaped when set.
ih_install CONVEYOR_HOST_OS=Darwin || fail "Darwin install() failed with CONVEYOR_TERM_* unset: $(cat "$IH/install.err")"
! grep -qE '<key>CONVEYOR_TERM_(SOCKET_DIR|SOCKET|TMUX_BIN)</key>' "$IH_PLIST" \
  || fail "launchd plist included unset CONVEYOR_TERM_* env var: $(cat "$IH_PLIST")"

TERM_DIR_XML="$IH/term&dir"
ih_install CONVEYOR_HOST_OS=Darwin \
  CONVEYOR_TERM_SOCKET_DIR="$TERM_DIR_XML" CONVEYOR_TERM_SOCKET="$TERM_SOCK" CONVEYOR_TERM_TMUX_BIN="$TERM_TMUX" \
  || fail "Darwin install() with CONVEYOR_TERM_* failed: $(cat "$IH/install.err")"
grep -qF "<key>CONVEYOR_TERM_SOCKET_DIR</key><string>$IH/term&amp;dir</string>" "$IH_PLIST" \
  || fail "launchd plist dropped or mis-escaped CONVEYOR_TERM_SOCKET_DIR: $(cat "$IH_PLIST")"
grep -qF "<key>CONVEYOR_TERM_SOCKET</key><string>$TERM_SOCK</string>" "$IH_PLIST" \
  || fail "launchd plist dropped CONVEYOR_TERM_SOCKET: $(cat "$IH_PLIST")"
grep -qF "<key>CONVEYOR_TERM_TMUX_BIN</key><string>$TERM_TMUX</string>" "$IH_PLIST" \
  || fail "launchd plist dropped CONVEYOR_TERM_TMUX_BIN: $(cat "$IH_PLIST")"

# Bug it catches (#3783 slice 4, D4): dashboard_service.sh hardcoded $HOME/.config/systemd/user/dashboard.service on
# install() and uninstall(), wrote unescaped systemd unit values (and accepted newlines), and dropped CONVEYOR_DASHBOARD_PORT.
# 1. Custom XDG_CONFIG_HOME on install and uninstall (leaving default $HOME/.config decoy untouched).
IH_XDG=$IH/xdg-cfg
IH_XDG_SVC=$IH_XDG/systemd/user/dashboard.service
mkdir -p "${IH_SVC%/*}"
printf 'decoy\n' > "$IH_SVC"
rm -f "$IH_XDG_SVC" "$IH/restarted" "$IH/install.err"
env -u CONVEYOR_HOOK_FIRE_LOG -u CONVEYOR_DASHBOARD_PORT -u CONVEYOR_DASHBOARD_AUTH -u CONVEYOR_RULING_LOG \
  HOME="$IH/home" XDG_CONFIG_HOME="$IH_XDG" XDG_DATA_HOME="$IH/data" PATH="$IH/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$IH/proj" CONVEYOR_DASHBOARD_DIR="$IH/out" \
  bash "$IH_INST/scripts/dashboard.sh" --install >/dev/null 2>"$IH/install.err" \
  || fail "Linux install() with custom XDG_CONFIG_HOME failed: $(cat "$IH/install.err")"
[ -s "$IH_XDG_SVC" ] || fail "install() did not write unit under custom XDG_CONFIG_HOME ($IH_XDG_SVC)"
[ "$(cat "$IH_SVC")" = decoy ] || fail "install() overwrote $IH_SVC instead of using XDG_CONFIG_HOME"
grep -qxF "Environment=\"XDG_CONFIG_HOME=$IH_XDG\"" "$IH_XDG_SVC" \
  || fail "systemd unit omitted XDG_CONFIG_HOME: $(cat "$IH_XDG_SVC")"
! grep -qE '^Environment="CONVEYOR_DASHBOARD_PORT=' "$IH_XDG_SVC" \
  || fail "systemd unit included unset CONVEYOR_DASHBOARD_PORT: $(cat "$IH_XDG_SVC")"
env HOME="$IH/home" XDG_CONFIG_HOME="$IH_XDG" PATH="$IH/bin:$PATH" CONVEYOR_HOST_OS=Linux \
  bash "$IH_INST/scripts/dashboard.sh" --uninstall >/dev/null 2>&1 \
  || fail "Linux uninstall() with custom XDG_CONFIG_HOME failed"
[ ! -e "$IH_XDG_SVC" ] || fail "uninstall() did not remove unit under custom XDG_CONFIG_HOME"
[ "$(cat "$IH_SVC")" = decoy ] || fail "uninstall() deleted $IH_SVC instead of XDG_CONFIG_HOME unit"
rm -f "$IH_SVC"

# 2. CONVEYOR_DASHBOARD_PORT forwarding on Linux systemd and macOS launchd (and omitted when unset on macOS).
ih_install CONVEYOR_HOST_OS=Linux CONVEYOR_DASHBOARD_PORT=8791 \
  || fail "Linux install() with CONVEYOR_DASHBOARD_PORT failed: $(cat "$IH/install.err")"
grep -qxF 'Environment="CONVEYOR_DASHBOARD_PORT=8791"' "$IH_SVC" \
  || fail "systemd unit dropped CONVEYOR_DASHBOARD_PORT: $(cat "$IH_SVC")"
ih_install CONVEYOR_HOST_OS=Darwin || fail "Darwin install() with unset CONVEYOR_DASHBOARD_PORT failed: $(cat "$IH/install.err")"
! grep -qF '<key>CONVEYOR_DASHBOARD_PORT</key>' "$IH_PLIST" \
  || fail "launchd plist included unset CONVEYOR_DASHBOARD_PORT: $(cat "$IH_PLIST")"
ih_install CONVEYOR_HOST_OS=Darwin CONVEYOR_DASHBOARD_PORT=8791 \
  || fail "Darwin install() with CONVEYOR_DASHBOARD_PORT failed: $(cat "$IH/install.err")"
grep -qF '<key>CONVEYOR_DASHBOARD_PORT</key><string>8791</string>' "$IH_PLIST" \
  || fail "launchd plist dropped CONVEYOR_DASHBOARD_PORT: $(cat "$IH_PLIST")"

# 3. Systemd value escaping (% in Description, % \ " $ in ExecStart, % \ " in Environment) and newline refusal.
ESC_ROOT=$IH/'esc%a$b"c\d'
ESC_OUT=$IH/'out%u$v'
ESC_HOME=$IH/'home%u$v"q\s'
ESC_SOCK=$IH/'sock%u$v"q\s'
ESC_XDG=$IH/'cfg%u'
ESC_SVC=$ESC_XDG/systemd/user/dashboard.service
mkdir -p "$ESC_HOME" "$ESC_OUT" "$ESC_XDG"
cp -r "$IH/inst" "$ESC_ROOT"
env -u CONVEYOR_HOOK_FIRE_LOG -u CONVEYOR_DASHBOARD_AUTH -u CONVEYOR_RULING_LOG -u CONVEYOR_DASHBOARD_PORT \
  HOME="$ESC_HOME" XDG_CONFIG_HOME="$ESC_XDG" XDG_DATA_HOME="$IH/data" PATH="$IH/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$IH/proj" CONVEYOR_DASHBOARD_DIR="$ESC_OUT" \
  CONVEYOR_TERM_SOCKET_DIR="$ESC_SOCK" \
  bash "$ESC_ROOT/.claude/scripts/dashboard.sh" --install >/dev/null 2>"$IH/install.err" \
  || fail "Linux install() with special systemd characters failed: $(cat "$IH/install.err")"
grep -qxF "Description=Conveyor dashboard: re-collects $IH/out%%u\$v/data.js every 60 s" "$ESC_SVC" \
  || fail "systemd Description= did not escape %: $(cat "$ESC_SVC")"
grep -qxF "ExecStart=\"$BASH\" \"$IH/esc%%a\$\$b\\\"c\\\\d/.claude/scripts/dashboard.sh\" --loop" "$ESC_SVC" \
  || fail "systemd ExecStart= did not escape % \\ \" \$: $(cat "$ESC_SVC")"
grep -qxF "Environment=\"HOME=$IH/home%%u\$v\\\"q\\\\s\"" "$ESC_SVC" \
  || fail "systemd Environment= HOME did not escape % \\ \": $(cat "$ESC_SVC")"
grep -qxF "Environment=\"CONVEYOR_TERM_SOCKET_DIR=$IH/sock%%u\$v\\\"q\\\\s\"" "$ESC_SVC" \
  || fail "systemd Environment= CONVEYOR_TERM_SOCKET_DIR did not escape % \\ \": $(cat "$ESC_SVC")"
rm -f "$IH_SVC" "$IH/restarted" "$IH/install.err"
! ih_install CONVEYOR_HOST_OS=Linux CONVEYOR_DASHBOARD_PORT=$'8791\nExecStart=/bin/false' \
  || fail "install() accepted newline in CONVEYOR_DASHBOARD_PORT"
grep -qF 'dashboard: refusing CONVEYOR_DASHBOARD_PORT containing newline' "$IH/install.err" \
  || fail "install() error did not report dashboard newline refusal for CONVEYOR_DASHBOARD_PORT: $(cat "$IH/install.err")"
[ ! -e "$IH_SVC" ] && [ ! -e "$IH/restarted" ] \
  || fail "install() wrote unit or restarted on newline in CONVEYOR_DASHBOARD_PORT"

# Bug it catches (#3764 slice 2): dashboard.sh --loop cleanup() sent SIGTERM to dashboard_server.py and exited
# immediately without waiting for the 2 s graceful WS close (1012) drain, letting systemd/launchd SIGKILL it mid-drain.
SD=$T/sigterm-drain
mkdir -p "$SD/.claude/scripts" "$SD/conveyor/lib" "$SD/proj" "$SD/out" "$SD/home" "$SD/bin" "$SD/data/conveyor/board-venv/bin"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_panels_history.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$SD/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$SD/conveyor/lib/"
mkfifo "$SD/srv.fifo"
cat > "$SD/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
case "\${2:-}" in
  make-cert) echo "certificate kept: stub"; exit 0 ;;
esac
if [ "\${FAKE_SRV_MODE:-}" = drain ]; then
  trap 'sleep 0.3; printf "drained\n" > "$SD/drained"; exit 0' TERM # sleep: simulate 0.3 s WS drain before exit
  printf 'ready\n' > "$SD/srv.fifo"
  while :; do sleep 1 & wait \$!; done # sleep: hold stub server alive until SIGTERM arrives
else
  trap '' TERM
  printf '%s\n' "\$\$" > "$SD/hang.pid"
  printf 'ready\n' > "$SD/srv.fifo"
  while :; do sleep 1 & wait \$!; done # sleep: simulate hung server ignoring SIGTERM past 2 s
fi
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$SD/bin/timeout"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SD/bin/python3"
chmod +x "$SD/data/conveyor/board-venv/bin/python3" "$SD/bin/timeout" "$SD/bin/python3"

# 1. Server drains cleanly in 0.3 s: --loop must wait until the server finishes draining before exiting.
# loop: a direct wait_srv/cleanup call cannot verify --loop's EXIT/TERM trap setup and signal handoff to the server child.
rm -f "$SD/drained"
FAKE_SRV_MODE=drain env -u CONVEYOR_HOOK_FIRE_LOG HOME="$SD/home" XDG_DATA_HOME="$SD/data" PATH="$SD/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$SD/proj" CONVEYOR_DASHBOARD_DIR="$SD/out" \
  bash "$SD/.claude/scripts/dashboard.sh" --loop </dev/null >/dev/null 2>"$SD/drain.err" &
LOOP_PID=$!
[ "$(timeout "$(loadlimit 15)" head -n 1 "$SD/srv.fifo")" = ready ] || fail "drain stub server did not start (err: $(cat "$SD/drain.err"))"
kill -TERM "$LOOP_PID" 2>/dev/null || true
wait "$LOOP_PID" 2>/dev/null || true
LOOP_PID=''
[ "$(cat "$SD/drained" 2>/dev/null)" = drained ] \
  || fail "dashboard.sh --loop exited before dashboard_server.py finished its SIGTERM drain"

# 2. Server ignores SIGTERM (hung past 2 s): --loop must force-stop it and exit promptly rather than hanging.
# loop: a direct wait_srv/cleanup call cannot verify --loop's full SIGTERM trap path, watchdog SIGKILL, and exit latency.
rm -f "$SD/srv.fifo" && mkfifo "$SD/srv.fifo"
t0=$SECONDS
python3 -c 'import os, sys; os.setpgrp(); os.execvp(sys.argv[1], sys.argv[1:])' \
  env -u CONVEYOR_HOOK_FIRE_LOG FAKE_SRV_MODE=hang HOME="$SD/home" XDG_DATA_HOME="$SD/data" PATH="$SD/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$SD/proj" CONVEYOR_DASHBOARD_DIR="$SD/out" \
  bash "$SD/.claude/scripts/dashboard.sh" --loop </dev/null >/dev/null 2>"$SD/hang.err" &
LOOP_PID=$!
[ "$(timeout "$(loadlimit 15)" head -n 1 "$SD/srv.fifo")" = ready ] || fail "hang stub server did not start (err: $(cat "$SD/hang.err"))"
kill -TERM "$LOOP_PID" 2>/dev/null || true
wait "$LOOP_PID" 2>/dev/null || true
hang_pid=$(cat "$SD/hang.pid" 2>/dev/null || true)
[ -z "$hang_pid" ] || ! kill -0 "$hang_pid" 2>/dev/null || fail "dashboard.sh --loop left hung server PID $hang_pid alive after 2 s timeout"
kill -KILL -- -"$LOOP_PID" 2>/dev/null || true
LOOP_PID=''
elapsed=$((SECONDS - t0))
[ "$elapsed" -le 5 ] || fail "dashboard.sh --loop waited too long for hung server: ${elapsed}s"

# 3. RESTART_FILES tracks all WS shutdown files so auto --update triggers the graceful drain restart.
rf_list=$(bash -c 'source "$1" && printf "%s\n" "${RESTART_FILES[@]}"' _ "$HERE/dashboard_service.sh")
for f in .claude/scripts/dashboard.sh .claude/scripts/dashboard_server.py .claude/scripts/dashboard_server_term_ws_attach.py .claude/scripts/dashboard_server_term_ws.py; do
  grep -qxF "$f" <<<"$rf_list" || fail "RESTART_FILES missing $f"
done

# Bug it catches (D3, #3809; E1): dashboard.sh --install created $OUT, scrubbed data.js, wrote dashboard.service, and ran
# systemctl mutations when systemd --user was absent instead of printing foreground Board and conveyor-term commands,
# or probed systemd --user before can-open so setup never saw the missing-admin refusal.
NS=$T/no-systemd
mkdir -p "$NS/home" "$NS/config" "$NS/data/conveyor/board-venv/bin" "$NS/bin" "$NS/rulings" "$NS/out-existing"
printf '%s\n' "$OLD_DASH" > "$NS/out-existing/data.js"
cat > "$NS/data/conveyor/board-venv/bin/python3" <<'EOF'
#!/usr/bin/env bash
case "${2:-}" in
  can-open)
    if [ "${FAKE_CAN_OPEN_RC:-0}" -ne 0 ]; then
      echo '"No login on this device" is off and no dashboard admin has a usable password' >&2
      exit "$FAKE_CAN_OPEN_RC"
    fi
    exit 0 ;;
  make-cert) echo "certificate kept: stub"; exit 0 ;;
esac
exit 0
EOF
cat > "$NS/bin/systemctl" <<EOF
#!/usr/bin/env bash
case " \$* " in *" show-environment "*) exit 1 ;; esac
echo "\$*" >> "$NS/mutated"
exit 1
EOF
chmod +x "$NS/data/conveyor/board-venv/bin/python3" "$NS/bin/systemctl"
ns_install() {
  local outdir=$1
  shift
  env -u CONVEYOR_HOOK_FIRE_LOG -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_TMUX_BIN \
    -u CONVEYOR_RULING_LOG -u CONVEYOR_DASHBOARD_PORT \
    HOME="$NS/home" XDG_CONFIG_HOME="$NS/config" XDG_DATA_HOME="$NS/data" PATH="$NS/bin:$PATH" \
    CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$IH/proj" CONVEYOR_DASHBOARD_DIR="$outdir" \
    CONVEYOR_DASHBOARD_AUTH="$NS/rulings/dashboard-auth.json" \
    "$@" bash "$IH_INST/scripts/dashboard.sh" --install 2>&1
}
# 1. Default terminal mode (local): prints Board command with CONVEYOR_MAIN and conveyor-term run command; mutates nothing.
rc=0
ns_out=$(ns_install "$NS/out-new") || rc=$?
[ "$rc" -ne 0 ] || fail "dashboard.sh --install succeeded without systemd --user: $ns_out"
[ ! -e "$NS/mutated" ] || fail "dashboard.sh --install ran mutating systemctl: $(cat "$NS/mutated")"
[ ! -e "$NS/config/systemd/user/dashboard.service" ] || fail "dashboard.sh --install wrote unit without systemd --user"
[ ! -e "$NS/out-new" ] || fail "dashboard.sh --install created \$OUT without systemd --user"
grep -qF "CONVEYOR_MAIN=$IH/proj" <<<"$ns_out" && grep -qF "$IH_INST/scripts/dashboard.sh --loop" <<<"$ns_out" \
  || fail "dashboard.sh --install missing resolved Board command: $ns_out"
grep -qF "$IH_INST/scripts/dashboard_term_service.sh run" <<<"$ns_out" \
  || fail "dashboard.sh --install missing conveyor-term foreground command in local mode: $ns_out"
# 2. Existing data.js is not scrubbed when systemd --user is absent.
rc=0
ns_install "$NS/out-existing" >/dev/null || rc=$?
[ "$rc" -ne 0 ] || fail "dashboard.sh --install succeeded without systemd --user (existing out)"
[ "$(cat "$NS/out-existing/data.js")" = "$OLD_DASH" ] \
  || fail "dashboard.sh --install scrubbed data.js without systemd --user"
# 3. Terminal mode off: omits conveyor-term foreground command.
printf '{"mode":"off"}\n' > "$NS/rulings/dashboard-term.json"
rc=0
ns_out=$(ns_install "$NS/out-new") || rc=$?
[ "$rc" -ne 0 ] || fail "dashboard.sh --install succeeded without systemd --user (mode off)"
! grep -qF 'dashboard_term_service.sh run' <<<"$ns_out" \
  || fail "dashboard.sh --install printed conveyor-term command when mode is off: $ns_out"
# 4. Malformed terminal policy: reports error instead of silently treating as off.
printf '{bad json\n' > "$NS/rulings/dashboard-term.json"
rc=0
ns_out=$(ns_install "$NS/out-new") || rc=$?
[ "$rc" -ne 0 ] || fail "dashboard.sh --install succeeded without systemd --user (bad policy)"
grep -qF 'could not read terminal policy' <<<"$ns_out" && ! grep -qF 'dashboard_term_service.sh run' <<<"$ns_out" \
  || fail "dashboard.sh --install hid malformed terminal policy: $ns_out"
# 5. E1: can-open refusal runs before the systemd --user probe and suppresses the foreground hint.
printf '{"mode":"off"}\n' > "$NS/rulings/dashboard-term.json"
rc=0
ns_out=$(ns_install "$NS/out-new" env FAKE_CAN_OPEN_RC=1) || rc=$?
[ "$rc" -ne 0 ] || fail "dashboard.sh --install succeeded when can-open failed without systemd --user"
grep -qF '"No login on this device" is off' <<<"$ns_out" \
  && ! grep -qF 'run the Board in the foreground instead' <<<"$ns_out" \
  || fail "dashboard.sh --install hid can-open refusal behind systemd probe: $ns_out"
[ ! -e "$NS/mutated" ] && [ ! -e "$NS/out-new" ] && [ ! -e "$NS/config/systemd/user/dashboard.service" ] \
  || fail "dashboard.sh --install mutated state on can-open failure without systemd --user"

# Bug it catches (#3869 slice 1): dashboard.sh --update on an installed Board wrote no $OUT/conveyor-update.json and
# did not schedule self-update apply --auto under policy/pin/skip/refused/quiet-window/backoff guards, while
# checkout-mode Boards must keep origin/main fast-forward and RESTART_FILES restart unchanged.
CU=$T/conveyor-update
mkdir -p "$CU/plugin-src" "$CU/home/.local/share/conveyor/versions"
git init -q -b main "$CU/plugin-src"
git -C "$CU/plugin-src" config user.name test && git -C "$CU/plugin-src" config user.email test@example.com
echo old > "$CU/plugin-src/v.txt" && git -C "$CU/plugin-src" add v.txt && git -C "$CU/plugin-src" commit -qm old
CU_SHA_OLD=$(git -C "$CU/plugin-src" rev-parse HEAD)
echo new > "$CU/plugin-src/v.txt" && git -C "$CU/plugin-src" commit -qam new
CU_SHA_NEW=$(git -C "$CU/plugin-src" rev-parse HEAD)
git -C "$CU/plugin-src" checkout -q -b oth "$CU_SHA_OLD"
echo oth > "$CU/plugin-src/v.txt" && git -C "$CU/plugin-src" commit -qam oth
CU_SHA_OTH=$(git -C "$CU/plugin-src" rev-parse HEAD)
CU_SHA_UNK=$(printf '4%.0s' {1..40})
git clone -q --bare "$CU/plugin-src" "$CU/home/.local/share/conveyor/versions/mirror.git"
CU_INST=$CU/versions/$CU_SHA_OLD
mkdir -p "$CU_INST/.claude/scripts" "$CU_INST/conveyor" "$CU/proj" "$CU/other" "$CU/out" "$CU/home" "$CU/xdg/conveyor/machine" "$CU/bin"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_panels_history.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$CU_INST/.claude/scripts/"
mkdir -p "$CU_INST/conveyor/lib"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$CU_INST/conveyor/lib/"

# Initialize project repo + bare origin with one commit ahead so installed mode must leave it untouched.
git init -q -b main "$CU/proj"
git -C "$CU/proj" config user.name test && git -C "$CU/proj" config user.email test@example.com
echo base > "$CU/proj/file.txt" && git -C "$CU/proj" add file.txt && git -C "$CU/proj" commit -qm base
git clone -q --bare "$CU/proj" "$CU/origin.git"
git -C "$CU/proj" remote add origin "$CU/origin.git"
git -C "$CU/proj" fetch -q origin
git clone -q "$CU/origin.git" "$CU/remote-work"
git -C "$CU/remote-work" config user.name test && git -C "$CU/remote-work" config user.email test@example.com
echo next > "$CU/remote-work/file.txt" && git -C "$CU/remote-work" commit -qam next && git -C "$CU/remote-work" push -q origin main
CU_BASE=$(git -C "$CU/proj" rev-parse HEAD)
CU_HEAD_NEXT=$(git -C "$CU/remote-work" rev-parse HEAD)

# Fake date supporting fixed epoch via CU_NOW for deterministic quiet-window and 3600 s backoff tests.
REAL_DATE=$(command -v date)
cat > "$CU/bin/date" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = '+%s' ] && [ -n "\${CU_NOW:-}" ]; then printf '%s\\n' "\$CU_NOW"; exit 0; fi
exec "$REAL_DATE" "\$@"
EOF
chmod +x "$CU/bin/date"
# Stub conveyor.sh in the installed version dir; logs every subcommand and serves fixtures from $CU.
cat > "$CU_INST/conveyor/conveyor.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CU/conv.log"
case "\${1:-} \${2:-}" in
  "self-update status")
    [ "\${CU_STATUS_RC:-0}" -eq 0 ] || { echo "status boom" >&2; exit "\$CU_STATUS_RC"; }
    cat "$CU/status.json" ;;
  "self-update check")
    cat "$CU/check.json"
    exit "\${CU_CHECK_RC:-0}" ;;
  "self-update apply")
    if [ "\${CU_APPLY_RC:-0}" -ne 0 ]; then echo "apply boom" >&2; exit "\$CU_APPLY_RC"; fi
    if [ -n "\${CU_APPLY_WORKER:-}" ]; then printf '%s\n' "\$CU_APPLY_WORKER" > "$CU/xdg/conveyor/machine/self-update.json"; fi
    [ -z "\${CU_APPLY_OUT:-}" ] || printf '%s\n' "\$CU_APPLY_OUT"
    exit 0 ;;
  *) exit 99 ;;
esac
EOF
chmod +x "$CU_INST/conveyor/conveyor.sh"

cu_fixtures() { # <mode> <when> <windowUtc> <pin_json> <refused_json> <latest_ver> <latest_commit> [check_err] [run_commit]
  local mode=$1 when=$2 win=$3 pin=$4 ref=$5 lver=$6 lcom=$7 cerr=${8:-null} rcom=${9-$CU_SHA_OLD}
  jq -cn --arg v "1.0.0" --arg c "$rcom" --arg m "$mode" --arg w "$when" --arg win "$win" \
    --argjson pin "$pin" --argjson ref "$ref" '{
      running: {version: $v, commit: (if $c == "" then null else $c end), source: "install", machineCommit: (if $c == "" then null else $c end), defaultVersion: (if $c == "" then null else $c end), defaultVersionPath: "/x/default-version"},
      policy: {mode: $m, channel: "releases", when: $w, windowUtc: $win, checkMinutes: 30, keepVersions: 3, pin: $pin},
      pin: $pin,
      launcher: {path: "/home/dev/.local/bin/conveyor", state: "user-managed", target: null},
      cache: null,
      installed: [{commit: (if $c == "" then null else $c end), version: $v}],
      activity: {activeCards: 0, releaseRunning: false, releaseRepo: null},
      projects: [{repo: "proj", main: "/proj", refused: $ref, activeCards: 0, releaseRunning: false}]
    }' > "$CU/status.json"
  jq -cn --arg lv "$lver" --arg lc "$lcom" --argjson e "$cerr" '{
    checkedAt: "2026-12-20T23:30:00Z",
    channel: "releases",
    latest: (if $lc == "" then null else {version: $lv, commit: $lc, publishedAt: "2026-12-20T20:00:00Z", url: "https://example.com/r/\($lv)", notes: "notes"} end),
    error: $e
  }' > "$CU/check.json"
}
cu_run() { # <epoch> [extra env...]
  local now=$1; shift
  : > "$CU/conv.log"
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$CU/home" XDG_CONFIG_HOME="$CU/xdg" XDG_DATA_HOME="$CU/home/.local/share" PATH="$CU/bin:$PATH" \
    CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$CU/proj" CONVEYOR_DASHBOARD_DIR="$CU/out" CU_NOW="$now" \
    "$@" bash "$CU_INST/.claude/scripts/dashboard.sh" --update 2>"$CU/upd.err"
}
cu_assert_no_tmp() {
  [ -z "$(find "$CU/out" -maxdepth 1 -name '.conveyor-update.json.*')" ] || fail "leftover temp file in $CU/out"
}

# UTC helper epochs on 2026-12-20:
E_2259=$(date -u -d '2026-12-20T22:59:00Z' +%s)
E_2330=$(date -u -d '2026-12-20T23:30:00Z' +%s)
E_0130=$(date -u -d '2026-12-21T01:30:00Z' +%s)
E_0200=$(date -u -d '2026-12-21T02:00:00Z' +%s)
E_0830=$(date -u -d '2026-12-20T08:30:00Z' +%s)
E_0900=$(date -u -d '2026-12-20T09:00:00Z' +%s)

# 1. Outside midnight-wrap window (23:00-02:00 at 22:59 and 02:00): populates conveyor-update.json atomically
# (replacing a pre-existing symlink without writing through it), skips apply, and leaves git untouched.
printf '{"state":"idle","step":5}\n' > "$CU/xdg/conveyor/machine/self-update.json"
printf '{"sentinel":true}\n' > "$CU/update-target.json"
rm -f "$CU/out/conveyor-update.json" && ln -s "$CU/update-target.json" "$CU/out/conveyor-update.json"
cu_fixtures auto window 23:00-02:00 null null v1.1.0 "$CU_SHA_NEW"
cu_run "$E_2259" || fail "installed --update failed outside window: $(cat "$CU/upd.err")"
cu_assert_no_tmp
[ ! -L "$CU/out/conveyor-update.json" ] && [ -f "$CU/out/conveyor-update.json" ] \
  && [ "$(cat "$CU/update-target.json")" = '{"sentinel":true}' ] \
  || fail "write_conveyor_update wrote through symlink instead of replacing it atomically"
rm -f "$CU/update-target.json"
[ "$(git -C "$CU/proj" rev-parse HEAD)" = "$CU_BASE" ] || fail "installed --update moved project checkout"
[ "$(jq -r '.install' "$CU/out/update.json")" = "${CU_SHA_OLD:0:12}" ] || fail "installed --update broke update.json"
[ "$(jq -c '[.current.version, .latest.version, .policy.windowUtc, .pin, .launcher.state, .worker.state, .autoApplied, .autoSkipReason, .error]' "$CU/out/conveyor-update.json")" \
  = '["1.0.0","v1.1.0","23:00-02:00",null,"user-managed","idle",false,"outside-window",null]' ] \
  || fail "conveyor-update.json mismatch outside 22:59 window: $(cat "$CU/out/conveyor-update.json")"
! grep -qF 'self-update apply' "$CU/conv.log" || fail "auto-apply ran at 22:59 outside 23:00-02:00 window"
cu_run "$E_0200" || fail "installed --update failed at window end 02:00"
[ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = outside-window ] && ! grep -qF 'self-update apply' "$CU/conv.log" \
  || fail "auto-apply ran at exclusive end bound 02:00"

# 2. Inside midnight-wrap window (23:30 and 01:30): triggers apply --auto and refreshes worker progress in conveyor-update.json.
cu_run "$E_2330" CU_APPLY_WORKER='{"state":"staging","step":1}' || fail "installed --update failed inside 23:30 window"
grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "auto-apply did not run at 23:30 inside 23:00-02:00"
[ "$(jq -c '[.autoApplied, .autoSkipReason, .worker.state, .worker.step]' "$CU/out/conveyor-update.json")" = '[true,null,"staging",1]' ] \
  || fail "conveyor-update.json did not record autoApplied and fresh worker: $(cat "$CU/out/conveyor-update.json")"
cu_run "$E_0130" || fail "installed --update failed inside 01:30 window"
grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "auto-apply did not run at 01:30 inside 23:00-02:00"

# 3. Leading-zero hours (08:00-09:00) avoid bash octal errors; equal bounds and malformed windows fail closed.
cu_fixtures auto window 08:00-09:00 null null v1.1.0 "$CU_SHA_NEW"
cu_run "$E_0830" && grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "08:00-09:00 window failed at 08:30"
cu_run "$E_0900" && ! grep -qF 'self-update apply' "$CU/conv.log" || fail "08:00-09:00 window ran at 09:00"
for badw in '03:00-03:00' '25:00-02:00' 'bad'; do
  bash -c 'source "$1" && in_update_window "$2" "$3"' _ "$HERE/dashboard_service.sh" "$badw" "$E_0830" \
    && fail "in_update_window accepted invalid/empty window: $badw" || true
done

# 4. Pin pause, mode notify/off, and up-to-date commit skip auto-apply.
CU_PIN=$(jq -cn --arg c "$CU_SHA_OLD" '{version:"v1.0.0",commit:$c,at:"2026-12-20T00:00:00Z",by:"owner",reason:"hold"}')
cu_fixtures auto idle 03:00-05:00 "$CU_PIN" null v1.1.0 "$CU_SHA_NEW"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoSkipReason, .pin.version]' "$CU/out/conveyor-update.json")" = '["pinned","v1.0.0"]' ] \
  || fail "pin did not pause auto-apply: $(cat "$CU/out/conveyor-update.json")"
for m in notify off; do
  cu_fixtures "$m" idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
  cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
    && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = "mode:$m" ] \
    || fail "mode $m did not skip auto-apply"
done
cu_fixtures auto idle 03:00-05:00 null null v1.0.0 "$CU_SHA_OLD"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = up-to-date ] \
  || fail "up-to-date commit triggered auto-apply"

# 5. Skipped tag/commit and malformed/symlinked update-dismissed.json fail closed.
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
printf '{"skipped":"v1.1.0"}\n' > "$CU/out/update-dismissed.json"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = skipped ] \
  || fail "skipped tag did not prevent auto-apply"
printf '{"skipped":"%s"}\n' "$CU_SHA_NEW" > "$CU/out/update-dismissed.json"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = skipped ] \
  || fail "skipped commit did not prevent auto-apply"
printf '{"skipped":"v1.0.9"}\n' > "$CU/out/update-dismissed.json"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "non-matching skipped tag blocked auto-apply"
printf '{"skipped":"v1.1.0","extra":1}\n' > "$CU/out/update-dismissed.json"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = dismissed-invalid ] \
  && [ "$(jq -r '.error' "$CU/out/conveyor-update.json")" != null ] \
  || fail "malformed update-dismissed.json did not fail closed: $(cat "$CU/out/conveyor-update.json")"
printf '{"skipped":null}\n' > "$CU/dismissed-target.json"
rm -f "$CU/out/update-dismissed.json" && ln -s "$CU/dismissed-target.json" "$CU/out/update-dismissed.json"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = dismissed-invalid ] \
  || fail "symlinked update-dismissed.json did not fail closed"
rm -f "$CU/out/update-dismissed.json" "$CU/dismissed-target.json"

# 6. Refused commit guard skips matching target and allows a different target.
CU_REF=$(jq -cn --arg c "$CU_SHA_NEW" '{commit:$c,reason:"pack check failed",since:"2026-12-20T00:00:00Z"}')
cu_fixtures auto idle 03:00-05:00 null "$CU_REF" v1.1.0 "$CU_SHA_NEW"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = refused ] \
  || fail "refused commit did not prevent auto-apply"
CU_REF_OTH=$(jq -cn --arg c "$CU_SHA_OTH" '{commit:$c,reason:"other",since:"2026-12-20T00:00:00Z"}')
cu_fixtures auto idle 03:00-05:00 null "$CU_REF_OTH" v1.1.0 "$CU_SHA_NEW"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "unrelated refused commit blocked auto-apply"

# 7. Active worker holding self-update.lock skips apply --auto with in-progress and no error; stale unlocked state still runs.
printf '{"state":"draining","step":3}\n' > "$CU/xdg/conveyor/machine/self-update.json"
(
  exec 7>>"$CU/xdg/conveyor/machine/self-update.lock"
  flock -n 7 || fail "could not lock self-update.lock"
  cu_run "$E_2330" 7>&- || fail "installed --update failed while worker held lock: $(cat "$CU/upd.err")"
)
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason, .error, .worker.state]' "$CU/out/conveyor-update.json")" = '[false,"in-progress",null,"draining"]' ] \
  && ! grep -qF 'auto-apply failed' "$CU/upd.err" \
  || fail "running worker triggered auto-apply or recorded error: log=$(cat "$CU/conv.log") err=$(cat "$CU/upd.err") json=$(cat "$CU/out/conveyor-update.json")"
cu_run "$E_2330" || fail "installed --update failed with stale unlocked self-update.json"
grep -qxF 'self-update apply --auto' "$CU/conv.log" && [ "$(jq -r '.autoApplied' "$CU/out/conveyor-update.json")" = true ] \
  || fail "stale unlocked self-update.json blocked auto-apply: $(cat "$CU/out/conveyor-update.json")"

# 8. Failed auto-apply records error and sets autoApplied false instead of hiding the failure.
cu_run "$E_2330" CU_APPLY_RC=1 || fail "installed --update exited non-zero on apply error"
[ "$(jq -c '[.autoApplied, ((.error // "") | contains("apply boom"))]' "$CU/out/conveyor-update.json")" = '[false,true]' ] \
  || fail "failed auto-apply hid error: $(cat "$CU/out/conveyor-update.json")"

# 8b. Bug it catches (#3921 E2): deferred belt-busy exit 0 from apply --auto was recorded as autoApplied true.
cu_run "$E_2330" CU_APPLY_OUT="conveyor: auto-update deferred (belt-busy) for v1.1.0 (${CU_SHA_NEW:0:7}): proj (issue #1 is ready)" \
  CU_APPLY_WORKER='{"state":"idle","reason":"belt-busy"}' || fail "installed --update failed on belt-busy deferral"
[ "$(jq -c '[.autoApplied, .autoSkipReason, .error, .worker.reason]' "$CU/out/conveyor-update.json")" = '[false,"belt-busy",null,"belt-busy"]' ] \
  || fail "deferred belt-busy auto-apply was recorded as applied: $(cat "$CU/out/conveyor-update.json")"

# 9. Failed auto-check backs off for 3600 s, retries at 3600 s, clears on success, and treats future stamp as expired.
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW" '"network unreachable"'
cu_run "$E_2330" CU_CHECK_RC=1 || fail "installed --update failed on failed check"
[ "$(cat "$CU/out/cache/conveyor-update-failed-at")" = "$E_2330" ] || fail "failed check did not write backoff stamp"
[ "$(jq -c '[.autoApplied, .autoSkipReason, .error, (.backoffUntil != null)]' "$CU/out/conveyor-update.json")" = '[false,"check-failed","network unreachable",true]' ] \
  || fail "failed check payload mismatch: $(cat "$CU/out/conveyor-update.json")"
cu_run $((E_2330 + 3599)) || fail "installed --update failed during backoff"
! grep -qF 'self-update check' "$CU/conv.log" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoSkipReason, .error]' "$CU/out/conveyor-update.json")" = '["backoff","network unreachable"]' ] \
  || fail "check retried before 3600 s backoff elapsed: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
cu_run $((E_2330 + 3600)) || fail "installed --update failed after backoff elapsed"
grep -qxF 'self-update check --json' "$CU/conv.log" && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ ! -e "$CU/out/cache/conveyor-update-failed-at" ] && [ "$(jq -r '.backoffUntil' "$CU/out/conveyor-update.json")" = null ] \
  || fail "check did not retry or clear backoff at 3600 s"
printf '%s\n' "$((E_2330 + 9999))" > "$CU/out/cache/conveyor-update-failed-at"
cu_run "$E_2330" || fail "installed --update failed with future backoff stamp"
grep -qxF 'self-update check --json' "$CU/conv.log" && [ ! -e "$CU/out/cache/conveyor-update-failed-at" ] \
  || fail "future backoff stamp was not treated as expired"

# 10. Checkout-mode Board (board_install empty) keeps origin/main fast-forward and does not write conveyor-update.json.
rm -f "$CU/out/conveyor-update.json"
mkdir -p "$CU/proj/.claude/dashboard" "$CU/proj/.claude/scripts"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_panels_history.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$CU/proj/.claude/scripts/"
mkdir -p "$CU/proj/conveyor/lib"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$CU/proj/conveyor/lib/"
rm -f "$CU/out/cache/update-fetched"
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$CU/home" XDG_CONFIG_HOME="$CU/xdg" XDG_DATA_HOME="$CU/home/.local/share" PATH="$CU/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$CU/proj" CONVEYOR_DASHBOARD_DIR="$CU/out" CU_NOW="$E_2330" \
  bash "$CU/proj/.claude/scripts/dashboard.sh" --update 2>"$CU/upd.err" \
  || fail "checkout-mode --update failed: $(cat "$CU/upd.err")"
[ "$(git -C "$CU/proj" rev-parse HEAD)" = "$CU_HEAD_NEXT" ] || fail "checkout-mode --update did not fast-forward origin/main"
[ ! -e "$CU/out/conveyor-update.json" ] || fail "checkout-mode --update wrote conveyor-update.json"
[ "$(jq -c '[.install, .error, .moved.to]' "$CU/out/update.json")" = "[null,null,\"${CU_HEAD_NEXT:0:12}\"]" ] \
  || fail "checkout-mode --update wrote wrong update.json: $(cat "$CU/out/update.json")"

# 11. Bug it catches (#3921): in mode auto, a running commit newer than the release target started self-update apply
# --auto instead of skipping with older, and unreadable/missing/shallow commit order did not fail closed with unknown-order.
cu_fixtures auto idle 03:00-05:00 null null v1.0.0 "$CU_SHA_OLD" null "$CU_SHA_NEW"
cu_run "$E_2330" || fail "installed --update failed for older target: $(cat "$CU/upd.err")"
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"older"]' ] \
  || fail "older target was not skipped with older: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.2.0 "$CU_SHA_UNK" null "$CU_SHA_NEW"
cu_run "$E_2330" || fail "installed --update failed for unknown target: $(cat "$CU/upd.err")"
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"unknown-order"]' ] \
  || fail "missing target commit did not skip with unknown-order: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW" null ""
cu_run "$E_2330" || fail "installed --update failed with missing running commit: $(cat "$CU/upd.err")"
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"unknown-order"]' ] \
  || fail "missing running commit did not skip with unknown-order: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
mkdir -p "$CU/shallow/conveyor/versions"
git clone -q --depth 1 --branch main "file://$CU/plugin-src" "$CU/shallow/conveyor/versions/mirror.git"
git -C "$CU/shallow/conveyor/versions/mirror.git" fetch -q --depth 1 origin oth
sh_ord=$(bash -c 'source "$1" && p_commit_order "$2" "$3" "$4"' _ "$HERE/../../conveyor/lib/portable.sh" "$CU_SHA_OTH" "$CU_SHA_NEW" "$CU/shallow/conveyor/versions")
[ "$sh_ord" = unknown-order ] || fail "shallow repo non-ancestor did not return unknown-order: got [$sh_ord]"
# Unfetched newer commit on origin (missing from mirror.git, as when every project pins plugin.commit) must fetch into
# mirror.git before checking order so automatic updates do not stall on unknown-order.
git -C "$CU/plugin-src" checkout -q main
echo unf > "$CU/plugin-src/v.txt" && git -C "$CU/plugin-src" commit -qam unf
CU_SHA_UNF=$(git -C "$CU/plugin-src" rev-parse HEAD)
! git -C "$CU/home/.local/share/conveyor/versions/mirror.git" cat-file -e "$CU_SHA_UNF^{commit}" 2>/dev/null \
  || fail "CU_SHA_UNF unexpectedly present in mirror.git before update"
CU_UNF=$CU/unf/$CU_SHA_OLD
mkdir -p "$CU_UNF/.claude/scripts" "$CU_UNF/conveyor/lib"
git init -q -b main "$CU_UNF" && git -C "$CU_UNF" remote add origin "$CU/plugin-src"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_panels_history.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$CU_UNF/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" \
  "$HERE/../../conveyor/lib/portable.sh" "$HERE/../../conveyor/lib/install.sh" "$HERE/../../conveyor/lib/installsystemd.sh" \
  "$HERE/../../conveyor/lib/pluginpin.sh" "$HERE/../../conveyor/lib/selfupdate.sh" "$CU_UNF/conveyor/lib/"
cp "$CU_INST/conveyor/conveyor.sh" "$CU_UNF/conveyor/conveyor.sh" && chmod +x "$CU_UNF/conveyor/conveyor.sh"
cu_fixtures auto idle 03:00-05:00 null null v1.3.0 "$CU_SHA_UNF" null "$CU_SHA_OLD"
: > "$CU/conv.log"
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$CU/home" XDG_CONFIG_HOME="$CU/xdg" XDG_DATA_HOME="$CU/home/.local/share" PATH="$CU/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$CU/other" CONVEYOR_DASHBOARD_DIR="$CU/out" CU_NOW="$E_2330" \
  bash "$CU_UNF/.claude/scripts/dashboard.sh" --update 2>"$CU/upd.err" \
  || fail "installed --update failed for unfetched target: $(cat "$CU/upd.err")"
git -C "$CU/home/.local/share/conveyor/versions/mirror.git" cat-file -e "$CU_SHA_UNF^{commit}" 2>/dev/null \
  && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[true,null]' ] \
  || fail "unfetched newer target was not fetched and applied: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.4.0 "$CU_SHA_UNK" null "$CU_SHA_OLD"
: > "$CU/conv.log"
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$CU/home" XDG_CONFIG_HOME="$CU/xdg" XDG_DATA_HOME="$CU/home/.local/share" PATH="$CU/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$CU/other" CONVEYOR_DASHBOARD_DIR="$CU/out" CU_NOW="$E_2330" \
  bash "$CU_UNF/.claude/scripts/dashboard.sh" --update 2>"$CU/upd.err" \
  || fail "installed --update failed for unreachable target: $(cat "$CU/upd.err")"
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"unknown-order"]' ] \
  || fail "unreachable target after fetch did not skip with unknown-order: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"

# 12. Bug it catches (#3921): update_installed() repeated automatic self-update targets whose last automatic entry in
# self-update-history.jsonl ended failed or cancelled; new targets, manual entries, and legacy entries without .auto
# must proceed, while corrupt or symlinked history fails closed with history-invalid.
HIST=$CU/xdg/conveyor/machine/self-update-history.jsonl
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
jq -cn --arg c "$CU_SHA_NEW" '{state:"failed",kind:"update",target:{commit:$c},auto:true,error:"boom"}' > "$HIST"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"failed-before"]' ] \
  || fail "failed-before history did not skip auto-apply: $(cat "$CU/out/conveyor-update.json")"
jq -cn --arg c "$CU_SHA_NEW" '{state:"idle",kind:"update",target:{commit:$c},auto:true,error:"cancelled"}' > "$HIST"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"cancelled-before"]' ] \
  || fail "cancelled-before history did not skip auto-apply: $(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.2.0 "$CU_SHA_OTH"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[true,null]' ] \
  || fail "new target was blocked by prior target's history: $(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
jq -cn --arg c "$CU_SHA_NEW" '{state:"failed",kind:"update",target:{commit:$c},auto:false,error:"manual"}' >> "$HIST"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[true,null]' ] \
  || fail "manual apply entry did not clear skip: $(cat "$CU/out/conveyor-update.json")"
jq -cn --arg c "$CU_SHA_NEW" '{state:"failed",kind:"update",target:{commit:$c},error:"legacy"}' > "$HIST"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  || fail "legacy history entry without auto field blocked auto-apply"
printf '{}\n123\n' > "$HIST"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason, ((.error // "") | contains("line 2"))]' "$CU/out/conveyor-update.json")" = '[false,"history-invalid",true]' ] \
  || fail "non-object history line did not fail closed with line number: $(cat "$CU/out/conveyor-update.json")"
printf '{"state":"done"}\n' > "$CU/hist-target.jsonl"
rm -f "$HIST" && ln -s "$CU/hist-target.jsonl" "$HIST"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"history-invalid"]' ] \
  || fail "symlinked history did not fail closed: $(cat "$CU/out/conveyor-update.json")"
rm -f "$HIST" "$CU/hist-target.jsonl"

# Moved from dashboard.test.sh (--update, #3227): it brings forward only the checkout the Board's code is in. Bug: a
# Board installed for a project (its code outside the project, CONVEYOR_MAIN the project) fast-forwarded the project's
# main and said its unpushed commits were the Board's "Not updated". Keep installed-mode --update hermetic.
UM=$T/update-mode
mkdir -p "$UM/main" "$UM/out" "$UM/userhome/.config/conveyor" "$UM/userhome/.cache/conveyor" "$UM/bin"
git init -q -b main "$UM/main"
umg() { git -C "$UM/main" -c user.email=t@t -c user.name=t "$@"; }
umg commit -q --allow-empty -m "feat: base commit"
printf '%s\n' '{"updates":{"mode":"off"}}' > "$UM/userhome/.config/conveyor/host.json"
jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{checkedAt: $at, channel: "releases", latest: null, error: null}' > "$UM/userhome/.cache/conveyor/update-check.json"
# stub: prevent self-update check from querying GitHub if cache misses
printf '#!/usr/bin/env bash\nexit 1\n' > "$UM/bin/gh" && chmod +x "$UM/bin/gh"
umrun() {
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$UM/userhome" XDG_CONFIG_HOME="$UM/userhome/.config" XDG_CACHE_HOME="$UM/userhome/.cache" \
    PATH="$UM/bin:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$UM/main" CONVEYOR_DASHBOARD_DIR="$UM/out" \
    timeout "$(loadlimit 30)" bash "$HERE/dashboard.sh" --update || fail "--update exited non-zero (line ${BASH_LINENO[0]})"
  rm -f "$UM/out/cache/update-fetched"
}
umrec() { jq -e "$1" "$UM/out/update.json" >/dev/null || fail "$2 (jq: $1; update.json: $(cat "$UM/out/update.json" 2>/dev/null))"; }
git clone -q --bare "$UM/main" "$UM/origin.git" && umg remote add origin "$UM/origin.git" && umg fetch -q origin
git clone -q "$UM/origin.git" "$UM/other"
umg commit -q --allow-empty -m "feat: one" && umg commit -q --allow-empty -m "feat: two"
umrun
umrec '.error == null and .ahead == null and .moved == null and .head == null and (.install | type == "string" and length > 0)' \
  "an installed Board reported the project's 2 unpushed commits as its own code not updated"
umg reset -q --hard origin/main; um_at=$(umg rev-parse HEAD)
git -C "$UM/other" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "feat: three" && git -C "$UM/other" push -q origin main
umrun
[ "$(umg rev-parse HEAD)" = "$um_at" ] || fail "an installed Board's --update moved the project's main, which its code is not in"
mkdir -p "$UM/main/.claude/dashboard"
umrun
[ "$(umg rev-parse HEAD)" = "$(git -C "$UM/other" rev-parse HEAD)" ] || fail "a Board in its own checkout did not bring that checkout forward to origin/main"
umrec '.error == null and .install == null and (.moved | objects)' "a Board in its own checkout wrote no move, or an install"
umg commit -q --allow-empty -m "feat: four"
umrun
umrec '.error == "main has 1 commit(s) that origin/main does not; it is left as it is" and .ahead == 1' \
  "a Board in its own checkout no longer reports that checkout's unpushed commits"

echo "dashboard-service: ok"
