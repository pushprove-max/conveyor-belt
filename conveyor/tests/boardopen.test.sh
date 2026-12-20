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
