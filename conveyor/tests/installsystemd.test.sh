#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (D3, #3809): installservice(), board(), and termservice_ensure() probe systemd --user before mutating
# units or stopping services, and print foreground commands when absent.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Shared fixture for absent/working systemd --user tests: sets NS_REPO, NS_HOST, NS_UNIT, and NS_ENV.
ns_setup() {
  local d=$1 b=$1/bin
  setup '[]'; NS_REPO=$R; coderepo
  mkdir -p "$b" "$d/home" "$d/config/systemd/user" "$d/rulings" "$d/run" "$d/dash" "$d/data/conveyor/board-venv/bin"
  bash "$D/conveyor/conveyor.sh" install "$B" > "$d/inst.out" 2>&1 || fail "install $B failed: $(cat "$d/inst.out")"
  jq --arg c "$B" '.plugin.commit = $c' "$NS_REPO/.conveyor/project.json" > "$d/p" && mv "$d/p" "$NS_REPO/.conveyor/project.json" || fail "pack update failed"
  NS_HOST=$d/config/conveyor/host.json
  NS_UNIT=$d/config/systemd/user/conveyor-old.service
  printf '[Service]\nEnvironment="CONVEYOR_MAIN=%s"\nExecStart="%s" "%s" serve\n' "$NS_REPO" "$BASH" "$V/$B/conveyor/conveyor.sh" > "$NS_UNIT"
  cat > "$d/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
case "\${2:-}" in
  can-open)
    if [ -e "$d/no-open" ] && [ ! -e "$d/admin-set" ]; then
      echo '"No login on this device" is off and no dashboard admin has a usable password' >&2
      exit 1
    fi
    exit 0 ;;
  add-user)
    IFS= read -r pw1; IFS= read -r pw2
    [ -n "\$pw1" ] && [ "\$pw1" = "\$pw2" ] || exit 2
    echo "\${2} \${3} \${4}" >> "$d/admin-set"
    exit 0 ;;
esac
exit 0
EOF
  cat > "$b/tmux" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != -V ] || { echo 'tmux 3.6'; exit 0; }
case "${1:-}:${2:-}:${3:-}" in
  -N:-S:/dev/null/conveyor-term-probe|-D:-S:/dev/null/conveyor-term-probe)
    printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2; exit 1 ;;
esac
exit 0
EOF
  cat > "$b/systemctl" <<EOF
#!/usr/bin/env bash
case " \$* " in *" show-environment "*) [ -e "$d/sd-ok" ] && exit 0 || exit 1 ;; esac
echo "\$*" >> "$d/mutated"
case "\$*" in *"is-active"*) exit 1 ;; esac
exit 0
EOF
  chmod +x "$d/data/conveyor/board-venv/bin/python3" "$b/tmux" "$b/systemctl"
  NS_ENV=(env HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run"
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash"
    CONVEYOR_TERM_TMUX_BIN='' PATH="$b:$PATH")
}

# Bug it catches (D3, #3809; E2): installservice() and termservice_ensure() stopped per-project units, wrote systemd
# unit files, updated host.json, omitted forwarded BOARD_ENV_KEYS, or told users to run install when systemd --user
# was absent instead of printing conveyor machine (not serve), the resolved Board command, and conveyor-term run.
t_nosystemd() {
  local d=$T/$CASE b=$T/$CASE/bin out rc
  ns_setup "$d"
  rm -f "$d/data/conveyor/uses" # install "$B" in ns_setup records default-version in USES.

  # 1. install-service with systemd --user absent (default terminal mode = local) forwards BOARD_ENV_KEYS (E2).
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_DASHBOARD_PORT=9000 bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "install-service returned $rc without systemd --user (want 1): $out"
  [ ! -e "$d/mutated" ] || fail "install-service ran mutating systemctl: $(cat "$d/mutated")"
  [ -f "$NS_UNIT" ] || fail "install-service removed per-project unit without systemd --user"
  [ ! -e "$d/config/systemd/user/conveyor-machine.service" ] || fail "install-service wrote machine unit without systemd --user"
  [ ! -e "$NS_HOST" ] || fail "install-service mutated host.json without systemd --user"
  grep -qF 'conveyor machine' <<<"$out" && ! grep -qw 'serve' <<<"$out" \
    || fail "install-service output did not print conveyor machine without serve: $out"
  grep -qF "CONVEYOR_MAIN=$NS_REPO" <<<"$out" && grep -qF "CONVEYOR_DASHBOARD_PORT=9000" <<<"$out" \
    && grep -qF "CONVEYOR_DASHBOARD_AUTH=$d/rulings/dashboard-auth.json" <<<"$out" \
    && grep -qF "$V/$B/.claude/scripts/dashboard.sh --loop" <<<"$out" \
    || fail "install-service output missing resolved Board command or env overrides: $out"
  grep -qF "$V/$B/.claude/scripts/dashboard_term_service.sh run" <<<"$out" \
    || fail "install-service output missing conveyor-term foreground command: $out"

  # 2. install-service with terminal mode off omits conveyor-term command.
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "install-service (mode off) returned $rc: $out"
  ! grep -qF 'dashboard_term_service.sh run' <<<"$out" \
    || fail "install-service printed conveyor-term command when mode is off: $out"

  # 3. termservice_ensure warns with foreground run command (not install) and returns 0 when systemd --user is absent.
  rm -f "$d/rulings/dashboard-term.json"
  R=$NS_REPO CONVEYOR_MAIN=$NS_REPO HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" PATH="$b:$PATH" fx_in '
    . "$HERE/lib/install.sh" || exit 9
    termservice_ensure "'"$V/$B/.claude/scripts"'" > "'"$d"'/ts.out" 2>&1 || exit 11
  '
  [ "$RC" = 0 ] || fail "termservice_ensure failed instead of warning (rc=$RC): $(cat "$d/ts.out" "$d/run.out" 2>/dev/null)"
  [ ! -e "$d/mutated" ] || fail "termservice_ensure ran mutating systemctl: $(cat "$d/mutated")"
  grep -qF "bash $V/$B/.claude/scripts/dashboard_term_service.sh run" "$d/ts.out" \
    && ! grep -qF 'dashboard_term_service.sh install' "$d/ts.out" \
    || fail "termservice_ensure did not print foreground run hint: $(cat "$d/ts.out")"

  # 4. Missing dashboard_term_service.sh probe helper returns 2 on Linux (not misreported as absent systemd --user),
  # and CONVEYOR_HOST_OS=Darwin returns 0 without needing the helper or systemctl.
  mkdir -p "$d/empty-eng/conveyor"
  out=$(CONVEYOR_HOST_OS=Linux HERE="$d/empty-eng/conveyor" bash -c '. "$1"; systemd_user_ok' _ "$SRC/lib/install.sh" 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'systemd probe helper missing' <<<"$out" \
    || fail "systemd_user_ok did not return 2 for missing helper (rc=$rc): $out"
  out=$(CONVEYOR_HOST_OS=Darwin HERE="$d/empty-eng/conveyor" bash -c '. "$1"; systemd_user_ok' _ "$SRC/lib/install.sh" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "systemd_user_ok did not skip probe on CONVEYOR_HOST_OS=Darwin (rc=$rc): $out"

  # 5. Working systemd --user path stops the per-project unit and writes conveyor-machine.service.
  : > "$d/sd-ok"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "install-service failed with working systemd --user (rc=$rc): $out"
  [ -f "$d/config/systemd/user/conveyor-machine.service" ] && [ ! -e "$NS_UNIT" ] \
    && grep -qF 'disable --now conveyor-old.service' "$d/mutated" \
    && grep -qF 'enable --now conveyor-machine.service' "$d/mutated" \
    || fail "install-service working path did not replace old unit: $(cat "$d/mutated" 2>/dev/null); $out"
}

# Bug it catches (D3, #3809; E1, E2): board() dropped --password-file without adding admin, hid can-open refusal behind
# the systemd --user probe, wrote dashboard.service/USES, or omitted forwarded BOARD_ENV_KEYS in its foreground hint.
t_boardnosystemd() {
  local d=$T/$CASE out rc
  ns_setup "$d"
  rm -f "$d/data/conveyor/uses" # install "$B" in ns_setup records default-version in USES.

  # 1. board with systemd --user absent (mode local, then mode off, forwarding BOARD_ENV_KEYS per E2).
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_DASHBOARD_PORT=9000 bash "$D/conveyor/conveyor.sh" board 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "board returned $rc without systemd --user (want 1): $out"
  [ ! -e "$d/mutated" ] && [ ! -e "$d/config/systemd/user/dashboard.service" ] && [ ! -e "$d/data/conveyor/uses" ] \
    || fail "board mutated state without systemd --user: $(cat "$d/mutated" "$d/data/conveyor/uses" 2>/dev/null)"
  grep -qF "CONVEYOR_MAIN=$NS_REPO" <<<"$out" && grep -qF "CONVEYOR_DASHBOARD_PORT=9000" <<<"$out" \
    && grep -qF "CONVEYOR_DASHBOARD_AUTH=$d/rulings/dashboard-auth.json" <<<"$out" \
    && grep -qF "$V/$B/.claude/scripts/dashboard.sh --loop" <<<"$out" \
    && grep -qF "$V/$B/.claude/scripts/dashboard_term_service.sh run" <<<"$out" \
    || fail "board absent-systemd output incomplete: $out"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" board 2>&1); rc=$?
  [ "$rc" = 1 ] && ! grep -qF 'dashboard_term_service.sh run' <<<"$out" \
    || fail "board printed conveyor-term command when mode is off (rc=$rc): $out"

  # 2. E1: board without password file fails with can-open refusal (not foreground hint) when noLoginHere is off.
  : > "$d/no-open"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" board 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF '"No login on this device" is off' <<<"$out" \
    && ! grep -qF 'run these in the foreground instead' <<<"$out" \
    || fail "board hid can-open refusal without systemd --user (rc=$rc): $out"

  # 3. E1: board --password-file deletes the file, creates admin before the systemd probe, then prints the hint.
  printf 's3cr3t-pw\n' > "$d/pw"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_DASHBOARD_PORT=9000 bash "$D/conveyor/conveyor.sh" board --password-file "$d/pw" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ ! -e "$d/pw" ] && grep -qxF 'add-user admin --admin' "$d/admin-set" \
    && grep -qF "CONVEYOR_DASHBOARD_PORT=9000" <<<"$out" && [ ! -e "$d/mutated" ] && [ ! -e "$d/data/conveyor/uses" ] \
    || fail "board --password-file failed to set admin before systemd probe (rc=$rc): $out"
}
