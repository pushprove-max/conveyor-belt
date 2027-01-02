#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Focused tests for shared Board URL/TLS/opener helpers (conveyor/guards/lib/board-open.sh) and explicit
# `conveyor.sh board --open`: port/URL validation, preference and session-dedupe bypass, verified TLS readiness gate,
# start-command wait/failure paths, and fallback URL printing when the opener fails or is missing.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
BO_LIB=$SRC/guards/lib/board-open.sh

bo_bin() { # <bin dir> <curl log> <open log> [open rc]
  local b=$1 clog=$2 olog=$3 orc=${4:-0}
  mkdir -p "$b"
  cat > "$b/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> $(printf '%q' "$clog")
mode=\${BO_CURL_MODE:-board}
if [ -n "\${BO_CURL_SEQ:-}" ]; then
  n=0; [ ! -f $(printf '%q' "$b/.curl-n") ] || n=\$(cat $(printf '%q' "$b/.curl-n"))
  n=\$((n + 1)); printf '%s\n' "\$n" > $(printf '%q' "$b/.curl-n")
  mode=\$(awk -v i="\$n" '{last=\$0} NR==i{out=\$0; found=1} END{print (found ? out : last)}' "\$BO_CURL_SEQ")
fi
case \$mode in
  board) echo '<title>Conveyor Board</title>'; exit 0 ;;
  none) echo '<title>Other App</title>'; exit 0 ;;
  down) exit 7 ;;
  cert:*) exit "\${mode#cert:}" ;;
  *) exit 22 ;;
esac
EOF
  cat > "$b/xdg-open" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> $(printf '%q' "$olog")
exit $orc
EOF
  cp "$b/xdg-open" "$b/open"
  chmod +x "$b/curl" "$b/xdg-open" "$b/open"
}

bo_cert() { # <auth path>
  mkdir -p "$(dirname "$1")/dashboard-tls"
  : > "$(dirname "$1")/dashboard-tls/cert.pem"
}

bo_mk_op() { # <bin dir> <log> <name> <rc>
  local b=$1 log=$2 n=$3 r=$4
  cat > "$b/$n" <<EOF
#!/usr/bin/env bash
printf '%s:' $(printf '%q' "$n") >> $(printf '%q' "$log")
printf '<%s>' "\$@" >> $(printf '%q' "$log")
printf '\n' >> $(printf '%q' "$log")
exit $r
EOF
  chmod +x "$b/$n"
}

bo_wsl_roots() { # <base dir>
  mkdir -p "$1/wsl/proc" "$1/dis/proc/sys/fs/binfmt_misc" "$1/lin/proc"
  printf 'Linux version 5.15.153.1-microsoft-standard-WSL2 (root@build)\n' > "$1/wsl/proc/version"
  printf 'disabled\n' > "$1/dis/proc/sys/fs/binfmt_misc/WSLInterop"
  printf 'Linux version 5.15.153.1-microsoft-standard-WSL2 (root@build)\n' > "$1/dis/proc/version"
  printf 'Linux version 6.8.0-generic (gcc 13)\n' > "$1/lin/proc/version"
}

bo_open_pref_off() { # <dir>
  local d=$1
  mkdir -p "$d"
  printf '{"openAtStart":false}\n' > "$d/open.json"
  if [ "$(uname -s)" = Darwin ]; then
    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$HOME/Library/LaunchAgents/com.conveyor.dashboard.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>/opt/conveyor/scripts/dashboard.sh</string><string>--loop</string></array>
  <key>EnvironmentVariables</key><dict><key>CONVEYOR_DASHBOARD_DIR</key><string>$d</string></dict>
</dict></plist>
EOF
  else
    mkdir -p "$XDG_CONFIG_HOME/systemd/user"
    cat > "$XDG_CONFIG_HOME/systemd/user/dashboard.service" <<EOF
[Service]
ExecStart="/bin/bash" "/opt/conveyor/scripts/dashboard.sh" --loop
Environment="CONVEYOR_DASHBOARD_DIR=$d"
EOF
  fi
}

# Bug caught: shared board_port/board_url/board_url_valid/board_launch refused empty CONVEYOR_DASHBOARD_PORT,
# accepted empty explicit port, zero, leading-zero, out-of-range, newline, or non-localhost URLs, or ran the opener on an invalid URL.
t_boardporturl() {
  local b=$T/$CASE/bin clog=$T/$CASE/curl.log olog=$T/$CASE/open.log out rc p u
  bo_bin "$b" "$clog" "$olog" 0
  # Valid defaults (unset or empty env var, matching dashboard.sh and boardurl) and bounds.
  out=$(env -u CONVEYOR_DASHBOARD_PORT bash -c '. "$1" && board_url' _ "$BO_LIB"); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 'https://localhost:8790/' ] || fail "default board_url failed: rc=$rc out=$out"
  out=$(CONVEYOR_DASHBOARD_PORT='' bash -c '. "$1" && board_url' _ "$BO_LIB" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 'https://localhost:8790/' ] || fail "empty CONVEYOR_DASHBOARD_PORT failed: rc=$rc out=$out"
  for p in 1 8790 65535; do
    out=$(CONVEYOR_DASHBOARD_PORT="$p" bash -c '. "$1" && board_url' _ "$BO_LIB" 2>&1); rc=$?
    [ "$rc" = 0 ] && [ "$out" = "https://localhost:$p/" ] || fail "valid port $p failed: rc=$rc out=$out"
  done
  # Rejected explicit empty port and invalid env ports (exit 2, nothing on stdout).
  out=$(bash -c '. "$1" && board_port ""' _ "$BO_LIB" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'invalid Board port'* ]] \
    || fail "explicit empty port was not refused with exit 2: rc=$rc out=$out"
  for p in 0 01 08790 -1 65536 100000 abc ' 8790' '8790 ' $'8790\n' $'8790\n8791'; do
    out=$(CONVEYOR_DASHBOARD_PORT="$p" bash -c '. "$1" && board_url' _ "$BO_LIB" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *'invalid Board port'* ]] \
      || fail "invalid port '$p' was not refused with exit 2: rc=$rc out=$out"
  done
  # Rejected URLs never invoke the opener.
  for u in '' 'http://localhost:8790/' 'https://127.0.0.1:8790/' 'https://example.com:8790/' \
    'https://user@localhost:8790/' 'https://localhost:8790/login' 'https://localhost:8790/?a=1' \
    'https://localhost:8790/#x' 'https://localhost:8790' 'https://localhost:0/' 'https://localhost:65536/' \
    $'https://localhost:8790/\n'; do
    out=$(PATH="$b:$PATH" bash -c '. "$1" && board_launch "$2"' _ "$BO_LIB" "$u" 2>&1); rc=$?
    [ "$rc" = 2 ] && { [[ $out == *'invalid Board URL'* ]] || [[ $out == *'invalid Board port'* ]]; } \
      || fail "invalid URL '$u' was not refused with exit 2: rc=$rc out=$out"
  done
  [ ! -s "$olog" ] || fail "board_launch invoked opener on invalid URL: $(cat "$olog")"
  # Valid URL invokes opener cleanly.
  PATH="$b:$PATH" bash -c '. "$1" && board_launch "https://localhost:8791/"' _ "$BO_LIB" \
    || fail "board_launch failed on valid URL"
  [ "$(cat "$olog")" = 'https://localhost:8791/' ] || fail "unexpected opener arg: $(cat "$olog")"
}

# Bug caught: `conveyor.sh board --open` obeyed boardAutoOpen=false, open.json openAtStart=false, or session dedupe
# in board-opened (instead of opening unconditionally), or removed any one of those guards from the hook wrapper board_open.
t_boardopenbypass() {
  local X b=$T/$CASE/bin clog=$T/$CASE/curl.log olog=$T/$CASE/open.log cc=$T/$CASE/cc feed=$T/$CASE/feed auth out rc
  doctor_sample
  auth=$CONVEYOR_DASHBOARD_AUTH
  bo_bin "$b" "$clog" "$olog" 0
  bo_cert "$auth"
  # Simulate an active Claude Code parent process; isolate each guard so removing any one runs board_page (writes $clog)
  # synchronously before board_open returns (avoiding a race against the detached background opener subshell).
  mkdir -p "$cc/sessions" "$S/conveyor/state"
  printf '{}\n' > "$cc/sessions/$$.json"
  # 1a. boardAutoOpen=false alone.
  rm -f "$feed/open.json" "$S/conveyor/state/board-opened"
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    CLAUDE_CONFIG_DIR="$cc" CLAUDE_PLUGIN_OPTION_boardAutoOpen=false \
    bash -c '. "$1" && board_open "$2"' _ "$BO_LIB" "$S" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -s "$clog" ] && [ ! -s "$olog" ] \
    || fail "board_open ignored boardAutoOpen=false: rc=$rc out=$out curl=$(cat "$clog" 2>/dev/null)"
  # 1b. open.json openAtStart=false alone.
  bo_open_pref_off "$feed"
  rm -f "$S/conveyor/state/board-opened"
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    CLAUDE_CONFIG_DIR="$cc" CLAUDE_PLUGIN_OPTION_boardAutoOpen=true \
    bash -c '. "$1" && board_open "$2"' _ "$BO_LIB" "$S" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -s "$clog" ] && [ ! -s "$olog" ] \
    || fail "board_open ignored open.json openAtStart=false: rc=$rc out=$out curl=$(cat "$clog" 2>/dev/null)"
  # 1c. board-opened session dedupe alone.
  rm -f "$feed/open.json"
  printf '%s 2026-12-20T00:00:00Z\n' "$$" > "$S/conveyor/state/board-opened"
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    CLAUDE_CONFIG_DIR="$cc" CLAUDE_PLUGIN_OPTION_boardAutoOpen=true \
    bash -c '. "$1" && board_open "$2"' _ "$BO_LIB" "$S" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -s "$clog" ] && [ ! -s "$olog" ] \
    || fail "board_open ignored board-opened session dedupe: rc=$rc out=$out curl=$(cat "$clog" 2>/dev/null)"
  # 2. Explicit `conveyor.sh board --open` bypasses all three guards and opens the validated URL.
  bo_open_pref_off "$feed"
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    CLAUDE_CONFIG_DIR="$cc" CLAUDE_PLUGIN_OPTION_boardAutoOpen=false \
    bash "$X" board --open 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$olog")" = 'https://localhost:8791/' ] \
    || fail "board --open did not bypass preferences/dedupe: rc=$rc out=$out open=$(cat "$olog" 2>/dev/null)"
}

# Bug caught: `conveyor.sh board --open` accepted invalid ports/flags, opened an unverified TLS or non-Board listener,
# skipped `-q --cacert`, waited after start failure, or opened before post-start TLS verification succeeded.
t_boardopentls() {
  local X b=$T/$CASE/bin clog=$T/$CASE/curl.log olog=$T/$CASE/open.log slog=$T/$CASE/start.log seq=$T/$CASE/seq auth out rc spec
  doctor_sample
  auth=$CONVEYOR_DASHBOARD_AUTH
  bo_bin "$b" "$clog" "$olog" 0
  # 1. Invalid flags exit 2 without touching curl, start command, or opener.
  for spec in '--open --open' '--open extra' '--open --password-file' '--bad'; do
    local -a args=()
    read -ra args <<<"$spec"
    out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
      CONVEYOR_BOARD_START_CMD="echo start >> '$slog'" bash "$X" board "${args[@]}" 2>&1); rc=$?
    [ "$rc" = 2 ] && [ "$out" = 'usage: conveyor.sh board [--password-file <file>] [--open]' ] \
      || fail "board $spec gave rc=$rc out=$out"
  done
  # 2. Invalid port exits 2 before consuming --password-file or running curl/start/opener.
  printf 'secret-pw\n' > "$T/$CASE/pw"
  for spec in 0 65536 abc; do
    out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT="$spec" CONVEYOR_DASHBOARD_AUTH="$auth" \
      CONVEYOR_BOARD_START_CMD="echo start >> '$slog'" bash "$X" board --password-file "$T/$CASE/pw" --open 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *'invalid Board port'* ]] \
      || fail "board --open with port '$spec' gave rc=$rc out=$out"
  done
  [ -f "$T/$CASE/pw" ] && [ ! -s "$clog" ] && [ ! -s "$slog" ] && [ ! -s "$olog" ] \
    || fail "invalid port or flag ran curl/start/opener or deleted password file"
  # 3. Existing listener with cert failure (exit 60, 35) or wrong page (none) fails immediately without start or open.
  bo_cert "$auth"
  for spec in cert:60 cert:35 none; do
    out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
      BO_CURL_MODE="$spec" CONVEYOR_BOARD_START_CMD="echo start >> '$slog'" bash "$X" board --open 2>&1); rc=$?
    [ "$rc" = 1 ] && [[ $out == *'https://localhost:8791/'* ]] \
      || fail "board --open on $spec did not fail loudly with URL: rc=$rc out=$out"
    case $spec in
      cert:*) [[ $out == *"curl exit ${spec#cert:}"* ]] || fail "cert failure message missing exit code: $out" ;;
    esac
  done
  [ ! -s "$slog" ] && [ ! -s "$olog" ] || fail "unverified/non-Board listener started Board or opened browser"
  # Verify curl is always called with -q first and --cacert pointing at dashboard-tls/cert.pem.
  [ "$(head -n1 "$clog")" = "-q -s --cacert $(dirname "$auth")/dashboard-tls/cert.pem --max-time 2 https://127.0.0.1:8791/login" ] \
    || fail "curl did not enforce -q and --cacert: $(head -n1 "$clog")"
  # Stub sleep so the full 60-try readiness loop runs without wall-clock delay in cases 4-6.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$b/sleep"
  chmod +x "$b/sleep"
  # 4. Missing cert.pem passes --cacert /dev/null and down -> board waits for verified TLS before opening.
  rm -f "$(dirname "$auth")/dashboard-tls/cert.pem" "$b/.curl-n" "$clog"
  printf 'down\ndown\nboard\n' > "$seq"
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    BO_CURL_SEQ="$seq" \
    CONVEYOR_BOARD_START_CMD="echo started >> '$slog'" bash "$X" board --open 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$slog")" = 'started' ] && [ "$(cat "$olog")" = 'https://localhost:8791/' ] \
    && [ "$(head -n1 "$clog")" = '-q -s --cacert /dev/null --max-time 2 https://127.0.0.1:8791/login' ] \
    || fail "down->board wait failed: rc=$rc out=$out start=$(cat "$slog" 2>/dev/null) open=$(cat "$olog" 2>/dev/null) curl=$(head -n1 "$clog")"
  # 5. Post-start listener failing cert check past timeout exits 1 with curl exit code and never opens.
  : > "$olog"; rm -f "$b/.curl-n"
  printf 'down\ncert:60\n' > "$seq"
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    BO_CURL_SEQ="$seq" \
    CONVEYOR_BOARD_START_CMD="true" bash "$X" board --open 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'curl exit 60'* ]] && [ ! -s "$olog" ] \
    || fail "post-start cert failure did not block open: rc=$rc out=$out open=$(cat "$olog" 2>/dev/null)"
  # 6. Post-start listener still down past timeout exits 1 and never opens.
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    BO_CURL_MODE=down \
    CONVEYOR_BOARD_START_CMD="true" bash "$X" board --open 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'did not answer with verified TLS on https://localhost:8791/ within a minute'* ]] && [ ! -s "$olog" ] \
    || fail "post-start timeout did not block open: rc=$rc out=$out open=$(cat "$olog" 2>/dev/null)"
  # 7. Failing start command exits non-zero immediately without waiting or opening.
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    BO_CURL_MODE=down CONVEYOR_BOARD_START_CMD="exit 9" bash "$X" board --open 2>&1); rc=$?
  [ "$rc" = 9 ] && [ ! -s "$olog" ] \
    || fail "failing start command did not abort immediately: rc=$rc out=$out open=$(cat "$olog" 2>/dev/null)"
}

# Bug caught: `conveyor.sh board --open` swallowed opener failure or missing opener without printing the Board URL.
t_boardopenfallback() {
  local X b=$T/$CASE/bin clog=$T/$CASE/curl.log olog=$T/$CASE/open.log auth noopen out rc
  doctor_sample
  auth=$CONVEYOR_DASHBOARD_AUTH
  bo_bin "$b" "$clog" "$olog" 3
  bo_cert "$auth"
  # 1. Opener exits non-zero -> prints URL and exits 0.
  out=$(cd "$S" && env PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    bash "$X" board --open 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$olog")" = 'https://localhost:8791/' ] \
    && [ "$out" = 'conveyor: could not open the browser automatically; open https://localhost:8791/' ] \
    || fail "failing opener did not print fallback URL: rc=$rc out=$out"
  # 2. Opener missing from PATH -> prints URL and exits 0.
  noopen=$(without xdg-open open) || fail "without xdg-open open failed"
  rm -f "$b/xdg-open" "$b/open"
  out=$(cd "$S" && env PATH="$b:$noopen" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    bash "$X" board --open 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 'conveyor: could not open the browser automatically; open https://localhost:8791/' ] \
    || fail "missing opener did not print fallback URL: rc=$rc out=$out"
}

# Bug caught: board_launch ignored p_wsl(), tried WSL openers on non-WSL Linux (or via WSL_INTEROP alone), skipped
# validation before invoking WSL openers, passed wrong cmd.exe args, failed to handle disabled WSLInterop or cmd.exe
# exit 126, stopped before xdg-open under set -e, or failed to print the URL when all openers fail or are missing.
t_boardopenwsl() {
  local b=$T/$CASE/bin log=$T/$CASE/open.log wsl=$T/$CASE/wsl dis=$T/$CASE/dis lin=$T/$CASE/lin noopen out rc u name
  mkdir -p "$b" && bo_wsl_roots "$T/$CASE" || fail "fixture failed"
  noopen=$(without wslview cmd.exe xdg-open open) || fail "without wslview cmd.exe xdg-open open failed"
  run_wsl() { # <hostroot> <url> [WSL_INTEROP]
    env -u WSL_INTEROP PATH="$b:$noopen" ${3:+"WSL_INTEROP=$3"} \
      bash -euo pipefail -c '. "$1" && P_OS=Linux P_HOSTROOT="$2" && board_launch "$3"' _ "$BO_LIB" "$1" "$2" 2>&1
  }
  # 1. Invalid URLs are refused on WSL2 before any opener runs and never print the fallback open-URL line.
  for name in wslview cmd.exe xdg-open; do bo_mk_op "$b" "$log" "$name" 0; done
  for u in 'http://localhost:8791/' 'https://localhost:0/' 'https://localhost:08791/' 'https://localhost:65536/' \
    'https://localhost:8791/?x=1' $'https://localhost:8791/\n'; do
    out=$(run_wsl "$wsl" "$u"); rc=$?
    [ "$rc" = 2 ] && [[ $out != *'could not open the browser automatically'* ]] \
      || fail "WSL2 invalid URL '$u' was not refused cleanly: rc=$rc out=$out"
  done
  [ ! -s "$log" ] || fail "WSL2 invoked opener on invalid URL: $(cat "$log")"
  # 2. Non-WSL Linux with WSL_INTEROP set ignores wslview/cmd.exe and calls xdg-open only.
  out=$(run_wsl "$lin" 'https://localhost:8791/' '/run/WSL/123_interop'); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && [ "$(cat "$log")" = 'xdg-open:<https://localhost:8791/>' ] \
    || fail "non-WSL Linux with WSL_INTEROP used wrong opener: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 3. wslview success short-circuits cmd.exe and xdg-open.
  : > "$log"
  out=$(run_wsl "$wsl" 'https://localhost:8791/'); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && [ "$(cat "$log")" = 'wslview:<https://localhost:8791/>' ] \
    || fail "wslview success did not short-circuit: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 4. wslview failure falls back to cmd.exe with exact `/d /c start "" <url>` args and short-circuits xdg-open.
  : > "$log"; bo_mk_op "$b" "$log" wslview 1
  out=$(run_wsl "$wsl" 'https://localhost:8791/'); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] \
    && [ "$(cat "$log")" = $'wslview:<https://localhost:8791/>\ncmd.exe:</d></c><start><><https://localhost:8791/>' ] \
    || fail "cmd.exe fallback failed or passed wrong args: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 5. Missing wslview + cmd.exe exit 126 (disabled interop / exec format error) falls back to xdg-open.
  : > "$log"; rm -f "$b/wslview"; bo_mk_op "$b" "$log" cmd.exe 126
  out=$(run_wsl "$wsl" 'https://localhost:8791/'); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] \
    && [ "$(cat "$log")" = $'cmd.exe:</d></c><start><><https://localhost:8791/>\nxdg-open:<https://localhost:8791/>' ] \
    || fail "cmd.exe exit 126 did not fall back to xdg-open: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 6. WSLInterop explicitly set to disabled skips cmd.exe even when present and succeeding, falling back to xdg-open.
  : > "$log"; bo_mk_op "$b" "$log" cmd.exe 0
  out=$(run_wsl "$dis" 'https://localhost:8791/'); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && [ "$(cat "$log")" = 'xdg-open:<https://localhost:8791/>' ] \
    || fail "disabled WSLInterop did not skip cmd.exe: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 7. All three failing attempts them in order, prints the URL, and returns the last exit code (3).
  : > "$log"; bo_mk_op "$b" "$log" wslview 1; bo_mk_op "$b" "$log" cmd.exe 2; bo_mk_op "$b" "$log" xdg-open 3
  out=$(run_wsl "$wsl" 'https://localhost:8791/'); rc=$?
  [ "$rc" = 3 ] && [ "$out" = 'conveyor: could not open the browser automatically; open https://localhost:8791/' ] \
    && [ "$(cat "$log")" = $'wslview:<https://localhost:8791/>\ncmd.exe:</d></c><start><><https://localhost:8791/>\nxdg-open:<https://localhost:8791/>' ] \
    || fail "all-failing WSL2 chain did not print URL / return 3: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 8. All three missing prints the URL and returns 127.
  : > "$log"; rm -f "$b/wslview" "$b/cmd.exe" "$b/xdg-open"
  out=$(run_wsl "$dis" 'https://localhost:8791/'); rc=$?
  [ "$rc" = 127 ] && [ "$out" = 'conveyor: could not open the browser automatically; open https://localhost:8791/' ] \
    || fail "missing WSL2 openers did not print URL / return 127: rc=$rc out=$out"
}

# Bug caught: board_open (SessionStart / foreman claim path) dropped board_launch's fallback URL line behind the
# closed fd 3 pipe when the Board was up on WSL2 with disabled interop or failing openers, or failed to report the
# fallback URL immediately on the down path when no opener is usable.
t_boardopenhookwsl() {
  local b=$T/$CASE/bin clog=$T/$CASE/curl.log log=$T/$CASE/open.log wsl=$T/$CASE/wsl dis=$T/$CASE/dis cc=$T/$CASE/cc auth noopen out rc
  doctor_sample
  auth=$CONVEYOR_DASHBOARD_AUTH
  bo_bin "$b" "$clog" "$log" 0
  rm -f "$b/xdg-open" "$b/open"
  bo_cert "$auth"
  mkdir -p "$cc/sessions" && bo_wsl_roots "$T/$CASE" || fail "fixture failed"
  noopen=$(without wslview cmd.exe xdg-open open) || fail "without wslview cmd.exe xdg-open open failed"
  run_hook() { # <hostroot> <curl mode>
    (cd "$S" && env -u WSL_INTEROP PATH="$b:$noopen" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
      CLAUDE_CONFIG_DIR="$cc" CLAUDE_PLUGIN_OPTION_boardAutoOpen=true BO_CURL_MODE="$2" \
      CONVEYOR_BOARD_START_CMD="exit 1" \
      bash -euo pipefail -c '. "$1" && P_OS=Linux P_HOSTROOT="$2" && board_open "$3"' _ "$BO_LIB" "$1" "$S" 2>&1)
  }
  # 1. Board up, WSLInterop disabled, no wslview/xdg-open (only cmd.exe on PATH): prints URL and skips cmd.exe.
  bo_mk_op "$b" "$log" cmd.exe 0
  out=$(run_hook "$dis" board); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 'conveyor: could not open the browser automatically; open https://localhost:8791/' ] \
    && [ ! -s "$log" ] \
    || fail "board_open dropped URL on disabled WSLInterop: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 2. Board up, all three openers present and failing: tries all three in order and prints URL.
  : > "$log"; bo_mk_op "$b" "$log" wslview 1; bo_mk_op "$b" "$log" cmd.exe 126; bo_mk_op "$b" "$log" xdg-open 3
  out=$(run_hook "$wsl" board); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 'conveyor: could not open the browser automatically; open https://localhost:8791/' ] \
    && [ "$(cat "$log")" = $'wslview:<https://localhost:8791/>\ncmd.exe:</d></c><start><><https://localhost:8791/>\nxdg-open:<https://localhost:8791/>' ] \
    || fail "board_open dropped URL when all WSL2 openers failed: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 3. Board up, wslview succeeds: prints nothing and short-circuits cmd.exe/xdg-open.
  : > "$log"; bo_mk_op "$b" "$log" wslview 0
  out=$(run_hook "$wsl" board); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && [ "$(cat "$log")" = 'wslview:<https://localhost:8791/>' ] \
    || fail "board_open printed fallback line when wslview succeeded: rc=$rc out=$out log=$(cat "$log" 2>/dev/null)"
  # 4. Board down, WSLInterop disabled, no wslview/xdg-open: prints fallback URL immediately without claiming it opens.
  : > "$log"; rm -f "$b/wslview" "$b/xdg-open"; bo_mk_op "$b" "$log" cmd.exe 0
  out=$(run_hook "$dis" down); rc=$?
  [ "$rc" = 0 ] \
    && [[ $out == *'conveyor: could not open the browser automatically; open https://localhost:8791/'* ]] \
    && [[ $out != *'it opens when it answers'* ]] \
    || fail "board_open down path did not print URL with no usable opener: rc=$rc out=$out"
}

# Bug caught: doctor() used duplicate boardup()/boardcert() copies instead of board_page() from
# conveyor/guards/lib/board-open.sh, allowing Doctor and the opener to disagree on which service answers or which
# curl failures are certificate errors.
t_doctorboardprobe() {
  local b=$T/$CASE/bin clog=$T/$CASE/curl.log olog=$T/$CASE/open.log spy=$T/$CASE/spy.log auth ca m
  setup '[]'
  auth=$T/$CASE/rulings/dashboard-auth.json
  ca=$(dirname "$auth")/dashboard-tls/cert.pem
  bo_bin "$b" "$clog" "$olog" 0
  bo_cert "$auth"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  PATH="$b:$PATH" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" SPY="$spy" fx_in '
    . "$HERE/lib/setup.sh" || exit 9
    for m in board down none cert:60; do
      BO_CURL_MODE=$m doctor > "$T/$CASE/doc.$m" 2>&1 || :
    done
    CONVEYOR_DASHBOARD_PORT=08790 BO_CURL_MODE=down doctor > "$T/$CASE/doc.badport" 2>&1 || :
    declare -F board_page >/dev/null || . "$HERE/guards/lib/board-open.sh" || exit 10
    board_page() { printf "%s|%s\n" "${1-}" "${2-}" >> "$SPY"; echo "cert 91"; }
    BO_CURL_MODE=down doctor > "$T/$CASE/doc.spy" 2>&1 || :
    board_port() { printf "8799\n"; }
    (unset CONVEYOR_DASHBOARD_PORT; BO_CURL_MODE=down doctor > "$T/$CASE/doc.default" 2>&1 || :)
    (board_page() { echo "bash: warning: ignored null byte in input" >&2; echo "none"; }
     BO_CURL_MODE=down doctor > "$T/$CASE/doc.stderr" 2>&1 || :)
  '
  [ "$RC" = 0 ] || fail "doctorboardprobe fx_in failed (exit $RC): $(cat "$T/$CASE/run.out" 2>/dev/null)"
  grep -qxF 'ok: the Board, running at https://localhost:8791/' "$T/$CASE/doc.board" \
    || fail "doctor did not report Board running for login page: $(grep -i board "$T/$CASE/doc.board" 2>/dev/null)"
  grep -qxF 'warning: the Board is not running (nothing serves https://localhost:8791/); fix: run /conveyor-belt:setup and answer yes to "Start the Board now?", or conveyor.sh board in the project'\''s checkout' "$T/$CASE/doc.down" \
    || fail "doctor did not report not running for refused connection: $(grep -i board "$T/$CASE/doc.down" 2>/dev/null)"
  grep -qxF 'warning: the Board is not running (nothing serves https://localhost:8791/); fix: run /conveyor-belt:setup and answer yes to "Start the Board now?", or conveyor.sh board in the project'\''s checkout' "$T/$CASE/doc.none" \
    || fail "doctor did not report not running for a different service: $(grep -i board "$T/$CASE/doc.none" 2>/dev/null)"
  grep -qxF "warning: something answers on https://localhost:8791/ but fails the check of the Board's certificate (curl exit 60); fix: run conveyor.sh board in the project's checkout, which replaces a certificate that does not name its curve and restarts the Board" "$T/$CASE/doc.cert:60" \
    || fail "doctor did not warn with curl exit 60 on certificate error: $(grep -i board "$T/$CASE/doc.cert:60" 2>/dev/null)"
  grep -qxF "warning: the Board could not be checked: invalid Board port '08790' (expected 1..65535); fix: set CONVEYOR_DASHBOARD_PORT to digits from 1 to 65535 with no leading zero or spaces, or leave it unset" "$T/$CASE/doc.badport" \
    || fail "doctor did not warn why leading-zero port 08790 was refused: $(grep -i board "$T/$CASE/doc.badport" 2>/dev/null)"
  grep -qxF -- "-q -s --cacert $ca --max-time 2 https://127.0.0.1:8791/login" "$clog" \
    && [ "$(wc -l < "$clog")" -eq 4 ] \
    || fail "doctor did not probe via expected curl args 4 times: $(cat "$clog" 2>/dev/null)"
  [ "$(cat "$spy" 2>/dev/null)" = $'8791|'"$auth"$'\n8799|'"$auth" ] \
    || fail "doctor did not delegate port default and auth to board_port/board_page: spy=$(cat "$spy" 2>/dev/null)"
  grep -qxF "warning: something answers on https://localhost:8791/ but fails the check of the Board's certificate (curl exit 91); fix: run conveyor.sh board in the project's checkout, which replaces a certificate that does not name its curve and restarts the Board" "$T/$CASE/doc.spy" \
    || fail "doctor did not use board_page's verdict (cert 91): $(grep -i board "$T/$CASE/doc.spy" 2>/dev/null)"
  grep -qxF 'warning: the Board is not running (nothing serves https://localhost:8791/); fix: run /conveyor-belt:setup and answer yes to "Start the Board now?", or conveyor.sh board in the project'\''s checkout' "$T/$CASE/doc.stderr" \
    || fail "doctor mixed board_page stderr with verdict: $(grep -i board "$T/$CASE/doc.stderr" 2>/dev/null)"
}

# Bug caught: board_open left old conveyor-board-start.* logs in TMPDIR forever when starting the Board on down.
t_boardopenstartlog() {
  local b=$T/$CASE/bin clog=$T/$CASE/curl.log olog=$T/$CASE/open.log cc=$T/$CASE/cc tmp=$T/$CASE/tmp auth old today out rc
  doctor_sample
  auth=$CONVEYOR_DASHBOARD_AUTH
  bo_bin "$b" "$clog" "$olog" 0
  bo_cert "$auth"
  mkdir -p "$cc/sessions" "$tmp"
  old=$tmp/conveyor-board-start.old001
  today=$tmp/conveyor-board-start.new001
  printf 'old\n' > "$old"
  printf 'today\n' > "$today"
  touch -t 200001010000 "$old" || fail "could not set old mtime"
  out=$(cd "$S" && env PATH="$b:$PATH" TMPDIR="$tmp" CONVEYOR_DASHBOARD_PORT=8791 CONVEYOR_DASHBOARD_AUTH="$auth" \
    CLAUDE_CONFIG_DIR="$cc" CLAUDE_PLUGIN_OPTION_boardAutoOpen=true BO_CURL_MODE=down \
    CONVEYOR_BOARD_START_CMD="exit 1" \
    bash -euo pipefail -c '. "$1" && board_open "$2"' _ "$BO_LIB" "$S" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"the start's output: $tmp/conveyor-board-start."* ]] \
    || fail "board_open down path did not start with a temp log: rc=$rc out=$out"
  [ ! -e "$old" ] || fail "board_open kept an old conveyor-board-start log: $old"
  [ -f "$today" ] || fail "board_open removed today's conveyor-board-start log: $today"
}
