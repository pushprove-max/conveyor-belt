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
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$SW/versions/$INST_V/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$HERE/../../conveyor/lib/pluginpin.sh" "$HERE/../../conveyor/lib/selfupdate.sh" "$HERE/../../conveyor/lib/install.sh" "$HERE/../../conveyor/lib/installsystemd.sh" "$HERE/../../conveyor/lib/installboard.sh" "$HERE/../../conveyor/lib/doctor.sh" "$HERE/../../conveyor/lib/efforts.json" "$HERE/../../conveyor/lib/mockup-max.json" "$SW/versions/$INST_V/conveyor/lib/"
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

# Step 3: when data.js already names this Board's own release, --loop leaves panels.health.data.update intact,
# and installed-mode --loop writes no started-commit.
printf '%s\n' "$CUR_DASH" > "$SW/out/data.js"
run_loop_once
sw_kept=$(sed '1s/^window\.DASH = //; $s/;[[:space:]]*$//' "$SW/served-data.js")
[ "$(jq -c '[.panels.health.data.update.install, .panels.board.data.ok]' <<<"$sw_kept")" = '["bbbbbbbbbbbb",true]' ] \
  || fail "--loop scrubbed this Board's own release row from data.js: $sw_kept"
[ ! -e "$SW/out/started-commit" ] || fail "installed-mode --loop wrote started-commit"
# Bug it catches (#4777): a Foreman's start in another shell could not find the project of a Board that no service runs,
# or of one that was started with an XDG_DATA_HOME of its own, as here.
[ "$(cat "$SW/home/.local/share/conveyor/board-main")" = "$SW/proj" ] || fail "--loop did not record the Board's project"

# Bug it catches (#3649): dashboard.sh --loop launched dashboard_server.py, dashboard_stream.py, and child dashboard.sh
# cycles without exporting resolved CONVEYOR_MAIN and CONVEYOR_DASHBOARD_DIR, forcing every subprocess to re-run git and
# state-dir; exporting them must preserve installed-Board vs checkout/worktree selection at dashboard.sh:131-142.
LP=$T/loop-env
mkdir -p "$LP/main/.claude/scripts" "$LP/main/.claude/dashboard" "$LP/main/conveyor/lib" \
  "$LP/inst/.claude/scripts" "$LP/inst/.claude/dashboard" "$LP/inst/conveyor/lib" \
  "$LP/home" "$LP/bin" "$LP/data/conveyor/board-venv/bin"
git init -q -b main "$LP/main"
git -C "$LP/main" config user.name test && git -C "$LP/main" config user.email test@example.com
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$LP/main/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$LP/main/conveyor/lib/"
printf '#!/usr/bin/env bash\n[ "${1-}" = state-dir ] && { [ "${2-}" = --dashboard ] && printf "%%s\\n" "%s/ext-dashboard" || printf "%%s\\n" "%s/state"; exit 0; }\nexit 1\n' "$LP" "$LP" > "$LP/main/conveyor/conveyor.sh"
chmod +x "$LP/main/conveyor/conveyor.sh"
printf '<html></html>\n' > "$LP/main/.claude/dashboard/index.html"
git -C "$LP/main" add . && git -C "$LP/main" commit -qm init
git -C "$LP/main" worktree add -q --detach "$LP/wt"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$LP/inst/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$LP/inst/conveyor/lib/"
mkfifo "$LP/srv.fifo" "$LP/stm.fifo" "$LP/cyc.fifo"
cat > "$LP/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
case "\${2:-}" in
  make-cert) echo "certificate kept: stub"; exit 0 ;;
esac
if [ ! -e "$LP/srv.env" ]; then
  printf '%s\t%s\n' "\${CONVEYOR_MAIN:-}" "\${CONVEYOR_DASHBOARD_DIR:-}" > "$LP/srv.env"
  cat "\${CONVEYOR_DASHBOARD_DIR:-}/started-commit" > "$LP/srv.started" 2>/dev/null || :
  printf 'ok\n' > "$LP/srv.fifo"
fi
exit 0
EOF
cat > "$LP/bin/python3" <<EOF
#!/usr/bin/env bash
if [ ! -e "$LP/stm.env" ]; then
  printf '%s\t%s\n' "\${CONVEYOR_MAIN:-}" "\${CONVEYOR_DASHBOARD_DIR:-}" > "$LP/stm.env"
  cat "\${CONVEYOR_DASHBOARD_DIR:-}/started-commit" > "$LP/stm.started" 2>/dev/null || :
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
want_env="$LP/main"$'\t'"$LP/ext-dashboard"
for role in srv stm cyc; do
  [ "$(cat "$LP/$role.env")" = "$want_env" ] || fail "--loop did not export resolved CONVEYOR_MAIN/CONVEYOR_DASHBOARD_DIR to $role: $(cat "$LP/$role.env") != $want_env"
done
# Bug it catches (#3956): --loop must record HEAD in $OUT/started-commit before launching server and live feed.
lp_head=$(git -C "$LP/main" rev-parse HEAD)
for role in srv stm; do
  [ "$(cat "$LP/$role.started" 2>/dev/null)" = "$lp_head" ] \
    || fail "--loop did not write HEAD ($lp_head) to started-commit before starting $role: got [$(cat "$LP/$role.started" 2>/dev/null)]"
done
# With exported CONVEYOR_MAIN/CONVEYOR_DASHBOARD_DIR, ensure_board preserves checkout, worktree, and installed-Board selection.
board_of() { CONVEYOR_MAIN=$LP/main CONVEYOR_DASHBOARD_DIR=$LP/ext-dashboard bash -c 'source <(sed "/^case \"\${1:-}\" in/,\$d" "$0"); ensure_board; printf "%s\t%s\n" "$BOARD" "$VIEW_SRC"' "$1"; }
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
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$IH_INST/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$HERE/../../conveyor/lib/pluginpin.sh" "$HERE/../../conveyor/lib/selfupdate.sh" "$HERE/../../conveyor/lib/install.sh" "$HERE/../../conveyor/lib/installsystemd.sh" "$HERE/../../conveyor/lib/installboard.sh" "$HERE/../../conveyor/lib/doctor.sh" "$HERE/../../conveyor/lib/efforts.json" "$HERE/../../conveyor/lib/mockup-max.json" "$IH/inst/conveyor/lib/"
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
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$SD/.claude/scripts/"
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

# Installed-Board update_installed() checks live in dashboard-service-conveyor-update.test.sh (1000-line limit).

# Bug it catches (#3956): update() restarted only on its own fast-forward, so when the engine or a plain git command
# moved the checkout (or main was ahead / fetch failed) the Board kept old server code in memory; RESTART_FILES also
# omitted dashboard_server_notes.py and dashboard_server_testsreset.py.
SC=$T/started-commit
mkdir -p "$SC/main/.claude/dashboard" "$SC/main/.claude/scripts" "$SC/main/conveyor/lib" "$SC/out" "$SC/home" "$SC/bin"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$SC/main/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$SC/main/conveyor/lib/"
printf '<html></html>\n' > "$SC/main/.claude/dashboard/index.html"
printf '# v1\n' > "$SC/main/.claude/scripts/dashboard_server_notes.py"
printf '# v1\n' > "$SC/main/.claude/scripts/dashboard_server_testsreset.py"
printf 'v1\n' > "$SC/main/note.txt"
git init -q -b main "$SC/main"
scg() { git -C "$SC/main" -c user.email=t@example.com -c user.name=test "$@"; }
scg add . && scg commit -qm base
SC_A=$(scg rev-parse HEAD)
git clone -q --bare "$SC/main" "$SC/origin.git"
scg remote add origin "$SC/origin.git" && scg fetch -q origin
git clone -q "$SC/origin.git" "$SC/other"
sc_other() { git -C "$SC/other" -c user.email=t@example.com -c user.name=test "$@"; }
cat > "$SC/bin/systemctl" <<EOF
#!/usr/bin/env bash
if [ "\${2:-}" = --no-block ] && [ "\${3:-}" = restart ]; then
  echo restart >> "$SC/restarts"
  exit "\${SC_RESTART_RC:-0}"
fi
exit 0
EOF
chmod +x "$SC/bin/systemctl"
sc_restarts() { if [ -f "$SC/restarts" ]; then wc -l < "$SC/restarts" | tr -d ' '; else echo 0; fi; }
sc_run() {
  rm -f "$SC/out/cache/update-fetched" "$SC/restarts" "$SC/upd.err"
  env -u CONVEYOR_HOOK_FIRE_LOG -u XDG_DATA_HOME HOME="$SC/home" XDG_CONFIG_HOME="$SC/home/.config" XDG_CACHE_HOME="$SC/home/.cache" \
    PATH="$SC/bin:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$SC/main" CONVEYOR_DASHBOARD_DIR="$SC/out" \
    "$@" bash "$SC/main/.claude/scripts/dashboard.sh" --update 2>"$SC/upd.err"
}
sc_rec() { jq -e "$1" "$SC/out/update.json" >/dev/null || fail "$2 (jq: $1; update.json: $(cat "$SC/out/update.json" 2>/dev/null))"; }

# 1. Plain git move A -> B changing dashboard_server_notes.py restarts once and records moved A->B with restart: true.
printf '%s\n' "$SC_A" > "$SC/out/started-commit"
printf '# v2\n' > "$SC/other/.claude/scripts/dashboard_server_notes.py"
sc_other commit -qam notes-v2 && sc_other push -q origin main
scg fetch -q origin && scg merge -q --ff-only origin/main
SC_B=$(scg rev-parse HEAD)
sc_run || fail "#3956 case 1 --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 1 ] || fail "#3956 case 1: expected 1 restart, got $(sc_restarts)"
sc_rec ".error == null and .ahead == null and .moved.from == \"${SC_A:0:12}\" and .moved.to == \"${SC_B:0:12}\" and .moved.restart == true" \
  "#3956 case 1: wrong update.json after external move changing restart file"

# 2. After restarted loop writes B as started-commit, next --update does not restart and keeps moved.
printf '%s\n' "$SC_B" > "$SC/out/started-commit"
sc_run || fail "#3956 case 2 --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 2: restarted again after started-commit updated to B"
sc_rec ".moved.from == \"${SC_A:0:12}\" and .moved.to == \"${SC_B:0:12}\" and .moved.restart == true" \
  "#3956 case 2: lost moved record after restarted loop"

# 3. Plain git move changing no restart file causes no restart and writes no moved record.
rm -f "$SC/out/update.json"
printf 'v2\n' > "$SC/other/note.txt"
sc_other commit -qam note-v2 && sc_other push -q origin main
scg fetch -q origin && scg merge -q --ff-only origin/main
SC_C=$(scg rev-parse HEAD)
sc_run || fail "#3956 case 3 --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 3: restarted on non-restart file change"
sc_rec '.error == null and .moved == null' "#3956 case 3: wrote moved record when no restart file changed"

# 4. An installed version must not suppress restart, retries or the ahead report after an external move.
mkdir -p "$SC/home/.local/share/conveyor/versions/$SC_A" "$SC/home/.config/conveyor" "$SC/out/cache"
cp "$HERE/hostfile.sh" "$SC/main/.claude/scripts/"
cp "$HERE/../../conveyor/lib/selfupdate.sh" "$SC/main/conveyor/lib/"
echo '{}' > "$SC/home/.config/conveyor/host.json"
date +%s > "$SC/out/cache/cli-versions-failed-at"
printf '%s\n' "$SC_C" > "$SC/out/started-commit"
printf '# v2\n' > "$SC/main/.claude/scripts/dashboard_server_testsreset.py"
scg commit -qam ahead-testsreset
SC_D=$(scg rev-parse HEAD)
sc_run || fail "#3956 case 4 --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 1 ] || fail "#3956 case 4: expected restart when main ahead with restart file changed"
sc_rec ".ahead == 1 and .error == \"main has 1 commit(s) that origin/main does not; it is left as it is\" and .moved.from == \"${SC_C:0:12}\" and .moved.to == \"${SC_D:0:12}\" and .moved.restart == true" \
  "#3956 case 4: ahead/error/moved mismatch"

# 5. Fetch failure on main with a restart file changed since started-commit restarts and keeps the fetch error.
printf '%s\n' "$SC_C" > "$SC/out/started-commit"
rm -f "$SC/out/update.json"
scg remote set-url origin "$SC/missing-origin.git"
sc_run || fail "#3956 case 5 --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 1 ] || fail "#3956 case 5: expected restart when fetch failed with restart file changed"
sc_rec "(.error | startswith(\"origin/main could not be fetched:\")) and .moved.from == \"${SC_C:0:12}\" and .moved.to == \"${SC_D:0:12}\" and .moved.restart == true" \
  "#3956 case 5: fetch error or moved missing"
scg remote set-url origin "$SC/origin.git"

# 6. Failed restart records restartFailed: true with ahead null (so Health shows the restart-failed error, not the ahead message), retries on next --update, and clears on success.
! sc_run env SC_RESTART_RC=1 || fail "#3956 case 6: expected non-zero exit when restart fails"
[ "$(sc_restarts)" = 1 ] || fail "#3956 case 6: expected 1 failed restart attempt"
sc_rec ".ahead == null and .moved.restartFailed == true and (.error | contains(\"restart failed\"))" \
  "#3956 case 6: failed restart should clear ahead so Health shows the restart-failed error"
sc_run || fail "#3956 case 6 retry --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 1 ] || fail "#3956 case 6: owed restart did not retry"
sc_rec '.ahead == 1 and .moved.restartFailed == null and .moved.restart == true' \
  "#3956 case 6: restartFailed did not clear after successful retry"

# 7. Another branch and MERGE_HEAD leave behaviour unchanged (no restart from started-commit).
printf '%s\n' "$SC_C" > "$SC/out/started-commit"
rm -f "$SC/out/update.json"
scg checkout -q -b topic "$SC_D"
sc_run || fail "#3956 case 7a --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 7a: restarted on non-main branch"
scg checkout -q main
printf '%s\n' "$SC_C" > "$SC/main/.git/MERGE_HEAD"
sc_run || fail "#3956 case 7b --update failed: $(cat "$SC/upd.err")"
rm -f "$SC/main/.git/MERGE_HEAD"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 7b: restarted while MERGE_HEAD present"

# 8. Missing, empty, multi-line, symlinked, and unknown started-commit cause no restart by themselves;
# a fast-forward by the Board changing a restart file still restarts.
scg reset -q --hard "$SC_C"
rm -f "$SC/out/update.json" "$SC/out/started-commit"
sc_run || fail "#3956 case 8a (missing) --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 8a: missing started-commit caused restart"
: > "$SC/out/started-commit"
sc_run || fail "#3956 case 8b (empty) --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 8b: empty started-commit caused restart"
printf '%s\n%s\n' "$SC_A" "$SC_C" > "$SC/out/started-commit"
sc_run || fail "#3956 case 8c (multi-line) --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 8c: multi-line started-commit caused restart"
printf '%s\n' "$(printf 'f%.0s' {1..40})" > "$SC/out/started-commit"
sc_run || fail "#3956 case 8d (unknown) --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 8d: unknown started-commit caused restart"
printf '%s\n' "$SC_A" > "$SC/started-target" && ln -sf "$SC/started-target" "$SC/out/started-commit"
sc_run || fail "#3956 case 8e (symlink) --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 0 ] || fail "#3956 case 8e: symlinked started-commit caused restart"
rm -f "$SC/out/started-commit" "$SC/started-target"
# An SSH Board with a local install must still fast-forward and restart on new Board code.
echo '{"host":"remote-build","ssh":"remote-build","main":"/remote/project"}' > "$SC/home/.config/conveyor/host.json"
printf '# v3\n' > "$SC/other/.claude/scripts/dashboard_server_notes.py"
sc_other commit -qam notes-v3 && sc_other push -q origin main
SC_E=$(sc_other rev-parse HEAD)
sc_run || fail "#3956 case 8f (ff without started-commit) --update failed: $(cat "$SC/upd.err")"
[ "$(sc_restarts)" = 1 ] || fail "#3956 case 8f: fast-forward changing restart file did not restart without started-commit"
sc_rec ".error == null and .moved.from == \"${SC_C:0:12}\" and .moved.to == \"${SC_E:0:12}\" and .moved.restart == true" \
  "#3956 case 8f: wrong update.json after fast-forward without started-commit"

# Moved from dashboard.test.sh (--update, #3227): it brings forward only the checkout the Board's code is in. Bug: a
# Board installed for a project (its code outside the project, CONVEYOR_MAIN the project) fast-forwarded the project's
# main and said its unpushed commits were the Board's "Not updated". Keep installed-mode --update hermetic.
UM=$T/update-mode
mkdir -p "$UM/main" "$UM/out/cache" "$UM/userhome/.config/conveyor" "$UM/userhome/.cache/conveyor" "$UM/bin"
git init -q -b main "$UM/main"
umg() { git -C "$UM/main" -c user.email=t@t -c user.name=t "$@"; }
umg commit -q --allow-empty -m "feat: base commit"
printf '%s\n' '{"updates":{"mode":"off"}}' > "$UM/userhome/.config/conveyor/host.json"
jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{checkedAt: $at, channel: "releases", latest: null, error: null}' > "$UM/userhome/.cache/conveyor/update-check.json"
# Keep umrun hermetic: skip cli_versions_collect() probing host CLIs or upstream registries.
date +%s > "$UM/out/cache/cli-versions-failed-at"
# stub: prevent self-update check from querying GitHub if cache misses
printf '#!/usr/bin/env bash\nexit 1\n' > "$UM/bin/gh" && chmod +x "$UM/bin/gh"
umrun() {
  env -u CONVEYOR_HOOK_FIRE_LOG -u XDG_DATA_HOME HOME="$UM/userhome" XDG_CONFIG_HOME="$UM/userhome/.config" XDG_CACHE_HOME="$UM/userhome/.cache" \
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

# Bug caught (#3990 E1): drop_legacy_dashboard removed the legacy <state-dir>/dashboard folder without migrating
# saved settings (open.json, time.json, billing.json, update-dismissed.json), usage history, or Foreman notes,
# and deleted it even if migration failed; --loop must also migrate before starting dashboard_server.py.
LM=$T/legacy-migrate
mkdir -p "$LM/main/.claude/scripts" "$LM/main/.claude/dashboard/parts" "$LM/main/conveyor/lib" \
  "$LM/state/dashboard/cache" "$LM/state/dashboard/foremen/demo" "$LM/ext-dashboard" \
  "$LM/home" "$LM/cfg" "$LM/data/conveyor/board-venv/bin" "$LM/bin" "$LM/custom"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$LM/main/.claude/scripts/"
cp "$HERE/dashboard_term_service.sh" "$HERE/dashboard_term_probe.sh" "$LM/main/.claude/scripts/"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$HERE/../../conveyor/lib/pluginpin.sh" "$HERE/../../conveyor/lib/selfupdate.sh" "$HERE/../../conveyor/lib/install.sh" "$HERE/../../conveyor/lib/installsystemd.sh" "$HERE/../../conveyor/lib/installboard.sh" "$HERE/../../conveyor/lib/doctor.sh" "$HERE/../../conveyor/lib/efforts.json" "$HERE/../../conveyor/lib/mockup-max.json" "$LM/main/conveyor/lib/"
printf '#!/usr/bin/env bash\n[ "${1-}" = state-dir ] && { [ "${2-}" = --dashboard ] && printf "%%s\\n" "%s/ext-dashboard" || printf "%%s\\n" "%s/state"; exit 0; }\nexit 1\n' "$LM" "$LM" > "$LM/main/conveyor/conveyor.sh"
chmod +x "$LM/main/conveyor/conveyor.sh"
printf '<html></html>\n' > "$LM/main/.claude/dashboard/index.html"
printf 'body{}\n' > "$LM/main/.claude/dashboard/ct-shell.css"
printf '/* shell */\n' > "$LM/main/.claude/dashboard/parts/ct-shell.js"
printf '<html></html>\n' > "$LM/main/.claude/dashboard/terminal.html"
printf 'body{}\n' > "$LM/main/.claude/dashboard/terminal.css"
seed_legacy() {
  mkdir -p "$LM/state/dashboard/cache" "$LM/state/dashboard/foremen/demo"
  printf '{"openAtStart":false}\n' > "$LM/state/dashboard/open.json"
  printf '{"time":"24-hour"}\n' > "$LM/state/dashboard/time.json"
  printf '{"mode":"api","weeklyLimit":100}\n' > "$LM/state/dashboard/billing.json"
  printf '{"skipped":"v1.65.0"}\n' > "$LM/state/dashboard/update-dismissed.json"
  printf '{"at":1,"used":10}\n' > "$LM/state/dashboard/cache/limit-history.jsonl"
  printf '{"at":2,"used":20}\n' > "$LM/state/dashboard/cache/limit-5h-history.jsonl"
  printf '{"at":3,"used":30}\n' > "$LM/state/dashboard/cache/codex-limit-history.jsonl"
  printf '{"demo":"2026-12-01T00:00:00Z"}\n' > "$LM/state/dashboard/cache/foreman-notes.json"
  printf '%s\n' '- 2026-12-01T00:00:00Z · card c1 · note' > "$LM/state/dashboard/foremen/demo/plugin-bugs.md"
  ln -sf "$LM/state/dashboard/open.json" "$LM/state/dashboard/foremen/demo/link.md"
}
# Failure branch: regular file blocks $OUT/foremen, so drop_legacy_dashboard must keep $LM/state/dashboard.
seed_legacy
: > "$LM/state/dashboard/cache/.publish.lock"
printf '<html></html>\n' > "$LM/ext-dashboard/index.html"
printf 'blocker\n' > "$LM/ext-dashboard/foremen"
env -u CONVEYOR_DASHBOARD_DIR CONVEYOR_MAIN="$LM/main" bash -c '
  source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
  ensure_board; ensure_out; drop_legacy_dashboard 1
' "$LM/main/.claude/scripts/dashboard.sh" 2>/dev/null || fail "drop_legacy_dashboard exited non-zero on failed migration"
[ -d "$LM/state/dashboard" ] || fail "drop_legacy_dashboard deleted legacy folder after migration failed"
rm -f "$LM/ext-dashboard/foremen"
# Locked branch: migrates saved files, preserves existing time.json, skips symlink, then deletes legacy folder.
printf '{"time":"12-hour"}\n' > "$LM/ext-dashboard/time.json"
env -u CONVEYOR_DASHBOARD_DIR CONVEYOR_MAIN="$LM/main" bash -c '
  source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
  ensure_board; ensure_out; drop_legacy_dashboard 1
' "$LM/main/.claude/scripts/dashboard.sh" 2>/dev/null || fail "drop_legacy_dashboard failed (with .publish.lock)"
[ ! -e "$LM/state/dashboard" ] || fail "drop_legacy_dashboard did not remove idle legacy folder"
for rel in open.json billing.json update-dismissed.json \
  cache/limit-history.jsonl cache/limit-5h-history.jsonl cache/codex-limit-history.jsonl \
  cache/foreman-notes.json foremen/demo/plugin-bugs.md; do
  [ -s "$LM/ext-dashboard/$rel" ] || fail "drop_legacy_dashboard did not migrate $rel"
done
[ ! -e "$LM/ext-dashboard/foremen/demo/link.md" ] || fail "migrate_legacy_dashboard copied symlink foremen/demo/link.md"
grep -qxF '{"openAtStart":false}' "$LM/ext-dashboard/open.json" || fail "open.json mismatch after migration"
grep -qxF '{"skipped":"v1.65.0"}' "$LM/ext-dashboard/update-dismissed.json" || fail "update-dismissed.json mismatch after migration"
grep -qxF '{"time":"12-hour"}' "$LM/ext-dashboard/time.json" || fail "migrate_legacy_dashboard overwrote existing time.json"
# No-lock branch (else branch of drop_legacy_dashboard).
rm -rf "$LM/ext-dashboard" && mkdir -p "$LM/ext-dashboard"
printf '<html></html>\n' > "$LM/ext-dashboard/index.html"
seed_legacy
env -u CONVEYOR_DASHBOARD_DIR CONVEYOR_MAIN="$LM/main" bash -c '
  source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
  ensure_board; ensure_out; drop_legacy_dashboard 1
' "$LM/main/.claude/scripts/dashboard.sh" 2>/dev/null || fail "drop_legacy_dashboard failed (no .publish.lock)"
[ ! -e "$LM/state/dashboard" ] || fail "drop_legacy_dashboard (no lock) did not remove idle legacy folder"
grep -qxF '{"openAtStart":false}' "$LM/ext-dashboard/open.json" || fail "no-lock branch did not migrate open.json"
grep -qxF '{"at":1,"used":10}' "$LM/ext-dashboard/cache/limit-history.jsonl" || fail "no-lock branch did not migrate limit-history.jsonl"
# Real --loop caller: migration runs before dashboard_server.py starts.
rm -rf "$LM/ext-dashboard" && mkdir -p "$LM/ext-dashboard"
seed_legacy
mkfifo "$LM/srv.fifo"
printf '#!/usr/bin/env bash\nexit 0\n' > "$LM/bin/systemctl"
printf '#!/usr/bin/env bash\nexit 0\n' > "$LM/bin/timeout"
printf '#!/usr/bin/env bash\nexit 0\n' > "$LM/bin/python3"
cat > "$LM/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
case "\${2:-}" in
  make-cert) echo "certificate kept: stub"; exit 0 ;;
  can-open) exit 0 ;;
esac
if [ "\${1:-}" = -c ]; then exit 0; fi
if [ -n "\${3:-}" ] && [ ! -e "$LM/srv.seen" ]; then
  [ -s "\$3/open.json" ] && [ -s "\$3/cache/limit-history.jsonl" ] && echo ok > "$LM/srv.seen" || echo missing > "$LM/srv.seen"
  echo started > "$LM/srv.fifo"
fi
exit 0
EOF
chmod +x "$LM/bin/systemctl" "$LM/bin/timeout" "$LM/bin/python3" "$LM/data/conveyor/board-venv/bin/python3"
python3 -c 'import os, sys; os.setpgrp(); os.execvp(sys.argv[1], sys.argv[1:])' \
  env -u CONVEYOR_HOOK_FIRE_LOG -u CONVEYOR_DASHBOARD_DIR HOME="$LM/home" XDG_CONFIG_HOME="$LM/cfg" XDG_DATA_HOME="$LM/data" PATH="$LM/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$LM/main" \
  bash "$LM/main/.claude/scripts/dashboard.sh" --loop </dev/null >/dev/null 2>"$LM/loop.err" &
LOOP_PID=$!
lm_s=$(timeout "$(loadlimit 15)" head -n 1 "$LM/srv.fifo" 2>/dev/null) || true
kill -TERM "$LOOP_PID" 2>/dev/null || true
wait "$LOOP_PID" 2>/dev/null || true
kill -TERM -- -"$LOOP_PID" 2>/dev/null || true
LOOP_PID=''
[ "$lm_s" = started ] && [ "$(cat "$LM/srv.seen" 2>/dev/null)" = ok ] \
  || fail "--loop started dashboard_server.py before migrating open.json/limit-history.jsonl (got $lm_s / $(cat "$LM/srv.seen" 2>/dev/null); err: $(cat "$LM/loop.err"))"

# Bug caught (#3990 E2): self-update from an older Board inherited CONVEYOR_DASHBOARD_DIR=<state-dir>/dashboard, so
# dashboard.sh --install pinned the new service unit back into the checkout instead of moving to the external folder.
rm -rf "$LM/ext-dashboard" "$LM/state/dashboard" && mkdir -p "$LM/state/dashboard"
lm_svc=$LM/cfg/systemd/user/dashboard.service
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$LM/home" XDG_CONFIG_HOME="$LM/cfg" XDG_DATA_HOME="$LM/data" PATH="$LM/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$LM/main" CONVEYOR_DASHBOARD_DIR="$LM/state/dashboard" \
  bash "$LM/main/.claude/scripts/dashboard.sh" --install >/dev/null 2>&1 \
  || fail "dashboard.sh --install failed with legacy CONVEYOR_DASHBOARD_DIR"
[ -s "$lm_svc" ] || fail "dashboard.sh --install wrote no $lm_svc"
if grep -q '^Environment="CONVEYOR_DASHBOARD_DIR=' "$lm_svc"; then
  fail "dashboard.sh --install pinned legacy CONVEYOR_DASHBOARD_DIR in service unit: $(cat "$lm_svc")"
fi
[ -f "$LM/ext-dashboard/index.html" ] || fail "dashboard.sh --install did not populate $LM/ext-dashboard"
[ ! -e "$LM/state/dashboard/index.html" ] || fail "dashboard.sh --install copied index.html into legacy $LM/state/dashboard"
# A custom CONVEYOR_DASHBOARD_DIR override stays in the service unit.
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$LM/home" XDG_CONFIG_HOME="$LM/cfg" XDG_DATA_HOME="$LM/data" PATH="$LM/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$LM/main" CONVEYOR_DASHBOARD_DIR="$LM/custom" \
  bash "$LM/main/.claude/scripts/dashboard.sh" --install >/dev/null 2>&1 \
  || fail "dashboard.sh --install failed with custom CONVEYOR_DASHBOARD_DIR"
grep -qxF "Environment=\"CONVEYOR_DASHBOARD_DIR=$LM/custom\"" "$lm_svc" \
  || fail "dashboard.sh --install dropped custom CONVEYOR_DASHBOARD_DIR override: $(cat "$lm_svc")"

echo "dashboard-service: ok"
